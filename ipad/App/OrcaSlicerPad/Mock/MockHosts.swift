import Foundation

/// The mock engine's round-3 printer side, with the core's command shapes (commands.md "Round 3
/// additions"): vendors (data generated from upstream profiles, MockData/vendors.json), physical
/// printers and host types (labels from the generated schema's `host_type` options), sending
/// and device status. It never opens a network connection: "Test" only accepts localhost
/// addresses, uploads and prints are simulated.
///
/// As on the desktop, a connection is the host of a printer preset: the dialog edits the
/// selected preset's, OK stores it on that preset (a system preset is never changed: the
/// connection goes to a user preset, which is selected), and send/status use the selected one.
final class MockHosts {
    /// The mock engine's printer presets.
    struct Presets {
        let selected: () -> String
        let all: () -> [String]
        let isUser: (String) -> Bool
        /// Creates the user preset if needed and selects it.
        let adopt: (String) -> Void
    }
    let emit: (String, [String: Any]) -> Void
    let schema: () -> [String: [String: Any]]
    let presets: Presets
    private lazy var vendorData: [[String: Any]] =
        (MockSettings.loadJSON("vendors") as? [String: Any])?["vendors"] as? [[String: Any]] ?? []
    private var enabled: Set<String> = []          // "vendor|model|nozzle"
    private var applied: Set<String> = []
    /// Saved connections (preset name → {host_type, host, values}) and the selected preset's
    /// edited one: printhost.set edits it at once, OK saves it, Cancel keeps the edits.
    private var saved: [String: [String: Any]] = [:]
    private var edited: [String: Any] = [:]
    private var editedFor = ""
    private var dialog: [String: Any] = [:]
    private var jobs: [[String: Any]] = []
    private var printing: (file: String, started: Date)?

    init(schema: @escaping () -> [String: [String: Any]], presets: Presets, emit: @escaping (String, [String: Any]) -> Void) {
        self.schema = schema
        self.presets = presets
        self.emit = emit
    }

    /// The selected preset's edited connection (reloaded from the saved one after a switch).
    private var editedConnection: [String: Any] {
        get {
            let s = presets.selected()
            if editedFor != s { editedFor = s; edited = saved[s] ?? [:] }
            return edited
        }
        set { _ = editedConnection; edited = newValue }
    }

    /// The selected printer preset's connection (nil without a host).
    private var current: (name: String, conn: [String: Any])? {
        let c = editedConnection
        return JSON.string(c, "host").isEmpty ? nil : (presets.selected(), c)
    }

    private func connection(_ values: [String: Any]) -> [String: Any] {
        let ids = schema()["host_type"]?["enum_values"] as? [String] ?? []
        let ti = (values["host_type"] as? Int) ?? ids.firstIndex(of: "moonraker") ?? 0
        return ["host_type": ti < ids.count ? ids[ti] : "", "host": JSON.string(values, "print_host"), "values": values]
    }

    /// The dialog's default name: the user preset's own, "<system> - Copy", or "Untitled".
    private var defaultName: String {
        let s = presets.selected()
        return s.isEmpty ? "Untitled" : presets.isUser(s) ? s : "\(s) - Copy"
    }

    /// presets.save of the printer under a new name: the connection goes with it.
    func printerSaved(as name: String) { saved[name] = editedConnection }

    /// Printer presets the applied models add (system printers of the enabled models), named
    /// like the profiles' "<model name> <nozzle> nozzle".
    var appliedPrinters: [String] {
        applied.sorted().compactMap { k in
            let p = k.split(separator: "|").map(String.init)
            guard p.count == 3 else { return nil }
            let models = vendorData.first { JSON.string($0, "id") == p[0] }?["models"] as? [[String: Any]] ?? []
            let name = models.first { JSON.string($0, "id") == p[1] }.map { JSON.string($0, "name") } ?? p[1]
            return "\(name) \(p[2]) nozzle"
        }
    }

    func handle(_ cmd: String, _ a: [String: Any], presetsState: () -> [String: Any]) throws -> [String: Any]? {
        switch cmd {
        case Cmd.vendorsList:
            return ["vendors": vendorData.map { v in
                let id = JSON.string(v, "id")
                return ["id": id, "name": JSON.string(v, "name"), "installed": true,
                        "enabled": enabled.contains { $0.hasPrefix(id + "|") },
                        "models": (v["models"] as? [Any])?.count ?? 0] as [String: Any]
            }]
        case Cmd.vendorsModels: return models(JSON.string(a, "vendor"))
        case Cmd.vendorsSetEnabled:
            let vendor = JSON.string(a, "vendor")
            let key = "\(vendor)|\(JSON.string(a, "model"))|\(JSON.string(a, "nozzle"))"
            if JSON.bool(a, "enabled") { enabled.insert(key) } else { enabled.remove(key) }
            return models(vendor)
        case Cmd.vendorsApply:
            applied = enabled
            return presetsState()

        case Cmd.printhostTypes:
            return ["types": hostTypes()]
        case Cmd.printhostDialog:
            // Like the core: {printer} is ignored, the dialog edits the selected preset's connection.
            dialog = ["name": defaultName, "presets": presets.all(), "selected_presets": [presets.selected()]]
            return dialogState()
        case Cmd.printhostSet:
            // Like the core: a connection key goes into the selected preset's edited config at once.
            let key = JSON.string(a, "key")
            if key == "name" { dialog["name"] = JSON.string(a, "value") }
            else if key == "presets" { dialog["selected_presets"] = a["value"] ?? [] }
            else {
                var v = editedConnection["values"] as? [String: Any] ?? [:]
                v[key] = a["value"] ?? ""
                editedConnection = connection(v)
                emit(EventKind.presets, presetsState())
            }
            return dialogState()
        case Cmd.printhostTest:
            let host = JSON.string(editedConnection["values"] as? [String: Any] ?? [:], "print_host")
            let local = host.contains("localhost") || host.contains("127.0.0.1")
            let r: [String: Any] = local ? ["ok": true, "message": "Connection works correctly (mock host)."]
                : ["ok": false, "message": host.isEmpty ? "The address is empty." : "Could not connect (the mock only answers on localhost)."]
            // As the core: {started} now, the answer as the printhost_test event.
            DispatchQueue.main.async { self.emit(EventKind.printhostTest, r.merging(["title": JSON.bool(r, "ok") ? "Success!" : "Error"]) { a, _ in a }) }
            return ["started": true]
        case Cmd.printhostOK:
            // The connection is stored on the selected preset, or on the user preset the dialog
            // names; a system preset is never changed ("<name> - Copy" without a new name).
            let selected = presets.selected()
            var name = JSON.string(dialog, "name").trimmingCharacters(in: .whitespaces)
            if name.isEmpty { name = defaultName }
            if !presets.isUser(name) && presets.all().contains(name) { name += " - Copy" }
            saved[name] = editedConnection
            dialog = [:]
            if name != selected { presets.adopt(name) }   // the old preset's edits are dropped, as on save-as
            emit(EventKind.presets, presetsState())
            return presetsState()
        case Cmd.printhostClose:
            dialog = [:]
            return [:]
        case Cmd.printersPhysical: return physicalList()
        case Cmd.printersPhysicalDelete:
            let name = JSON.string(a, "name")
            guard name == presets.selected(), current != nil else {
                throw MockEngine.error(.usage, "\"\(name)\" is not the selected printer preset with a connection.", command: cmd)
            }
            guard presets.isUser(name) else {
                throw MockEngine.error(.usage, "The system preset \"\(name)\" can't be changed.", command: cmd)
            }
            editedConnection = [:]
            saved[name] = nil
            return physicalList()

        case Cmd.deviceState:   // the core's shape (Device.cpp device_state)
            return ["url": "", "apikey": "", "jobs": jobs, "no_url": "Please set the printer's host in the connection settings.",
                    "actions": [["key": "send_gcode", "label": "Print"], ["key": "export_gcode", "label": "Export G-code file"]]]
        case Cmd.deviceStatus:
            // As the core (HostCommands.cpp device_status): online, host type and message; no job state or progress.
            guard let p = current else { return ["online": false, "message": "no print host"] }
            return ["online": true, "host_type": JSON.string(p.conn, "host_type"), "message": "Connection to Moonraker is working correctly. (mock host)"]
        case Cmd.uploadJobs: return ["result": jobs]
        default: return nil
        }
    }

    var hasHost: Bool { current != nil }

    /// As the core (Device.cpp send_prepare): {started} now, the dialog's data as the printhost_send event.
    func sendPrepare(gcodeName: String) -> [String: Any] {
        let e: [String: Any] = ["plate": 0, "title": "Send G-code to printer host", "message": "Upload to Printer Host with the following filename:",
                                "filename": gcodeName, "valid_suffix": ".gcode", "switch": false, "upload": "Upload", "cancel": "Cancel",
                                "storage_label": "Upload to storage:", "storage_names": ["gcodes", "config"], "storage_paths": ["gcodes", "config"],
                                "storage": "gcodes", "upload_print": "Upload and Print"]
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { self.emit(EventKind.printhostSend, e) }
        return ["started": true]
    }

    /// A simulated upload: queued → uploading (progress) → completed; "print" starts a mock print.
    /// The last upload's storage argument (the flow checks a path was sent, not a display name).
    private(set) var lastStorage = ""

    func send(filename: String, action: String, storage: String) -> [String: Any] {
        let id = jobs.count
        let host = JSON.string(current?.conn ?? [:], "host")
        lastStorage = storage
        // The core's job fields (Device.cpp jobs_json); states queued → progress → completed.
        jobs.append(["id": id, "host": host, "file": filename, "size": 0, "status": "Queued", "error": "", "state": "queued", "progress": 0])
        for step in 1...6 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15 * Double(step)) { [self] in
                guard let i = jobs.firstIndex(where: { JSON.int($0, "id") == id }) else { return }
                jobs[i]["state"] = step == 6 ? "completed" : "progress"
                jobs[i]["status"] = step == 6 ? "Completed" : "Uploading"
                jobs[i]["progress"] = step == 6 ? 100 : step * 18
                if step == 6, action == "print" { printing = (filename, Date()) }
                emit(EventKind.uploadQueue, ["jobs": jobs, "id": id])
            }
        }
        emit(EventKind.uploadQueue, ["jobs": jobs, "id": id])
        return ["status": "Scheduling upload to `\(host)`. See Window -> Print Host Upload Queue"]
    }

    private func models(_ vendor: String) -> [String: Any] {
        let v = vendorData.first { JSON.string($0, "id") == vendor }
        return ["models": (v?["models"] as? [[String: Any]] ?? []).map { m in
            let id = JSON.string(m, "id")
            return ["id": id, "name": JSON.string(m, "name"), "family": JSON.string(m, "family"),
                    "technology": JSON.string(m, "technology"),
                    "nozzles": (m["nozzles"] as? [String] ?? []).map { n in
                        ["diameter": n, "enabled": enabled.contains("\(vendor)|\(id)|\(n)")] as [String: Any]
                    }] as [String: Any]
        }]
    }

    private func hostTypes() -> [[String: Any]] {
        let o = schema()["host_type"] ?? [:]
        let ids = o["enum_values"] as? [String] ?? [], labels = o["enum_labels"] as? [String] ?? []
        return ids.enumerated().map { i, id in
            ["id": id, "label": i < labels.count ? labels[i] : id, "fields": fields(for: id),
             "can_start_print": true, "can_groups": false, "can_storage": false]
        }
    }

    /// Which connection fields a host type shows (the shape of PhysicalPrinterDialog::update).
    private func fields(for type: String) -> [String] {
        switch type {
        case "prusaconnect", "obico", "simplyprint", "3dprinteros": return ["print_host", "printhost_apikey"]
        case "prusalink": return ["print_host", "printhost_authorization_type", "printhost_apikey", "printhost_user", "printhost_password"]
        case "flashair", "mks", "esp3d": return ["print_host"]
        default: return ["print_host", "print_host_webui", "printhost_apikey", "printhost_cafile"]
        }
    }

    /// The core's dialog state shape (PhysicalPrinter.cpp dialog_state): fields with shown /
    /// enabled / kind ("choice" set by index, "text", "password", "check") and options.
    private func dialogState() -> [String: Any] {
        let values = editedConnection["values"] as? [String: Any] ?? [:]
        let sch = schema()
        let typeIds = sch["host_type"]?["enum_values"] as? [String] ?? []
        let typeIndex = (values["host_type"] as? Int) ?? typeIds.firstIndex(of: "moonraker") ?? 0
        let type = typeIndex < typeIds.count ? typeIds[typeIndex] : "moonraker"
        let shown = Set(fields(for: type))
        let all = ["host_type", "print_host", "print_host_webui", "printhost_authorization_type", "printhost_apikey",
                   "printhost_user", "printhost_password", "printhost_cafile"]
        let fields: [[String: Any]] = all.map { k in
            let o = sch[k] ?? [:]
            var f: [String: Any] = ["key": k, "label": JSON.string(o, "label", k), "tooltip": JSON.string(o, "tooltip"),
                                    "shown": k == "host_type" || shown.contains(k), "enabled": true,
                                    "kind": k == "printhost_password" ? "password" : "text"]
            if let labels = o["enum_labels"] as? [String] {
                f["kind"] = "choice"
                f["options"] = labels
                f["value"] = k == "host_type" ? typeIndex : ((values[k] as? Int) ?? 0)
            } else {
                f["value"] = values[k] ?? ""
            }
            return f
        }
        return ["title": "Physical Printer", "name": dialog["name"] ?? "", "fields": fields]
    }

    /// The core's list: the selected preset first when it has a host, then other presets with one.
    private func physicalList() -> [String: Any] {
        let selected = presets.selected()
        let others = presets.all().filter { $0 != selected && presets.isUser($0) && !JSON.string(saved[$0] ?? [:], "host").isEmpty }
        let names = (current == nil ? [] : [selected]) + others
        return ["printers": names.map { n in
            let c = n == selected ? editedConnection : saved[n] ?? [:]
            return ["name": n, "host_type": c["host_type"] ?? "", "host": c["host"] ?? "", "presets": [n],
                    "preset": true, "selected": n == selected] as [String: Any]
        }]
    }
}

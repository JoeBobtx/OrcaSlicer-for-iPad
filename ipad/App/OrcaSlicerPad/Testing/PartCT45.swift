import SwiftUI

/// T45 (2.5.1 PrintHostSendDialog / send_gcode_legacy), on the local mock hosts only (base 17125, never the LAN):
/// - t45-send: the send dialog over OctoPrint (127.0.0.1:17126). The file name "t45-send.txt" makes the core ask the
///   suffix warning (caption "OrcaSlicer", 'Upload filename doesn't end with ".gcode". Do you wish to continue?', Yes
///   5103 / No 5104): No keeps the dialog open with nothing queued; asked again, Yes closes it and queues the upload.
///   Then PrusaConnect (127.0.0.1:17127, the PrusaLink mock) with "Start printing after upload": the core asks "Is the
///   printer ready? ..." (caption "Upload and Print", OK 5100 / Cancel 5101); Cancel closes the dialog with nothing
///   queued and no error. Own state: a sliced plate; the printer's host_type / print_host are put back.
extension ScriptedFlow {
    static let t45Steps = ["t45-send", "t45-creality", "t45-vendor"]

    static func partCT45(_ vc: MainViewController) async {
        await partCT45Send(vc)
        await partCT45Creality(vc)
        await partCT45Vendor(vc)
    }

    static func partCT45Send(_ vc: MainViewController) async {
        let app = vc.app, step = "t45-send"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the send questions are the core's") }
        func topAlert() -> UIAlertController? { var p = vc.view.window?.rootViewController?.presentedViewController
            while let n = p?.presentedViewController { p = n }; return p as? UIAlertController }
        var notes: [String] = []

        // Own state: nothing left open, a sliced plate.
        vc.win.gizmo = nil
        for _ in 0..<3 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        vc.win.tab = .prepare
        if app.objects.isEmpty {
            let doc = FileManager.default.temporaryDirectory.appendingPathComponent("t45-cube.stl")
            try? cube20STL().write(to: doc, atomically: true, encoding: .utf8)
            _ = await app.importFiles([doc]); _ = await wait(10) { !app.objects.isEmpty }
            for _ in 0..<2 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        }
        if !app.plateSliced { app.slicePlate(); _ = await wait(240) { app.slice == .done } }
        notes.append("objects \(app.objects.count) sliced \(app.plateSliced)")

        let vals = (await app.run(Cmd.configGet, ["type": "printer"]))?["values"] as? [String: Any] ?? [:]
        let oldType = JSON.string(vals, "host_type", "octoprint"), oldHost = JSON.string(vals, "print_host")
        func host(_ type: String, _ h: String) async {
            _ = await app.run(Cmd.configSet, ["type": "printer", "key": "host_type", "value": type])
            _ = await app.run(Cmd.configSet, ["type": "printer", "key": "print_host", "value": h])
        }
        /// Opens the dialog and waits for printhost.send_prepare's event.
        func open() async -> Bool {
            SendDialogView.drawn = [:]
            vc.showSheet(SendDialogView(), id: "sendDialog")
            return await wait(30) { !JSON.string(SendDialogView.drawn, "filename").isEmpty || !JSON.string(SendDialogView.drawn, "error").isEmpty }
        }
        /// Taps Upload and waits for the core's question; returns (caption, text, button ids).
        func confirmAsked() async -> (String, String, [Int])? {
            try? await Task.sleep(for: .milliseconds(300))   // the probe carries the new file name
            guard FlowTargets.shared.activate("send-confirm") else { return nil }
            guard await wait(15, { topAlert() != nil && !app.questions.isEmpty }) else { return nil }
            let q = app.questions.first ?? [:]
            return (topAlert()?.title ?? "", topAlert()?.message ?? "", JSON.array(q, "buttons").map { JSON.int($0, "id") })
        }
        func label(_ id: Int) -> String {
            JSON.array(app.questions.first ?? [:], "buttons").first { JSON.int($0, "id") == id }.map { JSON.string($0, "label") } ?? ""
        }
        func dialogUp() -> Bool { JSON.bool(SendDialogView.drawn, "open") }

        // (1) OctoPrint: a .txt name, answered No: the dialog stays open, nothing queued.
        await host("octoprint", "127.0.0.1:17126")
        let jobs0 = app.uploads.count
        let prepared = await open()
        let defName = JSON.string(SendDialogView.drawn, "filename")
        notes.append("prepared \(prepared) '\(defName)' error '\(JSON.string(SendDialogView.drawn, "error"))'")
        SendDialogView.flowFilename?.wrappedValue = "t45-send.txt"
        let q1 = await confirmAsked()
        let suffixText = "Upload filename doesn't end with \".gcode\". Do you wish to continue?"
        let askedOK = q1?.0 == "OrcaSlicer" && q1?.1 == suffixText && q1?.2 == [5103, 5104]
        vc.answerShownQuestion(label(5104))
        _ = await wait(10) { JSON.string(SendDialogView.drawn, "outcome") == "keepOpen" }
        _ = await wait(3) { topAlert() == nil }
        try? await Task.sleep(for: .seconds(1))
        let keptOpen = JSON.string(SendDialogView.drawn, "outcome") == "keepOpen" && dialogUp() && app.uploads.count == jobs0
        notes.append("suffix asked '\(q1?.0 ?? "-")' '\(q1?.1 ?? "-")' \(q1?.2 ?? []) -> No: open \(dialogUp()) jobs \(app.uploads.count - jobs0)")

        // (2) Asked again, Yes: the dialog closes and the upload is queued (to the mock host).
        SendDialogView.drawn["outcome"] = nil
        let q2 = await confirmAsked()
        vc.answerShownQuestion(label(5103))
        _ = await wait(10) { JSON.string(SendDialogView.drawn, "outcome") == "queued" }
        let closed = await wait(5) { !dialogUp() && vc.presentedViewController == nil }
        let queued = await wait(15) { app.uploads.count > jobs0 }
        let yesOK = q2?.2 == [5103, 5104] && closed && queued
        notes.append("again \(q2?.2 ?? []) -> Yes: closed \(closed) queued \(queued) (\(app.uploads.last.map { JSON.string($0, "file") } ?? "-"))")

        // (3) PrusaConnect, Upload and Print: the ready check, Cancel: closed, nothing queued, no error.
        await host("prusaconnect", "127.0.0.1:17127")
        _ = await wait(15) { app.uploads.allSatisfy { ["completed", "error", "cancelled"].contains(JSON.string($0, "state")) } }
        let jobs1 = app.uploads.count; app.alert = nil
        let prepared2 = await open()
        let canPrint = JSON.bool(SendDialogView.drawn, "can_start_print")
        SendDialogView.flowStartPrint?.wrappedValue = true
        let q3 = await confirmAsked()
        let readyOK = q3?.0 == "Upload and Print" && q3?.1 == "Is the printer ready? Is the print sheet in place, empty and clean?" && q3?.2 == [5100, 5101]
        vc.answerShownQuestion(label(5101))
        _ = await wait(10) { JSON.string(SendDialogView.drawn, "outcome") == "cancelled" }
        let closed2 = await wait(5) { !dialogUp() && vc.presentedViewController == nil }
        try? await Task.sleep(for: .seconds(1))
        let cancelOK = closed2 && app.uploads.count == jobs1 && app.alert == nil
        notes.append("prusaconnect prepared \(prepared2) start print \(canPrint); asked '\(q3?.0 ?? "-")' '\(q3?.1 ?? "-")' \(q3?.2 ?? []) -> Cancel: closed \(closed2) jobs \(app.uploads.count - jobs1) alert \(app.alert?.message.prefix(60) ?? "none")")

        for _ in 0..<2 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        await host(oldType, oldHost)
        check(step, prepared && defName.hasSuffix(".gcode") && askedOK && keptOpen && yesOK && prepared2 && canPrint && readyOK && cancelOK,
              notes.joined(separator: "; "))
    }

    /// t45-creality: host type CrealityPrint in the physical printer dialog shows "Browse ..."; the Creality dialog
    /// (2.5.1 CrealityDiscoveryDialog) draws the core's texts (title, Model/Hostname/IP, Scan/Use Selected/Cancel) and
    /// the printhost_browse rows with the preselected row; Scan runs browse again (a stand-in here: the real scan would
    /// query the LAN) and clears the rows; Use Selected is off with no row; a tapped row + Use Selected =
    /// printhost.pick {host}, which sets print_host. The printer's host_type / print_host are put back.
    static func partCT45Creality(_ vc: MainViewController) async {
        let app = vc.app, step = "t45-creality"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: Browse is the core's") }
        func topAlert() -> UIAlertController? { var p = vc.view.window?.rootViewController?.presentedViewController
            while let n = p?.presentedViewController { p = n }; return p as? UIAlertController }
        var notes: [String] = []
        for _ in 0..<3 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        let vals = (await app.run(Cmd.configGet, ["type": "printer"]))?["values"] as? [String: Any] ?? [:]
        let oldType = JSON.string(vals, "host_type", "octoprint"), oldHost = JSON.string(vals, "print_host")

        // The physical printer dialog with host type CrealityPrint: Browse is shown.
        PhysicalPrinterView.drawnButtons = [:]
        vc.showSheet(PhysicalPrinterView(), id: "physicalPrinter")
        _ = await wait(5) { !PhysicalPrinterView.drawnButtons.isEmpty }
        // host_type is a Choice: printhost.set takes the option's index (as the view's picker and t15).
        let dialog = await app.run(Cmd.printhostDialog) ?? [:]
        let options = ((dialog["fields"] as? [[String: Any]] ?? []).first { JSON.string($0, "key") == "host_type" })?["options"] as? [String] ?? []
        let ci = options.firstIndex { $0.localizedCaseInsensitiveContains("Creality") } ?? -1
        let typed = ci < 0 ? [:] : await app.run(Cmd.printhostSet, ["key": "host_type", "value": ci]) ?? [:]
        if ci >= 0 { app.hostDialog = typed }
        notes.append("CrealityPrint option \(ci) of \(options.count)")
        let browseBtn = (typed["buttons"] as? [String: Any])?["browse"] as? [String: Any] ?? [:]
        notes.append("browse shown \(JSON.bool(browseBtn, "shown")) '\(JSON.string(browseBtn, "label"))'")

        // The Creality dialog with printhost.browse's texts (commands.md) and a stand-in scan.
        let texts: [String: Any] = ["kind": "creality", "title": "Detect Creality K-series printer", "columns": ["Model", "Hostname", "IP"],
            "status": "Scanning the LAN for K-series printers... this takes a few seconds.", "scan": "Scan", "ok": "Use Selected", "cancel": "Cancel"]
        var scans = 0, picked: [String: Any]?
        CrealityDiscoveryView.drawn = [:]
        app.hostBrowse = nil
        vc.showSheet(CrealityDiscoveryView(texts: texts, browse: { scans += 1; return texts },
                                           picked: { row in Task { picked = await app.run(Cmd.printhostPick, ["host": JSON.string(row, "host")]) ?? [:] } }),
                     id: "crealityDiscovery")
        _ = await wait(5) { JSON.bool(CrealityDiscoveryView.drawn, "open") }
        let d0 = CrealityDiscoveryView.drawn
        let found: [String: Any] = ["kind": "creality", "done": true, "selected": 0,
            "status": "Found 2 Creality printer(s). Select one and click Use Selected.",
            "printers": [["host": "http://127.0.0.1", "columns": ["K2 Plus", "K2-1A2B", "127.0.0.1"]],
                         ["host": "http://127.0.0.2", "columns": ["K1 Max", "K2-3C4D", "127.0.0.2"]]]]
        app.hostBrowse = found
        _ = await wait(3) { (CrealityDiscoveryView.drawn["rows"] as? [[String]])?.count == 2 }
        let d1 = CrealityDiscoveryView.drawn
        let textsOK = JSON.string(d0, "title") == "Detect Creality K-series printer" && JSON.string(d0, "status").hasPrefix("Scanning the LAN")
            && (d0["buttons"] as? [String]) == ["Scan", "Use Selected", "Cancel"] && !JSON.bool(d0, "use_enabled")
        let rowsOK = (d1["rows"] as? [[String]])?.first == ["K2 Plus", "K2-1A2B", "127.0.0.1"] && JSON.int(d1, "selected", -1) == 0
            && JSON.bool(d1, "use_enabled") && JSON.string(d1, "status").hasPrefix("Found 2")
        notes.append("texts \(textsOK) rows \(rowsOK) (\((d1["rows"] as? [[String]])?.count ?? 0), selected \(JSON.int(d1, "selected", -1)))")

        // Scan: browse again, rows cleared, Use Selected off; the new rows with nothing preselected.
        _ = FlowTargets.shared.activate("creality-scan")
        _ = await wait(3) { scans == 1 }
        let d2 = CrealityDiscoveryView.drawn
        let scanOK = scans == 1 && (d2["rows"] as? [[String]])?.isEmpty == true && !JSON.bool(d2, "use_enabled")
        var again = found; again["selected"] = -1
        app.hostBrowse = again
        _ = await wait(3) { (CrealityDiscoveryView.drawn["rows"] as? [[String]])?.count == 2 }
        let offOK = !JSON.bool(CrealityDiscoveryView.drawn, "use_enabled")
        try? await Task.sleep(for: .milliseconds(300))
        _ = FlowTargets.shared.activate("creality-row-1")
        _ = await wait(2) { JSON.bool(CrealityDiscoveryView.drawn, "use_enabled") }
        try? await Task.sleep(for: .milliseconds(300))
        _ = FlowTargets.shared.activate("creality-use")
        _ = await wait(8) { picked != nil }
        let closed = await wait(3) { !JSON.bool(CrealityDiscoveryView.drawn, "open") }
        let host = (picked?["fields"] as? [[String: Any]])?.first { JSON.string($0, "key") == "print_host" }.map { JSON.string($0, "value") } ?? ""
        let cfg = (await app.run(Cmd.configGet, ["type": "printer"]))?["values"] as? [String: Any] ?? [:]
        let pickOK = JSON.string(CrealityDiscoveryView.drawn, "picked") == "http://127.0.0.2" && closed
            && (host == "http://127.0.0.2" || JSON.string(cfg, "print_host") == "http://127.0.0.2")
        notes.append("scan \(scanOK) (\(scans)) none picked: Use off \(offOK); row 1 + Use: picked \(JSON.string(CrealityDiscoveryView.drawn, "picked")) closed \(closed) field '\(host)' config '\(JSON.string(cfg, "print_host"))'")

        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        _ = await app.run(Cmd.printhostClose)
        _ = await app.run(Cmd.configSet, ["type": "printer", "key": "print_host", "value": oldHost])
        _ = await app.run(Cmd.configSet, ["type": "printer", "key": "host_type", "value": oldType])
        check(step, JSON.bool(browseBtn, "shown") && textsOK && rowsOK && scanOK && offOK && pickOK, notes.joined(separator: "; "))
    }

    /// t45-vendor (Requests pc-core-60/61; 2.5.1 Elegoo / CrealityPrint / Flashforge send dialogs): the dialog over a
    /// stand-in send_prepare reply and `printhost_send` event in the contract's shape (events.md `printhost_send.extras`;
    /// a real one would read a printer on the LAN). CrealityPrint: `reading` shows until the event; the Ext lock (a row on
    /// an Ext slot disables the others, a CFS slot enables them all); `status` alone (no rows, Upload enabled); `notice`
    /// in place of the rows; the answers go out as `extras` {self_test, selected}. Elegoo: no Upload and Print button or
    /// toggle, only its check box; the bed-side warning only with the check box on and the side's warn flag. Flashforge:
    /// IFS on from `ifs` with its rows; `no_filaments` in place of the rows.
    static func partCT45Vendor(_ vc: MainViewController) async {
        let app = vc.app, step = "t45-vendor"
        guard want(step) else { return }
        var notes: [String] = []
        vc.win.gizmo = nil
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        func dialogUp() -> Bool { JSON.bool(SendDialogView.drawn, "open") }
        func d(_ k: String) -> Bool { JSON.bool(SendDialogView.drawn, k) }
        func extras() -> [String: Any] { SendDialogView.drawn["extras"] as? [String: Any] ?? [:] }
        /// Opens the dialog on a stand-in reply; `event` arrives after `reading` was drawn (or at once).
        func open(_ extras: [String: Any], reading: String = "") async -> (readingShown: Bool, ready: Bool) {
            if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
            SendDialogView.drawn = [:]
            app.sendPrepareStandIn = reading.isEmpty ? ["started": true] : ["started": true, "reading": reading]
            vc.showSheet(SendDialogView(), id: "sendDialog")
            _ = await wait(10) { app.sendPrepareStandIn == nil }   // prepareSend took the reply (and cleared sendPrepared)
            let shown = reading.isEmpty ? false : await wait(10) { d("reading") }
            app.sendPrepared = ["plate": 0, "title": "Send G-code to printer host", "filename": "t45-vendor.gcode",
                                "valid_suffix": ".gcode", "upload": "Upload", "cancel": "Cancel", "extras": extras]
            let ready = await wait(10) { JSON.string(SendDialogView.drawn, "filename") == "t45-vendor.gcode" }
            try? await Task.sleep(for: .milliseconds(400))
            return (shown, ready)
        }

        // CrealityPrint, multi-colour with an Ext slot.
        let slots: [[String: Any]] = [
            ["label": "1A - PLA", "color": "#FF0000", "ext": false, "tool_id": "T1A", "type": "PLA", "box_id": 1, "material_id": 1],
            ["label": "1B - PETG", "color": "#00FF00", "ext": false, "tool_id": "T1B", "type": "PETG", "box_id": 1, "material_id": 2],
            ["label": "Ext - PLA", "color": "#FFFFFF", "ext": true, "tool_id": "T0A", "type": "PLA", "box_id": 0, "material_id": 0]]
        let creality: [String: Any] = ["title": "Printer: K2 Plus", "self_test": false, "self_test_label": "Calibrate before printing",
            "mapping_label": "Filament Mapping:", "slots": slots, "ext_lock": true,
            "filaments": [["label": "1 (PLA)", "color": "#FF0000", "selected": 0, "enabled": true],
                          ["label": "2 (PETG)", "color": "#00FF00", "selected": 1, "enabled": true]]]
        let reading = "Reading the printer's filament slots..."
        let c1 = await open(["creality": creality], reading: reading)
        let readingGone = await wait(3) { !d("reading") }
        let rowsDrawn = await wait(5) { d("row_0") && d("row_1") }
        let enabled0 = SendDialogView.drawn["enabled"] as? [Bool] ?? []
        SendDialogView.flowVendor?.wrappedValue.pick(row: 1, slot: 2)
        _ = await wait(3) { (SendDialogView.drawn["enabled"] as? [Bool]) == [false, true] }
        let enabledExt = SendDialogView.drawn["enabled"] as? [Bool] ?? []
        let extSent = extras()["selected"] as? [Int] ?? []
        SendDialogView.flowVendor?.wrappedValue.pick(row: 1, slot: 1)
        _ = await wait(3) { (SendDialogView.drawn["enabled"] as? [Bool]) == [true, true] }
        let enabledCFS = SendDialogView.drawn["enabled"] as? [Bool] ?? []
        let lockOK = c1.readingShown && c1.ready && readingGone && rowsDrawn && enabled0 == [true, true] && enabledExt == [false, true]
            && extSent == [0, 2] && enabledCFS == [true, true] && extras()["selected"] as? [Int] == [0, 1]
            && extras()["self_test"] as? Bool == false && JSON.string(SendDialogView.drawn, "vendor") == "creality"
        notes.append("creality reading \(c1.readingShown)->gone \(readingGone) rows \(rowsDrawn) enabled \(enabled0) ext \(enabledExt) sent \(extSent) cfs \(enabledCFS) extras \(extras())")

        let status = "Could not connect to the printer. Check that it is on, then reopen this dialog."
        let c2 = await open(["creality": ["status": status]])
        let statusOK = c2.ready && d("creality_status") && !d("row_0") && extras().isEmpty
            && JSON.string(SendDialogView.drawn, "error").isEmpty && !JSON.bool(SendDialogView.drawn, "sending")
        notes.append("status drawn \(d("creality_status")) rows \(d("row_0")) extras \(extras())")

        var noticed = creality; noticed["slots"] = [[String: Any]](); noticed["filaments"] = [[String: Any]](); noticed["ext_lock"] = nil
        noticed["notice"] = "The printer reports no CFS connected, so the print will use the external spool."
        let c3 = await open(["creality": noticed])
        let noticeOK = c3.ready && d("creality_notice") && !d("row_0")
        notes.append("notice drawn \(d("creality_notice")) rows \(d("row_0"))")

        // Elegoo: no top-level upload_print -> no Upload and Print toggle; the warning follows the check box and the side.
        let elegoo: [String: Any] = ["upload_print": false, "upload_print_label": "Upload and Print", "time_lapse": false,
            "time_lapse_label": "Time-lapse", "leveling": false, "leveling_label": "Heated Bed Leveling", "side_b": false,
            "side_a_label": "Textured Build Plate (Side A)", "side_b_label": "Smooth Build Plate (Side B)", "app_side_b": false,
            "warn_a": false, "warn_b": true,
            "warning": "The selected bed type does not match the file. Please confirm before starting the print."]
        let e1 = await open(["elegoo": elegoo])
        let noButton = !JSON.bool(SendDialogView.drawn, "can_start_print") && JSON.string(SendDialogView.drawn, "confirm") == "Upload"
        let warnOff = !d("elegoo_warning")
        SendDialogView.flowVendor?.wrappedValue.uploadPrint = true
        try? await Task.sleep(for: .milliseconds(500))
        let warnSideA = d("elegoo_warning")
        SendDialogView.flowVendor?.wrappedValue.sideB = true
        let warnSideB = await wait(3) { d("elegoo_warning") }
        let ex = extras()
        let elegooOK = e1.ready && noButton && warnOff && !warnSideA && warnSideB && ex["upload_print"] as? Bool == true
            && ex["side_b"] as? Bool == true && ex["time_lapse"] as? Bool == false
        notes.append("elegoo button \(noButton) warn off \(warnOff) sideA \(warnSideA) sideB \(warnSideB) extras \(ex)")

        // Flashforge: IFS on from `ifs`, its rows; `no_filaments` in place of the rows.
        let ff: [String: Any] = ["leveling": true, "leveling_label": "Leveling before print", "time_lapse": false,
            "time_lapse_label": "Time-lapse", "ifs": true, "manual_filament_change": false, "ifs_enabled": true, "ifs_label": "Enable IFS",
            "status": "Detected 4 IFS slots on printer.",
            "slots": [["id": 1, "has": true, "material": "PLA", "color": "#FF0000"], ["id": 2, "has": false, "material": "", "color": "#000000"]],
            "filaments": [["id": 0, "color": "#FF0000", "type": "PLA", "candidates": [1], "selected": 1]]]
        let f1 = await open(["flashforge": ff])
        let ffRows = await wait(5) { d("row_0") }
        let fx = extras()
        var ffNone = ff; ffNone["filaments"] = [[String: Any]]()
        ffNone["no_filaments"] = "Slice the plate first to get project material information."
        let f2 = await open(["flashforge": ffNone])
        let noneOK = f2.ready && d("flashforge_no_filaments") && !d("row_0")
        let ffOK = f1.ready && ffRows && fx["ifs"] as? Bool == true && fx["selected"] as? [Int] == [1] && fx["leveling"] as? Bool == true && noneOK
        notes.append("flashforge rows \(ffRows) extras \(fx); no filaments \(noneOK)")

        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        _ = dialogUp()
        check(step, lockOK && statusOK && noticeOK && elegooOK && ffOK,
              "lock \(lockOK) status \(statusOK) notice \(noticeOK) elegoo \(elegooOK) flashforge \(ffOK); " + notes.joined(separator: "; "))
    }
}

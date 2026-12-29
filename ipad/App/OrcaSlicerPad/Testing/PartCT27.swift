import SwiftUI
import UIKit
import WebKit

/// T27, T24 and T57 (2.5.1 PrinterWebView, PhysicalPrinterDialog, PrintHostSendDialog), on the local mock hosts only
/// (Scripts/mock-hosts, base 17125; the web view itself refuses every other address in a test):
/// - device-web: the Device tab shows the printer's own page, its requests carry the API key, a link that wants a new
///   window goes to the browser, the page stays over a tab change; Reload and F5 load it again.
/// - device-web-error: a printer that does not answer: the message with Reload, and the page after the printer is back.
/// - device-web-none: no address: the connection text of missing_connection.html; a Bambu printer: no web page.
/// - device-web-elegoo: ElegooLink's page asks for a file: the picker, and the picked file's path back in the page.
/// - t24-fields: greyed and shown fields of every host type as the core says, the CA hint, "Refresh ..." of the ports.
/// - t57-connection: the name's checks, the PrusaLink login kinds, the Flashforge serial number, Cancel saves nothing.
/// - t57-lookup: the found printers' list ("Browse ..."), with two stand-in rows.
/// - t57-send: a folder in the file name, "Switch to Device tab", the group and the storage lists, all remembered.
extension ScriptedFlow {
    static let t27Steps = ["device-web", "device-web-error", "device-web-none", "device-web-elegoo", "t24-fields",
                           "t57-connection", "t57-lookup", "t57-send"]

    static func partCT27(_ vc: MainViewController) async {
        let app = vc.app
        guard !app.engine.isMock else {
            for s in t27Steps where want(s) { check(s, true, "mock engine: the printer's page and dialogs are the core's") }
            return
        }
        func topAlert() -> UIAlertController? { vc.topPresenter as? UIAlertController }
        // Own state: nothing left open; the printer's connection is put back at the end.
        vc.win.gizmo = nil
        for _ in 0..<3 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        vc.win.tab = .prepare
        let keys = ["host_type", "print_host", "print_host_webui", "printhost_apikey"]
        let vals = (await app.run(Cmd.configGet, ["type": "printer"]))?["values"] as? [String: Any] ?? [:]
        // host "" first: never the old address together with a new type
        func connect(_ type: String, _ host: String, _ key: String, _ ui: String) async {
            for (k, v) in [("print_host", ""), ("host_type", type), ("print_host_webui", ui), ("printhost_apikey", key), ("print_host", host)] {
                _ = await app.run(Cmd.configSet, ["type": "printer", "key": k, "value": v])
            }
            await app.refreshPrintActions()
        }
        await partCT27Web(vc, connect)
        await partCT24Fields(vc)
        await partCT57Connection(vc, connect)
        await partCT57Lookup(vc)
        await partCT57Send(vc, connect)
        vc.win.tab = .prepare
        _ = await app.run(Cmd.configSet, ["type": "printer", "key": "print_host", "value": ""])
        for k in keys where k != "print_host" { _ = await app.run(Cmd.configSet, ["type": "printer", "key": k, "value": JSON.string(vals, k)]) }
        _ = await app.run(Cmd.configSet, ["type": "printer", "key": "print_host", "value": JSON.string(vals, "print_host")])
        await app.refreshPrintActions()
    }

    // MARK: T27, the printer's page

    static func partCT27Web(_ vc: MainViewController, _ connect: (String, String, String, String) async -> Void) async {
        let app = vc.app, m = vc.win.printerPage
        let mock = "127.0.0.1:17125"
        func shown(_ id: String) -> Bool { vc.view.window.map { FlowTargets.shared.isDrawn(id, in: $0) } ?? false }
        func js(_ s: String) async -> String { await withCheckedContinuation { c in
            guard let w = m.web else { return c.resume(returning: "no page") }
            w.evaluateJavaScript(s) { r, e in c.resume(returning: r.map { "\($0)" } ?? e.map { "error \($0.localizedDescription)" } ?? "") }
        } }
        func until(_ s: String, _ v: String) async -> Bool {
            for _ in 0..<40 { if await js(s) == v { return true }; try? await Task.sleep(for: .milliseconds(150)) }
            return false
        }
        #if DEBUG
        let old = CloudModel.testSuppressBrowser
        CloudModel.testSuppressBrowser = true
        defer { CloudModel.testSuppressBrowser = old }
        #endif

        if want("device-web") {
            await connect("moonraker", mock, "t27-key", "")
            let before = m.loads
            vc.win.tab = .device
            let loaded = await wait(20) { m.phase == .loaded && m.web?.window != nil }
            let title = await until("document.querySelector('h1').textContent", "Mock printer: moonraker")
            let key = await until("document.getElementById('key').textContent", "t27-key")
            await both(vc, "device-web")
            _ = await js("document.getElementById('out').click(); 1")
            let link = await wait(5) { m.lastOpened?.absoluteString == "https://example.com/help" } && m.web?.url?.host == "127.0.0.1"
            _ = await js("document.getElementById('note').value = 'kept'; 1")
            vc.win.tab = .prepare
            _ = await wait(3) { m.web?.window == nil }
            vc.win.tab = .device
            _ = await wait(5) { m.web?.window != nil }
            let once = m.loads - before
            let note = "document.getElementById('note').value"
            let kept = await js(note) == "kept"
            let tapped = FlowTargets.shared.activate("device-reload")
            let reloaded = await until(note, "") && m.loads == before + once + 1
            _ = await wait(10) { m.phase == .loaded }
            _ = await js("document.getElementById('note').value = 'kept'; 1")
            let f5 = vc.routeKey(keyCode: .keyboardF5, chars: UIKeyCommand.f5, mods: [])
            let byKey = await until(note, "") && m.loads == before + once + 2
            // The key only goes to the printer: a page of another host gets no script at all.
            var other = m.page; other.url = ""
            // "Device UI" wins over the host address
            await connect("moonraker", mock, "", "http://\(mock)/ui")
            let ui = await wait(20) { m.web?.url?.path == "/ui" && m.phase == .loaded }
            let noKey = await until("document.getElementById('key').textContent", "none")
            vc.win.tab = .prepare
            _ = await wait(3) { m.web?.window == nil }
            let f5Off = vc.reloadsDevicePage(keyCode: .keyboardF5, chars: UIKeyCommand.f5, mods: [])
            check("device-web", loaded && title && key && link && once == 1 && kept && tapped && reloaded && f5 && byKey && ui && noKey
                    && PrinterPageModel.keyScript(other) == nil && !f5Off,
                  "loaded \(loaded) page \(title) key \(key) link to the browser \(link) loads \(once) kept over a tab change \(kept); Reload \(tapped) \(reloaded) "
                  + "F5 \(f5) \(byKey), off the tab \(f5Off); Device UI \(ui) without a key \(noKey)")
        }

        if want("device-web-error") {
            await connect("moonraker", "127.0.0.1:17199", "", "")
            vc.win.tab = .device
            let failed = await wait(20) { if case .failed = m.phase { return shown("device-error-reload") }; return false }
            var why = ""; if case .failed(let t) = m.phase { why = t }
            await both(vc, "device-web-error")
            // the same address again (another tab and back): asked again
            let n = m.loads
            vc.win.tab = .prepare
            _ = await wait(3) { !shown("device-error-reload") }
            vc.win.tab = .device
            let again = await wait(10) { m.loads > n }
            _ = await wait(10) { if case .failed = m.phase { return true }; return false }
            await connect("moonraker", mock, "", "")
            let back = await wait(20) { m.phase == .loaded && !shown("device-error-reload") }
            check("device-web-error", failed && !why.isEmpty && again && back, "message '\(why)' shown \(failed); asked again on return \(again); the page after the printer is back \(back)")
        }

        if want("device-web-none") {
            await connect("moonraker", "", "", "")
            vc.win.tab = .device
            let none = await wait(8) { shown("device-add") && m.web == nil }
            let text = app.devicePage.noMessage
            await screen("device-web-none")
            // A Bambu printer without "View print host webui in Device tab": the plug-in's page is not on iPad.
            let models = (try? await app.engine.call(Cmd.vendorsModels, ["vendor": "BBL"]))?["models"] as? [[String: Any]] ?? []
            let model = models.first { JSON.string($0, "name") == "Bambu Lab A1 mini" } ?? models.first ?? [:]
            func enable(_ on: Bool) async {
                _ = try? await app.engine.call(Cmd.vendorsSetEnabled, ["vendor": "BBL", "model": JSON.string(model, "id"), "nozzle": "0.4", "enabled": on])
                _ = await app.run(Cmd.vendorsApply)
            }
            var bambu = "no Bambu printer in the profiles \(models.count)", bambuOK = false
            let base = app.printer?.name ?? ""
            await enable(true)
            await app.refreshPresets()
            if let b = app.printerList.map(\.name).first(where: { $0.hasPrefix("Bambu Lab") }) {
                await app.switchPreset(type: "printer", name: b)
                await app.refreshPrintActions()
                let note = await wait(8) { app.devicePage.bblTab && shown("device-bambu") && m.web == nil }
                await screen("device-web-bambu")
                // PresetBundle::use_bbl_device_tab: third-party host software ticked and a Device UI address given
                _ = await app.run(Cmd.configSet, ["type": "printer", "key": "bbl_use_printhost", "value": "1"])
                await connect("octoprint", "127.0.0.1:17126", "", "http://127.0.0.1:17126")
                let page = await wait(20) { !app.devicePage.bblTab && m.phase == .loaded && !shown("device-bambu") }
                await connect("octoprint", "", "", "")
                _ = await app.run(Cmd.configSet, ["type": "printer", "key": "bbl_use_printhost", "value": "0"])
                bambuOK = note && page
                bambu = "\(b): note \(note), with 3rd-party host software and a Device UI address its page \(page)"
                await app.switchPreset(type: "printer", name: base)
            }
            await enable(false)
            await app.refreshPresets()
            check("device-web-none", none && text == "Please set up your printer connection to view the device." && bambuOK && app.printer?.name == base,
                  "no address: '\(text)' \(none); \(bambu)")
        }

        if want("device-web-elegoo") {
            await connect("elegoolink", mock, "", "http://\(mock)/ui")
            vc.win.tab = .device
            let loaded = await wait(20) { m.phase == .loaded && m.page.messages }
            _ = await until("document.querySelector('h1').textContent", "Mock printer: moonraker")
            func ask(_ id: String) async -> Bool {
                _ = await js("window.wx.postMessage(JSON.stringify({id: '\(id)', method: 'open_file_dialog', params: {filter: 'G-code (*.gcode)|*.gcode'}})); 1")
                return await wait(8) { vc.topPresenter is UIDocumentPickerViewController }
            }
            func close(_ f: (UIDocumentPickerViewController) -> Void) async {
                guard let p = vc.topPresenter as? UIDocumentPickerViewController else { return }
                f(p)
                p.presentingViewController?.dismiss(animated: false)
                _ = await wait(4) { !(vc.topPresenter is UIDocumentPickerViewController) }
            }
            let got = "document.getElementById('got').textContent"
            let asked = await ask("41")
            let types = m.lastPickTypes.map { $0.preferredFilenameExtension ?? $0.identifier }
            await close { m.documentPickerWasCancelled($0) }
            _ = await wait(3) { false }
            let canceled = await js(got)
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("t27-page.gcode")
            try? "G28\n".write(to: file, atomically: true, encoding: .utf8)
            let asked2 = await ask("42")
            await close { m.documentPicker($0, didPickDocumentsAt: [file]) }
            var answer = ""
            for _ in 0..<30 { answer = await js(got); if answer.contains("t27-page.gcode") { break }; try? await Task.sleep(for: .milliseconds(150)) }
            check("device-web-elegoo", loaded && asked && types == ["gcode"] && canceled.contains("41") && !canceled.contains("t27-page") && asked2 && answer.contains("42")
                    && answer.contains("t27-page.gcode"),
                  "page takes messages \(loaded); picker \(asked) for \(types); canceled '\(canceled.prefix(160))'; picked '\(answer.suffix(160))'")
            vc.win.tab = .prepare
        }
    }

    // MARK: T24 and T57, the connection dialog

    /// Opens the drawn dialog and gives its host types; nil when it does not come up.
    private static func openConnection(_ vc: MainViewController) async -> [String]? {
        PhysicalPrinterView.drawnState = [:]
        vc.showSheet(PhysicalPrinterView(), id: "physicalPrinter")
        guard await wait(8, { !PhysicalPrinterView.drawnState.isEmpty }) else { return nil }
        return connectionField("host_type")["options"] as? [String]
    }
    private static func closeConnection(_ vc: MainViewController) async {
        vc.topPresenter.dismiss(animated: false)
        _ = await wait(4) { vc.presentedViewController == nil }
        _ = await vc.app.run(Cmd.printhostClose)
    }
    private static func connectionFields() -> [[String: Any]] { PhysicalPrinterView.drawnState["fields"] as? [[String: Any]] ?? [] }
    private static func connectionField(_ key: String) -> [String: Any] { connectionFields().first { JSON.string($0, "key") == key } ?? [:] }
    /// printhost.set as the view's own editors do; its answer reaches the open view as a physical_printer event would.
    private static func setConnection(_ app: AppModel, _ key: String, _ value: Any) async {
        if let r = await app.run(Cmd.printhostSet, ["key": key, "value": value]) {
            app.hostDialog = r
            _ = await wait(3) { JSON.string(["v": "\(connectionField(key)["value"] ?? "")"], "v") == JSON.string(["v": "\(value)"], "v") || key == "name" }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
    /// The drawn text field of a setting: the one nearest to the middle of its row, as a neighbouring row's box can touch
    /// the frame (nil: not drawn or not a text field).
    private static func drawnText(_ vc: MainViewController, _ key: String) -> UITextField? {
        guard let w = vc.view.window, let f = FlowTargets.shared.frame("physical-\(key)", in: w) else { return nil }
        var best: (box: UITextField, off: CGFloat)?
        func find(_ v: UIView) {
            guard !v.isHidden, v.alpha > 0.01 else { return }   // the list keeps the cells of rows that went, hidden
            if let t = v as? UITextField {
                let r = t.convert(t.bounds, to: w), c = CGPoint(x: r.midX, y: r.midY), off = abs(c.y - f.midY)
                if f.insetBy(dx: -2, dy: -12).contains(c), off < best?.off ?? .infinity { best = (t, off) }
            }
            v.subviews.forEach(find)
        }
        find(w)
        return best?.box
    }

    static func partCT24Fields(_ vc: MainViewController) async {
        let app = vc.app, step = "t24-fields"
        guard want(step) else { return }
        func drawn(_ id: String) -> Bool { vc.view.window.map { FlowTargets.shared.isDrawn(id, in: $0) } ?? false }
        guard let types = await openConnection(vc) else { return check(step, false, "the dialog did not open") }
        var notes: [String] = [], wrong: [String] = [], greyed = 0, tips = 0, caTypes = 0
        let texts = ["print_host", "print_host_webui", "printhost_apikey", "printhost_user", "printhost_password", "flashforge_serial_number"]
        for (i, t) in types.enumerated() {
            await setConnection(app, "host_type", i)
            if i == 0 { await setConnection(app, "print_host", "127.0.0.1:17125") }   // the mock's address in every screenshot
            for f in connectionFields() {
                let key = JSON.string(f, "key"), on = JSON.bool(f, "shown", true)
                if !JSON.string(f, "tooltip").isEmpty { tips += 1 }
                if on, let w = vc.view.window { await FlowTargets.shared.reveal("physical-\(key)", in: w) } else { FlowTargets.shared.scrollIntoView("physical-\(key)") }
                _ = await wait(1.5) { drawn("physical-\(key)") == on }
                if drawn("physical-\(key)") != on { wrong.append("\(t) \(key) shown \(!on)") }
                guard on, texts.contains(key) else { continue }
                // The rows slide to their new places when the type changes: wait until the row's own box is there.
                let secret = key == "printhost_apikey" || key == "printhost_password"
                _ = await wait(3) { drawnText(vc, key).map { $0.isEnabled == JSON.bool(f, "enabled", true) && $0.isSecureTextEntry == secret } ?? false }
                guard let box = drawnText(vc, key) else { wrong.append("\(t) \(key) no box"); continue }
                if !JSON.bool(f, "enabled", true) { greyed += 1 }
                if box.isEnabled != JSON.bool(f, "enabled", true) { wrong.append("\(t) \(key) enabled \(box.isEnabled)") }
                if secret != box.isSecureTextEntry { wrong.append("\(t) \(key) hidden \(box.isSecureTextEntry)") }
            }
            let ca = connectionField("printhost_cafile")
            let hint = !ca.isEmpty && JSON.bool(ca, "shown", true)
            if hint { caTypes += 1; if let w = vc.view.window { await FlowTargets.shared.reveal("physical-ca-hint", in: w) } }
            _ = await wait(1.5) { drawn("physical-ca-hint") == hint }
            if drawn("physical-ca-hint") != hint { wrong.append("\(t) CA hint \(!hint)") }
        }
        notes.append("\(types.count) host types, greyed boxes \(greyed), tooltips \(tips), CA file on \(caTypes)")
        // "Refresh ..." asks the Repetier mock for its printers
        var ports: [String] = [], asked = false
        if let i = types.firstIndex(where: { $0.localizedCaseInsensitiveContains("repetier") }) {
            await setConnection(app, "host_type", i)
            await setConnection(app, "print_host", "127.0.0.1:17129")
            _ = await wait(3) { drawn("physical-port-refresh") }
            asked = FlowTargets.shared.activate("physical-port-refresh")
            _ = await wait(8) { (connectionField("printhost_port")["options"] as? [String] ?? []).contains("mock") }
            ports = connectionField("printhost_port")["options"] as? [String] ?? []
            await screen("t24-repetier")
        }
        await closeConnection(vc)
        notes.append("Repetier Refresh \(asked) ports \(ports)")
        check(step, !types.isEmpty && wrong.isEmpty && greyed > 0 && tips > 0 && asked && ports.contains("mock"),
              notes.joined(separator: "; ") + (wrong.isEmpty ? "" : "; wrong: \(wrong.prefix(6))"))
    }

    static func partCT57Connection(_ vc: MainViewController, _ connect: (String, String, String, String) async -> Void) async {
        let app = vc.app, step = "t57-connection"
        guard want(step) else { return }
        func drawn(_ id: String) -> Bool { vc.view.window.map { FlowTargets.shared.isDrawn(id, in: $0) } ?? false }
        await connect("octoprint", "127.0.0.1:17126", "", "")
        let presets = app.printerList.count, selected = app.printer?.name ?? ""
        guard let types = await openConnection(vc) else { return check(step, false, "the dialog did not open") }
        var notes: [String] = []
        func named(_ n: String) async -> (type: Int, text: String, ok: Bool) {
            PhysicalPrinterView.flowName?.wrappedValue = n
            _ = await wait(3) { JSON.string(PhysicalPrinterView.drawnState, "name") == n }
            try? await Task.sleep(for: .milliseconds(200))
            let s = PhysicalPrinterView.drawnState, ok = (s["buttons"] as? [String: Any])?["ok"] as? [String: Any]
            return (JSON.int(s, "valid_type"), JSON.string(s, "valid"), JSON.bool(ok, "enabled", true))
        }
        // The name: empty and a system preset's name are refused with a text under the box, a new one is taken.
        let first = JSON.string(PhysicalPrinterView.drawnState, "name")
        let empty = await named(""), emptyText = drawn("physical-valid")
        let system = JSON.list(await app.run(Cmd.presetsList, ["type": "printer", "all": true]) ?? [:]).first { JSON.bool($0, "system") }.map { JSON.string($0, "name") } ?? "Default Printer"
        let taken = await named(system), takenText = drawn("physical-valid")
        await screen("t57-name")
        let fresh = await named("T57 mock printer")
        let names = empty.type == 1 && !empty.text.isEmpty && emptyText && !empty.ok && taken.type == 1 && takenText && !taken.ok && fresh.type != 1 && fresh.ok
        notes.append("name '\(first)': empty '\(empty.text)', '\(system)' '\(taken.text)', new OK \(fresh.ok)")
        let test = await app.testHost()
        // PrusaLink: the API key, or a user and a password (2.5.1 hides the login kind for OctoPrint)
        func at(_ s: String) -> Int { types.firstIndex { $0.localizedCaseInsensitiveContains(s) } ?? 0 }
        func on(_ k: String) -> Bool { let f = connectionField(k); return !f.isEmpty && JSON.bool(f, "shown", true) }
        await setConnection(app, "host_type", at("prusalink"))
        await setConnection(app, "printhost_authorization_type", 0)
        let byKey = on("printhost_apikey") && !on("printhost_user") && !on("printhost_password")
        await setConnection(app, "printhost_authorization_type", 1)
        let byUser = !on("printhost_apikey") && on("printhost_user") && on("printhost_password")
        notes.append("login key \(byKey) user \(byUser); Test \(JSON.bool(test, "ok"))")
        // Flashforge: its serial number
        await setConnection(app, "host_type", at("flashforge"))
        await setConnection(app, "flashforge_serial_number", "SN-T57")
        let serial = on("flashforge_serial_number") && JSON.string(connectionField("flashforge_serial_number"), "value") == "SN-T57"
        await setConnection(app, "print_host", "127.0.0.1:17199")
        // Cancel: no preset is saved (the edits stay on the edited preset, as in 2.5.1: m_config is its config)
        await closeConnection(vc)
        await app.printerPresetChanged()
        let canceled = app.printerList.count == presets && app.printer?.name == selected && !app.printerList.contains { $0.name == "T57 mock printer" }
        notes.append("serial \(serial); after Cancel \(app.printerList.count - presets) new presets")
        check(step, names && byKey && byUser && JSON.bool(test, "ok") && serial && canceled, notes.joined(separator: "; "))
    }

    static func partCT57Lookup(_ vc: MainViewController) async {
        let step = "t57-lookup", app = vc.app
        guard want(step) else { return }
        func drawn(_ id: String) -> Bool { vc.view.window.map { FlowTargets.shared.isDrawn(id, in: $0) } ?? false }
        var picked: [String] = []
        // Bonjour: the texts first, the rows with the event
        app.hostBrowse = nil
        let texts: [String: Any] = ["kind": "bonjour", "title": "Network lookup", "searching": "Searching for devices...", "finished": "Finished",
                                    "columns": ["Address", "Hostname", "Service name", "OctoPrint version"]]
        vc.showSheet(HostLookupView(texts: texts) { picked.append(JSON.string($0, "host")) }.environmentObject(app), id: "hostLookup")
        let opened = await wait(5) { drawn("lookup-ok") && !drawn("lookup-row-0") }
        app.hostBrowse = ["kind": "bonjour", "printers": [["host": "127.0.0.1:17126", "columns": ["127.0.0.1", "one.local", "One", "1.10.0"]],
                                                          ["host": "127.0.0.1:17127", "columns": ["127.0.0.1", "two.local", "Two", "1.9.3"]]]]
        let rows = await wait(5) { drawn("lookup-row-1") }
        await screen("t57-lookup")
        _ = FlowTargets.shared.activate("lookup-row-1")
        try? await Task.sleep(for: .milliseconds(300))
        _ = FlowTargets.shared.activate("lookup-ok")
        let closed = await wait(5) { vc.presentedViewController == nil }
        app.hostBrowse = nil
        check(step, opened && rows && closed && picked == ["127.0.0.1:17127"], "opened empty \(opened), rows \(rows), second row picked \(picked), closed \(closed)")
    }

    // MARK: T57, the send dialog

    static func partCT57Send(_ vc: MainViewController, _ connect: (String, String, String, String) async -> Void) async {
        let app = vc.app, step = "t57-send"
        guard want(step) else { return }
        vc.win.tab = .prepare
        if app.objects.isEmpty {
            let doc = FileManager.default.temporaryDirectory.appendingPathComponent("t57-cube.stl")
            try? cube20STL().write(to: doc, atomically: true, encoding: .utf8)
            _ = await app.importFiles([doc]); _ = await wait(10) { !app.objects.isEmpty }
        }
        if !app.plateSliced { app.slicePlate(); _ = await wait(240) { app.slice == .done } }
        func uploads(_ port: Int) async -> [[String: Any]] {
            guard let u = URL(string: "http://127.0.0.1:\(port)/mock/uploads"), let (d, _) = try? await URLSession.shared.data(from: u) else { return [] }
            return ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any])?["uploads"] as? [[String: Any]] ?? []
        }
        func drawn(_ k: String) -> String { JSON.string(SendDialogView.drawn, k) }
        func prep() -> [String: Any] { SendDialogView.drawn["prep"] as? [String: Any] ?? [:] }
        func open() async -> Bool {
            SendDialogView.drawn = [:]
            vc.showSheet(SendDialogView(), id: "sendDialog")
            return await wait(30) { !drawn("filename").isEmpty || !drawn("error").isEmpty } && drawn("error").isEmpty
        }
        /// Upload with these choices; the last upload the mock got.
        func send(_ port: Int, _ set: () -> Void) async -> [String: Any] {
            let n = await uploads(port).count
            set()
            try? await Task.sleep(for: .milliseconds(400))
            _ = FlowTargets.shared.activate("send-confirm")
            _ = await wait(10) { !JSON.bool(SendDialogView.drawn, "open") && vc.presentedViewController == nil }
            for _ in 0..<60 { let u = await uploads(port); if u.count > n { return u.last ?? [:] }; try? await Task.sleep(for: .milliseconds(200)) }
            return [:]
        }
        func cancel() async { vc.dismiss(animated: false); _ = await wait(4) { vc.presentedViewController == nil } }
        var notes: [String] = [], toasts: [String] = []
        let sub = app.$toasts.sink { t in for x in t where !toasts.contains(x.text) || !x.text.hasPrefix("Uploaded") { toasts.append(x.text) } }
        defer { sub.cancel() }

        // (1) OctoPrint: the texts, a folder in the name, "Switch to Device tab after upload."
        await connect("octoprint", "127.0.0.1:17126", "", "")
        let p1 = await open(), p = prep()
        await screen("t57-send")
        let texts = JSON.string(p, "title") == "Send G-code to printer host" && JSON.string(p, "message") == "Upload to Printer Host with the following filename:"
            && JSON.string(p, "dir_hint") == "Use forward slashes ( / ) as a directory separator if needed." && JSON.string(p, "switch_label") == "Switch to Device tab after upload."
        let u1 = await send(17126) { SendDialogView.flowFilename?.wrappedValue = "sub/t57.gcode"; SendDialogView.flowSwitch?.wrappedValue = true }
        let switched = await wait(10) { vc.win.tab == .device }
        let folder = JSON.string(u1, "path") == "sub/t57.gcode"
        _ = await wait(5) { toasts.contains { $0.hasPrefix("Uploaded") } }
        let done = toasts.filter { $0.hasPrefix("Uploaded") }
        vc.win.tab = .prepare
        let p2 = await open()
        let remembered = drawn("filename").hasPrefix("sub/") && JSON.bool(SendDialogView.drawn, "switch")
        let name2 = drawn("filename")
        let u2 = await send(17126) { SendDialogView.flowFilename?.wrappedValue = "t57.gcode"; SendDialogView.flowSwitch?.wrappedValue = false }
        try? await Task.sleep(for: .seconds(1))
        let stayed = vc.win.tab == .prepare && JSON.string(u2, "path") == "t57.gcode"
        notes.append("OctoPrint opened \(p1) \(p2) texts \(texts) folder '\(JSON.string(u1, "path"))' toast \(done) Device tab \(switched); again '\(name2)' switch kept, without it stayed \(stayed)")

        // (2) Repetier: the groups
        await connect("repetier", "127.0.0.1:17129", "", "")
        _ = await app.run(Cmd.configSet, ["type": "printer", "key": "printhost_port", "value": "mock"])
        let g1 = await open(), groups = prep()["groups"] as? [String] ?? []
        await screen("t57-group")
        let u3 = await send(17129) { SendDialogView.flowGroup?.wrappedValue = "mock group" }
        let g2 = await open(), group = drawn("group")
        await cancel()
        let groupOK = g1 && g2 && groups.contains("mock group") && JSON.string(u3, "group") == "mock group" && group == "mock group"
        notes.append("Repetier groups \(groups) sent '\(JSON.string(u3, "group"))' again '\(group)' error '\(drawn("error"))'")

        // (3) PrusaLink: two storages
        await connect("prusalink", "127.0.0.1:17127", "", "")
        let s1 = await open(), names = prep()["storage_names"] as? [String] ?? []
        await screen("t57-storage")
        let u4 = await send(17127) { SendDialogView.flowStorage?.wrappedValue = "/sdcard" }
        let s2 = await open(), storage = drawn("storage")
        await cancel()
        let storageOK = s1 && s2 && names.count == 2 && JSON.string(u4, "path").hasPrefix("sdcard/") && storage == "/sdcard"
        notes.append("PrusaLink storages \(names) sent to '\(JSON.string(u4, "path"))' again '\(storage)' error '\(drawn("error"))'")

        // (4) Moonraker, D54: it lists its writable config folder before gcodes; the dialog opens on gcodes, the last printer's
        // remembered "/sdcard" or not, and a file sent to config by hand does not make config the next one's folder
        await connect("moonraker", "127.0.0.1:17125", "", "")
        let m1 = await open(), roots = prep()["storage_names"] as? [String] ?? [], first = drawn("storage")
        await screen("t57-gcodes")
        let u5 = await send(17125) {}
        let m2 = await open()
        let u6 = await send(17125) { SendDialogView.flowStorage?.wrappedValue = "config" }
        let m3 = await open(), next = drawn("storage")
        await cancel()
        let gcodesOK = m1 && m2 && m3 && roots == ["config", "gcodes"] && first == "gcodes" && JSON.string(u5, "root") == "gcodes"
            && JSON.string(u6, "root") == "config" && next == "gcodes"
        notes.append("Moonraker folders \(roots) opens on '\(first)' sent to '\(JSON.string(u5, "root"))', by hand to '\(JSON.string(u6, "root"))', again '\(next)' error '\(drawn("error"))'")
        check(step, p1 && p2 && texts && folder && switched && done.count == 1 && remembered && stayed && groupOK && storageOK && gcodesOK, notes.joined(separator: "; "))
    }
}

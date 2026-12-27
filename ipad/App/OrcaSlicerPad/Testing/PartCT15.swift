import UIKit

/// T15 (the print host dialog's buttons, 2.5.1 PhysicalPrinterDialog::update_printhost_buttons):
/// - t15-host-buttons: the drawn dialog follows the core's `buttons`: a cloud host (Obico) draws "Login/Test", a
///   plain host "Test"; Log Out is drawn exactly when the core shows it; UltiMaker draws "Generate API Key", which
///   asks the local UltiMaker mock (127.0.0.1:17133, Scripts/mock-hosts) and shows two messages in turn: "API Key
///   created." with the printer's answer, then "Success!" or "Error". Own state: the dialog is canceled, nothing is
///   saved. Never contacts a real printer.
extension ScriptedFlow {
    static let t15Steps = ["t15-host-buttons"]

    static func partCT15(_ vc: MainViewController) async {
        let app = vc.app
        guard !app.engine.isMock else {
            for s in t15Steps where want(s) { check(s, true, "mock engine: the host dialog is the core's") }
            return
        }
        guard want("t15-host-buttons") else { return }
        vc.win.gizmo = nil
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        func topAlert() -> UIAlertController? { var p = vc.view.window?.rootViewController?.presentedViewController
            while let n = p?.presentedViewController { p = n }; return p as? UIAlertController }
        func alertUp() -> Bool { topAlert() != nil }
        func drawn(_ id: String) -> [String: Any] { PhysicalPrinterView.drawnButtons[id] as? [String: Any] ?? [:] }
        var notes: [String] = [], ok = true

        // Own state: no alert, sheet or host message left by an earlier group.
        for _ in 0..<3 where alertUp() { vc.dismissAlertForTest(); _ = await wait(2) { !alertUp() } }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        app.hostCredsMessage = nil
        PhysicalPrinterView.drawnButtons = [:]
        vc.showSheet(PhysicalPrinterView(), id: "physicalPrinter")
        _ = await wait(5) { !PhysicalPrinterView.drawnButtons.isEmpty && frame("physical-test") != nil }
        let dialog = await app.run(Cmd.printhostDialog) ?? [:]
        guard dialog["buttons"] != nil else {
            vc.topPresenter.dismiss(animated: false)
            _ = await app.run(Cmd.printhostClose)
            return check("t15-host-buttons", true, "printhost.dialog has no buttons in this core yet")
        }
        let options = ((dialog["fields"] as? [[String: Any]] ?? []).first { JSON.string($0, "key") == "host_type" })?["options"] as? [String] ?? []
        // printhost.set as the view's own picker does; the new state reaches the open view as a physical_printer event would.
        func set(_ key: String, _ value: Any) async { if let r = await app.run(Cmd.printhostSet, ["key": key, "value": value]) { app.hostDialog = r } }
        func pick(_ name: String) async -> Bool {
            guard let i = options.firstIndex(where: { $0.localizedCaseInsensitiveContains(name) }) else { notes.append("no \(name) type"); return false }
            PhysicalPrinterView.drawnButtons = [:]
            await set("host_type", i)
            return await wait(4) { !PhysicalPrinterView.drawnButtons.isEmpty }
        }
        // Log Out is drawn exactly when the core shows it (stored cloud logins only).
        func logoutMatches() -> Bool { (frame("physical-logout") != nil) == JSON.bool(drawn("logout"), "shown") }

        if await pick("Obico") {
            _ = await wait(3) { frame("physical-test") != nil }
            let label = JSON.string(drawn("test"), "label")
            let good = label == "Login/Test" && frame("physical-test") != nil && frame("physical-generate-creds") == nil && logoutMatches()
            ok = ok && good
            notes.append("Obico test '\(label)' drawn \(frame("physical-test") != nil) logout shown \(JSON.bool(drawn("logout"), "shown")) matches \(logoutMatches())")
        } else { ok = false }

        if await pick("UltiMaker") {
            await set("print_host", "127.0.0.1:17133")   // UltiMaker adds the scheme itself
            _ = await wait(3) { frame("physical-generate-creds") != nil }
            let label = JSON.string(drawn("test"), "label"), gen = JSON.string(drawn("generate_creds"), "label")
            var good = label == "Test" && gen == "Generate API Key" && frame("physical-generate-creds") != nil && logoutMatches()
            notes.append("UltiMaker test '\(label)' generate '\(gen)' drawn \(frame("physical-generate-creds") != nil)")
            // The drawn button's own action (as a tap): two messages in turn.
            var titles: [String] = [], first = ""
            if FlowTargets.shared.activate("physical-generate-creds") {
                for i in 0..<2 {
                    // The message counts once its own alert is drawn (a slow Simulator draws it late).
                    _ = await wait(i == 0 ? 15 : 6) { app.hostCredsMessage.map { m in topAlert()?.title == m.title } ?? false }
                    guard let m = app.hostCredsMessage, topAlert()?.title == m.title else { break }
                    titles.append(m.title)
                    if i == 0 { first = m.message }
                    app.answerHostCreds()
                    _ = await wait(4) { topAlert()?.title != m.title && app.hostCredsMessage == nil }
                }
            }
            _ = await wait(3) { !alertUp() && app.hostCredsMessage == nil }
            let logoutOK = logoutMatches(), left = topAlert().map { "\($0.title ?? "") \($0.message ?? "")" } ?? "none"
            good = good && titles.count == 2 && titles[0] == "API Key created." && first.contains("authorize")
                && ["Success!", "Error"].contains(titles[1]) && app.hostCredsMessage == nil && !alertUp()
            notes.append("messages \(titles) first mentions authorize \(first.contains("authorize")) first '\(first.replacingOccurrences(of: "\n", with: " | ").prefix(220))'; logout matches \(logoutOK); message left \(app.hostCredsMessage?.title ?? "none"); alert left '\(left.prefix(120))'")
            ok = ok && good
        } else { ok = false }

        vc.topPresenter.dismiss(animated: false)
        _ = await wait(3) { vc.presentedViewController == nil }
        _ = await app.run(Cmd.printhostClose)
        check("t15-host-buttons", ok, notes.joined(separator: "; "))
    }
}

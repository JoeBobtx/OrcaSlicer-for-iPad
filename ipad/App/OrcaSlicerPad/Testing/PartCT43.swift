import UIKit

/// T43 (2.5.1 Help > Migrate Filament Presets and the startup check, GUI_App::check_legacy_user_filament_presets;
/// MainFrame.cpp 2916-2922):
/// - t43-migrate: own state (no alert left). The Help menu lists "Migrate Filament Presets" right after "Show
///   Configuration Folder", followed by a separator, always enabled. Performing it sends `presets.migrate_legacy
///   {by_user: true}`: the core's `message` question (caption "Migrate Filament Presets") is shown; with no legacy
///   preset it is the info "All your filament presets are available on the printers they were made for." (OK), else
///   the Yes/No list (answered No: nothing is written). The call then returns. The startup check (`by_user: false`,
///   skipped at launch during scripted flows) is silent with no legacy preset; with some it asks the list with the box
///   "Don't remind me again" (answered No, box left unticked).
/// - t43-folder: Show Configuration Folder lists the data folder (the core's `system` and `user` folders).
/// - t43-tip: Show Tip of the Day opens the Daily Tips window over the 3D view; next and previous turn the page.
/// - t43-network: Open Network Test: the texts and both sites; a test's answer reaches its row and the log.
/// - t43-troubleshoot: Troubleshoot Center: this device, the profile counts, the log levels; "Export" writes its file.
/// - t43-wizard: Setup Wizard: upstream's page loads and talks to the core; closing it keeps the printer.
/// - t43-benchmark: Benchmark 3D Scene (Start): the dialog, the stages, then the report with numbers. Last: it
///   replaces the project.
extension ScriptedFlow {
    static let t43Steps = ["t43-migrate", "t43-folder", "t43-tip", "t43-network", "t43-troubleshoot", "t43-wizard", "t43-benchmark", "t43-benchmark-own"]

    static func partCT43(_ vc: MainViewController) async {
        await migrateStep(vc)
        await helpSteps(vc)
    }

    private static func helpSteps(_ vc: MainViewController) async {
        #if DEBUG   // its hooks into the app are only in test builds
        let app = vc.app, steps = Array(t43Steps.dropFirst())
        guard !app.engine.isMock else { for s in steps where want(s) { check(s, true, "mock engine: the Help menu's windows are the core's") }; return }
        func sheet() -> String { vc.topPresenter.view.accessibilityIdentifier ?? "" }
        func close() async { if vc.presentedViewController != nil { vc.dismiss(animated: false) }; _ = await wait(4) { vc.presentedViewController == nil } }
        vc.win.gizmo = nil
        vc.win.tab = .prepare

        if want("t43-folder") {
            vc.perform(.showConfigFolder)
            let name = app.drive.dataDir.lastPathComponent
            let ok = await wait(6) { sheet() == "configFolder" && ConfigFolderView.FolderList.shown[name] != nil }
            let items = ConfigFolderView.FolderList.shown[name] ?? []
            await screen("t43-folder")
            check("t43-folder", ok && items.contains("system") && items.contains("user"), "\(items.count) items: \(items.prefix(12).joined(separator: ", "))")
            await close()
        }
        if want("t43-tip") {
            vc.perform(.tipOfTheDay)
            let shown = await wait(6) { app.help.tip != nil }
            func page() -> Int { JSON.int(app.help.tip ?? [:], "page") }
            let first = page(), pages = JSON.int(app.help.tip ?? [:], "pages"), text = JSON.string(app.help.tip ?? [:], "text")
            _ = await wait(3) { vc.view.window.map { FlowTargets.shared.isDrawn("daily-tips", in: $0) } ?? false }
            let drawn = vc.view.window.map { FlowTargets.shared.isDrawn("daily-tips", in: $0) } ?? false
            await both(vc, "t43-tip")
            _ = FlowTargets.shared.activate("tip-next")
            let next = await wait(4) { page() == first % max(pages, 1) + 1 }
            _ = FlowTargets.shared.activate("tip-prev")
            let back = await wait(4) { page() == first }
            _ = FlowTargets.shared.activate("tip-close")
            let closed = await wait(3) { app.help.tip == nil }
            check("t43-tip", shown && drawn && pages > 30 && !text.isEmpty && next && back && closed,
                  "drawn \(drawn) page \(first)/\(pages) next \(next) back \(back) closed \(closed) '\(text.prefix(60))'")
        }
        if want("t43-network") {
            vc.perform(.networkTest)
            let open = await wait(6) { sheet() == "networkTest" && !NetworkTestSheet.loaded.isEmpty }
            let d = NetworkTestSheet.loaded, tests = JSON.array(d, "tests"), jobs = tests.map { JSON.int($0, "job") }
            _ = await wait(3) { vc.view.window.map { FlowTargets.shared.isDrawn("nettest-bing", in: $0) } ?? false }
            let pressed = FlowTargets.shared.activate("nettest-bing")
            let said = await wait(30) { jobs.last.map { app.help.netTexts[$0] != nil } ?? false }
            await screen("t43-network")
            let log = app.help.netLog
            check("t43-network", open && tests.count == 2 && pressed && said && !log.isEmpty && app.help.netTexts[jobs.first ?? -1] == nil,
                  "'\(JSON.string(d, "title"))' \(JSON.string(d, "sys")) tests \(tests.map { JSON.string($0, "title") }) pressed \(pressed) log '\(log.prefix(120))'")
            await close()
        }
        if want("t43-troubleshoot") {
            vc.perform(.troubleshoot)
            let open = await wait(8) { sheet() == "troubleshoot" && !TroubleshootSheet.loaded.isEmpty }
            let d = TroubleshootSheet.loaded, sys = d["sys_full"] as? [String] ?? [], rows = d["rows"] as? [[Any]] ?? []
            _ = await wait(3) { vc.view.window.map { FlowTargets.shared.isDrawn("trouble-export", in: $0) } ?? false }
            try? await Task.sleep(for: .seconds(1))   // the logo's web view
            await screen("t43-troubleshoot")
            TroubleshootSheet.lastSaved = nil
            _ = FlowTargets.shared.scrollIntoView("trouble-export")
            let pressed = FlowTargets.shared.activate("trouble-export")
            _ = await wait(20) { ExportPicker.shown != nil }
            let size = TroubleshootSheet.lastSaved.flatMap { try? FileManager.default.attributesOfItem(atPath: $0.path)[.size] as? Int } ?? 0
            let picker = ExportPicker.shown != nil
            ExportPicker.shown?.dismiss(animated: false)
            _ = await wait(4) { ExportPicker.shown == nil }
            check("t43-troubleshoot", open && sys.count == 6 && sys.joined().contains("Metal") && rows.count == 3 && (d["levels"] as? [String])?.count == 6
                  && pressed && picker && size > 0, "sys \(sys) rows \(rows) export pressed \(pressed) sheet \(picker) \(TroubleshootSheet.lastSaved?.lastPathComponent ?? "-") \(size) bytes")
            await close()
        }
        if want("t43-wizard") {
            let before = app.printer?.name
            vc.perform(.setupWizard)
            let open = await wait(10) { sheet() == "setupWizard" && SetupWizardController.current != nil }
            let c = SetupWizardController.current
            let talks = await wait(20) { !(c?.messages.isEmpty ?? true) }
            try? await Task.sleep(for: .seconds(1))
            let text = await c?.evaluate("document.body.innerText") as? String ?? ""
            await screen("t43-wizard")
            // "Get Started" goes to the next page (the region or the printers), which asks the core for its data
            let m = c?.messages.count ?? 0
            _ = await c?.evaluate("document.querySelector('#StartBtn').click()")
            let moved = await wait(10) { (c?.messages.count ?? 0) > m }
            try? await Task.sleep(for: .seconds(3))
            await screen("t43-wizard-2")
            let second = await c?.evaluate("document.body.innerText") as? String ?? ""
            let fills = await c?.evaluate("document.body.offsetHeight >= innerHeight - 1 && document.body.offsetWidth >= innerWidth - 1") as? Bool ?? false
            c?.finish("cancel")
            let closed = await wait(8) { vc.presentedViewController == nil }
            check("t43-wizard", open && talks && text.count > 20 && moved && second != text && fills && closed && app.printer?.name == before,
                  "messages \(c?.messages ?? []) closed \(closed) printer kept \(app.printer?.name == before) fills \(fills) then '\(second.prefix(160).replacingOccurrences(of: "\n", with: " | "))'")
        }
        if want("t43-benchmark") {
            // one filament to start with: those an earlier group left can make the test print's prime tower too large for the bed
            let app = vc.app
            if app.filaments.contains(where: { $0.mixed }) {
                Task { _ = await app.run(Cmd.mixedRemoveAll) }
                if await wait(6, { vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" }) { vc.answerShownQuestion("Yes") }
                _ = await wait(6) { !app.filaments.contains { $0.mixed } }
            }
            while app.filaments.count > 1 {
                let n = app.filaments.count
                _ = await app.run(Cmd.filamentsDelete); await app.refreshPresets()
                if app.filaments.count >= n { break }
            }
        }
        if want("t43-benchmark") {
            app.help.report = nil
            vc.perform(.benchmark)
            let asked = await wait(8) { vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" }
            let q = (vc.topPresenter as? UIAlertController)?.message ?? ""
            vc.answerShownQuestion("Start")
            var seen: [String] = [], drawn = false
            let end = Date().addingTimeInterval(240)
            while Date() < end, app.help.report == nil {
                if let b = app.help.benchmark, !b.status.isEmpty, seen.last != b.status {
                    seen.append(b.status)
                    if seen.count == 2 { drawn = vc.view.window.map { FlowTargets.shared.isDrawn("benchmark-card", in: $0) } ?? false; await screen("t43-benchmark") }
                }
                if vc.topPresenter.view.accessibilityIdentifier == "coreQuestion", !seen.isEmpty { vc.answerShownQuestion("Yes") }
                try? await Task.sleep(for: .milliseconds(100))
            }
            let r = app.help.report
            _ = await wait(5) { sheet() == "benchmarkReport" }
            await screen("t43-benchmark-report")
            check("t43-benchmark", asked && drawn && r != nil && r?.error.isEmpty == true && r?.text.contains("FPS") == true && sheet() == "benchmarkReport" && app.help.benchmark == nil,
                  "question '\(q.prefix(60))' stages \(seen) error '\(r?.error ?? "-")' report '\((r?.text ?? "").suffix(300).replacingOccurrences(of: "\n", with: " | "))'")
            await close()
            app.help.report = nil
        }
        if want("t43-benchmark-own") {   // T84: the same test on the open plate; the project stays as it is
            if app.objects.isEmpty { _ = await app.run("menu.run", ["id": "handy:voron_cube"]); _ = await wait(20) { !app.objects.isEmpty } }
            let before = app.objects.map { $0.name }
            app.help.report = nil
            vc.perform(.benchmark)
            let asked = await wait(8) { vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" }
            await screen("t43-benchmark-question")
            vc.answerShownQuestion("Measure the open plate")
            _ = await wait(240) { app.help.report != nil }
            let r = app.help.report
            _ = await wait(5) { sheet() == "benchmarkReport" }
            let text = r?.text ?? ""
            check("t43-benchmark-own", asked && r?.error.isEmpty == true && text.contains("the open plate (\(before.count) object") && text.contains("Layers")
                  && !before.isEmpty && app.objects.map { $0.name } == before && sheet() == "benchmarkReport",
                  "objects \(before) then \(app.objects.map { $0.name }) error '\(r?.error ?? "-")' report '\(text.replacingOccurrences(of: "\n", with: " | ").suffix(700))'")
            await close()
            app.help.report = nil
        }
        #endif
    }

    private static func migrateStep(_ vc: MainViewController) async {
        let app = vc.app, step = "t43-migrate"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the migration is the core's") }
        func topAlert() -> UIAlertController? { var p = vc.view.window?.rootViewController?.presentedViewController
            while let n = p?.presentedViewController { p = n }; return p as? UIAlertController }
        var notes: [String] = []
        vc.win.gizmo = nil
        if topAlert() != nil { vc.answerShownQuestion(nil); _ = await wait(2) { topAlert() == nil } }

        // The Help menu entry, as 2.5.1 places it.
        var flat: [String] = []
        for e in MenuSpec.help.items {
            switch e { case .item(let a): flat.append(a.rawValue); case .separator: flat.append("|"); default: flat.append("?") }
        }
        let at = flat.firstIndex(of: MenuAction.migrateFilamentPresets.rawValue) ?? -1
        let menuOK = at > 0 && flat[at - 1] == MenuAction.showConfigFolder.rawValue && at + 1 < flat.count && flat[at + 1] == "|"
            && MenuAction.migrateFilamentPresets.title == "Migrate Filament Presets" && vc.isEnabled(.migrateFilamentPresets)
        notes.append("help \(flat.joined(separator: ","))")

        // Help > Migrate Filament Presets: the core's question, then the call returns.
        vc.perform(.migrateFilamentPresets)
        _ = await wait(8) { topAlert() != nil }
        let a = topAlert()
        let fromCore = a?.view.accessibilityIdentifier == "coreQuestion"
        let title = a?.title ?? "", text = a?.message ?? "", buttons = a?.actions.compactMap { $0.title } ?? []
        let none = text == "All your filament presets are available on the printers they were made for."
        let userDsa = buttons.contains { $0.contains("Don't remind me again") }
        vc.answerShownQuestion(none ? "OK" : "No")
        _ = await wait(3) { topAlert() == nil }   // the answered alert closes (the reply can come first)
        let userDone = await wait(8) { app.lastMigrate?.byUser == true }
        let userOK = fromCore && title == "Migrate Filament Presets" && (none ? buttons == ["OK"] : buttons.contains("No") && buttons.contains("Yes"))
            && !userDsa && userDone && app.lastMigrate?.ok == true && topAlert() == nil
        notes.append("menu: core \(fromCore) '\(title)' none \(none) buttons \(buttons) text '\(text.prefix(120))' done \(userDone) \(app.lastMigrate.map { "\($0)" } ?? "nil")")

        // The startup check: silent with no legacy preset; else the list with "Don't remind me again" (answered No).
        Task { await app.migrateLegacyPresets(byUser: false) }
        _ = await wait(none ? 3 : 8) { topAlert() != nil || app.lastMigrate?.byUser == false }
        let s = topAlert()
        let startButtons = s?.actions.compactMap { $0.title } ?? []
        if s != nil { vc.answerShownQuestion("No"); _ = await wait(3) { topAlert() == nil } }
        let startDone = await wait(8) { app.lastMigrate?.byUser == false }
        let startOK = startDone && app.lastMigrate?.ok == true && topAlert() == nil
            && (none ? s == nil : startButtons.contains { $0.contains("Don't remind me again") })
        notes.append("startup: alert \(s != nil) '\(s?.title ?? "")' buttons \(startButtons) done \(startDone)")

        check(step, menuOK && userOK && startOK, "menu \(menuOK) by_user \(userOK) startup \(startOK); " + notes.joined(separator: "; "))
    }
}

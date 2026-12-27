import UIKit
import UniformTypeIdentifiers

/// T25 (2.5.1 open_speed_dial and the print action / import types / shortcuts app side):
/// - t25-speeddial: File > Open Speed Dial sends the app's settings rows (speeddial.settings) and opens the core's
///   SpeedDial page as a 540 pt popover panel; the page asks request_actions and lists the core's actions (the
///   settings rows among them, "Layer height"), and posts its height (resize). A command action (view_default) closes
///   the dial and comes back as speed_dial_run; a setting action (layer_height) as jump_to_option {type: print}.
///   Space on the canvas opens it again while enable_speed_dial is on; Close sends webdialog.close.
/// - t25-print: the print button shows device.state `selected` (= `default` without "Remember last print action"); a
///   dropdown pick goes through print_action.select, which with the preference on is stored and comes back as
///   `selected` (`remembered`); with it off the default returns.
/// - t25-import: the Import picker offers the core's model wildcards (file.wildcards {type: model}, .drc among them).
/// - t25-choosers: no supported model greys out: the model choosers and Open Project take every type registered for the
///   core's model extensions and plain data (a .step another app or a cloud folder reports under its own type), Files
///   offers the app for each, a .step picked in Open Project and in Import comes in, a .txt is refused by name.
/// - t25-search: ⌘F (a key command, Shortcut::Search) from Home opens Prepare and focuses the process settings search.
/// - t25-shortcuts: Help > Keyboard Shortcuts draws the core's KBShortcutsDialog pages (shortcuts.pages), Search among them.
/// - t25-about: Help > About draws the core's AboutDialog (app.about: title, version, paragraphs, libraries).
extension ScriptedFlow {
    static let t25Steps = ["t25-speeddial", "t25-print", "t25-import", "t25-choosers", "t25-search", "t25-shortcuts", "t25-about"]

    static func partCT25(_ vc: MainViewController) async {
        await t25SpeedDial(vc)
        await t25Print(vc)
        await t25Import(vc)
        await t25Choosers(vc)
        await t25Search(vc)
        await t25Shortcuts(vc)
        await t25About(vc)
    }

    private static func t25CloseSheets(_ vc: MainViewController) async {
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
    }

    static func t25Print(_ vc: MainViewController) async {
        let app = vc.app, step = "t25-print"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: device.state is the core's") }
        func pref(_ on: Bool) async { _ = await app.run("prefs.set", ["kind": "checkbox", "key": "remember_print_action", "value": on]) }
        vc.win.printAction = nil
        await pref(false)
        await app.refreshPrintActions()
        let def = app.printDefault, sel0 = app.printSelected, rem0 = app.printRemembered
        let shown0 = TopBarView.printCurrent(app, vc.win)
        await pref(true)
        let pick: MenuAction = def == .exportGcode ? .sendGcode : .exportGcode
        TopBarView.pickPrint(pick, app, vc.win)   // the dropdown entry's action (print_action.select from a Task)
        let shownPick = await wait(3) { TopBarView.printCurrent(app, vc.win) == pick }
        let reply = await app.selectPrintAction(pick) ?? [:]
        await app.refreshPrintActions()
        let sel1 = app.printSelected, rem1 = app.printRemembered
        await pref(false)
        await app.refreshPrintActions()
        let sel2 = app.printSelected, rem2 = app.printRemembered
        let bad = (try? await app.engine.call(Cmd.printActionSelect, ["key": "no_such_action"])) != nil
        let ok = def != nil && sel0 == def && !rem0 && shown0 == def && shownPick && JSON.bool(reply, "stored")
            && JSON.string(reply, "selected") == AppModel.printActionKey(pick) && sel1 == pick && rem1 && sel2 == def && !rem2 && !bad
        check(step, ok, "actions \(app.printActions.map(TopBarView.printLabel)); default \(def.map(TopBarView.printLabel) ?? "-"), selected \(sel0.map(TopBarView.printLabel) ?? "-") remembered \(rem0), button \(TopBarView.printLabel(shown0)); "
              + "remember on, pick \(TopBarView.printLabel(pick)) -> button \(shownPick), reply \(reply); re-read selected \(sel1.map(TopBarView.printLabel) ?? "-") remembered \(rem1); "
              + "remember off -> \(sel2.map(TopBarView.printLabel) ?? "-") remembered \(rem2); unknown key accepted \(bad)")
    }

    static func t25Import(_ vc: MainViewController) async {
        let app = vc.app, step = "t25-import"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the wildcards are the core's") }
        let r = await app.run(Cmd.fileWildcards, ["type": "model"]) ?? [:]
        let core = r["extensions"] as? [String] ?? []
        let exts = DriveFolder.modelExtensions ?? []
        let drc = UTType(filenameExtension: "drc")
        let picker = drc.map { DriveFolder.importTypes.contains($0) } ?? false
        let ok = !exts.isEmpty && exts.count == core.count && exts.contains("drc") && exts.contains("3mf") && exts.contains("step")
            && picker && MainViewController.openableExtensions.contains("drc")
        check(step, ok, "core \(JSON.string(r, "title")) \(core); app \(exts); picker has .drc \(picker) (\(DriveFolder.importTypes.count) types)")
    }

    static func t25Choosers(_ vc: MainViewController) async {
        let app = vc.app, step = "t25-choosers", fm = FileManager.default
        guard want(step) else { return }
        guard !app.engine.isMock, let exts = DriveFolder.modelExtensions else { return check(step, app.engine.isMock, "the wildcards are the core's") }
        let registered = exts.flatMap { DriveFolder.types(for: [$0]) }
        var grey = Set<String>()
        let docs = (Bundle.main.infoDictionary?["CFBundleDocumentTypes"] as? [[String: Any]] ?? []).flatMap { $0["LSItemContentTypes"] as? [String] ?? [] }.compactMap { UTType($0) }
        let unoffered = (exts + ["gcode"]).filter { e in UTType(filenameExtension: e).map { t in !docs.contains { t.conforms(to: $0) } } ?? true }
        guard let part = Bundle.main.url(forResource: "part", withExtension: "step", subdirectory: "Fixtures"),
              let dir = app.drive.folder(.projects), let models = app.drive.folder(.models) else { return check(step, false, "no part.step or no folder") }
        let files = [dir, models].map { $0.appendingPathComponent("flow-chooser.step") }, txt = fm.temporaryDirectory.appendingPathComponent("flow-chooser.txt")
        for f in files { try? fm.removeItem(at: f); try? fm.copyItem(at: part, to: f) }
        try? Data("x".utf8).write(to: txt)
        await t25CloseSheets(vc)
        let n0 = app.objects.count
        var came: [Bool] = [], refused: [Bool] = []
        for (name, file, show) in [("open", files[0], vc.presentProjectPicker), ("import", files[1], vc.presentImportPicker)] {
            for url in [file, txt] {
                DriveFolder.shownPickerTypes = []
                show()
                grey.formUnion((registered + [.data]).filter { t in !DriveFolder.shownPickerTypes.contains { t.conforms(to: $0) } }.map(\.identifier))
                _ = await wait(4) { vc.presentedViewController is UIDocumentPickerViewController }
                guard let p = vc.presentedViewController as? UIDocumentPickerViewController else { came.append(false); break }
                if url == file { _ = await wait(3) { false }; await screen("t25-chooser-\(name)") }
                p.dismiss(animated: false)
                _ = await wait(3) { vc.presentedViewController == nil }
                app.alert = nil
                holdQuestions = url == file   // a STEP asks for its mesh settings first
                vc.documentPicker(p, didPickDocumentsAt: [url])
                if url == file {
                    if await wait(20, { vc.shownQuestionKind == "step_mesh" }) { vc.answerShownQuestion("Import") }
                    came.append(await wait(20) { app.objects.count > n0 })
                    holdQuestions = false
                    if came.last == true { app.undo(); _ = await wait(5) { app.objects.count == n0 } }
                    if vc.topPresenter is UIAlertController { vc.dismissAlertForTest() }   // answered before it was fully up, the question stays on screen
                    _ = await wait(3) { vc.presentedViewController == nil }
                } else {
                    refused.append(await wait(3) { app.alert?.message.contains(txt.lastPathComponent) == true || vc.topPresenter is UIAlertController } && app.objects.count == n0)
                    vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) }; app.alert = nil
                }
            }
        }
        for f in files + [txt] { try? fm.removeItem(at: f) }
        check(step, grey.isEmpty && unoffered.isEmpty && came == [true, true] && refused == [true, true] && app.objects.count == n0,
              "greyed \(grey.sorted()); Files doesn't offer \(unoffered); .step in by Open Project, Import \(came); .txt refused \(refused); objects \(app.objects.count)")
    }

    static func t25Search(_ vc: MainViewController) async {
        let app = vc.app, step = "t25-search"
        guard want(step) else { return }
        await t25CloseSheets(vc)
        vc.win.tab = .home
        _ = await wait(1) { false }
        let key = vc.keyCommands?.first { $0.input == "f" && $0.modifierFlags == .command }
        let mapped = key?.action == #selector(MainViewController.searchKey)
        vc.searchKey()   // the ⌘F key command's selector
        let focused = await wait(6) { SettingsEditorView.focusedSearch == .print }
        let tab = vc.win.tab
        vc.view.window?.endEditing(true)
        _ = await wait(2) { SettingsEditorView.focusedSearch == nil }
        check(step, key != nil && mapped && tab == .prepare && focused && vc.win.sidebarShown,
              "key command \(key?.title ?? "none"); tab \(tab), sidebar \(vc.win.sidebarShown), search focused \(focused) (requests \(app.settingsSearchRequest))")
    }

    static func t25Shortcuts(_ vc: MainViewController) async {
        let app = vc.app, step = "t25-shortcuts"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the menus' keys") }
        await t25CloseSheets(vc)
        ShortcutsSheet.loaded = ([], 0, nil)
        vc.perform(.keyboardShortcuts)
        let shown = await wait(8) { ShortcutsSheet.loaded.rows > 0 }
        let presented = vc.presentedViewController?.view.accessibilityIdentifier == "shortcuts"
        let l = ShortcutsSheet.loaded
        await t25CloseSheets(vc)
        check(step, shown && presented && l.pages.count >= 3 && (l.search ?? []).contains("F"),
              "sheet \(presented), pages \(l.pages), rows \(l.rows), Search keys \(l.search ?? [])")
    }

    static func t25About(_ vc: MainViewController) async {
        let app = vc.app, step = "t25-about"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the port's line only") }
        await t25CloseSheets(vc)
        AboutSheet.loaded = nil
        vc.perform(.about)
        let shown = await wait(8) { AboutSheet.loaded != nil }
        let presented = vc.presentedViewController?.view.accessibilityIdentifier == "about"
        let a = AboutSheet.loaded ?? [:]
        let lic = a["license"] as? [String: Any] ?? [:]
        let entries = (lic["entries"] as? [Any])?.count ?? 0, paras = (a["text"] as? [String])?.count ?? 0
        let logo = FileManager.default.fileExists(atPath: JSON.string(a, "logo"))
        await t25CloseSheets(vc)
        check(step, shown && presented && JSON.string(a, "title").hasPrefix("About") && !JSON.string(a, "version").isEmpty
              && paras == 3 && entries > 3 && !JSON.string(lic, "gpl_link").isEmpty,
              "sheet \(presented); \(JSON.string(a, "title")) \(JSON.string(a, "version")) \(JSON.string(a, "build")); paragraphs \(paras), libraries \(entries), logo file \(logo)")
    }

    static func t25SpeedDial(_ vc: MainViewController) async {
        #if DEBUG   // its hooks into the app are only in test builds
        let app = vc.app, step = "t25-speeddial"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the page is the core's") }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        func dial() -> WebDialogController? { WebDialogController.open.object(forKey: "speed_dial" as NSString) }
        func open() async -> Bool {
            let before = dial()   // a closed dial can linger until it is freed: wait for the new one
            vc.perform(.speedDial)
            guard await wait(10, { dial() !== before && dial()?.loaded == true && dial()?.messages.contains("request_actions") == true }) else { return false }
            for _ in 0..<25 where ((await dial()?.evaluate("ACTIONS.length") as? Int) ?? 0) == 0 { try? await Task.sleep(for: .milliseconds(200)) }
            return true   // the rows answer request_actions a moment later
        }
        /// Runs the first page action whose id holds `part` (the page's own run_action message).
        func run(_ part: String) async -> String {
            let js = "(function(){ var a = ACTIONS.find(function(x){ return x.id.indexOf('\(part)') >= 0; }); if (!a) return 'none';"
                + " window.wx.postMessage(JSON.stringify({command: 'run_action', id: a.id, title: a.title, param: ''})); return a.id; })()"
            return (await dial()?.evaluate(js) as? String) ?? "-"
        }
        MainViewController.speedDialRuns = []
        let shown = await open()
        let d = dial()
        var count = 0
        for _ in 0..<40 where count == 0 {
            count = (await d?.evaluate("ACTIONS.length") as? Int) ?? 0
            if count == 0 { try? await Task.sleep(for: .milliseconds(200)) }
        }
        let setting = (await d?.evaluate("ACTIONS.some(function(a){ return a.title === 'Layer height'; })") as? Bool) ?? false
        let popover = vc.presentedViewController?.modalPresentationStyle == .popover
        let width = d?.preferredContentSize.width ?? 0
        let resized = await wait(5) { d?.messages.contains("resize") == true }
        let cmdID = await run("view_default")
        let ran = await wait(5) { MainViewController.speedDialRuns.contains("view_default") }
        let closed1 = await wait(5) { vc.presentedViewController == nil }
        let left = vc.presentedViewController.map { "\(type(of: $0))" } ?? "none"
        let reopened = await open()
        let setID = await run(":layer_height:")
        let jumped = await wait(5) { MainViewController.speedDialRuns.contains("jump:layer_height:print") }
        let closed2 = await wait(5) { vc.presentedViewController == nil }
        // Space on the canvas (Shortcut::SpeedDial) while Preferences' Enable Speed Dial is on
        let enabled = JSON.bool(await app.run(Cmd.shortcutsAppBool, ["key": "enable_speed_dial"]), "result")
        vc.win.tab = .prepare
        vc.routeKey(keyCode: .keyboardSpacebar, chars: " ", mods: [])
        let space = await wait(8) { dial()?.loaded == true && vc.presentedViewController != nil }
        dial()?.close()
        let gone = await wait(5) { vc.presentedViewController == nil }
        check(step, shown && count > 0 && setting && popover && width == 540 && resized && cmdID != "none" && ran && closed1
              && reopened && setID != "none" && jumped && closed2 && (space || !enabled) && gone,
              "shown \(shown), actions \(count), Layer height row \(setting), popover \(popover) width \(Int(width)), resize \(resized); "
              + "run \(cmdID) -> speed_dial_run \(ran), closed \(closed1) (\(left)); reopened \(reopened), run \(setID) -> jump \(jumped), closed \(closed2); "
              + "enable_speed_dial \(enabled), Space opened \(space); closed \(gone); runs \(MainViewController.speedDialRuns)")
        #endif
    }

}

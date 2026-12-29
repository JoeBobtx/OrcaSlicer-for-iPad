import UIKit

/// T46 (2.5.1 Keyboard Shortcuts app side: MainFrame::dispatch_shortcut, the object list's Space, KBShortcutsDialog's
/// Edit / Reset with ShortcutCaptureDialog), synthetic key presses through the app's own key path:
/// - t46-tabs: Control+Tab / Control+Shift+Tab (tab_next / tab_previous from shortcuts.table: RawCtrl, as 2.5.1's Mac
///   build; ⌘Tab is not the chord) cycle the tabs with wrap-around; an auto-repeat steps again only when the shortcut repeats.
/// - t46-edit: the sheet's Edit on "Go to the Project tab" opens the capture sheet (shortcuts.capture_open); a plain D
///   is refused for a global shortcut (red, OK off), ⌥D is taken (shortcuts.capture); OK binds it (shortcuts.apply) and
///   the row shows it customized; ⌥D then selects Project. ⌥D on "Go to the Home tab" asks the reassign question:
///   Cancel keeps it, OK moves it and ⌥D selects Home; the row's Reset (shortcuts.reset) unbinds it again.
/// - t46-space: Space in the object list renames like F2 (list.key 32 -> rename, the name field opens).
extension ScriptedFlow {
    static let t46Steps = ["t46-tabs", "t46-edit", "t46-space"]

    static func partCT46(_ vc: MainViewController) async {
        await t46Tabs(vc)
        await t46Edit(vc)
        await t46Space(vc)
    }

    private static func t46Close(_ vc: MainViewController) async {
        for _ in 0..<3 where vc.topPresenter is UIAlertController {
            vc.dismissAlertForTest(); _ = await wait(2) { !(vc.topPresenter is UIAlertController) }
        }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
    }

    static func t46Tabs(_ vc: MainViewController) async {
        let app = vc.app, step = "t46-tabs"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: shortcuts.table is the core's") }
        await t46Close(vc)
        await app.loadShortcutTable()
        let matched = JSON.string(await app.run(Cmd.shortcutsMatch, ["key": 9, "mods": MainViewController.wxRawControl]) ?? [:], "key")
        let repeats = app.globalShortcut(key: 9, mods: MainViewController.wxRawControl)?.repeat ?? false
        func press(_ mods: UIKeyModifierFlags, repeating: Bool = false) async -> WindowModel.Tab {
            vc.routeKey(keyCode: .keyboardTab, chars: "\t", mods: mods, repeating: repeating)
            try? await Task.sleep(for: .milliseconds(250))
            return vc.win.tab
        }
        // The Device tab is never visited (no printer is reached from a test).
        vc.win.tab = .home
        let a = await press(.control)                     // Home -> Prepare (Control for the desktop's Ctrl)
        let b = await press(.command)                     // ⌘Tab: not the chord (RawCtrl), Prepare stays
        let c = await press([.control, .shift])           // Prepare -> Home
        let r = await press(.control, repeating: true)    // an auto-repeat
        let rWant: WindowModel.Tab = repeats ? .prepare : .home
        vc.win.tab = .project
        let d = await press(.control)                     // Project -> Home (wraps)
        let e = await press([.control, .shift])           // Home -> Project (wraps)
        vc.win.tab = .prepare
        let ok = matched == "tab_next" && a == .prepare && b == .prepare && c == .home && r == rWant && d == .home && e == .project
        check(step, ok, "match RawCtrl+Tab '\(matched)' repeat \(repeats); Home ^Tab \(a.rawValue), ⌘Tab \(b.rawValue), ^⇧Tab \(c.rawValue), "
              + "repeat \(r.rawValue); Project ^Tab \(d.rawValue), ^⇧Tab \(e.rawValue)")
    }

    static func t46Edit(_ vc: MainViewController) async {
        let app = vc.app, step = "t46-edit"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the shortcuts are the core's") }
        await t46Close(vc)
        var notes: [String] = []
        let pages = await app.run(Cmd.shortcutsPages) ?? [:]
        let all = JSON.array(pages, "pages").flatMap { JSON.array($0, "rows") }
        func id(_ name: String) -> Int { all.first { JSON.string($0, "description") == name }.map { JSON.int($0, "shortcut", -1) } ?? -1 }
        let proj = id("Go to the Project tab"), home = id("Go to the Home tab")
        guard proj >= 0, home >= 0 else { return check(step, false, "rows not found: project \(proj), home \(home)") }
        for s in [proj, home] { _ = await app.run(Cmd.shortcutsReset, ["shortcut": s]) }   // a clean start: both unbound (2.5.1 default)
        await app.loadShortcutTable()

        ShortcutsSheet.loaded = ([], 0, nil)
        vc.perform(.keyboardShortcuts)
        guard await wait(8, { ShortcutsSheet.loaded.rows > 0 && ShortcutsSheet.flowEdit != nil }) else { return check(step, false, "sheet not loaded") }
        func row(_ s: Int) -> [String: Any] { ShortcutsSheet.rowsDrawn[s] ?? [:] }
        func keys(_ s: Int) -> [String] { row(s)["keys"] as? [String] ?? [] }
        func drawn(_ k: String) -> String { JSON.string(ShortcutCaptureSheet.drawn, k) }
        func edit(_ s: Int) async -> Bool {
            ShortcutCaptureSheet.drawn = [:]
            ShortcutsSheet.flowEdit?(s)
            return await wait(6) { !drawn("title").isEmpty && KeyCaptureView.current?.window != nil }
        }
        func capture(_ chars: String, _ mods: UIKeyModifierFlags) async -> [String: Any] {
            let n = ShortcutCaptureSheet.answered
            KeyCaptureView.current?.press(.keyboardD, chars, mods)
            _ = await wait(4) { ShortcutCaptureSheet.answered > n }
            return ShortcutCaptureSheet.drawn
        }
        /// OK in the capture sheet; with `answer` the reassign question is awaited and answered by that button id.
        func confirm(answer: Int?) async -> (asked: Bool, caption: String, message: String) {
            let n = ShortcutsSheet.loads
            let ran = FlowTargets.shared.activate("capture-ok")
            var asked = false, caption = "", message = ""
            if let answer {
                asked = await wait(8) { vc.topPresenter is UIAlertController && !app.questions.isEmpty }
                let q = app.questions.first ?? [:]
                caption = JSON.string(q, "caption"); message = JSON.string(q, "message")
                let label = JSON.array(q, "buttons").first { JSON.int($0, "id") == answer }.map { JSON.string($0, "label") }
                vc.answerShownQuestion(label)
                _ = await wait(3) { !(vc.topPresenter is UIAlertController) }
            }
            _ = await wait(8) { ShortcutsSheet.loads > n }
            return (ran && (answer == nil || asked), caption, message)
        }

        // (1) Edit "Go to the Project tab": its capture sheet.
        let opened = await edit(proj)
        let title = drawn("title"), prompt = drawn("prompt"), label0 = drawn("label")
        // (2) A plain D types a character: refused for a global shortcut.
        let plain = await capture("d", [])
        let refused = JSON.bool(plain, "error") && !JSON.bool(plain, "ok") && !JSON.string(plain, "status").isEmpty
        // (3) ⌥D: taken, OK on; OK binds it with no question (the chord is free).
        let alt = await capture("d", .alternate)
        let taken = !JSON.bool(alt, "error") && JSON.bool(alt, "ok") && !JSON.string(alt, "chord").isEmpty
        let c1 = await confirm(answer: nil)
        let bound = keys(proj).contains("D") && JSON.bool(row(proj), "customized") && app.questions.isEmpty
        notes.append("edit \(opened) '\(title)' prompt '\(prompt.replacingOccurrences(of: "\n", with: " "))' label '\(label0)'; "
                     + "D -> error \(JSON.bool(plain, "error")) ok \(JSON.bool(plain, "ok")) '\(JSON.string(plain, "status").prefix(60))'; "
                     + "⌥D -> '\(JSON.string(alt, "label"))' chord '\(JSON.string(alt, "chord"))' ok \(JSON.bool(alt, "ok")); OK ran \(c1.asked) -> keys \(keys(proj)) customized \(JSON.bool(row(proj), "customized"))")
        // (4) ⌥D on the window selects Project.
        vc.win.tab = .prepare
        vc.routeKey(keyCode: .keyboardD, chars: "d", mods: .alternate)
        let toProject = await wait(2) { vc.win.tab == .project }
        vc.win.tab = .prepare
        // (5) ⌥D for "Go to the Home tab": the conflict shows; OK asks to reassign; Cancel keeps it where it was.
        _ = await edit(home)
        let conflict = await capture("d", .alternate)
        let c2 = await confirm(answer: 5101)
        let kept = keys(proj).contains("D") && !keys(home).contains("D")
        let askText = c2.caption == "Go to the Home tab" && c2.message.contains("Reassign it to")
        notes.append("home ⌥D status '\(JSON.string(conflict, "status").prefix(70))' ok \(JSON.bool(conflict, "ok")); asked \(c2.asked) '\(c2.caption)': '\(c2.message)'; Cancel kept \(kept)")
        // (6) Again, answered OK: Home holds ⌥D, Project has none; ⌥D selects Home.
        _ = await edit(home)
        _ = await capture("d", .alternate)
        let c3 = await confirm(answer: 5100)
        let moved = keys(home).contains("D") && !keys(proj).contains("D")
        vc.win.tab = .prepare
        vc.routeKey(keyCode: .keyboardD, chars: "d", mods: .alternate)
        let toHome = await wait(2) { vc.win.tab == .home }
        vc.win.tab = .prepare
        notes.append("OK asked \(c3.asked) moved \(moved) (home \(keys(home)), project \(keys(proj))); ⌥D -> Home \(toHome)")
        // (7) Reset on Home (shown while customized): unbound again, and the window no longer maps ⌥D.
        let resetShown = JSON.bool(row(home), "customized")
        let n = ShortcutsSheet.loads
        ShortcutsSheet.flowReset?(home)
        _ = await wait(6) { ShortcutsSheet.loads > n }
        let wasReset = keys(home).isEmpty && !JSON.bool(row(home), "customized") && app.globalShortcut(key: Int(UInt8(ascii: "D")), mods: MainViewController.wxAlt) == nil
        notes.append("reset shown \(resetShown) -> keys \(keys(home)) customized \(JSON.bool(row(home), "customized")), table ⌥D \(app.globalShortcut(key: 68, mods: 1)?.key ?? "none")")
        await screen("t46-edit")
        await t46Close(vc)
        for s in [proj, home] { _ = await app.run(Cmd.shortcutsReset, ["shortcut": s]) }
        await app.loadShortcutTable()
        vc.win.tab = .prepare
        check(step, opened && !title.isEmpty && !prompt.isEmpty && refused && taken && c1.asked && bound && toProject
              && JSON.bool(conflict, "ok") && c2.asked && askText && kept && c3.asked && moved && toHome && resetShown && wasReset,
              notes.joined(separator: "; "))
    }

    static func t46Space(_ vc: MainViewController) async {
        let app = vc.app, step = "t46-space"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the core answers list.key") }
        await t46Close(vc)
        vc.win.tab = .prepare; vc.win.gizmo = nil; vc.win.sidebarShown = true
        vc.win.processObjectsMode = true   // D55: the object list shows under Objects only
        if app.objects.isEmpty {
            let doc = FileManager.default.temporaryDirectory.appendingPathComponent("t46-cube.stl")
            try? cube20STL().write(to: doc, atomically: true, encoding: .utf8)
            _ = await app.importFiles([doc]); _ = await wait(10) { !app.objects.isEmpty }
            await t46Close(vc)
        }
        guard let o = app.objects.first?.id, let w = vc.view.window else { return check(step, false, "no object on the plate") }
        // A plain row tap selects it and gives the list the keys (T26 focusObject).
        if !app.listSelection.isEmpty { app.deselectAll(); _ = await wait(3) { app.listSelection.isEmpty } }
        _ = await wait(4) { FlowTargets.shared.frame("object-\(o)", in: w) != nil }
        TouchModifiers.override = []
        let tapped = FlowTargets.shared.activate("object-\(o)")
        TouchModifiers.override = nil
        let focused = await wait(4) { app.listSelection == [.object(o)] } && vc.listKeysActive
        let n = app.listKeysSent
        app.lastListKey = [:]
        vc.routeKey(keyCode: .keyboardSpacebar, chars: " ", mods: [])
        _ = await wait(3) { app.listKeysSent > n }
        let editing = await wait(3) { app.renamingRow == .object(o) }
        // listKeysSent counts the call, lastListKey is its reply.
        _ = await wait(3) { JSON.string(app.lastListKey, "action") == "rename" }
        let action = app.listKeysSent > n ? JSON.string(app.lastListKey, "action") : ""
        await screen("t46-space")
        app.renamingRow = nil
        check(step, tapped && focused && action == "rename" && editing,
              "row tap \(tapped) focused \(focused); Space -> list.key action '\(action)', name field \(editing)")
    }
}

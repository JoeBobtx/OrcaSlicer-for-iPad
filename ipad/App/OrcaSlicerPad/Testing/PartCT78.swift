import SwiftUI
import UIKit

/// T78: the desktop's Python plugins in the app. Upstream's G-code Stamp and Dock Panel samples and our own UI test
/// (Core/Tests/plugins) are installed through the Plugins window as a person would do it. FLOW_ONLY=t78.
extension ScriptedFlow {
    static let t78Steps = ["t78-install", "t78-pick", "t78-stamp", "t78-notice", "t78-overrides", "t78-dock", "t78-window", "t78-progress",
                           "t78-notify", "t78-page", "t78-remove"]

    static func partCT78(_ vc: MainViewController) async {
        #if DEBUG   // its hooks into the app are only in test builds
        let app = vc.app, store = app.settings
        guard t78Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock else {
            for s in t78Steps where want(s) { check(s, true, "mock engine: no plugins") }
            return
        }
        holdQuestions = true
        defer { holdQuestions = false }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let window: UIView = vc.view.window ?? vc.view
        let docs = NSHomeDirectory() + "/Documents/"
        let stamp = "orca_gcode_stamp_plugin_any", dock = "orca_dock_panel_plugin_any", ui = "orca_ui_test_plugin_any"
        func settle(_ ms: Int = 500) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func dialog() -> WebDialogController? { WebDialogController.open.object(forKey: "plugins") }
        var opening = "-"
        func open() async -> Bool {
            if dialog()?.loaded == true { return true }
            let t0 = Date()
            vc.perform(.plugins)
            let ok = await wait(15) { dialog()?.loaded == true }
            opening = String(format: "%.1f", Date().timeIntervalSince(t0))
            await settle()
            return ok
        }
        func closed() async -> Bool { dialog()?.close(); return await wait(6) { vc.topPresenter === vc } }
        func page(_ js: String) async -> Any? { await dialog()?.evaluate(js) }
        func until(_ s: Double, _ cond: () async -> Bool) async -> Bool {
            for _ in 0..<Int(s * 5) { if await cond() { return true }; await settle(200) }
            return await cond()
        }
        func loaded(_ key: String) async -> Bool {
            JSON.array(await app.run(Cmd.pluginsStatus, [:]) ?? [:], "enabled").contains { JSON.string($0, "key") == key && JSON.bool($0, "loaded") }
        }
        func box(_ key: String) -> String { "document.querySelector('.plugin-checkbox-input[data-plugin-key=\"\(key)\"]')" }
        /// Installs a file with the window's own command and switches the new plugin on with its checkbox.
        func install(_ key: String) async -> String {
            guard await open() else { return "no Plugins window" }
            QuestionFilePicker.testPick = URL(fileURLWithPath: docs + "plugins/\(key).py")
            _ = await page("SendMessage('install_local_plugin'); 1")
            guard await until(20, { await page("!!\(box(key))") as? Bool == true }) else { return "\(key): no row" }
            if await page("\(box(key)).checked") as? Bool != true { _ = await page("\(box(key)).click(); 1") }
            return await until(20) { await loaded(key) } ? "" : "\(key): not loaded"
        }
        /// Deletes an installed plugin through its row's menu; "" when it has no row.
        func remove(_ key: String) async -> String {
            guard await page("!!\(box(key))") as? Bool == true else { return "" }
            let t0 = Date()
            _ = await page("SendMessage('plugin_menu_action', {plugin_key: '\(key)', action: 'delete_plugin'}); 1")
            let asked = await wait(10) { vc.shownQuestionKind == "message" && vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" }
            if asked { vc.answerShownQuestion("Yes") }
            let gone = await until(10) { await page("!!\(box(key))") as? Bool != true }
            return "\(key): asked \(asked), gone \(gone) after \(String(format: "%.1f", Date().timeIntervalSince(t0))) s"
        }
        func panel(_ root: UIView, _ id: String) -> UIView? {
            if root.accessibilityIdentifier?.hasPrefix(id) ?? false, !root.isHidden { return root }
            for v in root.subviews { if let f = panel(v, id) { return f } }
            return nil
        }
        func press(_ id: String, in root: UIView?) -> Bool {
            guard let b = root.flatMap({ panel($0, id) }) as? UIButton else { return false }
            b.sendActions(for: .primaryActionTriggered)
            return true
        }
        func fresh() async {
            // "Save the project?" gets the flow's own answer; the plugins' questions are held for the checks.
            holdQuestions = false
            defer { holdQuestions = true }
            let cube = NSHomeDirectory() + "/tmp/t78-cube.stl"
            try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
            _ = await app.run(Cmd.projectLoad, ["paths": [cube], "new_project": true])
            _ = await wait(10) { app.objects.count == 1 }
        }
        func picked() -> [String] { ((store.states[.print]?.values["slicing_pipeline_plugin"] as? [Any]) ?? []).map { "\($0)" }.filter { !$0.isEmpty } }

        _ = await wait(3) { vc.presentedViewController == nil }
        await fresh()

        // The Plugins window: upstream's page, a local plugin installed from a file and switched on.
        let window0 = await open(), openedIn = opening
        for key in [stamp, dock, ui] { _ = await remove(key) }   // left by a run that was cut short: installing would ask to replace it
        let first = await install(stamp)
        await settle()
        await screen("t78-plugins")
        let title = dialog()?.title ?? "-"
        check("t78-install", window0 && first.isEmpty, "window \(window0) '\(title)' after \(openedIn) s; \(first.isEmpty ? "installed and on" : first)")
        _ = await closed()

        // The print setting: the picker question, one row per plugin.
        let mode0 = store.mode
        if mode0 == "simple" { store.setMode("expert"); _ = await wait(3) { store.mode == "expert" } }
        await store.load(.print)
        vc.showSettings(.print, page: "Others")
        _ = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
        await settle()
        store.jump(to: "slicing_pipeline_plugin", .print)
        let row = await wait(5) { FlowTargets.shared.frame("setting-slicing_pipeline_plugin-add", in: window) != nil }
        _ = FlowTargets.shared.activate("setting-slicing_pipeline_plugin-add")
        let asked = await wait(10) { vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" && !vc.topPresenter.isBeingPresented }
        await settle()
        await screen("t78-picker")
        vc.answerShownQuestion("OK")
        let set = await wait(8) { !picked().isEmpty }
        await settle(800)
        await screen("t78-setting")
        check("t78-pick", row && asked && set, "row \(row), picker \(asked), setting \(picked())")

        // Capabilities: the overrides' editor opens over the settings and closes.
        store.jump(to: "print_plugin_config_overrides", .print)
        let caps = await wait(5) { FlowTargets.shared.frame("setting-print_plugin_config_overrides", in: window) != nil }
        _ = FlowTargets.shared.activate("setting-print_plugin_config_overrides")
        func config() -> WebDialogController? { WebDialogController.open.object(forKey: "plugins_config") }
        let edits = await wait(12) { config()?.loaded == true }
        await settle(800)
        await screen("t78-overrides")
        config()?.close()
        let back = await wait(6) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
        check("t78-overrides", caps && edits && back, "button \(caps), editor \(edits), back in the settings \(back)")
        _ = await t38CloseSheets(vc)

        // The slice: the exported file is stamped.
        func slice() async -> Bool {
            app.slicePlate()
            _ = await wait(3) { app.slice.isRunning }
            return await wait(240) { !app.slice.isRunning } && app.slice == .done
        }
        let out = NSHomeDirectory() + "/tmp/t78.gcode"
        try? FileManager.default.removeItem(atPath: out)
        let sliced = await slice()
        _ = await app.run(Cmd.sliceExportGcode, ["plate": app.currentPlate, "path": out])
        let text = (try? String(contentsOfFile: out, encoding: .utf8)) ?? ""
        let stamped = text.contains("processed by the OrcaSlicer G-code Stamp plugin")
        check("t78-stamp", sliced && stamped, "sliced \(sliced), \(text.count) characters, stamp \(stamped)")

        // Switched off, the needed plugin stops the slice; the notice's link switches it on again.
        vc.win.tab = .prepare
        _ = await open()
        _ = await page("\(box(stamp)).click(); 1")
        let off = await wait(10) { app.validationErrorLink == "plugins:inactive" }
        _ = await closed()
        let link = await wait(5) { FlowTargets.shared.isDrawn("validation-link", in: window) }
        await settle()
        await screen("t78-notice")
        let words = app.validationErrorLinkText
        _ = FlowTargets.shared.activate("validation-link")
        let on = await until(20) { await loaded(stamp) }
        let gone = await wait(8) { app.validationErrorLink.isEmpty }
        check("t78-notice", off && link && on && gone, "notice \(off), link '\(words)' \(link); after it: loaded \(on), notice gone \(gone)")
        await store.load(.print)
        if let f = store.states[.print]?.values["slicing_pipeline_plugin"], !"\(f)".isEmpty {
            _ = await app.run("config.set", ["type": "print", "key": "slicing_pipeline_plugin", "value": [String]()])
        }

        // The Dock Panel sample: Run in the Plugins window, its page beside the 3D view.
        let inset0 = vc.canvasController.additionalSafeAreaInsets
        let second = await install(dock)
        _ = await page("RunScriptPlugin('\(dock)', 'Dock Panel Demo'); 1")
        let docked = await wait(15) { vc.pluginDocks.panels.values.contains { $0.content.loaded } }
        let free = await wait(6) { vc.topPresenter === vc }   // the Plugins window makes room
        func docks(_ js: String) async -> Any? { await vc.pluginDocks.panels.values.first?.content.evaluate(js) }
        let answered = await until(10) { (await docks("document.getElementById('status').textContent") as? String)?.contains("1 object(s)") ?? false }
        await settle(800)
        await screen("t78-dock")
        let insets = vc.canvasController.additionalSafeAreaInsets
        _ = await docks("document.getElementById('hide').click(); 1")
        let hidden = await wait(5) { vc.pluginDocks.panels.values.first?.shown == false && vc.canvasController.additionalSafeAreaInsets == inset0 }
        _ = await open()
        _ = await page("RunScriptPlugin('\(dock)', 'Dock Panel Demo'); 1")
        let again = await wait(6) { vc.pluginDocks.panels.values.first?.shown == true }
        _ = await closed()
        let cross = press("plugin-panel-close", in: vc.pluginDocks.panels.values.first?.view)
        let shut = await wait(6) { vc.pluginDocks.panels.isEmpty && vc.canvasController.additionalSafeAreaInsets == inset0 }
        check("t78-dock", second.isEmpty && docked && free && answered && insets.right > 200 && hidden && again && cross && shut,
              "\(second) opens \(docked), Plugins window gone \(free), page answered \(answered), room \(Int(insets.right)) pt; hides \(hidden), again \(again), closes \(cross) \(shut)")

        // A window of its own over the 3D view.
        let third = await install(ui)
        _ = await page("RunScriptPlugin('\(ui)', 'Window Test'); 1")
        let floats = await wait(15) { vc.pluginWindows.values.contains { $0.loaded } }
        _ = await wait(6) { vc.topPresenter === vc }
        func win(_ js: String) async -> Any? { await vc.pluginWindows.values.first?.evaluate(js) }
        func says(_ t: String, _ s: Double = 10) async -> Bool { await until(s) { await win("document.getElementById('status').textContent") as? String == t } }
        let hello = await says("hello from Python")
        await settle()
        await screen("t78-window")
        check("t78-window", third.isEmpty && floats && hello, "\(third) opens \(floats), page and Python talk \(hello)")

        // Its progress dialog, cancelled.
        _ = await win("orca.postMessage({command: 'progress'}); 1")
        let bar = await wait(8) { (app.plugins.progress.last?.value ?? 0) > 5 && panel(window, "plugin-progress") != nil }
        await screen("t78-progress")
        let cancel = FlowTargets.shared.activate("plugin-progress-cancel")
        let stopped = await says("cancelled")
        let clear = await wait(5) { app.plugins.progress.isEmpty && panel(window, "plugin-progress") == nil }
        check("t78-progress", bar && cancel && stopped && clear, "shown \(bar), cancel \(cancel), plugin told \(stopped), gone \(clear)")

        // Its notification with a link.
        _ = await win("orca.postMessage({command: 'notify'}); 1")
        let note = await wait(8) { app.plugins.notices.contains { $0.text.contains("A plugin's warning.") } }
        let drawn = await wait(5) { FlowTargets.shared.isDrawn("plugin-notice-link", in: window) }
        await settle()
        await screen("t78-notify")
        _ = FlowTargets.shared.activate("plugin-notice-link")
        let clicked = await says("clicked")
        let left = await wait(5) { app.plugins.notices.isEmpty }
        let x = press("plugin-panel-close", in: vc.pluginWindows.values.first?.parent?.view)
        let ended = await wait(6) { vc.pluginWindows.isEmpty }
        check("t78-notify", note && drawn && clicked && left && x && ended,
              "shown \(note) \(drawn), its click reached the plugin \(clicked), closed \(left); the window closes \(x) \(ended)")

        // Its tab after the built-in ones.
        let tab = await wait(8) { app.plugins.pages.contains { $0.name == "Test Page" } }
        let id = app.plugins.pages.first { $0.name == "Test Page" }?.id ?? "-"
        let button = await wait(5) { FlowTargets.shared.frame("tab-\(id)", in: window) != nil }
        _ = FlowTargets.shared.activate("tab-\(id)")
        let shown = await wait(10) { vc.win.tab == .plugin && vc.win.pluginControllers[id]?.loaded == true }
        let talk = await until(10) { await vc.win.pluginControllers[id]?.evaluate("document.getElementById('status').textContent") as? String == "hello from the page's plugin" }
        await settle()
        await screen("t78-page")
        check("t78-page", tab && button && shown && talk, "listed \(tab), tab \(button), opens \(shown), page and Python talk \(talk)")

        // Switched off, its tab goes; the plugins are removed again.
        _ = await open()
        _ = await page("\(box(ui)).click(); 1")
        let went = await wait(10) { !app.plugins.pages.contains { $0.id == id } && vc.win.tab == .prepare }
        var steps: [String] = []
        for key in [stamp, dock, ui] { steps.append(await remove(key)) }
        let rows = await page("document.querySelectorAll('.plugin-checkbox-input[data-plugin-key]').length") as? Int ?? -1
        await settle()
        await screen("t78-removed")
        _ = await closed()
        if mode0 == "simple" { store.setMode(mode0) }
        check("t78-remove", went && rows == 0, "tab gone \(went), plugins left \(rows); \(steps.joined(separator: ", "))")
        #endif
    }
}

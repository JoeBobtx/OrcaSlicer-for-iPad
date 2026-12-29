import UIKit

/// D52: File > New Window: the first window on Preview and the second on Prepare stay that way through every redraw of
/// either (camera, size, key window, a model opened, a new slice from either window), and so do the tabs swapped. With one
/// window left, a finished slice opens Preview as before. FLOW_ONLY=t87.
extension ScriptedFlow {
    static let t87Steps = ["t87-open", "t87-redraws", "t87-swap", "t87-close", "t87-one"]

    static func partCT87(_ vc: MainViewController) async {
        guard t87Steps.contains(where: { want($0) }) else { return }
        #if DEBUG
        let app = vc.app
        guard !app.engine.isMock, vc.canvas.viewport != nil else {
            for s in t87Steps where want(s) { check(s, app.engine.isMock, "mock engine, or no 3D view") }
            return
        }
        _ = await wait(6) { vc.presentedViewController == nil }
        let cube = NSTemporaryDirectory() + "t87-cube.stl"
        try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
        _ = await app.run(Cmd.projectLoad, ["paths": [cube], "new_project": true])
        _ = await wait(10) { !app.objects.isEmpty }
        func slice() async -> Bool {
            app.slicePlate(); _ = await wait(3) { app.slice.isRunning }
            return await wait(120) { app.plateSliced && !app.slice.isRunning }
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let sliced = await slice()
        vc.win.tab = .preview

        func others() -> [(MainViewController, UIWindowScene)] {
            UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { s in
                s.windows.compactMap { w in
                    let root = w.rootViewController
                    return ((root as? TestFrameController)?.content as? MainViewController ?? root as? MainViewController).map { ($0, s) }
                }
            }.filter { $0.0 !== vc }
        }
        // A second window opens in a space of its own while the first fills the screen, as it does in the Simulator.
        // Scripts/window-drag/run.sh makes the first smaller (it waits for this file), so that both are on screen as with an
        // external display; without it they are counted as on screen.
        let front = vc.view.window?.windowScene
        let mark = URL(fileURLWithPath: NSHomeDirectory() + "/Documents/flow/t87.window")
        func fills() -> Bool { front.map { $0.coordinateSpace.bounds.size == $0.screen.bounds.size } ?? false }
        if fills() {
            try? Data().write(to: mark)
            _ = await wait(20) { !fills() }
            try? FileManager.default.removeItem(at: mark)
            try? await Task.sleep(for: .seconds(2))
        }
        let before = others().count
        vc.perform(.newWindow)
        _ = await wait(15) { others().count > before }
        guard let (second, scene) = others().last, others().count > before else {
            for s in t87Steps where want(s) { check(s, false, "no second window came up") }
            return
        }
        _ = await wait(5) { second.canvas.bounds.width > 0 }
        func onScreen() -> Bool { [front, scene].allSatisfy { $0?.activationState == .foregroundActive || $0?.activationState == .foregroundInactive } }
        try? await Task.sleep(for: .seconds(2))
        let both = await wait(5) { onScreen() }
        MainViewController.testAllOnScreen = !both
        defer { MainViewController.testAllOnScreen = false }
        func states() -> String { [front, scene].map { "\($0?.activationState.rawValue ?? 9) \($0?.coordinateSpace.bounds.size ?? .zero)" }.joined(separator: " | ") }
        second.win.tab = .prepare

        var tabs = ""
        /// What each window's last frame showed ("P" the toolpaths, "O" the objects), each drawn twice in turn.
        func shown() async -> String {
            try? await Task.sleep(for: .milliseconds(400))
            var s = ""
            for _ in 0..<2 {
                for c in [vc.canvas, second.canvas] {
                    _ = c.viewport.drawFrame()
                    s += (c.viewport.frameStats?()["preview"] as? NSNumber)?.boolValue == true ? "P" : "O"
                }
            }
            tabs = [vc, second].map { $0.win.tab.rawValue }.joined(separator: "+")
            return s
        }
        let opened = await shown()
        check("t87-open", sliced && opened == "POPO", "sliced \(sliced); both on screen \(both ? "true" : "false, counted as") (\(states())); first on Preview, second on Prepare: \(opened)")
        await screen("t87-second")

        var seen: [(String, String)] = []
        func after(_ what: String, _ change: () async -> Void) async { await change(); let s = await shown(); seen.append((what, tabs == "Preview+Prepare" ? s : s + " " + tabs)); log("t87 \(what): \(s) \(tabs), scenes \(states())") }
        await after("second's camera") { second.canvas.setView("top") }
        await after("first's camera") { vc.canvas.setView("front") }
        let frames = [vc, second].compactMap { $0.parent as? TestFrameController }
        await after("both resized") { for f in frames { f.setSize(width: 700, height: 600) } }
        await after("and back") { for f in frames { f.setSize(width: nil, height: nil) } }
        await after("second key") { second.view.window?.makeKey(); second.canvas.setKeyWindow(true) }
        await after("first key") { vc.view.window?.makeKey(); vc.canvas.setKeyWindow(true) }
        // opened as from Files, which asks for Prepare
        await after("a second cube") { vc.openExternal([URL(fileURLWithPath: cube)]); _ = await wait(10) { app.objects.count == 2 } }
        // a changed plate has no result: Preview shows its objects until the slice is done, as with one window
        let resliced = await slice()
        await after("a new slice") {}
        // the same from the Prepare window, as with the iPad's own window on Prepare
        await after("second key again") { second.view.window?.makeKey(); second.markActiveWindow() }
        await after("a third cube") { second.openExternal([URL(fileURLWithPath: cube)]); _ = await wait(10) { app.objects.count == 3 } }
        let third = await slice()
        await after("its slice") {}
        let bad = seen.filter { $0.1 != "POPO" && !($0.0.hasSuffix("cube") && $0.1 == "OOOO") }
        check("t87-redraws", resliced && third && frames.count == 2 && bad.isEmpty, seen.map { "\($0.0) \($0.1)" }.joined(separator: ", ") + "; " + states())

        vc.win.tab = .prepare; second.win.tab = .preview
        let swapped = await shown()
        second.canvas.setView("iso"); vc.canvas.setView("iso")
        let again = await shown()
        check("t87-swap", swapped == "OPOP" && again == "OPOP", "first on Prepare, second on Preview: \(swapped), after both cameras moved \(again)")
        await screen("t87-swap")
        func toFront(_ s: UIWindowScene?) {
            if let s { UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(session: s.session)) { log("t87 front: \($0.localizedDescription)") } }
        }
        // D58: each zoomed in close. The two windows lie over each other, so each comes to the front for its screenshots;
        // measured left of the middle, where two of the cubes meet
        if both && wantsScreens {
            var close: [Double] = []
            for (c, s, name) in [(vc.canvas, front, "t87-close-prepare"), (second.canvas, scene, "t87-close-preview")] {
                toFront(s); try? await Task.sleep(for: .seconds(2))
                close.append(await filled(c, name, x: 0.27))
            }
            check("t87-close", close.allSatisfy { $0 > 0.9 },
                  "zoomed in close, the model fills \(close.map { String(format: "%.3f", $0) }) of the first window (Prepare) and the second (Preview)")
        } else { check("t87-close", !both, both ? "no screenshots" : "one window on screen: t88 checks it") }
        MainViewController.testAllOnScreen = false
        // the first window in front before the second closes, else iPadOS suspends the app
        toFront(front)
        _ = await wait(8) { front?.activationState == .foregroundActive }
        UIApplication.shared.requestSceneSessionDestruction(scene.session, options: nil) { log("t87 close: \($0.localizedDescription)") }
        let closed = await wait(10) { others().count == before }
        // the closed window's controller is still held here, with the tab it had
        let gone = "the other closed \(closed), its scene \(UIApplication.shared.connectedScenes.contains(scene) ? "still connected" : "gone"), state \(scene.activationState.rawValue), tab \(second.win.tab.rawValue)"

        let left = await wait(5) { front?.activationState == .foregroundActive }
        vc.win.tab = .preview
        vc.openExternal([URL(fileURLWithPath: cube)]); _ = await wait(10) { app.objects.count == 4 }
        let loaded = vc.win.tab
        let last = await slice()
        _ = await wait(5) { vc.win.tab == .preview }
        check("t87-one", closed && last && loaded == .prepare && vc.win.tab == .preview,
              "one window left (on screen \(left); \(gone)): a load opens \(loaded.rawValue), its slice (\(last)) opens \(vc.win.tab.rawValue)")
        #else
        for s in t87Steps where want(s) { check(s, false, "a Debug build runs this") }
        #endif
    }
}

import UIKit

/// D58: zoomed in close, a model stays whole: nothing in front of the middle of the view is cut away, in Prepare (both
/// cameras), with the section view and in Preview; a finger still picks the object there. FLOW_ONLY=t88.
extension ScriptedFlow {
    static let t88Steps = ["t88-prepare", "t88-section", "t88-preview"]

    /// The share of the middle of the canvas that shows something else than the empty view, with the camera `zoom` times
    /// closer than "fit all" (the front view, two fingers' last step included), from screenshots: its window must be in front.
    /// `x`: where across the canvas to pinch and measure instead of its middle (Preview's legend covers that).
    static func filled(_ c: CanvasView, _ name: String, zoom: CGFloat = 40, view: String = "front", x: CGFloat = 0.5) async -> Double {
        func settle() async { c.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(900)) }
        /// The middle of the canvas as fractions of the screenshot.
        func middle() -> CGRect {
            let r = c.bounds.insetBy(dx: c.bounds.width * 0.38, dy: c.bounds.height * 0.38).offsetBy(dx: c.bounds.width * (x - 0.5), dy: 0)
            guard let w = c.window, let scene = w.windowScene else { return .zero }
            let screen = scene.screen, full = scene.coordinateSpace.bounds.size == screen.bounds.size
            var f = w.convert(c.convert(r, to: w), to: screen.coordinateSpace), s = screen.bounds.size
            if full, let root = mainView(of: c) { f = c.convert(r, to: root); s = root.bounds.size }   // upright, also in the emulated landscape
            return CGRect(x: f.minX / s.width, y: f.minY / s.height, width: f.width / s.width, height: f.height / s.height)
        }
        c.setView(view); c.zoom(to: "all")
        for _ in 0..<40 { c.viewport.pan(byDX: 0, dy: c.bounds.height) }
        await settle(); await screen(name + "-empty")
        c.setView(view); c.zoom(to: "all")
        c.viewport.zoom(by: zoom / 2, atX: c.bounds.midX, y: c.bounds.midY)
        let m = CGPoint(x: c.bounds.width * x, y: c.bounds.midY)
        let t = SyntheticTouch(c)   // the last step with two fingers
        t.down(0, at: CGPoint(x: m.x - 40, y: m.y)); t.down(1, at: CGPoint(x: m.x + 40, y: m.y)); try? await Task.sleep(for: .milliseconds(40))
        for i in 1...8 {
            let d = 40 + 5 * CGFloat(i)
            t.move([0: CGPoint(x: m.x - d, y: m.y), 1: CGPoint(x: m.x + d, y: m.y)]); try? await Task.sleep(for: .milliseconds(20))
        }
        t.up(0); t.up(1); try? await Task.sleep(for: .milliseconds(80))
        await settle(); await screen(name)
        guard let empty = shot(name + "-empty"), let close = shot(name) else { return -1 }
        let a = middle(), all = Double(close.w) * a.width * Double(close.h) * a.height
        return all > 0 ? Double(close.diff(empty, a)) / all : -1
    }

    private static func mainView(of c: UIView) -> UIView? {
        var r: UIResponder? = c
        while let n = r { if let vc = n as? MainViewController { return vc.view }; r = n.next }
        return nil
    }

    static func partCT88(_ vc: MainViewController) async {
        guard t88Steps.contains(where: { want($0) }) else { return }
        let app = vc.app, canvas = vc.canvas
        guard !app.engine.isMock, let vp = canvas.viewport, wantsScreens else {
            for s in t88Steps where want(s) { check(s, app.engine.isMock, "mock engine, no 3D view or no screenshots") }
            return
        }
        _ = await wait(6) { vc.presentedViewController == nil }
        let cube = NSTemporaryDirectory() + "t88-cube.stl"
        try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
        _ = await app.run(Cmd.projectLoad, ["paths": [cube], "new_project": true])
        _ = await wait(10) { !app.objects.isEmpty }
        vc.win.tab = .prepare; vc.win.gizmo = nil; app.deselectAll()
        await app.refreshViewOptions()
        let perspective = JSON.bool(app.viewOptions, "use_perspective_camera", true), auto = JSON.bool(app.viewOptions, "auto_perspective")
        func option(_ k: String, _ on: Bool) async { app.setViewOption(k, on); _ = await wait(3) { JSON.bool(app.viewOptions, k, !on) == on } }
        func picked() -> String { JSON.string(vp.pickAt(x: canvas.bounds.midX, y: canvas.bounds.midY), "kind") }
        func text(_ d: Double) -> String { String(format: "%.3f", d) }
        await option("auto_perspective", false)

        if want("t88-prepare") {
            await option("use_perspective_camera", false)
            let o = await filled(canvas, "t88-ortho"), oPick = picked()
            await option("use_perspective_camera", true)
            let p = await filled(canvas, "t88-perspective"), pPick = picked()
            let iso = await filled(canvas, "t88-iso", view: "iso")
            check("t88-prepare", o > 0.97 && p > 0.97 && iso > 0.97 && oPick == "object" && pPick == "object",
                  "the cube fills \(text(o)) of the middle in Orthographic, \(text(p)) in Perspective, \(text(iso)) in the default view; picked there: \(oPick), \(pPick)")
        }
        if want("t88-section") {
            canvas.setView("front"); app.setSectionRatio(0.5)
            _ = await wait(3) { app.sectionActive }
            try? await Task.sleep(for: .milliseconds(500))
            let s = await filled(canvas, "t88-section"), on = app.sectionActive
            app.setSectionRatio(0); _ = await wait(3) { !app.sectionActive }
            check("t88-section", on && s > 0.97, "section view \(on): the cut face fills \(text(s)) of the middle")
        }
        if want("t88-preview") {
            app.slicePlate(); _ = await wait(3) { app.slice.isRunning }
            let sliced = await wait(120) { app.plateSliced && !app.slice.isRunning }
            vc.win.tab = .preview; try? await Task.sleep(for: .seconds(1))
            let v = await filled(canvas, "t88-preview", x: 0.27)
            check("t88-preview", sliced && v > 0.9, "sliced \(sliced): the toolpaths fill \(text(v)) of the middle")
            vc.win.tab = .prepare
        }
        await option("use_perspective_camera", perspective); await option("auto_perspective", auto)
        canvas.setView("iso"); canvas.zoom(to: "plate")
        _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
    }
}

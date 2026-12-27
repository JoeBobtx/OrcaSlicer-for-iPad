import UIKit

/// T86: with "More Space" the panel has fewer pixels than the interface's 2x: the 3D view is drawn with the panel's own,
/// and touches, labels and the picture's size stay where they were. FLOW_ONLY=t86.
extension ScriptedFlow {
    static let t86Steps = ["t86-scale", "t86-touch", "t86-late"]

    static func partCT86(_ vc: MainViewController) async {
        guard t86Steps.contains(where: { want($0) }) else { return }
        // the 11-inch iPad with More Space (2420 pixels for 1408 points), a usual one, one with Larger Text, no screen
        let rule = [CanvasView.drawingScale(display: 2, native: 2420.0 / 1408), CanvasView.drawingScale(display: 2, native: 2),
                    CanvasView.drawingScale(display: 2, native: 2.36), CanvasView.drawingScale(display: 2, native: 0)]
        let ruled = abs(rule[0] - 1.71875) < 1e-6 && rule[1...] == [2, 2, 2]
        #if DEBUG
        let app = vc.app, canvas = vc.canvas
        guard !app.engine.isMock, let vp = canvas.viewport else {
            for s in t86Steps where want(s) { check(s, app.engine.isMock && ruled, "mock engine, or no 3D view") }
            return
        }
        _ = await wait(6) { vc.presentedViewController == nil }
        let cube = NSTemporaryDirectory() + "t86-cube.stl"
        try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
        _ = await app.run(Cmd.projectLoad, ["paths": [cube], "new_project": true])
        _ = await wait(10) { !app.objects.isEmpty }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let labels = JSON.bool(app.viewOptions, "labels")
        if !labels { vc.perform(.showLabels); _ = await wait(3) { JSON.bool(app.viewOptions, "labels") } }

        /// The label's centre in points, the drawing's size in pixels and what a finger on the label selects.
        func look(_ native: CGFloat?) async -> (at: CGPoint, size: CGSize, tapped: Bool, missed: Bool) {
            canvas.nativeScaleForTests = native
            canvas.layoutIfNeeded()
            canvas.setView("top"); canvas.zoom(to: "plate"); canvas.setNeedsRedraw()
            try? await Task.sleep(for: .milliseconds(700))
            let at = JSON.array(vp.overlay(), "labels").first.map { JSON.doubles($0, "at") } ?? []
            guard at.count == 2 else { return (.zero, canvas.metalLayer.drawableSize, false, false) }
            let p = CGPoint(x: at[0] / canvas.contentScaleFactor, y: at[1] / canvas.contentScaleFactor)
            app.deselectAll(); _ = await wait(2) { app.selection.isEmpty }
            let touch = SyntheticTouch(canvas)
            await touch.tap(at: p)
            let tapped = await wait(2) { !app.selection.isEmpty }
            await touch.tap(at: CGPoint(x: p.x + 90, y: p.y))   // beside the cube: nothing stays selected
            let missed = await wait(2) { app.selection.isEmpty }
            return (p, canvas.metalLayer.drawableSize, tapped, missed)
        }
        let full = await look(nil), native = await look(2420.0 / 1408)
        await screen("t86-native")
        let b = canvas.bounds.size
        func sized(_ s: CGSize, _ scale: CGFloat) -> Bool { abs(s.width - b.width * scale) <= 1 && abs(s.height - b.height * scale) <= 1 }
        check("t86-scale", ruled && sized(full.size, 2) && sized(native.size, 2420.0 / 1408),
              "rule \(rule); \(Int(b.width)) x \(Int(b.height)) pt drawn at \(full.size), with More Space at \(native.size)")
        check("t86-touch", full.tapped && full.missed && native.tapped && native.missed && hypot(full.at.x - native.at.x, full.at.y - native.at.y) < 2,
              "label at \(full.at) / \(native.at) pt; tap selects \(full.tapped) / \(native.tapped), beside it nothing \(full.missed) / \(native.missed)")
        canvas.nativeScaleForTests = nil
        if want("t86-late") {
            // A project state the core wrote before a slice ended, applied after its "done": the plate stays sliced.
            let old = (try? await app.engine.call(Cmd.projectState)) ?? [:], asked = app.slicesEnded, outdated = app.outdatedStates
            app.slicePlate(); _ = await wait(3) { app.slice.isRunning }
            let sliced = await wait(120) { app.plateSliced && !app.slice.isRunning }
            await app.applyProjectReply(old, asked: asked)
            let oldSliced = JSON.array(old, "plates").contains { JSON.bool($0, "sliced") }
            check("t86-late", !old.isEmpty && !oldSliced && sliced && app.plateSliced && app.outdatedStates == outdated + 1 && app.slicesEnded == asked + 1,
                  "sliced \(sliced), after an older state \(app.plateSliced); asked again \(app.outdatedStates - outdated) time")
        }
        if !labels { vc.perform(.showLabels) }
        _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
        #else
        for s in t86Steps where want(s) { check(s, ruled, "rule \(rule)") }
        #endif
    }
}

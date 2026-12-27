import UIKit

/// FLOW_ONLY=t63 (feature list T63): Variable layer height (2.5.1 GLCanvas3D::LayersEditing) on the real core.
/// - t63-panel: the toolbar button follows the selection (one object), opens the panel, and its buttons and sliders
///   change the profile: Adaptive, Smooth, Reset, each one undo step; the values keep the desktop's ranges.
/// - t63-touch: a finger held on the bar adds detail while it is down, moves with it, and is one undo step that leaves
///   the camera and the selection alone; the picked action (Remove detail) and a mouse button's action count; the wheel over
///   the bar changes the edited band; a tap on the empty bed keeps the object selected; no menu on a long press.
/// - t63-close: Done, and nothing selected, close the tool and its bar.
extension ScriptedFlow {
    static let t63Steps = ["t63-panel", "t63-touch", "t63-close"]

    static func partCT63(_ vc: MainViewController) async {
        let app = vc.app
        guard !app.engine.isMock else {
            for s in t63Steps where want(s) { check(s, true, "mock engine: the layer heights are the core's") }
            return
        }
        guard t63Steps.contains(where: { want($0) }) else { return }
        let canvas = vc.canvas, router = canvas.router!, gizmo = LayersPanelView.gizmo
        vc.win.tab = .prepare; vc.win.gizmo = nil
        guard let vp = canvas.viewport else { return }
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func profile() async -> [Double] { JSON.doubles(await app.run("vlh.state", ["profile": true]) ?? [:], "profile") }
        func heights(_ p: [Double]) -> (Double, Double) {
            let h = stride(from: 1, to: p.count, by: 2).map { p[$0] }
            return (h.min() ?? 0, h.max() ?? 0)
        }
        func undoName() async -> String { JSON.string(await app.run("project.state") ?? [:], "undo_name") }
        func bar(_ fx: Double, _ fy: Double) -> CGPoint {
            let b = (ToolState.layers.s["bar"] as? [NSNumber])?.map(\.doubleValue) ?? [0, 0, 0, 0]
            guard b.count == 4 else { return .zero }
            return CGPoint(x: (b[0] + (b[2] - b[0]) * fx) * canvas.bounds.width, y: (b[1] + (b[3] - b[1]) * fy) * canvas.bounds.height)
        }
        func cameraPrint() -> String {
            let b = canvas.bounds
            var s = ""
            for gy in 1..<8 { for gx in 1..<10 {
                let k = vp.pickAt(x: b.width * CGFloat(gx) / 10, y: b.height * CGFloat(gy) / 8)
                let pt = JSON.doubles(k, "point").map { String(format: "%.0f", $0) }.joined(separator: ",")
                s += "\(JSON.int(k, "obj", -1))@\(pt);"
            } }
            return s
        }
        func press(_ id: String) -> Bool { FlowTargets.shared.activate(id) }

        app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        // the toolbar follows the selection one run-loop turn later: a tap before that would open the tool
        let offAtFirst = await wait(3) { !vc.canvasController.isToolEnabled("layersediting") }
        let n = app.objects.count
        _ = await app.run("object.add_shape", ["shape": "Cylinder"])
        _ = await wait(8) { app.objects.count == n + 1 }
        let id = app.objects.last?.id ?? 0
        app.select(object: id); _ = await wait(3) { app.selection == [id] }
        _ = await wait(3) { vc.canvasController.isToolEnabled("layersediting") }
        let onNow = vc.canvasController.tapTool("layersediting")
        let open = await wait(5) { vc.win.gizmo == gizmo && JSON.bool(ToolState.layers.s, "enabled") && FlowTargets.shared.isDrawn("layers-adaptive", in: vc.view.window!) }
        canvas.zoom(to: "selection"); await settle(500)

        if want("t63-panel") {
            let p0 = await profile(), h0 = heights(p0)
            let resetOff = !JSON.bool(ToolState.layers.s, "reset_enabled")
            let a = press("layers-adaptive")
            _ = await wait(6) { JSON.bool(ToolState.layers.s, "reset_enabled") }
            let p1 = await profile(), h1 = heights(p1), u1 = await undoName()
            await both(vc, "t63-panel")
            let b = press("layers-smooth")
            await settle(700)
            let p2 = await profile(), u2 = await undoName()
            let c = press("layers-keep-min")
            _ = await wait(3) { JSON.bool(ToolState.layers.s, "keep_min") }
            let keep = JSON.bool(ToolState.layers.s, "keep_min")
            ToolState.layers.set(app, "vlh.command", ["what": "set", "radius": 40, "quality": 0.2])
            _ = await wait(3) { JSON.int(ToolState.layers.s, "radius") == 10 }
            let radius = JSON.int(ToolState.layers.s, "radius"), quality = JSON.double(ToolState.layers.s, "adaptive_quality")
            let d = press("layers-reset")
            let resetDone = await wait(5) { !JSON.bool(ToolState.layers.s, "reset_enabled") }
            let p3 = await profile(), h3 = heights(p3), u3 = await undoName()
            _ = press("layers-help"); await settle(300)
            let help = FlowTargets.shared.frame("layers-shortcuts", in: vc.view.window!) != nil
            await screen("t63-help")
            _ = press("layers-help"); _ = press("layers-keep-min")
            let ok = offAtFirst && onNow && open && resetOff && a && b && c && d && p1 != p0 && h1.1 - h1.0 > 0.02 && p2 != p1 && keep
                && radius == 10 && abs(quality - 0.2) < 0.001 && resetDone && abs(h3.0 - h0.0) < 0.001 && abs(h3.1 - h0.1) < 0.001 && help
                && u1.hasSuffix("Adaptive") && u2.contains("Smooth") && u3.hasSuffix("Reset")
            check("t63-panel", ok, "button off without a selection \(offAtFirst), on with one \(onNow), opened \(open); reset off at first \(resetOff); adaptive \(a): "
                + "\(h0) → \(h1) \"\(u1)\"; smooth \(b) changed \(p2 != p1) \"\(u2)\"; keep min \(c) \(keep); radius 40 → \(radius), quality \(quality); "
                + "reset \(d) \(resetDone) \(h3) \"\(u3)\"; shortcuts \(help)")
        }

        if want("t63-touch") {
            await ToolState.layers.load(app, "vlh.state")
            ToolState.layers.set(app, "vlh.command", ["what": "set", "touch_action": 0, "band_width": 2]); await settle(500)
            let touch = SyntheticTouch(canvas)
            let p0 = await profile(), u0 = await undoName(), cam0 = cameraPrint()
            let mid = bar(0.5, 0.5), up = bar(0.5, 0.35)
            touch.down(0, at: mid)
            let held = await wait(2) { router.layersHeld }
            try? await Task.sleep(for: .milliseconds(500))
            await screen("t63-touch")
            for i in 1...5 { touch.move([0: CGPoint(x: mid.x, y: mid.y + (up.y - mid.y) * CGFloat(i) / 5)]); try? await Task.sleep(for: .milliseconds(120)) }
            touch.up(0)
            let let_go = await wait(2) { !router.layersHeld }
            await settle(700)
            let p1 = await profile(), h1 = heights(p1), u1 = await undoName(), cam1 = cameraPrint()
            let kept = app.selection == [id] && vc.win.gizmo == gizmo
            _ = await app.run("project.undo"); await settle(700)
            let p2 = await profile(), stillOpen = vc.win.gizmo == gizmo

            // Remove detail picked in the panel, then the right mouse button's own action while "Add detail" is picked
            _ = press("layers-action-1"); _ = await wait(3) { JSON.int(ToolState.layers.s, "touch_action") == 1 }
            touch.down(0, at: mid); try? await Task.sleep(for: .milliseconds(600)); touch.up(0); await settle(600)
            let h3 = heights(await profile())
            _ = press("layers-action-0"); _ = press("layers-reset"); await settle(600)
            let right = InputRouter.layersAction(buttons: .secondary, shift: false), shiftLeft = InputRouter.layersAction(buttons: .primary, shift: true)
            let took = router.layersDown(at: mid, action: right)
            try? await Task.sleep(for: .milliseconds(600)); router.layersUp(); await settle(600)
            let h4 = heights(await profile())
            let offBar = router.layersDown(at: CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), action: -1)
            _ = press("layers-reset"); await settle(600)

            // The wheel over the bar: one notch is a tenth of the band; beside the bar it zooms
            router.scroll(by: CGPoint(x: 0, y: 10), at: mid, alt: false)
            _ = await wait(3) { abs(JSON.double(ToolState.layers.s, "band_width") - 2.2) < 0.01 }
            let band = JSON.double(ToolState.layers.s, "band_width")
            // A click on the empty bed keeps the object; a long press on the bar opens no menu
            canvas.zoom(to: "plate"); await settle(500)   // zoomed on the object there may be no free bed in view
            var bed = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.maxY - 140), bedKind = ""
            search: for fy in stride(from: 0.9, to: 0.3, by: -0.1) { for fx in stride(from: 0.35, to: 0.9, by: 0.05) {
                let q = CGPoint(x: canvas.bounds.width * fx, y: canvas.bounds.height * fy)
                bedKind = JSON.string(vp.pickAt(x: q.x, y: q.y), "kind")
                if bedKind != "object", bedKind != "busy" { bed = q; break search }
            } }
            let before = app.selection == [id]
            router.click(at: bed, flags: []); await settle(500)
            let bedKept = app.selection == [id]
            touch.down(0, at: mid); try? await Task.sleep(for: .milliseconds(1100))
            let noMenu = vc.presentedViewController == nil && !(vc.view.window?.subviews.contains { NSStringFromClass(type(of: $0)).contains("ContextMenu") } ?? false)
            touch.up(0); await settle(400)
            _ = press("layers-reset"); await settle(500)
            let ok = held && let_go && h1.0 < 0.19 && p1 != p0 && cam0 == cam1 && kept && u1.hasSuffix("Manual edit") && stillOpen && p2 == p0
                && h3.1 > 0.21 && took && right == 1 && shiftLeft == 2 && h4.1 > 0.21 && !offBar && abs(band - 2.2) < 0.01 && bedKept && noMenu
            check("t63-touch", ok, "held \(held), let go \(let_go); add detail \(h1), \"\(u0)\" → \"\(u1)\", camera kept \(cam0 == cam1), selection and tool kept \(kept); "
                + "one undo brings it back \(p2 == p0), still open \(stillOpen); remove detail \(h3); right button \(took) \(h4), Shift+left action \(shiftLeft); "
                + "beside the bar taken \(offBar); wheel band \(band); empty bed (\(bedKind) at \(bed)) keeps the object \(before) \(bedKept) \(app.selection); no menu \(noMenu)")
        }

        if want("t63-close") {
            let done = press("layers-done")
            let closed = await wait(3) { vc.win.gizmo == nil }
            await settle(400)
            let off = !JSON.bool(await app.run("vlh.state") ?? [:], "enabled")
            _ = vc.canvasController.tapTool("layersediting")
            let again = await wait(4) { vc.win.gizmo == gizmo && JSON.bool(ToolState.layers.s, "enabled") }
            app.deselectAll()
            let gone = await wait(4) { vc.win.gizmo == nil }
            await settle(400)
            let off2 = !JSON.bool(await app.run("vlh.state") ?? [:], "enabled")
            await screen("t63-close")
            check("t63-close", done && closed && off && again && gone && off2, "Done \(done) closed \(closed), core off \(off); opened again \(again); nothing selected closes it \(gone), core off \(off2)")
        }
        vc.win.gizmo = nil
        app.select(object: id); _ = await wait(3) { app.selection == [id] }
        app.deleteSelected(); _ = await wait(4) { app.objects.count == n }
    }
}

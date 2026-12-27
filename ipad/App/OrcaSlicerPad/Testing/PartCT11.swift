import UIKit

/// FLOW_ONLY=t11 (feature list T11): the painting gizmos' panel with real touches. The toolbar opens Support
/// painting, a finger paints across Benchy, Erase all clears it, the Pencil's double tap toggles Erase, a tool
/// button swaps the slider, Color painting picks a filament, and Done closes the painter.
extension ScriptedFlow {
    static let t11Steps = ["t11-open", "t11-paint", "t11-erase-all", "t11-pencil", "t11-tools", "t11-mmu", "t11-done"]

    /// A SwiftUI control's frame in `view`, found by its accessibility identifier.
    static func axFrame(_ id: String, in view: UIView) -> CGRect? {
        if let f = FlowTargets.shared.frame(id, in: view) { return f }
        func walk(_ o: NSObject, _ depth: Int) -> CGRect? {
            if depth > 60 { return nil }
            if (o as? UIAccessibilityIdentification)?.accessibilityIdentifier == id { return o.accessibilityFrame }
            var kids: [NSObject] = (o as? UIView)?.subviews ?? []
            if let els = o.accessibilityElements as? [NSObject] { kids += els } else {
                let n = o.accessibilityElementCount()
                if n != NSNotFound, n > 0 { kids += (0..<n).compactMap { o.accessibilityElement(at: $0) as? NSObject } }
            }
            for k in kids { if let f = walk(k, depth + 1) { return f } }
            return nil
        }
        guard let f = walk(view, 0), let screen = view.window?.screen else { return nil }
        return view.convert(f, from: screen.coordinateSpace)   // accessibilityFrame is in screen coordinates
    }

    static func partCT11(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, let benchy = app.objects.last?.id else {
            for s in t11Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core paints" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas, vp = canvas.viewport!, paint = PaintModel.shared
        func settle(_ ms: Int = 600) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        /// A real finger on a panel control.
        var lastHit = ""
        /// A panel control: on screen and not covered (the hit test at its centre lands in the view that holds
        /// it), then its own action. SwiftUI ignores SyntheticTouch's HID touches (UIKit's recognisers, the
        /// toolbar and the canvas stroke take them), so the control's registered action stands in for the finger.
        func tap(_ id: String) async -> Bool {
            guard let f = axFrame(id, in: vc.view) else { lastHit = "\(id) not found"; return false }
            let p = CGPoint(x: f.midX, y: f.midY)
            let visible = FlowTargets.shared.isUncovered(id, at: p, in: vc.view)
            let ran = visible && FlowTargets.shared.activate(id)
            lastHit = "\(id) at \(Int(p.x)),\(Int(p.y)) uncovered \(visible), action ran \(ran)"
            await settle(500)
            return ran
        }
        func painted(_ key: String) async -> Bool {
            let objs = JSON.array(await app.run("project.state"), "objects")
            let o = objs.first { JSON.int($0, "id", -1) == benchy } ?? (benchy < objs.count ? objs[benchy] : nil)
            return JSON.bool(o, key)
        }

        app.select(object: benchy); _ = await wait(3) { app.selection.contains(benchy) }
        canvas.setView("top"); canvas.zoom(to: "all"); await settle(900)

        if want("t11-open") {
            let tapped = vc.canvasController.tapTool("support")
            let open = await wait(4) { vc.win.gizmo == "Support painting" }
            let loaded = await wait(4) { paint.kind == "support" && JSON.int(paint.state, "object", -1) >= 0 }
            await settle()
            let panel = axFrame("paint-panel", in: vc.view) != nil
            check("t11-open", tapped && open && loaded && panel,
                  "toolbar tap \(tapped), gizmo \(vc.win.gizmo ?? "none"), kind \(paint.kind), object \(JSON.int(paint.state, "object", -1)), panel shown \(panel)")
        }

        if want("t11-paint") {
            // A finger drags across Benchy's middle: the core's stroke enforces supports there.
            _ = await tap("paint-mode-0")
            let bd = canvas.bounds
            var hull: [CGPoint] = []
            for y in stride(from: bd.minY + 20, to: bd.maxY - 20, by: 8) { for x in stride(from: bd.minX + 20, to: bd.maxX - 20, by: 8) {
                let k = vp.pickAt(x: x, y: y)
                if JSON.string(k, "kind") == "object", JSON.int(k, "obj", -1) == benchy { hull.append(CGPoint(x: x, y: y)) }
            } }
            var ok = false
            if let lo = hull.map(\.x).min(), let hi = hull.map(\.x).max() {
                let midY = hull.map(\.y).reduce(0, +) / CGFloat(hull.count)
                let row = hull.filter { abs($0.y - midY) < 6 }
                let a = row.min { $0.x < $1.x } ?? CGPoint(x: lo, y: midY), b = row.max { $0.x < $1.x } ?? CGPoint(x: hi, y: midY)
                await SyntheticTouch(canvas).drag(0, from: CGPoint(x: a.x + 6, y: a.y), to: CGPoint(x: b.x - 6, y: b.y), steps: 16)
                await settle(900)
                ok = await painted("supports_painted")
            }
            check("t11-paint", ok, "Benchy found at \(hull.count) points; supports_painted after the stroke \(ok)")
        }

        if want("t11-erase-all") {
            let tapped = await tap("paint-erase-all")
            await settle(600)
            let left = await painted("supports_painted")
            check("t11-erase-all", tapped && !left, "Erase all tapped \(tapped); supports_painted after it \(left); \(lastHit)")
        }

        if want("t11-pencil") {
            // The Erase button with a finger, then the Pencil's double tap (switch eraser) toggles Erase off and on.
            _ = await tap("paint-mode-0")
            let eraseTap = await tap("paint-mode-2") ? await wait(3) { paint.mode == 2 } : false
            paint.pencil(app, action: .switchEraser); let off = await wait(3) { paint.mode == 0 }
            paint.pencil(app, action: .switchEraser); let on = await wait(3) { paint.mode == 2 }
            paint.pencil(app, action: .switchPrevious); let back = await wait(3) { paint.mode == 0 }
            check("t11-pencil", eraseTap && off && on && back,
                  "Erase button \(eraseTap); Pencil tap: off \(off), on \(on); switch previous back to Enforce \(back)")
        }

        if want("t11-tools") {
            let brush = axFrame("paint-slider-radius", in: vc.view) != nil
            let tapped = await tap("paint-tool-fill")
            let fill = await wait(3) { JSON.string(paint.state, "tool") == "fill" }
            await settle()
            let angle = axFrame("paint-slider-smart_fill_angle", in: vc.view) != nil, gone = axFrame("paint-slider-radius", in: vc.view) == nil
            _ = await tap("paint-tool-circle")
            check("t11-tools", brush && tapped && fill && angle && gone,
                  "Brush size shown first \(brush); Fill tapped \(tapped), tool \(JSON.string(paint.state, "tool")); Smart fill angle shown \(angle), Brush size hidden \(gone)")
        }

        if want("t11-mmu") {
            // Colour painting needs two filaments (GLGizmoMmuSegmentation::on_is_activable): add one, as the sidebar +.
            let added = app.filaments.count < 2
            if added { app.act(Cmd.filamentCount, ["delta": 1]); _ = await wait(5) { app.filaments.count >= 2 }; await settle() }
            defer { if added { app.act(Cmd.filamentCount, ["delta": -1]) } }
            let switched = vc.canvasController.tapTool("mmu")
            let open = await wait(4) { vc.win.gizmo == "Color painting" }
            let loaded = await wait(4) { paint.kind == "mmu" }
            await settle()
            let colors = paint.state["colors"] as? [String] ?? []
            let pick = colors.count >= 2 ? 1 : 0
            let tapped = await tap("paint-swatch-\(pick)")
            let chosen = await wait(3) { JSON.int(paint.state, "extruder", -1) == pick }
            check("t11-mmu", switched && open && loaded && tapped && chosen && !colors.isEmpty,
                  "Color painting opened \(open) (kind \(paint.kind)); \(colors.count) filament swatch(es); swatch \(pick + 1) tapped \(tapped), extruder \(JSON.int(paint.state, "extruder", -1))")
        }

        if want("t11-done") {
            if vc.win.gizmo == nil { _ = vc.canvasController.tapTool("seam"); _ = await wait(4) { vc.win.gizmo != nil }; await settle() }
            let tapped = await tap("gizmo-done")
            let closed = await wait(4) { vc.win.gizmo == nil }
            await settle(600)
            await paint.load(app)
            check("t11-done", tapped && closed && paint.kind.isEmpty,
                  "Done tapped \(tapped); gizmo closed \(closed); painter kind afterwards \"\(paint.kind)\"")
        }
        vc.win.gizmo = nil
        app.deselectAll()
    }
}

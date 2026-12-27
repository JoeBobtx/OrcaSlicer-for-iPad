import UIKit

/// FLOW_ONLY=t31 (feature list T31): the Cut gizmo's touch paths on the real core (the core tests "Cut: …" cover the
/// core side). Each step adds a cube, opens Cut from the toolbar, drives the panel through its flow targets and the
/// canvas with real SyntheticTouch fingers, and deletes the cube and its parts after.
/// - t31-connector-drag: Add connectors; a finger tap on the section adds one; a one-finger drag from it moves it
///   (the core's drag end → gizmo.cut_connector_move: one undo step "Move connector", still one connector).
/// - t31-connector-remove: a long press where the connector was shows "Remove connector" and its row removes nothing;
///   a long press where it now is removes it (undo "Delete connector", no connector left).
/// - t31-dovetail: Mode Dovetail (cut_groove mode 1) shows the panel's groove inputs; Perform cut makes two parts
///   (undo "Cut by Plane") that are not boxes: more than 12 facets each, and one reaches past the plane (the tongue).
/// - t31-draw-line: the "Draw cut line" box, then a one-finger drag across the cube seen from the top sets an upright
///   plane (undo "Cut by line"). Checked in both cameras: orthographic, then perspective after a
///   plane reset (core f249109 starts the perspective ray on the near plane, as 2.5.1); a 2-px line after it changes
///   nothing (rotation, height and undo name kept).
/// - t31-invalidate: a dovetail cut keeps its cut info; "Invalidate cut info" in a piece's menu (2.5.1
///   append_menu_item_invalidate_cut_info) makes both pieces ordinary objects: the row is gone from both menus, undo
///   "Invalidate cut info", and an undo brings it back.
extension ScriptedFlow {
    static let t31Steps = ["t31-connector-drag", "t31-connector-remove", "t31-dovetail", "t31-draw-line", "t31-invalidate"]

    static func partCT31(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock else {
            for s in t31Steps where want(s) { check(s, true, "mock engine: the cut is the core's") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas
        let touch = SyntheticTouch(canvas)
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        func undoName() async -> String { JSON.string((try? await e.call(Cmd.projectState)) ?? [:], "undo_name") }
        func info() async -> [String: Any] { await app.cut("cut_info") }
        func connectors() async -> Int { JSON.int(await info(), "connectors") }
        /// The panel control's own action, once it is on screen.
        func activate(_ id: String) async -> Bool {
            _ = await wait(3) { frame(id) != nil }
            let ran = FlowTargets.shared.activate(id)
            await settle()
            return ran
        }
        /// A real long press (a finger held 1.3 s), then a real tap on the menu row `label`; false when the row never showed.
        var misses = ""
        func longPress(_ p: CGPoint, row label: String) async -> Bool {
            var shown = false
            for _ in 0..<2 where !shown {   // UIKit ignores a press while the menu before is still leaving
                touch.down(0, at: p); let hit = touch.hitView(0).map { $0 === canvas ? "canvas" : "\(type(of: $0))" } ?? "nothing"
                try? await Task.sleep(for: .milliseconds(1300)); touch.up(0)
                shown = await wait(4) { menuLabels(vc).contains(label) }
                if !shown { misses += " press missed (hit \(hit), menu \(menuLabels(vc)))" }
            }
            guard shown else { return false }
            try? await Task.sleep(for: .milliseconds(400))
            func menuViews(_ v: UIView) -> [UIView] {
                NSStringFromClass(type(of: v)).contains("ContextMenu") ? [v] : v.subviews.flatMap(menuViews)
            }
            func find(_ v: UIView) -> UILabel? {
                if let l = v as? UILabel, l.text == label, !l.isHidden, l.alpha > 0.01 { return l }
                for s in v.subviews { if let f = find(s) { return f } }
                return nil
            }
            for w in vc.view.window?.windowScene?.windows ?? [] {
                for m in menuViews(w) {
                    if let l = find(m) {
                        await SyntheticTouch(l).tap(at: CGPoint(x: l.bounds.midX, y: l.bounds.midY))
                        _ = await wait(3) { menuLabels(vc).isEmpty }
                        await settle(500)
                        return true
                    }
                }
            }
            return false
        }
        let n0 = app.objects.count
        /// A cube, selected, Cut opened from the toolbar in Planar mode with the plane halfway up; nil when that failed.
        /// The Cut panel covers the canvas centre on an 11-inch iPad (pc-app-24: every touch there hit its hosting
        /// view): pan the camera with the pointer so what sat at the centre moves to the middle of the widest free
        /// strip beside or under the panel, and return that point (canvas coordinates).
        func freeCentre() async -> CGPoint {
            let b = canvas.bounds, mid = CGPoint(x: b.midX, y: b.midY)
            func panels(_ v: UIView) -> [UIView] {
                (String(describing: type(of: v)).contains("GizmoPanel") && !v.isHidden ? [v] : []) + v.subviews.flatMap(panels)
            }
            guard let root = vc.view, let panel = panels(root).first else { return mid }
            let f = panel.convert(panel.bounds, to: canvas).intersection(b)
            guard !f.isNull, f.width > 0 else { return mid }
            let strips = [CGRect(x: b.minX, y: b.minY, width: f.minX - b.minX, height: b.height),
                          CGRect(x: f.maxX, y: b.minY, width: b.maxX - f.maxX, height: b.height),
                          CGRect(x: b.minX, y: b.minY, width: b.width, height: f.minY - b.minY),
                          CGRect(x: b.minX, y: f.maxY, width: b.width, height: b.maxY - f.maxY)]
            guard let free = strips.filter({ $0.width > 0 && $0.height > 0 }).max(by: { $0.width * $0.height < $1.width * $1.height })
            else { return mid }
            let c = CGPoint(x: free.midX, y: free.midY)
            canvas.router.pointerPan(by: CGPoint(x: c.x - mid.x, y: c.y - mid.y))
            await settle(500)
            return c
        }
        func cubeInCut() async -> ObjectItem? {
            _ = await app.run("object.add_shape", ["shape": "Cube"])
            guard await wait(8, { app.objects.count == n0 + 1 }), let cube = app.objects.last else { return nil }
            app.select(object: cube.id); _ = await wait(3) { app.selection == [cube.id] }
            canvas.setView("iso"); canvas.zoom(to: "selection")
            for _ in 0..<15 { if vc.canvasController.tapTool("cut") { break }; try? await Task.sleep(for: .milliseconds(200)) }
            guard await wait(3, { vc.win.gizmo == "Cut" }) else { return nil }
            var i: [String: Any] = [:]
            for _ in 0..<15 { i = await info(); if JSON.bool(i, "valid") { break }; try? await Task.sleep(for: .milliseconds(200)) }
            guard JSON.bool(i, "valid") else { return nil }
            if JSON.int(JSON.dict(i, "groove"), "mode") != 0 { _ = await app.cut("cut_groove", ["mode": 0]) }
            _ = await app.cut("cut_set", ["z": (JSON.double(i, "min_z") + JSON.double(i, "max_z")) / 2])
            app.gizmoRevision &+= 1
            await settle()
            return cube
        }
        /// Cut closed, every object added since the start deleted.
        func cleanUp(_ notes: inout [String]) async {
            if app.cutEditing { _ = await app.cut("cut_connectors_edit", ["edit": false, "cancel": true]) }
            // The core's Cut gizmo keeps its plane and mode between activations: leave it as a first opening finds it
            // (plane upright, Mode Planar), so later steps (t37-info's connector tap from the top) don't inherit a tilt.
            if vc.win.gizmo == "Cut" {
                _ = await app.cut("cut_set", ["reset": true])
                if JSON.int(JSON.dict(await app.cut("cut_info"), "groove"), "mode") != 0 { _ = await app.cut("cut_groove", ["mode": 0]) }
            }
            vc.win.gizmo = nil
            _ = await wait(3) { vc.win.gizmo == nil }
            for id in app.objects.map(\.id).filter({ $0 >= n0 }).sorted(by: >) {
                app.select(object: id); _ = await wait(3) { app.selection == [id] }
                app.deleteSelected(); _ = await wait(4) { !app.objects.contains { $0.id == id } || app.objects.count <= n0 }
            }
            app.deselectAll()
            // The camera back from freeCentre's pan.
            canvas.setView("iso"); canvas.zoom(to: "plate")
            notes.append("back to \(app.objects.count) object(s)")
        }

        if want("t31-connector-drag", "t31-connector-remove") {
            var notes: [String] = [], dragOK = false, removeOK = false
            if await cubeInCut() != nil {
                let tapped = await activate("cut-connectors")
                let editing = await wait(3) { app.cutEditing } && tapped
                canvas.setView("top"); canvas.zoom(to: "selection")
                await settle(800)
                let b = canvas.bounds, step = min(b.width, b.height) * 0.1, m = await freeCentre()
                // A real finger tap on the section adds a connector (cut_connector_tap); off the middle if that misses.
                var p = m, count = 0, hits: [String] = []
                for c in [p, CGPoint(x: m.x - step / 2, y: m.y), CGPoint(x: m.x, y: m.y - step / 2)] where count == 0 {
                    p = c
                    touch.down(0, at: c); hits.append(touch.hitView(0).map { v in v === canvas ? "canvas" : sequence(first: v, next: \.superview).prefix(5).map { "\(type(of: $0))\($0.accessibilityIdentifier.map { "#" + $0 } ?? "")" }.joined(separator: "<") } ?? "nil")
                    try? await Task.sleep(for: .milliseconds(40)); touch.up(0)
                    for _ in 0..<10 where count == 0 { try? await Task.sleep(for: .milliseconds(200)); count = await connectors() }
                }
                let added = await undoName()
                if count == 0 { notes.append("on top \(sequence(first: vc as UIViewController, next: \.presentedViewController).map { "\(type(of: $0))".prefix(60) }.joined(separator: ">")), \(app.questions.count) question(s)"); await screen("t31-tap") }
                notes.append("editing \(editing); a finger tap added \(count) connector(s) (undo “\(added)”; hit \(hits.joined(separator: ","))\(touch.problem))")
                // A one-finger drag from it moves it over the section.
                // A spot the notices at the bottom right don't cover.
                let q = [CGPoint(x: p.x + step, y: p.y + step / 2), CGPoint(x: p.x + step, y: p.y - step / 2), CGPoint(x: p.x - step, y: p.y - step / 2)]
                    .first { canvas.window?.hitTest(canvas.convert($0, to: nil), with: nil) === canvas } ?? CGPoint(x: p.x + step, y: p.y - step / 2)
                if count == 1 {
                    await touch.drag(0, from: p, to: q, steps: 12)
                    await settle(600)
                    let moved = await waitAsync(4) { await undoName() == "Move connector" }
                    let after = await connectors(), u = await undoName()
                    dragOK = editing && moved && after == 1 && u == "Move connector"
                    notes.append("dragged \(Int(p.x)),\(Int(p.y)) → \(Int(q.x)),\(Int(q.y)): undo “\(u)”, \(after) connector(s); router drag \(canvas.router.lastDragKind) on \(canvas.router.lastDragPick)")
                }
                if want("t31-connector-remove") || onlyStep == nil {
                    // The long press's one-item menu: nothing at the old spot, the connector at the new one.
                    let oldRow = await longPress(p, row: "Remove connector")
                    let keptOld = await connectors()
                    let newRow = await longPress(q, row: "Remove connector")
                    let left = await connectors(), u = await undoName()
                    removeOK = dragOK && oldRow && keptOld == 1 && newRow && left == 0 && u == "Delete connector"
                    notes.append("long press at the old spot: row \(oldRow), \(keptOld) left; at the new spot: row \(newRow), \(left) left, undo “\(u)”\(misses)")
                    if !removeOK { await screen("t31-remove") }
                }
            } else { notes.append("no cube in Cut") }
            await cleanUp(&notes)
            let back = app.objects.count == n0
            check("t31-connector-drag", dragOK && back, notes.joined(separator: "; "))
            if want("t31-connector-remove") { check("t31-connector-remove", removeOK && back, notes.joined(separator: "; ")) }
        }

        if want("t31-dovetail") {
            var notes: [String] = [], ok = false
            if let cube = await cubeInCut() {
                let h = cube.size.count == 3 ? cube.size[2] : 0
                _ = await app.cut("cut_groove", ["mode": 1])
                app.gizmoRevision &+= 1
                let inputs = await wait(4) { frame("cut-groove") != nil }
                let g = JSON.dict(await info(), "groove")
                let valid = JSON.int(g, "mode") == 1 && JSON.bool(g, "valid", true)
                let ran = await activate("cut-perform")
                let two = await wait(10) { app.objects.count == n0 + 2 && vc.win.gizmo == nil }
                let u = await undoName()
                let parts = app.objects.filter { $0.id >= n0 }
                let facets = parts.map(\.facets), heights = parts.map { $0.size.count == 3 ? $0.size[2] : 0 }
                let tongue = heights.contains { $0 > h / 2 + 0.5 }
                ok = inputs && valid && ran && two && u == "Cut by Plane" && facets.count == 2 && facets.allSatisfy { $0 > 12 } && tongue
                notes.append("groove inputs shown \(inputs), groove valid \(valid); Perform cut ran \(ran): \(parts.count) part(s), undo “\(u)”, facets \(facets), heights \(heights.map { String(format: "%.1f", $0) }) of \(String(format: "%.1f", h))")
            } else { notes.append("no cube in Cut") }
            await cleanUp(&notes)
            check("t31-dovetail", ok && app.objects.count == n0, notes.joined(separator: "; "))
        }

        if want("t31-draw-line") {
            var notes: [String] = [], ok = false
            let persp0 = JSON.bool(app.viewOptions, "use_perspective_camera", true)
            if await cubeInCut() != nil {
                let boxRan = await activate("cut-line")
                let on = await waitAsync(3) { JSON.bool(await info(), "cut_line") } && boxRan
                /// One finger across the cube seen from the top; the plane's rotation and the undo name after.
                func drawLine(ortho: Bool) async -> (upright: Bool, undo: String, rot: [Double]) {
                    vc.perform(ortho ? .orthogonal : .perspective)
                    _ = await wait(3) { JSON.bool(app.viewOptions, "use_perspective_camera", ortho) != ortho }
                    canvas.setView("top"); canvas.zoom(to: "selection")
                    await settle(800)
                    let b = canvas.bounds, m = await freeCentre(), r = min(b.width, b.height) * 0.2
                    await touch.drag(0, from: CGPoint(x: m.x - r, y: m.y + 6), to: CGPoint(x: m.x + r, y: m.y + 6), steps: 14)
                    await settle(600)
                    let rot = JSON.doubles(await info(), "rotation")
                    let upright = rot.count == 3 && (abs(abs(rot[0]) - 90) < 5 || abs(abs(rot[1]) - 90) < 5)
                    return (upright, await undoName(), rot)
                }
                let o = await drawLine(ortho: true)
                notes.append("box on \(on); orthographic: rotation \(o.rot.map { String(format: "%.0f", $0) }), undo “\(o.undo)”")
                _ = await app.cut("cut_set", ["reset": true])
                let p = await drawLine(ortho: false)
                notes.append("perspective: rotation \(p.rot.map { String(format: "%.0f", $0) }), undo “\(p.undo)” (upright \(p.upright); core f249109: the ray starts on the near plane)")
                // 2.5.1 GLGizmoCut3D::process_cut_line: a line shorter than the minimum changes nothing. Drawn across
                // the first one (vertical), so an accepted line would turn the plane.
                let m = await freeCentre(), z0 = JSON.double(await info(), "z")
                await touch.drag(0, from: CGPoint(x: m.x + 9, y: m.y - 1), to: CGPoint(x: m.x + 9, y: m.y + 1), steps: 2)
                await settle(600)
                let i2 = await info(), rot2 = JSON.doubles(i2, "rotation"), z2 = JSON.double(i2, "z")
                let same = !rot2.isEmpty && zip(rot2, p.rot).allSatisfy { abs($0 - $1) < 0.5 } && rot2.count == p.rot.count
                    && abs(z2 - z0) < 0.01
                let undo2 = await undoName()
                notes.append("2-px line: rotation \(rot2.map { String(format: "%.0f", $0) }) z \(String(format: "%.2f", z2)) unchanged \(same), undo “\(undo2)”")
                _ = await activate("cut-line")
                ok = on && o.upright && o.undo == "Cut by line" && p.upright && p.undo == "Cut by line" && same && undo2 == "Cut by line"
            } else { notes.append("no cube in Cut") }
            vc.perform(persp0 ? .perspective : .orthogonal)
            await cleanUp(&notes)
            check("t31-draw-line", ok && app.objects.count == n0, notes.joined(separator: "; "))
        }

        if want("t31-invalidate") {
            var notes: [String] = [], ok = false
            if await cubeInCut() != nil {
                _ = await app.cut("cut_groove", ["mode": 1])
                app.gizmoRevision &+= 1
                _ = await activate("cut-perform")
                let two = await wait(10) { app.objects.count == n0 + 2 && vc.win.gizmo == nil }
                /// The ids of piece `i`'s object menu.
                func ids(_ i: Int) async -> [String] {
                    app.select(object: n0 + i); _ = await wait(3) { app.selection == [n0 + i] }
                    return await app.listMenu().map { JSON.string($0, "id") }
                }
                let a0 = await ids(1).contains("invalidate_cut"), items = await ids(0), b0 = items.first == "invalidate_cut"
                vc.runMenu("invalidate_cut")
                let named = await waitAsync(5) { await undoName() == "Invalidate cut info" }
                let a1 = await ids(0).contains("invalidate_cut"), b1 = await ids(1).contains("invalidate_cut")
                app.undo()
                let back = await waitAsync(5) { await ids(0).contains("invalidate_cut") }
                ok = two && a0 && b0 && named && !a1 && !b1 && back
                notes.append("two pieces \(two); the row in both menus \(a0)/\(b0) (first \(items.prefix(2))), run → undo name \(named), left in the menus \(a1)/\(b1), undone \(back)")
            } else { notes.append("no cube in Cut") }
            await cleanUp(&notes)
            check("t31-invalidate", ok && app.objects.count == n0, notes.joined(separator: "; "))
        }
        vc.win.gizmo = nil
        app.deselectAll()
    }
}

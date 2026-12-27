import UIKit

/// FLOW_ONLY=t6 (feature list T6): the keys the earlier rounds left. Every step goes through the app's own key path
/// (MainViewController.handleCanvasKey, as a hardware keyboard sends it) or its menu action, and reads the result back
/// from the core (menu.get, project.state) or the app's toasts. Gated (`want`); each step puts back what it changes.
extension ScriptedFlow {
    static let t6Steps = ["t6-tool-keys", "t6-auto-drop", "t6-print-plate", "t6-shift-snap"]

    static func partCT6(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2, let block = app.objects.first?.id else {
            for s in t6Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core's tools and menus" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas
        /// A letter key as a hardware keyboard sends it (HID usage 4 is A).
        func key(_ ch: String, _ mods: UIKeyModifierFlags = []) -> Bool {
            let code = UIKeyboardHIDUsage(rawValue: 4 + Int(ch.unicodeScalars.first!.value) - 97)!
            return vc.handleCanvasKey(keyCode: code, chars: ch, mods: mods)
        }
        func title(_ id: String) -> String { CanvasTool.all.first { $0.id == id }?.title ?? id }
        /// The "Auto Drop" check item of the selection's menu (Menu.cpp object menu), nil when it is missing.
        func autoDrop() async -> Bool? {
            func find(_ items: [[String: Any]]) -> Bool? {
                for n in items {
                    if JSON.string(n, "id") == "auto_drop" { return JSON.bool(n, "checked") }
                    if let c = n["children"] as? [[String: Any]], let v = find(c) { return v }
                }
                return nil
            }
            return find(await app.menuItems())
        }

        // Desktop Shortcuts.cpp (PLATER): B L P H N T U Y E D open the gizmos. The tools the app has not built yet go
        // through the toolbar's own action, so the key says what the button says; the tooltip names the key.
        if want("t6-tool-keys") {
            app.select(object: block)
            _ = await wait(3) { app.selection == [block] }
            vc.win.objectListKeys = false
            var bad: [String] = []
            for (k, id) in MainViewController.toolKeys.sorted(by: { $0.key < $1.key }) {
                // A tool its button has disabled (Mesh Boolean with one part, colour painting with one filament,
                // Assemble with one volume) ignores its key, as GLGizmosManager does for a tool that is not activable.
                let enabled = vc.canvasController.isToolEnabled(id)
                let took = key(k)
                let said = app.toasts.last?.text ?? ""
                let tip = CanvasTool.all.first { $0.id == id }?.tooltip ?? ""
                let expect = CanvasTool.all.first { $0.id == id }?.built == true ? "" : "\(title(id)): not built yet"
                if took != enabled || (!expect.isEmpty && said != expect) || !tip.hasSuffix("[\(k.uppercased())]") { bad.append("\(k)→\(id) took \(took) said '\(said)' tip '\(tip)'") }
            }
            vc.win.gizmo = nil
            // T opened the Text tool, which embosses a text on the block (GLGizmoEmboss::on_shortcut_key): undo it.
            func hasText() -> Bool { app.objects.first { $0.id == block }?.parts.contains { $0.text } == true }
            for _ in 0..<3 where hasText() {
                _ = await wait(2) { vc.win.gizmo == nil }
                _ = await app.run(Cmd.projectUndo)
                _ = await wait(2) { !hasText() }
            }
            if hasText() { bad.append("the T key's text is still on the block") }
            check("t6-tool-keys", bad.isEmpty, bad.isEmpty ? "\(MainViewController.toolKeys.count) keys open their tools (not-built tools say so), tooltips name the key" : bad.joined(separator: "; "))
        }

        // D on the object list (ObjectList::toggle_auto_drop) flips the selected object's Auto Drop; a canvas tap gives
        // the keys back to the canvas, where D is the texture tool, as the desktop's focus does.
        if want("t6-auto-drop") {
            app.select(object: block)
            _ = await wait(3) { app.selection == [block] }
            vc.actions.objectListTookKeys()
            let a0 = await autoDrop()
            let took1 = key("d")
            var a1: Bool?   // menu.run is a task: read back until it lands
            for _ in 0..<20 { a1 = await autoDrop(); if a1 != a0 { break }; try? await Task.sleep(for: .milliseconds(200)) }
            let took2 = key("d")
            try? await Task.sleep(for: .milliseconds(800))
            let a2 = await autoDrop()
            // A real finger on an empty spot of the canvas.
            let vp = canvas.viewport!, b = canvas.bounds
            var empty: CGPoint?
            scan: for y in stride(from: b.midY, to: b.maxY - 40, by: 30) { for x in stride(from: b.minX + 80, to: b.maxX - 80, by: 30) {
                let k = JSON.string(vp.pickAt(x: x, y: y), "kind"), q = CGPoint(x: x, y: y)
                // Nothing of the core's there, and no toolbar or panel over the canvas at that point.
                guard k != "object" && k != "gizmo", vc.view.hitTest(canvas.convert(q, to: vc.view), with: nil) === canvas else { continue }
                empty = q; break scan
            } }
            if let p = empty { await SyntheticTouch(canvas).tap(at: p); try? await Task.sleep(for: .milliseconds(400)) }
            let canvasKeys = !vc.win.objectListKeys
            app.select(object: block)
            _ = await wait(3) { app.selection == [block] }
            let took3 = key("d")
            // D on the canvas opens Texture displacement (built since T12): the key went to the canvas, not the list.
            let textureOpen = await wait(3) { vc.win.gizmo == "Texture displacement" }
            let said = textureOpen ? "Texture displacement opened" : app.toasts.last?.text ?? ""
            vc.win.gizmo = nil
            _ = await wait(3) { vc.win.gizmo == nil }
            try? await Task.sleep(for: .milliseconds(600))
            let a3 = await autoDrop()
            let ok = a0 != nil && took1 && a1 == !(a0 ?? false) && took2 && a2 == a0 && empty != nil && canvasKeys
                && took3 && textureOpen && a3 == a0
            check("t6-auto-drop", ok, "object list D: Auto Drop \(a0.map(String.init) ?? "missing") → \(a1.map(String.init) ?? "?") → \(a2.map(String.init) ?? "?"); canvas tap at \(empty.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none") gave the keys back \(canvasKeys); then D said '\(said)', Auto Drop \(a3.map(String.init) ?? "?")")
            if let a0, let a3, a3 != a0 { _ = await app.menuRun("auto_drop") }
        }

        // MainFrame Shortcut::PrintPlate (⌘⇧G): without the Bambu network the desktop sends the G-code, so the key is
        // the Send action and is enabled exactly when Send is. The dialog is not opened (it would reach the printer).
        if want("t6-print-plate") {
            let k = MenuAction.printPlate.key
            let bound = k?.input == "g" && k?.mods == [.command, .shift]
            let same0 = vc.isEnabled(.printPlate) == vc.isEnabled(.sendGcode)
            var same1 = true, on1 = false, sliced = app.plateSliced
            if app.hasPhysicalPrinter {
                if !sliced { app.slicePlate(); sliced = await wait(240) { app.slice == .done } }
                try? await Task.sleep(for: .milliseconds(400))
                same1 = vc.isEnabled(.printPlate) == vc.isEnabled(.sendGcode); on1 = vc.isEnabled(.printPlate)
            }
            let ok = bound && same0 && same1 && (!app.hasPhysicalPrinter || (sliced && on1))
            check("t6-print-plate", ok, "⌘⇧G bound \(bound); enabled as Send unsliced \(same0)"
                  + (app.hasPhysicalPrinter ? ", sliced \(sliced): enabled \(on1), as Send \(same1)" : "; no physical printer, both off"))
            vc.win.tab = .prepare
        }

        // Gizmos.cpp:744: Shift snaps the Move drag to whole millimetres (the app's Shift is InputRouter.setShift).
        if want("t6-shift-snap") {
            func offset() async -> [Double] {
                let st = (try? await e.call(Cmd.projectState)) ?? [:]
                return JSON.doubles(JSON.array(JSON.array(st, "objects").first, "instances").first, "offset")
            }
            app.select(object: block)
            _ = await wait(3) { app.selection == [block] }
            canvas.setView("iso"); canvas.zoom(to: "selection")
            vc.win.gizmo = "Move"
            try? await Task.sleep(for: .milliseconds(800))
            let vp = canvas.viewport!, b = canvas.bounds, r = canvas.router!
            var spot: CGPoint?
            scan: for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 6) { for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 6) {
                let pk = vp.pickAt(x: x, y: y)
                if JSON.string(pk, "kind") == "gizmo", JSON.string(pk, "gizmo").lowercased() == "move" {
                    let g = "\(pk["grabber"] ?? "")".lowercased()
                    if g == "0" || g == "x" { spot = CGPoint(x: x, y: y); break scan }
                }
            } }
            /// One drag along X by an odd number of points; the X offset's change.
            func dragX(shift: Bool) async -> Double? {
                guard let p0 = spot else { return nil }
                let before = await offset()
                r.setShift(shift)
                r.drag(.began, at: p0, translation: .zero)
                for i in 1...7 {
                    let t = CGPoint(x: CGFloat(i) * 7.3, y: -CGFloat(i) * 2.1)
                    r.drag(.changed, at: CGPoint(x: p0.x + t.x, y: p0.y + t.y), translation: t)
                    try? await Task.sleep(for: .milliseconds(30))
                }
                let t = CGPoint(x: 51.1, y: -14.7)
                r.drag(.ended, at: CGPoint(x: p0.x + t.x, y: p0.y + t.y), translation: t)
                r.setShift(false)
                try? await Task.sleep(for: .milliseconds(600))
                let after = await offset()
                guard before.count == 3, after.count == 3 else { return nil }
                let d = after[0] - before[0]
                if abs(d) > 0.001 { app.undo(); try? await Task.sleep(for: .milliseconds(400)) }
                return d
            }
            let free = await dragX(shift: false), snapped = await dragX(shift: true)
            vc.win.gizmo = nil
            let whole = snapped.map { abs($0) >= 1 && abs($0 - $0.rounded()) < 0.005 } ?? false
            let fmt: (Double?) -> String = { $0.map { String(format: "%.3f", $0) } ?? "?" }
            check("t6-shift-snap", spot != nil && whole && free.map { abs($0) > 0.5 } == true,
                  "X grabber \(spot.map { "\(Int($0.x)),\(Int($0.y))" } ?? "not found"): drag without Shift moved X \(fmt(free)) mm, with Shift \(fmt(snapped)) mm (whole \(whole))")
        }
    }

    static let t61Steps = ["t61-view-marks"]

    /// FLOW_ONLY=t61 (feature list T61): with Auto Perspective, the View menu's Perspective/Orthographic marks follow
    /// the core's automatic switch (Camera::set_type saves use_perspective_camera; MainFrame's update-UI reads it).
    /// The marks are read through the menu's own validate(_:), and the app's copy is never refreshed by the test.
    static func partCT61(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard want("t61-view-marks") else { return }
        guard !e.isMock else { check("t61-view-marks", true, "mock engine: the core's camera"); return }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas
        func marks() -> String {
            let p = UICommand(title: "P", action: MenuAction.perspective.selector, propertyList: MenuAction.perspective.rawValue)
            let o = UICommand(title: "O", action: MenuAction.orthogonal.selector, propertyList: MenuAction.orthogonal.rawValue)
            vc.validate(p); vc.validate(o)
            return (p.state == .on ? "P" : "") + (o.state == .on ? "O" : "")
        }
        func force(_ k: String, _ on: Bool) async {
            app.setViewOption(k, on)
            _ = await wait(3) { JSON.bool(app.viewOptions, k, !on) == on }
        }
        await app.refreshViewOptions()
        let persp0 = JSON.bool(app.viewOptions, "use_perspective_camera", true), auto0 = JSON.bool(app.viewOptions, "auto_perspective")
        app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }
        await force("use_perspective_camera", true); await force("auto_perspective", true)
        vc.perform(.viewDefault); _ = await wait(2) { marks() == "P" }
        let m0 = marks()
        vc.perform(.viewTop); _ = await wait(2) { marks() == "O" }
        let m1 = marks()
        if m1 == "O" { await screen("t61-top-ortho") }
        // A real finger turns the camera away from Top: Perspective again (Camera::auto_type on a turn).
        let b = canvas.bounds
        var spot: CGPoint?
        scan: for y in stride(from: b.midY, to: b.maxY - 60, by: 30) { for x in stride(from: b.midX - 200, to: b.midX + 200, by: 30) {
            let q = CGPoint(x: x, y: y), k = JSON.string(canvas.viewport!.pickAt(x: x, y: y), "kind")
            guard k != "object" && k != "gizmo", vc.view.hitTest(canvas.convert(q, to: vc.view), with: nil) === canvas else { continue }
            spot = q; break scan
        } }
        if let p = spot { await SyntheticTouch(canvas).drag(0, from: p, to: CGPoint(x: p.x + 40, y: p.y - 120), steps: 12) }
        _ = await wait(2) { marks() == "P" }
        let m2 = marks()
        await force("auto_perspective", auto0); await force("use_perspective_camera", persp0)
        vc.perform(.viewDefault)
        check("t61-view-marks", m0 == "P" && m1 == "O" && spot != nil && m2 == "P",
              "Auto Perspective on: default view marks \(m0), Top \(m1), a finger turn at \(spot.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none") \(m2)")
    }
}

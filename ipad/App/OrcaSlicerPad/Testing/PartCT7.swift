import GameController
import UIKit

/// FLOW_ONLY=t7 (feature list T7): mouse, trackpad and Pencil input on the canvas. Most steps call the InputRouter
/// entry point their recognizer calls (hover(at:), …) with canvas points and measure what the core did: picks, or the
/// Simulator's screenshot (ScriptedFlow.shot). The t7-button steps press a pointer's right and middle buttons
/// (SyntheticTouch.buttons), so UIKit's own context menu and the canvas's recognisers compete as with a real mouse.
extension ScriptedFlow {
    static let t7Steps = ["t7-hover", "t7-wheel", "t7-alt-click", "t7-cmd-click", "t7-right-drag", "t7-rect", "t7-prefs",
                          "t7-button-drag", "t7-button-click", "t7-button-none", "t7-button-preview", "t7-button-finger", "t7-button-design",
                          "t7-button-keep"]

    static func partCT7(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2, let benchy = app.objects.last?.id else {
            for s in t7Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core draws the hover" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas, vp = canvas.viewport!, router = canvas.router!
        func settle(_ ms: Int = 600) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        /// A canvas rect as fractions of the screenshot, in the main view's (upright) space.
        func area(_ r: CGRect) -> CGRect {
            let f = canvas.convert(r, to: vc.view), s = vc.view.bounds.size
            return CGRect(x: f.minX / s.width, y: f.minY / s.height, width: f.width / s.width, height: f.height / s.height)
        }
        /// The screen box of object `obj` from a 10 pt pick grid.
        func box(_ obj: Int) -> CGRect? {
            let bd = canvas.bounds
            var r: CGRect?
            for y in stride(from: bd.minY + 5, to: bd.maxY, by: 10) { for x in stride(from: bd.minX + 5, to: bd.maxX, by: 10) {
                let k = vp.pickAt(x: x, y: y)
                guard JSON.string(k, "kind") == "object", JSON.int(k, "obj", -1) == obj else { continue }
                let c = CGRect(x: x, y: y, width: 1, height: 1)
                r = r.map { $0.union(c) } ?? c
            } }
            return r
        }

        if want("t7-hover") {
            // A pointer over Benchy: the core draws it in its hover colour; the pointer leaving (NAN, NAN) clears it.
            app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }
            vc.perform(.viewDefault); await settle()
            let recognizer = canvas.gestureRecognizers?.contains { $0 is UIHoverGestureRecognizer } ?? false
            guard let b = box(benchy) else { check("t7-hover", false, "Benchy not found by pick"); return }
            let spot = CGPoint(x: b.midX, y: b.midY), a = area(b.insetBy(dx: -6, dy: -6))
            router.hover(at: nil); await settle()
            await screen("t7-hover-off"); let off = shot("t7-hover-off")
            router.hover(at: spot); await settle()
            await screen("t7-hover-on"); let on = shot("t7-hover-on")
            let sent = router.hoverPoint == spot
            router.hover(at: nil); await settle()
            await screen("t7-hover-left"); let left = shot("t7-hover-left")
            let cleared = router.hoverPoint == nil
            let lit = on.flatMap { o in off.map { o.diff($0, a) } } ?? -1
            let back = left.flatMap { l in off.map { l.diff($0, a) } } ?? -1
            check("t7-hover", recognizer && sent && cleared && lit > 200 && back >= 0 && back * 10 < lit,
                  "hover recognizer \(recognizer); over Benchy at (\(Int(spot.x)), \(Int(spot.y))): \(lit) px differ on its box; "
                  + "left (NAN, NAN): \(back) px from before")
        }

        if want("t7-wheel") {
            // The wheel (InputRouter.scroll): up zooms in about the view's centre wherever the pointer is, as the
            // desktop with zoom_to_mouse off (its default); down zooms back out.
            app.deselectAll(); vc.perform(.viewDefault); await settle()
            let C = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), corner = CGPoint(x: canvas.bounds.minX + 60, y: canvas.bounds.minY + 60)
            let b0 = box(benchy)
            router.scroll(by: CGPoint(x: 0, y: 40), at: corner, alt: false); await settle()
            let b1 = box(benchy)
            router.scroll(by: CGPoint(x: 0, y: -40), at: corner, alt: false); await settle()
            let b2 = box(benchy)
            var ok = false, msg = "Benchy not found by pick"
            if let b0, let b1, let b2, b0.width > 0 {
                let k = b1.width / b0.width
                let off = hypot(b1.midX - C.x - k * (b0.midX - C.x), b1.midY - C.y - k * (b0.midY - C.y))
                ok = k > 1.1 && off <= 15 && abs(b2.width - b0.width) <= 12
                msg = String(format: "zoom ×%.2f, centre off %.0f pt from a zoom about the view's centre, back %.0f→%.0f pt wide", k, off, b0.width, b2.width)
            }
            check("t7-wheel", ok, msg)
        }

        if want("t7-alt-click") {
            // ⌥ + click picks the part, as the desktop's volume selection mode (GLCanvas3D: Alt → Selection::Volume).
            app.deselectAll(); vc.perform(.viewDefault); await settle()
            guard let b = box(benchy) else { check("t7-alt-click", false, "Benchy not found by pick"); return }
            let vol = JSON.int(vp.pickAt(x: b.midX, y: b.midY), "vol", -1)
            router.tap(at: CGPoint(x: b.midX, y: b.midY), add: false, part: true)
            let got = await wait(3) { app.partSelection == [benchy, vol] }
            router.tap(at: CGPoint(x: b.midX, y: b.midY), add: false)
            let obj = await wait(3) { app.selection == [benchy] && app.partSelection.isEmpty }
            app.deselectAll(); await settle()
            check("t7-alt-click", got && obj && vol >= 0, "⌥ part \(app.partSelection.isEmpty && got ? "[\(benchy), \(vol)]" : "\(app.partSelection)") selected: \(got); plain click → object: \(obj)")
        }

        if want("t7-cmd-click") {
            // ⌘ + click toggles an object in the selection (GLCanvas3D: CmdDown on a selected volume removes it, else
            // adds it), and on the empty bed keeps the selection, where a plain click clears it.
            app.deselectAll(); vc.perform(.viewDefault); canvas.zoom(to: "all"); await settle(900)
            let other = app.objects.first { $0.id != benchy }?.id ?? -1
            let bd = canvas.bounds
            var empty: CGPoint?
            for y in stride(from: bd.maxY - 40, to: bd.midY, by: -12) { for x in stride(from: bd.minX + 40, to: bd.midX, by: 12) where empty == nil {
                let k = vp.pickAt(x: x, y: y), kind = JSON.string(k, "kind")
                if kind != "object", kind != "gizmo", k["plate_icon"] == nil, k["flatten"] == nil { empty = CGPoint(x: x, y: y) }
            } }
            guard let b = box(benchy), let o = box(other), let empty else {
                check("t7-cmd-click", false, "Benchy, the other object or an empty spot not found by pick"); return
            }
            let pb = CGPoint(x: b.midX, y: b.midY), po = CGPoint(x: o.midX, y: o.midY)
            router.click(at: pb, flags: [])
            let one = await wait(3) { app.selection == [benchy] }
            router.click(at: po, flags: .command)
            let both = await wait(3) { Set(app.selection) == [benchy, other] }
            router.click(at: pb, flags: .command)
            let toggled = await wait(3) { app.selection == [other] }
            router.click(at: empty, flags: .command); await settle(400)
            let kept = app.selection == [other]
            router.click(at: empty, flags: [])
            let cleared = await wait(3) { app.selection.isEmpty }
            check("t7-cmd-click", one && both && toggled && kept && cleared,
                  "click Benchy → [Benchy] \(one); ⌘ other → both \(both); ⌘ Benchy → [other] \(toggled); ⌘ empty keeps \(kept); plain empty clears \(cleared)")
        }

        if want("t7-right-drag") {
            // A right (or middle) button drag pans the view (InputRouter.pointerPan; the desktop's right_mouse_drag_action
            // and middle_mouse_drag_action 1): Benchy follows the pointer without zooming, and the drag back returns it.
            app.deselectAll(); vc.perform(.viewDefault); await settle()
            let b0 = box(benchy)
            for _ in 0..<10 { router.pointerPan(by: CGPoint(x: 6, y: 4)) }
            await settle()
            let b1 = box(benchy)
            for _ in 0..<10 { router.pointerPan(by: CGPoint(x: -6, y: -4)) }
            await settle()
            let b2 = box(benchy)
            var ok = false, msg = "Benchy not found by pick"
            if let b0, let b1, let b2 {
                let dx = b1.midX - b0.midX, dy = b1.midY - b0.midY, back = hypot(b2.midX - b0.midX, b2.midY - b0.midY)
                ok = abs(dx - 60) <= 15 && abs(dy - 40) <= 15 && abs(b1.width - b0.width) <= 12 && back <= 12
                msg = String(format: "moved %.0f,%.0f pt for a 60,40 drag, %.0f→%.0f pt wide, back within %.0f pt", dx, dy, b0.width, b1.width, back)
            }
            check("t7-right-drag", ok, msg)
        }

        if want("t7-prefs") {
            // The six mouse preferences (core bb4c0dd): each set with prefs.set and view.options re-read, as the
            // Preferences > Control rows will, then the router's entry points with canvas points.
            func pref(_ key: String, _ v: Any) async {
                _ = try? await app.engine.call("prefs.set", ["kind": v is Bool ? "checkbox" : "combobox", "key": key, "value": v])
                await app.refreshViewOptions()
            }
            func near(_ a: CGRect?, _ b: CGRect?, dx: CGFloat, dy: CGFloat) -> Bool {
                guard let a, let b else { return false }
                return abs(b.midX - a.midX - dx) <= 15 && abs(b.midY - a.midY - dy) <= 15 && abs(b.width - a.width) <= 12
            }
            func leftDrag(_ from: CGPoint, by d: CGPoint) {
                router.drag(.began, at: CGPoint(x: from.x + 8, y: from.y), translation: CGPoint(x: 8, y: 0), pointer: true)
                router.drag(.changed, at: CGPoint(x: from.x + d.x, y: from.y + d.y), translation: d, pointer: true)
                router.drag(.ended, at: CGPoint(x: from.x + d.x, y: from.y + d.y), translation: d, pointer: true)
            }
            app.deselectAll(); vc.perform(.viewDefault); await settle()
            let m0 = router.mouse
            let defaults = m0.left == 2 && m0.middle == 1 && m0.right == 1 && !m0.touchpad && !m0.reverse && !m0.zoomToMouse
            let C = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), corner = CGPoint(x: canvas.bounds.minX + 60, y: canvas.bounds.minY + 60)
            var notes: [String] = ["defaults \(defaults)"]
            // Left drag action 1 = pan, 0 = nothing (off objects; the default 2 orbits, as before).
            await pref("left_mouse_drag_action", "1")
            var a = box(benchy)
            leftDrag(corner, by: CGPoint(x: 60, y: 40)); await settle()
            let leftPan = router.mouse.left == 1 && router.lastDragKind == "pan" && near(a, box(benchy), dx: 60, dy: 40)
            leftDrag(corner, by: CGPoint(x: -60, y: -40)); await settle()
            await pref("left_mouse_drag_action", "0")
            a = box(benchy); leftDrag(corner, by: CGPoint(x: 60, y: 40)); await settle()
            let leftNone = router.lastDragKind == "none" && near(a, box(benchy), dx: 0, dy: 0)
            await pref("left_mouse_drag_action", "2")
            notes.append("left pan \(leftPan), none \(leftNone)")
            // Right drag action 2 = rotate; middle keeps its default pan.
            await pref("right_mouse_drag_action", "2")
            a = box(benchy)
            for _ in 0..<10 { router.buttonDrag(by: CGPoint(x: 8, y: 0), middle: false) }
            await settle()
            let r = box(benchy)
            let rightRot = r.map { b in a.map { abs(b.width - $0.width) > 6 || abs(b.midX - $0.midX) > 20 } ?? false } ?? false
            await pref("right_mouse_drag_action", "1"); vc.perform(.viewDefault); await settle()
            a = box(benchy)
            for _ in 0..<10 { router.buttonDrag(by: CGPoint(x: 6, y: 4), middle: true) }
            await settle()
            let middlePan = near(a, box(benchy), dx: 60, dy: 40)
            vc.perform(.viewDefault); await settle()
            notes.append("right rotate \(rightRot), middle pan \(middlePan)")
            // Reverse wheel: up zooms out. Zoom to mouse: the point under the pointer stays put.
            await pref("reverse_mouse_wheel_zoom", true)
            a = box(benchy); router.scroll(by: CGPoint(x: 0, y: 40), at: C, alt: false); await settle()
            let rv = box(benchy)
            let reverse = (rv?.width ?? 0) < (a?.width ?? 0) * 0.9
            await pref("reverse_mouse_wheel_zoom", false); vc.perform(.viewDefault); await settle()
            await pref("zoom_to_mouse", true)
            // The pointer on the bed beside Benchy (a corner point can lie above the horizon in perspective, far away).
            a = box(benchy)
            let P = a.map { CGPoint(x: $0.midX + 150, y: $0.midY + 80) } ?? C
            router.scroll(by: CGPoint(x: 0, y: 40), at: P, alt: false); await settle()
            var toMouse = false
            if let a, let b = box(benchy), a.width > 0 {
                let k = b.width / a.width
                let offMouse = hypot(b.midX - P.x - k * (a.midX - P.x), b.midY - P.y - k * (a.midY - P.y))
                let offCentre = hypot(b.midX - C.x - k * (a.midX - C.x), b.midY - C.y - k * (a.midY - C.y))
                toMouse = k > 1.1 && offMouse < 0.4 * offCentre && offCentre > 30   // Benchy has a depth: its box does not scale about one exact point
                notes.append(String(format: "zoom to mouse ×%.2f, off the pointer %.0f pt (the centre model %.0f pt)", k, offMouse, offCentre))
            }
            await pref("zoom_to_mouse", false); vc.perform(.viewDefault); await settle()
            // Touchpad style: ⇧ + plain move pans, ⌥ + move rotates, a button drag leaves the camera.
            await pref("camera_navigation_style", "1")
            a = box(benchy)
            router.hover(at: corner); router.hover(at: CGPoint(x: corner.x + 60, y: corner.y + 40), flags: .shift); await settle()
            let tpPan = router.mouse.touchpad && near(a, box(benchy), dx: 60, dy: 40)
            vc.perform(.viewDefault); await settle()
            a = box(benchy)
            leftDrag(corner, by: CGPoint(x: 60, y: 40)); await settle()
            let tpDrag = router.lastDragKind == "none" && near(a, box(benchy), dx: 0, dy: 0)
            router.hover(at: corner); router.hover(at: CGPoint(x: corner.x + 80, y: corner.y), flags: .alternate); await settle()
            let tb = box(benchy)
            let tpRot = tb.map { b in a.map { abs(b.width - $0.width) > 6 || abs(b.midX - $0.midX) > 20 } ?? false } ?? false
            router.hover(at: nil)
            await pref("camera_navigation_style", "0"); vc.perform(.viewDefault); await settle()
            notes.append("touchpad pan \(tpPan), button drag still \(tpDrag), rotate \(tpRot); reverse wheel \(reverse)")
            let back = router.mouse
            let restored = back.left == 2 && back.right == 1 && !back.touchpad && !back.reverse && !back.zoomToMouse
            check("t7-prefs", defaults && leftPan && leftNone && rightRot && middlePan && reverse && toMouse && tpPan && tpDrag && tpRot && restored,
                  notes.joined(separator: "; ") + "; restored \(restored)")
        }

        if want("t7-rect") {
            // ⇧ + drag draws the selection rectangle (the core's dashed outline while it goes on); the release selects
            // the objects with pixels inside it, ⌘ held adds them, an empty rectangle clears (GLSelectionRectangle).
            // From the top the boxes are the objects' footprints, apart on an arranged plate (from the default view's
            // angle and zoom-all, one can stand in front of the other on screen).
            app.deselectAll(); vc.perform(.viewTop); canvas.zoom(to: "all"); await settle(900)
            let other = app.objects.first { $0.id != benchy }?.id ?? -1
            guard let b = box(benchy), let o = box(other) else { check("t7-rect", false, "Benchy or the other object not found by pick"); return }
            let rb = b.insetBy(dx: -4, dy: -4), ro = o.insetBy(dx: -4, dy: -4)
            let bd = canvas.bounds
            var empty: CGRect?
            for y in stride(from: bd.maxY - 60, to: bd.midY, by: -12) { for x in stride(from: bd.minX + 40, to: bd.midX, by: 12) where empty == nil {
                let r = CGRect(x: x, y: y, width: 30, height: 30)
                if !r.intersects(rb.insetBy(dx: -8, dy: -8)), !r.intersects(ro.insetBy(dx: -8, dy: -8)),
                   [r.origin, CGPoint(x: r.maxX, y: r.maxY)].allSatisfy({ JSON.string(vp.pickAt(x: $0.x, y: $0.y), "kind") != "object" }) { empty = r }
            } }
            guard !rb.intersects(o.insetBy(dx: -6, dy: -6)), !ro.intersects(b.insetBy(dx: -6, dy: -6)), let empty else {
                check("t7-rect", false, "the boxes come within 10 pt (Benchy \(b.integral), other \(o.integral)) or no empty 30 pt square (\(empty.map { "\($0.integral)" } ?? "none"))"); return
            }
            /// A ⇧ drag over `r` from its top-left; `end`: the modifiers at the release.
            func rect(_ r: CGRect, end: UIKeyModifierFlags, during: (() async -> Void)? = nil) async -> String {
                let a = r.origin, c = CGPoint(x: r.maxX, y: r.maxY), d = CGPoint(x: c.x - a.x, y: c.y - a.y)
                router.drag(.began, at: CGPoint(x: a.x + 12, y: a.y + 12), translation: CGPoint(x: 12, y: 12), flags: .shift)
                let kind = router.lastDragKind
                router.drag(.changed, at: c, translation: d, flags: .shift)
                await settle(); await during?()
                router.drag(.ended, at: c, translation: d, flags: end)
                return kind
            }
            await screen("t7-rect-before"); let before = shot("t7-rect-before")
            var drawn = -1
            let k1 = await rect(rb, end: .shift) {
                // The core draws the dashed outline on a later frame, sometimes after the first settle (a newer core
                // flaked at 72 px): look again, up to 6 screenshots (each its own name, for the host's handshake).
                for i in 1...6 {
                    let name = i == 1 ? "t7-rect-drawn" : "t7-rect-drawn-\(i)"
                    await screen(name)
                    drawn = shot(name).flatMap { d in before.map { d.diff($0, area(rb.insetBy(dx: -4, dy: -4))) } } ?? -1
                    if drawn > 150 || drawn < 0 { break }
                    await settle(400)
                }
            }
            let one = await wait(3) { app.selection == [benchy] }
            // Not every hit selected: a plain release replaces the selection, a ⌘ release adds to it (a rectangle whose
            // hits are all selected already changes nothing, as _update_selection_from_hover).
            _ = await rect(ro, end: .shift)
            let replaced = await wait(3) { app.selection == [other] }
            _ = await rect(rb, end: [.shift, .command])
            let both = await wait(3) { Set(app.selection) == [benchy, other] }
            _ = await rect(empty, end: .shift)
            let cleared = await wait(3) { app.selection.isEmpty }
            check("t7-rect", k1 == "rect" && drawn > 150 && one && both && replaced && cleared,
                  "⇧ drag → \(k1), outline \(drawn) px; around Benchy → [Benchy] \(one); around other → [other] \(replaced); "
                  + "⌘ around Benchy → both \(both); empty → none \(cleared)")
        }

        // Real button presses, through the recognisers (D57: in Prepare a right drag opened the menu and
        // did not pan). A pointer switches the layout to Mac density: do that first, and undo it at the end.
        guard t7Steps.contains(where: { $0.hasPrefix("t7-button") && want($0) }) else { return }
        DensityModel.shared.pointerUsed()
        defer { NotificationCenter.default.post(name: .GCMouseDidDisconnect, object: nil) }
        let mouse = SyntheticTouch(canvas)
        var menuSeen = false, menuHeld = false, onCanvas = false, firstKind = ""
        // The button leaves the canvas with its menu; UIKit can keep the object itself alive for a while.
        func menuUp() -> Bool { router.menuButton?.superview != nil || !menuLabels(vc).isEmpty }
        /// A drag by `d` with `buttons` held; `menuSeen`: a menu was up at any time from the press to a second after it,
        /// `menuHeld`: before the release; `onCanvas`: the press reached the canvas, not a view over it;
        /// `firstKind`: what the drag began as (a `pending` one turns into something else after 0.5 s).
        func drag(_ buttons: UIEvent.ButtonMask, from a: CGPoint, by d: CGPoint) async {
            menuSeen = false; menuHeld = false; firstKind = ""
            router.forgetDrag()
            mouse.buttons = buttons
            mouse.down(0, at: a); onCanvas = mouse.hitView(0) === canvas; try? await Task.sleep(for: .milliseconds(60))
            for i in 1...12 {
                mouse.move([0: CGPoint(x: a.x + d.x * CGFloat(i) / 12, y: a.y + d.y * CGFloat(i) / 12)])
                try? await Task.sleep(for: .milliseconds(25))
                if firstKind.isEmpty { firstKind = router.lastDragKind }
                menuSeen = menuSeen || menuUp()
            }
            menuHeld = menuSeen
            mouse.up(0)
            for _ in 0..<10 { try? await Task.sleep(for: .milliseconds(100)); menuSeen = menuSeen || menuUp() }
            await settle(300)
        }
        func closeMenu() async {
            router.menuButton?.contextMenuInteraction?.dismissMenu()
            for i in canvas.interactions { (i as? UIContextMenuInteraction)?.dismissMenu() }
            _ = await wait(3) { !menuUp() }
            await settle(300)
        }
        /// How far Benchy went on screen, nil when it is not found or was zoomed. The pan starts about 10 pt into the drag.
        func moved(_ a: CGRect?, _ b: CGRect?) -> CGPoint? {
            guard let a, let b, abs(b.width - a.width) <= 14 else { return nil }
            return CGPoint(x: b.midX - a.midX, y: b.midY - a.midY)
        }
        func followed(_ m: CGPoint?, _ d: CGPoint) -> Bool {
            guard let m else { return false }
            // The pan starts some points into the drag, on a slow Simulator later; the pick finds Benchy on a 10 pt grid.
            return abs(m.x - d.x) <= 14 + 0.2 * abs(d.x) && abs(m.y - d.y) <= 14 + 0.2 * abs(d.y)
        }
        func text(_ m: CGPoint?) -> String { m.map { String(format: "%.0f,%.0f", $0.x, $0.y) } ?? "not found" }
        func start() async -> CGRect? {
            await closeMenu(); vc.win.tab = .prepare; app.deselectAll(); vc.perform(.viewDefault); await settle(900)
            return box(benchy)
        }
        let D = CGPoint(x: 120, y: 80)
        /// The view did not move: within the pick grid.
        func still(_ m: CGPoint?) -> Bool { m.map { abs($0.x) <= 10 && abs($0.y) <= 10 } ?? false }

        if want("t7-button-drag") {
            // Right on the object, right on the bed beside it, middle on the object: each pans, opens nothing, selects nothing.
            var ok = true, notes: [String] = []
            for (name, buttons, onObject) in [("right on Benchy", UIEvent.ButtonMask.secondary, true), ("right on the bed", .secondary, false),
                                              ("middle on Benchy", .button(3), true)] {
                guard let b0 = await start() else { ok = false; notes.append("\(name): Benchy not found by pick"); continue }
                let from = onObject ? CGPoint(x: b0.midX, y: b0.midY) : CGPoint(x: b0.midX, y: b0.maxY + 60)
                await drag(buttons, from: from, by: D)
                let menu = menuSeen, picked = app.selection
                if menu { await screen("t7-button-drag") }
                await closeMenu()
                let m = moved(b0, box(benchy))
                ok = ok && onCanvas && !menu && picked.isEmpty && followed(m, D)
                notes.append("\(name): on the canvas \(onCanvas), moved \(text(m)) for 120,80, menu \(menu), selected \(picked)")
            }
            check("t7-button-drag", ok, notes.joined(separator: "; ") + mouse.problem)
        }

        if want("t7-button-click") {
            // The menu comes as the button goes up, after a quick click and after a long hold, and selects the object.
            var ok = true, notes: [String] = []
            for hold in [80, 1300] {
                guard let b0 = await start() else { ok = false; notes.append("Benchy not found by pick"); continue }
                let p = CGPoint(x: b0.midX, y: b0.midY)
                mouse.buttons = .secondary
                mouse.down(0, at: p); try? await Task.sleep(for: .milliseconds(hold))
                let early = menuUp()
                mouse.move([0: CGPoint(x: p.x + 2, y: p.y + 1)]); try? await Task.sleep(for: .milliseconds(20))
                mouse.up(0)
                let up = await wait(4) { menuLabels(vc).count > 3 }
                let picked = app.selection == [benchy], labels = menuLabels(vc).count
                await settle(500); await screen("t7-button-click-\(hold)")
                await closeMenu()
                let gone = !menuUp(), stood = still(moved(b0, box(benchy)))
                ok = ok && !early && up && picked && gone && stood
                notes.append("held \(hold) ms: menu before the release \(early), after \(up) (\(labels) labels), Benchy selected \(picked), closed \(gone), view still \(stood)")
            }
            check("t7-button-click", ok, notes.joined(separator: "; ") + mouse.problem)
        }

        if want("t7-button-none") {
            // right_mouse_drag_action 0: the drag leaves the camera alone, so its release still opens the menu (the
            // desktop's ignore_right_up is set by a camera move only), for the object under the press, wherever it ends.
            _ = try? await app.engine.call("prefs.set", ["kind": "combobox", "key": "right_mouse_drag_action", "value": "0"])
            await app.refreshViewOptions()
            let b0 = await start()
            if let b0 { await drag(.secondary, from: CGPoint(x: b0.midX, y: b0.midY), by: D) }
            let held = menuHeld, menu = await wait(4) { menuLabels(vc).count > 3 }, picked = app.selection == [benchy]
            // The menu is under the pointer, not where the press was.
            let shown = router.menuButton?.center, at = b0.map { CGPoint(x: $0.midX + D.x, y: $0.midY + D.y) }
            let there = shown.flatMap { s in at.map { hypot(s.x - $0.x, s.y - $0.y) < 3 } } ?? false
            await closeMenu()
            let m = moved(b0, box(benchy))
            _ = try? await app.engine.call("prefs.set", ["kind": "combobox", "key": "right_mouse_drag_action", "value": "1"])
            await app.refreshViewOptions()
            check("t7-button-none", onCanvas && !held && menu && there && picked && still(m) && router.mouse.right == 1,
                  "moved \(text(m)), menu before the release \(held), after \(menu), at the pointer \(there), Benchy selected \(picked), restored \(router.mouse.right == 1)")
        }

        if want("t7-button-keep") {
            // The same setting with Benchy selected: a right drag on empty space opens nothing, one on a plate's bed opens that
            // plate's menu, and both keep the selection; a plain right click on the bed clears it. Then a left drag after
            // Benchy's menu moves the view at once.
            _ = try? await app.engine.call("prefs.set", ["kind": "combobox", "key": "right_mouse_drag_action", "value": "0"])
            await app.refreshViewOptions()
            let b0 = await start(), by = CGPoint(x: 60, y: 0), bd = canvas.bounds
            var empty: CGPoint?, bed: CGPoint?
            for y in stride(from: bd.minY + 60, to: bd.maxY - 20, by: 20) { for x in stride(from: bd.minX + 40, to: bd.maxX - 100, by: 20) where empty == nil || bed == nil {
                let p = CGPoint(x: x, y: y), k = vp.pickAt(x: x, y: y)
                guard !["object", "gizmo", "busy"].contains(JSON.string(k, "kind")), k["plate_icon"] == nil,
                      b0?.insetBy(dx: -70, dy: -70).contains(p) == false,
                      canvas.window?.hitTest(canvas.convert(p, to: nil), with: nil) === canvas else { continue }
                if k["bed_plate"] == nil { empty = empty ?? p } else { bed = bed ?? p }
            } }
            var ok = false, note = "Benchy, empty space or the bed not found by pick: \(text(empty)), \(text(bed))"
            if let b0, let empty, let bed {
                let benchyAt = CGPoint(x: b0.midX, y: b0.midY)
                router.click(at: benchyAt, flags: [])
                let chosen = await wait(3) { app.selection == [benchy] }
                await drag(.secondary, from: empty, by: by)
                let quiet = onCanvas && !menuSeen, kept = app.selection == [benchy]
                await closeMenu()
                // The same while the core answers "busy" at first: the menu is empty and the selection stays.
                let busy0 = router.busyMenuRetries
                router.fakeBusyPicks = 6
                await drag(.secondary, from: empty, by: by)
                await settle(500)
                let busyKept = router.fakeBusyPicks == 0 && router.busyMenuRetries > busy0 && menuLabels(vc).count <= 1 && app.selection == [benchy]
                router.fakeBusyPicks = 0
                await closeMenu()
                await drag(.secondary, from: bed, by: by)
                let plate = await app.menuItems(plate: JSON.int(vp.pickAt(x: bed.x, y: bed.y), "bed_plate", -1)).map { JSON.string($0, "label") }.first { !$0.isEmpty } ?? "?"
                let bedMenu = await wait(4) { menuLabels(vc).contains(plate) }, onBed = onCanvas && !menuHeld, bedKept = app.selection == [benchy]
                await screen("t7-button-keep"); await closeMenu()
                mouse.down(0, at: bed); try? await Task.sleep(for: .milliseconds(80)); mouse.up(0)
                let clicked = await wait(4) { menuLabels(vc).contains(plate) }, cleared = app.selection.isEmpty
                await closeMenu()
                mouse.down(0, at: benchyAt); try? await Task.sleep(for: .milliseconds(80)); mouse.up(0)
                let own = await wait(4) { menuLabels(vc).count > 3 } && app.selection == [benchy]
                await closeMenu()
                await drag(.primary, from: bed, by: by)
                let left = firstKind
                // A long press's menu on Benchy left behind: the next press is not that one's drag either.
                mouse.buttons = []
                mouse.down(0, at: benchyAt); let long = await wait(4) { menuLabels(vc).count > 3 }; mouse.up(0)
                await closeMenu()
                let beside = CGPoint(x: benchyAt.x + 25, y: benchyAt.y)
                let stale = router.pendingMenu?.noDrag == false
                mouse.buttons = .primary
                mouse.down(0, at: beside); try? await Task.sleep(for: .milliseconds(20))
                let marked = router.pendingMenu?.noDrag ?? true
                mouse.up(0); await settle(500)
                ok = chosen && quiet && kept && busyKept && long && stale && marked && bedMenu && onBed && bedKept && clicked && cleared && own && ["orbit", "pan"].contains(left)
                note = "Benchy selected \(chosen); drag on empty space \(text(empty)): no menu \(quiet), kept \(kept), kept while busy \(busyKept); on the bed \(text(bed)): menu \"\(plate)\" \(bedMenu), "
                    + "only after the release \(onBed), kept \(bedKept); click there: menu \(clicked), cleared \(cleared); Benchy's menu \(own), then a left drag on the bed: \(left); "
                    + "a long press's menu \(long), called old by the next press \(stale && marked)"
            }
            _ = try? await app.engine.call("prefs.set", ["kind": "combobox", "key": "right_mouse_drag_action", "value": "1"])
            await app.refreshViewOptions()
            check("t7-button-keep", ok && router.mouse.right == 1, note + mouse.problem)
        }

        if want("t7-button-preview") {
            // The Preview has no menu and pans as before: seen in Prepare afterwards, which shares the camera.
            let b0 = await start()
            vc.win.tab = .preview; await settle(900)
            let sliced = await wait(180) { app.plateSliced && app.preview.loaded && !app.slice.isRunning }
            await settle()
            // In the wide layout the legend lies over the canvas's centre: press where the canvas itself is on top.
            let free = [0.5, 0.35, 0.25, 0.15].map { CGPoint(x: canvas.bounds.width * $0, y: canvas.bounds.midY) }
                .first { canvas.window?.hitTest(canvas.convert($0, to: nil), with: nil) === canvas }
            await drag(.secondary, from: free ?? CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), by: D)
            let menu = menuSeen
            vc.win.tab = .prepare; await settle(900)
            let m = moved(b0, box(benchy))
            check("t7-button-preview", sliced && onCanvas && followed(m, D) && !menu, "sliced \(sliced), on the canvas \(onCanvas), moved \(text(m)) for 120,80, menu \(menu)")
        }

        if want("t7-button-finger") {
            // A finger's long press opens UIKit's own menu as before, also right after a right-button drag.
            var ok = false, note = "Benchy not found by pick"
            if let b0 = await start() {
                // Up and to the left: in a small window the notices at the bottom right would lie over Benchy after a drag by D.
                let away = CGPoint(x: -D.x, y: -D.y)
                await drag(.secondary, from: CGPoint(x: b0.midX, y: b0.midY), by: away)
                if let b = box(benchy) {
                    let panned = followed(moved(b0, b), away) && !menuSeen && !menuUp()   // else the menu below could be the drag's
                    let finger = SyntheticTouch(canvas)
                    finger.down(0, at: CGPoint(x: b.midX, y: b.midY)); let hit = finger.hitView(0) === canvas; try? await Task.sleep(for: .milliseconds(1300)); finger.up(0)
                    let up = await wait(4) { menuLabels(vc).count > 3 }
                    let own = router.menuButton?.superview == nil, picked = app.selection == [benchy]
                    await closeMenu()
                    ok = panned && hit && up && own && picked
                    note = "panned without a menu \(panned), finger on the canvas \(hit), then menu \(up), UIKit's own \(own), Benchy selected \(picked)\(finger.problem)"
                }
            }
            check("t7-button-finger", ok, note)
        }
        if want("t7-button-design") {
            // The Design tab: a right drag pans there too. Then with a right drag that does nothing: a press that moved is no
            // click there (DesignCanvas), a still one is.
            _ = await app.run("prefs.set", ["kind": "checkbox", "key": "enable_cad_feature", "value": true])
            await app.refreshViewOptions()
            await closeMenu(); await app.design.start(); vc.win.tab = .design
            let open = await wait(8) { app.design.open && !app.design.verbs.isEmpty }
            await settle(1200)
            let p = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), a0 = app.design.context.count
            router.hover(at: nil); await settle(); await screen("t7-button-design-before"); let before = shot("t7-button-design-before")
            await settle(900); await screen("t7-button-design-same"); let same = shot("t7-button-design-same")
            await drag(.secondary, from: p, by: D)
            let panHit = onCanvas && !menuSeen && app.design.context.count == a0
            await settle(); await screen("t7-button-design-after"); let after = shot("t7-button-design-after")
            // The middle of the canvas, clear of the panels at its sides; the shot before the drag shows what changes by itself.
            let middle = area(canvas.bounds.insetBy(dx: canvas.bounds.width * 0.25, dy: canvas.bounds.height * 0.25))
            let idle = before.flatMap { b in same.map { $0.diff(b, middle) } } ?? -1, went = same.flatMap { s in after.map { $0.diff(s, middle) } } ?? -1
            let pans = panHit && idle >= 0 && went > 200 && went > idle * 5
            _ = await app.run("prefs.set", ["kind": "combobox", "key": "right_mouse_drag_action", "value": "0"])
            await app.refreshViewOptions(); await settle()
            let n0 = app.design.context.count
            await drag(.secondary, from: p, by: D)
            let hit = onCanvas, dragMenu = menuSeen, n1 = app.design.context.count
            mouse.down(0, at: p); let on = mouse.hitView(0); try? await Task.sleep(for: .milliseconds(80)); mouse.up(0)
            let asked = await wait(4) { app.design.context.count > n1 }, up = await wait(3) { menuUp() }
            await settle(500); await screen("t7-button-design")
            await closeMenu()
            // A narrow window, where the 3D view lies on the sidebar page's navigation stack: the same drag must not go back to that page.
            let frame = vc.parent as? TestFrameController
            frame?.setSize(width: 600, height: nil)
            let narrow = await wait(4) { vc.split?.isCollapsed == true && !vc.sidebarIsFront }
            await settle(900)
            await drag(.secondary, from: CGPoint(x: canvas.bounds.midX - D.x / 2, y: canvas.bounds.midY), by: D)
            let hitNarrow = onCanvas, left = vc.sidebarIsFront
            await screen("t7-button-design-narrow")
            frame?.setSize(width: nil, height: nil); _ = await rotate(vc, .landscape); await settle(900)
            _ = await app.run("prefs.set", ["kind": "combobox", "key": "right_mouse_drag_action", "value": "1"])
            _ = await app.run("prefs.set", ["kind": "checkbox", "key": "enable_cad_feature", "value": false])
            await app.refreshViewOptions(); await app.design.start(); vc.win.tab = .prepare; await settle()
            check("t7-button-design", open && pans && hit && on === canvas && narrow && hitNarrow && !left && !dragMenu && n1 == n0 && asked && up && router.mouse.right == 1,
                  "open \(open); drag that pans: on the canvas without a menu \(panHit), \(went) px differ (\(idle) without it); set to none: on the canvas \(hit), drag: menu \(dragMenu), asked \(n1 - n0) time(s); click on \(on.map { "\(type(of: $0))" } ?? "nil"): asked \(asked), menu \(up); "
                  + "narrow window \(narrow): on the canvas \(hitNarrow), back to the sidebar page \(left)" + mouse.problem)
        }
        vc.perform(.viewDefault); app.deselectAll()
    }
}

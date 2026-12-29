import UIKit

/// FLOW_ONLY=t4 (feature list T4): the camera. Every step drives the app's own key and menu paths
/// (MainViewController.handleCanvasKey / perform) and measures the result through the core's picks: the screen box of
/// an object (a coarse grid, then a fine one around it) or the plate under the canvas centre. Gated (`want`); each step
/// sets up what it needs and puts it back, so FLOW_ONLY=<step> runs it alone.
extension ScriptedFlow {
    static let t4Steps = ["t4-zoom-keys", "t4-fit", "t4-current-plate", "t4-auto-perspective", "t4-tab", "t4-focus-follow"]

    static func partCT4(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2, let block = app.objects.first?.id, let benchy = app.objects.last?.id else {
            for s in t4Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core's camera" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas, vp = canvas.viewport!
        func settle(_ ms: Int = 500) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        /// Waits until the camera has stopped: the core applies a framing (Z, a view) in drawFrame over one or more
        /// frames, and the display link pauses once drawFrame stops asking for frames. A fixed sleep was too short
        /// in a combined run on a busy Simulator (t4-auto-perspective compared Benchy before Z had zoomed in).
        func settleCamera(_ seconds: Double = 4) async {
            canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(150))
            var still = 0
            _ = await wait(seconds) { still = canvas.isIdle ? still + 1 : 0; return still >= 2 }
            try? await Task.sleep(for: .milliseconds(100))
        }
        /// A key on the canvas, as a hardware keyboard sends it (handleCanvasKey); true when the app took it.
        func key(_ code: UIKeyboardHIDUsage, _ chars: String, settle ms: Int = 500) async -> Bool {
            let took = vc.handleCanvasKey(keyCode: code, chars: chars, mods: [])
            await settle(ms)
            return took
        }
        /// The screen box (canvas points) of what the core picks as object `obj` (nil: any object).
        func box(_ obj: Int?, step: CGFloat, in r: CGRect? = nil) -> CGRect? {
            let bd = r.map { $0.intersection(canvas.bounds) } ?? canvas.bounds
            guard !bd.isNull, bd.width > 0, bd.height > 0 else { return nil }
            var lo = CGPoint(x: CGFloat.infinity, y: .infinity), hi = CGPoint(x: -CGFloat.infinity, y: -.infinity)
            for y in stride(from: bd.minY + step / 2, to: bd.maxY, by: step) { for x in stride(from: bd.minX + step / 2, to: bd.maxX, by: step) {
                let k = vp.pickAt(x: x, y: y)
                guard JSON.string(k, "kind") == "object", obj == nil || JSON.int(k, "obj", -1) == obj else { continue }
                lo = CGPoint(x: min(lo.x, x), y: min(lo.y, y)); hi = CGPoint(x: max(hi.x, x), y: max(hi.y, y))
            } }
            return lo.x.isFinite ? CGRect(x: lo.x, y: lo.y, width: hi.x - lo.x, height: hi.y - lo.y) : nil
        }
        /// A 12 pt grid finds the object, then a 3 pt grid measures it.
        func fineBox(_ obj: Int?) -> CGRect? {
            guard let c = box(obj, step: 12) else { return nil }
            return box(obj, step: 3, in: c.insetBy(dx: -15, dy: -15))
        }
        func fmt(_ r: CGRect?) -> String { r.map { String(format: "%.0f×%.0f@(%.0f,%.0f)", $0.width, $0.height, $0.midX, $0.midY) } ?? "none" }
        /// Edge distance of two boxes (sum over the four edges), large when either is missing.
        func gap(_ a: CGRect?, _ b: CGRect?) -> CGFloat {
            guard let a, let b else { return 9999 }
            return abs(a.minX - b.minX) + abs(a.maxX - b.maxX) + abs(a.minY - b.minY) + abs(a.maxY - b.maxY)
        }
        func home() async {
            app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }
            vc.perform(.viewDefault); await settle()
        }
        if want("t4-zoom-keys") {
            // Camera::update_zoom(±1) from I / O: zoom / (1 ∓ 0.1), about the canvas centre.
            await home()
            let b0 = fineBox(nil)
            let i = await key(.keyboardI, "i")
            let b1 = fineBox(nil)
            let o1 = await key(.keyboardO, "o"), o2 = await key(.keyboardO, "o")
            let b2 = fineBox(nil)
            func ratio(_ a: CGRect?, _ b: CGRect?) -> Double { guard let a, let b, a.width > 0 else { return 0 }; return b.width / a.width }
            let zin = ratio(b0, b1), zout = ratio(b1, b2)
            check("t4-zoom-keys", i && o1 && o2 && (1.05...1.18).contains(zin) && (0.76...0.9).contains(zout),
                  String(format: "I: width ×%.3f (desktop ×1.111); O twice: ×%.3f (×0.826); ", zin, zout)
                  + "\(fmt(b0)) → \(fmt(b1)) → \(fmt(b2))")
        }

        if want("t4-fit") {
            // Z: zoom_to_selection frames the selection (its box centred and filling the view); none selected: all objects.
            await home()
            app.select(object: block); _ = await wait(3) { app.selection == [block] }
            for _ in 0..<4 { _ = await key(.keyboardO, "o", settle: 100) }
            await settle()
            let far = fineBox(block)
            let z = await key(.keyboardZ, "z")
            let near = fineBox(block), c = canvas.bounds
            let centred = near.map { abs($0.midX - c.midX) < c.width * 0.12 && abs($0.midY - c.midY) < c.height * 0.12 } ?? false
            let grew = (far?.width ?? 0) > 0 && (near?.width ?? 0) > 2 * (far?.width ?? 0)
            app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }
            for _ in 0..<12 { _ = await key(.keyboardI, "i", settle: 100) }
            await settle()
            let before = (box(block, step: 12) != nil ? 1 : 0) + (box(benchy, step: 12) != nil ? 1 : 0)
            let zAll = await key(.keyboardZ, "z")
            let a = box(block, step: 12), b = box(benchy, step: 12)
            let all = a != nil && b != nil
            if all { await screen("t4-fit-all") }
            await home()
            check("t4-fit", z && zAll && centred && grew && all,
                  "selection: \(fmt(far)) → \(fmt(near)) on a \(Int(c.width))×\(Int(c.height)) canvas (centred \(centred)); "
                  + "none selected after 12× I: \(before) of 2 objects in view, after Z: block \(fmt(a)), benchy \(fmt(b))")
        }

        if want("t4-current-plate") {
            // ⌘7 Current plate (MainFrame ViewPlate): the camera moves to the current plate; the canvas centre is on it.
            let plates0 = app.plateCount
            if app.plateCount < 2 { app.addPlate(); _ = await wait(4) { app.plateCount >= 2 } }
            func centrePlate() -> Int { JSON.int(vp.pickAt(x: canvas.bounds.midX, y: canvas.bounds.midY), "plate", -1) }
            app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 }
            await home()
            let start = centrePlate()
            app.selectPlate(1); _ = await wait(3) { app.currentPlate == 1 }
            await settle()
            let selected = centrePlate()
            vc.perform(.viewPlate); await settle()
            let on2 = centrePlate()
            if on2 == 1 { await screen("t4-current-plate-2") }
            app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 }
            vc.perform(.viewPlate); await settle()
            let on1 = centrePlate()
            let bound = MenuAction.viewPlate.key.map { $0.input == "7" && $0.mods == .command } ?? false
            if plates0 < 2, !app.objects.contains(where: { $0.plate == 1 }) {
                app.deletePlate(1); _ = await wait(4) { app.plateCount == plates0 }
            }
            await home()
            check("t4-current-plate", on2 == 1 && on1 == 0 && bound,
                  "centre on plate \(start + 1) at home; plate 2 selected: \(selected + 1); ⌘7: \(on2 + 1); plate 1 + ⌘7: \(on1 + 1); "
                  + "menu key ⌘7 \(bound)")
        }

        if want("t4-auto-perspective") {
            // Auto Perspective: the side views (Top here) use Orthographic, the default view Perspective.
            // Benchy from the top at one zoom: Perspective shows its higher parts larger than Orthographic does.
            // The camera type is read back from the core (an automatic switch writes use_perspective_camera, as
            // Camera::set_type), and each option is sent even when the app's copy already shows it: the copy goes
            // stale after an automatic switch. Benchy is framed first (Z), where the perspective outline differs by more
            // than the 3 pt grid; at the plate zoom it doesn't. The eye stays 1000 mm out at every zoom, as the desktop's
            // (D58), so its 48 mm height changes the outline by a few points only.
            await app.refreshViewOptions()
            let persp0 = JSON.bool(app.viewOptions, "use_perspective_camera", true), auto0 = JSON.bool(app.viewOptions, "auto_perspective")
            func force(_ k: String, _ on: Bool) async {
                app.setViewOption(k, on)
                _ = await wait(3) { JSON.bool(app.viewOptions, k, !on) == on }
                await settle(200)
            }
            func perspectiveNow() async -> Bool { await app.refreshViewOptions(); return JSON.bool(app.viewOptions, "use_perspective_camera", true) }
            await force("auto_perspective", false); await force("use_perspective_camera", true)
            await home()
            await settleCamera()
            let homeP = fineBox(benchy)
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            _ = await key(.keyboardZ, "z", settle: 100); await settleCamera()
            // Z has framed Benchy when its outline is far larger than at the plate zoom (about 4×); wait for it.
            var zoomed = fineBox(benchy)
            for _ in 0..<10 where (zoomed?.width ?? 0) < (homeP?.width ?? 1) * 2 {
                await settleCamera(1); zoomed = fineBox(benchy)
            }
            app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }
            vc.perform(.viewTop); await settleCamera()
            let p = fineBox(benchy), pType = await perspectiveNow()
            await force("use_perspective_camera", false)
            vc.perform(.viewTop); await settleCamera()
            let o = fineBox(benchy), oType = await perspectiveNow()
            await force("use_perspective_camera", true); await force("auto_perspective", true)
            vc.perform(.viewTop); await settleCamera()
            let a = fineBox(benchy), aType = await perspectiveNow()
            if a != nil { await screen("t4-auto-top") }
            vc.perform(.viewDefault); await settleCamera()
            let d = fineBox(benchy), dType = await perspectiveNow()
            await force("auto_perspective", auto0); await force("use_perspective_camera", persp0)
            await home()
            let dPO = gap(p, o), dAO = gap(a, o), dDH = gap(d, homeP)
            func t(_ b: Bool) -> String { b ? "P" : "O" }
            check("t4-auto-perspective", dPO > 3 && dAO <= 3 && dDH <= 8 && pType && !oType && !aType && dType,
                  "Z framed \(fmt(homeP)) → \(fmt(zoomed)); Top: Perspective \(fmt(p)) [\(t(pType))], Orthographic \(fmt(o)) [\(t(oType))] (edges differ \(Int(dPO)) pt); "
                  + "Auto on, Top: \(fmt(a)) [\(t(aType))] (\(Int(dAO)) pt from Orthographic); Auto on, default view \(fmt(d)) "
                  + "[\(t(dType))] (\(Int(dDH)) pt from Perspective's \(fmt(homeP)))")
        }

        if want("t4-tab") {
            // Tab: Prepare ↔ Preview (Shortcuts.cpp "Tab").
            let t1 = await key(.keyboardTab, "\t"), preview = vc.win.tab == .preview
            if preview { await screen("t4-tab-preview") }
            let t2 = await key(.keyboardTab, "\t"), prepare = vc.win.tab == .prepare
            if app.slice.isRunning { app.cancelSlice(); _ = await wait(10) { !app.slice.isRunning } }
            check("t4-tab", t1 && t2 && preview && prepare, "Tab: Preview \(preview); Tab again: Prepare \(prepare)")
        }
        if want("t4-focus-follow") {
            // Focus mode (2.5.1 PartPlateList::select_plate): a plate change moves the camera target to the new plate's
            // centre, through plate.select and through the switcher's thumbnail; the angles and zoom stay, so a round trip
            // back to plate 1 puts the block where it was. Out of focus mode a plate change leaves the camera alone.
            func centrePlate() -> Int { JSON.int(vp.pickAt(x: canvas.bounds.midX, y: canvas.bounds.midY), "plate", -1) }
            func focus(_ on: Bool) async -> Bool {
                if JSON.bool(app.viewOptions, "focus_mode") != on { vc.perform(.focusMode) }
                return await wait(3) { JSON.bool(app.viewOptions, "focus_mode") == on }
            }
            await app.refreshViewOptions()
            let plates0 = app.plateCount
            if app.plateCount < 2 { app.addPlate(); _ = await wait(4) { app.plateCount >= 2 } }
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            _ = await app.run("selection.to_plate", ["plate": 1])
            let moved = await wait(4) { app.objects.first(where: { $0.id == benchy })?.plate == 1 }
            app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 }
            await home()
            let offCentre = centrePlate()
            app.selectPlate(1); _ = await wait(3) { app.currentPlate == 1 }
            await settle()
            let offAfter = centrePlate()   // focus off: the camera stays on plate 1
            app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 }
            await home()
            let on = await focus(true)
            await settle(700)
            let block0 = fineBox(block)
            app.selectPlate(1); _ = await wait(3) { app.currentPlate == 1 }
            await settle(700)
            let viaSelect = centrePlate(), benchyBox = fineBox(benchy)
            if viaSelect == 1 { await screen("t4-focus-follow-2") }
            // back to plate 1 through the switcher's first thumbnail (72 pt, from 10 pt inside the insets + 8 pt padding)
            let ins = canvas.safeAreaInsets, touch = SyntheticTouch(canvas)
            var tapped = false
            for dy in stride(from: CGFloat(30), through: CGFloat(80), by: 12) where !tapped {
                await touch.tap(at: CGPoint(x: ins.left + 54, y: ins.top + dy))
                tapped = await wait(1.5) { app.currentPlate == 0 }
            }
            await settle(700)
            let viaSwitcher = centrePlate(), block1 = fineBox(block)
            let dBlock = gap(block0, block1)
            _ = await focus(false)
            app.select(object: benchy); app.undo()
            let back = await wait(4) { app.objects.first(where: { $0.id == benchy })?.plate == 0 }
            app.deselectAll()
            if app.plateCount > plates0 { let c = app.plateCount; app.deletePlate(c - 1); _ = await wait(4) { app.plateCount < c } }
            await home()
            check("t4-focus-follow", moved && on && offAfter == offCentre && viaSelect == 1 && benchyBox != nil
                  && tapped && viaSwitcher == 0 && dBlock <= 8 && back,
                  "focus off: centre on plate \(offCentre + 1), plate 2 selected: still \(offAfter + 1); focus on: plate 2 via "
                  + "plate.select → centre on \(viaSelect + 1), Benchy \(fmt(benchyBox)); switcher thumbnail 1 tapped \(tapped) → "
                  + "centre on \(viaSwitcher + 1), block \(fmt(block0)) → \(fmt(block1)) (\(Int(dBlock)) pt); undone \(back)")
        }
    }
}

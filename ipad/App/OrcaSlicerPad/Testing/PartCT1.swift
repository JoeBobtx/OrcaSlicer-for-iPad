import UIKit

/// FLOW_ONLY=t1 (feature list T1): the app's check of the drawings r6-core verified in its own renders. Each step
/// stages one state on the two fixtures, takes a screen and measures it: pixel counts on the Simulator's own
/// screenshot (ScriptedFlow.shot), picks, and real gestures (SyntheticTouch). Every step is gated (`want`), sets
/// up what it needs and undoes it, so FLOW_ONLY=<step> runs it alone.
extension ScriptedFlow {
    static let t1Steps = ["t1-axes", "t1-gridlines", "t1-menu-gridlines", "t1-exclusion", "t1-focus", "t1-height-limit",
                          "t1-icon-delete", "t1-icon-move-front", "t1-plate-limit", "t1-plate-menu", "t1-scale-control"]

    static func partCT1(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2, let block = app.objects.first?.id, let benchy = app.objects.last?.id else {
            for s in t1Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core draws these" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        // The pixel counts below are of lines over the light background: the device may be set to dark.
        let window = vc.view.window, style = window?.overrideUserInterfaceStyle ?? .unspecified
        window?.overrideUserInterfaceStyle = .light
        defer { window?.overrideUserInterfaceStyle = style }
        try? await Task.sleep(for: .milliseconds(600))
        let canvas = vc.canvas, vp = canvas.viewport!, cc = vc.canvasController!
        let touch = SyntheticTouch(canvas)
        func state() async -> [String: Any] { (try? await e.call(Cmd.projectState)) ?? [:] }
        func settle(_ ms: Int = 600) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        /// The canvas as fractions of the screenshot: in the main view's own (upright) space, which fills the screen
        /// (the emulated landscape turns it inside a portrait window; the host script turns the shot back).
        let area: CGRect = {
            let f = canvas.convert(canvas.bounds, to: vc.view), s = vc.view.bounds.size
            return CGRect(x: f.minX / s.width, y: f.minY / s.height, width: f.width / s.width, height: f.height / s.height)
        }()
        /// Screen `a`, change something, screen `b`: the pixels that differ on the canvas (-1 without shots).
        func shots(_ a: String, _ b: String, change: () async -> Void) async -> (Shot?, Shot?) {
            await screen(a); let sa = shot(a)
            await change(); await settle()
            await screen(b); return (sa, shot(b))
        }
        /// Objects the core picks anywhere on the canvas (a 12-point grid).
        func pickedObjects() -> Set<Int> {
            let bd = canvas.bounds
            var seen = Set<Int>()
            for y in stride(from: bd.minY + 6, to: bd.maxY, by: 12) { for x in stride(from: bd.minX + 6, to: bd.maxX, by: 12) {
                let k = vp.pickAt(x: x, y: y)
                if JSON.string(k, "kind") == "object" { seen.insert(JSON.int(k, "obj", -1)) }
            } }
            return seen
        }
        /// The plate icons the core draws for `plate`, found by pick (5-point grid), each at a point inside it.
        func plateIcons(_ plate: Int) -> [String: CGPoint] {
            let bd = canvas.bounds
            var icons: [String: CGPoint] = [:]
            for y in stride(from: bd.minY + 10, to: bd.maxY - 10, by: 5) { for x in stride(from: bd.minX + 10, to: bd.maxX - 10, by: 5) {
                let k = vp.pickAt(x: x, y: y)
                if let i = k["plate_icon"] as? String, JSON.int(k, "plate", -1) == plate, icons[i] == nil { icons[i] = CGPoint(x: x + 2, y: y + 2) }
            } }
            return icons
        }
        func addPlates(to n: Int) async -> Bool {
            for _ in 0..<40 where app.plateCount < n {
                let c = app.plateCount
                app.addPlate()
                if !(await wait(4) { app.plateCount > c }) { break }
            }
            return app.plateCount >= n
        }
        /// Deletes the empty plates past the first `n` (from the end).
        func trimPlates(to n: Int) async {
            for i in stride(from: app.plateCount - 1, through: n, by: -1) where !app.objects.contains(where: { $0.plate == i }) {
                let c = app.plateCount
                app.deletePlate(i)
                _ = await wait(4) { app.plateCount < c }
            }
            if app.currentPlate != 0 { app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 } }
        }
        func viewFlag(_ a: MenuAction, _ on: Bool) async -> Bool {
            guard let k = a.viewKey else { return false }
            if JSON.bool(app.viewOptions, k) != on { vc.perform(a) }
            return await wait(3) { JSON.bool(app.viewOptions, k) == on }
        }
        /// The View menu's check mark for `a`, as UIKit validates the command.
        func menuChecked(_ a: MenuAction) -> Bool { let c = a.command(); vc.validate(c); return c.state == .on }
        let plates0 = app.plateCount
        await app.refreshViewOptions()

        if want("t1-axes") {
            // Bed3D's axes from the origin (red X, green Y, blue Z), on and off: the pixels at the origin change.
            app.deselectAll()
            canvas.setView("iso"); canvas.zoom(to: "plate")
            _ = await viewFlag(.showAxes, false); await settle()
            let (off, on) = await shots("t1-axes-off", "t1-axes-on") { _ = await viewFlag(.showAxes, true) }
            let d = off.flatMap { o in on.map { $0.diff(o, area) } } ?? -1
            let checked = menuChecked(.showAxes)
            check("t1-axes", d > 150 && checked && JSON.bool(app.viewOptions, "show_axes"),
                  "axes on vs off: \(d) canvas pixels differ; View menu check mark \(checked)")
        }

        if want("t1-gridlines") {
            // The canvas popup's Gridlines (enabled, check mark from view.options): off takes Bed_2D's grid away.
            app.deselectAll()
            canvas.setView("top"); canvas.zoom(to: "plate")
            _ = await viewFlag(.showGridlines, true); await settle()
            let enabled = cc.popupEnabled(.showGridlines)
            let (on, off) = await shots("t1-gridlines-on", "t1-gridlines-off") { _ = await viewFlag(.showGridlines, false) }
            let d = on.flatMap { a in off.map { $0.diff(a, area, tol: 12) } } ?? -1
            let wasOff = !JSON.bool(app.viewOptions, "show_plate_gridlines", true)
            _ = await viewFlag(.showGridlines, true)
            check("t1-gridlines", enabled && wasOff && d > 1000, "popup item enabled \(enabled); off: \(d) canvas pixels differ from on")
        }

        if want("t1-menu-gridlines") {
            // View ▸ Show Gridlines: the command's check mark follows the flag, both ways.
            _ = await viewFlag(.showGridlines, true)
            let c1 = menuChecked(.showGridlines)
            vc.perform(.showGridlines)
            let off = await wait(3) { !JSON.bool(app.viewOptions, "show_plate_gridlines", true) }
            let c2 = menuChecked(.showGridlines)
            await settle(); await screen("t1-menu-gridlines-off")
            vc.perform(.showGridlines)
            let on = await wait(3) { JSON.bool(app.viewOptions, "show_plate_gridlines") }
            check("t1-menu-gridlines", c1 && off && !c2 && on && menuChecked(.showGridlines),
                  "checked \(c1) → off \(off), unchecked \(!c2) → back on \(on)")
        }

        if want("t1-exclusion") {
            // A bed_exclude_volumes region (0..80 mm square) with the first fixture moved into it: the part inside
            // turns translucent red (render_exclusion_volume_intersections); the region taken away, no red.
            // (the filament is made green first: on a red one the red cannot be told apart)
            var notes: [String] = []
            let color0 = JSON.string(await app.run("presets.filament_color_get", ["slot": 0]), "primary", "#FF6A13")
            _ = await app.run("presets.filament_color", ["slot": 0, "color": "#30B050"]); await app.refreshPresets()
            app.select(object: block); _ = await wait(3) { app.selection == [block] }
            let off0 = JSON.doubles(JSON.array(JSON.array(await state(), "objects")[block], "instances").first, "offset")
            if off0.count == 3 { _ = await app.run("selection.translate", ["delta": [40 - off0[0], 40 - off0[1], 0]]) }
            app.deselectAll()
            canvas.setView("top"); canvas.zoom(to: "plate"); await settle()
            func reds(_ s: Shot?) -> Int { s?.count(area) { r, g, b in r - g > 30 && r - b > 30 } ?? -1 }
            let (none, inside) = await shots("t1-exclusion-none", "t1-exclusion-inside") {
                _ = await app.run(Cmd.configSet, ["type": "printer", "key": "bed_exclude_volumes", "value": "0x0, 80x0, 80x80, 0x80"])
            }
            _ = await app.run(Cmd.configSet, ["type": "printer", "key": "bed_exclude_volumes", "value": ""]); await settle()
            await screen("t1-exclusion-back"); let back = shot("t1-exclusion-back")
            _ = await app.run(Cmd.presetsDiscard, ["type": "printer"]); await app.refreshPresets()
            let rn = reds(none), ri = reds(inside), rb = reds(back)
            notes.append("red canvas pixels: no region \(rn), object inside it \(ri), region removed \(rb)")
            app.select(object: block); app.undo(); try? await Task.sleep(for: .milliseconds(400))
            let off1 = JSON.doubles(JSON.array(JSON.array(await state(), "objects")[block], "instances").first, "offset")
            let undone = off0.count == 3 && off1.count == 3 && abs(off0[0] - off1[0]) < 0.01
            notes.append("moved back \(undone)")
            app.deselectAll()
            _ = await app.run("presets.filament_color", ["slot": 0, "color": color0]); await app.refreshPresets()
            check("t1-exclusion", ri > rn + 300 && abs(rb - rn) < 200 && undone, notes.joined(separator: "; "))
        }

        if want("t1-focus") {
            // Benchy on a second plate, the first current: Focus mode zooms to it and the other plate's object can't be
            // picked anywhere; off, it can again.
            var notes: [String] = []
            let added = await addPlates(to: 2)
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            _ = await app.run("selection.to_plate", ["plate": 1])
            let moved = await wait(4) { app.objects.first(where: { $0.id == benchy })?.plate == 1 }
            app.deselectAll(); app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 }
            canvas.setView("iso"); canvas.zoom(to: "all"); await settle()
            _ = await wait(3) { pickedObjects().contains(benchy) }   // the picking map comes with the next drawn frame
            let before = pickedObjects()
            _ = await shots("t1-focus-off", "t1-focus-on") { _ = await viewFlag(.focusMode, true) }
            let during = pickedObjects()
            _ = await viewFlag(.focusMode, false)
            canvas.setView("iso"); canvas.zoom(to: "all"); await settle()
            let after = pickedObjects()
            notes.append("plates \(app.plateCount) (added \(added)), Benchy on plate 2 \(moved)")
            notes.append("picked: off \(before.sorted()), focus on \(during.sorted()), off again \(after.sorted())")
            app.select(object: benchy); app.undo()
            let back = await wait(4) { app.objects.first(where: { $0.id == benchy })?.plate == 0 }
            app.deselectAll(); await trimPlates(to: plates0)
            notes.append("undone to plate 1 \(back), plates \(app.plateCount)")
            check("t1-focus", moved && before.contains(benchy) && !during.contains(benchy) && during.contains(block) && after.contains(benchy) && back,
                  notes.joined(separator: "; "))
        }

        if want("t1-height-limit") {
            // By-object printing draws PartPlate's height-limit rods and lids in blue on the current plate; by layer none.
            app.deselectAll()
            canvas.setView("iso"); canvas.zoom(to: "plate")
            // project.state after config.set: the core validates the plate there (the height limits follow it)
            _ = await app.run(Cmd.configSet, ["type": "print", "key": "print_sequence", "value": "by layer"])
            _ = await app.run(Cmd.projectState); await settle(800)
            var diag: [String] = []
            // The 1-pixel lines over the light background, downscaled in the screenshot: pale lavender (~200,200,210).
            // The top 70 % of the canvas: above the validation notice; the clearance hulls lie on the dark bed.
            let top = CGRect(x: area.minX, y: area.minY, width: area.width, height: area.height * 0.7)
            func blues(_ s: Shot?) -> Int { s?.count(top) { r, g, b in r > 150 && r < 225 && b - r >= 6 && b - g >= 6 } ?? -1 }
            let (layer, object) = await shots("t1-height-limit-layer", "t1-height-limit-object") {
                do { _ = try await e.call(Cmd.configSet, ["type": "print", "key": "print_sequence", "value": "by object"]) }
                catch { diag.append("config.set: \(EngineError(error).message)") }
                let st = await app.run(Cmd.projectState) ?? [:]
                diag.append("validation \((st["validation"] as? [String: Any]).map { "\($0["error"] ?? "")/\($0["type"] ?? "")" } ?? "none")")
                let v = (try? await e.call(Cmd.configGet, ["type": "print"])) ?? [:]
                diag.append("print_sequence \(JSON.string(v, "print_sequence"))\(JSON.string(v["values"] as? [String: Any], "print_sequence"))")
                try? await Task.sleep(for: .milliseconds(400))
            }
            _ = await app.run(Cmd.presetsDiscard, ["type": "print"]); await app.refreshPresets()
            _ = await app.run(Cmd.projectState)
            let bl = blues(layer), bo = blues(object)
            check("t1-height-limit", bo > bl + 1000, "blue canvas pixels: by layer \(bl), by object \(bo); \(diag.joined(separator: "; "))")
        }

        if want("t1-icon-move-front") {
            // A second (empty) plate: its Move-to-front icon, tapped with a finger, makes it plate 1 (the objects'
            // plate becomes 2); tapped again on plate 2, back as before.
            var notes: [String] = []
            let added = await addPlates(to: 2)
            app.deselectAll(); app.selectPlate(1); _ = await wait(3) { app.currentPlate == 1 }
            canvas.setView("top"); canvas.zoom(to: "plate"); await settle()   // the icons right of the plate
            let icons = plateIcons(1)
            await screen("t1-plate-icons")
            var front = false, back = false
            if let p = icons["move_front"] {
                await touch.tap(at: p)
                front = await wait(4) { app.objects.allSatisfy { $0.plate == 1 } }
                await settle(); await screen("t1-icon-move-front")
                await touch.tap(at: p)
                back = await wait(4) { app.objects.allSatisfy { $0.plate == 0 } }
            }
            notes.append("plate 2's icons by pick \(icons.keys.sorted()) (plate added \(added)); objects to plate 2 \(front), back \(back)")
            await trimPlates(to: plates0)
            check("t1-icon-move-front", icons["move_front"] != nil && front && back, notes.joined(separator: "; "))
        }

        if want("t1-icon-delete") {
            // The empty second plate's Delete icon, tapped with a finger: the plate goes.
            let added = await addPlates(to: plates0 + 1)
            let last = app.plateCount - 1, n = app.plateCount
            app.deselectAll(); app.selectPlate(last); _ = await wait(3) { app.currentPlate == last }
            canvas.setView("top"); canvas.zoom(to: "plate"); await settle()
            let icons = plateIcons(last)
            var gone = false
            if let p = icons["close"] {
                await touch.tap(at: p)
                gone = await wait(4) { app.plateCount == n - 1 }
                await settle(); await screen("t1-icon-delete")
            }
            await trimPlates(to: plates0)
            check("t1-icon-delete", added && icons["close"] != nil && gone,
                  "plate \(last + 1)'s icons \(icons.keys.sorted()); Delete tapped: plates \(n) → \(app.plateCount) (\(gone))")
        }

        if want("t1-plate-limit") {
            // PartPlateList's 36: plates added up to plates_max; then Add Plate (toolbar), Duplicate Plate (menu) are
            // dimmed and plate.add changes nothing.
            var notes: [String] = []
            let max = app.platesMax
            let full = max > 0 ? await addPlates(to: max) : false
            try? await Task.sleep(for: .milliseconds(500))
            let toolbarOff = !cc.tapTool("addplate"), dupOff = !vc.isEnabled(.duplicatePlate), modelOff = !app.canAddPlate
            _ = await app.run("plate.add"); try? await Task.sleep(for: .milliseconds(400))
            let stays = app.plateCount == max
            app.deselectAll(); canvas.setView("top"); canvas.zoom(to: "plate"); canvas.zoomStep(0.15); await settle(800)
            await screen("t1-plate-limit")
            notes.append("plates_max \(max); filled \(full) (\(app.plateCount)); Add Plate dimmed \(toolbarOff), Duplicate Plate dimmed \(dupOff), canAddPlate false \(modelOff); plate.add at the limit keeps \(app.plateCount) \(stays)")
            await trimPlates(to: plates0)
            notes.append("trimmed back to \(app.plateCount)")
            check("t1-plate-limit", max == 36 && full && toolbarOff && dupOff && modelOff && stays && app.plateCount == plates0,
                  notes.joined(separator: "; "))
        }

        if want("t1-plate-menu") {
            // A long press (a real finger, held) on the plate's empty bed opens PartPlate's menu (menu.get {plate}).
            var notes: [String] = []
            app.deselectAll(); canvas.setView("top"); canvas.zoom(to: "plate"); await settle()
            let bd = canvas.bounds
            var spot: CGPoint?
            scan: for y in stride(from: bd.midY, to: bd.maxY - 80, by: 10) { for x in stride(from: bd.midX - 200, to: bd.midX + 200, by: 10) {
                let k = vp.pickAt(x: x, y: y)
                if JSON.string(k, "kind") != "object", JSON.int(k, "bed_plate", -1) == app.currentPlate, k["plate_icon"] == nil {
                    spot = CGPoint(x: x, y: y); break scan
                }
            } }
            let expected = await app.menuItems(plate: app.currentPlate).compactMap { JSON.string($0, "label").isEmpty ? nil : JSON.string($0, "label") }
            var shown: [String] = []
            if let p = spot {
                touch.down(0, at: p); try? await Task.sleep(for: .milliseconds(1300)); touch.up(0)
                _ = await wait(4) { !menuLabels(vc).isEmpty }
                try? await Task.sleep(for: .milliseconds(500))
                shown = menuLabels(vc)
                await screen("t1-plate-menu")
                for i in canvas.interactions { (i as? UIContextMenuInteraction)?.dismissMenu() }
                _ = await wait(3) { menuLabels(vc).isEmpty }
            }
            let missing = expected.filter { !shown.contains($0) }
            notes.append("pressed at \(spot.map { "(\(Int($0.x)), \(Int($0.y)))" } ?? "none"); menu.get {plate}: \(expected.count) items; on screen \(shown.count) labels; missing \(missing)")
            check("t1-plate-menu", spot != nil && expected.count >= 10 && missing.isEmpty, notes.joined(separator: "; "))
        }

        if want("t1-scale-control") {
            // Scale's +X grabber dragged by a finger: alone it scales about the centre (both sides move); with Control
            // held (a hardware keyboard) it keeps the opposite face (min X stays), as GLGizmoScale3D's single side.
            var notes: [String] = []
            app.select(object: block); _ = await wait(3) { app.selection == [block] }
            vc.win.gizmo = "Scale"
            canvas.setView("top"); canvas.zoom(to: "selection"); canvas.zoomStep(0.6); await settle(800)
            func box() async -> (minX: Double, sizeX: Double)? {
                let i = (try? await e.call("gizmo.info", ["coords": "world"])) ?? [:]
                let p = JSON.doubles(i, "position"), s = JSON.doubles(i, "size")
                return p.count == 3 && s.count == 3 ? (p[0] - s[0] / 2, s[0]) : nil
            }
            let bd = canvas.bounds
            var grabbers: [String: CGPoint] = [:]
            for y in stride(from: bd.minY + 20, to: bd.maxY - 20, by: 6) { for x in stride(from: bd.minX + 20, to: bd.maxX - 20, by: 6) {
                let k = vp.pickAt(x: x, y: y)
                if JSON.string(k, "kind") == "gizmo", JSON.string(k, "gizmo").lowercased() == "scale" {
                    let g = "\(k["grabber"] ?? "")"; if grabbers[g] == nil { grabbers[g] = CGPoint(x: x + 2, y: y + 2) }
                }
            } }
            // +X: of the X pair (0, 1), the one further right in the top view
            let plusX = [grabbers["0"], grabbers["1"]].compactMap { $0 }.max { $0.x < $1.x }
            await screen("t1-scale-grabbers")
            var free: (Double, Double)?, ctrl: (Double, Double)?
            let b0 = await box()
            if let p = plusX, let b0 {
                await touch.drag(0, from: p, to: CGPoint(x: p.x + 50, y: p.y), steps: 10)
                try? await Task.sleep(for: .milliseconds(500))
                if let b = await box() { free = (b.minX - b0.minX, b.sizeX - b0.sizeX) }
                app.undo(); try? await Task.sleep(for: .milliseconds(500))
                canvas.router.setControl(true)
                await touch.drag(0, from: p, to: CGPoint(x: p.x + 50, y: p.y), steps: 10)
                canvas.router.setControl(false)
                try? await Task.sleep(for: .milliseconds(500))
                await settle(); await screen("t1-scale-control")
                if let b = await box() { ctrl = (b.minX - b0.minX, b.sizeX - b0.sizeX) }
                app.undo(); try? await Task.sleep(for: .milliseconds(500))
            }
            let b1 = await box()
            vc.win.gizmo = nil; app.deselectAll()
            func f(_ v: (Double, Double)?) -> String { v.map { String(format: "min X %+.2f, width %+.2f", $0.0, $0.1) } ?? "none" }
            notes.append("grabbers by pick \(grabbers.keys.sorted()); +X at \(plusX.map { "(\(Int($0.x)), \(Int($0.y)))" } ?? "none")")
            notes.append("drag alone: \(f(free)); with Control: \(f(ctrl)); undone \(b1.map { abs($0.sizeX - (b0?.sizeX ?? 0)) < 0.01 } ?? false)")
            let freeOK = free.map { $0.1 > 1 && $0.0 < -0.3 } ?? false, ctrlOK = ctrl.map { $0.1 > 1 && abs($0.0) < 0.05 } ?? false
            check("t1-scale-control", freeOK && ctrlOK && b1.map { abs($0.sizeX - (b0?.sizeX ?? 0)) < 0.01 } == true, notes.joined(separator: "; "))
        }
    }

    /// The labels of the context menu on screen (UIKit's menu views in any of the scene's windows); empty when none.
    @MainActor static func menuLabels(_ vc: MainViewController) -> [String] {
        func menuViews(_ v: UIView) -> [UIView] {
            NSStringFromClass(type(of: v)).contains("ContextMenu") ? [v] : v.subviews.flatMap(menuViews)
        }
        func labels(_ v: UIView) -> [String] { ((v as? UILabel)?.text).map { [$0] } ?? v.subviews.flatMap(labels) }
        let windows = vc.view.window?.windowScene?.windows ?? []
        return windows.flatMap { menuViews($0) }.flatMap(labels)
    }
}

extension ScriptedFlow {
    /// FLOW_ONLY=t2 (feature list T2): Show Labels draws each object's name in a box at its centre (GLCanvas3D::Labels,
    /// the core's ImGui at the display's UI scale). Labels off vs on, top view: the box around each label centre the core
    /// reports (overlay() labels, in pixels) is measured on the screenshot and must have the desktop's size in points:
    /// the 16 px font plus ImGui's padding (~38 pt tall); at 1 px per point (no UI scale) it was half that.
    static func partCT2(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2 else { check("t2-labels", e.isMock, e.isMock ? "mock engine: the core draws these" : "fixtures missing"); return }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas, vp = canvas.viewport!
        await app.refreshViewOptions()
        func labels(_ on: Bool) async -> Bool {
            if JSON.bool(app.viewOptions, "labels") != on { vc.perform(.showLabels) }
            return await wait(3) { JSON.bool(app.viewOptions, "labels") == on }
        }
        let was = JSON.bool(app.viewOptions, "labels")
        app.deselectAll()
        canvas.setView("top"); canvas.zoom(to: "plate")
        _ = await labels(false); canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(600))
        await screen("t2-labels-off"); let off = shot("t2-labels-off")
        let on = await labels(true); canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(800))
        await screen("t2-labels-on"); let shown = shot("t2-labels-on")
        let list = JSON.array(vp.overlay(), "labels")
        var notes: [String] = ["labels on \(on); core labels \(list.map { JSON.string($0, "text") })"]
        var sizes: [(text: String, w: CGFloat, h: CGFloat)] = []
        if let a = off, let b = shown {
            // shot pixels per point, in the main view's upright space (see partCT1's `area`)
            let fx = CGFloat(b.w) / vc.view.bounds.width, fy = CGFloat(b.h) / vc.view.bounds.height
            let origin = canvas.convert(CGPoint.zero, to: vc.view), scale = canvas.contentScaleFactor
            for l in list {
                let at = JSON.doubles(l, "at")
                guard at.count == 2 else { continue }
                let cx = Int((origin.x + CGFloat(at[0]) / scale) * fx), cy = Int((origin.y + CGFloat(at[1]) / scale) * fy)
                // the changed pixels' box in a window around the centre (only the labels differ between the two shots)
                var x0 = Int.max, x1 = Int.min, y0 = Int.max, y1 = Int.min
                let ys = max(0, cy - 70), ye = min(b.h, cy + 70), xs = max(0, cx - 260), xe = min(b.w, cx + 260)
                guard ys < ye, xs < xe, a.w == b.w, a.h == b.h else { notes.append("\(JSON.string(l, "text")) at (\(cx), \(cy)) is off the shot"); continue }
                // row by row from the centre until a row without a change: a neighbour's label may be in the window
                func row(_ y: Int) -> Bool {
                    var hit = false
                    for x in xs..<xe {
                        let i = (y * b.w + x) * 4
                        if abs(Int(a.px[i]) - Int(b.px[i])) > 16 || abs(Int(a.px[i + 1]) - Int(b.px[i + 1])) > 16 || abs(Int(a.px[i + 2]) - Int(b.px[i + 2])) > 16 {
                            x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y); hit = true
                        }
                    }
                    return hit
                }
                var up = cy, down = cy + 1
                while up >= ys, row(up) { up -= 1 }
                while down < ye, row(down) { down += 1 }
                if x1 >= x0 { sizes.append((JSON.string(l, "text"), CGFloat(x1 - x0 + 1) / fx, CGFloat(y1 - y0 + 1) / fy)) }
            }
        }
        notes.append("boxes in points: " + sizes.map { String(format: "%@ %.0f×%.0f", $0.text, $0.w, $0.h) }.joined(separator: ", "))
        // ~8 pt per character of the 16 px font at 2x; at 1 px per point it was ~4
        let sized = !sizes.isEmpty && sizes.count == list.count
            && sizes.allSatisfy { $0.h >= 28 && $0.h <= 52 && $0.w >= CGFloat($0.text.count) * 6 }
        let names = Set(list.map { JSON.string($0, "text") }) == Set(app.objects.filter { $0.plate == app.currentPlate }.map(\.name))
        _ = await labels(was)
        check("t2-labels", on && names && sized, notes.joined(separator: "; "))
    }
}

extension ScriptedFlow {
    /// FLOW_ONLY=ip4 (r6-core's IP.3 and IP.4 packages, 2026-11-24): the focus mode plate switcher (2.5.1's
    /// _render_plate_switcher, an ImGui column of plate thumbnails at the top left) tapped by a synthetic finger through
    /// the router's tap (navigatorTouchAt, as Return), its hover tooltip, and the Realistic view (Phong, shadows, SSAO).
    static func partCIP4(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2, let benchy = app.objects.last?.id else {
            for s in ["focus-switcher", "realistic-view"] where want(s) { check(s, e.isMock, e.isMock ? "mock engine" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas, vp = canvas.viewport!, touch = SyntheticTouch(canvas)
        func focus(_ on: Bool) async -> Bool {
            if JSON.bool(app.viewOptions, "focus_mode") != on { vc.perform(.focusMode) }
            return await wait(3) { JSON.bool(app.viewOptions, "focus_mode") == on }
        }
        await app.refreshViewOptions()

        if want("focus-switcher") {
            var notes: [String] = []
            let plates0 = app.plateCount
            if app.plateCount < 2 { app.addPlate(); _ = await wait(4) { app.plateCount >= 2 } }
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            _ = await app.run("selection.to_plate", ["plate": 1])
            let moved = await wait(4) { app.objects.first(where: { $0.id == benchy })?.plate == 1 }
            app.deselectAll(); app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 }
            let on = await focus(true)
            canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(900))
            await screen("ip4-switcher")
            // The thumbnails (72 pt) stack from 10 pt inside the safe insets plus ImGui's 8 pt padding, 8 pt apart: the
            // second's centre near (left + 54, top + 134). A tap that misses lands on the hidden plates' empty canvas.
            let ins = canvas.safeAreaInsets
            var hit: CGPoint?
            for dy in stride(from: CGFloat(110), through: CGFloat(170), by: 12) where hit == nil {
                let p = CGPoint(x: ins.left + 54, y: ins.top + dy)
                await touch.tap(at: p)
                if await wait(1.5, { app.currentPlate == 1 }) { hit = p }
            }
            try? await Task.sleep(for: .milliseconds(500))
            await screen("ip4-switcher-tapped")
            // hover over the first thumbnail: a grey frame and "Plate 1 (name)" (hoverAt, as the pointer recognizer sends)
            let hoverRecognizer = canvas.gestureRecognizers?.contains { $0 is UIHoverGestureRecognizer } ?? false
            vp.hoverAt(x: ins.left + 54, y: ins.top + 54); canvas.setNeedsRedraw()
            try? await Task.sleep(for: .milliseconds(600))
            await screen("ip4-switcher-hover")
            vp.hoverAt(x: .nan, y: .nan); canvas.setNeedsRedraw()
            notes.append("Benchy on plate 2 \(moved); focus on \(on); a finger on the second thumbnail at \(hit.map { "(\(Int($0.x)), \(Int($0.y)))" } ?? "none") made plate 2 current \(hit != nil); hover recognizer on the canvas \(hoverRecognizer)")
            _ = await focus(false)
            app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 }
            app.select(object: benchy); app.undo()
            let back = await wait(4) { app.objects.first(where: { $0.id == benchy })?.plate == 0 }
            app.deselectAll()
            if app.plateCount > plates0 { let c = app.plateCount; app.deletePlate(c - 1); _ = await wait(4) { app.plateCount < c } }
            notes.append("undone \(back), plates \(app.plateCount)")
            check("focus-switcher", moved && on && hit != nil && hoverRecognizer && back, notes.joined(separator: "; "))
        }

        if want("realistic-view") {
            // The View menu's Realistic view: Metal's Phong, shadows and SSAO change the objects' shading.
            app.deselectAll()
            canvas.setView("iso"); canvas.zoom(to: "plate")
            let k = MenuAction.showRealistic.viewKey ?? "opengl_realistic_mode"
            if JSON.bool(app.viewOptions, k) { vc.perform(.showRealistic); _ = await wait(3) { !JSON.bool(app.viewOptions, k) } }
            canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(600))
            await screen("ip4-realistic-off"); let off = shot("ip4-realistic-off")
            vc.perform(.showRealistic)
            let on = await wait(3) { JSON.bool(app.viewOptions, k) }
            canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(1200))
            await screen("ip4-realistic-on"); let shown = shot("ip4-realistic-on")
            let d = off.flatMap { a in shown.map { $0.diff(a, tol: 12) } } ?? -1
            vc.perform(.showRealistic); _ = await wait(3) { !JSON.bool(app.viewOptions, k) }
            check("realistic-view", on && d > 2000, "realistic on \(on): \(d) pixels differ from off")
        }
    }
}

extension ScriptedFlow {
    /// FLOW_ONLY=t3 (feature list T3): the View menu's Show all collision volumes, Outline and Wireframe, each through
    /// its menu command (check mark from UICommand validate) and measured on the screenshot, on vs off.
    static let t3Steps = ["t3-collision-volumes", "t3-outline", "t3-wireframe"]

    static func partCT3(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2, let block = app.objects.first?.id else {
            for s in t3Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas
        let area: CGRect = {
            let f = canvas.convert(canvas.bounds, to: vc.view), s = vc.view.bounds.size
            return CGRect(x: f.minX / s.width, y: f.minY / s.height, width: f.width / s.width, height: f.height / s.height)
        }()
        func flag(_ a: MenuAction, _ on: Bool) async -> Bool {
            guard let k = a.viewKey else { return false }
            if JSON.bool(app.viewOptions, k) != on { vc.perform(a) }
            return await wait(3) { JSON.bool(app.viewOptions, k) == on }
        }
        func checked(_ a: MenuAction) -> Bool { let c = a.command(); vc.validate(c); return c.state == .on }
        /// Off then on through the View menu: (changed canvas pixels, on, checked while on); left off.
        func toggle(_ a: MenuAction, _ name: String, tol: Int = 24) async -> (Int, Bool, Bool) {
            _ = await flag(a, false); canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(600))
            await screen("\(name)-off"); let off = shot("\(name)-off")
            vc.perform(a)
            let on = await wait(3) { JSON.bool(app.viewOptions, a.viewKey ?? "") }
            canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(700))
            await screen("\(name)-on"); let shown = shot("\(name)-on")
            let c = checked(a)
            _ = await flag(a, false)
            return (off.flatMap { o in shown.map { $0.diff(o, area, tol: tol) } } ?? -1, on, c)
        }
        await app.refreshViewOptions()

        if want("t3-collision-volumes") {
            // A bed_exclude_volumes square with the block moved into it: the volume's grey prism shows only with the
            // menu item on; the part inside it is red either way (t1-exclusion).
            app.select(object: block); _ = await wait(3) { app.selection == [block] }
            let st = (try? await e.call(Cmd.projectState)) ?? [:]
            let off0 = JSON.doubles(JSON.array(JSON.array(st, "objects")[block], "instances").first, "offset")
            if off0.count == 3 { _ = await app.run("selection.translate", ["delta": [40 - off0[0], 40 - off0[1], 0]]) }
            app.deselectAll()
            _ = await app.run(Cmd.configSet, ["type": "printer", "key": "bed_exclude_volumes", "value": "0x0, 80x0, 80x80, 0x80"])
            canvas.setView("iso"); canvas.zoom(to: "plate")
            let (d, on, c) = await toggle(.showCollisionVolumes, "t3-collision", tol: 8)   // a 38 % grey over the dark bed: subtle
            _ = await app.run(Cmd.presetsDiscard, ["type": "printer"]); await app.refreshPresets()
            app.select(object: block); app.undo(); try? await Task.sleep(for: .milliseconds(400)); app.deselectAll()
            check("t3-collision-volumes", on && c && d > 2000, "View > Show all collision volumes on \(on), checked \(c): \(d) canvas pixels differ (the prism over the block inside it)")
        }

        if want("t3-outline") {
            // The selected object's outline (GLVolume outline pass) with Outline on.
            app.select(object: block); _ = await wait(3) { app.selection == [block] }
            canvas.setView("iso"); canvas.zoom(to: "selection")
            let (d, on, c) = await toggle(.showOutline, "t3-outline")
            app.deselectAll()
            check("t3-outline", on && c && d > 200, "View > Outline on \(on), checked \(c): \(d) canvas pixels differ around the selected block")
        }

        if want("t3-wireframe") {
            app.deselectAll()
            canvas.setView("iso"); canvas.zoom(to: "all")
            let (d, on, c) = await toggle(.showWireframe, "t3-wireframe")
            check("t3-wireframe", on && c && d > 2000, "View > Wireframe on \(on), checked \(c): \(d) canvas pixels differ (the triangle edges)")
        }
    }
}

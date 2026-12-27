import UIKit

/// Round 6 Part C audit, item 6: steps for the items the audit marks built but unchecked. Each goes
/// through what a key press, a menu item or a tap calls (handleCanvasKey, perform, plateIcon, the plate
/// menu, InputRouter.tap), since ⌘ keys and the hardware keyboard can't be pressed in the Simulator.
extension ScriptedFlow {
    static func partCChecks(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        let steps = ["keys-canvas", "keys-arrow-variants", "view-flags", "view-projection", "plate-icons-tap",
                     "plate-menu-items", "plate-move-objects", "select-all-plates", "move-drop", "plate-bed-type"]
        if e.isMock {
            for s in steps { check(s, true, "mock engine: checked on the real core only") }
            return
        }
        var calls: [(command: String, args: [String: Any])] = []
        e.callObserver = { c, a in calls.append((c, a)) }
        defer { e.callObserver = nil }
        func sent(_ c: String) -> [String: Any]? { calls.first { $0.command == c }?.args }
        func menuSent(_ id: String) -> Bool { calls.contains { $0.command == "menu.run" && JSON.string($0.args, "id") == id } }
        func state() async -> [String: Any] { (try? await e.call(Cmd.projectState)) ?? [:] }
        func pos() async -> [Double] { JSON.doubles((try? await e.call("gizmo.info", ["coords": "world"])) ?? [:], "position") }
        func select0() async {
            guard let o = app.objects.first else { return }
            if app.selection != [o.id] { app.select(object: o.id); _ = await wait(3) { app.selection == [o.id] } }
        }
        vc.win.tab = .prepare
        vc.win.gizmo = nil
        guard let o0 = app.objects.first else {
            for s in steps { check(s, false, "no object loaded") }
            return
        }
        await select0()

        if want("keys-canvas") {
            // A (arrange all), Q (orient), V (printable twice), M / R / S (each opens its panel, again closes it).
            calls.removeAll()
            _ = vc.handleCanvasKey(keyCode: .keyboardA, chars: "a", mods: [])
            _ = await wait(4) { sent(Cmd.arrange) != nil }
            _ = await wait(10) { !app.busy }
            await select0()
            _ = vc.handleCanvasKey(keyCode: .keyboardQ, chars: "q", mods: [])
            _ = await wait(4) { sent(Cmd.orient) != nil }
            _ = await wait(10) { !app.busy }
            let arrangeAll = sent(Cmd.arrange).map { $0["plate"] == nil } ?? false
            let orientSent = sent(Cmd.orient) != nil
            await select0()
            let p0 = app.objects.first?.printable ?? true
            _ = vc.handleCanvasKey(keyCode: .keyboardV, chars: "v", mods: [])
            let flipped = await wait(4) { app.objects.first?.printable == !p0 }
            _ = vc.handleCanvasKey(keyCode: .keyboardV, chars: "v", mods: [])
            let restored = await wait(4) { app.objects.first?.printable == p0 }
            var panels: [String] = []
            for (code, ch, name) in [(UIKeyboardHIDUsage.keyboardM, "m", "Move"), (.keyboardR, "r", "Rotate"), (.keyboardS, "s", "Scale")] {
                _ = vc.handleCanvasKey(keyCode: code, chars: ch, mods: [])
                let open = await wait(2) { vc.win.gizmo == name }
                _ = vc.handleCanvasKey(keyCode: code, chars: ch, mods: [])
                let closed = await wait(2) { vc.win.gizmo == nil }
                if open && closed { panels.append(name) }
            }
            check("keys-canvas", arrangeAll && orientSent && flipped && restored && panels.count == 3,
                  "A → arrange {} \(arrangeAll); Q → orient \(orientSent); V off and on again \(flipped && restored); M/R/S opened and closed \(panels)")
        }

        if want("keys-arrow-variants") {
            // ⇧ arrow: 1 mm; ⌘ arrow in the top view: along the camera, flattened on the bed (→ is +X there).
            await select0()
            vc.canvas.setView("top")
            let a0 = await pos()
            _ = vc.handleCanvasKey(keyCode: .keyboardRightArrow, chars: "", mods: .shift)
            var a1 = a0
            for _ in 0..<15 { a1 = await pos(); if a1.count == 3, a0.count == 3, a1 != a0 { break }; try? await Task.sleep(for: .milliseconds(200)) }
            _ = vc.handleCanvasKey(keyCode: .keyboardRightArrow, chars: "", mods: .command)
            var a2 = a1
            for _ in 0..<15 { a2 = await pos(); if a2.count == 3, a1.count == 3, a2 != a1 { break }; try? await Task.sleep(for: .milliseconds(200)) }
            let fine = a1.count == 3 && a0.count == 3 ? a1[0] - a0[0] : 0
            let camX = a2.count == 3 && a1.count == 3 ? a2[0] - a1[0] : 0, camY = a2.count == 3 && a1.count == 3 ? a2[1] - a1[1] : 0
            app.undo(); try? await Task.sleep(for: .milliseconds(400))
            app.undo(); try? await Task.sleep(for: .milliseconds(400))
            vc.canvas.setView("iso")
            check("keys-arrow-variants", abs(fine - 1) < 0.01 && abs(camX - 10) < 0.5 && abs(camY) < 0.5,
                  "⇧→ moved X by \(String(format: "%.2f", fine)) mm; ⌘→ in the top view by (\(String(format: "%.2f", camX)), \(String(format: "%.2f", camY))) mm; both undone")
        }

        if want("view-flags") {
            // The view flags (View menu and the canvas popup): each flips the core's flag and back. A screen of
            // each one on, for the Metal drawing (gridlines, axes, navigator, labels, focus mode).
            await app.refreshViewOptions()
            app.deselectAll()
            vc.canvas.setView("topfront"); vc.canvas.zoom(to: "plate")   // the whole plate, so each flag's drawing shows
            try? await Task.sleep(for: .milliseconds(500))
            var flags: [String] = [], missing: [String] = []
            for (a, shot) in [(MenuAction.showGridlines, "gridlines"), (.showAxes, "axes"), (.show3DNavigator, "navigator"),
                              (.showLabels, "labels"), (.focusMode, "focus")] {
                guard let k = a.viewKey, app.viewOptions[k] != nil else { missing.append(a.viewKey ?? "\(a)"); continue }
                let was = JSON.bool(app.viewOptions, k)
                vc.perform(a)
                let on = await wait(3) { JSON.bool(app.viewOptions, k) != was }
                if on && !was { try? await Task.sleep(for: .milliseconds(500)); await screen("partc-view-\(shot)") }
                vc.perform(a)
                let back = await wait(3) { JSON.bool(app.viewOptions, k) == was }
                if on && was { try? await Task.sleep(for: .milliseconds(500)); await screen("partc-view-\(shot)") }   // shown while back on
                if on && back { flags.append(k) }
            }
            check("view-flags", flags.count + missing.count == 5 && missing.isEmpty,
                  "flipped and back: \(flags); not reported by the core: \(missing)")
        }

        if want("view-projection") {
            // View ▸ Use Perspective / Use Orthogonal (radio) and Auto Perspective (check).
            let persp0 = JSON.bool(app.viewOptions, "use_perspective_camera", true)
            vc.perform(.orthogonal)
            let ortho = await wait(3) { !JSON.bool(app.viewOptions, "use_perspective_camera", true) }
            vc.perform(.perspective)
            let persp = await wait(3) { JSON.bool(app.viewOptions, "use_perspective_camera", false) }
            if !persp0 { vc.perform(.orthogonal) }
            let autoKey = MenuAction.autoPerspective.viewKey
            var autoFlip = false
            if let k = autoKey, app.viewOptions[k] != nil {
                let was = JSON.bool(app.viewOptions, k)
                vc.perform(.autoPerspective)
                autoFlip = await wait(3) { JSON.bool(app.viewOptions, k) != was }
                vc.perform(.autoPerspective)
                _ = await wait(3) { JSON.bool(app.viewOptions, k) == was }
            }
            check("view-projection", ortho && persp, "Orthogonal \(ortho), Perspective \(persp); Auto Perspective \(autoKey == nil ? "has no view flag" : "flipped \(autoFlip)")")
        }

        if want("plate-icons-tap") {
            // The plate icons the core draws, found by pick and tapped through InputRouter (as a finger does):
            // lock (twice), arrange and orient (this plate), settings (the sheet).
            vc.canvas.setView("topfront"); vc.canvas.zoom(to: "plate")
            app.deselectAll()
            try? await Task.sleep(for: .milliseconds(700))
            let vp = vc.canvas.viewport!, b = vc.canvas.bounds
            var icons: [String: CGPoint] = [:]
            for y in stride(from: b.minY + 10, to: b.maxY - 10, by: 5) {
                for x in stride(from: b.minX + 10, to: b.maxX - 10, by: 5) {
                    let pk = vp.pickAt(x: x, y: y)
                    if let i = pk["plate_icon"] as? String, JSON.int(pk, "plate", -1) == app.currentPlate, icons[i] == nil { icons[i] = CGPoint(x: x + 2, y: y + 2) }
                }
            }
            var tapped: [String] = []
            let cur = app.currentPlate
            if let p = icons["lock"] {
                let l0 = app.plates.indices.contains(cur) && app.plates[cur].locked
                vc.canvas.router.tap(at: p, add: false)
                let l1 = await wait(3) { app.plates.indices.contains(cur) && app.plates[cur].locked != l0 }
                vc.canvas.router.tap(at: p, add: false)
                let l2 = await wait(3) { app.plates.indices.contains(cur) && app.plates[cur].locked == l0 }
                if l1 && l2 { tapped.append("lock") }
            }
            for (icon, cmd) in [("arrange", Cmd.arrange), ("orient", Cmd.orient)] {
                guard let p = icons[icon] else { continue }
                calls.removeAll()
                vc.canvas.router.tap(at: p, add: false)
                if await wait(4, { (sent(cmd)?["plate"] as? Int) == cur }) { tapped.append(icon) }
                _ = await wait(10) { !app.busy }
            }
            if let p = icons["settings"] {
                vc.canvas.router.tap(at: p, add: false)
                if await wait(4, { vc.topPresenter.view.accessibilityIdentifier == "plateSettings" }) {
                    tapped.append("settings")
                    vc.topPresenter.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil }
                }
            }
            await screen("partc-plate-icons")
            check("plate-icons-tap", ["lock", "arrange", "orient", "settings"].allSatisfy(tapped.contains),
                  "icons found by pick on plate \(cur + 1): \(icons.keys.sorted()); tapped and acted: \(tapped)")
        }

        if want("plate-menu-items") {
            // The plate menu's own items (menu.run ids, as the canvas long press, chip and plate row send them).
            await select0()
            let plate0 = app.objects.first?.plate ?? 0
            app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }
            vc.actions.plateMenu(plate0, "plate:select_all")
            let selAll = await wait(4) { !app.selection.isEmpty && app.selection == Set(app.objects.filter { $0.plate == plate0 }.map(\.id)) }
            let lock0 = app.plates.indices.contains(plate0) && app.plates[plate0].locked
            vc.actions.plateMenu(plate0, "plate:lock")
            let locked = await wait(3) { app.plates.indices.contains(plate0) && app.plates[plate0].locked != lock0 }
            vc.actions.plateMenu(plate0, "plate:lock")
            _ = await wait(3) { app.plates.indices.contains(plate0) && app.plates[plate0].locked == lock0 }
            // Order By needs two objects on the plate: Add Primitive ▸ Cube from the same menu first. Then
            // Order By Name twice (the second pick reverses the order, as on the desktop): the list order changes.
            let n0 = app.objects.count
            vc.actions.plateMenu(plate0, "add:invalid:Cube")
            let addedCube = await wait(6) { app.objects.count == n0 + 1 }
            let names0 = app.objects.filter { $0.plate == plate0 }.map(\.name)
            let u0 = JSON.string(await state(), "undo_name")
            vc.actions.plateMenu(plate0, "order:name")
            try? await Task.sleep(for: .milliseconds(800))
            let names1 = app.objects.filter { $0.plate == plate0 }.map(\.name)
            let u1 = JSON.string(await state(), "undo_name")
            vc.actions.plateMenu(plate0, "order:name")
            try? await Task.sleep(for: .milliseconds(800))
            let names2 = app.objects.filter { $0.plate == plate0 }.map(\.name)
            let ordered = addedCube && (names1 != names0 || names2 != names1)
            // back to the start: the order steps (those that took a snapshot), then the added cube
            for _ in 0..<4 where app.objects.count > n0 { app.undo(); try? await Task.sleep(for: .milliseconds(400)) }
            vc.actions.plateMenu(plate0, "plate:rename")
            let renameAsked = await wait(3) { (vc.topPresenter as? UIAlertController)?.title == "Edit Plate Name" }
            if renameAsked { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
            check("plate-menu-items", selAll && locked && ordered && renameAsked && app.objects.count == n0,
                  "Select All (this plate) \(selAll); Lock flipped and back \(locked); Add Primitive ▸ Cube \(addedCube); Order By Name \(names0) → \(names1) → \(names2) (undo step \"\(u1)\", was \"\(u0)\"); undone to \(app.objects.count) object(s); Edit Plate Name asked \(renameAsked)")
        }

        if want("plate-move-objects") {
            let plate0 = app.objects.first?.plate ?? 0   // the first object's plate (this block may run alone)
            // Move objects to another plate (the plate chip's Move selection to this plate): selection.to_plate.
            if app.plates.count < 2 { app.addPlate(); _ = await wait(4) { app.plates.count >= 2 } }
            let addedPlate = app.plates.count >= 2
            await select0()
            let target = plate0 == 0 ? 1 : 0
            app.moveSelection(toPlate: target)
            let moved = await wait(5) { app.objects.first?.plate == target }
            if moved { app.undo(); _ = await wait(5) { app.objects.first?.plate == plate0 } }
            check("plate-move-objects", addedPlate && moved, "object 1 moved to plate \(target + 1) \(moved); undone, back on plate \(plate0 + 1) \((app.objects.first?.plate ?? -1) == plate0)")
        }

        if want("select-all-plates") {
            let plate0 = app.objects.first?.plate ?? 0   // the first object's plate (this block may run alone)
            // ⌘⇧A Select All Plates (Edit menu): every object on every plate.
            app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }
            vc.perform(.selectAllPlates)
            let everyObject = await wait(4) { app.selection == Set(app.objects.map(\.id)) }
            app.deselectAll()
            check("select-all-plates", everyObject, "⌘⇧A selected all \(app.objects.count) objects \(everyObject)")
        }
        if let p0 = app.objects.first?.plate, app.plates.count > 1, app.currentPlate != p0 { app.selectPlate(p0); _ = await wait(3) { app.currentPlate == p0 } }

        if want("move-drop") {
            // The Move panel's Drop: a raised object is dropped by any move already (do_move's "Fixes flying
            // instances"), so the object is sunk 2 mm into the bed, and Drop puts it back on it, one undo step.
            await select0()
            vc.win.gizmo = "Move"
            try? await Task.sleep(for: .milliseconds(400))
            let z0 = await pos()
            if z0.count == 3 { app.gizmoInput(field: "position", axis: 2, value: z0[2] - 2, coords: "world", uniform: false) }
            var z1 = z0
            for _ in 0..<15 { z1 = await pos(); if z1.count == 3, z0.count == 3, abs(z0[2] - z1[2] - 2) < 0.01 { break }; try? await Task.sleep(for: .milliseconds(200)) }
            let raised = z1.count == 3 && z0.count == 3 && abs(z0[2] - z1[2] - 2) < 0.01
            let du0 = JSON.string(await state(), "undo_name")
            app.gizmoInput(field: "drop", axis: 0, value: 0, coords: "world", uniform: false)
            var z2 = z1
            for _ in 0..<15 { z2 = await pos(); if z2.count == 3, z0.count == 3, abs(z2[2] - z0[2]) < 0.01 { break }; try? await Task.sleep(for: .milliseconds(200)) }
            let dropped = z2.count == 3 && z0.count == 3 && abs(z2[2] - z0[2]) < 0.01
            let du1 = JSON.string(await state(), "undo_name")
            app.undo(); try? await Task.sleep(for: .milliseconds(400))
            app.undo(); try? await Task.sleep(for: .milliseconds(400))
            vc.win.gizmo = nil
            // The desktop keeps a sinking object (do_move moves only flying ones), so Move Z must take the
            // object 2 mm into the bed, and Drop must bring it back as its own undo step.
            check("move-drop", raised && dropped && du1 != du0,
                  "sunk 2 mm by Move Z \(raised ? "yes" : "no (the core kept it on the bed)"); Drop to Z \(z2.count == 3 ? String(format: "%.2f", z2[2]) : "?") \(dropped), undo step \"\(du1)\"; undone")
        }

        if want("plate-bed-type") {
            // Plate Settings' Bed type: a plate's own type applied and read back, then Same as Global again.
            let pd = await app.run("plate.dialog", ["plate": 0]) ?? [:]
            let values = (pd["bed_values"] as? [NSNumber])?.map(\.intValue) ?? []
            var bedBack = -1
            if values.count > 1 {
                _ = await app.run("plate.dialog_apply", ["plate": 0, "name": JSON.string(pd, "name"), "print_seq": JSON.int(pd, "print_seq"),
                                                         "spiral": JSON.int(pd, "spiral"), "bed": values[1], "first_custom": false, "first": [Int](),
                                                         "other_custom": false, "other": [Any]()])
                bedBack = JSON.int(await app.run("plate.dialog", ["plate": 0]) ?? [:], "bed_index", -1)
                _ = await app.run("plate.dialog_apply", ["plate": 0, "name": JSON.string(pd, "name"), "print_seq": JSON.int(pd, "print_seq"),
                                                         "spiral": JSON.int(pd, "spiral"), "bed": values[0], "first_custom": false, "first": [Int](),
                                                         "other_custom": false, "other": [Any]()])
            }
            let bedReset = JSON.int(await app.run("plate.dialog", ["plate": 0]) ?? [:], "bed_index", -1) == 0
            check("plate-bed-type", values.count > 1 && bedBack == 1 && bedReset,
                  "bed types \((pd["bed_labels"] as? [String]) ?? []); \"\(((pd["bed_labels"] as? [String]) ?? []).dropFirst().first ?? "")\" read back as index \(bedBack); Same as Global again \(bedReset)")
        }
        _ = o0
    }
}

extension ScriptedFlow {
    /// Audit item 2's rest: the canvas toolbar's Section view button and its panel (GLCanvas3D's
    /// _render_canvas_toolbar / _render_section_view_panel), on both engines. The mock keeps the ratio only.
    static func partCSection(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine, cc = vc.canvasController!
        func ratio() async -> Double { JSON.double((try? await e.call(Cmd.sectionState)) ?? [:], "ratio", -1) }
        /// The core's ratio once it reads `v` (the app shows a new value before the core has it), else its last.
        func core(_ v: Double) async -> Double {
            var r = -1.0
            for _ in 0..<15 { r = await ratio(); if r == v { break }; try? await Task.sleep(for: .milliseconds(200)) }
            return r
        }
        vc.win.tab = .prepare
        vc.win.gizmo = nil
        // A sheet an earlier step left up covers the bar: the mock flow's printer picker is the sidebar's
        // SwiftUI sheet, which stays while win.printerSelection is on. Clear it, then dismiss what is left.
        vc.win.printerSelection = false
        for scene in UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }) {
            for w in scene.windows {
                guard let root = w.rootViewController, let shown = root.presentedViewController else { continue }
                log("section-view: dismissing \(type(of: shown)) over \(type(of: root)) (flow window \(w === vc.view.window), key \(w.isKeyWindow))")
                root.dismiss(animated: false)
            }
        }
        _ = await wait(3) { vc.topPresenter === vc }
        log("section-view: top presenter \(type(of: vc.topPresenter)), flow window key \(vc.view.window?.isKeyWindow ?? false)")
        let onBar = await wait(3) { visibleBarItem("canvasSection", title: "Section view", inside: cc.navigationController?.view ?? cc.view) != nil }
        let order = cc.navigationItem.trailingItemGroups.flatMap(\.barButtonItems).map { $0.accessibilityIdentifier ?? "" }
        // The button opens the panel; the slider's value goes to section.set; the cut is drawn.
        cc.toggleSectionPanel()
        let opened = await wait(3) { cc.sectionPanelOpen }
        app.setSectionRatio(0.5)
        let r1 = await core(0.5)
        if !e.isMock { vc.canvas.zoom(to: "all") }
        await screen("partc-section")
        // Set viewing angle keeps the ratio; Reset turns the cut off; the icon's toggle brings back the last ratio.
        app.alignSection()
        try? await Task.sleep(for: .milliseconds(300))
        let r2 = await core(0.5)
        app.setSectionRatio(0)
        let r3 = await core(0)
        app.toggleSection()
        let r4 = await core(0.5)
        app.toggleSection()
        let r5 = await core(0)
        let shown = await wait(3) { app.sectionRatio == 0 }   // the app ends on the core's value
        cc.toggleSectionPanel()
        let closed = await wait(3) { !cc.sectionPanelOpen }
        let ok = onBar && order.first == "canvasSection" && opened && r1 == 0.5 && r2 == 0.5 && r3 == 0 && r4 == 0.5 && r5 == 0 && shown && closed
        check("section-view", ok,
              "button on the bar \(onBar), first of \(order); panel opened \(opened); slider 0.5 → \(r1); viewing angle → \(r2); Reset → \(r3); toggle → \(r4), again → \(r5); closed \(closed)")
    }
}

extension ScriptedFlow {
    /// Screens for the hand check of r6-core's Metal drawing (round6-view-core prepare.json): each view flag
    /// on by itself, an object straddling the plate's edge (outside shading), and View ▸ Current plate. Each
    /// flag must flip and come back; the drawing itself is judged from the screens. Real core only.
    static func partCLook(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock else { check("look-view-flags", true, "mock engine: the core draws these"); check("look-outside", true, "mock engine"); return }
        func pos() async -> [Double] { JSON.doubles((try? await e.call("gizmo.info", ["coords": "world"])) ?? [:], "position") }
        vc.win.tab = .prepare
        vc.win.gizmo = nil
        await app.refreshViewOptions()
        guard let o = app.objects.first else { check("look-view-flags", false, "no object"); check("look-outside", false, "no object"); return }
        app.select(object: o.id); _ = await wait(3) { app.selection == [o.id] }
        vc.canvas.setView("iso"); vc.canvas.zoom(to: "selection")
        try? await Task.sleep(for: .milliseconds(500))
        var flipped: [String] = [], missing: [String] = []
        for (a, shot) in [(MenuAction.showWireframe, "wireframe"), (.showXray, "xray"), (.showOutline, "outline"),
                          (.showOverhang, "overhang"), (.showRealistic, "realistic"), (.showCenterOfMass, "com"),
                          (.showCollisionVolumes, "collision")] {
            guard let k = a.viewKey, app.viewOptions[k] != nil else { missing.append(a.viewKey ?? "\(a)"); continue }
            let was = JSON.bool(app.viewOptions, k)
            if !was { app.setViewOption(k, true) }
            let on = await wait(3) { JSON.bool(app.viewOptions, k) }
            try? await Task.sleep(for: .milliseconds(500))
            await screen("partc-look-\(shot)")
            if !was { app.setViewOption(k, false) }
            let back = await wait(3) { JSON.bool(app.viewOptions, k) == was }
            if on && back { flipped.append(k) }
        }
        check("look-view-flags", missing.isEmpty && flipped.count == 7, "on, shot and back: \(flipped); not reported: \(missing)")

        // Outside shading: the object moved half over the plate's right edge, then undone. View ▸ Current plate after.
        let p0 = await pos()
        let bed = await app.bedShape()
        let size = JSON.doubles(bed, "size"), origin = JSON.doubles(bed, "origin")
        let maxX: Double? = size.count == 2 ? size[0] - (origin.first ?? 0) : nil
        var moved = false
        if p0.count == 3, let maxX {
            app.gizmoInput(field: "position", axis: 0, value: maxX, coords: "world", uniform: false)
            for _ in 0..<15 { if let x = (await pos()).first, abs(x - maxX) < 0.01 { moved = true; break }; try? await Task.sleep(for: .milliseconds(200)) }
            vc.canvas.setView("topfront"); vc.canvas.zoom(to: "plate")
            try? await Task.sleep(for: .milliseconds(600))
            await screen("partc-look-outside")
            app.undo()
            for _ in 0..<15 { if let x = (await pos()).first, abs(x - p0[0]) < 0.01 { break }; try? await Task.sleep(for: .milliseconds(200)) }
        }
        let p1 = await pos()
        app.deselectAll()
        vc.canvas.zoom(to: "plate_view")
        try? await Task.sleep(for: .milliseconds(500))
        await screen("partc-look-plate-view")
        check("look-outside", moved && p1.first.map { abs($0 - p0[0]) < 0.01 } == true, "moved to the plate's right edge x=\(maxX.map { String(format: "%.0f", $0) } ?? "?") \(moved); undone to \(p1.first.map { String(format: "%.1f", $0) } ?? "?") from \(p0.first.map { String(format: "%.1f", $0) } ?? "?")")
    }
}

extension ScriptedFlow {
    /// r6-core's 14:27 package: the panels' coordinate systems, Rotate's relative reset, Cut's flip and warnings.
    static func partCTier4(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        let steps = ["coords-object", "rotate-reset-relative", "cut-flip-warnings"]
        guard !e.isMock else { for s in steps { check(s, true, "mock engine: checked on the real core only") }; return }
        func info(_ c: String?) async -> [String: Any] { await app.gizmoInfo(coords: c) }
        func undoName() async -> String { JSON.string((try? await e.call(Cmd.projectState)) ?? [:], "undo_name") }
        vc.win.tab = .prepare
        guard let o = app.objects.first else { for s in steps { check(s, false, "no object") }; return }
        app.select(object: o.id); _ = await wait(3) { app.selection == [o.id] }

        if want("coords-object") {
            // Move opens in default_coords (World for a whole object); Object ("instance") applies to one object.
            vc.win.gizmo = "Move"
            try? await Task.sleep(for: .milliseconds(500))
            let i0 = await info(nil), i1 = await info("instance"), i2 = await info("local")
            _ = await info("world")
            check("coords-object", JSON.string(i0, "default_coords") == "world" && JSON.string(i1, "coords") == "instance" && JSON.string(i2, "coords") == "world",
                  "default \(JSON.string(i0, "default_coords")); instance → \(JSON.string(i1, "coords")); local on a whole object → \(JSON.string(i2, "coords")) (falls back to World)")
        }

        if want("rotate-reset-relative") {
            // Rotate 30° about Z, then the relative reset puts the opening rotation back as "Reset rotation".
            vc.win.gizmo = "Rotate"
            try? await Task.sleep(for: .milliseconds(500))
            let r0 = JSON.doubles(await info("world"), "absolute_rotation")
            app.gizmoInput(field: "rotation", axis: 2, value: 30, coords: "world", uniform: true)
            var shown = false
            for _ in 0..<15 { if JSON.bool(await info("world"), "show_reset_relative") { shown = true; break }; try? await Task.sleep(for: .milliseconds(200)) }
            app.gizmoInput(field: "reset_relative", axis: 0, value: 0, coords: "world", uniform: true)
            var r1: [Double] = []
            for _ in 0..<15 { r1 = JSON.doubles(await info("world"), "absolute_rotation"); if r1.count == 3, r0.count == 3, zip(r0, r1).allSatisfy({ abs($0 - $1) < 0.01 }) { break }; try? await Task.sleep(for: .milliseconds(200)) }
            let back = r1.count == 3 && r0.count == 3 && zip(r0, r1).allSatisfy { abs($0 - $1) < 0.01 }
            let u1 = await undoName()
            let hidden = !JSON.bool(await info("world"), "show_reset_relative")
            app.undo(); try? await Task.sleep(for: .milliseconds(300)); app.undo(); try? await Task.sleep(for: .milliseconds(300))
            check("rotate-reset-relative", shown && back && u1 == "Reset rotation" && hidden,
                  "after 30° the reset shows \(shown); reset → \(r1.map { String(format: "%.1f", $0) }) from \(r0.map { String(format: "%.1f", $0) }) \(back), undo \"\(u1)\", hidden again \(hidden); undone")
        }

        if want("cut-flip-warnings") {
            // Cut: flip_label, Flip cut plane as one undo step, and the keep warning from cut_info.
            vc.win.gizmo = "Cut"
            try? await Task.sleep(for: .milliseconds(600))
            let c0 = await app.cut("cut_info", ["keep_upper": true, "keep_lower": true])
            _ = await app.cut("cut_set", ["flip": true])
            let uf = await undoName()
            let c1 = await app.cut("cut_info", ["keep_upper": false, "keep_lower": false])
            let warns = c1["warnings"] as? [String] ?? []
            app.undo(); try? await Task.sleep(for: .milliseconds(300))
            vc.win.gizmo = nil
            check("cut-flip-warnings", JSON.string(c0, "flip_label") == "Flip cut plane" && uf == "Flip cut plane" && (c0["warnings"] as? [String])?.isEmpty == true
                  && warns.contains { $0.contains("Select at least one object to keep") },
                  "flip_label \"\(JSON.string(c0, "flip_label"))\", undo \"\(uf)\"; warnings with both kept \(c0["warnings"] as? [String] ?? ["?"]), with neither \(warns)")
        }
    }
}

extension ScriptedFlow {
    /// The items still unchecked after window 5 (FLOW_ONLY=look2): r6-core's 14:27 drawing (plate numbers,
    /// the bed under the current plate only, selection brackets, sinking contours, Move arrows along Object
    /// axes), overhang on Benchy, the Align section run, the section panel's place, the Assembly view. Each
    /// staged state is checked; the drawing is judged from the screens.
    static func partCLook2(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine, cc = vc.canvasController!
        guard !e.isMock, app.objects.count >= 2, let benchy = app.objects.last?.id, let block = app.objects.first?.id else {
            check("look2", e.isMock, e.isMock ? "mock engine: the core draws these" : "fixtures missing"); return
        }
        func pos(_ c: String = "world") async -> [Double] { JSON.doubles((try? await e.call("gizmo.info", ["coords": c])) ?? [:], "position") }
        func undoName() async -> String { JSON.string((try? await e.call(Cmd.projectState)) ?? [:], "undo_name") }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        var notes: [String] = []

        // Two plates, the second made current: the bed model / logo moves under it, numbers on both.
        if app.plates.count < 2 { app.addPlate(); _ = await wait(4) { app.plates.count >= 2 } }
        app.deselectAll()
        vc.canvas.setView("top"); vc.canvas.zoom(to: "plate"); vc.canvas.zoomStep(0.45)
        try? await Task.sleep(for: .milliseconds(600))
        await screen("look2-plates-first")
        app.selectPlate(1); let second = await wait(3) { app.currentPlate == 1 }
        vc.canvas.setView("top"); vc.canvas.zoom(to: "plate"); vc.canvas.zoomStep(0.45)
        try? await Task.sleep(for: .milliseconds(600))
        await screen("look2-plates-second")
        app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 }
        notes.append("plates \(app.plates.count), second current \(second)")

        // Benchy selected with no tool: the corner brackets; then Show overhang on it.
        app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
        vc.canvas.setView("iso"); vc.canvas.zoom(to: "selection")
        try? await Task.sleep(for: .milliseconds(600))
        await screen("look2-brackets")
        app.setViewOption("overhang", true)
        vc.canvas.setView("bottom"); vc.canvas.zoom(to: "selection")   // the overhanging undersides face down
        let over = await wait(3) { JSON.bool(app.viewOptions, "overhang") }
        try? await Task.sleep(for: .milliseconds(500))
        await screen("look2-overhang")
        app.setViewOption("overhang", false); _ = await wait(3) { !JSON.bool(app.viewOptions, "overhang") }
        notes.append("overhang on \(over)")

        // Sunk 2 mm with the Move panel, tool closed: the white sinking contour at the bed.
        vc.win.gizmo = "Move"; try? await Task.sleep(for: .milliseconds(400))
        let z0 = await pos()
        if z0.count == 3 { app.gizmoInput(field: "position", axis: 2, value: z0[2] - 2, coords: "world", uniform: false) }
        var sunk = false
        for _ in 0..<15 { if let z = (await pos()).last, z0.count == 3, abs(z0[2] - 2 - z) < 0.01 { sunk = true; break }; try? await Task.sleep(for: .milliseconds(200)) }
        vc.win.gizmo = nil
        app.deselectAll()   // no brackets over the contour
        vc.canvas.setView("iso"); vc.canvas.zoom(to: "all")
        try? await Task.sleep(for: .milliseconds(600))
        await screen("look2-sinking")
        app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
        app.undo(); try? await Task.sleep(for: .milliseconds(400))
        notes.append("sunk \(sunk)")

        // Turned 45° about Z, Move in Object coordinates: the arrows along the object's own axes.
        vc.win.gizmo = "Rotate"; try? await Task.sleep(for: .milliseconds(400))
        app.gizmoInput(field: "rotation", axis: 2, value: 45, coords: "world", uniform: true)
        try? await Task.sleep(for: .milliseconds(500))
        vc.win.gizmo = "Move"; try? await Task.sleep(for: .milliseconds(500))
        let objCoords = JSON.string((try? await e.call("gizmo.info", ["coords": "instance"])) ?? [:], "coords")
        vc.canvas.setView("top"); vc.canvas.zoom(to: "selection")
        try? await Task.sleep(for: .milliseconds(600))
        await screen("look2-move-object-axes")
        _ = try? await e.call("gizmo.info", ["coords": "world"])
        vc.win.gizmo = nil
        app.undo(); try? await Task.sleep(for: .milliseconds(400))
        notes.append("Move coords \(objCoords)")

        // Both objects in the Move panel: the Align section, then Align left (X min) as one undo step.
        vc.perform(.selectAll); _ = await wait(3) { app.selection == Set([benchy, block]) }
        vc.win.gizmo = "Move"
        vc.canvas.setView("iso"); vc.canvas.zoom(to: "all")
        try? await Task.sleep(for: .milliseconds(800))
        await screen("look2-align")
        app.act("align.run", ["type": 6, "parent": false])
        try? await Task.sleep(for: .milliseconds(600))
        let ua = await undoName()
        var minXs: [Double] = []
        for id in [benchy, block] {
            app.select(object: id); _ = await wait(3) { app.selection == [id] }
            let p = await pos(); let s = JSON.doubles((try? await e.call("gizmo.info", ["coords": "world"])) ?? [:], "size")
            if p.count == 3, s.count == 3 { minXs.append(p[0] - s[0] / 2) }
        }
        vc.win.gizmo = nil
        if !ua.isEmpty { app.undo(); try? await Task.sleep(for: .milliseconds(400)) }
        let aligned = minXs.count == 2 && abs(minXs[0] - minXs[1]) < 0.6
        notes.append("align undo \"\(ua)\", left edges \(minXs.map { String(format: "%.1f", $0) }) \(aligned)")

        // The section panel under the bar.
        cc.toggleSectionPanel()
        let opened = await wait(3) { cc.sectionPanelOpen }
        try? await Task.sleep(for: .milliseconds(500))
        await screen("look2-section-panel")
        cc.toggleSectionPanel(); _ = await wait(3) { !cc.sectionPanelOpen }
        notes.append("section panel \(opened)")

        // The Assembly view: its panels at the display scale and the Return button.
        app.deselectAll()
        let entered = cc.tapTool("assembly_view") ? await wait(5) { app.assembleView } : false
        try? await Task.sleep(for: .milliseconds(900))
        await screen("look2-assembly")
        if entered { _ = cc.tapTool("assembly_view"); _ = await wait(5) { !app.assembleView } }
        notes.append("assembly \(entered)")

        check("look2", second && over && sunk && objCoords == "instance" && aligned && opened && entered, notes.joined(separator: "; "))
    }
}

extension ScriptedFlow {
    /// r6-core's 19:08 package (FLOW_ONLY=look3): the safe insets (Return below the toolbar and taken by a
    /// touch, the navigator above the plate bar), overhang seen from below, and a validation error as a notice.
    static func partCLook3(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine, cc = vc.canvasController!, vp = vc.canvas.viewport!
        guard !e.isMock, app.objects.count >= 2, let benchy = app.objects.last?.id else {
            check("look3", e.isMock, e.isMock ? "mock engine" : "fixtures missing"); return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        var notes: [String] = []

        // The navigator in its corner above the plate bar.
        app.deselectAll()
        vc.canvas.setView("iso"); vc.canvas.zoom(to: "plate")
        try? await Task.sleep(for: .milliseconds(600))
        await screen("look3-navigator")

        // The Assembly view: Return inside the top inset, found by the core's touch path and pressed.
        let entered = cc.tapTool("assembly_view") ? await wait(5) { app.assembleView } : false
        try? await Task.sleep(for: .milliseconds(800))
        await screen("look3-assembly")
        let top = vc.canvas.safeAreaInsets.top
        // The button itself (assemble.state's return_rect): its window takes touches on its margin too, which press nothing.
        var hit: CGPoint?
        for _ in 0..<15 {
            let st = await app.run("assemble.state") ?? [:], r = JSON.dict(st, "return_rect")
            if !r.isEmpty { hit = CGPoint(x: JSON.double(r, "x") + JSON.double(r, "w") / 2, y: JSON.double(r, "y") + JSON.double(r, "h") / 2) }
            if JSON.string(st, "return_rect_source") == "drawn" { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        if let h = hit, h.y <= top || !vp.navigatorTouchAt(x: h.x, y: h.y, action: 0) { hit = nil }
        // As the router's tap does (touch-down then touch-up at once), then, if that didn't take, with a
        // drawn frame between them (an ImGui button registers its click across frames).
        if let h = hit { _ = vp.navigatorTouchAt(x: h.x, y: h.y, action: 2); vc.canvas.setNeedsRedraw(); app.refreshAssemble() }
        var returned = await wait(2) { !app.assembleView }
        var framed = false
        if !returned, let h = hit {
            _ = vp.navigatorTouchAt(x: h.x, y: h.y, action: 0); vc.canvas.setNeedsRedraw()
            try? await Task.sleep(for: .milliseconds(200))
            _ = vp.navigatorTouchAt(x: h.x, y: h.y, action: 2); vc.canvas.setNeedsRedraw()
            try? await Task.sleep(for: .milliseconds(200)); app.refreshAssemble()
            returned = await wait(3) { !app.assembleView }; framed = returned
        }
        notes.append("Return needed a frame between down and up: \(framed)")
        if !returned, app.assembleView { _ = cc.tapTool("assembly_view"); _ = await wait(4) { !app.assembleView } }
        notes.append("assembly \(entered); Return at \(hit.map { "(\(Int($0.x)), \(Int($0.y)))" } ?? "none") below the bar's \(Int(top)) pt; left by it \(returned)")

        // Show overhang from below: the bed is see-through, the undersides tinted.
        app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
        app.setViewOption("overhang", true)
        vc.canvas.setView("bottom"); vc.canvas.zoom(to: "selection")
        try? await Task.sleep(for: .milliseconds(700))
        await screen("look3-overhang-below")
        app.setViewOption("overhang", false); _ = await wait(3) { !JSON.bool(app.viewOptions, "overhang") }
        app.deselectAll()

        // By-object printing with the two objects arranged close: the validate error shows as a notice.
        let pd = await app.run("plate.dialog", ["plate": 0]) ?? [:]
        let labels = pd["print_seq_labels"] as? [String] ?? []
        let byObject = labels.firstIndex { $0.lowercased().contains("object") }
        var shown = false
        if let byObject {
            func apply(_ seq: Int) async {
                _ = await app.run("plate.dialog_apply", ["plate": 0, "name": JSON.string(pd, "name"), "print_seq": seq,
                                                          "spiral": JSON.int(pd, "spiral"), "bed": JSON.int(pd, "bed"), "first_custom": false,
                                                          "first": [Int](), "other_custom": false, "other": [Any]()])
            }
            await apply(byObject)
            _ = await app.run(Cmd.projectState)
            shown = await wait(5) { !app.validationError.isEmpty }
            vc.canvas.setView("top"); vc.canvas.zoom(to: "plate")
            try? await Task.sleep(for: .milliseconds(700))
            await screen("look3-validation")
            await apply(JSON.int(pd, "print_seq"))
            _ = await app.run(Cmd.projectState)
        }
        let cleared = await wait(5) { app.validationError.isEmpty }
        notes.append("by object \(byObject.map { labels[$0] } ?? "no label in \(labels)"): error \"\(app.validationError.isEmpty && shown ? "shown, then cleared" : app.validationError)\" shown \(shown), cleared \(cleared)")

        check("look3", entered && hit != nil && returned && shown && cleared, notes.joined(separator: "; "))
    }
}

extension ScriptedFlow {
    /// FLOW_ONLY=return (IP.1): the Assembly view's Return through the app's own tap path (InputRouter.tap), at
    /// the centre of `return_rect` from `assemble.state` (r6-core's 2026-11-23 package). When the view stays,
    /// `return_diag` says why: a miss (inside 0), not taken, never fired (presses 0) or frames stopped.
    static func partCReturn(_ vc: MainViewController) async {
        let app = vc.app, cc = vc.canvasController!
        guard !app.engine.isMock else { check("return", true, "mock engine"); return }
        vc.win.tab = .prepare; vc.win.gizmo = nil; app.deselectAll()
        let entered = cc.tapTool("assembly_view") ? await wait(5) { app.assembleView } : false
        // The rect is "predicted" until a frame has drawn the button, then "drawn" (within 1 point).
        var st: [String: Any] = [:]
        for _ in 0..<15 {
            st = await app.run("assemble.state") ?? [:]
            if JSON.string(st, "return_rect_source") == "drawn" { break }
            try? await Task.sleep(for: .milliseconds(200))
        }
        let r = JSON.dict(st, "return_rect")
        let c: CGPoint? = r.isEmpty ? nil : CGPoint(x: JSON.double(r, "x") + JSON.double(r, "w") / 2,
                                                    y: JSON.double(r, "y") + JSON.double(r, "h") / 2)
        if let c { vc.canvas.router.tap(at: c, add: false) }
        let left0 = await wait(4) { !app.assembleView }
        let d = JSON.dict(await app.run("assemble.state") ?? [:], "return_diag")
        let diag = ["touches", "inside", "taken", "presses", "exits"].map { "\($0) \(JSON.int(d, $0))" }.joined(separator: ", ")
        if !left0, app.assembleView { _ = cc.tapTool("assembly_view"); _ = await wait(4) { !app.assembleView } }
        check("return", entered && c != nil && left0,
              "entered \(entered); return_rect \(Int(JSON.double(r, "w")))×\(Int(JSON.double(r, "h"))) pt (\(JSON.string(st, "return_rect_source"))), "
              + "tapped its centre \(c.map { "(\(Int($0.x)), \(Int($0.y)))" } ?? "none") under a \(Int(vc.canvas.safeAreaInsets.top)) pt top inset; "
              + "left the Assembly view \(left0); diag \(diag)")
    }
}

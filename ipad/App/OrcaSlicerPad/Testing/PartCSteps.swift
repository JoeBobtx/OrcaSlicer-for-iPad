import UIKit

/// Round 6 Part C (the 3D view): each control through the path a user takes (the menu action, the
/// canvas key handler, a canvas tap through InputRouter, the plate icon's action).
extension ScriptedFlow {
    static func partCSteps(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        if e.isMock {
            for s in ["view-toggles", "lay-on-face", "plate-settings", "cut", "duplicate-plate", "assembly-view", "move-align", "keys-instances", "keys-rotate", "keys-held-arrow", "keys-filament", "keys-reload", "double-tap-panel", "canvas-fit", "plate-other-layers"] { check(s, true, "mock engine: checked on the real core only") }
            return
        }
        vc.win.tab = .prepare
        func state() async -> [String: Any] { (try? await e.call(Cmd.projectState)) ?? [:] }

        if want("view-toggles") {
            // View toggles (View menu, canvas popup): the action flips the core's flag; a flag the core
            // doesn't report (collision volumes until it does) stays disabled.
            await app.refreshViewOptions()
            let before = JSON.bool(app.viewOptions, "overhang")
            let enabled = vc.isEnabled(.showOverhang)
            vc.perform(.showOverhang)
            let flipped = await wait(3) { JSON.bool(app.viewOptions, "overhang") != before }
            vc.perform(.showOverhang)
            let back = await wait(3) { JSON.bool(app.viewOptions, "overhang") == before }
            let collisionRule = app.viewOptions["collision_volumes"] != nil || !vc.isEnabled(.showCollisionVolumes)
            check("view-toggles", enabled && flipped && back && collisionRule,
                  "Show Overhang enabled \(enabled), flipped \(flipped) and back \(back); collision volumes \(app.viewOptions["collision_volumes"] == nil ? "disabled (not reported by the core yet)" : "reported")")
        }

        if want("lay-on-face") {
            // Lay on Face: F with one object selected opens it; a tap on a face the core picks lays it down.
            if !app.objects.isEmpty {
                app.select(object: 0)
                _ = await wait(3) { app.selection == [0] }
                vc.canvas.setView("iso"); vc.canvas.zoom(to: "selection")
                _ = vc.handleCanvasKey(keyCode: .keyboardF, chars: "f", mods: [])
                let opened = await wait(3) { vc.win.gizmo == "Lay on face" }
                try? await Task.sleep(for: .milliseconds(800))
                let vp = vc.canvas.viewport!, b = vc.canvas.bounds
                var spot: CGPoint?
                scan: for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 8) {
                    for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 8) where vp.pickAt(x: x, y: y)["flatten"] is [String: Any] {
                        spot = CGPoint(x: x, y: y); break scan
                    }
                }
                if let spot { vc.canvas.router.tap(at: spot, add: false) }
                var laid = false
                for _ in 0..<20 {
                    if JSON.string(await state(), "undo_name").contains("Place on Face") { laid = true; break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                vc.win.gizmo = nil
                if laid { app.undo(); try? await Task.sleep(for: .milliseconds(400)) }
                check("lay-on-face", opened && spot != nil && laid,
                      "F opened Lay on face \(opened); a face at \(spot.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none found"); laid on it (undo step) \(laid)")
            }
        }

        if want("plate-settings") {
            // Plate Settings: the plate's settings icon opens the dialog; By Object is applied and read back.
            vc.plateIcon("settings", plate: 0)
            let sheet = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "plateSettings" }
            if sheet { vc.topPresenter.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
            let d0 = await app.run("plate.dialog", ["plate": 0]) ?? [:]
            _ = await app.run("plate.dialog_apply", ["plate": 0, "name": JSON.string(d0, "name"), "print_seq": 2, "spiral": JSON.int(d0, "spiral"),
                                                     "bed": 0, "first_custom": false, "first": [Int](), "other_custom": false, "other": [Any]()])
            let seq = JSON.int(await app.run("plate.dialog", ["plate": 0]) ?? [:], "print_seq", -1)
            _ = await app.run("plate.dialog_apply", ["plate": 0, "name": JSON.string(d0, "name"), "print_seq": JSON.int(d0, "print_seq"),
                                                     "spiral": JSON.int(d0, "spiral"), "bed": 0, "first_custom": false, "first": [Int](),
                                                     "other_custom": false, "other": [Any]()])
            check("plate-settings", sheet && seq == 2, "the settings icon's action opened Plate Settings \(sheet); By Object applied and read back (print_seq \(seq))")
        }

        if want("cut") {
            // Cut: C opens the panel for the selected object. Connectors: in connector editing a tap on the
            // section (top view, through InputRouter) adds one, and Cancel removes it. Then the plane at half
            // height and Perform cut give two objects in one undo step, "Cut by Plane".
            if !app.objects.isEmpty {
                let before = app.objects.count
                app.select(object: 0)
                _ = await wait(3) { app.selection == [0] }
                vc.canvas.setView("iso"); vc.canvas.zoom(to: "selection")
                // The toolbar's Cut button (enabled with a selection) opens it; C closes it and opens it again.
                var toolbar = false
                for _ in 0..<15 {
                    if vc.canvasController.tapTool("cut") { toolbar = true; break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                let byToolbar = await wait(3) { vc.win.gizmo == "Cut" }
                _ = vc.handleCanvasKey(keyCode: .keyboardC, chars: "c", mods: [])
                let closedByKey = await wait(3) { vc.win.gizmo == nil }
                _ = vc.handleCanvasKey(keyCode: .keyboardC, chars: "c", mods: [])
                let opened = await wait(3) { vc.win.gizmo == "Cut" } && toolbar && byToolbar && closedByKey
                var info: [String: Any] = [:]
                for _ in 0..<15 {
                    info = await app.cut("cut_info")
                    if JSON.bool(info, "valid") { break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                let mid = (JSON.double(info, "min_z") + JSON.double(info, "max_z")) / 2
                info = await app.cut("cut_set", ["z": mid])
                let zSet = abs(JSON.double(info, "z") - mid) < 0.01
                try? await Task.sleep(for: .milliseconds(500))
                await screen("partc-cut")
                _ = await app.cut("cut_connectors_edit", ["edit": true])
                let editing = app.cutEditing
                vc.canvas.setView("top"); vc.canvas.zoom(to: "selection")
                try? await Task.sleep(for: .milliseconds(800))
                // Object points 40 pt apart (the core's pick); a tap adds a connector only where the cut section
                // lies under it (a low part of the object has none), so tap them in turn until one is added.
                let vp = vc.canvas.viewport!, b = vc.canvas.bounds
                let centreKind = JSON.string(vp.pickAt(x: b.midX, y: b.midY), "kind")
                var points: [CGPoint] = []
                for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 40) {
                    for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 40) where JSON.string(vp.pickAt(x: x, y: y), "kind") == "object" {
                        points.append(CGPoint(x: x, y: y))
                    }
                }
                let sample = stride(from: 0, to: points.count, by: max(1, points.count / 20)).map { points[$0] }   // spread over the footprint
                var spot: CGPoint?
                var added = 0, taps = 0
                tapping: for p in sample {
                    vc.canvas.router.tap(at: p, add: false)
                    taps += 1
                    for _ in 0..<4 {
                        try? await Task.sleep(for: .milliseconds(150))
                        added = JSON.int(await app.cut("cut_info"), "connectors")
                        if added > 0 { spot = p; break tapping }
                    }
                }
                await screen("partc-cut-connectors")
                info = await app.cut("cut_connectors_edit", ["edit": false, "cancel": true])
                let cancelled = !app.cutEditing && JSON.int(info, "connectors") == 0
                vc.canvas.setView("iso")
                let r = await app.cut("cut_perform", ["keep_upper": true, "keep_lower": true, "place_upper": true, "place_lower": false,
                                                      "flip_upper": false, "flip_lower": false, "keep_as_parts": false])
                if r["objects"] != nil { vc.win.gizmo = nil }
                let cutCount = app.objects.count
                let step = JSON.string(await state(), "undo_name")
                if step.contains("Cut") { app.undo(); _ = await wait(3) { app.objects.count == before } }
                check("cut", opened && zSet && editing && added == 1 && cancelled && cutCount == before + 1 && step.contains("Cut by Plane"),
                      "the toolbar button opened Cut and C closed and reopened it \(opened); plane at \(String(format: "%.2f", mid)) mm \(zSet); connector editing \(editing), canvas centre over \(centreKind.isEmpty ? "nothing" : centreKind), "
                      + "\(taps) tap(s) over \(points.count) object points; \(spot.map { "the one at \(Int($0.x)),\(Int($0.y))" } ?? "none") added \(added), Cancel removed it \(cancelled); "
                      + "Perform cut: \(before) → \(cutCount) objects, undo step \"\(step)\"; undone \(app.objects.count == before)")
            }
        }

        if want("duplicate-plate") {
            // Edit ▸ Duplicate Current Plate (enabled below plates_max): one more plate; then it is deleted.
            // The duplicate becomes the current plate (as on the desktop): the plate that was current is made
            // current again, so the later steps slice and preview the same plate as before.
            let plates0 = app.plateCount, current0 = app.currentPlate
            let dupEnabled = vc.isEnabled(.duplicatePlate)
            vc.perform(.duplicatePlate)
            let duplicated = await wait(6) { app.plateCount == plates0 + 1 }
            if duplicated { app.deletePlate(plates0); _ = await wait(6) { app.plateCount == plates0 } }
            if app.currentPlate != current0 { app.selectPlate(current0); _ = await wait(4) { app.currentPlate == current0 } }
            check("duplicate-plate", dupEnabled && duplicated && app.plateCount == plates0 && app.currentPlate == current0,
                  "enabled \(dupEnabled) (plates_max \(app.platesMax == 0 ? "not reported" : "\(app.platesMax)")); plates \(plates0) → \(duplicated ? plates0 + 1 : plates0), "
                  + "deleted again \(app.plateCount == plates0); plate \(current0 + 1) current again \(app.currentPlate == current0)")
        }

        vc.win.processObjectsMode = true   // D55: the object list shows under Objects only
        await screen("partc-plate-rows")   // the object list's plate rows (Plate 1, Plate 2, Outside)

        if want("move-align") {
            // The Move panel's align section (align.state / align.run, what its buttons send): with one object
            // the reference is the plate; Align left moves it to the plate's left edge, one undo step.
            if !app.objects.isEmpty {
                app.select(object: 0)
                _ = await wait(3) { app.selection == [0] }
                vc.win.gizmo = "Move"
                try? await Task.sleep(for: .milliseconds(500))
                let st = (try? await e.call("align.state", ["parent": true])) ?? [:]
                let modes = st["modes"] as? [String] ?? []
                let leftOK = JSON.bool(JSON.dict(JSON.dict(st, "buttons"), "6"), "enabled")
                let undo0 = JSON.string(await state(), "undo_name")
                _ = await app.run("align.run", ["type": 6, "parent": true])
                let undo1 = JSON.string(await state(), "undo_name")
                let aligned = undo1 != undo0 && !undo1.isEmpty
                await screen("partc-move-align")
                if aligned { app.undo(); try? await Task.sleep(for: .milliseconds(400)) }
                vc.win.gizmo = nil
                check("move-align", !modes.isEmpty && leftOK && aligned,
                      "reference modes \(modes); Align left enabled \(leftOK); undo step \"\(undo1)\" (was \"\(undo0)\"), undone")
            }
        }

        if want("assembly-view") {
            // Assembly View: assemble.available (upstream's has_assemble_view: a loaded instance has its assemble
            // transformation, or an object has two model parts) enables the toolbar button, which turns the view on
            // and off (assemble.set {view}). The step adds a second part first, as a multipart object is the usual case.
            if let o = app.objects.first {
                let v0 = o.parts.count
                app.addPart(obj: o.id, type: "part", shape: "Cube")
                let added = await wait(6) { (app.objects.first?.parts.count ?? 0) == v0 + 1 }
                let available = await wait(4) { app.canAssemble }
                var tapped = false
                for _ in 0..<15 {
                    if vc.canvasController.tapTool("assembly_view") { tapped = true; break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                let on = await wait(4) { app.assembleView }
                if on { try? await Task.sleep(for: .milliseconds(600)); await screen("partc-assembly") }
                _ = vc.canvasController.tapTool("assembly_view")
                let off = await wait(4) { !app.assembleView }
                if added { app.undo(); _ = await wait(6) { (app.objects.first?.parts.count ?? 0) == v0 } }
                check("assembly-view", added && available && tapped && on && off,
                      "available with two parts \(available); the button turned it on \(on) and off \(off); part undone \((app.objects.first?.parts.count ?? 0) == v0)")
            }
        }

        if want("keys-instances", "keys-rotate", "keys-held-arrow", "keys-filament", "keys-reload") {
            // Audit item 4, the keys, through the canvas key handler (what a key press calls).
            if let o0 = app.objects.first {
                app.select(object: o0.id)
                _ = await wait(3) { app.selection == [o0.id] }
                func pos() async -> [Double] { JSON.doubles((try? await e.call("gizmo.info", ["coords": "world"])) ?? [:], "position") }
                func undoName() async -> String { JSON.string(await state(), "undo_name") }

                // + / − (Shortcuts.cpp AddInstance / RemoveInstance)
                let i0 = app.objects.first?.instances ?? 1
                _ = vc.handleCanvasKey(keyCode: .keyboardEqualSign, chars: "+", mods: .shift)
                let added = await wait(4) { (app.objects.first?.instances ?? 0) == i0 + 1 }
                _ = vc.handleCanvasKey(keyCode: .keyboardHyphen, chars: "-", mods: [])
                let removed = await wait(4) { (app.objects.first?.instances ?? 0) == i0 }
                check("keys-instances", added && removed, "+ made \(i0 + 1) instances \(added); − back to \(i0) \(removed)")
                if app.selection != [o0.id] { app.select(object: o0.id); _ = await wait(3) { app.selection == [o0.id] } }

                // Page Up (RotateSelectionLeft): 45° about Z, one undo step
                let u0 = await undoName()
                _ = vc.handleCanvasKey(keyCode: .keyboardPageUp, chars: "", mods: [])
                var u1 = u0
                for _ in 0..<15 { u1 = await undoName(); if u1 != u0 { break }; try? await Task.sleep(for: .milliseconds(200)) }
                let rotated = u1 != u0 && u1.lowercased().contains("rotate")
                if rotated { app.undo(); try? await Task.sleep(for: .milliseconds(400)) }
                check("keys-rotate", rotated, "Page Up undo step \"\(u1)\" (was \"\(u0)\"), undone")

                // A held → arrow: the first press and three repeats move 40 mm; with the core's snapshot:false
                // one undo returns it (GLCanvas3D::finish_selection_edit), else each repeat is its own step.
                let p0 = await pos()
                _ = vc.handleCanvasKey(keyCode: .keyboardRightArrow, chars: "", mods: [])
                for _ in 0..<3 {
                    try? await Task.sleep(for: .milliseconds(120))
                    _ = vc.handleCanvasKey(keyCode: .keyboardRightArrow, chars: "", mods: [], repeating: true)
                }
                var p1 = p0
                for _ in 0..<15 { p1 = await pos(); if p1.count == 3, p0.count == 3, abs(p1[0] - p0[0] - 40) < 0.01 { break }; try? await Task.sleep(for: .milliseconds(200)) }
                let moved = p1.count == 3 && p0.count == 3 ? p1[0] - p0[0] : 0
                app.undo()
                try? await Task.sleep(for: .milliseconds(500))
                var p2 = await pos(), undos = 1
                while p2.count == 3, p0.count == 3, abs(p2[0] - p0[0]) > 0.01, undos < 4 {
                    app.undo(); undos += 1
                    try? await Task.sleep(for: .milliseconds(400)); p2 = await pos()
                }
                check("keys-held-arrow", abs(moved - 40) < 0.01,
                      "held → moved X by \(String(format: "%.1f", moved)) mm (4 × 10); back after \(undos) undo\(undos == 1 ? "" : "s") \(undos == 1 ? "(one step, as the desktop)" : "(core without snapshot:false)")")

                // 1, then the 500 ms timer: filament 1 for the selection (on_char, m_timer_set_color)
                let fu0 = await undoName()
                _ = vc.handleCanvasKey(keyCode: .keyboard1, chars: "1", mods: [])
                try? await Task.sleep(for: .milliseconds(300))
                let early = await undoName() != fu0   // nothing yet: the timer waits for a second digit
                var fu1 = fu0
                for _ in 0..<15 { fu1 = await undoName(); if fu1 != fu0 { break }; try? await Task.sleep(for: .milliseconds(200)) }
                let set1 = fu1 != fu0
                if set1 { app.undo(); try? await Task.sleep(for: .milliseconds(400)) }
                // a digit past the filament count does nothing (set_extruder_for_selected_items' guard)
                let count = max(app.filaments.count, 1)
                let fu2 = await undoName()
                if count < 9 { _ = vc.handleCanvasKey(keyCode: .keyboard9, chars: "9", mods: []) }
                try? await Task.sleep(for: .milliseconds(600))
                let fu3 = await undoName()
                let ignored = count >= 9 || fu3 == fu2
                check("keys-filament", !early && set1 && ignored,
                      "1 waited for a second digit \(!early), then set filament 1 (\"\(fu1)\") \(set1), undone; 9 with \(count) filament\(count == 1 ? "" : "s") ignored \(ignored)")

                // ⌘⇧R (ReloadFromDisk): only when the context menu offers Reload; it runs the menu's reload.
                func offered(_ items: [[String: Any]]) -> Bool {
                    items.contains { (JSON.string($0, "id") == "reload" && JSON.bool($0, "enabled", true)) || offered(JSON.array($0, "children")) }
                }
                let offer = offered(await app.menuItems())
                let t0 = app.toasts.count
                let ru0 = await undoName()
                vc.reloadFromDiskKey()
                var asked = false   // a model whose file is gone: the app asks for it; Cancel here
                let ran = await wait(6) {
                    #if DEBUG
                    if let press = ReloadFilePicker.pressForTest { press(false); asked = true }
                    #endif
                    return asked || app.toasts.count > t0 || app.toasts.contains { $0.text.contains("eload") }
                }
                // the reloaded mesh is the file's, not the flow's edited one: undo it, so later steps slice the same model
                var ru1 = ru0
                for _ in 0..<10 { ru1 = await undoName(); if ru1 != ru0 { break }; try? await Task.sleep(for: .milliseconds(200)) }
                if ru1.contains("Reload") { app.undo(); try? await Task.sleep(for: .milliseconds(500)) }
                check("keys-reload", offer ? ran : !ran,
                      "Reload offered by the menu \(offer); ⌘⇧R \(asked ? "asked for the missing file" : ran ? "ran it: \"\(app.toasts.last?.text ?? "")\"" : "did nothing")")
            }
        }

        if want("double-tap-panel") {
            // Audit item 5. Double tap (GLCanvas3D LeftDClick): on an object the Process panel turns to Objects,
            // on the background to Global (EVT_GLCANVAS_SWITCH_TO_OBJECT / _TO_GLOBAL).
            if let o0 = app.objects.first {
                app.select(object: o0.id)
                _ = await wait(3) { app.selection == [o0.id] }
                vc.win.gizmo = nil
                vc.canvas.setView("iso"); vc.canvas.zoom(to: "selection")
                try? await Task.sleep(for: .milliseconds(600))
                let vp = vc.canvas.viewport!, b = vc.canvas.bounds
                var onObj: CGPoint?, onBg: CGPoint?
                scan: for y in stride(from: b.minY + 40, to: b.maxY - 40, by: 12) {
                    for x in stride(from: b.minX + 40, to: b.maxX - 40, by: 12) {
                        let pick = vp.pickAt(x: x, y: y), k = JSON.string(pick, "kind")
                        if onObj == nil, k == "object" { onObj = CGPoint(x: x, y: y) }
                        if onBg == nil, k != "object", k != "gizmo", pick["plate_icon"] == nil { onBg = CGPoint(x: x, y: y) }
                        if onObj != nil && onBg != nil { break scan }
                    }
                }
                vc.win.processObjectsMode = false
                if let p = onObj { vc.canvas.router.doubleTap(at: p) }
                let toObjects = await wait(2) { vc.win.processObjectsMode }
                if toObjects { try? await Task.sleep(for: .milliseconds(400)); await screen("partc-double-tap") }
                if let p = onBg { vc.canvas.router.doubleTap(at: p) }
                let toGlobal = await wait(2) { !vc.win.processObjectsMode }
                check("double-tap-panel", onObj != nil && onBg != nil && toObjects && toGlobal,
                      "double tap on the object: Objects \(toObjects); on the background: Global \(toGlobal)")
            }
        }

        if want("canvas-fit") {
            // The canvas popup's Zoom button shows the Fit button beside the popup; Fit frames the selection.
            await app.refreshViewOptions()
            let zoomWas = JSON.bool(app.viewOptions, "show_canvas_zoom_button")
            if !zoomWas { vc.perform(.showZoomButton) }
            let shown = await wait(4) {
                vc.canvasController.navigationItem.trailingItemGroups.flatMap(\.barButtonItems).contains { $0.accessibilityIdentifier == "canvasFit" }
            }
            vc.fitCamera()
            try? await Task.sleep(for: .milliseconds(500))
            if shown { await screen("partc-canvas-fit") }
            if !zoomWas { vc.perform(.showZoomButton) }
            let gone = await wait(4) {
                !vc.canvasController.navigationItem.trailingItemGroups.flatMap(\.barButtonItems).contains { $0.accessibilityIdentifier == "canvasFit" }
            }
            let hidden = zoomWas || gone
            check("canvas-fit", shown && hidden, "Zoom button on: Fit shown \(shown); off again: hidden \(hidden)")
        }

        if want("plate-other-layers") {
            // Plate Settings' other-layer filament sequence: two ranges applied (the editor's OK sends these),
            // read back sorted, and the sheet opens on Customize with both rows; then Auto again.
            let pd = await app.run("plate.dialog", ["plate": 0]) ?? [:]
            let nf = max(1, (pd["colors"] as? [String])?.count ?? 1)
            let order = Array((1...nf).reversed())
            _ = await app.run("plate.dialog_apply", ["plate": 0, "name": JSON.string(pd, "name"), "print_seq": JSON.int(pd, "print_seq"),
                                                     "spiral": JSON.int(pd, "spiral"), "bed": 0, "first_custom": false, "first": [Int](),
                                                     "other_custom": true,
                                                     "other": [["begin": 10, "end": 20, "order": order], ["begin": 2, "end": -1, "order": order]]])
            let readBack = await app.run("plate.dialog", ["plate": 0]) ?? [:]
            let ranges = JSON.array(readBack, "other").map { "\(JSON.int($0, "begin"))-\(JSON.int($0, "end"))" }
            vc.plateIcon("settings", plate: 0)
            let opened = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "plateSettings" }
            if opened { try? await Task.sleep(for: .milliseconds(700)); await screen("partc-plate-other-layers") }
            if opened { vc.topPresenter.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
            _ = await app.run("plate.dialog_apply", ["plate": 0, "name": JSON.string(pd, "name"), "print_seq": JSON.int(pd, "print_seq"),
                                                     "spiral": JSON.int(pd, "spiral"), "bed": 0, "first_custom": false, "first": [Int](),
                                                     "other_custom": false, "other": [Any]()])
            let cleared = !JSON.bool(await app.run("plate.dialog", ["plate": 0]) ?? [:], "other_custom")
            check("plate-other-layers", JSON.bool(readBack, "other_custom") && ranges == ["2--1", "10-20"] && opened && cleared,
                  "ranges read back \(ranges) (sorted, -1 = End); sheet opened \(opened); Auto again \(cleared)")
        }
    }
}

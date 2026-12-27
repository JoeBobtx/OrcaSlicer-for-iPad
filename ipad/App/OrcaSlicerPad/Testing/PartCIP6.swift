import UIKit

/// FLOW_ONLY=ip6 (round 6 Part C, IP.6 and the touch spec's second-finger gap): the canvas items never checked
/// as real gestures. Fingers come from SyntheticTouch, so the canvas's own recognisers run, not the handlers.
/// Each step is gated (`want`), so FLOW_ONLY=<step> runs one; every change is undone at the end of its step.
extension ScriptedFlow {
    static func partCIP6(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        let steps = ["validation-link", "validation-jump", "validation-warning-jump", "double-tap", "second-finger", "tower-drag", "gravity-arrow", "overhang-below"]
        guard !e.isMock, app.objects.count >= 2 else {
            for s in steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: checked on the real core only" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas, vp = canvas.viewport!, router = canvas.router!
        func state() async -> [String: Any] { (try? await e.call(Cmd.projectState)) ?? [:] }
        func offset(_ d: [String: Any], _ obj: Int) -> [Double] {
            let objs = JSON.array(d, "objects")
            return objs.indices.contains(obj) ? JSON.doubles(JSON.array(objs[obj], "instances").first, "offset") : []
        }
        func near(_ a: [Double], _ b: [Double], _ tol: Double = 0.01) -> Bool {
            a.count == b.count && !a.isEmpty && zip(a, b).allSatisfy { abs($0 - $1) < tol }
        }
        /// A canvas point on the object (the core's pick), searched outward from the canvas centre.
        func point(onObject obj: Int) -> CGPoint? {
            let b = canvas.bounds
            for r in stride(from: CGFloat(0), through: 300, by: 20) {
                for a in stride(from: CGFloat(0), to: 2 * .pi, by: r == 0 ? 7 : .pi / 8) {
                    let p = CGPoint(x: b.midX + r * cos(a), y: b.midY + r * sin(a))
                    let k = vp.pickAt(x: p.x, y: p.y)
                    if JSON.string(k, "kind") == "object", JSON.int(k, "obj", -1) == obj { return p }
                }
            }
            return nil
        }
        /// The camera, as what a grid of canvas points sees (object and point under each): equal grids, same camera.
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
        let touch = SyntheticTouch(canvas)

        if want("validation-link") {
            // By-object printing with the fixtures close together: the red notice names the clashing object
            // (r6-core 3dab316) with the desktop's "Jump to [name]" link, whose tap selects it.
            var notes: [String] = [], ok = false
            let pd = await app.run("plate.dialog", ["plate": 0]) ?? [:]
            let labels = pd["print_seq_labels"] as? [String] ?? []
            func apply(_ seq: Int) async {
                _ = await app.run("plate.dialog_apply", ["plate": 0, "name": JSON.string(pd, "name"), "print_seq": seq,
                                                          "spiral": JSON.int(pd, "spiral"), "bed": JSON.int(pd, "bed"), "first_custom": false,
                                                          "first": [Int](), "other_custom": false, "other": [Any]()])
                _ = await app.run(Cmd.projectState)
            }
            if let byObject = labels.firstIndex(where: { $0.lowercased().contains("object") }) {
                app.deselectAll()
                await apply(byObject)
                let shown = await wait(5) { !app.validationError.isEmpty && app.validationObject >= 0 }
                let o = app.validationObject
                let name = app.objects.indices.contains(o) ? app.objects[o].name : ""
                canvas.setView("top"); canvas.zoom(to: "plate")
                try? await Task.sleep(for: .milliseconds(700))
                await screen("ip6-validation")
                app.select(object: o, instance: app.validationInstance)   // the notice's tap action
                let selected = await wait(3) { app.selection == [o] }
                ok = shown && !name.isEmpty && app.validationLink.contains("[\(name)]") && app.validationError.contains(name) && selected
                notes.append("error \"\(app.validationError)\"; object \(o) instance \(app.validationInstance); link \"\(app.validationLink)\"; tap selects it \(selected)")
                await apply(JSON.int(pd, "print_seq"))
                let cleared = await wait(5) { app.validationError.isEmpty }
                ok = ok && cleared
                notes.append("cleared by layer \(cleared)")
                app.deselectAll()
            } else { notes.append("no By object label in \(labels)") }
            check("validation-link", ok, notes.joined(separator: "; "))
        }

        if want("validation-jump") {
            // The link also opens the setting it names (Sidebar::jump_to_option): a layer height over the nozzle ("Layer
            // height cannot exceed nozzle diameter.", opt_key layer_height, the first object named) opens Global's page with
            // Layer height highlighted; the same as the object's own value opens that object's settings; a printer option
            // opens the printer dialog on its page, highlighted.
            var notes: [String] = []
            let store = app.settings, o = app.objects[0].id
            app.deselectAll(); vc.win.processObjectsMode = false; store.jumpedPage = [:]
            _ = await app.run(Cmd.configSet, ["type": "print", "key": "layer_height", "value": "0.6"])
            _ = await app.run(Cmd.projectState)
            let named = await wait(5) { app.validationOptKey == "layer_height" }
            notes.append("error \"\(app.validationError)\" (\(app.validationOptKey), object \(app.validationObject)); link \"\(app.validationLink)\"")
            await vc.jumpToValidation()
            let global = await wait(3) { store.highlightKey == "layer_height" && store.jumpedPage[.print] != nil }
            let selected = app.validationObject < 0 || app.selection == [app.validationObject]
            try? await Task.sleep(for: .milliseconds(700))
            await screen("ip6-validation-jump-global")
            let globalOK = global && !vc.win.processObjectsMode && selected
            notes.append("Global: page \(store.jumpedPage[.print] ?? "-"), highlighted \(global), Objects mode \(vc.win.processObjectsMode), object selected \(selected)")
            _ = await app.run(Cmd.presetsDiscard, ["type": "print"]); await app.refreshPresets()
            _ = await app.run(Cmd.projectState)
            _ = await wait(5) { app.validationError.isEmpty }

            let t = SettingsTarget(obj: o, vol: nil, title: "")
            _ = await app.objconfig(Cmd.objconfigAdd, t, ["keys": ["layer_height"]])
            _ = await app.objconfig(Cmd.objconfigSet, t, ["key": "layer_height", "value": "0.6"])
            _ = await app.run(Cmd.projectState)
            let named2 = await wait(5) { app.validationOptKey == "layer_height" && app.validationObject == o }
            store.jumpedPage = [:]
            await vc.jumpToValidation()
            let objOK = await wait(3) { vc.win.processObjectsMode && store.highlightKey == "layer_height" }
            try? await Task.sleep(for: .milliseconds(700))
            await screen("ip6-validation-jump-object")
            notes.append("object's own 0.6: named \(named2), Objects mode \(objOK)")
            _ = await app.objconfig(Cmd.objconfigDelete, t, ["keys": ["layer_height"]])
            _ = await app.run(Cmd.projectState)
            let cleared = await wait(5) { app.validationError.isEmpty }
            vc.win.processObjectsMode = false; app.deselectAll()

            await vc.jumpToOption("retraction_length")
            let sheet = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
            let printerPage = await wait(4) { store.jumpedPage[.printer] != nil } && store.isShown("retraction_length", .printer)
                && store.highlightKey == "retraction_length" && store.jump?.kind == .printer
            try? await Task.sleep(for: .milliseconds(800))
            await screen("ip6-validation-jump-printer")
            notes.append("printer option retraction_length: dialog \(sheet), page \(store.jumpedPage[.printer] ?? "-"), highlighted \(printerPage); cleared \(cleared)")
            if sheet { vc.topPresenter.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
            check("validation-jump", named && globalOK && named2 && objOK && cleared && sheet && printerPage, notes.joined(separator: "; "))
        }

        if want("validation-warning-jump") {
            // 2.5.1 process_validation_warning: a yellow warning names its setting (warning_items). Precise outer wall with
            // an outer-first wall sequence warns on precise_outer_wall; the notice reads "WARNING:" with "Jump to
            // (precise_outer_wall)", and a tap on the link (uncovered, then its own action) opens Global's page with that
            // option highlighted. The settings are discarded after.
            let store = app.settings, key = "precise_outer_wall"
            app.deselectAll(); vc.win.processObjectsMode = false; store.jumpedPage = [:]
            let before = app.validationWarnings.contains { $0.optKey == key }
            _ = await app.run(Cmd.configSet, ["type": "print", "key": key, "value": "1"])
            _ = await app.run(Cmd.configSet, ["type": "print", "key": "wall_sequence", "value": "outer wall/inner wall"])
            _ = await app.run(Cmd.projectState)
            let named = await wait(5) { app.validationWarnings.contains { $0.optKey == key } }
            let i = app.validationWarnings.firstIndex { $0.optKey == key } ?? -1
            let w = i >= 0 ? app.validationWarnings[i] : nil
            let id = "validation-warning-link-\(i)", link = app.jumpLink(object: w?.object ?? -1, optKey: key)
            let shown = await wait(3) { axFrame(id, in: vc.view) != nil }
            var tapped = false, at = "-"
            if let f = axFrame(id, in: vc.view) {
                let p = CGPoint(x: f.midX, y: f.midY)
                at = "\(Int(p.x)),\(Int(p.y))"
                tapped = FlowTargets.shared.isUncovered(id, at: p, in: vc.view) && FlowTargets.shared.activate(id)
            }
            let opened = await wait(4) { store.highlightKey == key && store.jumpedPage[.print] != nil }
            await screen("ip6-validation-warning-jump")
            let global = opened && !vc.win.processObjectsMode
            let note = "warning \"\(w?.text ?? "-")\" (object \(w?.object ?? -9)); link \"\(link)\" shown \(shown), tapped at \(at) \(tapped); "
                + "Global page \(store.jumpedPage[.print] ?? "-"), highlighted \(opened), Objects mode \(vc.win.processObjectsMode)"
            _ = await app.run(Cmd.configSet, ["type": "print", "key": key, "value": "0"])   // as the core's test, then the saved preset
            _ = await app.run(Cmd.presetsDiscard, ["type": "print"]); await app.refreshPresets()
            _ = await app.run(Cmd.projectState)
            // The fixture's printer preset already pairs precise outer wall with an outer-first sequence (the warning shows
            // on launch), so "restored" is the warning list as it was before the step.
            let restored = await wait(5) { app.validationWarnings.contains { $0.optKey == key } == before }
            check("validation-warning-jump", named && w?.object == -1 && link == "Jump to (\(key))" && shown && tapped && global && restored,
                  note + "; there before \(before), restored \(restored)")
        }

        if want("double-tap") {
            // A real double tap (two synthetic taps through the canvas's recognisers): on an object the Process
            // panel turns to Objects, on the empty background back to Global (GLCanvas3D LeftDClick).
            var notes: [String] = []
            let o0 = app.objects[0].id
            app.select(object: o0); _ = await wait(3) { app.selection == [o0] }
            canvas.setView("iso"); canvas.zoom(to: "selection")
            try? await Task.sleep(for: .milliseconds(600))
            app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }
            vc.win.processObjectsMode = false
            let onObj = point(onObject: o0)
            var bg: CGPoint?
            for p in [CGPoint(x: canvas.bounds.width * 0.15, y: canvas.bounds.height * 0.5), CGPoint(x: canvas.bounds.width * 0.85, y: canvas.bounds.height * 0.5),
                      CGPoint(x: canvas.bounds.width * 0.5, y: canvas.bounds.height * 0.2)] where JSON.string(vp.pickAt(x: p.x, y: p.y), "kind") != "object" {
                bg = p; break
            }
            var toObjects = false, toGlobal = false, selectedByFirst = false
            if let p = onObj {
                await touch.tap(at: p, count: 2)
                toObjects = await wait(2) { vc.win.processObjectsMode }
                selectedByFirst = app.selection == [o0]
                notes.append("on the object at (\(Int(p.x)), \(Int(p.y))): Objects \(toObjects), the first tap selected it \(selectedByFirst); hit view \(type(of: touch.hitView(0) ?? canvas))")
            } else { notes.append("no point on the object") }
            if let p = bg {
                await touch.tap(at: p, count: 2)
                toGlobal = await wait(2) { !vc.win.processObjectsMode }
                notes.append("on the background at (\(Int(p.x)), \(Int(p.y))): Global \(toGlobal)")
            }
            if !touch.problem.isEmpty { notes.append("touch:\(touch.problem)") }
            app.deselectAll()
            check("double-tap", toObjects && toGlobal && selectedByFirst, notes.joined(separator: "; "))
        }

        if want("second-finger") {
            // TOUCH_UX_SPEC §2: a finger drags an object; a second finger lands: the drag is committed (one undo
            // step) and the two fingers pan and zoom without moving the object; the first lifts; the finger left
            // over moves and changes nothing until it lifts.
            var notes: [String] = []
            let o0 = app.objects[0].id
            app.select(object: o0); _ = await wait(3) { app.selection == [o0] }
            canvas.setView("iso"); canvas.zoom(to: "plate")
            try? await Task.sleep(for: .milliseconds(600))
            let d0 = await state(), off0 = offset(d0, o0), undo0 = JSON.string(d0, "undo_name")
            let commits0 = router.dragsCommittedBySecondFinger
            var ok = false
            if let a = point(onObject: o0) {
                await touch.drag(0, from: a, to: CGPoint(x: a.x + 60, y: a.y + 10), steps: 8, lift: false)
                let b = CGPoint(x: a.x + 60 + 180, y: a.y + 10)
                touch.down(1, at: b); await SyntheticTouch.pause(80)
                let committed = router.dragsCommittedBySecondFinger == commits0 + 1, multi = router.multi
                var dAfter: [String: Any] = [:]
                for _ in 0..<20 { dAfter = await state(); if !near(offset(dAfter, o0), off0) { break }; await SyntheticTouch.pause(100) }
                let offCommit = offset(dAfter, o0), undoCommit = JSON.string(dAfter, "undo_name")
                let cam0 = cameraPrint()
                // Both fingers: apart (zoom) and together to the left (pan).
                for i in 1...12 {
                    let f = CGFloat(i)
                    touch.move([0: CGPoint(x: a.x + 60 - f * 6, y: a.y + 10 + f * 2), 1: CGPoint(x: b.x + f * 4, y: b.y + f * 2)])
                    await SyntheticTouch.pause(25)
                }
                await SyntheticTouch.pause(150)
                let cam1 = cameraPrint()
                let offTwo = offset(await state(), o0)
                touch.up(0); await SyntheticTouch.pause(80)
                let cam2 = cameraPrint()
                // The finger left over: a long move that would orbit, or move a selected object, if it acted.
                for i in 1...10 { touch.move([1: CGPoint(x: b.x + 48 - CGFloat(i) * 15, y: b.y + 24 - CGFloat(i) * 6)]); await SyntheticTouch.pause(20) }
                await SyntheticTouch.pause(150)
                let cam3 = cameraPrint(), offLeft = offset(await state(), o0), multiStill = router.multi
                touch.up(1); await SyntheticTouch.pause(100)
                let cleared = !router.multi && router.fingers == 0
                let moved = !near(offCommit, off0) && undoCommit == "Move Object"
                let objectStill = near(offTwo, offCommit) && near(offLeft, offCommit)
                let cameraMoved = cam1 != cam0, leftoverInert = cam3 == cam2
                // One undo step puts the object back where it was.
                app.undo()
                var back = false
                for _ in 0..<20 where !back { back = near(offset(await state(), o0), off0); if !back { await SyntheticTouch.pause(100) } }
                let undoBack = JSON.string(await state(), "undo_name") == undo0
                ok = committed && multi && moved && objectStill && cameraMoved && leftoverInert && multiStill && cleared && back && undoBack
                notes.append("drag from (\(Int(a.x)), \(Int(a.y))); second finger: committed \(committed), multi \(multi); offset \(off0.map { Int($0) }) → \(offCommit.map { Int($0) }) (\(undoCommit))")
                notes.append("two fingers: camera moved \(cameraMoved), object still \(objectStill); leftover finger inert \(leftoverInert), multi until it lifts \(multiStill), cleared \(cleared)")
                notes.append("one undo back \(back), undo name back \(undoBack)")
            } else { notes.append("no point on the object") }
            if !touch.problem.isEmpty { notes.append("touch:\(touch.problem)") }
            app.deselectAll()
            check("second-finger", ok, notes.joined(separator: "; "))
        }

        if want("tower-drag") {
            // Two filaments and the prime tower on: a real one-finger drag on the tower moves it (wipe_tower.move,
            // one "Move Object" step); one undo puts it back.
            var notes: [String] = [], ok = false
            let fc = await app.run(Cmd.filamentCount, ["delta": 1])
            // The plate must use both filaments for a tower of any depth: Benchy on filament 2.
            let tobj = app.objects[app.objects.count - 1].id
            let ext0 = JSON.int(JSON.array(await state(), "objects")[tobj], "extruder", 1)
            _ = await app.run(Cmd.objectExtruder, ["obj": tobj, "extruder": 2])
            await app.settings.set(.print, .init(key: "enable_prime_tower", index: nil), "1")
            await app.refreshPresets()
            app.deselectAll()
            // The print profile's tower position can lie off this printer's bed: put it at (30, 30) first.
            let tp = JSON.doubles(JSON.array(await state(), "plates").first, "wipe_tower")
            let placed = tp.count == 2 ? await app.run("wipe_tower.move", ["plate": 0, "delta": [30 - tp[0], 30 - tp[1]]]) : nil
            canvas.setView("top"); canvas.zoom(to: "plate")
            try? await Task.sleep(for: .milliseconds(800))
            let t0 = JSON.doubles(JSON.array(await state(), "plates").first, "wipe_tower")
            notes.append("filaments +1 \(fc != nil), placed \(placed != nil)")
            var at: CGPoint?
            let b = canvas.bounds
            scan: for y in stride(from: b.minY + 60, to: b.maxY - 60, by: 12) {
                for x in stride(from: b.minX + 40, to: b.maxX - 40, by: 12) where vp.pickAt(x: x, y: y)["wipe_tower"] != nil {
                    at = CGPoint(x: x + 6, y: y + 6); break scan
                }
            }
            await screen("ip6-tower")
            if let p = at {
                await touch.drag(0, from: p, to: CGPoint(x: p.x + 70, y: p.y + 30), steps: 10)
                var t1: [Double] = [], undo = ""
                for _ in 0..<20 {
                    let d = await state(); t1 = JSON.doubles(JSON.array(d, "plates").first, "wipe_tower"); undo = JSON.string(d, "undo_name")
                    if !near(t1, t0, 0.5) { break }; await SyntheticTouch.pause(100)
                }
                await screen("ip6-tower-moved")
                let moved = !near(t1, t0, 0.5) && undo == "Move Object"
                app.undo()
                var back = false
                for _ in 0..<20 where !back { back = near(JSON.doubles(JSON.array(await state(), "plates").first, "wipe_tower"), t0, 0.01); if !back { await SyntheticTouch.pause(100) } }
                ok = moved && back
                notes.append("tower at (\(Int(p.x)), \(Int(p.y))) on the canvas, \(t0.map { Int($0) }) mm → \(t1.map { Int($0) }) (\(undo)); one undo back \(back); last drag \(router.lastDragKind)")
            } else { notes.append("the tower is not under any canvas point (wipe_tower \(t0))") }
            if !touch.problem.isEmpty { notes.append("touch:\(touch.problem)") }
            _ = await app.run(Cmd.objectExtruder, ["obj": tobj, "extruder": ext0])
            _ = await app.run(Cmd.filamentCount, ["delta": -1])
            await app.refreshPresets()
            check("tower-drag", ok, notes.joined(separator: "; "))
        }

        if want("gravity-arrow") {
            // A tilted bed (build_plate_tilt_x, as the core's "gravity arrow" test) shows the yellow gravity arrow in
            // the app's canvas; level again, none. The screens are checked by eye.
            app.deselectAll()
            canvas.setView("iso"); canvas.zoom(to: "plate")
            // Through the settings editor's own path (SettingsStore.set), whose change redraws the paused canvas.
            let tilt = SettingsStore.Field(key: "build_plate_tilt_x", index: nil)
            // The yellow pixels are counted on the host's screens (the canvas is a Metal layer the app can't read back).
            await app.settings.set(.printer, tilt, "30")
            let tilted = app.settings.value(.printer, tilt) == "30"
            try? await Task.sleep(for: .milliseconds(900))
            await screen("ip6-gravity-tilted")
            await app.settings.set(.printer, tilt, "0")
            let level = app.settings.value(.printer, tilt) == "0"
            try? await Task.sleep(for: .milliseconds(900))
            await screen("ip6-gravity-level")
            check("gravity-arrow", tilted && level, "tilt 30° held \(tilted), level again \(level); yellow arrow: count it on ip6-gravity-tilted vs -level")
        }

        if want("overhang-below") {
            // Show Overhang from below at a closer zoom: the bed see-through, the undersides tinted (checked by eye).
            guard let benchy = app.objects.last?.id else { return }
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            app.setViewOption("overhang", true)
            let on = await wait(3) { JSON.bool(app.viewOptions, "overhang") }
            canvas.setView("bottom"); canvas.zoom(to: "selection")
            let b = canvas.bounds
            vp.zoom(by: 1.8, atX: b.midX, y: b.midY); canvas.setNeedsRedraw()
            app.deselectAll()
            try? await Task.sleep(for: .milliseconds(800))
            await screen("ip6-overhang-below")
            app.setViewOption("overhang", false)
            let off = await wait(3) { !JSON.bool(app.viewOptions, "overhang") }
            try? await Task.sleep(for: .milliseconds(800))
            await screen("ip6-overhang-below-off")   // the same camera without the tint, to compare
            check("overhang-below", on && off, "Show Overhang on \(on), off again \(off); screen ip6-overhang-below")
        }
    }
}

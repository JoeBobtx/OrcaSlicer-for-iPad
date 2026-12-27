import UIKit

/// FLOW_ONLY=t33 (feature list T33): the layer slider's custom G-code ticks (2.5.1 IMSlider) on the core's ticks.get /
/// ticks.change. The upper label is a UIKit menu button (a real SyntheticTouch finger); every menu action is a finger on
/// the menu's row; the custom G-code sheet's OK and a tick's tap go through their flow targets (SwiftUI).
/// - t33-add: sliced with two filaments; at a quarter of the layers the Add menu (Add Pause, Add Custom G-code, Jump to
///   layer, Change Filament ▸ Filament 1 / 2 with swatches); Add Pause; at half, Change Filament ▸ Filament 2; at three
///   quarters, Add Custom G-code with a text. Each is in the core's ticks and drawn on the slider in layer order; the plate
///   is no longer sliced but its toolpaths and the slider stay; a pause where a filament change is is refused (no alert).
/// - t33-byobject: the Voron cube and a 20 mm cube on a plate of their own, printed by object: the slider's layers are in
///   print order (Z back to the first layer at the second object) and the upper label shows the core's slider.numbers /
///   heights for its index (2.5.1: thumb 152 is 153 / 0.20); by layer the labels are index + 1 over the layer Z; a tick's
///   tooltip starts with slider.times of the layer before it. The plate is removed after.
/// - t33-edit: the custom tick's Edit menu (Edit / Delete), Edit with a new text; a tap on the pause tick jumps the upper
///   thumb there, its menu deletes it; a ColorChange tick shows no menu; Jump to layer moves the thumb; cleaned up.
extension ScriptedFlow {
    static let t33Steps = ["t33-byobject", "t33-add", "t33-edit"]

    static func partCT33(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.hasObjects else {
            for s in t33Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core keeps the ticks" : "fixtures missing") }
            return
        }
        vc.win.gizmo = nil
        if want("t33-byobject") { await t33ByObject(vc) }
        guard want("t33-add") || want("t33-edit") else { return }
        let canvas = vc.canvas
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func allViews(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(allViews) }
        func windows() -> [UIWindow] { vc.view.window?.windowScene?.windows ?? [] }
        func menuButton() -> UIButton? {
            windows().flatMap { allViews($0) }.first { $0.accessibilityIdentifier == "layerTickMenu" && $0.window != nil } as? UIButton
        }
        func menuLabel(_ text: String) -> UILabel? {
            func menuViews(_ v: UIView) -> [UIView] { NSStringFromClass(type(of: v)).contains("ContextMenu") ? [v] : v.subviews.flatMap(menuViews) }
            return windows().flatMap(menuViews).flatMap(allViews).compactMap { $0 as? UILabel }
                .filter { $0.text == text && !$0.isHidden && $0.alpha > 0.01 }.last
        }
        func tapLabel(_ text: String) async -> Bool {
            _ = await wait(3) { menuLabel(text) != nil }
            guard let l = menuLabel(text) else { return false }
            await SyntheticTouch(l).tap(at: CGPoint(x: l.bounds.midX, y: l.bounds.midY))
            return true
        }
        func closeMenus() async {
            guard !menuLabels(vc).isEmpty else { return }
            if let b = menuButton() { b.contextMenuInteraction?.dismissMenu() }
            _ = await wait(3) { menuLabels(vc).isEmpty }
            await settle(300)
        }
        func closeAlert() async {
            let shown = await wait(1) { vc.topPresenter is UIAlertController }
            if shown { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        /// The upper thumb at `layer`, the core's menu for it loaded.
        func goTo(_ layer: Int) async -> Bool {
            vc.setLayerRange(0, layer)
            return await wait(4) { app.tickMenu?.layer == layer && menuButton()?.accessibilityLabel == "Layer \(layer + 1)" }
        }
        /// A finger on the upper label; the menu's labels once `first` shows.
        func openMenu(until first: String) async -> [String] {
            guard let b = menuButton() else { return ["no button"] }
            await SyntheticTouch(b).tap(at: CGPoint(x: b.bounds.midX, y: b.bounds.midY))
            _ = await wait(4) { menuLabel(first) != nil }
            try? await Task.sleep(for: .milliseconds(400))
            return menuLabels(vc)
        }
        func coreTicks() async -> [[String: Any]] {
            JSON.array(await app.run("ticks.get", ["plate": app.currentPlate, "layers": app.preview.layers, "layer": -1]), "ticks")
        }
        func coreTick(_ layer: Int) async -> [String: Any]? { await coreTicks().first { JSON.int($0, "layer", -1) == layer } }
        func tickFrame(_ layer: Int) -> CGRect? { FlowTargets.shared.frame("tick-\(layer)", in: vc.view) }
        /// The sheet's text view: its text replaced as typing does.
        func typeGcode(_ s: String) async -> String? {
            _ = await wait(3) { windows().flatMap { allViews($0) }.contains { $0.accessibilityIdentifier == "tick-gcode-text" } }
            guard let tv = windows().flatMap({ allViews($0) }).first(where: { $0.accessibilityIdentifier == "tick-gcode-text" }) as? UITextView else { return nil }
            let before = tv.text
            tv.selectedRange = NSRange(location: 0, length: (tv.text as NSString).length)
            tv.insertText(s)
            await settle(300)
            return before
        }
        func sheetOK() async -> Bool {
            guard let w = vc.view.window else { return false }
            _ = await wait(3) { FlowTargets.shared.frame("tick-gcode-ok", in: w) != nil }
            let ran = FlowTargets.shared.activate("tick-gcode-ok")
            _ = await wait(4) { vc.topPresenter === vc || !(vc.topPresenter.view.accessibilityIdentifier == "tickGcodeSheet") }
            await settle(300)
            return ran
        }

        // Two filaments (Change Filament shows), then slice and show Preview.
        let added = app.filaments.count < 2
        if added { _ = await app.run(Cmd.filamentCount, ["delta": 1]); _ = await wait(5) { app.filaments.count >= 2 } }
        vc.win.tab = .preview
        if !app.plateSliced { _ = await wait(3) { app.slice.isRunning }; _ = await wait(300) { app.slice == .done || app.plateSliced } }
        let loaded = await wait(20) { app.preview.loaded && app.preview.layers.count > 8 }
        await settle(800)
        let n = app.preview.layers.count
        let l1 = n / 4, l2 = n / 2, l3 = n * 3 / 4

        if want("t33-add") {
            var notes: [String] = ["sliced \(loaded), \(n) layers, \(app.filaments.count) filaments"]
            // Add Pause at a quarter
            let at1 = await goTo(l1)
            let addMenu = await openMenu(until: "Add Pause")
            await screen("t33-add-menu")
            let addOK = ["Add Pause", "Add Custom G-code", "Jump to layer", "Change Filament"].allSatisfy(addMenu.contains)
            notes.append("menu at \(l1 + 1): \(addMenu.joined(separator: " | "))")
            _ = await tapLabel("Add Pause")
            let paused = await wait(5) { app.ticks.contains { $0.layer == l1 && $0.type == LayerTick.pause } }
            await closeMenus()
            let pauseCore = await coreTick(l1).map { JSON.int($0, "type") == LayerTick.pause } ?? false
            let kept = !app.plateSliced && app.preview.loaded && vc.viewportShowsToolpaths && app.previewKeptPlate == app.currentPlate
            notes.append("pause: app \(paused), core \(pauseCore); plate sliced \(app.plateSliced), preview kept \(kept)")
            // Change Filament ▸ Filament 2 at half
            let at2 = await goTo(l2)
            _ = await openMenu(until: "Change Filament")
            _ = await tapLabel("Change Filament")
            _ = await wait(3) { menuLabel("Filament 2") != nil }
            try? await Task.sleep(for: .milliseconds(400))
            let sub = menuLabels(vc)
            await screen("t33-change-filament")
            let subOK = sub.contains("Filament 1") && sub.contains("Filament 2")
            _ = await tapLabel("Filament 2")
            let changed = await wait(5) { app.ticks.contains { $0.layer == l2 && $0.type == LayerTick.toolChange } }
            await closeMenus()
            let toolCore = await coreTick(l2)
            let toolOK = toolCore.map { JSON.int($0, "type") == LayerTick.toolChange && JSON.int($0, "extruder") == 2 } ?? false
            notes.append("filament change: submenu \(sub.suffix(3).joined(separator: " | ")), app \(changed), core \(toolOK)")
            // Add Custom G-code at three quarters
            let at3 = await goTo(l3)
            _ = await openMenu(until: "Add Custom G-code")
            _ = await tapLabel("Add Custom G-code")
            let sheetShown = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "tickGcodeSheet" }
            let empty = await typeGcode("M117 T33 tick")
            await screen("t33-custom-sheet")
            let okRan = await sheetOK()
            let custom = await wait(5) { app.ticks.contains { $0.layer == l3 && $0.type == LayerTick.custom } }
            let customCore = await coreTick(l3).map { JSON.string($0, "extra") } ?? ""
            notes.append("custom: sheet \(sheetShown) (started \"\(empty ?? "nil")\"), OK \(okRan), app \(custom), core \"\(customCore)\"")
            // The ticks on the slider, in layer order, spaced as their layers
            await settle(500)
            let f1 = tickFrame(l1), f2 = tickFrame(l2), f3 = tickFrame(l3)
            var drawn = false
            if let f1, let f2, let f3 {
                let a = f1.midY - f2.midY, b = f2.midY - f3.midY
                let ra = Double(l2 - l1) / Double(max(1, l3 - l2))
                drawn = a > 0 && b > 0 && abs(Double(a / b) / ra - 1) < 0.2
                notes.append("ticks at y \(Int(f1.midY)), \(Int(f2.midY)), \(Int(f3.midY))")
            } else { notes.append("ticks drawn: \(f1 != nil) \(f2 != nil) \(f3 != nil)") }
            await screen("t33-ticks")
            // 2.5.1 refuses a pause where a filament change is: a null result, no alert
            let refused = await app.changeTick(layer: l2, what: "pause")
            try? await Task.sleep(for: .milliseconds(500))
            let noAlert = !(vc.topPresenter is UIAlertController)
            notes.append("pause on the filament change: \(refused ? "added" : "refused"), alert \(!noAlert)")
            let ok = loaded && at1 && at2 && at3 && addOK && paused && pauseCore && kept && subOK && changed && toolOK && sheetShown && empty == ""
                && okRan && custom && customCore == "M117 T33 tick" && drawn && !refused && noAlert
            check("t33-add", ok, notes.joined(separator: "; "))
        }

        if want("t33-edit") {
            var notes: [String] = []
            // Make sure the three ticks are there (t33-edit alone)
            if await coreTick(l1) == nil { await app.changeTick(layer: l1, what: "pause") }
            if await coreTick(l2) == nil { await app.changeTick(layer: l2, what: "tool:2") }
            if await coreTick(l3) == nil { await app.changeTick(layer: l3, what: "custom", gcode: "M117 T33 tick") }
            // Edit the custom tick
            let at3 = await goTo(l3)
            let editIcon = menuButton()?.accessibilityValue == "edit"
            let edit = await openMenu(until: "Edit Custom G-code")
            await screen("t33-edit-menu")
            let editOK = edit.contains("Edit Custom G-code") && edit.contains("Delete Custom G-code") && !edit.contains("Add Pause")
            _ = await tapLabel("Edit Custom G-code")
            _ = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "tickGcodeSheet" }
            let before = await typeGcode("M117 edited")
            let okRan = await sheetOK()
            let edited = await waitAsync(5) { await coreTick(l3).map { JSON.string($0, "extra") } == "M117 edited" }
            let appEdited = app.ticks.first { $0.layer == l3 }?.extra == "M117 edited"
            notes.append("edit: icon \(editIcon), menu \(edit.joined(separator: " | ")), sheet started \"\(before ?? "nil")\", OK \(okRan), core \(edited), app \(appEdited)")
            // A tap on the pause tick jumps there; its menu deletes it
            vc.setLayerRange(0, n - 1); await settle(500)
            var jumped = false
            if let f = tickFrame(l1), let w = vc.view.window, let fw = FlowTargets.shared.frame("tick-\(l1)", in: w) {
                let uncovered = FlowTargets.shared.isUncovered("tick-\(l1)", at: CGPoint(x: fw.minX + 4, y: fw.midY), in: w)
                let ran = FlowTargets.shared.activate("tick-\(l1)")
                jumped = await wait(3) { app.preview.range.upperBound == l1 }
                notes.append("tick \(l1 + 1) at y \(Int(f.midY)): uncovered \(uncovered), ran \(ran), upper \(app.preview.range.upperBound + 1)")
                jumped = jumped && uncovered
            } else { notes.append("no pause tick on screen") }
            _ = await wait(4) { app.tickMenu?.layer == l1 }
            let del = await openMenu(until: "Delete Pause")
            _ = await tapLabel("Delete Pause")
            let deleted = await waitAsync(5) { await coreTick(l1) == nil }
            await closeMenus()
            notes.append("pause menu \(del.joined(separator: " | ")), deleted \(deleted)")
            // A ColorChange tick (2.5.1 adds none from the menu; the core keeps one) has no menu
            let lc = max(1, n / 8)
            let colorAdded = await app.changeTick(layer: lc, what: "color")
            let atC = await goTo(lc)
            let noMenu = menuButton()?.menu == nil && menuButton()?.accessibilityValue == "no menu" && app.tickMenu?.items.isEmpty == true
            await screen("t33-color-tick")
            notes.append("color tick \(colorAdded): no menu \(noMenu)")
            // Jump to layer from the Add menu
            let lj = max(2, n / 8 + 2)
            _ = await goTo(lj)
            _ = await openMenu(until: "Jump to layer")
            _ = await tapLabel("Jump to layer")
            let asked = await wait(4) { (vc.topPresenter as? UIAlertController)?.view.accessibilityIdentifier == "tickJumpLayer" }
            var jumpOK = false
            if asked, let a = vc.topPresenter as? UIAlertController, let f = a.textFields?.first {
                f.text = "5"; f.sendActions(for: .editingChanged)
                await settle(300)
                let enabled = a.actions.first { $0.title == "OK" }?.isEnabled == true
                await screen("t33-jump")
                let okLabel = allViews(a.view).compactMap { $0 as? UILabel }.first { $0.text == "OK" }
                if let l = okLabel { await SyntheticTouch(l).tap(at: CGPoint(x: l.bounds.midX, y: l.bounds.midY)) }
                jumpOK = await wait(3) { app.preview.range.upperBound == 4 }
                notes.append("jump: OK enabled \(enabled), upper \(app.preview.range.upperBound + 1)")
                jumpOK = jumpOK && enabled
            } else { notes.append("jump dialog \(asked)") }
            await closeAlert()
            // Clean up: every tick deleted, the second filament removed
            for t in await coreTicks() { await app.changeTick(layer: JSON.int(t, "layer"), what: "delete") }
            let cleared = await coreTicks().isEmpty
            let ok = at3 && editIcon && editOK && okRan && edited && appEdited && before == "M117 T33 tick" && jumped && deleted
                && colorAdded && atC && noMenu && asked && jumpOK && cleared
            check("t33-edit", ok, notes.joined(separator: "; ") + "; cleared \(cleared)")
        } else {
            for t in await coreTicks() { await app.changeTick(layer: JSON.int(t, "layer"), what: "delete") }
        }
        await closeAlert()
        if added { _ = await app.run(Cmd.filamentCount, ["delta": -1]); _ = await wait(5) { app.filaments.count < 2 } }
        vc.win.tab = .prepare; await settle()
    }

    /// A 20 mm cube as ASCII STL (the core tests' cube20.stl), corner at the origin.
    static func cube20STL() -> String {
        let v: [[Double]] = [[0, 0, 0], [20, 0, 0], [20, 20, 0], [0, 20, 0], [0, 0, 20], [20, 0, 20], [20, 20, 20], [0, 20, 20]]
        let faces = [[0, 2, 1], [0, 3, 2], [4, 5, 6], [4, 6, 7], [0, 1, 5], [0, 5, 4], [1, 2, 6], [1, 6, 5], [2, 3, 7], [2, 7, 6], [3, 0, 4], [3, 4, 7]]
        var out = "solid cube20\n"
        for f in faces {
            out += " facet normal 0 0 0\n  outer loop\n"
            for i in f { out += "   vertex \(v[i][0]) \(v[i][1]) \(v[i][2])\n" }
            out += "  endloop\n endfacet\n"
        }
        return out + "endsolid cube20\n"
    }

    /// t33-byobject (T33 by-object labels, core 3f35f4c): see the group's comment.
    static func t33ByObject(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        var notes: [String] = []
        func settle(_ ms: Int = 400) async { vc.canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func allViews(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(allViews) }
        func menuButton() -> UIButton? {
            (vc.view.window?.windowScene?.windows ?? []).flatMap { allViews($0) }
                .first { $0.accessibilityIdentifier == "layerTickMenu" && $0.window != nil } as? UIButton
        }
        /// The upper label as drawn: "number / height".
        func upperLabel() -> String {
            guard let c = menuButton()?.configuration else { return "none" }
            return "\(c.attributedTitle.map { String($0.characters) } ?? "") / \(c.attributedSubtitle.map { String($0.characters) } ?? "")"
        }
        func closeAlert() async {
            if await wait(1, { vc.topPresenter is UIAlertController }) {
                vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) }
            }
        }
        /// Preview on the current plate, sliced, its result loaded with the wanted draw mode.
        func slicedPreview(sequential: Bool) async -> Bool {
            vc.win.tab = .preview
            if !(await wait(3) { app.slice.isRunning || app.plateSliced }) { app.slicePlate() }
            _ = await wait(300) { !app.slice.isRunning }
            await closeAlert()
            return await wait(20) { app.preview.loaded && app.preview.layers.count > 8 && app.preview.slider.sequential == sequential }
        }
        func labelled(_ k: Int, _ want: String) async -> Bool {
            vc.setLayerRange(0, k)
            return await wait(4) { app.preview.range.upperBound == k && upperLabel() == want }
        }

        // The two objects on a new plate, side by side at its centre, 120 mm apart (outside each other's clearance)
        let n0 = app.objects.count, plates0 = app.plateCount, plate0 = app.currentPlate
        _ = await app.run("plate.add")
        _ = await wait(4) { app.plateCount == plates0 + 1 }
        let p = app.plateCount - 1
        _ = await app.run("plate.select", ["plate": p])
        let cube = FileManager.default.temporaryDirectory.appendingPathComponent("cube20.stl")
        try? cube20STL().write(to: cube, atomically: true, encoding: .utf8)
        let voron = Bundle.main.url(forResource: "Voron_Design_Cube_v7", withExtension: "drc", subdirectory: "OrcaCoreResources/handy_models")
        if let voron { _ = await app.run(Cmd.projectLoad, ["paths": [voron.path, cube.path], "new_project": false]) }
        let loadedTwo = await wait(10) { app.objects.count == n0 + 2 }
        await closeAlert()
        let s = await app.run(Cmd.projectState) ?? [:]
        let plates = JSON.array(s, "plates")
        let origin = p < plates.count ? JSON.doubles(plates[p], "origin") : [0, 0]
        let shape = await app.bedShape()
        var lo = [0.0, 0.0], hi = [0.0, 0.0]
        if let pts = shape?["points"] as? [[Double]], !pts.isEmpty {
            lo = [pts.map { $0[0] }.min()!, pts.map { $0[1] }.min()!]; hi = [pts.map { $0[0] }.max()!, pts.map { $0[1] }.max()!]
        } else {
            let size = JSON.doubles(shape, "size"), o = JSON.doubles(shape, "origin")
            if size.count == 2, o.count == 2 { lo = [-o[0], -o[1]]; hi = [size[0] - o[0], size[1] - o[1]] }
        }
        let cx = (origin.first ?? 0) + (lo[0] + hi[0]) / 2, cy = (origin.count > 1 ? origin[1] : 0) + (lo[1] + hi[1]) / 2
        for (i, x) in [(n0, cx - 60), (n0 + 1, cx + 60)] {
            _ = await app.run(Cmd.selectionSet, ["items": [["obj": i, "inst": 0, "vol": -1]]])
            _ = await app.run("gizmo.input", ["field": "position", "axis": 0, "value": x, "coords": "world"])
            _ = await app.run("gizmo.input", ["field": "position", "axis": 1, "value": cy, "coords": "world"])
        }
        app.deselectAll()
        _ = await app.run("plate.select", ["plate": p])
        _ = await app.run(Cmd.projectState)
        let onPlate = app.plates.indices.contains(p) ? app.plates[p].count : -1
        notes.append("plate \(p + 1) of \(app.plateCount): Voron cube \(voron != nil) + cube20 loaded \(loadedTwo), at x \(Int(cx - 60)) / \(Int(cx + 60)), y \(Int(cy)); plate objects \(onPlate)")

        // By object
        _ = try? await e.call(Cmd.configSet, ["type": "print", "key": "print_sequence", "value": "by object"])
        await closeAlert()
        let seqShown = await slicedPreview(sequential: true)
        await settle(600)
        let L = app.preview.layers, lab = app.preview.slider
        let first2 = (1..<max(1, L.count)).first { L[$0] < L[$0 - 1] - 1e-4 } ?? -1
        let drops = (1..<max(1, L.count)).filter { L[$0] < L[$0 - 1] - 1e-4 }.count
        let counts = lab.numbers.count == L.count && lab.heights.count == L.count && lab.times.count == L.count
        let countOn = L.indices.allSatisfy { lab.number($0) == "\($0 + 1)" }
        notes.append("by object: preview \(seqShown) on plate \(app.currentPlate + 1), sequential \(lab.sequential), \(L.count) layers, labels \(counts), "
                     + "numbers count on \(countOn), Z drops \(drops) at index \(first2)")
        var seqOK = false
        if first2 > 0 {
            let wantTop = "\(lab.number(first2)) / \(lab.height(first2, layers: L))", wantBefore = "\(lab.number(first2 - 1)) / \(lab.height(first2 - 1, layers: L))"
            let atTop = await labelled(first2, wantTop)
            await screen("t33-byobject")
            let topShown = upperLabel()
            let atBefore = await labelled(first2 - 1, wantBefore)
            let beforeShown = upperLabel()
            let a11y = menuButton()?.accessibilityLabel ?? ""
            seqOK = atTop && atBefore && topShown == "\(first2 + 1) / 0.20" && a11y == "Layer \(first2)"
            notes.append("thumb \(first2): \(topShown) (\(atTop)); thumb \(first2 - 1): \(beforeShown) (\(atBefore)); times \(lab.time(0)) … \(lab.time(L.count - 1))")
        }
        let timesOK = !lab.time(L.count - 1).isEmpty

        // By layer: the Zs rise, the labels are index + 1 over the Z; a tick's tooltip starts with the time line
        _ = await app.run(Cmd.presetsDiscard, ["type": "print"]); await app.refreshPresets()
        await closeAlert()
        let layerShown = await slicedPreview(sequential: false)
        await settle(600)
        let L2 = app.preview.layers, lab2 = app.preview.slider
        let rising = (1..<max(1, L2.count)).allSatisfy { L2[$0] > L2[$0 - 1] - 1e-4 }
        let plain = L2.indices.allSatisfy { lab2.number($0) == "\($0 + 1)" && lab2.height($0, layers: L2) == String(format: "%.2f", L2[$0]) }
        let top = max(1, min(first2 > 0 ? first2 : L2.count / 2, L2.count - 1))
        let wantPlain = "\(top + 1) / \(String(format: "%.2f", L2[top]))"
        let atPlain = await labelled(top, wantPlain)
        let plainShown = upperLabel()
        await screen("t33-bylayer")
        let k = L2.count / 2
        LayerTickMark.shownTooltips = [:]
        let paused = await app.changeTick(layer: k, what: "pause")
        vc.setLayerRange(0, L2.count - 1)
        let wantTip = "\(lab2.time(k - 1))\nPause:"
        let tipOK = await wait(4) { LayerTickMark.shownTooltips[k] == wantTip }
        let tip = LayerTickMark.shownTooltips[k] ?? "none"
        if paused { await app.changeTick(layer: k, what: "delete") }
        notes.append("by layer: preview \(layerShown), sequential \(lab2.sequential), \(L2.count) layers rising \(rising), labels index + 1 / Z \(plain); "
                     + "thumb \(top): \(plainShown) (\(atPlain)); pause at \(k + 1): tooltip \"\(tip.replacingOccurrences(of: "\n", with: " | "))\" \(tipOK)")

        // Clean up: the plate and its two objects removed, back on the first plate
        vc.win.tab = .prepare
        await closeAlert()
        _ = await app.run("plate.delete", ["plate": p])
        _ = await app.run("plate.select", ["plate": plate0])
        let cleaned = await wait(5) { app.objects.count == n0 && app.plateCount == plates0 }
        await closeAlert()
        await settle()
        notes.append("cleaned \(cleaned)")
        check("t33-byobject", loadedTwo && onPlate == 2 && seqShown && lab.sequential && counts && countOn && drops == 1 && seqOK && timesOK
              && layerShown && !lab2.sequential && rising && plain && atPlain && paused && tipOK && cleaned, notes.joined(separator: "; "))
    }
}

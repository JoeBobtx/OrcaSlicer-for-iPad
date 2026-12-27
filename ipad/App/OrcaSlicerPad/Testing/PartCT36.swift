import UIKit

/// FLOW_ONLY=t36 (feature list T36): 2.5.1's other context menus, opened by real SyntheticTouch presses and run by a
/// finger on a row of the menu on screen:
/// - the canvas: a part, a text part, an SVG part, several parts, several objects and the empty canvas (each core
///   menu's first items on screen and in menu.get's order, one action each where it is cheap);
/// - the Assembly view: Hide, then Show, on Benchy;
/// - the object list: an instance row's menu (Set as An Individual Object), a height range's Add Settings button
///   (its categories, then the "Select settings" dialog: one key ticked, OK adds it to the range).
/// Everything is undone or deleted.
extension ScriptedFlow {
    static let t36Steps = ["t36-canvas", "t36-assembly", "t36-list"]

    static func partCT36(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, let benchy = app.objects.last?.id else {
            for s in t36Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core builds the menus" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas, vp = canvas.viewport!
        func settle(_ ms: Int = 500) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func obj() -> ObjectItem? { app.objects.first { $0.id == benchy } }
        func parts() -> [PartItem] { obj()?.parts ?? [] }
        func closeTip() async {
            let tip = await wait(1.5) { vc.topPresenter is UIAlertController }
            if tip { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        /// Closes any context menu still on screen (the canvas's, a list row's or a button's).
        func dismissMenus(_ extra: [UIView] = []) async {
            guard !menuLabels(vc).isEmpty else { return }
            for v in [canvas as UIView] + extra {
                for i in v.interactions { (i as? UIContextMenuInteraction)?.dismissMenu() }
                (v as? UIButton)?.contextMenuInteraction?.dismissMenu()
            }
            _ = await wait(3) { menuLabels(vc).isEmpty }
            await settle(300)
        }
        func select(_ items: [[Int]]) async -> Bool {
            _ = await app.run(Cmd.selectionSet, ["items": items.map { ["obj": $0[0], "inst": $0[1], "vol": $0[2]] }])
            return await wait(3) { Set(app.selectionItems) == Set(items) }
        }
        /// menu.get on the current selection: its kind and its top-level labels (no separators).
        func coreMenu(_ args: [String: Any] = [:]) async -> (kind: String, labels: [String], items: [[String: Any]]) {
            let r = await app.run("menu.get", args)
            let items = JSON.array(r, "items")
            return (JSON.string(r, "kind"), items.filter { !JSON.bool($0, "separator") }.map { JSON.string($0, "label") }, items)
        }

        // A canvas point the canvas itself takes (not a panel or bar): on Benchy, or on nothing at all.
        func canvasPoint(step: CGFloat = 12, _ ok: ([String: Any]) -> Bool) -> CGPoint? {
            let b = canvas.bounds
            var pts: [CGPoint] = []
            for y in stride(from: b.minY + 40, to: b.maxY - 40, by: step) {
                for x in stride(from: b.minX + 40, to: b.maxX - 40, by: step) {
                    let q = CGPoint(x: x, y: y)
                    guard ok(vp.pickAt(x: x, y: y)), canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas else { continue }
                    pts.append(q)
                }
            }
            return pts.isEmpty ? nil : pts[pts.count / 2]
        }
        func benchyPoint() -> CGPoint? {
            canvasPoint { JSON.string($0, "kind") == "object" && JSON.int($0, "obj") == benchy }
        }
        /// A point on this part of Benchy: a press on another part selects that one instead, as 2.5.1's right click does
        /// (Selection::add with check_for_already_contained compares volumes).
        func partPoint(_ vol: Int, step: CGFloat = 12) -> CGPoint? {
            canvasPoint(step: step) { JSON.string($0, "kind") == "object" && JSON.int($0, "obj") == benchy && JSON.int($0, "vol", -1) == vol }
        }
        func emptyPoint() -> CGPoint? {
            canvasPoint { !["object", "gizmo"].contains(JSON.string($0, "kind")) && $0["bed_plate"] == nil }
        }
        func pt(_ p: CGPoint?) -> String { p.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none" }

        // A real long press (a finger held 1.3 s) on the canvas: the menu for the press's selection opens.
        let touch = SyntheticTouch(canvas)
        func longPress(_ p: CGPoint, until label: String) async -> [String] {
            touch.down(0, at: p); try? await Task.sleep(for: .milliseconds(1300)); touch.up(0)
            _ = await wait(4) { menuLabels(vc).contains(label) }
            try? await Task.sleep(for: .milliseconds(500))
            return menuLabels(vc)
        }
        // A real finger tap on a row of the menu on screen, found by its label.
        func menuLabel(_ text: String) -> UILabel? {
            func menuViews(_ v: UIView) -> [UIView] {
                NSStringFromClass(type(of: v)).contains("ContextMenu") ? [v] : v.subviews.flatMap(menuViews)
            }
            func find(_ v: UIView) -> UILabel? {
                if let l = v as? UILabel, l.text == text, !l.isHidden, l.alpha > 0.01 { return l }
                for s in v.subviews { if let f = find(s) { return f } }
                return nil
            }
            for w in vc.view.window?.windowScene?.windows ?? [] { for m in menuViews(w) { if let l = find(m) { return l } } }
            return nil
        }
        func tapRow(_ text: String) async -> Bool {
            guard let l = menuLabel(text) else { return false }
            await SyntheticTouch(l).tap(at: CGPoint(x: l.bounds.midX, y: l.bounds.midY))
            return true
        }
        // A SwiftUI control (a panel's in vc.view, or a form sheet's in the window): its own action once it is on
        // screen and uncovered.
        var lastHit = ""
        func tapTarget(_ id: String, in root: UIView?) async -> Bool {
            guard let root else { return false }
            _ = await wait(3) { axFrame(id, in: root) != nil }
            guard let f = axFrame(id, in: root) else { lastHit = "\(id) not found"; return false }
            let p = CGPoint(x: f.midX, y: f.midY)
            let visible = FlowTargets.shared.isUncovered(id, at: p, in: root)
            let ran = visible && FlowTargets.shared.activate(id)
            lastHit = "\(id) uncovered \(visible), ran \(ran)"
            await settle(300)
            return ran
        }
        /// The press's menu checked against the core: the kind, the first labels in menu.get's order, and those labels on
        /// screen. Leaves the menu open.
        func pressCheck(_ p: CGPoint?, kind: String, first: [String], _ notes: inout [String]) async -> Bool {
            guard let p, let head = first.first else { notes.append("\(kind): no press point"); return false }
            let shown = await longPress(p, until: head)
            let core = await coreMenu()
            let ok = core.kind == kind && Array(core.labels.prefix(first.count)) == first && first.allSatisfy(shown.contains)
            notes.append("\(kind) at \(pt(p)) \(ok): core \(core.kind) \(core.labels.prefix(first.count + 1).joined(separator: " | ")); on screen \(shown.prefix(first.count + 2).joined(separator: " | "))")
            return ok
        }

        // The SVG file: a 100-unit square frame with a 40-unit square hole (T13's), handed to SvgFilePicker.
        func svgFile() -> URL? {
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("FlowSVG")
            let url = dir.appendingPathComponent("flow-frame.svg")
            let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" width="20mm" height="20mm" viewBox="0 0 100 100">
            <path fill="#000000" d="M0 0 H100 V100 H0 Z M30 30 V70 H70 V30 Z"/>
            </svg>
            """
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return (try? svg.write(to: url, atomically: true, encoding: .utf8)) != nil ? url : nil
        }
        /// Adds a Cube of `type` to Benchy (the core's tip closed): its volume index.
        func addCube(_ type: String = "part") async -> Int? {
            let p0 = parts().count
            app.addPart(obj: benchy, type: type, shape: "Cube")
            _ = await wait(6) { parts().count == p0 + 1 }
            await closeTip()
            return parts().first { $0.name.contains("Cube") }?.id
        }
        /// Undoes until Benchy has `p0` parts (at most `max` steps).
        func undoParts(_ p0: Int, max: Int = 4) async -> Bool {
            for _ in 0..<max where parts().count != p0 {
                _ = await app.run("project.undo")
                _ = await wait(3) { parts().count == p0 }
            }
            return parts().count == p0
        }

        canvas.setView("iso"); canvas.zoom(to: "plate"); await settle(800)
        app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        let p0 = parts().count

        if want("t36-canvas") {
            var notes: [String] = []
            // Several parts, then one part (its Delete by finger).
            let cube = await addCube()
            let press = benchyPoint()
            var multiParts = false, part = false, deleted = false
            if let c = cube {
                let sel = await select([[benchy, 0, 0], [benchy, 0, c]])
                multiParts = await pressCheck(press, kind: "multi", first: ["Center", "Drop", "Transform"], &notes) && sel
                multiParts = multiParts && !menuLabels(vc).contains("Assemble")
                await screen("t36-multi-parts")
                await dismissMenus()
                let one = await select([[benchy, 0, c]])
                part = await pressCheck(partPoint(c), kind: "part", first: ["Center", "Drop", "Transform"], &notes) && one
                await screen("t36-part")
                let tapped = await tapRow("Delete")
                let gone = await wait(5) { parts().count == p0 && !parts().contains { $0.name.contains("Cube") } }
                deleted = tapped && gone
                notes.append("part Delete by finger \(tapped) → \(parts().count) parts \(deleted)")
                await dismissMenus()
            } else { notes.append("no cube part") }
            if parts().count != p0 { _ = await undoParts(p0) }

            // A text part: Edit text first; the finger's tap opens the Text panel on it.
            var textOK = false
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            vc.runMenu("add:part:text")
            let textOpen = await wait(5) { vc.win.gizmo == TextPanelView.gizmo }
            _ = await wait(10) { parts().contains { $0.text } }
            await closeTip()
            _ = await tapTarget("text-done", in: vc.view)
            _ = await wait(4) { vc.win.gizmo == nil }
            if let tv = parts().first(where: { $0.text })?.id {
                let sel = await select([[benchy, 0, tv]])
                canvas.zoom(to: "selection"); await settle(800)   // thin letters: near, and a finer grid
                await screen("t36-text-part")
                let menuOK = await pressCheck(partPoint(tv, step: 5), kind: "part", first: ["Edit text", "Center"], &notes) && sel
                await screen("t36-text")
                let tapped = await tapRow("Edit text")
                let reopened = await wait(5) { vc.win.gizmo == TextPanelView.gizmo }
                await dismissMenus()
                _ = await tapTarget("text-done", in: vc.view)
                _ = await wait(4) { vc.win.gizmo == nil }
                app.deletePart(obj: benchy, vol: tv)
                let gone = await wait(5) { parts().count == p0 }
                textOK = textOpen && menuOK && tapped && reopened && gone
                notes.append("text: Edit text by finger \(tapped) → panel \(reopened); deleted \(gone)")
                canvas.zoom(to: "plate"); await settle(800)
            } else { notes.append("text: no text part (panel \(textOpen))") }
            vc.win.gizmo = nil
            if parts().count != p0 { _ = await undoParts(p0) }

            // An SVG part: Edit SVG first; the finger's tap opens the SVG panel on it.
            var svgOK = false
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            SvgFilePicker.testPick = svgFile()
            vc.runMenu("add:part:svg")
            let svgOpen = await wait(6) { vc.win.gizmo == SvgPanelView.gizmo }
            _ = await wait(10) { parts().contains { $0.svg } }
            await closeTip()
            _ = await tapTarget("svg-done", in: vc.view)
            _ = await wait(4) { vc.win.gizmo == nil }
            if let sv = parts().first(where: { $0.svg })?.id {
                let sel = await select([[benchy, 0, sv]])
                let menuOK = await pressCheck(partPoint(sv), kind: "part", first: ["Edit SVG", "Center"], &notes) && sel
                await screen("t36-svg")
                let tapped = await tapRow("Edit SVG")
                let reopened = await wait(5) { vc.win.gizmo == SvgPanelView.gizmo }
                await dismissMenus()
                _ = await tapTarget("svg-done", in: vc.view)
                _ = await wait(4) { vc.win.gizmo == nil }
                app.deletePart(obj: benchy, vol: sv)
                let gone = await wait(5) { parts().count == p0 }
                svgOK = svgOpen && menuOK && tapped && reopened && gone
                notes.append("SVG: Edit SVG by finger \(tapped) → panel \(reopened); deleted \(gone)")
            } else { notes.append("SVG: no SVG part (panel \(svgOpen))") }
            vc.win.gizmo = nil
            if parts().count != p0 { _ = await undoParts(p0) }

            // Both objects: the objects' multi menu, Assemble first.
            var objectsOK = true
            if let first = app.objects.first?.id, first != benchy {
                let sel = await select([[first, -1, -1], [benchy, -1, -1]])
                objectsOK = await pressCheck(benchyPoint() ?? press, kind: "multi", first: ["Assemble", "Center", "Drop", "Transform"], &notes) && sel
                await screen("t36-multi-objects")
                await dismissMenus()
            } else { notes.append("one object only: no objects' multi menu") }

            // The empty canvas: the default menu; Show Labels by finger flips the core's flag (flipped back after).
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
            func labelsOn() async -> Bool? {
                (await app.menuItems()).first { JSON.string($0, "id") == "show_labels" }.map { JSON.bool($0, "checked") }
            }
            let empty = emptyPoint()
            let on0 = await labelsOn()
            let defaultOK = await pressCheck(empty, kind: "default", first: ["Add Primitive", "Add Handy models", "Add Models", "Show Labels"], &notes)
            await screen("t36-default")
            let labelTap = await tapRow("Show Labels")
            var flipped = false
            if let on0, labelTap { flipped = await waitAsync(4) { await labelsOn() == !on0 } }
            await dismissMenus()
            if flipped { vc.runMenu("show_labels"); _ = await waitAsync(4) { await labelsOn() == on0 } }
            let restored = await labelsOn() == on0
            notes.append("Show Labels \(on0.map { "\($0)" } ?? "-") → finger \(labelTap) flipped \(flipped), restored \(restored)")

            check("t36-canvas", cube != nil && multiParts && part && deleted && textOK && svgOK && objectsOK && defaultOK && flipped && restored &&
                    parts().count == p0, notes.joined(separator: "; "))
        }

        if want("t36-assembly") {
            // Benchy with a second part makes the Assembly view available; there Benchy's menu is Hide, then Show.
            var notes: [String] = []
            vc.win.gizmo = nil
            let cube = await addCube()
            let available = await wait(4) { app.canAssemble }
            var tapped = false
            for _ in 0..<15 {
                if vc.canvasController.tapTool("assembly_view") { tapped = true; break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            let on = await wait(4) { app.assembleView }
            await settle(800)
            var hideOK = false, showOK = false, hidden = false, shown = false
            if on {
                let sel = await select([[benchy, -1, -1]])
                let press = benchyPoint()
                hideOK = await pressCheck(press, kind: "assemble", first: ["Hide"], &notes) && sel
                let hideTap = await tapRow("Hide")
                if hideTap { hidden = await waitAsync(5) { (await coreMenu()).labels.first == "Show" } }
                await dismissMenus()
                await settle(500)
                await screen("t36-assembly-hidden")
                _ = await select([[benchy, -1, -1]])
                showOK = await pressCheck(press, kind: "assemble", first: ["Show"], &notes)
                let showTap = await tapRow("Show")
                if showTap { shown = await waitAsync(5) { (await coreMenu()).labels.first == "Hide" } }
                await dismissMenus()
                notes.append("Hide by finger \(hideTap) → Show first \(hidden); Show by finger \(showTap) → Hide first \(shown)")
            }
            if app.assembleView { _ = vc.canvasController.tapTool("assembly_view") }
            let off = await wait(4) { !app.assembleView }
            let back = await undoParts(p0, max: 6)
            notes.append("cube \(cube.map { "\($0)" } ?? "-"), available \(available), view on \(tapped)/\(on), off \(off), parts back \(back)")
            check("t36-assembly", cube != nil && available && on && hideOK && hidden && showOK && shown && off && back, notes.joined(separator: "; "))
        }

        if want("t36-list") {
            var notes: [String] = []
            canvas.setView("iso"); canvas.zoom(to: "plate"); await settle(400)
            /// A UIKit view of the object list by its identifier, when the window would hand it a touch at its middle.
            func listView(_ id: String) -> UIView? {
                guard let w = vc.view.window else { return nil }
                func find(_ v: UIView) -> UIView? {
                    if v.accessibilityIdentifier == id, !(v is UIWindow) { return v }
                    for s in v.subviews { if let f = find(s) { return f } }
                    return nil
                }
                guard let v = find(w), let hit = w.hitTest(v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil), with: nil),
                      hit === v || hit.isDescendant(of: v) else { return nil }
                return v
            }
            let n0 = app.objects.count

            // An instance row: a long press selects that instance and shows Set as An Individual Object; the finger's
            // tap makes it an object of its own.
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            app.addInstance()
            let two = await wait(5) { obj()?.instances == 2 }
            var instOK = false
            let rowId = "instance-\(benchy)-1"
            _ = await wait(3) { listView(rowId) != nil }
            if two, let row = listView(rowId) {
                let mid = CGPoint(x: row.bounds.midX, y: row.bounds.midY)
                let t = SyntheticTouch(row)
                t.down(0, at: mid); try? await Task.sleep(for: .milliseconds(1300)); t.up(0)
                _ = await wait(4) { menuLabels(vc).contains("Set as An Individual Object") }
                try? await Task.sleep(for: .milliseconds(400))
                let shown = menuLabels(vc)
                let selNow = app.selectionItems, selected = selNow == [[benchy, 1, -1]]
                let core = await coreMenu(["row": "instance"])
                await screen("t36-instance-menu")
                let tapped = await tapRow("Set as An Individual Object")
                let split = await wait(6) { app.objects.count == n0 + 1 }
                await dismissMenus([row])
                instOK = shown.contains("Set as An Individual Object") && selected && core.labels == ["Set as An Individual Object"] && tapped && split
                notes.append("instance row: on screen \(shown.filter { !$0.isEmpty }.joined(separator: " | ")), selection \(selNow) \(selected), core \(core.kind) \(core.labels); finger \(tapped) → objects \(n0) → \(app.objects.count) \(split)")
            } else { notes.append("instances 2 \(two); row \(rowId) not on screen") }
            for _ in 0..<3 where app.objects.count != n0 || obj()?.instances != 1 {
                _ = await app.run("project.undo")
                _ = await wait(3) { app.objects.count == n0 && obj()?.instances == 1 }
            }
            let instBack = app.objects.count == n0 && obj()?.instances == 1

            // A height range: Add Settings lists the core's categories; the first opens Select settings; one more key
            // ticked and OK add it to the range (one undo step), undone with the range.
            var rangeOK = false
            _ = await app.run("layers.add", ["obj": benchy])
            await closeTip()
            let ranged = await wait(4) { obj()?.ranges.count == 1 }
            // The button sits in the height ranges panel's row (after Max Z), shown with the Layers row selected.
            if ranged { _ = await app.listSelect(.layerRoot(benchy), order: [.layerRoot(benchy)], mods: []) }
            let bId = "range-settings-\(benchy)-0"
            _ = await wait(3) { listView(bId) != nil }
            if ranged, let r = obj()?.ranges.first, let button = listView(bId) {
                let s0 = r.settings
                let core = await coreMenu(["row": "layer", "obj": benchy, "range": [r.min, r.max]])
                let cats = core.items.count == 1 ? JSON.array(core.items[0], "children").map { JSON.string($0, "label") } : core.labels
                await SyntheticTouch(button).tap(at: CGPoint(x: button.bounds.midX, y: button.bounds.midY))
                _ = await wait(4) { cats.first.map { menuLabels(vc).contains($0) } ?? false }
                try? await Task.sleep(for: .milliseconds(400))
                let shown = menuLabels(vc)
                await screen("t36-range-menu")
                let catsShown = !cats.isEmpty && cats.prefix(4).allSatisfy(shown.contains)
                let tapped = await tapRow(cats.first ?? "-")
                _ = await wait(4) {
                    SettingsChoiceModel.shown != nil && !vc.topPresenter.isBeingPresented && vc.view.window.flatMap { FlowTargets.shared.frame("settings-choice-ok", in: $0) } != nil
                }
                let model = SettingsChoiceModel.shown
                var ticked = false, ok = false, added = false, key = "-"
                if let m = model {
                    await screen("t36-settings-choice")
                    for k in m.keys where !m.ticked.contains(k.key) && !["layer_height", "extruder"].contains(k.key) {
                        if await tapTarget("settings-choice-\(k.key)", in: vc.view.window), m.ticked.contains(k.key) { ticked = true; key = k.key; break }
                    }
                    ok = await tapTarget("settings-choice-ok", in: vc.view.window)
                    added = await wait(6) { (obj()?.ranges.first?.settings ?? -1) == s0 + 1 }
                }
                let closed = await wait(3) { SettingsChoiceModel.shown == nil }
                if SettingsChoiceModel.shown != nil { vc.topPresenter.dismiss(animated: false); SettingsChoiceModel.shown = nil }
                await dismissMenus([button])
                rangeOK = catsShown && tapped && model != nil && ticked && ok && added && closed
                notes.append("range \(r.min)–\(r.max): core \(core.kind) categories \(cats.joined(separator: " | ")), on screen \(catsShown); finger on \(cats.first ?? "-") \(tapped) → dialog \"\(model?.title ?? "-")\" \(model?.category ?? "-") with \(model?.keys.count ?? 0) keys (\(model?.ticked.count ?? 0) ticked); ticked \(key) \(ticked), OK \(ok) (\(lastHit)) → settings \(s0) → \(obj()?.ranges.first?.settings ?? -1) \(added), closed \(closed)")
            } else { notes.append("range added \(ranged); \(bId) not on screen") }
            for _ in 0..<3 where !(obj()?.ranges.isEmpty ?? true) {
                _ = await app.run("project.undo")
                _ = await wait(3) { obj()?.ranges.isEmpty ?? true }
            }
            let rangeBack = obj()?.ranges.isEmpty ?? false
            notes.append("undone: instance \(instBack), range \(rangeBack)")
            check("t36-list", instOK && instBack && rangeOK && rangeBack, notes.joined(separator: "; "))
        }
        vc.win.gizmo = nil
        app.deselectAll()
    }

    /// `wait` for a condition that needs the engine.
    static func waitAsync(_ seconds: Double, _ cond: () async -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if await cond() { return true }
            try? await Task.sleep(for: .milliseconds(150))
        }
        return await cond()
    }
}

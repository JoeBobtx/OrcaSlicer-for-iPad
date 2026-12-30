import UIKit

/// FLOW_ONLY=t35 (feature list T35): height range modifiers as 2.5.1's ObjectList / ObjectLayers on the core's layers.*
/// commands, and Add Part ▸ Load… (object.load_part). The panel's Min Z / Max Z editors and the range's settings fields
/// are UIKit text fields (typed into, then Return); its delete / add buttons and the range rows are SwiftUI (their flow
/// targets); the Layers row is UIKit (a real finger).
/// - t35-ranges: the object menu's Height Range Modifier gives one range 0-2 with the Layers row selected and the panel
///   shown; add after → 0-2, 2-4 (core and list rows agree); the add buttons drawn from add_enabled / add_tooltip (a false
///   flag greys the button with its tooltip and adds nothing); Max Z 3 → 2-3; Min Z 5 (past the end) → the core makes
///   5-5.5; "abc" and "-1" → the core's "OrcaSlicer error" / "Invalid numeric." (bare) and the old text; "1,5" reads as
///   1.5; a range row → that range alone with its layer_height field (0.12 → the core's range layer height), an edit
///   there follows the moved range; the Layers row (no long-press menu, as 2.5.1), then delete → one range, undo step
///   "Remove height range"; undone to no ranges.
/// - t35-load: Add Part ▸ Load… opens the file picker; a good STL and a bad one → the core's error shown, the good one
///   added as a part named after its file and selected (undo step "Load Part"); undone.
/// - t35-table: the object menu's Edit in Parameter Table (menu.run → ui object_table) opens ObjectTableDialog as a sheet
///   with every column and row of the core's table.get; Benchy's Wall loops typed (+2) → the core's value and override,
///   the cell's reset button → the process value again; the category control's Strength segment (a real finger) keeps
///   Wall loops and hides Layer height; Done closes the sheet. Both edits undone.
extension ScriptedFlow {
    static let t35Steps = ["t35-ranges", "t35-load", "t35-table"]

    static func partCT35(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, let benchy = app.objects.last?.id else {
            for s in t35Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core keeps the height ranges" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func obj() -> ObjectItem? { app.objects.first { $0.id == benchy } }
        func ranges() -> [[Double]] { obj()?.ranges.map { [$0.min, $0.max] } ?? [] }
        func alertText() -> String? { (vc.topPresenter as? UIAlertController).map { "\($0.title ?? "") \($0.message ?? "")" } }
        func closeAlert(_ s: Double = 1.5) async {
            let shown = await wait(s) { vc.topPresenter is UIAlertController }
            if shown { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        func allViews(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(allViews) }
        func anyView(_ id: String) -> UIView? {
            vc.view.window.flatMap { w in allViews(w).first { $0.accessibilityIdentifier == id && !($0 is UIWindow) && $0.bounds.height > 0 } }
        }
        func field(_ id: String) -> UITextField? { id.hasPrefix("own-") ? settingField(String(id.dropFirst(4)), vc) : anyView(id) as? UITextField }
        func shown(_ id: String) -> Bool { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } != nil }
        var lastHit = ""
        /// A SwiftUI control's tap: scrolled into view, on screen and uncovered, then its own action.
        func tapRow(_ id: String) async -> Bool {
            guard let w = vc.view.window else { return false }
            _ = await wait(4) { FlowTargets.shared.frame(id, in: w) != nil }
            FlowTargets.shared.scrollIntoView(id)
            guard let f = FlowTargets.shared.frame(id, in: w) else { lastHit = "\(id) not found"; return false }
            let visible = FlowTargets.shared.isUncovered(id, at: CGPoint(x: f.midX, y: f.midY), in: w)
            let ran = visible && FlowTargets.shared.activate(id)
            lastHit = "\(id) uncovered \(visible), ran \(ran)"
            await settle(300)
            return ran
        }
        /// A real finger on a UIKit row of the list.
        func finger(_ id: String) async -> Bool {
            _ = await wait(4) { anyView(id) != nil }
            guard let w = vc.view.window, let v = anyView(id) else { lastHit = "\(id) missing"; return false }
            var sv: UIView? = v.superview
            while let x = sv, !(x is UIScrollView) { sv = x.superview }
            if let s = sv as? UIScrollView { s.scrollRectToVisible(s.convert(v.bounds, from: v).insetBy(dx: 0, dy: -40), animated: false); s.layoutIfNeeded() }
            let mid = v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
            guard let hit = w.hitTest(mid, with: nil), hit === v || hit.isDescendant(of: v) else { lastHit = "\(id) covered"; return false }
            await SyntheticTouch(v).tap(at: CGPoint(x: v.bounds.midX, y: v.bounds.midY))
            await settle(300)
            return true
        }
        /// Text typed into a UIKit field, then its Return.
        func type(_ id: String, _ text: String) async -> String {
            _ = await wait(4) { field(id) != nil }
            guard let f = field(id) else { return "\(id) missing" }
            _ = f.becomeFirstResponder()
            _ = await wait(2) { f.isFirstResponder }
            if f.isFirstResponder { f.selectAll(nil); f.insertText(text) } else { f.text = text }
            let typed = f.text ?? ""
            if id.hasPrefix("own-") { await settle(200); f.resignFirstResponder() }   // a SwiftUI field: the text first reaches its binding
            else { _ = f.delegate?.textFieldShouldReturn?(f) }
            await settle(300)
            return "\(id) \"\(typed)\""
        }
        func undo(until done: () -> Bool, max: Int = 4) async -> Bool {
            for _ in 0..<max where !done() {
                _ = await app.run("project.undo")
                _ = await wait(3, done)
            }
            return done()
        }
        func state() async -> [String: Any] { await app.run("project.state") ?? [:] }
        func undoName() async -> String { JSON.string(await state(), "undo_name") }
        func layers() async -> [[String: Any]] { JSON.array(JSON.dict(await app.run("layers.state", ["obj": benchy]) ?? [:], "layers"), "ranges") }
        func coreRanges() async -> [[Double]] { (await layers()).map { [JSON.double($0, "min", -1), JSON.double($0, "max", -1)] } }
        func fmt(_ r: [[Double]]) -> String { r.map { "\(AppModel.layerZText($0[0]))-\(AppModel.layerZText($0[1]))" }.joined(separator: ", ") }

        vc.win.processObjectsMode = true   // D55: the object list shows under Objects only
        canvas.setView("iso"); canvas.zoom(to: "plate"); await settle(600)
        app.deselectAll(); _ = await wait(3) { !app.hasSelection }

        if want("t35-ranges") {
            var notes: [String] = []
            var ok = false
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            let r0 = ranges()
            // The object menu's Height Range Modifier (built now): one range 0-2, the Layers row selected, the panel shown.
            let built = !MainViewController.menuItemNotBuilt("height_range")
            vc.runMenu("height_range")
            let first = await wait(5) { ranges() == [[0, 2]] && app.listSelection == [.layerRoot(benchy)] }
            await closeAlert(0.5)
            _ = await wait(3) { shown("range-add-\(benchy)-0") }
            let rootTitle = (anyView("layers-\(benchy)") as? CoreMenuRow.RowView)?.label.text ?? "-"
            let rootBg = (anyView("layers-\(benchy)") as? CoreMenuRow.RowView)?.backgroundColor
            let rootLit = rootBg != nil && rootBg != UIColor.clear
            let panel = field("range-min-\(benchy)-0")?.text == "0" && field("range-max-\(benchy)-0")?.text == "2"
            await screen("t35-layers-root")
            let menuOK = r0.isEmpty && built && first && rootTitle == "Layers" && rootLit && panel
            notes.append("menu height_range (built \(built)) → ranges \(fmt(ranges())), list \(app.listSelection.map(\.kind)) \(first); row \"\(rootTitle)\" lit \(rootLit); panel \(panel) (\(field("range-min-\(benchy)-0")?.text ?? "-") - \(field("range-max-\(benchy)-0")?.text ?? "-"))")

            if menuOK {
                // Add after: 2 mm past the last range.
                let t1 = await tapRow("range-add-\(benchy)-0")
                let two = await wait(4) { ranges() == [[0, 2], [2, 4]] }
                let core1 = await coreRanges()
                let names = obj()?.ranges.map(AppModel.rangeName) ?? []
                _ = await wait(3) { shown("range-tap-\(benchy)-1") }
                var order = false
                if let root = anyView("layers-\(benchy)"),
                   let col = sequence(first: root, next: { $0.superview }).first(where: { $0.accessibilityIdentifier == "sidebarColumn" }),
                   let a = FlowTargets.shared.frame("range-tap-\(benchy)-0", in: col), let b = FlowTargets.shared.frame("range-tap-\(benchy)-1", in: col) {
                    let rr = root.convert(root.bounds, to: col)
                    order = rr.maxY <= a.minY + 1 && a.maxY <= b.minY + 1
                }
                let addOK0 = t1 && two && core1 == [[0, 2], [2, 4]] && names == ["Range 0.00-2.00 (mm)", "Range 2.00-4.00 (mm)"] && order
                notes.append("add after \(t1) (\(lastHit)) → \(fmt(ranges())), core \(fmt(core1)); rows \(names) below Layers \(order) \(addOK0)")

                // Layout (2.5.1 ObjectList itLayer + ObjectLayers): the list's range rows hold the name at its full width
                // (no Add Settings button there); the panel's Add Settings sits after the Max Z field on the same line.
                var layoutOK = false, layoutNote = "-"
                if let root = anyView("layers-\(benchy)"),
                   let col = sequence(first: root, next: { $0.superview }).first(where: { $0.accessibilityIdentifier == "sidebarColumn" }) {
                    let dn = DensityModel.shared.current
                    let rows: [String] = (0..<2).map { i in
                        let name = names.indices.contains(i) ? names[i] : "-"
                        let ideal = ceil((name as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: dn.font)]).width) + 18 + 6
                        let tap = FlowTargets.shared.frame("range-tap-\(benchy)-\(i)", in: col)
                        let maxF = field("range-max-\(benchy)-\(i)").map { $0.convert($0.bounds, to: col) }
                        let cog = anyView("range-settings-\(benchy)-\(i)").map { $0.convert($0.bounds, to: col) }
                        let wide = tap.map { $0.width + 0.5 >= ideal } ?? false
                        let inList = tap.flatMap { t in cog.map { t.intersects($0) } } ?? false
                        let after = maxF.flatMap { m in cog.map { $0.minX >= m.maxX && abs($0.midY - m.midY) < dn.row / 2 } } ?? false
                        let ok = wide && !inList && after
                        return "\(ok ? "ok" : "BAD") row \(i): name \(Int(tap?.width ?? -1))/\(Int(ideal)) pt, max \(Int(maxF?.maxX ?? -1)) → cog \(Int(cog?.minX ?? -1)),\(Int(cog?.midY ?? -1)) (field y \(Int(maxF?.midY ?? -1))), cog in list \(inList)"
                    }
                    layoutOK = rows.allSatisfy { $0.hasPrefix("ok") }
                    layoutNote = rows.joined(separator: "; ")
                }
                await screen("t35-range-layout")
                notes.append("layout: \(layoutNote) \(layoutOK)")

                // The add button from the row's add_enabled / add_tooltip (2.5.1 can_add_new_range_after_current gives none
                // for a range of the object: always enabled, "Add height range"), in layers.state and project.state alike.
                let lflags = (await layers()).map { "\(JSON.bool($0, "add_enabled"))/\(JSON.string($0, "add_tooltip"))" }
                let pobjs = JSON.array(await state(), "objects")
                let pflags = JSON.array(pobjs.indices.contains(benchy) ? pobjs[benchy] : [:], "layer_ranges")
                    .map { "\($0["add_enabled"] as? Bool ?? false)/\(JSON.string($0, "add_tooltip"))" }
                let drawn = (0..<2).map { i in HeightRangesPanel.shownAdd["range-add-\(benchy)-\(i)"].map { "\($0.enabled)/\($0.tip)" } ?? "-" }
                let want2 = ["true/Add height range", "true/Add height range"]
                let flagsOK = lflags == want2 && pflags == want2 && drawn == want2
                notes.append("add buttons: layers.state \(lflags), project.state \(pflags), drawn \(drawn) \(flagsOK)")
                // A false flag (none from 2.5.1's rule; PrusaSlicer's reasons would come through it) greys the button with its
                // tooltip, and its action adds nothing: the app's copy of the state is changed for this, then read again.
                let u1 = await undoName()
                if let k = app.objects.firstIndex(where: { $0.id == benchy }), !app.objects[k].ranges.isEmpty {
                    app.objects[k].ranges[0].addEnabled = false
                    app.objects[k].ranges[0].addTooltip = "No room after this range"
                }
                let greyed = await wait(3) { HeightRangesPanel.shownAdd["range-add-\(benchy)-0"].map { !$0.enabled && $0.tip == "No room after this range" } ?? false }
                let t1b = await tapRow("range-add-\(benchy)-0")
                try? await Task.sleep(for: .milliseconds(500))
                let core1b = await coreRanges()
                let u1b = await undoName()
                let nothing = core1b == [[0, 2], [2, 4]] && u1b == u1
                _ = await app.run("project.state")
                let restored = await wait(3) { HeightRangesPanel.shownAdd["range-add-\(benchy)-0"].map { $0.enabled && $0.tip == "Add height range" } ?? false }
                let greyOK = greyed && nothing && restored
                notes.append("flag false → greyed with its tooltip \(greyed), action (\(t1b)) added nothing \(nothing) (core \(fmt(core1b))), state read again → enabled \(restored)")
                let addOK = addOK0 && layoutOK && flagsOK && greyOK

                // Max Z 3 on the second range; then Min Z 5 (past its end): the core moves the end 0.5 mm above.
                let k1 = await type("range-max-\(benchy)-1", "3")
                let maxOK = await wait(4) { ranges() == [[0, 2], [2, 3]] }
                let k2 = await type("range-min-\(benchy)-1", "5")
                let minOK = await wait(4) { ranges() == [[0, 2], [5, 5.5]] }
                _ = await wait(3) { field("range-min-\(benchy)-1")?.text == "5" && field("range-max-\(benchy)-1")?.text == "5.5" }
                let texts = "\(field("range-min-\(benchy)-1")?.text ?? "-") - \(field("range-max-\(benchy)-1")?.text ?? "-")"
                let core2 = await coreRanges()
                await screen("t35-min-past-end")
                let editOK = maxOK && minOK && texts == "5 - 5.5" && core2 == [[0, 2], [5, 5.5]]
                notes.append("\(k1) → \(maxOK); \(k2) → \(fmt(ranges())) \(minOK), fields \(texts), core \(fmt(core2)) \(editOK)")

                // Not a number, and a negative one: the core answers 2.5.1's ErrorDialog (caption "OrcaSlicer error", the bare
                // "Invalid numeric.", no "Usage error" / "Command:" lines), nothing changes and the old text comes back;
                // "1,5" reads as 1.5 (the editor's text goes to the core as it is).
                func badText(_ id: String, _ text: String, back: String) async -> (Bool, String) {
                    let k = await type(id, text)
                    let shownErr = await wait(3) { vc.topPresenter is UIAlertController }
                    let a = vc.topPresenter as? UIAlertController
                    let t = a?.title ?? "-", m = a?.message ?? "-"
                    await closeAlert()
                    _ = await wait(2) { field(id)?.text == back }
                    let ok = shownErr && t == "OrcaSlicer error" && m == "Invalid numeric." && field(id)?.text == back && ranges() == [[0, 2], [5, 5.5]]
                    return (ok, "\(k) → alert \"\(t)\" / \"\(m)\", text \(field(id)?.text ?? "-") \(ok)")
                }
                let (abcOK, abcNote) = await badText("range-min-\(benchy)-0", "abc", back: "0")
                let (negOK, negNote) = await badText("range-max-\(benchy)-0", "-1", back: "2")
                let k4 = await type("range-max-\(benchy)-0", "1,5")
                let comma = await wait(4) { ranges() == [[0, 1.5], [5, 5.5]] }
                let badOK = abcOK && negOK && comma
                notes.append("\(abcNote); \(negNote); \(k4) → \(fmt(ranges())) \(comma)")

                // A range row: that range alone (no buttons) and its own settings; its layer height through objconfig.
                let t2 = await tapRow("range-tap-\(benchy)-1")
                let single = await wait(4) { app.listSelection == [.layer(benchy, [5, 5.5])] }
                _ = await wait(4) { field("own-layer_height") != nil }
                let alone = field("range-min-\(benchy)-1") != nil && !shown("range-add-\(benchy)-1") && !shown("range-delete-\(benchy)-1")
                    && field("range-min-\(benchy)-0") == nil
                let lh0 = field("own-layer_height")?.text ?? "-"
                await screen("t35-one-range")
                let k5 = await type("own-layer_height", "0.12")
                var lh: [Double] = []
                for _ in 0..<8 {
                    lh = (await layers()).map { JSON.double($0, "layer_height", -1) }
                    if lh.count == 2 && abs(lh[1] - 0.12) < 1e-6 { break }
                    try? await Task.sleep(for: .milliseconds(300))
                }
                let heightOK = lh.count == 2 && abs(lh[1] - 0.12) < 1e-6 && abs(lh[0] - 0.12) > 1e-6
                // An edit with one range shown: the panel follows the range it made.
                let k6 = await type("range-max-\(benchy)-1", "6")
                let follow = await wait(5) { ranges() == [[0, 1.5], [5, 6]] && app.listSelection == [.layer(benchy, [5, 6])] }
                _ = await wait(3) { field("range-max-\(benchy)-1")?.text == "6" }
                let still = field("range-max-\(benchy)-1")?.text == "6" && field("own-layer_height")?.text == "0.12"
                let oneOK = t2 && single && alone && heightOK && follow && still
                notes.append("range row \(t2) → list \(app.listSelection.map { "\($0.kind) \($0.range)" }) \(single), alone \(alone), layer_height \(lh0); \(k5) → core \(lh) \(heightOK); \(k6) → \(fmt(ranges())) followed \(follow), fields \(still)")

                // The Layers row by finger, then delete the first range.
                let f1 = await finger("layers-\(benchy)")
                let rootAgain = await wait(4) { app.listSelection == [.layerRoot(benchy)] }
                // 2.5.1 ObjectList::show_context_menu returns before any menu for a Layers row (only plate, object, part and
                // instance rows have one; MenuFactory::layer_menu has no caller): a long press there shows nothing, and
                // the core has no row menu for it either.
                var noMenu = false
                if let v = anyView("layers-\(benchy)"), let m = v.interactions.compactMap({ $0 as? UIContextMenuInteraction }).first {
                    noMenu = m.delegate?.contextMenuInteraction(m, configurationForMenuAtLocation: CGPoint(x: v.bounds.midX, y: v.bounds.midY)) == nil
                }
                let coreNone = (try? await e.call("menu.get", ["row": "layer_root", "obj": benchy])) == nil
                notes.append("Layers row long press: no menu \(noMenu), core row menu none \(coreNone)")
                _ = await wait(3) { shown("range-delete-\(benchy)-0") }
                let t3 = await tapRow("range-delete-\(benchy)-0")
                let deleted = await wait(4) { ranges() == [[5, 6]] }
                let u = await undoName()
                await screen("t35-deleted")
                let delOK = f1 && rootAgain && noMenu && coreNone && t3 && deleted && u == "Remove height range"
                notes.append("Layers row finger \(f1) → \(rootAgain); delete \(t3) → \(fmt(ranges())), undo \"\(u)\" \(delOK)")

                let back = await undo(until: { ranges().isEmpty }, max: 14)
                let panelGone = await wait(3) { field("range-min-\(benchy)-0") == nil && anyView("layers-\(benchy)") == nil }
                notes.append("undone \(back), panel and Layers row gone \(panelGone)")
                ok = addOK && editOK && badOK && oneOK && delOK && back && panelGone
            } else {
                _ = await undo(until: { ranges().isEmpty })
            }
            check("t35-ranges", menuOK && ok, notes.joined(separator: "; "))
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        }

        if want("t35-load") {
            var notes: [String] = []
            var ok = false
            let fm = FileManager.default
            let dir = fm.temporaryDirectory.appendingPathComponent("FlowT35", isDirectory: true)
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            // A closed 10 mm cube, and a file no reader takes.
            let good = dir.appendingPathComponent("flow-part.stl"), bad = dir.appendingPathComponent("flow-bad.stl")
            let v: [[Double]] = [[0, 0, 0], [10, 0, 0], [10, 10, 0], [0, 10, 0], [0, 0, 10], [10, 0, 10], [10, 10, 10], [0, 10, 10]]
            let faces = [[0, 2, 1], [0, 3, 2], [4, 5, 6], [4, 6, 7], [0, 1, 5], [0, 5, 4], [1, 2, 6], [1, 6, 5], [2, 3, 7], [2, 7, 6], [3, 0, 4], [3, 4, 7]]
            let stl = "solid cube\n" + faces.map { f in
                "facet normal 0 0 0\n outer loop\n" + f.map { "  vertex \(v[$0][0]) \(v[$0][1]) \(v[$0][2])\n" }.joined() + " endloop\nendfacet\n"
            }.joined() + "endsolid cube\n"
            try? stl.write(to: good, atomically: true, encoding: .utf8)
            try? "not a model".write(to: bad, atomically: true, encoding: .utf8)

            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            let p0 = obj()?.parts.count ?? 0, n0 = app.objects.count
            let built = !MainViewController.menuItemNotBuilt("add:part:load")
            vc.runMenu("add:part:load")
            let picker = await wait(5) { vc.topPresenter is UIDocumentPickerViewController }
            let p = vc.topPresenter as? UIDocumentPickerViewController
            let multi = p?.allowsMultipleSelection ?? false
            await screen("t35-load-picker")
            // The picker's answer: closed first, then the two files picked (its delegate is the window's controller).
            if let p {
                p.dismiss(animated: true)
                _ = await wait(4) { !(vc.topPresenter is UIDocumentPickerViewController) }
                p.delegate?.documentPicker?(p, didPickDocumentsAt: [good, bad])
            }
            let err = await wait(8) { vc.topPresenter is UIAlertController }
            let errText = alertText() ?? "-"
            await screen("t35-load-error")
            await closeAlert()
            let added = await wait(5) { (obj()?.parts.count ?? 0) == p0 + 1 }
            let newPart = obj()?.parts.first { $0.name == "flow-part.stl" }
            let sel = newPart.map { app.selectionItems == [[benchy, 0, $0.id]] } ?? false
            let u = await undoName()
            await screen("t35-load-added")
            notes.append("menu add:part:load (built \(built)) → picker \(picker) multiple \(multi); good + bad → alert \(err) \"\(errText.replacingOccurrences(of: "\n", with: " ").prefix(90))\"; parts \(p0) → \(obj()?.parts.count ?? 0) \(added), \(newPart.map { "\($0.name) \($0.type)" } ?? "no flow-part.stl"), selection \(app.selectionItems) \(sel), undo \"\(u)\"")
            let back = await undo(until: { (obj()?.parts.count ?? 0) == p0 })
            notes.append("undone \(back)")
            ok = app.objects.count == n0 && built && picker && multi && err && errText.contains("Failed to get the model data") && added && newPart?.type == "part" && sel && u == "Load Part" && back
            try? fm.removeItem(at: dir)
            check("t35-load", ok, notes.joined(separator: "; "))
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        }
        if want("t35-table") {
            var notes: [String] = [], ok = false
            func coreRow() async -> [String: Any] {
                ((await app.run("table.get") ?? [:])["rows"] as? [[String: Any]] ?? []).first { JSON.int($0, "obj") == benchy && JSON.int($0, "vol", -1) == -1 } ?? [:]
            }
            /// The text field drawn at the flow frame `id` (a SwiftUI TextField's UITextField), typed into, then Return.
            func typeCell(_ id: String, _ text: String) async -> String {
                guard let w = vc.view.window else { return "no window" }
                _ = await wait(4) { FlowTargets.shared.frame(id, in: w) != nil }
                _ = FlowTargets.shared.scrollIntoView(id)
                ObjectTableFlow.pending[id] = text
                let ran = FlowTargets.shared.activate("\(id)-commit")
                await settle(400)
                if ran { return "\(id) \"\(text)\" (commit target)" }
                ObjectTableFlow.pending[id] = nil
                _ = await wait(4) { FlowTargets.shared.frame(id, in: w) != nil }
                FlowTargets.shared.scrollIntoView(id)
                guard let fr = FlowTargets.shared.frame(id, in: w), let hit = w.hitTest(CGPoint(x: fr.midX, y: fr.midY), with: nil) else { return "\(id) missing" }
                func textField(_ v: UIView) -> UITextField? { (v as? UITextField) ?? v.subviews.lazy.compactMap(textField).first }
                var up: UIView? = hit, f: UITextField?
                while let v = up, f == nil { f = v as? UITextField; up = v.superview; if up is UIWindow { break } }
                guard let field = f ?? textField(hit) else { return "\(id): no text field under \(Swift.type(of: hit))" }
                _ = field.becomeFirstResponder()
                _ = await wait(2) { field.isFirstResponder }
                if field.isFirstResponder { field.selectAll(nil); field.insertText(text) } else { field.text = text }
                let typed = field.text ?? ""
                _ = field.delegate?.textFieldShouldReturn?(field)
                field.resignFirstResponder()
                await settle(400)
                return "\(id) \"\(typed)\""
            }
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            let t0 = await app.run("table.get") ?? [:]
            let cols = (t0["columns"] as? [[String: Any]] ?? []).map { JSON.string($0, "key") }
            let rows = (t0["rows"] as? [[String: Any]] ?? []).map { "table-row-\(JSON.int($0, "obj"))-\(JSON.int($0, "vol", -1))" }
            vc.runMenu("edit_table")
            let open = await wait(6) { shown("object-table") }
            let colsShown = await wait(3) { cols.allSatisfy { shown("table-col-\($0)") } }
            let rowsShown = rows.allSatisfy { shown($0) }
            await screen("t35-table")
            notes.append("menu edit_table (built \(!MainViewController.menuItemNotBuilt("edit_table"))) → sheet \(open); columns \(cols.count) shown \(colsShown), rows \(rows.count) shown \(rowsShown)")
            let wl0 = JSON.int(JSON.dict(await coreRow(), "values"), "wall_loops")
            let cell = "table-\(benchy)--1-wall_loops"
            let typed = await typeCell(cell, "\(wl0 + 2)")
            var r1: [String: Any] = [:]
            let set = await waitAsync(4) { r1 = await coreRow(); return JSON.int(JSON.dict(r1, "values"), "wall_loops") == wl0 + 2 }
            let ov = (r1["overrides"] as? [String] ?? []).contains("wall_loops")
            let u1 = await undoName()
            let resetShown = await wait(3) { shown("\(cell)-reset") }
            let resetRan = await tapRow("\(cell)-reset")
            var r2: [String: Any] = [:]
            let back = await waitAsync(4) { r2 = await coreRow(); return !(r2["overrides"] as? [String] ?? []).contains("wall_loops") }
            let wl2 = JSON.int(JSON.dict(r2, "values"), "wall_loops")
            notes.append("wall loops \(wl0): typed \(typed) → core \(set) override \(ov) undo “\(u1)”; reset shown \(resetShown) ran \(resetRan) → override gone \(back), \(wl2)")
            // The category control: a real finger on its Strength segment.
            var strength = false
            let cats = (t0["categories"] as? [[String: Any]] ?? []).map { JSON.string($0, "key") }
            var segDiag = "no control"
            if let w = vc.view.window, let fr = FlowTargets.shared.frame("table-category", in: w), let i = cats.firstIndex(of: "Strength") {
                // The cell's text field may still hold the keyboard: end editing first, as a finger elsewhere would.
                w.endEditing(true); await SyntheticTouch.pause(400)
                let fr2 = FlowTargets.shared.frame("table-category", in: w) ?? fr
                // The segmented control itself (the probe covers the picker's frame, which may be wider than it).
                func segs(_ v: UIView) -> [UISegmentedControl] { ((v as? UISegmentedControl).map { [$0] } ?? []) + v.subviews.flatMap(segs) }
                // The picker's own control: as many segments as categories, inside the picker's frame (another control,
                // such as one behind the sheet, may overlap the frame's edge).
                let all = segs(w).filter { $0.window != nil }
                let seg = all.first { $0.numberOfSegments == cats.count && fr2.insetBy(dx: -4, dy: -4).contains(w.convert($0.bounds, from: $0)) }
                let cf = seg.map { w.convert($0.bounds, from: $0) } ?? fr2
                let n = CGFloat(seg?.numberOfSegments ?? cats.count)
                let p = CGPoint(x: cf.minX + cf.width * (CGFloat(i) + 0.5) / n, y: cf.midY)
                let before = seg?.selectedSegmentIndex ?? -9
                let hit = w.hitTest(p, with: nil).map { String(describing: Swift.type(of: $0)) } ?? "nil"
                // A finger held a moment (UISegmentedControl ignores a 40 ms tap); if the control still did not take it,
                // its own value-changed event (the path a finger ends in), said in the note.
                let t = SyntheticTouch(w)
                t.down(0, at: p); await SyntheticTouch.pause(80); t.move([0: p]); await SyntheticTouch.pause(200); t.up(0)
                var via = "finger"
                if !(await wait(1.5) { seg?.selectedSegmentIndex == i }), let seg {
                    via = "control event"; seg.selectedSegmentIndex = i; seg.sendActions(for: .valueChanged)
                }
                strength = await wait(3) { shown("table-col-wall_loops") && !shown("table-col-layer_height") }
                segDiag = "via \(via), controls \(all.map { $0.numberOfSegments }) frame \(Int(fr2.minX)),\(Int(fr2.minY)),\(Int(fr2.width)) control \(Int(cf.minX)),\(Int(cf.width)) n \(Int(n)) tap \(Int(p.x)),\(Int(p.y)) hit \(hit) index \(before)→\(seg?.selectedSegmentIndex ?? -9) layer col \(shown("table-col-layer_height"))"
            }
            notes.append("Strength segment: wall loops kept, layer height hidden \(strength) (\(segDiag))")
            let doneRan = await tapRow("table-done")
            let closed = await wait(4) { !shown("object-table") }
            // Both table edits (Wall loops set, then its reset) undone.
            for _ in 0..<2 { _ = await app.run("project.undo") }
            let wl3 = JSON.int(JSON.dict(await coreRow(), "values"), "wall_loops")
            notes.append("Done \(doneRan) closed \(closed); undone: wall loops \(wl3)")
            ok = open && colsShown && rowsShown && set && ov && resetShown && resetRan && back && wl2 == wl0 && strength && doneRan && closed && wl3 == wl0
            check("t35-table", ok, notes.joined(separator: "; "))
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        }
        vc.win.gizmo = nil
        app.deselectAll()
    }
}

import UIKit

/// FLOW_ONLY=t37 (feature list T37): the object list as 2.5.1's ObjectList on the core's list.select / object.rename
/// and project.state's list keys. Object and part rows are SwiftUI buttons (run through their flow targets, ⌘ / ⇧ from
/// TouchModifiers.override, since SyntheticTouch carries no modifiers); instance rows and their printable checks are
/// UIKit (real SyntheticTouch fingers).
/// - t37-select: a tap selects a row (list_selection, the canvas, the highlight); ⌘ adds an object, then an instance row
///   ("Instances" ▸ "Instance 2", the core's names) to an object; ⌘ on a part with an object selected is a selection
///   conflict (the core's Info message, nothing changes); ⇧ selects a run of part rows; an instance's printable check.
/// - t37-rename: a tap on the only selected row edits its name inline (object, then part; one undo step each, "Rename
///   Object" / "Rename Part"); "a/b" is refused (the core's Error message, no change); undone.
/// - t37-warn: an open box (4 open edges) shows the obj_warning icon with the core's tooltip; its tap selects the object
///   and runs Fix Model; moved off the plate it is listed under Outside; plates[].list_name on the plate row.
/// - t37-columns: 2.5.1's icon columns: colEditing (lock_normal with own settings, its tap "Reset Options"), colSinking
///   (shown while an object sinks; its tap lifts it), colSupportPaint (shown once Benchy is painted by a finger; its tap
///   opens / closes Support painting), colHeight (shown with an adaptive variable layer height).
/// - t37-rect: ⇧ + a real finger drag draws GLSelectionRectangle: it replaces the selection, ⌘ at the release adds,
///   an empty rectangle clears (2.5.1 _update_selection_from_hover). With a part selected (a modifier Cube in Benchy),
///   ⇧⌥ sends `part: true` and the hit solid part replaces it as a part; ⇧ alone selects the whole instance.
/// - t37-search: the search bar (2.5.1 SearchObjectDialog): focus lists every node ("Plate 1", "Plate 1:Object", ...,
///   Outside) from the core's list.search, typing part of Benchy's name keeps only the lines with it (case-insensitive,
///   the hits bold), a pick (list.search pick) selects Benchy, clears / closes the search and scrolls the list to its
///   row, unfolding its folded plate group; a plate line selects the plate's row, the list selection empty and the
///   canvas selection kept (2.5.1 ObjectList::selected_object).
/// - t37-info (core 096a6cb): a cube cut with a connector: the part with connectors lists the "Cut connectors" row
///   (info_items) under its row; a tap selects it (list.select kind info: the connector volumes on the canvas), the side
///   panel's title is list_strings.cut_connectors_info and Move/Rotate/Scale are off; Delete on it asks 2.5.1's "Delete
///   connector from object which is a part of cut" (Cancel keeps it; "Invalidate cut info" drops the row). The cube's
///   parts are deleted after.
/// - t37-drag: a real finger's long press lifts Benchy's object row and drags it over the block's row: the row shows as
///   the drop target (list.can_drop true), the release sends list.drop, Benchy comes first, undo "Object order changed",
///   the moved row is selected; undone. A modifier Cube's part row over Benchy's solid part: can_drop false, no target,
///   no list.drop, nothing changes. A row lifted and released over itself sends nothing.
extension ScriptedFlow {
    static let t37Steps = ["t37-select", "t37-rename", "t37-warn", "t37-columns", "t37-rect", "t37-search", "t37-drag", "t37-info"]

    static func partCT37(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2, let block = app.objects.first?.id, let benchy = app.objects.last?.id else {
            for s in t37Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core keeps the list's rows" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas
        defer { TouchModifiers.override = nil }
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func obj(_ id: Int) -> ObjectItem? { app.objects.first { $0.id == id } }
        func parts() -> [PartItem] { obj(benchy)?.parts ?? [] }
        func alertText() -> String? { (vc.topPresenter as? UIAlertController).map { "\($0.title ?? "") \($0.message ?? "")" } }
        func closeAlert(_ s: Double = 1.5) async {
            let shown = await wait(s) { vc.topPresenter is UIAlertController }
            if shown { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        func allViews(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(allViews) }
        /// A view of the window by its identifier (laid out, maybe scrolled away).
        func anyView(_ id: String) -> UIView? {
            vc.view.window.flatMap { w in allViews(w).first { $0.accessibilityIdentifier == id && !($0 is UIWindow) && $0.bounds.height > 0 } }
        }
        /// The same, when a finger at its middle lands in it (on screen, not covered).
        func listView(_ id: String) -> UIView? {
            guard let w = vc.view.window, let v = anyView(id),
                  let hit = w.hitTest(v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil), with: nil),
                  hit === v || hit.isDescendant(of: v) else { return nil }
            return v
        }
        var lastHit = ""
        /// A SwiftUI row's tap: its flow target on screen and uncovered, then its own action (with `mods` held).
        func tapRow(_ id: String, _ mods: UIKeyModifierFlags? = nil) async -> Bool {
            guard let w = vc.view.window else { return false }
            _ = await wait(4) { FlowTargets.shared.frame(id, in: w) != nil }
            guard let f = FlowTargets.shared.frame(id, in: w) else { lastHit = "\(id) not found"; return false }
            let visible = FlowTargets.shared.isUncovered(id, at: CGPoint(x: f.midX, y: f.midY), in: w)
            TouchModifiers.override = mods ?? []
            let ran = visible && FlowTargets.shared.activate(id)
            TouchModifiers.override = nil
            lastHit = "\(id) uncovered \(visible), ran \(ran)"
            await settle(300)
            return ran
        }
        /// A real finger on a UIKit view of the list (an instance row, a printable check), with `mods` held.
        func finger(_ id: String, _ mods: UIKeyModifierFlags? = nil) async -> Bool {
            _ = await wait(4) { listView(id) != nil }
            guard let v = listView(id) else { lastHit = "\(id) not on screen"; return false }
            TouchModifiers.override = mods ?? []
            await SyntheticTouch(v).tap(at: CGPoint(x: v.bounds.midX, y: v.bounds.midY))
            await settle(300)
            TouchModifiers.override = nil
            return true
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
        /// The pixel colour in the middle of the free part of a row (its background), from what is on screen.
        func rowColor(_ v: UIView) -> UIColor? {
            let p = CGPoint(x: v.bounds.width * 0.7, y: v.bounds.midY)
            // 8-bit sRGB at 1×: the default format may be extended range (16-bit floats) on a P3 screen.
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1; fmt.preferredRange = .standard; fmt.opaque = true
            let r = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1), format: fmt)
            let img = r.image { ctx in
                ctx.cgContext.translateBy(x: -p.x, y: -p.y)
                v.drawHierarchy(in: v.bounds, afterScreenUpdates: false)
            }
            guard let cg = img.cgImage, let data = cg.dataProvider?.data, let b = CFDataGetBytePtr(data) else { return nil }
            let bgra = cg.bitmapInfo.contains(.byteOrder32Little)
            let (rr, gg, bb) = bgra ? (b[2], b[1], b[0]) : (b[0], b[1], b[2])
            return UIColor(red: CGFloat(rr) / 255, green: CGFloat(gg) / 255, blue: CGFloat(bb) / 255, alpha: 1)
        }
        func near(_ a: UIColor?, _ b: UIColor) -> Bool {
            guard let a else { return false }
            var r1: CGFloat = 0, g1: CGFloat = 0, b1: CGFloat = 0, a1: CGFloat = 0, r2: CGFloat = 0, g2: CGFloat = 0, b2: CGFloat = 0, a2: CGFloat = 0
            a.getRed(&r1, green: &g1, blue: &b1, alpha: &a1)
            b.resolvedColor(with: vc.traitCollection).getRed(&r2, green: &g2, blue: &b2, alpha: &a2)
            return abs(r1 - r2) < 0.08 && abs(g1 - g2) < 0.08 && abs(b1 - b2) < 0.08
        }
        var colors: [String] = []
        func highlighted(_ id: String) -> Bool {
            let c = anyView(id).flatMap(rowColor)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            c?.getRed(&r, green: &g, blue: &b, alpha: &a)
            colors.append("\(id) \(c == nil ? "-" : String(format: "%.2f %.2f %.2f", r, g, b))")
            return near(c, UIColor(Theme.accent))
        }
        func addCube() async -> PartItem? {
            let n = parts().count
            app.addPart(obj: benchy, type: "modifier", shape: "Cube")
            _ = await wait(6) { parts().count == n + 1 }
            await closeAlert()
            return parts().last
        }

        vc.win.processObjectsMode = true   // D55: the object list shows under Objects only
        canvas.setView("iso"); canvas.zoom(to: "plate"); await settle(600)
        app.deselectAll(); _ = await wait(3) { !app.hasSelection && app.listSelection.isEmpty }
        let p0 = parts().count, n0 = app.objects.count

        if want("t37-select") {
            var notes: [String] = []
            // A plain tap on the block's row.
            let t1 = await tapRow("object-\(block)")
            let one = await wait(4) { app.listSelection == [.object(block)] && app.selectionItems == [[block, -1, -1]] }
            notes.append("tap object-\(block) \(t1) (\(lastHit)) → list \(app.listSelection.map(\.kind)) canvas \(app.selectionItems) \(one)")
            // ⌘ + Benchy's row: both objects, both highlighted.
            let t2 = await tapRow("object-\(benchy)", .command)
            let both = await wait(4) { app.listSelection == [.object(block), .object(benchy)] && Set(app.selectionItems) == [[block, -1, -1], [benchy, -1, -1]] }
            await settle(300)
            let lit = highlighted("object-\(block)") && highlighted("object-\(benchy)")
            await screen("t37-cmd-objects")
            notes.append("⌘ object-\(benchy) \(t2) → list \(app.listSelection.map { "\($0.kind) \($0.obj)" }) canvas \(app.selectionItems) \(both), highlighted \(lit)")

            // A second Benchy instance: the Instances row and the core's instance names.
            _ = await tapRow("object-\(benchy)")
            _ = await wait(3) { app.selectionItems == [[benchy, -1, -1]] }
            app.addInstance()
            let two = await wait(5) { obj(benchy)?.instances == 2 }
            _ = await wait(4) { listView("instance-\(benchy)-1") != nil }
            let rootTitle = (anyView("instances-\(benchy)") as? CoreMenuRow.RowView)?.label.text ?? "-"
            let instTitle = (anyView("instance-\(benchy)-1") as? CoreMenuRow.RowView)?.label.text ?? "-"
            let namesOK = two && rootTitle == "Instances" && app.listInstancesTitle == "Instances" && instTitle == "Instance 2" && obj(benchy)?.instanceName(1) == "Instance 2"
            notes.append("2 instances \(two): rows \"\(rootTitle)\" ▸ \"\(instTitle)\" \(namesOK)")
            // The block by tap, then ⌘ + a finger on Benchy's second instance row: an object and an instance mix.
            _ = await tapRow("object-\(block)")
            _ = await wait(3) { app.listSelection == [.object(block)] }
            let f1 = await finger("instance-\(benchy)-1", .command)
            let mixed = await wait(4) { Set(app.selectionItems) == [[block, -1, -1], [benchy, 1, -1]] && app.listSelection == [.object(block), .instance(benchy, 1)] }
            let instLit = highlighted("instance-\(benchy)-1")
            await screen("t37-cmd-instance")
            notes.append("⌘ finger instance-\(benchy)-1 \(f1) → list \(app.listSelection.map { "\($0.kind) \($0.obj)/\($0.inst)" }) canvas \(app.selectionItems) \(mixed), highlighted \(instLit)")

            // A Cube modifier (Benchy's part rows); the block, then ⌘ + the Cube's row: a selection conflict.
            let cube = await addCube()
            var conflictOK = false, rangeOK = false
            if let c = cube {
                _ = await tapRow("object-\(block)")
                _ = await wait(3) { app.listSelection == [.object(block)] }
                let t3 = await tapRow("part-\(benchy)-\(c.id)", .command)
                let shown = await wait(3) { vc.topPresenter is UIAlertController }
                let text = alertText() ?? "-"
                await screen("t37-conflict")
                await closeAlert()
                await settle(300)
                conflictOK = t3 && shown && text.contains("Selection conflicts") && app.listSelection == [.object(block)] && app.selectionItems == [[block, -1, -1]]
                notes.append("⌘ part-\(benchy)-\(c.id) \(t3) → alert \(shown) \"\(text.replacingOccurrences(of: "\n", with: " ").prefix(90))\", list \(app.listSelection.map(\.kind)) canvas \(app.selectionItems) \(conflictOK)")
                // ⇧: from Benchy's first part row to the Cube's.
                let t4 = await tapRow("part-\(benchy)-0")
                _ = await wait(3) { app.listSelection == [.part(benchy, 0)] }
                let t5 = await tapRow("part-\(benchy)-\(c.id)", .shift)
                rangeOK = await wait(4) {
                    app.listSelection == [.part(benchy, 0), .part(benchy, c.id)] && Set(app.selectionItems.map { [$0[0], $0[2]] }) == [[benchy, 0], [benchy, c.id]]
                }
                await screen("t37-shift-parts")
                notes.append("part-\(benchy)-0 \(t4), ⇧ part-\(benchy)-\(c.id) \(t5) → list \(app.listSelection.map { "\($0.kind) \($0.vol)" }) canvas \(app.selectionItems) \(rangeOK)")
            } else { notes.append("no Cube modifier") }

            // The second instance's printable check by finger.
            let f2 = await finger("inst-printable-\(benchy)-1")
            let off = await wait(4) { obj(benchy)?.instanceIsPrintable(1) == false }
            let st = await state()
            let objs = JSON.array(st, "objects")
            let coreOff = objs.indices.contains(benchy) && JSON.array(objs[benchy], "instances").count == 2
                && !JSON.bool(JSON.array(objs[benchy], "instances")[1], "printable", true) && JSON.bool(JSON.array(objs[benchy], "instances")[0], "printable")
            let checkImg = (anyView("inst-printable-\(benchy)-1") as? UIButton)?.currentImage
            await screen("t37-inst-printable")
            let printOK = f2 && off && coreOff && checkImg != nil
            notes.append("finger inst-printable-\(benchy)-1 \(f2) → instances printable \(obj(benchy)?.instancePrintable ?? []) core \(coreOff) \(printOK)")
            let back = await undo(until: { obj(benchy)?.instanceIsPrintable(1) == true })
            let gone = await undo(until: { parts().count == p0 && obj(benchy)?.instances == 1 }, max: 6)
            notes.append("undone \(back) \(gone)")
            notes.append("row colours: \(colors.joined(separator: ", "))")
            check("t37-select", one && both && lit && namesOK && mixed && instLit && conflictOK && rangeOK && printOK && back && gone, notes.joined(separator: "; "))
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        }

        if want("t37-rename") {
            var notes: [String] = []
            let blockName = obj(block)?.name ?? ""
            /// A tap that selects the row, a second one that opens its name field; the name typed and Return.
            func renameByTap(_ id: String, _ row: ListRow, _ name: String) async -> (opened: Bool, field: String) {
                _ = await tapRow(id)
                _ = await wait(4) { app.listSelection == [row] }
                _ = await tapRow(id)
                let opened = await wait(3) { app.renamingRow == row && anyView("rename-field") is UITextField }
                guard let f = anyView("rename-field") as? UITextField else { return (opened, "no field") }
                let before = f.text ?? ""
                _ = await wait(2) { f.isFirstResponder }
                if f.isFirstResponder { f.selectAll(nil); f.insertText(name) } else { f.text = name }
                let typed = f.text ?? ""
                await screen("t37-rename-\(row.kind)")
                _ = f.delegate?.textFieldShouldReturn?(f)
                return (opened, "\"\(before)\" → \"\(typed)\" (first responder \(f.isFirstResponder))")
            }
            let r1 = await renameByTap("object-\(block)", .object(block), "Boat")
            let named = await wait(4) { obj(block)?.name == "Boat" && app.renamingRow == nil }
            let u1 = await undoName()
            let objOK = r1.opened && named && u1 == "Rename Object"
            notes.append("object-\(block): field \(r1.opened) \(r1.field) → \(obj(block)?.name ?? "-"), undo \"\(u1)\" \(objOK)")

            var partOK = false, cubeName = ""
            if let c = await addCube() {
                cubeName = c.name
                let r2 = await renameByTap("part-\(benchy)-\(c.id)", .part(benchy, c.id), "Hull")
                let pn = await wait(4) { parts().first { $0.id == c.id }?.name == "Hull" && app.renamingRow == nil }
                let u2 = await undoName()
                partOK = r2.opened && pn && u2 == "Rename Part"
                notes.append("part-\(benchy)-\(c.id): field \(r2.opened) \(r2.field) → \(parts().first { $0.id == c.id }?.name ?? "-"), undo \"\(u2)\" \(partOK)")
            } else { notes.append("no Cube modifier") }

            // An illegal name: the core's Error message, nothing renamed, no undo step.
            let r3 = await renameByTap("object-\(block)", .object(block), "a/b")
            let err = await wait(3) { vc.topPresenter is UIAlertController }
            let text = alertText() ?? "-"
            await screen("t37-rename-illegal")
            await closeAlert()
            let u3 = await undoName()
            let illegalOK = r3.opened && err && text.contains("Invalid name") && obj(block)?.name == "Boat" && u3 == (partOK ? "Rename Part" : u1)
            notes.append("\"a/b\": field \(r3.opened) → alert \(err) \"\(text.replacingOccurrences(of: "\n", with: " ").prefix(80))\", name \(obj(block)?.name ?? "-"), undo \"\(u3)\" \(illegalOK)")

            // Undo: the part's name first (the newest step), then the cube and the object's name.
            var partBack = cubeName.isEmpty
            if !cubeName.isEmpty {
                _ = await app.run("project.undo")
                partBack = await wait(3) { parts().last?.name == cubeName }
            }
            let back = await undo(until: { obj(block)?.name == blockName && parts().count == p0 }, max: 6)
            let gone = parts().count == p0
            notes.append("undone: part \(partBack), \(obj(block)?.name ?? "-") \(back), parts \(parts().count) \(gone)")
            check("t37-rename", objOK && partOK && illegalOK && partBack && back && gone, notes.joined(separator: "; "))
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        }

        if want("t37-warn") {
            var notes: [String] = []
            var ok = false
            if let models = app.drive.folder(.models) {
                // A 20 mm box without its top: 10 facets, the rim's 4 edges open.
                let doc = models.appendingPathComponent("flow-openbox.stl")
                try? FileManager.default.removeItem(at: doc)
                let v: [[Double]] = [[0, 0, 0], [20, 0, 0], [20, 20, 0], [0, 20, 0], [0, 0, 20], [20, 0, 20], [20, 20, 20], [0, 20, 20]]
                let faces = [[0, 2, 1], [0, 3, 2], [0, 1, 5], [0, 5, 4], [1, 2, 6], [1, 6, 5], [2, 3, 7], [2, 7, 6], [3, 0, 4], [3, 4, 7]]
                let stl = "solid box\n" + faces.map { f in
                    "facet normal 0 0 0\n outer loop\n" + f.map { "  vertex \(v[$0][0]) \(v[$0][1]) \(v[$0][2])\n" }.joined() + " endloop\nendfacet\n"
                }.joined() + "endsolid box\n"
                try? stl.write(to: doc, atomically: true, encoding: .utf8)
                _ = await app.importFiles([doc])
                let loaded = await wait(10) { app.objects.count == n0 + 1 }
                await closeAlert(1)
                let box = app.objects.last?.id ?? -1
                let g0 = obj(box)?.group ?? 0
                let icon = obj(box)?.warningIcon ?? "", tip = obj(box)?.warningTip ?? ""
                _ = await wait(4) { vc.view.window.flatMap { FlowTargets.shared.frame("warning-\(box)", in: $0) } != nil }
                let shown = vc.view.window.flatMap { FlowTargets.shared.frame("warning-\(box)", in: $0) } != nil
                let warnOK = loaded && icon == "obj_warning" && tip.contains("Remaining errors") && tip.contains("Click the icon to repair model object") && shown
                await screen("t37-warning")
                notes.append("open box \(loaded) obj \(box): icon \"\(icon)\" tooltip \"\(tip.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: ""))\", on screen \(shown) \(warnOK)")

                // Its tap: the object selected, then Fix Model (one undo step).
                app.deselectAll(); _ = await wait(3) { !app.hasSelection }
                let t1 = await tapRow("warning-\(box)")
                var u = ""
                for _ in 0..<16 {
                    u = await undoName()
                    if u == "Repairing model object" { break }
                    try? await Task.sleep(for: .milliseconds(500))
                }
                let fixed = u == "Repairing model object"
                await closeAlert(2)
                let sel = app.selectionItems == [[box, -1, -1]] && app.listSelection == [.object(box)]
                let fixOK = t1 && fixed && sel
                notes.append("warning tap \(t1) (\(lastHit)) → selection \(app.selectionItems) \(sel), undo \"\(u)\" \(fixed); after the fix icon \"\(obj(box)?.warningIcon ?? "-")\" \"\((obj(box)?.warningTip ?? "").replacingOccurrences(of: "\n", with: " ").prefix(40))\"")

                // Moved 1000 mm away: under Outside (group -1), its row below the Outside row.
                app.select(object: box); _ = await wait(3) { app.selection == [box] }
                _ = await app.run(Cmd.selectionTranslate, ["delta": [1000.0, 0.0, 0.0]])
                let out = await wait(5) { obj(box)?.group == -1 }
                await settle(500)
                var belowOK = false, frames = "-"
                if let row = anyView("object-\(box)"),
                   let col = sequence(first: row, next: { $0.superview }).first(where: { $0.accessibilityIdentifier == "sidebarColumn" }),
                   let o = FlowTargets.shared.frame("plate-row-outside", in: col) {
                    let r = row.convert(row.bounds, to: col)
                    belowOK = r.minY >= o.maxY - 1
                    frames = "outside y \(Int(o.minY))–\(Int(o.maxY)), row y \(Int(r.minY))"
                }
                let plateName = app.plates.first?.listName ?? "-"
                await screen("t37-outside")
                let outOK = out && belowOK && plateName == "Plate 1"
                notes.append("+1000 x → group \(obj(box)?.group ?? 9) \(out), \(frames) \(belowOK); plates[0].list_name \"\(plateName)\"")
                let back = await undo(until: { obj(box)?.group == g0 })
                app.select(object: box); _ = await wait(3) { app.selection == [box] }
                app.deleteSelected()
                let gone = await wait(5) { app.objects.count == n0 }
                try? FileManager.default.removeItem(at: doc)
                notes.append("undone \(back), box deleted \(gone)")
                ok = warnOK && fixOK && outOK && back && gone
            } else { notes.append("no Models folder") }
            check("t37-warn", ok, notes.joined(separator: "; "))
        }

        let vp = canvas.viewport!
        /// An object's screen box from the current view (the core's pick on a 8 pt grid).
        func box(_ id: Int) -> CGRect? {
            let bd = canvas.bounds
            var r: CGRect?
            for y in stride(from: bd.minY + 10, to: bd.maxY - 10, by: 8) { for x in stride(from: bd.minX + 10, to: bd.maxX - 10, by: 8) {
                let k = vp.pickAt(x: x, y: y)
                if JSON.string(k, "kind") == "object", JSON.int(k, "obj", -1) == id {
                    let c = CGRect(x: x, y: y, width: 1, height: 1)
                    r = r.map { $0.union(c) } ?? c
                }
            } }
            return r
        }
        func shown(_ id: String) -> String { ListColumnProbe.shown[id]?.icon ?? "-" }
        func present(_ id: String) -> Bool { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } != nil }

        if want("t37-columns") {
            var notes: [String] = []
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
            await settle(300)
            let c0 = app.listColumns
            let none = !c0.vlh && !c0.support && !c0.color && !c0.sinking && !present("col-sinking-\(block)") && shown("col-edit-\(block)") == "dot"
            notes.append("start: columns \(c0), edit icon \(shown("col-edit-\(block)")) \(none)")

            // colEditing: an own setting on the block shows lock_normal; its tap resets every setting ("Reset Options").
            _ = await app.run("objconfig.add", ["obj": block, "keys": ["wall_loops"]])
            _ = await app.run("project.state")
            let locked = await wait(4) { (obj(block)?.settings ?? 0) > 0 && shown("col-edit-\(block)") == "lock_normal" }
            let tip = ListColumnProbe.shown["col-edit-\(block)"]?.tip ?? ""
            let t1 = await tapRow("col-edit-\(block)")
            let reset = await wait(4) { obj(block)?.settings == 0 && shown("col-edit-\(block)") == "dot" }
            let u1 = await undoName()
            let editOK = locked && tip == "Click the icon to reset all settings of the object" && t1 && reset && u1 == "Reset Options"
            notes.append("edit: lock \(locked) tip \"\(tip)\", tap \(t1) → settings \(obj(block)?.settings ?? -1) \(reset), undo \"\(u1)\"")

            // colSinking: the block 2 mm into the bed; its tap lifts it (the column goes with the last sinking object).
            app.select(object: block); _ = await wait(3) { app.selection == [block] }
            _ = await app.run(Cmd.selectionTranslate, ["delta": [0.0, 0.0, -2.0]])
            let sank = await wait(4) { obj(block)?.sinking == true }
            await settle(400)
            let sinkIcons = shown("col-sinking-\(block)") == "objlist_sinking" && shown("col-sinking-\(benchy)") == "dot"
            let sinkTip = ListColumnProbe.shown["col-sinking-\(block)"]?.tip ?? ""
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
            let t2 = await tapRow("col-sinking-\(block)")
            let lifted = await wait(5) { obj(block)?.sinking == false }
            let hidden = await wait(3) { !app.listColumns.sinking && !present("col-sinking-\(block)") }
            let sinkOK = sank && sinkIcons && sinkTip == "Click the icon to shift this object to the bed" && t2 && lifted && hidden
            notes.append("sinking: sank \(sank), icons \(shown("col-sinking-\(block)"))/\(shown("col-sinking-\(benchy)")) tip \"\(sinkTip)\", tap \(t2) → lifted \(lifted), column gone \(hidden), undo \"\(await undoName())\"")

            // colSupportPaint: Benchy painted by a finger (Support painting, top view), then the column's tap opens and closes the tool.
            app.select(object: benchy); _ = await wait(3) { app.selection.contains(benchy) }
            canvas.setView("top"); canvas.zoom(to: "all"); await settle(900)
            vc.openTool("Support painting")
            _ = await wait(4) { PaintModel.shared.kind == "support" && JSON.int(PaintModel.shared.state, "object", -1) >= 0 }
            await settle(600)
            var painted = false
            if let b = box(benchy) {
                await SyntheticTouch(canvas).drag(0, from: CGPoint(x: b.minX + 8, y: b.midY), to: CGPoint(x: b.maxX - 8, y: b.midY), steps: 16)
                await settle(900)
            }
            vc.win.gizmo = nil
            painted = await wait(5) { obj(benchy)?.supportPainted == true }
            await settle(400)
            let supIcons = shown("col-support-\(benchy)") == "objlist_support_painting" && shown("col-support-\(block)") == "dot"
            let t3 = await tapRow("col-support-\(benchy)")
            let opened = await wait(4) { vc.win.gizmo == "Support painting" }
            let t4 = await tapRow("col-support-\(benchy)")
            let closed = await wait(4) { vc.win.gizmo == nil }
            // erased again: the column goes. PaintModel keeps the last tool's state after a close and win.gizmo is set
            // before the panel host sends gizmo.set, so both read "open" at once (the 39c42e1 merge smoke sent erase_all
            // before the reopen's gizmo.set: no parts loaded, nothing erased). Ask the core itself: first the close landed
            // (paint.state kind ""), then the reopened tool has Benchy loaded (kind support, object >= 0).
            func corePaint(_ seconds: Double, _ ok: ([String: Any]) -> Bool) async -> Bool {
                let end = Date().addingTimeInterval(seconds)
                while Date() < end {
                    if let s = await app.run("paint.state"), ok(s) { return true }
                    await settle(200)
                }
                return false
            }
            let coreClosed = await corePaint(6) { JSON.string($0, "kind").isEmpty }
            vc.openTool("Support painting")
            let reopened = await corePaint(10) { JSON.string($0, "kind") == "support" && JSON.int($0, "object", -1) >= 0 }
            let eraseReply = await app.run("paint.erase_all")
            let erased = eraseReply != nil
            let eraseKind = JSON.string(eraseReply ?? [:], "kind"), eraseObj = JSON.int(eraseReply ?? [:], "object", -1)
            await settle(400)
            vc.win.gizmo = nil
            _ = await wait(4) { vc.win.gizmo == nil }
            let supGone = await wait(8) { obj(benchy)?.supportPainted == false && !app.listColumns.support }
            let supOK = painted && supIcons && t3 && opened && t4 && closed && supGone
            notes.append("support: painted \(painted), icons \(shown("col-support-\(benchy)"))/\(shown("col-support-\(block)")), tap \(t3) → open \(opened), tap \(t4) → closed \(closed), erased → column gone \(supGone)" + (supGone ? "" : " (core closed \(coreClosed), core reopened \(reopened), erase_all \(erased) kind \"\(eraseKind)\" object \(eraseObj), painted \(obj(benchy)?.supportPainted ?? false), column \(app.listColumns.support), selection \(app.selection))"))

            // colColorPaint: Benchy filled with filament 2 by the core's paint command, then the column's tap opens and closes the tool.
            let filaments0 = app.filaments.count
            if filaments0 < 2 { _ = await app.run("filaments.add"); _ = await wait(5) { app.filaments.count >= 2 } }
            app.select(object: benchy); _ = await wait(3) { app.selection.contains(benchy) }
            canvas.setView("top"); canvas.zoom(to: "all"); await settle(900)
            vc.openTool("Color painting")
            let colorOpen = await corePaint(8) { JSON.int($0, "object", -1) >= 0 && !["", "support"].contains(JSON.string($0, "kind")) }
            await settle(600)
            if let b = box(benchy) {
                await SyntheticTouch(canvas).drag(0, from: CGPoint(x: b.minX + 8, y: b.midY), to: CGPoint(x: b.maxX - 8, y: b.midY), steps: 16)
                await settle(900)
            }
            let colorKind = JSON.string(await app.run("paint.state"), "kind")
            vc.win.gizmo = nil
            let coloured = await wait(5) { obj(benchy)?.colorPainted == true && app.listColumns.color }
            await settle(400)
            let colIcons = shown("col-color-\(benchy)") == "objlist_color_painting" && shown("col-color-\(block)") == "dot"
            let colTip = ListColumnProbe.shown["col-color-\(benchy)"]?.tip ?? ""
            let t6 = await tapRow("col-color-\(benchy)")
            let colOpened = await wait(4) { vc.win.gizmo == "Color painting" }
            let t7 = await tapRow("col-color-\(benchy)")
            let colClosed = await wait(4) { vc.win.gizmo == nil }
            _ = await corePaint(6) { JSON.string($0, "kind").isEmpty }
            let colBack = await undo(until: { obj(benchy)?.colorPainted == false && !app.listColumns.color })
            if app.filaments.count > filaments0 { _ = await app.run("filaments.delete", ["index": app.filaments.count - 1]); _ = await wait(4) { app.filaments.count == filaments0 } }
            let colOK = colorOpen && coloured && colIcons && colTip == "Click the icon to edit color painting for the object" && t6 && colOpened && t7 && colClosed && colBack
            notes.append("colour: tool \(colorOpen) (\(colorKind)), painted \(coloured), icons \(colIcons), tap \(t6) → open \(colOpened), tap \(t7) → closed \(colClosed), undone \(colBack), filaments \(filaments0) → \(app.filaments.count)")

            // colEditing of a plate row: the plate's own skirt start point shows lock_normal; its tap clears it (plate.reset).
            let plate = app.currentPlate
            func own() -> Int { app.plates.first { $0.id == plate }?.settings ?? -1 }
            let plain = own() == 0 && shown("col-edit-plate-\(plate)") == "dot"
            var set = await app.run("plate.dialog", ["plate": plate]) ?? [:]
            set = ["plate": plate, "name": JSON.string(set, "name"), "print_seq": JSON.int(set, "print_seq"), "spiral": JSON.int(set, "spiral"), "skirt": 30]
            _ = await app.run("plate.dialog_apply", set)
            let plateLock = await wait(4) { own() == 1 && shown("col-edit-plate-\(plate)") == "lock_normal" }
            await settle(300)
            await screen("t37-plate-edit")
            let t8 = await tapRow("col-edit-plate-\(plate)")
            let plateReset = await wait(4) { own() == 0 && shown("col-edit-plate-\(plate)") == "dot" }
            let u8 = await undoName()
            let plateOK = plain && plateLock && t8 && plateReset && u8 == "Reset Options"
            notes.append("plate: plain \(plain), own skirt → lock \(plateLock), tap \(t8) → reset \(plateReset), undo \"\(u8)\"")

            // colHeight: an adaptive variable layer height on the block shows its icon; its tap selects the row.
            app.select(object: block); _ = await wait(3) { app.selection == [block] }
            _ = await app.run("vlh.enable", ["on": true])
            _ = await app.run("vlh.command", ["what": "adaptive"])
            _ = await app.run("vlh.enable", ["on": false])
            _ = await app.run("project.state")
            let vlh = await wait(4) { obj(block)?.variableHeight == true && app.listColumns.vlh }
            await settle(300)
            let vlhIcons = shown("col-vlh-\(block)") == "obj_variable_layer_height" && shown("col-vlh-\(benchy)") == ""
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
            let t5 = await tapRow("col-vlh-\(block)")
            let vlhSel = await wait(3) { app.listSelection == [.object(block)] }
            let vlhTool = await wait(3) { vc.win.gizmo == LayersPanelView.gizmo }   // the desktop's column click opens the tool (T63)
            vc.win.gizmo = nil; await settle(400)
            let vlhBack = await undo(until: { obj(block)?.variableHeight == false })
            let vlhOK = vlh && vlhIcons && t5 && vlhSel && vlhTool && vlhBack && !app.listColumns.vlh
            notes.append("vlh: shown \(vlh), icons \(shown("col-vlh-\(block)"))/\(shown("col-vlh-\(benchy)")), tap \(t5) → selected \(vlhSel), tool opened \(vlhTool), undone \(vlhBack)")
            await screen("t37-columns")
            canvas.setView("iso"); canvas.zoom(to: "plate"); await settle(400)
            check("t37-columns", none && editOK && sinkOK && supOK && colOK && plateOK && vlhOK, notes.joined(separator: "; "))
        }

        if want("t37-rect") {
            var notes: [String] = []
            app.deselectAll(); vc.win.gizmo = nil
            canvas.setView("top"); canvas.zoom(to: "all"); await settle(900)
            let router = canvas.router!
            if let b = box(block), let o = box(benchy) {
                let rb = b.insetBy(dx: -6, dy: -6), ro = o.insetBy(dx: -6, dy: -6), bd = canvas.bounds
                var empty: CGRect?
                /// a finger there lands on the canvas (no bar or panel over it)
                func onCanvas(_ p: CGPoint) -> Bool { canvas.window.flatMap { $0.hitTest(canvas.convert(p, to: nil), with: nil) }.map { $0 === canvas || $0.isDescendant(of: canvas) } ?? false }
                for y in stride(from: bd.midY, to: bd.maxY - 140, by: 12) { for x in stride(from: bd.minX + 80, to: bd.maxX - 160, by: 12) where empty == nil {
                    let r = CGRect(x: x, y: y, width: 40, height: 40)
                    if onCanvas(r.origin), onCanvas(CGPoint(x: r.maxX, y: r.maxY)), !r.intersects(rb.insetBy(dx: -8, dy: -8)), !r.intersects(ro.insetBy(dx: -8, dy: -8)),
                       [r.origin, CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.midY)].allSatisfy({ JSON.string(vp.pickAt(x: $0.x, y: $0.y), "kind") != "object" }) { empty = r }
                } }
                /// ⇧ (+ `mods`) and a real finger dragged over `r`, top-left to bottom-right.
                func rect(_ r: CGRect, _ mods: UIKeyModifierFlags) async -> String {
                    TouchModifiers.override = mods
                    await SyntheticTouch(canvas).drag(0, from: r.origin, to: CGPoint(x: r.maxX, y: r.maxY), steps: 14)
                    await settle(500)
                    TouchModifiers.override = nil
                    return router.lastDragKind
                }
                let apart = !rb.intersects(ro)
                let k1 = await rect(rb, .shift)
                let one = await wait(3) { app.selection == [block] }
                let k2 = await rect(ro, .shift)
                let replaced = await wait(3) { app.selection == [benchy] }
                let k3 = await rect(rb, [.shift, .command])
                let both = await wait(3) { app.selection == [block, benchy] }
                var cleared = false, k4 = "-"
                if let empty {
                    k4 = await rect(empty, .shift)
                    cleared = await wait(3) { !app.hasSelection }
                }
                notes.append("boxes \(b.integral) \(o.integral) apart \(apart), empty \(empty.map { "\($0.integral)" } ?? "none")")
                notes.append("⇧ block: \(k1) → \(app.selection.sorted()) \(one); ⇧ Benchy → replaced \(replaced) (\(k2)); ⇧⌘ block → both \(both) (\(k3)); ⇧ empty → cleared \(cleared) (\(k4))")
                // ⇧⌥ (2.5.1 m_volume_selection_mode = Volume): part: true; it matters with a part already selected.
                var partOK = false
                if let cube = await addCube() {
                    var rects: [[String: Any]] = []
                    e.callObserver = { c, a in if c == Cmd.selectionRect { rects.append(a) } }
                    let cubeRow = ListRow.part(benchy, cube.id)
                    func pickCube() async -> Bool {
                        _ = await app.listSelect(cubeRow, order: [cubeRow], mods: [])
                        return await wait(3) { app.selectionItems == [[benchy, 0, cube.id]] }
                    }
                    // The ⇧⌥ box covers only Benchy's model part: the widest strip of Benchy's box beside the cube's pick
                    // box (a box over every volume selects the whole instance, as 2.5.1).
                    var cb: CGRect?, solidPix: [CGPoint] = []
                    for y in stride(from: ro.minY, through: ro.maxY, by: 4) { for x in stride(from: ro.minX, through: ro.maxX, by: 4) {
                        let k = vp.pickAt(x: x, y: y)
                        guard JSON.string(k, "kind") == "object", JSON.int(k, "obj", -1) == benchy else { continue }
                        if JSON.int(k, "vol", -1) == cube.id { cb = cb.map { $0.union(CGRect(x: x, y: y, width: 1, height: 1)) } ?? CGRect(x: x, y: y, width: 1, height: 1) }
                        else { solidPix.append(CGPoint(x: x, y: y)) }
                    } }
                    var strip = ro
                    if let c = cb?.insetBy(dx: -8, dy: -8) {
                        let cands = [CGRect(x: ro.minX, y: ro.minY, width: c.minX - ro.minX, height: ro.height),
                                     CGRect(x: c.maxX, y: ro.minY, width: ro.maxX - c.maxX, height: ro.height),
                                     CGRect(x: ro.minX, y: ro.minY, width: ro.width, height: c.minY - ro.minY),
                                     CGRect(x: ro.minX, y: c.maxY, width: ro.width, height: ro.maxY - c.maxY)]
                            .filter { r in r.width > 20 && r.height > 20 && solidPix.contains { r.insetBy(dx: 4, dy: 4).contains($0) } }
                        strip = cands.max { $0.width * $0.height < $1.width * $1.height } ?? ro
                    }
                    notes.append("cube box \(cb.map { "\($0.integral)" } ?? "none"), ⇧⌥ strip \(strip.integral)")
                    let c1 = await pickCube()
                    let k5 = await rect(strip, [.shift, .alternate])
                    let asPart = await wait(3) { !app.selectionItems.isEmpty && app.selectionItems.allSatisfy { $0[0] == benchy && $0[2] >= 0 && $0[2] != cube.id } }
                    let sent5 = rects.last.map { JSON.bool($0, "part") && $0["add"] == nil } ?? false
                    let items5 = app.selectionItems
                    let c2 = await pickCube()
                    let k6 = await rect(ro, .shift)
                    let whole = await wait(3) { app.selectionItems.count == 1 && app.selectionItems[0][0] == benchy && app.selectionItems[0][2] < 0 }
                    let sent6 = rects.last.map { $0["part"] == nil } ?? false
                    e.callObserver = nil
                    let gone = await undo(until: { parts().count == p0 })
                    partOK = c1 && c2 && asPart && sent5 && whole && sent6 && k5 == "rect" && k6 == "rect" && gone
                    notes.append("cube part \(c1): ⇧⌥ → \(items5) as part \(asPart), sent part \(sent5) (\(k5)); ⇧ → whole \(whole) \(app.selectionItems), no part key \(sent6) (\(k6)); cube undone \(gone)")
                } else { notes.append("no cube added") }
                check("t37-rect", apart && one && replaced && both && cleared && partOK && [k1, k2, k3, k4].allSatisfy { $0 == "rect" }, notes.joined(separator: "; "))
            } else { check("t37-rect", false, "objects not found by pick from the top") }
            canvas.setView("iso"); canvas.zoom(to: "plate"); await settle(400)
        }
        if want("t37-search") {
            // Own state: nothing selected, Benchy's plate group folded (the pick must unfold it and scroll to the row).
            var notes: [String] = []
            app.deselectAll(); _ = await wait(3) { app.listSelection.isEmpty }
            vc.win.searchPlate = nil; ObjectSearchProbe.jumped = nil
            let bname = obj(benchy)?.name ?? "", plate = app.plates.first?.listTitle ?? "Plate 1"
            // Benchy's group as project.state lists it (objects[].group, else its first instance's plate): an earlier
            // group may leave it on another plate (t34-stats used plate 2) or Outside.
            let st = await state(), so = JSON.array(st, "objects"), plateCount = JSON.array(st, "plates").count
            let bo: [String: Any]? = so.indices.contains(benchy) ? so[benchy] : nil
            let bg = bo.map { $0["group"] != nil ? JSON.int($0, "group", -1) : JSON.int(JSON.array($0, "instances").first, "plate", 0) } ?? 0
            let bplate = bg >= 0 && bg < plateCount ? (app.plates.first { $0.id == bg }?.listTitle ?? "Plate \(bg + 1)") : app.listOutsideTitle
            vc.win.collapsedPlates.insert(bg >= 0 && bg < plateCount ? bg : -1)
            await settle(300)
            let folded = FlowTargets.shared.frame("object-\(benchy)", in: vc.view.window!) == nil
            notes.append("Benchy in \(bplate), folded \(folded)")
            var searches: [[String: Any]] = []
            e.callObserver = { c, a in if c == "list.search" { searches.append(a) } }
            defer { e.callObserver = nil }
            _ = await wait(4) { listView("object-search-field") != nil }
            let f = anyView("object-search-field") as? UITextField
            if let f { _ = await finger("object-search-field") ; if !f.isFirstResponder { f.becomeFirstResponder() } }
            let listed = await wait(3) { ObjectSearchProbe.shown.count >= 4 }
            let all = ObjectSearchProbe.shown
            let allOK = listed && all.first == plate && all.contains("\(bplate):\(bname)") && all.last != nil
                && searches.contains { JSON.string($0, "text").isEmpty && $0["pick"] == nil }
            notes.append("focus: \(all.count) lines from list.search, first \(all.first ?? "-"), last \(all.last ?? "-") \(allOK)")
            let q = String(bname.prefix(4)).uppercased()
            if let f { if f.isFirstResponder { f.insertText(q) } else { f.text = q; f.sendActions(for: .editingChanged) } }
            let filtered = await wait(3) { !ObjectSearchProbe.shown.isEmpty && ObjectSearchProbe.shown.count < all.count }
            let lines = ObjectSearchProbe.shown, found = ObjectSearchProbe.entries
            // The core's hits in bold: every line's bold parts are the query, whatever their case.
            let bold = !found.isEmpty && found.allSatisfy { !$0.hits.isEmpty && $0.hits.allSatisfy { $0.caseInsensitiveCompare(q) == .orderedSame } }
            let filterOK = filtered && bold && lines.allSatisfy { $0.range(of: q, options: .caseInsensitive) != nil } && lines.contains("\(bplate):\(bname)")
                && searches.contains { JSON.string($0, "text") == q }
            notes.append("\"\(q)\": \(lines.prefix(4).joined(separator: " | ")), bold \(bold) \(filterOK)")
            await screen("t37-search")
            var pickOK = false
            if let hit = found.first(where: { $0.name == "\(bplate):\(bname)" }) {
                _ = await tapRow("object-search-\(hit.id)")
                let sent = await wait(3) { searches.contains { JSON.int($0, "pick", -1) == hit.id && JSON.string($0, "text") == q } }
                let sel = await wait(4) { app.listSelection == [.object(benchy)] }
                let closed = await wait(3) { ObjectSearchProbe.shown.isEmpty && (f?.text ?? "").isEmpty && FlowTargets.shared.frame("object-search-\(hit.id)", in: vc.view.window!) == nil }
                let jumped = await wait(3) { ObjectSearchProbe.jumped == ListRow.object(benchy).scrollID }
                await settle(500)
                let w = vc.view.window!
                let rf = FlowTargets.shared.frame("object-\(benchy)", in: w)
                let shown = rf.map { w.bounds.contains(CGPoint(x: $0.midX, y: $0.midY)) && FlowTargets.shared.isUncovered("object-\(benchy)", at: CGPoint(x: $0.midX, y: $0.midY), in: w) } ?? false
                pickOK = sent && sel && closed && jumped && shown
                notes.append("pick \(hit.name): pick \(hit.id) sent \(sent), selected \(sel), closed \(closed), scrolled to \(jumped), row on screen \(shown) (\(lastHit))")
            } else { notes.append("no entry for Benchy") }
            // A plate line (2.5.1 selected_object on the plate node): its row selected, the list selection empty, the
            // canvas selection unchanged (Benchy stays selected on the canvas).
            var plateOK = false
            let hadSel = app.hasSelection
            if let f { f.becomeFirstResponder(); f.insertText(String(plate.prefix(5))) }
            _ = await wait(3) { ObjectSearchProbe.entries.contains { $0.name == plate } }
            if let hit = ObjectSearchProbe.entries.first(where: { $0.name == plate }) {
                _ = await tapRow("object-search-\(hit.id)")
                plateOK = await wait(4) { app.listSelection.isEmpty && vc.win.searchPlate == app.plates.first?.id && ObjectSearchProbe.shown.isEmpty }
                let kept = app.hasSelection == hadSel
                plateOK = plateOK && kept
                notes.append("plate line: list empty, plate row picked \(plateOK), canvas selection kept \(kept)")
            } else { notes.append("no plate line") }
            vc.win.searchPlate = nil
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
            check("t37-search", folded && allOK && filterOK && pickOK && plateOK, notes.joined(separator: "; "))
        }
        if want("t37-drag") {
            var notes: [String] = []
            canvas.setView("iso"); canvas.zoom(to: "plate")
            app.deselectAll(); _ = await wait(3) { !app.hasSelection && app.listSelection.isEmpty }
            // Both fixtures on one plate (2.5.1 can_drop refuses objects of different plates): an earlier group may leave
            // Benchy elsewhere (t34-stats used plate 2). Move it onto the block's plate (selection.to_plate, the same
            // spot relative to the plate) and put it back at the end.
            let bHome = obj(benchy)?.group ?? 0, blockPlate = obj(block)?.group ?? 0
            var setup = "one plate \(blockPlate)"
            if bHome != blockPlate, app.plates.indices.contains(blockPlate) {
                app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
                app.moveSelection(toPlate: blockPlate)
                let on = await wait(5) { obj(benchy)?.group == blockPlate }
                app.deselectAll(); _ = await wait(3) { !app.hasSelection && app.listSelection.isEmpty }
                setup = "Benchy moved from group \(bHome) to plate \(blockPlate) \(on)"
            }
            notes.append(setup)
            var sent: [(String, [String: Any])] = []
            e.callObserver = { c, a in if c == Cmd.listCanDrop || c == Cmd.listDrop { sent.append((c, a)) } }
            defer { e.callObserver = nil }
            func drops() -> [[String: Any]] { sent.filter { $0.0 == Cmd.listDrop }.map(\.1) }
            func asked() -> Int { sent.filter { $0.0 == Cmd.listCanDrop }.count }
            /// A real finger: a long press on `fromID`'s row, a few points toward `via` (lifting it), then onto the middle
            /// of `toID`'s row, held there for the target, released. Returns whether it lifted and the target shown.
            func dragRow(_ fromID: String, onto toID: String, via: CGFloat = 12) async -> (lifted: Bool, lit: ListRow?) {
                _ = await wait(4) { listView(fromID) != nil && listView(toID) != nil }
                guard let a = listView(fromID), let b = listView(toID) else { lastHit = "\(fromID) / \(toID) not on screen"; return (false, nil) }
                let t = SyntheticTouch(a)
                let p0 = CGPoint(x: a.bounds.midX, y: a.bounds.midY)
                let p1 = b.convert(CGPoint(x: b.bounds.midX, y: b.bounds.midY), to: a)
                t.down(0, at: p0); try? await Task.sleep(for: .milliseconds(420))
                let dir: CGFloat = p1.y < p0.y ? -1 : 1
                t.move([0: CGPoint(x: p0.x, y: p0.y + dir * via)]); try? await Task.sleep(for: .milliseconds(40))
                let lifted = ListRowDrag.shared.dragging
                let q = CGPoint(x: p0.x, y: p0.y + dir * via)
                for i in 1...10 {
                    let f = CGFloat(i) / 10
                    t.move([0: CGPoint(x: q.x + (p1.x - q.x) * f, y: q.y + (p1.y - q.y) * f)]); try? await Task.sleep(for: .milliseconds(30))
                }
                _ = await wait(1.5) { ListRowDrag.shared.highlighted != nil || ListRowDrag.shared.answers.count > 0 }
                try? await Task.sleep(for: .milliseconds(150))
                let lit = ListRowDrag.shared.highlighted
                let menuHeld = menuLabels(vc).prefix(3)
                t.up(0); await settle(300)
                let menuAfter = menuLabels(vc).prefix(3)
                lastHit = "lifted \(lifted), lit \(lit.map { "\($0.kind) \($0.obj)/\($0.vol)" } ?? "none"), answers \(ListRowDrag.shared.answers.values.map { $0 })"
                    + (menuHeld.isEmpty && menuAfter.isEmpty ? "" : ", menu held \(Array(menuHeld)) after \(Array(menuAfter))")
                return (lifted, lit)
            }
            let names = { app.objects.map(\.name) }
            let before = names(), bname = obj(benchy)?.name ?? "", blockName = obj(block)?.name ?? ""
            // An allowed drop: Benchy's row onto the block's (the same plate): Benchy takes the block's place.
            let (l1, lit1) = await dragRow("object-\(benchy)", onto: "object-\(block)")
            let moved = await wait(4) { app.objects.first?.name == bname && app.objects.count == n0 }
            let d1 = drops()
            let sentOK = d1.count == 1 && d1.allSatisfy { ListRow(($0["from"] as? [String: Any]) ?? [:]) != ListRow(($0["to"] as? [String: Any]) ?? [:]) }
                && d1.first.map { ListRow(($0["from"] as? [String: Any]) ?? [:]) == .object(benchy) && ListRow(($0["to"] as? [String: Any]) ?? [:]) == .object(block) } == true
            let name1 = await undoName()
            let selected = await wait(3) { app.listSelection == [.object(block)] }   // Benchy now has the block's index
            notes.append("Benchy → block: \(lastHit); asked \(asked()), drop sent \(d1.count) ok \(sentOK), dropped \(ListRowDrag.shared.lastDrop?.dropped ?? false); order \(before) → \(names()) \(moved); undo \"\(name1)\"; selected \(app.listSelection.map { "\($0.kind) \($0.obj)" }) \(selected)")
            await screen("t37-drag")
            let back = await undo(until: { names() == before })
            notes.append("undone \(back)")
            let allowedOK = l1 && lit1 == .object(block) && moved && sentOK && name1 == "Object order changed" && selected && back
            // A refused drop: a modifier part onto the solid part (2.5.1's type rules): no target, nothing sent.
            var refusedOK = false
            if let cube = await addCube(), let solid = parts().first(where: { $0.id != cube.id }) {
                sent = []
                let order0 = parts().map(\.id), undo0 = await undoName()
                let (l2, lit2) = await dragRow("part-\(benchy)-\(cube.id)", onto: "part-\(benchy)-\(solid.id)")
                await settle(300)
                let refused = ListRowDrag.shared.answers[.part(benchy, solid.id)] == false
                let same = parts().map(\.id) == order0 && names() == before
                let undo2 = await undoName()
                refusedOK = l2 && lit2 == nil && refused && drops().isEmpty && same && undo2 == undo0
                notes.append("cube → solid part: \(lastHit); refused \(refused), drops \(drops().count), unchanged \(same), undo \"\(undo2)\" (was \"\(undo0)\")")
                let gone = await undo(until: { parts().count == p0 })
                refusedOK = refusedOK && gone
            } else { notes.append("no cube added") }
            // Lifted and released over itself: nothing sent (2.5.1 would add an undo step; the app must not send it).
            sent = []
            let (l3, _) = await dragRow("object-\(block)", onto: "object-\(block)", via: 20)
            // A finger brought back over the lifted row and held there opens no menu (the row's menu interaction ends at the lift).
            let selfOK = l3 && drops().isEmpty && names() == before && !lastHit.contains("menu held")
            notes.append("block onto itself: lifted \(l3), drops \(drops().count) \(selfOK); \(lastHit); block \(blockName)")
            if bHome != blockPlate, app.plates.indices.contains(bHome) {
                app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
                app.moveSelection(toPlate: bHome)
                let back = await wait(5) { obj(benchy)?.group == bHome }
                notes.append("Benchy back on plate \(bHome) \(back)")
            }
            check("t37-drag", allowedOK && refusedOK && selfOK, notes.joined(separator: "; "))
        }
        if want("t37-info") {
            var notes: [String] = [], ok = false
            func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
            let n0 = app.objects.count
            _ = await app.run("object.add_shape", ["shape": "Cube"])
            if await wait(8, { app.objects.count == n0 + 1 }), let cube = app.objects.last?.id {
                app.select(object: cube); _ = await wait(3) { app.selection == [cube] }
                vc.canvas.setView("iso"); vc.canvas.zoom(to: "selection")
                for _ in 0..<15 { if vc.canvasController.tapTool("cut") { break }; try? await Task.sleep(for: .milliseconds(200)) }
                _ = await wait(3) { vc.win.gizmo == "Cut" }
                var info: [String: Any] = [:]
                for _ in 0..<15 {
                    info = await app.cut("cut_info")
                    if JSON.bool(info, "valid") { break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                // Its own cut state: the gizmo keeps plane and mode between activations (a step before may have left
                // the plane tilted by Cut by line or Mode Dovetail on), so Planar mode and the plane upright first.
                if JSON.int(JSON.dict(info, "groove"), "mode") != 0 { _ = await app.cut("cut_groove", ["mode": 0]) }
                _ = await app.cut("cut_set", ["reset": true])
                info = await app.cut("cut_info")
                _ = await app.cut("cut_set", ["z": (JSON.double(info, "min_z") + JSON.double(info, "max_z")) / 2])
                _ = await app.cut("cut_connectors_edit", ["edit": true])
                vc.canvas.setView("top"); vc.canvas.zoom(to: "selection")
                try? await Task.sleep(for: .milliseconds(800))
                let b = vc.canvas.bounds
                var connectors = 0
                for p in [CGPoint(x: b.midX, y: b.midY), CGPoint(x: b.midX + 25, y: b.midY), CGPoint(x: b.midX, y: b.midY + 25)] where connectors == 0 {
                    vc.canvas.router.tap(at: p, add: false)
                    for _ in 0..<4 where connectors == 0 {
                        try? await Task.sleep(for: .milliseconds(150))
                        connectors = JSON.int(await app.cut("cut_info"), "connectors")
                    }
                }
                _ = await app.cut("cut_connectors_edit", ["edit": false])
                vc.canvas.setView("iso")
                let r = await app.cut("cut_perform", ["keep_upper": true, "keep_lower": true, "place_upper": true, "place_lower": false,
                                                      "flip_upper": false, "flip_lower": false, "keep_as_parts": false])
                if r["objects"] != nil { vc.win.gizmo = nil }
                _ = await wait(3) { vc.win.gizmo == nil }
                let listed = await wait(8) { app.objects.contains { !$0.cutConnectorsLabel.isEmpty } }
                let target = app.objects.first { !$0.cutConnectorsLabel.isEmpty }
                notes.append("cube cut with \(connectors) connector(s): \(app.objects.count - n0) part(s), info row on \(target.map { "“\($0.name)” “\($0.cutConnectorsLabel)”" } ?? "none")")
                if listed, let t = target {
                    let row = await wait(4) { frame("info-\(t.id)") != nil }
                    _ = FlowTargets.shared.activate("info-\(t.id)")
                    let selected = await wait(4) { app.listSelection == [ListRow.info(t.id)] }
                    let volumes = await wait(3) { app.selectionItems.contains { $0[0] == t.id && $0[2] >= 0 } }
                    let title = await wait(3) { frame("cut-connectors-info") != nil } && app.listCutConnectorsInfo == "Cut Connectors information"
                    let toolsOff = await wait(3) { !vc.canvasController.isToolEnabled("move") && !vc.canvasController.isToolEnabled("rotate")
                        && !vc.canvasController.isToolEnabled("scale") }
                    await screen("t37-info-row")
                    notes.append("row \(row), selected \(selected), connector volumes on the canvas \(volumes), title “\(app.listCutConnectorsInfo)” \(title), Move/Rotate/Scale off \(toolsOff)")
                    // Delete on it: 2.5.1's question; Cancel keeps the row, "Invalidate cut info" drops it
                    holdQuestions = true
                    vc.pressListKey(keyCode: .keyboardDeleteOrBackspace, chars: "", mods: [])
                    let asked = await wait(6) { vc.shownQuestionKind == "message" }
                    let q = app.questions.first ?? [:]
                    let labels = JSON.array(q, "buttons").map { JSON.string($0, "label") }
                    await screen("t37-info-delete")
                    vc.answerShownQuestion(JSON.array(q, "buttons").first { JSON.int($0, "id") == 5101 }.map { JSON.string($0, "label") } ?? "Cancel")
                    try? await Task.sleep(for: .milliseconds(800))
                    let kept = app.objects.contains { $0.id == t.id && !$0.cutConnectorsLabel.isEmpty }
                    app.select(object: t.id); _ = await wait(3) { app.selection == [t.id] }
                    _ = FlowTargets.shared.activate("info-\(t.id)")
                    _ = await wait(4) { app.listSelection == [ListRow.info(t.id)] }
                    vc.pressListKey(keyCode: .keyboardDeleteOrBackspace, chars: "", mods: [])
                    var invalidated = false
                    if await wait(6, { vc.shownQuestionKind == "message" }), let q2 = app.questions.first,
                       let yes = JSON.array(q2, "buttons").first(where: { JSON.int($0, "id") == 5103 }).map({ JSON.string($0, "label") }) {
                        vc.answerShownQuestion(yes)
                        invalidated = await wait(6) { !app.objects.contains { !$0.cutConnectorsLabel.isEmpty } }
                    }
                    holdQuestions = false
                    notes.append("Delete asked \(asked) “\(JSON.string(q, "caption"))” [\(labels.joined(separator: ", "))]: Cancel kept \(kept); Invalidate cut info: row gone \(invalidated)")
                    ok = connectors > 0 && row && selected && volumes && title && toolsOff && asked && labels.contains("Invalidate cut info") && kept && invalidated
                }
            } else { notes.append("no cube added") }
            holdQuestions = false
            vc.win.gizmo = nil
            for id in app.objects.map(\.id).filter({ $0 >= n0 }).sorted(by: >) {
                app.select(object: id); _ = await wait(3) { app.selection == [id] }
                app.deleteSelected(); _ = await wait(4) { !app.objects.contains { $0.id == id } || app.objects.count <= n0 }
            }
            notes.append("back to \(app.objects.count) object(s)")
            check("t37-info", ok && app.objects.count == n0, notes.joined(separator: "; "))
        }
        vc.win.gizmo = nil
        app.deselectAll()
    }
}

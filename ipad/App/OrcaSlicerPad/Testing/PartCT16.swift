import UIKit

/// FLOW_ONLY=t16 (feature list T16): the object list's row menu (ObjectList::show_context_menu → menu.get
/// {row: "list"}) and Change Type, every press a real SyntheticTouch finger on a list row (CoreMenuHost) and every
/// menu action a finger on the menu's row:
/// - t16-type: a part row's menu; Change Type ▸ Negative Part re-sorts the parts (the state's selection and the part
///   panel follow the part to its new index); Change Type ▸ Precise Seam, then Precise Seam Type ▸ Seam Right; undone.
/// - t16-row: the rows keep their heights (the hosted SwiftUI row sized by sizeThatFits, no gaps or overlaps); the
///   filament column's Menu still opens inside the hosted row; an object row's menu (the object menu); two instances
///   selected give the instance menu (Set as Individual Objects, by finger, undone).
extension ScriptedFlow {
    static let t16Steps = ["t16-type", "t16-row"]

    static func partCT16(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, let benchy = app.objects.last?.id else {
            for s in t16Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core builds the menus" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas
        func settle(_ ms: Int = 500) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func obj() -> ObjectItem? { app.objects.first { $0.id == benchy } }
        func parts() -> [PartItem] { obj()?.parts ?? [] }
        func part(_ name: String) -> PartItem? { parts().first { $0.name.contains(name) } }
        func closeTip() async {
            let tip = await wait(1.5) { vc.topPresenter is UIAlertController }
            if tip { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        func select(_ items: [[Int]]) async -> Bool {
            _ = await app.run(Cmd.selectionSet, ["items": items.map { ["obj": $0[0], "inst": $0[1], "vol": $0[2]] }])
            return await wait(3) { Set(app.selectionItems) == Set(items) }
        }
        func coreMenu(_ args: [String: Any] = [:]) async -> (kind: String, labels: [String], items: [[String: Any]]) {
            let r = await app.run("menu.get", args)
            let items = JSON.array(r, "items")
            return (JSON.string(r, "kind"), items.filter { !JSON.bool($0, "separator") }.map { JSON.string($0, "label") }, items)
        }
        /// A list row's container (CoreMenuHost's UIView, or any view of the list) by its identifier, when the window
        /// would hand a touch at its middle to it or to a view inside it.
        func listView(_ id: String) -> UIView? {
            guard let w = vc.view.window else { return nil }
            func find(_ v: UIView) -> UIView? {
                if v.accessibilityIdentifier == id, !(v is UIWindow) { return v }
                for s in v.subviews { if let f = find(s) { return f } }
                return nil
            }
            guard let v = find(w), v.bounds.height > 0,
                  let hit = w.hitTest(v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil), with: nil),
                  hit === v || hit.isDescendant(of: v) else { return nil }
            return v
        }
        func rowView(_ id: String) async -> UIView? {
            _ = await wait(4) { listView(id) != nil }
            return listView(id)
        }
        /// Closes any context menu still on screen (a row's, or a SwiftUI Menu's).
        func dismissMenus(_ extra: [UIView] = []) async {
            guard !menuLabels(vc).isEmpty else { return }
            func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }
            for v in extra.flatMap(all) { for i in v.interactions { (i as? UIContextMenuInteraction)?.dismissMenu() } }
            _ = await wait(3) { menuLabels(vc).isEmpty }
            await settle(300)
        }
        /// A real long press (a finger held 1.3 s) in the middle of a list row.
        func pressRow(_ row: UIView, until label: String) async -> [String] {
            let t = SyntheticTouch(row)
            t.down(0, at: CGPoint(x: row.bounds.midX, y: row.bounds.midY)); try? await Task.sleep(for: .milliseconds(1300)); t.up(0)
            _ = await wait(4) { menuLabels(vc).contains(label) }
            try? await Task.sleep(for: .milliseconds(500))
            return menuLabels(vc)
        }
        /// The last visible label of the menus on screen with this text (a submenu's rows come after its parent's).
        func menuLabel(_ text: String) -> UILabel? {
            func menuViews(_ v: UIView) -> [UIView] {
                NSStringFromClass(type(of: v)).contains("ContextMenu") ? [v] : v.subviews.flatMap(menuViews)
            }
            func find(_ v: UIView) -> [UILabel] {
                var r: [UILabel] = []
                if let l = v as? UILabel, l.text == text, !l.isHidden, l.alpha > 0.01 { r.append(l) }
                return r + v.subviews.flatMap(find)
            }
            return (vc.view.window?.windowScene?.windows ?? []).flatMap(menuViews).flatMap(find).last
        }
        func tapRow(_ text: String) async -> Bool {
            guard let l = menuLabel(text) else { return false }
            await SyntheticTouch(l).tap(at: CGPoint(x: l.bounds.midX, y: l.bounds.midY))
            return true
        }
        /// Adds a `shape` of `type` to Benchy (the core's tip closed).
        func addShape(_ type: String, _ shape: String) async -> PartItem? {
            let n = parts().count
            app.addPart(obj: benchy, type: type, shape: shape)
            _ = await wait(6) { parts().count == n + 1 }
            await closeTip()
            return part(shape)
        }
        func undo(until done: () -> Bool, max: Int = 4) async -> Bool {
            for _ in 0..<max where !done() {
                _ = await app.run("project.undo")
                _ = await wait(3, done)
            }
            return done()
        }
        /// project.state: Benchy's volume types and the selection.
        func state() async -> (types: [String], selection: [[Int]]) {
            let s = await app.run("project.state")
            let objs = JSON.array(s, "objects")
            let types = objs.indices.contains(benchy) ? JSON.array(objs[benchy], "volumes").map { JSON.string($0, "type") } : []
            return (types, JSON.array(s, "selection").map { [JSON.int($0, "obj", -1), JSON.int($0, "inst", -1), JSON.int($0, "vol", -1)] })
        }

        vc.win.processObjectsMode = true   // D55: the object list shows under Objects only
        canvas.setView("iso"); canvas.zoom(to: "plate"); await settle(600)
        app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        let p0 = parts().count

        if want("t16-type") {
            var notes: [String] = []
            let cube = await addShape("modifier", "Cube"), cyl = await addShape("modifier", "Cylinder")
            var negOK = false, seamOK = false, pstypeOK = false
            if cube != nil, let c = cyl, let row = await rowView("part-\(benchy)-\(c.id)") {
                app.deselectAll(); _ = await wait(3) { !app.hasSelection }
                // The Cylinder (the last modifier) by finger: Change Type ▸ Negative Part. Negative parts sort before
                // modifiers, so it moves above the Cube; the state reselects it there and the part panel follows.
                let shown = await pressRow(row, until: "Change Type")
                let selected = app.selectionItems == [[benchy, 0, c.id]] && app.partSelection == [benchy, c.id]
                let core = await coreMenu(["row": "list"])
                await screen("t16-part-menu")
                let opened = await tapRow("Change Type")
                let types = ["Part", "Negative Part", "Modifier", "Support Blocker", "Support Enforcer", "Precise Seam"]
                _ = await wait(3) { menuLabel("Negative Part") != nil }
                try? await Task.sleep(for: .milliseconds(400))
                let sub = menuLabels(vc), subOK = types.allSatisfy(sub.contains)
                await screen("t16-change-type")
                let tapped = await tapRow("Negative Part")
                let changed = await wait(5) { part("Cylinder")?.type == "negative" }
                await dismissMenus([row])
                let now = part("Cylinder"), st = await state()
                let moved = now?.id == c.id - 1 && part("Cube")?.id == c.id
                let follow = now.map { st.selection == [[benchy, 0, $0.id]] && app.partSelection == [benchy, $0.id] } ?? false
                let listed = now.map { $0.label == "Negative Part" && listView("part-\(benchy)-\($0.id)") != nil } ?? false
                let stateOK = now.map { st.types.indices.contains($0.id) && st.types[$0.id] == "negative" } ?? false
                negOK = shown.contains("Change Type") && selected && core.kind == "part" && core.labels.contains("Change Type") && opened && subOK &&
                    tapped && changed && moved && follow && listed && stateOK
                notes.append("press on part-\(benchy)-\(c.id): kind \(core.kind), Change Type on screen \(shown.contains("Change Type")), selection \(app.selectionItems) \(selected); finger Change Type \(opened) → \(sub.filter(types.contains).joined(separator: " | ")) \(subOK); finger Negative Part \(tapped) → Cylinder \(now?.type ?? "-") at \(now?.id ?? -1) (Cube at \(part("Cube")?.id ?? -1)) moved \(moved), state \(st.types) selection \(st.selection), panel \(app.partSelection) follows \(follow), list \(now?.label ?? "-") \(listed)")
                let back = await undo(until: { part("Cylinder")?.type == "modifier" })
                notes.append("undo → \(part("Cylinder")?.type ?? "-") at \(part("Cylinder")?.id ?? -1) \(back)")
                negOK = negOK && back

                // Change Type ▸ Precise Seam by finger, then Precise Seam Type ▸ Seam Right.
                if back, let c2 = part("Cylinder"), let row2 = await rowView("part-\(benchy)-\(c2.id)") {
                    _ = await pressRow(row2, until: "Change Type")
                    let o1 = await tapRow("Change Type")
                    _ = await wait(3) { menuLabel("Precise Seam") != nil }
                    try? await Task.sleep(for: .milliseconds(300))
                    let t1 = await tapRow("Precise Seam")
                    let seam = await wait(5) { part("Cylinder")?.type == "precise_seam_center" }
                    await dismissMenus([row2])
                    let s1 = await state(), c3 = part("Cylinder")
                    seamOK = o1 && t1 && seam && c3?.label == "Seam Center" && (c3.map { s1.types[safe: $0.id] == "precise_seam_center" } ?? false)
                    notes.append("finger Change Type \(o1) ▸ Precise Seam \(t1) → \(c3?.type ?? "-") \"\(c3?.label ?? "-")\" at \(c3?.id ?? -1), state \(s1.types) \(seamOK)")
                    if seam, let c3, let row3 = await rowView("part-\(benchy)-\(c3.id)") {
                        let shown3 = await pressRow(row3, until: "Precise Seam Type")
                        let o2 = await tapRow("Precise Seam Type")
                        let seams = PartItem.seamTypes.map(\.label)
                        _ = await wait(3) { menuLabel("Seam Right") != nil }
                        try? await Task.sleep(for: .milliseconds(400))
                        let sub2 = menuLabels(vc)
                        await screen("t16-seam-type")
                        let t2 = await tapRow("Seam Right")
                        let right = await wait(5) { part("Cylinder")?.type == "precise_seam_right" }
                        await dismissMenus([row3])
                        let s2 = await state(), c4 = part("Cylinder")
                        pstypeOK = shown3.contains("Precise Seam Type") && o2 && seams.allSatisfy(sub2.contains) && t2 && right && c4?.label == "Seam Right" &&
                            (c4.map { s2.types[safe: $0.id] == "precise_seam_right" } ?? false)
                        notes.append("Precise Seam Type on screen \(shown3.contains("Precise Seam Type")), finger \(o2) → \(sub2.filter(seams.contains).joined(separator: " | ")); finger Seam Right \(t2) → \(c4?.type ?? "-") \"\(c4?.label ?? "-")\" \(pstypeOK)")
                    }
                    let back2 = await undo(until: { part("Cylinder")?.type == "modifier" })
                    notes.append("undo → \(part("Cylinder")?.type ?? "-") \(back2)")
                    seamOK = seamOK && back2
                }
            } else { notes.append("cube \(cube?.id ?? -1), cylinder \(cyl?.id ?? -1): no part row on screen") }
            let gone = await undo(until: { parts().count == p0 }, max: 6)
            notes.append("parts back to \(p0) \(gone)")
            check("t16-type", negOK && seamOK && pstypeOK && gone, notes.joined(separator: "; "))
        }

        if want("t16-row") {
            var notes: [String] = []
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
            let n0 = app.objects.count

            // Heights: the object row and its part rows, each a CoreMenuHost: its hosted SwiftUI row fills it, the part
            // rows are one list row tall (Density.row), and the rows follow each other with no gap or overlap.
            let cube = await addShape("modifier", "Cube")
            var heightsOK = false
            let ids = ["object-\(benchy)"] + parts().map { "part-\(benchy)-\($0.id)" }
            _ = await wait(4) { ids.allSatisfy { listView($0) != nil } }
            let rows = ids.compactMap(listView)
            // In the rows' common ancestor (the window is portrait under the emulated landscape: its axes are turned).
            let common: UIView? = rows.first.flatMap { r in
                r.superview.flatMap { sup in sequence(first: sup, next: { $0.superview }).first { a in rows.allSatisfy { $0.isDescendant(of: a) } } }
            }
            if cube != nil, rows.count == ids.count, let w = common {
                let frames = rows.map { $0.convert($0.bounds, to: w) }
                let filled = rows.allSatisfy { r in r.subviews.first.map { abs($0.frame.height - r.bounds.height) < 1 && abs($0.frame.minY) < 1 } ?? false }
                let rowH = DensityModel.shared.current.row
                let partsH = frames.dropFirst().allSatisfy { abs($0.height - rowH) < 1.5 }
                let objH = frames[0].height >= rowH - 0.5 && frames[0].height < rowH * 2
                let stacked = zip(frames, frames.dropFirst()).allSatisfy { abs($0.maxY - $1.minY) < 1 }
                heightsOK = filled && partsH && objH && stacked
                notes.append("rows \(zip(ids, frames).map { "\($0) y \(Int($1.minY)) h \(String(format: "%.1f", $1.height))" }.joined(separator: ", ")) (Density.row \(String(format: "%.1f", rowH))): filled \(filled), parts \(partsH), object \(objH), stacked \(stacked)")
            } else {
                // Why a row is not taken: missing from the window, zero height, or another view takes the touch at its middle.
                let why = ids.filter { listView($0) == nil }.map { id -> String in
                    guard let w = vc.view.window else { return "\(id): no window" }
                    func find(_ v: UIView) -> UIView? {
                        if v.accessibilityIdentifier == id, !(v is UIWindow) { return v }
                        for s in v.subviews { if let f = find(s) { return f } }
                        return nil
                    }
                    guard let v = find(w) else { return "\(id): not in the window" }
                    let mid = v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
                    let hit = w.hitTest(mid, with: nil)
                    return "\(id): h \(Int(v.bounds.height)) at \(Int(mid.x)),\(Int(mid.y)) hidden \(v.isHidden) alpha \(v.alpha), hit \(hit.map { String(describing: type(of: $0)).prefix(40) } ?? "nil")"
                }
                notes.append("cube \(cube?.id ?? -1); rows on screen \(rows.count)/\(ids.count) (\(why.joined(separator: "; ")); presenter \(type(of: vc.topPresenter)), objects \(app.objects.map(\.name)))")
            }

            // The filament column's Menu inside a hosted part row still opens (a second filament makes it show).
            var filaOK = false
            let added = app.filaments.count < 2
            if added { _ = await app.run(Cmd.filamentCount, ["delta": 1]); _ = await wait(5) { app.filaments.count >= 2 } }
            if let c = cube.flatMap({ part($0.name) }), let row = await rowView("part-\(benchy)-\(c.id)") {
                let fid = "filament-\(benchy)-\(c.id)"
                _ = await wait(3) { axFrame(fid, in: row) != nil }
                var how = "none", diag = "no frame"
                // The menu's rows: "default" (T26 renamed 2.5.1's "Same as object"), then "1 …", "2 …": wait for the second filament.
                func filamentMenuShown() -> Bool { menuLabels(vc).contains { $0.hasPrefix("2 ") } }
                // The badge: its accessibility frame, else where the row lays it out (22 pt wide, d.pad from the trailing edge;
                // SwiftUI may fold it into the row button's element).
                let pad = DensityModel.shared.current.pad
                if let f = axFrame(fid, in: row) ?? CGRect(x: row.bounds.maxX - pad - 22, y: row.bounds.midY - 9, width: 22, height: 18) as CGRect? {
                    let mid = CGPoint(x: f.midX, y: f.midY)
                    // What a finger there lands in, and the menu interactions inside the row.
                    let hit = row.window?.hitTest(row.convert(mid, to: nil), with: nil)
                    let chain = (hit.map { h in Array(sequence(first: h, next: { $0.superview }).prefix { $0 !== row }) } ?? [])
                        .map { "\(String(describing: type(of: $0)).prefix { $0 != "<" })\($0.interactions.isEmpty ? "" : "[\($0.interactions.map { "\(type(of: $0))" }.joined(separator: ","))]")" }
                    func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }
                    let inner = all(row).dropFirst().flatMap { v in v.interactions.compactMap { $0 as? UIContextMenuInteraction }.map { (v, $0) } }
                    let hitInner = inner.first { pair in hit.map { h in h === pair.0 || h.isDescendant(of: pair.0) } ?? false }
                    diag = "frame \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height)) in row \(Int(row.bounds.width))×\(Int(row.bounds.height)); hit \(hit.map { String(describing: type(of: $0)) } ?? "nil"), menu interactions in the row \(inner.map { String(describing: type(of: $0.0)) }), hit one \(hitInner != nil); chain \(chain.joined(separator: " < "))"
                    await SyntheticTouch(row).tap(at: mid)
                    if await wait(3, { filamentMenuShown() }) { how = "finger" } else if let el = axElement(fid, in: row), el.accessibilityActivate(),
                              await wait(3, { filamentMenuShown() }) {
                        how = "accessibilityActivate"
                    } else if let (v, i) = hitInner {
                        // SwiftUI ignores HID touches: UIKit's own presentation of the Menu's interaction the finger lands in.
                        let sel = NSSelectorFromString("_presentMenuAtLocation:")
                        if i.responds(to: sel) {
                            typealias Present = @convention(c) (NSObject, Selector, CGPoint) -> Void
                            unsafeBitCast(i.method(for: sel), to: Present.self)(i, sel, row.convert(mid, to: v))
                            if await wait(3, { filamentMenuShown() }) { how = "the Menu's interaction (hit by the finger's point)" }
                        }
                    }
                }
                let shown = menuLabels(vc)
                notes.append(diag)
                await screen("t16-filament-menu")
                filaOK = how != "none" && shown.contains { $0.hasPrefix("2 ") }
                notes.append("filament Menu \(fid) opened by \(how): \(shown.prefix(4).joined(separator: " | "))")
                await dismissMenus([row])
                if !menuLabels(vc).isEmpty { vc.topPresenter.dismiss(animated: false); _ = await wait(3) { menuLabels(vc).isEmpty } }
            } else { notes.append("filament: no part row") }
            if added { _ = await app.run(Cmd.filamentCount, ["delta": -1]); _ = await wait(5) { app.filaments.count < 2 } }
            _ = await undo(until: { parts().count == p0 })

            // An object row's long press: Benchy selected, the object menu (= menu.get {row: "list"}, kind object).
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
            var objOK = false
            if let row = await rowView("object-\(benchy)") {
                let shown = await pressRow(row, until: "Clone")
                let sel = app.selectionItems, selected = sel == [[benchy, -1, -1]] || sel == [[benchy, 0, -1]]
                let core = await coreMenu(["row": "list"])
                let head = Array(core.labels.prefix(3))
                await screen("t16-object-menu")
                await dismissMenus([row])
                objOK = selected && core.kind == "object" && !head.isEmpty && head.allSatisfy(shown.contains)
                notes.append("object row: selection \(sel) \(selected), core \(core.kind) \(head.joined(separator: " | ")), on screen \(shown.prefix(4).joined(separator: " | ")) \(objOK)")
            } else { notes.append("object row not on screen") }

            // Two instances of Benchy selected: the row's press keeps them and shows the instance menu; Set as
            // Individual Objects by finger makes the copy an object of its own (undone).
            var instOK = false
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            app.addInstance()
            let two = await wait(5) { obj()?.instances == 2 }
            if two, await select([[benchy, 0, -1], [benchy, 1, -1]]), let row = await rowView("object-\(benchy)") {
                let shown = await pressRow(row, until: "Set as Individual Objects")
                let kept = Set(app.selectionItems) == Set([[benchy, 0, -1], [benchy, 1, -1]])
                let core = await coreMenu(["row": "list"])
                await screen("t16-instance-menu")
                let tapped = await tapRow("Set as Individual Objects")
                let split = await wait(6) { app.objects.count == n0 + 1 }
                await dismissMenus([row])
                instOK = shown.contains("Set as Individual Objects") && kept && core.kind == "instance" && tapped && split
                notes.append("two instances: on screen \(shown.filter { !$0.isEmpty }.prefix(3).joined(separator: " | ")), kept \(kept), core \(core.kind) \(core.labels); finger \(tapped) → objects \(n0) → \(app.objects.count) \(split)")
            } else { notes.append("instances 2 \(two); object row or selection missing") }
            let back = await undo(until: { app.objects.count == n0 && obj()?.instances == 1 && parts().count == p0 }, max: 4)
            notes.append("undone \(back)")
            check("t16-row", heightsOK && filaOK && objOK && instOK && back, notes.joined(separator: "; "))
        }
        vc.win.gizmo = nil
        app.deselectAll()
    }

    /// A SwiftUI control's accessibility element by its identifier (axFrame's walk).
    static func axElement(_ id: String, in view: UIView) -> NSObject? {
        func walk(_ o: NSObject, _ depth: Int) -> NSObject? {
            if depth > 60 { return nil }
            if (o as? UIAccessibilityIdentification)?.accessibilityIdentifier == id { return o }
            var kids: [NSObject] = (o as? UIView)?.subviews ?? []
            if let els = o.accessibilityElements as? [NSObject] { kids += els } else {
                let n = o.accessibilityElementCount()
                if n != NSNotFound, n > 0 { kids += (0..<n).compactMap { o.accessibilityElement(at: $0) as? NSObject } }
            }
            for k in kids { if let f = walk(k, depth + 1) { return f } }
            return nil
        }
        return walk(view, 0)
    }
}

private extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}

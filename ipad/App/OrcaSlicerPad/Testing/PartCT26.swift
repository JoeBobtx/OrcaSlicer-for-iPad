import UIKit

/// FLOW_ONLY=t26 (feature T26, core 041e321): the object list's keys, its Fila. column, the outside warning and
/// the selection info, as 2.5.1's ObjectList / Plater::show_object_info / GLCanvas3D ObjectClashed.
/// - t26-column: with two filaments the Fila. column shows (title, each row's swatch from objects[].filament); the
///   cell's editor (its flow action picks the next entry) sets the block's filament through list.set_filament; undone.
/// - t26-keys: a row tap gives the list the keys. Raw keys go through MainViewController.routeKey as a key press does
///   (2 / 1, + / -, Down / Up, F2), the menu's chords through menuCommand as their key commands do (Cmd+A, Cmd+C,
///   Cmd+V, Delete): each reaches list.key first, the core's action and state are checked; F2 edits the name in place
///   and object.rename renames it; undone.
/// - t26-info: one object: the selection info notice ("Object name: …"); two: "Number of currently selected objects: 2"
///   alone; hidden in Preview; the block moved over the plate's right edge: the canvas error "Following objects are
///   laid over the boundary …" naming it, gone after the undo; no triangle on the row.
extension ScriptedFlow {
    static let t26Steps = ["t26-column", "t26-keys", "t26-info"]

    static func partCT26(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2, let block = app.objects.first?.id, let benchy = app.objects.last?.id else {
            for s in t26Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core answers list.key" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas
        defer { TouchModifiers.override = nil }
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func obj(_ id: Int) -> ObjectItem? { app.objects.first { $0.id == id } }
        func closeAlert(_ s: Double = 1.5) async {
            let shown = await wait(s) { vc.topPresenter is UIAlertController }
            if shown { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        func allViews(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(allViews) }
        func anyView(_ id: String) -> UIView? {
            vc.view.window.flatMap { w in allViews(w).first { $0.accessibilityIdentifier == id && !($0 is UIWindow) && $0.bounds.height > 0 } }
        }
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        var lastHit = ""
        func tapRow(_ id: String) async -> Bool {
            guard let w = vc.view.window else { return false }
            _ = await wait(4) { FlowTargets.shared.frame(id, in: w) != nil }
            FlowTargets.shared.scrollIntoView(id)   // many filaments push the list below the sidebar's edge
            await settle(300)
            guard let f = FlowTargets.shared.frame(id, in: w) else { lastHit = "\(id) not found"; return false }
            let visible = FlowTargets.shared.isUncovered(id, at: CGPoint(x: f.midX, y: f.midY), in: w)
            TouchModifiers.override = []
            let ran = visible && FlowTargets.shared.activate(id)
            TouchModifiers.override = nil
            lastHit = "\(id) uncovered \(visible), ran \(ran)"
            await settle(300)
            return ran
        }
        /// A plain row tap that selects (not the rename a tap on the only selected row starts), then the list has the keys.
        func focusObject(_ o: Int) async -> Bool {
            if app.listSelection == [.object(o)] { app.deselectAll(); _ = await wait(3) { app.listSelection.isEmpty } }
            let t = await tapRow("object-\(o)")
            return await wait(4) { app.listSelection == [.object(o)] } && t && vc.listKeysActive
        }
        func state() async -> [String: Any] { await app.run("project.state") ?? [:] }
        func undoName() async -> String { JSON.string(await state(), "undo_name") }
        func undo(until done: () -> Bool, max: Int = 4) async -> Bool {
            for _ in 0..<max where !done() {
                _ = await app.run("project.undo")
                _ = await wait(3, done)
            }
            return done()
        }
        /// A key press through the list: waits for a new list.key reply; its action ("" when none came).
        func key(_ code: UIKeyboardHIDUsage, _ chars: String, _ mods: UIKeyModifierFlags = []) async -> String {
            let n = app.listKeysSent
            vc.routeKey(keyCode: code, chars: chars, mods: mods)
            _ = await wait(3) { app.listKeysSent > n }
            try? await Task.sleep(for: .milliseconds(250))
            return app.listKeysSent > n ? JSON.string(app.lastListKey, "action") : ""
        }
        func menuKey(_ a: MenuAction) async -> String {
            let n = app.listKeysSent
            vc.menuCommand(a)
            _ = await wait(3) { app.listKeysSent > n }
            try? await Task.sleep(for: .milliseconds(250))
            return app.listKeysSent > n ? JSON.string(app.lastListKey, "action") : ""
        }

        vc.win.sidebarShown = true   // a medium window folds it away when its shape changes
        vc.win.processObjectsMode = true   // D55: the object list shows under Objects only
        canvas.setView("iso"); canvas.zoom(to: "plate"); await settle(600)
        app.deselectAll(); _ = await wait(3) { !app.hasSelection && app.listSelection.isEmpty }
        let n0 = app.objects.count
        // Two filaments for the column (2.5.1 hides it with one).
        let f0 = app.filaments.count
        if f0 < 2 { app.act(Cmd.filamentCount, ["delta": 1]) }
        var two = false
        for _ in 0..<3 where !two {
            two = await wait(5) { app.filaments.count >= 2 && app.filamentColumn }
            await closeAlert(1)
        }

        if want("t26-column") {
            var notes: [String] = []
            await settle(300)
            let title = await wait(3) { frame("fila-column-title") != nil }
            let cell0 = obj(block)?.filamentCell
            let swatch = await wait(3) { frame("filament-\(block)--1") != nil && frame("filament-\(benchy)--1") != nil }
            let st0 = await state()
            let coreCell = JSON.dict(JSON.array(st0, "objects").first, "filament")
            let columnOK = two && title && swatch && JSON.bool(st0, "filament_column") && cell0 == FilamentCell(icon: 1, value: 1, hasDefault: false)
                && JSON.int(coreCell, "icon") == 1
            await screen("t26-column")
            notes.append("two \(two): filaments \(f0) → \(app.filaments.count), column \(app.filamentColumn) title \(title) swatches \(swatch), block cell \(cell0.map { "\($0.icon)/\($0.value)/\($0.hasDefault)" } ?? "nil") core \(coreCell) \(columnOK)")
            // The block's cell editor: the next entry (filament 2) through list.set_filament.
            let ran = FlowTargets.shared.activate("filament-\(block)--1")
            let set2 = await wait(5) { obj(block)?.filamentCell?.value == 2 && obj(block)?.filamentCell?.icon == 2 }
            let u = await undoName()
            let core2 = JSON.int(JSON.dict(JSON.array(await state(), "objects").first, "filament"), "value")
            await settle(300)
            await screen("t26-column-edit")
            let editOK = ran && set2 && core2 == 2 && u == "Change Filament"
            notes.append("cell editor \(ran) → block filament \(obj(block)?.filamentCell?.value ?? -1) core \(core2), undo \"\(u)\" \(editOK)")
            let back = await undo(until: { obj(block)?.filamentCell?.value == 1 })
            notes.append("undone \(back)")
            check("t26-column", columnOK && editOK && back, notes.joined(separator: "; "))
        }

        if want("t26-keys") {
            var notes: [String] = []
            var ok = two
            // 2 then 1: the block's filament (the list's accelerators 1-9).
            let f1 = await focusObject(block)
            let a2 = await key(.keyboard2, "2")
            let d2 = await wait(4) { obj(block)?.filamentCell?.value == 2 }
            let a1 = await key(.keyboard1, "1")
            let d1 = await wait(4) { obj(block)?.filamentCell?.value == 1 }
            ok = ok && f1 && a2 == "filament" && d2 && a1 == "filament" && d1
            notes.append("two \(two), focus \(f1) (\(lastHit)); 2 → \(a2) \(d2), 1 → \(a1) \(d1)")
            // + / -: one instance more, then less (Shift+= types +).
            let ap = await key(.keyboardEqualSign, "+", .shift)
            let i2 = await wait(4) { obj(block)?.instances == 2 }
            let uInc = await undoName()
            let am = await key(.keyboardHyphen, "-")
            let i1 = await wait(4) { obj(block)?.instances == 1 }
            ok = ok && ap == "add_instance" && i2 && uInc == "Increase Instances" && am == "remove_instance" && i1
            notes.append("+ → \(ap) instances 2 \(i2) undo \"\(uInc)\", - → \(am) instances 1 \(i1)")
            // Down / Up in the rows shown.
            _ = await focusObject(block)
            let visible = app.listVisibleRows(collapsed: vc.win.collapsedPlates)
            let at = visible.firstIndex { JSON.string($0, "kind") == "object" && JSON.int($0, "obj", -1) == block } ?? -1
            let next = at >= 0 && at + 1 < visible.count ? visible[at + 1] : [:]
            let expect = JSON.string(next, "kind") == "plate" ? [] : [ListRow(next)]
            let ad = await key(.keyboardDownArrow, "")
            let down = await wait(4) { app.listSelection == expect }
            let au = await key(.keyboardUpArrow, "")
            let up = await wait(4) { app.listSelection == [.object(block)] }
            ok = ok && ad == "down" && down && au == "up" && up
            notes.append("↓ → \(ad) \(app.listSelection == expect ? "" : "list ")\(down) (expected \(expect.map { "\($0.kind) \($0.obj)" })), ↑ → \(au) \(up)")
            // F2: the block's name in place, then object.rename.
            let af = await key(.keyboardF2, "")
            let editing = await wait(3) { app.renamingRow == .object(block) }
            _ = await wait(3) { anyView("rename-field") is UITextField }
            var renamed = false, uRen = ""
            let name0 = obj(block)?.name ?? ""
            if let tf = anyView("rename-field") as? UITextField {
                tf.text = "t26-renamed"
                _ = tf.delegate?.textFieldShouldReturn?(tf)
                renamed = await wait(4) { obj(block)?.name == "t26-renamed" && app.renamingRow == nil }
                uRen = await undoName()
            }
            await screen("t26-f2")
            let renBack = await undo(until: { obj(block)?.name == name0 })
            ok = ok && af == "rename" && editing && renamed && uRen == "Rename Object" && renBack
            notes.append("F2 → \(af) editing \(editing), renamed \(renamed) undo \"\(uRen)\", back \(renBack)")
            // Cmd+A: every object.
            _ = await focusObject(block)
            let aa = await menuKey(.selectAll)
            let all = await wait(4) { app.selection == Set(app.objects.map(\.id)) }
            ok = ok && aa == "select_all" && all
            notes.append("⌘A → \(aa) selection \(app.selection.sorted()) \(all)")
            // Cmd+C, Cmd+V: a copy of the block; Delete on its row removes it.
            _ = await focusObject(block)
            let ac = await menuKey(.copy)
            let av = await menuKey(.paste)
            let pasted = await wait(6) { app.objects.count == n0 + 1 }
            await closeAlert(1)
            let copyId = app.objects.count == n0 + 1 ? app.objects.last!.id : -1
            var ax = "", deleted = false
            if copyId >= 0, await focusObject(copyId) {
                ax = await menuKey(.deleteSelected)
                deleted = await wait(5) { app.objects.count == n0 }
            }
            ok = ok && ac == "copy" && av == "paste" && pasted && ax == "delete_selected" && deleted
            notes.append("⌘C → \(ac), ⌘V → \(av) objects \(n0 + 1) \(pasted), ⌫ on object-\(copyId) → \(ax) objects \(app.objects.count) \(deleted)")
            check("t26-keys", ok, notes.joined(separator: "; "))
        }

        if want("t26-info") {
            var notes: [String] = []
            // One object: name, size, volume, triangles.
            _ = await focusObject(block)
            let one = await wait(4) { app.objectInfo.map { !$0.multi && $0.text.hasPrefix("Object name: ") } == true }
            await settle(300)
            let shown1 = frame("object-info") != nil
            let text1 = app.objectInfo?.text ?? "-"
            await screen("t26-info-one")
            // Two: the count alone.
            app.select(object: block); _ = await wait(3) { app.selection == [block] }
            app.select(object: benchy, add: true)
            let multi = await wait(4) { app.objectInfo.map { $0.multi && $0.text == "Number of currently selected objects: 2\n" && !$0.warning } == true }
            await settle(300)
            let label = (anyView("object-info-text") as? UILabel)?.text
            let shown2 = frame("object-info") != nil
            await screen("t26-info-multi")
            // Preview: hidden (2.5.1 hides it outside the 3D view). The tab slices the plate (no valid result): back to
            // Prepare after that slice, or its end switches to Preview again (the desktop's finished slice).
            vc.win.tab = .preview
            await settle(600)
            let hidden = frame("object-info") == nil
            _ = await wait(120) { !app.slice.isRunning }
            await closeAlert(1)
            vc.win.tab = .prepare
            await settle(600)
            _ = await wait(3) { vc.win.tab == .prepare && frame("object-info") != nil }
            let infoOK = one && shown1 && multi && shown2 && hidden
            notes.append("one \(one) shown \(shown1) \"\(text1.replacingOccurrences(of: "\n", with: " | ").prefix(90))\"; two \(multi) shown \(shown2) label \(label ?? "n/a"); Preview hidden \(hidden)")

            // The block over the plate's right edge: the canvas error naming it.
            app.select(object: block); _ = await wait(3) { app.selection == [block] }
            let st = await state()
            let off = JSON.doubles(JSON.array(JSON.array(st, "objects").first, "instances").first, "offset")
            let bed = await app.bedShape()
            let size = JSON.doubles(bed, "size"), origin = JSON.doubles(bed, "origin")
            var outOK = false
            if off.count == 3, size.count == 2 {
                let maxX = size[0] - (origin.first ?? 0)
                _ = await app.run(Cmd.selectionTranslate, ["delta": [maxX - off[0], 0.0, 0.0]])
                let warned = await wait(5) { !app.outsideWarning.isEmpty }
                await settle(400)
                let text = app.outsideWarning
                let name = obj(block)?.name ?? "?"
                let notice = await wait(3) { frame("outside-warning") != nil }
                await screen("t26-outside")
                let named = text.hasPrefix("Following objects are laid over the boundary of plate or exceeds the height limit:") && text.contains(name)
                let back = await undo(until: { app.outsideWarning.isEmpty })
                await settle(300)
                let gone = frame("outside-warning") == nil
                outOK = warned && named && notice && back && gone
                notes.append("tab \(vc.win.tab), moved to x=\(Int(maxX)) → warning \(warned) named \(named) notice \(notice) \"\(text.replacingOccurrences(of: "\n", with: " | ").prefix(110))\"; undone \(back) gone \(gone)")
            } else { notes.append("no offset / bed (\(off), \(size))") }
            check("t26-info", infoOK && outOK, notes.joined(separator: "; "))
        }
        if f0 < 2 && app.filaments.count > f0 { app.act(Cmd.filamentCount, ["delta": -1]); _ = await wait(6) { app.filaments.count == f0 } }
        await closeAlert(1)
        vc.win.objectListKeys = false
        app.deselectAll()
    }
}

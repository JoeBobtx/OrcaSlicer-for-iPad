import UIKit

/// FLOW_ONLY=t14 (feature list T14): the object menu in 2.5.1's layout (Instances / Transform / Modify / More
/// submenus, "Mirror:" and "Split:" as section labels), opened by a real long press on Benchy and its rows tapped by
/// a real SyntheticTouch finger; Clone's CloneDialog (from the menu and from Edit ▸ Clone Selected) driven through
/// FlowTargets; Add Modifier's shapes added and checked in the object list's parts. Everything is undone.
extension ScriptedFlow {
    static let t14Steps = ["t14-menu", "t14-clone", "t14-modifier"]

    static func partCT14(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, let benchy = app.objects.last?.id else {
            for s in t14Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core builds the menu" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas, vp = canvas.viewport!
        func settle(_ ms: Int = 500) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func obj() -> ObjectItem? { app.objects.first { $0.id == benchy } }
        func closeTip() async {
            let tip = await wait(1.5) { vc.topPresenter is UIAlertController }
            if tip { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        func dismissMenu() async {
            for i in canvas.interactions { (i as? UIContextMenuInteraction)?.dismissMenu() }
            _ = await wait(3) { menuLabels(vc).isEmpty }
            await settle(300)
        }

        // The menu's elements as UIKit gets them (the same items the long press shows).
        func actions(_ els: [UIMenuElement]) -> [UIAction] {
            els.flatMap { el -> [UIAction] in (el as? UIMenu).map { actions($0.children) } ?? [el as? UIAction].compactMap { $0 } }
        }
        func submenus(_ els: [UIMenuElement]) -> [UIMenu] {   // the titled submenus at this level (inside inline sections)
            els.flatMap { el -> [UIMenu] in
                guard let m = el as? UIMenu else { return [] }
                return m.options.contains(.displayInline) ? submenus(m.children) : [m]
            }
        }
        func ids(_ els: [UIMenuElement]) -> [String] { actions(els).compactMap(\.accessibilityIdentifier).map { String($0.dropFirst(5)) } }

        // A point on Benchy that the canvas (not a panel or bar) takes: the long press lands there.
        func benchyPoint() async -> CGPoint? {
            canvas.setView("iso"); canvas.zoom(to: "plate"); await settle(800)
            let b = canvas.bounds
            var pts: [CGPoint] = []
            for y in stride(from: b.minY + 40, to: b.maxY - 40, by: 12) {
                for x in stride(from: b.minX + 40, to: b.maxX - 40, by: 12) {
                    let pick = vp.pickAt(x: x, y: y), q = CGPoint(x: x, y: y)
                    guard JSON.string(pick, "kind") == "object", JSON.int(pick, "obj") == benchy,
                          canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas else { continue }
                    pts.append(q)
                }
            }
            return pts.isEmpty ? nil : pts[pts.count / 2]
        }
        // A real long press (a finger held 1.3 s): the menu for the press's selection opens.
        let touch = SyntheticTouch(canvas)
        func longPress(_ p: CGPoint) async -> [String] {
            touch.down(0, at: p); try? await Task.sleep(for: .milliseconds(1300)); touch.up(0)
            _ = await wait(4) { menuLabels(vc).contains("Clone") }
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
        // A SwiftUI control of the clone dialog (a form sheet, outside vc.view): its own action once it is on screen and uncovered.
        var lastHit = ""
        func tapDialog(_ id: String) async -> Bool {
            guard let w = vc.view.window else { return false }
            _ = await wait(3) { FlowTargets.shared.frame(id, in: w) != nil }
            guard let f = FlowTargets.shared.frame(id, in: w) else { lastHit = "\(id) not found"; return false }
            let p = CGPoint(x: f.midX, y: f.midY)
            let visible = FlowTargets.shared.isUncovered(id, at: p, in: w)
            let ran = visible && FlowTargets.shared.activate(id)
            lastHit = "\(id) uncovered \(visible), ran \(ran)"
            await settle(300)
            return ran
        }
        func dialogShown() async -> CloneDialogModel? {
            _ = await wait(4) {
                CloneDialogModel.shown != nil && !vc.topPresenter.isBeingPresented && vc.view.window.flatMap { FlowTargets.shared.frame("clone-ok", in: $0) } != nil
            }
            return CloneDialogModel.shown
        }

        app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        let press = await benchyPoint()

        if want("t14-menu") {
            // The long press selects Benchy and shows the object menu: its top level in 2.5.1's order on screen; the
            // submenus' contents (headers as section titles, never as items); a finger on Transform opens it with the
            // "Mirror:" section label over the three axes.
            var notes: [String] = []
            var shown: [String] = [], sub: [String] = []
            var subTapped = false
            if let p = press {
                shown = await longPress(p)
                await screen("t14-menu")
                subTapped = await tapRow("Transform")
                _ = await wait(3) { menuLabels(vc).contains("Along X Axis") }
                try? await Task.sleep(for: .milliseconds(400))
                sub = menuLabels(vc)
                await screen("t14-menu-transform")
                await dismissMenu()
            }
            let selected = app.selection == [benchy]
            let items = await app.menuItems()
            let expected = items.filter { !JSON.bool($0, "separator") }.map { JSON.string($0, "label") }
            let top = ["Clone", "Instances", "Center", "Drop", "Transform", "Align/Distribute", "Modify", "Delete",
                       "Add Part", "Add Negative Part", "Add Modifier", "Add Support Blocker", "Add Support Enforcer",
                       "Add Precise Seam", "Height Range Modifier", "Printable", "Auto Drop", "More"]
            let coreOrder = top.compactMap { expected.firstIndex(of: $0) }
            let coreOK = coreOrder.count == top.count && coreOrder == coreOrder.sorted()
            // On screen: the labels shown keep the core's order (a long menu scrolls, so the bottom may be off screen).
            let onScreen = shown.filter { expected.contains($0) }
            let screenOrder = onScreen.compactMap { expected.firstIndex(of: $0) }
            let screenOK = ["Clone", "Instances", "Transform", "Modify"].allSatisfy(shown.contains) && screenOrder == screenOrder.sorted()
            notes.append("press \(press.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none"), selected \(selected); on screen \(onScreen.count): \(onScreen.prefix(9).joined(separator: " | "))…")
            notes.append("core top level in 2.5.1 order \(coreOK) (\(expected.count) items)")
            // The elements UIKit gets.
            let els = vc.menuElements(items)
            let subs = submenus(els)
            func menu(_ t: String) -> UIMenu? { subs.first { $0.title == t } }
            func section(_ m: UIMenu?, _ title: String) -> [String] {
                guard let s = m?.children.compactMap({ $0 as? UIMenu }).first(where: { $0.title == title && $0.options.contains(.displayInline) }) else { return [] }
                return ids(s.children)
            }
            let mirror = section(menu("Transform"), "Mirror:"), split = section(menu("Modify"), "Split:")
            let inst = ids(menu("Instances")?.children ?? []), more = ids(menu("More")?.children ?? [])
            let modifier = ids(menu("Add Modifier")?.children ?? [])
            let noHeaderItems = !ids(els).contains { $0.hasPrefix("header:") }
            let mirrorOK = mirror == ["mirror:x", "mirror:y", "mirror:z"], splitOK = split == ["split:objects", "split:parts"]
            let instOK = ["instance_add", "instance_remove", "instances_set", "fill_bed", "instance_to_object"].allSatisfy(inst.contains)
            let moreOK = ["reload", "replace", "replace_all"].allSatisfy(more.contains)
            let shapes = ["Cube", "Cylinder", "Sphere", "Cone", "Disc", "Torus", "text", "svg"].map { "add:modifier:\($0)" }
            let modOK = shapes.allSatisfy(modifier.contains)
            let cloneItem = actions(els).first { $0.accessibilityIdentifier == "menu-clone" }
            notes.append("Transform ▸ Mirror: \(mirror); Modify ▸ Split: \(split); no header items \(noHeaderItems); Instances \(inst); More \(more); Add Modifier \(modifier.count) items \(modOK); Clone \(cloneItem?.subtitle ?? "-")")
            // On screen after the finger's tap on Transform: the section label and its items.
            let subOK = subTapped && sub.contains("Mirror:") && sub.contains("Along X Axis") && sub.contains("Scale to build volume")
            notes.append("Transform tapped \(subTapped): \(sub.filter { !$0.isEmpty }.joined(separator: " | "))")
            check("t14-menu", press != nil && selected && coreOK && screenOK && mirrorOK && splitOK && noHeaderItems && instOK && moreOK &&
                    modOK && cloneItem != nil && subOK, notes.joined(separator: "; "))
        }

        if want("t14-clone") {
            // The menu's Clone (a finger on its row) opens CloneDialog; + makes 2 copies, arrange off, OK: two objects
            // more, the last copy selected; one undo takes both away. Edit ▸ Clone Selected opens the same dialog:
            // Cancel changes nothing, Fill fills the bed with Benchy's instances (undone).
            var notes: [String] = []
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            let n0 = app.objects.count
            var rowTapped = false, dialog: CloneDialogModel?
            if let p = press {
                _ = await longPress(p)
                rowTapped = await tapRow("Clone")
                dialog = await dialogShown()
            }
            let spec = dialog.map { "\"\($0.title)\" \"\($0.label)\" \($0.copies) in \($0.range), arrange \($0.arrange), first \"\($0.firstLabel)\"" } ?? "no dialog"
            await screen("t14-clone-dialog")
            let upTap = await tapDialog("clone-count-up")
            let two = dialog?.copies == 2
            let arrange0 = dialog?.arrange ?? false
            var arrangeOff = !arrange0
            var arrangeHit = "untouched"
            if arrange0 { _ = await tapDialog("clone-arrange"); arrangeHit = lastHit; arrangeOff = dialog?.arrange == false }
            let okTap = await tapDialog("clone-ok")
            let okHit = lastHit
            let cloned = await wait(8) { app.objects.count == n0 + 2 }
            let gone = await wait(3) { CloneDialogModel.shown == nil && !(vc.topPresenter.view.accessibilityIdentifier == "cloneCount") }
            let last = app.objects.map(\.id).max() ?? -1
            let lastSelected = cloned && app.selection == [last]
            await settle(400)
            await screen("t14-cloned")
            if CloneDialogModel.shown != nil { vc.topPresenter.dismiss(animated: false); CloneDialogModel.shown = nil }
            if cloned { app.undo() }
            let undone = await wait(5) { app.objects.count == n0 }
            notes.append("menu row tapped \(rowTapped), dialog \(spec); + \(upTap) → 2 \(two); arrange was \(arrange0), off \(arrangeOff) (\(arrangeHit)); OK \(okHit); objects \(n0) → \(n0 + (cloned ? 2 : 0)) \(cloned), dialog gone \(gone), last copy selected \(lastSelected) (\(app.selection.sorted())); one undo → \(app.objects.count) \(undone)")

            // Edit ▸ Clone Selected.
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            vc.perform(.cloneSelected)
            let edit = await dialogShown()
            let cancelTap = await tapDialog("clone-cancel")
            let closed = await wait(3) { CloneDialogModel.shown == nil && !vc.topPresenter.isBeingDismissed }
            let cancelled = closed && app.objects.count == n0
            if CloneDialogModel.shown != nil { vc.topPresenter.dismiss(animated: false); CloneDialogModel.shown = nil; await settle(400) }
            await settle(400)
            let i0 = obj()?.instances ?? 0
            vc.perform(.cloneSelected)
            let edit2 = await dialogShown()
            let fillTap = await tapDialog("clone-fill")
            let filled = await wait(20) { (obj()?.instances ?? 0) > i0 && !app.busy }
            let i1 = obj()?.instances ?? 0
            if CloneDialogModel.shown != nil { vc.topPresenter.dismiss(animated: false); CloneDialogModel.shown = nil }
            await settle(400)
            await screen("t14-fill-bed")
            var undos = 0
            while (obj()?.instances ?? 0) != i0 && undos < 3 { app.undo(); undos += 1; _ = await wait(5) { (obj()?.instances ?? 0) == i0 } }
            let back = (obj()?.instances ?? 0) == i0 && app.objects.count == n0
            notes.append("Edit ▸ Clone Selected: dialog \(edit != nil), Cancel \(cancelTap) unchanged \(cancelled); again \(edit2 != nil), Fill \(fillTap): instances \(i0) → \(i1) \(filled); \(undos) undo(s) back \(back)")
            check("t14-clone", rowTapped && dialog != nil && dialog?.range == 1...1000 && upTap && two && arrangeOff && okTap && cloned && gone &&
                    lastSelected && undone && edit != nil && cancelTap && cancelled && edit2 != nil && fillTap && filled && back,
                  notes.joined(separator: "; "))
        }

        if want("t14-modifier") {
            // Add Modifier ▸ Cylinder by finger (long press, the submenu's row, the shape's row): a modifier part in
            // Benchy's part list; then each other shape from the same menu's actions; each undone.
            var notes: [String] = []
            func parts() -> [PartItem] { obj()?.parts ?? [] }
            let p0 = parts().count
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            var fingerOK = false
            if let p = press {
                _ = await longPress(p)
                let subTap = await tapRow("Add Modifier")
                _ = await wait(3) { menuLabels(vc).contains("Cylinder") }
                try? await Task.sleep(for: .milliseconds(300))
                await screen("t14-add-modifier")
                let shapeTap = await tapRow("Cylinder")
                let added = await wait(5) { parts().count == p0 + 1 }
                await closeTip()
                let m = parts().first { $0.type == "modifier" }
                let listed = obj()?.showsParts == true
                await settle(400)
                await screen("t14-modifier")
                app.undo()
                let undone = await wait(5) { parts().count == p0 }
                fingerOK = subTap && shapeTap && added && m?.name.contains("Cylinder") == true && listed && undone
                notes.append("finger: Add Modifier \(subTap), Cylinder \(shapeTap): parts \(p0) → \(p0 + (added ? 1 : 0)), modifier \"\(m?.name ?? "-")\" listed \(listed); undo \(undone)")
            }
            var shapesOK = true
            for shape in ["Cube", "Sphere", "Cone", "Disc", "Torus"] {
                app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
                let els = vc.menuElements(await app.menuItems())
                guard let a = actions(els).first(where: { $0.accessibilityIdentifier == "menu-add:modifier:\(shape)" }),
                      !a.attributes.contains(.disabled) else { shapesOK = false; notes.append("\(shape): not offered"); continue }
                a.performWithSender(nil, target: nil)
                let added = await wait(5) { parts().count == p0 + 1 }
                await closeTip()
                let m = parts().first { $0.type == "modifier" }
                app.undo()
                let undone = await wait(5) { parts().count == p0 }
                let ok = added && m?.name.contains(shape) == true && undone
                shapesOK = shapesOK && ok
                notes.append("\(shape) → \"\(m?.name ?? "-")\" \(ok)")
            }
            check("t14-modifier", fingerOK && shapesOK && parts().count == p0, notes.joined(separator: "; "))
        }
        app.deselectAll()
    }
}

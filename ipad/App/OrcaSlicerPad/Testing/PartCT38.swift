import UIKit

/// FLOW_ONLY=t38 (feature list T38): the sidebar's filament slots on the core's T38 commands.
/// - t38-edit: the slot's edit button as filaments.state.edit_button says: one filament, the "edit" icon, a finger on it
///   opens the Filament settings with the slot bound (filaments.state.editing); two filaments on a SEMM printer, the
///   filament menu (menu.get {filament}: Edit, Merge with, Decompose Color, Delete) from a finger on the button; its Edit
///   opens the settings; slot 2's Delete removes the slot (the {presets, project} reply updates the sidebar).
/// - t38-delete: three slots on a SEMM printer coloured red / green / blue, object 1 on filament 3 and the last object on 2;
///   slot 1's filament menu Delete (filaments.delete, 2.5.1 Sidebar::delete_filament + ObjectList's remap): two slots left,
///   green / blue; the objects follow (3 → 2, 2 → 1) in the list and in the core; everything is put back.
/// - t38-combo: the filament combo ends with "Add/Remove filament" (a finger on it opens the filament set), the printer
///   combo with "Select/Remove printers (system presets)" (opens the printer selection) and "Create printer".
/// - t38-flush: two filaments on a SEMM printer show "Flushing volumes"; a finger on it opens the native table
///   (flushing.init: cell = round(raw x multiplier), diagonal 0); a cell typed into turns orange, OK (flushing.store) closes
///   it and the button warns (flush_modified); reopened, the cell reads back; Re-calculate (flushing.update) puts the
///   calculated value back and OK clears the warning; Cancel (flushing.close) after an edit stores nothing.
/// - t38-color: slot 1's swatch (its flow target) opens the colour picker ("Color Picker", OK / Cancel) on
///   presets.filament_color_get's `primary`; Cancel with another colour chosen changes nothing; a new colour and OK send
///   presets.filament_color: the slot's colour in the sidebar and in the core becomes it; the old colour is put back.
/// - t38-mixed: with 2 filaments, "Add Mixed Filament" (its flow target) asks mixed_filament: the sheet opens on materials
///   1 + 2 at 50/50 with the core's blend as preview; OK adds the slot (the title row replaces the button, the row reads
///   1 + 2 at 50 %); the row edits it (ratio 70 -> 70/30 in the core's state); the title row's add then Cancel adds
///   nothing; add again + "remove last" go 2 -> 1; "remove all" asks "Remove 1 mixed filament?" and Yes empties the panel.
/// - t38-printer: the printer combo's "Create printer" (combo:create_printer -> {ui: "create_printer"}) opens the sheet on
///   the core's vendors / nozzles; Next with an empty custom model gets the dialog's message and stays on page 1; a custom
///   "Flowtest Cube" 220 x 220 x 250 goes to page 2; a vendor's printer gives filament and process lists; Create with one
///   of each makes "Flowtest Cube 0.4 nozzle" (overwrite / rewrite asked on a rerun: Yes; "Printer Created": Cancel); the
///   old printer is selected again.
extension ScriptedFlow {
    static let t38Steps = ["t38-color", "t38-edit", "t38-delete", "t38-combo", "t38-flush", "t38-mixed", "t38-printer", "t35-flush-options"]

    static func partCT38(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, !app.filaments.isEmpty else {
            for s in t38Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: no filament colour commands" : "no filament slots") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        // The slots an earlier run left in the app's data: these steps start from one filament.
        for _ in 0..<16 where app.filaments.contains(where: \.mixed) { _ = await app.run("mixed.delete_last"); await app.refreshPresets() }
        for _ in 0..<32 where app.filaments.filter({ !$0.mixed }).count > 1 {
            _ = await app.run(Cmd.filamentCount, ["delta": -1]); await app.refreshPresets()
        }
        if want("t38-color") {
            let slot = 0
            func corePrimary() async -> String { JSON.string(await app.run("presets.filament_color_get", ["slot": slot]), "primary").uppercased() }
            func shownColor() -> String { app.filaments.first { $0.id == slot }?.color.uppercased() ?? "-" }
            func open() async -> FilamentColorPicker? {
                guard let w = vc.view.window else { return nil }
                _ = await wait(4) { FlowTargets.shared.frame("filament-color-\(slot)", in: w) != nil }
                FlowTargets.shared.scrollIntoView("filament-color-\(slot)")
                guard FlowTargets.shared.activate("filament-color-\(slot)") else { return nil }
                _ = await wait(6) {
                    guard let p = FilamentColorPicker.shown else { return false }
                    return p.nav.presentingViewController != nil && !p.nav.isBeingPresented
                }
                return FilamentColorPicker.shown
            }
            func closed(_ p: FilamentColorPicker?) async -> Bool {
                await wait(4) { FilamentColorPicker.shown == nil && (p?.nav.presentingViewController == nil) }
            }
            let start = await corePrimary()
            let target = start == "#12AB34" ? "#C83264" : "#12AB34"

            // Cancel: another colour chosen, nothing written.
            let p1 = await open()
            let starts = p1.map { "\($0.start) / \($0.picker.selectedColor.hexRGB) / \($0.picker.title ?? "-")" } ?? "no picker"
            let startOK = p1.map { $0.start == start && $0.picker.selectedColor.hexRGB == start && $0.picker.title == "Color Picker" } ?? false
            await screen("t38-color-picker")
            p1?.picker.selectedColor = UIColor(hex: target) ?? .green
            p1?.finish(ok: false)
            let closed1 = await closed(p1)
            try? await Task.sleep(for: .milliseconds(500))
            let after1 = await corePrimary()
            let cancelOK = closed1 && after1 == start && shownColor() == start

            // OK with a new colour: the core and the sidebar take it.
            let p2 = await open()
            p2?.picker.selectedColor = UIColor(hex: target) ?? .green
            p2?.finish(ok: true)
            let closed2 = await closed(p2)
            let sidebar = await wait(6) { shownColor() == target }
            let after2 = await corePrimary()
            await screen("t38-color-ok")
            let okOK = p2 != nil && closed2 && sidebar && after2 == target

            // Put the old colour back (the same command).
            _ = await app.run("presets.filament_color", ["slot": slot, "color": start])
            await app.refreshPresets()
            let back = await wait(4) { shownColor() == start }
            check("t38-color", startOK && cancelOK && okOK && back,
                  "picker \(p1 != nil) start \(starts) (core \(start)) \(startOK); Cancel with \(target): closed \(closed1), core \(after1), sidebar \(shownColor()) \(cancelOK); "
                  + "OK \(target): closed \(closed2), sidebar \(sidebar), core \(after2) \(okOK); restored \(back)")
        }
        if want("t38-edit") { await t38Edit(vc) }
        if want("t38-delete") { await t38Delete(vc) }
        if want("t38-combo") { await t38Combo(vc) }
        if want("t38-flush") { await t38Flush(vc) }
        if want("t38-mixed") { await t38Mixed(vc) }
        if want("t38-printer") { await t38Printer(vc) }
        if want("t35-flush-options") { await t35FlushOptions(vc) }
    }

    /// t35-flush-options (core 0fc5432, 2.5.1 append_menu_items_flush_options): two filaments on the plate (the first
    /// object on filament 2) and the prime tower on: the object menu has "Flush Options" right after "Change filament"
    /// with the check items "Flush into objects' infill" / "this object" / "objects' support" (flush:0..2), drawn as a
    /// submenu of UIActions whose state follows `checked`; menu.run flush:1 turns its tick over, and again back.
    static func t35FlushOptions(_ vc: MainViewController) async {
        let app = vc.app
        // Its own state, whatever ran before (2.5.1 shows the item only when the selection lies on the current plate
        // and that plate's objects use 2+ filaments): a plate with two objects (the current one if it has them) made
        // current, its first object on filament 2 and its second on filament 1; plate and filaments restored after.
        let plate0 = app.currentPlate
        func on(_ p: Int) -> [Int] { app.objects.filter { $0.plate == p }.map(\.id) }
        let plate = on(plate0).count >= 2 ? plate0 : ((0..<app.plateCount).first { on($0).count >= 2 } ?? plate0)
        if plate != plate0 { app.selectPlate(plate); _ = await wait(4) { app.currentPlate == plate } }
        // No plate with two objects (the smoke's end left one per plate): cubes added onto the current plate,
        // deleted again after.
        let had = Set(app.objects.map(\.id))
        if on(plate).count < 2 {
            for _ in on(plate).count..<2 { _ = await app.run("object.add_shape", ["shape": "Cube"]) }
            _ = await wait(8) { on(plate).count >= 2 }
        }
        let added = app.objects.map(\.id).filter { !had.contains($0) }
        let ids = on(plate)
        guard ids.count >= 2 else {
            check("t35-flush-options", false, "needs a plate with two objects (objects per plate \((0..<app.plateCount).map { on($0).count }))"); return
        }
        let a = ids[0], b = ids[1]
        var notes: [String] = []
        func cell(_ id: Int) -> Int { app.objects.first { $0.id == id }?.filamentCell?.value ?? -1 }
        let cellA0 = cell(a), cellB0 = cell(b)
        let s = await t38MultiSetup(vc)
        let tower0 = JSON.dict(await app.run("config.get", ["type": "print"]), "values")["enable_prime_tower"].map { "\($0)" } ?? "0"
        if tower0 != "1" && tower0 != "true" { _ = await app.run("config.set", ["type": "print", "key": "enable_prime_tower", "value": "1"]) }
        await app.listSetFilament(.object(a), 2)
        await app.listSetFilament(.object(b), 1)
        _ = await wait(4) { cell(a) == 2 && cell(b) == 1 }
        notes.append("plate \(plate + 1) (was \(plate0 + 1)): objects \(a) on \(cell(a)), \(b) on \(cell(b))")
        app.select(object: a); _ = await wait(3) { app.selection == [a] }
        func node(_ items: [[String: Any]]) -> (index: Int, node: [String: Any])? {
            items.enumerated().first { JSON.string($0.element, "label") == "Flush Options" }.map { ($0.offset, $0.element) }
        }
        let items = await app.menuItems()
        let labels = items.map { JSON.string($0, "label") }
        var ok = false
        if let (i, n) = node(items) {
            let afterChange = i > 0 && labels[..<i].last(where: { !$0.isEmpty })?.lowercased() == "change filament"   // 2.5.1 MenuFactory: "Change Filament"
            let kids = JSON.array(n, "children")
            let ids = kids.map { JSON.string($0, "id") }, checked = kids.map { JSON.bool($0, "checked") }
            // the app's submenu: UIActions with the core's ticks
            // (separators group the items into inline sections, so look inside them)
            func find(_ els: [UIMenuElement]) -> UIMenu? {
                for case let m as UIMenu in els { if m.title == "Flush Options" { return m }; if let f = find(m.children) { return f } }
                return nil
            }
            let sub = find(vc.coreMenuElements(items))
            func actions(_ els: [UIMenuElement]) -> [UIAction] { els.flatMap { ($0 as? UIMenu).map { actions($0.children) } ?? [$0 as? UIAction].compactMap { $0 } } }
            let states = actions(sub?.children ?? []).map(\.state)
            let drawn = states.count == 3 && zip(states, checked).allSatisfy { ($0 == .on) == $1 }
            _ = await app.menuRun("flush:1")
            let k1 = JSON.array(node(await app.menuItems())?.node ?? [:], "children").map { JSON.bool($0, "checked") }
            let turned = k1.count == 3 && k1[1] != checked[1]
            _ = await app.menuRun("flush:1")
            let k2 = JSON.array(node(await app.menuItems())?.node ?? [:], "children").map { JSON.bool($0, "checked") }
            let back = k2 == checked
            notes.append("“Flush Options” after “Change filament” \(afterChange): \(kids.map { JSON.string($0, "label") }) ids \(ids) checked \(checked) "
                         + "enabled \(kids.map { JSON.bool($0, "enabled") }); submenu drawn \(drawn) (\(states.map { $0 == .on ? "on" : "off" })); "
                         + "flush:1 → \(k1) \(turned), back \(k2) \(back)")
            ok = afterChange && ids == ["flush:0", "flush:1", "flush:2"] && drawn && turned && back
        } else { notes.append("no Flush Options in the object menu: \(labels)") }
        if cellA0 >= 1 { await app.listSetFilament(.object(a), cellA0) }
        if cellB0 >= 1 { await app.listSetFilament(.object(b), cellB0) }
        if app.currentPlate != plate0 { app.selectPlate(plate0); _ = await wait(4) { app.currentPlate == plate0 } }
        if tower0 != "1" && tower0 != "true" { _ = await app.run("config.set", ["type": "print", "key": "enable_prime_tower", "value": tower0]) }
        let restored = await t38MultiRestore(vc, s)
        notes.append("restored \(restored), object 1 on \(cell(a))")
        if !added.isEmpty {
            for id in added.sorted(by: >) {
                app.select(object: id); _ = await wait(3) { app.selection == [id] }
                app.deleteSelected(); _ = await wait(4) { app.objects.count <= had.count + added.filter { $0 < id }.count }
            }
            notes.append("\(added.count) cube(s) added for it, deleted: \(app.objects.count == had.count)")
        }
        app.deselectAll()
        check("t35-flush-options", ok && restored, notes.joined(separator: "; "))
    }
}

// MARK: T38 helpers (a sidebar view by identifier; a menu row's label, scrolled into view)
extension ScriptedFlow {
    /// The view with this identifier when a touch at its middle would reach it.
    @MainActor static func t38View(_ vc: MainViewController, _ id: String) -> UIView? {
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

    @MainActor static func t38MenuViews(_ vc: MainViewController) -> [UIView] {
        func walk(_ v: UIView) -> [UIView] { NSStringFromClass(type(of: v)).contains("ContextMenu") ? [v] : v.subviews.flatMap(walk) }
        return (vc.view.window?.windowScene?.windows ?? []).flatMap(walk)
    }

    @MainActor static func t38MenuLabel(_ vc: MainViewController, _ text: String) -> UILabel? {
        func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }
        return t38MenuViews(vc).flatMap(all).compactMap { $0 as? UILabel }.filter { $0.text == text && !$0.isHidden && $0.alpha > 0.01 }.last
    }

    /// The menu row's label inside its scroll view's visible part, the menu scrolled until it shows (a long preset list).
    @MainActor static func t38RevealMenuLabel(_ vc: MainViewController, _ text: String) async -> UILabel? {
        func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }
        func onScreen(_ l: UILabel) -> Bool {
            var v: UIView? = l.superview
            while let x = v, !(x is UIScrollView) { v = x.superview }
            guard let sv = v as? UIScrollView else { return true }
            let r = l.convert(l.bounds, to: sv), inset = sv.adjustedContentInset
            let shown = sv.bounds.inset(by: UIEdgeInsets(top: inset.top + 6, left: 0, bottom: inset.bottom + 6, right: 0))
            return shown.contains(CGPoint(x: r.midX, y: r.midY))
        }
        if let l = t38MenuLabel(vc, text), onScreen(l) { return l }
        let scrolls = t38MenuViews(vc).flatMap(all).compactMap { $0 as? UIScrollView }.filter {
            // a menu's list may be as tall as the window, its visible part cut by the insets
            $0.contentSize.height + $0.adjustedContentInset.top + $0.adjustedContentInset.bottom > $0.bounds.height + 1
        }
        for sv in scrolls {
            let top = -sv.adjustedContentInset.top, bottom = sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom
            var y = top
            while true {
                sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: y), animated: false)
                sv.layoutIfNeeded()
                try? await Task.sleep(for: .milliseconds(150))
                if let l = t38MenuLabel(vc, text), onScreen(l) { return l }
                if y >= bottom { break }
                y = min(bottom, y + max(44, sv.bounds.height * 0.6))
            }
        }
        return nil
    }

    /// A finger on a menu row (scrolled into view first).
    @MainActor static func t38TapMenuRow(_ vc: MainViewController, _ text: String) async -> Bool {
        try? await Task.sleep(for: .milliseconds(600))   // the menu's appear animation
        guard let l = await t38RevealMenuLabel(vc, text) else { return false }
        let t = SyntheticTouch(l)
        t.down(0, at: CGPoint(x: l.bounds.midX, y: l.bounds.midY)); try? await Task.sleep(for: .milliseconds(120)); t.up(0)
        return true
    }

    @MainActor static func t38CloseMenus(_ vc: MainViewController) async {
        guard !menuLabels(vc).isEmpty else { return }
        await SyntheticTouch(vc.view).tap(at: CGPoint(x: vc.view.bounds.midX, y: vc.view.bounds.midY))
        _ = await wait(3) { menuLabels(vc).isEmpty }
        try? await Task.sleep(for: .milliseconds(300))
    }

    /// A shown flow target's own action: synthetic touches don't reach SwiftUI Buttons inside the sidebar's scroll view
    /// (a Menu opens, a Button doesn't fire), so a shown, on-screen control runs its action, as the other flows do.
    @MainActor static func t38Touch(_ vc: MainViewController, _ id: String) async -> String {
        FlowTargets.shared.scrollIntoView(id)
        guard let w = vc.view.window else { return "missing" }
        _ = await wait(3) { FlowTargets.shared.frame(id, in: w) != nil }
        guard let f = FlowTargets.shared.frame(id, in: w), f.width > 0, w.bounds.contains(CGPoint(x: f.midX, y: f.midY)) else { return "missing" }
        return FlowTargets.shared.activate(id) ? "shown" : "missing"
    }

    @MainActor static func t38SettingsShown(_ vc: MainViewController) -> Bool {
        let top = vc.topPresenter
        return top !== vc && top.view.accessibilityIdentifier == "settingsSheet" && !top.isBeingPresented
    }

    @MainActor static func t38CloseSheets(_ vc: MainViewController) async -> Bool {
        vc.win.filamentSet = false
        vc.win.printerSelection = false
        if vc.topPresenter !== vc, !(await wait(2) { vc.topPresenter === vc }) {
            vc.presentedViewController?.dismiss(animated: false)
        }
        return await wait(4) { vc.topPresenter === vc }
    }

    /// FLOW_ONLY=t38-edit.
    static func t38Edit(_ vc: MainViewController) async {
        let app = vc.app
        var notes: [String] = []
        func fstate() async -> [String: Any] { await app.run("filaments.state") ?? [:] }
        func physical() -> Int { app.filaments.filter { !$0.mixed }.count }
        let n0 = physical()

        // A: the button as the core says (one filament: no menu); a finger on it opens the slot's settings.
        let s0 = await fstate()
        let eb0 = JSON.dict(s0, "edit_button")
        var aOK = false
        if n0 == 1 {
            let how = await t38Touch(vc, "filament-edit-0")
            let shown = await wait(6) { t38SettingsShown(vc) }
            let editing = JSON.int(await fstate(), "editing", -9)
            await screen("t38-edit-settings")
            let closed = await t38CloseSheets(vc)
            aOK = !JSON.bool(eb0, "menu") && JSON.string(eb0, "icon") == "edit" && !app.filamentArea.editMenu
                && app.filamentArea.editIcon == "edit" && how == "shown" && shown && editing == 0 && closed
            notes.append("one filament: button \(eb0) app menu \(app.filamentArea.editMenu) icon \(app.filamentArea.editIcon); \(how) -> settings \(shown), editing \(editing), closed \(closed) \(aOK)")
        } else {
            notes.append("fixture has \(n0) filaments: one-filament check skipped")
            aOK = true
        }

        // B: two filaments on a SEMM printer: the filament menu.
        let cfg = await app.run("config.get", ["type": "printer"])
        let semmWas = JSON.dict(cfg, "values")["single_extruder_multi_material"].map { "\($0)" } ?? "0"
        if n0 < 2 { _ = await app.run(Cmd.filamentCount, ["delta": 1]) }
        if semmWas != "1" { _ = await app.run("config.set", ["type": "printer", "key": "single_extruder_multi_material", "value": "1"]) }
        await app.refreshPresets()
        let menuOn = await wait(6) { app.filamentArea.editMenu && physical() >= 2 }
        FlowTargets.shared.scrollIntoView("filament-color-0")
        _ = await wait(4) { t38View(vc, "filament-edit-0") != nil }
        var bOK = false
        let core = await app.run("menu.get", ["filament": 0])
        let items = JSON.array(core, "items").filter { !JSON.bool($0, "separator") }
        let coreLabels = items.map { JSON.string($0, "label") }
        let enabled = Dictionary(items.map { (JSON.string($0, "label"), JSON.bool($0, "enabled", true)) }, uniquingKeysWith: { a, _ in a })
        if menuOn, let b = t38View(vc, "filament-edit-0") {
            await SyntheticTouch(b).tap(at: CGPoint(x: b.bounds.midX, y: b.bounds.midY))
            _ = await wait(4) { menuLabels(vc).contains("Decompose Color") }
            try? await Task.sleep(for: .milliseconds(400))
            let shown = menuLabels(vc)
            await screen("t38-edit-menu")
            let labelsOK = JSON.string(core, "kind") == "filament" && coreLabels == ["Edit", "Merge with", "Decompose Color", "Delete"]
                && coreLabels.allSatisfy(shown.contains)
            let enabledOK = enabled["Edit"] == true && enabled["Decompose Color"] == true && enabled["Delete"] == true
            let tapped = await t38TapMenuRow(vc, "Edit")
            let settings = await wait(6) { t38SettingsShown(vc) }
            let editing = JSON.int(await fstate(), "editing", -9)
            let closed = await t38CloseSheets(vc)
            bOK = labelsOK && enabledOK && tapped && settings && editing == 0 && closed
            notes.append("SEMM 2 filaments: core \(coreLabels) enabled \(enabled); shown \(shown.filter(coreLabels.contains)) \(labelsOK); Edit tapped \(tapped) -> settings \(settings), editing \(editing), closed \(closed) \(bOK)")
        } else {
            notes.append("SEMM menu: app menu \(app.filamentArea.editMenu), filaments \(physical()), button \(t38View(vc, "filament-edit-0") != nil)")
        }

        // C: slot 2's Delete (filaments.delete through menu.run): the sidebar follows the {presets, project} reply.
        var cOK = false
        let before = physical()
        FlowTargets.shared.scrollIntoView("filament-color-1")
        _ = await wait(4) { t38View(vc, "filament-edit-1") != nil }
        if bOK, let b = t38View(vc, "filament-edit-1") {
            await SyntheticTouch(b).tap(at: CGPoint(x: b.bounds.midX, y: b.bounds.midY))
            _ = await wait(4) { menuLabels(vc).contains("Delete") }
            let tapped = await t38TapMenuRow(vc, "Delete")
            if await wait(1.5, { vc.topPresenter is UIAlertController }) { notes.append("delete asked: alert"); vc.dismissAlertForTest() }
            let dropped = await wait(6) { physical() == before - 1 }
            cOK = tapped && dropped
            notes.append("slot 2 Delete: tapped \(tapped), filaments \(before) -> \(physical()) \(cOK)")
        }
        await t38CloseMenus(vc)

        // Put back: the filament count, the printer's SEMM value, slot 1 bound.
        if physical() > n0 { _ = await app.run(Cmd.filamentCount, ["delta": n0 - physical()]) }
        if semmWas != "1" { _ = await app.run("config.set", ["type": "printer", "key": "single_extruder_multi_material", "value": semmWas]) }
        _ = await app.run("filaments.edit", ["slot": 0])
        await app.refreshPresets()
        let back = await wait(6) { physical() == n0 && app.filamentArea.editMenu == JSON.bool(eb0, "menu") }
        notes.append("restored \(back) (SEMM was \(semmWas))")
        check("t38-edit", aOK && bOK && cOK && back, notes.joined(separator: "; "))
    }

    /// FLOW_ONLY=t38-combo.
    static func t38Combo(_ vc: MainViewController) async {
        let app = vc.app
        var notes: [String] = []
        func extras(_ type: String) async -> [String] {
            JSON.array(await app.run("menu.get", ["combo": type]), "items").filter { !JSON.bool($0, "separator") }.map { JSON.string($0, "label") }
        }
        func open(_ id: String) async -> Bool {
            await t38CloseMenus(vc)
            FlowTargets.shared.scrollIntoView(id)
            _ = await wait(3) { FlowTargets.shared.frame(id, in: vc.view) != nil }
            guard let f = FlowTargets.shared.frame(id, in: vc.view) else { return false }
            await SyntheticTouch(vc.view).tap(at: CGPoint(x: f.midX, y: f.midY))
            return await wait(4) { !menuLabels(vc).isEmpty }
        }
        let fx = await extras("filament"), px = await extras("printer")
        let coreOK = fx == ["Add/Remove filament"] && px == ["Select/Remove printers (system presets)", "Create printer"]

        // The filament combo's last row opens the filament set.
        let fOpen = await open("filament-combo-0")
        try? await Task.sleep(for: .milliseconds(600))
        let fRow = await t38RevealMenuLabel(vc, fx.first ?? "-") != nil
        var fTap = false
        if fRow { fTap = await t38TapMenuRow(vc, fx.first ?? "-") }
        let fSheet = await wait(6) { vc.win.filamentSet && vc.topPresenter !== vc }
        await screen("t38-combo-filament-set")
        let fClosed = await t38CloseSheets(vc)
        let fOK = fOpen && fRow && fTap && fSheet && fClosed
        notes.append("filament combo: open \(fOpen), row \(fRow), tap \(fTap) -> filament set \(fSheet), closed \(fClosed)")

        // The printer combo's rows: Select/Remove printers opens the printer selection; Create printer is there.
        let pOpen = await open("preset-combo-printer")
        try? await Task.sleep(for: .milliseconds(600))   // the menu's appear animation
        let first = await t38RevealMenuLabel(vc, px.first ?? "-") != nil
        if !first {
            let l = t38MenuLabel(vc, px.first ?? "-"), sv = sequence(first: l as UIView?, next: { $0?.superview }).compactMap { $0 as? UIScrollView }.first
            notes.append("first row label \(l.map { l in "\(sv.map { l.convert(l.bounds, to: $0) } ?? l.frame)" } ?? "none"), visible \(sv.map { "\($0.bounds) inset \($0.adjustedContentInset) content \($0.contentSize)" } ?? "-"), rows \(menuLabels(vc).suffix(6))")
        }
        let pRows = t38MenuLabel(vc, px.last ?? "-") != nil   // the last row may sit in the menu's bottom margin
        if !pRows { notes.append("printer menu rows \(menuLabels(vc).suffix(5)), label \(t38MenuLabel(vc, px.last ?? "-") != nil)") }
        let pTap = await t38TapMenuRow(vc, px.first ?? "-")
        let pSheet = await wait(6) { vc.win.printerSelection && vc.topPresenter !== vc }
        await screen("t38-combo-printers")
        let pClosed = await t38CloseSheets(vc)
        let pOK = pOpen && pRows && pTap && pSheet && pClosed
        notes.append("printer combo: open \(pOpen), Create printer row \(pRows), Select/Remove tap \(pTap) -> selection \(pSheet), closed \(pClosed)")
        await t38CloseMenus(vc)
        check("t38-combo", coreOK && fOK && pOK, "core \(fx) / \(px) \(coreOK); " + notes.joined(separator: "; "))
    }

    /// FLOW_ONLY=t38-delete.
    static func t38Delete(_ vc: MainViewController) async {
        let app = vc.app
        func physical() -> Int { app.filaments.filter { !$0.mixed }.count }
        func colors() -> [String] { app.filaments.filter { !$0.mixed }.map { $0.color.uppercased() } }
        func cell(_ id: Int) -> Int { app.objects.first { $0.id == id }?.filamentCell?.value ?? -1 }
        guard app.objects.count >= 2, let a = app.objects.first?.id, let b = app.objects.last?.id, a != b else {
            check("t38-delete", false, "needs two objects, has \(app.objects.count)"); return
        }
        var notes: [String] = [], ok = true
        func note(_ good: Bool, _ text: String) { ok = ok && good; notes.append(text + (good ? "" : " ✗")) }
        let preset0 = app.filaments.first?.name ?? "", color0 = app.filaments.first?.color ?? "#FFFFFF"
        let cellA0 = cell(a), cellB0 = cell(b)
        let s = await t38MultiSetup(vc)
        if physical() < 3 { _ = await app.run(Cmd.filamentCount, ["delta": 3 - physical()]) }
        let rgb = ["#FF0000", "#00FF00", "#0000FF"]
        for (i, c) in rgb.enumerated() { _ = await app.run("presets.filament_color", ["slot": i, "color": c]) }
        await app.refreshPresets()
        await app.listSetFilament(.object(a), 3)
        await app.listSetFilament(.object(b), 2)
        let ready = await wait(6) { physical() == 3 && colors() == rgb && cell(a) == 3 && cell(b) == 2 && app.filamentArea.editMenu }
        note(ready, "3 slots \(colors()), objects on \(cell(a)) / \(cell(b)), menu \(app.filamentArea.editMenu)")
        // Slot 1's filament menu, its Delete row.
        FlowTargets.shared.scrollIntoView("filament-color-0")
        _ = await wait(4) { t38View(vc, "filament-edit-0") != nil }
        var tapped = false
        if ready, let btn = t38View(vc, "filament-edit-0") {
            await SyntheticTouch(btn).tap(at: CGPoint(x: btn.bounds.midX, y: btn.bounds.midY))
            _ = await wait(4) { menuLabels(vc).contains("Delete") }
            tapped = await t38TapMenuRow(vc, "Delete")
            if await wait(1.5, { vc.topPresenter is UIAlertController }) { notes.append("asked: alert"); vc.dismissAlertForTest() }
        }
        let dropped = await wait(6) { physical() == 2 }
        let followed = await wait(4) { cell(a) == 2 && cell(b) == 1 }
        await screen("t38-delete")
        let st = await app.run("project.state") ?? [:]
        let coreCells = JSON.array(st, "objects").map { JSON.int(JSON.dict($0, "filament"), "value", -1) }
        note(tapped && dropped && colors() == Array(rgb.dropFirst()), "Delete on slot 1: tapped \(tapped), slots \(physical()) \(colors())")
        note(followed && coreCells.first == 2 && coreCells.last == 1,
             "objects follow: list \(cell(a)) / \(cell(b)), core \(coreCells)")
        await t38CloseMenus(vc)
        // Put back: the objects' filaments, slot 1's preset and colour, the count and SEMM.
        if cellA0 >= 1 && cellA0 <= physical() { await app.listSetFilament(.object(a), cellA0) }
        if cellB0 >= 1 && cellB0 <= physical() { await app.listSetFilament(.object(b), cellB0) }
        let back = await t38MultiRestore(vc, s)
        if !preset0.isEmpty, app.filaments.first?.name != preset0 { await app.switchPreset(type: "filament", name: preset0, slot: 0) }
        _ = await app.run("presets.filament_color", ["slot": 0, "color": color0])
        await app.refreshPresets()
        let objectsBack = await wait(4) { (cellA0 < 1 || cell(a) == cellA0) && (cellB0 < 1 || cell(b) == cellB0) }
        note(back && objectsBack, "restored \(back), objects \(cell(a)) / \(cell(b)) (were \(cellA0) / \(cellB0)), slot 1 \(app.filaments.first?.name ?? "-") \(app.filaments.first?.color ?? "-")")
        check("t38-delete", ok, notes.joined(separator: "; "))
    }

    /// Two physical filaments on a SEMM printer (the filament menu, Flushing volumes); the start state to put back.
    static func t38MultiSetup(_ vc: MainViewController) async -> (n0: Int, semmWas: String, menuWas: Bool) {
        let app = vc.app
        func physical() -> Int { app.filaments.filter { !$0.mixed }.count }
        let n0 = physical(), menuWas = app.filamentArea.editMenu
        let cfg = await app.run("config.get", ["type": "printer"])
        let semmWas = JSON.dict(cfg, "values")["single_extruder_multi_material"].map { "\($0)" } ?? "0"
        if n0 < 2 { _ = await app.run(Cmd.filamentCount, ["delta": 2 - n0]) }
        if semmWas != "1" { _ = await app.run("config.set", ["type": "printer", "key": "single_extruder_multi_material", "value": "1"]) }
        await app.refreshPresets()
        _ = await wait(6) { app.filamentArea.editMenu && physical() >= 2 }
        return (n0, semmWas, menuWas)
    }

    static func t38MultiRestore(_ vc: MainViewController, _ s: (n0: Int, semmWas: String, menuWas: Bool)) async -> Bool {
        let app = vc.app
        func physical() -> Int { app.filaments.filter { !$0.mixed }.count }
        if physical() != s.n0 { _ = await app.run(Cmd.filamentCount, ["delta": s.n0 - physical()]) }
        if s.semmWas != "1" { _ = await app.run("config.set", ["type": "printer", "key": "single_extruder_multi_material", "value": s.semmWas]) }
        _ = await app.run("filaments.edit", ["slot": 0])
        await app.refreshPresets()
        return await wait(6) { physical() == s.n0 && app.filamentArea.editMenu == s.menuWas }
    }

    /// FLOW_ONLY=t38-flush.
    static func t38Flush(_ vc: MainViewController) async {
        let app = vc.app
        var notes: [String] = []
        let start = await t38MultiSetup(vc)
        func coreModified() async -> Bool { JSON.bool(await app.run("filaments.state"), "flush_modified") }
        func openSheet() async -> FlushingModel? {
            let how = await t38Touch(vc, "flushing-button")
            let ok = await wait(8) { vc.win.flushingVolumes && vc.topPresenter !== vc && FlushingVolumesView.open?.loaded == true }
            if how != "shown" { notes.append("open by \(how)") }
            return ok ? FlushingVolumesView.open : nil
        }
        /// A finger on the cell (focus; else the field made first responder), then digits typed into it (UIKeyInput), as
        /// the keyboard does; "model" when no field could be found (the value set through the sheet's model).
        func type(_ i: Int, _ j: Int, _ value: Int) async -> String {
            guard let w = vc.view.window else { return "no window" }
            func responder(_ x: UIView) -> UITextField? {
                if let t = x as? UITextField, t.isFirstResponder { return t }
                for s in x.subviews { if let f = responder(s) { return f } }
                return nil
            }
            func field(_ x: UIView) -> UITextField? {
                if let t = x as? UITextField { return t }
                for s in x.subviews { if let f = field(s) { return f } }
                return nil
            }
            if let v = t38View(vc, "flush-cell-\(i)-\(j)") {
                await SyntheticTouch(v).tap(at: CGPoint(x: v.bounds.midX, y: v.bounds.midY))
                if !(await wait(1.5) { responder(w) != nil }) { _ = field(v)?.becomeFirstResponder() }
            }
            guard await wait(2, { responder(w) != nil }), let tf = responder(w) else {
                FlushingVolumesView.open?.set(i, j, value); return "model"
            }
            tf.selectAll(nil); tf.insertText("\(value)")
            return "typed"
        }
        func closeKeyboard() { vc.view.window?.endEditing(true) }

        let shown0 = app.filamentArea.editMenu && FlowTargets.shared.frame("flushing-button", in: vc.view) != nil
        let mod0 = app.filamentArea.flushModified
        var aOK = false, bOK = false, cOK = false
        if shown0, let m = await openSheet() {
            // A: the table as flushing.init gives it.
            let n = m.n, mult = m.multiplier(0)
            let raw01 = m.raw.first.map { $0.count > 1 ? $0[1] : -1 } ?? -1
            let cellOK = n == 2 && m.display(0, 1) == Int(min(max((raw01 * mult).rounded(), 0), m.maxVolume(0))) && m.display(1, 1) == 0
            let def01 = m.defaultDisplay(0, 1)
            let target = def01 + 37 <= Int(m.maxVolume(0)) ? def01 + 37 : max(0, def01 - 37)
            let typed = await type(0, 1, target)
            let took = await wait(3) { m.display(0, 1) == target }
            let orange = m.tone(0, 1) == .changed
            closeKeyboard()
            await screen("t38-flush-table")
            let okHow = await t38Touch(vc, "flush-ok")
            let closed = await wait(6) { !vc.win.flushingVolumes && vc.topPresenter === vc }
            let warned = await wait(4) { app.filamentArea.flushModified }
            let coreWarn = await coreModified()
            aOK = cellOK && typed != "no window" && took && orange && okHow == "shown" && closed && warned && coreWarn
            notes.append("table n \(n) mult \(mult) cell01 \(m.display(0, 1)) default \(def01) \(cellOK); typed \(target) \(typed) \(took) orange \(orange); OK \(okHow) closed \(closed), warning app \(warned) core \(coreWarn) (before \(mod0))")

            // B: reopened, the stored value reads back; Re-calculate + OK clears the warning.
            if aOK, let m2 = await openSheet() {
                let back = m2.display(0, 1) == target
                await screen("t38-flush-warning")
                let rc = await t38Touch(vc, "flush-recalc")
                let recalc = await wait(4) { m2.display(0, 1) == m2.defaultDisplay(0, 1) }
                if m2.multiplier(0) != 1 { m2.setMultiplier(1) }
                let okHow = await t38Touch(vc, "flush-ok")
                let closed = await wait(6) { !vc.win.flushingVolumes && vc.topPresenter === vc }
                let cleared = await wait(4) { !app.filamentArea.flushModified }
                bOK = back && rc == "shown" && recalc && okHow == "shown" && closed && cleared
                notes.append("reopened: cell \(m2.display(0, 1)) \(back); Re-calculate \(rc) -> \(m2.display(0, 1)) \(recalc); OK closed \(closed), warning cleared \(cleared)")
            }

            // C: Cancel after an edit stores nothing.
            if bOK, let m3 = await openSheet() {
                let typed = await type(1, 0, m3.defaultDisplay(1, 0) + 11)
                closeKeyboard()
                let how = await t38Touch(vc, "flush-cancel")
                let closed = await wait(6) { !vc.win.flushingVolumes && vc.topPresenter === vc }
                try? await Task.sleep(for: .milliseconds(500))
                let still = !app.filamentArea.flushModified
                let core = !(await coreModified())
                cOK = typed != "no window" && how == "shown" && closed && still && core
                notes.append("Cancel after typing (\(typed)): \(how) closed \(closed), no warning app \(still) core \(core)")
            }
        } else {
            notes.append("button shown \(shown0) (menu \(app.filamentArea.editMenu))")
        }
        if vc.topPresenter !== vc { _ = await t38CloseSheets(vc); vc.win.flushingVolumes = false }
        let back = await t38MultiRestore(vc, start)
        notes.append("restored \(back)")
        check("t38-flush", aOK && bOK && cOK && back, notes.joined(separator: "; "))
    }
}

// MARK: t38-mixed (the Mixed Filament panel and its sheet)
extension ScriptedFlow {
    static func t38Mixed(_ vc: MainViewController) async {
        let app = vc.app
        var notes: [String] = []
        func physical() -> Int { app.filaments.filter { !$0.mixed }.count }
        func mixed() -> [FilamentArea.Mixed] { app.filamentArea.mixed }
        func sheet() async -> MixedFilamentModel? {
            _ = await wait(8) {
                MainViewController.shownMixed != nil && vc.topPresenter.view.accessibilityIdentifier == "coreQuestion"
                    && !vc.topPresenter.isBeingPresented
            }
            return MainViewController.shownMixed
        }
        holdQuestions = true
        defer { holdQuestions = false }
        let added = physical() < 2
        if added { _ = await app.run(Cmd.filamentCount, ["delta": 1]); await app.refreshPresets() }
        if !mixed().isEmpty {
            notes.append("fixture had \(mixed().count) mixed")
            Task { _ = await app.run(Cmd.mixedRemoveAll) }
            if await wait(6, { vc.shownQuestionKind == "message" }) { vc.answerShownQuestion("Yes") }
        }
        let ready = await wait(6) { app.filamentArea.addShown && physical() >= 2 }

        // A: "Add Mixed Filament" -> the sheet on 1 + 2 at 50/50 -> OK adds the slot.
        let howA = await t38Touch(vc, "mixed-add-button")
        let mA = await sheet()
        let startA = mA.map { "\($0.title) \($0.components) \($0.ratios) preview \($0.previewColors)" } ?? "no sheet"
        let okStart = mA.map { $0.title == "Add Mixed Filament" && $0.components == [1, 2] && $0.ratios == [50, 50] && $0.canConfirm
            && $0.previewColors.count == 1 && $0.previewColors[0].hasPrefix("#") } ?? false
        await screen("t38-mixed-sheet")
        vc.answerShownQuestion("OK")
        let addedA = await wait(8) { mixed().count == 1 && app.filamentArea.titleShown && !app.filamentArea.addShown }
        let rowA = mixed().first
        let aOK = ready && howA == "shown" && okStart && addedA && rowA?.components == [1, 2] && rowA?.ratios.map { Int(($0 * 100).rounded()) } == [50, 50]
        await screen("t38-mixed-panel")
        notes.append("A add: ready \(ready) \(howA), sheet \(startA) \(okStart); OK -> mixed \(mixed().count) title \(app.filamentArea.titleShown) row \(rowA.map { "\($0.components) \($0.ratios)" } ?? "-") \(aOK)")

        // B: the row edits the slot: ratio 70 -> 70/30.
        let howB = await t38Touch(vc, "mixed-row-0")
        let mB = await sheet()
        let editTitle = mB?.title ?? "-"
        mB?.setRatio(0, 70)
        let local = mB?.ratios ?? []
        vc.answerShownQuestion("OK")
        let editedB = await wait(8) { mixed().first?.ratios.map { Int(($0 * 100).rounded()) } == [70, 30] }
        let bOK = howB == "shown" && editTitle == "Edit Mixed Filament" && local == [70, 30] && editedB
        notes.append("B edit: \(howB) \(editTitle) set 70 -> \(local); core \(mixed().first?.ratios ?? []) \(bOK)")

        // C: the title row's add, then Cancel: nothing added.
        let howC = await t38Touch(vc, "mixed-add")
        let mC = await sheet()
        vc.answerShownQuestion("Cancel")
        try? await Task.sleep(for: .milliseconds(1500))
        let cOK = howC == "shown" && mC != nil && mixed().count == 1
        notes.append("C add + Cancel: \(howC) sheet \(mC != nil), mixed \(mixed().count) \(cOK)")

        // D: add again (OK), then "remove last": 2 -> 1.
        _ = await t38Touch(vc, "mixed-add")
        _ = await sheet()
        vc.answerShownQuestion("OK")
        let two = await wait(8) { mixed().count == 2 }
        let howD = await t38Touch(vc, "mixed-remove-last")
        let one = await wait(8) { mixed().count == 1 }
        let dOK = two && howD == "shown" && one
        notes.append("D add -> 2 \(two); remove last \(howD) -> \(mixed().count) \(dOK)")

        // E: "remove all" asks; Yes empties the panel and the add button returns.
        let howE = await t38Touch(vc, "mixed-remove-all")
        let asked = await wait(8) { vc.shownQuestionKind == "message" && vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" }
        let msg = JSON.string(app.questions.first, "message")
        await screen("t38-mixed-remove-all")
        if asked { vc.answerShownQuestion("Yes") }
        let empty = await wait(8) { mixed().isEmpty && app.filamentArea.addShown && !app.filamentArea.titleShown }
        let eOK = howE == "shown" && asked && msg == "Remove 1 mixed filament?" && empty
        notes.append("E remove all: \(howE) asked \(asked) '\(msg)'; empty \(empty) \(eOK)")

        // No sheet may be left over for the next step (the merge trial found the Add sheet still presented).
        let clear = await wait(5) { vc.topPresenter === vc && vc.presentedViewController == nil }
        var chain: [String] = []
        var pv = vc.presentedViewController
        while let p = pv { chain.append("\(type(of: p))#\(p.view.accessibilityIdentifier ?? "-")"); pv = p.presentedViewController }
        notes.append("sheets closed \(clear) [\(chain.joined(separator: " > "))] questions \(app.questions.count) \(app.questions.map { JSON.string($0, "kind") }) mixedShown \(MainViewController.shownMixed?.title ?? "-")")
        if added { _ = await app.run(Cmd.filamentCount, ["delta": -1]); await app.refreshPresets() }
        check("t38-mixed", aOK && bOK && cOK && dOK && eOK && clear, notes.joined(separator: "; "))
    }
}

// MARK: t38-printer (the printer combo's Create printer sheet)
extension ScriptedFlow {
    static func t38Printer(_ vc: MainViewController) async {
        let app = vc.app
        var notes: [String] = []
        holdQuestions = true
        defer { holdQuestions = false }
        let before = app.printer?.name ?? ""
        let name = "Flowtest Cube 0.4 nozzle"
        func question(_ secs: Double) async -> String? {
            await wait(secs) { vc.shownQuestionKind != nil } ? JSON.string(app.questions.first, "message") : nil
        }

        // A: the combo row's menu result opens the sheet on the core's page-1 state.
        vc.runMenu("combo:create_printer")
        let opened = await wait(8) {
            CreatePrinterView.open?.state.isEmpty == false && vc.topPresenter.view.accessibilityIdentifier == "createPrinterSheet"
                && !vc.topPresenter.isBeingPresented
        }
        guard opened, let m = CreatePrinterView.open else { return check("t38-printer", false, "sheet not shown") }
        let vendors = m.list("vendors").count, nozzles = m.list("nozzles")
        let aOK = vendors > 0 && !nozzles.isEmpty && m.page == 1
        notes.append("A open: vendors \(vendors), nozzles \(nozzles.prefix(4)), nozzle '\(m.nozzle)' \(aOK)")

        // B: an empty custom model: the dialog's message, still page 1.
        m.customPrinter = true; m.customVendor = "Flowtest"; m.customModel = ""
        _ = FlowTargets.shared.activate("cprn-next")
        let msgB = await question(8)
        if msgB != nil { vc.answerShownQuestion(nil) }
        _ = await wait(4) { !m.busy }
        let bOK = msgB != nil && m.page == 1 && !JSON.bool(m.lastReply, "ok")
        notes.append("B empty model: '\((msgB ?? "no message").prefix(70))' page \(m.page) \(bOK)")

        // C: Flowtest Cube 220 x 220 x 250, 0.4 mm: page 2.
        m.customModel = "Cube"; m.bedX = "220"; m.bedY = "220"; m.height = "250"
        if let n = nozzles.first(where: { $0.hasPrefix("0.4") }) { m.nozzle = n }
        await screen("t38-printer-page1")
        _ = FlowTargets.shared.activate("cprn-next")
        let page2 = await wait(10) { m.page == 2 && !m.busy }
        let pv = m.list("preset_vendors")
        let cOK = page2 && !pv.isEmpty
        notes.append("C next: page \(m.page) ok \(JSON.bool(m.lastReply, "ok")), preset vendors \(pv.count) \(cOK)")

        // D: a vendor's printer: filament and process lists.
        var picked = ""
        for v in pv.prefix(6) where m.presets("filaments").isEmpty {
            await m.page2(app, ["vendor": v])
            if let model = m.list("preset_models").first { await m.page2(app, ["model": model]); picked = "\(v) / \(model)" }
        }
        let fil = m.presets("filaments"), pro = m.presets("processes")
        m.filaments = Set(fil.prefix(1)); m.processes = Set(pro.prefix(1))
        await screen("t38-printer-page2")
        let dOK = !fil.isEmpty && !pro.isEmpty
        notes.append("D page 2: \(picked), filaments \(fil.count), processes \(pro.count) \(dOK)")

        // E: Create: the printer preset and its clones; the success box answered Cancel (no settings).
        _ = FlowTargets.shared.activate("cprn-create")
        var asked: [String] = []
        for _ in 0..<4 {
            guard let q = await question(10) else { break }
            asked.append(String(q.prefix(40)))
            vc.answerShownQuestion(q.contains("Printer Created") ? "Cancel" : "Yes")
            if q.contains("Printer Created") { break }
        }
        let made = await wait(10) { JSON.bool(m.lastReply, "ok") && vc.topPresenter === vc && app.printerList.contains { $0.name == name } }
        let eOK = made && asked.contains { $0.contains("Printer Created") } && !JSON.bool(m.lastReply, "edit")
        notes.append("E create: asked \(asked); reply \(m.lastReply ?? [:]); listed \(app.printerList.contains { $0.name == name }), current '\(app.printer?.name ?? "-")' \(eOK)")

        if !before.isEmpty, app.printer?.name != before {
            _ = await app.run(Cmd.presetsSelect, ["type": "printer", "name": before])
            if await question(3) != nil { vc.answerShownQuestion(nil) }
            await app.refreshPresets()
        }
        notes.append("restored '\(app.printer?.name ?? "-")'")
        check("t38-printer", aOK && bOK && cOK && dOK && eOK, notes.joined(separator: "; "))
    }
}

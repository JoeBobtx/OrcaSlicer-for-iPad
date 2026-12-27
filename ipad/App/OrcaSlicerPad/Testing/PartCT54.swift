import UIKit

/// FLOW_ONLY=t54 (feature T54, T55, T58, T60 and T46's names): the sidebar's preset boxes and buttons, the
/// canvas toolbar's object tools, the top bar, and the names in the shortcuts sheet, each through the control's own
/// action on the real core. The A, Q and V keys are `keys-canvas`; the "more" tool is ContractTest's `add-instance`.
/// - t54-printable: the object row's printable box, off and on, in the core's project too.
/// - t54-sheets: Connection, Printer settings, Edit preset and Edit process settings each open their own sheet.
/// - t54-filaments: Add one filament, a preset for the new slot only, Remove last filament.
/// - t54-presets: the process and printer boxes reload the settings, and go back.
/// - t54-plate-type: the plate type picks the bed temperature of the sliced G-code.
/// - t55-toolbar: Add, Split to objects, Split to parts, and the sidebar's collapse button.
/// - t55-keys: ⇧Tab and ? (with T46's ⌘ and ⌥ names in the sheet).
/// - t58-topbar: the tabs, Undo and Redo, Slice and the print button's state.
/// - t58-menu: the ≡ button's menus: every group, items dimmed as the window says, and an item that acts.
/// - t58-stealth: stealth mode turns the Log in button off.
/// - t60-fields: the Extruder page's "Basic information" has 2.5.1's six fields (Tab.cpp TabPrinter::build_unregular_pages).
extension ScriptedFlow {
    static let t54Steps = ["t54-printable", "t54-sheets", "t54-filaments", "t54-presets", "t54-plate-type", "t55-toolbar",
                           "t55-keys", "t58-topbar", "t58-menu", "t58-stealth", "t60-fields"]

    static func partCT54(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine, store = app.settings
        guard !e.isMock else {
            for s in t54Steps where want(s) { check(s, true, "mock engine: presets, projects and slices are the core's") }
            return
        }
        let targets = FlowTargets.shared
        func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func drawn(_ id: String) -> Bool { vc.view.window.map { targets.isDrawn(id, in: $0) } ?? false }
        func fresh(cubes: Int = 1) async {
            _ = await app.run("project.new", ["skip_confirm": true])
            _ = await wait(5) { app.objects.isEmpty }
            for i in 0..<cubes {
                _ = await app.run("object.add_shape", ["shape": "Cube"])
                _ = await wait(8) { app.objects.count == i + 1 }
            }
        }
        /// The titles in the navigation bars of what is presented now.
        func barTitles() -> [String] {
            var out: [String] = []
            func walk(_ v: UIView) {
                if let b = v as? UINavigationBar, let t = b.topItem?.title, !t.isEmpty { out.append(t) }
                v.subviews.forEach(walk)
            }
            if vc.presentedViewController != nil { walk(vc.topPresenter.view) }
            return out
        }
        func find(_ id: String, in v: UIView) -> UIView? {
            if v.accessibilityIdentifier == id { return v }
            for x in v.subviews { if let f = find(id, in: x) { return f } }
            return nil
        }
        func close() async {
            for _ in 0..<3 where vc.presentedViewController != nil {
                vc.topPresenter.dismiss(animated: false)
                _ = await wait(2) { vc.presentedViewController == nil }
            }
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        if !vc.win.sidebarShown { vc.perform(.collapseSidebar); _ = await wait(3) { vc.win.sidebarShown } }
        await fresh()

        if want("t54-printable") {
            let id = app.objects.first?.id ?? -1, row = "printable-\(id)"
            func inCore() async -> Bool? {
                JSON.array((try? await e.call("project.state")) ?? [:], "objects").first.map { JSON.bool($0, "printable") }
            }
            _ = targets.scrollIntoView(row); await pause(300)
            let shown = drawn(row), before = app.objects.first?.printable, core0 = await inCore()
            _ = targets.activate(row)
            let off = await wait(4) { app.objects.first?.printable == false }, core1 = await inCore()
            _ = targets.activate(row)
            let on = await wait(4) { app.objects.first?.printable == true }, core2 = await inCore()
            check("t54-printable", shown && before == true && off && on && core0 == true && core1 == false && core2 == true,
                  "box drawn \(shown); off \(off), on again \(on); the core's project \([core0, core1, core2].map { $0.map(String.init) ?? "-" })")
        }

        if want("t54-sheets") {
            // The connection sheet shows a host: only with a printer that has none.
            let start = app.printer?.name ?? ""
            let free = await selectPrinterWithoutHost(app)
            var notes: [String] = [], ok = free != nil
            for (button, title) in [("icon-Connection (physical printer)", "Physical Printer"), ("icon-Printer settings", "Printer settings"),
                                    ("icon-Edit preset", "Printer settings"), ("icon-Edit process settings", "Process settings")]
            where free != nil {
                _ = targets.scrollIntoView(button); await pause(300)
                let there = targets.activate(button)
                let up = await wait(5) { barTitles().contains { $0.contains(title) } }
                notes.append("\(button.dropFirst(5)) → \(barTitles()) \(there && up)")
                ok = ok && there && up
                await close()
                await pause(400)
            }
            if app.printer?.name != start { await app.switchPreset(type: "printer", name: start) }
            check("t54-sheets", ok, free == nil ? "no printer without a host" : notes.joined(separator: "; "))
        }

        if want("t54-filaments") {
            let n0 = app.filaments.count, first = app.filaments.first?.name ?? ""
            _ = targets.scrollIntoView("icon-Add one filament"); await pause(300)
            let tapped = targets.activate("icon-Add one filament")
            let added = await wait(6) { app.filaments.count == n0 + 1 }
            let slot = app.filaments.last?.id ?? -1
            _ = await wait(6) { app.presetCombos["filament:\(slot)"] != nil }
            let other = app.presetCombos["filament:\(slot)"]?.groups.flatMap(\.rows).first { !$0.disabled && $0.name != app.filaments.last?.name && $0.name != first }?.name ?? ""
            if !other.isEmpty { app.selectPreset(type: "filament", name: other, slot: slot) }
            let picked = await wait(6) { !other.isEmpty && app.filaments.last?.name == other }
            let alone = app.filaments.first?.name == first
            await pause(400)
            let removed = targets.activate("icon-Remove last filament")
            let back = await wait(6) { app.filaments.count == n0 }
            check("t54-filaments", tapped && added && !other.isEmpty && picked && alone && removed && back,
                  "\(n0) → \(n0 + 1) \(added); slot \(slot) set to “\(other)” \(picked), the first slot kept \(alone); removed \(removed && back)")
        }

        if want("t54-presets") {
            let p0 = app.printPreset?.name ?? "", height0 = await printValue("layer_height")
            var moved = "", height1 = height0
            for p in app.printList where p.compatible && p.name != p0 && height1 == height0 {
                await app.switchPreset(type: "print", name: p.name)
                moved = app.printPreset?.name == p.name ? p.name : ""
                height1 = await printValue("layer_height")
                if moved.isEmpty { break }
            }
            await app.switchPreset(type: "print", name: p0)
            let height2 = await printValue("layer_height"), processBack = app.printPreset?.name == p0
            let printer0 = app.printer?.name ?? "", list0 = Set(app.printList.filter(\.compatible).map(\.name))
            let printer1 = await selectPrinterWithoutHost(app, prefer: app.printerList.first { $0.name != printer0 }?.name) ?? ""
            let list1 = Set(app.printList.filter(\.compatible).map(\.name)), process1 = app.printPreset?.name ?? ""
            await app.switchPreset(type: "printer", name: printer0)
            let printerBack = app.printer?.name == printer0
            check("t54-presets", !moved.isEmpty && height1 != height0 && height2 == height0 && processBack
                    && !printer1.isEmpty && list1.contains(process1) && printerBack,
                  "process “\(p0)” → “\(moved)”: layer height \(height0) → \(height1) → \(height2); another printer: \(list0.count) → \(list1.count) processes, its own one picked \(list1.contains(process1)); back \(printerBack)")
            if app.printPreset?.name != p0 { await app.switchPreset(type: "print", name: p0) }
        }

        if want("t54-plate-type") {
            // 2.5.1: the first layer's bed temperature comes from the filament's value for the plate type.
            let keys = ["Cool Plate": "cool_plate_temp_initial_layer", "Engineering Plate": "eng_plate_temp_initial_layer",
                        "High Temp Plate": "hot_plate_temp_initial_layer", "Textured PEI Plate": "textured_plate_temp_initial_layer"]
            let type0 = app.plateType
            let two = Array(app.plateTypes.map(\.name).filter { keys[$0] != nil }.prefix(2))
            var got: [String] = []
            for (i, t) in two.enumerated() {
                _ = await app.run("config.set", ["type": "filament", "key": keys[t]!, "value": ["\(51 + 6 * i)"]])
            }
            for t in two {
                app.setPlateType(t)
                _ = await wait(5) { app.plateType == t }
                app.slicePlate()
                _ = await wait(90) { !app.slice.isRunning }
                got.append(await firstBedTemperature(app))
            }
            app.setPlateType(type0); _ = await wait(5) { app.plateType == type0 }
            _ = await app.run("presets.discard", ["type": "filament"])
            await app.refreshPresets()
            check("t54-plate-type", two.count == 2 && got == ["51", "57"] && app.plateType == type0,
                  "\(two): bed temperature in the G-code \(got) (set 51 and 57); back to “\(type0)”")
        }

        if want("t55-toolbar") {
            await fresh(cubes: 0)
            _ = await wait(3) { vc.canvasController.isToolEnabled("add") }
            _ = vc.canvasController.tapTool("add")
            let picker = await wait(4) { vc.presentedViewController is UIDocumentPickerViewController }
            await close()
            // One mesh of two separate cubes: Split to parts, undo, then Split to objects.
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("two-shells.stl")
            try? twoCubes().write(to: file, atomically: true, encoding: .utf8)
            _ = await app.importFiles([file], asImport: true, dropped: false)
            _ = await wait(8) { app.objects.count == 1 }
            let parts0 = app.objects.first?.parts.count ?? -1
            func pick() async { if let o = app.objects.first { app.select(object: o.id); _ = await wait(3) { app.selection == [o.id] } } }
            await pick()
            let partsOn = await wait(3) { vc.canvasController.isToolEnabled("splitvolumes") }
            _ = vc.canvasController.tapTool("splitvolumes")
            let parts = await wait(6) { app.objects.count == 1 && app.objects.first?.parts.count == 2 }
            app.undo(); _ = await wait(5) { app.objects.first?.parts.count == parts0 }
            await pick()
            let objectsOn = await wait(3) { vc.canvasController.isToolEnabled("splitobjects") }
            _ = vc.canvasController.tapTool("splitobjects")
            let objects = await wait(6) { app.objects.count == 2 }
            vc.perform(.collapseSidebar)
            let hidden = await wait(3) { !vc.win.sidebarShown }
            vc.perform(.collapseSidebar)
            let shown = await wait(3) { vc.win.sidebarShown }
            check("t55-toolbar", picker && partsOn && parts && objectsOn && objects && hidden && shown,
                  "Add opens the file picker \(picker); two shells: Split to parts \(partsOn && parts), Split to objects \(objectsOn && objects); sidebar collapsed \(hidden) and back \(shown)")
        }

        if want("t55-keys") {
            _ = vc.routeKey(keyCode: .keyboardTab, chars: "\t", mods: .shift)
            let hidden = await wait(3) { !vc.win.sidebarShown }
            _ = vc.routeKey(keyCode: .keyboardTab, chars: "\t", mods: .shift)
            let shown = await wait(3) { vc.win.sidebarShown }
            ShortcutsSheet.loaded = ([], 0, nil)
            _ = vc.routeKey(keyCode: .keyboardSlash, chars: "?", mods: .shift)
            let sheet = await wait(5) { vc.topPresenter.view.accessibilityIdentifier == "shortcuts" && ShortcutsSheet.loaded.rows > 0 }
            await screen("t55-shortcuts")
            await close()
            let pages = await app.run(Cmd.shortcutsPages) ?? [:]
            let rows = JSON.array(pages, "pages").flatMap { JSON.array($0, "rows") }
            let keys = rows.map { ($0["keys"] as? [Any] ?? []).map { "\($0)" }.joined(separator: " ") + " " + JSON.string($0, "shortcut") }
            let command = keys.filter { $0.contains("⌘") }.count, option = keys.filter { $0.contains("⌥") }.count
            let pc = keys.filter { $0.contains("Ctrl") || $0.contains("Alt") }
            check("t55-keys", hidden && shown && sheet && command > 0 && option > 0 && pc.isEmpty,
                  "⇧Tab hides \(hidden) and shows \(shown) the sidebar; ? opens the shortcuts \(sheet): \(rows.count) rows, \(command) with ⌘, \(option) with ⌥, PC names \(pc.prefix(3))")
        }

        if want("t58-topbar") {
            await fresh()
            var tabs: [String] = []
            for t in [WindowModel.Tab.home, .preview, .prepare] {
                _ = targets.activate("tab-\(t.rawValue)")
                if await wait(3, { vc.win.tab == t }) { tabs.append(t.rawValue) }
                await pause(300)
            }
            _ = targets.activate("bar-Undo")
            let undone = await wait(5) { app.objects.isEmpty }
            let sliceOff = !vc.isEnabled(TopBarView.sliceAction(vc.win))
            _ = targets.activate("bar-Redo")
            let redone = await wait(5) { app.objects.count == 1 }
            let printOff = !vc.isEnabled(TopBarView.printCurrent(app, vc.win))
            await pause(400)
            let tapped = targets.activate("slicePlate")
            _ = await wait(90) { !app.slice.isRunning && app.slice != .idle }
            let done = app.slice == .done
            let printOn = await wait(3) { vc.isEnabled(TopBarView.printCurrent(app, vc.win)) }
            let bar = drawn("printButton") && drawn("slicePlate") && drawn("bar-Save Project")
            check("t58-topbar", tabs.count == 3 && undone && sliceOff && redone && printOff && tapped && done && printOn && bar,
                  "tabs \(tabs); Undo \(undone), Redo \(redone); Slice off on an empty plate \(sliceOff), slices \(tapped && done); Print off before \(printOff), on after \(printOn) (not tapped); Save, Slice and Print drawn \(bar)")
        }

        if want("t58-menu") {
            await fresh()
            vc.win.tab = .prepare   // a finished slice (t54-plate-type) leaves the Preview tab, where Select all is off
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
            func leaves(_ e: [UIMenuElement]) -> [UIAction] {
                e.flatMap { x in (x as? UIMenu).map { leaves($0.children) } ?? (x as? UIAction).map { [$0] } ?? [] }
            }
            func entries(_ e: [MenuSpec.Entry]) -> [MenuAction] {
                e.flatMap { x -> [MenuAction] in
                    switch x {
                    case .item(let a): return [a]
                    case .submenu(_, let c): return entries(c)
                    default: return []
                    }
                }
            }
            var notes: [String] = [], ok = drawn("appMenu") || find("appMenu", in: vc.view) != nil
            for g in MenuSpec.all + [MenuSpec.app] {
                let made = leaves(AppMenuButton.elements(g.items, vc.actions)), spec = entries(g.items)
                // The Recent files follow from the user's files: only the menu's own items are compared.
                let wrong = spec.filter { a in
                    guard let m = made.first(where: { $0.title == a.title }) else { return true }
                    return m.attributes.contains(.disabled) == vc.isEnabled(a)
                }
                ok = ok && !spec.isEmpty && wrong.isEmpty
                notes.append("\(g.title) \(spec.count)" + (wrong.isEmpty ? "" : " wrong: \(wrong.map(\.title))"))
            }
            let all = leaves(AppMenuButton.elements(MenuSpec.edit.items, vc.actions)).first { $0.title == MenuAction.selectAll.title }
            all?.performWithSender(nil, target: nil)
            let acts = await wait(3) { app.hasSelection }
            check("t58-menu", ok && acts, notes.joined(separator: ", ") + "; Select all from the menu selects \(acts)")
        }

        if want("t58-stealth") {
            guard let cloud = app.cloud, !cloud.loggedIn else { check("t58-stealth", false, "no account model, or signed in: the Log in button is not shown"); return }
            let was = cloud.stealth
            await cloud.setStealth(false)
            let on = await wait(4) { drawn("account-login") && !drawn("account-login-off") }
            await cloud.setStealth(true)
            let off = await wait(4) { drawn("account-login-off") && !drawn("account-login") }
            let core = JSON.bool((try? await e.call(Cmd.cloudState)) ?? [:], "stealth")
            await cloud.setStealth(was)
            check("t58-stealth", on && off && core && cloud.stealth == was, "Log in on \(on); stealth mode: off \(off), in the core \(core); put back \(cloud.stealth == was)")
        }

        if want("t60-fields") {
            store.setMode("expert"); await store.modeTask?.value
            await store.load(.printer)
            let six = ["nozzle_diameter", "nozzle_type", "nozzle_volume", "extruder_printable_height", "extruder_printable_area", "extruder_bed_exclude_volumes"]
            let page = (store.pages[.printer] ?? []).first { $0.title.hasPrefix("Extruder") }
            let group = page?.groups.first { $0.title == "Basic information" }
            let listed = group?.lines.flatMap(\.fields).map(\.key) ?? []
            let shown = group.map { store.lines(.printer, $0, search: "").flatMap(\.fields).map(\.key) } ?? []
            check("t60-fields", listed == six && shown.contains("nozzle_diameter"), "Extruder ▸ Basic information: \(listed); shown for this printer: \(shown)")
        }
        await fresh(cubes: 0)

        func printValue(_ key: String) async -> String {
            let v = JSON.dict((try? await e.call(Cmd.configGet, ["type": "print"])) ?? [:], "values")[key]
            return v.map { "\($0)" } ?? "-"
        }
    }

    /// The first bed temperature the sliced plate's G-code sets (M140 or M190).
    private static func firstBedTemperature(_ app: AppModel) async -> String {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("t54-plate-type.gcode")
        try? FileManager.default.removeItem(at: path)
        guard (try? await app.engine.call(Cmd.sliceExportGcode, ["plate": app.currentPlate, "path": path.path])) != nil,
              let text = try? String(contentsOf: path, encoding: .utf8) else { return "no G-code" }
        // Whichever comes first: M140 / M190, or the printer's own start macro (Afinia: PRINT_START EXTRUDER=220 BED=57)
        for l in text.split(separator: "\n") where !l.hasPrefix(";") {
            if l.hasPrefix("M140") || l.hasPrefix("M190") {
                if let s = l.split(separator: " ").first(where: { $0.hasPrefix("S") }), s != "S0" { return String(s.dropFirst()) }
            } else if let r = l.range(of: #"\bBED(_TEMP[A-Z_]*)?=\d+"#, options: .regularExpression) {
                return String(l[r].drop { $0 != "=" }.dropFirst())
            }
        }
        return "none"
    }

    /// An ASCII STL of two 10 mm cubes 20 mm apart: one mesh with two shells.
    private static func twoCubes() -> String {
        let c: [[Double]] = [[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0], [0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]]
        let f = [[0, 2, 1], [0, 3, 2], [4, 5, 6], [4, 6, 7], [0, 1, 5], [0, 5, 4], [1, 2, 6], [1, 6, 5], [2, 3, 7], [2, 7, 6], [3, 0, 4], [3, 4, 7]]
        var s = "solid two\n"
        for x in [0.0, 30.0] {
            for t in f {
                s += "facet normal 0 0 0\nouter loop\n"
                for v in t { s += "vertex \(c[v][0] * 10 + x) \(c[v][1] * 10) \(c[v][2] * 10)\n" }
                s += "endloop\nendfacet\n"
            }
        }
        return s + "endsolid two\n"
    }
}

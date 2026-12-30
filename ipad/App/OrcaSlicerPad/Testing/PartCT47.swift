import UIKit

/// T47–T50: the settings pages on the real core.
/// - t47-part-process: a part's Edit Process Settings menu item opens that part's own settings (not the object's).
/// - t47-process, t48-printer, t49-filament: Expert mode; every page and group with something to show is drawn, every
///   option row is on screen with its label, no line is left as a note, every greyed option gives its reason; each
///   editable option takes a change (orange), and its reset arrow brings the saved value back.
/// - t48-imex: the IDEX/IQEX Modes editor, Pre-slice warnings, the Extruders row's label.
/// - t50-tab: page counts, notes, the modified marks, revert all, search over the pages, a hidden option's reason and
///   "Setting unavailable", lists that follow another option, the Save dialog's name checks, a conflict question.
/// Own state: every step discards its edits and leaves the presets as saved.
extension ScriptedFlow {
    static let t47Steps = ["t47-part-process", "t47-process", "t48-printer", "t49-filament", "t48-imex", "t50-tab"]

    static func partCT47(_ vc: MainViewController) async {
        let app = vc.app, store = app.settings
        guard !app.engine.isMock else {
            for s in t47Steps where want(s) { check(s, true, "mock engine: the pages' rules are the core's") }
            return
        }
        for k in SettingsStore.Kind.allCases { await store.load(k) }
        let m0 = store.mode
        if m0 != "expert" { store.setMode("expert"); await store.modeTask?.value }
        func F(_ k: String) -> SettingsStore.Field { SettingsStore.Field(key: k, index: nil) }
        func on(_ id: String) -> Bool { vc.view.window.map { FlowTargets.shared.isDrawn(id, in: $0) } ?? false }
        var sheetUp: Bool { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
        func open(_ kind: SettingsStore.Kind, _ page: String? = nil) async -> Bool {
            await closeAll()
            vc.showSettings(kind, page: page)
            let up = await wait(5) { sheetUp }
            try? await Task.sleep(for: .milliseconds(700))
            return up
        }
        func closeAll() async {
            for _ in 0..<3 where vc.presentedViewController != nil {
                if vc.topPresenter is UIAlertController { vc.dismissAlertForTest(); try? await Task.sleep(for: .milliseconds(300)) }
                vc.dismiss(animated: false)
                _ = await wait(3) { vc.presentedViewController == nil }
            }
        }
        /// The text input of the sheet whose frame holds (or lies in) the marked control's.
        func input(_ id: String) -> UIView? {
            guard let win = vc.view.window, let f = FlowTargets.shared.frame(id, in: win) else { return nil }
            func all(_ v: UIView) -> [UIView] { (v is UITextField || v is UITextView ? [v] : []) + v.subviews.flatMap(all) }
            return all(vc.topPresenter.view).first { f.insetBy(dx: -4, dy: -4).contains($0.convert(CGPoint(x: $0.bounds.midX, y: $0.bounds.midY), to: win)) }
        }
        func type(_ v: UIView?, _ text: String) async -> Bool {
            guard let v, v.becomeFirstResponder() else { return false }
            if let t = v as? UITextField { t.selectAll(nil); t.insertText(text) }
            if let t = v as? UITextView { t.selectAll(nil); t.insertText(text) }
            try? await Task.sleep(for: .milliseconds(200))
            v.resignFirstResponder()
            try? await Task.sleep(for: .milliseconds(300))
            return true
        }
        func searchField() -> UITextField? {
            func all(_ v: UIView) -> [UITextField] { ((v as? UITextField).map { [$0] } ?? []) + v.subviews.flatMap(all) }
            return all(vc.topPresenter.view).first { $0.placeholder == "Search settings" }
        }

        if want("t47-part-process") {
            var ok = false, note = "no object"
            if let o = app.objects.first {
                let n0 = o.parts.count
                vc.win.processObjectsMode = false   // the sheet's editor alone
                app.addPart(obj: o.id, type: "modifier", shape: "Cube")
                _ = await wait(6) { (app.objects.first?.parts.count ?? 0) == n0 + 1 }
                if let p = app.objects.first?.parts.last, n0 + 1 == app.objects.first?.parts.count {
                    let part = SettingsTarget(obj: o.id, vol: p.id, title: p.name), object = SettingsTarget(obj: o.id, vol: nil, title: o.name)
                    let key = "wall_loops"
                    _ = await app.objconfig(Cmd.objconfigAdd, part, ["keys": [key]])
                    _ = await app.objconfig(Cmd.objconfigSet, part, ["key": key, "value": "5"])
                    let selected = await wait(4) { app.selectionItems.count == 1 && app.selectionItems[0].count > 2 && app.selectionItems[0][2] == p.id }
                    func actions(_ els: [UIMenuElement]) -> [UIAction] {
                        els.flatMap { el -> [UIAction] in (el as? UIMenu).map { actions($0.children) } ?? [el as? UIAction].compactMap { $0 } }
                    }
                    let item = actions(vc.menuElements(await app.menuItems())).first { $0.accessibilityIdentifier == "menu-edit_process" }
                    item?.performWithSender(nil, target: nil)
                    let up = await wait(5) { vc.topPresenter.view.accessibilityIdentifier == "objectSettings" && on("reset-\(key)") }
                    await screen("t47-part-process")
                    let objHas = JSON.array(await app.objconfig(Cmd.objconfigGet, object, [:]) ?? [:], "overrides").contains { JSON.string($0, "key") == key }
                    _ = FlowTargets.shared.activate("reset-\(key)")
                    let gone = await wait(4) { !on("reset-\(key)") }
                    let left = JSON.array(await app.objconfig(Cmd.objconfigGet, part, [:]) ?? [:], "overrides").contains { JSON.string($0, "key") == key }
                    await closeAll()
                    app.deletePart(obj: o.id, vol: p.id)
                    _ = await wait(6) { (app.objects.first?.parts.count ?? 0) == n0 }
                    ok = selected && item != nil && up && !objHas && gone && !left
                    note = "part \(p.name) selected \(selected), item “\(item?.title ?? "-")”; its sheet shows the part's Wall loops \(up), the object has none \(!objHas); deleted there: row gone \(gone), in the core \(!left)"
                }
            }
            check("t47-part-process", ok, note)
        }

        for (step, kind, count) in [("t47-process", SettingsStore.Kind.print, 6), ("t48-printer", .printer, 6), ("t49-filament", .filament, 7)] where want(step) {
            await store.discard(kind)
            let up = await open(kind)
            let pages = store.shownPages(kind)
            var groupsMissing: [String] = [], rowsMissing: [String] = [], notes: [String] = [], noLabel: [String] = [], noReason: [String] = []
            var groups = 0, rows = 0, edited = 0, greyed = 0, notTaken: [String] = [], notReset: [String] = [], notTried: [String] = []
            for p in pages {
                let lines = p.groups.map { ($0, store.lines(kind, $0, search: "")) }.filter { !$0.1.isEmpty }
                if let f = lines.flatMap(\.1).flatMap(\.fields).first { store.jump(to: f.key, kind) }
                _ = await wait(3) { store.jumpedPage[kind] == p.title }
                try? await Task.sleep(for: .milliseconds(500))
                for (g, ls) in lines {
                    groups += 1
                    if !on("settings-group-\(kind.rawValue)-\(g.title)") { groupsMissing.append("\(p.title)/\(g.title)") }
                    for l in ls {
                        if let c = l.custom, l.fields.isEmpty || c.hasPrefix("widget"),
                           !["printable_area", "compatible_printers", "compatible_prints", "filament_ramming_parameters", "widget:Modes", "imex_pre_slice_warnings"].contains(c) {
                            notes.append("\(g.title)/\(l.label ?? c)")
                        }
                        for f in l.fields where store.inMode(f.key) && store.isVisible(kind, f) {
                            rows += 1
                            if (l.label ?? "").isEmpty, store.option(f.key).map({ $0.label.isEmpty && $0.fullLabel.isEmpty }) ?? true { noLabel.append(f.key) }
                            if l.fields.count == 1, l.custom == nil, !l.isOverride, !l.isCode, !on("wiki-\(f.key)") { rowsMissing.append("\(g.title)/\(f.key)") }
                        }
                    }
                }
                await screen("\(step)-\(p.title.replacingOccurrences(of: " ", with: "-"))")
            }
            await closeAll()
            // A change that asks (2.5.1's conflict questions) gets Yes, or its default when it has no Yes.
            var asked: [String] = [], current = ""
            holdQuestions = true
            let answers = Task { @MainActor in
                while !Task.isCancelled {
                    if vc.topPresenter is UIAlertController {
                        if asked.last != current { asked.append(current) }
                        vc.answerShownQuestion("Yes")
                        if vc.topPresenter is UIAlertController { vc.dismissAlertForTest() }
                    }
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
            // Each option by the store's own set and reset (the rows' closures), the sheet closed so nothing redraws.
            for f in Array(NSOrderedSet(array: pages.flatMap(\.groups).flatMap { store.lines(kind, $0, search: "") }.filter { $0.custom == nil && !$0.isOverride }.flatMap(\.fields))) as? [SettingsStore.Field] ?? []
                where store.inMode(f.key) && store.isVisible(kind, f) {
                let name = f.index.map { "\(f.key)#\($0)" } ?? f.key
                guard store.isEnabled(kind, f) else {
                    greyed += 1
                    if store.reason(kind, f)?.isEmpty ?? true, store.option(f.key)?.readonly != true { noReason.append(name) }
                    continue
                }
                let old = store.value(kind, f)
                guard let new = changed(store, kind, f, old) else { notTried.append("\(name) (\(store.option(f.key)?.type ?? "-") “\(old.prefix(20))”)"); continue }
                current = name
                await store.set(kind, f, new)
                if store.rangeNotice != nil { store.answerRange(false) }
                edited += 1
                if !store.isDirty(kind, f) || store.value(kind, f) == old { notTaken.append("\(name) \(old.prefix(20))→\(new.prefix(20)): \(store.value(kind, f).prefix(20))") }
                await store.reset(kind, store.resetKey(kind, f))
                if store.value(kind, f) != old || store.isDirty(kind, f) { notReset.append("\(name) \(old.prefix(20))→\(store.value(kind, f).prefix(20))") }
                if store.states[kind]?.isDirty == true { await store.discard(kind) }
            }
            answers.cancel()
            holdQuestions = false
            await store.discard(kind)
            await app.refreshPresets()
            let short = { (l: [String]) in l.isEmpty ? "none" : "\(l.count): " + l.prefix(8).joined(separator: ", ") }
            log("\(step) not tried: \(notTried.joined(separator: "; "))")
            log("\(step) no reason: \(noReason.joined(separator: "; "))"); log("\(step) not taken: \(notTaken.joined(separator: "; "))")
            log("\(step) rows missing: \(rowsMissing.joined(separator: "; "))"); log("\(step) not reset: \(notReset.joined(separator: "; "))")
            check(step, up && pages.count >= count - 1 && groupsMissing.isEmpty && rowsMissing.isEmpty && notes.isEmpty && noLabel.isEmpty && noReason.isEmpty
                  && notTaken.isEmpty && notReset.isEmpty && edited > 40,
                  "\(pages.count) pages (\(pages.map(\.title).joined(separator: ", "))), \(groups) groups, \(rows) rows; missing groups \(short(groupsMissing)), rows \(short(rowsMissing)); left as notes \(short(notes)); no label \(short(noLabel)); \(greyed) greyed, without a reason \(short(noReason)); \(edited) edited: not taken \(short(notTaken)), not reset \(short(notReset)); not tried \(notTried.count); asked first \(short(asked))")
        }

        if want("t48-imex") {
            await store.discard(.printer)
            // an IDEX printer of the vendor list, whose preset has the modes primary, copy and mirror; removed again after
            let home = app.printer?.name ?? ""
            let models = (try? await app.engine.call(Cmd.vendorsModels, ["vendor": "Vivedino"]))?["models"] as? [[String: Any]] ?? []
            let model = models.first { JSON.string($0, "name").hasSuffix("Xplorer IDEX") }.map { JSON.string($0, "id") } ?? "Xplorer IDEX"
            func enable(_ on: Bool) async {
                _ = try? await app.engine.call(Cmd.vendorsSetEnabled, ["vendor": "Vivedino", "model": model, "nozzle": "0.4", "enabled": on])
                _ = await app.run(Cmd.vendorsApply)
                await app.refreshPresets()
            }
            await enable(true)
            let idex = app.printerList.first { $0.name.contains("Xplorer IDEX 0.4") }?.name ?? ""
            await app.switchPreset(type: "printer", name: idex)
            let switched = await wait(8) { app.printer?.name == idex }
            let up = await open(.printer, "Multimaterial")
            func show(_ id: String) async { FlowTargets.shared.scrollIntoView(id); try? await Task.sleep(for: .milliseconds(500)) }
            // (a row's probe exists once its lazy row is laid out)
            for i in 0..<12 where !on("imex-gcode-0") { await show(i % 2 == 0 ? "imex-add" : "imex-gcode-0") }
            let drawn = await wait(5) { on("imex-gcode-0") }
            await show("imex-add")
            func state() async -> [String: Any] { (try? await app.engine.call(Cmd.imexState)) ?? [:] }
            func rows(_ s: [String: Any]) -> [[String: Any]] { JSON.array(s, "rows") }
            let s0 = await state(), n0 = rows(s0).count, last = n0
            _ = FlowTargets.shared.activate("imex-add")
            var added = false
            for _ in 0..<20 where !added { try? await Task.sleep(for: .milliseconds(200)); added = rows(await state()).count == n0 + 1 }
            await show("imex-gcode-\(last)")
            await show("imex-tile-\(last)-1")
            added = added && on("imex-tile-\(last)-1")
            func bg(_ s: [String: Any], _ t: Int) -> String { rows(s).count > last ? JSON.string(JSON.array(rows(s)[last], "tiles")[t], "bg") : "-" }
            let before = bg(await state(), 1)
            _ = FlowTargets.shared.activate("imex-tile-\(last)-1")
            var after = before
            for _ in 0..<10 where after == before { try? await Task.sleep(for: .milliseconds(200)); after = bg(await state(), 1) }
            let named = await type(input("imex-name-\(last)"), "Flow mode")
            let coded = await type(input("imex-gcode-\(last)"), "M605 S9")
            let s1 = await state(), r1 = rows(s1).count > last ? rows(s1)[last] : [:]
            // the first mode's G-code typed, then its reset arrow
            let g0 = JSON.string(rows(s1).first ?? [:], "gcode")
            await show("imex-gcode-0")
            let coded0 = await type(input("imex-gcode-0"), "M605 S8")
            _ = await wait(3) { on("imex-reset-0") }
            let g1 = JSON.string(rows(await state()).first ?? [:], "gcode")
            _ = FlowTargets.shared.activate("imex-reset-0")
            var g2 = g1
            for _ in 0..<10 where g2 == g1 { try? await Task.sleep(for: .milliseconds(200)); g2 = JSON.string(rows(await state()).first ?? [:], "gcode") }
            let undo = coded0 && g1 == "M605 S8" && g2 == g0
            await show("imex-gcode-\(last)")
            await screen("t48-imex")
            let dirty = store.states[.printer]?.dirty.contains { $0.hasPrefix("imex") } ?? false
            _ = FlowTargets.shared.activate("imex-remove-\(last)")
            var n1 = n0 + 1
            for _ in 0..<20 where n1 != n0 { try? await Task.sleep(for: .milliseconds(200)); n1 = rows(await state()).count }
            let removed = await wait(4) { !on("imex-tile-\(last)-0") }
            // Pre-slice warnings: an app setting, on by default
            let w0 = JSON.string((try? await app.engine.call(Cmd.appGet, ["key": "imex_pre_slice_warnings"])) ?? [:], "result")
            await show("appconfig-imex_pre_slice_warnings")
            _ = FlowTargets.shared.activate("appconfig-imex_pre_slice_warnings")
            var w1 = w0
            for _ in 0..<10 where w1 == w0 { try? await Task.sleep(for: .milliseconds(200)); w1 = JSON.string((try? await app.engine.call(Cmd.appGet, ["key": "imex_pre_slice_warnings"])) ?? [:], "result") }
            _ = await app.run(Cmd.appSet, ["key": "imex_pre_slice_warnings", "value": w0.isEmpty ? "true" : w0])
            let extruders = store.option("extruders_count")?.label ?? ""
            await closeAll()
            await store.discard(.printer)
            await app.switchPreset(type: "printer", name: home)
            await enable(false)
            let back = await wait(8) { app.printer?.name == home }
            await store.load(.printer)
            let hidden = store.states[.printer]?.visible["imex_modes"] != true
            check("t48-imex", !idex.isEmpty && switched && back && n0 == 3 && up && drawn && added && after != before && named && coded && JSON.string(r1, "name") == "Flow mode" && JSON.string(r1, "gcode") == "M605 S9"
                  && undo && dirty && removed && n1 == n0 && w1 != w0 && extruders == "Extruders" && hidden,
                  "\(idex) \(switched), back \(back); sheet \(up), editor drawn \(drawn), rows \(n0): added \(added), tile \(before)→\(after), name typed \(named) “\(JSON.string(r1, "name"))”, G-code typed \(coded) “\(JSON.string(r1, "gcode"))”, first mode's G-code “\(g1)” reset to “\(g2)” \(undo), preset modified \(dirty), removed \(removed) (\(n1)); Pre-slice warnings “\(w0)”→“\(w1)”; Extruders row “\(extruders)”; off again: hidden \(hidden)")
        }

        if want("t50-tab") {
            var notes: [String] = [], ok = true
            func note(_ good: Bool, _ s: String) { ok = ok && good; notes.append("\(good ? "" : "✗ ")\(s)") }
            await store.discard(.filament)
            let fil = await open(.filament, "Notes")
            note(fil && store.shownPages(.filament).count == 7, "filament sheet \(fil), \(store.shownPages(.filament).count) pages")
            await store.set(.filament, F("filament_notes"), "flow note")
            let notesPage = store.page(of: "filament_notes", .filament)
            let title = PresetItem.plainLabel(store.states[.filament]?.label ?? "")
            note(!title.isEmpty && !title.contains("(modified)"), "the title is the plain name")
            let marked = await wait(3) { on("settings-modified-filament") && on("settings-revert-all-filament") }
            note(marked && store.isDirty(.filament, F("filament_notes")) && (notesPage.map { store.pageModified(.filament, $0) } ?? false),
                 "a note typed: “(modified)”, the revert arrow and the page's mark \(marked)")
            await screen("t50-notes")
            _ = FlowTargets.shared.activate("settings-revert-all-filament")
            note(await wait(4) { store.states[.filament]?.isDirty == false && !on("settings-revert-all-filament") }, "revert all")

            let printer = await open(.printer)
            let expected = (store.pages[.printer] ?? []).filter { !store.isHidden(.printer, $0) }.count
            note(printer && store.shownPages(.printer).count == expected && expected >= 5, "printer sheet \(store.shownPages(.printer).count) pages")
            // Search over every page
            if let f = searchField() {
                f.becomeFirstResponder(); f.insertText("retract")
                let hits = store.shownPages(.printer).flatMap { p in p.groups.filter { !store.lines(.printer, $0, search: "retract").isEmpty }.map { (p.title, $0.title) } }
                let drawn = await wait(4) { !hits.isEmpty && hits.allSatisfy { on("settings-group-printer-\($0.1)") } }
                note(drawn && hits.count > 1, "search retract: \(hits.map { "\($0.0)/\($0.1)" }.joined(separator: ", "))")
                await screen("t50-search")
                // A hidden option: listed with why, and jumping to it says "Setting unavailable"
                let hidden = store.shownPages(.printer).compactMap { p -> (SettingsStore.Field, String)? in
                    p.groups.flatMap(\.lines).flatMap(\.fields).first { store.hiddenReason(.printer, $0) != nil && !(store.option($0.key)?.label ?? "").isEmpty }
                        .map { ($0, store.option($0.key)?.label ?? "") }
                }.first
                if let (h, label) = hidden {
                    f.selectAll(nil); f.insertText(label)
                    let listed = await wait(4) { on("search-hidden-\(h.key)") }
                    await screen("t50-search-hidden")
                    _ = FlowTargets.shared.activate("search-hidden-\(h.key)")
                    let box = await wait(4) { (vc.topPresenter as? UIAlertController)?.title == "Setting unavailable" }
                    let why = (vc.topPresenter as? UIAlertController)?.message ?? "-"
                    vc.dismissAlertForTest()
                    _ = await wait(3) { !(vc.topPresenter is UIAlertController) }
                    note(listed && box && store.highlightKey == nil, "hidden “\(label)” listed \(listed), Setting unavailable \(box): \(why.prefix(120))")
                } else { note(false, "no hidden printer option to search for") }
            } else { note(false, "no search field") }
            await closeAll()

            // Lists that follow another option (2.5.1 ConfigManipulation: support styles by type)
            await store.discard(.print)
            await store.set(.print, F("enable_support"), "1")
            await store.set(.print, F("support_type"), "tree(auto)")
            let tree = store.choices(.print, "support_style").map(\.value)
            await store.set(.print, F("support_type"), "normal(auto)")
            let normal = store.choices(.print, "support_style").map(\.value)
            note(tree.contains("tree_hybrid") && !tree.contains("snug") && normal.contains("snug") && !normal.contains("tree_hybrid"), "support styles: tree \(tree), normal \(normal)")
            await store.discard(.print)

            // The Save dialog's names
            let system = store.states[.print]?.parent ?? ""
            let sys = await store.validate(.print, name: store.states[.print]?.isSystem == true ? store.states[.print]?.preset ?? "" : system)
            let slash = await store.validate(.print, name: "a/b"), fine = await store.validate(.print, name: "Flow free name")
            note(sys?.blocks == true && slash?.blocks == true && fine?.blocks != true, "names: system “\(sys?.text ?? "-")”, slash “\(slash?.text ?? "-")”, free “\(fine?.text ?? "-")”")

            // A conflict: spiral vase with 3 walls asks, Yes adjusts the others
            holdQuestions = true
            await store.set(.print, F("wall_loops"), "3")
            let edit = Task { await store.set(.print, F("spiral_mode"), "1") }
            let asked = await wait(6) { vc.topPresenter is UIAlertController }
            let text = (vc.topPresenter as? UIAlertController)?.message ?? "-"
            await screen("t50-conflict")
            vc.answerShownQuestion("Yes")
            await edit.value
            holdQuestions = false
            let walls = await wait(4) { store.value(.print, F("wall_loops")) == "1" && store.value(.print, F("spiral_mode")) == "1" }
            note(asked && walls, "spiral vase with 3 walls asked \(asked) “\(text.prefix(80))”, Yes: walls \(store.value(.print, F("wall_loops")))")
            await closeAll()
            await store.discard(.print)
            await app.refreshPresets()
            check("t50-tab", ok, notes.joined(separator: "; "))
        }

        if m0 != store.mode { store.setMode(m0 == "develop" ? "expert" : m0); await store.modeTask?.value }
    }

    /// Another valid value for the option, or nil when its type has none the test can make up.
    private static func changed(_ store: SettingsStore, _ kind: SettingsStore.Kind, _ f: SettingsStore.Field, _ old: String) -> String? {
        guard let o = store.option(f.key) else { return nil }
        if old == "nil" { return nil }
        // checked as it is typed (Field.cpp is_valid_bed_exclude_volumes_string): only a real region is taken
        if f.key == "bed_exclude_volumes" { return old == "0x0, 20x0, 20x20, 0x20" ? "0x0, 30x0, 30x30, 0x30" : "0x0, 20x0, 20x20, 0x20" }
        let t = o.type
        if t.hasPrefix("bool") { return old == "1" || old == "true" ? "0" : "1" }
        if t.hasPrefix("enum") || ["f_enum_open", "i_enum_open", "printer_agent_select"].contains(o.guiType), !store.choices(kind, f.key).isEmpty {
            return store.choices(kind, f.key).first { $0.value != old }?.value
        }
        if o.guiType == "color" { return old.uppercased() == "#112233" ? "#445566" : "#112233" }
        if FieldRow.numeric(t) {
            let pct = old.hasSuffix("%")
            guard let v = Double(pct ? String(old.dropLast()) : old) else { return nil }
            let isInt = t.hasPrefix("int"), stepBy = isInt || abs(v) >= 10 ? 1.0 : 0.05
            var n = v + stepBy
            if let hi = o.max, n > hi { n = v - stepBy }
            return String(format: "%g", n) + (pct ? "%" : "")
        }
        if t.hasPrefix("string") { return o.isCode ? old + "\n; flow" : old + " flow" }
        return nil
    }
}

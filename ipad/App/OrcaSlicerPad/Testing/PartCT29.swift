import UIKit

/// T29 (2.5.1 Preferences rows the core gained in round 6):
/// - t29-prefs: Preferences shows the core's "Use free camera" (use_free_camera), "Add STL/STEP files to recent files
///   list" (recent_models) and "Show options when adding a primitive" (enable_primitive_size_dialog) rows with the
///   core's labels; tapping "Use free camera" flips the core's value (prefs.get) and back. With recent_models on, a
///   File > Import (importFiles asImport: add_file + recents) puts the user's model first in home.recent; a plain
///   import (a drop) does not. Prefs and the recent entry are restored after.
extension ScriptedFlow {
    static let t29Steps = ["t29-prefs", "t29-shape", "t29-combo", "t29-drop"]

    static func partCT29(_ vc: MainViewController) async {
        await t29Prefs(vc)
        await t29Shape(vc)
        await t29Combo(vc)
        await t29Drop(vc)
    }

    /// t29-drop (T29 (c)/(d)): a 3MF dropped on the window with objects on the plate (load behaviour ask_when_relevant)
    /// asks `project_drop` as ProjectDropView: the file's name, two rows, "Import geometry only" preselected; Import
    /// geometry only adds the 3MF's objects (reply select_tab prepare); a second drop answered Cancel adds nothing
    /// (`canceled`). A `shared_profiles` event shows the notification; "Don't show again" closes it and turns
    /// Preferences show_shared_profiles_notification off (restored on after).
    static func t29Drop(_ vc: MainViewController) async {
        let app = vc.app, step = "t29-drop"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the question is the core's") }
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        var notes: [String] = []
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        vc.win.tab = .prepare
        let tmp = FileManager.default.temporaryDirectory
        if app.objects.isEmpty {
            let cube = tmp.appendingPathComponent("t29-cube.stl")
            try? cube20STL().write(to: cube, atomically: true, encoding: .utf8)
            _ = await app.importFiles([cube]); _ = await wait(10) { !app.objects.isEmpty }
        }
        let n0 = app.objects.count
        let file = tmp.appendingPathComponent("t29-drop.3mf")
        try? FileManager.default.removeItem(at: file)
        _ = try? await app.engine.call(Cmd.projectSave, ["path": file.path, "name": "t29-drop"])
        func drop() async -> ProjectDropModel? {
            ProjectDropModel.current = nil
            vc.openExternal([file], dropped: true)
            _ = await wait(10) { ProjectDropModel.current != nil && frame("projectdrop-ok") != nil }
            return ProjectDropModel.current
        }
        var askOK = false, importOK = false, cancelOK = false
        if let m = await drop() {
            await screen("t29-drop")
            askOK = m.filename.contains("t29-drop") && m.options.map(\.action) == [1, 2] && m.choice == 2
            notes.append("asked '\(m.title)' file '\(m.filename)' rows \(m.options.map(\.label)) preselected \(m.choice)")
            _ = FlowTargets.shared.activate("projectdrop-option-2")
            _ = FlowTargets.shared.activate("projectdrop-ok")
            let added = await wait(15) { app.objects.count == 2 * n0 }
            _ = await wait(5) { !JSON.string(app.lastLoadReply ?? [:], "select_tab").isEmpty }   // the reply follows the project event
            importOK = added && JSON.string(app.lastLoadReply ?? [:], "select_tab") == "prepare"
            notes.append("Import geometry only: objects \(n0) -> \(app.objects.count), select_tab '\(JSON.string(app.lastLoadReply ?? [:], "select_tab"))'")
        } else { notes.append("no project_drop sheet") }
        _ = await wait(3) { vc.presentedViewController == nil }
        let n1 = app.objects.count
        if await drop() != nil {
            _ = FlowTargets.shared.activate("projectdrop-cancel")
            _ = await wait(8) { JSON.bool(app.lastLoadReply ?? [:], "canceled") }
            try? await Task.sleep(for: .milliseconds(800))
            cancelOK = app.objects.count == n1 && JSON.bool(app.lastLoadReply ?? [:], "canceled")
            notes.append("Cancel: objects \(app.objects.count), canceled \(JSON.bool(app.lastLoadReply ?? [:], "canceled"))")
        }
        if importOK { _ = await app.run(Cmd.projectUndo) }
        try? FileManager.default.removeItem(at: file)

        // T29 (d): the notification and its "Don't show again".
        app.deliverForFlow(EngineEvent(kind: EventKind.sharedProfiles, data: ["text": "Shared profiles may be available for this printer.",
            "hypertext": "Browse shared profiles", "dont_show": "Don't show again", "url": "https://example.invalid", "printer": "flow"]))
        let shown = await wait(5) { frame("shared-profiles-dont-show") != nil }
        _ = FlowTargets.shared.activate("shared-profiles-dont-show")
        var off = false
        for _ in 0..<20 where !off {
            try? await Task.sleep(for: .milliseconds(250))
            for tab in JSON.array((try? await app.engine.call("prefs.get")) ?? [:], "tabs") {
                for it in JSON.array(tab, "items") where JSON.string(it, "key") == "show_shared_profiles_notification" {
                    let v = it["value"]; off = !((v as? Bool) ?? ["true", "1"].contains((v as? String) ?? ""))
                }
            }
        }
        let closed = app.sharedProfiles == nil
        _ = try? await app.engine.call("prefs.set", ["kind": "checkbox", "key": "show_shared_profiles_notification", "value": true])
        notes.append("shared_profiles shown \(shown), Don't show again: pref off \(off), closed \(closed)")
        check(step, askOK && importOK && cancelOK && shown && off && closed, notes.joined(separator: "; "))
    }

    /// t29-combo: the sidebar combos come from presets.combo (2.5.1 PlaterPresetComboBox::update): the filament combo
    /// has the "System presets" group with vendor sub-menus, the printer combo marks its selected model row. Preferences
    /// shows "Group user filament presets" (the core's 4 choices; its row steps to the next choice) and "Show
    /// unsupported presets": on, the filament combo gains the "Unsupported presets" group, every row disabled; off, it
    /// goes. A row from a sub-menu, picked as its button does, becomes slot 1's filament and the combo's
    /// selected row (any selectable row when the sub-menus hold only the selected one). Prefs and the filament are
    /// restored after.
    static func t29Combo(_ vc: MainViewController) async {
        let app = vc.app, step = "t29-combo"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the combos list presets.list") }
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        func pref(_ key: String) async -> Any? {
            let r = (try? await app.engine.call("prefs.get")) ?? [:]
            for tab in JSON.array(r, "tabs") { for it in JSON.array(tab, "items") where JSON.string(it, "key") == key { return it["value"] } }
            return nil
        }
        func isOn(_ v: Any?) -> Bool { (v as? Bool) ?? ["true", "1"].contains((v as? String) ?? "") }
        var notes: [String] = []
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        vc.win.tab = .prepare
        let unsup0 = isOn(await pref(PreferencesView.unsupportedKey)), group0 = (await pref(PreferencesView.groupKey) as? String) ?? "1"
        if unsup0 { _ = try? await app.engine.call("prefs.set", ["kind": "checkbox", "key": PreferencesView.unsupportedKey, "value": false]); app.scheduleCombos() }
        let drawn = await wait(10) { app.presetCombos["filament:0"] != nil && app.presetCombos["printer"] != nil && app.presetCombos["print"] != nil }
        let fil = app.presetCombos["filament:0"]
        let system = fil?.groups.first { $0.key == "System presets" }
        let vendorMenus = system?.entries.compactMap { if case .menu(let m, _) = $0 { return m } else { return nil } } ?? []
        let printerSel = app.presetCombos["printer"]?.rows.first { $0.selected }?.name ?? "-"
        notes.append("drawn \(drawn), filament groups \(fil?.groups.map(\.key) ?? []), vendor menus \(vendorMenus.prefix(4)), printer row '\(printerSel)'")
        let shapeOK = drawn && !vendorMenus.isEmpty && printerSel != "-" && !(fil?.groups.contains { $0.key == "Unsupported presets" } ?? true)

        // Preferences: both rows, near the sheet's end.
        vc.perform(.preferences)
        func scrolls(_ v: UIView) -> [UIScrollView] { ((v as? UIScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
        let ids = ["pref-\(PreferencesView.groupKey)", "pref-\(PreferencesView.unsupportedKey)"]
        var shown = false
        for _ in 0..<12 where !shown {
            try? await Task.sleep(for: .milliseconds(400))
            if let sv = vc.presentedViewController.map({ scrolls($0.view) })?.max(by: { $0.contentSize.height < $1.contentSize.height }) {
                sv.setContentOffset(CGPoint(x: 0, y: max(0, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)), animated: false)
                sv.layoutIfNeeded()
            }
            shown = ids.allSatisfy { frame($0) != nil }
        }
        await screen(step)
        _ = FlowTargets.shared.activate(ids[1])
        let unsupOn = await wait(8) {
            app.presetCombos["filament:0"]?.groups.first { $0.key == "Unsupported presets" }.map { !$0.rows.isEmpty && $0.rows.allSatisfy(\.disabled) } ?? false
        }
        let nUnsup = app.presetCombos["filament:0"]?.groups.first { $0.key == "Unsupported presets" }?.rows.count ?? 0
        _ = FlowTargets.shared.activate(ids[1])
        let unsupOff = await wait(8) { !(app.presetCombos["filament:0"]?.groups.contains { $0.key == "Unsupported presets" } ?? true) }
        _ = FlowTargets.shared.activate(ids[0])
        let next = String(((Int(group0) ?? 1) + 1) % 4)
        var stepped = false
        for _ in 0..<12 where !stepped {
            try? await Task.sleep(for: .milliseconds(300))
            stepped = (await pref(PreferencesView.groupKey) as? String) == next
        }
        notes.append("rows \(shown), unsupported on \(unsupOn) (\(nUnsup) disabled rows) off \(unsupOff), grouping \(group0)->\(next) \(stepped)")
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        _ = try? await app.engine.call("prefs.set", ["kind": "combobox", "key": PreferencesView.groupKey, "value": group0])
        app.scheduleCombos()

        // A System row from a vendor sub-menu, picked as its button does.
        let before = app.filaments.first?.name ?? ""
        var picked = "-", selectedOK = false
        // A row from a sub-menu first (any group), else any selectable row.
        let groups = app.presetCombos["filament:0"]?.groups ?? []
        let inMenus = groups.flatMap { $0.rows.filter { !$0.submenu.isEmpty } }, all = groups.flatMap(\.rows)
        notes.append("\(all.count) rows, \(inMenus.count) in sub-menus")
        if let r = (inMenus + all).first(where: { !$0.selected && !$0.disabled }) {
            picked = r.name
            app.selectPreset(type: "filament", name: r.name, slot: 0)
            selectedOK = await wait(10) {
                app.filaments.first?.name == r.name && app.presetCombos["filament:0"]?.rows.first { $0.selected }?.name == r.name
            }
            if !before.isEmpty { await app.switchPreset(type: "filament", name: before, slot: 0) }
        }
        notes.append("picked '\(picked)' selected \(selectedOK), back to '\(app.filaments.first?.name ?? "-")'")
        if unsup0 { _ = try? await app.engine.call("prefs.set", ["kind": "checkbox", "key": PreferencesView.unsupportedKey, "value": true]); app.scheduleCombos() }
        check(step, shapeOK && shown && unsupOn && unsupOff && stepped && selectedOK, notes.joined(separator: "; "))
    }

    /// t29-shape: with "Show options when adding a primitive" on, the plate menu's Add Shape ▸ Cube asks 2.5.1's
    /// PrimitiveSizeDialog (object.shape_size: title, 3 fields, Uniform scale); doubling the first field doubles the
    /// others; OK adds a cube of that size; Cancel adds nothing; with the row off the cube is added without asking.
    /// The pref and the added cubes are restored after.
    static func t29Shape(_ vc: MainViewController) async {
        let app = vc.app, step = "t29-shape"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the dialog is the core's") }
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        func setPref(_ v: Bool) async { _ = try? await app.engine.call("prefs.set", ["kind": "checkbox", "key": "enable_primitive_size_dialog", "value": v]) }
        var notes: [String] = []
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        vc.win.tab = .prepare
        var was = true
        for tab in JSON.array((try? await app.engine.call("prefs.get")) ?? [:], "tabs") {
            for it in JSON.array(tab, "items") where JSON.string(it, "key") == "enable_primitive_size_dialog" {
                let v = it["value"]; was = (v as? Bool) ?? ["true", "1"].contains((v as? String) ?? "")
            }
        }
        await setPref(true)
        func open() async -> PrimitiveSizeModel? {
            PrimitiveSizeModel.current = nil
            vc.runPlateMenu(app.currentPlate, "add:invalid:Cube")
            _ = await wait(8) { PrimitiveSizeModel.current != nil && frame("shape-ok") != nil }
            return PrimitiveSizeModel.current
        }
        let n0 = app.objects.count
        var okOK = false, scaleOK = false
        if let m = await open() {
            let v = m.texts.compactMap(Double.init)
            await screen("t29-shape")
            m.edit(0, PrimitiveSizeModel.format(v[0] * 2))
            let want2 = v.map { $0 * 2 }
            scaleOK = m.texts.compactMap(Double.init).enumerated().allSatisfy { abs($1 - want2[$0]) < 0.011 }
            notes.append("dialog '\(JSON.string(m.reply, "title"))' fields \(v) uniform \(m.uniform) -> \(m.texts)")
            _ = FlowTargets.shared.activate("shape-ok")
            let added = await wait(10) { app.objects.count == n0 + 1 }
            let size = app.objects.last?.size ?? []
            okOK = v.count == 3 && added && size.count == 3 && zip(size, want2).allSatisfy { abs($0 - $1) < 0.05 }
            notes.append("OK added \(added) size \(size.map { PrimitiveSizeModel.format($0) })")
        } else { notes.append("no dialog") }
        _ = await wait(3) { vc.presentedViewController == nil }
        var cancelOK = false
        if await open() != nil {
            _ = FlowTargets.shared.activate("shape-cancel")
            try? await Task.sleep(for: .milliseconds(1500))
            cancelOK = app.objects.count == n0 + 1 && vc.presentedViewController == nil
        }
        await setPref(false)
        PrimitiveSizeModel.current = nil
        vc.runPlateMenu(app.currentPlate, "add:invalid:Cube")
        let direct = await wait(10) { app.objects.count == n0 + 2 }
        let offOK = direct && PrimitiveSizeModel.current == nil
        notes.append("Cancel adds nothing \(cancelOK); off: added without asking \(offOK)")
        await setPref(was)
        _ = await app.run(Cmd.projectUndo); _ = await app.run(Cmd.projectUndo)
        check(step, scaleOK && okOK && cancelOK && offOK, notes.joined(separator: "; "))
    }

    static func t29Prefs(_ vc: MainViewController) async {
        let app = vc.app, step = "t29-prefs"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: Preferences rows are the core's") }
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        func prefs() async -> [String: Any] {
            var out: [String: Any] = [:]
            let r = (try? await app.engine.call("prefs.get")) ?? [:]
            for tab in JSON.array(r, "tabs") { for it in JSON.array(tab, "items") { out[JSON.string(it, "key")] = it } }
            return out
        }
        func on(_ p: [String: Any], _ key: String) -> Bool {
            let v = (p[key] as? [String: Any])?["value"]; return (v as? Bool) ?? ["true", "1"].contains((v as? String) ?? "")
        }
        func setPref(_ key: String, _ v: Bool) async { _ = try? await app.engine.call("prefs.set", ["kind": "checkbox", "key": key, "value": v]) }
        var notes: [String] = []
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        let p0 = await prefs()
        let keys = PreferencesView.coreBoxKeys
        let labels = keys.map { JSON.string((p0[$0] as? [String: Any]) ?? [:], "label") }
        let cam0 = on(p0, "use_free_camera"), rec0 = on(p0, "recent_models")
        notes.append("core labels \(labels)")

        // The rows: drawn near the sheet's end, scrolled down until made.
        vc.perform(.preferences)
        func scrolls(_ v: UIView) -> [UIScrollView] { ((v as? UIScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
        var shown = false
        for _ in 0..<12 where !shown {
            try? await Task.sleep(for: .milliseconds(400))
            if let sv = vc.presentedViewController.map({ scrolls($0.view) })?.max(by: { $0.contentSize.height < $1.contentSize.height }) {
                sv.setContentOffset(CGPoint(x: 0, y: max(0, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)), animated: false)
                sv.layoutIfNeeded()
            }
            shown = keys.allSatisfy { frame("pref-\($0)") != nil }
        }
        if !shown { shown = await wait(6) { keys.allSatisfy { frame("pref-\($0)") != nil } } }
        await screen("t29-prefs")
        let tapped = FlowTargets.shared.activate("pref-use_free_camera")
        try? await Task.sleep(for: .milliseconds(800))
        let flipped = on(await prefs(), "use_free_camera") == !cam0
        _ = FlowTargets.shared.activate("pref-use_free_camera")
        try? await Task.sleep(for: .milliseconds(600))
        let back = on(await prefs(), "use_free_camera") == cam0
        notes.append("rows \(shown), free camera tapped \(tapped) flipped \(flipped) back \(back)")
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        let labelsOK = labels == ["Use free camera", "Add STL/STEP files to recent files list", "Show options when adding a primitive"]

        // recent_models on: File > Import lists the model first; a drop (plain import) does not.
        await setPref("recent_models", true)
        vc.win.tab = .prepare
        let tmp = FileManager.default.temporaryDirectory
        let doc = tmp.appendingPathComponent("t29-import.stl"), drop = tmp.appendingPathComponent("t29-drop.stl")
        try? cube20STL().write(to: doc, atomically: true, encoding: .utf8)
        try? cube20STL().write(to: drop, atomically: true, encoding: .utf8)
        func recent() async -> [String] {
            JSON.array((try? await app.engine.call(Cmd.homeRecent)) ?? [:], "result").map { JSON.string($0, "path") }
        }
        let n0 = app.objects.count
        _ = await app.importFiles([doc], asImport: true); _ = await wait(10) { app.objects.count > n0 }
        let afterImport = await recent()
        _ = await app.importFiles([drop]); _ = await wait(10) { app.objects.count > n0 + 1 }
        let afterDrop = await recent()
        let importOK = afterImport.first == doc.path && !afterDrop.contains(drop.path)
        notes.append("recent first '\(((afterImport.first ?? "-") as NSString).lastPathComponent)', drop listed \(afterDrop.contains(drop.path))")
        _ = await app.homeMessage("homepage_delete_recentfile", path: doc.path)
        await setPref("recent_models", rec0)
        try? FileManager.default.removeItem(at: doc); try? FileManager.default.removeItem(at: drop)

        check(step, labelsOK && shown && tapped && flipped && back && importOK, notes.joined(separator: "; "))
    }
}

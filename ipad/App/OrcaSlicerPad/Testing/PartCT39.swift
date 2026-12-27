import UIKit

/// T39 (the settings tab rest: 2.5.1 Tab, SavePresetDialog, OptionsGroup), on the real core:
/// - t39-wiki: a tap on an option's label opens its wiki page (2.5.1 Line::label_path -> OptionsGroup::get_url,
///   https://www.orcaslicer.com/wiki/<path>); under the flow the URL is recorded, not opened.
/// - t39-labels: ConfigManipulation::set_option_label: Brim type "Brim ears" relabels brim_width "Brim ear radius", another
///   brim type puts "Brim width" back. Own state: brim_type put back, the process preset discarded if it was clean.
/// - t39-save-options: SavePresetDialog's "Preset Inside Project" (`to_project`) saves a project preset (config.get
///   `project`, inherits the system preset), "Detach from parent" (`detach`) a user preset that inherits nothing. Own
///   state: both deleted again (presets.delete_ask, Yes) and the first process preset selected again.
/// - t39-delete: the sheet's Delete button (Tab::m_btn_delete_preset, shown for can_overwrite presets) asks 2.5.1's
///   "Are you sure you want to delete the selected preset?"; Yes deletes the user preset, which leaves the preset list.
/// - t39-compare: DiffPresetDialog (`presets.compare`): the process preset against a saved copy with another layer height
///   lists layer_height with both values under '"left" vs "right"'; a preset against itself is equal; the settings
///   sheet's Compare button opens the sheet. Own state: the copy deleted, the first process preset selected again.
/// - t39-sidebar-compare: the sidebar's process row has the embedded tab's Compare button; it opens the compare sheet.
/// - t39-ramming: RammingDialog: the default parameters parse into 10 speeds over 2.5 s and the chart's spline samples
///   them back within 0.3 mm³/s of the stored speeds; Filament > Multimaterial shows the Ramming "Set…" row, which opens
///   the sheet; a 3000 ms time and a dragged point write a 12-speed string through config.set. Own state: the original
///   string put back.
extension ScriptedFlow {
    static let t39Steps = ["t39-wiki", "t39-labels", "t39-save-options", "t39-delete", "t39-compare", "t39-sidebar-compare",
                           "t39-ramming"]

    static func partCT39(_ vc: MainViewController) async {
        let app = vc.app, store = app.settings, e = app.engine
        guard !e.isMock else {
            for s in t39Steps where want(s) { check(s, true, "mock engine: the settings are the core's") }
            return
        }
        vc.win.gizmo = nil
        vc.win.tab = .prepare
        await store.load(.print)
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        func closeSheets() async {
            if vc.presentedViewController != nil { vc.dismiss(animated: false) }
            _ = await wait(3) { vc.presentedViewController == nil }
        }
        func openSheet() async -> Bool {
            vc.showSettings(.print, page: nil)
            return await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
        }
        /// A core `message` question: (title, message) once it shows.
        func question(_ secs: Double = 15) async -> (title: String, message: String)? {
            guard await wait(secs, { vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" }) else { return nil }
            try? await Task.sleep(for: .milliseconds(300))
            let a = vc.topPresenter as? UIAlertController
            return (a?.title ?? "", a?.message ?? "")
        }
        func answer(_ title: String) async {
            vc.answerShownQuestion(title)
            _ = await wait(5) { vc.topPresenter.view.accessibilityIdentifier != "coreQuestion" }
        }
        /// The selected process preset deleted through the core's Tab::delete_preset, its question answered Yes.
        func deleteSelected() async -> (asked: String, deleted: Bool) {
            let t = Task { await store.deletePreset(.print) }
            let q = await question()
            if q != nil { await answer("Yes") }
            let gone = await t.value
            await app.refreshPresets()
            return (q?.message ?? "no question", gone)
        }
        func inherits(_ name: String) async -> String? {
            guard let r = try? await e.call(Cmd.presetsList, ["type": "print"]) else { return nil }
            return JSON.array(r, "result").first { JSON.string($0, "name") == name }.map { JSON.string($0, "inherits") }
        }
        let p0 = store.states[.print]?.preset ?? ""
        func reselect() async {
            await store.load(.print)
            guard !p0.isEmpty, store.states[.print]?.preset != p0 else { return }
            app.selectPreset(type: "print", name: p0)
            _ = await wait(5) { app.printList.first { $0.selected }?.name == p0 }
            await store.load(.print)
        }

        if want("t39-wiki") {
            // the first single-option line with a wiki path on the first Process page
            let page = store.shownPages(.print).first
            let line = page?.groups.flatMap { store.lines(.print, $0, search: "") }
                .first { $0.wiki != nil && $0.fields.count == 1 && $0.custom == nil && !$0.isOverride }
            let key = line?.fields.first?.key ?? "-"
            let expected = line?.wiki.flatMap(SettingsStore.wikiURL)
            FieldRow.lastWiki = nil
            let open = await openSheet()
            let drawn = await wait(5) { frame("wiki-\(key)") != nil }
            let tapped = FlowTargets.shared.activate("wiki-\(key)")
            let opened = await wait(3) { FieldRow.lastWiki != nil }
            await closeSheets()
            check("t39-wiki", open && drawn && tapped && opened && FieldRow.lastWiki == expected
                  && expected?.absoluteString.hasPrefix("https://www.orcaslicer.com/wiki/") == true,
                  "page \(page?.title ?? "-"), \(key) label: sheet \(open), drawn \(drawn), tapped \(tapped) -> \(FieldRow.lastWiki?.absoluteString ?? "nothing") (want \(expected?.absoluteString ?? "-"))")
        }

        if want("t39-labels") {
            let wasDirty = store.states[.print]?.isDirty ?? false
            let bt = SettingsStore.Field(key: "brim_type", index: nil)
            let b0 = store.states[.print]?.values["brim_type"] as? String ?? ""
            let values = store.option("brim_type")?.enumValues ?? []
            let ear = values.first { $0.contains("ear") && !$0.contains("paint") } ?? "brim_ears"
            let other = values.first { $0 == "outer_only" } ?? "outer_only"
            await store.set(.print, bt, ear)
            let l1 = store.optionLabel(.print, "brim_width")
            await store.set(.print, bt, other)
            let l2 = store.optionLabel(.print, "brim_width")
            if !b0.isEmpty { await store.set(.print, bt, b0) }
            if !wasDirty, store.states[.print]?.isDirty == true { await store.discard(.print) }
            check("t39-labels", l1 == "Brim ear radius" && l2 == "Brim width",
                  "brim_type \(b0) -> \(ear): brim_width label \(l1 ?? "nil"); -> \(other): \(l2 ?? "nil")")
        }

        if want("t39-save-options") {
            var notes: [String] = []
            let projName = "T39 project preset", detName = "T39 detached preset"
            let ok1 = await store.save(.print, as: projName, toProject: true)
            let s1 = store.states[.print]
            let inh1 = await inherits(projName)
            let proj = ok1 && s1?.preset == projName && s1?.isProject == true && s1?.canOverwrite == true && inh1 == p0
            notes.append("to_project: saved \(ok1), selected \(s1?.preset ?? "-"), project \(s1?.isProject ?? false), inherits \(inh1 ?? "nil")")
            let d1 = await deleteSelected()
            notes.append("deleted \(d1.deleted) (\(d1.asked))")
            await reselect()
            let ok2 = await store.save(.print, as: detName, detach: true)
            let s2 = store.states[.print]
            let inh2 = await inherits(detName)
            let det = ok2 && s2?.preset == detName && s2?.isProject == false && inh2 == ""
            notes.append("detach: saved \(ok2), selected \(s2?.preset ?? "-"), project \(s2?.isProject ?? true), inherits '\(inh2 ?? "nil")'")
            let d2 = await deleteSelected()
            notes.append("deleted \(d2.deleted)")
            await reselect()
            let left = app.printList.contains { $0.name == projName || $0.name == detName }
            check("t39-save-options", proj && det && d1.deleted && d2.deleted && !left, notes.joined(separator: "; ") + "; left in list \(left)")
        }

        if want("t39-delete") {
            let name = "T39 delete preset"
            let saved = await store.save(.print, as: name)
            await app.refreshPresets()
            let can = store.states[.print]?.canOverwrite == true
            let open = await openSheet()
            let shown = await wait(5) { frame("settings-delete-print") != nil }
            let tapped = FlowTargets.shared.activate("settings-delete-print")
            let q = await question()
            if q != nil { await answer("Yes") }
            let gone = await wait(10) { store.states[.print]?.preset != name }
            await app.refreshPresets()
            let listed = app.printList.contains { $0.name == name }
            let after = store.states[.print]
            await closeSheets()
            await reselect()
            check("t39-delete", saved && can && open && shown && tapped
                  && q?.message.contains("Are you sure you want to delete the selected preset?") == true
                  && gone && !listed && after?.canOverwrite == false,
                  "saved \(saved) (can_overwrite \(can)); sheet \(open), Delete shown \(shown), tapped \(tapped); asked '\(q?.title ?? "-")': \(q?.message ?? "nothing"); deleted \(gone), still listed \(listed); now \(after?.preset ?? "-") (Delete shown: \(after?.canOverwrite ?? true))")
        }
            if want("t39-compare") {
            let name = "T39 compare preset"
            let lh = SettingsStore.Field(key: "layer_height", index: nil)
            let v0 = "\(store.states[.print]?.values["layer_height"] ?? "0.2")"
            let newV = v0.hasPrefix("0.12") ? "0.16" : "0.12"
            await store.set(.print, lh, newV)
            let saved = await store.save(.print, as: name)
            await app.refreshPresets()
            let r = (try? await e.call(Cmd.presetsCompare, ["type": "print", "left": p0, "right": name])) ?? [:]
            let row = JSON.array(r, "rows").first { JSON.string($0, "key") == "layer_height" }
            let same = (try? await e.call(Cmd.presetsCompare, ["type": "print", "left": p0, "right": p0])) ?? [:]
            let open = await openSheet()
            let shown = await wait(5) { frame("settings-compare-print") != nil }
            let tapped = FlowTargets.shared.activate("settings-compare-print")
            let drawn = await wait(5) { ComparePresetsSheet.open }
            await screen("t39-compare")
            await closeSheets()
            var deleted = false
            if store.states[.print]?.preset == name { deleted = await deleteSelected().deleted }
            await reselect()
            let title = JSON.string(r, "title"), old = JSON.string(row ?? [:], "old"), new = JSON.string(row ?? [:], "new")
            check("t39-compare", saved && title == "\"\(p0)\" vs \"\(name)\"" && row != nil && old != new && new.hasPrefix(newV)
                  && JSON.bool(same, "equal") && JSON.array(same, "rows").isEmpty && open && shown && tapped && drawn && deleted,
                  "saved \(saved); '\(title)': \(JSON.array(r, "rows").count) rows, layer_height \(old) -> \(new) in '\(JSON.string(row ?? [:], "category"))/\(JSON.string(row ?? [:], "group"))'; self equal \(JSON.bool(same, "equal")); sheet \(open), button \(shown), tapped \(tapped), compare sheet \(drawn); copy deleted \(deleted)")
        }

        if want("t39-sidebar-compare") {
            await closeSheets()
            ComparePresetsSheet.open = false
            let shown = await wait(6) { frame("sidebar-compare-print") != nil }
            let tapped = FlowTargets.shared.activate("sidebar-compare-print")
            let drawn = await wait(5) { ComparePresetsSheet.open }
            await screen("t39-sidebar-compare")
            await closeSheets()
            check("t39-sidebar-compare", shown && tapped && drawn, "sidebar button \(shown), tapped \(tapped), compare sheet \(drawn)")
        }

        if want("t39-ramming") {
            var notes: [String] = []
            let def = "120 100 6.6 6.8 7.2 7.6 7.9 8.2 8.7 9.4 9.9 10.0| 0.05 6.6 0.45 6.8 0.95 7.8 1.45 8.3 1.95 9.7 2.45 10 2.95 7.6 3.45 7.6 3.95 7.6 4.45 7.6 4.95 7.6"
            let dm = RammingModel(def)
            let stored = [6.6, 6.8, 7.2, 7.6, 7.9, 8.2, 8.7, 9.4, 9.9, 10.0]
            let diff = zip(dm.speeds, stored).map { abs($0 - $1) }.max() ?? 99
            let parsed = dm.widthMult == 120 && dm.stepMult == 100 && dm.time == 2.5 && dm.buttons.count == 11 && dm.speeds.count == 10
            notes.append("default: time \(dm.time) s, \(dm.buttons.count) points, volume \(Int(dm.volume)) mm³, speeds \(dm.speeds.map { String(format: "%.2f", $0) }) (max diff \(String(format: "%.2f", diff)))")
            let m0 = store.mode
            if m0 == "simple" { store.setMode("expert"); _ = await wait(3) { store.mode == "expert" } }   // a comAdvanced line
            await store.load(.filament)
            let f = RammingRow.field
            let v0 = store.value(.filament, f)
            vc.showSettings(.filament, page: "Multimaterial")
            let open = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
            try? await Task.sleep(for: .milliseconds(500))
            store.jump(to: "filament_ramming_parameters", .filament)
            let row = await wait(5) { frame("ramming-set") != nil }
            let tapped = FlowTargets.shared.activate("ramming-set")
            let sheet = await wait(5) { RammingSheet.current != nil }
            var wrote = false, written = ""
            if let b = RammingSheet.current {
                b.wrappedValue.setTime(3.0)
                b.wrappedValue.move(0, toSpeed: 8, uniform: false)
                try? await Task.sleep(for: .milliseconds(800))   // the sheet's slide-in
                await screen("t39-ramming")
                RammingSheet.ok?()
                written = RammingSheet.lastSaved ?? ""
                wrote = await wait(5) { store.value(.filament, f) == written }
            }
            let back = RammingModel(written)
            notes.append("sheet \(open), row \(row), tapped \(tapped), ramming sheet \(sheet); wrote '\(written.prefix(60))…' \(wrote): \(back.speeds.count) speeds, first point \(back.buttons.first.map { "\($0.y)" } ?? "-")")
            if !v0.isEmpty { await store.set(.filament, f, v0) }
            let restored = store.value(.filament, f) == v0
            await closeSheets()
            if m0 == "simple" { store.setMode(m0); _ = await wait(3) { store.mode == m0 } }
            notes.append("mode \(m0), put back \(restored)")
            check("t39-ramming", parsed && diff < 0.3 && open && row && tapped && sheet && wrote && back.speeds.count == 12
                  && back.buttons.first?.y == 8 && restored, notes.joined(separator: "; "))
        }
    }
}

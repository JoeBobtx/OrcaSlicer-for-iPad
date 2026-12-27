import UIKit

/// FLOW_ONLY=t19 (feature T19, core 5cc44ef): the printer card's Variant box and "Set filaments to use".
/// - t19-nozzle-cards: Bambu P1S's single Nozzle card (a Flow pick, presets.nozzle_flow) and H2D's Left / Right cards
///   (diameters, Flow, the AMS count popup: presets.ams_count lowers the other nozzle's limit); the models are removed after.
/// - t39-variant (T19/T39, core 9148d64 + b60aa73): on the H2D the Process settings' first page with per-nozzle options
///   shows the variant switch (settings.variant) with the multi_extruder icon on those rows; a tap on the second tag
///   moves the fields to its column; an edit there lands in that column only and turns the tag orange; the copy button
///   asks copy_parameters (CopyParametersView: the edited row, source and ticked target cells), Yes copies it to the
///   first column; pressed again it shows "No modifications need to be copied."; the Filament settings show the
///   variant combo, whose pick changes the column. The edits are discarded and the model removed after.
/// - t19-nozzle-count: Bambu Lab H2C 0.4 (a multi-nozzle printer, 2.5.1 MultiNozzleSync): the dual cards' titles read
///   "( 1 )" / "( 6 )" with edit icons; the right icon opens "Set nozzle count" (nozzle_count.open, max 6); 3 and Confirm
///   (nozzle_count.confirm) puts "( 3 )" on the card; with the right flow on Hybrid the sheet has a row per type, all 0 shows
///   the zero error and over the max the exceed error (Confirm disabled, the sheet stays); Cancel changes nothing.
/// - t19-nozzle: the bundled Qidi X-Plus 4 0.4 preset; the Variant box (presets.state printer.nozzle) lists 0.4 and 0.6;
///   a pick (presets.switch_nozzle) switches the printer to the 0.6 preset and the box follows; back to 0.4.
/// - t19-filaments: the filament gear opens the sheet (filaments.set.list); ticking a filament that the combos do not
///   list and Confirm (filaments.set.save) adds it to the sidebar's filament list; unticked and Confirm removes it.
/// - t19-unsaved: with a dirty process preset, Confirm brings the core's `unsaved_presets` question in its sheet (the
///   edited option listed); Discard saves the set and drops the edit; the set is restored after.
/// - t19-create: the set's custom tab, "Create Filament" (filament_create.*): Create with nothing brings the core's Info
///   message and the sheet stays; a custom vendor, PLA, serial "Flow<n>", a base preset and only the current printer
///   ticked, Create brings "Filament Created Successfully", the sheet closes and the new preset is in the filament list.
/// - t19-edit: that filament's custom row opens "Edit Filament" (filament_edit.*): its preset listed; + Add Preset for
///   another printer adds a second; Delete Preset on it, No keeps it, Yes removes it; Delete (Yes) removes the filament.
extension ScriptedFlow {
    static let t19Steps = ["t19-nozzle", "t19-nozzle-cards", "t39-variant", "t19-nozzle-count", "t19-filaments", "t19-unsaved", "t19-create", "t19-edit"]

    static func partCT19(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock else {
            for s in t19Steps where want(s) { check(s, true, "mock engine: the variants and the filament page are the core's") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        vc.win.sidebarShown = true
        func closeTip() async {
            let tip = await wait(1) { vc.topPresenter is UIAlertController }
            if tip { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        func value(_ b: AppModel.NozzleBox) -> String { b.choices.indices.contains(b.selected) ? b.choices[b.selected] : "-" }
        let xplus = "Qidi X-Plus 4 0.4 nozzle"
        let original = app.printer?.name ?? ""
        if original != xplus { await app.switchPreset(type: "printer", name: xplus) }
        await closeTip()

        if want("t19-nozzle") {
            let boxShown = await wait(4) { frame("nozzle-variant") != nil }
            let b0 = app.nozzle, fil0 = app.filaments.first?.name ?? ""
            let r1 = await app.switchNozzle("0.6")
            await closeTip()
            let on6 = await wait(4) { (app.printer?.name ?? "").contains("0.6 nozzle") && value(app.nozzle) == "0.6" }
            let fil6 = app.filaments.first?.name ?? ""
            let r2 = await app.switchNozzle("0.4")
            await closeTip()
            let on4 = await wait(4) { app.printer?.name == xplus && value(app.nozzle) == "0.4" }
            check("t19-nozzle", app.printer?.name == xplus && boxShown && b0.choices.contains("0.6") && value(b0) == "0.4" && on6 && on4
                    && JSON.bool(r1, "switched") && JSON.bool(r2, "switched"),
                  "\(b0.title) box shown \(boxShown): [\(b0.choices.joined(separator: ", "))] at \(value(b0)), type \(b0.type); "
                  + "→ 0.6 switched \(JSON.bool(r1, "switched")) printer \(on6) (filament \(fil0) → \(fil6)); "
                  + "→ 0.4 switched \(JSON.bool(r2, "switched")) back \(on4)")
        }

        if want("t19-nozzle-cards") {
            var notes: [String] = []
            // Bambu Lab P1S (the single Nozzle card with flow variants) and H2D (the Left / Right cards), enabled for the
            // test and removed after.
            let models = (try? await e.call(Cmd.vendorsModels, ["vendor": "BBL"]))?["models"] as? [[String: Any]] ?? []
            var enabled: [String] = []
            for key in ["P1S", "H2D"] {
                if let m = models.first(where: { JSON.string($0, "name").hasSuffix(key) }) {
                    let id = JSON.string(m, "id")
                    _ = try? await e.call(Cmd.vendorsSetEnabled, ["vendor": "BBL", "model": id, "nozzle": "0.4", "enabled": true])
                    enabled.append(id)
                }
            }
            _ = await app.run(Cmd.vendorsApply)
            await app.refreshPresets()
            let p1s = app.printerList.first { $0.name.contains("P1S 0.4") }?.name ?? "Bambu Lab P1S 0.4 nozzle"
            let h2d = app.printerList.first { $0.name.contains("H2D 0.4") }?.name ?? "Bambu Lab H2D 0.4 nozzle"
            notes.append("BBL models \(models.count), enabled [\(enabled.joined(separator: ", "))]")
            // The single card.
            await app.switchPreset(type: "printer", name: p1s)
            await closeTip()
            let cardOK = await wait(5) { app.printer?.name == p1s && frame("nozzle-card") != nil && frame("nozzle-flow-0") != nil }
            let f0 = app.nozzle.rows.first?.flow ?? AppModel.NozzleFlow()
            var flowSet = false
            if let other = f0.choices.first(where: { $0 != f0.current }), let back = f0.current {
                _ = await app.setNozzleFlow(0, other.value)
                flowSet = await wait(3) { app.nozzle.rows.first?.flow.current?.value == other.value }
                _ = await app.setNozzleFlow(0, back.value)
            }
            notes.append("\(app.printer?.name ?? "-"): card \(cardOK), \(app.nozzle.rows.count) row(s) \(app.nozzle.rows.first?.diameter ?? "-"), "
                         + "flow [\(f0.choices.map(\.label).joined(separator: ", "))] at \(f0.current?.label ?? "-"), set \(flowSet)")
            // The dual cards.
            await app.switchPreset(type: "printer", name: h2d)
            await closeTip()
            let dualOK = await wait(5) { app.printer?.name == h2d && frame("nozzle-dual-0") != nil && frame("nozzle-dual-1") != nil }
            let L = app.nozzle.left, R = app.nozzle.right, boxHidden = !app.nozzle.shown
            notes.append("\(app.printer?.name ?? "-"): dual \(dualOK), box shown \(app.nozzle.shown); \(L?.title ?? "-") \(L?.diameter ?? "-") "
                         + "[\(L?.choices.joined(separator: ", ") ?? "")] flow \(L?.flow.current?.label ?? "-") [\(L?.flow.choices.map(\.label).joined(separator: ", ") ?? "")], "
                         + "AMS \(L?.n4 ?? -1)/\(L?.n1 ?? -1) of \(L?.max4 ?? -1)/\(L?.max1 ?? -1); \(R?.title ?? "-") \(R?.diameter ?? "-") AMS \(R?.n4 ?? -1)/\(R?.n1 ?? -1)")
            // The AMS popup: one more AMS(4 slots) on the left lowers the right's limit; then back.
            FlowTargets.shared.activate("nozzle-dual-0-ams")
            let popup = await wait(3) { frame("nozzle-ams-popup") != nil }
            let n40 = L?.n4 ?? 0, n10 = L?.n1 ?? 0, rmax0 = R?.max4 ?? -1
            let want4 = min(n40 + 1, L?.max4 ?? 4)
            _ = await app.setAMSCount(0, n4: want4, n1: n10)
            let amsSet = await wait(3) { app.nozzle.left?.n4 == want4 }
            let rmax1 = app.nozzle.right?.max4 ?? -1
            await screen("t19-nozzle-dual")
            _ = await app.setAMSCount(0, n4: n40, n1: n10)
            let amsBack = await wait(3) { app.nozzle.left?.n4 == n40 }
            FlowTargets.shared.activate("nozzle-ams-done")
            let popupGone = await wait(3) { frame("nozzle-ams-popup") == nil }
            var dualFlow = true
            if let lf = L?.flow, lf.shown, let other = lf.choices.first(where: { $0 != lf.current }), let back = lf.current {
                _ = await app.setNozzleFlow(0, other.value)
                dualFlow = await wait(3) { app.nozzle.left?.flow.current?.value == other.value }
                _ = await app.setNozzleFlow(0, back.value)
            }
            notes.append("AMS popup \(popup): left AMS(4) \(n40) → \(want4) set \(amsSet), right max \(rmax0) → \(rmax1), back \(amsBack), closed \(popupGone); left flow set \(dualFlow)")
            // The left card's diameter combo: another diameter sets that nozzle alone (presets.switch_nozzle, the preset
            // stays); the right one's diameter again puts the pair back on the preset.
            let combo = frame("nozzle-dual-0-diameter") != nil, dia0 = app.nozzle.left?.diameter ?? "", diaR = app.nozzle.right?.diameter ?? ""
            var diaSet = false, diaBack = false
            if let dia = app.nozzle.left?.choices.first(where: { $0 != dia0 }) {
                let r = await app.switchNozzles(left: dia, right: diaR)
                diaSet = await wait(3) { app.nozzle.left?.diameter == dia && app.nozzle.right?.diameter == diaR && app.printer?.name == h2d }
                notes.append("left diameter \(dia0) → \(dia): \(app.nozzle.left?.diameter ?? "-")/\(app.nozzle.right?.diameter ?? "-") \(diaSet), switched \(JSON.bool(r, "switched"))")
                // the pair differs from the preset: the core asks about the unsaved printer edits first; Discard goes on
                let pair = Task { @MainActor in await app.switchNozzles(left: dia0, right: diaR) }
                let asked = await wait(5) { vc.shownQuestionKind == "unsaved_changes" && frame("unsaved-btn-discard") != nil }
                if asked { _ = FlowTargets.shared.activate("unsaved-btn-discard") }
                _ = await pair.value
                await closeTip()
                notes.append("asked about the edits \(asked)")
                diaBack = await wait(5) { app.nozzle.left?.diameter == dia0 && app.nozzle.right?.diameter == diaR && app.printer?.name == h2d }
                notes.append("back \(diaBack)")
                _ = try? await e.call("presets.discard", ["type": "printer"])
                await app.refreshPresets()
            }
            // Back to the X-Plus 4; the Bambu models are removed again.
            await app.switchPreset(type: "printer", name: xplus)
            await closeTip()
            for id in enabled { _ = try? await e.call(Cmd.vendorsSetEnabled, ["vendor": "BBL", "model": id, "nozzle": "0.4", "enabled": false]) }
            _ = await app.run(Cmd.vendorsApply)
            await app.refreshPresets()
            let back = await wait(4) { app.printer?.name == xplus }
            notes.append("back on \(app.printer?.name ?? "-") \(back)")
            check("t19-nozzle-cards", enabled.count == 2 && cardOK && flowSet && dualOK && boxHidden && L != nil && R != nil
                    && popup && amsSet && rmax1 == rmax0 - (want4 - n40) && amsBack && popupGone && dualFlow && combo && diaSet && diaBack && back,
                  notes.joined(separator: "; "))
        }

        if want("t39-variant") {
            var notes: [String] = [], ok = false
            let models = (try? await e.call(Cmd.vendorsModels, ["vendor": "BBL"]))?["models"] as? [[String: Any]] ?? []
            let h2dID = models.first { JSON.string($0, "name").hasSuffix("H2D") }.map { JSON.string($0, "id") }
            if let h2dID { _ = try? await e.call(Cmd.vendorsSetEnabled, ["vendor": "BBL", "model": h2dID, "nozzle": "0.4", "enabled": true]) }
            _ = await app.run(Cmd.vendorsApply)
            await app.refreshPresets()
            let h2d = app.printerList.first { $0.name.contains("H2D 0.4") }?.name ?? "Bambu Lab H2D 0.4 nozzle"
            await app.switchPreset(type: "printer", name: h2d)
            await closeTip()
            for t in ["print", "filament"] { _ = try? await e.call(Cmd.presetsDiscard, ["type": t]) }
            let store = app.settings
            func column(_ key: String, _ i: Int) async -> String {
                let v = JSON.dict((try? await e.call(Cmd.configGet, ["type": "print"])) ?? [:], "values")[key]
                guard let a = v as? [Any], a.indices.contains(i) else { return v.map { "\($0)" } ?? "-" }
                return "\(a[i])"
            }
            let all = (try? await e.call(Cmd.settingsVariant, ["type": "print"])) ?? [:]
            // modified[] and the copy button count only the open page's options, and only on Speed (among the
            // Process pages, 2.5.1 update_extruder_switch_colors): open Speed, whose outer_wall_speed is per nozzle.
            let pages = (all["pages"] as? [Any])?.map { "\($0)" } ?? []
            let page = pages.first { $0 == "Speed" } ?? pages.first ?? ""
            // 2.5.1 Page::update_visibility: every Speed option is Advanced, so Simple mode has no Speed page;
            // the per-nozzle rows are checked in Advanced, and the mode is put back afterwards.
            let wasAdvanced = store.advanced
            store.advanced = false
            let speedPage = store.pages[.print]?.first { $0.title == page }
            let simpleHides = speedPage.map { !store.hasContent(.print, $0) && !store.shownPages(.print).contains($0) } ?? false
            store.advanced = true
            if app.printer?.name == h2d, !page.isEmpty {
                vc.showSettings(.print, page: page)
                _ = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
                let bar = await wait(6) { frame("variant-tag-print-0") != nil && frame("variant-tag-print-1") != nil }
                let v0 = store.variants[.print]
                let key = v0.map { v in ["outer_wall_speed", "inner_wall_speed", "sparse_infill_speed"].first { v.keys[$0] != nil } ?? v.keys.keys.sorted().first ?? "" } ?? ""
                // the icon on the per-nozzle rows on screen (the lazy page draws no row below the fold)
                var iconKey = ""
                let icon = await wait(3) {
                    iconKey = v0?.keys.keys.sorted().first { frame("variant-icon-\($0)") != nil } ?? ""
                    return !iconKey.isEmpty
                }
                // the per-nozzle groups drawn under the bar (the bug: none were, the sheet was in Simple mode)
                let groups = speedPage?.groups.filter { !store.lines(.print, $0, search: "").isEmpty } ?? []
                let rows = await wait(4) { !groups.isEmpty && groups.prefix(2).allSatisfy { frame("settings-group-print-\($0.title)") != nil } }
                notes.append("Simple mode hides \(page) \(simpleHides); Advanced: \(groups.filter { frame("settings-group-print-\($0.title)") != nil }.count)/\(groups.count) groups drawn (\(groups.prefix(2).map(\.title)))")
                await screen("t39-variant-bar")
                // the second tag: the per-nozzle fields move to its column
                _ = FlowTargets.shared.activate("variant-tag-print-1")
                let picked = await wait(4) { store.variants[.print]?.selection == 1 }
                let c0 = v0?.keys[key] ?? -1, c1 = store.variants[.print]?.keys[key] ?? -1
                let f = SettingsStore.Field(key: key, index: nil)
                let old1 = store.value(.print, f), old0 = await column(key, c0)
                let new = "\((Double(old1) ?? 100) + 7)".replacingOccurrences(of: ".0", with: "")
                await store.set(.print, f, new)
                let at1 = await column(key, c1), still0 = await column(key, c0)
                let orange = await wait(3) { store.variants[.print]?.modified.indices.contains(1) == true && store.variants[.print]!.modified[1] }
                notes.append("H2D \(page): bar \(bar) tags \(v0?.options ?? []), icon on \(iconKey.isEmpty ? "-" : iconKey) \(icon); tag 2 \(picked) (column \(c0) → \(c1)); "
                             + "\(key) \(old1) → \(new): column \(c1) \(at1), column \(c0) \(still0) (was \(old0)), tag orange \(orange)")
                // the copy button: copy_parameters, Yes
                holdQuestions = true
                CopyParametersModel.open = nil
                VariantBar.lastReply = nil
                let syncOn = store.variants[.print]?.syncEnabled ?? false
                _ = FlowTargets.shared.activate("variant-sync-print")
                let asked = await wait(8) { vc.shownQuestionKind == "copy_parameters" && CopyParametersModel.open != nil }
                try? await Task.sleep(for: .milliseconds(500))
                await screen("t39-copy-parameters")
                let m = CopyParametersModel.open
                let row = m?.allRows.first { $0.id == key }
                let cellsOK = row.map { r in r.cells.contains { $0.column == m!.source && $0.check == nil } && r.cells.contains { $0.check == true } } ?? false
                _ = FlowTargets.shared.activate("copy-yes")
                let copied = await wait(8) { (VariantBar.lastReply?["copied"] as? [Any])?.contains { "\($0)" == key } == true }
                holdQuestions = false
                let after0 = await column(key, c0)
                notes.append("copy button on \(syncOn): asked \(asked) “\(m?.title ?? "-")” columns \(m?.columns ?? []) row \(row != nil) cells \(cellsOK); Yes copied \(copied), column \(c0) \(after0)")
                // again: nothing to copy, the information box
                VariantBar.lastReply = nil
                _ = FlowTargets.shared.activate("variant-sync-print")
                let info = await wait(6) { !JSON.string(VariantBar.lastReply ?? [:], "info").isEmpty }
                let infoBox = await wait(3) { vc.topPresenter is UIAlertController }
                notes.append("again: “\(JSON.string(VariantBar.lastReply ?? [:], "info"))” box \(infoBox)")
                if infoBox { vc.topPresenter.dismiss(animated: false); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
                if vc.presentedViewController != nil { vc.dismiss(animated: false) }
                _ = await wait(3) { vc.presentedViewController == nil }
                // the Filament combo
                let fAll = (try? await e.call(Cmd.settingsVariant, ["type": "filament"])) ?? [:]
                let fPage = (fAll["pages"] as? [Any])?.first.map { "\($0)" }
                var comboOK = false
                if let fPage {
                    vc.showSettings(.filament, page: fPage)
                    _ = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
                    let combo = await wait(6) { frame("variant-combo-filament") != nil }
                    let s0 = store.variants[.filament]?.selection ?? -1
                    _ = FlowTargets.shared.activate("variant-combo-filament")
                    let moved = await wait(4) { (store.variants[.filament]?.selection ?? s0) != s0 }
                    comboOK = combo && store.variants[.filament]?.isCombo == true && moved
                    notes.append("Filament \(fPage): combo \(combo) [\(store.variants[.filament]?.options.joined(separator: ", ") ?? "")] \(s0) → \(store.variants[.filament]?.selection ?? -1)")
                    _ = await store.selectVariant(.filament, max(s0, 0), page: fPage)
                    if vc.presentedViewController != nil { vc.dismiss(animated: false) }
                    _ = await wait(3) { vc.presentedViewController == nil }
                } else { notes.append("Filament: no page with the combo (kind \(JSON.string(fAll, "kind")), options \(fAll["options"] ?? "-"))") }
                ok = simpleHides && rows && bar && icon && picked && c0 != c1 && at1 == new && still0 == old0 && orange && syncOn && asked && cellsOK && copied
                    && after0 == new && info && infoBox && comboOK
            } else { notes.append("not on the H2D (\(app.printer?.name ?? "-")) or no page with the switch (\(all))") }
            holdQuestions = false
            for t in ["print", "filament"] { _ = try? await e.call(Cmd.presetsDiscard, ["type": t]) }
            await app.switchPreset(type: "printer", name: original.isEmpty ? xplus : original)
            await closeTip()
            // a single-nozzle printer (no switch) still draws every Speed group in Advanced
            var singleOK = false
            if let sp = store.pages[.print]?.first(where: { $0.title == "Speed" }) {
                vc.showSettings(.print, page: sp.title)
                _ = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
                let groups = sp.groups.filter { !store.lines(.print, $0, search: "").isEmpty }
                let drawn = await wait(5) { !groups.isEmpty && groups.prefix(2).allSatisfy { frame("settings-group-print-\($0.title)") != nil } && frame("variant-tag-print-0") == nil }
                let n = groups.filter { frame("settings-group-print-\($0.title)") != nil }.count
                singleOK = drawn
                notes.append("\(app.printer?.name ?? "-") Speed (Advanced): \(n)/\(groups.count) groups drawn, no switch \(frame("variant-tag-print-0") == nil)")
                await screen("t39-single-speed")
                if vc.presentedViewController != nil { vc.dismiss(animated: false) }
                _ = await wait(3) { vc.presentedViewController == nil }
            } else { notes.append("single nozzle: no Speed page") }
            store.advanced = wasAdvanced
            ok = ok && singleOK
            if let h2dID { _ = try? await e.call(Cmd.vendorsSetEnabled, ["vendor": "BBL", "model": h2dID, "nozzle": "0.4", "enabled": false]) }
            _ = await app.run(Cmd.vendorsApply)
            await app.refreshPresets()
            check("t39-variant", ok, notes.joined(separator: "; "))
        }

        if want("t19-nozzle-count") {
            var notes: [String] = [], ok = true
            func note(_ good: Bool, _ text: String) { ok = ok && good; notes.append(text + (good ? "" : " ✗")) }
            let models = (try? await e.call(Cmd.vendorsModels, ["vendor": "BBL"]))?["models"] as? [[String: Any]] ?? []
            let h2cID = models.first { JSON.string($0, "name").hasSuffix("H2C") }.map { JSON.string($0, "id") }
            if let id = h2cID { _ = try? await e.call(Cmd.vendorsSetEnabled, ["vendor": "BBL", "model": id, "nozzle": "0.4", "enabled": true]) }
            _ = await app.run(Cmd.vendorsApply)
            await app.refreshPresets()
            let h2c = app.printerList.first { $0.name.contains("H2C 0.4") }?.name ?? "Bambu Lab H2C 0.4 nozzle"
            await app.switchPreset(type: "printer", name: h2c)
            await closeTip()
            let cards = await wait(6) { app.printer?.name == h2c && frame("nozzle-count-0") != nil && frame("nozzle-count-1") != nil }
            let L = app.nozzle.left, R = app.nozzle.right
            note(h2cID != nil && cards && L?.count == 1 && R?.count == 6 && L?.countEdit == true && R?.countEdit == true,
                 "\(app.printer?.name ?? "-"): badges \(L?.title ?? "-") ( \(L?.count ?? -9) ) edit \(L?.countEdit ?? false), "
                 + "\(R?.title ?? "-") ( \(R?.count ?? -9) ) edit \(R?.countEdit ?? false), icons \(cards)")
            func openSheet(_ ex: Int) async -> NozzleCountModel? {
                FlowTargets.shared.activate("nozzle-count-\(ex)")
                guard await wait(6, { NozzleCountView.open?.state.isEmpty == false }) else { return nil }
                return NozzleCountView.open
            }
            func rowsText(_ m: NozzleCountModel) -> String {
                m.rows.map { "\(JSON.string($0, "label")) \(JSON.int($0, "count", -9))" }.joined(separator: ", ")
            }
            func sheetGone() async -> Bool { await wait(6) { NozzleCountView.open == nil && vc.presentedViewController == nil } }
            if let m = await openSheet(1) {
                let row = m.rows.first.map { JSON.string($0, "type") } ?? ""
                note(JSON.string(m.state, "title") == "Set nozzle count" && JSON.int(m.state, "max") == 6 && m.choices.count == 7
                        && m.rows.count == 1 && JSON.int(m.rows.first ?? [:], "count") == 6 && m.confirmEnabled && m.error.isEmpty,
                     "right sheet: \(JSON.string(m.state, "title")) / \(JSON.string(m.state, "label")), max \(JSON.int(m.state, "max")), "
                     + "type \(JSON.string(m.state, "volume_type")), rows [\(rowsText(m))]")
                await screen("t19-nozzle-count-open")
                await m.set(app, type: row, count: 3)
                note(JSON.int(m.rows.first ?? [:], "count") == 3 && m.confirmEnabled, "set 3: rows [\(rowsText(m))], confirm \(m.confirmEnabled)")
                FlowTargets.shared.activate("nozzle-count-confirm")
                let closed = await sheetGone()
                let badge = await wait(4) { app.nozzle.right?.count == 3 }
                note(closed && badge, "Confirm: closed \(closed), right badge ( \(app.nozzle.right?.count ?? -9) )")
            } else { note(false, "right sheet did not open") }
            // Hybrid: a row per flow type; both errors; Cancel keeps the counts.
            let rf = app.nozzle.right?.flow ?? AppModel.NozzleFlow()
            if let hybrid = rf.choices.first(where: { $0.value == "Hybrid" }), let back = rf.current {
                _ = await app.setNozzleFlow(1, hybrid.value)
                _ = await wait(3) { app.nozzle.right?.flow.current?.value == "Hybrid" }
                let before = app.nozzle.right?.count ?? -9
                if let m = await openSheet(1) {
                    let types = m.rows.map { JSON.string($0, "type") }, mx = JSON.int(m.state, "max")
                    for t in types { await m.set(app, type: t, count: 0) }
                    let zeroErr = m.error, zeroOff = !m.confirmEnabled
                    for t in types { await m.set(app, type: t, count: mx) }
                    let overErr = m.error, overOff = !m.confirmEnabled
                    await screen("t19-nozzle-count-error")
                    FlowTargets.shared.activate("nozzle-count-confirm")
                    try? await Task.sleep(for: .seconds(1))
                    let stays = NozzleCountView.open === m
                    note(types.count > 1 && JSON.bool(m.state, "force_no_zero") && zeroErr.contains("zero") && zeroOff
                            && overErr.contains("exceed") && overOff && stays,
                         "Hybrid sheet: rows [\(types.joined(separator: ", "))], all 0 → \"\(zeroErr)\" off \(zeroOff); "
                         + "all \(mx) → \"\(overErr)\" off \(overOff); Confirm keeps the sheet \(stays)")
                    FlowTargets.shared.activate("nozzle-count-cancel")
                    let gone = await sheetGone()
                    note(gone && app.nozzle.right?.count == before, "Cancel: closed \(gone), badge ( \(before) ) → ( \(app.nozzle.right?.count ?? -9) )")
                } else { note(false, "Hybrid sheet did not open") }
                _ = await app.setNozzleFlow(1, back.value)
            } else { notes.append("no Hybrid flow on the right card [\(rf.choices.map(\.value).joined(separator: ", "))]") }
            if NozzleCountView.open != nil { FlowTargets.shared.activate("nozzle-count-cancel"); _ = await sheetGone() }
            // Back to the X-Plus 4; the H2C is removed again.
            await app.switchPreset(type: "printer", name: xplus)
            await closeTip()
            if let id = h2cID { _ = try? await e.call(Cmd.vendorsSetEnabled, ["vendor": "BBL", "model": id, "nozzle": "0.4", "enabled": false]) }
            _ = await app.run(Cmd.vendorsApply)
            await app.refreshPresets()
            let home = await wait(4) { app.printer?.name == xplus }
            note(home, "back on \(app.printer?.name ?? "-")")
            check("t19-nozzle-count", ok, notes.joined(separator: "; "))
        }

        /// The gear: the sheet open with its list loaded.
        func openSheet() async -> FilamentSetModel? {
            _ = await wait(4) { frame("filament-set") != nil && vc.presentedViewController == nil }
            guard FlowTargets.shared.activate("filament-set") else { return nil }
            _ = await wait(8) { FilamentSetView.open?.loaded == true }
            try? await Task.sleep(for: .milliseconds(400))
            return FilamentSetView.open
        }
        /// Seconds the last Confirm waited for the core's filaments.set.save reply.
        var saveSeconds = 0.0
        /// Confirm, then the sheet closed (true) or still up (false). The core's reply comes first: on a freshly installed
        /// app its preset reload took over 20 s (merge smoke 2026-11-30), so a fixed close timeout raced it.
        func confirm() async -> Bool {
            FilamentSetView.lastSave = nil
            let t0 = Date()
            guard FlowTargets.shared.activate("fset-confirm") else { return false }
            _ = await wait(90) { FilamentSetView.lastSave != nil || FilamentSetView.open == nil }
            saveSeconds = Date().timeIntervalSince(t0)
            return await wait(10) { FilamentSetView.open == nil && vc.presentedViewController == nil }
        }
        /// A sheet left up (a save not done or refused): wait out its save and close it, so the next step starts clean.
        func closeLeftSheet() async {
            guard FilamentSetView.open != nil else { return }
            _ = await wait(90) { FilamentSetView.open?.saving != true }
            if FilamentSetView.open != nil { _ = FlowTargets.shared.activate("fset-cancel") }
            _ = await wait(5) { FilamentSetView.open == nil && vc.presentedViewController == nil }
        }
        /// What the sheet showed when a save did not close it.
        func sheetState() -> String {
            var reply = "none"
            if let r = FilamentSetView.lastSave { reply = JSON.bool(r, "saved") ? "saved" : "not saved" }
            var sheet = "closed"
            if let m = FilamentSetView.open { sheet = "up (saving \(m.saving), note '\(m.note)')" }
            var shown = "none"
            if let p = vc.presentedViewController { shown = String(describing: type(of: p)) }
            return "reply \(reply) after \(Int(saveSeconds)) s, sheet \(sheet), presented \(shown)"
        }
        /// A filament the combos do not list yet, with a preset for this printer.
        func pick(_ m: FilamentSetModel) -> FilamentSetView.Entry? {
            let listed = Set(app.filamentList.map(\.name))
            let fresh = m.entries.filter { $0.shown && !m.ticked.contains($0.id) && !$0.presets.contains(where: listed.contains) }
            return fresh.first { $0.presets.contains { $0.contains("X-Plus 4 0.4") } }
                ?? fresh.first { $0.presets.contains { $0.contains("X-Plus 4") } } ?? fresh.first
        }
        /// Untick `entry` again and Confirm (the set as it was).
        func restore(_ entry: FilamentSetView.Entry) async -> Bool {
            await closeLeftSheet()
            guard let m = await openSheet() else { return false }
            if m.ticked.contains(entry.id) { _ = FlowTargets.shared.activate("fset-entry-\(entry.id)") }
            let closed = await confirm()
            return closed && !app.filamentList.contains { entry.presets.contains($0.name) }
        }

        if want("t19-filaments") {
            var notes: [String] = []
            var ok = false
            if let m = await openSheet() {
                let counter0 = "\(m.ticked.count) / \(m.entries.count)"
                notes.append("sheet: \(m.entries.count) entries, \(m.entries.filter(\.shown).count) shown, \(m.ticked.count) ticked; "
                             + "printers [\(m.machines.joined(separator: ", "))], \(m.types.count) types, \(m.vendors.count) vendors")
                if let entry = pick(m) {
                    let ticked = FlowTargets.shared.activate("fset-entry-\(entry.id)") && m.ticked.contains(entry.id)
                    let closed = await confirm()
                    let saved = JSON.bool(FilamentSetView.lastSave, "saved")
                    let added = await wait(4) { app.filamentList.contains { entry.presets.contains($0.name) } }
                    notes.append("ticked \(entry.name) (\(entry.vendor) \(entry.type), \(entry.presets.count) presets) \(ticked) [counter was \(counter0)]; "
                                 + "Confirm saved \(saved) closed \(closed) (reply after \(String(format: "%.1f", saveSeconds)) s)"
                                 + (closed && saved ? "" : " [\(sheetState())]") + "; in the sidebar list \(added)")
                    let back = await restore(entry)
                    notes.append("unticked + Confirm: gone from the list \(back) (reply after \(String(format: "%.1f", saveSeconds)) s)"
                                 + (back ? "" : " [\(sheetState())]"))
                    ok = ticked && closed && saved && added && back
                } else { notes.append("no unticked filament with a preset for this printer") }
            } else { notes.append("the gear did not open the sheet") }
            check("t19-filaments", ok, notes.joined(separator: "; "))
        }

        if want("t19-unsaved") {
            var notes: [String] = []
            var ok = false
            await app.settings.load(.print)
            _ = try? await e.call(Cmd.configSet, ["type": "print", "key": "wall_loops", "value": "7"])
            await app.refreshPresets()
            let dirty = app.printPreset?.label.contains("(modified)") ?? false
            if let m = await openSheet(), let entry = pick(m) {
                _ = FlowTargets.shared.activate("fset-entry-\(entry.id)")
                holdQuestions = true
                defer { holdQuestions = false }
                FilamentSetView.lastSave = nil
                _ = FlowTargets.shared.activate("fset-confirm")
                let asked = await wait(10) { vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" && vc.shownQuestionKind == "unsaved_presets" }
                let q = app.questions.first { JSON.string($0, "kind") == "unsaved_presets" } ?? [:]
                let print = JSON.array(q, "presets").first { JSON.string($0, "type") == "print" }
                let listed = JSON.array(print, "options").contains { JSON.string($0, "key") == "wall_loops" }
                try? await Task.sleep(for: .milliseconds(500))
                await screen("t19-unsaved-presets")
                vc.answerShownQuestion("Discard")
                holdQuestions = false
                _ = await wait(90) { FilamentSetView.lastSave != nil || FilamentSetView.open == nil }
                let closed = await wait(10) { FilamentSetView.open == nil && vc.presentedViewController == nil }
                let saved = JSON.bool(FilamentSetView.lastSave, "saved")
                await app.refreshPresets()
                let clean = !(app.printPreset?.label.contains("(modified)") ?? true)
                notes.append("process dirty \(dirty); Confirm asked unsaved_presets \(asked) (\(JSON.string(q, "caption"))): "
                             + "\(JSON.array(q, "presets").map { JSON.string($0, "type") }.joined(separator: ", ")), wall_loops listed \(listed); "
                             + "Discard: saved \(saved) closed \(closed), edit dropped \(clean)")
                let back = await restore(entry)
                notes.append("set restored \(back)")
                ok = dirty && asked && listed && saved && closed && clean && back
            } else { notes.append("no sheet or no filament to tick") }
            if app.printPreset?.label.contains("(modified)") == true { await app.settings.discard(.print) }
            check("t19-unsaved", ok, notes.joined(separator: "; "))
        }

        /// A core question over the sheets: (title, message) once it shows.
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
        /// The set's custom tab, its list loaded.
        func openCustomTab() async -> FilamentSetModel? {
            await closeLeftSheet()
            guard let m = await openSheet() else { return nil }
            m.customTab = true
            _ = await wait(3) { frame("fset-create") != nil }
            return m
        }
        let created = createdFilament

        if want("t19-create") {
            var notes: [String] = []
            var ok = false
            holdQuestions = true
            if await openCustomTab() != nil, FlowTargets.shared.activate("fset-create"),
               await wait(10, { CreateFilamentView.open?.state.isEmpty == false && FilamentSetView.open == nil }),
               let c = CreateFilamentView.open {
                let title = JSON.string(c.state, "title")
                notes.append("opened '\(title)': \(c.vendors.count) vendors, \(c.types.count) types, modes [\(c.modes.joined(separator: " | "))], \(c.printers.count) printers")
                await screen("t19-create-open")
                // Create with nothing: the dialog's Info message, the sheet stays.
                _ = FlowTargets.shared.activate("cfil-create")
                let q1 = await question()
                if q1 != nil { await answer("OK") }
                _ = await wait(10) { c.lastCreate != nil }
                let stays = CreateFilamentView.open === c && !JSON.bool(c.lastCreate, "ok")
                notes.append("empty Create: message \(q1.map { "'\($0.title)': \($0.message.prefix(60))" } ?? "none"), refused and still up \(stays)")
                // The fields: a custom vendor, PLA, a serial, a base preset, only the current printer.
                let serial = "Flow\(Int(Date().timeIntervalSince1970) % 100000)"
                c.set(app, ["custom_vendor": true])
                c.setVendorName(app, "FlowVendor")
                c.set(app, ["type": c.types.contains("PLA") ? "PLA" : (c.types.first ?? "")])
                c.setSerial(app, serial)
                c.set(app, ["mode": 0])
                await c.settle()
                let presets0 = c.presets
                if JSON.bool(c.state, "presets_shown"),
                   let p = presets0.first(where: { $0.contains("X-Plus 4") && $0.contains("PLA") }) ?? presets0.first(where: { $0.hasPrefix("Generic PLA") })
                    ?? presets0.first(where: { $0.contains("Qidi") && $0.contains("PLA") }) ?? presets0.first(where: { $0.contains("PLA") }) ?? presets0.first {
                    c.set(app, ["preset": p])
                }
                await c.settle()
                let printer = app.printer?.name ?? xplus
                let rows = c.printers
                let names = rows.map { JSON.string($0, "printer") }
                let mine = names.firstIndex(of: printer) ?? names.firstIndex { !$0.isEmpty && printer.hasPrefix($0) }
                    ?? names.firstIndex { $0.contains("X-Plus 4") } ?? (names.isEmpty ? nil : 0)
                notes.append("printer \(printer); \(presets0.count) presets [\(presets0.prefix(4).joined(separator: ", "))…]; rows [\(names.prefix(6).joined(separator: ", "))] (\(names.count))")
                let ticks: [[String: Any]] = rows.indices.map { ["index": $0, "checked": $0 == mine] }
                c.set(app, ["printers": ticks])
                await c.settle()
                let ticked = c.printers.filter { JSON.bool($0, "checked") }.map { JSON.string($0, "printer") }
                notes.append("set: vendor '\(JSON.string(c.state, "custom_vendor_name"))', type \(JSON.string(c.state, "type")), serial \(JSON.string(c.state, "serial")), "
                             + "preset \(JSON.string(c.state, "preset")), ticked [\(ticked.joined(separator: ", "))]")
                await screen("t19-create-filled")
                _ = FlowTargets.shared.activate("cfil-create")
                let q2 = await question(30)
                if q2 != nil { await screen("t19-create-done"); await answer("OK") }
                _ = await wait(30) { c.lastCreate != nil }
                let r = c.lastCreate ?? [:]
                let closed = await wait(10) { CreateFilamentView.open == nil && vc.presentedViewController == nil }
                let name = JSON.string(r, "name")
                await app.refreshPresets()
                let listed = app.filamentList.filter { !name.isEmpty && $0.name.hasPrefix(name) }.map(\.name)
                created.id = JSON.string(r, "filament_id"); created.name = name
                notes.append("Create: '\(q2?.title ?? "no message")', ok \(JSON.bool(r, "ok")), name '\(name)', id \(created.id), "
                             + "created [\((r["created"] as? [Any] ?? []).map { "\($0)" }.joined(separator: ", "))], closed \(closed), listed [\(listed.joined(separator: ", "))]")
                ok = title == "Create Filament" && q1 != nil && stays && q2?.title == "Filament Created Successfully"
                    && JSON.bool(r, "ok") && closed && !(r["created"] as? [Any] ?? []).isEmpty && ticked.count == 1
            } else { notes.append("the custom tab's Create Filament did not open the sheet") }
            holdQuestions = false
            if CreateFilamentView.open != nil { _ = FlowTargets.shared.activate("cfil-cancel"); _ = await wait(5) { CreateFilamentView.open == nil } }
            check("t19-create", ok, notes.joined(separator: "; "))
        }

        if want("t19-edit") {
            var notes: [String] = []
            var ok = false
            holdQuestions = true
            if let s = await openCustomTab() {
                let target = s.custom.first { !created.id.isEmpty && $0.id == created.id }
                    ?? s.custom.first { $0.name.hasPrefix("FlowVendor") }
                notes.append("custom list [\(s.custom.map(\.name).joined(separator: ", "))]")
                if let t = target, FlowTargets.shared.activate("fset-custom-\(t.id)"),
                   await wait(10, { EditFilamentView.open?.state.isEmpty == false && FilamentSetView.open == nil }),
                   let e = EditFilamentView.open {
                    let title = JSON.string(e.state, "title")
                    let names0 = e.presetNames
                    notes.append("opened '\(title)' for \(t.name): \(e.printers.count) printers, presets [\(names0.joined(separator: ", "))]")
                    await screen("t19-edit-open")
                    // + Add Preset: another printer's copy.
                    _ = FlowTargets.shared.activate("efil-add")
                    var added = ""
                    if await wait(5, { e.add != nil }), let a = e.add {
                        let mine = Set(e.printers.map { JSON.string($0, "printer") })
                        let other = ((a["printers"] as? [String]) ?? []).first { !mine.contains($0) && $0.contains("Qidi") }
                            ?? ((a["printers"] as? [String]) ?? []).first { !mine.contains($0) }
                        if let other, let r = await app.run("filament_edit.add_preset.set", ["printer": other]), r["strings"] != nil {
                            e.add = r
                            // The sub-sheet's OK once it is on screen (a second open in one run presents it again).
                            var tapped = false
                            for _ in 0..<5 where !tapped {
                                if await wait(5, { frame("efil-add-ok") != nil }) {
                                    try? await Task.sleep(for: .milliseconds(300))
                                    tapped = FlowTargets.shared.activate("efil-add-ok")
                                }
                            }
                            _ = await wait(15) { e.add == nil }
                            added = e.presetNames.first { !names0.contains($0) } ?? ""
                        }
                        notes.append("+ Add Preset for \(other ?? "no other printer"): added '\(added)'")
                    } else { notes.append("+ Add Preset did not open") }
                    if e.add != nil { _ = FlowTargets.shared.activate("efil-add-cancel"); _ = await wait(5) { e.add == nil } }
                    // Delete Preset on the added row: No keeps it, Yes removes it.
                    var kept = false, gone = false
                    if let row = e.printers.first(where: { JSON.array($0, "presets").contains { JSON.string($0, "name") == added } }) {
                        let printer = JSON.string(row, "printer")
                        let i = JSON.array(row, "presets").firstIndex { JSON.string($0, "name") == added } ?? 0
                        _ = FlowTargets.shared.activate("efil-del-\(printer)-\(i)")
                        let q1 = await question()
                        if q1 != nil { await answer("No") }
                        _ = await wait(5) { !e.busy }
                        kept = e.presetNames.contains(added)
                        _ = FlowTargets.shared.activate("efil-del-\(printer)-\(i)")
                        let q2 = await question()
                        if q2 != nil { await answer("Yes") }
                        gone = await wait(10) { !e.busy && !e.presetNames.contains(added) }
                        notes.append("Delete Preset '\(q1?.title ?? "no question")': No kept \(kept); Yes removed \(gone)")
                    }
                    // Delete: every preset of the filament, the sheet closes.
                    _ = FlowTargets.shared.activate("efil-delete")
                    let q3 = await question()
                    if q3 != nil { await screen("t19-edit-delete"); await answer("Yes") }
                    let closed = await wait(15) { EditFilamentView.open == nil && vc.presentedViewController == nil }
                    await app.refreshPresets()
                    let left = app.filamentList.filter { $0.name.hasPrefix(t.name) }.map(\.name)
                    notes.append("Delete '\(q3?.title ?? "no question")': closed \(closed), left in the list [\(left.joined(separator: ", "))]")
                    ok = title == "Edit Filament" && !names0.isEmpty && !added.isEmpty && kept && gone
                        && q3?.title == "Delete filament" && closed && left.isEmpty
                } else { notes.append("no custom filament row opened Edit Filament") }
            } else { notes.append("the set did not open") }
            holdQuestions = false
            if EditFilamentView.open != nil { _ = FlowTargets.shared.activate("efil-ok"); _ = await wait(5) { EditFilamentView.open == nil } }
            await closeLeftSheet()
            check("t19-edit", ok, notes.joined(separator: "; "))
        }

        if original != xplus && !original.isEmpty { await app.switchPreset(type: "printer", name: original) }
        await closeTip()
    }

    /// The filament t19-create made, for t19-edit.
    @MainActor final class CreatedFilament { var id = ""; var name = "" }
    @MainActor static let createdFilament = CreatedFilament()
}

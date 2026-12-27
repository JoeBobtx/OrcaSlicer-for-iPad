import UIKit

/// T17 (the settings tab, 2.5.1 Tab / ParamsPanel):
/// - t17-mode: the three-level mode switch (ParamsPanel's ModeSwitchButton, "Cycle settings visibility"): Simple hides
///   advanced and expert options, Advanced shows advanced ones only, Expert shows all; the cycle icon goes
///   Simple -> Advanced -> Expert -> Simple; each change is sent to the core (`config.set_mode`) and saved. Own state:
///   the mode is put back.
/// - t17-revert-all: Tab::m_undo_btn on the sidebar's embedded process pages: two edited options, the revert arrow
///   puts every one back to the saved preset (no dirty option left). Own state: the edits are reverted by the step.
/// - t17-title-combo: the settings sheet's title is the tab's preset combo (Tab::m_presets_choice), listing the
///   printer presets.
extension ScriptedFlow {
    static let t17Steps = ["t17-mode", "t17-revert-all", "t17-title-combo", "t17-range", "t17-pages-hidden", "t17-page-marks", "t17-nil", "t17-deps", "t17-gcode-editor", "t17-editgcode", "t17-overrides"]

    static func partCT17(_ vc: MainViewController) async {
        let app = vc.app, store = app.settings, e = app.engine
        guard !e.isMock else {
            for s in t17Steps where want(s) { check(s, true, "mock engine: the settings are the core's") }
            return
        }
        vc.win.gizmo = nil
        vc.win.tab = .prepare
        await store.load(.print)
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }

        if want("t17-mode") {
            var notes: [String] = []
            let m0 = store.mode
            var sent: [String] = []
            e.callObserver = { c, a in if c == Cmd.configSetMode { sent.append(a["mode"] as? String ?? "?") } }
            // one option of each mode from the Process pages
            func key(_ mode: String) -> String? {
                for p in store.pages[.print] ?? [] { for g in p.groups { for l in g.lines { for f in l.fields where store.option(f.key)?.mode == mode { return f.key } } } }
                return nil
            }
            let simple = key("simple") ?? "", adv = key("advanced") ?? "", exp = key("expert") ?? ""
            store.setMode("simple")
            let s0 = store.inMode(simple) && !store.inMode(adv) && !store.inMode(exp)
            let cycled = FlowTargets.shared.activate("settings-mode-cycle")
            let a1 = store.mode == "advanced" && store.inMode(adv) && !store.inMode(exp)
            _ = FlowTargets.shared.activate("settings-mode-cycle")
            let e2 = store.mode == "expert" && store.inMode(adv) && store.inMode(exp)
            let saved = UserDefaults.standard.string(forKey: "settings_mode") == "expert"
            _ = FlowTargets.shared.activate("settings-mode-cycle")
            let s3 = store.mode == "simple" && !store.inMode(adv)
            _ = await wait(3) { sent.suffix(3) == ["advanced", "expert", "simple"] }
            e.callObserver = nil
            notes.append("keys simple \(simple), advanced \(adv), expert \(exp); Simple \(s0), cycle icon \(cycled) -> Advanced \(a1) -> Expert \(e2) (saved \(saved)) -> Simple \(s3); core config.set_mode \(sent)")
            if !exp.isEmpty, !adv.isEmpty { store.setMode(m0 == "develop" ? "expert" : m0) }
            // the header's controls stay inside the column (they ran 16 pt out of it on both sides)
            let col = FlowTargets.shared.frame("process-header-icon", in: vc.view), sw = FlowTargets.shared.frame("settings-mode-switch", in: vc.view)
            let fits = (col?.minX ?? -1) >= 8 && (sw?.maxX ?? .infinity) <= DensityModel.shared.current.sidebarWidth - 8
            notes.append("header from \(Int(col?.minX ?? -1)) to \(Int(sw?.maxX ?? -1)) of \(Int(DensityModel.shared.current.sidebarWidth)) pt")
            check("t17-mode", fits && !simple.isEmpty && !adv.isEmpty && !exp.isEmpty && s0 && cycled && a1 && e2 && saved && s3
                  && sent.suffix(3) == ["advanced", "expert", "simple"], notes.joined(separator: "; "))
        }

        if want("t17-range") {
            // 2.5.1 Field::get_value_by_opt_type: out of range -> "Value is out of range." and the min/max is set;
            // filament_flow_ratio asks "Value %s is out of range, continue?" (No clamps, Yes keeps). Own state: both
            // presets discarded before and after.
            var notes: [String] = []
            await store.load(.filament)
            for k in [SettingsStore.Kind.print, .filament] where store.states[k]?.isDirty == true { await store.discard(k) }
            let wl = SettingsStore.Field(key: "wall_loops", index: nil), fr = SettingsStore.Field(key: "filament_flow_ratio", index: 0)
            let wo = store.option("wall_loops"), fo = store.option("filament_flow_ratio")
            let lo = wo?.min ?? 0, hi = fo?.max ?? 2
            store.answerRange(false)
            func alertUp() -> Bool { var p = vc.view.window?.rootViewController?.presentedViewController
                while let n = p?.presentedViewController { p = n }; return p is UIAlertController }
            func answer(_ yes: Bool) async { _ = await wait(3) { alertUp() }; store.answerRange(yes); _ = await wait(3) { !alertUp() } }
            await store.set(.print, wl, "\(Int(lo) - 1)")
            let drawn = await wait(3) { alertUp() }
            let errShown = await wait(3) { store.rangeNotice?.text == "Value is out of range." && store.rangeNotice?.asks == false }
            let clamped = store.value(.print, wl) == SettingsStore.numberText(lo, int: true)
            await answer(true)
            notes.append("alert drawn \(drawn); wall_loops min \(wo?.min.map { "\($0)" } ?? "-"): \(Int(lo) - 1) -> error shown \(errShown), value \(store.value(.print, wl)) clamped \(clamped)")
            let fr0 = store.value(.filament, fr), over = SettingsStore.numberText(hi + 1, int: false)
            let tNo = Task { await store.set(.filament, fr, over) }
            let askedNo = await wait(3) { store.rangeNotice?.asks == true && store.rangeNotice?.text == "Value \(over) is out of range, continue?" }
            await answer(false); await tNo.value
            let noClamped = Double(store.value(.filament, fr)) == hi
            let tYes = Task { await store.set(.filament, fr, over) }
            let askedYes = await wait(3) { store.rangeNotice?.asks == true }
            await answer(true); await tYes.value
            let yesKept = Double(store.value(.filament, fr)) == hi + 1
            notes.append("filament_flow_ratio max \(fo?.max.map { "\($0)" } ?? "-") (was \(fr0)): \(over) asked \(askedNo), No -> \(noClamped); asked \(askedYes), Yes -> kept \(yesKept) (\(store.value(.filament, fr)))")
            for k in [SettingsStore.Kind.print, .filament] where store.states[k]?.isDirty == true { await store.discard(k) }
            let clean = store.states[.print]?.isDirty != true && store.states[.filament]?.isDirty != true
            check("t17-range", drawn && !alertUp() && wo?.min != nil && fo?.max != nil && errShown && clamped && askedNo && noClamped && askedYes && yesKept && clean,
                  notes.joined(separator: "; "))
        }

        if want("t17-pages-hidden") {
            // 2.5.1 TabPrinter::build_unregular_pages: the printer tab has "Motion ability" only for Marlin-like
            // flavors (core config.get `pages_hidden`): not listed, not searched, not jumped to. Own state: Expert
            // mode (every page has content), the printer preset discarded before and after, the mode put back.
            var notes: [String] = []
            let m0 = store.mode
            if m0 != "expert" { store.setMode("expert"); _ = await wait(3) { store.mode == "expert" } }
            await store.load(.printer)
            if store.states[.printer]?.isDirty == true { await store.discard(.printer) }
            func closeAlerts() async { for _ in 0..<3 where vc.topPresenter is UIAlertController { vc.dismissAlertForTest(); _ = await wait(2) { !(vc.topPresenter is UIAlertController) } } }
            let gf = SettingsStore.Field(key: "gcode_flavor", index: nil), motion = "Motion ability", key = "machine_max_acceleration_x"
            let f0 = store.value(.printer, gf)
            let inLayout = (store.pages[.printer] ?? []).contains { $0.title == motion }
            await store.set(.printer, gf, "smoothie"); await closeAlerts()
            let hidden = await wait(4) { store.states[.printer]?.pagesHidden.contains(motion) == true }
            let offTitles = store.shownPages(.printer).map(\.title)
            let off = hidden && !offTitles.contains(motion) && store.page(of: key, .printer) == nil
            await store.set(.printer, gf, "marlin2"); await closeAlerts()
            let back = await wait(4) { store.states[.printer]?.pagesHidden.isEmpty == true }
            let on = back && store.shownPages(.printer).contains { $0.title == motion } && store.page(of: key, .printer)?.title == motion
            await store.discard(.printer); await closeAlerts()
            let clean = store.states[.printer]?.isDirty == false && store.value(.printer, gf) == f0
            if m0 != "expert" {
                // setMode reloads the open states in its own task: let it land before the next step edits.
                store.setMode(m0 == "develop" ? "expert" : m0)
                try? await Task.sleep(for: .seconds(1.5))
                for k in SettingsStore.Kind.allCases { await store.load(k) }
            }
            notes.append("flavor \(f0); layout has \(motion) \(inLayout); smoothie: hidden \(store.states[.printer] == nil ? "-" : "\(hidden)"), pages \(offTitles); marlin2: shown + jump \(on); discarded \(clean); mode back \(store.mode)")
            check("t17-pages-hidden", inLayout && off && on && clean, notes.joined(separator: "; "))
        }

        if want("t17-revert-all") {
            var notes: [String] = []
            if store.states[.print]?.isDirty == true { await store.discard(.print) }
            let lh = SettingsStore.Field(key: "layer_height", index: nil), wl = SettingsStore.Field(key: "wall_loops", index: nil)
            let lh0 = store.value(.print, lh), wl0 = store.value(.print, wl)
            await store.set(.print, lh, lh0 == "0.16" ? "0.2" : "0.16")
            await store.set(.print, wl, "\((Int(wl0) ?? 2) + 1)")
            let dirty = store.isDirty(.print, lh) && store.isDirty(.print, wl)
            let shown = await wait(4) { FlowTargets.shared.scrollIntoView("settings-revert-all-print") || frame("settings-revert-all-print") != nil }
            let ran = FlowTargets.shared.activate("settings-revert-all-print")
            let back = await wait(6) { store.states[.print]?.isDirty == false }
            let same = store.value(.print, lh) == lh0 && store.value(.print, wl) == wl0
            let gone = await wait(3) { frame("settings-revert-all-print") == nil }
            notes.append("layer_height \(lh0), wall_loops \(wl0) edited: dirty \(dirty); revert arrow shown \(shown), ran \(ran); clean \(back), values back \(same) (\(store.value(.print, lh)), \(store.value(.print, wl))), arrow gone \(gone)")
            if store.states[.print]?.isDirty == true { await store.discard(.print) }
            check("t17-revert-all", dirty && shown && ran && back && same && gone, notes.joined(separator: "; "))
        }

        if want("t17-page-marks") {
            // 2.5.1 Tab::update_changed_tree_ui: the page holding a modified option is drawn in the modified colour;
            // the others are not; discarding clears it. Own state: process preset discarded before and after.
            if store.states[.print]?.isDirty == true { await store.discard(.print) }
            let lh = SettingsStore.Field(key: "layer_height", index: nil)
            let quality = store.page(of: "layer_height", .print)?.title ?? "-"
            await store.set(.print, lh, store.value(.print, lh) == "0.16" ? "0.2" : "0.16")
            vc.showSettings(.print, page: nil)
            let open = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
            let marked = await wait(4) { PageTabs.drawnModified == [quality] }
            let drawn1 = PageTabs.drawnModified.sorted()
            await store.discard(.print)
            let cleared = await wait(4) { PageTabs.drawnModified.isEmpty }
            if vc.presentedViewController != nil { vc.dismiss(animated: false) }
            _ = await wait(3) { vc.presentedViewController == nil }
            check("t17-page-marks", open && marked && cleared && store.states[.print]?.isDirty == false,
                  "layer_height on page \(quality) edited: sheet \(open), marked pages \(drawn1); discarded: marks cleared \(cleared)")
        }

        if want("t17-nil") {
            // 2.5.1 nil values: an unticked Setting Overrides field is nil, greyed and shows the printer's value
            // (Field::update_na_value + set_na_value); ticking takes that value; "N/A" typed into a nullable field is
            // nil (Field::get_value_by_opt_type); a non-nullable option keeps "N/A" out. Own state: presets loaded
            // and discarded before and after.
            var notes: [String] = []
            for k in [SettingsStore.Kind.printer, .print, .filament] { await store.load(k); if store.states[k]?.isDirty == true { await store.discard(k) } }
            let fr = SettingsStore.Field(key: "filament_retraction_length", index: 0)
            let pv = store.value(.printer, SettingsStore.Field(key: "retraction_length", index: 0))
            let nullable = store.option(fr.key)?.nullable == true && store.option("wall_loops")?.nullable == false
            await store.setOverride(.filament, fr, on: false)
            let off = store.isNil(.filament, fr) && !store.isOverridden(.filament, fr)
            let offShown = store.shownValue(.filament, fr), offEnabled = store.isEnabled(.filament, fr)
            notes.append("nullable flags \(nullable); unticked: nil \(off), shows \(offShown) (printer \(pv)), enabled \(offEnabled)")
            await store.setOverride(.filament, fr, on: true)
            let on = !store.isNil(.filament, fr) && store.value(.filament, fr) == pv && store.isEnabled(.filament, fr)
            notes.append("ticked: value \(store.value(.filament, fr)), enabled \(store.isEnabled(.filament, fr))")
            await store.set(.filament, fr, "N/A")
            let typed = store.isNil(.filament, fr) && store.shownValue(.filament, fr) == pv
            notes.append("N/A typed: nil \(store.isNil(.filament, fr)), shows \(store.shownValue(.filament, fr))")
            let wl = SettingsStore.Field(key: "wall_loops", index: nil), w0 = store.value(.print, wl)
            await store.set(.print, wl, "N/A")
            let kept = store.value(.print, wl) != "nil" && !store.isNil(.print, wl)
            notes.append("wall_loops N/A: \(w0) -> \(store.value(.print, wl))")
            let ows = SettingsStore.Field(key: "outer_wall_speed", index: 0)
            await store.set(.print, ows, "N/A")
            notes.append("outer_wall_speed N/A: value \(store.value(.print, ows)), shows \(store.shownValue(.print, ows))")
            for k in [SettingsStore.Kind.print, .filament] where store.states[k]?.isDirty == true { await store.discard(k) }
            let clean = store.states[.print]?.isDirty == false && store.states[.filament]?.isDirty == false
            check("t17-nil", nullable && off && offShown == pv && !offEnabled && on && typed && kept && clean, notes.joined(separator: "; ") + "; discarded \(clean)")
        }

        if want("t17-deps") {
            // 2.5.1 Tab::compatible_widget_create / compatible_widget_reload on the filament Dependencies page: "All"
            // ticked = empty list and an editable condition; unticked = "Set …" enabled, the condition greyed with
            // toggle_compatible_condition's reason; the MultiChoiceDialog ("Compatible printers" / "Select printers")
            // over the non-default presets, filtered; one pick is the list; every pick is an empty list with "All"
            // ticked again. Own state: filament discarded before and after; waits for the rows and the dialog.
            var notes: [String] = []
            await store.load(.filament); if store.states[.filament]?.isDirty == true { await store.discard(.filament) }
            let cp = "compatible_printers", cps = "compatible_prints"
            let cond = SettingsStore.Field(key: "compatible_printers_condition", index: nil)
            func act(_ id: String) -> Bool { frame(id) != nil && FlowTargets.shared.activate(id) }
            func picker() async -> CompatiblePicker? { _ = await wait(6) { CompatiblePicker.current != nil }; return CompatiblePicker.current }
            func closed() async -> Bool { await wait(4) { CompatiblePicker.current == nil } }
            let l0 = store.compatibleNames(.filament, cp), m0 = store.mode
            store.setMode(SettingsStore.modes.last ?? m0)   // the Dependencies options are not Simple-mode options (2.5.1 hides the page there)
            await store.modeTask?.value   // the reload's config.get must land before the taps, or it overwrites them
            _ = await wait(4) { store.inMode("compatible_printers_condition") }
            CompatibleRow.drawn = [:]
            vc.showSettings(.filament, page: "Dependencies")
            let open = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
            let drawn = await wait(6) { CompatibleRow.drawn[cp] != nil && CompatibleRow.drawn[cps] != nil }
            notes.append("mode \(m0) -> \(store.mode); sheet \(open), rows drawn \(drawn); start: \(l0.count) printers, All \(store.compatibleAll(.filament, cp))")
            // The box on screen and drawn from the store's current state before the tap.
            let screen = vc.view.window?.bounds ?? .zero
            let ready = await wait(5) { frame("compat-all-\(cp)").map { screen.contains($0) } == true && CompatibleRow.drawn[cp] == store.compatibleAll(.filament, cp) }
            var tickTap = store.compatibleAll(.filament, cp) || act("compat-all-\(cp)")
            func isTicked() async -> Bool { await wait(4) { store.compatibleAll(.filament, cp) && store.compatibleNames(.filament, cp).isEmpty && CompatibleRow.drawn[cp] == true } }
            var ticked = await isTicked(), retried = false
            if !ticked && !store.compatibleAll(.filament, cp) { retried = true; tickTap = act("compat-all-\(cp)"); ticked = await isTicked() }
            let condOn = store.isEnabled(.filament, cond)
            notes.append("ready \(ready); All tap \(tickTap)\(retried ? " (retried)" : ""): ticked \(ticked) (list \(store.compatibleNames(.filament, cp).count), drawn \(String(describing: CompatibleRow.drawn[cp])), core enabled \(String(describing: store.states[.filament]?.enabled[cond.key]))), condition enabled \(condOn)")
            let untap = act("compat-all-\(cp)")
            let unticked = await wait(3) { !store.compatibleAll(.filament, cp) && CompatibleRow.drawn[cp] == false }
            let condOff = !store.isEnabled(.filament, cond) && store.reason(.filament, cond) == SettingsStore.compatibleConditionReason
            notes.append("unticked \(untap)/\(unticked): condition greyed with reason \(condOff)")
            let setTap = act("compat-set-\(cp)")
            let p = await picker()
            let title = "\(p?.title ?? "-") / \(p?.message ?? "-")", n = p?.choices.count ?? 0
            p?.filter = "zzz-no-such-printer"; let noMatch = p?.visible.isEmpty == true && p?.info == "No matching items..."
            p?.filter = ""
            let first = p?.choices.first ?? "-"
            p?.selectAll(false); p?.toggle(first)
            let ok1 = act("compat-ok")
            let one = await wait(4) { store.compatibleNames(.filament, cp) == [first] }
            let greyed = !store.isEnabled(.filament, cond) && !store.compatibleAll(.filament, cp)
            let dirty = await wait(3) { store.isDirty(.filament, SettingsStore.Field(key: cp, index: nil)) }
            notes.append("Set \(setTap): \(title), \(n) printers, filter no match \(noMatch); picked [\(first)] ok \(ok1): list \(store.compatibleNames(.filament, cp)), condition greyed \(greyed), modified \(dirty)")
            let c1 = await closed()
            _ = act("compat-set-\(cp)")
            let p2 = await picker()
            let pre = p2?.picked == [first]
            p2?.selectAll(true); _ = act("compat-ok")
            let allEmpty = await wait(4) { store.compatibleNames(.filament, cp).isEmpty && store.compatibleAll(.filament, cp) && store.isEnabled(.filament, cond) }
            notes.append("reopened \(c1): preselected \(pre); all picked: list empty and All ticked \(allEmpty)")
            let c2 = await closed()
            if store.compatibleAll(.filament, cps) { _ = act("compat-all-\(cps)") }
            _ = await wait(3) { CompatibleRow.drawn[cps] == false }
            _ = act("compat-set-\(cps)")
            let p3 = await picker()
            let title3 = "\(p3?.title ?? "-") / \(p3?.message ?? "-")", n3 = p3?.choices.count ?? 0
            let cancel = act("compat-cancel")
            let c3 = await closed()
            notes.append("process: \(title3), \(n3) profiles, cancelled \(cancel && c3)")
            if store.states[.filament]?.isDirty == true { await store.discard(.filament) }
            if vc.presentedViewController != nil { vc.dismiss(animated: false) }
            _ = await wait(3) { vc.presentedViewController == nil }
            store.setMode(m0); await store.modeTask?.value
            let clean = store.states[.filament]?.isDirty == false && store.compatibleNames(.filament, cp) == l0
            // The flow script cuts a line at 300 characters: the parts first.
            func pf(_ b: Bool) -> String { b ? "+" : "-" }
            let parts = "parts open\(pf(open)) rows\(pf(drawn)) all\(pf(ticked && condOn)) untick\(pf(unticked && condOff)) "
                + "set\(pf(title == "Compatible printers / Select printers" && n > 0 && noMatch)) one\(pf(one && greyed && dirty)) "
                + "every\(pf(c1 && pre && allEmpty)) process\(pf(title3 == "Compatible process profiles / Select profiles" && n3 > 0 && c2 && c3)) clean\(pf(clean))"
            notes.insert(parts, at: 0)
            check("t17-deps", open && drawn && ticked && condOn && unticked && condOff && title == "Compatible printers / Select printers"
                  && n > 0 && noMatch && one && greyed && dirty && c1 && pre && allEmpty && c2
                  && title3 == "Compatible process profiles / Select profiles" && n3 > 0 && c3 && clean,
                  notes.joined(separator: "; ") + "; discarded \(clean)")
        }

        if want("t17-gcode-editor") {
            // 2.5.1 EditGCodeDialog (the Edit… button of machine_start_gcode): the core's placeholder tree, a picked
            // placeholder's description, add_selected_value_to_gcode ("\n" + text at the end; "current_extruder"
            // selected in a filament vector), OK sets the option; read-only options (start_end_points) are drawn
            // disabled. Own state: Expert mode, the printer discarded before and after, waits for the sheet and rows.
            var notes: [String] = []
            let gk = "machine_start_gcode", gf = SettingsStore.Field(key: gk, index: nil)
            await store.load(.printer); if store.states[.printer]?.isDirty == true { await store.discard(.printer) }
            let m0 = store.mode
            store.setMode(SettingsStore.modes.last ?? m0)
            _ = await wait(4) { store.inMode(gk) }
            let core = await app.run(Cmd.gcodePlaceholders, ["key": gk]) ?? [:]
            // The first placeholder (depth first) whose text passes, with the ids of the groups above it.
            func find(_ nodes: [[String: Any]], _ path: [String], _ ok: (String) -> Bool) -> ([String], String)? {
                for n in nodes {
                    let t = JSON.string(n, "text"), id = (path.last.map { $0 + "/" } ?? "") + t
                    if n["key"] != nil { if ok(t) { return (path, t) } } else if let r = find(JSON.array(n, "children"), path + [id], ok) { return r }
                }
                return nil
            }
            let scalar = find(JSON.array(core, "tree"), []) { !$0.hasSuffix("]") }
            // A filament vector ("[current_extruder]" selected) if the tree has one, else a vector ("[]", cursor inside).
            let fvec = find(JSON.array(core, "tree"), []) { $0.hasSuffix("[current_extruder]") } ?? find(JSON.array(core, "tree"), []) { $0.hasSuffix("[]") }
            func leaves(_ nodes: [[String: Any]], _ ok: (String) -> Bool) -> Int {
                nodes.reduce(0) { $0 + ($1["key"] != nil ? (ok(JSON.string($1, "text")) ? 1 : 0) : leaves(JSON.array($1, "children"), ok)) }
            }
            notes.append("leaves: filament vectors \(leaves(JSON.array(core, "tree")) { $0.hasSuffix("[current_extruder]") }), vectors \(leaves(JSON.array(core, "tree")) { $0.hasSuffix("[]") })")
            GCodeEditSheet.drawn = [:]; GCodeEditSheet.appeared = 0
            if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(2) { vc.presentedViewController == nil } }
            vc.showSettings(.printer, page: "Machine G-code")
            _ = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
            _ = await wait(6) { frame("code-edit-\(gk)") != nil }
            let opened = FlowTargets.shared.activate("code-edit-\(gk)")
            let drawnTree = await wait(8) { !(GCodeEditSheet.drawn["roots"] as? [String] ?? []).isEmpty }
            let roots = GCodeEditSheet.drawn["roots"] as? [String] ?? []
            let title = JSON.string(GCodeEditSheet.drawn, "title"), text0 = JSON.string(GCodeEditSheet.drawn, "text")
            notes.append("Edit tapped \(opened), sheet shown \(GCodeEditSheet.appeared) (is_code \(store.schema[gk]?.isCode ?? false), top \(type(of: vc.topPresenter)) '\(vc.topPresenter.view.accessibilityIdentifier ?? "")'), tree \(drawnTree): '\(title)', roots \(roots.joined(separator: ", "))")
            func pick(_ target: ([String], String)?) async -> Bool {
                guard let (groups, t) = target else { return false }
                for g in groups where !((GCodeEditSheet.drawn["expanded"] as? [String] ?? []).contains(g)) {
                    _ = await wait(3) { frame("gcode-group-\(g)") != nil }
                    _ = FlowTargets.shared.activate("gcode-group-\(g)")
                    _ = await wait(2) { (GCodeEditSheet.drawn["expanded"] as? [String] ?? []).contains(g) }
                }
                _ = await wait(3) { frame("gcode-ph-\(t)") != nil }
                let tapped = FlowTargets.shared.activate("gcode-ph-\(t)")
                let described = await wait(4) { JSON.string(GCodeEditSheet.drawn, "picked") == t && !JSON.string(GCodeEditSheet.drawn, "label").isEmpty }
                notes.append("\(t): tapped \(tapped), described \(described) '\(JSON.string(GCodeEditSheet.drawn, "label").replacingOccurrences(of: "\n", with: " "))'")
                return tapped && described && FlowTargets.shared.activate("gcode-add")
            }
            let s1 = await pick(scalar)
            let t1 = JSON.string(GCodeEditSheet.drawn, "text")
            let added1 = s1 && t1 == text0 + "\n" + (scalar?.1 ?? "?")
            let s2 = await pick(fvec)
            let t2 = JSON.string(GCodeEditSheet.drawn, "text"), sel = JSON.string(GCodeEditSheet.drawn, "selected_text")
            let added2 = s2 && t2 == t1 + "\n" + (fvec?.1 ?? "?") && sel == ((fvec?.1 ?? "").hasSuffix("[]") ? "" : "current_extruder")
            notes.append("added \(added1)/\(added2), text tail '\(t2.suffix(60).replacingOccurrences(of: "\n", with: "⏎"))', selected '\(sel)'")
            _ = FlowTargets.shared.activate("gcode-ok")
            let saved = await wait(5) { store.value(.printer, gf) == t2 }
            notes.append("OK: option set \(saved)")
            if vc.presentedViewController != nil { vc.dismiss(animated: false) }
            _ = await wait(3) { vc.presentedViewController == nil }
            if store.states[.printer]?.isDirty == true { await store.discard(.printer) }
            let se = SettingsStore.Field(key: "start_end_points", index: nil)
            let ro = store.schema["start_end_points"]?.readonly == true && !store.isEnabled(.print, se)
            notes.append("start_end_points readonly \(store.schema["start_end_points"]?.readonly == true), drawn disabled \(!store.isEnabled(.print, se))")
            store.setMode(m0)
            let clean = store.states[.printer]?.isDirty == false
            check("t17-gcode-editor", drawnTree && title == "Edit Custom G-code (\(gk))" && roots.contains("Presets") && added1 && added2 && saved && ro && clean,
                  notes.joined(separator: "; ") + "; discarded \(clean)")
        }

        if want("t17-editgcode") {
            // 2.5.1 OptionsGroup.cpp:124: Edit opens the G-code editor only on lines whose group has edit_custom_gcode
            // and whose option is_code: the core's layout flag `edit_gcode` (16 options). filename_format, post_process
            // and the two model fields are is_code without it: the plain code editor. Own state: the three layouts.
            var editor: [String] = [], plain: [String] = [], flagged = 0, wrong: [String] = []
            for k in [SettingsStore.Kind.print, .filament, .printer] {
                await store.loadLayout(from: e, k)
                for p in store.pages[k] ?? [] { for g in p.groups { for l in g.lines where l.isCode {
                    guard let key = l.fields.first?.key else { continue }
                    let o = store.schema[key]
                    let opens = FieldRow.opensGCodeEditor(key: key, editGcode: l.editGcode, isCode: o?.isCode ?? false, multiline: o?.multiline ?? false)
                    if l.editGcode == true { flagged += 1 }
                    if opens != (l.editGcode == true) { wrong.append(key) }
                    if opens { editor.append(key) } else { plain.append(key) }
                } } }
            }
            let plainOK = plain.contains("post_process") && plain.contains("filename_format") && !editor.contains("post_process")
            let editorOK = Set(editor).count == 16 && editor.allSatisfy { $0.hasSuffix("_gcode") } && editor.contains("machine_start_gcode")
            check("t17-editgcode", flagged > 0 && wrong.isEmpty && plainOK && editorOK,
                  "flagged \(flagged), editor \(Set(editor).count) (e.g. \(editor.prefix(3))), plain \(plain), wrong \(wrong)")
        }

        if want("t17-overrides") {
            // 2.5.1 update_filament_overrides_page: with filament_retraction_length ticked at 0 the retraction boxes
            // are disabled and unticked (config.get override_enabled false, the reason), a tap on one does nothing;
            // above zero they are enabled again. The Ironing group has its 4 override lines; ticking one takes the
            // process's value and enables the field. Own state: Expert mode, filament discarded before and after.
            var notes: [String] = []
            let rl = SettingsStore.Field(key: "filament_retraction_length", index: nil)
            await store.load(.filament); if store.states[.filament]?.isDirty == true { await store.discard(.filament) }
            let m0 = store.mode
            store.setMode(SettingsStore.modes.last ?? m0)
            _ = await wait(4) { store.inMode(rl.key) }
            vc.showSettings(.filament, page: "Setting Overrides")
            _ = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
            _ = await wait(6) { frame("override-\(rl.key)") != nil }
            func act(_ k: String) -> Bool { _ = FlowTargets.shared.scrollIntoView("override-\(k)"); return FlowTargets.shared.activate("override-\(k)") }
            if !store.isOverridden(.filament, rl) { _ = act(rl.key); _ = await wait(4) { store.isOverridden(.filament, rl) } }
            await store.set(.filament, rl, "0")
            let off = await wait(4) { (store.states[.filament]?.overrideEnabled.values.contains(false)) ?? false }
            let oe = store.states[.filament]?.overrideEnabled ?? [:]
            let depKey = oe["filament_retraction_speed"] == false ? "filament_retraction_speed" : (oe.filter { !$0.value }.keys.sorted().first ?? "-")
            let dep = SettingsStore.Field(key: depKey, index: nil)
            let why = "Set the filament retraction length above zero, or use the printer's value, to edit this setting."
            let boxOff = !store.overrideBoxEnabled(.filament, dep) && !store.isOverridden(.filament, dep) && !store.isEnabled(.filament, dep)
                && store.reason(.filament, dep) == why
            let v0 = store.value(.filament, dep)
            _ = act(depKey); try? await Task.sleep(for: .milliseconds(1200))
            let stays = !store.isOverridden(.filament, dep) && store.value(.filament, dep) == v0
            notes.append("length 0: \(oe.filter { !$0.value }.count) boxes off (\(off)); \(depKey) box off \(boxOff), reason '\(store.reason(.filament, dep) ?? "-")', tap ignored \(stays)")
            await store.set(.filament, rl, "0.8")
            let back = await wait(4) { store.overrideBoxEnabled(.filament, dep) }
            notes.append("length 0.8: \(depKey) box enabled \(back)")
            let page = store.pages[.filament]?.first { $0.title == "Setting Overrides" }
            let ironing = page?.groups.first { $0.title == "Ironing" }
            let ironKeys = ironing?.lines.filter(\.isOverride).flatMap { $0.fields.map(\.key) } ?? []
            let iflow = SettingsStore.Field(key: "filament_ironing_flow", index: nil)
            let iOff = !store.isOverridden(.filament, iflow)
            _ = await wait(4) { FlowTargets.shared.scrollIntoView("override-\(iflow.key)") || frame("override-\(iflow.key)") != nil }
            let iTap = act(iflow.key)
            let iOn = await wait(4) { store.isOverridden(.filament, iflow) && store.isEnabled(.filament, iflow) }
            let pv = store.value(.print, SettingsStore.Field(key: "ironing_flow", index: nil))
            notes.append("Ironing lines \(ironKeys.joined(separator: ",")); ironing_flow unticked \(iOff), tap \(iTap) -> ticked+enabled \(iOn), value \(store.value(.filament, iflow)) (process \(pv))")
            if vc.presentedViewController != nil { vc.dismiss(animated: false) }
            _ = await wait(3) { vc.presentedViewController == nil }
            if store.states[.filament]?.isDirty == true { await store.discard(.filament) }
            store.setMode(m0)
            let clean = store.states[.filament]?.isDirty == false
            check("t17-overrides", off && boxOff && stays && back && ironKeys.count == 4 && iOff && iTap && iOn && clean,
                  notes.joined(separator: "; ") + "; discarded \(clean)")
        }

        if want("t17-title-combo") {
            vc.showSettings(.printer, page: nil)
            let open = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
            let drawn = await wait(5) { frame("settings-title-combo-printer") != nil }
            let n = app.printerList.count, sel = app.printerList.first { $0.selected }?.name ?? "-"
            if vc.presentedViewController != nil { vc.dismiss(animated: false) }
            _ = await wait(3) { vc.presentedViewController == nil }
            check("t17-title-combo", open && drawn && n > 0 && sel != "-",
                  "sheet \(open), title combo drawn \(drawn), \(n) printer presets, selected \(sel)")
        }
    }
}

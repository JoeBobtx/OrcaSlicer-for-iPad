import UIKit

/// T18 app side (2.5.1 multi-material settings pages), on the real core, in Expert mode:
/// - t18-mm-pages: Process > Multimaterial (Prime tower, Filament for Features) and Support > Filament for Supports list
///   their options; "Enable" prime tower hides and shows the tower's lines (ConfigManipulation toggle_line); Printer >
///   Multimaterial: single extruder multi-material enables Manual filament change and disables Extruders (TabPrinter::
///   toggle_options), IDEX/IQEX printer enables the gantry options; Filament > Multimaterial lists the SEMM tool-change
///   options and the Ramming row. The sheet opens on each page. Own state: every value put back, clean presets discarded.
extension ScriptedFlow {
    static let t18Steps = ["t18-mm-pages"]

    static func partCT18(_ vc: MainViewController) async {
        let app = vc.app, store = app.settings
        guard !app.engine.isMock else {
            for s in t18Steps where want(s) { check(s, true, "mock engine: the settings are the core's") }
            return
        }
        guard want("t18-mm-pages") else { return }
        vc.win.gizmo = nil
        vc.win.tab = .prepare
        var notes: [String] = []
        let m0 = store.mode
        if m0 != "expert" && m0 != "develop" { store.setMode("expert"); _ = await wait(3) { store.mode == "expert" } }
        for k in [SettingsStore.Kind.print, .printer, .filament] { await store.load(k) }
        let clean = [SettingsStore.Kind.print, .printer].filter { store.states[$0]?.isDirty != true }
        func F(_ k: String) -> SettingsStore.Field { SettingsStore.Field(key: k, index: nil) }
        func page(_ k: String, _ kind: SettingsStore.Kind) -> String { store.page(of: k, kind)?.title ?? "-" }
        func flip(_ kind: SettingsStore.Kind, _ key: String, _ on: Bool, until: @escaping () -> Bool) async -> Bool {
            await store.set(kind, F(key), on ? "1" : "0")
            return await wait(4, until)
        }

        // Process: pages and lines
        let feats = ["outer_wall_filament_id", "inner_wall_filament_id", "sparse_infill_filament_id"]
        let sup = ["support_filament", "support_interface_filament"]
        let procPages = feats.map { page($0, .print) } + sup.map { page($0, .print) } + [page("enable_prime_tower", .print)]
        let procShown = (feats + sup + ["enable_prime_tower"]).allSatisfy { store.isShown($0, .print) }
        notes.append("process pages \(Set(procPages).sorted()), shown \(procShown)")
        let tower0 = store.value(.print, F("enable_prime_tower"))
        let towerOff = await flip(.print, "enable_prime_tower", false) { !store.isShown("prime_tower_width", .print) }
        let towerOn = await flip(.print, "enable_prime_tower", true) { store.isShown("prime_tower_width", .print) }
        await store.set(.print, F("enable_prime_tower"), tower0)
        notes.append("prime tower off hides width \(towerOff), on shows \(towerOn)")
        vc.showSettings(.print, page: "Multimaterial")
        let procSheet = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
        try? await Task.sleep(for: .milliseconds(600))
        await screen("t18-process-mm")
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }

        // Printer: SEMM and IDEX rules
        let semm0 = store.value(.printer, F("single_extruder_multi_material")), imex0 = store.value(.printer, F("is_imex"))
        let semmOn = await flip(.printer, "single_extruder_multi_material", true) {
            store.isEnabled(.printer, F("manual_filament_change")) && !store.isEnabled(.printer, F("extruders_count"))
        }
        let semmOff = await flip(.printer, "single_extruder_multi_material", false) {
            !store.isEnabled(.printer, F("manual_filament_change")) && store.isEnabled(.printer, F("extruders_count"))
        }
        let imexOn = await flip(.printer, "is_imex", true) { store.isEnabled(.printer, F("imex_gantry_count")) }
        let imexOff = await flip(.printer, "is_imex", false) { !store.isEnabled(.printer, F("imex_gantry_count")) }
        await store.set(.printer, F("single_extruder_multi_material"), semm0)
        await store.set(.printer, F("is_imex"), imex0)
        let printerPage = page("single_extruder_multi_material", .printer)
        notes.append("printer page \(printerPage): SEMM on \(semmOn), off \(semmOff); IDEX on \(imexOn), off \(imexOff)")

        // Filament: the SEMM tool-change group and the Ramming row
        let filKeys = ["filament_loading_speed", "filament_unloading_speed", "filament_cooling_moves"]
        let filShown = filKeys.allSatisfy { store.isShown($0, .filament) }
        let rammingPage = page("filament_ramming_parameters", .filament)
        notes.append("filament tool change shown \(filShown), ramming on \(rammingPage)")

        for k in clean where store.states[k]?.isDirty == true { await store.discard(k) }
        await app.refreshPresets()
        if m0 != store.mode { store.setMode(m0 == "develop" ? "develop" : m0); _ = await wait(3) { store.mode == m0 } }
        check("t18-mm-pages", Set(procPages) == ["Multimaterial", "Support"] && procShown && towerOff && towerOn && procSheet
              && printerPage == "Multimaterial" && semmOn && semmOff && imexOn && imexOff && filShown && rammingPage == "Multimaterial",
              notes.joined(separator: "; "))
    }
}

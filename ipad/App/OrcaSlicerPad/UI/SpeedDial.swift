import UIKit

/// T25 Open Speed Dial (2.5.1 SpeedDialWebDialog, File menu on the Mac, Space on the canvas when
/// `enable_speed_dial` is on): the core's page `web/dialog/SpeedDial/index.html` in the web-dialog host as a
/// borderless 540 pt panel that follows the page height and closes when it loses focus. Before it opens, the app's
/// settings rows go to `speeddial.settings` (Sidebar::settings_index). The dial's runs come back as events:
/// `speed_dial_run {key, param}` (a 2.5.1 NativeCommands key, `plate_goto`, `open_recent_project`) and
/// `jump_to_option {key, type, category}`.
extension MainViewController {
    /// The settings rows of every editor (one per option key and kind), as Sidebar::settings_index builds them.
    static func speedDialRows(_ store: SettingsStore) -> [[String: Any]] {
        var rows: [[String: Any]] = []
        for kind in SettingsStore.Kind.allCases {
            var seen = Set<String>()
            for p in store.pages[kind] ?? [] {
                for g in p.groups {
                    for l in g.lines where !l.separator && l.custom == nil {
                        for f in l.fields where seen.insert(f.key).inserted {
                            let o = store.option(f.key)
                            let title = o?.label.isEmpty == false ? o!.label : (l.label ?? f.key)
                            var r: [String: Any] = ["key": f.key, "type": kind.rawValue, "title": title, "title_en": title,
                                                    "page": p.title, "page_en": p.title, "group": g.title, "group_en": g.title,
                                                    "mode": o?.mode ?? "simple"]
                            if let full = o?.fullLabel, !full.isEmpty { r["full_label"] = full; r["full_label_en"] = full }
                            if let icon = p.icon, !icon.isEmpty { r["icon"] = icon }
                            if let tip = o?.tooltip, !tip.isEmpty { r["tooltip"] = tip }
                            rows.append(r)
                        }
                    }
                }
            }
        }
        return rows
    }

    /// File > Open Speed Dial (and Space on the canvas): the settings rows, then the panel.
    func openSpeedDial() async {
        if WebDialogController.isOpen("speed_dial") { return }
        let store = app.settings
        await store.loadSchema()
        await store.loadAll()
        _ = await app.run(Cmd.speeddialSettings, ["rows": Self.speedDialRows(store)])
        await WebDialogController.present("speed_dial", app: app, over: self, id: "speedDial")
    }

    /// Space on the canvas (Shortcut::SpeedDial, GLOBAL): only while Preferences' "Enable Speed Dial" is on.
    func speedDialKey() {
        Task { @MainActor in
            guard let r = await app.run(Cmd.shortcutsAppBool, ["key": "enable_speed_dial"]), JSON.bool(r, "result") else { return }
            await openSpeedDial()
        }
    }

    /// 2.5.1 NativeCommands keys as this app's menu commands.
    static let speedDialMenu: [String: MenuAction] = [
        "slice_and_preview": .slicePlate, "load_project": .openProject, "save_project": .saveProject,
        "save_project_as": .saveProjectAs, "open_preferences": .preferences, "export_gcode": .exportGcode,
        "export_stl": .exportAllOneSTL, "export_3mf": .exportGeneric3mf, "export_sliced_file": .exportSlicedFile,
        "export_all_sliced_file": .exportAllSliced, "calib_temperature": .calTemperature, "calib_max_volumetric": .calMaxFlow,
        "calib_pressure_advance": .calPressureAdvance, "calib_flow_ratio": .calFlowRatio, "calib_retraction": .calRetraction,
        "calib_cornering": .calCornering, "calib_input_shaping_freq": .calInputShapingFreq,
        "calib_input_shaping_damp": .calInputShapingDamp, "calib_vfa": .calVFA, "view_default": .viewDefault,
        "view_fit_bed": .viewPlate, "obj_delete": .deleteSelected, "obj_delete_all": .deleteAll,
        "plate_duplicate": .duplicatePlate, "preset_bundle": .presetBundle, "sync_presets": .syncPresets,
        "import_file": .importModel, "import_zip_archive": .importZip, "import_configs": .importConfigs,
        "export_stl_multi": .exportAllSTLs, "export_drc_single": .exportAllOneDRC, "export_drc_multi": .exportAllDRCs,
        "export_toolpaths_obj": .exportToolpathsOBJ, "export_config": .exportPresetBundle,
        "open_plugins": .plugins,
        "help_keyboard_shortcuts": .keyboardShortcuts, "help_setup_wizard": .setupWizard,
        "help_open_config_folder": .showConfigFolder, "help_migrate_filament_presets": .migrateFilamentPresets,
        "help_troubleshoot": .troubleshoot, "help_network_test": .networkTest, "help_benchmark_3d_scene": .benchmark,
        "help_tip_of_the_day": .tipOfTheDay, "help_check_updates": .checkUpdates, "help_about": .about]
    /// The object commands the canvas context menu runs through menu.run.
    static let speedDialObjectMenu: [String: String] = [
        "obj_mirror_x": "mirror:x", "obj_mirror_y": "mirror:y", "obj_mirror_z": "mirror:z",
        "obj_split_objects": "split:objects", "obj_split_parts": "split:parts",
        "obj_instances_up": "instance_add", "obj_instances_down": "instance_remove"]

    #if DEBUG
    /// The last dial runs, for the scripted flow (test builds only).
    static var speedDialRuns: [String] = []
    #endif

    /// One `speed_dial_run` / `jump_to_option` event: run it as its own menu or toolbar does.
    func speedDialEvent(_ kind: String, _ d: [String: Any]) {
        let key = JSON.string(d, "key")
        let param = JSON.string(d, "param")
        #if DEBUG
        Self.speedDialRuns.append(kind == EventKind.jumpToOption ? "jump:\(key):\(JSON.string(d, "type"))" : "\(key)\(param.isEmpty ? "" : ":\(param)")")
        #endif
        log("speed dial \(kind) \(key) \(param)")
        if kind == EventKind.jumpToOption {
            let k = SettingsStore.Kind(rawValue: JSON.string(d, "type", "print")) ?? .print
            Task { await jumpToOption(key, kind: k) }
            return
        }
        if let a = Self.speedDialMenu[key] { return perform(a) }
        if let id = Self.speedDialObjectMenu[key] { return runMenu(id) }
        switch key {
        case "mode_simple", "mode_advanced", "mode_expert": app.settings.setMode(String(key.dropFirst(5)))
        case "refresh_plugins": app.act(Cmd.pluginsRefresh)          // T78 NativeCommands' plugin group
        case "install_plugin": app.act(Cmd.pluginsOpenHub)
        case "install_local_plugin": app.act(Cmd.pluginsInstallLocal)
        case "toggle_developer_mode":
            Task { @MainActor in
                if let r = await app.run(Cmd.speeddialToggleDeveloper) { app.toast(JSON.string(r, "result")) }
            }
        case "plate_goto": if let i = Int(param) { app.selectPlate(i) }
        case "open_recent_project": Task { await openRecentFromHome(param) }
        case "obj_arrange": app.arrange()
        case "obj_orient": app.orient()
        case "plate_add": app.addPlate()
        case "plate_delete": app.deletePlate(app.currentPlate)
        case "plate_rename": renamePlatePrompt(app.currentPlate)
        case "plate_toggle_lock":
            let p = app.currentPlate
            app.lockPlate(p, !(app.plates.indices.contains(p) && app.plates[p].locked))
        case "view_toggle_perspective": perform(JSON.bool(app.viewOptions, "use_perspective_camera", true) ? .orthogonal : .perspective)
        case "open_wiki": UIApplication.shared.open(URL(string: "https://www.orcaslicer.com/wiki")!)
        case "open_youtube": UIApplication.shared.open(URL(string: "https://www.youtube.com/@OrcaSlicer")!)
        default: app.toast("\(key): not on the iPad")
        }
    }
}

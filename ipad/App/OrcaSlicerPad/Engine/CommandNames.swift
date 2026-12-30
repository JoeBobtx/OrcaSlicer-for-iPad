// Every engine command name the app sends, in one place.
//
// Source: r2-core's Docs/contracts/commands.md. Round 5a checked every name below against the
// core's registration tables (Core/src, Core/ios, Bridge/OCGuard.mm) and, where the Android app
// (Vendor/orcaslicer-android/mobile) calls it, against its arguments and the reply keys it reads.
// No guessed names remain; debug.raise_error is not a core command on purpose (see below).
//
// Result shape (commands.md): an object result is the dictionary itself; anything else is
// wrapped as {"result": value}.
enum Cmd {
    // 1. Init
    static let coreInfo          = "core.info"           // {} -> {version, first_run, error, init_ms}
    static let appAppearance     = "app.appearance"      // {dark}: the system's appearance, at start and on every change -> null

    // 2. Presets ("print" is the process type, upstream's TYPE_PRINT)
    static let presetsList       = "presets.list"        // {type, all?} -> {result: [preset]}
    static let presetsState      = "presets.state"       // {} -> sidebar state
    static let presetsCombo      = "presets.combo"       // {type, slot?} -> {result: {tooltip, selected, groups}} (T29)
    static let presetsSelect     = "presets.select"      // {type, name, slot?, force?} -> presets.state
    static let presetsMigrateLegacy = "presets.migrate_legacy"   // {by_user?} -> null; its dialogs are `message` questions (T43)
    static let configSet         = "config.set"          // {type, key, value, index?} -> config state (Tab::on_value_change)
    static let filamentCount     = "presets.filament_count" // {delta: +1/-1} -> presets.state (only the list; no object is remapped)
    static let filamentsAdd      = "filaments.add"       // {} -> the sidebar's + (Sidebar::add_filament: before the mixed ones)
    static let filamentsDelete   = "filaments.delete"    // {index?, replace?} -> the sidebar's - (Sidebar::delete_filament: the last physical one)
    static let filamentSyncFetch = "filament_sync.fetch" // {} -> {started}, then the filament_sync event (T69)
    static let filamentSyncCancel = "filament_sync.cancel"
    static let filamentSyncThumbnails = "filament_sync.thumbnails" // {plate, colours: [#RRGGBB|null]} -> {before, after}: PNG data URLs
    static let filamentSyncApply = "filament_sync.apply" // {mode: map|overwrite, map, append, merge} -> {count, messages} or {cancelled}
    static let filamentMapState = "filament_map.state"   // {plate?, all?, left?, right?, right_high_flow?} -> the grouping; groups only check a draft (T71)
    static let filamentMapSet   = "filament_map.set"     // {plate?, all?, mode, left?, right?, right_high_flow?} -> state + changed: [plates]
    static let presetsSwitchNozzle = "presets.switch_nozzle" // {diameter} or {left, right} -> presets.state + switched, canceled (T19: the Variant box, dual cards)
    static let presetsNozzleFlow = "presets.nozzle_flow"  // {extruder, type} -> presets.state (T19: a nozzle card's Flow combo)
    static let presetsAMSCount   = "presets.ams_count"    // {extruder, n4, n1} -> presets.state (T19: a dual card's AMS count popup)
    static let nozzleCountOpen   = "nozzle_count.open"    // {extruder} -> {open, title, label, max, choices, rows, error, confirm_enabled, confirm} (T19 H2C)
    static let nozzleCountSet    = "nozzle_count.set"     // {type, count} -> the dialog state (T19 H2C: a row's count combo)
    static let nozzleCountConfirm = "nozzle_count.confirm" // {} -> presets.state (T19 H2C: Confirm)
    static let nozzleCountClose  = "nozzle_count.close"   // {} -> null (T19 H2C: Cancel)
    static let filamentsSetList  = "filaments.set.list"  // {machines?, types?, vendors?} -> the "Set filaments to use" page (T19)
    static let filamentsSetSave  = "filaments.set.save"  // {names} -> presets.state + saved, canceled, notice? (T19)
    static let mixedAdd          = "mixed.add"           // {} -> {presets, project}; asks mixed_filament (T38: "Add Mixed Filament")
    static let mixedEdit         = "mixed.edit"          // {index} -> {presets, project}; asks mixed_filament (T38: a mixed row)
    static let mixedDeleteLast   = "mixed.delete_last"   // {} -> {presets, project} (T38: remove last mixed filament)
    static let mixedRemoveAll    = "mixed.remove_all"    // {} -> {presets, project}; asks "Remove all N mixed filaments?" (T38)

    // Settings editor (lifted from the Android core: Settings.cpp / Presets.cpp; round 3)
    static let settingsLayout    = "settings.layout"     // {type} -> {pages: [{title, icon, groups: [{title, lines: [{label?, options: [key…]}]}]}]}
    static let layoutLists       = "layout.lists"        // {} -> {publishable_printer_retraction_options: [key], publishable_printer_z_hop_options: [key]}: the layout's "expand" lists
    static let configSchema      = "config.schema"       // {} -> {key: {type, label, sidetext, mode, enum_values, ...}}
    static let settingsVariant   = "settings.variant"    // T19/T39 {type, page?} -> the tab's extruder variant switch (kind, options, selection, keys, modified, sync)
    static let settingsVariantSelect = "settings.variant.select"   // {type, selection, page?} -> the same state, the columns follow
    static let settingsVariantSync = "settings.variant.sync"       // {type, page} -> copy button: may ask copy_parameters; + copied / info
    static let configGet         = "config.get"          // {type} -> {preset, label, dirty, sys_diff, enabled, visible, values, reasons?, ...}
    static let configSetMode     = "config.set_mode"     // {mode: simple|advanced|expert} -> true (app_config user_mode)
    static let configReset       = "config.reset"        // {type, key} -> config state (back to the system value)
    static let objConfigGet      = "objconfig.get"       // {obj, vol?} -> the object's overrides
    static let objConfigSet      = "objconfig.set"       // {obj, vol?, key, value}
    // Printer selection (round 3): vendors -> models -> nozzles, staged, then applied
    static let vendorsList       = "vendors.list"        // {} -> {vendors: [{id, name, installed, enabled, models}]}
    static let vendorsModels     = "vendors.models"      // {vendor} -> {models: [{id, name, family, technology, nozzles: [{diameter, enabled}]}]}
    static let vendorsSetEnabled = "vendors.set_enabled" // {vendor, model, nozzle?, enabled} -> vendors.models
    static let vendorsApply      = "vendors.apply"       // {} -> presets.state
    // Physical printers, sending, device (round 3)
    static let printhostTypes    = "printhost.types"     // {} -> {types: [{id, label, fields, bonjour?, can_start_print, ...}]}
    static let printhostDialog   = "printhost.dialog"    // {printer?} -> dialog state
    static let printhostSet      = "printhost.set"       // {key, value} -> dialog state
    static let printhostTest     = "printhost.test"      // {} -> {started}, then the printhost_test event {ok, title, message}
    static let printhostOK       = "printhost.ok"        // {} -> presets.state (saves the physical printer)
    static let printhostClose    = "printhost.close"     // {} -> cancels the dialog
    static let printhostLogout   = "printhost.logout"    // {} -> dialog state (the core asks "Are you sure to log out?" first)
    static let printhostBrowse   = "printhost.browse"    // {} -> CrealityPrint: {kind: "creality", title, columns, status, idle, scan, ok, cancel}; rows as printhost_browse
    static let printhostRefresh  = "printhost.refresh"   // {} -> dialog state (Repetier / Obico: the host's printers asked again)
    static let printhostPick     = "printhost.pick"      // {host, serial?} -> dialog state (print_host set)
    static let printhostGenerateCreds = "printhost.generate_creds" // {} -> {started}, then the printhost_creds event (UltiMaker)
    static let objectExtruder    = "object.extruder"     // {obj, vol?, extruder} -> project.state (mock only since T26)
    static let listKey           = "list.key"            // T26 {key, mods, char, visible} -> {handled, action, result}
    static let listSetFilament   = "list.set_filament"   // T26 {row, filament} -> project.state (the Fila. cell's editor)
    static let listCanDrop       = "list.can_drop"       // T37 {from: row, to: row} -> true / false (the drop target shows only then)
    static let listDrop          = "list.drop"           // T37 {from: row, to: row} -> project.state + dropped (undo "Object order changed")
    static let imexState         = "imex.state"          // {} -> the IDEX/IQEX Modes editor: {cols, rows, legend, strings}
    static let imexEdit          = "imex.edit"           // {what, row?, tile?, value?} -> as imex.state plus config (the printer's config state)
    static let appGet            = "app.get"             // {key, section?} -> the app config value as a string
    static let appSet            = "app.set"             // {key, value, section?} -> null
    static let objconfigGet      = "objconfig.get"       // {obj, vol? | range} -> {values, enabled, visible, reasons, overrides: [{key, label, category}]}
    static let objconfigSet      = "objconfig.set"       // {obj, vol? | range, key, value} -> as objconfig.get
    static let objconfigCategories = "objconfig.categories" // {obj, vol? | range} -> {item, categories: [{category, keys: [{key, label, set}]}]}
    static let objconfigAdd      = "objconfig.add"       // {obj, vol? | range, keys} -> as objconfig.get ("Add Settings")
    static let objconfigDelete   = "objconfig.delete"    // {obj, vol? | range, keys} -> as objconfig.get ("Delete Settings")
    static let objconfigReset    = "objconfig.reset"     // {obj, vol? | range, key, all?} (key "" with all) -> as objconfig.get (D60: attach to the global value)
    static let objectReload      = "object.reload"       // {located?} -> project.state (+ missing: [{source, name}])
    static let printerBedShape   = "printer.bed_shape"   // {} -> {type: rectangle|circle|custom, size, origin | diameter, points, texture, model}
    static let bedshapeLoadSTL   = "bedshape.load_stl"   // {path, name?} -> {result: [[x, y]]} (BedShapePanel::load_stl)
    static let printerBedShapeSet = "printer.bed_shape_set" // {type, size, origin? | diameter | points} -> printer.bed_shape (writes printable_area)
    static let printersPhysical  = "printers.physical"   // {} -> {printers: [{name, host_type, host, presets, selected}]}
    static let printersPhysicalDelete = "printers.physical_delete" // {name} -> printers.physical
    static let sendPrepare       = "printhost.send_prepare" // {plate?} -> {started: true} (then the printhost_send event), or {result: null}: no objects or no print host
    static let send              = "printhost.send"      // {plate?, filename, group?, storage? (a path), storage_name?, action: upload|print} -> {status}, or {result: null}: no print host
    static let uploadJobs        = "upload.jobs"         // {} -> {result: [{id, host, file, size, status, error, progress, state}]}
    static let uploadCancel      = "upload.cancel"       // {id} -> {result}: false unless the row's can_cancel (T20)
    static let uploadDialog      = "upload.dialog"       // {} -> {title, columns, buttons {cancel, show_error, close}, error_title, error_heading, jobs} (T20)
    static let deviceState       = "device.state"        // {reload?} -> {url, apikey, page, actions: [{key, label}], jobs, default, selected, remembered, no_url}
    static let devicePageMessage = "device.page_message" // T27 {message} -> {scripts, pick?: {id, method, title, filter}} (Elegoo's page)
    static let devicePagePicked  = "device.page_picked"  // T27 {id, method, path?} -> {scripts}
    static let printActionSelect = "print_action.select" // T25 {key} -> {selected, label, stored} (MainFrame::select_print_action)
    static let fileWildcards     = "file.wildcards"      // T25 {type?} -> {type, title, extensions: [".drc", ...]} (file_wildcards_by_type)
    static let appAbout          = "app.about"           // T25 {} -> AboutDialog texts + CopyrightsDialog entries
    static let deviceStatus      = "device.status"       // {async?} -> {online, host_type?, message}, async: {id, pending} and the event (no job state or progress from this core)
    // Projects and 2.5.0 (round 3)
    static let projectExportSliced = "project.export_sliced" // {path, plate?, all?}
    static let projectRestoreCheck = "project.restore_check" // {saved?} -> {available, unsaved?, title?, message?}: the unsaved project of an earlier session (saved: an unchanged one too)
    static let projectBackupNow  = "project.backup_now"  // {} -> null: queues a backup of unsaved changes
    static let projectRestore    = "project.restore"     // {restore: Bool, silent?} -> project.state + document (false drops the backup)
    static let addShape          = "object.add_shape"    // {shape, size?: [x,y,z]} -> project.state
    static let bedExclude        = "bed.exclude"         // {plate?} -> {areas, volumes, mode}
    static let projectSetBedType = "project.set_bed_type" // {bed_type: name} -> presets.state (+ a presets event): the project's plate type
    static let presetsSave       = "presets.save"        // {type, name, detach?, to_project?} -> presets.state
    static let presetsDiscard    = "presets.discard"     // {type} -> presets.state
    static let presetsDelete     = "presets.delete"      // {type} -> presets.state: deletes the selected user preset (Tab::delete_preset)
    static let presetsCompare    = "presets.compare"     // {type, left, right} -> {title, rows, equal, info}: DiffPresetDialog (T39)
    static let presetsDeleteAsk  = "presets.delete_ask"  // {type} -> presets.state: the settings tab's Delete, 2.5.1 Tab::delete_preset with its questions (T39)
    static let presetsUserFiles  = "presets.user_files"  // {} -> {files: [{type, name, path}]}: the user presets' .json files (round 4, requested from r3-core)
    static let presetsSuggestName = "presets.suggest_name"   // {type, detach?} -> {result: name}
    static let presetsValidateName = "presets.validate_name" // {type, name} -> {level: "ok"|"warning"|"error", info, existing_project}

    // 3. Project, import, arrange, selection
    static let zipList           = "zip.list"            // T42 {path} -> {entries: [{path, size}], title, open, cancel} (FileArchiveDialog)
    static let zipExtract        = "zip.extract"         // T42 {path, entries: [{path, size}]} -> project.load's reply (preview_zip_archive)
    static let bundleState       = "bundle.state"        // T42 {} -> {title, types: [{key, label, description, hint, items}], presets_label, include_bed, none_selected} (ExportConfigsDialog)
    static let bundleExport      = "bundle.export"       // T42 {type, items, dir, include_bed?} -> {ok, canceled, message} (show_export_result)
    static let publishOpen       = "publish.open"        // T42 {print, filament, printer: settings pages} -> state + strings + file_name (PublishSettingsDialog)
    static let publishAction     = "publish.action"      // T42 {what: check|enable|full|select_all|select_visible|filter|pseudo|text_mode|outer|inner|mixed, ...} -> state
    static let publishOk         = "publish.ok"          // T42 {} -> {ok} (false after the mixed filament warning is declined)
    static let publishCancel     = "publish.cancel"      // T42 {} -> null
    static let publishExport     = "publish.export"      // T42 {path, recent?} -> {ok}
    static let configsImport     = "configs.import"      // T42 {paths} -> {message, caption} (MainFrame::load_config_file)
    static let homeRecent        = "home.recent"         // T21 {} -> {result: [{project_name, path, time, image?, published}]} (MainFrame::get_recent_projects)
    static let homeMessage       = "home.message"        // T21 {message: JSON text {command, data?: {path}}} -> {action?, path?, notice?, scripts} (GUI_App::handle_web_request)
    static let projectInfoOpen   = "projectinfo.open"    // T44 {} -> {url, script}: the Project tab's page (ProjectPanel)
    static let projectInfoMessage = "projectinfo.message" // T44 {message} -> {scripts?, edit?, open?} (ProjectPanel::OnScriptMessage)
    static let projectInfoReload = "projectinfo.reload"  // T44 {} -> {scripts} (after a load or save)
    static let projectInfoAux    = "projectinfo.aux"     // T44 {} -> the editor: designer, model_name, description, license(s), folders, labels (AuxiliaryPanel)
    static let projectInfoAuxSet = "projectinfo.aux_set" // T44 {what: designer|model_name|description|license|add|delete|rename|cover, ...} -> the editor + notice? thumbnails? source?
    static let projectNew        = "project.new"         // {skip_confirm: true} -> project.state
    static let projectLoad       = "project.load"        // job {paths, new_project?} -> project.state
    static let arrange           = "arrange"             // job {plate?} -> project.state
    static let orient            = "orient"              // job {plate?} -> project.state
    static let arrangeOptions    = "arrange.options"     // {} -> the Arrange options popup (T30): distance, check boxes, labels, mode
    static let arrangeOptionsSet = "arrange.options.set" // {distance?, enable_rotation?, allow_multi_materials_on_same_plate?, avoid_extrusion_cali_region?, align_to_y_axis?} -> the same object
    static let arrangeOptionsReset = "arrange.options.reset" // {} -> the same object: the popup's Reset
    static let projectState      = "project.state"       // {} -> project state
    static let selectionSet      = "selection.set"       // {items: [{obj, inst?, vol?}], add?} -> project.state
    static let selectionRect     = "selection.rect"      // {x, y, w, h (points), add?, deselect?, part? (⌥, T37)} -> project.state + selected, changed (T7)
    static let selectionRectPreview = "selection.rect_preview" // {x, y, w, h} while a ⇧ drag goes on, {} at its end: the core draws the outline
    static let selectionAll      = "selection.all"       // {all_plates?} -> project.state
    static let selectionDelete   = "selection.delete"    // {} -> project.state
    static let objectsDeleteAll  = "objects.delete_all"  // {} -> project.state
    static let projectMarkDirty  = "project.mark_dirty"  // {} -> project.state: the app could not put a saved project in its folder
    static let projectUndo       = "project.undo"        // {} -> project.state
    static let projectRedo       = "project.redo"        // {} -> project.state
    static let plateSelect       = "plate.select"        // {plate} -> project.state
    static let selectionKeyMove  = "selection.key_move"  // {dir: [x, y], slow?, camera?} -> project.state: 10 mm (1 mm slow) along the bed, or the camera's axes; error when nothing is selected
    static let selectionKeyRotate = "selection.key_rotate" // {angle (radians), snapshot?} -> project.state: about Z around the selection's centre (Page Up / Down)
    static let selectionTranslate = "selection.translate" // {delta: [x, y, z], snapshot?} -> project.state: the drag's move, one undo step
    static let objectsClone      = "objects.clone"       // {copies} -> project.state: the selected objects copied (Clone Selected)
    static let objectsInstances  = "objects.instances"   // {delta: +n/-n} -> project.state: instances of the selected objects (Add / Remove instance)
    static let clipboardCopy     = "clipboard.copy"      // {} -> project.state
    static let clipboardCut      = "clipboard.cut"       // {} -> project.state
    static let clipboardPaste    = "clipboard.paste"     // {} -> project.state
    static let clipboardCanPaste = "clipboard.can_paste" // {} -> {result: Bool}
    static let viewOptions       = "view.options"        // {} -> {use_perspective_camera, auto_perspective, show_axes, …: Bool}
    static let viewSet           = "view.set"            // {key, on} -> view.options
    static let sectionState      = "section.state"       // {} -> {ratio: 0…1, active} (GLCanvas3D's section view)
    static let sectionSet        = "section.set"         // {ratio} -> section.state; the first cut faces the camera
    static let sectionToggle     = "section.toggle"      // {} -> section.state; off, or back to the last ratio (0.5 at first)
    static let sectionAlign      = "section.align"       // {} -> section.state; the plane faces the camera (Set viewing angle)
    static let previewExportObj  = "preview.export_obj"  // T42 {path} -> null; error "no toolpaths" (Plater::export_toolpaths_to_obj)
    static let exportSTL         = "export.stl"          // {path} one file, or {dir} one per object; format?: "stl"|"drc"; selection_only? -> {files}
    static let exportGeneric3mf  = "export.generic_3mf"  // {path} -> a 3MF without Orca's project data

    // 4. Slice (slice.start returns at once; results come as "slice" events)
    static let sliceStart        = "slice.start"         // {plate?: n, or -1 for all} -> {result: true}; {result: false} (already running) or {canceled: true} (pre-slice check) mean no slice follows
    static let sliceCancel       = "slice.cancel"        // {} -> {result: true}; also a pure command
    static let calibDialog       = "calib.dialog"        // T41 {kind} -> {title, fields, wiki, ok, wiki_label}
    static let calibUpdate       = "calib.update"        // T41 {kind, values, changed?} -> {values, enabled}
    static let calibRun          = "calib.run"           // T41 {kind, values} -> project state + {closed}
    static let sliceGcodeName    = "slice.gcode_name"    // {plate?} -> {result: "name.gcode"}

    // 5. Preview
    static let previewInfo       = "preview.info"        // {plate?} -> same payload as the "preview" event
    static let gcodePlaceholders = "gcode.placeholders"  // {key} -> {tree, title, label_top, search, select, add_tip, presets} (T17, EditGCodeDialog)
    static let gcodeDescribe     = "gcode.describe"      // {key, category: root group text} -> {label, description} (T17)
    static let previewGcodeLines = "preview.gcode_lines" // {count} -> {result: [{id, command, parameters, comment, current}] | null}
    static let previewAllPlatesStats = "preview.all_plates_stats" // {} -> {show_item, percent, state, valid, plates, stats} (T34)

    // 6. Export
    static let sliceExportGcode  = "slice.export_gcode"  // job {plate?, path} -> {result: path}

    // 7. Save / open 3MF (stretch)
    static let projectSave       = "project.save"        // job {path, name?} -> project.state

    // Round 4: Orca Cloud (r4-core contract, commands.md "Round 4 additions")
    static let cloudState        = "cloud.state"         // {} -> {logged_in, stealth, sync, pull_only, local_only, name?, account?, avatar?}
    static let webdialogOpen     = "webdialog.open"      // T25/T42 {name} -> {name, url, title, script} (WebViewHostDialog page)
    static let pluginsStatus     = "plugins.status"      // {} -> {python, error, enabled: [...]}
    static let pluginsPages      = "plugins.pages"       // {} -> {pages: [{id, name, plugin, icon}], visible}
    static let pluginsPageOpen   = "plugins.page_open"   // {id} -> {html, base_url, script}
    static let pluginsPageMessage = "plugins.page_message"   // {id, message}
    static let pluginsResolve    = "plugins.resolve"     // {kind: cloud|local|inactive|broken}: a needed-plugin notice's link
    static let pluginsRefresh    = "plugins.refresh"
    static let pluginsOpenHub    = "plugins.open_hub"
    static let pluginsInstallLocal = "plugins.install_local"
    static let pluginsPick       = "plugins.pick"        // {key} -> the picked capability, "" when cancelled
    static let pluginsWindowMessage = "plugins.window_message"   // {id, message}
    static let pluginsWindowClose = "plugins.window_close"       // {id}
    static let pluginsDockMessage = "plugins.dock_message"       // {id, message}
    static let pluginsDockClose  = "plugins.dock_close"          // {id}
    static let pluginsProgressCancel = "plugins.progress_cancel" // {id}
    static let pluginsNotificationClick = "plugins.notification_click"   // {id} -> closes it
    static let webdialogMessage  = "webdialog.message"   // {name, message} -> {scripts, closed, save?: {path, name}, open?}
    static let speeddialSettings = "speeddial.settings"  // T25 {rows: settings rows} -> null (Sidebar::settings_index for the Speed Dial)
    static let speeddialToggleDeveloper = "speeddial.toggle_developer_mode"  // T25 -> {result: toast text}
    static let shortcutsAppBool  = "shortcuts.app_bool"  // {key} -> {result: bool} (enable_speed_dial)
    static let shortcutsPages    = "shortcuts.pages"     // T25 {} -> KBShortcutsDialog {title, pages: [{title, caption, context, rows}], ...}
    static let shortcutsTable    = "shortcuts.table"     // T46 {} -> {global|plater|preview|objectlist|painting: {"key,mods": {key, step, repeat}}}
    static let shortcutsMatch    = "shortcuts.match"     // T46 {key, mods, char?, context?} -> {key, step_modifiers, repeatable} or null
    static let shortcutsCaptureOpen = "shortcuts.capture_open" // T46 {shortcut} -> {title, prompt, unbind, chord, label, status, error, ok}
    static let shortcutsCapture  = "shortcuts.capture"   // T46 {shortcut, key, mods, char} -> the same state; null for a press it ignores
    static let shortcutsApply    = "shortcuts.apply"     // T46 {shortcut, chord} (chord "" = Unbind); asks the reassign question itself
    static let shortcutsReset    = "shortcuts.reset"     // T46 {shortcut}: the default chord back (same question)
    // T43: the Help menu
    static let guideOpen         = "guide.open"          // {page: welcome|region|filaments|...} -> {url, script}: the Setup Wizard's page
    static let guideMessage      = "guide.message"       // {message} -> {scripts: [js], close: null|cancel|ok|create_printer|create_filament|modify_filament, filament_id?}
    static let guideCancelled    = "guide.cancelled"     // {} -> presets state (the default printer when there is no other)
    static let nettestOpen       = "nettest.open"        // {} -> the Network Test dialog's texts
    static let nettestStart      = "nettest.start"       // {what: all|sequence|github|bing}; answers as `network_test` events
    static let nettestClose      = "nettest.close"
    static let troubleshootOpen  = "troubleshoot.open"   // {gpu, glsl, package, displays} -> the Troubleshoot Center's state
    static let troubleshootAction = "troubleshoot.action" // {what, index?} -> the state + save, close (copy: the text; report: {url})
    static let troubleshootWrite = "troubleshoot.write"  // {export, path}: writes the `save` file -> the desktop's message
    static let benchmarkStart    = "benchmark.start"     // {}: asks, then runs from drawn frames; `benchmark` events
    static let benchmarkCancel   = "benchmark.cancel"
    static let tipsGet           = "tips.get"            // {nav: curr|next|prev|random} -> the tip, or null
    static let tipsAction        = "tips.action"         // {}: the tip's link -> `tip_action` event
    static let webdialogClose    = "webdialog.close"     // {name} -> null (the app closed the sheet)
    static let cloudLoginStart   = "cloud.login_start"   // {} -> {url, title}: the login page for the WKWebView sheet
    static let cloudLoginMessage = "cloud.login_message" // {message} -> {scripts: [js], closed}
    static let cloudLoginCallback = "cloud.login_callback" // {url} -> {ok}: a loopback redirect the app caught
    static let cloudLoginCancel  = "cloud.login_cancel"  // {} -> cloud.state
    static let cloudLogout       = "cloud.logout"        // {} -> cloud.state
    static let cloudSetStealth   = "cloud.set_stealth"   // {enabled} -> cloud.state
    static let cloudSetSync      = "cloud.set_sync"      // {enabled, pull_only?} -> cloud.state
    static let cloudSetPullOnly  = "cloud.set_pull_only" // {enabled} -> cloud.state: Download only, independent of the prompt (name provisional, r4-core)
    static let cloudSyncPull     = "cloud.sync_pull"     // {} -> cloud.sync_status (Sync Presets)
    static let cloudSyncPush     = "cloud.sync_push"     // {} -> cloud.sync_status
    static let cloudSyncStatus   = "cloud.sync_status"   // {} -> {logged_in, enabled, pull_only, running, phase, …, conflicts}
    static let cloudConflict     = "cloud.conflict"      // {id, action: "pull"|"force_push"|"keep"} -> {done}
    static let cloudPendingChanges = "cloud.pending_changes" // {} -> {uploads: [{type, name, new}], deletes: [{name}]}
    static let cloudBundles      = "cloud.bundles"       // {} -> {bundles: [...]}
    static let cloudBundleCheck  = "cloud.bundle_check"  // {} -> cloud.bundles
    static let cloudBundleUpdate = "cloud.bundle_update" // {id} -> cloud.bundles
    static let cloudBundleUnsubscribe = "cloud.bundle_unsubscribe" // {id} -> cloud.bundles
    static let cloudSetEndpoints = "cloud.set_endpoints" // {api?, auth?, cloud?, local_only?, reset?} -> {api, auth, cloud, local_only}: tests
    static let projectThumbnail  = "project.thumbnail"   // {path} -> {image?: data URI}

    // App-only test hook: not a core command, so the real core answers OCErrorUsage "unknown
    // command" and MockEngine a fake OCErrorSlicing. Either way an NSError reaches the alert path
    // without a crash (scripted flow step 6).
    static let debugRaise        = "debug.raise_error"
    static let textureCancel     = "texture.cancel"          // T64 pure {}: stops the texture import's computation
}

/// Event kinds from OCEngine.onEvent (r2-core's Docs/contracts/events.md). Unknown kinds are ignored.
enum EventKind {
    // T72: the Design tab (Docs/contracts/cad.md)
    static let cadSketch = "cad.sketch", cadChanged = "cad.changed", cadTool = "cad.tool"
    static let cadNotice = "cad.notice", cadToolOpen = "cad.tool.open", cadContext = "cad.context"
    static let backupDone = "backup_done"   // T51: the unsaved project's backup is written (or was up to date)
    static let progress = "progress"
    static let toast = "toast"
    static let shortcuts = "shortcuts"             // T67 {}: a keyboard shortcut was changed, added or removed (shortcuts.table)
    static let sharedProfiles = "shared_profiles"  // T29 (d) {text, hypertext, dont_show, url, printer}
    static let assemble = "assemble"               // {view, part_mode, explosion}: the core's Assembly view changed (its Return button)
    static let project = "project"
    static let presets = "presets"
    static let sliceStarted = "slice_started"
    static let slice = "slice"
    static let sliceFinished = "slice_finished"
    static let preview = "preview"
    static let redraw = "redraw"
    static let gizmoChanged = "gizmo_changed"
    static let selectTab = "select_tab"
    static let modeChanged = "mode_changed"
    static let speedDialRun = "speed_dial_run"     // T25 {key, param}: a Speed Dial run (NativeCommands key, plate_goto, open_recent_project)
    static let jumpToOption = "jump_to_option"     // T25 {key, type, category}: a Speed Dial setting action
    static let ask = "ask"
    static let textureProgress = "texture_import_progress"   // T64 {percent, text} while the import dialog computes, {done: true} after
    static let calibPrepare = "calib_prepare"      // T41: a calibration test was built: the desktop selects the Prepare tab
    static let error = "error"
    // Round 3
    static let uploadQueue = "upload_queue"
    static let filamentSync = "filament_sync"       // {status, title, text, dialog}: filament_sync.fetch's answer (T69)
    static let printhostTest = "printhost_test"     // {ok, title, message}: printhost.test's answer (async)
    static let printhostCreds = "printhost_creds"   // {ok, created {title, message}, title, message}: printhost.generate_creds's answer
    static let printhostSend = "printhost_send"     // the send dialog's state after printhost.send_prepare (async)
    static let physicalPrinter = "physical_printer"
    static let printhostBrowse = "printhost_browse" // Browse lookup rows {printers: [{host, columns}], done}; CrealityPrint adds kind, status, selected
    static let printerURL = "printer_url"           // T27: the printer's web address may have changed (device.state has it)
    static let devicePage = "device_page"           // T27 {script}: runs in the Device tab's page (an upload's answer)
    static let deviceStatus = "device_status"       // {id, online, host_type, message}: device.status {async: true}'s answer
    static let wipeTowerRelocated = "wipe_tower_relocated"
    // T43: the Help menu
    static let benchmark = "benchmark"              // {status, progress, title, cancel} / {slice} / {preview} / {done, error, report, ...} / {closed}
    static let networkTest = "network_test"         // {job, text, log}
    static let restartApp = "restart_app"           // the system profiles were removed: the app has to start again
    static let tipAction = "tip_action"             // {url} / {settings, type, category} / {preferences} / ...
    // Round 4: Orca Cloud
    static let cloud = "cloud"                      // cloud.state
    static let cloudLogin = "cloud_login"           // {open} | {closed, logged_in, error?} | {ask_sync}
    static let openURL = "open_url"                 // {url, purpose?: "login"}
    static let cloudSync = "cloud_sync"             // cloud.sync_status
    static let cloudConflict = "cloud_conflict"     // conflict {id, code, name, text, actions}
    static let pluginWindow = "plugin_window"       // T78: {id, open?, title, html, base_url, script, width, height, modal}
    static let pluginDock = "plugin_dock"           // the same with name, dock (left, right, bottom, float); {id, shown}
    static let pluginProgress = "plugin_progress"   // {id, open, title, message, value, maximum, pulsing, can_abort}
    static let pluginNotification = "plugin_notification"   // {id, level, text, hypertext}
    static let pluginPages = "plugin_pages"         // {}: plugins.pages changed
    static let pluginPage = "plugin_page"           // {id, script}
    static let pluginPageSelect = "plugin_page_select"      // {id}
    static let openWebDialog = "open_web_dialog"    // {name}
    static let webdialogRun = "webdialog_run"       // {name, script | url | close}
    static let cloudBundles = "cloud_bundles"       // cloud.bundles
}

# Commands

The command table comes from the Android port's
`mobile/core` (`Core::add_command`), lifted unchanged into `Core/`. Names, args and
results below are the ones that core uses; iOS additions are marked **(iOS)**.

## How calls work
- `call(command, args)` runs the command on the engine's **serial queue** under the
  core's recursive mutex. The completion runs on the **main queue**.
- `pure(command, args)` runs on the caller's thread without the lock (only for the
  commands listed under "Pure").
- **Result shape.** A command that returns a JSON object gives that object as the
  `NSDictionary`. Any other result (array, string, number, bool, null) is wrapped:
  `{"result": <value>}`. Example: `presets.list` → `{"result": [ {...}, ... ]}`.
- **Errors.** A failing command calls the completion with `result == nil` and an
  `NSError` in `OCErrorDomain` (codes in `OrcaCore.h`), `userInfo[OCErrorCommandKey]`
  = the command, `userInfo[OCErrorCxxTypeKey]` = the C++ type, e.g.
  `orca::CommandError` → `OCErrorUsage`, `Slic3r::BadOptionValueException` →
  `OCErrorInvalidConfig`, `Slic3r::FileIOError` → `OCErrorIO`,
  `Slic3r::SlicingError` → `OCErrorSlicing`, `Slic3r::CanceledException` →
  `OCErrorCanceled`, `std::bad_alloc` → `OCErrorOutOfMemory`, anything else →
  `OCErrorInternal`. `NSLocalizedDescriptionKey` holds `what()`.
- **Jobs.** Long commands are marked *job*. In round 2 a job is still a normal `call`
  (the completion arrives when the work is done) that reports `progress` events
  while it runs, except **`slice.start`, which returns at once** and runs on its own
  slicing thread (results arrive as `slice` events). Because the engine queue is
  serial, a second `call` waits until a running job's call completes.
- **Questions.** The Android core sometimes asks the user (`Host::ask`, e.g. "save
  the current project?"). Round 2 has no ask API: the core answers with the dialog's
  default (No / Cancel / OK) and reports the question as an `ask` event (see
  events.md). The flow below avoids every question (`skip_confirm`, one file per
  import).
- Plate and object indices are 0-based. Paths are local sandbox paths.

## The round-2 flow

### 1. Init
`+[OCCore engineWithResources:data:language:error:]` runs `Core::init`: sets the
resources and data dirs, installs the bundled system vendors (Custom, Qidi,
OrcaFilamentLibrary) into `data/system/` when missing or older, loads
`OrcaSlicer.conf` from `data/` if present, loads all presets.

| Command | Args | Result |
|---|---|---|
| `core.info` **(iOS)** | `{}` | `{version: "2.5.0-dev", first_run: bool, error: "" , init_ms: n, build_time: "2026-11-12T21:30:00Z"}` (build_time, round 5b: when the core library was built, UTC): what `Core::init` returned (error = a preset load error, empty when fine) |
| `app.appearance` **(iOS)** | `{dark: bool}` | null. The system's appearance (upstream's `dark_color_mode`): colours of the 3D view and of the core's own pages; event `redraw` when it changed. Sent after `core.info` and on every change |

### 2. Presets
| Command | Args | Result |
|---|---|---|
| `presets.list` | `{type: "printer"\|"filament"\|"print", all?: bool}` | `{result: [preset]}`; `all` adds incompatible presets. `preset` = `{name, label, alias, system, default, user, project, bundle, compatible, visible, dirty, inherits, selected, vendor?, printer_model? (printer), filament_type?, color?, filament_vendor? (filament)}` |
| `presets.combo` | `{type: "printer"\|"filament"\|"print", slot?: int}` (slot: filament slot, default 0) | 2.5.1 PlaterPresetComboBox::update (PresetComboBoxes.cpp 1173-1510), T29: `{result: {type, slot?, selected, tooltip, groups: [{key, title, items: [{name, label, submenu, disabled, printer_models, tooltip, selected, bundle_id?}]}]}}`. Groups in order, empty ones left out: `Project-inside presets`, `User presets`, `Bundle presets`, `System presets`, `Unsupported presets` (only with Preferences `show_unsupported_presets`; rows `disabled`, " template" presets skipped). `submenu` is the row's sub-menu ("" = top level): filament User rows by Preferences `group_filament_presets` ("0" "Custom ", "1" none, "2" filament type, "3" vendor; "Unspecified" when blank), Bundle rows by bundle name (`bundle_id` set), System filament rows by vendor ("Bambu Lab" shown as "Bambu"), Project rows "Project ", Unsupported "Unsupported ". System filaments sort as 2.5.1 (filament_orders, vendors "", Bambu, Generic, types PLA, PETG, ABS, TPU, then name); printer System rows are printer models, once each (`name` = model, "*" prefix when the selected one is edited), `printer_models` true. `name` selects (`presets.select`), `label` is shown, `tooltip` = preset description; top-level `tooltip` = 2.5.1 get_tooltip (name + filament notes, 200 chars). Empty `groups` for a filament slot past the list or SLA. Not ported: the AMS flag. |
| `presets.state` | `{}` | the sidebar state: `{printer: {name, label, ..., variants: [{name, variant, selected}]}, print: preset, filament: preset, filaments: [{mixed, name, label, color, type, compatible}], filament_area, technology: "FFF"\|"SLA", extruders: n, bbl: bool}` |
| `presets.select` | `{type, name, slot?: n, force?: bool, tab?: bool}` | `presets.state` result. Selecting a printer re-selects compatible print and filament presets the way the desktop does. `slot` (filament only) sets that extruder's filament. A printer chosen in the sidebar sends the event `shared_profiles` (events.md, T29 (d)) when Preferences "Show shared profiles notification" is on; pass `tab: true` from the settings Tab's combo (2.5.1 Tab::select_preset sends none). |

Use `print`, not `process`, for process presets (upstream's `Preset::TYPE_PRINT`).

### 3. Project, import, arrange, selection
| Command | Args | Result |
|---|---|---|
| `project.new` | `{skip_confirm?: true, check_presets?: Bool, saved?: Bool}` | `project.state` (with `canceled: true` if a question was declined: pass `skip_confirm`; T23: modified presets ask `unsaved_presets`, see "T23") |
| `project.load` *(job)* | `{paths: [path, ...], new_project?: bool}` | `project.state`. STL / OBJ / 3MF / STEP (STEP: later round). A 3MF project with `new_project: true` replaces the project. Progress: `progress` events. |
| `arrange` *(job)* | `{plate?: n}`: with `plate`, that plate only (2.5.1 PREPARE_STATE_MENU, the plate icon / ⇧A); without, every plate (the toolbar, A, the Arrange options popup's Arrange button) | `project.state`. Progress: `progress` events "Arranging …". Uses the Arrange options (T30). |
| `orient` *(job)* | `{plate?: n}` | `project.state` |
| `project.state` | `{}` | `{objects: [object], object_info, plates: [{name, locked, count, outside, sliced, wipe_tower: [x, y], origin: [x, y]}], current_plate, selection: [{obj, inst, vol}], can_undo, can_redo, undo_name, redo_name, project, dirty, only_gcode}`. `object` = `{name, volumes: [...], instances: [{plate, outside, printable, offset: [x,y,z]}], printable, size: [x,y,z], facets, volume, ...}` |
| `selection.set` | `{items: [{obj, inst?: -1, vol?: -1}], add?: bool}` | `project.state` (also sent as a `project` event). `inst`/`vol` -1 = the whole object/instance. `add` toggles items. |
| `selection.all` | `{all_plates?: bool}` | `project.state` |
| `selection.delete` | `{snapshot?}` | `project.state` (deletes the selected objects, instances or parts; one undo step, named `snapshot`, default "Delete Selected") |
| `clipboard.copy` (T52) | `{}` | `{can_paste}`. 2.5.1 Plater::copy_selection_to_clipboard (Edit > Copy, Cmd+C, the list's Cmd+C): nothing selected does nothing; with Settings / Layers / range rows selected in the object list the list's clipboard takes them (as `list.key`), otherwise the 3D view's clipboard takes the selection (objects, instances, or parts of one object) and the list's clipboard is emptied. No undo step. |
| `clipboard.cut` (T52) | `{}` | `project.state`. Plater::cut_selection_to_clipboard: one undo step "Cut Selected Objects"; list rows are only copied, a 3D selection is copied and deleted. Nothing selected: no step (2.5.1 takes an empty one). |
| `clipboard.paste` (T52) | `{}` | `project.state`. Plater::paste_from_clipboard, when `can_paste`: one undo step "Paste From Clipboard"; the list's clipboard first (settings onto the selected rows, ranges into the selected object), else the 3D view's: objects go to the nearest empty cells of the current plate and become the selection; parts go into the one selected instance's object (from another object: beside its bounding box, the relative layout kept; from the same object: in place) and become the selection. |
| `clipboard.can_paste` (T52) | `{}` | `bool` (Edit > Paste enabled). Plater::can_paste_from_clipboard: a clipboard holds something and, when the 3D clipboard does, its mode fits the selection: copied parts need one selected instance, copied objects need objects or instances selected (not parts). |
| `selection.to_plate` **(iOS, round 5b)** | `{plate: n}` | `project.state`. Moves the selected instances onto plate n, at the same spot relative to its origin (from the plate each is on, or the current plate when outside), in one "Move Object" undo step. Errors: `OCErrorUsage` for a bad plate or nothing selected |
| `objects.delete_all` | `{}` | `project.state` |
| `project.undo` / `project.redo` | `{}` | `project.state` |
| `project.mark_dirty` | `{}` | `project.state`: the project counts as unsaved again (`project.save` wrote the working copy, but the app could not put it into the user's folder) |
| `plate.select` | `{plate: n}` | `project.state` |

### 4. Slice
| Command | Args | Result |
|---|---|---|
| `slice.start` | `{plate?: n}` (default: the current plate; -1: all plates) | `{result: true}` when started, `{result: false}` when a slice is already running. **Returns at once.** Progress, warnings, errors and the result arrive as `slice` events, then one `slice_finished` event. |
| `slice.cancel` | `{}` | `{result: true}`. Also a **pure** command: `pure("slice.cancel")` cancels without waiting for the engine queue. The `slice` event with `state: "canceled"` follows (round 1: 8–15 ms in the Simulator). |
| `slice.gcode_name` | `{plate?: n}` | `{result: "name.gcode"}`: the desktop's file name (`filename_format`) |

A slicing error (nothing to slice, validation such as "Layer height cannot exceed
nozzle diameter.", a `SlicingError` thrown mid-slice) arrives as a `slice` event with
`state: "error"` or `"empty"`, never as a crash and never as a `call` error.

### 5. Preview
After a slice the preview loads the plate's result (libvgcode).
| Command / method | Args | Result |
|---|---|---|
| `preview.info` **(iOS)** | `{plate?: n}` | the same payload as the `preview` event: `{loaded, plate, layers: [z...], layer_range: [lo, hi], view_range, full_range, view_type, roles, options, tool_colors, used_extruders, time, travel_time, layer_times, legend, belt, ...}` (`belt`: null, or `{designed: bool}` when the print is a belt printer's: true = standing on the bed as designed with the layers' designed heights, false = the raw G-code). Loads the result if needed. `{loaded: false}` when the plate is not sliced. Round 5b: a change that makes the slice stale (Delete, a setting) drops the shown toolpaths on the next Preview frame, and a stale result is never loaded (the desktop's `reset_gcode_toolpaths`); a tick change (`ticks.change`) leaves the plate not sliced but keeps the loaded toolpaths and layers, as the desktop does. |
| viewport `setPreview:plate:` | | shows the toolpaths of that plate |
| viewport `previewSet:` | `{layer_range: [lo, hi]}`, `{view_type: n}`, `{top_layer_only: bool}`, `{role: n, visible: bool}`, `{option: n, visible: bool}`, `{view_range: [lo, hi]}`, `{belt_raw: bool}` (T65: a belt printer's raw machine-frame G-code instead of the designed view; nothing on other printers; not saved, as 2.5.1) | applied before the next frame; a `preview` event follows |

`time` is the normal-mode estimate in seconds. Filament use and weight come in the
`slice` "done" event (`filament_m`, `weight`) and in `legend`.

### 6. Export
| Command | Args | Result |
|---|---|---|
| `slice.export_gcode` *(job)* | `{plate?: n, path: "/local/dir/name.gcode"}` | `{result: path}`. Copies the sliced plate's G-code to `path`. Error `OCErrorUsage` "The plate is not sliced" otherwise. |

### 7. Save / open a 3MF (stretch)
| Command | Args | Result |
|---|---|---|
| `project.save` *(job)* | `{path: "/local/dir/name.3mf", name?: "…"}` | `project.state` |
| `project.load` | `{paths: ["/…/name.3mf"], new_project: true}` | `project.state` |

## Pure commands
| Command | Notes |
|---|---|
| `slice.cancel` **(iOS)** | see above |
| pure `mixed.blend {colors, weights}` → hex; `mixed.lerp {pairs}` → [hex]; `mixed.curve {curve: [[x, y, m_in\|null, m_out\|null]…], steps 2…2048, first?, second?}` → `{y: [steps + 1], ramp: [steps + 1 hex, with first and second]}`; `mixed.triangle {colors: [3], width, height 8…400}` → `{width, height, pixels: [ARGB, 0 outside]}` | the colours and curve of the mixed filament sheet (T68); `y` and the curve's `y` are material 1's share |

## Viewport (`OCViewport`)
The methods in `OrcaCore.h` map one to one onto the Android core's `Viewport` (`vp*`).
`pickAtX:y:` returns the Android core's pick result plus a `kind` key **(iOS)**:
- object: `{kind: "object", hit: true, obj, inst, vol, plate, point: [x,y,z]}`;
- plate icon: `{kind: "plate", hit: false, plate, plate_icon: "…"}`;
- empty bed area or nothing: `{kind: "plate"|"empty", hit: false, plate}`;
- engine busy with an old scene copy (round 6, 2026-11-26): `{kind: "busy", hit: false}`. A pick never names an object from
  a scene copy older than the model's last change (an undo, a move, a selection change, or such a change still running).
  With the engine lock busy and the copy older, `pickAtX:y:` waits for the lock up to 100 ms (not while a question waits),
  refreshes the copy and answers; still busy then, it answers `busy`. The app does nothing with a `busy` tap (no
  selection change, no deselect) and retries it on a later frame, as it retries a `dragStartAtX:y:` NO. `dragStartAtX:y:`
  waits the same way (NO when still busy); the hover pick never waits (no object hovered while busy with an old copy).

Use the pick result with `selection.set` (`items: [{obj}]`) to select, or an empty
`items` list to clear the selection.

## Also available (lifted, not part of the round-2 flow)
`config.get/set/reset/schema`, `objconfig.*`, `layout.lists` (generated settings
pages), `object.transform/rename/split/...`, `plate.add/duplicate/delete/...`,
`layers.*`, `view.options/set`, `app.get/set`. Their args match the Android port's
`Native.kt` callers. Commands that need excluded parts (Cloud, network, print hosts,
plugins, web dialogs) answer `OCErrorUsage` "unknown command" in round 2.

## Round 3 additions (r3-core, 2026-11-03)
Status markers: **[exists]** is an Android-core command re-enabled or already compiled on iOS; **[ext]** is an existing command with new keys; **[new]** is a new iOS command. Results are JSON objects; errors use the usual mapping (`usage`, `invalidConfig`, `io`, …). Names and shapes are fixed now so r3-app can mock them; r3-core fills them in during round 3.

### Settings data (the generated editor)
| Command | Args | Result |
|---|---|---|
| `settings.layout` **[new]** | `{type: "print"\|"filament"\|"printer"}` | that tab of `OrcaCoreResources/settings_layout.json`: `{pages: [{title, icon, groups: [{title, lines: [{label?, options: [key…]}]}]}]}`, with runtime lists expanded (as `layout.lists`) |
| (layout line fields) | | each line of `settings_layout.json` / `settings.layout` may carry `is_code` (Tab.cpp `opt.is_code`: 20 options, monospace code text) and `edit_gcode: true` (16 options: the line's group has 2.5.1 `edit_custom_gcode` and the option `is_code`; OptionsGroup.cpp:124 draws the Edit button that opens the G-code editor, EditGCodeDialog -> `gcode.placeholders`). Groups with it carry `edit_custom_gcode: true`. `filename_format`, `post_process`, `small_area_infill_flow_compensation_model`, `adaptive_pressure_advance_model` are `is_code` without the editor. The editor's placeholder tree lists Print, Filament and Printer settings for every key (2.5.1 add_presets_placeholders). |
| `webdialog.open` **[new]** | `{name: "preset_bundle"\|"export_preset_bundle"\|"flushing"}` | `{name, url, title, script}`: the 2.5.1 web dialog (PresetBundleDialog: title "Preset Bundle", page `web/dialog/PresetBundleDialog/index.html` in `OrcaCoreResources`, file URL). The app loads `url` in a web view, runs `script` after load, sends each `window.wx.postMessage` payload to `webdialog.message {name, message}` and runs the returned `scripts`; `open: "export_preset_bundle"` in an answer opens that dialog over it; `closed: true` closes it. `webdialog.close {name}` when the app closes it. `"speed_dial"` (T25): see "Open Speed Dial" below. Not on the iPad: plugins, plugins_config, terminal (no Python plugin host). |
| `config.schema` **[ext]** | `{keys?: [key…]}` (all when omitted) | `{key: {type, label, full_label, tooltip, sidetext, category, mode, min?, max?, enum_values?, enum_labels?, default, nullable, multiline?, height?}}` from `PrintConfigDef`. `type`: `bool`, `int`, `float`, `percent`, `float_or_percent`, `string`, `enum`, `point`, `points`, plus `…s` for per-extruder vectors |
| `config.get` **[exists]** | `{type}` | `{preset, values: {key: value}, enabled: {key[#i]: bool}, visible: {…}, labels: {…}, **reasons**: {key[#i]: text}, dirty, is_default, is_system, is_user, has_parent, parent, sys_diff, mode, extruders, pages_hidden}`. `reasons` is new in 2.5.0: why a field is off, shown as its footnote or popover. `pages_hidden` (T17): page titles of `settings.layout` the tab leaves out of its page list, as 2.5.1 TabPrinter::build_unregular_pages: `["Motion ability"]` for a printer whose `gcode_flavor` is not marlin, marlin2, klipper, reprapfirmware or repetier; `[]` otherwise and for print / filament. `override_enabled` (T17, filament): `{key: bool}` for each line of the Filament "Setting Overrides" page (`settings.layout` lines with `override: true`): whether its check box is enabled, 2.5.1 TabFilament::update_filament_overrides_page. Retraction and toolchange keys: false unless `filament_retraction_length` is nil (the printer's) or above 0, and then `reasons[key]` = "Set the filament retraction length above zero, or use the printer's value, to edit this setting." (the length's own box is always true); ironing keys always true. The box is ticked when `override_enabled[key]` and the value is not nil; `enabled[key]` = ticked (an unticked field is off with no reason). `filament_long_retractions_when_cut` is hidden (`visible` false, reason "The printer profile must allow filament overrides for long retraction when cutting.") unless the printer's `enable_long_retraction_when_cut` is 2; `filament_retraction_distances_when_cut` also needs the filament's `filament_long_retractions_when_cut` on (reason "Allow long retraction when cutting in the printer profile and enable it in the filament profile to use this setting."). An unticked ironing field shows the print preset's `ironing_*` value `hidden` (T48): `{key[#i]: text}` for each line 2.5.1 hides now: "Hidden: <reason>", or "Hidden by the current configuration."; the search lists those options and says why. `enums` / `enum_labels` (T48): `{key: [value…]}` / `{key: [label…]}` for the lists that depend on the configuration (printer `input_shaping_type` by firmware and `imex_tool_layout` for a one-gantry printer; print `support_style`, `brim_type`, `wipe_tower_wall_type`), used instead of the schema's. `visible.imex_modes` (T48, printer): whether the IDEX Modes editor is shown (`imex.state`). |
| `gcode.placeholders` **[exists, T17]** | `{key, tabs?}`: `key` = the G-code option being edited (e.g. `machine_start_gcode`); `tabs` optional, leave it out | 2.5.1 EditGCodeDialog::init_params_list compiled from upstream: `{tree, title, label_top, search, select, add_tip, presets}`. `tree` = the root rows in order: a group is `{text, icon, expand, children: [row]}`, a placeholder is `{text, icon, key}` (`text` = `key`, `key[]` for a vector, `key[current_extruder]` for a filament vector; `icon` = `custom-gcode_single` / `custom-gcode_vector` / `custom-gcode_vector-index`). Roots: "[Global] Slicing State" (subgroups "Read Only", "Read Write"), "Slicing State", "Print Statistics", "Objects Info", "Dimensions", "Temperatures", "Timestamps", "Specific for <key>" (only when the option has its own placeholders; `expand: true`), "Presets" (subgroups "Print settings", "Filament settings", "Printer settings", each with one subgroup per settings page of `settings.layout`, page icon, minus `config.get` `pages_hidden`; keys 2.5.1 registers with an index (the Extruder page, the Motion ability limits) are listed on the tab's group itself, as upstream). Insert a placeholder as `{key}` text; `title` = "Edit Custom G-code (<key>)"; the other strings are the dialog's labels. Without `tabs` the core uses its own 2.5.1 pages |
| `gcode.describe` **[exists, T17]** | `{key, category}`: `category` = the `text` of the row's root group | EditGCodeDialog::selection_changed: `{label, description}`: label "Full label > Label\n(type)" (type float, integer, string, percent, float or percent, point, bool, enum, `[]` for vectors), description = the tooltip wrapped at 120 columns; under "Presets" the option's own definition wins |
| `config.set` **[exists]** | `{type, key, value, index?}` (value as the desktop field's text) | the `config.get` result after `ConfigManipulation` runs, so enables and reasons update at once; `invalidConfig` on a bad value |
| `config.reset` **[exists]** | `{type, key}` | as `config.get` (back to the parent or system value) |
| `objconfig.get/set/reset` **[exists, D60]** | `{obj, vol?, range?, key?, value?, index?, all?, checks?}` | an item's process settings, as the desktop's Objects tab (2.5.4 TabPrintModel): `{values, enabled, visible, reasons, sys_diff, overrides}` and, as `config.get`, `labels`, `enums` (T47). `values` = the process preset with the object's own values, for a part or range with its own on top; an object has the object and region options, a part the region options, a height range those and `layer_height`. `sys_diff` = the item's own options; a per-nozzle option comes as `key#i` for each nozzle it sets, `overrides` always lists plain keys. `set`: `index` = one nozzle of a per-nozzle option; the desktop's corrections run after it (`ConfigManipulation`, the printer's layer height limits) and may ask a question, `checks: false` leaves them out (the object table). `reset`: `key` (`key#i` for one nozzle), or `all: true` with `key: ""`. **Several items [D61]**: `items: [{obj, vol?, range?}, …]` instead of the single item, all of one kind (parts and height ranges of one object, else an error), as TabPrintModel with several configs: `set` and `reset` go to every one of them in one undo step, `sys_diff`/`overrides` are what any of them has, `items` their count, and `mixed` lists the options (`key`, or `key#i` for one nozzle) they do not all print with the same value of. A mixed option's `values` entry is that of the last item that differs from the preset (or `apply_null_fff_config`'s neutral value): `visible`/`enabled` follow it, the UI draws it blank. `values` then holds the parent's value for a mixed option, or the one `apply_null_fff_config` gives it (Enable support on, …) so that the options depending on it stay enabled |
| `imex.state` **[new, T48]** | | the Modes editor of the printer's Multimaterial page (2.5.1 IMEXModesCtrl): `{cols, rows: [{primary, name, gcode, tiles: [{label, bg, fg, enabled}], suggestions, reset}], legend: [{label, color, hint}], strings}`. Row 0 is Primary (no name field, not removable). `reset`: `"undo"` when the mode differs from the saved preset's, else `"dot"`, `""` for a mode the saved preset lacks. |
| `imex.edit` **[new, T48]** | `{what, row?, tile?, value?}`: `what` = `add`, `remove`, `tile` (the next role), `name`, `name_commit` (the focus left the field: an empty or used name is corrected), `gcode`, `reset` | `imex.state` plus `config` (the printer's `config.get`). Removing a mode sets the plates that use it back to Primary. |
| `app.get` / `app.set` **[exists]** | `{key}` / `{key, value}` | an app setting (AppConfig) as text; T48 uses `imex_pre_slice_warnings` ("Pre-slice warnings") |
| `presets.save` **[exists]** | `{type, name, detach?}` | save or save-as in the desktop's user-preset format (`user/<id>/<type>/<name>.json`): `presets.state` |
| `presets.discard` / `presets.state` **[exists]** | | dirty flags per type are in `presets.state` |
| `presets.delete_ask` **[new, T39]** | `{type}` | the settings tab's Delete button: 2.5.1 Tab::delete_preset compiled from Tab.cpp (the refusal "Presets inherited by other presets cannot be deleted!", a custom printer's attached-presets question, the Yes/No "Are you sure you want to delete the selected preset?") as `message` questions; Yes runs `presets.delete`. `presets.state`. `config.get` carries `can_overwrite` (Tab::update_btns_enabling shows Delete) and `project` (SavePresetDialog's initial "Preset Inside Project"); `presets.save` takes `to_project` |

### Vendors, printer models and nozzles (the desktop's printer selection)
| Command | Args | Result |
|---|---|---|
| `vendors.list` **[new]** | `{}` | `{vendors: [{id, name, installed, enabled, models}]}`: every vendor in `OrcaCoreResources/profiles` (72 for v2.5.0-rc). `enabled` means at least one model is enabled, as in the app config's `vendors` section |
| `vendors.models` **[new]** | `{vendor}` | `{models: [{id, name, family, technology, bed_texture?, thumbnail?, nozzles: [{diameter: "0.4", enabled}]}]}` |
| `vendors.set_enabled` **[new]** | `{vendor, model, nozzle?, enabled}` | `vendors.models` of that vendor. Staged like the desktop's wizard pages; nothing is installed until `vendors.apply` |
| `vendors.apply` **[new]** | `{}` | installs or removes vendor bundles and reloads presets as the wizard's Finish does: `presets.state`. Then `presets.list {type:"printer"}` shows the enabled models' system printers |

### Physical printers and host types
| Command | Args | Result |
|---|---|---|
| `printhost.types` **[new]** | `{}` | `{types: [{id, label, fields: [key…], bonjour?: "_octoprint._tcp", can_start_print, can_groups, can_storage}]}` for the 16 upstream types: Moonraker (Klipper), OctoPrint, PrusaLink, PrusaConnect, Duet, Repetier, AstroBox, FlashAir, MKS, ESP3D, CrealityPrint, ElegooLink, Flashforge, Obico, SimplyPrint, UltiMaker |
| `printhost.dialog` **[exists]** | `{printer?}` (new or edit) | the dialog state: fields (`print_host_type`, `print_host`, `printhost_apikey`, `printhost_cafile`, `printhost_user`, `printhost_password`, `printhost_port`, …) with `visible` / `enabled` / `label` / `tooltip` as upstream's `PhysicalPrinterDialog::update` sets them, plus the preset list |
| `printhost.set` **[exists]** | `{key, value}` | the dialog state |
| `printhost.test` **[exists]** | `{}` | `{ok, message}` from upstream `PrintHost::test` (also a `printhost_test` event) |
| `printhost.generate_creds` **[new, T15]** | `{}` | `{started: true}`; the answer comes as a `printhost_creds` event. The dialog's "Generate API Key" button (`buttons.generate_creds`, shown for UltiMaker), as 2.5.1: `PrintHost::test` with the message `generate_auth_creds` (UltiMaker: POST `api/v1/auth/request`). The id and key the printer answers are shown in the event's `created.message` ("Username: … Password: …"), not filled into the dialog (2.5.1 fills nothing in); the user authorizes on the printer, types them into `printhost_user` / `printhost_password` and runs Test. A `physical_printer` event follows (`update()`). Error "Could not get a valid Printer Host reference" when the dialog's host type has no client |
| `printhost.logout` **[exists, T45]** | `{}` | The dialog's "Log Out" button (`buttons.logout`, shown while the host `is_logged_in()`: SimplyPrint with a stored sign-in, 3DPrinterOS), as 2.5.1: the `message` question "Are you sure to log out?" (Yes/No); Yes runs the host's `log_out` (SimplyPrint removes `simplyprint_oauth.json`) and `update()`, so the button hides. Answers the dialog state. Error "Could not get a valid Printer Host reference" when the type has no client |
| `printhost.refresh` **[exists, T45]** | `{}` | The "Refresh ..." button next to `printhost_port` (`buttons.port_browse`; Repetier, Obico), 2.5.1 `update_printers`: the host's printer list becomes the field's `options` (Repetier: the `slug`s of `printer/list`) and the field is enabled; a host that fails gives an empty, disabled list; a `HostNetworkError` (bad answer) also asks the `message` "Connection to printers connected via the print host failed." + the error. Answers the dialog state |
| `printhost.browse` **[exists, T45]** | `{}` | The "Browse ..." button (`buttons.browse`, shown when the type `has_auto_discovery`: OctoPrint, AstroBox, CrealityPrint, Flashforge). Flashforge (2.5.1 `discover_printers` + "Select a Flashforge printer"): `{title: "Discovered Printers", prompt, printers: [{columns: ["name (ip) [serial]"], host, serial}], done: true}`; a discovery error fails with its message. Others (2.5.1 `BonjourDialog`, service "octoprint"): `{title: "Network lookup", columns: ["Address", "Hostname", "Service name", "OctoPrint version" (FFF)], searching, finished}` at once; the replies come as the `printhost_browse` event `{printers: [{host, columns}], done: true}`. CrealityPrint (T45 part 2; 2.5.1 `CrealityDiscoveryDialog` over `CrealityHostDiscovery::scan(probe_info = true)`: an mDNS meta-query for `_Creality-<MAC>._udp` services, then `GET http://<ip>/info` for the model): answers at once `{kind: "creality", title: "Detect Creality K-series printer", columns: ["Model", "Hostname", "IP"], status: "Scanning the LAN for K-series printers... this takes a few seconds.", idle: "Click Scan to look for K-series printers on your network.", scan: "Scan", ok: "Use Selected", cancel: "Cancel"}` (the first three buttons, left to right: Scan, Use Selected, Cancel); the scan runs on a core thread (2.5.1: 5 s listen + up to 4 s per host) and its result comes as the `printhost_browse` event `{kind: "creality", printers: [{host: "http://<ip>", columns: [model, hostname, ip]}], status, selected, done: true}`: model = the CFS table name (`K2 Plus`, `K1 Max`...), else `(unknown K-series)` for a CFS model without a name, else `Creality`; hostname `K2-<last 4 hex of the service suffix>`; one row per IP; `status` = "Found %zu Creality printer(s). Select ... and click Use Selected." with `selected: 0`, or "No K-series printers found. Make sure the printer is on the same network and not blocked by Wi-Fi client isolation, then click Scan again." with `selected: -1`. Use Selected stays disabled until a row is selected; Use Selected or a double tap = `printhost.pick {host}` (sets `print_host` to `http://<ip>`), Scan = `printhost.browse` again, Cancel changes nothing. iOS: the raw mDNS socket (vendored mjansson/mdns, like Bonjour) needs the Local Network permission and probably the multicast entitlement on a device (not verified). Tests never scan: `orcacore_tests` links its own `cxnet::syncDiscoveryService` instead of the `orcacore_mdns` library |
| `printhost.pick` **[exists, T45]** | `{host, serial?}` | The user's row from Browse: sets `print_host` (and Flashforge's `flashforge_serial_number` from `serial`) in the dialog and the printer config, then `update_printhost_buttons` (Test enabled once `print_host` is set), as 2.5.1's `set_value` + `field_changed`. Answers the dialog state; the slice stays valid |
| `printhost.ok` / `printhost.close` **[exists]** | | saves or cancels the physical printer: `presets.state` |
| `printers.physical` **[new]** | `{}` | `{printers: [{name, host_type, host, presets: [name], selected, preset: true}]}` (no keys or passwords). The **first** entry, when present, is the selected printer preset (`selected: true`); see "Printer connections" below |
| `printers.physical_delete` **[new]** | `{name}` | `printers.physical`. Clears the **selected** printer preset's connection; errors for another preset, a preset without a connection, or a system / default / bundle preset |

### Sending and device status
| Command | Args | Result |
|---|---|---|
| `printhost.send_prepare` **[exists]** | `{plate?}` | `{started: true}` at once (CrealityPrint adds `reading: "Reading the printer's filament slots..."`: show it in the dialog until the event comes, 2.5.1 status label) (null with no objects or no host; error "The plate is not sliced"). The host queries run in a thread (2.5.1 Plater::send_gcode_legacy up to PrintHostSendDialog::init); the dialog's data comes as event `printhost_send` (events.md). The core keeps the dialog's `valid_suffix` (text from the last '.' of recent folder + default name) for the next `printhost.send`. |
| `printhost.send` **[exists]** | `{plate?, filename, group?, storage?, storage_name?, switch?, action: "upload"\|"print", ...extras answers}` | The dialog's OK (2.5.1 PrintHostSendDialog::EndModal + send_gcode_legacy). In 2.5.1 order: (1) suffix check: when `filename` does not end with the stored `valid_suffix` (case ignored) the core asks a `message` question, caption "OrcaSlicer", text 'Upload filename doesn't end with "<suffix>". Do you wish to continue?', buttons Yes (5103) / No (5104); No answers `{cancelled: true, keep_open: true}`: keep the send dialog open, nothing saved or queued. (2) vendor checks (Flashforge, Set B) the same way with caption "Error". (3) PrusaConnect with action "print": `message` question, caption "Upload and Print", text "Is the printer ready? Is the print sheet in place, empty and clean?", OK (5100) / Cancel (5101); Cancel answers `{cancelled: true}`: close the dialog, nothing queued (recent folder/group/storage are saved, as 2.5.1 saves them on the dialog's OK). Otherwise the job is queued and the reply is `{status: "Scheduling upload to `<host>`. See Window -> Print Host Upload Queue"}`; progress comes as `upload_queue` events. A queued send clears the stored suffix. |
| `upload.jobs` / `upload.cancel` **[exists]** | `{}` / `{id}` | the queue: `[{id, number, host, file, size, status, state: "queued"\|"progress"\|"completed"\|"error"\|"cancelled", progress, error, message, can_cancel, can_show_error, notification: {text, bar, cancel, cancel_tip}}]` (T20, 2.5.1 PrintHostQueueDialog): `number` = the ID column ("1" up), `status` = the Status column ("Queued", "Uploading", "Completed", "Error", "Canceled"), `size` "0.02MB" or "unknown", `file` = Filename, `message` = the Message column (the error text of a failed job, else ""), `error` the same text, `can_cancel` = "Cancel selected" enabled (queued or uploading), `can_show_error` = "Show error message" enabled (error); `notification` = the job's upload notification: `text` "file -> host", `bar` "42% - 0.01 of 0.02MB uploaded" / "COMPLETED" / "ERROR" / "CANCELED", `cancel` = its cancel button shows, `cancel_tip` "Cancel upload". `upload.cancel` -> `{result}`: false (nothing done) unless `can_cancel`, as the dialog button and the notification button |
| `upload.dialog` (T20) | `{}` | the Print host upload queue dialog (Window menu, shortcut `print_host_queue` ⌘J): `{title: "Print host upload queue", columns: ["ID", "Progress", "Status", "Host", "Size", "Filename", "Message"], buttons: {cancel: "Cancel selected", show_error: "Show error message", close: "Close"}, error_title, error_heading, jobs}` (`jobs` as `upload.jobs`); "Show error message" shows the row's `message` in an alert titled `error_title` with `error_heading` (2.5.1 ErrorDialog) |
| `device.state` **[exists]** | `{reload?}` | `{url, apikey, page, actions: [{key, label}], jobs, default, selected, remembered, no_url}`. T27: `url` = the page of the Device tab (`PrintHost::get_print_host_webui`: http or a file URL; empty = no connection), kept until the connection changes, `reload: true` asks the host again; `page` = `{host_type, bbl_tab (2.5.1 shows its native Bambu monitor instead), dev_tools, messages (send the page's `window.wx` messages to `device.page_message`), print_host (the preset's address: the API key also goes to a page on this machine's other port), no_connection: {title, message}}`. `actions` = the print button's dropdown for a third-party printer (2.5.1 `MainFrame::available_print_actions`): `send_gcode` "Print", `export_sliced_file` "Export plate sliced file" (only with `use_3mf`), `export_gcode` "Export G-code file". T25: `default` = `set_print_button_to_default`'s action (`send_gcode` once the printer has a host URL, else `export_sliced_file` with `use_3mf`, else `export_gcode`); `selected` = what the button shows: the remembered action when the preference "Remember last print action" (`remember_print_action`, Preferences) is on and the printer offers it (`remembered: true`), else `default`. Re-read after a printer change or a `prefs.set` of `remember_print_action` |
| `device.page_message` (T27) | `{message}` | A `window.wx.postMessage` text of the printer's page (2.5.1 `PrinterWebViewHandler`, Elegoo only): `{scripts: [js], pick?}`. Run `scripts` in the page. `pick` = `{id, method, title, filter}` (the page's `open_file_dialog`): show a file picker, then `device.page_picked`. An upload runs on its own thread and answers through the `device_page` event; only files picked this way are accepted. Outside links come as `open_url` |
| `device.page_picked` (T27) | `{id, method, path?}` | The file picker's answer (no `path` = canceled): `{scripts: [js]}` |
| `print_action.select` (T25) | `{key}` | A pick in the print button's dropdown (2.5.1 `MainFrame::select_print_action`): `{selected, label, stored}`. With `remember_print_action` on, the core stores it (`last_print_action`, saved at once) and `device.state` `selected` returns it on the next launch (`stored: true`). A key the printer does not offer fails (`usage`) |
| `file.wildcards` (T25) | `{type?}` | The file types of the desktop's file dialogs (2.5.1 `GUI_App.cpp` `file_wildcards_by_type`, macOS table): `{type, title, extensions: [".drc", ...]}`; no `type` = `{types: [...]}` for all. Types: `step`, `stl`, `obj`, `amf`, `3mf`, `gcode_3mf`, `gcode`, `model` (Import / Open: "Supported files" .3mf .stl .oltp .stp .step .svg .amf .obj .gltf .glb .fbx .usd .usda .usdc .usdz .abc .ply .drc), `zip`, `project`, `gallery`, `ini`, `svg`, `tex`, `sl1`, `drc`. The app's import picker offers `model`'s extensions (Import DRC) |
| `device.status` **[new]** | `{async?}` | With `async: true` the engine does not wait for the printer: `{id, pending: true, host_type}` at once, the result as the event `device_status` (the app ignores an older `id`). The selected printer preset's connection (its edited config). `{online, state?: "idle"\|"printing"\|"paused"\|"error", progress?, file?, message}`. Every type answers `online` / `message` (`PrintHost::test`); types with a status API (Moonraker, OctoPrint, PrusaLink, Duet) add `state`, `progress` and `file` |

### Projects, shapes, wipe tower, bed exclusion
| Command | Args | Result |
|---|---|---|
| `project.load` **[exists]** | `{paths: [path], new_project?, recent?: path, add_file?: bool, recents?: [path]}` | `project.state`; a `.3mf` opens as a project with its plates and settings. `recent` (T21): the path the recent list records instead of `paths[0]` (the user's document when the app opens a working copy); not used when a backup is restored ; `add_file` (T29, 2.5.1 Plater::add_file = File > Import, not a drop): with Preferences `recent_models` "true" ("Add STL/STEP files to recent files list") each model file (not a .3mf) goes to the recent list after a load that added objects, in order, as `recents[i]` (the user's document for the app's working copy; `recent` with one path) or else the path itself; `dropped` (T29 (c), a drop on the canvas): as `add_file` for the load behaviour below. **Load behaviour (T29 (c), Preferences "Load behavior" `project_load_behaviour`, 2.5.1 Plater.cpp 18930-18995):** with `new_project` and one `.3mf` (Open Project, a recent project; not a backup restore), after the save question: `load_geometry_only` loads the geometry without settings, `always_ask` asks `project_drop` (events.md; Cancel -> `canceled: true`, the open project stays); with `add_file` or `dropped`, the first `.3mf` goes through 2.5.1 open_3mf_file: `ask_when_relevant` with objects on the plate (or `always_ask`) asks `project_drop`, Open as project -> a new project with everything (the save question first, no second question), Import geometry only -> its objects join the plate without settings (undo "Import Object"), Cancel -> nothing (`canceled: true` when it was the only file); the other files then load as geometry. `load_all` (and `ask_when_relevant` on an empty plate) open the project. After an answered `project_drop` the reply has `select_tab: "prepare"` (2.5.1 selects the Prepare tab) |
| `project.save` **[exists]** | `{path, name?, recent?: path}` | `{path}`: a 3MF with plate thumbnails (Metal offscreen, round 3). `recent` (T21): the path the recent list records instead of `path`, with no exists check (the app copies the 3MF there right after; until then Home shows "File is missing") |
| `project.export_sliced` **[exists]** | `{path, plate?}` | a sliced 3MF (`.gcode.3mf`) |
| `object.add_shape` **[ext]** | `{shape: "Cube"\|"Cylinder"\|"Sphere"\|"Cone"\|"Disc"\|"Torus"\|"Slab", size?: [mm…], save_as_default?: bool, dont_show_again?: bool, interactive?: bool}` | `project.state`. T29 (2.5.1 GUI_ObjectList.cpp 2513-2612, primitive size dialog): `size` is the dialog's answer, one value per `object.shape_size` field in order (all > 0, else an error with the dialog's text and nothing added); `save_as_default` stores it (app config `[primitive_size] <Shape> = "v1 v2…"`), `dont_show_again` sets `enable_primitive_size_dialog` false. Without `size`: the saved size, else the default (`interactive: false` = always the default, as the calibration plater). Meshes are 2.5.1's (facet step from the radius: within 0.002 mm, 16-720 segments). The menu's `add:<type>:<shape>` (`menu.run`) takes the same keys |
| `object.shape_size` **[new]** | `{shape}` | T29: PrimitiveSizeDialog for the shape: `{dialog: bool (enable_primitive_size_dialog and the shape has fields; Slab never), title, fields: [{label, value, text}] (saved size applied; text = double_to_string(value, 2)), uniform: bool (2+ fields: the "Uniform scale" box, scaling the others by the ratio of the edited one), unit: "mm", texts: {uniform, uniform_tooltip, save_as_default, save_as_default_tooltip, dont_show_again, dont_show_again_tooltip, not_positive, invalid}}`. With `dialog` true the app asks, then sends `object.add_shape` / `menu.run add:…` with `size` and the boxes; Cancel adds nothing. With `dialog` false it adds without `size` |
| `wipe_tower.move` **[exists]** | `{plate, x, y}` | `project.state`; a `wipe_tower_relocated` event when the core had to move it |
| `bed.exclude` **[new]** | `{plate?}` | `{areas: [[[x, y]…]…], volumes: [{min: [x, y, z], max: [x, y, z], extruder?}], mode}` in plate coordinates (`bed_exclude_area`, `bed_exclude_volumes`, `extruder_bed_exclude_volumes`, `bed_exclude_volume_mode`); the renderer also draws them |

**Cancel timing (round 3):** `slice.cancel` is a pure call and acts at once; `slice.start` is queued on the engine thread. A cancel sent before the `slice_started` event can arrive before the slice begins, and a short slice then ends `done`. Enable Cancel after `slice_started`. `config.schema` already carries `min`, `max`, `enum_values`, `enum_labels`, `default`, `nullable`, `readonly` (ConfigOptionDef::readonly: in 2.5.1 only `start_end_points`, a develop-mode option; Field disables it), `gui_type` and `ratio_over`; the `keys` filter is not implemented (it returns all options).

**Printer connections (fix part 2, 2026-11-09; replaces the 2026-11-04 note):** desktop 2.5.0-rc has **no list of saved printers**. A connection is the `print_host` and related keys of the **selected printer preset**, read from its edited config; the desktop's send button, Device tab, send and device status all read it there. The connection dialog's OK saves the printer preset (`presets.save`); on a system preset it saves `<name> - Copy` and selects it. Connections sync through Orca Cloud as part of the preset.
- `printers.physical`:
  - **First entry:** the selected printer preset, when its edited config has a non-empty `print_host`. A vendor default host counts too, as the desktop sends to it.
  - **Then:** the user's other visible printer presets (not system, default, bundle or external) whose saved `print_host` is non-empty **and differs from their parent's saved one** (an unsaved edit of the selected parent doesn't count), with `selected: false`. A host inherited from the vendor profile is a placeholder: 56 profiles ship one.
  - Every entry has `preset: true` and `presets: [name]`. The app shows the entry with `selected: true` as the current printer; when there is none, nothing can be sent.
  - The core no longer reads upstream's `PhysicalPrinterCollection`, which is never loaded upstream; `device.status` doesn't either.
- `printers.physical_delete {name}`:
  - Only for the selected printer preset with a connection in its edited config; it throws a `CommandError` for a system, default or bundle preset (save it as your own preset first).
  - It clears the dialog's connection keys: `print_host`, `print_host_webui`, `printhost_apikey`, `flashforge_serial_number`, `printhost_cafile`, `printhost_user`, `printhost_password` and `printhost_port`.
  - **Only the connection is saved:** the clear is applied to a copy of the saved preset, which is saved, then mirrored into the edited config. Other unsaved edits stay unsaved, and the printer stays dirty in `presets.list`. One `presets` event follows, with the edited config in place.

## Round 4 additions (r4-core, 2026-11-10)
Same markers as round 3: **[exists]** for a lifted command re-enabled on iOS, **[ext]** for an existing command with new keys, **[new]** for a new iOS command.

**Never log** `name`, `account`, `avatar`, URLs with `code=`/`state=`/`token`, or any message passed to `cloud.login_message` or `cloud.login_callback`. The core never returns tokens, emails or account IDs.

### Orca Cloud: account
| Command | Args | Result |
|---|---|---|
| `cloud.state` **[ext]** | `{}` | `{logged_in, stealth, sync, pull_only, local_only, name?, account?, avatar?}`. `name` is the display name, `account` the user's Orca handle and `avatar` an image URL; all three are present only while logged in. No user ID (the Android core returned `user_id`; iOS does not) |
| `cloud.login_start` **[new]** | `{}` | `{url, title}`. Opens a login session; the app shows `url` in a **WKWebView sheet with the `window.wx.postMessage` bridge** (as the desktop's login dialog). `usage` error in stealth mode or when already logged in |
| `cloud.login_message` **[new]** | `{message}` (the string the page posted) | `{scripts: [js], closed}`. Run each script in the page in order; close the sheet when `closed` |
| `cloud.login_callback` **[new]** | `{url}` (the redirect `http://localhost:<port>/callback?code=…&state=…`) | `{ok}`. For when the app catches the third-party redirect itself; the core's loopback handles it the same way when the browser loads it |
| `cloud.login_cancel` **[new]** | `{}` | `cloud.state`. Ends the session, stops the loopback server; a later redirect fails the state check |
| `cloud.logout` **[exists]** | `{}` | `cloud.state`. Upstream `request_user_logout`: the server logout, the stored token removed, back to the default preset folder |
| `cloud.set_stealth` **[new]** | `{enabled}` | `cloud.state`. Preferences ▸ Stealth Mode: no cloud requests while on; turning it on stops the sync. Default off. (Upstream treats an install as stealth until its setup wizard finishes; iOS has no wizard, so the core marks it finished at startup) |

**Sign-in flow:**
1. `cloud.login_start` → open the sheet.
2. Forward each page message to `cloud.login_message`, and run the scripts it returns.
3. A third-party sign-in (Google, GitHub, Apple…) arrives as an `open_url` event with `purpose: "login"`. Open it in an **ASWebAuthenticationSession**. The provider redirects to `http://localhost:41172/callback` (41172–41174), which the core answers. If the app intercepts that URL instead, pass it to `cloud.login_callback`.
4. `cloud_login {closed: true, logged_in}` closes the sheets.
5. Then `cloud_login {ask_sync: true}`: show the desktop's "Do you want to synchronize your personal data from Orca Cloud?" prompt (Process, Filament and Printer presets), and answer with `cloud.set_sync`.

**Known difference from the desktop:** on the first login the desktop asks "Migrate User Presets?" (default Yes): copy the presets of the default folder into the account folder, so the next sync uploads them. The iPad core answers **No** (no ask API, and the first real test is pull-only), so the iPad's own local presets stay in the default folder and reappear after logout. An app-side prompt can come later, once the user OKs pushes.

### Orca Cloud: preset sync
| Command | Args | Result |
|---|---|---|
| `cloud.set_pull_only` **[new]** | `{enabled}` | `cloud.state`. The app's Download only switch, at any time (signed in or not, sync on or off); persisted (`ios_sync_pull_only`); sends `cloud` and `cloud_sync`. Turning it off while the sync runs starts the sync again, so a pull comes before any upload or delete. **Pull-only is ON by default:** a config without the key counts as on |
| `cloud.set_sync` **[new]** | `{enabled, pull_only?: true}` (missing means **true**) | `cloud.state`. The answer to the post-login prompt (app config `sync_user_preset`). `enabled` starts the desktop's sync thread: deletes due, pull, then a push pass every 60 s. `pull_only: true` pulls but **never uploads or deletes**: those passes are skipped and counted (for the first real-account test). `enabled: false` ends a sync at once, also one that is only about to restart: the phase is idle and no request follows the one under way |
| `cloud.sync_pull` **[new]** | `{}` | `cloud.sync_status`. The desktop's **Sync Presets**: restarts the sync (deletes due, pull, reload). `cloud.sync` **[exists]** is the same command |
| `cloud.sync_push` **[new]** | `{}` | `cloud.sync_status`. Push changed user presets on the next tick (≤ 1 s) instead of the 60 s round. Counted as skipped in `pull_only` mode |
| `cloud.sync_status` **[new]** | `{}` | `{logged_in, enabled, pull_only, running, phase: "idle"\|"pulling"\|"pushing"\|"deleting"\|"bundles", last_pull?, last_push? (Unix seconds), pulled, pushed, deleted, skipped_push, skipped_delete, conflicts: [conflict]}`. The counts run from login |
| `cloud.pending_changes` **[new]** | `{}` | `{uploads: [{type: "print"\|"filament"\|"printer", name, new}], deletes: [{name}]}`: what turning pull-only off sends to the account. Both empty when signed out. The app shows the list before it turns Download only off |
| `cloud.conflict` **[ext]** | `{id, action: "pull"\|"force_push"\|"keep"}` (`0`/`1` still work) | `{done}`. `keep` (pull-only) leaves the local preset until the cloud copy gets another version (`ios_sync_keep`). `pull` downloads the cloud copy (labelled **Delete** for code −3: the local preset goes); `force_push` overwrites the cloud copy. **The app shows the confirmation first**: "Force push will overwrite the cloud copy of preset \"%s\" with your local changes. Do you want to continue?", title "Resolve cloud sync conflict". The core does not ask again |

`conflict` = `{id, code, name, text, actions: ["pull"\|"delete", "force_push"]}`; `["pull", "keep"]` for one a pull raised in pull-only mode. `code` is −1 for a newer cloud version, −2 when the name already exists in the cloud, −3 when the preset was deleted from the cloud, and 0 otherwise. `text` is the desktop's message.

**A pull never replaces a local change without asking** (iOS only; the desktop overwrites it). A preset changed here and not uploaded yet stays when the cloud copy is not newer. When the cloud copy is newer, or another cloud preset has its name, the pull holds it back and sends a conflict (code −1 or −2).

**Deletes:**
- A preset deleted in pull-only mode stays deleted: its queued delete keeps the pull from bringing it back.
- A queued delete is dropped, and the preset comes back with a toast, when the cloud copy was changed after the last sync.
- Queued deletes are sent only after this run's pull is merged. A failed pull leaves them queued.

**What writes to the cloud:**
- the push passes: new and changed user presets;
- `force_push`;
- a preset delete: `presets.delete` queues the cloud delete for presets that have a cloud ID;
- `cloud.bundle_unsubscribe`.

Nothing writes in `pull_only` mode: pushes and deletes are skipped (counted in `skipped_push` / `skipped_delete`, sent once pull-only is off), and `cloud.conflict {force_push}` and `cloud.bundle_unsubscribe` fail with `usage`.

### Orca Cloud: subscribed bundles
| Command | Args | Result |
|---|---|---|
| `cloud.bundles` **[new]** | `{}` | `{bundles: [{id, name, version, author, description, updated_time, update_available, not_found, unauthorized, printers: [name], filaments: [name], prints: [name], url}]}`: the subscribed bundles installed (the desktop's Preset Bundles ▸ Subscribed). `url` is the bundle's cloud page, to open in the browser |
| `cloud.bundle_check` **[new]** | `{}` | `cloud.bundles`. Fetches the subscription list now: installs new subscriptions, flags updates, removes unsubscribed bundles (the sync thread also does this every 60 s) |
| `cloud.bundle_update` **[new]** | `{id}` | `cloud.bundles`. Installs the bundle's newer version |
| `cloud.bundle_unsubscribe` **[new]** | `{id}` | `cloud.bundles`. Unsubscribes in the cloud and removes its presets. Fails with `usage` while pull-only is on (it writes to the account) |

### Orca Cloud: endpoints (tests)
| Command | Args | Result |
|---|---|---|
| `cloud.set_endpoints` **[new]** | `{api?, auth?, cloud?, local_only?, reset?}` | `{api, auth, cloud, local_only}`. Sets the AppConfig keys `orca_api_url`, `orca_auth_url` and `orca_cloud_url`, and applies them to the live agent; `reset` restores the defaults; `{}` reads them. With `local_only: true`, every cloud command fails with `usage` unless all three are loopback URLs |

**Tests against a mock cloud:**
- Delete the test app's own Keychain item (service `OrcaSlicer/Auth`) before `init`. Simulator Keychain items survive an uninstall, and a stored token would be refreshed against the default host at startup.
- Then call `cloud.set_endpoints {api, auth, cloud, local_only: true}`.
- To drive a login without the web page:
  1. `cloud.login_start`;
  2. `cloud.login_message {message: "{\"command\":\"get_login_cmd\"}"}`. Its first script carries `pkce: {code_challenge, state, redirect_uri}`;
  3. `cloud.login_message {message: "{\"command\":\"thirdparty_login\",\"data\":{\"url\":\"<mock>/auth/v1/authorize?…\"}}"}` starts the loopback;
  4. GET the mock's authorize URL with `redirect_to=<redirect_uri>`, `code_challenge` and `state`, and follow its redirect to the loopback.

`Scripts/mock-hosts/mock_cloud.py` serves all of this.

### Presets: the iCloud folder copy
| Command | Args | Result |
|---|---|---|
| `presets.user_files` **[new]** | `{}` | `{files: [{type: "printer"\|"print"\|"filament", name, path}]}`. Every **loaded** user preset (not system, default, bundle, project or external), Orca Cloud pulls included. `path` is its absolute `.json` file in the data folder, listed only when it exists. Never the `.info` sync files. Read-only (requested by r4-app for the preset copy) |
| `presets.migrate_legacy` **[exists, documented T43]** | `{by_user?: bool}` (default false) | `null`. 2.5.1 Help > Migrate Filament Presets and the startup check: `GUI_App::check_legacy_user_filament_presets` (GUI_App.cpp 7169-7250) compiled from upstream on a stand-in app (`Core/src/LegacyPresets.cpp`). A user filament is **legacy** when its parent is a system preset listed in `resources/info/legacy_compatible_printers.json` (by name or `renamed_from`), its own `compatible_printers` is not empty and its file has no `compatible_printers` key; the printers the list gives that it lacks are added (`PresetCollection::legacy_user_filament_presets`, Preset.cpp 2853-2898). The dialogs are `message` questions (`Host.ask`, caption "Migrate Filament Presets"): none legacy and `by_user` -> an info message "All your filament presets are available on the printers they were made for." (none and not `by_user`: silent); else a Yes/No question listing `<preset> (based on <parent>)` and each added printer indented 4 spaces, with the check box `dsa_label` "Don't remind me again" only when not `by_user` (checked sets app config `legacy_user_filament_presets_dont_remind`, after which the startup check is silent). Yes: `<data_dir>/filament_preset_migration_<UTC ISO time>_backup.zip` of the user folder, then only `compatible_printers` is written into each file, the loaded presets get the printers, `presets` event, and a final message naming the backup (warning icon plus the failed names when some failed; error messages when the backup or the user folder lock fails). **The app calls it once at startup with `by_user: false`** (2.5.1 GUI_App.cpp 1145, unless the setup wizard is showing) and from Help > Migrate Filament Presets with `by_user: true`. Not ported: 2.5.1 delays the startup check until a signed-in cloud pull finishes (`m_user_preset_pull_pending`); here it runs at once. Test "T43 migrate legacy filament presets" |

**When the files change:** the core sends `presets` after every change to the user preset files: a save, a delete, a login (the account's folder is loaded), a logout, a pull (`cloud_sync` follows too) and a legacy migration. A push writes only `.info` files, and the cloud delete queue deletes only in the cloud and removes `.info` files. After **logout** the account's presets are no longer loaded, so the list holds only the default folder's presets until the next login: the files stay on disk.
- **Paths:** after login a path contains the account folder (`user/<account id>/`). Never log or show it, and drop that folder in copies.

### Preset writes fail loudly
`presets.save`, `presets.delete` and `printers.physical_delete` fail with **`io`** (`OCErrorIO`) when the presets folder can't be written. The check runs before anything changes, so nothing is reported as saved or deleted. `presets.save` also fails with `io` when the preset's `.json` or `.info` wasn't actually written, e.g. on a full disk. Everything is then put back: the overwritten or re-saved preset as it was (a new one is removed), the selection, and the unsaved edits with their dirty state. **Saving over another existing preset overwrites it in place**, as the desktop's Save dialog does (it is no longer deleted first). `presets.delete` fails with `io` when the file could not be removed, and queues the cloud delete only after the local delete succeeded.

The message names the preset, not the path, since a path can contain the account folder. Show it as an alert. Before round 4 these calls returned success and the preset was gone on the next launch.

### HTTPS certificate checks (round 4, after the iPad sign-in failure)
Every HTTPS request the core makes (Orca Cloud, print hosts, anything through upstream `Http`) **verifies the server**. Nothing turns it off.
- **Normally:** the certificate is checked against the **iOS trust store** (SecTrust, with an SSL policy for the host name). The core no longer uses a CA bundle file; libcurl's built-in `/etc/ssl/cert.pem` doesn't exist on iOS, which broke every sign-in on the iPad (curl error 77).
- **With a print host's own CA file** (`printhost_cafile`): that file is the only trust anchor for that host.

The Simulator and the device take the same path.

| Command | Args | Result |
|---|---|---|
| `net.tls_check` **[new]** | `{url}` | `{ok, kind: "ok"\|"certificate"\|"network", status?, error?}`. One verified HTTPS GET, for diagnostics; `ok` when the server answered (any HTTP status). Sends no account data |

**Sign-in errors:** `cloud_login {closed: true, logged_in: false, error}` now says why the code exchange failed, with no token or URL:
- "Login failed: the server's certificate could not be verified.";
- "…the server could not be reached. Check the network connection.";
- "…the server rejected the sign-in. Please try again."

### Thumbnails and bed exclusion
| Command | Args | Result |
|---|---|---|
| `project.thumbnail` **[new]** | `{path}` | `{image?}`: the 3MF's plate thumbnail as a `data:image/png;base64,…` URI (as `home.recent` items carry), for the Open dialog |
| `project.save` / `project.export_sliced` / `slice.export_gcode` **[ext]** | as before | real thumbnails (Metal offscreen). G-code: `; thumbnail begin/end` blocks in the printer preset's sizes and formats (`thumbnails`, `thumbnails_format`: PNG, JPG, QOI, BTT_TFT, ColPic). 3MF: `Metadata/plate_N.png`, `plate_N_small.png`, `plate_no_light_N.png`, `top_N.png` and `pick_N.png`, as the desktop writes them |
| `bed.exclude` **[ext]** | `{plate?}` | **Implemented in round 4** (round 3 listed it, unbuilt): `{areas: [[[x, y]…]…], volumes: [{polygon: [[x, y]…], min: [x, y, z], max: [x, y, z], extruder?}], mode: "shared"\|"toolhead_offset"\|"per_extruder"}`, in plate coordinates, from upstream `get_bed_excluded_regions` (legacy `bed_exclude_area` keep-outs and 2.5.0 collision volumes). Volumes now also carry their footprint `polygon`; `extruder` (1 based) only outside shared mode. The viewport draws the keep-out areas and each volume's floor with its 1.6 mm ribbon, in PartPlate's colours (the current plate's warmer). Not drawn yet: the volume prisms and the red object intersections the desktop adds near objects |

## Round 5 additions (r5-core, 2026-11-11)

### A drag commits through a command (`dragEnd`, item A)
As on Android (`PrepareScreen.kt` `onMoved`), the core does not commit a drag by itself: `dragEnd` describes it and the app runs one command, which takes the undo snapshot and returns `project.state`. The bridge used to drop an object drag's result (an array). It now always returns a dictionary, and a drag that changes the model carries `commit: {command, args}`: run `commit.command` with `commit.args`, then refresh from the reply.

| drag | `dragEnd` returns | `commit` |
|---|---|---|
| selected objects | `{delta: [dx, dy, 0]}` (mm) | `selection.translate {delta}`, one undo step "Move Object" |
| prime tower | `{wipe_tower: plate, delta: [dx, dy, 0]}` | `wipe_tower.move {plate, delta}` |
| move, rotate or scale gizmo | `{gizmo, matrix: [16], name}` | `selection.transform_world {matrix, name}` |
| a cut connector | `{gizmo: "cut", connector, pos}` | `gizmo.cut_connector_move {index, pos}` |
| cut plane, text, SVG, brim ears | `{gizmo}` | none: the gizmo applied it; re-read its state |
| nothing moved, painting, the camera | `{}` | none |

### Round 6 Part B additions (2026-11-17)
- `app.get {key, section?}` → `{result: string}`; `app.set {key, value, section?}`. Without `section`, the app config's top level as before. Section `arrange` holds the Arrange options under 2.5.1's keys (see "The Arrange options popup (T30)"); change them with `arrange.options.set`, since the core reads that section once, as the desktop does.
- `menu.run {id: "invalidate_cut"}` (offered in the object menu of a cut object): ObjectList::invalidate_cut_info_for_object. Every object with the same cut id loses its cut info, with one undo step, "Invalidate cut info". The print is not invalidated. Returns `project.state` and sends `project`.
- The canvas menu's **Show Labels** (`show_labels`) toggles the canvas' labels, the same flag as `view.set {key: "labels"}`. Its check mark reads that flag. While it is on, `overlay()` returns `labels` (an object name and its screen position, not while a gizmo or painting runs), and the app draws them, as it draws the plate names.
- Menu `shortcut` texts for Clone and Reload from disk follow the user's current bindings (2.5.1's show_shortcut_key). An unbound shortcut has no `shortcut` key.
- **Object list and per-object settings:**
  - `objconfig.categories {obj, vol? | range: [min, max]}` → `{item: object|part|layer, categories: [{category, keys: [{key, label, set}]}]}`: the desktop's setting categories (GUI_Factories.cpp SettingsFactory's tables, extracted from upstream at build time), object categories for an object, part categories for a part or a height range, limited to the keys the item may override. `set` marks a key the item already has.
  - `objconfig.add {obj, vol? | range, keys: [..]}`: the keys become the item's own at the values it has now (its object's for a part or a range). One undo step, "Add Settings".
  - `objconfig.delete {obj, vol? | range, keys: [..]}`: back to the inherited values (a range keeps `layer_height`). One undo step, "Delete Settings" (ObjectList::del_settings_from_config).
  - `objconfig.get` / `set` / `reset` / `add` / `delete` reply with `overrides: [{key, label, category}]`, the item's own keys.
  - `project.state` `objects[].layer_ranges` entries are `{min, max, extruder (0: the object's), override_count}`, where the count is keys other than layer_height and extruder. They were `[min, max, extruder]` arrays.
  - The filament column is `object.extruder {obj, vol?, extruder}`, not `objconfig.set` (`extruder` isn't a print preset key).
- `pickAtX:y:` over a grabber of the open Move / Rotate / Scale gizmo (a Rotate circle included, the grabber `drag_start` would take) returns `{hit: false, kind: "gizmo", gizmo: move|rotate|scale, grabber: id}`, checked before anything else since the gizmo is drawn over the scene.
- **Printable space:**
  - `printer.bed_shape {}` → `{type: rectangle|circle|custom, size: [x, y], origin: [x, y]` (rectangle and custom) or `diameter` (circle), `points, texture, model}`, from the edited printer preset's `printable_area`, as BedShape reads it through BuildVolume.
  - `printer.bed_shape_set {type, size, origin? | diameter | points}` writes `printable_area` through `config.set`, so dirty flags, the `presets` event and slice invalidation are as for any printer edit, and returns `printer.bed_shape`. A circle is 72 edges (BedShapePanel::update_shape). A size or diameter of 0 is a usage error.

### Gizmos drawn in Metal (round 5b, core item 4)
`drawFrame` draws the active gizmo over the objects, as the desktop's `on_render()` does (it clears the depth first):
- **Move:** the axis lines and their cone grabbers.
- **Rotate:** the three circles with their grabbers; while dragging, only the dragged circle, with its scale, snap radii and angle arc.
- **Scale:** the bottom rectangle, the axis grabbers and the corner grabbers.
- **Lay on face:** the candidate faces' planes, the pressed one highlighted.
- The Text / SVG rotation ring. Cut's plane and grabbers go through the same path but are not checked yet.

The app's calls don't change. `gizmo.set {name}` turns a gizmo on, and the bridge's `dragStart` / `dragMove` / `dragEnd` drive it, committing as in the table above. `setUIScale:` sizes the grabbers (16 px × scale), their touch radius (28 px × scale) and the lines (2 px × scale). A finger anywhere on a Rotate circle takes that circle.

### The project's plate type (item B)
The desktop's sidebar "Plate type" (`Plater::priv::on_select_bed_type`): the project's `curr_bed_type`, which every plate set to "Same as Global Plate Type" uses.
- **`presets.state`** (and every `presets` event): `printer` gains
  - `bed_type`: the current type's name, as upstream serializes it (`"Cool Plate"`, `"Engineering Plate"`, `"High Temp Plate"`, `"Textured PEI Plate"`, `"Textured Cool Plate"`, `"Supertack Plate"`);
  - `bed_types: [{name, label, selected}]`: the types this printer supports, in the desktop's order (`label` is the translated display name, e.g. "Smooth Cool Plate" for `Cool Plate`);
  - `bed_type_enabled`: whether the desktop shows the picker for this printer (Bambu printers, or `support_multi_bed_types`).
- **`project.set_bed_type {bed_type}`** → `presets.state`. `bed_type` is a name from `bed_types` (or its enum number). As on the desktop: the project config and the app config (also per printer) take it, the project is marked dirty, plates that use the global type need a new slice, and a `presets` event follows. A name the printer does not list fails with `usage`. Use this instead of `config.set` (which edits a preset, not the project).

### The navigator's touch zone (item C)
`OCViewport` gains `@optional - (void)setNavigatorTouchEnabled:(BOOL)on`. **Off by default on iOS**: the Metal renderer does not draw the 3D navigator (view cube), so `navigatorTouchAtX:y:action:` returns NO and takes no touch, even in the corner where the desktop draws it. Turn it on only once Metal draws the navigator.

### A failed cloud-host Test keeps the API key (item G)
`printhost.test` on a cloud host whose sign-in gives no key (the `cloud_auth` question unanswered or canceled) no longer empties the dialog's `printhost_apikey`, and sends no `physical_printer` event. A key from a successful sign-in still goes into the dialog, followed by `physical_printer` with the dialog's state. Upstream writes the empty key too; the iPad keeps a working key instead.

**Round 5b (2026-11-13).** `arrange.overlaps {}` → `{overlaps: [{a: [obj, inst], b: [obj, inst], area: mm²}], instances: n}`: the instance pairs whose 2D convex hulls overlap (no brim), each pair once; a check for tests and the app. After a setting change every plate reports `sliced: false` until it is sliced again, and `slice.export_gcode` / the sends refuse it meanwhile.

## Round 6 Part C: the 3D view in Metal (round6-view-core, 2026-11-18)
- **Plate icons:** `drawFrame` draws PartPlate's icons on every plate: delete, auto orient, arrange, lock (locked / unlocked), plate settings (changed), move to front. They sit in `calc_vertex_for_icons`' slots right of each plate, the same rectangles `pickAtX:y:` answers as `{plate, plate_icon}`; taps work as before. A pressed icon shows its hover form, and dark mode its dark forms.
- **Bed:** the printer's bed model (Bed3D, a BBL model offset as on the desktop) else the flat bed; the bed texture (`bed_custom_texture` or the profile's); Bed_2D's gridlines (a step from the bed's size, every fifth line bold) with `view.set {key: "show_plate_gridlines", on}`; the axes with `view.set {key: "show_axes", on}`. Focus mode (`view.set {key: "focus_mode", on}`) shows the current plate only.
- **3D navigator:** drawn in its corner (bottom left, 128 px × `setUIScale:`), ImGuizmo's view cube as on the desktop. Its touch zone is **on by default** now (`setNavigatorTouchEnabled:` switches it); face taps and drags turn the camera. `view.set {key: "show_3d_navigator", on}` shows or hides it.
- **Object labels:** with Show Labels on (`view.set {key: "labels", on}`, or the canvas menu's `show_labels`), the core draws each object's name on the canvas, as GLCanvas3D::Labels does. The app should no longer draw `overlay()`'s `labels` itself; the list stays in `overlay()` for hit tests.

- **The plate menu** (r6-app request 1): `menu.get {plate: n}` returns `{kind: "plate", plate, items}`, PartPlate's right-click menu (MenuFactory::create_plate_menu). Like the desktop, it first selects plate n (`plate.select`). The items, with their `menu.run` ids:
  - Select All `plate:select_all`; Select All Plates `plate:select_all_plates`; Delete All `plate:delete_all` (this plate's instances); Arrange `plate:arrange`; Auto Rotate `plate:orient`.
  - Order By ▸ Name `order:name`, Filament `order:filament`, Height `order:height`, Size `order:size`, then All Plates ▸ `order_all:…` (enabled with more than one plate). Picking the order the objects already have reverses it, as on the desktop. Names sort in natural order ("part 9" before "part 10").
  - Modify ▸ Fix All `plate:fix_all` and Fix All Plates `plate:fix_all_plates` (the same repair and result as `fix`).
  - Edit Plate Name `plate:rename`: returns `{ui: "plate_rename", plate, name}`; the app asks for the name, then sends `plate.set {plate, name}`.
  - Lock / Unlock `plate:lock` (toggles `plate.set {locked}`); Delete Plate `plate:delete` (disabled with one plate).
  - Add Primitive ▸, Add Handy models ▸ and Add Models: the same ids as the default menu.
  - Reload All `plate:reload_all`: returns `{ui: "reload_all"}`; the app refreshes its copies of the source files, then sends `object.reload_all`.
- **Reload from disk** (`object.reload` for the selection, `object.reload_all` for every object; Plater::reload_from_disk): `{located?: {source: path}}` → the project state with an optional `notice` ("Unable to reload:\n…", shown under "Error during reload"), or, when a source file is not found, `{missing: [{source, name, object_file}], title, replace_question}` and nothing is changed. `object_file` is the file the object was opened from (a project's working copy). The app looks for each missing file itself (its import list, then next to the project's document), asks for the rest, and calls again with `located`: a path with the same file name is read as the source, another name replaces the part (the app asks `replace_question` first), `""` leaves the part as it is.
  - Replace all with 3D files… `replace_all`: as the object menu.
- **The plate limit** (request 2): `project.state` has `plates_max` (36, PartPlateList::MAX_PLATES_COUNT). At the limit, `plate.add` and `plate.duplicate` change nothing.
- **Cut** (request 7): `gizmo.cut_set` takes `reset` (true: the plane back to its start), `cut_line` (true/false: the cut-by-line mode) and `z` (the plane's height). The plane turns with the gizmo's grabbers (drag). `gizmo.cut_perform` takes `keep_upper`, `keep_lower`, `keep_as_parts`, `place_upper` (default true), `place_lower`, `flip_upper` and `flip_lower`. Flip cut plane (`cut_set {flip}`), the reset's undo snapshot and the warnings in `cut_info` came on 2026-11-19 ("Cut: Flip cut plane" and "Cut warnings" below). `gizmo.cut_groove` takes `mode`, `depth`, `width`, `flaps_angle`, `angle`, `depth_tol`, `width_tol`, `count`, `gap` and `reset`.
- **Drag across plates** (request 8): when a Move drag ends, the core re-files every instance by position (Plater::update_plates, as PartPlateList::notify_instance_update does). An object dropped on another plate belongs to that plate from then on, so the app sends no `selection.to_plate`.
- **The Assembly view** (request 6) is already in the core: `assemble.set {view: true|false, part_mode}` enters or leaves it, and its explosion slider and Return are the desktop's own ImGui controls (GLCanvas3D::_render_assemble_control). Metal draws them now. Touches on them reach the core through `navigatorTouchAtX:y:action:`, which takes any touch on an ImGui window. The app needs no slider of its own.
- **The plate name label** (request 5): Metal draws each plate's name above its top-left corner (PartPlate::render_plate_name_texture: bold, #f2754e, "Untitled" for an unnamed plate, 9 mm × the icon scale tall), with the edit pencil after it. `pickAtX:y:` over the label or the pencil returns `{hit: false, plate, plate_icon: "name"}`; the app then opens its rename dialog and sends `plate.set {plate, name}`. The label answers picks once it has been drawn.
- **Single-sided scale:** `setControl:` (OCViewport) reports a hardware keyboard's Control/Command, like `setShift:`. A Scale drag that *starts* with it held scales one side, as GLGizmoScale3D's Ctrl does: an axis grabber keeps the opposite face, and a corner grabber scales X and Y only and keeps the opposite corner. The fixed grabber turns grey while dragging.
- **Section view** (request 3): already in the core: `section.state` → `{ratio, …}`, `section.set {ratio}` (0 off, up to 1), `section.toggle`, `section.align` (to the camera), as GLCanvas3D's section view. The GLES build clips and caps; Metal's clipping comes with the view-modes item, and the commands stay as they are.
- **Show overhang:** Metal now tints the faces past the overhang threshold half red, and the bed contact light blue (`view.set {key: "overhang", on}`), as the desktop's slope view does. Focus mode hides the objects off the current plate in Metal too.
- **View modes in Metal (2026-11-19):** wireframe (`view.set {key: "wireframe"}`; line passes where the GPU lacks barycentrics, as on the Simulator), X-ray (`xray`), Show outline (`show_outline`, the selected objects' silhouette), Center of mass (`show_center_of_mass`, the markers), the section view (`section.*`: the cut plane and its dark grey caps), and the part of an object outside the plate a third darker. The prime tower is drawn (pick already found it).
- **Collision volumes:** `view.set {key: "collision_volumes", on}` (View ▸ Show all collision volumes; saved as the app config key `show_collision_volumes`, which `view.set` also takes). `view.options` reports `collision_volumes`. On: every toolhead collision volume (`bed_exclude_volumes`) is a grey prism to its full height. Off: a volume gets a prism only up to the tallest object near it. The part of an object inside a keep-out region is drawn translucent red either way.
- **Focus mode:** turning it on zooms to the current plate (as the canvas menu does on the desktop); while it is on, `pick` ignores the hidden objects and the other plates' beds and icons.
- **View ▸ Current plate (Cmd+7):** `zoomTo:@"plate_view"` centres on the current plate and turns to the top-front view, keeping the distance (PartPlateList::select_plate_view). `zoomTo:@"plate"` still re-fits the plate and keeps the direction (the zoom-to-plate button).
- **Measure labels:** while Measure is open `overlay()` returns `measure: [{x, y, text, value?, editable?}]` in pixels. The
  distance label has `value` (the distance in the preferences' unit) and `editable` (both features on one part). For it the
  app draws the pencil "Edit to scale" (3D view only); `measure.command {what: "scale", value, old}` scales the whole
  selection by `value / old` about its centre, one undo step (GLGizmoMeasure's distance popup, T12).
- **Brim ear radius:** `brim_ears.set {radius}` without `final` is a step of a running change (slider drag, Cmd / Ctrl +
  wheel at 0.1 mm a notch); `final: true` ends it. The change is one undo step back to the radius before the first step; a tap,
  a drag, an action or closing the tool ends it too (GLGizmoBrimEars::apply_radius_change, T12).
- **Labels and overhang:** `view.set` `labels` / `overhang` are saved (app config `show_labels` / `show_overhang`) and come back at launch. Editing `support_threshold_angle` or `support_type` updates the tint at once. In by-object printing (or the object list's print order) each label has a second line "Sequence#: n", and `overlay()` labels carry `order`. The selected label has a 3 px orange border, the others 1.5 px grey.
- **Keys (r6-app):** `selection.key_move` / `selection.key_rotate` take `snapshot` (default true): a held key's repeats send false, so the hold is one undo step, named "Tool move" / "Tool Rotate". `menu.run filament:0` gives a selected object filament 1 and a part its object's filament; volumes other than parts and modifiers keep theirs; the step is "Change Filaments".
- **UI scale:** until the app calls `setUIScale:`, the core uses the screen's scale (`resizeToWidth:height:scale:`), as the desktop's GLCanvas3D::get_scale is the Retina backing scale. The ImGui panels (Assembly view, centre of mass details, labels), the navigator and the gizmo grabbers are then sized in points. `setUIScale:` still overrides it.
- **Assembly view Return:** the core draws the desktop's Return button at the top left; a tap (through `navigatorTouchAtX:y:action:`, like the explosion slider) leaves the Assembly view and sends `assemble {view: false}` (events.md).
- **Return's rect and diagnostics (2026-11-23, IP.1):** `assemble.set` and the new read-only `assemble.state` reply `return_rect {x, y, w, h}` in view points (the same space as `navigatorTouchAtX:y:`), `return_rect_source` (`"predicted"` until a frame has drawn the button since the view opened, then `"drawn"`; the two agree within 1 point), and `return_diag {touches, inside, taken, presses, exits, lock_busy, last_touch {x, y, action, inside, taken, why}, frames, ui_scale, px_per_pt, canvas_px [w, h]}`. `frames` is the overlay's answer for each frame after the last press (`1` asked for another frame, `0` did not); the counters run for the whole session. Tap the centre of `return_rect`; if the view stays, `return_diag` says whether the tap missed (`inside` 0), was not taken, never fired (`presses` 0) or fired but the frames stopped. The core also logs each step (`assembly Return: …`, subsystem orcacore).
- **Coordinate systems (2026-11-19):** `gizmo.info` / `gizmo.input` take `coords`: `"world"`, `"instance"` (the desktop's **Object**) or `"local"` (**Part**, a selected part's own axes). The older `"object"` still works (Part for a part, Object for a whole object). As on the desktop, a whole object has World and Object, a part World, Object and Part, several objects only World; a value that does not apply falls back to World. `gizmo.info` replies `coords` (the one in use) and `default_coords`: the desktop's choice when the tool opens (GLGizmoMove3D / GLGizmoScale3D::change_cs_by_selection): a part opens **Move in Object** and **Scale in Part**, everything else in World. The app should start the panel there instead of always World. A part in Object coordinates shows its offset in the object as Position, relative rotation, Scale 100 % (relative) and its size along the object's axes; typed values move, turn and scale it in the object's frame.
- **The Move arrows follow the coordinate system:** the last `coords` sent to `gizmo.info` / `gizmo.input` is the desktop's one coordinate type (ObjectManipulation's), and the on-canvas Move arrows point along those axes; a drag moves along them. Opening a tool sets it to `default_coords`.
- **Rotate's relative reset:** `gizmo.info` (single object or part) has `show_reset_rotation` (the absolute rotation is not zero) and `show_reset_relative` (the rotation differs from the one Rotate opened with). `gizmo.input {field: "reset_relative"}` puts back the rotation (and scale) the object or part had when Rotate opened or when it became Rotate's selection, keeping its position: one undo step "Reset rotation" (reset_rotation_value(true); the desktop's reset icon beside Relative, tooltip "Reset current rotation to the value when open the rotation tool."). The zero reset (`reset_rotation`) is named "Reset rotation" too, the absolute field "set absolute orientation", the relative one "Set orientation", scale "Set scale" / "Reset scale", as on the desktop.
- **Cut: Flip cut plane:** `gizmo.cut_set {flip: true}` turns the plane over (one undo step "Flip cut plane"); the parts chosen with Cut to parts swap sides, as PartSelection::turn_over_selection. `cut_info` has `flip_label` ("Flip cut plane") for the button. In 2.5.1 the desktop shows it in the connectors window only (render_connectors_input_window, GLGizmoCut.cpp:2448), disabled while no connector is placed (`cut_info.connectors` 0); the plane window has none, so there the tap on the plane is the way to flip. `pickAtX:y:` over the cut plane (nearer than the object behind it, not while connectors are edited) returns `{hit: false, kind: "cut_plane"}`: the desktop flips the plane on a click on it that is not a drag, so a tap there should send `cut_set {flip: true}`. `cut_set {reset: true}` now takes the undo snapshot "Reset cutting plane".
- **Cut: Reset (2.5.4):** `gizmo.cut_set {reset_all: true}` is the panel's Reset button (GLGizmoCut3D::reset_connectors and the plane back to its start): connectors, the chosen parts and the plane's place and turn go in one undo step. `gizmo.cut_part_toggle` ignores a tap that misses the object.
- **Cut warnings:** `cut_info` has `invalid_connectors` (indices, check_and_update_connectors_state: out of the cut contour, out of the object, overlapping), `valid_contour` (the plane crosses the object) and `warnings`: the desktop's lines under the panel, translated, e.g. "Warning: Invalid connectors detected:\n - 1 connector is out of cut contour", "Warning: Cut plane is placed out of object", "Warning: Cut plane with groove is invalid", and "Warning: Select at least one object to keep after cutting." when `cut_info` is passed `keep_upper: false, keep_lower: false`. Invalid connectors are drawn red; outside connector editing every connector is drawn in that red, as the desktop does. `gizmo.cut_perform` refuses invalid connectors (`Invalid connectors detected`), as can_perform_cut.
- **Bed under the current plate only:** the printer's bed model (or the flat bed) and its texture / logo are drawn under the current plate only (Bed3D sits at the current plate; PartPlate draws the logo on the selected plate). The other plates show PartPlate's unselected background (light grey, dark grey in dark mode). `plate.select` moves them.
- **Drawn by the core now (no app change; don't draw these yourself):** each plate's number ("01", "02"…, orange) at its bottom-right corner; the selection's white corner brackets while no tool is open (in the panel's coordinate system, yellow in the Assembly view, with arrows under the corners when Auto Drop is off; `gizmo.set {name: ""}` closes the tool that hides them); the white sinking contour where a sunk object meets the bed; the yellow gravity arrow on a tilted bed (`build_plate_tilt_x` / `_y`).
- **Validation (the desktop's validate notifications, 2026-11-19 evening):** `project.state` has `validation`: the current plate applied to a Print of its own after every change and checked with Print::validate, as the desktop's background process does before and without slicing. `{plate, empty, error, link, type, object, instance, opt_key, warnings, collision}`: `error` is the red validate notification's text ("" when valid), `link` the notice's action (`"regroup"`, T71, or ""), `type` its StringExceptionType (3 a collision in by-object printing, 4 in by-layer printing with a compacted prime tower, 1 filament vs bed type, 2 filament temperatures, 5 layer height over the limit), `object` the object it names (or -1; a tap on the desktop's notification selects it), `instance` its instance when the error names one (a by-object collision names the clashing instance; else -1) (2026-11-23, IP.2: `object` was -1 for errors naming the Print's own copy), `opt_key` the setting it points at, `warnings` the yellow validation warnings (strings, kept as they were), `warning_items` the same warnings in the same order as `{text, opt_key, object, instance}` (2026-11-25: `opt_key` the setting the warning names, "" when none; `object` / `instance` the object and instance it names, or -1; the desktop's yellow notification shows "Jump to [object] (opt_key)" when either is set, and Jump to selects the object, switches the settings to it when it names one, and opens the option: process_validation_warning), `collision` whether the canvas shows clashing hulls. These are the canvas warnings the app should show as notifications; the outside-plate state stays in `plates[].outside` and the slice-time ones in the `slice` events. The sliced Print is not touched.
- **Painting and Texture displacement in Metal (drawn by the core, 2026-11-26):** while a painting tool or Texture displacement is open, the Metal view draws the painted object's parts in their state colours (as GLES `Painter::render`): the paint or the active layer's mask, the other layers' paint in grey, the texture displacement's displaced preview once its job lands (the mask over it while a stroke is on), the subdivide / seam lines and the Adjust placement handle. Not yet in Metal: the Fast view's shaded relief, UV check and the UV islands overlay (the selector is drawn instead). `paint.state` gained `preview` (the displaced preview is drawn) and `stroking`. A paint stroke whose ray runs along a mesh edge now hits the near face (it could paint the far side).
- **By-object clearance and height limits (drawn by the core):** with a collision the clashing hulls are filled light blue on the canvas (SequentialPrintClearance, render_fill); while an object is dragged in by-object printing every instance's clearance hull on the current plate is outlined in grey, with the height polygons; not while a tool's grabber is dragged, nor with a tool other than Move / Rotate / Scale open. In by-object printing (or by layer with a prime tower compacted by "No sparse layers") the current plate shows the rod and lid height-limit lines (PartPlate::render_height_limit).
- **Safe insets:** `setSafeInsetsTop:left:bottom:right:` (OCViewport, points, on every layout): the canvas edges the app's bars cover. The navigator's corner, its touch zone, the Assembly view's panels and its Return button are laid out inside them (r6-app: Return was under the toolbar's glass). 0 everywhere until called. The core keeps them in points and applies them again when the scale changes. Return's window starts at (30, 14) points plus the insets and its pill 8 points in from there (the window padding); a tap on the padding is taken but isn't the button, as on the desktop.
- **Coming next:** the realistic view in Metal.

### The focus mode plate switcher and plate icon hover (IP.4, 2026-11-24)
- **Plate switcher:** with focus mode on, 2+ plates, Prepare, no tool open and outside the Assembly view, `drawFrame` draws 2.5.1's `_render_plate_switcher`: a column of the plates' thumbnails (72 x 72 pt at the UI scale) at the top left, 10 pt inside the safe insets, stopping above the navigator's corner (scrolls when too long). The current plate is framed in Orca green, an empty plate is dimmed. It is an ImGui window: taps reach it through `navigatorTouchAtX:y:action:` as Return's do (taken when on the window). A tap on another plate selects it and clears the selection on a later frame (the app hears the usual `project` and selection events). Nothing new to call.
- **The view follows the plate (T4, 2026-11-24):** in focus mode, in Prepare's 3D view (not Preview, not the Assembly view), a plate change (`plate.select`, the switcher's tap, the plate menu) moves the camera target to the new plate's centre, as 2.5.1's `PartPlateList::select_plate`: the view translates, its angles and zoom stay. Nothing new to call; the app redraws on the usual `project` event.
- **Hover:** `hoverAtX:y:` (points; `NAN, NAN` when the pointer leaves the view) now also moves ImGui's pointer, so a hovered plate in the switcher gets a grey frame and a "Plate N (name)" tooltip, and picks plate icons: the icon under the pointer takes its hover form and shows the desktop's tooltip (Remove current plate (if not last one), Auto orient objects on current plate, Arrange objects on current plate, Lock / Unlock current plate, Customize current plate, Move plate to the front, Edit current plate name). The app should call it for trackpad / pencil hover and send `NAN` on exit; a changed hover requests a frame.

### T7: rectangle selection and the mouse preferences
- **`selection.rect {x, y, w, h, deselect?: bool, add?: bool, part?: bool}`**: the rectangle in canvas points, on release of a Shift + left drag (2.5.1 `GLSelectionRectangle::stop_dragging`). A negative `w` or `h` is fine (dragged up or left). The core runs the picking pass over the rectangle as `_rectangular_selection_picking_pass` does: the objects with rendered pixels inside it, hidden ones behind others not counted, the prime tower never, and in focus mode only what is drawn. It then applies `_update_selection_from_hover`: While Measure is open the rectangle selects nothing (2.5.4).
  - an empty rectangle clears the selection (not with `add`);
  - otherwise, if not every hit is already selected, the selection is replaced by the hit instances, or added to with `add` (send `add: true` when ⌘ / Ctrl is held at the release). A rectangle that hits only modifiers selects those parts.
  - `deselect: true` removes the hit instances. 2.5.1 never starts a deselect rectangle (its state is always Select), so the app need not send it.
  - **`part: true` (2026-12-01)**: ⌥ / Alt was held at the mouse-down (2.5.1 sets `m_volume_selection_mode = Volume`; Alt never removes). As in 2.5.1 it matters only while the selection is already **in part mode** (a part picked in the list or with ⌥-click): the hit solid parts then join as parts instead of whole instances, one instance at a time (a hit of another object or instance starts over from it, so the last one in model order wins), and once every part of the instance is in, it is a whole instance again (back to object mode). From an object selection or none, `part: true` selects whole instances as without it. With `add` the parts are added to the current part selection. Reply as above; `selected` lists parts as `{obj, inst, vol}`.
  - Ignored (`changed: false`) while a paint tool (supports, seam, colour, fuzzy skin) or Cut is open, as the desktop never starts the rectangle there. Preview has no object picking.
  - Reply: the usual `project.state`, plus `selected` (the new selection, `[{obj, inst, vol}]`, as `selection`) and `changed`. On a change the app also hears the usual `project` event.
- **`selection.rect_preview {x, y, w, h}`** while the drag goes on (points), **`{}`** when it ends or is cancelled: `drawFrame` draws the dashed rectangle in Orca green (`GLSelectionRectangle::render`: dash 0.01, gap 0.0075 of the perimeter in NDC, 1.5 pt). The app need not draw its own. Each call requests a frame.
- **Mouse preferences:** Preferences > Control now shows Left / Middle / Right Mouse Drag, Camera style, Zoom to mouse position and Reverse mouse zoom (`prefs.get`, set with `prefs.set` as other combobox / checkbox rows). `view.options` returns them as `mouse: {left_mouse_drag_action, middle_mouse_drag_action, right_mouse_drag_action, camera_navigation_style, reverse_mouse_wheel_zoom, zoom_to_mouse}`: drag actions are ints (0 none, 1 pan, 2 rotate; defaults 2, 1, 1), the camera style an int (0 Default, 1 Touchpad: ⌥ + move rotates, ⇧ + move pans), the other two bools (default false). Re-read `view.options` after a `prefs.set` of one of these keys.
- **Graphics preferences (T29, 2026-12-21):** `view.options` also returns `graphics: {fps_cap, fps_overlay, render_timings, fxaa}` (2.5.1 GLCanvas3D: `fps_cap` 0 = no cap, clamped to 240). The app caps its display link at `fps_cap`, draws the FPS / CPU / GPU overlay in the top-right corner from the viewport's optional `-frameStats` (`cpu_ms`, `gpu_ms`), and the core runs its FXAA pass (2.5.1 fxaa.fs) while `fxaa` is on. Re-read `view.options` after a `prefs.set` of an `opengl_*` key.
- **Free camera (T29):** Preferences > Control "Use free camera" (`use_free_camera`, `prefs.get` row, `prefs.set` checkbox) now changes the core's orbit as 2.5.1 GLCanvas3D::on_mouse does: on, `orbitByDX:dy:` is a virtual track ball about the view's own axes (Camera::rotate_local_around_target: no elevation limit, the view may roll and go upside down); off, each orbit and pan first levels the view (recover_from_free_camera) and the elevation stops at the top and bottom. Named views (`setView`, Top, Iso, ...) are always level. No new call; the app sends the same orbit, pan and navigator input.

### The 2.5.1 object menu and Clone (T14)
- **`menu.get` on one whole object** now follows 2.5.1's `create_extra_object_menu` + `object_menu()`: Invalidate cut info (cut objects only, at the top), Clone, **Instances ▸** (Add / Remove / Set number of / Fill bed, then Set as individual object(s)), Center, Drop, **Transform ▸** (disabled header "Mirror:", Along X/Y/Z, Scale to build volume, Convert units), Align/Distribute ▸, **Modify ▸** (disabled header "Split:", To Objects / To Parts, Mesh boolean, Simplify Model, Subdivision mesh, Fix Model), Delete, Add Part / Negative Part / Modifier / Support Blocker / Support Enforcer / Precise Seam ▸ (Load..., Cube … Torus, Text, SVG), Height Range Modifier, the filament item, Printable, Auto Drop, process settings items, Edit in Parameter Table, **More ▸** (Reload from disk, Replace 3D file, Replace all, Export as one STL / DRC). Item ids are unchanged; headers have ids `header:mirror` / `header:split` and are disabled (show them as section labels).
- **Clone** (`menu.run {id: "clone"}`, also the one path for **Edit ▸ Clone Selected**, enabled when the selection is not empty) answers the CloneDialog spec `{ui: "clone", title, label, value: 1, min: 1, max: 1000, arrange_label, arrange: <app config auto_arrange>, first: {label: "Fill bed with instances", id: "fill_bed"}, id}`. OK: `menu.run {id: "clone", value: n, arrange: bool}`; the dialog's first button: `menu.run {id: "fill_bed"}`.
- **`objects.clone {copies}`** is now 2.5.1's `Selection::clone`: one undo step ("Selection-clone"), copy once (it replaces the clipboard, as on the desktop), paste `copies` times into empty cells; works for objects and for parts of one instance; the last pasted item is selected.
### The other 2.5.1 context menus (T36)
- `menu.get {}` answers `kind` `part` (also text and SVG parts, each with its 2.5.1 layout), `multi` (parts or whole objects), `default`, or `assemble` while the Assembly view is on and something is selected.
- `menu.get {row: "instance"}`: "Set as An Individual Object" (one instance) or "Set as Individual Objects", id `instance_to_object`. `{row: "plates"}`: only `replace_all`. `{row: "layer", obj, range: [lo, hi]}`: "Add Settings" with one item per category, ids `settings:<category>`.
- `menu.run {id: "settings:<category>", obj, range}` answers `{ui: "settings_choice", title: "Select settings", category, obj, range, keys: [{key, label, set}], id}`. Show a multi-choice list with the `set` keys ticked, then call `menu.run {id, obj, range, value: [ticked keys]}`. New keys are added and unticked keys removed in one undo step, "Add Settings". It returns the item state, like `objconfig.add`.
- `objconfig.add` also takes `remove: [keys]`, erased in the same step.
- Assembly view: `menu.run {id: "hide" | "show"}` hides or shows the selected volumes (one undo step, "Set Selected Objects Visible in AssembleView"). It returns the project state and sends the `project` event. Hidden volumes draw black at 30% alpha. This is view state only: slices stay valid, and undo doesn't restore it. The Assembly menu's filament submenu ("Change filament" / "Set filament for selected items") disables the current filament, marked " (current)". Ids are `filament:<i>`, where 0 is Default.
- The empty canvas' "Show Labels" is disabled in the Assembly view.


### Change Type and the object-list row menu (T16)
- `menu.get {row: "list"}`: the menu for a right-click (long press) on an object or part row of the object list, on the current selection (2.5.1 ObjectList::show_context_menu). Two or more instances of one object give `kind: "instance"` (Set as Individual Objects); otherwise the same menu as the 3D view (`object`, `part` incl. text / SVG parts, `multi`, `default` for none), never the Assembly view's. Instance, plates and layer rows keep `row: "instance" | "plates" | "layer"`.
- While Preview is shown, every `row` form returns `{kind: "none", items: []}`: 2.5.1 shows no list menu in Preview. Show nothing.
- Change Type (`type:<n>` / `pstype:<n>`) now sorts the object's parts as 2.5.1 (parts, negative parts, modifiers, ...; a part that enters or leaves the Precise Seam group goes last in its new group) and reselects the changed parts at their new indices: read `selection` from the returned state. Text / SVG parts never become support or Precise Seam volumes (the items are disabled; the command does nothing).
- `project.state.objects[].volumes[].type` names the six Precise Seam subtypes: `precise_seam_center`, `_left`, `_right`, `_enforced`, `_blocked`, `_neutral` (they were `unknown`).
- Note: 2.5.1 never shows a menu for a layer (height range) row (`layer_menu()` has no caller); `row: "layer"` stays for the app's Add Settings button.

### The layer slider's ticks (T33)

The Preview layer slider's Add and Edit menus, ported from 2.5.1's `IMSlider` and `Preview` (`TickCodeInfo` compiled unchanged).

| Command | Args | Result |
|---|---|---|
| `ticks.get` **[exists]** | `{plate?, layers: [print_z...], layer}` (the Preview's `preview.info` layers; `layer` -1 for no menu) | `{ticks: [{layer, z, type, extruder, color, extra}], menu: [{label, id?, enabled, tooltip?, color?, children?}], layer, custom, labels}`. `type` is the CustomGCode type: 0 ColorChange, 1 PausePrint, 2 ToolChange, 3 Template, 4 Custom. |
| `ticks.change` **[exists]** | `{plate?, layers, layer, what, gcode?}`. `what`: `pause`, `custom` (with `gcode`), `edit` (a Custom tick's new `gcode`), `template`, `tool:N` (filament N), `delete`; anything else adds a ColorChange | `{changed, type}`; **null** when 2.5.1 would refuse it (the item is off, the layer is out of range, or a tick of another kind is there in this mode) |

- **Add menu**: `pause`, `custom`, `template` (only when the printer has a template G-code), `jump`, then **Change Filament** when there are two or more filaments, with children `tool:1…N` and their colours.
  - Change Filament is off when the plate's objects use more than one filament, in spiral vase mode, or when the plate prints by object.
  - By object (the global `print_sequence` or the plate's own): Add Pause and Add Custom G-code are off too, and `ticks.change` refuses them.
- **Edit menu** on a tick: Pause gives `[delete]`. Custom gives `[edit, delete]`, and `custom` holds its text. ToolChange gives Change Filament (switch to another filament) plus delete. A ColorChange tick has no menu, as in 2.5.1.
- **Ticks dropped on `ticks.get`/`ticks.change`**: ToolChange ticks when Change Filament is off; every tick when the plate prints by object (`SetTicksValues`). The drop is stored without an undo snapshot.
- **Slice state**: Pause, Custom, Template and ToolChange make the plate not sliced (2.5.1 invalidates only those); a ColorChange does not change the G-code's state. The loaded toolpaths stay, as before. A tick change keeps the core's "Custom G-code" undo snapshot (2.5.1 takes none).
- Not ported: the slider's static spiral-vase memory (it clears every tick when spiral mode flips), and mixed filament slots in the plate's filament list.
- Compared with the desktop app: slices cube20 with a pause, custom G-code and filament change on both sides and compares the layer of each code.

**By-object labels (2026-11-30, `preview.vslider.sequential`).** `preview.info` (and the `preview` event) adds `slider`:

| Key | Value |
|---|---|
| `slider.sequential` | `true` when the loaded plate prints by object (2.5.1 `IMSlider::SetDrawMode(get_real_print_seq() == ByObject)`: the plate's own `print_sequence`, else the global one), read when the result is loaded |
| `slider.numbers[i]` | the layer number on thumb `i`'s label: always `i + 1` (`get_label`, `ltHeightWithLayer`) |
| `slider.heights[i]` | the label's height text: `"%.2f"` of `layers[i]` |
| `slider.times[i]` | 2.5.1's estimated time label (`ltEstimatedTime`): the layer times summed up to layer `i`, as `short_and_splitted_time` (`"1h2m3s"`, `"4m5s"`, `"6s"`, `"1d2h3m"`) |

- What 2.5.1 does by object: the slider's values are `layers`, the layer Zs **in print order** (`Preview::update_layers_slider` -> `SetSliderValues(get_layers_zs())`), so the first object's layers come first, then the next object's, and Z drops back to its first layer at each further object. The numbers keep counting across objects (the test's Voron cube then cube20: thumb 151 is `152` / `30.40`, thumb 152 is `153` / `0.20`). Draw the thumb labels from `numbers` and `heights` (2.5.1 draws `"%5s\n%5s"`: number above height), not from a Z lookup.
- `layer_range` is in the same print order: `previewSet {layer_range: [lo, hi]}` takes slider indices, and the view shows every layer printed from `lo` to `hi` (with `[0, 152]` above: the whole Voron cube and cube20's first layer). Nothing in the slider maps a Z back to a layer by object.
- Ticks: none by object (dropped on `ticks.get` / `ticks.change`, above), so no tick or colour band to draw.
- 2.5.1 draws no object name, boundary or separator on the slider: by object, only the labels change. The 3D view's object labels carry "Sequence#: n" (Show Labels, already in `overlay.labels[].order`).
- Same on the regular slider: `numbers` = index + 1 and `heights` = `"%.2f"` of the Z (the wipe tower branch of `get_label` gives the same with libvgcode's one time per layer).
- Test: `-only "Layer slider: 2.5.1 by-object labels"` (the Voron cube and cube20, by object: `layers` = the exported G-code's `;Z:` lines in order, labels, times, three layer ranges end in the right G-code layer; by layer for contrast). Golden: `PARITY_MODELS=byobject Scripts/parity-check.sh` compares those Zs with the desktop CLI 2.5.1's for the same 3MF.

### Height ranges and Add part > Load (T35)

Height ranges follow 2.5.1 `ObjectList` (`layers_editing`, `add_layer_range_after_current`, `del_layer_from_object`, `edit_layer_range`) and the `ObjectLayers` editors. A range's own settings go through `objconfig.*` with `{obj, range: [min, max]}`.

| Command | Args | Result |
|---|---|---|
| `layers.state` **[exists]** | `{obj}` | `project.state` plus `layers: {obj, ranges: [{min, max, layer_height, extruder, add_enabled, add_tooltip}], labels}` |
| `layers.add` **[exists]** | `{obj}` | a first range 0–2 mm when there is none (undo step "Add layers"); `notice` with the mixed color sublayer warning |
| `layers.add_after` **[exists]** | `{obj, range}` | a range after `range`: 2 mm past the last one, a split of the next one, or the gap filled (unnamed undo step, as 2.5.1) |
| `layers.edit` **[exists]** | `{obj, range, min?, max?, layer_height?, extruder?}` | a new `min` keeps the end, or puts it 0.5 mm above a start at or past the end; a `max` below the start is ignored; ranges may overlap (2.5.1 has no check, the slicer trims); unnamed undo step. `min` / `max` / `layer_height` may be a number or the editor's text (string); a bad value answers with `error` (see below) and changes nothing |
| `layers.delete` **[exists]** | `{obj, range}` | undo step "Remove height range"; an unknown range changes nothing |

- **Add button (2026-11-30, additive):** every range row, in `layers.state` `layers.ranges[]` and in `project.state` `objects[].layer_ranges[]`, carries `add_enabled` (bool) and `add_tooltip` (string): 2.5.1 `ObjectLayers::create_layers_list` enables the range's add button when `ObjectList::can_add_new_range_after_current` gives no tooltip, and shows that tooltip, else "Add height range". 2.5.1 (BBS: "remove all layer range message") never gives one for a range of the object, so `add_enabled` is always true and `add_tooltip` "Add height range": the button is never greyed, and where no range fits after the range (the next range too short to split, or the gap below the printer's min layer height) `layers.add_after` changes nothing and adds no undo step. Draw the button from the flag anyway (PrusaSlicer's reasons would come back through it).
- **Bad editor value (2026-11-30):** `layers.edit` reads `min` / `max` / `layer_height` as 2.5.1 `LayerRangeEditor::get_value`: a number, or text with the first `,` read as `.` and `.` as 0; anything else (not a whole number, negative, NaN, another JSON type) is 2.5.1's `show_error(_L("Invalid numeric."))`. The command then does **not** throw: it answers `layers.state` plus **`error`** = the bare message ("Invalid numeric.", translated), `error_title` = the ErrorDialog caption ("Orca Slicer error") and `error_heading` = its heading ("Orca Slicer has encountered an error"), and changes nothing (put the editor's old text back). Show `error` as it is, with no "Usage error" / "Command:" lines. A reply without `error` was applied (or changed nothing silently, as 2.5.1). Not ported: 2.5.1 still applies a negative number or the number before junk ("1abc" -> 1) after its error dialog.
- Changed 2026-11-26: `layers.edit` no longer refuses overlapping ranges ("Height ranges must not overlap." is gone) and no longer refuses a start at or past the end. Undo names as 2.5.1 (BBS removed "Add/Edit Height Range").
- `object.load_part {paths, type?, names?}` **[exists]** (Add Part / Negative Part / Modifier / Support Blocker / Support Enforcer ▸ Load…, the menu's `{ui: "load_part", type}`): the selected object gets one volume per file, named after the file or `names`; volumes are sorted (`sort_volumes`) and the new ones selected; one undo step "Load Part" (type part) or "Load Modifier" (every other type). On a read error the files read before it stay added and selected and the rest are not read (2.5.1 `load_modifier`: `show_error` and stop; `load_subobject` keeps and selects what was added). **Since 2026-11-30 the command does not throw on a read error:** it answers the state as usual plus **`error`** = 2.5.1's bare message ("Error! Failed to get the model data in the current file.", translated), `error_title` = the ErrorDialog caption ("Orca Slicer error") and `error_heading` = its heading ("Orca Slicer has encountered an error"), as `layers.edit`'s bad value does. Show `error` as it is in an error dialog, with no "Usage error" / "Command:" lines; a reply without `error` read every file. Only an unreadable file: same `error`, nothing added (the undo step "Load Part" / "Load Modifier" is still taken, as 2.5.1).
- Not ported: the STEP mesh dialog (`enable_step_mesh_setting`, off by default): STEP files use the app config's deflection values.
- **Flush Options (2026-12-11, additive):** the object menu (`menu.get` with one whole object selected) gains the 2.5.1 `append_menu_items_flush_options` submenu "Flush Options" right after "Change filament", only when the selection lies on the current plate and that plate uses more than one filament. Its children are check items `flush:0` "Flush into objects' infill", `flush:1` "Flush into this object", `flush:2` "Flush into objects' support" (keys `flush_into_infill` / `flush_into_objects` / `flush_into_support`); `checked` = the object's own value, else the print preset's; `enabled` = the print preset's `enable_prime_tower`. `menu.run {id: "flush:<i>"}` sets the object's key to the opposite value (an object override), with no undo step (as 2.5.1), and returns `project.state`. No app change beyond drawing check items in a submenu.
- **T53 context menus (2026-12-20, additive):** as 2.5.1 `GUI_Factories.cpp`: "Add Models" in the empty-canvas menu (`menu.get {}` with nothing selected) and the plate menu (`menu.get {plate}`) is disabled while a slice runs (`Plater::can_add_model`). The object menu of a one-volume object with one selected instance whose volume is a text or SVG starts with "Edit text" (`edit_text`) / "Edit SVG" (`edit_svg`), icon `cog`, then a separator (2.5.1 `append_menu_item_edit_text/_edit_svg` at the top); "Invalidate cut info" (icon `cut_`) is now followed by a separator too. `menu.run {id: "edit_text"|"edit_svg"}` answers `{ui: "gizmo", gizmo: "Text shape"|"SVG"}` as for a part. No new ids.

### Text tool font faces (T13, 2026-11-26)

- `text.fonts` **[exists]**: each face is `{name, path, index}`; `index` (new, additive) is the face's place in a `.ttc` collection (0 for a `.ttf`/`.otf`).
- `text.set {face}`, `{bold}`, `{italic}` **[exist]**: a face inside a `.ttc` now becomes the style's collection number (Helvetica Bold = face 1 of Helvetica.ttc), so `text.state.collection` shows it and the mesh is that face's. Bold / Italic pick the family's face with that weight / style, one that keeps the rest of the subfamily first (Helvetica + Italic = Helvetica Oblique, not Light Oblique); with no such face they set boldness 20 / skew 0.2 as before.
- Fixed with it: the glyph cache is cleared after a face, bold, italic, boldness, skew, gap, collection, per-glyph or alignment change (2.5.1 `clear_glyphs_cache`), so those edits change the mesh of a text whose letters were already cached.

### The object list (T37)

The object list's rows, selection and warnings as 2.5.1 `ObjectList` / `ObjectDataViewModel`. Rows are named `{kind, obj, vol?, inst?, range?}`: `kind` is `object`, `part` (`vol`), `instance` (`inst`), `instance_root`, `layer_root`, `layer` (`range: [min, max]`) or `settings` (of the object, of a part with `vol`, of a layer with `range`). On input `kind` may be left out: `range` gives a layer, `vol` a part, `inst` an instance, `settings: true` a settings row, else an object.

| Command | Args | Result |
|---|---|---|
| `list.select` **(new)** | `{rows: [row...], last?: row, shift?: bool}`: the list's selection after the tap, in row order, as wxDataViewCtrl makes it (plain tap: that row; Ctrl/Cmd: the old rows with the tapped one toggled; Shift: the range). `last` is the tapped row (default: the last of `rows`); `shift` says Shift was held | `project.state` (also sent as `project`) with `selection` (the canvas) and `list_selection` (the rows the list keeps). `message` when the tap was a selection conflict (also shown as the core's info message, caption "Info") |
| `object.rename` **[exists, changed]** | `{obj, vol?, inst?, name}` | `project.state` + `renamed` |
| `list.can_drop` **(new, 2026-12-01)** | `{from: row, to: row}`: the dragged row and the row under the finger | `true` / `false`: whether 2.5.1's `ObjectList::can_drop` allows the drop (the app shows the drop target only then). A bad row is `false`, not an error |
| `list.drop` **(new, 2026-12-01)** | `{from: row, to: row}` | `project.state` (also sent as `project`) + `dropped`. A refused drop changes nothing (`dropped: false`, no undo step) |
| `plate.reset` **(new, T37 2026-12-22)** | `{plate?}` (default: the current plate): the editing icon's tap on a plate row (2.5.1 `TabPrintPlate::reset_model_config`): every option of the plate tab the plate has of its own goes back to the global value, one undo step "Reset Options"; the name and the lock stay. Nothing set: no undo step | `project.state`; `plates[].settings` counts those options (bed type, skirt start point, print sequence, spiral vase, first layer and other layers filament sequence), 0 = the row shows `dot`, else `lock_normal` |
| `plate.dialog` / `plate.dialog_apply` **[exists, changed 2026-12-22]** | `plate.dialog_apply` also takes `skirt`: the plate's own "Skirt start point" in degrees (clamped to the option's range), `null` = the global value, absent = unchanged | `plate.dialog` also has `skirt` (number or null), `skirt_global`, `skirt_label`, `skirt_tip`, `skirt_unit`, `skirt_min`, `skirt_max` |
| `list.search` **(new, T37 2026-12-12)** | `{text, pick?}`: the text in the search field over the object list (2.5.1 `Sidebar` `m_search_item` -> `Search::SearchObjectDialog`); `pick` the index of the result the user tapped, in the items this `text` gives | Without `pick`: `{text, items: [{name, tip, row?, plate?}]}`, 2.5.1 `ObjectDataViewModel::assembly_name` + `search_object`. Every list node, depth first in the list's order: each plate (`plates[].list_name`, "Plate N" or "Plate N (name)", then its objects (`objects[].group`), then "Outside" (`list_strings.outside`) and its objects. Under an object: the Cut connectors row, the part rows (only when the object shows them), "Layers" and its "Range 0.00-2.00 (mm)" rows, "Instances" and its "Instance N" rows (no settings rows: 2.5.1 has none). `tip` is the node's path, "Plate 1:Cube:Instances:Instance 2" (a plate: its own name). Empty `text`: every node, `name` = `tip`. Otherwise only nodes whose path holds `text` (case-insensitive; ASCII letters only, English first), `name` = the path with every hit wrapped in `<b>`...`</b>` (the app draws that bold). `row` is a list row (as `list.select` takes it) or `plate`: the plate index, -1 = Outside. With `pick`: 2.5.1 `SearchItem` click -> `jump_to_object` -> `ObjectList::selected_object`: a row result becomes the list's only selected row and `selection_changed` runs (as `list.select {rows: [row]}`: the canvas, the fix-ups, `message`); a plate result selects that plate's row in the list (`list_selection` empty), the canvas selection unchanged. Returns `project.state` (also sent as `project`) + `search_pick: {row} or {plate}`, the row to scroll to and highlight (`ensure_current_item_visible`, parents expanded); the app then closes the results. A `pick` out of range is an error |

- **Multi-select rules** (check_last_selection, fix_multiselection_conflicts, update_selections_on_canvas): objects and instances mix; parts only with parts of the same object; height ranges only with ranges of the same object; settings rows never join. A tapped row that breaks the rule is dropped and the message "Selection conflicts\n\nIf the first selected item is an object, the second should also be an object." (or "... is a part, the second should be a part in the same object.") is shown. With Shift the rows stay as far as the rule allows (only the first row's object's parts or ranges) and the message is shown too. An object row and rows inside it: the object stays. With the Scale tool open, a cut object brings every object of its cut.
- **Canvas selection from rows:** an object row selects every instance (`{obj, inst: -1}`), an instance row that instance, a part row the part in the selected instance (else instance 0); a single settings / layer / Instances / Layers row selects its parent's item.
- **`list_selection` the other way:** after a canvas change it is the canvas selection as rows (ObjectList::update_selections): a one-instance object as its object row, one instance of several as its instance row, a whole multi-instance object as one row per instance unless the list had its object row, parts as part rows (a one-part object shows no part rows: its object row). A canvas tap on what the list already selected keeps the list's rows (e.g. a height range row).
- **Instance rows:** shown when an object has two or more instances, under a row named `list_strings.instances` ("Instances"); `objects[].instances[].name` is "Instance N". `instances[].printable` is the row's printable icon (`object.printable {obj, inst, printable}`); the object's `printable` is true when any instance is. Instance rows have no name to edit (`object.rename` with `inst` does nothing).
- **Plate groups:** `objects[].group` is the plate whose row holds the object (the plate that holds its first instance wholly), or -1 for the "Outside" group (`list_strings.outside`): an object off every plate, or over a plate's edge (`instances[].outside`). `plates[].list_name` is the plate row's label, "Plate N" or "Plate N (name)".
- **Warnings:** `objects[].warning` and `volumes[].warning` are `{icon, tooltip}`: `icon` "obj_warning" when the mesh has open edges or carries repair counts (a 3MF's mesh_stat: 2.5.1 keeps none from an STL import, `TriangleMesh::from_stl`), else ""; `tooltip` is the desktop's text ("N errors repaired", "Remaining errors:\n\tN non-manifold edges", then "Click the icon to repair model object"). A tap on the icon runs Fix Model on the row: select it, then `menu.run {id: "fix"}`.
- **Rename** (ObjectList::rename_item / update_name_in_model): objects and parts only. An empty name changes nothing; a name with any of `<>:/\|?*"` is refused with the error "Invalid name, the following characters are not allowed: <>:/\|?*\"". Otherwise one undo step "Rename Object" / "Rename Part" (also for the same name, as 2.5.1); an object with one part renames that part too. Slices stay valid (Print::apply only copies names); the project becomes dirty. `renamed` is false when nothing was done.
- **Drag and drop** (2.5.1 `ObjectList::OnBeginDrag` / `can_drop` / `OnDrop`, `ReorganizeObjects` / `ReorganizeChildren`, `Plater::order_objects` / `order_volumes`): only object rows and part rows drag, and not while the list has several rows selected (the dragged row in a multi-selection: `can_drop` false).
  - **Objects** drop on another object row of the **same plate** (the plate of each object's first instance); the object takes the target's place and the ones between shift by one (objects on other plates keep their places in the plates' order, the plates keep their instances).
  - **Parts** drop on a part row of the **same object**, as 2.5.1's type rules: a modifier, negative part, enforcer or blocker only on a row of the same type (precise-seam parts within their strong or weak group); a solid part among the solid parts (with two or more), where the top row may become a solid part only if the part going down from it leaves a solid part on top. The hidden cut connectors keep their places. A part of a one-part object shows no part rows, so nothing to drop.
  - A drop is one undo step "Object order changed" (also from a row onto itself, as 2.5.1: the app should not send that). The moved row is then selected in the list and on the canvas (`list_selection`, `selection`); object indices change, so re-read rows from the reply. Slices of the moved objects are invalidated as any reorder.
- **Columns and the Cut connectors row (2026-12-11, 2.5.1 `ObjectList::update_info_items`):**
  - `project.state.list_columns {support_paint, color_paint, sinking}`: whether the list shows each icon column (FFF only): support paint when any object's volume has support painting, colour paint when any has colour painting, sinking when any object sinks. A hidden column takes no room. Each object's icon in it: `objects[].supports_painted`, `mm_painted`, `sinking` (the VLH icon: `variable_layer_height`).
  - `objects[].sinking` **[changed]** is 2.5.1 `GLCanvas3D::is_object_sinking`: some instance has a solid (non-modifier) volume whose transformed box crosses z = -0.001 (min below, max at or above), or lies wholly under the bed (max < 0). Before it checked only instance 0's lowest point.
  - `objects[].info_items` **(new)**: `[{type: "cut_connectors", label: "Cut connectors", icon: "cut_connectors"}]` when the object is a cut part with connectors and two or more volumes, else `[]`. The connectors have no part rows; this one row stands for them, under the object (expanded).
  - Row kind `info` **(new)** `{kind: "info", obj}` (the Cut connectors row): `list.select` with it alone selects that object's connector volumes on the canvas (in the selected instance, else instance 0); a canvas selection of connector volumes shows as this row in `list_selection`. While it is selected the side panel's title is `list_strings.cut_connectors_info` ("Cut Connectors information") and Move/Rotate/Scale are disabled (2.5.1 `part_selection_changed`).
  - Delete on it (`list.key` delete_selected): 2.5.1 `del_from_cut_object(true)` asks (core message dialog, warning) "Delete connector from object which is a part of cut": "This action will break a cut correspondence. ..." + "To save cut correspondence you can delete all connectors from all related objects.", buttons Yes "Invalidate cut info", No "Delete all connectors", Cancel (default). Yes: the objects with the same cut id are ordinary objects again (undo step "Invalidate cut info"). No: undo step "Delete all connectors": every related object loses its connectors, and one left with no solid mesh is deleted. Cancel: nothing.
  - Its filament **[changed, T37 2026-12-12]**: `list.key` 1-9 and the object menu's `filament:N` with the row selected run 2.5.1 `set_extruder_for_selected_items` on it: every connector volume (`is_cut_connector`, plug and hole) gets its own `extruder` N (0 stays 0); the object's config is left alone; undo "Change Filaments". `list.set_filament` still refuses the row (it has no Fila. cell).
  - Loading **[changed, T37 2026-12-12]**: when the last object a load adds (files, a project, a cut's halves) gets the row, the core sends `toast` "1 object was loaded as a part of cut object." (2.5.1 `update_info_items(added_object)` -> UpdatedItemsInfo, 10 s info; only the last object counts there).
- Not ported: the painted / fuzzy-skin info rows (2.5.1 shows those as columns only), the "[P2]Instance N" names 2.5.1 gives only after instances are re-numbered, selection undo snapshots ("Add selected to list"), and the older-mode quirk of 2.5.1's update_selections (it keeps a parts/layers mode after a canvas change).

### The object list's keys, Fila. column, selection info, outside warning (T26)

2.5.1 `ObjectList` (keys: `key_event` / the macOS accelerators + `dispatch_shortcut`; the Fila. column:
`ObjectDataViewModel` cells, `ItemValueChanged` -> `update_filament_in_config`), `Plater::show_object_info` and the
canvas' `ObjectClashed` error (`GLVolumeCollection::check_outside_state`, `construct_error_string`).

| Command | Args | Result |
|---|---|---|
| `list.key` **(new)** | `{key, mods, char?, visible?: [row...]}`: a key pressed while the object list has the focus, as for `shortcuts.match` (wx key code, `wxMOD_*`, `char: true` for printable punctuation such as `+` / `-`). `visible` is the list's rows in display order (plate group rows as `{kind: "plate", plate}`), needed only for Up / Down | `{handled, action, result}`. `handled: false`: not a list key (the app tries the canvas shortcuts). `action` is the ShortcutRegistry key (`delete_selected`, `select_all`, `copy`, `paste`, `cut`, `undo`, `redo`, `clone_selected`, `add_instance`, `remove_instance`, `toggle_printable`, `toggle_auto_drop`, `reload_from_disk`) or `filament`, `up`, `down`, `rename`. `result` is that action's reply (usually `project.state`; `{ui: "clone"}` / `{ui: "reload"}` from `menu.run`; `{ui: "rename", row, name, title, label}` for F2; null when nothing was done) |
| `list.set_filament` **(new)** | `{row, filament}`: the Fila. cell's editor picked a filament (1-based; 0 = "default", only for modifiers and height ranges) | `project.state`. Errors: a row with no cell, a filament out of range |
| `objects.increase_instances` / `objects.decrease_instances` **(new)** | `{num?: 1}` | `project.state` (2.5.1 `Plater::increase_instances` / `decrease_instances`; nothing on a selection of several objects, a cut object, or an unprintable instance) |
| `OCViewport setPreview:plate:shown:` **(new)** | `on` = the view draws the Preview's toolpaths; `shown` = the Preview tab shows | The auto re-slice runs only while `shown`. `setPreview:plate:` = `shown: on`. `slice.preview_shown` still works but is no longer needed: a Preview tab that draws the model of a plate with no valid result calls `setPreview:NO plate:p shown:YES` |

- **Keys** (ShortcutContext::ObjectList bindings, rebindable in the keyboard shortcuts dialog): Backspace deletes the
  selected rows (ObjectList::remove: objects, parts, instances; a settings row removes the item's overrides except its
  filament (and a range's layer height); the Instances row keeps the first instance; the Layers row clears every range;
  range rows remove ranges; then the parent row is selected; undo "Delete selected" for several rows, else "Delete
  part" / "Delete Settings" / "Remove height range" / an unnamed step, none for the Layers row, as 2.5.1). Cmd+A:
  every object, or with one part / instance / range row every sibling of that kind (select_item_all_children; not
  while a tool other than Move / Rotate / Scale is open). Cmd+C / Cmd+X / Cmd+V: with settings or height range rows
  selected the list's own clipboard (a settings row copies its item's settings over its object's; the Layers row
  copies every range, range rows add theirs; Cmd+X only copies, after an undo step "Cut Selected Objects"; Cmd+V into
  the selected rows (settings) or the one selected row's object (ranges, new ones only, then the Layers row is
  selected), undo "Paste From Clipboard"); otherwise the 3D view's (`clipboard.copy` / `.cut` / `.paste`). Cmd+Z /
  Cmd+Y undo / redo. Cmd+K Clone. `+` / `-` add or remove one instance (`objects.increase_instances` /
  `decrease_instances`: a copy 5 % of the bed's larger side from the last instance, diagonally, selected alone; undo
  "Increase Instances" / "Decrease Instances"). V toggles printable (the first row's instance decides; object rows set
  every instance). D toggles Auto Drop (object and instance rows only). Cmd+Shift+R reload from disk (`{ui: "reload"}`).
  1-9 (and the keypad's) set that filament on the selected rows when there are two or more filaments (undo "Change
  Filaments"; an object row's solid parts drop their own filament). Up / Down move the selection in `visible`
  (Shift: the range from the selection's other end, through `list.select`'s rules); a plate row selects the plate and
  clears the selection. F2 or Space (T46; one object or part row): `{ui: "rename"}`; the app edits the name and calls `object.rename`.
- **Fila. column:** `project.state.filament_column` is true with two or more filaments (2.5.1 hides the column with
  one). Each row's cell is `filament: {icon, value, default}` on `objects[]`, `objects[].volumes[]` and
  `objects[].layer_ranges[]`: `icon` the swatch the cell draws (a filament number, 0 = the "default" icon), `value`
  the editor's current entry (0 = "default"), `default` whether the editor lists "default" first. Objects show their
  filament (1 when unset); solid parts their own or their object's; modifiers and ranges their own or "default";
  negative volumes, support blockers / enforcers and instance rows have no cell (`null` / none). Setting an object's
  filament removes every part's own (`update_filament_in_config`; undo "Change Filament"). `list_strings` adds
  `filament_column` ("Fila.") and `default_filament` ("default").
- **Selection info** (`project.state.object_info`, Plater::show_object_info, shown in the 3D view only): one object
  (one instance) or one solid part: `{text, errors, warning, multi: false}` as before plus `warning` (non-manifold
  edges: the notification's warning look). Several selected: `{text: "Number of currently selected objects: N\n" |
  "Number of currently selected parts: N\n", errors: "", warning: false, multi: true}` (parts in a parts selection;
  objects counts objects). Null for a single modifier, a whole object of several instances, or nothing.
- **Outside warning** (`project.state.outside_warning`): null, or `{text, objects, level: "error"}` when a printable
  instance on the current plate is partly outside it (or has parts inside and outside): the canvas' error
  notification "Following objects are laid over the boundary of plate or exceeds the height limit:\n<names>\nPlease
  solve the problem by moving it totally on or off the plate, and confirming that the height is within the build
  volume.\n". Names in object order (2.5.1: in memory order). 2.5.1 shows no row icon for it: such an object's row
  moves to the "Outside" group when its first instance is not wholly on a plate (`objects[].group`, T37).
- Not ported: the list clipboard's settings paste onto a height range drops its layer height in 2.5.1 (kept here);
  Delete on a cut object's solid part / negative volume shows 2.5.1's "breaks the cut correspondence" text without its
  "Invalidate cut info" button (the menu has it); Left / Right (expand / collapse) are the app's.

### The Preview legend: view types, colour scales, role stats (T32)

`preview.info` / the `preview` event's `legend` is 2.5.1 `GCodeViewer::render_legend` as data (`view_types` in the combo's
order: Summary, Line Type, Filament, Speed, Actual Speed, Acceleration, Jerk, Layer Height, Line Width, Flow, Actual Flow,
Layer Time, Layer Time (log), Fan Speed, Temperature, Pressure Advance; `sections`, each one of `{headers}`, `{title}`,
`{rows: [{color, cols, toggle, visible}]}`, `{pairs: [[label, value]...]}`, `{button, time_mode}`, `{grouping}`).

- **Picking a view type:** viewport `previewSet: {view_type: n}` (libvgcode `EViewType` ids: Summary 0, FeatureType 1,
  ColorPrint 2, Speed 3, ActualSpeed 4, Height 5, Width 6, VolumetricFlowRate 7, ActualVolumetricFlowRate 8, LayerTimeLinear 9,
  LayerTimeLogarithmic 10, FanSpeed 11, Temperature 12, PressureAdvance 13, Acceleration 14, Jerk 15). Line Type shows every
  role again (reset_visible). **(new)** The pick is saved as `preview_last_view_type` (2.5.1's "Last used"). The app
  unfolds the legend on a pick (2.5.1 `m_fold = false`).
- **Toggles:** `previewSet: {toggle_role: n}` (EGCodeExtrusionRole) and `{toggle_option: n}` (EOptionType: Travels 0, Wipes 1,
  Retractions 2, Unretractions 3, Seams 4, ToolChanges 5) flip one row; the row's `toggle` names what to send and `visible`
  its eye. (The older table row's `{role, visible}` / `{option, visible}` forms were never implemented: these are the keys.)
  Shown travels widen the Speed/Acceleration/Jerk scales by their feedrates, a hidden Custom role narrows Width/Flow, as
  libvgcode's update_color_ranges does.
- **Colour scale** (numeric views): a `{title}` ("Speed (mm/s)", ...) then the rows top down: one row for one value, two rows
  (max, min) for two, else the 11 palette steps from the maximum down, labels `"%.*f"` with 2.5.1's decimals (Height, Width,
  Flow 2; Speed, Acceleration, Fan, Temperature 0; Jerk, Layer Time 1; PA 3). `range: {min, max, values, colors}` in the
  payload has the same scale. Speed views end with an Options / Travel row.
- **Role stats** (Line Type): headers `Line Type, Time, %, Usage, ""`; each role row `cols = [name, time, percent, "x.xxm",
  weight]`, then the option rows (Travel with its distance and move count; Seams, Retract, Unretract, Wipe, Filament changes
  with time, %, distance, count).
- **Settings section (new):** for a G-code file preview (`project.load` of a .gcode) in the Line Type and Tool views, a
  `{title: "Settings"}` then pairs `Printer:`, `Print settings:`, `Filament:` (several filaments: `Filament N`, no colon, as
  2.5.1) with the preset names the file was sliced with.
- **Custom G-code rows:** the layer is the nearest layer within 0.0011 mm (find_close_layer_idx), 1-based.
- **Filament Grouping (new, BBL multi-nozzle printers only)**, on Summary and Filament: `{grouping: {title, left: {title,
  filaments: [{type, color, id}]}, right: {...}, note, tips: [text...], optimal: bool, wiki: url, links: [{id, label}]}}`
  (render_legend_color_arr_recommen; `type` "Sup.PLA" for a support PLA/PA/ABS; `id` 1-based). Links: `set_optimal` (only
  when not optimal) and `regroup`. Not ported yet: their actions (the core has no per-plate filament map mode nor the
  filament map dialog), so the app shows the links disabled for now.
- **Preferences > Graphics > G-code Preview > Default view type** (`preview_default_view_type`, combobox with `values`):
  Automatic (`auto`, default: Filament for a multi material print, Line Type otherwise), Last used (`last`), or a fixed view
  type. Applied at each load only when its resolved choice changes, so a type picked by hand survives a reslice.
- Loading also falls back to the normal time mode when the stealth time is 0 or shows the same as normal, and with custom
  G-codes on the plate the Filament view's colour print colours end with grey (pause / custom G-code), as 2.5.1.

### The moves slider, tool marker, G-code window, all-plates stats, auto re-slice (T34)

2.5.1 `GCodeViewer::update_moves_slider` / `SequentialView` / `GCodeWindow` / `render_all_plates_stats` as data. Additive,
except that **`top_layer_only` is now on at load** (AppConfig `seq_top_layer_only`, default "1"), which limits the moves
range to the top shown layer: an app that drives `previewSet {view_range}` over the whole print now gets it clamped to
the top layer. Use `moves` / `moves_step` instead.

- **Moves slider (the horizontal one):** `preview.info` / the `preview` event's
  `moves: {count, low, high, enabled, line, vertex}` or null with no toolpaths. `count` = the slider's values over the
  enabled range (the moves of one G-code line, as G2/G3 arcs give, count once); `high` = the thumb's index (0..count-1,
  the slider's label); `enabled` = false when the range has one move (draw the slider disabled); `line` = the thumb's
  G-code line id (= `current_line`); `vertex` = the move's vertex id (= `view_range[1]`). After a load and after a layer
  range change the thumb goes to the end (it stays at 0 when it was at 0); a legend pick or a role/option toggle keeps
  it on its G-code line.
  - Drag / tap: `previewSet: {moves: k}` (IMSlider SetHigherValue, clamped to 0..count-1).
  - Keys (GLCanvas3D::handle_shortcut, names from `shortcuts.table`: `moves_slider_left/right/start/end`):
    `previewSet: {moves_step: "left"|"right"|"start"|"end", increment?: 1|5, one_layer?: bool}`; `increment` 5 when ⇧ or
    ⌘ is held with the key (2.5.1 `step_slider`: `step_modifiers != 0`, ShortcutRegistry adds Shift/Ctrl to the binding),
    else 1; a held (repeating) key repeats the same step. Left at index 0 steps the layer slider down one layer and puts the thumb at the end; right at the end
    steps the layer up with the thumb at 0 (`one_layer` = the layer slider's one-layer mode).
  - The layer slider's Up/Down keys send `{layer_range: [lo, hi], moves_step: "end"}` in one `previewSet` (2.5.1 puts
    the moves thumb at the end on a layer key).
  - While the thumb is short of the end, the layers below the top one draw grey (64,64,64) and only the top layer's
    moves up to the thumb are coloured (Metal, libvgcode `grey_below_layer`). `top_layer_only` stays settable with
    `previewSet: {top_layer_only: bool}`.
- **Tool marker:** drawn by the core (Metal) once the thumb has left the end (sticky until the next load), as 2.5.1.
  `preview.info` `marker: {x, y, z}` (world mm, the current move's end) or null while hidden. `position` (the marker's
  position window rows, unchanged) is non-null only while the thumb is short of the end.
- **G-code window:** `preview.gcode_lines {count}` -> (bridge: `{result: [...]}`) up to `count` rows
  `{id, command, parameters, comment, current}` centred on the current line (GCodeWindow::render: rows clamped to the
  file's end; a line longer than 55 characters cut to 52 + "..."). `id` is the 1-based file line number (the line
  number column), `current` marks the row to frame (2.5.1: orange-dark rectangle; line number orange-light, command
  (0.8,0.8,0), parameters white, comment grey 0.7; window background alpha 0.8, rounding 8, on the right below the
  legend, height from the legend's bottom + 2 to the canvas height - 40, `count` = the rows that fit). Shown while the
  Preview has toolpaths and the view option `show_gcode_window` is on (the legend's G-code button toggles that option).
  Re-fetch on each `preview` event; null when no G-code file is loaded.
- **All-plates stats:** `preview.all_plates_stats` -> `{show_item, percent, state, valid, plates, stats}`.
  - The plate toolbar's stats item: shown when `show_item` (more than one plate with objects); `percent` = the share of
    those plates sliced and ready for print; `state` `unsliced|slicing|sliced|failed` picks the icon (2.5.1
    `_render_imgui_select_plate_toolbar`); tapping it shows the stats window (2.5.1: only when `state` is `sliced` and
    `valid`).
  - `stats` (null unless every non-empty plate is sliced): `{title, columns [...], rows [{filament, color [r,g,b,a],
    cells [...], model, support, flushed, tower, total}], estimation_title, time_label, time (s, the legend's time mode),
    time_text, cost_label, cost, cost_text, imperial}`; each of model/support/flushed/tower/total is `{m, g}`; `cells`
    are the displayed columns' texts in `columns` order ("3.01 m    8.96g", inches/oz when `imperial`).
  - Call it after `slice` events and on plate add/delete; the core sends no event of its own for it.
- **Auto re-slice:** `OCViewport setPreview:plate:` now tells the slicer whether the Preview shows, so the Preferences'
  auto re-slice (`auto_reslice`, its delay) slices the current plate after a settings change while the Preview shows
  (events `slice` as usual). `slice.preview_shown` is no longer needed (kept as a no-op-compatible setter).

### The Arrange options popup (T30)

2.5.1's arrange toolbar item opens the "Arrange options" window (`GLCanvas3D::_render_arrange_menu`); its left click does not arrange. The core keeps `GLCanvas3D::ArrangeSettings` and the window's rules; the app draws the window from `arrange.options` and sends each change. Every `arrange` (all plates or one) and `fill_bed` use the settings of the current print mode.

| Command | Args | Result |
|---|---|---|
| `arrange.options` (also `arrange.options.get`) | `{}` | `{title, mode: "fff" \| "fff_seq_print", distance, distance_slider: {min 0, max 100, format "%5.2f", step 0.05}, enable_rotation, allow_multi_materials_on_same_plate, avoid_extrusion_cali_region, show_avoid_extrusion_cali_region, align_to_y_axis, align_to_y_axis_enabled, labels: {spacing, auto_spacing, enable_rotation, allow_multi_materials_on_same_plate, avoid_extrusion_cali_region, align_to_y_axis, arrange, reset}}` |
| `arrange.options.set` | any of `{distance, enable_rotation, allow_multi_materials_on_same_plate, avoid_extrusion_cali_region, align_to_y_axis}` | the same object, after the change |
| `arrange.options.reset` | `{}` | the window's Reset: defaults, Align to Y axis on for an i3 printer (`printer_structure`), the stored keys erased; returns the object |

- Layout, top to bottom: "Spacing" slider (0–100) with a number box beside it (no upper limit), the note "0 means auto spacing.", a separator, the check boxes Auto rotate for arrangement, Allow multiple materials on same plate, Avoid extrusion calibration region (only when `show_avoid_extrusion_cali_region`), Align to Y axis (greyed when `!align_to_y_axis_enabled`), a separator, the buttons Arrange (`arrange {}`, every plate) and Reset (`arrange.options.reset`). Labels come in `labels`.
- Two sets: by layer (`mode` "fff") and by object (`mode` "fff_seq_print"), picked by the print preset's `print_sequence`. App config keys, section `arrange`: `min_object_distance_fff` / `_fff_seq_print` (mm, as written by `float_to_string_decimal_point`), `enable_rotation_fff` / `_fff_seq_print`, `allow_multi_materials_on_same_plate` and `avoid_extrusion_cali_region` (no postfix, shared), bools `"true"`/`"false"` (read also as `"1"`). The core loads them once (`load_arrange_settings`); `app.set` afterwards does not reach the settings.
- Rules: `distance` is at least 0 (0 = auto: each object's brim width, or the tree support branch); Align to Y axis is turned off and disabled while auto rotate is on (a set with both turns rotation on first) and is never stored: a printer change (and startup) sets it to `printer_structure == i3`, as `Sidebar::update_presets`; Avoid extrusion calibration region shows only for a BBL printer with `scan_first_layer`, else it is off. Arranging one plate whose own print sequence differs from the global one uses auto spacing; arranging all plates leaves such plates as they are (2.5.1 locks them for the arrange).
- Changed 2026-11-26: the old keys `min_object_distance`, `enable_rotation`, `align_to_y_axis` (no postfix) are no longer read; arrange also passes the bed's excluded areas as the arranger's fixed regions (2.5.1 `process`), and "All the selected objects are on a locked plate.\nCannot auto-arrange these objects." replaces "No arrangeable objects are selected." when everything is on a locked plate.
- Not ported (2.5.1 ArrangeJob, outside these options): objects re-sorted by arrange order after arranging (`rebuild_plates_after_arrangement`), keeping empty plates (the core still drops trailing empty unlocked plates), "nothing arranged leaves everything as it was", the wrapping detection area, bed exclude volumes per extruder, belt printer regions / purge prism, IDEX/IQEX zones.
- Test: `Scripts/run-core-tests.sh -only "Arrange options:"` (keys and rules; positions against 2.5.1's ArrangeJob run on a copy of the model for auto spacing, spacing 30, auto rotate, align to Y, both; multi-material on/off).


### The sidebar's nozzle Variant box and "Set filaments to use" (T19)

**Nozzle (Variant box).** 2.5.1's printer card has a "Variant" box (`combo_nozzle_dia`, Plater.cpp `Sidebar::update_presets`): it lists the variants of the printer's model and picking one switches the printer preset. `presets.state` carries it as `printer.nozzle` (also `presets.nozzle {}`):

`{shown, title: "Variant", choices: ["0.2", "0.4", ...], selected: index | -1, value, type: "Brass" | "Hardened Steel" | "Stainless Steel" | "Tungsten Carbide" | "-", extruders: ["0.4", ...], dual: null | {left: Card, right: Card}, card: null | {shown, title: "Nozzle", rows: [{prefix, diameter, flow: Flow}], nozzle_count: Count}}`

`Card = {extruder: 0 | 1, title, choices, selected, diameter, flow: Flow, ams: {n4, n1, max4, max1, not_installed}, nozzle_count: Count}`, `Count = {count: N | -1, edit: bool}`, `Flow = {shown, choices: [{label, value}], selected: index | -1}`

- `choices` = `PresetCollection::diameters_of_selected_printer()` (every printer preset of the same `printer_model`, installed or not, by `printer_variant`, sorted), padded as `update_extruder_diameter` pads it: an empty first entry becomes the nozzle's diameter, a customised diameter is appended. `selected` = the preset's `printer_variant`, else the first extruder's diameter. `type` = full config `nozzle_type[0]` (read-only label under the box). `extruders` = every extruder's diameter.
- `shown: false` with `dual` set on a Bambu dual-extruder printer (`extruder_variant_list` of 2): 2.5.1 hides the box and shows the left/right cards' diameter combos.
- Dual cards (`Sidebar::priv::layout_printer`): `left` is config index 0, titled with `DevPrinterConfigUtil::get_toolhead_display_name(printer type, DEPUTY_EXTRUDER_ID, Nozzle, TitleCase)` ("Left Nozzle" on the H2D); `right` is index 1 with `MAIN_EXTRUDER_ID` ("Right Nozzle"). `ams` = `AMSCountPopupWindow::UpdateAMSCount`: the extruder's AMS(4 slots) and AMS(1 slot) counts (missing = 0), the popup's spin limits `max4 = 4 - other.n4`, `max1 = 8 - other.n1`, and `not_installed` when both are 0 (2.5.1 shows "Not installed"). The popup text is "Set the number of AMS installed on the nozzle." with "AMS(4 slots)" / "AMS(1 slot)".
- `Flow` = `update_extruder_variant(extruder, index)`: the `nozzle_volume_type` values whose "<extruder_type label> <volume label>" the extruder's `extruder_variant_list` entry names (Hybrid also on an extruder with `extruder_max_nozzle_count` > 1); E3D High Flow only at `printer_variant` 0.4 / 0.6, High Flow not at 0.2 nor on the X1E. `label` is translated; `value` is what `presets.nozzle_flow` takes ("Standard", "High Flow", "Hybrid", "TPU High Flow", "E3D High Flow", "Extra High Flow"). `selected` = the project's `nozzle_volume_type[index]`, else the last choice. `shown` = the printer has flow variants (`support_different_extruders`) and a choice. 2.5.1 never disables the combo: `Plater::update_machine_sync_status` only sets the sidebar's sync badges and AMS lists from a connected device (`DeviceManager` `MachineObject`), which the core does not have (no device sync).
- `card` (any non-dual printer) = the single "Nozzle" card under the box: `shown` with flow variants, or on a non-Bambu multi-extruder printer whose extruders have different diameters. `rows`: one per extruder on a non-Bambu multi-extruder printer, else one; `prefix` "T1", "T2", ... when more than one row, else "". Each row shows its `diameter` (read-only label) and its Flow combo (`presets.nozzle_flow {extruder: row}`).
- A printer switch to another base printer (`TabPrinter::on_preset_loaded`) restores the flow types remembered for that base printer (`AppConfig::get_nozzle_volume_types_from_config`), else its `default_nozzle_volume_type`. A project load does the same afterwards (`GUI_App::load_current_presets`): a 3MF on the same base printer keeps its own `nozzle_volume_type`; a 3MF that brings another base printer gets that printer's remembered (or default) flow types.

| Command | Args | Result |
|---|---|---|
| `presets.switch_nozzle` | `{diameter}` (the Variant box) or `{left, right}` (dual cards) | `presets.state` plus `switched`, `canceled` (and `error` when there is no similar preset) |
| `presets.nozzle_flow` | `{extruder: index (-1 = 0), type}` (a card's Flow combo; `type` a `Flow` choice's `value`) | `presets.state`; error on an unknown type or extruder |
| `presets.ams_count` | `{extruder: 0 \| 1, n4, n1}` (a dual card's AMS count popup) | `presets.state` (counts clamped to the spins' limits) |

- `{diameter}` = `Sidebar::priv::switch_diameter_to`: nothing when the preset already is that variant (or names no variant and its nozzle has that diameter; on a Bambu multi-nozzle printer only while every nozzle matches); else `PresetBundle::get_similar_printer_preset({}, diameter)` (the alias with the variant replaced, else the first preset of that variant), **forced visible** (memory only), then `presets.select {type: "printer"}` (`Tab::select_preset`). No similar preset: a `message` question "Configuration incompatible" (caption "Warning") and `switched: false`.
- What happens to changes, as 2.5.1: unsaved printer changes ask `unsaved_changes` with `can_transfer: false` (Save / Discard / Cancel). A dirty print or filament is asked about too (`can_transfer: true`); it is discarded only when it does not fit the new printer, and a Transfer now lands on the print / filament selected for the new printer (`Tab::on_presets_changed`; before this change the core cached it and never applied it). When the two printers' `printer_extruder_variant` differ, transferred extruder-variant options are dropped with the message "Switching to a printer with different extruder types or numbers will discard or reset changes to extruder or multi-nozzle-related parameters." (caption "Use Modified Value"). The filaments follow `update_compatible` (same alias first, e.g. "Generic PLA @Qidi X-Plus 4 0.4 nozzle" → "... 0.6 nozzle" when that preset is shown).
- `{left, right}` with two different diameters = `switch_diameter(false)`: both nozzles set in the edited printer (`config.set nozzle_diameter` index 0 and 1, the printer becomes dirty); equal diameters switch the variant as above.
- `presets.nozzle_flow` = `TabPrinter::set_extruder_volume_type`: sets the project's `nozzle_volume_type[extruder]`, recalculates that extruder's flushing volumes when `auto_calculate_flush` is "all", remembers the types for the base printer (Hybrid saved as Standard), and `Plater::update_filament_volume_map` gives each plate's filaments on that extruder (`filament_map` = extruder + 1) the new volume (plates with no map are skipped). On a multi-nozzle printer it first runs `onNozzleVolumeTypeSwitch` (below).
- `presets.ams_count` = `AMSCountPopupWindow::SetAMSCount`: sets the extruder's counts within `0..max4` / `0..max1`, remembered in the app config (`presets` / `extruder_ams_count`, and per printer on the next selection export), then the slice state updates. The full config's `extruder_ams_count` carries it.

**Nozzle count (H2C).** 2.5.1's multi-nozzle printers (any `extruder_max_nozzle_count` entry > 1 and not nil: only the Bambu Lab H2C, `["1", "6"]`) keep a per-extruder count of the physical nozzles of each flow type in the edited printer's `extruder_nozzle_stats` (session only: saved presets never carry it, so any printer switch drops it). The slicer's nozzle grouping reads it (`ToolOrdering`).
- `Count` (`updateNozzleCountDisplay` -> `Sidebar::set_extruder_nozzle_count`; the card title's HoverLabel "<title> ( <count> )" with an edit icon): `count` -1 hides the count and the icon (not multi-nozzle); else the count of the extruder's flow type, or the extruder's total when its flow is Hybrid. `edit` (`enable_nozzle_count_edit`) is true on both dual cards of a multi-nozzle printer; the single card's `edit` is always false. A tap on an editable count opens `nozzle_count.open {extruder}`.
- Every preset change runs `TabPrinter::update`'s step: when `extruder_nozzle_stats` is missing or empty it is seeded (`seedExtruderNozzleStats`: each extruder gets `extruder_max_nozzle_count` nozzles, 1 when nil, of its `nozzle_volume_type`, Hybrid as Standard). Any printer is seeded, as 2.5.1 does; for a single-nozzle extruder this changes nothing in the slice.
- `onNozzleVolumeTypeSwitch` (in `presets.nozzle_flow`, not for Hybrid): the extruder's total moves to the new flow type. 2.5.1 skips it for counts synced from the printer (`MultiNozzleSyncDialog`); the core has no nozzle-rack sync, so the counts are always the seeded or manual ones.

**Set nozzle count** (`ManualNozzleCountDialog`, opened by `manuallySetNozzleCount(extruder)` from a card's edit icon; FilamentMapPanel's "Set the physical nozzle count..." link opens it for each multi-nozzle extruder in turn):

| Command | Args | Result |
|---|---|---|
| `nozzle_count.open` | `{extruder: 0 \| 1}` | `{open: false}` when the printer is not multi-nozzle or the extruder is out of range (2.5.1 does nothing), else the state: `{open: true, extruder, title "Set nozzle count", label "Please set nozzle count", volume_type (the extruder's flow `value`), max, choices ["0".."max"], rows [{type, label, count}], force_no_zero, error "", confirm_enabled: true, confirm "Confirm"}` |
| `nozzle_count.set` | `{type, count}` (a row's combo: `type` a row's `type`, `count` an index into `choices`) | the state; error on a type with no row or a count outside `0..max` |
| `nozzle_count.confirm` | `{}` | `presets.state` (the dialog closes); error "Confirm is disabled" while an error shows |
| `nozzle_count.close` | `{}` | `null` (cancel: nothing changes) |

- `rows` (2.5.1's order Standard, High Flow, E3D High Flow): the extruder's own flow type only; a Hybrid extruder gets each type its `extruder_variant_list` entry names (`get_extruder_supported_nozzle_volume_types`; all three when it names none). `type` is the `nozzle_volume_type` value, `label` its translated name, `count` the current count (-1, no selection, when it is above `max`).
- `force_no_zero`: the extruder's flow is Hybrid, or the other extruder's total is 0.
- `nozzle_count.set` checks as 2.5.1's combo handler: with total = the sum of every row, `0 < total <= max` while an error shows hides it and enables Confirm; `total == 0` with `force_no_zero` shows "Error: Can not set both nozzle count to zero."; `total > max` shows "Error: Nozzle count can not exceed <max>."; both disable Confirm. Any other total leaves the error and Confirm as they were.
- `nozzle_count.confirm`: Hybrid sets Standard (clearing the extruder's other counts), then High Flow and E3D High Flow from the rows (0 for a missing row); any other type sets just its row (clearing the rest). Then the badges update and the slice is invalidated (`presets` event).

**Set filaments to use (the filament gear).** 2.5.1 opens the setup guide's filament page (`GuideFrame` `BBL_FILAMENT_ONLY`, resources/web/guide/23). The core gives the page as data; the app draws a native sheet.

| Command | Args | Result |
|---|---|---|
| `filaments.set.list` | `{machines?: [model], types?: [type], vendors?: [vendor]}` (filters; left out = all ticked) | `{machines: [{model, nozzles}], types, vendors, filaments: [{name, vendor, type, presets: [full names], models, selected, default, shown}], custom: [{id, name}], defaulted, stats, strings: {title, system, custom, error, filament_required, use_default}}` |
| `filaments.set.save` | `{names: [full preset names]}`: the `presets` of every ticked entry | `presets.state` plus `saved`, `canceled`; nothing ticked: `saved: false` and `notice: {title, text, question}` |

- List (22/common.js `SortUI`): `machines` = the models with a selected nozzle (the app config's vendors section). One entry per vendor + type + short name (the name before "@"), Generic vendor first, then by preset name; an entry holds every system filament preset of that name that fits a listed model++nozzle (or names no printer: `models` ""). `types` puts PLA, ABS, PET, TPU, PC first, `vendors` Generic first, then as met. `selected` = any of the entry's presets in the app config's filaments section; with none selected anywhere, `defaulted: true` and `selected` = `default` (`ChooseDefaultFilament`: the listed models' default materials). `shown` = `SortFilament` with the filters: type and vendor ticked, and a ticked `[model++nozzle]` in `models` (or `models` ""). `stats` = "checked / all [shown]" as the page's counter (the app recounts as the user ticks). `custom` = the user's own filament bases (not Generic), "[Action Required] " for a cloud copy, `update_custom_filaments`; Create / Edit are the app's Create Filament and Edit Filament flows.
- Save (`ResponseFilamentResult` + `user_guide_finish`: `GuideFrame::SaveProfile` + `apply_config`): the app config's filaments section becomes exactly those presets (`PresetBundle::apply_vendor_config`: @System substitution, saved), the presets reload, the ticked presets show in the filament combos and the unticked ones hide.
- Unsaved preset changes before the reload (`GUI_App::check_and_keep_current_preset_changes`, also used by the setup guide): when the filaments (or vendors) change and a preset is dirty, a new question `unsaved_presets` `{caption: "Configuration package changed", header: "The configuration package is changed in previous Config Guide", buttons: ["transfer", "discard", "save"], presets: [{type, preset, options: [{key, label, category, old, new}], can_save, needs_name, suggested_name}]}`. Answer `{action: "transfer" | "discard" | "save" | "cancel", selected?: {type: [keys]}, names?: {type: name}}`: Transfer keeps the ticked options and puts them back after the reload, Save saves them (a system preset under `names[type]`), Discard drops them, Cancel (or no answer) saves nothing (`saved: false`, `canceled: true`).
- Test: `Scripts/run-core-tests.sh -only "Nozzle variant:|Filament set:"` (bundled Qidi X-Plus 4 presets).

### The settings tabs' extruder variant switch (T19 / T39)

2.5.1's Printer and Process tabs have a switch above the pages (`Tab::m_extruder_switch`, a MultiSwitchButton) with one tag per extruder; the Filament tab has a variant combo (`m_variant_combo`) with one tag per `filament_extruder_variant` entry. The selected tag picks the column (vector element) every per-variant option of the tab shows and edits (`Tab::switch_excluder`). `update_all_extruder_variants` rebuilds every tab's switch after a nozzle flow change or another extruder count.

| Command | Args | Reply |
|---|---|---|
| `settings.variant` | `{type: "print"\|"filament"\|"printer", page?: title}` (page = the open page, as `settings.layout` names it) | `{type, kind: "switch"\|"combo", options: [tag], selection, enabled, shown, extruder, index, motion_index (printer only), keys: {key: column}, pages: [title], modified: [bool per tag], tooltip, sync: {shown, enabled}}` |
| `settings.variant.select` | `{type, selection, page?}` | the same state after the tag is picked (the columns follow) |
| `settings.variant.sync` | `{type, page}` (the open page) | the copy button (`Tab::sync_excluder`, T39): may ask `copy_parameters` (below); reply = the state + `copied: [key]` (empty after No or with nothing to copy), or + `info` "No modifications need to be copied." and `info_title` "Copy parameters" (2.5.1's information box; nothing asked) |

- `options` = `Tab::generate_extruder_options`. Process: one tag per extruder, "<name> <flow>", the name "T1".. (on a Bambu two-nozzle printer the short toolhead name of `get_toolhead_display_name`), the flow abbreviated (`SF`, `HF`, `TPU HF`, `E3D HF`, `XHF`); a Hybrid extruder gets two tags (SF and HF). Printer: one tag per extruder, "Extruder N" (Bambu: "Left Extruder" / "Right Extruder"), plus ": <flow>" when the extruders have nozzle variants (`support_different_extruders`). Filament: one tag per `filament_extruder_variant` entry, "<drive> <flow>".
- `enabled` (`IsThisEnabled`): Process with 2+ extruders that have nozzle variants; Printer also on any 2+ extruder printer; Filament with 2+ variants. `shown` = enabled and the page (or, without `page`, any page) has per-variant options (`update_variant_sizer_visibility`). `pages` = the pages that show it. `tooltip` = the icon's "Parameters with this icon can be configured per nozzle.".
- `keys` = the column each per-variant option of the tab edits now: send it as `config.set {type, key, value, index: keys[key]}` and read element `keys[key]` of `config.get` `values[key]`. Process: `print_options_with_variant`; Filament: `filament_options_with_variant` (column = the combo's selection); Printer: the Extruder page's per-variant options (`printer_options_with_variant_1`) at `index`, its other options (nozzle_diameter, extruder_offset, ...) at `extruder`; Motion ability's limits (`printer_options_with_variant_2`, a normal/silent pair per variant) at `motion_index` (+1 for the silent value). Options not in `keys` take no column. `index` = `get_index_for_extruder` of the selected extruder and its tag's flow (a config without that variant: the extruder's first variant, as slicing does).
- `config.get`'s `enabled` / `visible` / `reasons` of the Process and Filament tabs, and the Filament checks after `config.set` (nozzle temperature range, adaptive PA model), now read the selected column (TabPrint's `toggle_print_fff_options(config, variant)`, `TabFilament::selected_variant_index`). They read column 0 before.
- `modified[i]` (`update_extruder_switch_colors`): tag i has an option of the open page that differs from the saved preset in its column; only on Speed, Motion ability, Filament, Setting Overrides, Multimaterial and the printer's Extruder page (else all false), as 2.5.1.
- When the switch rebuilds (`Tab::update_extruder_variants`): `presets.nozzle_flow {extruder}` selects that extruder's tag on the Process and Printer switches (`update_all_extruder_variants(extruder)`); another printer or extruder count rebuilds all three, and a newly loaded print / filament preset its own tab (`load_current_preset`): the Process / Printer switch then selects its first tag (`MultiSwitchButton::SetOptions` drops the selection), the Filament combo keeps its tag when it still exists. A tag whose extruder is Hybrid also sets which sub-nozzle (SF / HF) the extruder's column means.
- `sync` = the copy button next to the switch (`m_extruder_sync`); `enabled` = `Tab::extruder_sync_enabled` (Filament: the combo is enabled; the printer's Extruder page: 2+ extruders; otherwise another extruder with the same drive and the selected flow). Pressing it: `settings.variant.sync`.
- `settings.variant.sync` (2.5.1 `Tab::sync_excluder`): the open page's modified values in the selected tag's column go to the other columns that can take them: Process / Printer pages to the extruders with the same drive and the selected tag's flow (or Hybrid), the printer's Extruder page to every extruder (its per-variant options only to those same-drive ones), the Filament tab to the filament's other nozzle variants. Motion ability copies the (normal, silent) pair. An option is offered when its source value is modified and some target column differs. Question `{kind: "copy_parameters", type, page, title ("Modify parameters of <targets>"), message (Bambu two-nozzle: "Do you want to modify the following parameters of the <targets> to that of the <source>?" with the nozzle names lower case; else "Do you want to copy the following parameters of <source> to <targets>?" with the tags), columns: [tag per column], source (the source column), column_boxes (a box on each target column title: 3+ columns), options: [{key, label, category, group, cells: [{column, index (-1 = no value there: empty cell), value?, check?}], multiline?, color?}], strings {settings, yes, no, compare}}`. `check` is absent on the source cell, `false` on a target that already has the value (no box drawn, its space kept), `true` on a differing target (box ticked); rows in tab order, grouped by category then group; a category / group / row box ticks every box under it (UnsavedChangesDialog sync mode). Buttons: Yes (first) / No. Answer `{action: "yes" | "no", selected?: [{key, column}]}` (the ticked cells; no `selected` = every box as opened). Yes applies the source value at each ticked cell as tab edits (one `config.set` per option).
- Not ported: the plate and object settings tabs' switch (the core's object settings have none).
- Test: `Scripts/run-core-tests.sh -only "Settings variant switch"` (Bambu Lab H2D 0.4 enabled for the test).

### The printer tab's rules around the nozzle diameter (T60, 2.5.1 TabPrinter / Tab::on_value_change)

All through `config.set {type: "printer", ...}`; the reply is the usual `config.get` result, and a `presets` event follows when the process or filament columns change.
- `nozzle_diameter` with an `index` on a Single Extruder Multi Material printer with several columns (not Bambu Lab): the nozzle is shared, so a value unlike the others' asks "Nozzle diameter" (Yes / No). Yes gives every extruder the new value, No puts the edited one back to the others' value.
- `extruders_count {value: "n"}` sets the number of extruders: the per-extruder options and the process columns for each tool follow, and on a multi-tool printer the filament list too (one filament for each extruder). One extruder left clears the plates' filament maps.
- `single_extruder_multi_material`: off also turns `purge_in_prime_tower` off; on leaves one extruder.
- Bambu Lab printers with several extruders: `min_layer_height` / `max_layer_height` set with an `index` go to every column.
- `parallel_printheads_count` and `parallel_printheads_bed_exclude_areas` (with `support_parallel_printheads` on): `bed_exclude_area` becomes the area listed for that count, or empty.

### The sidebar's filament colour (T38)
- `presets.filament_color {slot, color}` or `{slot, colors: [hex...], gradient?: bool}` (2.5.1 PlaterPresetComboBox
  show_default_color_picker + sync_colour_config + on_filament_color_changed): colours canonical upper case "#RRGGBB"
  ("#RRGGBBAA" only when not opaque). Unchanged: nothing written, `changed: false`. Else filament_multi_colour = the colours
  joined by spaces, filament_colour = the first, filament_colour_type "0" gradient / "1" multi colour; flushing volumes
  recalculated unless the pref auto_calculate_flush is "disabled"; mixed slots' colours follow. A mixed slot or a bad
  colour/slot -> error. Reply: presets.state + `changed` + `color` (as below).
- `presets.filament_color_get {slot}` -> `{slot, primary, colors, gradient}` (filament_color_picker_value): the picker's
  starting value.
- `presets.filament_official_colors {slot}` -> `{slot, official, type, colors: [{code, name, colors: [hex...], kind: "single"|"multi"|"gradient"}],
  current}` (T70, 2.5.4 FilamentPickerDialog): Bambu's own colours for a slot whose filament's name starts with "Bambu" and is
  in `filaments_color_codes.json`, in the dialog's order; `current` is the index of the slot's colour, -1 = a custom one.
  `official: false`: the plain picker. A choice goes back through `presets.filament_color {slot, colors, gradient}`.
- `presets.state.filaments[]` has `colors` and `gradient` when the slot has more than one colour.

### The sidebar's filament menu, edit button, flushing volumes, mixed filaments, Create printer (T38)

**Edit button of a filament slot** (2.5.1 `Sidebar::init_filament_combo`, `show_SEMM_buttons`). `filaments.state` adds `edit_button {menu, icon, tooltip}`: `menu: true` (icon "menu_filament") on a SEMM or BBL printer with 2+ physical slots, else `false` (icon "edit"); tooltip "Click to edit preset". `editing` = the slot the Filament tab edits (0 at start, -1 when unbound).

| Command | Args | Result |
|---|---|---|
| `menu.get` | `{filament: slot}` (a physical slot) | `{kind: "filament", slot, items}` (the menu below); without a menu: `{kind: "none", slot, items: [], edit: "filament_edit:<slot>"}` (run `edit` at once) |
| `menu.get` | `{combo: "filament" \| "printer" \| "print"}` | `{kind: "combo", type, items}`: the combo's last entries, after its presets (icon "edit_preset_list") |
| `menu.run` | `{id}` from those items | below |
| `filaments.edit` | `{slot}` | `switch_to_tab`: the Filament tab shows the slot's preset (`presets.select`, which may ask `unsaved_changes`) and edits that slot. `presets.state` + `edit: true`, `slot`; Cancel: `edit: false`, `canceled: true` |

- Filament menu (`create_filament_action_menu`), in order: **Edit** (`filament_edit:<slot>`, always on) -> `filaments.edit`, reply + `ui: "filament_settings"` (open the Filament settings); **Merge with** (submenu, on when the printer is SEMM/BBL with 2+ slots): one child per other slot, mixed ones too, `{label (preset name or "Filament N"), id: "filament_merge:<slot>:<to>", slot, color, colors}` -> `filaments.merge` (2.5.1 `change_filament`: a mixed target that uses this slot asks first); **Decompose Color** (`filament_decompose:<slot>`, on with 2+ physical slots) -> `filaments.decompose` (question `color_decompose`); separator; **Delete** (`filament_delete:<slot>`, tooltip "Delete this filament", on with 2+ physical slots on a SEMM/BBL printer) -> `filaments.delete`. Replies: `{presets, project}` as those commands.
- The Filament tab and slots (`Sidebar::update_presets`): a preset chosen in the Filament settings goes to the slot `editing` names; with none bound only a single filament follows. Merge/Delete of the bound slot unbinds it (`editing: -1`).
- Combo entries: filament "Add/Remove filament" (`combo:filaments` -> `{ui: "filament_set"}`: the sheet of `filaments.set.list`); printer "Select/Remove printers (system presets)" (`combo:printers` -> `{ui: "printer_wizard"}`: `vendors.*`) and "Create printer" (`combo:create_printer` -> `{ui: "create_printer"}`: below). Show them as the last rows of the combo, apart from the presets.

**Flushing volumes** (the "Flushing volumes" button, shown on a SEMM/BBL printer with 2+ slots; 2.5.1 `open_flushing_dialog` + `WipingDialog`; iOS has no web dialog host, so the app draws the table natively from the page's data):

| Command | Args | Result |
|---|---|---|
| `flushing.init` | `{}` | `{table: {extruder_num, filament_colors (physical slots), flush_volume_matrixs: [[p*p row-major, from row to column] per extruder], default_matrixs (the calculated ones), flush_multiplier: [per extruder], min_flush_volumes, max_flush_volumes, min_flush_multiplier 0, max_flush_multiplier 3, is_dark_mode}, text: {the page's labels and tips}}` |
| `flushing.update` | `{extruder_id}` | `{extruder_id, matrix}`: "Re-calculate" (FlushVolCalc over the colours; diagonal 0) |
| `flushing.store` | `{raw_matrix: [[p*p] per extruder], flush_multiplier: [..], number_of_extruders}` | OK: every value clamped to 0..max/multiplier, written to the project's matrix (mixed slots untouched) and multiplier, the slice invalidated; `presets.state` + `filaments_state` (its `flush_modified` = the button's warning, 2.5.1 `is_flush_config_modified`: true for any `flush_multiplier` other than 1, so also on a fresh project, whose multiplier is PrintConfig's 0.3 default unless the printer has a remembered one (`PresetBundle::load_selections`)) |
| `flushing.close` | `{}` | Cancel |

- Auto calculation (preference `auto_calculate_flush`, default "all"): a colour change recalculates that slot's row and column unless "disabled"; "all" also on a slot's preset change and a printer change. Mixed slots never flush (the table lists physical slots only).
- Compared with the desktop app (the core's stored matrix sliced by the desktop CLI: same matrix, multiplier, filament per extruder).

**Mixed filaments** (2.5.1 `Sidebar::update_mixed_filament_list` / `add_mixed_filament`): `filaments.state` adds `mixed_panel {add_shown, title_shown, add_enabled, strings {add_button "Add Mixed Filament", title "Mixed Filament", remove_last, remove_all, add}}`: the wide add button when there are 2+ physical slots, no mixed one and room left; once a mixed slot exists, the title row with remove last (`mixed.delete_last`), remove all (`mixed.remove_all`, asks "Remove all N mixed filaments?"), add (`mixed.add`, enabled with room left). `mixed.add` / `mixed.edit {index}` ask `mixed_filament` (events.md); a cancelled answer adds nothing. Rows: `filaments.state` `mixed[]` (`index` = the slot, after every physical slot; `components` 1-based physical slots; `ratios` fractions; `color` the blend; `broken`). A physical slot added later goes before the mixed ones (their components keep their numbers).

**Create printer** (`CreatePrinterPresetDialog`): `create_printer.open {}` -> `{vendors, models {vendor: [model]}, printers, nozzles ["0.2 mm", ...], preset_vendors, preset_vendor, preset_models, preset_model, template_enabled, from_template, filaments [{name, checked}], processes [{name, checked}]}`; `create_printer.page1 {type: "printer"|"nozzle", vendor, model | custom_printer, custom_vendor, custom_model, printer (nozzle type), nozzle | custom_nozzle, nozzle_value, bed_x, bed_y, origin_x, origin_y, height, bed_model?, bed_texture?}` -> state + `ok` (false after the dialog's message; `closed: true` when an existing system printer was chosen instead); `create_printer.page2 {from_template?, vendor?, model?}` -> state (the presets to clone); `create_printer.create {filaments: [names], processes: [names]}` -> `{ok, edit}`: the printer "<vendor> <model> <nozzle> nozzle" with the printable area/height, filament and process clones "<preset name before " @"> @<printer>" (PresetCollection::clone_presets_for_printer); an empty filament or process choice -> message, `ok: false`; the same name asks to overwrite; `edit: true` = "Printer Setting" pressed (open the printer settings); `create_printer.close`.
**Create filament** (T19, `CreateFilamentPresetDialog`; opened where 2.5.1 calls `Plater::priv::on_create_filament`: the filament set's custom tab and the guide's `create_filament` close): `filament_create.open {}` -> `{title "Create Filament", strings {basic, vendor, custom_vendor, custom_vendor_hint, type, serial, serial_hint, presets, preset}, vendors (sorted, ignoring case), vendor (the combo label: "Select Vendor" until chosen), custom_vendor (bool: "Can't find vendor I want"), custom_vendor_name, types, type ("Select Type" until chosen), serial, modes ["Create Based on Current Filament", "Copy Current Filament Preset "], mode 0|1, preset_text, presets (mode 0: the filaments of the type), preset ("Select Filament Preset" until chosen), presets_shown (false in mode 1), printers [{printer, checked, preset} | mode 1: {printer, checked, presets, preset, label}], disallowed (characters the vendor and serial fields refuse), max_length 50}`. `filament_create.set {mode?, custom_vendor?, vendor?, custom_vendor_name?, type?, serial?, preset?, printers? [{index, checked?, preset?}]}` -> state; applied in that order, as the dialog's handlers (a type or preset change rebuilds `printers`; a mode-1 row's `preset` ticks it); a value not in its list throws. `filament_create.create {}` -> `{ok: false}` after the dialog's Info message (exact 2.5.1 texts: vendor, custom vendor, "Bambu"/"Generic", type, serial, disallowed characters, spaces only, numeric vendor, nothing ticked; the existing-name question answered No), or `{ok: true, name "<vendor> <type> <serial>", filament_id, created ["<name> @<printer>", ...]}` after "Filament Created Successfully"; the dialog closes and a `presets` event follows. `filament_create.close {}`.
- Test: `Scripts/run-core-tests.sh -only "Sidebar filaments: 2.5.1|Create printer: 2.5.1|Create filament: 2.5.1"` (bundled presets' copies in the test data).
**Edit filament** (T19, 2.5.1 `EditFilamentPresetDialog` + `CreatePresetForPrinterDialog`, upstream code compiled; opened where 2.5.1 builds it: the guide's custom filament list (`modify_custom_filament`, below) with that filament's id). `filament_edit.open {filament_id}` -> `{title "Edit Filament", strings {basic, vendor, type, serial, presets, add "+ Add Preset", edit "Edit Preset", delete "Delete Preset", delete_required "[Delete Required]", note}, buttons {delete "Delete", ok "OK"}, delete_required_url, filament_id, name, vendor, type, serial (a serial over 40 bytes shows its first 20 and "..."), serial_full, printers [{printer, presets [{name, delete_required, selected}]}] (2.5.1's order: a printer per row, its presets of this filament id; `delete_required`: a base preset with a cloud base id, show "[Delete Required]" linking `delete_required_url` instead of the buttons), note_shown (one printer with one preset: show `strings.note`), add_open}`. `filament_edit.state {}` -> state; throws "the Edit filament dialog is not open" when closed.
- `filament_edit.delete_preset {printer, index}` -> state + `deleted`: the row's Delete Preset. A base preset that others inherit is refused with an error message (title "Delete Preset", "Presets inherited by other presets cannot be deleted\nThe following preset(s) inherit(s) this preset." plus the list). Otherwise it asks (`ask` message, buttons Yes/No) "Are you sure to delete the selected preset?\nIf the preset corresponds to a filament currently in use on your printer, please reset the filament information for that slot." (a base preset; "Are you sure to delete the selected preset?" for an inheriting one), titled "Delete preset"; the selected filament preset goes through 2.5.1's Filament tab instead (`Tab::delete_preset`, titled "Delete Preset", the same base text, else "Are you sure you want to delete the selected preset?"). No keeps it (`deleted: false`). Deleting the last preset leaves the dialog open with an empty list (2.5.1: the filament is gone after the dialog closes).
- `filament_edit.edit_preset {printer, index}` -> `{ok: true, closed: true, edit, just_edit: true, editing_filament_id, presets}`: the dialog ends (wxID_EDIT) and the preset is selected (`presets` = the `presets.select` reply); open the filament settings for it, and when they close with `editing_filament_id` set, open this dialog again for that id (2.5.1's ParamsDialog does so). A row that does not exist -> `{ok: false, state}`.
- `filament_edit.delete_filament {}`: the Delete button. Warns (`ask` message, Yes/Cancel) "All the filament presets belong to this filament would be deleted.\nIf you are using this filament on your printer, please reset the filament information for that slot.", titled "Delete filament". Cancel -> `{ok: false, state}`; Yes deletes every preset (inheriting ones first) and closes -> `{ok: true, closed: true}`.
- `filament_edit.close {}` -> null: OK or the close box. A `presets` event follows every close (2.5.1's on_modify_filament refresh).
- **+ Add Preset**: `filament_edit.add_preset.open {}` -> `{title "Add Preset", strings {heading "Add preset for new printer", printer "Printer", filament "Copy preset from filament"}, buttons {ok, cancel}, printers (every visible base printer with a filament preset of this type to copy, 2.5.1's order, this filament's own printers included), printer, filaments, filament}` (no printer chosen at first). `filament_edit.add_preset.set {printer?, filament?}` -> that state; a printer fills `filaments` with its compatible filament presets of this type (the first one chosen); throws "unknown printer" / "unknown filament preset". `filament_edit.add_preset.ok {}` -> Edit state + `ok: true` after the clone "<filament name> @<printer>" (`PresetCollection::clone_presets_for_filament`), or `{ok: false, add}` after 2.5.1's message: no preset chosen, "The filament choice not find filament preset, please reselect it" (title "Orca Slicer - Info"); an existing name asks "Some existing presets have failed to be created, as follows:\n<names>\nDo you want to rewrite it?" (Yes overwrites, No keeps the dialog). `filament_edit.add_preset.close {}` -> Edit state.
- **Guide** (`guide.message`): `request_custom_filaments` now returns the custom filament list (`custom_filaments`: the user's root filaments by id, as 2.5.1's `update_custom_filaments`), in its `HandleStudio` script; `modify_custom_filament {id}` -> `{close: "modify_filament", filament_id}`: close the guide and call `filament_edit.open` with it.
- Test: `Scripts/run-core-tests.sh -only "Edit filament: 2.5.1"`.

### The unsaved changes dialog's Old/New values; New/Open project with modified presets (T23)

2.5.1's `UnsavedChangesDialog` (update_tree + update_list) and `Plater::new_project` / `load_project`. No new command; the questions `unsaved_changes` and `unsaved_presets` (events.md) carry the dialog's rows in full.

- **Rows** (`options` of `unsaved_changes`, `presets[].options` of `unsaved_presets`): `{key, label, category, group, old, new, multiline?, extruder?, color?, checkbox?}`, one per changed option as the dialog lists it. `old`/`new` = upstream `get_string_value` (ConfigValueFormatter, compiled unchanged): enums by their label ("Gyroid"), percents with "%" ("37%"), floats without trailing zeros and without units (2.5.1 shows no "mm"), one row per changed vector index (`key#n`, the value at that index), colours as text ("#FF0000"; `color: true` marks a colour option so the app may add a swatch), whole-list options (compatible printers, bed shape, thumbnails) as upstream joins them, "N/A" for a nil value. `label` = the option's full label (else its label); `category` = the settings page ("Strength"), with 2.5.1's extruder/variant naming ("Extruder 2", "Left Extruder" on a BBL printer, "Direct Drive High Flow: Extruder" when several variants of one option changed); `group` = the option group ("Walls"). Rows come in the settings pages' order, grouped by category then group (first met first): show a category header, a group header, then the rows. Options on no settings page (printer_settings_id, inherits, ...) are not listed. A printer whose extruder count changed gets an "Extruder count" row (`key: "extruders_count"`, category "General", group "Capabilities", `checkbox: false`: no tick box, never in `selected`). `multiline: true`: a value has line breaks (upstream's compare button; the app also shows it when a value does not fit its 150 pt column). `extruder`: the row's extruder number on a multi-extruder printer.
- `unsaved_presets` presets come in 2.5.1's order (printer, filament, print), each with `title` ("Printer settings", "Material settings", "Process settings", the type header with its own tick-all box) and `project` (a project preset: Save keeps it in the project unless the answer's `to_project` says otherwise). Both questions add `title` (the window title: `caption + ": unsaved changes"`, or "Transfer or discard changes"), `message` (the dialog's action line) and `strings {settings, old_value, new_value, remember, transfer, discard, save, dont_save, compare}`.
- Buttons of `unsaved_presets`: any of `transfer`, `discard`, `save`, `dont_save` (Discard labelled "Don't save"), `remember` (show "Remember my choice."). Answer `{action, selected?: {type: [keys]}, names?: {type: name}, to_project?, remember?}`. `remember: true` with a remember box stores the choice (app config `save_preset_choise`, cleared by Preferences); a stored choice answers later dialogs without asking, as 2.5.1 (`(1 << choice) & (buttons | DONT_SAVE)`: a remembered Save names no presets, so nothing is saved and the changes are dropped, as upstream).
- **New Project** (`project.new`): after the project question (unchanged), modified presets ask `unsaved_presets` `{caption: "Creating a new project", header: "Some presets are modified.\nYou can keep ...", buttons: ["transfer", "discard", "remember", "save"]}` (no `save` when the project was just saved). Transfer keeps the changes in the new project (the ticked options come back over the reset), Discard drops them, Save saves them as presets, Cancel keeps the project (`canceled: true`). The new project then drops the old project's embedded presets (`reset_project_embedded_presets`). `skip_confirm: true` asks nothing, as before; **`skip_confirm: true, check_presets: true, saved: Bool`** = the app asked about the project itself: only the presets are asked (`saved: true`: the app's question saved the project, so no Save button).
- **Open Project** (`project.load` with `new_project: true`): unless the project question saved the project, modified presets ask `unsaved_presets` `{caption: "Load project", header: "Some presets are modified.", buttons: ["save", "discard", "remember"]}`. Save saves them, Discard goes on (the loaded project's settings replace them), Cancel loads nothing (`canceled: true`).
- Test: `Scripts/run-core-tests.sh -only "unsaved project"` (3 tests).

### Export Preset Bundle (T42, ExportConfigsDialog; ExportBundle.cpp)
| Command | Args | Returns |
|---|---|---|
| `bundle.state` | `{}` | `{title, types: [{key, label, description, hint, items: [name]}], presets_label, include_bed, none_selected, hint_bundle, hint_filament, hint_process}`. `key`: preset_bundle, filament_bundle, printer_preset, filament_preset, process_preset. `hint`: 2.5.1 select_curr_radiobox's text under the list for that type (the old `hint_*` keys stay until the app moves). process_preset `items`: only system base printers holding a user process preset (2.5.1) |
| `bundle.export` | `{type, items: [name], dir, include_bed?}` | `{ok, canceled, message}` (show_export_result text) |

### Publish 3MF (T42, PublishSettingsDialog; PublishDialog.cpp)
File > Publish 3MF... (2.5.1 MainFrame::publish_project; enabled as Export 3MF, `can_export_model`). The core runs 2.5.1's dialog model, selection, filter and result; the app draws it from the state.

| Command | Args | Result |
|---|---|---|
| `publish.open` | `print`, `filament`, `printer`: the app's settings pages `[{title, groups:[{title, icon, options:[[opt_id, key, idx]]}]}]` (opt_id `key` or `key#idx`; `idx` -1 for a scalar, "extruder_idx" -> 0; custom-drawn options left out) | state + `strings` (title, message, hint, buttons) + `file_name` ("<project>.published.3mf"). Pre-checked from the session's last selection or a loaded published 3MF; a file without the per-extruder process layout selects a process key on every extruder (2.5.1 `legacy_process_selection`). |
| `publish.action` | `what`: `check {row, value}` / `enable {category, value}` / `full {category, value}` / `select_all {value}` / `select_visible {value}` / `filter {text}` / `pseudo {selected}` / `text_mode` / `outer {index}` / `inner {section, index}` / `mixed {section, index}` | state |
| `publish.ok` | — | `{ok}` (false after the mixed filament warning is declined); the app then asks where to save |
| `publish.cancel` | — | null |
| `publish.export` | `path`, `recent?` (the user's document for the recent list) | `{ok}` |

State: `{sections:[{title, icon, categories:[{title, rows/subs:[{title, icon, rows:[{index, key, label, value, unit, kind, checked, enabled, bold}]}], indicator, ...}], mixed, selected_inner, selected_mixed, indicator, switch?, switch_selected?, page_tabs?, variant_inners}], selected, filter, pseudo, filter_mode}`.
2.5.1 layout of the Process section: `categories` is the selection model and is not drawn as a strip; draw `page_tabs` (`[{inner, indicator}]`, `inner` = position in `categories`) as the tab strip, and with two or more extruders the `switch` (options, `switch_selected`; one per `variant_inners` entry) below it. Picking a page tab or switch option: `publish.action {what:"inner", section, index: inner}`. Other sections draw `categories` as before.

### Open Speed Dial (T25, SpeedDialWebDialog; SpeedDial.cpp + WebDialogs.cpp)
2.5.1 MainFrame "Open Speed Dial" (View menu and its shortcut). The core runs 2.5.1's ActionRegistry (built-in commands of
NativeCommands, the settings, the plates, the recent projects; favourites, frecency and the recent row saved in the app
config's `speed_dial` section) and SpeedDialWebDialog's page commands; the app shows the page `web/dialog/SpeedDial/index.html`
from `OrcaCoreResources` like the other web dialogs. Plugin actions: see "Plugins (T78)".

| Command | Args | Result |
|---|---|---|
| `speeddial.settings` | `rows`: the app's settings rows `[{key, type: "print"\|"filament"\|"printer", title, title_en, page, page_en, group, group_en, full_label?, full_label_en?, mode: "simple"\|"advanced"\|"expert"\|"develop", icon?, tooltip?, wiki?}]` (Sidebar::settings_index) | null; send it before `webdialog.open` and again when the settings pages change; each row becomes a setting action (`wiki` -> its help link) |
| `webdialog.open` | `{name: "speed_dial"}` | `{name, url, title: "", script}`. 2.5.1 draws a borderless 540 pt wide panel over the main window that follows the page height and hides when it loses focus: the app shows it as a floating panel and closes it with `webdialog.close {name: "speed_dial"}` |
| `webdialog.message` | `{name: "speed_dial", message}` | `{scripts, closed, height}`: `height` is the page's content height (its `resize` message) for the panel; `closed: true` after a run (the dial hides first, as 2.5.1) |
| `speeddial.toggle_developer_mode` | — | the toast text ("Developer mode enabled." / "Developer mode disabled."); the app runs it for `speed_dial_run {key: "toggle_developer_mode"}` |

Events while it runs: `speed_dial_run {key, param}`: the app runs the command as its own menu or toolbar does. `key` is a 2.5.1
NativeCommands key (`slice_and_preview`, `load_project`, `save_project`, `save_project_as`, `open_preferences`, `mode_simple`,
`mode_advanced`, `mode_expert`, `toggle_developer_mode`, `export_gcode`, ... 75 of them; `sync_ams` and `reset_window_layout` are
left out), `plate_goto` with `param` = the 0-based plate index, or `open_recent_project` with `param` = the path. A setting action
sends `jump_to_option {key, type, category}` (open that settings page at the option). A setting the current mode hides asks
first (`message` question, 2.5.1 text "\"%s\" is a %s setting. Switch from %s mode to %s mode to edit it?", or the Developer one)
and then sends `mode_changed`. A run's message (if any) comes as `toast`.


### Opening G-code and the app's data folder (T42, T51)

- **Dropped G-code files in `project.load`** (`dropped: true`; 2.5.1 Plater::load_files; `.gcode`, `.g`): one alone opens in the preview (`only_gcode` in `project.state`).
  Two or more, or one together with models, load nothing: a `message` question titled "G-code loading" ("Only one G-code file can be opened at a time." or
  "G-code files and models cannot be loaded together!"), then `canceled: true`.
- **Stored paths follow the data container.** iPadOS moves the app's data folder with each update or reinstall. At start the core rewrites the paths it stored
  (the last session's backup, the recent projects, the last used folders) to the container of this launch, so `project.restore_check` and `home.recent` name files that exist.
- **Restoring the last session's project** (`project.restore {restore, silent?}`): a backup holds only the objects added or changed since the project was opened or
  saved; the importer reads the others from the file named in the backup's `origin.txt` (2.5.1 bbs_3mf.cpp). That is the app's working copy or the save's temporary
  file, gone by then, so the core keeps its own beside the backup: `origin.3mf` (a clone), written when a project is opened or saved, and `project.json` (name and
  document). The app need not keep the file it handed to `project.load` or `project.save`. The reply is `project.state` with `document`: the user's file of the project
  (`recent` of the load or save; empty for a new project, or when nothing came back), which Save writes again. `silent` leaves out the messages shown when the project
  was opened. A restore that fails is not offered again.
- **`project.restore_check {saved?}`** -> `{available, unsaved?, title?, message?}`: `unsaved: true` with the question's title and message for unsaved changes. With
  `saved: true` a project without unsaved changes counts too (`unsaved: false`, no text). The app asks for it when iPadOS ended it in the background: that is no crash, so
  the project comes back without a question. Until `project.restore` or a check that finds nothing, the last session's backup folder stays the one to offer.
- **`project.backup_now {}`**: queues a backup of the unsaved project behind the pending backup tasks (never written directly: a removal queued by a save would delete it).
  The app calls it when it goes to the background, since iPadOS may end it there without a clean exit.
- **New Project and opening a project** take over the whole project (2.5.1 `Model::load_from`): the project information, the attached files and the backup folder.
  Opening a 3MF into a project that has objects (`load_config` without a new project) keeps the current ones.

### The Home page and the Project tab (T44; Home.cpp, ProjectInfo.cpp)

ProjectInfo.cpp is compiled for iOS since T44 (core 2026-12-16; before that `projectinfo.*` answered "unknown command"); `projectinfo.open` names `OrcaCoreResources/web/model/index.html`, now bundled.
Both are 2.5.1's own web pages (`resources/web/homepage`, `resources/web/model`) in a web view; the app forwards each page
message string to the core and runs the `scripts` it gets back.

| Command | Args | Result |
|---|---|---|
| `home.open` | `{}` | `{url, script}`: the Home page (`?lang=` the language) and the user script with its strings (WebViewPanel) |
| `home.message` | `{message: "<the page's JSON string>"}` | `{scripts: [js…], action?, path?, folder?, url?}` (GUI_App::handle_web_request). `get_recent_projects`: a script with the list (as `home.recent`). `homepage_newproject` / `homepage_openproject`: `action` `new` / `open`. `homepage_open_recentfile {path}`: `action: "open_recent"`, `path` (the app loads it as Open Project); a missing file asks the `message` question "The project is no longer available." (caption "Error", OK) and **stays in the list** as in 2.5.1 (it removes only on wxID_YES, which its OK button never returns); an empty path = `open`; digits or `http…` paths do nothing. While a slice runs, new/open/open-recent ask the info question "new or open project file is not allowed during the slicing process!" (caption "OrcaSlicer - Open Project") and give no action (GUI_App::request_open_project). `homepage_delete_recentfile {path}`: removes that entry (the file stays; an empty path clears all) and sends the list. `homepage_delete_all_recentfile`: clears the list, sends it. `homepage_explore_recentfile {path}` **[new action]**: `action: "show_folder"`, `path`, `folder` (desktop_open_any_folder: show the folder with the file, e.g. in Files). `homepage_open_cloud` / `homepage_close_cloud`: `action` `open_cloud` / `close_cloud` (the Orca Cloud pane). Login rows: see Orca Cloud. |
| `home.recent` | `{}` | `[{project_name, path, published: "1"\|"0", time, image?}]` (MainFrame::get_recent_projects): `time` local "YYYY-MM-DD HH:MM:SS" or "File is missing"; `image` the 3MF thumbnail as a data URI; `published` from the 3MF (the badge) |
| `projectinfo.open` | `{}` | `{url, script}`: the Project tab page and its strings |
| `projectinfo.message` | `{message}` | ProjectPanel::OnScriptMessage. `request_3mf_info`: `{scripts: ["HandleStudio({command: show_3mf_info…})"]}` or `clear_3mf_info` when the 3MF has no info and no files. `edit_project_info`: `{edit: true}` (show the editor). `open_3mf_accessory {accessory_path}`: `{open: path}` only for a file inside the project's auxiliary folder; a name that is not a plain document, image or model (2.5.1 is_safe_to_open_file_name) first asks the `message` question "\"%s\" is not a plain document, image or model file. …Open it anyway?" (caption "Open attachment", Yes/No); otherwise `{}` (desktop_open_project_attachment) |
| `projectinfo.reload` | `{}` | `{scripts}` as `request_3mf_info` (after load / save / edits) |
| `projectinfo.aux` | `{}` | the editor (AuxiliaryPanel): `{designer, model_name, description, license, licenses, folders: [{folder, files: [{path, name, stem, image, cover}]}], labels}` |
| `projectinfo.aux_set` | `{what: "designer"\|"model_name"\|"description"\|"license", value}` / `{what: "add", folder, paths, names?}` / `{what: "delete"\|"cover", path}` / `{what: "rename", path, name}` | the editor state. `rename` refusals carry `notice` with 2.5.1's text (illegal characters, "(modified)" suffix, "already exists", empty, leading/trailing space); 2.5.1 computes it but shows nothing (its dialog is commented out) and keeps the rename field open. `cover`: `thumbnails` [{path, width, height}] + `source` for the app to scale into |

## Keyboard Shortcuts (T46, 2.5.1 Shortcuts.cpp ShortcutRegistry + KBShortcutsDialog / ShortcutCaptureDialog)

Bindings live in the core's ShortcutRegistry (saved in the app config, as 2.5.1). Chords are `KeyChord::to_string()` texts;
a key press is `{key, mods, char?}` (wx key code, `wxMOD_*`, `char: true` for the char event of shifted punctuation).

| Command | Args | Reply |
|---|---|---|
| `shortcuts.table` | `{}` | `{global|plater|preview|objectlist|painting: {"key,mods": {key, step, repeat}}}`: every chord that matches per context, the stepping ones with Shift/Ctrl added |
| `shortcuts.labels` | `{}` | `{config key: "Ctrl+N"}`, empty for an unbound shortcut (menu labels and tooltips) |
| `shortcuts.match` | `{key, mods, char?, context?}` or `{chord, context?}` | `{key, step_modifiers, repeatable}` or null: Global first, then `context` (default `plater`) |
| `shortcuts.pages` | `{}` | the dialog: `{title, edit, reset, preferences, locked, pages: [{title, caption, context, rows: [{section, kind: shortcut|fixed|mouse, description, keys, shortcut?, customized?, preference?}]}]}`; a `mouse` row's `preference` opens Preferences at that option (kbdlg.mouse_prefs) |
| `shortcuts.capture_open` | `{shortcut}` | `{title, prompt, unbind, chord, label, status, error, ok}` (ShortcutCaptureDialog) |
| `shortcuts.capture` | `{shortcut, key, mods, char?}` | the same state after the key press (`status` names a conflict, `error` true for a system/unusable key, `ok` = OK enabled); null for a press the dialog ignores |
| `shortcuts.apply` | `{shortcut, chord}` (`chord: ""` = Unbind) | null. A chord in use asks first: question `{kind: "message", caption: shortcut name, message: "<keys> is assigned to <names>. Reassign it to <name>?", icon: "question", buttons OK/Cancel}`; OK unbinds the others and binds, Cancel changes nothing |
| `shortcuts.reset` | `{shortcut}` | null; the default chord back, with the same question when another shortcut now holds it |

After every `shortcuts.apply` / `shortcuts.reset` that changed a chord the core sends the event `shortcuts` (`{}`,
GUI_App::on_shortcuts_changed). The app then rereads `shortcuts.table` and `shortcuts.labels` and rebuilds the menu bar, the
menus' key texts and the toolbar tooltips; the 3D view, preview, painting and object list look every key up in that table
(T67). Digits, Esc and Z in the painting tools stay fixed, as in 2.5.1.

App dispatch of matched keys (MainFrame::dispatch_shortcut): `go_to_home|go_to_prepare|go_to_preview|go_to_device|go_to_multi_device|go_to_project|go_to_calibration`
select that tab (no default key; bindable in the dialog; Device falls back to the web Device page); `tab_next` / `tab_previous`
(default Ctrl+Tab / Ctrl+Shift+Tab) cycle the tab bar with wrap-around, skipping a tab that refuses the switch.
`toggle_belt_raw_gcode` (B, Preview, and the view menu's last item) switches a belt print between the designed view and the
raw G-code (`previewSet {belt_raw}`, T65); nothing unless the preview is a belt view (GLCanvas3D: `is_belt_view()`).

## Calibration (T41, Core/src/Calibration.cpp; 2.5.1 calib_dlg.cpp, Plater::calib_*)
- `calib.dialog {kind}` → `{kind, title, fields, wiki, ok, wiki_label}`. Kinds: `pa, temp, max_flowrate, vfa, retraction, is_freq, is_damp, cornering, flowrate`. Each field has `kind`, `section` (the title of its box) and, but for a note, `key`, `label`, `value`:
  - `text` `{value: string, unit, tooltip, enabled?}`; an empty label is the second box of the row before it (X Start / End).
  - `radio` `{options, value: index, option_tips?}` (a tip on an option: it can't be picked); `menu: true` with `icons` is a drop-down list.
  - `check` `{value: bool, tooltip}`; `note` `{label}`.
- `calib.update {kind, values, changed?}` → `{values, enabled}`: what a choice changes. `pa`: the numbers for the extruder type and method (also at every opening); `temp`: the filament type's temperatures, or with `changed: "start" | "end"` the range question and the rounding of a temperature that was left.
- `calib.run {kind, values}` → the project state and `closed` (false: the core refused a value with a message, or the new project was canceled). Sends the event `calib_prepare`: show the Prepare tab.

## Help menu (T43; Core/src/Troubleshoot.cpp, NetworkTest, Tips, SceneBenchmark, Guide.cpp)
- **Setup Wizard**: `guide.open {page: welcome|region|filaments|filament_only|models_only|...}` -> `{url, script}`: 2.5.1's own page (`resources/web/guide/0/index.html?target=...`) for a web view; run `script` at document start and pass the page's `window.wx.postMessage` texts to `guide.message {message}` -> `{scripts: [], close: null|"cancel"|"ok"|"create_printer"|"create_filament"|"modify_filament", filament_id?}`. `guide.cancelled {}` -> the presets state: the sheet closed without a message. The app opens it at the first start (no printer yet) and from Help.
- **Network test** (2.5.1 `NetworkTestDialog`): `nettest.open {}` -> `{title, start, start_sequence, basic_info, version_title, version, sys_title, sys, tests: [{job, button, title}], na, log_title}`; `nettest.start {what: "all"|"sequence"|"github"|"bing"}`; `nettest.close {}` stops the jobs. Results come as `network_test` events.
- **Troubleshoot Center**: `troubleshoot.open {gpu, glsl, package, displays: [{width, height, scale}]}` -> the state: `title, logo (an SVG file), version, build, build_url, sys_full [6 lines], sys_short [1], hide / show / copy (+ their tips), wiki_url, video_url, information, info [3], report, pack, profiles, clean_cache, clean, loaded, export, columns [3], rows [[label, active, system, user] x 3], more, cfg_folder, browse, log_level, levels [6], level, stored_logs, logs_storage, clear`.
  - `troubleshoot.action {what: "pack"|"clean"|"export_profiles"|"pack_logs"|"clear_logs"|"copy"|"log_level" (+ index)|"report"}` -> the state plus `save` (`{name, text}` or `{name, sources}`: ask for a place, then call write; or null) and `close`. `copy` returns the text, `report` the `{url}` of 2.5.1's issue form. `clean` asks first, removes the system profiles cache and sends `restart_app`.
  - `troubleshoot.write {export, path}` writes the file (text, or a ZIP of the sources) and returns "Export successful", or fails with "Export failed...".
- **Benchmark 3D Scene** (2.5.1 `SceneBenchmark`): `benchmark.start {}` asks Start/Cancel (the benchmark replaces the project; a modified project is asked about first), then runs from the drawn frames: load, turn the camera in Prepare, slice, turn it in Preview, move through the layers. `benchmark.cancel {}` stops it. Progress comes as `benchmark` events. Times are taken on Metal (CPU encode and GPU time) in place of OpenGL's timers.
- **Tip of the day** (2.5.1 `DailyTipsPanel`, `HintDatabase`): `tips.get {nav: "curr"|"next"|"prev"|"random"}` -> `{title, text, hypertext, follow_text, image, wiki, wiki_line, wiki_part, page, pages, has_action, strings: {daily_tips, collapse}}` or null; `tips.action {}` runs the tip's link: a `tip_action` event.
- Tests: `Scripts/run-core-tests.sh -only "T43 help"`; app `FLOW_ONLY=t43`.

## Variable layer height (T63; Core/src/LayersEditing.cpp; 2.5.1 GLCanvas3D::LayersEditing)
- `gizmo.set {name: "Variable layer height"}` turns the tool on for the one selected object (any other name turns it off); `vlh.enable {on}` does the same without the gizmo. It turns itself off when the selection, the view or an undo no longer allows it: the project event then finds `enabled: false`.
- `vlh.state {profile?}` → `{enabled, object, adaptive_quality 0..1, radius 1..10, keep_min, band_width 1.5..10, touch_action 0..3, reset_enabled, bar: [left, top, right, bottom] as fractions of the view, labels}`; with `profile: true` also `profile: [z, height, z, height, …]`. Off: `{enabled: false}`.
- `vlh.command {what, …}` → the state. `adaptive {quality}`, `smooth {radius?, keep_min?}`, `reset`: each one undo step ("Variable layer height - Adaptive / Smooth all / Reset"). `set {quality?, radius?, keep_min?, band_width?, touch_action?}` changes the tool's values only (clamped to the ranges above).
- Bridge: `layersPressAtX:y:action:` (0 add detail, 1 remove detail, 2 reset to base, 3 smoothing; -1 = the panel's `touch_action`) returns NO off the bar; `layersMoveToX:y:`; `layersRelease`. While held, the change goes on every 100 ms; the release is one undo step ("Variable layer height - Manual edit").
- With `enable_mixed_color_sublayer` the first edit asks 2.5.1's warning (`message` question with "Don't show again").
- Tests: `Scripts/run-core-tests.sh -only "T63 variable"`; app `FLOW_ONLY=t63`.

## The texture UV editor (T64; `Core/src/TextureDisp.cpp`; 2.5.1 GLGizmoTextureDisplacement)

`texdisp.uv` drives the UV editor window of the Texture displacement tool; every other `texdisp.*` command works on the panel's layers. All arguments are optional:

| Argument | Meaning |
|---|---|
| `w`, `h` | the canvas size in points; the pointer's `x`, `y` are in it |
| `open` | true shows the window (it closes with the command `PaneClosed`) |
| `view` | int: the panel's View row (Normal, Fast, Checker, Distortion) |
| `cmd`, `value` | the number of a `UVEditorCanvas::Command`, in this order from 0: FrameAll, ToggleSnap, AverageScale, CutSelectedIsland, ProjectFromView, JoinSelected, UnjoinSelected, Unwrap, SetSeamAngle, SetConnectIslands, SetSelectMode, SetMarkSeams, SetSeamPath, ClearSeams, ClearUVEdits, SetBackground, PickTexture, PaneClosed, SelectionChanged; `value` is the command's number (angle, on/off, mode) |
| `event`, `x`, `y`, `shift`, `ctrl`, `wheel`, `held` | one pointer event: `down`, `up`, `rdown`, `rup`, `mdown`, `mup`, `wheel` (120 per step), else a move |
| `key` | a character code (Esc 27, Return 13), after the pointer event |

Reply: the tool's state with `uv` (layer name, tile size, seam angle, islands, faces, selection mode, what is selected, `has_seams`, `has_uv_edits`, `stale`, …) and `uv_view` (what to draw: `pan`, `half`, `uvs`, `tris`, `vertex_island`, `edges`, `status`), both only while the window shows. The app sends one finger as the left button, two fingers as pan and zoom.

## Filament sync from the printer (T69; `Core/src/FilamentSync.cpp`; 2.5.4 Sidebar::sync_ams_list, SyncAmsInfoDialog)

The core reads the filaments of the edited printer preset's host: `printer_agent` picks the reader (`moonraker`: AFC lanes, then Happy Hare; `qidi`: the QIDI Box; `snapmaker`: the U1's toolheads; `crealityprint`: the CFS). `orca` has nothing to read and `bbl` needs Bambu's network plug-in, so the button stays hidden for both. It only reads: nothing is sent to the printer but the queries.

| Command | Reply |
|---|---|
| `filament_sync.state {}` | `{available, agent, host_set, badges}`: whether the sync button shows, the printer's agent, whether the printer has a host, and per filament whether it carries the "synced" badge |
| `filament_sync.fetch {}` | `{started}`; the answer is the event `filament_sync` |
| `filament_sync.cancel {}` | drops the running read |
| `filament_sync.dialog {}` | the `dialog` object again (the project may have changed); `plates` = the plates with objects |
| `filament_sync.thumbnails {plate, colours?, before?, size?}` | `{plate, before, after, colours}`: the plate as PNG data URLs, now ("Original", left out with `before: false`) and in `colours` (per slot, null keeps a slot's colour; the mixed slots follow) |
| `filament_sync.apply {mode, map, append, merge}` | `{count, messages: [{title, text}], presets, project}`, or `{cancelled}` |

`apply`: `mode` is `map` (each project filament takes the slot that `map` gives it: `{"<filament id>": slot position or null}`) or `overwrite` (the project's filaments become the printer's slots). `append` adds the slots nobody uses, `merge` joins filaments with the same colour and type.

`dialog`: `{machine, needed, slots: [{name, ams_id, slot_id, colour, colours, type, filament_id, exists}], filaments: [{id, name, type, display_type, colour, slot}], overwrite: {colours, names}, color_only, append, merge}`. With `needed: false` the app calls `apply {mode: "overwrite"}` at once, as the desktop does. The external spool ("Ext") is always the last slot.

`presets.state` has `filament_sync` (show the button) and, per filament, `synced` (the badge's tooltip, absent without a badge). Only filaments read straight from the printer or mapped to a slot get a badge; choosing another filament by hand drops it.

## Filament grouping for two-nozzle Bambu printers (T71; `Core/src/FilamentMap.cpp`; 2.5.4 FilamentGroupPopup, FilamentMapDialog, PartPlate's filament maps)

Which nozzle prints which filament. Every plate has its own mode and groups (saved in the 3MF); a plate without its own follows the project. In Filament-Saving Mode the engine groups the filaments itself while it slices, and the core keeps its result for the plate without making the slice stale.

| Command | Reply |
|---|---|
| `filament_map.state {plate?, all?, left?, right?, right_high_flow?}` | `{available: false}` unless the printer is a Bambu one with two nozzles; else `{available, plate, all, mode, plate_mode, modes, filaments, left_title, right_title, split, multi_nozzle, error}`. With `left`/`right`/`right_high_flow` (lists of 1-based filament ids) it checks that draft and stores nothing |
| `filament_map.set {plate?, all?, mode, left?, right?, right_high_flow?}` | the state plus `changed` (the plates that lost their slice). `mode` is `flush`, `manual` or `default`; `all` sets every plate |

`mode` is the mode in force (`flush`, `match`, `manual`, or `nozzle_manual`), `plate_mode` the plate's own (`default` follows the project). `modes`: `[{id, name, enabled, note, text}]`; `match` (Convenience Mode) needs a printer sync by Bambu's network plug-in and stays disabled, as in the desktop without a synced printer. `filaments`: `[{id, type, color, nozzle}]` with `nozzle` `left`, `right` or `right_high_flow` (only when `split`, the right nozzle's flow is Hybrid); `all: true` lists the project's filaments, else the ones the plate uses. `error` is the desktop dialog's red text ("" when the groups can be printed).

**Nozzle reach:** before slicing, an object outside the area of the nozzle that prints it stops the plate ("The position or size of the model … exceeds the right nozzle's printable range. …"): the `slice` event `state: "error"` and `project.state`'s `validation` carry the text and `link: "regroup"` when another grouping can help (the notice's "Click here to regroup"), else `link: ""`.

## The printer's agent (`Core/src/Settings.cpp`; 2.5.4 PrinterAgentChoice)

`config.get {type: "printer"}` lists the built-in agents in `enums.printer_agent` and `enum_labels.printer_agent`. The vendor's default agent (`bbl` for Bambu Lab, else `orca`) has the value `""`, as the desktop stores it, unless the preset names it outright. A value that is not in the list is shown as "<id> (missing)". Setting it sends `presets`, because the sync button follows it, and keeps the slices.

### Plate and toolpath notices (T73)

`project.state.validation.warning_items[]` also carries the desktop's plate notices about the filaments in use: `{text, opt_key, object, instance, link, link_text, error}`. `link` is `""` (then the notice's link is "Jump to" its object or setting), `"flushing"` (open the flushing volumes), `"regroup"` (open the filament grouping) or an `https://` page; `link_text` is the desktop's words for it. Notices: PLA with PETG, PVA with PETG, a zero flushing volume, a mixed filament on a one-nozzle printer, a filament the nozzle's size or flow type cannot print well, the prime tower over the plate's edge.

A filament grouped to a nozzle that cannot print it ("The right nozzle cannot print …") is `validation.error` with `link: "regroup"`, and refuses the slice (`slice` event `state: "error"`, same `text` and `link`).

What the toolpaths raise is known after slicing: the `slice` event `state: "done"` has `notices: [{text, error, link, link_text, object, instance}]`, and `project.state.slice_notices` has the same list for the current plate while its slice is valid (empty otherwise): paths too high or off the plate, conflicts of G-code paths (`object`: the first one), a path outside a nozzle's reach, filaments that cannot print on this plate's surface. The desktop shows them in the Preview only. The event's older `conflict` text is kept.

## Plugins (T78; `Core/src/{Plugins,PluginsUi,PluginPresets,WebDialogs}.cpp`; 2.5.4 slic3r/plugin, PluginsDialog, PluginsConfigDialog)

A plugin's key is its entry file's name without the extension. A new plugin is off until it is switched on. Ids of windows, panels, progress dialogs and notifications are integers.

| Command | Arguments | Result |
|---|---|---|
| `plugins.status` | | `{python, error, enabled: [{key, loaded}]}` |
| `plugins.pages` / `plugins.page_open` / `page_message` / `page_close` | `{id}`, `{id, message}` | `pages`: `{pages: [{id, name, plugin, icon}], visible}`; `page_open`: `{html, base_url, script}` |
| `plugins.refresh`, `plugins.install_local`, `plugins.open_hub` | | null. `install_local` asks `open_file` |
| `plugins.pick` | `{key}` (a setting's key) | the picked capability's name, a string. Asks `plugin_picker` |
| `plugins.window_message` / `window_close`, `plugins.dock_message` / `dock_close` | `{id, message}` / `{id}` | a page's message is `{channel: "orca", kind: "message"\|"close", data}`, passed on unchanged |
| `plugins.progress_cancel`, `plugins.notification_click` | `{id}` | `notification_click`: true when the notice closes |
| `plugins.resolve` | `{kind: "cloud"\|"local"\|"inactive"\|"broken"}` | what the notice's link does: install, find on OrcaCloud, switch on |
| `webdialog.open` | also `{name: "plugins"\|"terminal"}`, `{name: "plugins_config", type, overrides}` | as the other web dialogs; `webdialog.close` of `plugins_config` returns `{overrides}` |

`config.set` takes `saved_value: true` for the plugin fields: the value is in the form `config.get` returned. `project.state.validation` has `link_text` beside `link`; `link: "plugins:<kind>"` goes to `plugins.resolve`.

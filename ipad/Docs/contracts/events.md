# Events

Events come from the core's `Host::event(kind, data)`
and reach the app through `OCEngine.onEvent(kind, data)` on the **main queue**, in
the order the core sent them. `data` is always a dictionary (`{}` when empty).
Unknown kinds must be ignored: the lifted core sends many more (cloud, plugins,
printer hosts) that matter only in later rounds.

## The round-2 kinds

| Kind | Payload | When / what the app does |
|---|---|---|
| `progress` | `{text: String, percent: Int}` (0–100) | During jobs: import ("Loading …"), arrange ("Arranging %s"), orient, fill bed, save. Show a progress bar; a job's completion ends it. |
| `printhost_send` | `{plate, title, message, filename, dir_hint, valid_suffix, switch_label, switch, upload, cancel, group_label?, groups?, group?, storage_label?, storage_names?, storage_paths?, storage?, storage_info?, storage_preset?, upload_print?, extras?}` or `{error}` | After `printhost.send_prepare`: 2.5.1 PrintHostSendDialog (and its Elegoo / Creality / Flashforge variants in `extras`). Show the send dialog with these texts; `upload_print` = the "Upload and Print" button label (absent: no such button, e.g. Elegoo, whose dialog has only its checkbox). OK -> `printhost.send`; the suffix warning, vendor checks and PrusaConnect's "Is the printer ready?" come from that call as `message` questions, so the app shows no warning of its own. `storage` is the name to preselect and is always one of `storage_names`: `gcodes` on a Moonraker printer that lists it (the only folder Klipper prints from; the desktop takes the first listed, often `config`), else the remembered storage if this printer has it, else the first. `{error}`: show it, no dialog. |
| `printhost_send.extras` | `{elegoo?: {..., app_side_b, warn_a, warn_b}, creality?: {status} | {title, self_test, self_test_label, mapping_label, slots, filaments: [{label, color, selected, enabled}], ext_lock?, notice?}, flashforge?: {leveling, time_lapse, ifs, ifs_enabled, manual_filament_change, status, slots, filaments, no_filaments?}}` | T45 part 3 set B (2.5.1 Elegoo / Flashforge send dialogs). Elegoo: no top-level `upload_print` (checkbox only); show the bed-side warning when Upload and Print is on and the chosen side's flag is true (`warn_a` for side A/PTE, `warn_b` for side B/PC: true when the app's current bed type differs, which can be neither). Flashforge: `ifs` initial = IFS present and not `manual_filament_change` (the full config's); `no_filaments` (present only with no project filaments) = "Slice the plate first to get project material information." shown in place of the mapping rows. `error_multi` / `error_unassigned` are gone: OK -> `printhost.send` runs 2.5.1 validate_before_close and shows its error as a `message` question (caption "Orca Slicer error", 2.5.1 ErrorDialog, OK), reply `{cancelled: true, keep_open: true}`. Creality (T45 part 3 set C, 2.5.1 CrealityPrintHostSendDialog::show_printer, one `read_printer_info`): unreachable -> `{status: "Could not connect to the printer. Check that it is on, then reopen this dialog."}` only (no box, no self test; Upload stays enabled); reachable single-colour printer -> no `creality`; multi-colour -> the box; no slots read -> `notice` ("The printer reports no CFS connected, so the print will use the external spool." or "The printer did not report any filament slots, so the print will use the external spool.") in place of the rows; `ext_lock` (an Ext slot exists): a row set to an Ext slot (`slots[i].ext`) disables every other row, a CFS slot enables them all; `filaments[i].enabled` is the initial state (the first row on Ext stays enabled). Disabled rows keep their selection and are still sent. |
| `toast` | `{text: String}` | A notification (desktop NotificationManager): warnings after import, arrange results, errors that do not fail the command. Show briefly. |
| `shared_profiles` | `{text, hypertext, dont_show, url, printer}` | T29 (d), 2.5.1 SharedProfilesNotification (NotificationManager.cpp 2334-2489): "Shared profiles may be available for this printer." after a sidebar printer selection with Preferences `show_shared_profiles_notification` on. Replaces the previous one. `hypertext` "Browse shared profiles" opens `url` (OrcaCloud /app/bundles/explore?printers=<base preset>); `dont_show` "Don't show again" sends `prefs.set {key: "show_shared_profiles_notification", value: false}` and closes it |
| `project` | the `project.state` result (see commands.md) | The model, plates or selection changed (selection by tap, undo, a job). Refresh the object list. |
| `presets` | the `presets.state` result | The selected presets changed (also after `presets.select`). Refresh the sidebar combos. |
| `slice_started` | `{plate: Int}` | A slice started without the app asking (auto re-slice). |
| `slice` | see below | Each step of a slice. |
| `slice_finished` | `{canceled: Bool}` | The slicing thread ended (after the last plate, a cancel or an error). |
| `preview` | the `preview.info` result (see commands.md) | The preview loaded a result or its ranges changed (`previewSet:`, layer slider), or dropped its toolpaths (`loaded: false`: a change made the plate's slice stale, round 5b). Refresh the layer slider and legend. |
| `redraw` | `{}` | Something visible changed outside an input event: resume the display link. |
| `gizmo_changed` | `{}` | A gizmo's panel state changed (later rounds). |
| `select_tab` | `{tab: "prepare"\|"preview"\|"device"…}` | The core asks the window to switch tabs (e.g. after a calibration). |
| `mode_changed` | `{mode: "simple"\|"advanced"\|"develop"}` | The settings mode changed. |
| `shortcuts` | `{}` | T67: a shortcut was changed, added, removed or reset (`KeyShortcuts.cpp`). The app rereads `shortcuts.table` and applies it to the 3D view, the preview, painting, the object list, the menus and the tooltips. |
| `ask` **(iOS)** | the question: `{kind: "message"\|"unsaved_changes"\|…, message?, caption?, buttons?: [{id, label}], ...}` plus `answered: {…}` | Round 2 has no ask API: the core already answered with the default (`answered`). Log it; a later round shows it. |
| `error` **(iOS)** | `{where: String, kind: "usage"\|"invalidConfig"\|"io"\|"slicing"\|"canceled"\|"outOfMemory"\|"internal", type: String, message: String}` | A C++ exception caught by the crash guard outside a `call` (a job thread, a viewport method, a `call_after`). Show it as an error notification. |

## `slice` payload
Every `slice` event has `{plate: Int, index: Int, count: Int, state: String}`
(`index` of `count` plates in this run) plus, by state:

| `state` | Extra keys |
|---|---|
| `progress` | `percent: Int`, `text: String` (upstream status text, e.g. "Generating perimeters") |
| `warning` | `percent`, `text`, `level: Int` (upstream `PrintStateBase::WarningLevel`) |
| `done` | `percent: 100`, `time: Double` (estimated seconds, normal mode), `weight: Double` (g), `filament_m: Double` (m), `cost: Double`, `conflict: String` (empty if none), `warnings: [String]`, `stale: true` only when the model or settings changed while the plate sliced (round 5b): the plate stays `sliced: false`, the preview does not show the result, and Slice is needed again |
| `error` | `text: String`: the validation or slicing error ("Layer height cannot exceed nozzle diameter.", …) |
| `empty` | `text`: "Nothing to be sliced, either the print is empty or no object is fully inside the print volume." |
| `canceled` | — |

A `done` event means the plate's G-code is ready for `slice.export_gcode` and the
preview (`preview.info` / `setPreview:`).

## Threading notes
- Events sent from the slicing thread and from TBB workers are queued to main in
  order. A burst of `slice` progress events is not coalesced in round 2.
- `onEvent` may be set or replaced at any time; events sent while it is nil are dropped.

## Round 3 additions (r3-core, 2026-11-03)
| Kind | Payload | When |
|---|---|---|
| `upload_queue` | `{jobs, id, error_dialog?: {title, heading, message}}` (`jobs` as `upload.jobs`, `id` the job that changed) | an upload job changed (PrintHostQueueDialog): queued, progress, completed, error, cancelled. `error_dialog` only on the event that turns a job to error: 2.5.1 on_error pops an ErrorDialog ("Orca Slicer error", "Orca Slicer has encountered an error", "Error uploading to print host:\n<reason>") at once; the app shows it once per job (T20) |
| `printhost_test` | `{ok, message}` | `printhost.test` finished |
| `printhost_creds` | `{ok, created: {title, message}, title, message}` | `printhost.generate_creds` finished. Show two messages in turn, as 2.5.1: first `created` ("API Key created.": go to the printer, hit "authorize", run Test again, then the printer's answer, e.g. "Username: … Password: …"), then `title` ("Success!" or "Error") with `message` |
| `physical_printer` | the dialog state (see `printhost.dialog`) | the connection dialog changed on its own (a test result, a browse answer) |
| `printhost_browse` | `{printers: [{host, columns}], done}`; CrealityPrint adds `kind: "creality"`, `status`, `selected` | the Browse lookup of `printhost.browse` finished (Bonjour, or the Creality K-series scan; commands.md row) |
| `printer_url` | `{url}` | the Device tab's printer page changed (`device.state`) |
| `device_page` | `{script}` | T27: run `script` in the printer's page (an upload's progress and result, `device.page_message`) |
| `wipe_tower_relocated` | `{plate, moved, overlaps_objects}` | 2.5.0: a saved tower position no longer fitted, so the core moved it (or it overlaps objects). Show as a notification |
| `vendors` | `vendors.list` | vendors were applied (`vendors.apply`) |

## Round 4 additions (r4-core, 2026-11-10)
| Kind | Payload | When |
|---|---|---|
| `cloud` **[exists]** | `cloud.state` | login, logout, an expired login, `cloud.set_sync`, `cloud.set_stealth` |
| `cloud_login` **[ext]** | `{open: true}`, or `{closed: true, logged_in, error?}`, or `{ask_sync: true}` | `open`: the core wants the login sheet (e.g. the Orca Cloud pane needs a login). `closed`: close the login sheet and any ASWebAuthenticationSession; `error` is set when the sign-in failed. `ask_sync`: after an online login, show the sync prompt and answer with `cloud.set_sync` |
| `open_url` **[ext]** | `{url, purpose?: "login"}` | open in the browser. With `purpose: "login"` it is a third-party sign-in: use an ASWebAuthenticationSession; the core's loopback finishes it |
| `cloud_sync` **[new]** | `cloud.sync_status` | the sync phase changed, or a pull, push or delete pass ended |
| `cloud_conflict` **[ext]** | `conflict` (see commands.md) | a push hit a conflict (HTTP 409). Show the desktop's notification with its two actions, and answer with `cloud.conflict` |
| `cloud_bundles` **[new]** | `cloud.bundles` | a subscribed bundle was installed, updated or removed, or updates were found |
| `cloud_pane` **[exists]** | `{seed\|load\|signout: url}` | the Orca Cloud web pane (`cloud.open_pane`): load the URL |

After a pull the core also sends `presets` (the reloaded presets) and `progress` ("Syncing your account…", the manual sync's progress). Errors that don't fail a command come as `toast`. **When the core logs out on its own** (an expired login, a 401 that a refresh can't fix), the app gets an `ask` event with "Login information expired. Please login again.", then `cloud` with `logged_in: false` and a reset `cloud_sync` (no conflicts, counts at zero), as after `cloud.logout`.

## Round 5 additions (r5-core, 2026-11-11)

### Questions wait for the app's answer (`ask`, item F)
The Android port's design (`Host.cpp` + `Host.kt`): the thread that asks blocks until the UI answers, like a modal dialog on the desktop, and the answer is a JSON object in the shape upstream's code reads. iOS keeps that, with an opt-in so nothing changes until the app adopts it.

- **Opt in:** `[engine setAnswersQuestions:YES]` (OrcaCore.h, `@optional`). Until then, and for a host with no UI (the core tests), every question gets today's default answer at once.
- **The event:** `ask` now always carries `id` (Int, unique, increasing) and `wait` (Bool):
  - `wait: true`: the asking thread is blocked. Answer it exactly once with `[engine answerQuestion:id answer:{…}]` (any thread). An empty answer `{}` is the dialog's default button (Android's `else -> reply({})`). No `answered` key.
  - `wait: false`: already answered with the default (`answered: {}`), as in rounds 2 to 4. Only show it if it is a notice worth showing. This happens when the app has not opted in, and for a question raised on the main thread (it can never wait there: the main thread is the one that answers).
- **Several questions can wait at once** (the engine thread plus a job or the cloud sync thread). Show them oldest first (lowest `id`), as Android's `Host.asks` list does.
- `answerQuestion:` returns NO for an unknown or already answered id. `setAnswersQuestions:NO` answers every waiting question with `{}`.

**Threads and deadlocks.**
- A question blocks the thread that asked: usually the engine thread, inside a command that holds the engine lock. Commands sent meanwhile queue behind it, so **never wait on a command to build an answer**: everything the dialog needs is in the question. `pure:` and `translate:` still work.
- The main thread never blocks on a question. Since every `call:` is asynchronous, a question raised inside a command the app is awaiting reaches the app normally; the awaited reply comes after the answer.
- **Round 5b: the main thread never blocks on the engine lock**, question or not: the thread holding it may be about to ask. `zoomTo:`, `layersRelease` and the end of a gizmo, paint, text, SVG-ring or brim-ear drag only try the lock; while it is busy (or a question waits) the bridge holds them back and retries them in order every 50 ms and once the last question has its answer. `layersPress` and `paintTap` return NO while it is busy; `layersMove` and the moves of those drags are dropped. `drawFrame` never waits: the zoom to the plate after `attachToLayer:` waits for a frame where the lock is free (and `drawFrame` returns YES until then). A new `dragStart` returns NO while a held-back drag end has not run yet.
- While a question waits, the viewport must not block on the engine lock, or the app could never answer. So `drawFrame`, `overlay`, `pick`, `hover` and the camera calls only try the lock (the Preview's toolpath load now retries on the next frame instead of waiting). The bridge holds back the calls that take the lock: `zoomTo:` runs once no question waits; `dragStart`, `layersPress`, `paintTap`, `centerOfMassTap` and a navigator press return NO; a gizmo, paint or text drag already under way ignores its moves and ends once no question waits. A plain object, prime-tower or move/rotate/scale drag needs no lock and ends normally.

**Save in `unsaved_changes` (round 5b).** `needs_name` is true when the edited preset can't be overwritten (a system, default or external preset): Save must then send a new `name`, as the desktop's SavePresetDialog asks for one; `suggested_name` is that dialog's proposal (`"<name> - Copy"`, the same as `presets.suggest_name`), and the edited preset's own name when `needs_name` is false. A name the dialog would refuse (`presets.validate_name` level `error`, for example the system preset's own name, an empty name or illegal characters) cancels the switch: the edits stay, the reply has `canceled: true`, and a `toast` `{text, kind: "error"}` gives the reason. A missing `name` with `needs_name` false saves over the edited preset.

**Question kinds** (`kind`, the request's other keys → the answer's keys; the default is what `{}` gives):

| kind | request | answer | `{}` means |
|---|---|---|---|
| `message` | `message, caption, icon: "error"\|"warning"\|"question"\|"info", buttons: [{id, label}], dsa, dsa_label` | `{id, dsa?}`: the button's id; `dsa` = "don't show again" ticked | No if there is a No button, else Cancel, else OK |
| `unsaved_changes` | `type, preset, new_preset, title, message, strings, options: [{key, label, category, group, old, new, multiline?, extruder?, color?, checkbox?}], can_transfer, can_save, needs_name, suggested_name` (T23: rows as 2.5.1, commands.md "T23") | `{action: "save"\|"transfer"\|"discard"\|"cancel", selected?: [keys], name?}` (`name` for save) | cancel |
| `unsaved_presets` | `caption, header, title, message, strings, buttons: ["transfer"\|"discard"\|"save"\|"dont_save"\|"remember"], remember, presets: [{type, title, preset, options, can_save, needs_name, project, suggested_name}]` (T19, T23) | `{action: "transfer"\|"discard"\|"save"\|"cancel", selected?: {type: [keys]}, names?: {type: name}, to_project?, remember?}` | cancel |
| `project_drop` | `title: "Drop project file", message: "Please select an action", filename, options: [{action: 1, label: "Open as project"}, {action: 2, label: "Import geometry only"}], action: 2 (preselected), ok, cancel` | `{action: 1\|2}` (T29 (c), 2.5.1 ProjectDropDialog; no "Remember my choice" box, Orca hides it) | canceled: nothing loads |
| `step_mesh` | `linear, angle, split` | `{ok: true, linear?, angle?, split?}` | the STEP import is canceled (loads nothing) |
| `save_project` | `path`: the 3MF the core has already written (a temporary file, removed after the answer) | `{saved: true, name, recent}` once the app has copied it into the user's document: `name` the document's file name, `recent` its path. `{}`: not saved (canceled or the copy failed); the project stays unsaved and the command that asked is canceled | not saved |
| `open_file` | `title, wildcard` (a file dialog of the core; wx wildcard text) | `{path}`: a readable copy of the picked file | canceled |
| `cloud_auth` | `url, title: "Login"` (T64, 2.5.1 PrinterCloudAuthDialog: the page posts `{"command": "login_token", "data": {"token"}}` through `window.wx.postMessage`; any other command closes the dialog) | `{token}` | sign-in failed |
| `3dprinteros_upload` | `title, projects: [name], printer_types: [name], selected` (-1 none)`, warning, single, project_file, project_label, printer_label` (T64, 2.5.1 UploadOptionsDialog: single file or a project file, a new project name may be typed, OK needs a printer type) | `{ok: true, project, printer_type}`: names; `project` empty for a single file | canceled |
| `color_decompose` | `title, items, selection, target, matched, arbitrary, mode, cards, hint, warning, ok, strings` (fields as in `Core/src/Filaments.cpp`; T64, 2.5.1 ColorDecomposeDialog); asked again after each `type` / `mode` answer | `{action: "type", selection}`, `{action: "mode", mode}`, `{action: "ok"}` | canceled |
| `mixed_filament` | see `Core/src/Filaments.cpp` | as the Android dialog answers | canceled |
| `texture_import` | `title: "Import Model", image` (a PNG's path, "" when it could not be drawn)`, view, camera: {yaw, pitch, zoom, pan_x, pan_y}, color_count, max_colors, smooth, auto_merge, mix_mode` (0 CMYW, 1 RYBW)`, mix_applied, dirty, ok, dropped, can_add, rows: [{source, target, delta_e}], filaments: [{index, number, name, color, kind, components: [{color, number}], ratios}], strings` (T64, 2.5.1 texture import dialog); asked again after every answer but `skip`, `cancel` and an accepted `ok` | `{action, ...}`: `view {mode?` (0 original, 2 multi-color)`, yaw?, pitch?, zoom?, pan_x?, pan_y?}`, `color_count {value}`, `smooth {value}` (0-10), `apply`, `auto`, `auto_merge {value}`, `auto_mix {mode}`, `reset_mix`, `select {row, index}`, `add {row, color}`, `decompose {row}` (asks `color_decompose`), `ok` (asked again while `dirty` or without a result), `skip` (the model without its colours) | canceled: nothing loads |

`texture_import_progress` **(T64)**: `{percent, text}` while the texture import computes, `{done: true}` after it. The pure command `texture.cancel {}` stops the computation: the first one cancels the import, a later one restores the last result.

### Slicing notices (item E)
- `wipe_tower_relocated` **(now sent)**: `{plate, overlaps_objects: Bool, message}`. A plate's stored prime tower position no longer fits (after a move, a printer or filament change) and the core moved it, once per move. `overlaps_objects` true: there was no free space, so it sits on an object (upstream's warning). `message` is upstream's translated notification text.
- `slice_finished` with `error: true` now carries `message`: why the slice job stopped (an exception outside the per-plate checks). The per-plate errors still come as `slice` events with `state: "error"`.

### Printer status (item D)
`device.status` stays `{online: Bool, host_type, message}` (or `{online: false, message}` with no host). It is upstream's connection test (`PrintHost::test`), and **it never carries a print's state, progress or file name**: upstream's print hosts have no status call, and the desktop shows the host's own web page (Mainsail, Fluidd, OctoPrint) for that. Drop the progress card, or show the host's web page as the desktop does.

### Assembly view Return (round 6 Part C, 2026-11-19)
`assemble {view: false, part_mode, explosion}` is sent when the Assembly view's own **Return** button (top left, drawn by the core as GLCanvas3D::_render_return_toolbar) takes the canvas back to the 3D view. The app should leave its Assembly state as it does after `assemble.set {view: false}`.

## The Help menu's events (T43, 2026-12-22)
- `benchmark`, one of: `{status, progress, title, cancel}` (a new stage), `{progress}`, `{slice: true}` (slice the plate and show Preview), `{done, error, report, title, copy, copy_tip, ok}` (the report, or an error), `{closed: true}` (canceled).
- `device_status {id, online, host_type, message}`: the answer to `device.status {async: true}` with that `id`.
- `network_test {job, text, log}`: a test's result text and the log lines.
- `restart_app {}`: the system profiles cache was removed. The desktop restarts itself; an iPad app can only close, so the app offers "Close App".
- `tip_action`, what the tip's link opens: `{url}`, `{settings, type, category}`, `{preferences}`, `{plater}`, `{gizmo}`, `{gallery}` or `{menubar, item}`.

## Filament sync (T69, 2026-12-23)

- `filament_sync {status, title, text, dialog}`: the answer to `filament_sync.fetch`. `status` is `ready` (with `dialog`), `not_connected`, `no_filament_system`, `no_filaments` or `error`; for all but `ready` the app shows `title` and `text`.

## Plugins (T78, 2026-12-24)

- `plugin_window {id, open: true, title, html, base_url, script, width, height, modal}`, then `{id, script}` (run it in the page) and `{id, open: false}`.
- `plugin_dock {id, open: true, name, title, html, base_url, script, dock, width, height}`, `dock` = `left`, `right`, `bottom` or `float`; then `{id, script}`, `{id, shown}`, `{id, open: false}`.
- `plugin_progress {id, open: true, title, message, value, maximum, pulsing, can_abort}`, `{id, open: false}`.
- `plugin_notification {id, level, text, hypertext}`. Errors and warnings stay until closed.
- `plugin_pages {}`: read `plugins.pages` again. `plugin_page {id, script}`, `plugin_page_select {id}`.
- `open_web_dialog {name}`; `webdialog_run {name, url}` / `{name, script}` / `{name, close: true}`.
- Questions: `plugin_picker {title, type, items: [{label, description}], ok, cancel}` → `{ok, index}`; `open_file {title, wildcard}` → `{path}` (empty: cancelled).

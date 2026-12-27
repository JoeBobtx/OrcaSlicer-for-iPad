import UIKit

/// FLOW_ONLY=t23 (feature T23 + T40, core 569cb9b): the unsaved changes dialog as 2.5.1 draws it, and New Project
/// with modified presets.
/// - t23-dialog: two print options (wall_loops, sparse_infill_density), the filament's default colour and its start
///   G-code (a multi-line value) edited; File ▸ New Project (the menu path: project.new with check_presets) brings the
///   core's `unsaved_presets` in UnsavedChangesView. Checked: the title and action line from the question; the type
///   headers (Material settings, Process settings), the category (Strength) and group (Walls, Infill) headers above
///   their rows; every row's Old and New values under the Old Value / New Value column titles; colour swatches on the
///   colour row; the compare button on the G-code row (its sheet shows both full values); the tick boxes per row,
///   group, category, type and the header (a partly ticked box ticks all); the remember box answers remember:true.
///   Then sparse_infill_density is unticked and Save names both presets: the saved print preset has wall_loops but not
///   the unticked density, the filament has the colour. The two saved presets are deleted after.
/// - t23-new-transfer: edited again; New Project ▸ Transfer: the new project keeps the changes (presets still modified).
/// - t23-new-discard: New Project ▸ Discard: the presets are clean.
/// - t40-remember: File ▸ New Project on a dirty project brings the core's own question (2.5.1 close_with_confirm) with
///   the "Remember my choice." box; ticked, then No: a new project. The next New Project asks nothing (remembered No).
///   Preferences ▸ "Clear my choice on..." Unsaved projects Clear: asked again; Yes saves through the core's
///   `save_project` question (the working copy, then "OrcaSlicer for iPad/Projects"), then the new project.
/// - t40-open: Open Project with an unsaved project and a modified preset: the project question (box ticked, No), then the
///   unsaved presets (Save / Discard, "Remember my choice." ticked, Discard), then the opened project with clean presets.
///   The same Open again asks nothing.
extension ScriptedFlow {
    static let t23Steps = ["t23-dialog", "t23-new-transfer", "t23-new-discard", "t40-remember", "t40-open"]

    static func partCT23(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock else {
            for s in t23Steps where want(s) { check(s, true, "mock engine: the unsaved changes questions are the core's") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        func closeTip() async {
            let tip = await wait(1) { vc.topPresenter is UIAlertController }
            if tip { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        func config(_ type: String) async -> [String: Any] { (try? await e.call(Cmd.configGet, ["type": type])) ?? [:] }
        func value(_ c: [String: Any], _ key: String) -> String {
            let v = JSON.dict(c, "values")[key]
            if let a = v as? [Any] { return a.map { "\($0)" }.joined(separator: ";") }
            return v.map { "\($0)" } ?? ""
        }
        func dirty(_ c: [String: Any]) -> Int { (c["dirty"] as? [Any])?.count ?? 0 }
        func set(_ type: String, _ key: String, _ v: String, index: Int? = nil) async {
            var a: [String: Any] = ["type": type, "key": key, "value": v]
            if let index { a["index"] = index }
            _ = try? await e.call(Cmd.configSet, a)
        }
        func clean() async {
            _ = try? await e.call("prefs.set", ["key": "save_preset_choise", "value": ""])
            for t in ["printer", "print", "filament"] { _ = try? await e.call(Cmd.presetsDiscard, ["type": t]) }
        }
        /// New Project from the menu, held for the test: the dialog's model once the sheet is up.
        func openNewProject() async -> UnsavedDialogModel? {
            await closeTip()
            app.lastNewProject = nil
            holdQuestions = true
            vc.perform(.newProject)
            let up = await wait(10) {
                vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" && vc.shownQuestionKind == "unsaved_presets" && UnsavedDialogModel.open != nil
            }
            try? await Task.sleep(for: .milliseconds(500))
            return up ? UnsavedDialogModel.open : nil
        }
        /// A button of the sheet, then the sheet gone and New Project's reply in.
        func press(_ id: String) async -> (closed: Bool, reply: [String: Any]?) {
            let ok = FlowTargets.shared.activate(id)
            holdQuestions = false
            let closed = await wait(15) { app.lastNewProject != nil && vc.presentedViewController == nil }
            await app.refreshPresets()
            return (ok && closed, app.lastNewProject)
        }

        await closeTip()
        await clean()
        _ = await app.run(Cmd.projectNew, ["skip_confirm": true])   // an empty project: the menu path asks nothing about it
        let print0 = JSON.string(await config("print"), "preset"), fil0 = JSON.string(await config("filament"), "preset")
        let density0 = value(await config("print"), "sparse_infill_density")
        let gcode = "; T23 flow line 1\n; T23 flow line 2"

        if want("t23-dialog") {
            var notes: [String] = [], ok = false
            await set("print", "wall_loops", "7")
            await set("print", "sparse_infill_density", density0 == "37%" ? "38%" : "37%")
            await set("filament", "default_filament_colour", "#FF0000", index: 0)
            await set("filament", "filament_start_gcode", gcode, index: 0)
            await app.refreshPresets()
            if let m = await openNewProject(), let pp = m.presets.first(where: { $0.type == "print" }), let fp = m.presets.first(where: { $0.type == "filament" }) {
                let q = app.questions.first { JSON.string($0, "kind") == "unsaved_presets" } ?? [:]
                // the question as given: title, action line, buttons (no project save: Save is offered)
                let texts = m.title == JSON.string(q, "title") && !m.title.isEmpty && m.message == JSON.string(q, "message") && frame("unsaved-message") != nil
                let buttons = ["btn-transfer", "btn-save", "btn-discard", "remember"].allSatisfy { frame("unsaved-" + $0) != nil }
                // headers: type, category, group above their rows
                let strength = pp.categories.first { $0.name == "Strength" }
                let walls = strength?.groups.first { $0.name == "Walls" }, infill = strength?.groups.first { $0.name == "Infill" }
                let wallRow = walls?.rows.first { $0.key == "wall_loops" }, densityRow = infill?.rows.first { $0.key == "sparse_infill_density" }
                let colourRow = fp.rows.first { $0.key.hasPrefix("default_filament_colour") }
                let gcodeRow = fp.rows.first { $0.key.hasPrefix("filament_start_gcode") }
                let yType = frame("unsaved-type-print")?.minY ?? .nan, yCat = strength.flatMap { frame("unsaved-cat-\($0.id)")?.minY } ?? .nan
                let yGrp = walls.flatMap { frame("unsaved-grp-\($0.id)")?.minY } ?? .nan, yRow = frame("unsaved-row-print-wall_loops")?.minY ?? .nan
                let headers = m.presets.map(\.type) == ["filament", "print"] && fp.title == "Material settings" && pp.title == "Process settings"
                    && frame("unsaved-type-filament") != nil && yType < yCat && yCat < yGrp && yGrp < yRow && infill != nil
                    && wallRow?.new == "7" && densityRow != nil && colourRow?.color == true
                // both columns: every row's values under their titles
                let oldCol = frame("unsaved-col-old"), newCol = frame("unsaved-col-new")
                var aligned = 0, rows = 0
                for p in m.presets { for r in p.rows {
                    rows += 1
                    if let o = frame("unsaved-old-\(p.type)-\(r.key)"), let n = frame("unsaved-new-\(p.type)-\(r.key)"), let oc = oldCol, let nc = newCol,
                       abs(o.midX - oc.midX) < 2, abs(n.midX - nc.midX) < 2, abs(o.width - oc.width) < 2 { aligned += 1 }
                } }
                let columns = rows > 0 && aligned == rows && frame("unsaved-col-settings") != nil
                notes.append("“\(m.title)”: texts \(texts), buttons \(buttons); headers \(headers) (types \(m.presets.map(\.type)), print categories "
                             + "\(pp.categories.map { "\($0.name) [\($0.groups.map(\.name).joined(separator: ", "))]" }.joined(separator: "; ")), "
                             + "filament \(fp.categories.map(\.name))); columns \(aligned)/\(rows) rows aligned")
                // colour swatch values, compare button on the multi-line row only
                let colour = colourRow.map { "\($0.old) → \($0.new)" } ?? "none"
                var compared = false
                if let g = gcodeRow, frame("unsaved-compare-filament-\(g.key)") != nil, frame("unsaved-compare-print-wall_loops") == nil {
                    _ = FlowTargets.shared.activate("unsaved-compare-filament-\(g.key)")
                    let shown = await wait(4) { frame("unsaved-compare-sheet") != nil && frame("unsaved-compare-new_value") != nil }
                    try? await Task.sleep(for: .milliseconds(400))
                    if shown { await screen("t23-compare") }
                    _ = FlowTargets.shared.activate("unsaved-compare-close")
                    let gone = await wait(4) { frame("unsaved-compare-sheet") == nil && m.compare == nil }
                    compared = shown && gone && g.multiline
                }
                notes.append("colour row \(colour) (swatch \(colourRow?.color == true)); G-code row \(gcodeRow?.key ?? "missing") multiline \(gcodeRow?.multiline == true), compare sheet \(compared)")
                // tick boxes: group, category, type, header; a partly ticked box ticks all
                func t(_ cells: [(String, UnsavedDialogModel.Row)]) -> UnsavedDialogModel.Tick { m.tick(cells) }
                var boxes: [String] = []
                let allOn0 = t(m.allCells) == .on
                if let s = strength, let w = walls {
                    _ = FlowTargets.shared.activate("unsaved-box-grp-\(w.id)")
                    let g1 = !m.isTicked("print", "wall_loops") && t(m.cells(pp, w)) == .off && t(m.cells(pp, s)) == .mixed && t(m.cells(pp)) == .mixed && t(m.allCells) == .mixed
                    _ = FlowTargets.shared.activate("unsaved-box-grp-\(w.id)")
                    let g2 = m.isTicked("print", "wall_loops")
                    _ = FlowTargets.shared.activate("unsaved-box-row-print-wall_loops")
                    _ = FlowTargets.shared.activate("unsaved-box-cat-\(s.id)")   // partly ticked: ticks all
                    let c1 = t(m.cells(pp, s)) == .on
                    _ = FlowTargets.shared.activate("unsaved-box-cat-\(s.id)")
                    let c2 = t(m.cells(pp, s)) == .off
                    _ = FlowTargets.shared.activate("unsaved-box-type-print")
                    let p1 = t(m.cells(pp)) == .on
                    _ = FlowTargets.shared.activate("unsaved-box-all")
                    let a1 = t(m.allCells) == .off
                    _ = FlowTargets.shared.activate("unsaved-box-all")
                    let a2 = t(m.allCells) == .on
                    boxes = ["group off \(g1)", "on \(g2)", "category tick-all \(c1)", "off \(c2)", "type \(p1)", "header off \(a1)", "on \(a2)"]
                    ok = g1 && g2 && c1 && c2 && p1 && a1 && a2
                }
                // remember: the answer carries remember:true; unticked again (a stored choice would answer later dialogs)
                _ = FlowTargets.shared.activate("unsaved-remember")
                let rememberOn = m.remember && JSON.bool(m.answer("transfer"), "remember")
                _ = FlowTargets.shared.activate("unsaved-remember")
                let rememberOff = !m.remember && m.answer("transfer")["remember"] == nil
                // untick one row, then Save under new names
                _ = FlowTargets.shared.activate("unsaved-box-row-print-sparse_infill_density")
                let unticked = !m.isTicked("print", "sparse_infill_density") && m.isTicked("print", "wall_loops") && t(m.cells(pp)) == .mixed
                notes.append("boxes: all on \(allOn0), \(boxes.joined(separator: ", ")); remember → answer \(rememberOn), off \(rememberOff); density unticked \(unticked)")
                try? await Task.sleep(for: .milliseconds(300))
                await screen("t23-unsaved-dialog")
                let canName = m.namedPresets.count == m.presets.count   // only system presets: Save never overwrites one of the user's
                var saved = false
                if canName {
                    m.names["print"] = "T23 flow print"; m.names["filament"] = "T23 flow filament"
                    _ = FlowTargets.shared.activate("unsaved-btn-save")   // the name fields
                    let naming = m.naming
                    let r = await press("unsaved-btn-save")
                    let pc = await config("print"), fc = await config("filament")
                    saved = r.closed && !JSON.bool(r.reply, "canceled") && naming && JSON.string(pc, "preset") == "T23 flow print"
                        && value(pc, "wall_loops") == "7" && value(pc, "sparse_infill_density") == density0 && dirty(pc) == 0
                        && JSON.string(fc, "preset") == "T23 flow filament" && value(fc, "default_filament_colour").uppercased().contains("#FF0000")
                    notes.append("Save (names asked \(naming)): closed \(r.closed), canceled \(JSON.bool(r.reply, "canceled")); print \(JSON.string(pc, "preset")) "
                                 + "wall_loops \(value(pc, "wall_loops")), density \(value(pc, "sparse_infill_density")) (was \(density0)), dirty \(dirty(pc)); "
                                 + "filament \(JSON.string(fc, "preset")) colour \(value(fc, "default_filament_colour"))")
                    if JSON.string(pc, "preset") == "T23 flow print" { _ = try? await e.call(Cmd.presetsDelete, ["type": "print"]) }
                    if JSON.string(fc, "preset") == "T23 flow filament" { _ = try? await e.call(Cmd.presetsDelete, ["type": "filament"]) }
                } else {
                    notes.append("a preset Save would overwrite (\(m.presets.filter { !$0.needsName }.map(\.name))): not saved, Discard instead")
                    _ = await press("unsaved-btn-discard")
                }
                ok = ok && texts && buttons && headers && columns && compared && rememberOn && rememberOff && unticked && saved
            } else { notes.append("New Project did not bring unsaved_presets in the sheet (\(vc.shownQuestionKind ?? "no question"))") }
            holdQuestions = false
            await clean()
            if JSON.string(await config("print"), "preset") != print0 { await app.switchPreset(type: "print", name: print0) }
            if JSON.string(await config("filament"), "preset") != fil0 { await app.switchPreset(type: "filament", name: fil0, slot: 0) }
            await closeTip()
            let printBack = JSON.string(await config("print"), "preset"), filBack = JSON.string(await config("filament"), "preset")
            notes.append("back on \(printBack) / \(filBack)")
            check("t23-dialog", ok, notes.joined(separator: "; "))
        }

        if want("t23-new-transfer", "t23-new-discard") {
            await set("print", "wall_loops", "6")
            await set("print", "sparse_infill_density", density0 == "33%" ? "34%" : "33%")
            await set("filament", "default_filament_colour", "#00FF00", index: 0)
            await app.refreshPresets()
            let density1 = density0 == "33%" ? "34%" : "33%"
            if want("t23-new-transfer") {
                var detail = "New Project did not bring unsaved_presets"
                var ok = false
                if let m = await openNewProject() {
                    let hasSave = m.buttons.contains("save") && frame("unsaved-btn-save") != nil
                    let r = await press("unsaved-btn-transfer")
                    let pc = await config("print"), fc = await config("filament")
                    let modified = app.printPreset?.label.contains("(modified)") ?? false
                    ok = hasSave && r.closed && !JSON.bool(r.reply, "canceled") && app.objects.isEmpty && value(pc, "wall_loops") == "6"
                        && value(pc, "sparse_infill_density") == density1 && dirty(pc) > 0 && value(fc, "default_filament_colour").uppercased().contains("#00FF00") && modified
                    detail = "buttons \(m.buttons) (Save shown \(hasSave): the project was not saved); Transfer: closed \(r.closed), canceled \(JSON.bool(r.reply, "canceled")), "
                        + "objects \(app.objects.count); print wall_loops \(value(pc, "wall_loops")) density \(value(pc, "sparse_infill_density")) dirty \(dirty(pc)), "
                        + "filament colour \(value(fc, "default_filament_colour")); sidebar print “\(app.printPreset?.label ?? "-")”"
                }
                holdQuestions = false
                check("t23-new-transfer", ok, detail)
            }
            if want("t23-new-discard") {
                var detail = "New Project did not bring unsaved_presets"
                var ok = false
                if let m = await openNewProject() {
                    let listed = m.presets.first { $0.type == "print" }?.rows.contains { $0.key == "wall_loops" && $0.new == "6" } ?? false
                    let r = await press("unsaved-btn-discard")
                    let pc = await config("print"), fc = await config("filament")
                    let modified = app.printPreset?.label.contains("(modified)") ?? true
                    ok = listed && r.closed && !JSON.bool(r.reply, "canceled") && dirty(pc) == 0 && dirty(fc) == 0 && value(pc, "wall_loops") != "6" && !modified
                    detail = "wall_loops 6 listed \(listed); Discard: closed \(r.closed), canceled \(JSON.bool(r.reply, "canceled")); print dirty \(dirty(pc)) "
                        + "wall_loops \(value(pc, "wall_loops")), filament dirty \(dirty(fc)); sidebar print “\(app.printPreset?.label ?? "-")”"
                }
                holdQuestions = false
                check("t23-new-discard", ok, detail)
            }
        }
        if want("t40-remember") {
            var notes: [String] = []
            func clearChoice() async { _ = await app.run("prefs.set", ["kind": "button", "clear": "save_project_choise"]) }
            func dirtyCube() async -> Bool {
                _ = await app.run("object.add_shape", ["shape": "Cube"])
                return await wait(8) { !app.objects.isEmpty && app.projectDirty }
            }
            func shownMessage() -> [String: Any]? { vc.shownQuestionKind == "message" ? app.questions.first : nil }
            func label(_ q: [String: Any], _ id: Int, _ fallback: String) -> String {
                JSON.array(q, "buttons").first { JSON.int($0, "id") == id }.map { JSON.string($0, "label") } ?? fallback
            }
            /// New Project from the menu with the questions held: the project question when one shows, else nil once
            /// the reply is in.
            func newProject() async -> [String: Any]? {
                await closeTip()
                app.lastNewProject = nil
                holdQuestions = true
                vc.perform(.newProject)
                for _ in 0..<60 {
                    if let q = shownMessage() { return q }
                    if app.lastNewProject != nil { break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                return nil
            }
            await clearChoice()
            // 1: asked, with the box; ticked, then No
            var ok1 = false
            if await dirtyCube(), let q = await newProject() {
                let dsaLabel = JSON.string(q, "dsa_label")
                let box = vc.shownDSA == false && JSON.bool(q, "dsa") && dsaLabel == "Remember my choice."
                vc.answerShownQuestion("☐ " + dsaLabel)
                let ticked = await wait(5) { vc.shownDSA == true && vc.topPresenter is UIAlertController }
                await screen("t40-remember-box")
                let no = label(q, 5104, "No")
                vc.answerShownQuestion(no)
                let done = await wait(10) { app.lastNewProject != nil && app.objects.isEmpty }
                holdQuestions = false
                ok1 = box && ticked && done && !JSON.bool(app.lastNewProject, "canceled")
                notes.append("asked “\(JSON.string(q, "message").prefix(48))…”, box “\(dsaLabel)” \(box), ticked \(ticked); \(no): new project \(done)")
            } else { notes.append("New Project on a dirty project asked nothing (\(app.objects.count) object(s), dirty \(app.projectDirty))") }
            holdQuestions = false
            // 2: the choice is remembered: asks nothing, discards
            var ok2 = false
            if ok1, await dirtyCube() {
                let q = await newProject()
                if let q { vc.answerShownQuestion(label(q, 5101, "Cancel")) }
                let done = await wait(10) { app.lastNewProject != nil && app.objects.isEmpty }
                holdQuestions = false
                ok2 = q == nil && done
                notes.append("remembered: asked again \(q != nil), new project \(done)")
            }
            // 3: Preferences ▸ Clear my choice on... ▸ Unsaved projects: asked again; Yes saves through save_project
            var ok3 = false
            if ok2, await dirtyCube() {
                vc.perform(.preferences)
                // The rows sit at the end of the sheet's lazy list: scrolled down until they are made
                func scrolls(_ v: UIView) -> [UIScrollView] { ((v as? UIScrollView).map { [$0] } ?? []) + v.subviews.flatMap(scrolls) }
                var shown = false
                for _ in 0..<12 where !shown {
                    try? await Task.sleep(for: .milliseconds(400))
                    if let sv = vc.presentedViewController.map({ scrolls($0.view) })?.max(by: { $0.contentSize.height < $1.contentSize.height }) {
                        sv.setContentOffset(CGPoint(x: 0, y: max(0, sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom)), animated: false)
                        sv.layoutIfNeeded()
                    }
                    shown = frame("pref-clear-projects") != nil && frame("pref-clear-presets") != nil
                }
                _ = FlowTargets.shared.scrollIntoView("pref-clear-projects")
                try? await Task.sleep(for: .milliseconds(400))
                // A slow Simulator draws the list's last rows late (held 1337f5a: prefs.set went out, rows unseen):
                // wait for both after the scroll, and tap again if the first tap found no row.
                if !shown { shown = await wait(6) { frame("pref-clear-projects") != nil && frame("pref-clear-presets") != nil } }
                await screen("t40-prefs-clear")
                var tapped = FlowTargets.shared.activate("pref-clear-projects")
                if !tapped { _ = await wait(3) { frame("pref-clear-projects") != nil }; tapped = FlowTargets.shared.activate("pref-clear-projects") }
                try? await Task.sleep(for: .milliseconds(600))
                if vc.presentedViewController != nil { vc.dismiss(animated: false) }
                _ = await wait(3) { vc.presentedViewController == nil }
                let saved0 = app.lastCoreSavedProject
                if let q = await newProject() {
                    vc.answerShownQuestion(label(q, 5103, "Yes"))
                    let done = await wait(15) { app.lastNewProject != nil && app.objects.isEmpty }
                    let exported = await wait(10) { app.lastCoreSavedProject != nil && app.lastCoreSavedProject != saved0 }
                    let dest = app.lastCoreSavedProject
                    let size = dest.flatMap { try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize } ?? 0
                    holdQuestions = false
                    ok3 = shown && tapped && done && exported && size > 0
                    notes.append("Preferences rows \(shown), Clear \(tapped); asked again; Yes: saved \(dest?.lastPathComponent ?? "-") (\(size) bytes), new project \(done)")
                    if let dest { try? FileManager.default.removeItem(at: dest) }
                } else { notes.append("Preferences rows \(shown), Clear \(tapped); not asked again") }
            }
            holdQuestions = false
            await clearChoice()
            check("t40-remember", ok1 && ok2 && ok3, notes.joined(separator: "; "))
        }
        if want("t40-open") {
            var notes: [String] = []
            func clearChoices() async {
                for k in ["save_project_choise", "save_preset_choise"] { _ = await app.run("prefs.set", ["kind": "button", "clear": k]) }
            }
            /// A cube on a new project and a changed wall_loops: the project and a preset both unsaved.
            func dirtyBoth() async -> Bool {
                _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
                for shape in ["Cube", "Cylinder"] { _ = await app.run("object.add_shape", ["shape": shape]) }
                await set("print", "wall_loops", "8")
                await app.refreshPresets()
                let isDirty = dirty(await config("print")) > 0
                return await wait(8) { app.objects.count == 2 && app.projectDirty } && isDirty
            }
            await clean()
            await clearChoices()
            // the project to open: one cube
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
            _ = await app.run("object.add_shape", ["shape": "Cube"])
            _ = await wait(8) { app.objects.count == 1 }
            let doc = await app.saveProject(as: "t40-open")
            var ok1 = false, ok2 = false
            if let doc, await dirtyBoth() {
                await closeTip()
                app.lastLoadReply = nil
                holdQuestions = true
                var task = Task { @MainActor in await app.openProject(doc) }
                // 1: the project question with the box, ticked, No; then the modified presets, ticked, Discard
                let asked = await wait(15) { vc.shownQuestionKind == "message" && vc.topPresenter is UIAlertController }
                let q = asked ? (app.questions.first ?? [:]) : [:]
                let dsaLabel = JSON.string(q, "dsa_label")
                vc.answerShownQuestion("☐ " + dsaLabel)
                // the alert that came back with the ticked box: its buttons answer with the tick
                let ticked = await wait(5) { vc.shownDSA == true
                    && (vc.topPresenter as? UIAlertController)?.actions.contains { $0.title?.hasPrefix("☑") == true } == true }
                vc.answerShownQuestion(JSON.array(q, "buttons").first { JSON.int($0, "id") == 5104 }.map { JSON.string($0, "label") } ?? "No")
                let presets = await wait(10) { vc.shownQuestionKind == "unsaved_presets" && frame("unsaved-btn-discard") != nil }
                let buttons = UnsavedDialogModel.open?.buttons ?? []
                try? await Task.sleep(for: .milliseconds(500))
                await screen("t40-open-presets")
                _ = FlowTargets.shared.activate("unsaved-remember")
                let remember = UnsavedDialogModel.open?.remember ?? false
                _ = FlowTargets.shared.activate("unsaved-btn-discard")
                holdQuestions = false
                await task.value
                let loaded = await wait(10) { app.objects.count == 1 }
                let after = dirty(await config("print"))
                ok1 = asked && dsaLabel == "Remember my choice." && ticked && presets && remember && buttons.contains("save")
                    && !buttons.contains("transfer") && loaded && after == 0
                notes.append("Open: project question \(asked) (“\(JSON.string(q, "message").prefix(40))…”), box ticked \(ticked); presets question \(presets) "
                             + "\(buttons), remember \(remember); opened \(loaded), print dirty \(after)")
                // 2: both choices are remembered: the same Open asks nothing
                if ok1, await dirtyBoth() {
                    await closeTip()
                    app.lastLoadReply = nil
                    holdQuestions = true
                    var kinds: [String] = []
                    task = Task { @MainActor in await app.openProject(doc) }
                    for _ in 0..<75 {
                        if let k = vc.shownQuestionKind { kinds.append(k + ": " + JSON.string(app.questions.first ?? [:], "message").prefix(200)); break }
                        if app.lastLoadReply != nil { break }
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                    holdQuestions = false
                    if !kinds.isEmpty { vc.answerShownQuestion(nil) }
                    await task.value
                    let again = await wait(10) { app.objects.count == 1 }
                    let left = dirty(await config("print"))
                    ok2 = kinds.isEmpty && again && left == 0
                    notes.append("remembered: asked \(kinds), opened \(again), print dirty \(left)")
                }
            } else { notes.append("no saved project or nothing unsaved (\(doc?.lastPathComponent ?? "not saved"))") }
            holdQuestions = false
            await clearChoices()
            if let doc { try? FileManager.default.removeItem(at: doc) }
            check("t40-open", ok1 && ok2, notes.joined(separator: "; "))
        }
        holdQuestions = false
        await clean()
        await app.refreshPresets()
        await closeTip()
        // project.new above emptied the plate: the flow's two fixtures back for the groups after this one.
        let back = await restoreFixtures(vc)
        log("[flow] t23: \(back.note)")
        await closeTip()
    }

    /// The two fixtures the FLOW_ONLY start loads (calibration block, Benchy), on a new project, arranged; done once both
    /// are listed (the sidebar's object rows) and both answer a pick on the canvas (drawn, not only in the model).
    static func restoreFixtures(_ vc: MainViewController) async -> (ok: Bool, note: String) {
        let app = vc.app
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let files = [("calibration-block", "stl"), ("3DBenchy", "drc")].compactMap {
            Bundle.main.url(forResource: $0.0, withExtension: $0.1, subdirectory: "Fixtures")
        }
        if !app.objects.isEmpty { _ = await app.run(Cmd.projectNew, ["skip_confirm": true]) }
        _ = await wait(10) { app.objects.isEmpty }
        _ = await app.importFiles(files)
        let loaded = await wait(30) { app.objects.count >= files.count }
        _ = await app.run(Cmd.arrange)
        let ids = app.objects.map(\.id)
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        var listed = true
        if vc.win.sidebarShown { listed = await wait(10) { ids.allSatisfy { frame("object-\($0)") != nil } } }
        /// The object ids a pick grid over the canvas finds (a busy pick is read again after the next frame).
        func drawn() async -> Set<Int> {
            guard let vp = vc.canvas.viewport else { return [] }
            let b = vc.canvas.bounds
            var seen = Set<Int>()
            for y in stride(from: b.minY + 30, to: b.maxY - 30, by: 20) {
                for x in stride(from: b.minX + 30, to: b.maxX - 30, by: 20) {
                    var k = vp.pickAt(x: x, y: y), tries = 0
                    while JSON.string(k, "kind") == "busy" && tries < 20 {
                        tries += 1; vc.canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(16))
                        k = vp.pickAt(x: x, y: y)
                    }
                    if JSON.string(k, "kind") == "object" { seen.insert(JSON.int(k, "obj", -1)) }
                }
                if Set(ids).isSubset(of: seen) { return seen }
            }
            return seen
        }
        var onCanvas = false, framed = false
        for attempt in 0..<10 {
            vc.canvas.setNeedsRedraw()
            try? await Task.sleep(for: .milliseconds(300))
            if Set(ids).isSubset(of: await drawn()) { onCanvas = true; break }
            if attempt == 2 { vc.canvas.zoom(to: "plate"); framed = true }   // not in view after the new project: frame the plate
        }
        let ok = loaded && ids.count >= files.count && listed && onCanvas
        return (ok, "fixtures back \(ok): objects \(app.objects.map(\.name)) listed \(listed) on the canvas \(onCanvas)\(framed ? " (plate framed)" : "")")
    }
}

import UIKit

/// T51 (2.5.1 File menu and file loading) and T42 open G-code, on the real core:
/// - t51-project: Save Project as writes the 3MF into Projects; New Project empties the plate; Open Project loads the
///   saved file with the same objects (menu.file.{save_project_as,new_project,open_project}, home tiles' actions).
/// - t51-sliced: after a slice, Export G-code writes .gcode, Export plate sliced file <name>_plate_N.gcode.3mf, Export all
///   plate sliced file one .gcode.3mf (menu.file.{export_gcode,export_plate_sliced,export_all_sliced}).
/// - t51-gcode: G-code files follow 2.5.1 Plater::load_files' drop rules: two dropped G-code files show "Only one G-code
///   file can be opened at a time.", a G-code dropped with a model "G-code files and models cannot be loaded together!"
///   (both "G-code loading"), one G-code opened from Files shows in the Preview as a G-code file (only_gcode).
/// - t51-import: Import adds an STL, OBJ, AMF, DRC and SVG each as new objects (file.import_stl_obj_amf, import_drc,
///   import_svg). STEP is the contract test's `step` check; a 3MF as geometry is t29-drop.
/// - t51-export: Export all objects as one STL / as STLs / as one DRC / as DRCs and Export Generic 3MF write their files.
/// - t51-backup (run first) + t51-restore (the next launch): an edited project backed up as the app goes to the background
///   (AppModel.backupForBackground, project.backup_now) and the app ended is offered at the next start (project.restore_check "Previously unsaved items have been detected. Do you
///   want to restore them?") and restored with its objects (file.restore_backup). The launch in between installs the app
///   again, so the data container moves: the backup and the recent project must be found in the new one.
/// Own state: the saved project opened again at the end (t51-gcode, t51-import leave other plates).
extension ScriptedFlow {
    static let t51Steps = ["t51-project", "t51-sliced", "t51-gcode", "t51-import", "t51-export", "t51-backup", "t51-restore"]
    /// Set once this launch has written the backup: only the next launch can offer to restore it.
    private static var t51BackedUp = false

    /// The core's backups (<data>/tmp/orcaslicer_model/<day>/<time#pid#model>/.3mf, Model::get_backup_path), the last first.
    static func t51Backups() -> [(name: String, date: Date)] {
        let fm = FileManager.default
        let root = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support/OrcaSlicerPad/Data/tmp/orcaslicer_model")
        var all: [(name: String, date: Date)] = []
        for day in (try? fm.contentsOfDirectory(atPath: root.path)) ?? [] {
            for one in (try? fm.contentsOfDirectory(atPath: root.appendingPathComponent(day).path)) ?? [] {
                let f = root.appendingPathComponent(day).appendingPathComponent(one).appendingPathComponent(".3mf")
                if let d = (try? fm.attributesOfItem(atPath: f.path))?[.modificationDate] as? Date { all.append((day + "/" + one, d)) }
            }
        }
        return all.sorted { $0.date > $1.date }
    }

    static func partCT51(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock else {
            for s in t51Steps where want(s) { check(s, true, "mock engine: the files are the core's") }
            return
        }
        vc.win.gizmo = nil
        vc.win.tab = .prepare
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t51", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        func exists(_ u: URL?) -> Bool { u.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
        /// A core `message` question: (title, message), answered `answer`.
        func question(_ answer: String = "OK", _ secs: Double = 10) async -> (title: String, message: String)? {
            guard await wait(secs, { vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" }) else { return nil }
            try? await Task.sleep(for: .milliseconds(300))
            let a = vc.topPresenter as? UIAlertController
            let r = (a?.title ?? "", a?.message ?? "")
            vc.answerShownQuestion(answer)
            _ = await wait(5) { vc.topPresenter.view.accessibilityIdentifier != "coreQuestion" }
            return r
        }
        var saved: URL?
        func reopen() async {
            guard let saved else { return }
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
            await app.openProject(saved)
            _ = await wait(20) { !app.objects.isEmpty }
        }

        if want("t51-backup") {
            // a saved project (the first recent project, the backup's origin), then an edit the backup holds: one more object
            // (the flow's drive folder is emptied at each launch, so the recent project is a copy next to it)
            let doc = await app.saveProject(as: "t51-recent")
            let kept = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("t51-recent.3mf")
            try? FileManager.default.removeItem(at: kept)
            if let doc {
                try? FileManager.default.copyItem(at: doc, to: kept)
                if let r = await app.run(Cmd.projectLoad, ["paths": [kept.path], "new_project": true, "recent": kept.path]) { app.applyLoadReply(r) }
            }
            let n0 = app.objects.count
            if let stl = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures") { _ = await app.importFiles([stl]) }
            _ = await wait(10) { app.objects.count > n0 }
            let start = Date()
            app.backupForBackground()
            let written = await wait(8) { (t51Backups().first?.date ?? .distantPast) >= start }
            try? await Task.sleep(for: .seconds(1))   // still there once the queue is empty
            let last = t51Backups().first
            UserDefaults.standard.set(app.objects.count, forKey: "t51.backupObjects")
            t51BackedUp = true
            check("t51-backup", app.objects.count > n0 && n0 > 0 && exists(kept) && written && (last?.date ?? .distantPast) >= start,
                  "objects \(n0) -> \(app.objects.count), backed up \(written) in \(last?.name ?? "-"); the next launch runs t51-restore")
        }

        // The launch after t51-backup restores: in the launch that wrote the backup there is nothing to offer yet.
        if t51BackedUp { print("[orca] FLOW NOTE t51-restore: run FLOW_ONLY=t51-backup, then FLOW_ONLY=t51-restore (a later save removes the backup)") }
        if want("t51-restore"), !t51BackedUp {
            let want = UserDefaults.standard.integer(forKey: "t51.backupObjects")
            // the backup folders under tmp/orcaslicer_model (Model::get_backup_path), for the note
            let found = t51Backups()
            let r = await app.run(Cmd.projectRestoreCheck) ?? [:]
            let offered = JSON.bool(r, "available")
            if offered {
                _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
                app.restoreProject(true)
            }
            let restored = await wait(20) { app.objects.count == want && want > 0 }
            // each flow launch installs the app again, which moves its data to a new container folder, as an app update
            // does on an iPad: the recent project of the last launch must name the file where it is now
            await app.refreshRecent()
            let recent = app.recentItems.first { JSON.string($0, "path").hasSuffix("/Documents/t51-recent.3mf") }.map { JSON.string($0, "path") } ?? ""
            let recentOK = recent.contains(URL(fileURLWithPath: NSHomeDirectory()).lastPathComponent) && FileManager.default.fileExists(atPath: recent)
            check("t51-restore", offered && JSON.string(r, "message").contains("Previously unsaved items have been detected") && restored && recentOK,
                  "recent project found \(recentOK) (\(recent.suffix(60))); backups \(found.prefix(3).map(\.name)); offered \(offered): '\(JSON.string(r, "title"))' '\(JSON.string(r, "message"))'; objects \(app.objects.count) (backed up \(want))")
        }

        if want("t51-project") || want("t51-sliced") || want("t51-gcode") || want("t51-import") || want("t51-export") {
            let n0 = app.objects.count
            saved = await app.saveProject(as: "t51-project")
            if want("t51-project") {
                _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
                let emptied = await wait(10) { app.objects.isEmpty }
                if let saved { await app.openProject(saved) }
                let opened = await wait(20) { app.objects.count == n0 }
                check("t51-project", exists(saved) && saved?.deletingLastPathComponent().lastPathComponent == "Projects" && emptied && opened && n0 > 0,
                      "saved \(saved?.lastPathComponent ?? "-") in \(saved?.deletingLastPathComponent().lastPathComponent ?? "-"); new project empty \(emptied); opened \(app.objects.count)/\(n0) objects")
            }
        }

        var gcode: URL?
        if want("t51-sliced") || want("t51-gcode") {
            if !app.plateSliced { app.slicePlate(); _ = await wait(3) { app.slice.isRunning }; _ = await wait(300) { app.slice == .done || app.plateSliced } }
            gcode = await app.exportGcode()
            if want("t51-sliced") {
                let plate = await app.exportSlicedFile()
                let all = await app.exportAllSliced()
                check("t51-sliced", app.plateSliced && exists(gcode) && gcode?.pathExtension == "gcode" && exists(plate)
                      && plate?.lastPathComponent.hasSuffix(".gcode.3mf") == true && plate?.lastPathComponent.contains("_plate_") == true
                      && exists(all) && all?.lastPathComponent.hasSuffix(".gcode.3mf") == true,
                      "sliced \(app.plateSliced); G-code \(gcode?.lastPathComponent ?? "-"), plate \(plate?.lastPathComponent ?? "-"), all \(all?.lastPathComponent ?? "-")")
            }
        }

        if want("t51-gcode") {
            var notes: [String] = []
            var ok = false
            if let g = gcode {
                let g1 = tmp.appendingPathComponent("t51-a.gcode"), g2 = tmp.appendingPathComponent("t51-b.gcode")
                for u in [g1, g2] { try? FileManager.default.removeItem(at: u); try? FileManager.default.copyItem(at: g, to: u) }
                vc.openExternal([g1, g2], dropped: true)
                let two = await question()
                let stl = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures")
                vc.openExternal([g1] + (stl.map { [$0] } ?? []), dropped: true)
                let mixed = await question()
                vc.openExternal([g1])   // Files' "Open in"
                _ = await question("OK", 3)   // a save-changes question, if the core asks
                let tab = await wait(20) { vc.win.tab == .preview }
                let only = JSON.bool(await app.run(Cmd.projectState), "only_gcode")
                await screen("t51-gcode")
                // no models and no save while a G-code file is previewed (Plater::load_files, can_save)
                let off = [MenuAction.importModel, .importZip, .saveProject, .saveProjectAs].map { vc.isEnabled($0) }
                let before = app.objects.count
                vc.openExternal(stl.map { [$0] } ?? [], dropped: true)
                let models = await question()
                try? await Task.sleep(for: .milliseconds(500))
                let refused = models?.message == "Unable to add models in preview mode" && app.objects.count == before && vc.win.tab == .preview
                    && off == [false, false, false, false] && app.onlyGcode
                notes.append("while previewed: imports and saves on \(off), a model '\(models?.message ?? "nothing")', refused \(refused)")
                notes.append("two: '\(two?.title ?? "-")' '\(two?.message ?? "nothing")'; mixed: '\(mixed?.message ?? "nothing")'; one: only_gcode \(only), Preview \(tab)")
                ok = two?.title == "G-code loading" && two?.message == "Only one G-code file can be opened at a time."
                    && mixed?.message == "G-code files and models cannot be loaded together!" && only && tab && refused
                await reopen()
                vc.win.tab = .prepare
            } else { notes.append("no G-code exported") }
            check("t51-gcode", ok, notes.joined(separator: "; "))
        }

        if want("t51-import") {
            let cube = Bundle.main.url(forResource: "cube", withExtension: "obj", subdirectory: "Fixtures")
            let drc = Bundle.main.url(forResource: "Voron_Design_Cube_v7", withExtension: "drc", subdirectory: "OrcaCoreResources/handy_models")
            let stl = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures")
            let amf = tmp.appendingPathComponent("t51-tetra.amf"), svg = tmp.appendingPathComponent("t51-square.svg")
            let v = [(0, 0, 0), (20, 0, 0), (0, 20, 0), (0, 0, 20)], t = [(0, 2, 1), (0, 1, 3), (0, 3, 2), (1, 2, 3)]
            let amfText = "<?xml version=\"1.0\" encoding=\"UTF-8\"?>\n<amf unit=\"millimeter\"><object id=\"0\"><mesh><vertices>"
                + v.map { "<vertex><coordinates><x>\($0.0)</x><y>\($0.1)</y><z>\($0.2)</z></coordinates></vertex>" }.joined()
                + "</vertices><volume>" + t.map { "<triangle><v1>\($0.0)</v1><v2>\($0.1)</v2><v3>\($0.2)</v3></triangle>" }.joined()
                + "</volume></mesh></object></amf>\n"
            try? amfText.write(to: amf, atomically: true, encoding: .utf8)
            try? "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"20mm\" height=\"20mm\" viewBox=\"0 0 20 20\"><path d=\"M0 0 H20 V20 H0 Z\" fill=\"black\"/></svg>\n"
                .write(to: svg, atomically: true, encoding: .utf8)
            var notes: [String] = []
            var ok = true
            for (label, url) in [("STL", stl), ("OBJ", cube), ("AMF", Optional(amf)), ("DRC", drc), ("SVG", Optional(svg))] {
                guard let url else { notes.append("\(label): no fixture"); ok = false; continue }
                let n = app.objects.count
                _ = await app.importFiles([url], asImport: true)
                _ = await question("OK", 1)   // a notice (too large / geometry only), if any
                let added = await wait(15) { app.objects.count > n }
                ok = ok && added
                notes.append("\(label) \(url.lastPathComponent): \(n) -> \(app.objects.count)")
            }
            await screen("t51-import")
            check("t51-import", ok, notes.joined(separator: "; "))
        }

        if want("t51-export") {
            var notes: [String] = []
            let one = await app.exportModels(Cmd.exportSTL)
            let many = await app.exportModels(Cmd.exportSTL, multi: true)
            let oneDrc = await app.exportModels(Cmd.exportSTL, format: "drc")
            let manyDrc = await app.exportModels(Cmd.exportSTL, format: "drc", multi: true)
            let g3mf = await app.exportModels(Cmd.exportGeneric3mf)
            func desc(_ u: [URL]) -> String { "\(u.count) \(Set(u.map(\.pathExtension)).sorted())" }
            notes.append("one STL \(desc(one)), STLs \(desc(many)), one DRC \(desc(oneDrc)), DRCs \(desc(manyDrc)), generic 3MF \(desc(g3mf)); objects \(app.objects.count)")
            let ok = one.count == 1 && one.allSatisfy { $0.pathExtension == "stl" && exists($0) }
                && many.count > 1 && many.allSatisfy { $0.pathExtension == "stl" && exists($0) }
                && oneDrc.count == 1 && oneDrc.allSatisfy { $0.pathExtension == "drc" && exists($0) }
                && manyDrc.count > 1 && manyDrc.allSatisfy { $0.pathExtension == "drc" && exists($0) }
                && g3mf.count == 1 && g3mf.allSatisfy { $0.pathExtension == "3mf" && exists($0) }
            check("t51-export", ok, notes.joined(separator: "; "))
        }

        if want("t51-import") || want("t51-export") { await reopen() }
    }
}

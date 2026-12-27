import UIKit

/// FLOW_ONLY=reload: Reload from disk (Plater::reload_from_disk) with the documents the user picked, and the clean-up
/// of old working copies.
/// - reload-source: the picked file outside the app folder changed, then its copy in Models: each reload takes the newer.
/// - reload-restart: a new start of the app (the saved sources, another container path) and a cleaned-up working copy.
/// - reload-ask: a file that is gone is asked for: Cancel, the same name, another name with No and with Yes.
/// - reload-project: a saved project's model is found beside the project's document.
/// - reload-prune: copies and exports older than two weeks go, newer ones and the list of sources stay.
extension ScriptedFlow {
    static let reloadSteps = ["reload-source", "reload-restart", "reload-ask", "reload-project", "reload-prune"]

    static func partCReload(_ vc: MainViewController) async {
        let app = vc.app, drive = app.drive, fm = FileManager.default
        guard !app.engine.isMock, let models = drive.folder(.models), let projects = drive.folder(.projects), let root = drive.root else {
            for s in reloadSteps where want(s) { check(s, app.engine.isMock, "mock engine: no files to reload") }
            return
        }
        #if DEBUG
        let tmp = fm.temporaryDirectory.appendingPathComponent("reload-flow")
        let a = tmp.appendingPathComponent("a/reload-part.stl"), b = tmp.appendingPathComponent("b/reload-part.stl")
        let other = tmp.appendingPathComponent("b/reload-other.stl"), kept = models.appendingPathComponent("reload-part.stl")
        func box(_ x: Double, _ to: URL) {
            try? fm.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? boxSTL(x, 10, 10).write(to: to, atomically: true, encoding: .utf8)
        }
        func clean() {
            try? fm.removeItem(at: tmp)
            for dir in [models, projects] {
                for u in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent.hasPrefix("reload-") { try? fm.removeItem(at: u) }
            }
        }
        /// The working copies of a file name, newest last.
        func copies(_ name: String) -> [URL] {
            ((try? fm.contentsOfDirectory(at: drive.workingImports, includingPropertiesForKeys: nil)) ?? [])
                .map { $0.appendingPathComponent(name) }.filter { fm.fileExists(atPath: $0.path) }
        }
        func width() -> Double { app.objects.first?.size.first ?? 0 }
        func isWidth(_ x: Double) async -> Bool { await wait(6) { abs(width() - x) < 0.01 } }
        func start() async {
            _ = await app.run("project.new", ["skip_confirm": true])
            vc.win.tab = .prepare; vc.win.gizmo = nil
            clean(); for u in copies("reload-part.stl") + copies("reload-other.stl") { try? fm.removeItem(at: u.deletingLastPathComponent()) }
            box(20, a)
            _ = await app.importFiles([a]); _ = await wait(10) { app.objects.count == 1 }
            if let id = app.objects.first?.id { app.select(object: id); _ = await wait(3) { app.selection == [id] } }
        }
        /// Every document of the model and its working copies gone.
        func loseAll() {
            for u in [a, b, kept] + copies("reload-part.stl") + copies("reload-other.stl") { try? fm.removeItem(at: u) }
            for u in (try? fm.contentsOfDirectory(at: models, includingPropertiesForKeys: nil)) ?? [] where u.lastPathComponent.hasPrefix("reload-") { try? fm.removeItem(at: u) }
        }
        /// Waits for the question whose text has `text`, then presses Yes or No.
        func answer(_ text: String, _ yes: Bool) async -> Bool {
            let shown = await wait(8) { (vc.topPresenter as? UIAlertController)?.message?.contains(text) == true && ReloadFilePicker.pressForTest != nil }
            if shown { try? await Task.sleep(for: .milliseconds(400)); ReloadFilePicker.pressForTest?(yes) }
            return shown
        }
        func pick(_ url: URL) async -> Bool {
            guard await wait(8, { vc.topPresenter is UIDocumentPickerViewController && ReloadFilePicker.current != nil }),
                  let c = vc.topPresenter as? UIDocumentPickerViewController else { return false }
            try? await Task.sleep(for: .milliseconds(600))
            ReloadFilePicker.current?.documentPicker(c, didPickDocumentsAt: [url])
            return true
        }
        /// Runs the menu's reload while `during` answers its questions; true when both ended.
        func reload(_ during: () async -> Bool = { true }) async -> Bool {
            var ended = false
            Task { await vc.reloadFromDisk(); ended = true }
            let ok = await during()
            let done = await wait(15) { ended }
            return ok && done && !(vc.presentedViewController is UIAlertController)
        }

        if want("reload-source") {
            await start()
            let w0 = width()
            box(30, a); let r1 = await reload(), w1 = await isWidth(30)
            box(35, kept); let r2 = await reload(), w2 = await isWidth(35)
            check("reload-source", abs(w0 - 20) < 0.01 && r1 && w1 && r2 && w2,
                  "imported \(w0) mm; the picked file changed: 30 \(w1); its copy in Models changed: 35 \(w2)")
        }

        if want("reload-restart") {
            await start()
            let copy = copies("reload-part.stl").first
            box(45, a)
            if let copy { try? fm.removeItem(at: copy.deletingLastPathComponent()) }
            let r1 = await reload(), w1 = await isWidth(45)
            let fresh = DriveFolder()   // what a new start reads
            try? fresh.useTestFolder(root)
            if let copy { try? fm.removeItem(at: copy.deletingLastPathComponent()) }
            let key = copy.map { $0.deletingLastPathComponent().lastPathComponent + "/" + $0.lastPathComponent } ?? "-"
            let back = await fresh.restoreImport("/var/old-container/Library/Application Support/OrcaSlicerPad/Working/Imports/" + key, objectFile: "")
            let same = back?.path == copy?.path && copy != nil && fm.contentsEqual(atPath: copy?.path ?? "", andPath: a.path)
            let climbs = await fresh.restoreImport("/x/Working/Imports/../sources.json", objectFile: "")
            check("reload-restart", r1 && w1 && same && climbs == nil,
                  "cleaned-up copy brought back without a question: 45 \(w1); after a restart, from another container path \(same); a path out of the folder refused \(climbs == nil)")
        }

        if want("reload-ask") {
            await start()
            var bad: [String] = []
            loseAll()
            box(50, b); box(60, other)
            if !(await reload { await answer("Please select a file (reload-part.stl):", false) }) { bad.append("no question for the missing file") }
            if !(await isWidth(20)) { bad.append("Cancel changed the model to \(width())") }
            if !(await reload { let q = await answer("Please select a file", true); return await pick(b) && q }) { bad.append("same name: no picker") }
            if !(await isWidth(50)) { bad.append("same name gave \(width())") }
            loseAll()
            if !(await reload { let q = await answer("Please select a file", true), p = await pick(other); return await answer("Do you want to replace it?", false) && q && p }) { bad.append("other name: no question (No)") }
            if !(await isWidth(50)) { bad.append("No changed the model to \(width())") }
            if !(await reload { let q = await answer("Please select a file", true), p = await pick(other); return await answer("Do you want to replace it?", true) && q && p }) { bad.append("other name: no question (Yes)") }
            if !(await isWidth(60)) { bad.append("Yes gave \(width())") }
            check("reload-ask", bad.isEmpty, bad.isEmpty ? "Cancel keeps 20; same name → 50; other name: No keeps 50, Yes → 60" : bad.joined(separator: "; "))
        }

        if want("reload-project") {
            await start()
            let doc = await app.saveProject(as: "reload-project")
            loseAll()
            box(70, projects.appendingPathComponent("reload-part.stl"))
            _ = await app.run("project.new", ["skip_confirm": true]); _ = await wait(4) { app.objects.isEmpty }
            if let doc { _ = await app.importFiles([doc]) }
            let opened = await wait(12) { app.objects.count == 1 }
            if let id = app.objects.first?.id { app.select(object: id); _ = await wait(3) { app.selection == [id] } }
            let w0 = width(), r1 = await reload(), w1 = await isWidth(70)
            check("reload-project", doc != nil && opened && abs(w0 - 20) < 0.01 && r1 && w1,
                  "reopened \(opened) with \(w0) mm; the model beside the project's document: 70 \(w1), now \(width())")
        }

        if want("reload-prune") {
            let old = Date(timeIntervalSinceNow: -20 * 86400), sources = drive.workingImports.appendingPathComponent("sources.json")
            let gone = [drive.workingImports.appendingPathComponent("reload-old"), drive.workingExports.appendingPathComponent("reload-old.gcode")]
            let stay = [drive.workingImports.appendingPathComponent("reload-new"), drive.workingExports.appendingPathComponent("reload-new.gcode")]
            for u in gone + stay {
                if u.pathExtension.isEmpty { box(5, u.appendingPathComponent("x.stl")) } else { try? "G28".write(to: u, atomically: true, encoding: .utf8) }
            }
            let hadSources = fm.fileExists(atPath: sources.path)
            for u in gone + [sources] { try? fm.setAttributes([.modificationDate: old], ofItemAtPath: u.path) }
            let n = await drive.removeOldWorkingCopies()
            let left = gone.filter { fm.fileExists(atPath: $0.path) }.count, kept = stay.filter { fm.fileExists(atPath: $0.path) }.count
            check("reload-prune", n >= 2 && left == 0 && kept == 2 && (!hadSources || fm.fileExists(atPath: sources.path)),
                  "\(n) removed, \(left) old left, \(kept) of 2 new kept, list of sources kept \(fm.fileExists(atPath: sources.path))")
            for u in stay { try? fm.removeItem(at: u) }
        }
        _ = await app.run("project.new", ["skip_confirm": true])
        clean()
        #endif
    }
}

import UIKit

/// The project of the last session comes back (Core/src/Backup.cpp, AppModel.restoreLastSession), saved through the app
/// first, as a user does. A case takes two launches: one writes, the `-back` step of the next one restores. Every launch
/// installs the app again, so the data container moves, and empties the flow's Projects folder:
///   FLOW_ONLY=restore-crash, then restore-crash-back,restore-bg, then restore-bg-back,restore-saved,
///   then restore-saved-back,restore-again, then restore-again-back,restore-edits, then restore-edits-back,restore-other,
///   then restore-other-back.
/// - restore-crash: a saved project changed afterwards (one more object) and backed up, the app in front when it ended: the
///   question is offered, and Restore brings back every object, also those only the saved file holds.
/// - restore-bg: the same with a project opened from Projects, ended in the background: back without a question, still
///   changed, and Save goes to its document.
/// - restore-saved: opened and not changed, ended in the background: back as it was opened.
/// - restore-again: the project restore-saved-back brought back, changed and ended again. Its document was written by
///   another device meanwhile: Save must ask before it replaces it.
/// - restore-edits: copies that share a mesh in the saved file, then one painted, one renamed, one with a new mesh and one
///   made an object of its own: edits after which upstream writes no backup of the object.
/// - restore-other: a project of another program, whose objects have other names in the file, changed.
extension ScriptedFlow {
    static let restoreSteps = ["restore-crash", "restore-crash-back", "restore-bg", "restore-bg-back",
                               "restore-saved", "restore-saved-back", "restore-again", "restore-again-back",
                               "restore-edits", "restore-edits-back", "restore-other", "restore-other-back"]
    /// Set once this launch has written a case: only the next launch can restore it.
    private static var restoreWrote = false

    static func partCRestore(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock else {
            for s in restoreSteps where want(s) { check(s, true, "mock engine: the backup is the core's") }
            return
        }
        vc.win.gizmo = nil
        vc.win.tab = .prepare
        let d = UserDefaults.standard
        let documentDate = d.object(forKey: "restore.documentDate") as? Date
        func seen() -> [String] { app.objects.map { "\($0.name) \($0.facets)\($0.supportPainted ? " painted" : "")" } }

        func addObject() async -> Bool {
            let n0 = app.objects.count
            if let stl = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures") { _ = await app.importFiles([stl]) }
            return await wait(10) { app.objects.count == n0 + 1 }
        }
        /// Backs up (a changed project: until the backup is there) and notes what the next launch must bring back.
        func end(_ step: String, ok: Bool, background: Bool, changed: Bool) async {
            let start = Date()
            if background { app.backupForBackground() } else { _ = await app.run(Cmd.projectBackupNow) }
            let written = changed ? await wait(20) { (t51Backups().first?.date ?? .distantPast) >= start } : true
            let seconds = Date().timeIntervalSince(start)
            app.noteBackground(background)
            d.set(seen(), forKey: "restore.objects")
            d.set(d.object(forKey: AppModel.documentDateKey), forKey: "restore.documentDate")
            d.set(app.projectName, forKey: "restore.name")
            restoreWrote = true
            check(step, ok && written && app.projectDirty == changed && app.objects.count > (changed ? 1 : 0),
                  "done \(ok); '\(app.projectName)' \(seen()), changed \(app.projectDirty), backed up \(written) after \(String(format: "%.1f", seconds)) s in \(t51Backups().first?.name ?? "-")")
        }
        /// Starts as the app does and checks what came back. `newer`: the document was written again meanwhile.
        func back(_ step: String, asked: Bool, changed: Bool, document: String?, newer: Bool = false) async {
            let names = d.stringArray(forKey: "restore.objects") ?? [], name = d.string(forKey: "restore.name") ?? ""
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
            // the user's document is still there, where this launch emptied the folder
            if let document, let file = app.drive.folder(.projects)?.appendingPathComponent(document) {
                try? Data().write(to: file)
                if !newer, let documentDate { try? FileManager.default.setAttributes([.modificationDate: documentDate], ofItemAtPath: file.path) }
            }
            var offer: [String: Any]?
            let sub = app.$restoreOffer.sink { if let o = $0 { offer = o } }
            defer { sub.cancel() }
            await app.restoreLastSession(closedInBackground: app.closedInBackground)
            // the window's question, then Restore as its button does
            let shown = offer != nil ? await wait(5) { vc.presentedViewController?.view.accessibilityIdentifier == "restoreProject" } : false
            if shown {
                await withCheckedContinuation { c in vc.dismiss(animated: false) { c.resume() } }
                app.restoreProject(true)
            }
            let came = await wait(20) { seen() == names && !names.isEmpty && app.projectName == name && app.projectDirty == changed }
            let expected = newer ? nil : document
            _ = await wait(5) { app.openDocument?.lastPathComponent == expected }   // set after the core's reply, the project event comes before it
            let doc = app.openDocument?.lastPathComponent
            check(step, came && (offer != nil) == asked && shown == asked && doc == expected,
                  "asked \(offer != nil), shown \(shown); objects \(seen()) of \(names); '\(app.projectName)' of '\(name)', changed \(app.projectDirty), document \(doc ?? "-")")
        }
        /// The plate saved as `name`, then opened from Projects as a user does.
        func open(_ name: String) async -> Bool {
            guard let doc = await app.saveProject(as: name) else { return false }
            let n = app.objects.count
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
            await app.openProject(doc)
            return await wait(20) { app.objects.count == n && n > 0 }
        }

        if want("restore-crash") {
            let saved = await app.saveProject(as: "restore-crash") != nil
            let added = await addObject()
            await end("restore-crash", ok: saved && added, background: false, changed: true)
        }
        if want("restore-crash-back"), !restoreWrote { await back("restore-crash-back", asked: true, changed: true, document: "restore-crash.3mf") }
        if want("restore-bg") {
            let opened = await open("restore-bg")
            let added = await addObject()
            await end("restore-bg", ok: opened && added, background: true, changed: true)
        }
        if want("restore-bg-back"), !restoreWrote { await back("restore-bg-back", asked: false, changed: true, document: "restore-bg.3mf") }
        if want("restore-saved") {
            let opened = await open("restore-saved")
            await end("restore-saved", ok: opened, background: true, changed: false)
        }
        if want("restore-saved-back"), !restoreWrote { await back("restore-saved-back", asked: false, changed: false, document: "restore-saved.3mf") }
        if want("restore-again") {
            let added = await addObject()
            await end("restore-again", ok: added, background: true, changed: true)
        }
        if want("restore-again-back"), !restoreWrote { await back("restore-again-back", asked: false, changed: true, document: "restore-saved.3mf", newer: true) }
        if want("restore-edits") {
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
            let added = await addObject()
            _ = await app.run(Cmd.selectionSet, ["items": [["obj": 0]]])
            _ = await app.run(Cmd.objectsClone, ["copies": 3])
            let opened = await open("restore-edits")
            _ = await app.run("object.rename", ["obj": 1, "name": "renamed"])
            let facets = app.objects.count > 2 ? app.objects[2].facets : 0
            _ = await app.run(Cmd.selectionSet, ["items": [["obj": 2]]])
            _ = await app.run("menu.run", ["id": "smooth"])
            let smoothed = await wait(10) { app.objects.count > 2 && app.objects[2].facets > facets }
            _ = await app.run(Cmd.selectionSet, ["items": [["obj": 3]]])
            _ = await app.run(Cmd.objectsInstances, ["delta": 1])
            _ = await app.run(Cmd.selectionSet, ["items": [["obj": 3]]])
            _ = await app.run("menu.run", ["id": "instance_to_object"])
            let own = await wait(10) { app.objects.count == 5 }
            // the backup of these edits first: painting alone follows it
            _ = await app.run(Cmd.projectBackupNow)
            try? await Task.sleep(for: .seconds(3))
            app.select(object: 0)
            _ = await wait(3) { app.selection.contains(0) }
            let canvas = vc.canvas
            canvas.setView("top"); canvas.zoom(to: "all"); canvas.setNeedsRedraw()
            try? await Task.sleep(for: .seconds(1))
            _ = vc.canvasController.tapTool("support")
            _ = await wait(4) { vc.win.gizmo == "Support painting" && PaintModel.shared.kind == "support" && JSON.int(PaintModel.shared.state, "object", -1) == 0 }
            try? await Task.sleep(for: .seconds(1))
            var hits: [CGPoint] = [], covered = 0
            for y in stride(from: canvas.bounds.minY + 20, to: canvas.bounds.maxY - 20, by: 6) { for x in stride(from: canvas.bounds.minX + 20, to: canvas.bounds.maxX - 20, by: 6) {
                if let k = canvas.viewport?.pickAt(x: x, y: y), JSON.string(k, "kind") == "object", JSON.int(k, "obj", -1) == 0 {
                    // only where a finger reaches the 3D view: in a wide window the tool's panel floats over part of the object
                    let p = CGPoint(x: x, y: y)
                    if let w = canvas.window, w.hitTest(canvas.convert(p, to: w), with: nil)?.isDescendant(of: canvas) == true { hits.append(p) } else { covered += 1 }
                }
            } }
            if let mid = hits.dropFirst(hits.count / 2).first {
                let row = hits.filter { $0.y == mid.y }.map(\.x)
                await SyntheticTouch(canvas).drag(0, from: CGPoint(x: (row.min() ?? mid.x) + 2, y: mid.y), to: CGPoint(x: (row.max() ?? mid.x) - 2, y: mid.y), steps: 12)
            }
            let painted = await wait(5) { app.objects.first?.supportPainted == true }
            log("restore-edits: added \(added), opened \(opened), smoothed \(smoothed), own \(own), painted \(painted); \(hits.count) points on the object and \(covered) under a panel, tool \(vc.win.gizmo ?? "none"), 3D view \(canvas.bounds.size)")
            if !painted { await screen("restore-edits-paint") }
            vc.win.gizmo = nil
            await end("restore-edits", ok: added && opened && smoothed && own && painted, background: true, changed: true)
        }
        if want("restore-edits-back"), !restoreWrote { await back("restore-edits-back", asked: false, changed: true, document: "restore-edits.3mf") }
        if want("restore-other") {
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
            var opened = false
            if let file = Bundle.main.url(forResource: "auto_pa_line_dual", withExtension: "3mf", subdirectory: "OrcaCoreResources/calib/pressure_advance") { await app.openProject(file); opened = await wait(20) { app.objects.count > 0 } }
            let added = await addObject()
            await end("restore-other", ok: opened && added, background: true, changed: true)
        }
        if want("restore-other-back"), !restoreWrote { await back("restore-other-back", asked: false, changed: true, document: nil) }
    }
}

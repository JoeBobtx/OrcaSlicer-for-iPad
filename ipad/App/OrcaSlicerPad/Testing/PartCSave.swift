import UIKit

/// Saving never costs the user a file (security audit 2026-12-26). FLOW_ONLY=save.
/// - save-ask: a project saves over its own document without a question; another file of its name asks (Cancel leaves it,
///   Keep Both takes a free name, Replace writes it), and so does an export.
/// - save-fail: a save that cannot write the folder leaves the old document as it was and the project unsaved, from the menu
///   and from New Project's Yes, which then keeps the project open.
/// - prefs-interval: no text typed as the backup interval stops the app or reaches the config unreadable.
extension ScriptedFlow {
    static let saveSteps = ["save-ask", "save-fail", "prefs-interval"]

    static func partCSave(_ vc: MainViewController) async {
        let app = vc.app, fm = FileManager.default
        guard saveSteps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock, let projects = app.drive.folder(.projects), let models = app.drive.folder(.models) else {
            for s in saveSteps where want(s) { check(s, app.engine.isMock, "mock engine, or no folder") }
            return
        }
        let name = "audit-save", doc = projects.appendingPathComponent(name + ".3mf"), second = projects.appendingPathComponent(name + " (2).3mf")
        func cleanFiles() {
            for f in [doc, second, models.appendingPathComponent(name + ".stl"), models.appendingPathComponent(name + " (2).stl")] { try? fm.removeItem(at: f) }
        }
        func data(_ u: URL) -> Data? { try? Data(contentsOf: u) }
        func newWith(_ shape: String) async -> Bool {
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
            _ = await app.run("object.add_shape", ["shape": shape])
            return await wait(8) { app.objects.count == 1 && app.projectDirty }
        }
        var asked = 0
        app.askExistingFile = { [weak vc] n, f in asked += 1; return await vc?.askExistingFile(n, in: f) ?? .cancel }
        defer { app.askExistingFile = { _, _ in .replace } }
        /// Runs `save`, answers its question with the button `title`; false when no question came. The question before
        /// must be off the screen first: its buttons have answered already.
        func answering(_ title: String, _ save: @escaping @MainActor () async -> URL?) async -> (Bool, URL?) {
            _ = await wait(6) { vc.presentedViewController == nil }
            let task = Task { @MainActor in await save() }
            let up = await wait(20) { vc.topPresenter.view.accessibilityIdentifier == "existingFile" && !vc.topPresenter.isBeingPresented }
            guard up, let a = vc.topPresenter as? UIAlertController, let b = a.actions.first(where: { $0.title == title }) else { return (false, await task.value) }
            if title == "Keep Both" { await screen("save-ask") }
            typealias Handler = @convention(block) (UIAlertAction) -> Void
            let h = b.value(forKey: "handler").map { unsafeBitCast($0 as AnyObject, to: Handler.self) }
            a.dismiss(animated: false)
            h?(b)
            return (h != nil, await task.value)
        }
        _ = await wait(6) { vc.presentedViewController == nil }
        cleanFiles()

        if want("save-ask") {
            var ok = true, said: [String] = []
            func expect(_ what: String, _ good: Bool) { ok = ok && good; said.append("\(what) \(good)") }
            _ = await newWith("Cube")
            let first = await app.saveProject(as: name), cube = data(doc)
            expect("free name, no question", first?.lastPathComponent == doc.lastPathComponent && asked == 0 && (cube?.count ?? 0) > 0)
            _ = await app.run("object.add_shape", ["shape": "Cylinder"])
            _ = await wait(8) { app.projectDirty }
            let again = await app.saveProject(), two = data(doc)
            expect("own document, no question", again == first && asked == 0 && two != nil && two != cube && !app.projectDirty)

            _ = await newWith("Cone")
            let (q1, r1) = await answering("Cancel") { await app.saveProject(as: name) }
            expect("Cancel leaves it", q1 && r1 == nil && data(doc) == two && app.projectDirty)
            let (q2, r2) = await answering("Keep Both") { await app.saveProject(as: name) }
            expect("Keep Both", q2 && r2?.lastPathComponent == second.lastPathComponent && data(doc) == two && fm.fileExists(atPath: second.path)
                   && app.projectName == name + " (2)")
            _ = await newWith("Sphere")
            let (q3, r3) = await answering("Replace") { await app.saveProject(as: name) }
            expect("Replace", q3 && r3?.lastPathComponent == doc.lastPathComponent && data(doc) != two && asked == 3)

            await app.openProject(doc)
            _ = await wait(10) { app.projectName == name && app.objects.count == 1 }
            _ = await app.run("object.add_shape", ["shape": "Cube"])
            _ = await wait(8) { app.projectDirty }
            let opened = await app.saveProject()
            expect("opened from Projects, no question", opened?.lastPathComponent == doc.lastPathComponent && asked == 3)

            let e1 = await app.exportModels(Cmd.exportSTL)
            let stl = e1.first.flatMap(data)
            _ = await app.run("object.add_shape", ["shape": "Cone"])
            let (q4, r4) = await answering("Keep Both") { await app.exportModels(Cmd.exportSTL).first }
            expect("export asks", e1.count == 1 && q4 && r4 != nil && r4 != e1.first && e1.first.flatMap(data) == stl)
            check("save-ask", ok, said.joined(separator: "; "))
        }

        if want("save-fail") {
            var ok = true, said: [String] = []
            func expect(_ what: String, _ good: Bool) { ok = ok && good; said.append("\(what) \(good)") }
            cleanFiles()
            _ = await newWith("Cube")
            _ = await app.saveProject(as: name)
            let old = data(doc)
            _ = await app.run("object.add_shape", ["shape": "Cone"])
            _ = await wait(8) { app.projectDirty }
            try? fm.setAttributes([.posixPermissions: 0o555], ofItemAtPath: projects.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: projects.path) }

            let r = await app.saveProject()
            let told = await wait(5) { app.alert != nil || vc.topPresenter is UIAlertController }
            _ = await wait(5) { app.projectDirty }
            expect("menu: error, old file kept, still unsaved", r == nil && told && old != nil && data(doc) == old && app.projectDirty)
            _ = await wait(3) { vc.topPresenter is UIAlertController }
            vc.dismissAlertForTest()   // also lets the next alert show
            app.alert = nil
            if vc.presentedViewController != nil { vc.dismiss(animated: false) }
            _ = await wait(3) { vc.presentedViewController == nil }

            holdQuestions = true
            app.lastNewProject = nil
            vc.perform(.newProject)
            let q = await wait(10) { vc.shownQuestionKind == "message" && vc.topPresenter is UIAlertController }
            let yes = JSON.array(app.questions.first ?? [:], "buttons").first { JSON.int($0, "id") == 5103 }.map { JSON.string($0, "label") } ?? "Yes"
            vc.answerShownQuestion(yes)
            _ = await wait(15) { app.alert != nil }
            try? await Task.sleep(for: .seconds(1))
            expect("New Project, Yes: old file kept, project open", q && data(doc) == old && app.objects.count == 2 && app.projectDirty)
            holdQuestions = false
            _ = await wait(3) { vc.topPresenter is UIAlertController }
            vc.dismissAlertForTest()   // also lets the next alert show
            app.alert = nil
            if vc.presentedViewController != nil { vc.dismiss(animated: false) }
            _ = await wait(3) { vc.presentedViewController == nil }

            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: projects.path)
            let after = await app.saveProject()
            let left = (try? fm.contentsOfDirectory(atPath: projects.path))?.filter { $0.hasSuffix(".tmp") } ?? []
            expect("saves once the folder can be written, no temporary left", after != nil && data(doc) != old && !app.projectDirty && left.isEmpty)
            check("save-fail", ok, said.joined(separator: "; "))
        }

        if want("prefs-interval") {
            func row(_ v: String, _ kind: String = "backup", _ lo: Double? = nil, _ hi: Double? = nil) -> String {
                CorePreferencesPage.inRange(v, kind: kind, min: lo, max: hi, now: "10")
            }
            let typed = [row("1e30"), row("inf"), row("nan"), row("abc"), row("-5"), row("2.6"), row("30"), row("1e30", "spinctrl", 1, 100), row("text", "input")]
            let right = ["86400", "10", "10", "10", "0", "3", "30", "100", "text"]
            var kept: [String] = []
            func interval(_ r: [String: Any]?) -> String? {
                JSON.array(r ?? [:], "tabs").flatMap { JSON.array($0, "items") }.first { JSON.string($0, "kind") == "backup" }.map { JSON.string($0, "interval") }
            }
            let before = interval(await app.run("prefs.get")) ?? "10"
            for v in ["25", "abc", "99999999999999999999999", ""] { kept.append(interval(await app.run("prefs.set", ["kind": "backup", "interval": v])) ?? "-") }
            _ = await app.run("prefs.set", ["kind": "backup", "interval": before])
            check("prefs-interval", typed == right && kept == ["25", "25", "25", "25"], "typed \(typed); stored \(kept)")
        }
        cleanFiles()
        _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
    }
}

import QuickLook
import UIKit

/// T44 app side (2.5.1 ProjectPanel, AuxiliaryPanel, MainFrame's File menu rules), on the real core:
/// - t44-page: the Project tab shows upstream's page; a project with no information shows its "Edit Project Info" button,
///   which opens the editor; Return shows the page with the texts typed there (request_3mf_info, edit_project_info).
/// - t44-files: the editor's folders: files added (a second one of the same name gets the time after it), a picture made
///   the cover with its three thumbnails at their sizes, a refused and a done rename, a delete; a file opens in the viewer.
/// - t44-saved: saved, closed and opened again, the project has the texts, the files and the cover; the window's title is
///   the project's name, "*" before it while it has unsaved changes.
/// - t44-rules: a save leaves the open editor alone; a project with only information can be saved; New Project keeps the
///   project and the tab after Cancel and shows Prepare after No (Plater::new_project).
/// - t44-slicing: while a plate slices, New Project, Open Project and both imports are greyed in the File menu, and Home's
///   New Project shows "new or open project file is not allowed during the slicing process!" and keeps the plate.
/// Own state: a plate with the fixture block, saved as "t44-project"; the slice canceled at the end.
extension ScriptedFlow {
    static let t44Steps = ["t44-page", "t44-files", "t44-saved", "t44-rules", "t44-slicing"]

    static func partCT44(_ vc: MainViewController) async {
        #if DEBUG   // its hooks into the app are only in test builds
        let app = vc.app
        guard !app.engine.isMock else {
            for s in t44Steps where want(s) { check(s, true, "mock engine: the project page is the core's") }
            return
        }
        vc.win.gizmo = nil
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("t44", isDirectory: true)
        try? FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
        if let stl = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures") { _ = await app.importFiles([stl]) }
        _ = await wait(10) { !app.objects.isEmpty }
        let n0 = app.objects.count
        func js(_ s: String) async -> String { (try? await ProjectInfoModel.shown?.web?.evaluateJavaScript(s)).flatMap { $0 as? String } ?? "" }
        func visible(_ id: String) async -> Bool { await js("(function(){var e=document.getElementById('\(id)'); return e && e.offsetParent !== null ? 'yes' : 'no'})()") == "yes" }
        func waitVisible(_ id: String) async -> Bool {
            for _ in 0..<50 { if await visible(id) { return true }; try? await Task.sleep(for: .milliseconds(200)) }
            return false
        }
        func openTab() async -> ProjectInfoModel? {
            vc.win.tab = .prepare
            try? await Task.sleep(for: .milliseconds(300))
            ProjectInfoModel.shown = nil
            vc.win.tab = .project
            _ = await wait(15) { (ProjectInfoModel.shown?.loads ?? 0) > 0 }
            return ProjectInfoModel.shown
        }

        if want("t44-page") || want("t44-files") || want("t44-saved") {
            let m = await openTab()
            let empty = await waitVisible("AddModelInfoBtn")
            await screen("t44-empty")
            _ = await js("OnClickEditProjectInfo(); 'ok'")
            let editor = await wait(5) { m?.editing ?? false }
            let license0 = m?.texts[.license] ?? ""
            m?.set(.designer, "Fixture A")
            for s in ["T", "T44", "T44 block"] { m?.set(.model_name, s) }
            m?.set(.description, "A block for the flow test.")
            m?.set(.license, "MIT License")
            _ = await wait(5) { app.projectDirty }
            try? await Task.sleep(for: .milliseconds(500))
            m?.folder = nil
            await screen("t44-editor")
            FlowTargets.shared.activate("project-return")
            _ = await wait(5) { !(m?.editing ?? true) }
            let shownName = await waitVisible("ModelName")
            let name = await js("document.getElementById('ModelName').innerText"), author = await js("document.getElementById('ModelAuthorName').innerText")
            let desc = await js("document.getElementById('Model_Desc').innerText")
            await screen("t44-page")
            check("t44-page", empty && editor && license0 == "BSD License" && shownName && name.contains("T44 block") && author.contains("Fixture A") && desc.contains("A block for the flow test."),
                  "empty page's button \(empty), editor \(editor), license shown first '\(license0)'; after Return: name '\(name)', author '\(author)', description '\(desc.prefix(40))'")

            // the folders
            await m?.edit()
            let png = tmp.appendingPathComponent("t44-photo.png"), txt = tmp.appendingPathComponent("t44-notes.txt")
            let img = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 200)).image { c in
                UIColor.systemTeal.setFill(); c.fill(CGRect(x: 0, y: 0, width: 400, height: 200))
                UIColor.systemOrange.setFill(); c.fill(CGRect(x: 100, y: 0, width: 200, height: 200))
            }
            try? img.pngData()?.write(to: png)
            try? "Print slowly.\n".write(to: txt, atomically: true, encoding: .utf8)
            await m?.add([png], to: "Model Pictures")
            await m?.add([png], to: "Model Pictures")
            await m?.add([txt], to: "Others")
            func names(_ f: String) -> [String] { (m?.files(f) ?? []).map { JSON.string($0, "name") }.sorted() }
            func path(_ f: String, _ n: String) -> String { (m?.files(f) ?? []).first { JSON.string($0, "name") == n }.map { JSON.string($0, "path") } ?? "" }
            let added = names("Model Pictures"), others = names("Others")
            let second = added.first { $0 != "t44-photo.png" } ?? ""
            m?.folder = "Model Pictures"
            _ = await wait(3) { FlowTargets.shared.frame("project-set-cover-t44-photo.png", in: vc.view) != nil }
            FlowTargets.shared.activate("project-set-cover-t44-photo.png")
            _ = await wait(5) { (m?.files("Model Pictures") ?? []).contains { JSON.bool($0, "cover") } }
            try? await Task.sleep(for: .milliseconds(800))
            let thumbs = URL(fileURLWithPath: path("Model Pictures", "t44-photo.png")).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent(".thumbnails")
            let sizes = ["thumbnail_3mf", "thumbnail_small", "thumbnail_middle"].map { n -> String in
                UIImage(contentsOfFile: thumbs.appendingPathComponent(n + ".png").path).map { "\(Int($0.size.width * $0.scale))x\(Int($0.size.height * $0.scale))" } ?? "-"
            }
            await screen("t44-pictures")
            let refused = await m?.rename(path("Model Pictures", "t44-photo.png"), to: "a/b") ?? true
            let why = app.alert?.message ?? ""
            _ = await wait(3) { vc.topPresenter is UIAlertController }
            try? await Task.sleep(for: .milliseconds(400))
            vc.dismissAlertForTest()
            _ = await wait(3) { !(vc.topPresenter is UIAlertController) }
            let renamed = await m?.rename(path("Model Pictures", "t44-photo.png"), to: "t44-cover") ?? false
            await m?.delete(path("Model Pictures", second))
            let left = m?.files("Model Pictures") ?? []
            let coverKept = left.count == 1 && JSON.string(left[0], "name") == "t44-cover.png" && JSON.bool(left[0], "cover")
            try? await Task.sleep(for: .milliseconds(800))
            await screen("t44-cover")   // the renamed cover keeps its picture
            await m?.openFile(path("Others", "t44-notes.txt"))
            let viewer = await wait(5) { m?.preview?.presentingViewController != nil }
            try? await Task.sleep(for: .milliseconds(800))
            await screen("t44-viewer")
            m?.preview?.dismiss(animated: false)
            _ = await wait(3) { !(vc.topPresenter is QLPreviewController) }
            check("t44-files", added.count == 2 && added.contains("t44-photo.png") && second.hasPrefix("t44-photo_") && others == ["t44-notes.txt"]
                  && sizes == ["240x240", "252x188", "680x680"] && !refused && why.contains("illegal characters") && renamed && coverKept && viewer,
                  "pictures \(added), others \(others); thumbnails \(sizes); 'a/b' refused \(!refused) ('\(why.replacingOccurrences(of: "\n", with: " "))'); renamed \(renamed), left \(left.map { JSON.string($0, "name") }) as cover \(coverKept); viewer \(viewer)")

            if want("t44-saved") {
                func title() -> String { vc.view.window?.windowScene?.title ?? "" }
                let dirtyTitle = await wait(3) { title().hasPrefix("*") }, t1 = title()
                let doc = await app.saveProject(as: "t44-project")
                let clean = await wait(5) { title() == "t44-project" }, t2 = title()
                _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
                let gone = JSON.string(await app.run(Cmd.projectInfoAux), "model_name")
                if let doc { await app.openProject(doc) }
                _ = await wait(20) { app.objects.count == n0 }
                let m2 = await openTab()
                await m2?.edit()
                let texts = m2?.texts ?? [:], pics = m2?.files("Model Pictures") ?? [], notes = m2?.files("Others") ?? []
                check("t44-saved", dirtyTitle && clean && gone.isEmpty && texts[.model_name] == "T44 block" && texts[.designer] == "Fixture A" && texts[.license] == "MIT License"
                      && pics.contains { JSON.string($0, "name") == "t44-cover.png" && JSON.bool($0, "cover") } && notes.contains { JSON.string($0, "name") == "t44-notes.txt" },
                      "title '\(t1)' then '\(t2)'; new project's name '\(gone)'; opened again: \(texts.map { "\($0.key.rawValue)=\($0.value)" }.sorted()), pictures \(pics.map { JSON.string($0, "name") }), others \(notes.map { JSON.string($0, "name") })")
            }
        }

        if want("t44-rules") {
            let m = await openTab()
            await m?.edit()
            m?.set(.designer, "Fixture B")
            _ = await wait(5) { app.projectDirty }
            let first = await app.saveProject(as: "t44-rules")
            _ = await wait(5) { !app.projectDirty }
            try? await Task.sleep(for: .milliseconds(600))
            let editorKept = first != nil && m?.editing == true && ProjectInfoModel.shown === m && m?.texts[.designer] == "Fixture B"
            // only information, no object
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
            _ = await wait(10) { app.objects.isEmpty && !app.projectDirty }
            let offClean = !vc.isEnabled(.saveProject)
            _ = await app.run(Cmd.projectInfoAuxSet, ["what": "designer", "value": "Fixture C"])
            _ = await app.run(Cmd.projectState)   // as the editor does after each change
            let dirty = await wait(5) { app.projectDirty }, saveOn = vc.isEnabled(.saveProject)
            let info = await app.saveProject(as: "t44-info")
            let infoSaved = await wait(5) { !app.projectDirty } && info.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            // New Project: Cancel, then No
            func newProject() async -> [String: Any]? {
                app.lastNewProject = nil
                holdQuestions = true
                vc.perform(.newProject)
                _ = await wait(12) { vc.shownQuestionKind == "message" || app.lastNewProject != nil }
                _ = await wait(5) { vc.topPresenter is UIAlertController && !vc.topPresenter.isBeingPresented }   // on screen, as for a finger
                return vc.shownQuestionKind == "message" ? app.questions.first : nil
            }
            _ = await app.run("object.add_shape", ["shape": "Cube"])
            _ = await wait(8) { !app.objects.isEmpty && app.projectDirty }
            vc.win.tab = .project
            let q1 = await newProject()
            vc.answerShownQuestion("Cancel")
            let canceled = await wait(10) { app.lastNewProject != nil } && JSON.bool(app.lastNewProject, "canceled")
            try? await Task.sleep(for: .milliseconds(500))
            let kept = canceled && vc.win.tab == .project && app.objects.count == 1
            let q2 = await newProject()
            let no = q2.flatMap { q in JSON.array(q, "buttons").first { JSON.int($0, "id") == 5104 }.map { JSON.string($0, "label") } } ?? "No"
            vc.answerShownQuestion(no)
            let fresh = await wait(10) { app.lastNewProject != nil && app.objects.isEmpty && vc.win.tab == .prepare }
            holdQuestions = false
            check("t44-rules", editorKept && offClean && dirty && saveOn && infoSaved && q1 != nil && kept && q2 != nil && fresh,
                  "editor kept after a save \(editorKept); only information: Save off when clean \(offClean), on when changed \(saveOn), saved \(infoSaved); "
                  + "New Project asked \(q1 != nil), Cancel kept the project and tab \(kept), \(no): empty in Prepare \(fresh)")
            if let stl = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures") { _ = await app.importFiles([stl]) }
            _ = await wait(10) { !app.objects.isEmpty }
        }

        if want("t44-slicing") {
            let four: [MenuAction] = [.newProject, .openProject, .importModel, .importZip]
            let before = four.map { vc.isEnabled($0) }
            vc.win.tab = .home
            _ = await wait(5) { FlowTargets.shared.frame("home-new", in: vc.view) != nil }
            // a long slice: the block at many copies' size
            app.slicePlate()
            let running = await wait(5) { app.slice.isRunning }
            let during = four.map { vc.isEnabled($0) }
            vc.win.tab = .home
            _ = await wait(3) { FlowTargets.shared.frame("home-new", in: vc.view) != nil }
            let still = app.slice.isRunning
            FlowTargets.shared.activate("home-new")
            let asked = await wait(8) { vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" }
            let text = (vc.topPresenter as? UIAlertController)?.message ?? ""
            if asked { vc.answerShownQuestion("OK") }
            _ = await wait(3) { vc.topPresenter.view.accessibilityIdentifier != "coreQuestion" }
            let kept = app.objects.count
            app.cancelSlice()
            _ = await wait(60) { !app.slice.isRunning }
            let after = four.map { vc.isEnabled($0) }
            check("t44-slicing", before == [true, true, true, true] && running && during == [false, false, false, false] && still && asked
                  && text.contains("new or open project file is not allowed during the slicing process!") && kept == app.objects.count && kept > 0 && after == [true, true, true, true],
                  "enabled before \(before), while slicing \(during) (running \(running), still \(still)), after \(after); Home's New Project: '\(text)', objects kept \(kept)")
            vc.win.tab = .prepare
        }
        #endif
    }
}

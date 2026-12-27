import Foundation

/// The app's name. It is "OrcaSlicer"; "OrcaSlicer for iPad" is the project's name, and the name of
/// the app's folder inside the picked folder since 2026-12-21:
/// - name-texts: the Home Screen name, the permission prompts, About and its license say "OrcaSlicer", nothing else.
/// - name-folder: a picked folder that still holds "OrcaSlicer Pad/Projects/x.3mf" is renamed once to
///   "OrcaSlicer for iPad", files and all; a second call does nothing; when both folders exist, both are left alone.
extension ScriptedFlow {
    static let nameSteps = ["name-texts", "name-folder"]

    static func partCName(_ vc: MainViewController) async {
        await nameTexts(vc)
        let step = "name-folder"
        guard want(step) else { return }
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("NameFolderTest", isDirectory: true)
        let old = root.appendingPathComponent(DriveFolder.oldAppFolderName, isDirectory: true)
        let new = root.appendingPathComponent(DriveFolder.appFolderName, isDirectory: true)
        func seedOld() {
            try? fm.createDirectory(at: old.appendingPathComponent("Projects"), withIntermediateDirectories: true)
            try? Data("x".utf8).write(to: old.appendingPathComponent("Projects/x.3mf"))
        }
        try? fm.removeItem(at: root)
        seedOld()
        let moved = DriveFolder.migrateOldFolder(in: root)
        let fileMoved = fm.fileExists(atPath: new.appendingPathComponent("Projects/x.3mf").path)
        let oldGone = !fm.fileExists(atPath: old.path)
        let again = DriveFolder.migrateOldFolder(in: root)
        seedOld()
        let both = DriveFolder.migrateOldFolder(in: root)
        let bothKept = fm.fileExists(atPath: old.path) && fm.fileExists(atPath: new.path)
        try? fm.removeItem(at: root)
        check(step, DriveFolder.appFolderName == "OrcaSlicer for iPad" && moved && fileMoved && oldGone && !again && !both && bothKept,
              "moved \(moved), file in new folder \(fileMoved), old gone \(oldGone), second call \(again), both present \(both) kept \(bothKept)")
    }

    private static func nameTexts(_ vc: MainViewController) async {
        let step = "name-texts"
        guard want(step) else { return }
        let info = Bundle.main.infoDictionary ?? [:]
        var texts = info.filter { $0.key.hasSuffix("UsageDescription") }.compactMapValues { $0 as? String }
        let home = info["CFBundleDisplayName"] as? String ?? ""
        texts["port line"] = AboutSheet.portLine(vc.app)
        if !vc.app.engine.isMock {   // the mock engine has no app.about
            let about = await vc.app.run(Cmd.appAbout) ?? [:]
            let license = about["license"] as? [String: Any] ?? [:]
            texts["about"] = JSON.string(about, "title")
            texts["license"] = JSON.string(license, "licensed")
            texts["based"] = JSON.string(license, "based")
        }
        let bad = texts.filter { !$0.value.contains("OrcaSlicer") && $0.key != "NSCameraUsageDescription"
            || $0.value.contains("Orca Slicer") || $0.value.contains("OrcaSlicer for iPad") || $0.value.contains("OrcaSlicer Pad") }
        vc.perform(.about)
        let shown = await wait(8) { vc.presentedViewController?.view.accessibilityIdentifier == "about" }
        await SyntheticTouch.pause(800)
        await screen("name-about")
        vc.dismiss(animated: false)
        await SyntheticTouch.pause(300)
        check(step, home == "OrcaSlicer" && shown && bad.isEmpty, "home \(home), sheet \(shown), texts \(texts.count), wrong \(bad)")
    }
}

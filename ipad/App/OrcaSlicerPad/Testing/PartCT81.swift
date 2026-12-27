import UIKit

/// T81: Change OrcaSlicer Folder opens the folder chooser, from the menu and from Preferences, and the picked folder is used. FLOW_ONLY=t81.
extension ScriptedFlow {
    static let t81Steps = ["t81-menu", "t81-preferences"]

    static func partCT81(_ vc: MainViewController) async {
        let app = vc.app
        guard t81Steps.contains(where: { want($0) }) else { return }
        _ = await wait(6) { vc.presentedViewController == nil }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let savedBookmark = UserDefaults.standard.data(forKey: DriveFolder.bookmarkKey)
        func isPicker() -> Bool { vc.topPresenter is UIDocumentPickerViewController }

        /// The chooser is up and stays up; then "Open" on `name`: the picker closes and its delegate gets the folder.
        func pick(_ name: String) async -> (stays: Bool, used: Bool) {
            let up = await wait(6) { isPicker() }
            try? await Task.sleep(for: .milliseconds(1500))
            guard up, let p = vc.topPresenter as? UIDocumentPickerViewController else { return (false, false) }
            let url = docs.appendingPathComponent(name, isDirectory: true)
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
            p.presentingViewController?.dismiss(animated: true)
            _ = await wait(4) { !isPicker() }
            p.delegate?.documentPicker?(p, didPickDocumentsAt: [url])
            let used = await wait(4) {
                app.drive.root?.lastPathComponent == name && app.drive.folder(.projects).map { FileManager.default.fileExists(atPath: $0.path) } ?? false
            }
            return (true, used)
        }

        if want("t81-menu") {
            vc.perform(.changeFolder)
            _ = await wait(6) { isPicker() }
            await screen("t81-menu")
            let r = await pick("T81Menu")
            check("t81-menu", r.stays && r.used, "chooser shown \(r.stays), folder used \(r.used) (\(app.drive.displayPath))")
        }
        if want("t81-preferences") {
            vc.perform(.preferences)
            _ = await wait(6) { FlowTargets.shared.activate("pref-change-folder") }
            _ = await wait(6) { isPicker() }
            await screen("t81-preferences")
            let r = await pick("T81Prefs")
            let back = vc.presentedViewController != nil   // Preferences is still there, with the new folder in its row
            check("t81-preferences", r.stays && r.used && back, "chooser shown \(r.stays), folder used \(r.used) (\(app.drive.displayPath)), Preferences still open \(back)")
            vc.dismiss(animated: false)
            _ = await wait(4) { vc.presentedViewController == nil }
        }
        // Back to the flow's own folder and the saved choice from before.
        try? app.drive.useTestFolder(docs.appendingPathComponent("TestDrive", isDirectory: true))
        UserDefaults.standard.set(savedBookmark, forKey: DriveFolder.bookmarkKey)
        for n in ["T81Menu", "T81Prefs"] { try? FileManager.default.removeItem(at: docs.appendingPathComponent(n)) }
    }
}

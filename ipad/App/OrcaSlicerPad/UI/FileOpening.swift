import Combine
import UIKit
import UniformTypeIdentifiers

/// Files from outside the app (round 5a, item K): "Open in OrcaSlicer" and taps in Files
/// (SceneDelegate), and models or projects dropped on the window. One path for all of them: a 3MF
/// opens as a project (File ▸ Open Project), models are imported (File ▸ Import). Then the
/// crash-recovery prompt (`project.restore_check` / `project.restore`, EVT_RESTORE_PROJECT).
extension MainViewController: UIDropInteractionDelegate {
    static var openableExtensions: Set<String> { Set(["3mf", "stl", "obj", "amf", "step", "stp", "drc", "svg"] + gcodeExtensions + (DriveFolder.modelExtensions ?? [])) }
    /// T42 open G-code: 2.5.1's drop pattern for G-code (Plater::load_files, `.*[.](gcode|g)`).
    static let gcodeExtensions = ["gcode", "g"]

    /// `dropped` (T29 (c)): files dropped on the window load together as 2.5.1 Plater::load_files does on a drop (the
    /// first 3MF by Preferences "Load behaviour", which may ask `project_drop`); the tab follows the core's reply.
    func openExternal(_ urls: [URL], dropped: Bool = false) {
        app.openedExternal = true
        let files = urls.filter { Self.openableExtensions.contains($0.pathExtension.lowercased()) }
        guard !files.isEmpty else {
            if let u = urls.first { app.report(EngineError(kind: "Open", message: "OrcaSlicer can't open \(u.lastPathComponent).")) }
            return
        }
        // A G-code file (dropped, or opened from Files) goes through the core's drop rules: alone, one at a time, shown
        // in the preview (2.5.1 Plater::load_files -> load_gcode).
        let gcode = files.contains { Self.gcodeExtensions.contains($0.pathExtension.lowercased()) }
        if dropped || gcode { Task { await app.importFiles(files, dropped: true) }; return }
        openTab(.prepare)
        let models = files.filter { $0.pathExtension.lowercased() != "3mf" }
        // A project replaces the open one, as Open Project does (the core asks about unsaved work); models join it.
        if let project = files.first(where: { $0.pathExtension.lowercased() == "3mf" }) {
            Task { [weak self] in await self?.app.openProject(project); if !models.isEmpty { await self?.app.importFiles(models) } }
        } else {
            Task { await app.importFiles(models) }
        }
    }

    // MARK: Drop on the window

    func installDropTarget() { view.addInteraction(UIDropInteraction(delegate: self)) }

    static var dropTypes: [String] {
        DriveFolder.importTypes.map(\.identifier) + ["dev.orcaslicerpad.3mf", "dev.orcaslicerpad.step", "dev.orcaslicerpad.amf", "dev.orcaslicerpad.gcode"]
    }

    func dropInteraction(_ interaction: UIDropInteraction, canHandle session: UIDropSession) -> Bool {
        session.hasItemsConforming(toTypeIdentifiers: Self.dropTypes)
    }

    func dropInteraction(_ interaction: UIDropInteraction, sessionDidUpdate session: UIDropSession) -> UIDropProposal {
        UIDropProposal(operation: .copy)
    }

    func dropInteraction(_ interaction: UIDropInteraction, performDrop session: UIDropSession) {
        importDropped(session.items.map(\.itemProvider))
    }

    /// The drop's files (one item provider each), copied out of the providers and opened as Files' "Open in" does.
    func importDropped(_ providers: [NSItemProvider]) {
        let group = DispatchGroup()
        var urls: [URL] = []
        let lock = NSLock()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Dropped-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        for p in providers {
            guard let type = p.registeredTypeIdentifiers.first(where: { t in Self.dropTypes.contains { UTType(t)?.conforms(to: UTType($0) ?? .data) == true } })
                    ?? p.registeredTypeIdentifiers.first else { continue }
            group.enter()
            // The provider's file lives only during the callback: copy it under its own name first.
            p.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                defer { group.leave() }
                guard let url else { return }
                // the name comes from the other app: only its last part counts, and each file has its own folder, so two
                // files with the same name both arrive
                var name = ((p.suggestedName ?? "") as NSString).lastPathComponent
                if ["", "/", ".", ".."].contains(name) { name = url.lastPathComponent }
                if (name as NSString).pathExtension.isEmpty { name += "." + url.pathExtension }
                let own = dir.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try? FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
                let dest = own.appendingPathComponent(name)
                if (try? FileManager.default.copyItem(at: url, to: dest)) != nil { lock.lock(); urls.append(dest); lock.unlock() }
            }
        }
        group.notify(queue: .main) { [weak self] in self?.openExternal(urls, dropped: true) }
    }

    // MARK: Crash recovery

    /// The previous session crashed and left an unsaved project: ask, as the desktop does at launch. One that iPadOS ended in
    /// the background comes back without a question (AppModel.restoreLastSession).
    func observeRestore() {
        app.$restoreOffer.compactMap { $0 }.receive(on: DispatchQueue.main).sink { [weak self] offer in
            guard let self, self.isActiveWindow else { return }
            self.app.restoreOffer = nil
            let a = UIAlertController(title: JSON.string(offer, "title", "Restore"),
                                      message: JSON.string(offer, "message", "Previously unsaved items have been detected. Do you want to restore them?"),
                                      preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "Don't Restore", style: .cancel) { [weak self] _ in self?.app.restoreProject(false) })
            a.addAction(UIAlertAction(title: "Restore", style: .default) { [weak self] _ in self?.app.restoreProject(true) })
            a.view.accessibilityIdentifier = "restoreProject"
            self.presentWhenFree(a)
        }.store(in: &cloudBag)
    }
}

extension DriveFolder {
    /// The chooser every model pick uses (Import, Open Project, Load part, Replace, Reload from disk).
    static func modelPicker() -> UIDocumentPickerViewController {
        let types = pickerTypes
        shownPickerTypes = types
        return UIDocumentPickerViewController(forOpeningContentTypes: types, asCopy: false)
    }
    /// What the last model chooser was made with: the picker itself does not tell (flow test t25-choosers, in Release too).
    static var shownPickerTypes: [UTType] = []
}

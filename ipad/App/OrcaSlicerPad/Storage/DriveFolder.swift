import Foundation
import UniformTypeIdentifiers

/// The user-picked folder (normally in iCloud Drive) and the app's local working copy.
///
/// The free personal team has no iCloud container, so the user picks
/// a folder once and the app keeps a bookmark to it. Inside it the app keeps
/// "OrcaSlicer for iPad/{Projects, Models, G-code, Presets backup}". The core only ever sees local
/// paths: imports are copied in with NSFileCoordinator (which also downloads iCloud files), and
/// exports are written locally first, then copied out with a coordinated write.
@MainActor
final class DriveFolder: ObservableObject {
    enum Sub: String, CaseIterable {
        case projects = "Projects", models = "Models", gcode = "G-code", presets = "Presets backup"
    }

    static let appFolderName = "OrcaSlicer for iPad"
    /// The app folder's name before 2026-12-21: `migrateOldFolder` renames it once, files and all.
    static let oldAppFolderName = "OrcaSlicer Pad"
    static let bookmarkKey = "DriveFolderBookmark"

    @Published private(set) var root: URL?
    @Published private(set) var isTestFolder = false
    @Published private(set) var lastError: String?
    private var scoped: URL?

    /// Application Support/OrcaSlicerPad: the engine's data dir and the working copy.
    let local: URL
    var dataDir: URL { local.appendingPathComponent("Data", isDirectory: true) }
    var workingImports: URL { local.appendingPathComponent("Working/Imports", isDirectory: true) }
    var workingExports: URL { local.appendingPathComponent("Working/Exports", isDirectory: true) }
    var workingProjects: URL { local.appendingPathComponent("Working/Projects", isDirectory: true) }
    var appFolder: URL? { root?.appendingPathComponent(Self.appFolderName, isDirectory: true) }
    func folder(_ s: Sub) -> URL? { appFolder?.appendingPathComponent(s.rawValue, isDirectory: true) }

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        local = support.appendingPathComponent("OrcaSlicerPad", isDirectory: true)
        for dir in [dataDir, workingImports, workingExports, workingProjects] {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        importSources = (try? JSONDecoder().decode([String: ImportSource].self, from: Data(contentsOf: importSourcesFile))) ?? [:]
    }

    /// Resolves the saved bookmark (call at launch). Returns false when the user must pick a folder.
    @discardableResult
    func restore() -> Bool {
        guard let data = UserDefaults.standard.data(forKey: Self.bookmarkKey) else { return false }
        do {
            var stale = false
            let url = try URL(resolvingBookmarkData: data, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
            try open(url, saveBookmark: stale)
            return true
        } catch {
            lastError = "The saved folder is not available: \(error.localizedDescription)"
            log("drive restore failed: \(error.localizedDescription)")
            return false
        }
    }

    /// The folder the user just picked (UIDocumentPicker in folder mode).
    func adopt(_ url: URL) throws {
        isTestFolder = false
        try open(url, saveBookmark: true)
    }

    /// The scripted flow's stand-in for the picker: a plain folder in the app's Documents. It goes
    /// through the same bookmark and layout code; the real bookmark is left alone.
    func useTestFolder(_ url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        var stale = false
        let resolved = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        try open(resolved, saveBookmark: false)
        isTestFolder = true
    }

    private func open(_ url: URL, saveBookmark: Bool) throws {
        if let scoped { scoped.stopAccessingSecurityScopedResource() }
        scoped = url.startAccessingSecurityScopedResource() ? url : nil
        if saveBookmark {
            let data = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
            UserDefaults.standard.set(data, forKey: Self.bookmarkKey)
        }
        root = url
        lastError = nil
        try ensureLayout()
        log("drive folder: \(url.path)")
    }

    /// Creates "OrcaSlicer for iPad/{Projects,Models,G-code,Presets backup}" with a coordinated write.
    func ensureLayout() throws {
        guard let root, let app = appFolder else { return }
        Self.migrateOldFolder(in: root)
        let subs = Sub.allCases.map { app.appendingPathComponent($0.rawValue, isDirectory: true) }
        var coordError: NSError?
        var inner: Error?
        NSFileCoordinator().coordinate(writingItemAt: app, options: [], error: &coordError) { url in
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
                for s in subs { try FileManager.default.createDirectory(at: s, withIntermediateDirectories: true) }
            } catch { inner = error }
        }
        if let e = coordError ?? inner { throw e }
    }

    /// Renames "OrcaSlicer Pad" to "OrcaSlicer for iPad" inside the picked folder with a coordinated move, only when the
    /// old folder exists and the new one does not. Returns true when it moved the folder.
    @discardableResult
    static func migrateOldFolder(in root: URL) -> Bool {
        let fm = FileManager.default
        let old = root.appendingPathComponent(oldAppFolderName, isDirectory: true)
        let new = root.appendingPathComponent(appFolderName, isDirectory: true)
        guard fm.fileExists(atPath: old.path), !fm.fileExists(atPath: new.path) else { return false }
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var moved = false
        coordinator.coordinate(writingItemAt: old, options: .forMoving, writingItemAt: new, options: .forReplacing, error: &coordError) { from, to in
            do {
                try fm.moveItem(at: from, to: to)
                coordinator.item(at: from, didMoveTo: to)
                moved = true
            } catch { log("drive folder rename failed: \(error.localizedDescription)") }
        }
        if let coordError { log("drive folder rename failed: \(coordError.localizedDescription)") }
        if moved { log("drive folder renamed: \(oldAppFolderName) -> \(appFolderName)") }
        return moved
    }

    var displayPath: String {
        guard let root else { return "No folder chosen" }
        let parts = root.pathComponents
        let name = parts.last ?? root.path
        if root.path.contains("Mobile Documents") { return "iCloud Drive › \(name) › \(Self.appFolderName)" }
        return isTestFolder ? "Test folder › \(name) › \(Self.appFolderName)" : "\(name) › \(Self.appFolderName)"
    }

    func displayName(of url: URL) -> String {
        guard let app = appFolder, url.path.hasPrefix(app.path) else { return url.lastPathComponent }
        return Self.appFolderName + url.path.dropFirst(app.path.count)
    }

    // MARK: Coordinated copies

    /// Import: copies the file into the local working copy, whose path goes to the engine, and keeps a copy of a file from
    /// outside the app folder in "Models" (so the Mac sees it). iCloud files are downloaded first.
    func importToWorkingCopy(_ source: URL) async throws -> URL {
        let models = folder(.models), app = appFolder
        let key = UUID().uuidString.prefix(8).lowercased() + "/" + source.lastPathComponent
        let local = workingImports.appendingPathComponent(key)
        let (kept, original) = try await Task.detached(priority: .userInitiated) {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            try FileManager.default.createDirectory(at: local.deletingLastPathComponent(), withIntermediateDirectories: true)
            var kept = source, original: Data?
            if let models, let app, !source.path.hasPrefix(app.path + "/") {
                kept = Self.unique(models.appendingPathComponent(source.lastPathComponent))
                try Self.coordinatedCopy(from: source, to: kept)
                original = try? source.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: nil, relativeTo: nil)
            }
            try Self.coordinatedCopy(from: kept, to: local)
            return (kept, original)
        }.value
        let inApp = app.flatMap { kept.path.hasPrefix($0.path + "/") ? "app:" + kept.path.dropFirst($0.path.count + 1) : nil }
        importSources[key] = ImportSource(kept: inApp ?? kept.path, original: original, added: Date())
        saveImportSources()
        return local
    }

    // MARK: Import sources (Reload from disk)

    /// The documents a working copy was made from.
    private struct ImportSource: Codable {
        /// The document in the app folder ("app:Models/part.stl"), or its own path when no folder is chosen.
        var kept: String
        /// The file the user picked outside the app folder (a bookmark: its path alone can't be opened again).
        var original: Data?
        var added: Date
    }
    /// Working copy ("<folder>/<name>" in Working/Imports) → its documents. Saved, so a project that names its models by
    /// their full path still finds them after a restart, an app update (which moves the container) or the clean-up.
    private var importSources: [String: ImportSource] = [:]
    private var importSourcesFile: URL { workingImports.appendingPathComponent("sources.json") }

    private func saveImportSources() {
        if importSources.count > 1000 {
            for (k, _) in importSources.sorted(by: { $0.value.added < $1.value.added }).prefix(importSources.count - 1000) { importSources[k] = nil }
        }
        do { try JSONEncoder().encode(importSources).write(to: importSourcesFile, options: .atomic) } catch { log("import sources not saved: \(error.localizedDescription)") }
    }
    private static func importKey(_ path: String) -> String? {
        guard let r = path.range(of: "/Working/Imports/", options: .backwards) else { return nil }
        let key = path[r.upperBound...].split(separator: "/", omittingEmptySubsequences: false)
        return key.count == 2 && !key.contains("..") && !key.contains("") ? key.joined(separator: "/") : nil
    }
    /// The document in the app folder (or, without one, the picked file) a working copy came from.
    func importedDocument(_ workingCopy: String) -> URL? {
        guard let kept = Self.importKey(workingCopy).flatMap({ importSources[$0] })?.kept else { return nil }
        return kept.hasPrefix("app:") ? appFolder?.appendingPathComponent(String(kept.dropFirst(4))) : URL(fileURLWithPath: kept)
    }

    /// Copies the newer of a working copy's documents over it when it differs. True when it changed.
    private nonisolated static func refresh(_ copy: URL, kept: URL?, original: Data?) -> Bool {
        var stale = false
        let picked = original.flatMap { try? URL(resolvingBookmarkData: $0, options: [], relativeTo: nil, bookmarkDataIsStale: &stale) }
        let scoped = picked?.startAccessingSecurityScopedResource() ?? false
        defer { if scoped { picked?.stopAccessingSecurityScopedResource() } }
        func state(_ u: URL) -> (date: Date, size: Int)? {
            guard let a = try? FileManager.default.attributesOfItem(atPath: u.path), let d = a[.modificationDate] as? Date else { return nil }
            return (d, (a[.size] as? Int) ?? 0)
        }
        let documents = [kept, picked].compactMap { $0 }.compactMap { u in state(u).map { (url: u, state: $0) } }
        guard let newest = documents.max(by: { $0.state.date < $1.state.date }) else { return false }
        if let now = state(copy), now == newest.state { return false }
        try? FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        return (try? coordinatedCopy(from: newest.url, to: copy)) != nil
    }

    /// Reload from disk (Plater::reload_from_disk): brings each working copy up to date with its document, so the core
    /// reads the document as it is now. A copy whose document is gone stays.
    func refreshWorkingCopies() async -> Int {
        let all = importSources.map { (copy: workingImports.appendingPathComponent($0.key), original: $0.value.original) }
            .map { (copy: $0.copy, kept: importedDocument($0.copy.path), original: $0.original) }
        return await Task.detached(priority: .userInitiated) {
            all.filter { FileManager.default.fileExists(atPath: $0.copy.path) && Self.refresh($0.copy, kept: $0.kept, original: $0.original) }.count
        }.value
    }

    /// A model the core no longer finds: its working copy brought back from its document, or a file of that name next to the
    /// document of its project (`objectFile`; Plater::reload_from_disk looks in the folder of the object's file).
    func restoreImport(_ source: String, objectFile: String) async -> URL? {
        if let key = Self.importKey(source) {
            let copy = workingImports.appendingPathComponent(key)
            let kept = importedDocument(copy.path), original = importSources[key]?.original
            _ = await Task.detached(priority: .userInitiated) { Self.refresh(copy, kept: kept, original: original) }.value
            if FileManager.default.fileExists(atPath: copy.path) { return copy }
        }
        guard let project = importedDocument(objectFile) else { return nil }
        return await importSibling(of: project, name: (source as NSString).lastPathComponent)
    }

    /// The file `name` in the same folder as `document`, imported when the app can read it.
    func importSibling(of document: URL, name: String) async -> URL? {
        let file = document.deletingLastPathComponent().appendingPathComponent(name)
        guard !name.isEmpty, FileManager.default.isReadableFile(atPath: file.path) else { return nil }
        return try? await importToWorkingCopy(file)
    }

    /// Deletes working copies and exports the app made more than two weeks ago (call at launch): the core has read them,
    /// and Reload from disk brings a copy back from its document.
    @discardableResult
    func removeOldWorkingCopies(before limit: Date = Date(timeIntervalSinceNow: -14 * 86400)) async -> Int {
        let dirs = [workingImports, workingExports], keep = importSourcesFile.lastPathComponent
        return await Task.detached(priority: .utility) {
            var removed = 0
            for dir in dirs {
                let items = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
                for item in items where item.lastPathComponent != keep {
                    guard let d = try? item.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate, d < limit else { continue }
                    if (try? FileManager.default.removeItem(at: item)) != nil { removed += 1 }
                }
            }
            return removed
        }.value
    }

    /// `folder(sub)`, or the error that asks for the folder when none is chosen.
    func chosenFolder(_ sub: Sub) throws -> URL {
        guard let dir = folder(sub) else {
            throw EngineError(kind: "No folder", message: "Choose the OrcaSlicer for iPad folder first (Settings › Change Folder…).")
        }
        return dir
    }

    /// Export: copies a locally written file into a subfolder of the drive folder, named `name` (its own name without
    /// one). It replaces a file of that name: AppModel.exportNames asks the user before.
    func exportFromWorkingCopy(_ localFile: URL, to sub: Sub, as name: String? = nil) async throws -> URL {
        let dest = try chosenFolder(sub).appendingPathComponent(name ?? localFile.lastPathComponent)
        try await Task.detached(priority: .userInitiated) {
            try Self.coordinatedCopy(from: localFile, to: dest)
        }.value
        return dest
    }

    /// Coordinated read of `src` (downloading it if it is an iCloud placeholder) and coordinated
    /// write of `dst` (replacing it; a copy that fails leaves the old `dst` as it was).
    nonisolated static func coordinatedCopy(from src: URL, to dst: URL) throws {
        let fm = FileManager.default
        if fm.isUbiquitousItem(at: src) { try? fm.startDownloadingUbiquitousItem(at: src) }
        let coordinator = NSFileCoordinator()
        var coordError: NSError?
        var inner: Error?
        coordinator.coordinate(readingItemAt: src, options: [.withoutChanges],
                               writingItemAt: dst, options: [.forReplacing], error: &coordError) { readURL, writeURL in
            do { try replaceFile(at: writeURL, with: readURL) } catch { inner = error }
        }
        if let e = coordError ?? inner { throw e }
    }

    /// A copy of the file `src` at `dst`: written next to it under a hidden name, then renamed over it in one step. A copy
    /// that fails half-way (no space, an unreadable source) leaves the file that was there untouched.
    nonisolated static func replaceFile(at dst: URL, with src: URL) throws {
        let fm = FileManager.default
        let part = dst.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).tmp")
        do {
            try fm.copyItem(at: src, to: part)
            if rename(part.path, dst.path) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        } catch {
            try? fm.removeItem(at: part)
            throw error
        }
    }

    /// True when `url` is there, also as an iCloud file that is not downloaded (".name.icloud").
    nonisolated static func exists(_ url: URL) -> Bool {
        let placeholder = url.deletingLastPathComponent().appendingPathComponent(".\(url.lastPathComponent).icloud")
        return [url, placeholder].contains { FileManager.default.fileExists(atPath: $0.path) }
    }

    /// The first free name for `url`, not one of `besides`: "name (2).ext", "name (3).ext"… (".gcode.3mf" counts as one
    /// extension).
    nonisolated static func unique(_ url: URL, besides: Set<String> = []) -> URL {
        func exists(_ u: URL) -> Bool { besides.contains(u.lastPathComponent) || Self.exists(u) }
        guard exists(url) else { return url }
        let name = url.lastPathComponent, dir = url.deletingLastPathComponent()
        let ext = name.lowercased().hasSuffix(".gcode.3mf") ? String(name.suffix(10)) : url.pathExtension.isEmpty ? "" : "." + url.pathExtension
        let base = name.dropLast(ext.count)
        var i = 2
        while true {
            let u = dir.appendingPathComponent("\(base) (\(i))\(ext)")
            if !exists(u) { return u }
            i += 1
        }
    }

    /// T25: the core's model wildcards (2.5.1 file_wildcards_by_type FT_MODEL: .3mf .stl .oltp .stp .step .svg .amf .obj
    /// .gltf .glb .fbx .usd* .abc .ply .drc), read at start (AppModel.loadModelWildcards); nil until then.
    static var modelExtensions: [String]?

    /// File types the Import picker accepts: the desktop's Import "Supported files" (an SVG becomes an object through
    /// upstream's load_svg in project.load).
    static var importTypes: [UTType] { types(for: importExtensions) + [.svg, .threeDContent] }
    private static var importExtensions: [String] { modelExtensions ?? ["stl", "3mf", "obj", "amf", "step", "stp", "drc", "svg"] }

    /// Every type registered for the extensions: another app can declare its own (a CAD app's "public.step" wins over ours).
    static func types(for extensions: [String]) -> [UTType] {
        var seen = Set<UTType>()
        return extensions.flatMap { e in
            [UTType(filenameExtension: e)].compactMap { $0 } + UTType.types(tag: e, tagClass: .filenameExtension, conformingTo: nil)
        }.filter { seen.insert($0).inserted }
    }

    /// What the model choosers show as selectable. A file greys out when its reported type is not allowed, and that type
    /// comes from whoever stores the file (a cloud app may call a .step plain data), so any file can be tapped and the
    /// name decides after the pick (`canImport`).
    static var pickerTypes: [UTType] { importTypes + [.data] }
    static func canImport(_ url: URL) -> Bool { importExtensions.contains(url.pathExtension.lowercased()) }
}

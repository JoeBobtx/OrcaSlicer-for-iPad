import Foundation

/// The presets backup: a one-way, always-current copy of every user preset in
/// "OrcaSlicer for iPad/Presets backup/{machine,process,filament}/", in the desktop's JSON format, so a
/// Mac can read it with File ▸ Import Configs. Orca Cloud stays the live sync; the app never reads
/// this folder back.
///
/// The core names the files (`presets.user_files`), so the app doesn't guess the data folder's
/// layout. The `user/<id>/` folder level is dropped (once signed in, it is the account ID), and the
/// `.info` sync files (cloud IDs) are never copied.
@MainActor
final class PresetMirror: ObservableObject {
    struct Summary: Equatable {
        var presets = 0, written = 0, removed = 0
        var at: Date?
    }

    struct Entry {
        let dir: String       // machine, process or filament
        let name: String      // the preset's file name, "<name>.json"
        let source: URL
    }

    nonisolated static let dirs = ["machine", "process", "filament"]
    /// Connection secrets whose values stay out of the copied machine files unless the user includes them.
    nonisolated static let secretKeys = ["printhost_apikey", "printhost_password", "printhost_user", "flashforge_serial_number"]

    /// Preferences ▸ "Include printer passwords and API keys". Off by default: secrets written to
    /// iCloud are hard to take back, leaving them out is not.
    var includeSecrets: Bool {
        get { UserDefaults.standard.bool(forKey: "PresetBackupSecrets") }
        set { UserDefaults.standard.set(newValue, forKey: "PresetBackupSecrets"); objectWillChange.send(); schedule() }
    }

    /// A machine file as copied: the secret keys stay, with empty values (the rest is byte for byte).
    nonisolated static func sanitized(_ data: Data, dir: String, keepSecrets: Bool) -> Data {
        guard dir == "machine", !keepSecrets else { return data }
        // a file that is not UTF-8 (written by another program) is read byte for byte, so its secrets go too
        let encoding: String.Encoding = String(data: data, encoding: .utf8) == nil ? .isoLatin1 : .utf8
        guard var text = String(data: data, encoding: encoding) else { return Data() }
        for key in secretKeys {
            text = text.replacingOccurrences(of: #"("\#(key)"\s*:\s*)"(?:[^"\\]|\\.)*""#, with: "$1\"\"", options: .regularExpression)
        }
        // "user:password@host": the host stays, the credentials go (print_host, print_host_webui).
        text = text.replacingOccurrences(of: #"("print_host(?:_webui)?"\s*:\s*"(?:[a-zA-Z][a-zA-Z0-9+.-]*://)?)[^"@/\s]*@"#,
                                         with: "$1", options: .regularExpression)
        return text.data(using: encoding) ?? Data()
    }

    /// Commands after which user preset files may have changed (besides `presets` events).
    static func isTrigger(_ command: String) -> Bool {
        [Cmd.presetsSave, Cmd.presetsDelete, Cmd.vendorsApply, Cmd.projectLoad, Cmd.printhostOK,
         Cmd.printersPhysicalDelete, "presets.migrate_legacy"].contains(command) || command.hasPrefix("cloud.")
    }

    @Published private(set) var summary = Summary()
    @Published private(set) var problem: String?

    private let engine: Engine
    private let drive: DriveFolder
    private var pending: Task<Void, Never>?
    private var last: Task<Summary?, Never>?
    private var missingCommandLogged = false
    var delay: Duration = .seconds(1)
    /// Whether an Orca Cloud account is signed in (its `user/<id>/` presets are loaded).
    var signedIn: () -> Bool = { false }

    /// The manifest of what this app wrote, inside the backup folder (hidden, written in the same
    /// coordinated write, so it survives a reinstall): relative path → the preset set that wrote it,
    /// "local" (the default folder, signed out) or "account" (signed in). The core loads one set at a
    /// time and both stay on disk, so the other set's copies stay. Only regular .json files listed
    /// for the loaded set are ever deleted; no manifest means no deletes.
    nonisolated static let manifestName = ".orcaslicerpad-backup.json"
    var currentSet: String { signedIn() ? "account" : "local" }

    nonisolated static func readManifest(_ root: URL) -> [String: String] {
        guard let d = try? Data(contentsOf: root.appendingPathComponent(manifestName)),
              let o = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return [:] }
        return o["files"] as? [String: String] ?? [:]
    }

    init(engine: Engine, drive: DriveFolder) {
        self.engine = engine
        self.drive = drive
    }

    /// Debounced: one reconcile a moment after the last change.
    func schedule() {
        pending?.cancel()
        pending = Task { [weak self] in
            try? await Task.sleep(for: self?.delay ?? .seconds(1))
            guard !Task.isCancelled else { return }
            await self?.reconcile()
        }
    }

    /// A full reconcile now, after any running one (launch, a new folder, the flow).
    @discardableResult
    func reconcile() async -> Summary? {
        let previous = last
        let run = Task { [weak self] () -> Summary? in
            _ = await previous?.value
            return await self?.reconcileOnce()
        }
        last = run
        return await run.value
    }

    private func reconcileOnce() async -> Summary? {
        guard let backup = drive.folder(.presets) else { problem = "No folder chosen"; return nil }
        let files: [[String: Any]]
        do {
            files = JSON.array(try await engine.call(Cmd.presetsUserFiles), "files")
        } catch {
            problem = "This core can't list preset files yet."
            if !missingCommandLogged { log("preset mirror: \(Cmd.presetsUserFiles) unavailable"); missingCommandLogged = true }
            return nil
        }
        let entries = files.compactMap { f -> Entry? in
            let dir: String
            switch JSON.string(f, "type") {
            case "printer": dir = "machine"
            case "print": dir = "process"
            case "filament": dir = "filament"
            default: return nil
            }
            let source = URL(fileURLWithPath: JSON.string(f, "path"))
            guard source.pathExtension.lowercased() == "json" else { return nil }   // never .info
            return Entry(dir: dir, name: source.lastPathComponent, source: source)
        }
        let set = currentSet
        let keepSecrets = includeSecrets
        do {
            let result = try await Task.detached(priority: .utility) {
                try Self.apply(entries, to: backup, set: set, keepSecrets: keepSecrets)
            }.value
            summary = result
            problem = nil
            if result.written + result.removed > 0 {
                log("preset mirror: \(result.presets) presets, \(result.written) written, \(result.removed) removed")
            }
            return result
        } catch {
            problem = error.localizedDescription
            log("preset mirror failed: \(Engine.logSafe(error.localizedDescription))")
            return nil
        }
    }

    /// One coordinated write over the backup folder: copies changed files, then deletes the copies
    /// this app wrote for `set` whose preset is gone (regular .json files in the manifest only:
    /// never the user's own files, folders or unknown placeholders), and updates the manifest.
    nonisolated static func apply(_ entries: [Entry], to backup: URL, set: String, keepSecrets: Bool = false) throws -> Summary {
        let fm = FileManager.default
        var summary = Summary()
        var coordError: NSError?
        var inner: Error?
        NSFileCoordinator().coordinate(writingItemAt: backup, options: [], error: &coordError) { root in
            do {
                let manifestURL = root.appendingPathComponent(manifestName)
                let hadManifest = fm.fileExists(atPath: manifestURL.path)
                var owned = readManifest(root)
                for dir in dirs {
                    try fm.createDirectory(at: root.appendingPathComponent(dir, isDirectory: true), withIntermediateDirectories: true)
                }
                var wanted = Set<String>()
                for e in entries {
                    guard let raw = try? Data(contentsOf: e.source) else { continue }   // gone since the list: next run
                    let data = sanitized(raw, dir: e.dir, keepSecrets: keepSecrets)
                    let rel = "\(e.dir)/\(e.name)"
                    wanted.insert(rel)
                    owned[rel] = set
                    summary.presets += 1
                    let dest = root.appendingPathComponent(rel)
                    if sameContents(dest, data) { continue }
                    try data.write(to: dest, options: .atomic)
                    summary.written += 1
                }
                if hadManifest {
                    for (rel, owner) in owned where owner == set && !wanted.contains(rel) {
                        owned[rel] = nil
                        let parts = rel.split(separator: "/")
                        guard parts.count == 2, dirs.contains(String(parts[0])), rel.lowercased().hasSuffix(".json") else { continue }
                        let file = root.appendingPathComponent(rel)
                        let placeholder = file.deletingLastPathComponent().appendingPathComponent(".\(file.lastPathComponent).icloud")
                        for candidate in [file, placeholder] {
                            let v = try? candidate.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                            guard v?.isRegularFile == true, v?.isSymbolicLink != true else { continue }
                            try fm.removeItem(at: candidate)
                            summary.removed += 1
                        }
                    }
                }
                let m = try JSONSerialization.data(withJSONObject: ["version": 1, "files": owned], options: [.prettyPrinted, .sortedKeys])
                try m.write(to: manifestURL, options: .atomic)
            } catch { inner = error }
        }
        if let e = coordError ?? inner { throw e }
        summary.at = Date()
        return summary
    }

    /// Whether `url` already holds `data`. A file iCloud hasn't downloaded counts as different
    /// (it is rewritten rather than downloaded to compare).
    nonisolated private static func sameContents(_ url: URL, _ data: Data) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        if let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus,
           status != .current { return false }
        return (try? Data(contentsOf: url)) == data
    }
}

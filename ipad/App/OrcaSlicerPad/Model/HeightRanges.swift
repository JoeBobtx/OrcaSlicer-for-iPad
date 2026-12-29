import Foundation

/// T35: height range modifiers (2.5.1 ObjectList::layers_editing / add_layer_range_after_current / del_layer_range /
/// edit_layer_range and the ObjectLayers editors) and Add Part ▸ Load (ObjectList::load_subobject). The core applies
/// 2.5.1's rules; the app shows the project.state each reply carries (objects[].layer_ranges), never its own guess.
extension AppModel {
    /// layers.add / add_after / edit / delete / state: the reply's project.state is applied by `run`; its labels are
    /// kept; a notice (the mixed color sublayer warning, a layer height out of the printer's range) is shown.
    @discardableResult
    func layersRun(_ command: String, _ args: [String: Any]) async -> [String: Any]? {
        guard !engine.isMock else { return nil }
        guard let r = await run(command, args) else { return nil }
        let labels = JSON.dict(JSON.dict(r, "layers"), "labels").compactMapValues { $0 as? String }
        if !labels.isEmpty && labels != layerLabels { layerLabels = labels }
        let notice = JSON.string(r, "notice")
        if !notice.isEmpty { alert = AlertInfo(title: "Warning", message: notice) }
        return r
    }

    /// The range a layers.edit made of `old`: the one range of the reply that was not there before (nil when the edit
    /// changed nothing or the range is gone).
    func editedRange(obj: Int, before: [RangeItem], old: [Double]) -> [Double]? {
        let now = objects.first { $0.id == obj }?.ranges ?? []
        if now.contains(where: { [$0.min, $0.max] == old }) { return old }
        let fresh = now.filter { r in !before.contains { $0.min == r.min && $0.max == r.max } }
        return fresh.count == 1 ? [fresh[0].min, fresh[0].max] : nil
    }

    /// 2.5.1 double_to_string (max precision 4, trailing zeros dropped): the ObjectLayers editors' text.
    static func layerZText(_ v: Double) -> String {
        var s = String(format: "%.4f", v)
        while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) { s.removeLast() }
        return s == "-0" ? "0" : s
    }

    /// The list's range name (ObjectDataViewModel: "Range %.2f-%.2f (mm)").
    static func rangeName(_ r: RangeItem) -> String { String(format: "Range %.2f-%.2f (mm)", r.min, r.max) }

    /// Add Part / Negative Part / Modifier / Support Blocker / Support Enforcer ▸ Load…: object.load_part on copies of the
    /// picked files (named after them). On a read error the files read before it stay added (2.5.1 keeps them): the
    /// error is shown and project.state read again, since the failed command carries no state.
    @discardableResult
    func loadParts(_ urls: [URL], type: String) async -> Bool {
        let fm = FileManager.default
        let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("LoadPart", isDirectory: true)
        try? fm.createDirectory(at: cache, withIntermediateDirectories: true)
        var paths: [String] = [], names: [String] = []
        for url in urls {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            let copy = cache.appendingPathComponent(url.lastPathComponent)
            if url.standardizedFileURL != copy.standardizedFileURL {
                try? fm.removeItem(at: copy)
                if (try? fm.copyItem(at: url, to: copy)) == nil {
                    // a file that can't be read here: the core reports it (by its own path) as 2.5.1 does
                    paths.append(url.path); names.append(url.lastPathComponent); continue
                }
            }
            paths.append(copy.path); names.append(url.lastPathComponent)
        }
        guard !paths.isEmpty else { return false }
        let before = objects.reduce(0) { $0 + $1.parts.count }
        guard let r = await run("object.load_part", ["paths": paths, "type": type, "names": names]) else {
            _ = await run(Cmd.projectState)
            return false
        }
        // A file that could not be read: the core answers with its error dialog's texts (2.5.1 load_files' error
        // message), and the parts read before it are in the reply's state, added and selected.
        let err = JSON.string(r, "error")
        if !err.isEmpty {
            let heading = JSON.string(r, "error_heading")
            alert = AlertInfo(title: JSON.string(r, "error_title", "Error"), message: heading.isEmpty ? err : heading + "\n" + err)
        }
        if objects.reduce(0, { $0 + $1.parts.count }) > before { objectsRequest.send() }   // the new part's row (D55)
        return true
    }
}

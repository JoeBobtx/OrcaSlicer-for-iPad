import SwiftUI

/// T42 File > Import > Import ZIP Archive: 2.5.1 FileArchiveDialog ("Archive preview") on the core's `zip.list`
/// entries. The archive's folders as a tree (sorted by path, macOS "__MACOSX" files left out), a check column ("✔")
/// and "filename"; a folder ticks or unticks everything under it; nothing is ticked unless the archive holds one model
/// (then all). "All" / "None" on the left, "Open" / "Cancel" on the right; Open hands the ticked files
/// (`{path, size}`, as listed) to `zip.extract`.
struct ArchivePreviewSheet: View {
    struct Node: Identifiable {
        let id: String
        let name: String
        let depth: Int
        let folder: Bool
        let entry: [String: Any]?
    }

    let title: String
    let openLabel: String
    let cancelLabel: String
    let nodes: [Node]
    let onOpen: ([[String: Any]]) -> Void
    @State private var ticked: Set<String>
    @Environment(\.dismiss) private var dismiss

    /// What the sheet drew, for the scripted flow: title, rows ("  " per level, "/" after a folder), ticked files.
    static var drawn: [String: Any] = [:]

    init(reply r: [String: Any], onOpen: @escaping ([[String: Any]]) -> Void) {
        title = JSON.string(r, "title", "Archive preview")
        openLabel = JSON.string(r, "open", "Open")
        cancelLabel = JSON.string(r, "cancel", "Cancel")
        self.onOpen = onOpen
        let entries = JSON.array(r, "entries")
            .filter { !JSON.string($0, "path").hasPrefix("__MACOSX") }
            .sorted { JSON.string($0, "path") < JSON.string($1, "path") }
        var out: [Node] = [], folders = Set<String>()
        for e in entries {
            let parts = JSON.string(e, "path").split(separator: "/").map(String.init)
            guard let file = parts.last else { continue }
            for i in 0..<(parts.count - 1) {
                let dir = parts[0...i].joined(separator: "/")
                if folders.insert(dir).inserted { out.append(Node(id: "dir:" + dir, name: parts[i], depth: i, folder: true, entry: nil)) }
            }
            out.append(Node(id: "\(JSON.string(e, "path"))#\(JSON.int(e, "size"))", name: file, depth: parts.count - 1, folder: false, entry: e))
        }
        nodes = out
        let files = out.filter { !$0.folder }
        _ticked = State(initialValue: files.count == 1 ? Set(files.map(\.id)) : [])
    }

    /// The files under a folder row (its path plus "/"), or the row itself for a file.
    private func files(of n: Node) -> [Node] {
        guard n.folder else { return [n] }
        let prefix = String(n.id.dropFirst(4)) + "/"
        return nodes.filter { !$0.folder && JSON.string($0.entry, "path").hasPrefix(prefix) }
    }

    private func isOn(_ n: Node) -> Bool {
        let f = files(of: n)
        return !f.isEmpty && f.allSatisfy { ticked.contains($0.id) }
    }

    private func toggle(_ n: Node) {
        let f = files(of: n).map(\.id), on = isOn(n)
        if on { ticked.subtract(f) } else { ticked.formUnion(f) }
    }

    private func open() {
        let picked = nodes.filter { !$0.folder && ticked.contains($0.id) }.compactMap(\.entry)
        dismiss()
        onOpen(picked)
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(nodes) { n in
                        Button { toggle(n) } label: {
                            HStack(spacing: 10) {
                                Image(systemName: isOn(n) ? "checkmark.square.fill" : "square")
                                    .foregroundStyle(isOn(n) ? Theme.accent : Color.secondary)
                                    .font(.system(size: 20))
                                Image(systemName: n.folder ? "folder" : "cube").foregroundStyle(.secondary)
                                Text(n.name).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
                                Spacer()
                            }
                            .padding(.leading, CGFloat(n.depth) * 22)
                            .frame(minHeight: 44)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.pointer)
                        .flowTarget("zip-row-\(n.id)") { toggle(n) }
                    }
                } header: {
                    HStack(spacing: 10) { Text("\u{2714}").frame(width: 20); Text("filename") }
                }
            }
            .listStyle(.plain)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(cancelLabel) { dismiss() }.keyboardShortcut(.cancelAction).flowTarget("zip-cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(openLabel) { open() }.keyboardShortcut(.defaultAction).bold().flowTarget("zip-open") { open() }
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    Button("All") { ticked = Set(nodes.filter { !$0.folder }.map(\.id)) }
                        .flowTarget("zip-all") { ticked = Set(nodes.filter { !$0.folder }.map(\.id)) }
                    Button("None") { ticked = [] }.flowTarget("zip-none") { ticked = [] }
                    Spacer()
                }
            }
        }
            .onAppear { publish() }
        .onChange(of: ticked) { _, _ in publish() }
        }

    private func publish() {
        Self.drawn = ["title": title,
                      "rows": nodes.map { String(repeating: "  ", count: $0.depth) + $0.name + ($0.folder ? "/" : "") },
                      "ticked": nodes.filter { !$0.folder && ticked.contains($0.id) }.map { JSON.string($0.entry, "path") },
                      "open": openLabel, "cancel": cancelLabel]
    }
}

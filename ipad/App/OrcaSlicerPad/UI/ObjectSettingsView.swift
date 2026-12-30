import SwiftUI

/// The item whose own settings are edited: an object, or one of its parts.
struct SettingsTarget: Identifiable, Equatable {
    let obj: Int
    let vol: Int?
    let title: String
    /// T35: a height range's own settings (objconfig.* {obj, range: [min, max]}).
    var range: [Double]? = nil
    /// D61: the rest of a selection of several items of one kind, edited together (objconfig.* `items`).
    var others: [SettingsTarget] = []
    var all: [SettingsTarget] { [self] + others }
    var objs: Set<Int> { Set(all.map(\.obj)) }
    var id: String { "\(obj).\(vol ?? -1)" + (range.map { ".\($0)" } ?? "") + others.map { "+\($0.id)" }.joined() }
    private var item: [String: Any] {
        var a: [String: Any] = ["obj": obj]
        if let vol { a["vol"] = vol }
        if let range { a["range"] = range }
        return a
    }
    var args: [String: Any] { others.isEmpty ? item : item.merging(["items": all.map(\.item)]) { $1 } }

    /// One target of several items: the first one's, with the others behind it.
    static func together(_ items: [SettingsTarget], title: String) -> SettingsTarget? {
        guard let f = items.first else { return nil }
        if items.count == 1 { return f }
        return SettingsTarget(obj: f.obj, vol: f.vol, title: title, range: f.range, others: Array(items.dropFirst()))
    }
}

/// The item's process settings as the desktop's Objects tab shows them (D60, 2.5.4 TabPrintModel): the Process pages with
/// every option the item may have, "Frequent" first, each with the value that applies to it. An edit becomes the item's
/// own value (orange, with the reset arrow); a reset attaches it to the global value again. Several items of one kind are
/// edited together (D61): a value they do not share is drawn blank, and an edit or a reset goes to every one of them.
struct ObjectSettingsContent: View {
    @EnvironmentObject var presets: SettingsStore
    let target: SettingsTarget
    var body: some View {
        ItemSettingsEditor(target: target, presets: presets).id(target.id)
            .accessibilityIdentifier("objectSettings")
    }
}

private struct ItemSettingsEditor: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    let target: SettingsTarget
    @ObservedObject var presets: SettingsStore
    @StateObject private var store: SettingsStore

    init(target: SettingsTarget, presets: SettingsStore) {
        self.target = target
        self.presets = presets
        _store = StateObject(wrappedValue: SettingsStore(item: target, of: presets))
    }

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 6) {
            Text(target.title).font(.system(size: d.font, weight: .semibold)).lineLimit(1).truncationMode(.middle)
            SettingsEditorView(kind: .print, embedded: true).environmentObject(store)
        }
        // The sidebar's column width, never wider (a wide row pushed the whole sidebar sideways).
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            store.itemChanged = { [weak app] in app?.itemSettingsChanged() }
            SettingsStore.shownItem = store
            follow(presets.jump)
        }
        .onChange(of: presets.jump) { _, j in follow(j) }
        .onReceive(presets.scrolled) { store.openTip = nil }
        // What else changes the values: undo, the object's menus, the process preset, the mode.
        .onChange(of: app.objects.filter { target.objs.contains($0.id) }) { _, _ in reload() }
        .onChange(of: app.undoRevision) { _, _ in reload() }
        .onChange(of: app.itemSettingsRevision) { _, _ in reload() }   // the same item in the sheet, or in a second window
        .onChange(of: presets.mode) { _, _ in reload() }
        .onChange(of: presets.states[.print]?.preset) { _, _ in reload() }
        .onReceive(presets.configChanged) { reload() }
    }

    private func reload() { Task { await store.load(.print) } }

    /// A jump to one of the item's options (a notice's link): its page opens here.
    private func follow(_ j: SettingsStore.Jump?) {
        guard let j, j.kind == .print, presets.highlightKey == j.key else { return }
        store.jump(to: j.key, .print)
    }
}

/// The settings item as its own sheet (the object list's settings row, Edit Process Settings).
struct ObjectSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var presets: SettingsStore
    let target: SettingsTarget

    /// What the target's indices name: they shift when a second window deletes or moves an object, a part or a range.
    private var named: [String] {
        ["\(app.objects.count)"] + target.all.flatMap { t -> [String] in
            guard let o = app.objects.first(where: { $0.id == t.obj }) else { return [] }
            let range = t.range.map { r in o.ranges.contains { r == [$0.min, $0.max] } } ?? true
            return [o.name, "\(range)"] + o.parts.map(\.name)
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView { ObjectSettingsContent(target: target).padding(16) }
                .onScrollPhaseChange { _, phase in if phase != .idle { presets.scrolled.send() } }
                .onChange(of: named) { _, _ in dismiss() }
                .navigationTitle("Object settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("objsettings-done") } }
        }
    }
}

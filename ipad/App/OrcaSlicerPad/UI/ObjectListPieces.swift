import SwiftUI
import UIKit

/// T37: the keyboard modifiers held during the latest touch or click, for the object list's ⌘ / ⌃ toggle and ⇧ range
/// (wxDataViewCtrl's click). A passive recogniser on the main view reads the event's modifierFlags at touchesBegan and
/// fails at once: it never recognises, cancels or delays a touch.
@MainActor enum TouchModifiers {
    static var latest: UIKeyModifierFlags = []
    /// The scripted flow's modifiers (SyntheticTouch sends none); nil reads the real ones.
    static var override: UIKeyModifierFlags?
    static var current: UIKeyModifierFlags { override ?? latest }

    final class Recognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
        init() {
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false
            delaysTouchesBegan = false
            delaysTouchesEnded = false
            delegate = self
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
            TouchModifiers.latest = event.modifierFlags.intersection([.command, .control, .shift, .alternate])
            state = .failed
        }
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
    }
}

/// T37: the object list's inline name editor (wxDataViewCtrl's text editor on an object or part row): Return commits,
/// losing focus commits a changed name, Esc cancels.
struct RenameField: UIViewRepresentable {
    let text: String
    let font: CGFloat
    let commit: (String) -> Void
    let cancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> Field {
        let f = Field()
        f.text = text
        f.font = .systemFont(ofSize: font)
        f.borderStyle = .roundedRect
        f.backgroundColor = .systemBackground
        f.autocorrectionType = .no
        f.autocapitalizationType = .none
        f.returnKeyType = .done
        f.clearButtonMode = .whileEditing
        f.accessibilityIdentifier = "rename-field"
        f.delegate = context.coordinator
        f.onEscape = { [weak coordinator = context.coordinator] in coordinator?.finish(nil) }
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.original = text
        DispatchQueue.main.async { if f.window != nil { f.becomeFirstResponder(); f.selectAll(nil) } }
        return f
    }

    func updateUIView(_ f: Field, context: Context) {
        context.coordinator.parent = self
    }

    final class Field: UITextField {
        var onEscape: (() -> Void)?
        override var keyCommands: [UIKeyCommand]? {
            [UIKeyCommand(input: UIKeyCommand.inputEscape, modifierFlags: [], action: #selector(escape))]
        }
        @objc private func escape() { onEscape?() }
    }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: RenameField?
        var original = ""
        private var done = false

        /// nil cancels; else commits that text.
        func finish(_ text: String?) {
            guard !done else { return }
            done = true
            if let text { parent?.commit(text) } else { parent?.cancel() }
        }
        func textFieldShouldReturn(_ f: UITextField) -> Bool {
            finish(f.text ?? "")
            return false
        }
        func textFieldDidEndEditing(_ f: UITextField) {
            let t = f.text ?? ""
            finish(t != original ? t : nil)
        }
    }
}

/// T37: one result of the object list's search (core list.search = 2.5.1 SearchObjectDialog's SearchItem, built from
/// ObjectDataViewModel::assembly_name + search_object): `name` the plain path ("Plate 1:Cube:Instances:Instance 2", also
/// its tooltip), `label` the core's name with the hits in bold, `hits` those bold parts, `pick` what it selects.
struct ObjectSearchEntry: Identifiable {
    enum Pick: Equatable { case plate(Int), outside, row(ListRow) }
    let id: Int
    let name: String
    let label: AttributedString
    let hits: [String]
    let pick: Pick

    /// One list.search item {name, tip, row?, plate?} (`id` its index, as `pick` takes it).
    init(_ d: [String: Any], index: Int, bold: Font) {
        let tip = JSON.string(d, "tip")
        id = index
        name = tip
        let t = Self.boldTags(JSON.string(d, "name", tip), bold: bold)
        label = t.0; hits = t.1
        if let r = d["row"] as? [String: Any] { pick = .row(ListRow(r)) } else { pick = Self.plate(JSON.int(d, "plate", -1)) }
    }

    init(id: Int, name: String, label: AttributedString, hits: [String], pick: Pick) {
        self.id = id; self.name = name; self.label = label; self.hits = hits; self.pick = pick
    }

    static func plate(_ p: Int) -> Pick { p < 0 ? .outside : .plate(p) }

    /// The core's "<b>hit</b>" marks drawn bold (2.5.1 SearchItem draws them with a bold font).
    static func boldTags(_ s: String, bold: Font) -> (AttributedString, [String]) {
        var out = AttributedString(), hits: [String] = [], rest = Substring(s)
        while let open = rest.range(of: "<b>") {
            out += AttributedString(String(rest[..<open.lowerBound]))
            rest = rest[open.upperBound...]
            let close = rest.range(of: "</b>")
            let hit = String(rest[..<(close?.lowerBound ?? rest.endIndex)])
            var b = AttributedString(hit); b.font = bold
            out += b; hits.append(hit)
            rest = close.map { rest[$0.upperBound...] } ?? ""
        }
        out += AttributedString(String(rest))
        return (out, hits)
    }

    /// The mock engine's search (no list.search): ObjectDataViewModel::search_object, a case-insensitive substring.
    static func marked(_ name: String, _ q: String, bold: Font) -> (AttributedString, [String])? {
        guard !q.isEmpty else { return (AttributedString(name), []) }
        var out = AttributedString(), hits: [String] = [], from = name.startIndex
        while from < name.endIndex, let r = name.range(of: q, options: .caseInsensitive, range: from..<name.endIndex) {
            out += AttributedString(String(name[from..<r.lowerBound]))
            var b = AttributedString(String(name[r])); b.font = bold
            out += b; hits.append(String(name[r]))
            from = r.upperBound
        }
        guard !hits.isEmpty else { return nil }
        out += AttributedString(String(name[from...]))
        return (out, hits)
    }
}

@MainActor enum ObjectSearchProbe {
    /// The entries the open search list shows (plain names), for the flow.
    static var shown: [String] = []
    static var entries: [ObjectSearchEntry] = []
    /// The last row a pick scrolled the list to (ListRow.scrollID or "lplate-<n>").
    static var jumped: String?
}

extension AppModel {
    /// T37: the search list for `text` (core list.search; every node for an empty text).
    func listSearch(_ text: String, bold: Font) async -> [ObjectSearchEntry] {
        if engine.isMock { return mockListSearch(text, bold: bold) }
        guard let r = await run("list.search", ["text": text]) else { return [] }
        return JSON.array(r, "items").enumerated().map { ObjectSearchEntry($1, index: $0, bold: bold) }
    }

    /// T37: a tapped result (list.search {text, pick}: 2.5.1 jump_to_object -> ObjectList::selected_object). Returns
    /// the core's search_pick, the row or plate to scroll to; nil after an error.
    func listSearchPick(_ text: String, _ e: ObjectSearchEntry) async -> ObjectSearchEntry.Pick? {
        if engine.isMock {
            if case .row(let row) = e.pick { await listSelect(row, order: [row], mods: []) } else if hasSelection { deselectAll() }
            return e.pick
        }
        guard let r = await run("list.search", ["text": text, "pick": e.id]) else { return nil }
        renamingRow = nil
        let sp = r["search_pick"] as? [String: Any] ?? [:]
        if let row = sp["row"] as? [String: Any] {
            let lr = ListRow(row)
            listAnchor = lr
            let one = selectionItems.count == 1 && selectionItems[0][2] >= 0
            let part = one ? [selectionItems[0][0], selectionItems[0][2]] : []
            if part != partSelection { partSelection = part }
            return .row(lr)
        }
        return ObjectSearchEntry.plate(JSON.int(sp, "plate", -1))
    }

    private func mockListSearch(_ q: String, bold: Font) -> [ObjectSearchEntry] {
        var out: [ObjectSearchEntry] = []
        func add(_ n: String, _ p: ObjectSearchEntry.Pick) {
            if let m = ObjectSearchEntry.marked(n, q, bold: bold) { out.append(ObjectSearchEntry(id: out.count, name: n, label: m.0, hits: m.1, pick: p)) }
        }
        let groups = plates.map { (id: $0.id, title: $0.listTitle) } + [(id: -1, title: listOutsideTitle)]
        for g in groups {
            add(g.title, ObjectSearchEntry.plate(g.id))
            for o in listObjects(in: g.id) {
                let on = g.title + ":" + o.name
                add(on, .row(.object(o.id)))
                if o.showsParts { o.parts.forEach { add(on + ":" + $0.name, .row(.part(o.id, $0.id))) } }
                if !o.ranges.isEmpty {
                    let lr = on + ":" + (layerLabels["layers"] ?? "Layers")
                    add(lr, .row(.layerRoot(o.id)))
                    o.ranges.forEach { add(lr + ":" + AppModel.rangeName($0), .row(.layer(o.id, [$0.min, $0.max]))) }
                }
                if o.instances > 1 {
                    let ir = on + ":" + listInstancesTitle
                    add(ir, .row(.instanceRoot(o.id)))
                    for i in 0..<o.instances { add(ir + ":" + o.instanceName(i), .row(.instance(o.id, i))) }
                }
            }
        }
        return out
    }
}

/// T37: the object list's search bar (2.5.1 Plater m_search_bar, hint "Search plate, object and part.", and its
/// SearchObjectDialog): focus lists every node, typing filters them (the core's list.search, hits in bold, the path as
/// the tooltip), a pick selects the item (list.search pick = ObjectList::selected_object) and the search closes and
/// clears (wxCUSTOMEVT_EXIT_SEARCH); Esc closes it.
struct ObjectSearchBar: View {
    @EnvironmentObject var app: AppModel
    let font: CGFloat, row: CGFloat, pad: CGFloat
    let pick: (ObjectSearchEntry, String) -> Void
    @State private var text = ""
    @State private var open = false
    @State private var found: [ObjectSearchEntry] = []

    var body: some View {
        VStack(spacing: 0) {
            SearchField(text: $text, open: $open, font: font)
                .frame(height: row - 6).padding(.horizontal, pad).padding(.bottom, 4)
            if open { results }
        }
        // The results follow the text and the project (a list.search per change; the newest answer wins).
        .task(id: open ? "\(text)\u{1}\(app.projectRevision)" : nil) {
            guard open else { found = []; return }
            let r = await app.listSearch(text, bold: .system(size: font, weight: .bold))
            guard !Task.isCancelled, open else { return }
            found = r
            ObjectSearchProbe.entries = r
            ObjectSearchProbe.shown = r.map(\.name)
        }
    }

    private var results: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(found) { e in
                    let act = { let q = text; finish(); pick(e, q) }
                    Button(action: act) {
                        Text(e.label).font(.system(size: font)).lineLimit(1)
                            .frame(maxWidth: .infinity, minHeight: row - 8, alignment: .leading)
                            .padding(.horizontal, pad).contentShape(Rectangle())
                    }
                    .buttonStyle(.pointer)
                    .tip(e.name)
                    .flowTarget("object-search-\(e.id)", act)
                }
            }
        }
        .frame(maxHeight: min(CGFloat(max(found.count, 1)) * (row - 8), 260))
        .background(Color(uiColor: .secondarySystemBackground))
        .accessibilityIdentifier("object-search-list")
    }

    private func finish() {
        text = ""; open = false; found = []
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        ObjectSearchProbe.shown = []
        ObjectSearchProbe.entries = []
    }
}

/// The search bar's UIKit field (the flow types into it as into RenameField).
struct SearchField: UIViewRepresentable {
    @Binding var text: String
    @Binding var open: Bool
    let font: CGFloat

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> RenameField.Field {
        let f = RenameField.Field()
        f.font = .systemFont(ofSize: font)
        f.placeholder = "Search plate, object and part."
        f.borderStyle = .roundedRect
        f.backgroundColor = .systemBackground
        f.autocorrectionType = .no
        f.autocapitalizationType = .none
        f.returnKeyType = .done
        f.clearButtonMode = .whileEditing
        f.leftView = UIImageView(image: UIImage(systemName: "magnifyingglass"))
        f.leftViewMode = .always
        f.tintColor = .secondaryLabel
        f.accessibilityIdentifier = "object-search-field"
        f.delegate = context.coordinator
        f.addTarget(context.coordinator, action: #selector(Coordinator.changed(_:)), for: .editingChanged)
        f.onEscape = { [weak f, coordinator = context.coordinator] in
            coordinator.parent.text = ""; coordinator.parent.open = false; f?.text = ""; f?.resignFirstResponder()
        }
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return f
    }

    func updateUIView(_ f: RenameField.Field, context: Context) {
        context.coordinator.parent = self
        if f.text != text { f.text = text }
    }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: SearchField
        init(_ p: SearchField) { parent = p }
        @objc func changed(_ f: UITextField) { parent.text = f.text ?? ""; parent.open = true }
        func textFieldDidBeginEditing(_ f: UITextField) { parent.open = true }
        func textFieldDidEndEditing(_ f: UITextField) { if (f.text ?? "").isEmpty { parent.open = false } }
        func textFieldShouldReturn(_ f: UITextField) -> Bool { f.resignFirstResponder(); return false }
    }
}

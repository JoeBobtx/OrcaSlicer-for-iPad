import SwiftUI

/// T17: the custom G-code editor as 2.5.1 EditGCodeDialog (Tab::edit_custom_gcode, the "Edit…" button of an
/// `is_code` option). Left: the core's `gcode.placeholders` tree (label_top, a search field, groups with their
/// `expand` state, placeholders), the selected placeholder's `gcode.describe` label and description; middle: the add
/// button (`add_tip`); right: the G-code. Adding (the button, or a double tap on a placeholder) writes the
/// placeholder's text at the cursor as add_selected_value_to_gcode: "\n" before it at the end of the text, the cursor
/// inside "[]", "current_extruder" selected in "[current_extruder]".
struct GCodeEditSheet: View {
    @Environment(\.dismiss) private var dismiss
    let key: String
    let fallbackTitle: String
    @State var text: String
    let onSave: (String) -> Void

    struct Node: Identifiable {
        let id: String          // the path of texts from the root
        let text: String
        let icon: String
        let key: String?        // a placeholder; nil for a group
        let expand: Bool
        let children: [Node]
        let root: String        // the root group's text (gcode.describe's category)
    }

    /// The scripted flow's count of sheets shown (t17-gcode-editor).
    static var appeared = 0
    @State private var info: [String: Any] = [:]
    @State private var tree: [Node] = []
    @State private var expanded = Set<String>()
    @State private var search = ""
    @State private var picked: Node?
    @State private var described: [String: Any] = [:]
    @State private var selection: TextSelection?

    /// What the sheet drew last, for the flow test.
    static var drawn: [String: Any] = [:]

    var body: some View {
        NavigationStack {
            HStack(spacing: 0) {
                placeholders.frame(width: 330)
                Button { add() } label: {
                    Image(systemName: "chevron.right.2").font(.title3).frame(width: 44, height: 44)
                }
                .disabled(picked?.key == nil)
                .tip(JSON.string(info, "add_tip"))
                .accessibilityLabel(JSON.string(info, "add_tip", "Add"))
                .flowTarget("gcode-add") { add() }
                .padding(.horizontal, 6)
                TextEditor(text: $text, selection: $selection)
                    .font(.system(size: 13, design: .monospaced))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(8)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(uiColor: .separator)))
                    .padding(8)
            }
            .navigationTitle(JSON.string(info, "title", fallbackTitle))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { onSave(text); dismiss() }.keyboardShortcut(.return, modifiers: .command).flowTarget("gcode-ok") { onSave(text); dismiss() }
                }
            }
        }
        .onAppear { Self.appeared += 1 }
        .task { await load() }
        .onChange(of: text) { _, _ in record() }
    }

    private var placeholders: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(JSON.string(info, "label_top")).font(.footnote).foregroundStyle(.secondary)
            TextField(JSON.string(info, "search", "Search"), text: $search)
                .textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(filtered(tree)) { n in rows(n, depth: 0) }
                }
            }
            .background(RoundedRectangle(cornerRadius: 6).stroke(Color(uiColor: .separator)))
            VStack(alignment: .leading, spacing: 4) {
                if picked?.key == nil {
                    Text(JSON.string(info, "select")).foregroundStyle(.secondary)
                } else {
                    Text(JSON.string(described, "label")).font(.footnote.weight(.semibold))
                    Text(JSON.string(described, "description")).font(.footnote)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 90, alignment: .topLeading)
        }
        .padding(8)
    }

    private func rows(_ n: Node, depth: Int) -> AnyView {
        let open = !search.isEmpty || expanded.contains(n.id)
        return AnyView(VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                if n.key == nil {
                    Image(systemName: open ? "chevron.down" : "chevron.right").font(.caption).frame(width: 14)
                } else {
                    Spacer().frame(width: 14)
                }
                icon(n)
                Text(n.text).font(.callout).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, CGFloat(depth) * 16 + 6)
            .frame(minHeight: 40)
            .background(picked?.id == n.id ? Color.accentColor.opacity(0.18) : Color.clear)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) { tap(n); add() }
            .onTapGesture { tap(n) }
            .flowTarget(n.key == nil ? "gcode-group-\(n.id)" : "gcode-ph-\(n.text)") { tap(n) }
            if n.key == nil && open {
                ForEach(n.children) { c in rows(c, depth: depth + 1) }
            }
        })
    }

    @ViewBuilder private func icon(_ n: Node) -> some View {
        if UIImage(named: n.icon) != nil {
            Image(n.icon).resizable().scaledToFit().frame(width: 16, height: 16)
        } else {
            Image(systemName: n.key == nil ? "folder" : n.icon.hasSuffix("vector-index") ? "list.number"
                  : n.icon.hasSuffix("vector") ? "list.bullet" : "textformat")
                .font(.caption).frame(width: 16)
        }
    }

    /// A search keeps the placeholders whose text holds it and the groups above them.
    private func filtered(_ nodes: [Node]) -> [Node] {
        guard !search.isEmpty else { return nodes }
        return nodes.compactMap { n in
            if n.key != nil { return n.text.localizedCaseInsensitiveContains(search) ? n : nil }
            let c = filtered(n.children)
            return c.isEmpty ? nil : Node(id: n.id, text: n.text, icon: n.icon, key: nil, expand: true, children: c, root: n.root)
        }
    }

    private func tap(_ n: Node) {
        if n.key == nil {
            if expanded.contains(n.id) { expanded.remove(n.id) } else { expanded.insert(n.id) }
            record()
            return
        }
        picked = n
        described = [:]
        Task {
            described = await AppModel.shared.run(Cmd.gcodeDescribe, ["key": n.key ?? "", "category": n.root]) ?? [:]
            record()
        }
        record()
    }

    /// 2.5.1 EditGCodeDialog::add_selected_value_to_gcode.
    private func add() {
        guard let val = picked?.text, picked?.key != nil else { return }
        var range = text.endIndex..<text.endIndex
        if let s = selection, case .selection(let r) = s.indices { range = r }
        let start = text.distance(from: text.startIndex, to: range.lowerBound)
        let ins = range.lowerBound == text.endIndex ? "\n" + val : val
        var t = text
        t.replaceSubrange(range, with: ins)
        let end = start + ins.count
        text = t
        func at(_ o: Int) -> String.Index { t.index(t.startIndex, offsetBy: max(0, min(o, t.count))) }
        if val.hasSuffix("[]") {
            selection = TextSelection(insertionPoint: at(end - 1))          // into the brackets
        } else if val.hasSuffix("]") {
            selection = TextSelection(range: at(end - 17)..<at(end - 1))     // "current_extruder"
        } else {
            selection = TextSelection(insertionPoint: at(end))
        }
        record()
    }

    private func load() async {
        let r = await AppModel.shared.run(Cmd.gcodePlaceholders, ["key": key]) ?? [:]
        info = r
        func node(_ d: [String: Any], _ path: String, _ root: String) -> Node {
            let text = JSON.string(d, "text"), id = path.isEmpty ? text : path + "/" + text
            let r = root.isEmpty ? text : root
            return Node(id: id, text: text, icon: JSON.string(d, "icon"), key: d["key"] as? String, expand: JSON.bool(d, "expand"),
                        children: JSON.array(d, "children").map { node($0, id, r) }, root: r)
        }
        tree = JSON.array(r, "tree").map { node($0, "", "") }
        func opened(_ n: Node) -> [String] { (n.expand ? [n.id] : []) + n.children.flatMap(opened) }
        expanded = Set(tree.flatMap(opened))
        record()
    }

    private func record() {
        var sel = ""
        if let s = selection, case .selection(let r) = s.indices { sel = String(text[r]) }
        Self.drawn = ["title": JSON.string(info, "title"), "roots": tree.map(\.text), "expanded": Array(expanded),
                      "picked": picked?.text ?? "", "label": JSON.string(described, "label"),
                      "description": JSON.string(described, "description"), "text": text, "selected_text": sel]
    }
}

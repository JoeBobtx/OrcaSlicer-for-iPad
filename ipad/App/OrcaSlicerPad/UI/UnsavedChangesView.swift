import SwiftUI
import UIKit

/// T23 (core 569cb9b): desktop 2.5.1's UnsavedChangesDialog (update_list) for both of the core's questions:
/// - `unsaved_changes`: one dirty preset before a preset switch (Transfer / Save / Discard / Cancel);
/// - `unsaved_presets` (T19): several dirty presets at once (a new project, a filament set or vendor change, Open
///   Project), with the question's own buttons (`transfer`, `save`, `discard` or `dont_save`, `remember`).
///
/// The core sends every row as the dialog lists it, in the settings pages' order, grouped by category then group. The
/// sheet shows the table as 2.5.1 draws it: the "Settings | Old Value | New Value" header with a tick-all box, then per
/// preset a type header ("Process settings"), a category header ("Strength"), a group header ("Walls") and the rows,
/// each line with its own tick box (a row with `checkbox: false` has none). A partly ticked box ticks everything under it
/// (update_all_checks). Values are flattened to one line and cut at the 150 pt column; a value with line breaks or one
/// that does not fit gets the compare button (FullCompareDialog). Colour rows (`color: true`) add a swatch. The window
/// title, the action line and every label come from the question (`title`, `message`, `strings`).
@MainActor final class UnsavedDialogModel: ObservableObject, Identifiable {
    struct Row: Identifiable, Equatable {
        let key: String
        let label: String
        let category: String
        let group: String
        let old: String
        let new: String
        let multiline: Bool
        let color: Bool
        let tickable: Bool
        let extruder: Int
        var id: String { key }
    }
    struct Group: Identifiable { let id: String; let name: String; let rows: [Row] }
    struct Category: Identifiable { let id: String; let name: String; let groups: [Group] }
    struct Preset: Identifiable {
        let type: String
        let title: String
        let name: String
        let rows: [Row]
        let categories: [Category]
        let canSave: Bool
        let needsName: Bool
        let project: Bool
        let suggested: String
        var id: String { type }
    }
    enum Tick { case on, off, mixed }

    /// The sheet on screen (the scripted flow reads and drives it).
    static weak var open: UnsavedDialogModel?

    /// `unsaved_presets` (selected and names by type) rather than `unsaved_changes` (one preset).
    let multi: Bool
    let title: String
    let message: String
    let strings: [String: String]
    /// The buttons shown, in 2.5.1's order: transfer, save, discard (labelled as `strings.discard`), plus remember.
    let buttons: [String]
    let presets: [Preset]
    @Published var selected: [String: Set<String>]
    @Published var names: [String: String]
    @Published var remember = false
    /// Save on a preset that can't be overwritten: the name fields are shown (SavePresetDialog), a second Save saves.
    @Published var naming = false
    /// The row whose full values the compare sheet shows.
    @Published var compare: Row?

    static let typeTitles = ["printer": "Printer settings", "filament": "Material settings", "print": "Process settings"]

    init(question q: [String: Any]) {
        multi = q["presets"] != nil || JSON.string(q, "kind") == "unsaved_presets"
        var s: [String: String] = ["settings": "Settings", "old_value": "Old Value", "new_value": "New Value", "remember": "Remember my choice.",
                                   "transfer": "Transfer", "discard": "Discard", "save": "Save", "dont_save": "Don't save",
                                   "compare": "Compare the full values"]
        for (k, v) in JSON.dict(q, "strings") { if let t = v as? String, !t.isEmpty { s[k] = t } }
        func rows(_ list: [[String: Any]]) -> [Row] {
            list.map {
                Row(key: JSON.string($0, "key"), label: JSON.string($0, "label", JSON.string($0, "key")), category: JSON.string($0, "category"),
                    group: JSON.string($0, "group"), old: JSON.string($0, "old"), new: JSON.string($0, "new"),
                    multiline: JSON.bool($0, "multiline"), color: JSON.bool($0, "color"), tickable: JSON.bool($0, "checkbox", true),
                    extruder: JSON.int($0, "extruder"))
            }
        }
        if multi {
            buttons = (q["buttons"] as? [String]) ?? ["transfer", "discard", "save"]
            if buttons.contains("dont_save") && JSON.dict(q, "strings")["discard"] == nil { s["discard"] = s["dont_save"] }
            presets = JSON.array(q, "presets").map { p in
                let type = JSON.string(p, "type"), r = rows(JSON.array(p, "options"))
                return Preset(type: type, title: JSON.string(p, "title", Self.typeTitles[type] ?? type), name: JSON.string(p, "preset"), rows: r,
                              categories: Self.sections(type, r), canSave: JSON.bool(p, "can_save", true), needsName: JSON.bool(p, "needs_name"),
                              project: JSON.bool(p, "project"), suggested: JSON.string(p, "suggested_name", JSON.string(p, "preset")))
            }
            title = JSON.string(q, "title", JSON.string(q, "caption", "Unsaved Changes"))
            message = JSON.string(q, "message", JSON.string(q, "header"))
        } else {
            let type = JSON.string(q, "type", "print"), r = rows(JSON.array(q, "options")), name = JSON.string(q, "preset")
            var b: [String] = []
            if JSON.bool(q, "can_transfer") { b.append("transfer") }
            if JSON.bool(q, "can_save") { b.append("save") }
            b.append("discard")
            buttons = b
            presets = [Preset(type: type, title: Self.typeTitles[type] ?? type, name: name, rows: r, categories: Self.sections(type, r),
                              canSave: JSON.bool(q, "can_save"), needsName: q["needs_name"] == nil ? true : JSON.bool(q, "needs_name"),
                              project: false, suggested: JSON.string(q, "suggested_name", name))]
            title = JSON.string(q, "title", "Unsaved Changes")
            let fallback = JSON.string(q, "new_preset").isEmpty ? "Preset “\(name)” has the following unsaved changes:"
                : "Preset “\(name)” has the following unsaved changes. Switching to “\(JSON.string(q, "new_preset"))”:"
            message = JSON.string(q, "message", fallback)
        }
        strings = s
        selected = Dictionary(uniqueKeysWithValues: presets.map { p in (p.type, Set(p.rows.filter(\.tickable).map(\.key))) })
        names = Dictionary(uniqueKeysWithValues: presets.map { ($0.type, $0.suggested) })
    }

    /// The rows by category, then group, in the order first met (the core already sends them so).
    private static func sections(_ type: String, _ rows: [Row]) -> [Category] {
        var cats: [String] = []
        var groups: [String: [String]] = [:]
        var by: [String: [Row]] = [:]
        for r in rows {
            if groups[r.category] == nil { cats.append(r.category); groups[r.category] = [] }
            if !(groups[r.category]?.contains(r.group) ?? false) { groups[r.category]?.append(r.group) }
            by[r.category + "\u{1}" + r.group, default: []].append(r)
        }
        return cats.enumerated().map { ci, c in
            Category(id: "\(type)-\(ci)", name: c, groups: (groups[c] ?? []).enumerated().map { gi, g in
                Group(id: "\(type)-\(ci)-\(gi)", name: g, rows: by[c + "\u{1}" + g] ?? [])
            })
        }
    }

    func string(_ key: String) -> String { strings[key] ?? key }

    // MARK: Tick boxes

    func isTicked(_ type: String, _ key: String) -> Bool { selected[type]?.contains(key) ?? false }

    func toggleRow(_ type: String, _ r: Row) {
        guard r.tickable else { return }
        if isTicked(type, r.key) { selected[type]?.remove(r.key) } else { selected[type, default: []].insert(r.key) }
    }

    /// A box over several rows: on when every tickable row under it is, mixed when some are.
    func tick(_ cells: [(String, Row)]) -> Tick {
        let t = cells.filter { $0.1.tickable }
        let on = t.filter { isTicked($0.0, $0.1.key) }.count
        return on == 0 ? .off : on == t.count ? .on : .mixed
    }

    /// Clicking a box over several rows: a fully ticked box unticks them all, otherwise (a partly ticked box holds
    /// false) it ticks them all.
    func toggle(_ cells: [(String, Row)]) {
        let on = tick(cells) != .on
        for (type, r) in cells where r.tickable {
            if on { selected[type, default: []].insert(r.key) } else { selected[type]?.remove(r.key) }
        }
    }

    func cells(_ p: Preset) -> [(String, Row)] { p.rows.map { (p.type, $0) } }
    func cells(_ p: Preset, _ c: Category) -> [(String, Row)] { c.groups.flatMap(\.rows).map { (p.type, $0) } }
    func cells(_ p: Preset, _ g: Group) -> [(String, Row)] { g.rows.map { (p.type, $0) } }
    var allCells: [(String, Row)] { presets.flatMap(cells) }

    // MARK: Answers

    /// Presets Save writes that need a new name (system, default, external).
    var namedPresets: [Preset] { presets.filter { $0.needsName && $0.canSave } }

    /// The answer a button gives: `unsaved_presets` {action, selected: {type: [keys]}, names: {type: name}, remember?},
    /// `unsaved_changes` {action, selected: [keys], name?}.
    func answer(_ action: String) -> [String: Any] {
        var a: [String: Any] = ["action": action]
        let keeps = action == "transfer" || action == "save"
        if multi {
            if keeps { a["selected"] = selected.mapValues { Array($0) } }
            if action == "save" {
                a["names"] = Dictionary(uniqueKeysWithValues: namedPresets.map { ($0.type, (names[$0.type] ?? $0.suggested).trimmingCharacters(in: .whitespaces)) })
            }
            if remember && buttons.contains("remember") && action != "cancel" { a["remember"] = true }
        } else if let p = presets.first {
            if keeps { a["selected"] = Array(selected[p.type] ?? []) }
            if action == "save" { a["name"] = (names[p.type] ?? p.suggested).trimmingCharacters(in: .whitespaces) }
        }
        return a
    }

    /// Save's names are acceptable: not empty, and not the system preset's own name.
    var namesValid: Bool {
        namedPresets.allSatisfy { p in
            let n = (names[p.type] ?? "").trimmingCharacters(in: .whitespaces)
            return !n.isEmpty && n != p.name
        }
    }
}

struct UnsavedChangesView: View {
    @ObservedObject var model: UnsavedDialogModel
    let onAnswer: ([String: Any]) -> Void
    @EnvironmentObject var density: DensityModel
    @State private var width: CGFloat = 540

    init(model: UnsavedDialogModel, onAnswer: @escaping ([String: Any]) -> Void) {
        self.model = model
        self.onAnswer = onAnswer
    }

    init(question q: [String: Any], onAnswer: @escaping ([String: Any]) -> Void) {
        self.init(model: UnsavedDialogModel(question: q), onAnswer: onAnswer)
    }

    /// 2.5.1's value column (UNSAVE_CHANGE_DIALOG_VALUE_WIDTH); narrower only in a narrow window.
    static let column: CGFloat = 150
    private var valueWidth: CGFloat { min(Self.column, max(90, (width - 24) * 0.29)) }
    // 2.5.1's indents (type, category, group, option), a little tighter for the sheet's width
    private static let indents: (type: CGFloat, category: CGFloat, group: CGFloat, option: CGFloat) = (6, 18, 30, 42)

    private static let headerFill = Color(uiColor: .systemGray4)
    private static let categoryFill = Color(uiColor: .systemGray5)
    private static let rowFill = Color(uiColor: .secondarySystemBackground)

    var body: some View {
        let d = density.current
        NavigationStack {
            VStack(spacing: 0) {
                if !model.message.isEmpty {
                    Text(model.message)
                        .font(.system(size: d.smallFont))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.vertical, 10)
                        .flowFrame("unsaved-message")
                }
                columnHeader(d)
                ScrollView {
                    VStack(spacing: 1) {
                        ForEach(model.presets) { p in presetSection(p, d) }
                    }
                    .padding(.bottom, 8)
                }
                .background(Self.rowFill)
            }
            .padding(.horizontal, 0)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) { bottomBar(d) }
            .sheet(item: $model.compare) { r in compareSheet(r, d) }
        }
        .accessibilityIdentifier("unsavedChanges")
        .onAppear { UnsavedDialogModel.open = model }
        .onDisappear { if UnsavedDialogModel.open === model { UnsavedDialogModel.open = nil } }
    }

    // MARK: The table

    /// m_table_top: the tick-all box, "Settings", "Old Value", "New Value".
    private func columnHeader(_ d: Density) -> some View {
        HStack(spacing: 0) {
            HStack(spacing: 4) {
                box(model.tick(model.allCells), id: "unsaved-box-all", d) { model.toggle(model.allCells) }
                Text(model.string("settings")).flowTarget("unsaved-col-settings")
            }
            .padding(.leading, Self.indents.type)
            .frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            Text(model.string("old_value")).frame(width: valueWidth).flowTarget("unsaved-col-old")
            Divider()
            Text(model.string("new_value")).frame(width: valueWidth).flowTarget("unsaved-col-new")
        }
        .font(.system(size: d.smallFont))
        .frame(height: d.row)
        .background(Self.headerFill)
    }

    @ViewBuilder private func presetSection(_ p: UnsavedDialogModel.Preset, _ d: Density) -> some View {
        // the type header (emit_type_header) with the preset's name after it
        line(fill: Self.headerFill, d) {
            HStack(spacing: 4) {
                box(model.tick(model.cells(p)), id: "unsaved-box-type-\(p.type)", d) { model.toggle(model.cells(p)) }
                Text(p.title).font(.system(size: d.font, weight: .semibold)).lineLimit(1)
                Text(p.name).font(.system(size: d.smallFont)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
            .padding(.leading, Self.indents.type)
            .frame(maxWidth: .infinity, alignment: .leading)
            .flowFrame("unsaved-type-\(p.type)")
        }
        ForEach(p.categories) { c in
            line(fill: Self.categoryFill, d) {
                HStack(spacing: 4) {
                    box(model.tick(model.cells(p, c)), id: "unsaved-box-cat-\(c.id)", d) { model.toggle(model.cells(p, c)) }
                    Text(c.name.isEmpty ? "Other" : c.name).font(.system(size: d.smallFont, weight: .semibold)).lineLimit(1)
                }
                .padding(.leading, Self.indents.category)
                .frame(maxWidth: .infinity, alignment: .leading)
                .flowFrame("unsaved-cat-\(c.id)")
            }
            ForEach(c.groups) { g in
                line(fill: Self.rowFill, d) {
                    HStack(spacing: 4) {
                        box(model.tick(model.cells(p, g)), id: "unsaved-box-grp-\(g.id)", d) { model.toggle(model.cells(p, g)) }
                        Text(g.name).font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .padding(.leading, Self.indents.group)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .flowFrame("unsaved-grp-\(g.id)")
                }
                ForEach(g.rows) { r in optionRow(p, r, d) }
            }
        }
    }

    /// One line of the table at the row height.
    private func line<Content: View>(fill: Color, _ d: Density, @ViewBuilder _ content: () -> Content) -> some View {
        content()
            .font(.system(size: d.smallFont))
            .frame(maxWidth: .infinity, minHeight: d.row, alignment: .leading)
            .background(fill)
    }

    /// emit_option: box, label, compare button | old value | new value.
    private func optionRow(_ p: UnsavedDialogModel.Preset, _ r: UnsavedDialogModel.Row, _ d: Density) -> some View {
        let id = "\(p.type)-\(r.key)"
        let compare = r.multiline || clips(r.old, r.color, d) || clips(r.new, r.color, d)
        return line(fill: Self.rowFill, d) {
            HStack(spacing: 0) {
                HStack(spacing: 4) {
                    if r.tickable {
                        box(model.isTicked(p.type, r.key) ? .on : .off, id: "unsaved-box-row-\(id)", d) { model.toggleRow(p.type, r) }
                    } else {
                        Color.clear.frame(width: 26, height: 26)   // wxRESERVE_SPACE_EVEN_IF_HIDDEN
                    }
                    Text(r.label).font(.system(size: d.smallFont)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    if compare {
                        Button { model.compare = r } label: {
                            Image(systemName: "arrow.left.arrow.right.square").font(.system(size: d.smallFont + 3))
                        }
                        .buttonStyle(.borderless)
                        .accessibilityLabel(model.string("compare"))
                        .flowTarget("unsaved-compare-\(id)") { model.compare = r }
                    }
                }
                .padding(.leading, Self.indents.option)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture { model.toggleRow(p.type, r) }
                .flowFrame("unsaved-row-\(id)")
                valueCell(r.old, r.color, d).flowFrame("unsaved-old-\(id)")
                valueCell(r.new, r.color, d).flowFrame("unsaved-new-\(id)")
            }
        }
    }

    /// make_value_col: one line, cut at the end, centred; a colour gets its swatch.
    private func valueCell(_ value: String, _ color: Bool, _ d: Density) -> some View {
        HStack(spacing: 4) {
            if color, let c = UIColor(hex: value.trimmingCharacters(in: .whitespaces)) {
                RoundedRectangle(cornerRadius: 3).fill(Color(uiColor: c))
                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color(uiColor: .separator), lineWidth: 1))
                    .frame(width: 14, height: 14)
            }
            Text(Self.flat(value).isEmpty ? "–" : Self.flat(value)).lineLimit(1).truncationMode(.tail)
        }
        .font(.system(size: d.smallFont))
        .padding(.horizontal, 5)
        .frame(width: valueWidth)
    }

    static func flat(_ v: String) -> String {
        v.replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// value_clips: the flattened value is wider than its column's text width.
    private func clips(_ value: String, _ color: Bool, _ d: Density) -> Bool {
        let w = (Self.flat(value) as NSString).size(withAttributes: [.font: UIFont.systemFont(ofSize: d.smallFont)]).width
        return w > valueWidth - 10 - (color ? 18 : 0)
    }

    /// A tick box: on, off, or half (a partly ticked box over several rows).
    private func box(_ t: UnsavedDialogModel.Tick, id: String, _ d: Density, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: t == .on ? "checkmark.square.fill" : t == .mixed ? "minus.square.fill" : "square")
                .foregroundStyle(t == .off ? Color.secondary : Theme.accent)
                .font(.system(size: d.smallFont + 4))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .flowTarget(id, action)
    }

    // MARK: Bottom: name fields, remember box, buttons

    private func bottomBar(_ d: Density) -> some View {
        VStack(spacing: 8) {
            if model.naming {
                ForEach(model.namedPresets) { p in
                    HStack(spacing: 8) {
                        Text("Save “\(p.name)” as").font(.system(size: d.smallFont)).foregroundStyle(.secondary).lineLimit(1)
                        TextField("Preset name", text: Binding(get: { model.names[p.type] ?? "" }, set: { model.names[p.type] = $0 }))
                            .textFieldStyle(.roundedBorder)
                            .textInputAutocapitalization(.never).autocorrectionDisabled()
                            .accessibilityIdentifier(model.multi ? "unsavedPresets-name-\(p.type)" : "savePresetName")
                    }
                }
            }
            HStack(spacing: 10) {
                if model.buttons.contains("remember") {
                    Button { model.remember.toggle() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: model.remember ? "checkmark.square.fill" : "square")
                                .foregroundStyle(model.remember ? Theme.accent : Color.secondary)
                            Text(model.string("remember")).foregroundStyle(Color(uiColor: .label))
                        }
                        .font(.system(size: d.smallFont))
                    }
                    .buttonStyle(.pointer)
                    .flowTarget("unsaved-remember") { model.remember.toggle() }
                }
                Spacer(minLength: 0)
                if model.buttons.contains("transfer") {
                    Button(model.string("transfer")) { send("transfer") }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                        .flowTarget("unsaved-btn-transfer") { send("transfer") }
                }
                if model.buttons.contains("save"), model.presets.contains(where: \.canSave) {
                    Button(model.string("save")) { save() }.flowTarget("unsaved-btn-save") { save() }
                }
                if model.buttons.contains("discard") || model.buttons.contains("dont_save") {
                    Button(model.string("discard"), role: .destructive) { send("discard") }
                        .flowTarget("unsaved-btn-discard") { send("discard") }
                }
                Button("Cancel", role: .cancel) { send("cancel") }.keyboardShortcut(.cancelAction).flowTarget("unsaved-btn-cancel") { send("cancel") }
            }
            .buttonStyle(.bordered)
            .controlSize(d.controlSize)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(.bar)
    }

    /// Save: a preset that can't be overwritten gets a name first (SavePresetDialog); a second Save saves.
    private func save() {
        if !model.namedPresets.isEmpty && (!model.naming || !model.namesValid) { model.naming = true; return }
        send("save")
    }

    private func send(_ action: String) { onAnswer(model.answer(action)) }

    // MARK: FullCompareDialog

    private func compareSheet(_ r: UnsavedDialogModel.Row, _ d: Density) -> some View {
        NavigationStack {
            ScrollView {
                HStack(alignment: .top, spacing: 12) {
                    ForEach([("old_value", r.old), ("new_value", r.new)], id: \.0) { title, value in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(model.string(title)).font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary)
                            Text(value.isEmpty ? "–" : value)
                                .font(.system(size: d.smallFont, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .topLeading)
                                .padding(8)
                                .background(RoundedRectangle(cornerRadius: 6).fill(Self.rowFill))
                        }
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .flowFrame("unsaved-compare-\(title)")
                    }
                }
                .padding(16)
            }
            .navigationTitle(r.label)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Close") { model.compare = nil }.keyboardShortcut(.cancelAction).flowTarget("unsaved-compare-close") { model.compare = nil }
                }
            }
        }
        .flowFrame("unsaved-compare-sheet")
    }
}

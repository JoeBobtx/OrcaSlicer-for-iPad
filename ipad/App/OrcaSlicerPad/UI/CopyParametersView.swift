import SwiftUI

/// T39: the copy button's question `copy_parameters` (2.5.1 UnsavedChangesDialog in sync mode, opened by
/// Tab::sync_excluder): one column per variant tag, the source column without boxes, a box on each differing target
/// cell (ticked), none where the target already has the value (its space kept). A category / group / row box ticks
/// every box under it; with 3+ columns each target column title has a box too. Yes copies the ticked cells
/// (`{action: "yes", selected: [{key, column}]}`), No copies nothing.
@MainActor final class CopyParametersModel: ObservableObject {
    struct Cell: Hashable { let column: Int; let index: Int; let value: String; let check: Bool? }
    struct Row: Identifiable { let id: String; let label: String; let category: String; let group: String; let cells: [Cell]; let color: Bool }
    struct Group: Identifiable { let id: String; let name: String; let rows: [Row] }
    struct Category: Identifiable { let id: String; let name: String; let groups: [Group] }

    let title: String
    let message: String
    let columns: [String]
    let source: Int
    let columnBoxes: Bool
    let categories: [Category]
    let strings: [String: String]
    /// Cells with a box ("key|column"), and those ticked.
    let boxed: Set<String>
    @Published var ticked: Set<String>
    /// The sheet on screen (the flow reads and drives it).
    static weak var open: CopyParametersModel?

    init(question q: [String: Any]) {
        title = JSON.string(q, "title", "Copy parameters")
        message = JSON.string(q, "message")
        columns = (q["columns"] as? [Any] ?? []).map { "\($0)" }
        source = JSON.int(q, "source")
        columnBoxes = JSON.bool(q, "column_boxes")
        strings = (q["strings"] as? [String: Any] ?? [:]).mapValues { "\($0)" }
        let rows: [Row] = JSON.array(q, "options").map { o in
            let cells = JSON.array(o, "cells").map { c in
                Cell(column: JSON.int(c, "column"), index: JSON.int(c, "index", -1), value: c["value"].map { "\($0)" } ?? "",
                     check: c["check"].map { ($0 as? Bool) ?? (($0 as? NSNumber)?.boolValue ?? false) })
            }
            return Row(id: JSON.string(o, "key"), label: JSON.string(o, "label"), category: JSON.string(o, "category"),
                       group: JSON.string(o, "group"), cells: cells, color: JSON.bool(o, "color"))
        }
        var cats: [Category] = []
        for r in rows {
            if cats.last?.name != r.category { cats.append(Category(id: "c\(cats.count)", name: r.category, groups: [])) }
            var c = cats.removeLast()
            var groups = c.groups
            if groups.last?.name == r.group { let g = groups.removeLast(); groups.append(Group(id: g.id, name: g.name, rows: g.rows + [r])) }
            else { groups.append(Group(id: "\(c.id)g\(groups.count)", name: r.group, rows: [r])) }
            c = Category(id: c.id, name: c.name, groups: groups)
            cats.append(c)
        }
        categories = cats
        let b = Set(rows.flatMap { r in r.cells.filter { $0.check == true }.map { "\(r.id)|\($0.column)" } })
        boxed = b
        ticked = b
    }

    func string(_ key: String, _ fallback: String) -> String { strings[key].flatMap { $0.isEmpty ? nil : $0 } ?? fallback }
    static func cell(_ r: Row, _ column: Int) -> String { "\(r.id)|\(column)" }
    func boxes(_ rows: [Row], column: Int? = nil) -> [String] {
        rows.flatMap { r in r.cells.filter { column == nil || $0.column == column }.map { Self.cell(r, $0.column) } }.filter { boxed.contains($0) }
    }
    var allRows: [Row] { categories.flatMap { $0.groups.flatMap(\.rows) } }
    func tick(_ cells: [String]) -> UnsavedDialogModel.Tick {
        let on = cells.filter { ticked.contains($0) }.count
        return on == 0 ? .off : on == cells.count ? .on : .mixed
    }
    /// A box over several cells: a partly ticked one ticks all (as UnsavedChangesDialog).
    func toggle(_ cells: [String]) {
        if tick(cells) == .on { ticked.subtract(cells) } else { ticked.formUnion(cells) }
    }
    func answer(_ action: String) -> [String: Any] {
        guard action == "yes" else { return ["action": "no"] }
        let sel = allRows.flatMap { r in r.cells.filter { ticked.contains(Self.cell(r, $0.column)) }.map { ["key": r.id, "column": $0.column] as [String: Any] } }
        return ["action": "yes", "selected": sel]
    }
}

struct CopyParametersView: View {
    @EnvironmentObject var density: DensityModel
    @ObservedObject var model: CopyParametersModel
    let onAnswer: ([String: Any]) -> Void

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            Text(model.title).font(.system(size: d.font + 2, weight: .semibold))
            if !model.message.isEmpty { Text(model.message).font(.system(size: d.font)).fixedSize(horizontal: false, vertical: true) }
            header(d)
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.categories) { c in
                        let cRows = c.groups.flatMap(\.rows)
                        line(d, bold: true) { box(model.boxes(cRows), id: "copy-category-\(c.name)", d); Text(c.name) }
                        ForEach(c.groups) { g in
                            if !g.name.isEmpty {
                                line(d, bold: false) { box(model.boxes(g.rows), id: "copy-group-\(g.name)", d); Text(g.name).foregroundStyle(.secondary) }
                                    .padding(.leading, 14)
                            }
                            ForEach(g.rows) { r in row(r, d) }
                        }
                    }
                }
            }
            HStack {
                Spacer()
                Button(model.string("no", "No")) { onAnswer(model.answer("no")) }
                    .buttonStyle(.bordered).flowTarget("copy-no") { onAnswer(model.answer("no")) }
                Button(model.string("yes", "Yes")) { onAnswer(model.answer("yes")) }
                    .buttonStyle(.borderedProminent).flowTarget("copy-yes") { onAnswer(model.answer("yes")) }
            }
        }
        .padding(d.pad)
        .onAppear { CopyParametersModel.open = model }
    }

    private var labelWidth: CGFloat { 200 }

    private func header(_ d: Density) -> some View {
        HStack(spacing: 6) {
            Text(model.string("settings", "Settings")).frame(width: labelWidth, alignment: .leading)
            ForEach(model.columns.indices, id: \.self) { i in
                HStack(spacing: 4) {
                    if model.columnBoxes && i != model.source { box(model.boxes(model.allRows, column: i), id: "copy-column-\(i)", d) }
                    Text(model.columns[i]).lineLimit(1).fontWeight(i == model.source ? .semibold : .regular)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary)
        .padding(.vertical, 4)
    }

    private func line<C: View>(_ d: Density, bold: Bool, @ViewBuilder _ content: () -> C) -> some View {
        HStack(spacing: 6) { content() }
            .font(.system(size: d.font, weight: bold ? .semibold : .regular))
            .frame(minHeight: d.row - 6)
    }

    private func row(_ r: CopyParametersModel.Row, _ d: Density) -> some View {
        HStack(spacing: 6) {
            HStack(spacing: 6) {
                box(model.boxes([r]), id: "copy-row-\(r.id)", d)
                Text(r.label).lineLimit(2)
            }
            .frame(width: labelWidth - 28, alignment: .leading)
            ForEach(model.columns.indices, id: \.self) { i in
                let c = r.cells.first { $0.column == i }
                HStack(spacing: 4) {
                    if let c, c.index >= 0 {
                        if c.check == true { box([CopyParametersModel.cell(r, i)], id: "copy-cell-\(r.id)-\(i)", d) }
                        else if c.check == false { Color.clear.frame(width: d.font + 2, height: d.font + 2) }   // its space kept
                        if r.color, let ui = UIColor(hex: c.value) { RoundedRectangle(cornerRadius: 3).fill(Color(ui)).frame(width: 14, height: 14) }
                        Text(UnsavedChangesView.flat(c.value)).lineLimit(1).truncationMode(.middle)
                            .fontWeight(i == model.source ? .semibold : .regular)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .font(.system(size: d.font))
        .padding(.leading, 28)
        .frame(minHeight: d.row - 6)
    }

    @ViewBuilder private func box(_ cells: [String], id: String, _ d: Density) -> some View {
        if cells.isEmpty {
            Color.clear.frame(width: d.font + 2, height: d.font + 2)
        } else {
            let t = model.tick(cells)
            Button { model.toggle(cells) } label: {
                Image(systemName: t == .on ? "checkmark.square.fill" : t == .mixed ? "minus.square.fill" : "square")
                    .font(.system(size: d.font + 2)).foregroundStyle(t == .off ? Color.secondary : Theme.accent)
            }
            .buttonStyle(.pointer)
            .accessibilityLabel("Copy")
            .flowTarget(id) { model.toggle(cells) }
        }
    }
}

import SwiftUI
import UIKit

/// Edit in Parameter Table (2.5.1 ObjectTableDialog / ObjectGridTable): a row per object and one per part, the columns of
/// ObjectGridTable::init_cols filtered by the category choice (the "all" columns always show), the process value greyed
/// where the item has no override of its own, a reset button on each override and "Reset All" for the category.
/// The core's table.get / table.set / table.reset (Core/src/ObjectTable.cpp) keep the values and the undo steps.
struct ObjectTableView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    let close: () -> Void
    @State private var table: [String: Any] = [:]
    @State private var category = "all"

    private var categories: [(key: String, label: String)] {
        (table["categories"] as? [[String: Any]] ?? []).map { (JSON.string($0, "key"), JSON.string($0, "label")) }
    }
    private var columns: [[String: Any]] {
        (table["columns"] as? [[String: Any]] ?? []).filter {
            let c = JSON.string($0, "category")
            return category == "all" || c == "all" || c == category
        }
    }
    private var rows: [[String: Any]] { table["rows"] as? [[String: Any]] ?? [] }

    var body: some View {
        let d = density.current
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(JSON.string(table, "title", "Object/Part Setting")).font(.system(size: d.font + 2, weight: .semibold))
                Spacer()
                Button("Done", action: close).keyboardShortcut(.cancelAction).flowTarget("table-done", close)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            HStack(spacing: 12) {
                // ObjectTablePanel's category combo; five short labels, so a segmented control on touch.
                Picker("Category", selection: $category) {
                    ForEach(Array(categories.enumerated()), id: \.offset) { _, c in Text(c.label).tag(c.key) }
                }
                .pickerStyle(.segmented)
                .frame(maxWidth: 460)
                .flowFrame("table-category")
                Spacer()
                Button(JSON.string(table, "reset_all", "Reset All")) { resetAll() }
                    .buttonStyle(.bordered)
                    .flowTarget("table-reset-all") { resetAll() }
            }
            .padding(.horizontal, 16).padding(.bottom, 10)
            Divider()
            ScrollView([.horizontal, .vertical]) {
                Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
                    GridRow {
                        ForEach(columns.map { JSON.string($0, "key") }, id: \.self) { k in
                            let c = columns.first { JSON.string($0, "key") == k } ?? [:]
                            Text(JSON.string(c, "label")).font(.system(size: d.smallFont, weight: .semibold))
                                .frame(width: width(c), alignment: .leading)
                                .flowFrame("table-col-\(JSON.string(c, "key"))")
                        }
                    }
                    Divider()
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                        GridRow {
                            ForEach(columns.map { JSON.string($0, "key") }, id: \.self) { k in
                                let c = columns.first { JSON.string($0, "key") == k } ?? [:]
                                cell(r, c, d).frame(width: width(c), alignment: .leading)
                            }
                        }
                        .flowFrame("table-row-\(JSON.int(r, "obj"))-\(JSON.int(r, "vol", -1))")
                    }
                }
                .padding(16)
            }
        }
        .task { table = await app.run("table.get") ?? [:] }
        .flowFrame("object-table")
    }

    private func width(_ c: [String: Any]) -> CGFloat {
        switch JSON.string(c, "key") {
        case "name": return 200
        case "printable", "plate_index", "enable_support": return 70
        case "extruder": return 120
        case "brim_type": return 170
        default: return 110
        }
    }

    // MARK: Cells (ObjectGridTable's renderers and editors)

    @ViewBuilder private func cell(_ r: [String: Any], _ c: [String: Any], _ d: Density) -> some View {
        let key = JSON.string(c, "key"), obj = JSON.int(r, "obj"), vol = JSON.int(r, "vol", -1)
        let id = "table-\(obj)-\(vol)-\(key)"
        let part = vol >= 0
        let values = JSON.dict(r, "values")
        let overridden = (r["overrides"] as? [String] ?? []).contains(key)
        if part && JSON.bool(c, "only_object") {
            Color.clear.frame(height: 1)
        } else {
            switch key {
            case "printable":
                CheckCell(on: JSON.bool(r, "printable"), id: id) { set(obj, vol, key, $0) }
            case "plate_index":
                Text(JSON.string(r, "plate")).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
            case "name":
                HStack(spacing: 4) {
                    if part {
                        Image(systemName: partIcon(JSON.string(r, "part_type"))).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                            .padding(.leading, 14)
                    }
                    TextCell(text: JSON.string(r, "name"), id: id) { set(obj, vol, key, $0) }
                }
            case "extruder":
                let fils = table["filaments"] as? [String] ?? []
                let v = JSON.int(values, key)
                HStack(spacing: 2) {
                    Menu {
                        if part { Button(JSON.string(table, "default", "Default")) { set(obj, vol, key, 0) } }
                        ForEach(Array(fils.enumerated()), id: \.offset) { i, f in Button(f) { set(obj, vol, key, i + 1) } }
                    } label: {
                        Text(v > 0 && v <= fils.count ? fils[v - 1] : (part ? JSON.string(table, "default", "Default") : fils.first ?? "1"))
                            .font(.system(size: d.smallFont)).foregroundStyle(overridden ? .primary : .secondary)
                    }
                    .flowFrame(id)
                    if overridden { resetButton(obj, vol, key, id) }
                }
            default:
                HStack(spacing: 2) {
                    switch JSON.string(c, "type") {
                    case "bool":
                        CheckCell(on: JSON.bool(values, key), id: id, dim: !overridden) { set(obj, vol, key, $0) }
                    case "enum":   // brim_type
                        let types = table["brim_types"] as? [[String: Any]] ?? []
                        let v = JSON.string(values, key)
                        Menu {
                            ForEach(Array(types.enumerated()), id: \.offset) { _, t in
                                Button(JSON.string(t, "label")) { set(obj, vol, key, JSON.string(t, "value")) }
                            }
                        } label: {
                            Text(JSON.string(types.first { JSON.string($0, "value") == v } ?? [:], "label", v))
                                .font(.system(size: d.smallFont)).foregroundStyle(overridden ? .primary : .secondary)
                        }
                        .flowFrame(id)
                    default:
                        let type = JSON.string(c, "type")
                        NumberCell(value: JSON.double(values, key), integer: type == "int", id: id, dim: !overridden) { v in
                            set(obj, vol, key, type == "int" ? Int(v.rounded()) as Any : v as Any)
                        }
                    }
                    if overridden { resetButton(obj, vol, key, id) }
                }
            }
        }
    }

    private func partIcon(_ type: String) -> String {
        switch type {
        case "negative": return "minus.square"
        case "modifier": return "square.dashed"
        default: return "cube"
        }
    }

    private func resetButton(_ obj: Int, _ vol: Int, _ key: String, _ id: String) -> some View {
        Button { reset(obj, vol, key) } label: { Image(systemName: "arrow.uturn.backward").font(.system(size: 12)) }
            .buttonStyle(.pointer).foregroundStyle(.orange)
            .accessibilityLabel("Reset")
            .flowTarget("\(id)-reset") { reset(obj, vol, key) }
    }

    private func set(_ obj: Int, _ vol: Int, _ key: String, _ value: Any) {
        Task {
            var args: [String: Any] = ["obj": obj, "key": key, "value": value]
            if vol >= 0 { args["vol"] = vol }
            if let r = await app.run("table.set", args) { table = r }
            _ = await app.run(Cmd.projectState)   // names, printable and the list's settings marks
            app.itemSettingsRevision &+= 1
        }
    }
    private func reset(_ obj: Int, _ vol: Int, _ key: String) {
        Task {
            var args: [String: Any] = ["obj": obj, "key": key]
            if vol >= 0 { args["vol"] = vol }
            if let r = await app.run("table.reset", args) { table = r }
            _ = await app.run(Cmd.projectState)
            app.itemSettingsRevision &+= 1
        }
    }
    private func resetAll() {
        Task {
            if let r = await app.run("table.reset", ["category": category]) { table = r }
            _ = await app.run(Cmd.projectState)
            app.itemSettingsRevision &+= 1
        }
    }
}

/// A check box cell (the grid's bool renderer).
private struct CheckCell: View {
    let on: Bool
    let id: String
    var dim = false
    let change: (Bool) -> Void
    var body: some View {
        Button { change(!on) } label: {
            Image(systemName: on ? "checkmark.square.fill" : "square").font(.system(size: 18))
                .frame(minWidth: 44, minHeight: 32, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .foregroundStyle(dim ? .secondary : .primary)
        .accessibilityValue(on ? "On" : "Off")
        .flowTarget(id) { change(!on) }
    }
}

/// A text cell: sent on Return or when it loses the focus, only when changed.
private struct TextCell: View {
    let text: String
    let id: String
    let commit: (String) -> Void
    @State private var edited = ""
    @FocusState private var focused: Bool
    var body: some View {
        TextField("", text: $edited)
            .textFieldStyle(.roundedBorder).font(.system(size: 13))
            .focused($focused)
            .onAppear { edited = text }
            .onChange(of: text) { _, t in if !focused { edited = t } }
            .onSubmit(send)
            .onChange(of: focused) { _, f in if !f { send() } }
            .accessibilityIdentifier(id)
            .flowTarget("\(id)-commit") { if let t = ObjectTableFlow.pending.removeValue(forKey: id) { edited = t; send() } }
            .flowFrame(id)
    }
    private func send() {
        let t = edited.trimmingCharacters(in: .whitespaces)
        if t.isEmpty { edited = text } else if t != text { commit(t) }
    }
}

/// A number cell (float, int, percent): the item's own value or the greyed process value.
private struct NumberCell: View {
    let value: Double
    let integer: Bool
    let id: String
    var dim = false
    let commit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool
    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder)
            .keyboardType(.numbersAndPunctuation)
            .multilineTextAlignment(.trailing)
            .font(.system(size: 13).monospacedDigit())
            .foregroundStyle(dim ? .secondary : .primary)
            .focused($focused)
            .onAppear { text = format(value) }
            .onChange(of: value) { _, v in if !focused { text = format(v) } }
            .onSubmit(send)
            .onChange(of: focused) { _, f in if !f { send() } }
            .numberSteps($text, focused: focused, commit: send)
            .accessibilityIdentifier(id)
            .flowFrame(id)
            .flowTarget("\(id)-commit") { if let t = ObjectTableFlow.pending.removeValue(forKey: id) { text = t; send() } }
    }
    private func format(_ v: Double) -> String {
        integer ? String(Int(v.rounded())) : String(format: "%g", (v * 1000).rounded() / 1000)
    }
    private func send() {
        guard let v = Double(text.replacingOccurrences(of: ",", with: ".").replacingOccurrences(of: "%", with: "")) else { text = format(value); return }
        if abs(v - value) > 1e-6 { commit(v) }
    }
}

extension WindowActions {
    /// The object menu's "Edit in Parameter Table" (menu.run → ui object_table): ObjectTableDialog as a sheet.
    func openObjectTable() {
        guard let vc else { return }
        weak var host: UIViewController?
        let h = vc.hosting(ObjectTableView(close: { host?.dismiss(animated: true) }))
        host = h
        h.view.backgroundColor = .systemBackground
        h.modalPresentationStyle = .pageSheet
        h.view.accessibilityIdentifier = "objectTableSheet"
        vc.presentWhenFree(h)
    }
}

/// The flow's way to type into a cell: the text waits here under the cell's id, and the cell's `<id>-commit` flow
/// target takes it and commits it as Return does (UIKit's insertText + Return never reached the SwiftUI field).
enum ObjectTableFlow { static var pending: [String: String] = [:] }

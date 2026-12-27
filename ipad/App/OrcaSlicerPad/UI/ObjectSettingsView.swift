import SwiftUI

/// The item whose own settings are edited: an object, or one of its parts.
struct SettingsTarget: Identifiable, Equatable {
    let obj: Int
    let vol: Int?
    let title: String
    /// T35: a height range's own settings (objconfig.* {obj, range: [min, max]}).
    var range: [Double]? = nil
    var id: String { "\(obj).\(vol ?? -1)" + (range.map { ".\($0)" } ?? "") }
    var args: [String: Any] {
        var a: [String: Any] = ["obj": obj]
        if let vol { a["vol"] = vol }
        if let range { a["range"] = range }
        return a
    }
}

/// One of the item's own keys (objconfig `overrides`).
struct ObjectOverride: Identifiable, Hashable {
    let key: String
    let label: String
    let category: String
    var id: String { key }
}

/// ObjectList's settings item (per-object and per-part settings, the Process panel's Objects mode):
/// the item's own keys grouped by category, each with its value (objconfig.set) and a delete button
/// (objconfig.delete), plus Add settings (objconfig.categories / objconfig.add), as the desktop's
/// object settings and its "Add settings" menu.
struct ObjectSettingsContent: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    let target: SettingsTarget
    @State private var overrides: [ObjectOverride] = []
    @State private var values: [String: String] = [:]
    @State private var enabled: [String: Bool] = [:]
    @State private var enums: [String: [String]] = [:]   // the entries a list offers now (config.get `enums`)
    @State private var adding = false

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(target.title).font(.system(size: d.font, weight: .semibold)).lineLimit(1).truncationMode(.middle).layoutPriority(-1)
                Spacer(minLength: 4)
                Button("Add settings…") { adding = true }.font(.system(size: d.font)).accessibilityIdentifier("objsettings-add")
            }
            if overrides.isEmpty {
                Text("No settings of its own: the process preset applies. Add settings to override it for this \(target.range != nil ? "height range" : target.vol == nil ? "object" : "part").")
                    .font(.system(size: d.smallFont)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(categories, id: \.self) { cat in
                Text(cat.isEmpty ? "Other" : cat).font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary).padding(.top, 4)
                ForEach(overrides.filter { $0.category == cat }) { o in row(o, d).modifier(JumpMark(kind: .print, key: o.key)) }
            }
        }
        // The sidebar's column width, never wider (a wide row pushed the whole sidebar sideways).
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: target.id) { apply(await app.objconfig(Cmd.objconfigGet, target)) }
        .sheet(isPresented: $adding) {
            AddSettingsSheet(target: target) { keys in Task { apply(await app.objconfig(Cmd.objconfigAdd, target, ["keys": keys])) } }
                .environmentObject(app).environmentObject(density)
        }
        .accessibilityIdentifier("objectSettings")
    }

    private var categories: [String] {
        var seen: [String] = []
        for o in overrides where !seen.contains(o.category) { seen.append(o.category) }
        return seen
    }

    private func apply(_ r: [String: Any]?) {
        guard let r else { return }
        overrides = JSON.array(r, "overrides").map {
            ObjectOverride(key: JSON.string($0, "key"), label: JSON.string($0, "label", JSON.string($0, "key")), category: JSON.string($0, "category"))
        }
        values = JSON.dict(r, "values").mapValues { v in (v as? [Any]).map { $0.first.map { "\($0)" } ?? "" } ?? "\(v)" }
        enabled = JSON.dict(r, "enabled").compactMapValues { ($0 as? NSNumber)?.boolValue }
        enums = r["enums"] as? [String: [String]] ?? [:]
    }

    private func set(_ key: String, _ value: String) {
        guard value != values[key] else { return }
        Task { apply(await app.objconfig(Cmd.objconfigSet, target, ["key": key, "value": value])) }
    }

    private func delete(_ key: String) { Task { apply(await app.objconfig(Cmd.objconfigDelete, target, ["keys": [key]])) } }

    private func row(_ o: ObjectOverride, _ d: Density) -> some View {
        let opt = app.settings.schema[o.key]
        let value = values[o.key] ?? ""
        let on = enabled[o.key] ?? true
        return HStack(spacing: 8) {
            Button { delete(o.key) } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.red) }
                .buttonStyle(.pointer).accessibilityLabel("Delete \(o.label)")
                .flowTarget("objsetting-delete-\(o.key)") { delete(o.key) }
            Text(o.label).font(.system(size: d.font)).lineLimit(1)
            Spacer(minLength: 4)
            Group {
                switch opt?.type ?? "string" {
                case "bool", "bools":
                    Toggle("", isOn: Binding(get: { value == "1" || value == "true" }, set: { set(o.key, $0 ? "1" : "0") }))
                        .labelsHidden().tint(Theme.accent)
                case "enum", "enums":
                    let vals = opt?.enumValues ?? [], labels = opt?.enumLabels ?? []
                    Menu {
                        ForEach(opt.map { SettingsStore.choices($0, only: enums[o.key], labels: nil) } ?? [], id: \.value) { c in
                            Button(c.label) { set(o.key, c.value) }
                        }
                    } label: {
                        let i = vals.firstIndex(of: value)
                        Text(i.flatMap { $0 < labels.count ? labels[$0] : nil } ?? value).lineLimit(1)
                    }
                default:
                    CommitField(value: value, id: "objsetting-field-\(o.key)", font: d.font) { set(o.key, $0) }.frame(width: 90)
                    if let side = opt?.sidetext, !side.isEmpty { Text(side).font(.system(size: d.smallFont)).foregroundStyle(.secondary) }
                }
            }
            .disabled(!on).opacity(on ? 1 : 0.45)
        }
        .frame(minHeight: d.row)
        .accessibilityIdentifier("objsetting-\(o.key)")
    }
}

/// The desktop's "Add settings" for an object, a part or a height range: the setting categories
/// (SettingsFactory) and their keys; the ticked keys become the item's own (objconfig.add).
struct AddSettingsSheet: View {
    struct Key: Identifiable, Hashable { let key: String; let label: String; let set: Bool; var id: String { key } }
    struct Category: Identifiable { let name: String; let keys: [Key]; var id: String { name } }
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    let target: SettingsTarget
    let onAdd: ([String]) -> Void
    @State private var categories: [Category] = []
    @State private var picked: Set<String> = []

    var body: some View {
        NavigationStack {
            List {
                ForEach(categories) { c in
                    Section(c.name) {
                        ForEach(c.keys) { k in
                            Button {
                                if picked.contains(k.key) { picked.remove(k.key) } else { picked.insert(k.key) }
                            } label: {
                                HStack {
                                    Image(systemName: k.set || picked.contains(k.key) ? "checkmark.square.fill" : "square")
                                        .foregroundStyle(k.set ? Color.secondary : Theme.accent)
                                    Text(k.label).foregroundStyle(.primary)
                                }
                            }
                            .disabled(k.set)
                            .accessibilityIdentifier("addsetting-\(k.key)")
                        }
                    }
                }
            }
            .navigationTitle("Add settings: \(target.title)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") { onAdd(Array(picked)); dismiss() }.keyboardShortcut(.defaultAction).disabled(picked.isEmpty).accessibilityIdentifier("addsettings-ok")
                }
            }
            .task {
                let r = await app.objconfig(Cmd.objconfigCategories, target)
                categories = JSON.array(r ?? [:], "categories").map { c in
                    Category(name: JSON.string(c, "category"), keys: JSON.array(c, "keys").map {
                        Key(key: JSON.string($0, "key"), label: JSON.string($0, "label", JSON.string($0, "key")), set: JSON.bool($0, "set"))
                    })
                }
            }
        }
    }
}

/// The settings item as its own sheet (the object list's settings row, Edit Process Settings).
struct ObjectSettingsSheet: View {
    @Environment(\.dismiss) private var dismiss
    let target: SettingsTarget
    var body: some View {
        NavigationStack {
            ScrollView { ObjectSettingsContent(target: target).padding(16) }
                .navigationTitle("Object settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("objsettings-done") } }
        }
    }
}

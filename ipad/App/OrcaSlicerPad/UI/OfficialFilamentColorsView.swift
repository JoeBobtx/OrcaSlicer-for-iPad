import SwiftUI

/// T70: 2.5.4's FilamentPickerDialog "Select Filament" for a Bambu filament the catalogue knows: its official colours
/// (`presets.filament_official_colors {slot}`), and "+ More Colors" for any other. OK stores a changed choice.
@MainActor final class OfficialFilamentColors: ObservableObject, Identifiable {
    struct Item: Identifiable {
        let id: Int
        let code, name: String
        let value: FilamentColors
    }

    let slot: Int
    let type: String
    let items: [Item]
    /// The slot's colours when the dialog opened.
    let start: FilamentColors
    @Published var selected: Int?
    /// "+ More Colors" (GetCustomColorSelection): wins over the grid until an official colour is tapped.
    @Published var custom: FilamentColors?

    init(slot: Int, type: String, json: [[String: Any]], current: Int, now: FilamentColors) {
        self.slot = slot
        self.type = type
        start = now
        items = json.enumerated().map { i, c in
            Item(id: i, code: JSON.string(c, "code"), name: JSON.string(c, "name"),
                 value: FilamentColors(c["colors"] as? [String] ?? [], gradient: JSON.string(c, "kind") == "gradient"))
        }
        selected = items.indices.contains(current) ? current : nil
    }

    var value: FilamentColors { custom ?? selected.map { items[$0].value } ?? start }

    /// The preview's label: "Orange (10300)", a colour of the user's own by its hex values.
    var title: String {
        if let custom { return custom.colors.joined(separator: " / ") }
        if let selected { return "\(items[selected].name) (\(items[selected].code))" }
        return start.colors.isEmpty ? "Null Color" : start.colors.count > 1 ? "Multiple Color" : start.colors[0]
    }

    func pick(_ i: Int) { custom = nil; selected = i }
}

struct OfficialFilamentColorsView: View {
    @ObservedObject var m: OfficialFilamentColors
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var actions: WindowActions
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    HStack(spacing: 12) {
                        m.value.swatch
                            .frame(width: 50, height: 50)
                            .clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.primary.opacity(0.25)) }
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(m.title).font(.headline)
                            Text(m.type).font(.subheadline).foregroundStyle(.secondary)
                        }
                    }
                    HStack(spacing: 8) {
                        Text("Official Filament").font(.footnote).foregroundStyle(.secondary)
                        VStack { Divider() }
                    }
                    // 9 swatches a row as on the desktop, each with a finger's worth of room
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(minimum: 34), spacing: 0), count: 9), spacing: 0) {
                        ForEach(m.items) { item in cell(item) }
                    }
                    Button { more() } label: { Label("More Colors", systemImage: "plus").frame(minHeight: 44) }
                        .flowTarget("official-more") { more() }
                }
                .padding(20)
            }
            .navigationTitle("Select Filament")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) { Button("OK") { ok() }.keyboardShortcut(.defaultAction).flowTarget("official-ok") { ok() } }
            }
        }
        .interactiveDismissDisabled()
        .accessibilityIdentifier("official-filament-colors")
    }

    private func cell(_ item: OfficialFilamentColors.Item) -> some View {
        let on = m.custom == nil && m.selected == item.id
        return Button { m.pick(item.id) } label: {
            item.value.swatch
                .frame(width: 30, height: 30)
                .clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay { RoundedRectangle(cornerRadius: 4).stroke(Color.primary.opacity(0.25)) }
                .padding(4)
                .overlay { if on { RoundedRectangle(cornerRadius: 7).stroke(Theme.accent, lineWidth: 2.5) } }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .tip(item.name)
        .accessibilityLabel("\(item.name), \(item.code)")
        .accessibilityAddTraits(on ? .isSelected : [])
        .flowTarget("official-\(item.id)") { m.pick(item.id) }
    }

    private func more() {
        actions.colorPicker(slot: m.slot, now: m.value, always: true) { m.custom = $0 }
    }

    private func ok() {
        dismiss()
        if m.value != m.start { actions.setFilamentColors(app, slot: m.slot, m.value) }
    }
}

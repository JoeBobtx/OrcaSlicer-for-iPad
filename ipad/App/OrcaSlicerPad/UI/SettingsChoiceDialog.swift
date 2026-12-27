import SwiftUI

/// T36: 2.5.1's "Select settings" dialog (ObjectList::get_settings_choice, a wxMultiChoiceDialog) from the core's
/// `settings_choice` spec: the category's keys, the item's own ones ticked. OK answers with the ticked keys.
@MainActor final class SettingsChoiceModel: ObservableObject {
    /// The dialog on screen (for the flow).
    static var shown: SettingsChoiceModel?
    let title: String
    let category: String
    let id: String
    let keys: [(key: String, label: String)]
    @Published var ticked: Set<String>
    /// The item the keys belong to (obj, and vol or range), sent back with the answer.
    private let target: [String: Any]

    init(spec: [String: Any]) {
        title = JSON.string(spec, "title", "Select settings")
        category = JSON.string(spec, "category")
        id = JSON.string(spec, "id")
        let ks = JSON.array(spec, "keys")
        keys = ks.map { (JSON.string($0, "key"), JSON.string($0, "label")) }
        ticked = Set(ks.filter { JSON.bool($0, "set") }.map { JSON.string($0, "key") })
        target = spec.filter { ["obj", "vol", "range"].contains($0.key) }
    }

    func toggle(_ key: String) { if ticked.contains(key) { ticked.remove(key) } else { ticked.insert(key) } }

    /// menu.run's arguments for OK: the item and the ticked keys in the list's order.
    var answer: [String: Any] {
        var a = target
        a["value"] = keys.map(\.key).filter(ticked.contains)
        return a
    }
}

struct SettingsChoiceView: View {
    @ObservedObject var model: SettingsChoiceModel
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(model.title).font(.headline)
            if !model.category.isEmpty { Text(model.category).font(.subheadline).foregroundStyle(Color(uiColor: .secondaryLabel)) }
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.keys, id: \.key) { k in
                        let flip = { model.toggle(k.key) }
                        Button(action: flip) {
                            HStack(spacing: 10) {
                                Image(systemName: model.ticked.contains(k.key) ? "checkmark.square.fill" : "square").font(.title3)
                                    .foregroundStyle(model.ticked.contains(k.key) ? Theme.accent : Color(uiColor: .secondaryLabel))
                                Text(k.label).foregroundStyle(Color(uiColor: .label))
                                Spacer()
                            }
                            .frame(minHeight: 40).contentShape(Rectangle())
                        }
                        .buttonStyle(.pointer)
                        .flowTarget("settings-choice-\(k.key)", flip)
                    }
                }
            }
            HStack {
                Spacer()
                let cancel = { answer(false) }, ok = { answer(true) }
                Button("Cancel", action: cancel).keyboardShortcut(.cancelAction).flowTarget("settings-choice-cancel", cancel)
                Button("OK", action: ok).keyboardShortcut(.defaultAction).buttonStyle(.borderedProminent).tint(Theme.accent).flowTarget("settings-choice-ok", ok)
            }
        }
        .padding(20)
    }
}

import SwiftUI

/// T29: 2.5.1 PrimitiveSizeDialog (GUI_ObjectList.cpp 2513-2612) from `object.shape_size`: one mm field per
/// `fields[i]` (starting from `text`), "Uniform scale" when `uniform` (editing one field scales the others by its
/// ratio), "Save these settings as default" and "Don't show again". OK answers {size, save_as_default,
/// dont_show_again}; Cancel (or a swipe away) answers nil and nothing is added.
final class PrimitiveSizeModel: ObservableObject {
    @Published var texts: [String]
    @Published var uniform: Bool
    @Published var saveDefault = false
    @Published var dontShow = false
    @Published var problem = ""
    private var last: [Double]
    let reply: [String: Any]
    private var answer: (([String: Any]?) -> Void)?
    /// The open dialog, for the scripted flow.
    static weak var current: PrimitiveSizeModel?

    init(_ reply: [String: Any], answer: @escaping ([String: Any]?) -> Void) {
        self.reply = reply
        let fields = JSON.array(reply, "fields")
        texts = fields.map { JSON.string($0, "text") }
        last = fields.map { JSON.double($0, "value") }
        uniform = JSON.bool(reply, "uniform")
        self.answer = answer
        Self.current = self
    }
    var texts2: [String: String] { (reply["texts"] as? [String: String]) ?? [:] }

    /// A field's new text; with Uniform scale on, the others follow by the edited one's ratio.
    func edit(_ i: Int, _ t: String) {
        texts[i] = t
        guard let v = Double(t), v > 0 else { return }
        if uniform && JSON.bool(reply, "uniform"), last[i] > 0 {
            let k = v / last[i]
            for j in texts.indices where j != i { last[j] *= k; texts[j] = Self.format(last[j]) }
        }
        last[i] = v
    }
    static func format(_ v: Double) -> String {
        var s = String(format: "%.2f", v)
        while s.contains(".") && (s.hasSuffix("0") || s.hasSuffix(".")) { s.removeLast() }
        return s
    }
    func ok() {
        let vals = texts.map { Double($0) }
        guard vals.allSatisfy({ ($0 ?? 0) > 0 }) else {
            problem = texts2[vals.contains(nil) ? "invalid" : "not_positive"] ?? "Invalid value"; return
        }
        finish(["size": vals.map { $0! }, "save_as_default": saveDefault, "dont_show_again": dontShow])
    }
    func finish(_ a: [String: Any]?) { let f = answer; answer = nil; f?(a) }
}

struct PrimitiveSizeSheet: View {
    @ObservedObject var m: PrimitiveSizeModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let t = m.texts2, fields = JSON.array(m.reply, "fields"), unit = JSON.string(m.reply, "unit", "mm")
        NavigationStack {
            Form {
                Section {
                    ForEach(fields.indices, id: \.self) { i in
                        LabeledContent(JSON.string(fields[i], "label")) {
                            HStack {
                                TextField("", text: Binding(get: { m.texts[i] }, set: { m.edit(i, $0) }))
                                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                                    .numberSteps(Binding(get: { m.texts[i] }, set: { m.edit(i, $0) }), by: .fixed(1), min: 0)
                                    .frame(maxWidth: 120)
                                Text(unit).foregroundStyle(.secondary)
                            }
                        }
                        .flowFrame("shape-field-\(i)")
                    }
                    if JSON.bool(m.reply, "uniform") {
                        Toggle(t["uniform"] ?? "Uniform scale", isOn: $m.uniform).tip(t["uniform_tooltip"] ?? "")
                    }
                } footer: { if !m.problem.isEmpty { Text(m.problem).foregroundStyle(.red) } }
                Section {
                    Toggle(t["save_as_default"] ?? "Save these settings as default", isOn: $m.saveDefault)
                        .tip(t["save_as_default_tooltip"] ?? "")
                    Toggle(t["dont_show_again"] ?? "Don't show again", isOn: $m.dontShow)
                        .tip(t["dont_show_again_tooltip"] ?? "")
                        .flowTarget("shape-dont-show") { m.dontShow.toggle() }
                }
            }
            .navigationTitle(JSON.string(m.reply, "title"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { m.finish(nil); dismiss() }.keyboardShortcut(.cancelAction).flowTarget("shape-cancel") { m.finish(nil); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { okTapped() }.keyboardShortcut(.defaultAction).flowTarget("shape-ok") { okTapped() }
                }
            }
        }
        .onDisappear { m.finish(nil) }
    }
    private func okTapped() { m.ok(); if m.problem.isEmpty { dismiss() } }
}

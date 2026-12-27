import SwiftUI

/// T38: MixedFilamentDialog (desktop 2.5.1) for the core's `mixed_filament` question (Filaments.cpp
/// MixedFilamentDialog::ShowModal): the materials (2 or 3 physical slots, each listed once), their ratio, the gradient
/// effect (2 materials only: direction, per-part) and the type check that keeps OK disabled. The answer is
/// `{ok: true, components, ratios, gradient, direction, per_part, curve}`; Cancel answers `{}` and adds nothing.
/// The colours (effect preview, triangle fill, curve ramp, recommendations) come from the core's pure commands
/// (mixed.blend, mixed.lerp, mixed.curve, mixed.triangle). T68: the triangle for 3 materials, the gradient curve
/// editor and the recommendations are in MixedFilamentEditors.swift.
@MainActor final class MixedFilamentModel: ObservableObject {
    static let maxComponents = 3       // MixedFilamentDialog::MAX_COMPONENTS
    static let minRatio = 10           // MIN_COMPONENT_RATIO

    let title: String
    let colors: [String], names: [String], types: [String]
    @Published private(set) var components: [Int]   // 1-based physical slots, 0: not selected
    @Published private(set) var ratios: [Int]       // percent, sum 100
    @Published private(set) var gradient: Bool
    @Published private(set) var direction: Int      // 0: A → B, 1: B → A
    @Published var perPart: Bool
    /// The gradient curve: material 1's share (0.1...0.9) over the model's height (0...1); empty: the straight default.
    @Published private(set) var points: [CurvePoint]
    /// The curve the editor works on: 0 = material 1's, 1 = material 2's (the same points, mirrored).
    @Published var selectedCurve = 0
    let pure: (String, [String: Any]) -> Any?
    var recommendationCache: [Int: [Recommendation]] = [:]
    var curve: [[Any]] { points.map(\.json) }

    init(question q: [String: Any], pure: @escaping (String, [String: Any]) -> Any?) {
        func strings(_ k: String) -> [String] { (q[k] as? [Any] ?? []).map { "\($0)" } }
        func ints(_ k: String) -> [Int] { (q[k] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue } }
        title = JSON.string(q, "title", "Mixed Filament")
        colors = strings("colors"); names = strings("names"); types = strings("types")
        var c = ints("components"), r = ints("ratios")
        // A new slot, or an edit with fewer than 2 components: materials 1 and 2 at 50/50.
        if c.count < 2 { c = [1, 2]; r = [50, 50] }
        if r.count != c.count { r = Self.even(c.count) }
        components = c; ratios = r
        let g = JSON.bool(q, "gradient") && c.count == 2
        gradient = g
        direction = JSON.int(q, "direction")
        perPart = JSON.bool(q, "per_part") && g
        points = (q["curve"] as? [Any] ?? []).compactMap { ($0 as? [Any]).flatMap(CurvePoint.init(json:)) }
        self.pure = pure
    }

    static func even(_ n: Int) -> [Int] {
        guard n > 0 else { return [] }
        var r = Array(repeating: 100 / n, count: n)
        r[n - 1] += 100 - (100 / n) * n
        return r
    }

    var physicalCount: Int { colors.count }
    func color(_ slot: Int) -> String { slot >= 1 && slot <= colors.count ? colors[slot - 1] : "#D9D9D9" }
    func label(_ slot: Int) -> String {
        guard slot >= 1 && slot <= names.count else { return "-- Select --" }
        let t = slot <= types.count ? types[slot - 1] : ""
        return "\(slot): \(names[slot - 1])" + (t.isEmpty ? "" : " (\(t))")
    }

    /// A material's combo: every slot the other components don't use.
    func choices(_ i: Int) -> [Int] {
        let used = Set(components.enumerated().filter { $0.offset != i }.map(\.element))
        return (1...max(1, physicalCount)).filter { !used.contains($0) && $0 <= physicalCount }
    }
    /// Slots of another type than the first chosen one are dimmed.
    func dimmed(_ slot: Int) -> Bool {
        guard let first = components.first(where: { $0 >= 1 && $0 <= types.count }), slot <= types.count else { return false }
        return types[slot - 1] != types[first - 1]
    }
    func setComponent(_ i: Int, _ slot: Int) { if i < components.count { components[i] = slot } }

    var canAdd: Bool { components.count < Self.maxComponents && physicalCount > components.count }
    var addTooltip: String { components.count >= Self.maxComponents ? "Maximum 3 materials for mixing" : "Maximum number of components reached" }
    func addMaterial() {
        guard canAdd, let slot = (1...physicalCount).first(where: { !components.contains($0) }) else { return }
        components.append(slot)
        ratios = Self.even(components.count)
        if components.count > 2 { gradient = false; perPart = false }
    }
    var canRemove: Bool { components.count == 3 }
    func removeMaterial() {
        guard canRemove else { return }
        components = Array(components.prefix(2)); ratios = [50, 50]
    }

    /// MixedFilamentDialog::apply_manual_ratio.
    func setRatio(_ idx: Int, _ v: Int) {
        let n = components.count
        guard idx < n else { return }
        var r = ratios.count == n ? ratios : Self.even(n)
        let value = min(max(v, Self.minRatio), max(Self.minRatio, 100 - (n - 1) * Self.minRatio))
        if n == 2 {
            r[idx] = value; r[1 - idx] = 100 - value
            r[0] = min(max(r[0], Self.minRatio), 100 - Self.minRatio); r[1] = 100 - r[0]
        } else if n >= 3 {
            r[idx] = value
            let remaining = 100 - value
            let others = (0..<n).filter { $0 != idx }
            let sum = others.reduce(0) { $0 + r[$1] }
            if sum > 0 {
                var assigned = 0
                for k in others {
                    let nv = max(Int(Double(remaining) * Double(r[k]) / Double(sum) + 0.5), Self.minRatio)
                    r[k] = nv; assigned += nv
                }
                while assigned != remaining {
                    if assigned > remaining {
                        guard let pick = others.filter({ r[$0] > Self.minRatio }).max(by: { r[$0] < r[$1] }) else { break }
                        r[pick] -= 1; assigned -= 1
                    } else {
                        let pick = others.dropFirst().reduce(others[0]) { r[$1] > r[$0] ? $1 : $0 }
                        r[pick] += 1; assigned += 1
                    }
                }
            } else {
                let base = remaining / others.count
                for k in others { r[k] = base }
                r[others.last!] += remaining - base * others.count
            }
        }
        ratios = r
    }

    var gradientAllowed: Bool { components.count == 2 }
    func setGradient(_ on: Bool) {
        gradient = on && gradientAllowed
        if !gradient { perPart = false }
    }
    /// A direction change mirrors the curve (y -> 1 - y, the tangents' signs flip).
    func setDirection(_ d: Int) {
        guard d != direction else { return }
        direction = d
        points = points.map { CurvePoint(x: $0.x, y: 1 - $0.y, mIn: $0.mIn.map { -$0 }, mOut: $0.mOut.map { -$0 }) }
    }
    func setPoints(_ p: [CurvePoint]) { points = p }
    /// Whole answers from the triangle and the recommendations (the caller keeps the sum at 100).
    func setMix(_ c: [Int], _ r: [Int]) {
        guard c.count == r.count else { return }
        components = c; ratios = r
        if c.count > 2 { gradient = false; perPart = false }
    }

    /// MixedFilamentDialog::update_ok_button_state: the type mismatch message, empty when the types agree.
    var mismatch: String? {
        guard !types.isEmpty, components.count >= 2 else { return nil }
        var groups: [(String, [Int])] = []
        for c in components where c >= 1 && c <= types.count {
            if let i = groups.firstIndex(where: { $0.0 == types[c - 1] }) { groups[i].1.append(c) } else { groups.append((types[c - 1], [c])) }
        }
        guard groups.count > 1 else { return nil }
        let parts = groups.sorted { $0.0 < $1.0 }.map { "Slot \($0.1.map(String.init).joined(separator: ", ")) (\($0.0))" }.joined(separator: "; ")
        return "Different filament types cannot be mixed: \(parts). Please select the same filament type."
    }
    var unselected: Bool { components.contains(0) }
    var canConfirm: Bool { mismatch == nil && !unselected }
    var okTooltip: String { unselected ? "Please select a filament for all components" : mismatch != nil ? "Cannot mix different filament types" : "" }

    /// The effect preview: the blend (mixed.blend), or the gradient's ramp along its curve, bottom first (mixed.curve).
    var previewColors: [String] {
        let cols = components.map(color)
        if gradient, cols.count == 2 {
            let ramp = curveSamples(32, colours: true).ramp
            return ramp.count > 1 ? ramp : direction == 0 ? cols : cols.reversed()
        }
        let blend = pure("mixed.blend", ["colors": cols, "weights": ratios.map { Double($0) / 100 }]) as? String
        return [blend ?? cols.first ?? "#888888"]
    }

    var answer: [String: Any] {
        ["ok": true, "components": components, "ratios": ratios, "gradient": gradient, "direction": direction,
         "per_part": perPart, "curve": curve]
    }
}

struct MixedFilamentView: View {
    @ObservedObject var model: MixedFilamentModel
    let done: ([String: Any]) -> Void
    /// The material whose percentage is being typed (a tap on it, the desktop's start_ratio_editor).
    @State private var typing: Int?
    @State private var typed = ""

    private func percent(_ i: Int) -> some View {
        Button { typed = "\(model.ratios[i])"; typing = i } label: { Text("\(model.ratios[i])%").monospacedDigit().lineLimit(1).fixedSize() }
            .buttonStyle(.borderless)
            .accessibilityLabel("Filament \(i + 1)").accessibilityValue("\(model.ratios[i])%")
            .accessibilityAdjustableAction { model.setRatio(i, model.ratios[i] + ($0 == .increment ? 1 : -1)) }
            .flowTarget("mixed-percent-\(i)") { typed = "\(model.ratios[i])"; typing = i }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Effect Preview") {
                    let cols = model.previewColors.map { Theme.color(hex: $0) }
                    RoundedRectangle(cornerRadius: 6)
                        .fill(cols.count > 1 ? AnyShapeStyle(LinearGradient(colors: cols, startPoint: .bottom, endPoint: .top)) : AnyShapeStyle(cols[0]))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.black.opacity(0.2)))
                        .frame(height: 44)
                        .accessibilityIdentifier("mixed-preview")
                }
                Section("Select Mixed Materials") {
                    ForEach(Array(model.components.enumerated()), id: \.offset) { i, slot in
                        HStack(spacing: 10) {
                            RoundedRectangle(cornerRadius: 4).fill(Theme.color(hex: model.color(slot)))
                                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.black.opacity(0.2))).frame(width: 22, height: 22)
                            Text("Filament \(i + 1)")
                            Spacer()
                            Menu {
                                ForEach(model.choices(i), id: \.self) { s in
                                    Button { model.setComponent(i, s) } label: {
                                        Text(model.label(s)).foregroundStyle(model.dimmed(s) ? .secondary : .primary)
                                    }
                                }
                            } label: { Text(model.label(slot)).lineLimit(1) }
                            .accessibilityIdentifier("mixed-material-\(i)")
                        }
                    }
                    HStack {
                        Button("+ Add Material") { model.addMaterial() }
                            .disabled(!model.canAdd).tip(model.canAdd ? "" : model.addTooltip)
                            .accessibilityIdentifier("mixed-add-material")
                        Spacer()
                        if model.canRemove {
                            Button("- Delete Material", role: .destructive) { model.removeMaterial() }
                                .tip("Remove the third material").accessibilityIdentifier("mixed-remove-material")
                        }
                    }
                    .buttonStyle(.borderless)
                }
                if !model.gradient {
                    Section("Ratio") {
                        if model.components.count == 2 {
                            HStack {
                                percent(0).frame(width: 48)
                                Slider(value: Binding(get: { Double(model.ratios[0]) }, set: { model.setRatio(0, Int($0.rounded())) }),
                                       in: Double(MixedFilamentModel.minRatio)...Double(100 - MixedFilamentModel.minRatio), step: 1)
                                    .accessibilityIdentifier("mixed-ratio-0")
                                percent(1).frame(width: 48)
                            }
                        } else {
                            VStack(spacing: 4) {
                                percent(0)
                                MixTriangle(model: model).frame(width: MixTrianglePad.size.width, height: MixTrianglePad.size.height)
                                HStack { percent(1); Spacer(); percent(2) }.frame(width: MixTrianglePad.size.width + 24)
                            }
                            .frame(maxWidth: .infinity)
                        }
                    }
                }
                if model.gradientAllowed {
                    Section("Gradient Effect") {
                        Toggle("Gradient Effect", isOn: Binding(get: { model.gradient }, set: { model.setGradient($0) }))
                            .accessibilityIdentifier("mixed-gradient")
                        if model.gradient {
                            Picker("Direction", selection: Binding(get: { model.direction }, set: { model.setDirection($0) })) {
                                Text("\(model.components[0]) → \(model.components[1])").tag(0)
                                Text("\(model.components[1]) → \(model.components[0])").tag(1)
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                GradientCurve(model: model).frame(height: GradientCurvePad.height)
                                Text("Touch a line to add a point and drag it. Hold a point to delete it.")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Toggle("Enable per-part gradient effect", isOn: $model.perPart)
                        }
                    }
                }
                MixRecommendations(model: model)
                if let m = model.mismatch {
                    Section { Text(m).foregroundStyle(.red).font(.callout).accessibilityIdentifier("mixed-mismatch") }
                }
            }
            .alert("Ratio", isPresented: Binding(get: { typing != nil }, set: { if !$0 { typing = nil } }), presenting: typing) { i in
                TextField("%", text: $typed).keyboardType(.numberPad).accessibilityIdentifier("mixed-percent-field")
                Button("Cancel", role: .cancel) {}
                Button("OK") { if let v = Int(typed.filter(\.isNumber)) { model.setRatio(i, v) } }
            } message: { i in Text(model.label(model.components[i])) }
            .navigationTitle(model.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done([:]) }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("OK") { done(model.answer) }.keyboardShortcut(.defaultAction).disabled(!model.canConfirm).tip(model.okTooltip)
                        .accessibilityIdentifier("mixed-ok")
                }
            }
        }
    }
}

import SwiftUI

/// T38: "Flushing volumes" (the sidebar's button on a SEMM/BBL printer with 2+ filaments). 2.5.1 opens WipingDialog, a
/// web page (resources/web/flush/WipingDialog.html); iOS has no web dialog host, so this sheet draws the page natively
/// from the same data: `flushing.init` gives the table (colours, per-extruder raw matrices, the calculated defaults,
/// multipliers, volume limits) and the page's texts; a cell shows round(raw x multiplier) limited to 0...max, and an edit
/// stores round(shown / multiplier); red when outside the extruder's min...max, orange when it differs from the
/// calculated value; "Re-calculate" = `flushing.update {extruder_id}`; OK = `flushing.store`, Cancel = `flushing.close`.
@MainActor
final class FlushingModel: ObservableObject {
    @Published var loaded = false
    @Published var colors: [String] = []
    @Published var extruders = 1
    @Published var raw: [[Double]] = []
    @Published var defaults: [[Double]] = []
    @Published var multipliers: [Double] = []
    @Published var minVolumes: [Double] = []
    @Published var maxVolumes: [Double] = []
    @Published var minMultiplier = 0.0
    @Published var maxMultiplier = 3.0
    @Published var extruder = 0
    @Published var text: [String: Any] = [:]
    var n: Int { colors.count }

    func load(_ r: [String: Any]?) {
        let t = JSON.dict(r, "table")
        colors = (t["filament_colors"] as? [String]) ?? []
        extruders = max(1, JSON.int(t, "extruder_num", 1))
        func matrices(_ k: String) -> [[Double]] { (t[k] as? [[Any]])?.map { $0.map { ($0 as? NSNumber)?.doubleValue ?? 0 } } ?? [] }
        func doubles(_ k: String) -> [Double] { ((t[k] as? [Any]) ?? []).map { ($0 as? NSNumber)?.doubleValue ?? 0 } }
        raw = matrices("flush_volume_matrixs")
        defaults = matrices("default_matrixs")
        multipliers = doubles("flush_multiplier")
        minVolumes = doubles("min_flush_volumes")
        maxVolumes = doubles("max_flush_volumes")
        minMultiplier = JSON.double(t, "min_flush_multiplier", 0)
        maxMultiplier = JSON.double(t, "max_flush_multiplier", 3)
        text = JSON.dict(r, "text")
        extruder = 0
        loaded = !colors.isEmpty && !raw.isEmpty
    }

    func multiplier(_ e: Int) -> Double { e < multipliers.count ? multipliers[e] : 1 }
    func maxVolume(_ e: Int) -> Double { e < maxVolumes.count ? maxVolumes[e] : 900 }
    func minVolume(_ e: Int) -> Double { e < minVolumes.count ? minVolumes[e] : 0 }

    /// rawToDislay + limitDisplayVal.
    func display(_ i: Int, _ j: Int) -> Int {
        guard i != j, extruder < raw.count, n * i + j < raw[extruder].count else { return 0 }
        let v = (raw[extruder][n * i + j] * multiplier(extruder)).rounded()
        return Int(min(max(v, 0), maxVolume(extruder)))
    }

    func defaultDisplay(_ i: Int, _ j: Int) -> Int {
        guard extruder < defaults.count, n * i + j < defaults[extruder].count else { return 0 }
        return Int((defaults[extruder][n * i + j] * multiplier(extruder)).rounded())
    }

    /// onCellInput: the shown value limited, stored as round(shown / multiplier).
    func set(_ i: Int, _ j: Int, _ shown: Int) {
        guard i != j, extruder < raw.count, n * i + j < raw[extruder].count else { return }
        let v = min(max(Double(shown), 0), maxVolume(extruder)), m = multiplier(extruder)
        raw[extruder][n * i + j] = m == 0 ? 0 : (v / m).rounded()
    }

    /// onMultiplierChange: clamped to min...max (not a number: 1).
    func setMultiplier(_ v: Double) {
        guard extruder < multipliers.count else { return }
        multipliers[extruder] = v.isNaN ? 1 : min(max(v, minMultiplier), maxMultiplier)
    }

    enum Tone { case normal, changed, outOfRange }
    func tone(_ i: Int, _ j: Int) -> Tone {
        let v = Double(display(i, j))
        if v < minVolume(extruder) || v > maxVolume(extruder) { return .outOfRange }
        return display(i, j) != defaultDisplay(i, j) ? .changed : .normal
    }
    var hasException: Bool {
        (0..<n).contains { i in (0..<n).contains { j in i != j && tone(i, j) == .outOfRange } }
    }

    /// updateTable: "Re-calculate"'s matrix for the extruder (diagonal 0).
    func apply(_ matrix: [Double], extruder e: Int) {
        guard e < raw.count, matrix.count == raw[e].count else { return }
        raw[e] = matrix
        for i in 0..<n { raw[e][n * i + i] = 0 }
    }

    func string(_ k: String, _ fallback: String) -> String { JSON.string(text, k, fallback) }
    /// updateVolumeRange: "[min, 900]" ("Typical" guidance, unlinked from the upper bound).
    var volumeRange: String {
        string("volume_range_panel", "Suggestion: Flushing Volume in range [0, 700]")
            .replacingOccurrences(of: #"\[.*\]"#, with: "[\(Int(minVolume(extruder))), 900]", options: .regularExpression)
    }
    var multiplierRange: String {
        let f = { (v: Double) in v == v.rounded() ? String(Int(v)) : String(format: "%g", v) }
        return string("multiplier_range_panel", "The multiplier should be in range [0.00, 3.00].")
            .replacingOccurrences(of: #"\[.*\]"#, with: "[\(f(minMultiplier)), \(f(maxMultiplier))]", options: .regularExpression)
    }
}

struct FlushingVolumesView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @Environment(\.dismiss) private var dismiss
    @StateObject private var m = FlushingModel()
    @State private var stored = false
    @State private var multiplierText = ""
    /// The open sheet's model, for the scripted flow.
    @MainActor static weak var open: FlushingModel?

    var body: some View {
        let d = density.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if m.loaded { content(d) } else { ProgressView().frame(maxWidth: .infinity) }
                }
                .padding(16)
            }
            .navigationTitle("Flushing volumes for filament change")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(m.string("cancel_btn_label", "Cancel")) { cancel() }.keyboardShortcut(.cancelAction).flowTarget("flush-cancel") { cancel() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(m.string("ok_btn_label", "OK")) { Task { await store() } }.keyboardShortcut(.defaultAction)
                        .disabled(!m.loaded)
                        .flowTarget("flush-ok") { Task { await store() } }
                }
            }
        }
        .accessibilityIdentifier("flushingVolumes")
        .task {
            FlushingVolumesView.open = m
            m.load(await app.run("flushing.init"))
            multiplierText = format(m.multiplier(0))
        }
        .onDisappear {
            // Swiped down or Cancel: the page's quit.
            if !stored { Task { [app] in _ = await app.run("flushing.close") } }
        }
    }

    /// getLuminance: (0.299 r + 0.587 g + 0.114 b) / 255.
    static func luminance(_ hex: String) -> Double {
        let h = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        guard h.count >= 6, let v = UInt32(h.prefix(6), radix: 16) else { return 1 }
        return (0.299 * Double(v >> 16 & 0xFF) + 0.587 * Double(v >> 8 & 0xFF) + 0.114 * Double(v & 0xFF)) / 255
    }

    private func format(_ v: Double) -> String { String(format: "%.2f", v) }

    private func cancel() {
        dismiss()
    }

    private func store() async {
        let r = await app.run("flushing.store", ["raw_matrix": m.raw, "flush_multiplier": m.multipliers, "number_of_extruders": m.extruders])
        if r != nil { stored = true; app.schedulePlateCheck(); dismiss() }
    }

    @ViewBuilder private func content(_ d: Density) -> some View {
        Text(m.string("auto_flush_tip", "")).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        HStack(spacing: 12) {
            Button(m.string("calc_btn_panel", "Re-calculate")) { Task { await recalc() } }
                .buttonStyle(.borderedProminent).tint(Theme.accent)
                .flowTarget("flush-recalc") { Task { await recalc() } }
            if m.extruders > 1 {
                Picker("", selection: Binding(get: { m.extruder }, set: { m.extruder = $0; multiplierText = format(m.multiplier($0)) })) {
                    Text(m.string("extruder_label_0", "Left Nozzle")).tag(0)
                    Text(m.string("extruder_label_1", "Right Nozzle")).tag(1)
                }
                .pickerStyle(.segmented).labelsHidden().frame(maxWidth: 260)
                .accessibilityIdentifier("flush-extruder")
            }
        }
        table(d)
        Text(m.string("volume_desp_panel", "Flushing volume (mm³) for each filament pair.")).font(.system(size: d.smallFont))
        Text(m.volumeRange).font(.system(size: d.smallFont)).foregroundStyle(m.hasException ? Color.red : Color.primary)
            .accessibilityIdentifier("flush-range")
        HStack(spacing: 8) {
            Text(m.string("multiplier_label", "Multiplier")).font(.system(size: d.smallFont))
            TextField("", text: $multiplierText)
                .keyboardType(.decimalPad).textFieldStyle(.roundedBorder).frame(width: 80)
                .foregroundStyle(m.multiplier(m.extruder) != 1 ? Color.orange : Color.primary)
                .onSubmit { commitMultiplier() }
                .numberSteps($multiplierText, by: .fixed(0.05), min: 0) { commitMultiplier() }
                .onChange(of: multiplierText) { _, _ in commitMultiplier(reformat: false) }
                .accessibilityIdentifier("flush-multiplier")
        }
        Text(m.multiplierRange).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
    }

    private func commitMultiplier(reformat: Bool = true) {
        guard let v = Double(multiplierText.replacingOccurrences(of: ",", with: ".")) else { return }
        m.setMultiplier(v)
        if reformat || v != m.multiplier(m.extruder) { multiplierText = format(m.multiplier(m.extruder)) }
    }

    private func recalc() async {
        let e = m.extruder
        let r = await app.run("flushing.update", ["extruder_id": e])
        let matrix = ((r?["matrix"] as? [Any]) ?? []).map { ($0 as? NSNumber)?.doubleValue ?? 0 }
        m.apply(matrix, extruder: JSON.int(r, "extruder_id", e))
    }

    /// buildTable: "from/to", then a numbered colour chip per filament along the top and down the side.
    private func table(_ d: Density) -> some View {
        let cell: CGFloat = max(52, d.row + 18)
        return ScrollView(.horizontal) {
            Grid(horizontalSpacing: 4, verticalSpacing: 4) {
                GridRow {
                    Text("from/to").font(.system(size: 12)).frame(width: 44)
                    ForEach(0..<m.n, id: \.self) { j in chip(j, d).frame(width: cell) }
                }
                ForEach(0..<m.n, id: \.self) { i in
                    GridRow {
                        chip(i, d).frame(width: 44)
                        ForEach(0..<m.n, id: \.self) { j in FlushCell(m: m, i: i, j: j).frame(width: cell, height: d.row) }
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .accessibilityIdentifier("flush-table")
    }

    private func chip(_ i: Int, _ d: Density) -> some View {
        let hex = i < m.colors.count ? m.colors[i] : "#FFFFFF"
        let light = FlushingVolumesView.luminance(hex) > 0.5
        return Text("\(i + 1)").font(.system(size: 10, weight: .semibold))
            .foregroundStyle(light ? Color.black : Color.white)
            .frame(width: 24, height: 24)
            .background(Circle().fill(Theme.color(hex: hex)))
            .overlay(Circle().stroke(Color.black.opacity(0.2)))
    }
}

/// One table cell: a number field (the diagonal read-only 0), its colour the page's warning tone.
private struct FlushCell: View {
    @ObservedObject var m: FlushingModel
    let i: Int, j: Int
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let shown = m.display(i, j)
        TextField("", text: $text)
            .keyboardType(.numberPad).multilineTextAlignment(.center)
            .textFieldStyle(.roundedBorder).font(.system(size: 13).monospacedDigit())
            .foregroundStyle(color)
            .disabled(i == j)
            .focused($focused)
            .numberSteps($text, by: .fixed(1), min: 0, focused: focused, enabled: i != j)
            .onAppear { text = "\(shown)" }
            .onChange(of: shown) { _, v in if !focused || Int(text) != v { text = "\(v)" } }
            .onChange(of: text) { _, t in
                guard i != j, let v = Int(t.filter(\.isNumber)) else { return }
                m.set(i, j, v)
                let limited = m.display(i, j)
                if limited != v, Double(v) > m.maxVolume(m.extruder) { text = "\(limited)" }
            }
            .onChange(of: focused) { _, f in if !f { text = "\(m.display(i, j))" } }
            .accessibilityIdentifier("flush-cell-\(i)-\(j)")
    }

    private var color: Color {
        guard i != j else { return .secondary }
        switch m.tone(i, j) {
        case .outOfRange: return .red
        case .changed: return .orange
        case .normal: return .primary
        }
    }
}

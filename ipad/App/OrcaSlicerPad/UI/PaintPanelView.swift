import SwiftUI
import UIKit

// Round 6 T11: the painting gizmos' panel (support, seam, colour, fuzzy skin), as the desktop's
// GLGizmoFdmSupports / GLGizmoSeam / GLGizmoMmuSegmentation / GLGizmoFuzzySkin render_input_window
// (OrcaSlicer 2.5.1), laid out after the Android client's prepare/PaintPanel.kt
// (LucasCoraca/orcaslicer-android, AGPL-3.0). State and edits go through the core's paint.state / paint.set.

/// The open painter's settings, shared by the panel and the Pencil's tap and squeeze (InputRouter).
@MainActor final class PaintModel: ObservableObject {
    static let shared = PaintModel()
    @Published var state: [String: Any] = [:]
    /// The mode before the Pencil switched to Erase, for "switch previous".
    private var previousMode = 0
    /// paint.set replies arrive out of order while a slider drags: only the newest one is shown.
    private var sent = 0, shown = 0

    var kind: String { JSON.string(state, "kind") }
    var mode: Int { JSON.int(state, "mode") }

    func load(_ app: AppModel) async {
        if let r = await app.run("paint.state") { state = r }
    }

    func set(_ app: AppModel, _ values: [String: Any]) {
        for (k, v) in values { state[k] = v }   // shown at once; the reply has the core's clamped values
        sent += 1
        let n = sent
        Task {
            guard let r = await app.run("paint.set", values) else { return }
            if n > shown { shown = n; state = r }
            app.redraw.send()
        }
    }

    func eraseAll(_ app: AppModel) { command(app, "paint.erase_all") }
    func gapFill(_ app: AppModel) { command(app, "paint.gap_fill") }

    private func command(_ app: AppModel, _ cmd: String) {
        Task {
            if let r = await app.run(cmd) { state = r }
            app.redraw.send()
        }
    }

    /// The Pencil's double tap or squeeze while a painter is open (UIPencilInteraction's preferred actions):
    /// "switch eraser" and the palette toggle Erase, "switch previous" goes back to the mode before it.
    func pencil(_ app: AppModel, action: UIPencilPreferredAction) {
        guard !kind.isEmpty else { return }
        switch action {
        case .ignore: return
        case .switchPrevious:
            let back = previousMode
            previousMode = mode
            set(app, ["mode": back])
        default:
            if action == .runSystemShortcut { return }   // the system's, not the app's
            if mode == 2 { set(app, ["mode": previousMode]) } else { previousMode = mode; set(app, ["mode": 2]) }
        }
    }
}

struct PaintPanelView: View {
    /// The gizmo names CanvasToolbar opens (gizmo.set).
    static let gizmos: Set<String> = ["Support painting", "Seam painting", "Color painting", "Fuzzy skin painting"]
    let gizmo: String
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject private var paint = PaintModel.shared
    @ObservedObject private var pencil = PencilModel.shared

    private var s: [String: Any] { paint.state }
    private var kind: String { paint.kind }
    private var tool: String { JSON.string(s, "tool", "circle") }

    /// GLGizmoPainterBase's tool types per gizmo (2.5.1).
    private var tools: [(id: String, icon: String, label: String)] {
        let all: [String: (String, String)] = [
            "circle": ("circle_paint", "Circle"), "sphere": ("toolbar_modifier_sphere", "Sphere"),
            "pointer": ("triangle_paint", "Triangles"), "height_range": ("height_range", "Height range"),
            "fill": ("fill_paint", "Fill"), "gap_fill": ("gap_fill", "Gap fill"), "smart_fill": ("fill_paint", "Smart fill")]
        let ids: [String] = switch kind {
        case "support": ["circle", "sphere", "fill", "gap_fill"]
        case "seam": ["circle", "sphere"]
        case "mmu": ["circle", "sphere", "pointer", "height_range", "fill", "gap_fill"]
        case "fuzzy": ["circle", "sphere", "pointer", "smart_fill"]
        default: []
        }
        return ids.compactMap { id in all[id].map { (id, $0.0, $0.1) } }
    }

    private var modes: [(Int, String)] {
        switch kind {
        case "support": [(0, "Enforce supports"), (1, "Block supports"), (2, "Erase")]
        case "seam": [(0, "Enforce seam"), (1, "Block seam"), (2, "Erase")]
        case "fuzzy": [(0, "Add fuzzy skin"), (2, "Remove fuzzy skin")]
        default: [(0, "Paint"), (2, "Erase")]
        }
    }

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(gizmo).font(.system(size: d.font, weight: .semibold))
                Spacer()
                let done = { win.gizmo = nil }
                Button("Done", action: done).buttonStyle(.borderedProminent).smallControl()
                    .flowTarget("gizmo-done", done)
            }
            if JSON.int(s, "object", -1) < 0 {
                Text("Select an object first.").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
            } else {
                controls(d)
                if pencil.seen {
                    Toggle("Draw with Apple Pencil only", isOn: Binding(get: { pencil.only }, set: { pencil.only = $0 }))
                        .font(.system(size: d.smallFont)).smallControl()
                        .tip("A finger moves the view while the Pencil paints")
                        .flowTarget("pencil-only") { pencil.only.toggle() }
                }
            }
        }
        .flowTarget("paint-panel")
        .task(id: "\(gizmo)|\(app.gizmoRevision)|\(app.selection)") { await paint.load(app) }
    }

    @ViewBuilder private func controls(_ d: Density) -> some View {
        HStack(spacing: 6) {
            ForEach(modes, id: \.0) { m, label in
                let pick = { paint.set(app, ["mode": m]) }
                Button(label, action: pick)
                    .buttonStyle(.bordered).tint(paint.mode == m ? .accentColor : .secondary)
                    .smallControl().flowTarget("paint-mode-\(m)", pick)
            }
        }
        if kind == "mmu" { swatches(d) }
        Text("Tool type").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
        HStack(spacing: d.isMac ? 6 : 12) {
            ForEach(tools, id: \.id) { t in
                let pick = { paint.set(app, ["tool": t.id]) }
                Button(action: pick) {
                    Image(t.icon).resizable().frame(width: 22, height: 22).padding(5)
                        .background(tool == t.id ? Color.accentColor.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.pointer).accessibilityLabel(t.label).flowTarget("paint-tool-\(t.id)", pick)
            }
        }
        switch tool {
        case "circle", "sphere":
            slider("Brush size", "radius", 0.4...8, step: 0.2, d)
        case "fill", "smart_fill":
            slider("Smart fill angle", "smart_fill_angle", 0...90, step: 1, d)
        case "height_range":
            slider("Height range", "height", 0.1...8, step: 0.1, d)
        case "gap_fill":
            slider("Gap area", "gap_area", 0...5, step: 0.01, d)
            let apply = { paint.gapFill(app) }
            Button("Apply", action: apply).buttonStyle(.bordered).smallControl()
                .flowTarget("paint-gap-apply", apply)
        default: EmptyView()
        }
        if tool == "circle" || tool == "sphere" || tool == "fill" || tool == "smart_fill" {
            // GLGizmoPainterBase's "Vertical" and "Horizontal" limits, one at a time.
            HStack {
                check("Vertical", "vertical_only", clears: "horizontal_only", d)
                check("Horizontal", "horizontal_only", clears: "vertical_only", d)
            }
        }
        if kind == "support" {
            slider("Highlight overhangs", "highlight_angle", 0...90, step: 1, d)
            check("On highlighted overhangs only", "overhangs_only", clears: nil, d)
                .disabled(JSON.double(s, "highlight_angle") <= 0)
        }
        let eraseAll = { paint.eraseAll(app) }
        Button("Erase all", action: eraseAll).buttonStyle(.bordered).smallControl()
            .flowTarget("paint-erase-all", eraseAll)
    }

    /// GLGizmoMmuSegmentation's filament buttons: the colour painted is the filament chosen (extruder + 1).
    @ViewBuilder private func swatches(_ d: Density) -> some View {
        let colors = s["colors"] as? [String] ?? []
        Text("Filaments").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
        // as many as fit in a row, 44 pt apart with touch
        LazyVGrid(columns: [GridItem(.adaptive(minimum: d.isMac ? 36 : 44), spacing: 0, alignment: .leading)], alignment: .leading, spacing: d.isMac ? 6 : 14) {
            ForEach(Array(colors.enumerated()), id: \.offset) { i, hex in
                let on = JSON.int(s, "extruder") == i
                let pick = { paint.set(app, ["extruder": i]) }
                let mixed = app.filamentArea.mixed.first { $0.id == i }
                Button(action: pick) {
                    Text("\(i + 1)").font(.system(size: d.smallFont, weight: .semibold)).frame(width: 30, height: 30)
                        .foregroundStyle(.white).shadow(radius: 1)
                        .background(mixed?.swatch ?? AnyShapeStyle(Color(uiColor: UIColor(hex: hex) ?? .gray)), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).stroke(on ? Color.accentColor : .clear, lineWidth: 3))
                }
                .buttonStyle(.pointer).flowTarget("paint-swatch-\(i)", pick)
            }
        }
    }

    private func slider(_ label: String, _ key: String, _ range: ClosedRange<Double>, step: Double, _ d: Density) -> some View {
        let v = JSON.double(s, key, range.lowerBound)
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(label).font(.system(size: d.smallFont))
                Spacer()
                Text(String(format: step < 0.1 ? "%.2f" : step < 1 ? "%.1f" : "%.0f", v)).font(.system(size: d.smallFont).monospacedDigit())
            }
            Slider(value: Binding(get: { v }, set: { paint.set(app, [key: $0]) }), in: range, step: step)
                .flowTarget("paint-slider-\(key)")
        }
    }

    private func check(_ label: String, _ key: String, clears other: String?, _ d: Density) -> some View {
        Toggle(label, isOn: Binding(get: { JSON.bool(s, key) }, set: { on in
            var v: [String: Any] = [key: on]
            if on, let other { v[other] = false }
            paint.set(app, v)
        }))
        .toggleStyle(.button).smallControl().font(.system(size: d.smallFont))
        .flowTarget("paint-check-\(key)")
    }
}

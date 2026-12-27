import SwiftUI

/// T63: Variable layer height (2.5.1 GLCanvas3D::LayersEditing::render_variable_layer_height_dialog). The core draws the
/// object's stripes and the bar with the profile at the right edge of the 3D view; a finger on the bar does the action
/// picked here, a mouse button the desktop's (InputRouter.layersAction).
struct LayersPanelView: View {
    static let gizmo = "Variable layer height"
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject private var tool = ToolState.layers
    @State private var help = false
    @State private var opened = false

    private var s: [String: Any] { tool.s }
    private func label(_ k: String) -> String { JSON.string(JSON.dict(s, "labels"), k) }
    private var actions: [String] { JSON.dict(s, "labels")["actions"] as? [String] ?? [] }

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ToolPanelTitle(title: label("title").isEmpty ? Self.gizmo : label("title"))
                Spacer()
                let flip = { help.toggle() }
                Button(action: flip) { Image(systemName: "questionmark.circle") }.buttonStyle(.pointer).flowTarget("layers-help", flip)
            }
            if help { shortcuts(d) }
            if s["labels"] != nil { controls(d) }
        }
        .flowTarget("layers-panel")
        // Undo, redo and the bar's own edits change the profile; another object selected is edited instead, and
        // with none (or several) selected the tool closes, as on the desktop (Plater: can_layers_editing).
        .task(id: "\(app.gizmoRevision)|\(app.selection)|\(app.projectRevision)") {
            await tool.load(app, "vlh.state")
            guard !Task.isCancelled, win.gizmo == Self.gizmo else { return }
            if JSON.bool(s, "enabled"), s["labels"] != nil {
                opened = true
            } else if opened || app.selection.count != 1 {
                win.gizmo = nil
            }
        }
        .onDisappear { tool.take([:]) }
    }

    @ViewBuilder private func shortcuts(_ d: Density) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
            let a = actions
            if a.count == 4 {
                GridRow { Text("Left mouse button").foregroundStyle(.secondary); Text(a[0]) }
                GridRow { Text("Right mouse button").foregroundStyle(.secondary); Text(a[1]) }
                GridRow { Text("Shift+Left mouse button").foregroundStyle(.secondary); Text(a[2]) }
                GridRow { Text("Shift+Right mouse button").foregroundStyle(.secondary); Text(a[3]) }
            }
            GridRow { Text("Mouse wheel").foregroundStyle(.secondary); Text(label("edit_area")) }
            GridRow { Text("Touch and hold the bar").foregroundStyle(.secondary); Text("The action picked below") }
        }
        .font(.system(size: d.smallFont))
        .flowFrame("layers-shortcuts")
    }

    /// A slider with its number box, which sends one value of vlh.command's "set".
    @ViewBuilder private func slider(_ key: String, shown: String, _ range: ClosedRange<Double>, whole: Bool = false) -> some View {
        let v = JSON.double(s, shown)
        let send: (Double) -> Void = { x in
            let c = min(max(whole ? x.rounded() : x, range.lowerBound), range.upperBound)
            tool.set(app, "vlh.command", ["what": "set", key: whole ? Int(c) as Any : c as Any, shown: c])   // `shown`: the slider at once
        }
        Slider(value: Binding(get: { min(max(v, range.lowerBound), range.upperBound) }, set: send), in: range)
            .flowTarget("layers-\(key)")
        NumberField(value: v, commit: send).frame(width: 64)
    }

    /// Adaptive, Smooth, Reset: one undo step each; the reply is the new state.
    private func command(_ values: [String: Any]) {
        Task {
            guard let r = await app.run("vlh.command", values) else { return }
            tool.take(r)
            app.redraw.send()
        }
    }

    @ViewBuilder private func controls(_ d: Density) -> some View {
        let small = Font.system(size: d.smallFont)
        let first: CGFloat = 84, second: CGFloat = 92
        HStack(spacing: 8) {
            let go = { command(["what": "adaptive", "quality": JSON.double(tool.s, "adaptive_quality", 0.5)]) }
            Button(action: go) { Text(label("adaptive")).lineLimit(1).minimumScaleFactor(0.7).frame(width: first - 20) }
                .buttonStyle(.bordered).smallControl().flowTarget("layers-adaptive", go)
            Text(label("quality")).font(small).foregroundStyle(.secondary).frame(width: second, alignment: .leading)
            slider("quality", shown: "adaptive_quality", 0...1)
        }
        HStack(spacing: 8) {
            let go = { command(["what": "smooth"]) }
            Button(action: go) { Text(label("smooth")).frame(width: first - 20) }
                .buttonStyle(.bordered).smallControl().flowTarget("layers-smooth", go)
            Text(label("radius")).font(small).foregroundStyle(.secondary).frame(width: second, alignment: .leading)
            slider("radius", shown: "radius", 1...10, whole: true)
        }
        let keep = { tool.set(app, "vlh.command", ["what": "set", "keep_min": !JSON.bool(tool.s, "keep_min")]) }
        Button(action: keep) {
            Label(label("keep_min"), systemImage: JSON.bool(s, "keep_min") ? "checkmark.square.fill" : "square").font(small)
        }
        .buttonStyle(.pointer).padding(.leading, first + 8).flowTarget("layers-keep-min", keep).fingerRoom(h: 7)
        Divider()
        // The desktop's four mouse actions for a finger or the Pencil, and its wheel for the edited band
        LazyVGrid(columns: [GridItem(.flexible(), alignment: .leading), GridItem(.flexible(), alignment: .leading)], spacing: 6) {
            ForEach(Array(actions.enumerated()), id: \.offset) { i, name in
                ToolRadio(label: name, on: JSON.int(s, "touch_action") == i, id: "layers-action-\(i)") {
                    tool.set(app, "vlh.command", ["what": "set", "touch_action": i])
                }
            }
        }
        HStack(spacing: 8) {
            Text(label("edit_area")).font(small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                .frame(width: first + second + 8, alignment: .leading)
            slider("band_width", shown: "band_width", 1.5...10)
        }
        Divider()
        HStack {
            let reset = { command(["what": "reset"]) }, done = { win.gizmo = nil }
            Button(label("reset"), action: reset).buttonStyle(.bordered).smallControl()
                .disabled(!JSON.bool(s, "reset_enabled")).flowTarget("layers-reset", reset)
            Spacer()
            Button(label("done"), action: done).buttonStyle(.borderedProminent).smallControl().flowTarget("layers-done", done)
        }
    }
}

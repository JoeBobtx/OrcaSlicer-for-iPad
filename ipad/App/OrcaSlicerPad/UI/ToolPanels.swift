import SwiftUI
import UIKit

// Round 6 T12: the tool panels the desktop draws in ImGui (OrcaSlicer 2.5.1 GLGizmoSimplify, GLGizmoMeshBoolean,
// GLGizmoBrimEars, GLGizmoMeasure / GLGizmoAssembly, GLGizmoTextureDisplacement render_input_window), laid out
// after the Android client's prepare/*Panel.kt (LucasCoraca/orcaslicer-android, AGPL-3.0). State and edits go
// through the core's per-tool commands (Docs/contracts on round6-view-core); the core keeps the tool open.

/// A tool's state from the core, with replies kept in order while a slider drags (only the newest is shown).
@MainActor final class ToolState: ObservableObject {
    /// One per tool, so the flow can drive a slider the way its binding does.
    static let simplify = ToolState()
    static let boolean = ToolState()
    static let brimEars = ToolState()
    static let measure = ToolState()
    static let layers = ToolState()
    @Published var s: [String: Any] = [:]
    private var sent = 0, shown = 0
    /// Counts the replies to the newest edit: a panel's poll restarts on each one, so its first read comes after
    /// the core took the edit (a poll restarted on the edit itself could read the old state first, see it ready
    /// and stop, and then the edit's reply would leave the panel at "running" with nothing polling).
    @Published private(set) var replies = 0

    /// Reads the tool's state. A reply to a read that was already on its way when an edit went out is the state
    /// from before the edit (the core runs commands in order): it is dropped, the edit's own reply supersedes it.
    func load(_ app: AppModel, _ cmd: String) async {
        let n = sent
        if let r = await app.run(cmd), sent == n { s = r }
    }

    /// A newer state from another command's reply (an Apply): replies still on their way to older edits are dropped.
    func take(_ r: [String: Any]) {
        shown = sent
        s = r
    }

    func set(_ app: AppModel, _ cmd: String, _ values: [String: Any]) {
        for (k, v) in values { s[k] = v }   // shown at once; the reply has the core's clamped values
        sent += 1
        let n = sent
        Task {
            guard let r = await app.run(cmd, values) else { return }
            if n > shown, r["objects"] == nil { shown = n; s = r }
            if n == sent { replies += 1 }
            app.redraw.send()
        }
    }
}

/// The title row every tool panel starts with.
struct ToolPanelTitle: View {
    let title: String
    @EnvironmentObject var density: DensityModel
    var body: some View {
        Text(title).font(.system(size: density.current.font, weight: .semibold))
    }
}

/// A radio button as ImGui draws it (a ring, filled when chosen), with its own flow target.
struct ToolRadio: View {
    let label: String, on: Bool, id: String, pick: () -> Void
    @EnvironmentObject var density: DensityModel
    var body: some View {
        Button(action: pick) {
            HStack(spacing: 6) {
                Image(systemName: on ? "largecircle.fill.circle" : "circle").foregroundStyle(on ? Color.accentColor : texDim)
                Text(label).font(.system(size: density.current.font))
            }
        }
        .buttonStyle(.pointer).flowTarget(id, pick).fingerRoom(h: 9)
    }
}

// MARK: Simplify (GLGizmoSimplify)

struct SimplifyPanelView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject private var tool = ToolState.simplify

    private var s: [String: Any] { tool.s }
    private var useCount: Bool { JSON.bool(s, "use_count") }
    private var running: Bool { JSON.bool(s, "running") || JSON.bool(s, "cancelling") }
    private var ready: Bool { JSON.bool(s, "ready") }

    /// GLGizmoSimplify::on_render_input_window's ratio format.
    static func ratioText(_ r: Double) -> String {
        String(format: r > 10 ? "%.0f %%" : r > 1 ? "%.1f %%" : "%.2f %%", r)
    }

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            ToolPanelTitle(title: "Simplify")
            let err = JSON.string(s, "error")
            if !err.isEmpty {
                Text(err).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
            } else if !s.isEmpty {
                controls(d)
            }
            HStack {
                Spacer()
                let cancel = { win.gizmo = nil }
                Button("Cancel", action: cancel).buttonStyle(.bordered).smallControl().flowTarget("simplify-cancel", cancel)
                Button("Apply", action: apply).buttonStyle(.borderedProminent).smallControl()
                    .disabled(running || !ready || !err.isEmpty).flowTarget("simplify-apply", apply)
            }
        }
        .flowTarget("simplify-panel")
        // The preview is built on the core's worker thread: poll while it runs (Android polls every 250 ms).
        .task(id: "\(app.gizmoRevision)|\(app.selection)|\(tool.replies)") {
            await tool.load(app, "simplify.state")
            while !Task.isCancelled, JSON.string(tool.s, "error").isEmpty, running || !ready {
                try? await Task.sleep(for: .milliseconds(250))
                await tool.load(app, "simplify.state")
                app.redraw.send()
            }
        }
    }

    @ViewBuilder private func controls(_ d: Density) -> some View {
        let small = Font.system(size: d.smallFont)
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
            GridRow { Text("Mesh name").foregroundStyle(.secondary); Text(JSON.string(s, "name")).lineLimit(1) }
            GridRow { Text("Triangles").foregroundStyle(.secondary); Text("\(JSON.int(s, "triangles"))") }
        }
        .font(small)
        ToolRadio(label: "Detail level", on: !useCount, id: "simplify-detail") { tool.set(app, "simplify.set", ["use_count": false]) }
        if !useCount {
            let levels = (s["levels"] as? [String]) ?? []
            let r = JSON.int(s, "reduction")
            HStack {
                Slider(value: Binding(get: { Double(r) }, set: { tool.set(app, "simplify.set", ["reduction": Int($0.rounded())]) }),
                       in: 0...4, step: 1)
                Text(levels.indices.contains(r) ? levels[r] : "").font(small).frame(width: 80, alignment: .trailing)
            }
        }
        ToolRadio(label: "Decimate ratio", on: useCount, id: "simplify-ratio") { tool.set(app, "simplify.set", ["use_count": true]) }
        if useCount {
            let ratio = JSON.double(s, "decimate_ratio")
            HStack {
                Slider(value: Binding(get: { ratio }, set: { tool.set(app, "simplify.set", ["decimate_ratio": $0]) }), in: 0...100)
                Text(Self.ratioText(ratio)).font(small).monospacedDigit().frame(width: 80, alignment: .trailing)
            }
        }
        Text(JSON.string(s, "count_text")).font(small).foregroundStyle(.secondary).accessibilityIdentifier("simplify-count")
        let wire = JSON.bool(s, "wireframe")
        let toggleWire = { tool.set(app, "simplify.set", ["wireframe": !wire]) }
        Toggle("Show wireframe", isOn: Binding(get: { wire }, set: { _ in toggleWire() }))
            .font(.system(size: d.font)).flowTarget("simplify-wireframe", toggleWire)
        if running { ProgressView(value: JSON.double(s, "progress") / 100) }
    }

    private func apply() {
        Task {
            guard let r = await app.run("simplify.apply", busy: true) else { return }
            let notice = JSON.string(r, "notice")
            if !notice.isEmpty { app.toast(notice) }
            if JSON.bool(r, "close_gizmo") || r["objects"] != nil { win.gizmo = nil }
        }
    }
}

// MARK: Mesh boolean (GLGizmoMeshBoolean)

/// GLGizmoMeshBoolean::on_render_input_window: the operation, the two parts (each picked by a tap in the
/// 3D view while its Select is on, cleared with ✕), Delete input for difference and intersection, and the
/// button named for the operation. The tool stays open after a result, as on the desktop.
struct MeshBooleanPanelView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject private var tool = ToolState.boolean

    private var s: [String: Any] { tool.s }
    private func label(_ k: String) -> String { JSON.string((s["labels"] as? [String: Any]) ?? [:], k) }
    private var mode: String { JSON.string(s, "mode") }

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            ToolPanelTitle(title: "Mesh Boolean")
            if !JSON.bool(s, "active") {
                if !s.isEmpty {
                    Text("Select one object with two or more parts").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                }
            } else {
                HStack(spacing: 6) {
                    ForEach(["union", "difference", "intersection"], id: \.self) { m in
                        let pick = { tool.set(app, "boolean.set", ["mode": m]) }
                        Group {
                            if mode == m { Button(label(m), action: pick).buttonStyle(.borderedProminent) }
                            else { Button(label(m), action: pick).buttonStyle(.bordered) }
                        }
                        .smallControl().flowTarget("boolean-mode-\(m)", pick)
                    }
                }
                partRow(label("cap1"), name: JSON.string(s, "src"), which: "source", reset: "reset_src")
                partRow(label("cap2"), name: JSON.string(s, "tool"), which: "tool", reset: "reset_tool")
                if mode != "union" {
                    let del = JSON.bool(s, "delete_input")
                    let flip = { tool.set(app, "boolean.set", ["delete_input": !del]) }
                    Toggle(label("delete_input"), isOn: Binding(get: { del }, set: { _ in flip() }))
                        .font(.system(size: d.font)).flowTarget("boolean-delete-input", flip)
                }
                HStack {
                    Spacer()
                    let ready = !JSON.string(s, "src").isEmpty && !JSON.string(s, "tool").isEmpty
                    Button(label(mode), action: apply).buttonStyle(.borderedProminent).smallControl()
                        .disabled(!ready).flowTarget("boolean-apply", apply)
                }
            }
        }
        .flowTarget("boolean-panel")
        .task(id: "\(app.gizmoRevision)|\(app.selection)") { await tool.load(app, "boolean.state") }
    }

    /// "Part 1" / "Subtract from" and its pick: the chosen part's name with ✕, or Select (on while picking).
    @ViewBuilder private func partRow(_ caption: String, name: String, which: String, reset: String) -> some View {
        let small = Font.system(size: density.current.smallFont)
        HStack(spacing: 8) {
            Text(caption).font(small).foregroundStyle(.secondary).frame(minWidth: 96, alignment: .leading)
            if !name.isEmpty {
                Text(name).font(small).lineLimit(1)
                let clear = { tool.set(app, "boolean.set", [reset: true, "selecting": which]) }
                Button(action: clear) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.pointer).flowTarget("boolean-\(which)-clear", clear)
            } else {
                let select = { tool.set(app, "boolean.set", ["selecting": which]) }
                Group {
                    if JSON.string(s, "selecting") == which { Button(label("select"), action: select).buttonStyle(.borderedProminent) }
                    else { Button(label("select"), action: select).buttonStyle(.bordered) }
                }
                .smallControl().flowTarget("boolean-\(which)-select", select)
            }
        }
    }

    private func apply() {
        Task {
            guard let r = await app.run("boolean.apply", busy: true) else { return }
            let warning = JSON.string(r, "warning")
            if !warning.isEmpty { app.toast(warning) }   // push_plater_warning_notification
            if let b = r["boolean"] as? [String: Any] { tool.take(b) }
            app.redraw.send()
        }
    }
}

// MARK: Brim ears (GLGizmoBrimEars)

/// GLGizmoBrimEars::on_render_input_window: Brim ear radius (new ears and the selected ones; one undo step when the
/// slider is let go), Max angle and Detection radius for Auto-generate, Remove Selected / All, Done, then the warnings
/// (brim type not "painted" with the link that sets it on the object, invalid ears). In the 3D view a tap adds an ear
/// on the bed under the object or selects one, a long press (the desktop's right button) removes one, a drag moves one.
struct BrimEarsPanelView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject private var tool = ToolState.brimEars
    @State private var help = false

    private var s: [String: Any] { tool.s }
    private func label(_ k: String) -> String { JSON.string((s["labels"] as? [String: Any]) ?? [:], k) }

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ToolPanelTitle(title: label("title").isEmpty ? "Brim Ears" : label("title"))
                Spacer()
                // render_tooltip_button: the tool's mouse shortcuts, here in touch terms too
                let flip = { help.toggle() }
                Button(action: flip) { Image(systemName: "questionmark.circle") }.buttonStyle(.pointer).flowTarget("brimears-help", flip)
            }
            if help { shortcuts(d) }
            if !JSON.bool(s, "active") {
                if !s.isEmpty { Text("Select one object").font(.system(size: d.smallFont)).foregroundStyle(.secondary) }
            } else {
                controls(d)
            }
        }
        .flowTarget("brimears-panel")
        // Undo / redo change the object's ears: the core reloads them, the panel reads the count again.
        .task(id: "\(app.gizmoRevision)|\(app.selection)|\(app.projectRevision)") { await tool.load(app, "brim_ears.state") }
    }

    @ViewBuilder private func shortcuts(_ d: Density) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
            GridRow { Text("Tap / left button").foregroundStyle(.secondary); Text("Add or Select") }
            GridRow { Text("Long press / right button").foregroundStyle(.secondary); Text("Remove") }
            GridRow { Text("Drag an ear").foregroundStyle(.secondary); Text("Move") }
            GridRow { Text("⌘ or Ctrl + scroll").foregroundStyle(.secondary); Text(label("brim_ear_radius")) }
        }
        .font(.system(size: d.smallFont))
    }

    /// A slider with its number box (bbl_slider_float_style + BBLDragFloat), "%.1f" as on the desktop.
    @ViewBuilder private func row(_ key: String, max hi: Double, lo: Double = 0, final: Bool = false) -> some View {
        let small = Font.system(size: density.current.smallFont)
        let v = JSON.double(s, key)
        HStack(spacing: 8) {
            Text(label(key == "radius" ? "brim_ear_radius" : key)).font(small).foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
            Slider(value: Binding(get: { min(Swift.max(v, lo), hi) }, set: { tool.set(app, "brim_ears.set", [key: $0]) }), in: lo...hi) { editing in
                // apply_radius_change: one "Change brim ear radius" snapshot when the slider is let go
                if !editing && final { tool.set(app, "brim_ears.set", [key: JSON.double(tool.s, key), "final": true]) }
            }
            .flowTarget("brimears-\(key)")
            NumberField(value: v) { tool.set(app, "brim_ears.set", final ? [key: $0, "final": true] : [key: $0]) }.frame(width: 72)
        }
    }

    @ViewBuilder private func controls(_ d: Density) -> some View {
        let small = Font.system(size: d.smallFont)
        row("radius", max: 100, lo: 0.1, final: true)
        Divider()
        row("max_angle", max: 180)
        row("detection_radius", max: Swift.max(JSON.double(s, "detection_radius_max", 100), 0.1))
        Divider()
        HStack(spacing: 8) {
            Text(label("create")).font(small).foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
            let auto = { action("auto_generate") }
            Button(label("auto_generate"), action: auto).buttonStyle(.bordered).smallControl().flowTarget("brimears-auto-generate", auto)
        }
        HStack(spacing: 8) {
            Text(label("remove")).font(small).foregroundStyle(.secondary).frame(width: 120, alignment: .leading)
            let sel = { action("remove_selected") }, all = { action("remove_all") }
            Button(label("remove_selected"), action: sel).buttonStyle(.bordered).smallControl()
                .disabled(!JSON.bool(s, "any_selected")).flowTarget("brimears-remove-selected", sel)
            Button(label("remove_all"), action: all).buttonStyle(.bordered).smallControl()
                .disabled(JSON.int(s, "count") == 0).flowTarget("brimears-remove-all", all)
        }
        Divider()
        HStack {
            Spacer()
            let done = { win.gizmo = nil }   // reset_all_gizmos
            Button(label("done"), action: done).buttonStyle(.borderedProminent).smallControl().flowTarget("brimears-done", done)
        }
        if JSON.bool(s, "brim_not_painted") || JSON.int(s, "invalid") > 0 {
            Divider()
            if JSON.bool(s, "brim_not_painted") {
                Text(label("warning_painted")).font(small).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                let paint = { setPainted() }
                Button(action: paint) { Text(label("set_painted")).font(small.bold()).underline() }
                    .buttonStyle(.pointer).foregroundStyle(Color.accentColor).padding(.leading, 24).flowTarget("brimears-set-painted", paint)
            }
            if JSON.int(s, "invalid") > 0 { Text(label("invalid")).font(small).foregroundStyle(.orange) }
        }
    }

    private func action(_ what: String) {
        Task {
            if let r = await app.run("brim_ears.action", ["what": what]) { tool.s = r }
            app.redraw.send()
        }
    }

    /// The warning's link: the object's own brim_type becomes "painted"; the project is read again so its settings show it.
    private func setPainted() {
        Task {
            if let r = await app.run("brim_ears.set", ["painted": true]) { tool.s = r }
            _ = await app.run(Cmd.projectState)
            app.redraw.send()
        }
    }
}

// MARK: Measure (GLGizmoMeasure, ONLY_MEASURE) and Assemble (GLGizmoAssembly, ONLY_ASSEMBLY)

/// GLGizmoMeasure::on_render_input_window: Selection 1 / Selection 2 (the feature's name, with its diameter or length,
/// each with Reset), the "Feature 1 has been reset" tip, then "Measure" and its table (Angle, Distance or Perpendicular
/// distance, Direct distance, Distance XYZ; each with Copy to clipboard), the X / Y / Z boxes (read only while
/// measuring), "?" and Done. A tap in the 3D view picks a point, edge, circle or plane on any part; the desktop's keys
/// have buttons here for a finger: Select point (Shift held) and Restart selection (Delete).
///
/// With `assembly` it is GLGizmoAssembly::on_render_input_window over the same core tool (`gizmo.set "Assemble"`):
/// the Mode combo (Face and face / Point and point assembly) and its tip, Face (or Point) 1 (Fixed) / 2 (Moving),
/// then for two faces on different parts Center coincidence and Parallel (show_face_face_assembly_common), Flip by
/// Face 2, Parallel distance and Rotate around center (…_senior), the table (Direct distance for points) with the
/// X / Y / Z boxes that move part 2, "?", Done and the warnings (render_input_window_warning).
struct MeasurePanelView: View {
    var assembly = false
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject private var tool = ToolState.measure
    @State private var help = false
    /// The flow target prefix: "measure-…" or "assemble-…".
    private var p: String { assembly ? "assemble" : "measure" }

    private var s: [String: Any] { tool.s }
    private func label(_ k: String) -> String { JSON.string((s["labels"] as? [String: Any]) ?? [:], k) }
    /// SELECTED_1ST_COLOR / SELECTED_2ND_COLOR, as the features are drawn.
    static let first = Color(red: 0.25, green: 0.75, blue: 0.75), second = Color(red: 0.75, green: 0.25, blue: 0.75)

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ToolPanelTitle(title: assembly ? "Assemble" : "Measure")
                Spacer()
                let flip = { help.toggle() }   // render_tooltip_button
                Button(action: flip) { Image(systemName: "questionmark.circle") }.buttonStyle(.pointer).flowTarget("\(p)-help", flip)
            }
            if help { shortcuts(d) }
            if !JSON.bool(s, "active") || JSON.bool(s, "assembly") != assembly {
                if !s.isEmpty {
                    Text(assembly ? "Select at least two volumes" : "Select at least one object").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                }
            } else {
                if assembly { modeRow(d) }
                controls(d)
            }
        }
        .flowTarget("\(p)-panel")
        .task(id: "\(app.gizmoRevision)|\(app.selection)|\(app.projectRevision)") { await tool.load(app, "measure.state") }
        .onAppear { MeasureOverlay.on = true; app.redraw.send() }
        .onDisappear { MeasureOverlay.on = false; app.redraw.send() }
    }

    @ViewBuilder private func shortcuts(_ d: Density) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
            GridRow { Text("Tap / left button").foregroundStyle(.secondary); Text("Select") }
            GridRow { Text("Shift + tap, or Select point").foregroundStyle(.secondary); Text("Select point") }
            GridRow { Text("Delete").foregroundStyle(.secondary); Text("Restart selection") }
            GridRow { Text("Esc").foregroundStyle(.secondary); Text("Cancel a feature until exit") }
        }
        .font(.system(size: d.smallFont))
    }

    @ViewBuilder private func selection(_ n: Int, _ d: Density) -> some View {
        let small = Font.system(size: d.smallFont)
        HStack(spacing: 8) {
            Text(label("sel\(n)").isEmpty ? "Selection \(n)" : label("sel\(n)")).font(small).frame(width: assembly ? 120 : 90, alignment: .leading)
            Text(JSON.string(s, "sel\(n)")).font(small).fixedSize(horizontal: false, vertical: true)
            // Reset1 shows once feature 1 is picked, Reset2 once both are
            if n == 1 ? JSON.bool(s, "has1") : JSON.bool(s, "has1") && JSON.bool(s, "has2") {
                let reset = { command(["what": "reset\(n)"]) }
                Button(action: reset) { Image(systemName: "arrow.uturn.backward.circle") }.buttonStyle(.pointer)
                    .accessibilityLabel("Reset").flowTarget("\(p)-reset\(n)", reset)
            }
        }
        .foregroundStyle(n == 1 ? Self.first : Self.second)
    }

    @ViewBuilder private func controls(_ d: Density) -> some View {
        let small = Font.system(size: d.smallFont)
        selection(1, d)
        selection(2, d)
        if !JSON.string(s, "reset_first_tip").isEmpty {
            Text(JSON.string(s, "reset_first_tip")).font(small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if assembly, let a = s["actions"] as? [String: Any] { faceActions(a, d) }
        Divider()
        if !assembly { Text(label("measure").isEmpty ? "Measure" : label("measure")).font(small.bold()) }
        let rows = (s["rows"] as? [[String: Any]]) ?? []
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 4) {
            ForEach(rows.indices, id: \.self) { i in
                let l = JSON.string(rows[i], "label"), v = JSON.string(rows[i], "value")
                GridRow {
                    Text(l).foregroundStyle(Theme.accent)
                    Text(v).textSelection(.enabled).flowTarget("\(p)-row-\(i)")
                    let copy = { UIPasteboard.general.string = "\(l): \(v)" }   // Copy to clipboard
                    Button(action: copy) { Image(systemName: "doc.on.doc") }.buttonStyle(.pointer)
                        .accessibilityLabel("Copy to clipboard").flowTarget("\(p)-copy-\(i)", copy)
                }
            }
            // add_edit_distance_xyz_box: X / Y / Z in the axis colours, read only while measuring (m_can_set_xyz_distance)
            if let xyz = s["xyz"] as? [String: Any], let vals = xyz["values"] as? [Double], vals.count == 3 {
                let on = (xyz["enabled"] as? [Bool]) ?? [false, false, false]
                ForEach(0..<3, id: \.self) { a in
                    GridRow {
                        Text(["X:", "Y:", "Z:"][a]).foregroundStyle([Color.red, Color.green, Color.blue][a])
                        NumberField(value: vals[a]) { command(["what": "distance", "axis": a, "value": $0]) }
                            .frame(width: 90).disabled(!(on.count > a && on[a]))
                    }
                }
            }
        }
        .font(small)
        Divider()
        HStack(spacing: 8) {
            // Shift held on the desktop (EMode::PointSelection): a point on a plane or edge instead of the feature
            let point = { command(["what": "point_selection", "on": !JSON.bool(s, "point_selection")]) }
            Toggle(isOn: Binding(get: { JSON.bool(s, "point_selection") }, set: { _ in point() })) {
                Text(label("point_selection").isEmpty ? "Select point" : label("point_selection")).font(small)
            }
            .toggleStyle(.button).smallControl().flowTarget("\(p)-point-selection", point)
            // Delete: reset_all_feature
            let restart = { command(["what": "reset_all"]) }
            Button("Restart selection", action: restart).buttonStyle(.bordered).smallControl()
                .disabled(!JSON.bool(s, "has1")).flowTarget("\(p)-restart", restart)
            Spacer()
            let done = { win.gizmo = nil }   // reset_all_gizmos
            Button(label("done").isEmpty ? "Done" : label("done"), action: done).buttonStyle(.borderedProminent).smallControl()
                .flowTarget("\(p)-done", done)
        }
        // GLGizmoAssembly::render_input_window_warning
        let warnings = (s["warnings"] as? [String]) ?? []
        if !warnings.isEmpty {
            Divider()
            ForEach(warnings.indices, id: \.self) { i in
                Text(warnings[i]).font(small).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    .flowTarget("\(p)-warning-\(i)")
            }
        }
    }

    /// render_assembly_mode_combo ("Mode": Face and face / Point and point assembly; switch_to_mode resets the picks)
    /// and the mode's tip (show_selection_ui).
    @ViewBuilder private func modeRow(_ d: Density) -> some View {
        let small = Font.system(size: d.smallFont)
        let modes = ((s["labels"] as? [String: Any])?["modes"] as? [String]) ?? ["Face and face assembly", "Point and point assembly"]
        let mode = JSON.int(s, "assembly_mode")
        HStack(spacing: 8) {
            Text(label("mode").isEmpty ? "Mode" : label("mode")).font(small).frame(width: 120, alignment: .leading)
            Picker("", selection: Binding(get: { mode }, set: { command(["what": "assembly_mode", "mode": $0]) })) {
                ForEach(modes.indices, id: \.self) { Text(modes[$0]).tag($0) }
            }
            .pickerStyle(.menu).labelsHidden()
            // the flow picks the other mode, as choosing it in the combo does
            .flowTarget("assemble-mode") { command(["what": "assembly_mode", "mode": mode == 0 ? 1 : 0]) }
        }
        if !label("tip").isEmpty {
            Text(label("tip").replacingOccurrences(of: " \n ", with: " ").replacingOccurrences(of: "\n", with: " "))
                .font(small).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    /// Two faces on different parts: Center coincidence (the desktop's teal button) and Parallel, then Flip by Face 2,
    /// Parallel distance (faces already parallel) and Rotate around center (applied when the box commits, then back to 0).
    @ViewBuilder private func faceActions(_ a: [String: Any], _ d: Density) -> some View {
        let small = Font.system(size: d.smallFont)
        HStack(spacing: 8) {
            let center = { command(["what": "center_coincidence"]) }
            Button(label("center_coincidence"), action: center).buttonStyle(.borderedProminent).smallControl()
                .tint(Color(red: 0, green: 150 / 255, blue: 136 / 255))
                .disabled(!JSON.bool(a, "center_coincidence")).flowTarget("assemble-center-coincidence", center)
            let parallel = { command(["what": "parallel"]) }
            Button(label("parallel"), action: parallel).buttonStyle(.bordered).smallControl()
                .disabled(!JSON.bool(a, "parallel")).flowTarget("assemble-parallel", parallel)
        }
        Divider()
        let flip = { command(["what": "flip"]) }
        Toggle(isOn: Binding(get: { JSON.bool(a, "flip") }, set: { _ in flip() })) { Text(label("flip")).font(small) }
            .toggleStyle(.switch).controlSize(.mini).flowTarget("assemble-flip", flip)
        if let dist = a["parallel_distance"] as? Double {
            HStack(spacing: 8) {
                Text(label("parallel_distance")).font(small).frame(width: 150, alignment: .leading)
                NumberField(value: dist) { v in
                    if abs(v - dist) > 1e-6 { command(["what": "parallel_distance", "value": v]) }
                }
                .frame(width: 90).flowTarget("assemble-parallel-distance")
            }
        }
        if JSON.bool(a, "rotate_around_center") {
            HStack(spacing: 8) {
                Text(label("rotate_around_center")).font(small).frame(width: 150, alignment: .leading)
                NumberField(value: 0) { v in
                    if abs(v) > 1e-6 { command(["what": "rotate_around_center", "value": v]) }
                }
                .frame(width: 90).flowTarget("assemble-rotate-around-center")
                Text("°").font(small)
            }
        }
    }

    private func command(_ a: [String: Any]) { MeasurePanelView.command(app, a) }

    /// measure.command (the panel's buttons and the keys: Delete, Esc, Shift); the reply is the new state.
    static func command(_ app: AppModel, _ a: [String: Any]) {
        Task {
            if let r = await app.run("measure.command", a) { ToolState.measure.s = r }
            app.redraw.send()
        }
    }

    /// GLGizmoMeasure::gizmo_event Escape: drops feature 2, else feature 1; false when nothing is picked (the canvas's Esc).
    static func escape(_ app: AppModel) -> Bool {
        let s = ToolState.measure.s
        guard JSON.bool(s, "has1") else { return false }
        command(app, ["what": JSON.bool(s, "has2") ? "reset2" : "reset1"])
        return true
    }
}

/// GLGizmoMeasure::render_dimensioning's value labels: the core places them (`overlay()["measure"]`, pixels) and the
/// canvas draws them over the 3D view while Measure is open (CanvasView.tick), as the desktop's ImGui boxes.
enum MeasureOverlay {
    @MainActor static var on = false
}

/// The labels' view on the canvas: only the distance label with its pencil ("Edit to scale") is touchable, so all
/// other taps and drags reach the 3D view under it.
final class MeasureLabelsView: UIView {
    private var labels: [UILabel] = []
    /// GLGizmoMeasure::render_dimensioning's edit button in the distance label: the pencil on the right of the text;
    /// the label itself is part of it, so a finger has at least 44 × 44 pt.
    let edit = MeasureEditButton(type: .custom)
    private var editValue = 0.0
    /// A tap on the pencil, with the distance shown (in the preferences' unit).
    var onEdit: ((Double) -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        edit.setImage(UIImage(systemName: "pencil", withConfiguration: UIImage.SymbolConfiguration(pointSize: 13, weight: .semibold)), for: .normal)
        edit.tintColor = .white
        edit.contentHorizontalAlignment = .right
        edit.configuration = nil
        edit.accessibilityLabel = "Edit to scale"
        edit.accessibilityIdentifier = "measure-edit-scale"
        edit.pointerTip("Edit to scale")
        edit.isHidden = true
        edit.addAction(UIAction { [weak self] _ in if let self { onEdit?(editValue) } }, for: .touchUpInside)
        addSubview(edit)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func hitTest(_ p: CGPoint, with event: UIEvent?) -> UIView? {
        !edit.isHidden && edit.point(inside: convert(p, to: edit), with: event) ? edit : nil
    }

    /// The texts on screen (the flow reads them).
    var texts: [String] { labels.filter { !$0.isHidden }.compactMap(\.text) }

    /// `canEdit`: the 3D view, not the Assembly view (upstream shows the button only there).
    func update(_ items: [[String: Any]], scale: CGFloat, canEdit: Bool = false) {
        var pencil: CGRect?
        while labels.count < items.count {
            let l = UILabel()
            l.font = .monospacedDigitSystemFont(ofSize: 14, weight: .medium)
            l.textColor = .white
            l.backgroundColor = UIColor(white: 0.12, alpha: 0.85)
            l.textAlignment = .center
            l.layer.cornerRadius = 4
            l.layer.masksToBounds = true
            insertSubview(l, belowSubview: edit)
            labels.append(l)
        }
        for (i, l) in labels.enumerated() {
            guard i < items.count else { l.isHidden = true; continue }
            let it = items[i]
            l.text = JSON.string(it, "text")
            let size = l.intrinsicContentSize
            let w = size.width + 12, h = size.height + 6
            let x = JSON.double(it, "x") / scale, y = JSON.double(it, "y") / scale
            l.frame = CGRect(x: x - w / 2, y: y - h / 2, width: w, height: h)
            l.isHidden = false
            if canEdit, pencil == nil, JSON.bool(it, "editable"), JSON.double(it, "value") > 0 {
                editValue = JSON.double(it, "value")
                l.textAlignment = .left
                l.text = " " + JSON.string(it, "text")
                l.frame.size.width = w + 20
                pencil = l.frame
            } else {
                l.textAlignment = .center
            }
        }
        edit.isHidden = pencil == nil
        if let pencil { edit.frame = pencil }
    }
}

/// The distance label's button: as large as the label, its touch area at least 44 × 44 pt.
final class MeasureEditButton: UIButton {
    override func point(inside p: CGPoint, with event: UIEvent?) -> Bool {
        bounds.insetBy(dx: min(0, (bounds.width - 44) / 2), dy: min(0, (bounds.height - 44) / 2)).contains(p)
    }
    override func imageRect(forContentRect r: CGRect) -> CGRect {
        CGRect(x: r.maxX - 22, y: r.midY - 8, width: 16, height: 16)
    }
}

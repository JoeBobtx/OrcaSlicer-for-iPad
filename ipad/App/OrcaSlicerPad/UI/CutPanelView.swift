import SwiftUI

// Round 6 Part C: the Cut panel. Translated from the Android client (LucasCoraca/orcaslicer-android,
// AGPL-3.0): prepare/GizmoPanel.kt CutPanel, ConnectorsPanel, GrooveInputs and CutShortcuts, which follow
// GLGizmoCut3D::render_cut_plane_input_window and render_connectors_input_window (OrcaSlicer 2.5.1).

/// ColorRGBA::CYAN / MAGENTA: GLGizmoCut3D's UPPER_PART_COLOR and LOWER_PART_COLOR markers.
private let upperColor = Color(red: 0, green: 1, blue: 1)
private let lowerColor = Color(red: 1, green: 0, blue: 1)
/// ImGuiWrapper::COL_ORANGE_LIGHT: the section captions (Connectors, Groove, Multiple).
private let captionColor = Color(red: 0.945, green: 0.459, blue: 0.306)

/// GLGizmoCut3D's input window. gizmo.cut_info reads it; gizmo.cut_set, cut_groove, cut_perform and the
/// connector commands change it. The plane's grabbers and the connectors are dragged on the canvas (the
/// core's drag): a drag or a canvas tap bumps app.gizmoRevision, and the panel reads the state again.
struct CutPanelView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @State private var info: [String: Any] = [:]
    @State private var loaded = false
    // the "After cut" choices (m_keep_upper … m_keep_as_parts), with the desktop's defaults
    @State private var keepUpper = true
    @State private var keepLower = true
    @State private var placeUpper = true
    @State private var placeLower = false
    @State private var flipUpper = false
    @State private var flipLower = false
    @State private var asParts = false

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            if !loaded {
                title(d)
            } else if !JSON.bool(info, "valid") {
                title(d)
                Text("Select an object to cut it.").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
            } else if JSON.bool(info, "editing") {
                connectors(d)
            } else {
                planar(d)
            }
        }
        .task(id: "\(app.projectRevision)|\(app.gizmoRevision)|\(keepUpper)|\(keepLower)") {
            // The keep choices go along for the keep warning in cut_info.warnings.
            info = await app.cut("cut_info", ["keep_upper": keepUpper, "keep_lower": keepLower])
            loaded = true
        }
        .accessibilityIdentifier("cut-panel")
    }

    private func apply(_ cmd: String, _ args: [String: Any] = [:]) {
        Task {
            let r = await app.cut(cmd, args)
            if r["valid"] != nil { info = r }
        }
    }

    private func title(_ d: Density) -> some View {
        HStack {
            Text("Cut").font(.system(size: d.font, weight: .semibold))
            Spacer()
        }
    }

    // MARK: Planar and dovetail (render_cut_plane_input_window)

    @ViewBuilder private func planar(_ d: Density) -> some View {
        let groove = JSON.dict(info, "groove")
        let isGroove = JSON.int(groove, "mode") == 1
        let connectorCount = JSON.int(info, "connectors")
        let parts = JSON.dict(info, "parts")
        let partsValid = JSON.bool(parts, "valid")
        let initial = JSON.bool(info, "initial")
        title(d)
        LabeledRow("Mode", d) {
            Picker("Mode", selection: Binding(get: { JSON.int(groove, "mode") }, set: { apply("cut_groove", ["mode": $0]) })) {
                Text("Planar").tag(0)
                Text("Dovetail").tag(1)
            }
            .labelsHidden().pickerStyle(.menu)
            .disabled(connectorCount > 0)
            .accessibilityIdentifier("cut-mode")
        }
        let size = JSON.doubles(info, "size")
        if size.count == 3 {
            LabeledRow("Size", d) {
                Text(String(format: "%.2f x %.2f x %.2f mm", size[0], size[1], size[2])).font(.system(size: d.smallFont))
            }
        }
        LabeledRow("Cut position", d) {
            NumberField(value: JSON.double(info, "z")) { apply("cut_set", ["z": $0]) }
                .frame(maxWidth: 110)
                .accessibilityIdentifier("cut-z")
            Text("mm").font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary)
            Button { apply("cut_set", ["reset": true]) } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(initial)
                .accessibilityLabel("Reset cutting plane")
                .accessibilityIdentifier("cut-reset-plane")
        }
        // Shift + drag on the desktop; on touch a check box, then a one-finger drag draws the line.
        LabeledRow(JSON.string(info, "cut_line_label", "Cut by line"), d) {
            CheckBox(on: JSON.bool(info, "cut_line"), title: JSON.string(info, "cut_line_tip", "Draw cut line"), d: d, id: "cut-line") {
                apply("cut_set", ["cut_line": $0])
            }
        }
        if isGroove {
            GrooveInputs(groove: groove, d: d) { apply("cut_groove", [$0: $1]) }
        } else {
            Divider()
            let canConnect = keepUpper && keepLower && !asParts && !(partsValid && JSON.bool(parts, "one_object"))
            Button(connectorCount > 0 ? "Edit connectors" : "Add connectors") { apply("cut_connectors_edit", ["edit": true]) }
                .buttonStyle(.bordered).smallControl()
                .disabled(!canConnect)
                .flowTarget("cut-connectors") { apply("cut_connectors_edit", ["edit": true]) }
        }
        Divider()
        Text("After cut:").font(.system(size: d.smallFont))
        partRow("Upper part", upperColor, d, keep: $keepUpper, place: $placeUpper, flip: $flipUpper, connectors: connectorCount > 0, id: "upper")
        partRow("Lower part", lowerColor, d, keep: $keepLower, place: $placeLower, flip: $flipLower, connectors: connectorCount > 0, id: "lower")
        CheckBox(on: asParts, title: "Cut to parts", d: d, id: "cut-to-parts") { on in
            asParts = on
            if on { keepUpper = true; keepLower = true; placeUpper = false; placeLower = false; flipUpper = false; flipLower = false }
        }
        .disabled(connectorCount > 0 || partsValid || isGroove)
        .onChange(of: partsValid) { _, v in if v { asParts = false } }
        warnings(d, groove: groove, isGroove: isGroove)
        Divider()
        HStack(spacing: 8) {
            Shortcuts(rows: JSON.bool(info, "cut_line")
                      ? [("Drag", "Draw cut line")]
                      : [("Drag", "Move cut line"), ("Long press", "Part selection")], d: d)
            if !isGroove {
                Button("Reset") {
                    Task {
                        let r = await app.cut("cut_set", ["reset_all": true])
                        if r["valid"] != nil { info = r }
                    }
                }
                .buttonStyle(.bordered).smallControl()
                .disabled(initial && connectorCount == 0 && !partsValid)
                .accessibilityLabel("Reset the cutting plane, remove connectors, and clear part assignments.")
                .accessibilityIdentifier("cut-reset")
            }
            Spacer()
            Button("Perform cut") { perform() }
                .buttonStyle(.borderedProminent).smallControl()
                .disabled(!(keepUpper || keepLower) || (isGroove && !JSON.bool(groove, "valid", true)))
                .flowTarget("cut-perform") { perform() }
            Button("Cancel") { win.gizmo = nil }
                .buttonStyle(.bordered).smallControl()
                .accessibilityIdentifier("cut-cancel")
        }
    }

    /// One "After cut" line: Keep (checked and fixed while connectors exist), Place on cut, Flip.
    private func partRow(_ label: String, _ color: Color, _ d: Density, keep: Binding<Bool>, place: Binding<Bool>, flip: Binding<Bool>,
                         connectors: Bool, id: String) -> some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 2).fill(color).frame(width: 12, height: 12)
            Text(label).font(.system(size: d.smallFont)).frame(width: 78, alignment: .leading)
            CheckBox(on: connectors || keep.wrappedValue, title: "Keep", d: d, id: "cut-keep-\(id)") { keep.wrappedValue = $0 }
                .disabled(connectors || asParts)
            CheckBox(on: place.wrappedValue, title: "Place on cut", d: d, id: "cut-place-\(id)") { on in
                place.wrappedValue = on
                if on { flip.wrappedValue = false }
            }
            .disabled(!keep.wrappedValue || asParts)
            CheckBox(on: flip.wrappedValue, title: "Flip", d: d, id: "cut-flip-\(id)") { on in
                flip.wrappedValue = on
                if on { place.wrappedValue = false }
            }
            .disabled(!keep.wrappedValue || asParts)
        }
    }

    /// render_input_window_warning (the cases the core reports).
    /// The desktop's warning lines under the panel: the core's cut_info.warnings (invalid connectors, the
    /// keep choice, a plane out of the object, an invalid groove); an older core without them, the app's two.
    @ViewBuilder private func warnings(_ d: Density, groove: [String: Any], isGroove: Bool) -> some View {
        if let lines = info["warnings"] as? [String] {
            if !lines.isEmpty { Divider() }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, w in
                Text(w).font(.system(size: d.smallFont)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityIdentifier("cut-warnings")
        } else {
            if !keepUpper && !keepLower {
                Text("Warning: Select at least one object to keep after cutting.").font(.system(size: d.smallFont)).foregroundStyle(.orange)
            }
            if isGroove && !JSON.bool(groove, "valid", true) {
                Text("Warning: Cut plane with groove is invalid").font(.system(size: d.smallFont)).foregroundStyle(.orange)
            }
        }
    }

    /// GLGizmoCut3D::perform_cut: one undo step "Cut by Plane"; the new objects come back in project.state.
    private func perform() {
        Task {
            let r = await app.cut("cut_perform", ["keep_upper": keepUpper, "keep_lower": keepLower, "place_upper": placeUpper,
                                                  "place_lower": placeLower, "flip_upper": flipUpper, "flip_lower": flipLower,
                                                  "keep_as_parts": asParts])
            if r["objects"] != nil { win.gizmo = nil }
        }
    }

    // MARK: Connectors (render_connectors_input_window)

    @ViewBuilder private func connectors(_ d: Density) -> some View {
        let p = JSON.dict(info, "params")
        let type = JSON.int(p, "type")
        HStack {
            Text("Connectors").font(.system(size: d.font, weight: .semibold)).foregroundStyle(captionColor)
            Spacer()
            Button { apply("cut_connectors_clear") } label: { Image(systemName: "arrow.uturn.backward") }
                .disabled(JSON.int(info, "connectors") == 0)
                .accessibilityLabel("Remove connectors")
                .accessibilityIdentifier("cut-remove-connectors")
            // render_flip_plane_button beside Remove connectors: disabled while editing with no connector.
            if let flip = info["flip_label"] as? String {
                Button(flip) { apply("cut_set", ["flip": true]) }
                    .buttonStyle(.bordered).smallControl()
                    .disabled(JSON.int(info, "connectors") == 0)
                    .accessibilityIdentifier("cut-flip")
            }
        }
        Text("Type").font(.system(size: d.smallFont))
        HStack(spacing: 12) {
            ForEach(Array(["Plug", "Dowel", "Snap"].enumerated()), id: \.offset) { i, l in
                Radio(on: type == i, title: l, d: d, id: "cut-type-\(i)") { apply("cut_connector_params", ["type": i]) }
            }
        }
        LabeledRow("Style", d) {
            menuPicker("Style", ["Prism", "Frustum"], JSON.int(p, "style"), id: "cut-style") { apply("cut_connector_params", ["style": $0]) }
        }
        .disabled(type != 0)
        LabeledRow("Shape", d) {
            menuPicker("Shape", ["Triangle", "Square", "Hexagon", "Circle"], JSON.int(p, "shape"), id: "cut-shape") { apply("cut_connector_params", ["shape": $0]) }
        }
        .disabled(type == 2)
        twoInput("Depth", p, "depth", "depth_tol", d)
        twoInput("Size", p, "size", "size_tol", d)
        LabeledRow("Rotation", d) {
            NumberField(value: JSON.double(p, "angle")) { apply("cut_connector_params", ["angle": $0]) }.frame(maxWidth: 110)
                .accessibilityIdentifier("cut-angle")
            Text("°").font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary)
        }
        if type == 2 {   // render_snap_specific_input: proportions of the radius, shown in percent
            percentInput("Bulge", p, "bulge", d)
            percentInput("Space", p, "space", d)
        }
        Divider()
        HStack(spacing: 8) {
            Shortcuts(rows: [("Tap", "Add connector"), ("Long press", "Remove connector"), ("Drag", "Move connector")], d: d)
            Spacer()
            Button("Confirm connectors") { apply("cut_connectors_edit", ["edit": false]) }
                .buttonStyle(.borderedProminent).smallControl()
                .flowTarget("cut-confirm-connectors") { apply("cut_connectors_edit", ["edit": false]) }
            Button("Cancel") { apply("cut_connectors_edit", ["edit": false, "cancel": true]) }
                .buttonStyle(.bordered).smallControl()
                .accessibilityIdentifier("cut-cancel-connectors")
        }
    }

    private func twoInput(_ label: String, _ p: [String: Any], _ k: String, _ tk: String, _ d: Density) -> some View {
        LabeledRow(label, d) {
            NumberField(value: JSON.double(p, k)) { apply("cut_connector_params", [k: $0]) }.accessibilityIdentifier("cut-\(k)")
            Text("±").font(.system(size: d.smallFont))
            NumberField(value: JSON.double(p, tk)) { apply("cut_connector_params", [tk: $0]) }.accessibilityIdentifier("cut-\(tk)")
            Text("mm").font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary)
        }
    }

    private func percentInput(_ label: String, _ p: [String: Any], _ k: String, _ d: Density) -> some View {
        LabeledRow(label, d) {
            NumberField(value: JSON.double(p, k) * 100) { apply("cut_connector_params", [k: $0 / 100]) }.frame(maxWidth: 110)
            Text("%").font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary)
        }
    }
}

/// The dovetail inputs (render_groove_two_float_input, render_groove_angle_input, render_groove_int_input).
private struct GrooveInputs: View {
    let groove: [String: Any]
    let d: Density
    let set: (String, Any) -> Void

    var body: some View {
        Divider()
        Text("Groove:").font(.system(size: d.smallFont)).foregroundStyle(captionColor).flowFrame("cut-groove")
        row("Depth", "depth", "mm", tol: "depth_tol")
        row("Width", "width", "mm", tol: "width_tol")
        row("Flap Angle", "flaps_angle", "°")
        row("Groove Angle", "angle", "°")
        Text("Multiple:").font(.system(size: d.smallFont)).foregroundStyle(captionColor)
        LabeledRow("Count", d) {
            NumberField(value: Double(JSON.int(groove, "count"))) { set("count", Int($0.rounded())) }.frame(maxWidth: 110)
                .accessibilityIdentifier("cut-groove-count")
        }
        LabeledRow("Gap", d) {
            NumberField(value: JSON.double(groove, "gap")) { set("gap", $0) }.frame(maxWidth: 110)
            Text("mm").font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary)
        }
        .disabled(JSON.int(groove, "count") <= 1)
        LabeledRow("Spacing", d) {
            Text(String(format: "%.2fmm", JSON.double(groove, "spacing"))).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
        }
    }

    private func row(_ label: String, _ k: String, _ unit: String, tol: String? = nil) -> some View {
        LabeledRow(label, d) {
            NumberField(value: JSON.double(groove, k)) { set(k, $0) }.accessibilityIdentifier("cut-groove-\(k)")
            if let tol {
                Text("±").font(.system(size: d.smallFont))
                NumberField(value: JSON.double(groove, tol)) { set(tol, $0) }
            }
            Text(unit).font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary)
        }
    }
}

/// A caption column and its controls, as the desktop's m_label_width rows.
private struct LabeledRow<Content: View>: View {
    let label: String
    let d: Density
    @ViewBuilder let content: () -> Content

    init(_ label: String, _ d: Density, @ViewBuilder content: @escaping () -> Content) {
        self.label = label
        self.d = d
        self.content = content
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(label).font(.system(size: d.smallFont)).frame(width: 96, alignment: .leading)
            content()
        }
    }
}

/// A check box as a button (bbl_checkbox). Not a Toggle: in this canvas overlay a tap on a SwiftUI
/// switch did nothing (GizmoPanelView's Uniform scale), while buttons take taps.
private struct CheckBox: View {
    let on: Bool
    let title: String
    let d: Density
    let id: String
    let change: (Bool) -> Void
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button { change(!on) } label: {
            Label(title, systemImage: on ? "checkmark.square.fill" : "square")
                .font(.system(size: d.smallFont))
                .frame(minHeight: d.isMac ? 24 : 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .foregroundStyle(enabled ? .primary : .secondary)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(on ? "On" : "Off")
        .flowTarget(id) { change(!on) }
    }
}

/// A radio button as a button (render_connect_type_radio_button).
private struct Radio: View {
    let on: Bool
    let title: String
    let d: Density
    let id: String
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            Label(title, systemImage: on ? "largecircle.fill.circle" : "circle")
                .font(.system(size: d.smallFont))
                .frame(minHeight: d.isMac ? 24 : 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .accessibilityAddTraits(on ? [.isButton, .isSelected] : .isButton)
        .accessibilityIdentifier(id)
    }
}

/// render_combo: a menu of the labels; the choice is its index.
private func menuPicker(_ title: String, _ labels: [String], _ selected: Int, id: String, pick: @escaping (Int) -> Void) -> some View {
    Picker(title, selection: Binding(get: { selected }, set: pick)) {
        ForEach(Array(labels.enumerated()), id: \.offset) { i, l in Text(l).tag(i) }
    }
    .labelsHidden().pickerStyle(.menu)
    .accessibilityIdentifier(id)
}

/// GLGizmoUtils::render_tooltip_button: the "?" that shows the gizmo's gestures (m_shortcuts_cut /
/// m_shortcuts_connector); on touch the left button is a tap and the right one a long press.
private struct Shortcuts: View {
    let rows: [(String, String)]
    let d: Density
    @State private var open = false

    var body: some View {
        Button { open.toggle() } label: { Image(systemName: "questionmark.circle") }
            .accessibilityLabel("Gestures")
            .popover(isPresented: $open) {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                        GridRow {
                            Text(r.0).font(.system(size: d.smallFont, weight: .semibold))
                            Text(r.1).font(.system(size: d.smallFont))
                        }
                    }
                }
                .padding(12)
                .presentationCompactAdaptation(.popover)
            }
    }
}

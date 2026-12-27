// OrcaSlicer for iPad: the Design tab's cards over the 3D view (T72): the open tool's fields (DesignPanel's option
// cards), text and drawings, the section view and the value box of a drawn dimension.
import SwiftUI

/// The control of one row of a tool card; `key` is the feature's field (CadDocument.hpp).
enum DesignField {
    case number(String, String), count(String, String), diameter(String, String), toggle(String, String)
    case choice(String, String, [String])
    /// XY, XZ, YZ: the tool's reference plane (`cad.tool.set base`).
    case base(String)
    case sketch(String, String, none: String?), sketches(String, String)
    case body(String, String, sheet: Bool, none: String?)
    case coord(String, String)
    case vector(String, String)
    /// The sketch plane's X or Y, or a line of the chosen sketch (`revolve_axis`, `revolve_axis_entity`).
    case axis(String)
    case picks([(String, String)])
    case standard
    case hint(String)

    private static let results = ["New body", "Join", "Cut", "Intersect"]

    /// DesignPanel::build_*_card, one list per tool; `f` holds the fields, for the rows that depend on a choice.
    static func rows(_ type: String, _ f: [String: Any]) -> [DesignField] {
        switch type {
        case "Extrude":
            let end = JSON.int(f, "extrude_end")
            return [.sketch("Sketch", "sketch_ref", none: "—"), .number("Extrude dist", "distance"),
                    .choice("End", "extrude_end", ["Blind", "Symmetric", "Two-sided", "Through all", "Up to face", "Up to vertex"])]
                + (end == 2 ? [.number("2nd dist", "distance2")] : [])
                + [.number("Taper (°)", "taper_deg"), .choice("Result", "mode", results), .toggle("Flip direction", "flip")]
        case "Fillet", "Chamfer":
            return [.choice("Edges", "face_group", ["Top", "Bottom", "Lateral", "All"]),
                    .number(type == "Fillet" ? "Size (r)" : "Size (dist)", "dressup_size"),
                    .hint("Tap edges to pick them, or take a group.")]
        case "Hole":
            return [.base("Hole plane"), .number("Diameter", "hole_diameter"), .toggle("Through", "hole_through")]
                + (JSON.bool(f, "hole_through") ? [] : [.number("Depth (blind)", "hole_depth")])
                + [.number("Pos X", "hole_x"), .number("Pos Y", "hole_y")]
        case "Thread":
            return [.base("Thread plane"), .standard, .diameter("Diameter", "thread_radius"), .number("Pitch", "thread_pitch"),
                    .number("Length", "thread_height"), .number("Thread depth", "thread_depth"), .number("Pos X", "thread_x"),
                    .number("Pos Y", "thread_y"), .toggle("Internal", "thread_internal")]
        case "Shell": return [.number("Thickness", "shell_thickness"), .hint("Pick a solid face to open it, then set the wall thickness.")]
        case "Revolve":
            return [.sketch("Sketch", "sketch_ref", none: nil), .number("Angle (°)", "revolve_angle"),
                    .axis("Axis"), .choice("Result", "mode", results), .toggle("Flip direction", "flip")]
        case "Sweep":
            return [.sketch("Profile", "sketch_ref", none: nil), .sketch("Path", "sweep_path_ref", none: "—"), .choice("Result", "mode", results)]
        case "Loft": return [.sketches("Profiles (check 2+, in order):", "loft_profile_refs"), .choice("Result", "mode", results), .toggle("Ruled (straight) sections", "loft_ruled")]
        case "Pattern":
            return [.choice("Type", "pattern_circular", ["Linear", "Circular"]), .count("Count", "pattern_count")]
                + (JSON.bool(f, "pattern_circular") ? [.number("Total angle (°)", "pattern_angle")]
                    : [.number("Spacing", "pattern_spacing"), .choice("Direction", "pattern_dir", ["Plane X", "Plane Y"])])
        case "Boolean":
            return [.choice("Operation", "mode", ["", "Join", "Subtract", "Intersect"]), .body("Target (kept)", "target_body", sheet: false, none: nil),
                    .body("Tool", "bool_tool_body", sheet: false, none: "—"), .number("Tolerance", "bool_tolerance"), .toggle("Keep tool body", "bool_keep_tool")]
        case "Cut": return [.body("Body", "target_body", sheet: false, none: nil), .base("Plane"), .number("Offset", "cut_offset"),
                            .toggle("Keep upper part", "cut_keep_upper"), .toggle("Keep lower part", "cut_keep_lower")]
        case "Plane": return plane(JSON.int(f, "plane_type"))
        case "Draft": return [.number("Angle (°)", "draft_angle"), .hint("Pick a side face, then set the draft angle.")]
        case "Transform":
            return [.body("Body", "target_body", sheet: false, none: nil), .vector("Translate", "xf_translate"), .vector("Rotate axis", "xf_axis"),
                    .number("Angle (°)", "xf_angle_deg"), .vector("Pivot", "xf_pivot"), .toggle("Keep original (make a copy)", "xf_copy")]
        case "Mirror": return [.body("Body", "target_body", sheet: false, none: nil), .base("Mirror plane"), .toggle("Keep original", "mirror_keep_original")]
        case "Thicken": return [.number("Thickness", "thicken_thickness"), .toggle("Flip direction", "thicken_flip"), .hint("Pick a solid face.")]
        case "Rib":
            return [.body("Target body", "target_body", sheet: false, none: nil), .sketch("Sketch", "rib_sketch_ref", none: nil),
                    .count("Entity index", "rib_entity"), .number("Thickness", "rib_thickness"), .number("Depth", "rib_depth")]
        case "Project":
            return [.body("Source body", "project_source_body", sheet: false, none: nil), .base("Target plane"), .hint("Pick a face to take only its edges.")]
        case "DeleteFace": return [.body("Body", "target_body", sheet: false, none: nil), .hint("Tap the faces to delete; tap one again to keep it.")]
        case "Helix":
            return [.number("Radius", "helix_radius"), .number("Pitch", "helix_pitch"), .number("Height", "helix_height"),
                    .number("Taper (°)", "helix_taper_deg"), .toggle("Left-handed", "helix_left_handed")]
        case "Axis":
            let type = JSON.int(f, "axis_type")
            return [.choice("Axis type", "axis_type", ["Two points", "Face normal", "Cylinder centerline", "Plane intersection", "Along edge"])]
                + (type == 0 ? [.vector("Point 1", "axis_p1"), .vector("Point 2", "axis_p2")]
                    : type == 3 ? [.choice("Plane A", "axis_plane_a", ["XY", "XZ", "YZ"]), .choice("Plane B", "axis_plane_b", ["XY", "XZ", "YZ"])]
                    : [.hint(type == 4 ? "Pick an edge." : "Pick a face.")])
        case "CoordSys":
            return [.choice("Type", "coordsys_type", ["Point + world", "Face + direction"]), .body("Body", "coordsys_body", sheet: false, none: "(all)")]
                + (JSON.int(f, "coordsys_type") == 0 ? [.vector("Point", "coordsys_point")]
                    : [.vector("X direction", "coordsys_x_hint"), .hint("Pick a face; an edge sets the in-plane direction.")])
        case "Mate":
            return [.choice("Kind", "mate_kind", ["Fastened", "Planar", "Revolute", "Slider", "Cylindrical"]), .hint(mates[min(4, max(0, JSON.int(f, "mate_kind")))]),
                    .coord("A (fixed)", "mate_cs_a"), .coord("B (moves)", "mate_cs_b"), .number("Offset", "mate_offset"),
                    .number("Angle (°)", "mate_angle"), .toggle("Flip (oppose z axes)", "mate_flip")]
        case "SurfaceExtrude": return [.sketch("Sketch", "sketch_ref", none: nil), .number("Distance", "distance")]
        case "SurfaceRevolve":
            return [.sketch("Sketch", "sketch_ref", none: nil), .number("Angle (°)", "revolve_angle"),
                    .axis("Axis"), .toggle("Flip direction", "flip")]
        case "SurfaceLoft": return [.sketches("Profiles (check 2+, in order):", "loft_profile_refs"), .toggle("Ruled (straight) sections", "loft_ruled")]
        case "SurfaceFill": return [.sketch("Sketch", "sketch_ref", none: nil), .hint("Fills the sketch's closed boundary with a smooth face.")]
        case "SurfaceOffset": return [.body("Sheet body", "target_body", sheet: true, none: nil), .number("Offset", "distance"),
                                      .hint("Offsets a sheet body's shell. Positive = outward, negative = inward.")]
        case "ThickenSurface": return [.body("Sheet body", "target_body", sheet: true, none: nil), .number("Thickness", "thicken_thickness"), .toggle("Flip direction", "thicken_flip")]
        case "Move": return [.hint("Drag the arrows and rings in the view, then confirm.")]
        default: return []
        }
    }

    private static let mates = ["Fastened: 6 DOF locked, B driven onto A exactly", "Planar: z aligned, offset distance; free in-plane slide",
                                "Revolute: axes collinear; free rotation about z", "Slider: orientation locked; free axial slide",
                                "Cylindrical: axes collinear; free spin and axial slide"]

    private static func plane(_ type: Int) -> [DesignField] {
        let kind = DesignField.choice("Plane type", "plane_type", ["Offset", "Angle", "Midplane", "Tangent", "Two edges", "Coincident"])
        let base = DesignField.choice("Base", "plane_base", ["XY", "XZ", "YZ"]), tilt = DesignField.choice("Tilt axis", "plane_axis", ["Base X", "Base Y"])
        let offset = DesignField.number("Offset", "plane_offset"), angle = DesignField.number("Angle (°)", "plane_angle_tilt")
        let size = [DesignField.number("Size U", "plane_u_size"), .number("Size V", "plane_v_size")]
        switch type {
        case 0: return [kind, base, offset, .picks([("Pick Face A", "face1")])] + size
        case 1: return [kind, base, tilt, angle, offset, .picks([("Pick Face A", "face1"), ("Pick Edge A", "edge1")])] + size
        case 2: return [kind, .picks([("Pick Face A", "face1"), ("Pick Face B", "face2")])] + size
        case 3: return [kind, angle, .picks([("Pick Face A", "face1")])] + size
        case 4: return [kind, .picks([("Pick Edge A", "edge1"), ("Pick Edge B", "edge2")])] + size
        default: return [kind, .picks([("Pick Face A", "face1")])] + size
        }
    }
}

/// The cards at the view's trailing edge: one at a time, as in the desktop's panel.
struct DesignToolCardView: View {
    @EnvironmentObject var design: DesignModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel

    var body: some View {
        if win.tab == .design {
            if design.toolOn { tool }
            else if design.textOpen || JSON.bool(design.art, "on") { DesignArtCard() }
            else if JSON.bool(design.section, "on") { section }
        }
    }

    private var fields: [String: Any] { JSON.dict(design.tool, "fields") }

    private var tool: some View {
        let t = design.tool, type = JSON.string(t, "type"), ok = JSON.bool(t, "ok"), status = JSON.string(t, "status")
        return DesignCard(title: JSON.string(t, "title", type), ok: ok, confirm: {
            Task {
                let r = await design.cad("tool.confirm")
                if let r, JSON.bool(r, "ok", true) { design.say("") }
            }
        }, cancel: { design.send("tool.cancel") }) {
            let rows = DesignField.rows(type, fields)
            ForEach(rows.indices, id: \.self) { row(rows[$0]) }
            if !status.isEmpty {
                Text(status).font(.footnote).foregroundStyle(ok ? Color.secondary : Color.red).fixedSize(horizontal: false, vertical: true)
                    .flowTarget("design-tool-status")
            }
        }
    }

    @ViewBuilder private func row(_ f: DesignField) -> some View {
        switch f {
        case .number(let label, let key):
            VStack(alignment: .trailing, spacing: 2) {
                line(label) {
                    DesignNumber(id: key, value: JSON.double(fields, key)) { design.set([key: $0]) }
                }
                if let e = bound[key] { Text("= \(e)").font(.caption).foregroundStyle(Theme.accent) }
            }
            .contextMenu {
                if JSON.int(design.tool, "index", -1) >= 0 {
                    Button("Set expression") { bind(label, key) }
                    if bound[key] != nil { Button("Clear expression") { setExpression(key, nil) } }
                }
            }
        case .diameter(let label, let key):
            line(label) { DesignNumber(id: key, value: 2 * JSON.double(fields, key)) { design.set([key: $0 / 2]) } }
        case .count(let label, let key):
            line(label) {
                let n = JSON.int(fields, key)
                Stepper("\(n)", value: Binding(get: { n }, set: { design.set([key: max(0, $0)]) }), in: 0...999).fixedSize()
            }
        case .toggle(let label, let key):
            Toggle(label, isOn: Binding(get: { JSON.bool(fields, key) }, set: { design.set([key: $0]) })).flowTarget("design-field-\(key)") {
                design.set([key: !JSON.bool(fields, key)])
            }
        case .choice(let label, let key, let names):
            let flag = fields[key] is Bool && key == "pattern_circular"
            menu(label, key, names.indices.filter { !names[$0].isEmpty }.map { ($0, names[$0]) },
                 flag ? (JSON.bool(fields, key) ? 1 : 0) : JSON.int(fields, key)) { design.set(flag ? [key: $0 == 1] : [key: $0]) }
        case .base(let label):
            menu(label, "base", [(0, "XY"), (1, "XZ"), (2, "YZ")], base) { design.send("tool.set", ["base": $0]) }
        case .sketch(let label, let key, let none):
            menu(label, key, (none.map { [(-1, $0)] } ?? []) + design.features(of: "Sketch").map { ($0.id, $0.name) }, JSON.int(fields, key, -1)) { design.set([key: $0]) }
        case .axis(let label):
            let lines = design.axisLines(of: JSON.int(fields, "sketch_ref", -1))
            let entity = JSON.int(fields, "revolve_axis_entity", -1)
            menu(label, "revolve_axis", [(-1, "Plane X"), (-2, "Plane Y")] + lines,
                 lines.contains { $0.0 == entity } ? entity : -1 - JSON.int(fields, "revolve_axis")) {
                design.set($0 < 0 ? ["revolve_axis": -1 - $0, "revolve_axis_entity": -1] : ["revolve_axis_entity": $0])
            }
        case .coord(let label, let key):
            menu(label, key, design.features(of: "CoordSys").map { ($0.id, $0.name) }, JSON.int(fields, key, -1)) { design.set([key: $0]) }
        case .body(let label, let key, let sheet, let none):
            let list = design.bodies.filter { !sheet || $0.sheet }.map { ($0.id, $0.name) }
            let now = JSON.int(fields, key, -1)
            menu(label, key, (none.map { [(-1, $0)] } ?? []) + list, now < 0 && none == nil ? list.last?.0 ?? -1 : now) { design.set([key: $0]) }
        case .sketches(let label, let key):
            let chosen = (fields[key] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
            Text(label)
            ForEach(design.features(of: "Sketch")) { s in
                let at = chosen.firstIndex(of: s.id)
                Button {
                    design.set([key: at == nil ? chosen + [s.id] : chosen.filter { $0 != s.id }])
                } label: {
                    HStack {
                        Image(systemName: at == nil ? "circle" : "\(min(50, (at ?? 0) + 1)).circle.fill")
                        Text(s.name)
                        Spacer()
                    }.contentShape(Rectangle())
                }.buttonStyle(.pointer)
            }
        case .vector(let label, let key):
            let v = JSON.doubles(fields, key) + [0, 0, 0]
            VStack(alignment: .leading, spacing: 4) {
                Text(label)
                HStack(spacing: 6) {
                    ForEach(0..<3, id: \.self) { i in
                        DesignNumber(id: "\(key)-\(i)", value: v[i]) { n in
                            var w = Array(v.prefix(3))
                            w[i] = n
                            design.set([key: w])
                        }
                    }
                }
            }
        case .picks(let list):
            let arm = JSON.string(design.tool, "arm")
            HStack {
                ForEach(list, id: \.1) { p in
                    Button(p.0) { design.send("tool.set", ["pick": p.1]) }.buttonStyle(.bordered).tint(arm == p.1 ? Theme.accent : nil)
                }
            }
        case .standard:
            line("Standard") {
                Menu {
                    Button("Custom") { design.send("tool.set", ["thread_standard": "Custom"]) }
                    ForEach(design.threads.filter { $0 != "Custom" }, id: \.self) { s in Button(s) { design.send("tool.set", ["thread_standard": s]) } }
                } label: { Text("Choose") }
            }
        case .hint(let text):
            Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func line<C: View>(_ label: String, @ViewBuilder _ control: () -> C) -> some View {
        HStack { Text(label); Spacer(minLength: 8); control() }
    }

    private func menu(_ label: String, _ key: String, _ items: [(Int, String)], _ now: Int, _ set: @escaping (Int) -> Void) -> some View {
        line(label) {
            Menu {
                ForEach(items, id: \.0) { i in
                    Button { set(i.0) } label: { if i.0 == now { Label(i.1, systemImage: "checkmark") } else { Text(i.1) } }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(items.first { $0.0 == now }?.1 ?? "—").lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2)
                }
            }
            .flowTarget("design-field-\(key)")
        }
    }

    /// The reference plane from the feature's plane: Z is XY, Y is XZ, X is YZ.
    private var base: Int {
        let n = JSON.doubles(JSON.dict(fields, "plane"), "normal").map(abs)
        guard n.count == 3 else { return 0 }
        return n[2] > 0.9 ? 0 : n[1] > 0.9 ? 1 : n[0] > 0.9 ? 2 : -1
    }

    // Expressions of a feature's fields ("Expression" on the desktop card; a long press on a number here).
    private var bound: [String: String] { JSON.dict(fields, "expr").compactMapValues { $0 as? String } }

    private func setExpression(_ key: String, _ text: String?) {
        var e = bound
        e[key] = text
        design.set(["expr": e])
    }

    private func bind(_ label: String, _ key: String) {
        design.ask = .init(title: label, message: "An expression over the variables, such as width / 2.",
                           fields: [.init(label: "Expression", text: bound[key] ?? "")]) { v in setExpression(key, v[0].isEmpty ? nil : v[0]) }
    }

    private var section: some View {
        let s = design.section, z = JSON.double(s, "z"), lo = JSON.double(s, "min"), hi = max(lo + 0.01, JSON.double(s, "max"))
        return DesignCard(title: "Section View", ok: true, confirm: nil, cancel: { design.send("view.section", ["on": false]) }) {
            line("Height") { DesignNumber(id: "section", value: z) { design.send("view.section", ["on": true, "z": $0]) } }
            Slider(value: Binding(get: { min(hi, max(lo, z)) }, set: { design.send("view.section", ["on": true, "z": $0]) }), in: lo...hi)
            Button("Flip Section") { design.send("view.section", ["on": true, "upper": !JSON.bool(s, "upper")]) }
        }
    }
}

/// The frame of a card: title, confirm (grey while the preview is invalid), cancel, and its rows.
struct DesignCard<Content: View>: View {
    let title: String
    let ok: Bool
    let confirm: (() -> Void)?
    let cancel: () -> Void
    @ViewBuilder let content: () -> Content
    @EnvironmentObject var density: DensityModel

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(title).font(.system(size: d.font, weight: .semibold)).lineLimit(1)
                Spacer(minLength: 8)
                Button(action: cancel) { Image(systemName: "xmark").frame(width: d.hit, height: d.hit) }
                    .accessibilityLabel("Cancel").flowTarget("design-card-cancel", cancel)
                if let confirm {
                    Button(action: confirm) { Image(systemName: "checkmark").fontWeight(.bold).frame(width: d.hit, height: d.hit) }
                        .disabled(!ok).accessibilityLabel("Confirm").flowTarget("design-card-confirm", confirm)
                }
            }
            ViewThatFits(in: .vertical) {
                rows
                ScrollView { rows }
            }
        }
        .font(.system(size: d.font))
        .padding(.horizontal, 12).padding(.bottom, 12).padding(.top, 4)
        .frame(width: d.isMac ? 270 : 300)
        .frame(maxHeight: 460)
        .fixedSize(horizontal: false, vertical: true)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
        .tint(Theme.accent)
    }

    private var rows: some View { VStack(alignment: .leading, spacing: 8) { content() } }
}

/// A number of a card: up to four decimals, sent on Return and when the field is left.
struct DesignNumber: View {
    let id: String
    let value: Double
    let commit: (Double) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    static func format(_ v: Double) -> String {
        var s = String(format: "%.4f", v)
        while s.hasSuffix("0") { s.removeLast() }
        if s.hasSuffix(".") { s.removeLast() }
        return s == "-0" ? "0" : s
    }

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
            .monospacedDigit().frame(minWidth: 56, idealWidth: 80, maxWidth: 88)
            .focused($focused)
            .onAppear { text = Self.format(value) }
            .onChange(of: value) { _, v in if !focused { text = Self.format(v) } }
            .onChange(of: focused) { _, on in if !on { send() } }
            .onSubmit(send)
            .numberSteps($text, focused: focused, commit: send)
            .flowTarget("design-field-\(id)")
    }

    private func send() {
        guard let v = Double(text.replacingOccurrences(of: ",", with: ".")) else { text = Self.format(value); return }
        if Self.format(v) != Self.format(value) { commit(v) }
    }
}

/// "Text" and "SVG": the words, the face and the size; the art itself is dragged in the view.
struct DesignArtCard: View {
    @EnvironmentObject var design: DesignModel
    @State private var text = ""
    @State private var font = ""

    var body: some View {
        let a = design.art, on = JSON.bool(a, "on"), words = design.textOpen
        DesignCard(title: words ? "Text" : JSON.string(a, "name", "SVG"), ok: on, confirm: {
            design.textOpen = false
            design.send("art.confirm")
        }, cancel: {
            design.textOpen = false
            if on { design.send("art.cancel") }
        }) {
            if words {
                TextField("Text", text: $text, axis: .vertical).textFieldStyle(.roundedBorder).onSubmit { send() }
                    .onChange(of: text) { _, _ in send() }
                    .accessibilityIdentifier("design-text")
                HStack {
                    Text("Font"); Spacer()
                    Menu(design.fonts.first { $0.path == font }?.name ?? "Default") {
                        Button("Default") { font = ""; send() }
                        ForEach(design.fonts, id: \.path) { f in Button(f.name) { font = f.path; send() } }
                    }
                }
                HStack {
                    Text("Height"); Spacer()
                    DesignNumber(id: "text-height", value: JSON.double(a, "height", 10)) { design.send("text", ["height": $0, "add": true]) }
                }
            }
            Text(on ? "Drag the artwork to place it, a corner to scale it." : "Type the text to place.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .task { await design.loadFonts() }
        .onAppear {
            text = JSON.string(a, "text")
            font = JSON.string(a, "font")
        }
    }

    private func send() {
        guard !text.isEmpty, text != JSON.string(design.art, "text") || font != JSON.string(design.art, "font") else { return }
        design.send("text", ["text": text, "font": font, "add": true])
    }
}

/// The box that asks for a length, a radius or an angle while drawing, at the core's place in the view.
struct DesignValueView: View {
    @EnvironmentObject var design: DesignModel
    @EnvironmentObject var win: WindowModel
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        let v = JSON.dict(design.sketch, "value")
        if win.tab == .design, JSON.bool(v, "open") {
            VStack(alignment: .leading, spacing: 4) {
                Text(JSON.string(v, "title")).font(.footnote).foregroundStyle(.secondary)
                HStack(spacing: 6) {
                    TextField("", text: $text).textFieldStyle(.roundedBorder).keyboardType(.numbersAndPunctuation)
                        .monospacedDigit().frame(width: 96).focused($focused).onSubmit(send)
                        .numberSteps($text, focused: focused)
                        .accessibilityIdentifier("design-value")
                    Button(action: send) { Image(systemName: "checkmark.circle.fill").font(.title2) }.accessibilityLabel("Set")
                        .flowTarget("design-value-ok", send)
                    Button { design.send("value.cancel") } label: { Image(systemName: "xmark.circle").font(.title2) }.accessibilityLabel("Cancel")
                        .flowTarget("design-value-cancel") { design.send("value.cancel") }
                }
                if !JSON.string(v, "error").isEmpty { Text(JSON.string(v, "error")).font(.footnote).foregroundStyle(.red) }
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .tint(Theme.accent)
            .onAppear { text = JSON.string(v, "text"); focused = true }
            .onChange(of: JSON.string(v, "text")) { _, t in text = t }
        }
    }

    private func send() { design.send("value", ["text": text]) }
}

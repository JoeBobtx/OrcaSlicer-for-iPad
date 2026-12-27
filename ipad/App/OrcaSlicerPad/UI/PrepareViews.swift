import SwiftUI

// Round 5b: the Prepare canvas's floating panels. Translated from the Android client
// (LucasCoraca/orcaslicer-android, AGPL-3.0): prepare/GizmoPanel.kt for the Move, Rotate and Scale
// number panels, PrepareScreen.kt and ContextMenu.kt's plate dialogs for the plate bar.

/// ColorRGBA::X / Y / Z: the axis captions are coloured like the grabbers (GizmoPanel.kt AXIS).
private let axisColors: [Color] = [Color(red: 1, green: 0.235, blue: 0.357), Color(red: 0.392, green: 0.784, blue: 0.094),
                                   Color(red: 0.184, green: 0.533, blue: 0.914)]

/// Move, Rotate and Scale as number panels: values from gizmo.info, edits through gizmo.input
/// (GizmoPanel.kt). The on-screen handles are a later round.
struct GizmoPanelView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @State private var info: [String: Any] = [:]
    /// Counts gizmo.info replies: each one rewrites the fields that are not being edited, so a
    /// relative field (World rotation, World scale) shows the core's 0 or 100 again once applied.
    @State private var loads = 0
    // The panel's coordinate system is app.gizmoCoords: "" until the opened tool's default_coords is read
    // (GLGizmoMove3D / GLGizmoScale3D::change_cs_by_selection), reset on a new object or part selection.
    @State private var uniform = true

    var body: some View {
        Group {
            if let g = win.gizmo, win.tab == .prepare { panel(g) }
        }
        .task(id: "\(win.gizmo ?? "")|\(app.gizmoCoords)|\(app.projectRevision)") {
            guard win.gizmo != nil else { return }
            let r = await app.gizmoInfo(coords: app.gizmoCoords.isEmpty ? nil : app.gizmoCoords)
            info = r
            loads += 1
            if app.gizmoCoords.isEmpty { app.gizmoCoords = JSON.string(r, "default_coords", "world") }
        }
        .onChange(of: app.selection) { _, _ in app.gizmoCoords = "" }   // change_cs_by_selection on a new selection
        .onChange(of: app.partSelection) { _, _ in app.gizmoCoords = "" }   // and on a part chosen in the list
        // gizmo.set has finished: read default_coords again from the tool the core has now opened (read before
        // it, the reply named the previous tool's choice).
        .onChange(of: app.gizmoRevision) { _, _ in app.gizmoCoords = "" }
        .onChange(of: win.gizmo) { _, g in
            app.gizmoCoords = ""
            win.panelFolded = false
            if g != "Cut" { app.cutEditing = false }
            let args = win.gizmoArgs
            win.gizmoArgs = [:]
            app.setGizmo(g, args)
        }
    }

    private func input(_ field: String, _ axis: Int, _ value: Double) {
        app.gizmoInput(field: field, axis: axis, value: value, coords: app.gizmoCoords.isEmpty ? JSON.string(info, "coords", "world") : app.gizmoCoords, uniform: uniform)
    }

    @ViewBuilder private func panel(_ g: String) -> some View {
        let d = density.current
        let handle = win.panelLow || !d.isMac
        let shut = win.panelFolded && handle
        let scrolls = [TextPanelView.gizmo, SvgPanelView.gizmo, "Texture displacement"].contains(g)
        VStack(spacing: 0) {
            if handle { PanelHandle(title: g) }
            PanelScroll(on: !scrolls) {
                VStack(alignment: .leading, spacing: 8) {
                    if g == "Cut" {
                        CutPanelView()   // its own title and buttons (Perform cut, Cancel), as the desktop's
                    } else if PaintPanelView.gizmos.contains(g) {
                        PaintPanelView(gizmo: g)   // T11: the painting gizmos
                    } else if g == "Simplify" {
                        SimplifyPanelView()   // T12 (UI/ToolPanels.swift)
                    } else if g == "Mesh boolean" {
                        MeshBooleanPanelView()
                    } else if g == "Brim ears" {
                        BrimEarsPanelView()
                    } else if g == LayersPanelView.gizmo {
                        LayersPanelView()   // T63 (UI/LayersPanel.swift)
                    } else if g == "Texture displacement" {
                        TextureDisplacementPanelView()   // UI/TextureDisplacementPanel.swift
                    } else if g == TextPanelView.gizmo {
                        TextPanelView()   // T13 (UI/TextPanel.swift)
                    } else if g == SvgPanelView.gizmo {
                        SvgPanelView()   // T13 (UI/SvgPanel.swift)
                    } else if g == "Measure" || g == "Assemble" {
                        MeasurePanelView(assembly: g == "Assemble")   // one view: the canvas labels stay on when switching
                    } else {
                        numberPanel(g, d)
                    }
                }
                .padding([.horizontal, .bottom], 12).padding(.top, handle ? 0 : 12)
            }
            // Folded (T77) the panel keeps its state, as the Android port's
            .frame(height: shut ? 0 : nil, alignment: .top).clipped()
            .opacity(shut ? 0 : 1).allowsHitTesting(!shut).accessibilityHidden(shut)
        }
        .frame(width: d.isMac ? 380 : 440)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
        .shadow(radius: 4)
        .environment(\.gizmoLoads, loads)
        .accessibilityIdentifier("gizmo-panel")
        .flowFrame("gizmo-panel")
    }

    @ViewBuilder private func numberPanel(_ g: String, _ d: Density) -> some View {
        HStack {
            Text(g).font(.system(size: d.font, weight: .semibold))
            Spacer()
            Button("Done") { win.gizmo = nil }.buttonStyle(.borderedProminent).smallControl()
                .accessibilityIdentifier("gizmo-done")
        }
        if g == "Lay on face" {
            // GLGizmoFlatten: the candidate faces are drawn on the object; a tap lays it on one.
            Text(app.selection.count == 1 ? "Tap a highlighted face to lay the object on it." : "Select one object to lay it on a face.")
                .font(.system(size: d.smallFont)).foregroundStyle(.secondary)
        } else if JSON.bool(info, "empty", true) {
            Text("Select an object to \(g.lowercased()) it.").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
        } else {
            header(g, d)
            rows(g, d)
        }
    }

    /// The coordinate system and the axis captions.
    private func header(_ g: String, _ d: Density) -> some View {
        let single = JSON.bool(info, "single"), part = JSON.bool(info, "part")
        return HStack(spacing: 4) {
            Group {
                if g != "Rotate" && single {
                    // World and Object for a whole object; World, Object and Part for a part (the core's
                    // "instance" and "local"). Several objects have World only.
                    Picker("", selection: $app.gizmoCoords) {
                        Text("World").tag("world")
                        Text("Object").tag("instance")
                        if part { Text("Part").tag("local") }
                    }
                    .labelsHidden().pickerStyle(.menu)
                } else {
                    Text("World").font(.system(size: d.smallFont))
                }
            }
            .frame(width: 96, alignment: .leading)
            ForEach(0..<3, id: \.self) { i in
                Text(["X", "Y", "Z"][i]).font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(axisColors[i]).frame(maxWidth: .infinity)
            }
            Color.clear.frame(width: 36, height: 1)
        }
    }

    @ViewBuilder private func rows(_ g: String, _ d: Density) -> some View {
        let single = JSON.bool(info, "single")
        switch g {
        case "Move":
            // A part in Object coordinates shows its offset in the object as Position.
            let relative = single && app.gizmoCoords != "world" && !app.gizmoCoords.isEmpty && !(JSON.bool(info, "part") && app.gizmoCoords == "instance")
            ValueRow(label: relative ? "Relative" : "Position", values: JSON.doubles(info, "position"), unit: "mm",
                     id: "move-position") { input("position", $0, $1) }
            HStack {
                Button("Drop") { input("drop", 0, 0) }.buttonStyle(.bordered).smallControl().accessibilityIdentifier("gizmo-drop")
                Spacer()
            }
            AlignSection()
        case "Rotate":
            // The reset icons as the desktop shows them: beside Relative while the rotation differs from the
            // one Rotate opened with (show_reset_relative), beside Absolute while it isn't zero.
            ValueRow(label: "Relative", values: JSON.doubles(info, "rotation"), unit: "°", id: "rotate-relative",
                     reset: single && JSON.bool(info, "show_reset_relative")
                        ? ("Reset current rotation to the value when open the rotation tool.", { input("reset_relative", 0, 0) }) : nil) { a, v in
                if v != 0 { input("rotation", a, v) }
            }
            if single {
                ValueRow(label: "Absolute", values: JSON.doubles(info, "absolute_rotation"), unit: "°", id: "rotate-absolute",
                         reset: JSON.bool(info, "show_reset_rotation", true)
                            ? ("Reset current rotation to real zeros.", { input("reset_rotation", 0, 0) }) : nil) { input("absolute_rotation", $0, $1) }
            }
        default:
            ValueRow(label: "Scale", values: JSON.doubles(info, "scale"), unit: "%", id: "scale-percent",
                     reset: single ? ("Reset scale", { input("reset_scale", 0, 0) }) : nil) { input("scale", $0, $1) }
            ValueRow(label: "Size", values: JSON.doubles(info, "size"), unit: "mm", id: "scale-size") { input("size", $0, $1) }
            // A check box, as GizmoPanel.kt's DeskCheck. Not a Toggle: in this canvas overlay a tap on a
            // SwiftUI switch did nothing (only a drag flipped it), while buttons take taps.
            Button { uniform.toggle() } label: {
                Label("Uniform scale", systemImage: uniform ? "checkmark.square.fill" : "square")
                    .font(.system(size: d.smallFont))
                    .frame(minHeight: d.isMac ? 24 : 44)   // a 44-point touch target in touch density
                    .contentShape(Rectangle())
            }
            .buttonStyle(.pointer)
            .accessibilityAddTraits(.isToggle)
            .accessibilityValue(uniform ? "On" : "Off")
            .accessibilityIdentifier("scale-uniform")
        }
    }
}

/// GizmoObjectManipulation's align section (GLGizmoAlignment), translated from the Android client's
/// AlignSection (GizmoPanel.kt): the reference (Selection, or Plate / Object), three align buttons under each
/// axis and the Distribute row. align.state says which buttons apply; a disabled one says why when tapped
/// (the desktop's tooltip); align.run aligns, one undo step.
private struct AlignSection: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @State private var parent = false
    @State private var st: [String: Any] = [:]

    var body: some View {
        let modes = st["modes"] as? [String] ?? []
        let toParent = JSON.bool(st, "parent")
        let d = density.current
        // A VStack, not a Group: an empty Group is no view, so its .task never ran and modes stayed empty.
        VStack(alignment: .leading, spacing: 6) {
            if !modes.isEmpty {
                Divider()
                // Nine buttons take the panel's whole width with touch (T76): their caption stands above them.
                let row = d.isMac ? AnyLayout(HStackLayout(spacing: 4)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                row {
                    Group {
                        if modes.count > 1 {
                            Picker("", selection: Binding(get: { toParent ? modes.count - 1 : 0 }, set: { parent = $0 == modes.count - 1 })) {
                                ForEach(Array(modes.enumerated()), id: \.offset) { i, m in Text(m).tag(i) }
                            }
                            .labelsHidden().pickerStyle(.menu)
                            .accessibilityIdentifier("align-reference")
                        } else {
                            Text(modes.first ?? "").font(.system(size: d.smallFont))
                        }
                    }
                    .fixedSize(horizontal: !d.isMac, vertical: false)
                    .frame(width: d.isMac ? 96 : nil, alignment: .leading)
                    HStack(spacing: d.isMac ? 4 : 0) {
                    // AlignType: CENTER_X 0, CENTER_Y 1, CENTER_Z 2, Y_MAX 3, Y_MIN 4, X_MAX 5, X_MIN 6, Z_MAX 7, Z_MIN 8
                    triple([(6, "align_x_min", "Align left"), (0, "align_x_center", "Align left-right center"), (5, "align_x_max", "Align right")], toParent)
                    triple([(4, "align_y_min", "Align front"), (1, "align_y_center", "Align front-back center"), (3, "align_y_max", "Align back")], toParent)
                    triple([(8, "align_z_min", "Align bottom"), (2, "align_z_center", "Align top-bottom center"), (7, "align_z_max", "Align top")], toParent)
                    if d.isMac { Color.clear.frame(width: 36, height: 1) }
                    }
                }
                if !toParent {
                    row {
                        Text(JSON.string(st, "distribute", "Distribute")).font(.system(size: d.smallFont)).frame(width: 96, alignment: .leading)
                        HStack(spacing: d.isMac ? 4 : 0) {
                        button(9, "distribute_x", "Distribute left-right", toParent).frame(maxWidth: .infinity)
                        button(10, "distribute_y", "Distribute front-back", toParent).frame(maxWidth: .infinity)
                        button(11, "distribute_z", "Distribute top-bottom", toParent).frame(maxWidth: .infinity)
                        if d.isMac { Color.clear.frame(width: 36, height: 1) }
                        }
                    }
                }
            }
        }
        .task(id: "\(app.projectRevision)|\(parent)") {
            st = (try? await app.engine.call("align.state", ["parent": parent])) ?? [:]
        }
    }

    private func triple(_ items: [(Int, String, String)], _ toParent: Bool) -> some View {
        HStack(spacing: 2) { ForEach(items, id: \.0) { t in button(t.0, t.1, t.2, toParent) } }.frame(maxWidth: .infinity)
    }

    private func button(_ type: Int, _ icon: String, _ tip: String, _ toParent: Bool) -> some View {
        let b = JSON.dict(JSON.dict(st, "buttons"), "\(type)")
        let enabled = JSON.bool(b, "enabled")
        return Button {
            if enabled {
                app.act("align.run", ["type": type, "parent": toParent])
            } else {
                let why = JSON.string(b, "why")
                app.toast(why.isEmpty ? tip : "\(tip)\n\(why)")
            }
        } label: {
            Image(icon).resizable().frame(width: 18, height: 18).padding(5).opacity(enabled ? 1 : 0.3)
        }
        .buttonStyle(.pointer).fingerRoom(w: 7)
        .accessibilityLabel(tip)
        .accessibilityIdentifier("align-\(type)")
    }
}

/// A label and three number fields; a field commits on Return or when it loses focus, only
/// when the value changed (GizmoPanel.kt ValueRow).
private struct ValueRow: View {
    let label: String
    let values: [Double]
    let unit: String
    let id: String
    var reset: (String, () -> Void)? = nil
    let commit: (Int, Double) -> Void
    @EnvironmentObject var density: DensityModel

    var body: some View {
        HStack(spacing: 4) {
            Text(label).font(.system(size: density.current.smallFont)).frame(width: 96, alignment: .leading)
            ForEach(0..<3, id: \.self) { i in
                NumberField(value: i < values.count ? values[i] : 0) { commit(i, $0) }
                    .accessibilityIdentifier("\(id)-\(i)")
            }
            Group {
                if let reset {
                    Button(action: reset.1) { Image(systemName: "arrow.uturn.backward") }.accessibilityLabel(reset.0)
                } else {
                    Text(unit).font(.system(size: density.current.smallFont - 1)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 36)
        }
    }
}

/// The panel's gizmo.info reply count (GizmoPanelView.loads).
private struct GizmoLoadsKey: EnvironmentKey { static let defaultValue = 0 }
private extension EnvironmentValues {
    var gizmoLoads: Int {
        get { self[GizmoLoadsKey.self] }
        set { self[GizmoLoadsKey.self] = newValue }
    }
}

/// A number field that commits on Return or focus loss when the value changed (also the Cut panel's).
struct NumberField: View {
    let value: Double
    let commit: (Double) -> Void
    @Environment(\.gizmoLoads) private var loads
    @State private var text = ""
    /// The last value sent: Return and the focus loss that follows must not send it twice
    /// (two gizmo.input calls, two undo steps).
    @State private var sent: Double?
    @FocusState private var focused: Bool

    var body: some View {
        TextField("", text: $text)
            .textFieldStyle(.roundedBorder)
            .keyboardType(.numbersAndPunctuation)
            .multilineTextAlignment(.trailing)
            .font(.system(size: 13).monospacedDigit())
            .focused($focused)
            .onAppear { text = Self.format(value) }
            .onChange(of: value) { _, v in sent = nil; if !focused { text = Self.format(v) } }
            // A reply with the same value (a relative field: 0° or 100% again) rewrites the text too,
            // as ObjectManipulation does after applying: typed "30" must not stay as if it were the state.
            .onChange(of: loads) { _, _ in sent = nil; if !focused { text = Self.format(value) } }
            .onSubmit(send)
            .onChange(of: focused) { _, f in if !f { send() } }
            .numberSteps($text, by: .fixed(1), focused: focused, commit: send)
    }

    private func send() {
        guard let v = Double(text.replacingOccurrences(of: ",", with: ".")) else { text = Self.format(value); return }
        if abs(v - value) > 1e-6 && sent != v { sent = v; commit(v) }
    }

    /// Two decimals, never "-0.00".
    static func format(_ v: Double) -> String {
        let r = (v * 100).rounded() / 100
        return String(format: "%.2f", r == 0 ? 0 : r)
    }
}

/// The plates: one chip per plate (tap selects it; its menu has the plate's on-bed icons:
/// Arrange, Auto orient, Lock, Rename, Delete), Add plate, and Move to this plate for the selection.
struct PlateBarView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @EnvironmentObject var actions: WindowActions
    @State private var renaming: PlateItem?
    @State private var newName = ""

    /// Preview: the chips only pick which plate's toolpaths show (no plate menu, no Add plate).
    private var preview: Bool { win.tab == .preview }

    var body: some View {
        if (win.tab == .prepare || (preview && app.plates.count > 1)) && !app.plates.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    // T34: 2.5.1's plate toolbar opens with the all-plates stats item (more than one plate with objects)
                    if preview && app.allPlatesStats.showItem { AllPlatesStatsChip() }
                    ForEach(app.plates) { p in
                        if preview {
                            Button { app.previewPlate(p.id) } label: { chipLabel(p) }
                                .buttonStyle(.pointer)
                                .accessibilityIdentifier("plate-\(p.id)")
                        } else {
                            chip(p)
                        }
                    }
                    if !preview {
                        Button { app.addPlate() } label: {
                            Image("toolbar_add_plate").resizable().frame(width: 22, height: 22).padding(6)
                        }
                        .buttonStyle(.pointer)
                        .disabled(!app.canAddPlate)   // PartPlateList's maximum (plates_max)
                        .accessibilityLabel("Add plate")
                        .accessibilityIdentifier("plate-add")
                    }
                }
                .padding(6)
            }
            .frame(maxWidth: 560)
            .fixedSize(horizontal: true, vertical: false)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .alert("Edit Plate Name", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Plate name", text: $newName).accessibilityIdentifier("plate-name-field")
                Button("OK") { if let p = renaming { app.renamePlate(p.id, newName) }; renaming = nil }
                Button("Cancel", role: .cancel) { renaming = nil }
            }
        }
    }

    private func chip(_ p: PlateItem) -> some View {
        Menu {
            PlateMenuItems(p: p) { newName = p.name; renaming = p }
        } label: {
            chipLabel(p)
        } primaryAction: {
            app.selectPlate(p.id)
        }
        .menuOrder(.priority)   // Arrange nearest the finger, Delete farthest (a long press lifts over the nearest item)
        .accessibilityIdentifier("plate-\(p.id)")
    }

    /// The plate's number and name, its object count and lock mark (T26: no outside mark, as 2.5.1); in Preview, a
    /// plate that is not sliced yet is dimmed.
    private func chipLabel(_ p: PlateItem) -> some View {
        let current = p.id == app.currentPlate
        return HStack(spacing: 4) {
            if p.locked { Image(systemName: "lock.fill").font(.system(size: 11)) }
            Text(p.title).font(.system(size: density.current.smallFont, weight: current ? .semibold : .regular)).lineLimit(1)
            if p.count > 0 { Text("\(p.count)").font(.system(size: 10)).foregroundStyle(current ? .white.opacity(0.8) : .secondary) }
        }
        .foregroundStyle(current ? .white : .primary)
        .padding(.horizontal, 10).frame(height: density.current.isMac ? 26 : 34)
        .background(current ? Theme.accent : Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
        .opacity(preview && !p.sliced && !current ? 0.5 : 1)
    }
}

/// The plate menu of the plate chip and the object list's plate rows, in the order of the desktop's
/// (MenuFactory::create_plate_menu) and with its enable rules. Its core items (Delete All, Order By, Fix All,
/// Add, Reload All) run the core's plate menu ids on that plate made current, as menu.get {plate} does on the
/// canvas; the app's own plate icons (settings, move to front) and Duplicate come last.
struct PlateMenuItems: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var actions: WindowActions
    let p: PlateItem
    let rename: () -> Void

    private static let orders = [("name", "Name"), ("filament", "Filament"), ("height", "Height"), ("size", "Size")]
    private static let shapes = ["Cube", "Cylinder", "Sphere", "Cone", "Disc", "Torus"]
    private static let handy = [("orca_cube", "Orca Cube"), ("orcasliced_combo", "OrcaSliced Combo"), ("orca_badge", "Orca Badge"),
                                ("orca_tolerance_test", "Orca Tolerance Test"), ("3dbenchy", "3DBenchy"), ("cali_cat", "Cali Cat"),
                                ("autodesk_fdm_test", "Autodesk FDM Test"), ("voron_cube", "Voron Cube"), ("stanford_bunny", "Stanford Bunny"),
                                ("orca_string_hell", "Orca String Hell")]

    var body: some View {
        let has = p.count > 0, any = app.hasObjects, many = app.plates.count > 1
        Button { app.selectPlate(p.id); app.selectAll() } label: { Label("Select All", systemImage: "checkmark.circle") }
            .disabled(!has)
        Button { app.selectAll(allPlates: true) } label: { Label("Select All Plates", systemImage: "checkmark.circle.fill") }
            .disabled(!(any && many))   // also disabled with one plate (can_delete_plate)
        Divider()
        Button(role: .destructive) { actions.plateMenu(p.id, "plate:delete_all") } label: { Label("Delete All", systemImage: "trash") }
            .disabled(!has)
        Divider()
        Button { app.arrange(plate: p.id) } label: { Label("Arrange", image: "toolbar_arrange") }
            .disabled(!has || p.locked)
        Button { app.orient(plate: p.id) } label: { Label("Auto Rotate", image: "toolbar_orient") }
            .disabled(!has || p.locked)
        Menu {
            ForEach(Self.orders, id: \.0) { o in Button(o.1) { actions.plateMenu(p.id, "order:\(o.0)") }.disabled(!has) }
            Divider()
            Menu("All Plates") {
                ForEach(Self.orders, id: \.0) { o in Button(o.1) { actions.plateMenu(p.id, "order_all:\(o.0)") } }
            }
            .disabled(!many)
        } label: { Label("Order By", systemImage: "arrow.up.arrow.down") }
        Menu {
            Button("Fix All") { actions.plateMenu(p.id, "plate:fix_all") }.disabled(!has)
            Button("Fix All Plates") { actions.plateMenu(p.id, "plate:fix_all_plates") }.disabled(!any)
        } label: { Label("Modify", systemImage: "wrench") }
        .disabled(!any)
        Divider()
        Button(action: rename) { Label("Edit Plate Name", systemImage: "pencil") }
        Button { app.lockPlate(p.id, !p.locked) } label: { Label(p.locked ? "Unlock" : "Lock", systemImage: p.locked ? "lock.open" : "lock") }
        Button(role: .destructive) { app.deletePlate(p.id) } label: { Label("Delete Plate", systemImage: "trash") }
            .disabled(!many)
        Divider()
        Menu {
            ForEach(Self.shapes, id: \.self) { s in Button(s) { actions.plateMenu(p.id, "add:invalid:\(s)") } }
        } label: { Label("Add Primitive", systemImage: "cube") }
        Menu {
            ForEach(Self.handy, id: \.0) { h in Button(h.1) { actions.plateMenu(p.id, "handy:\(h.0)") } }
        } label: { Label("Add Handy models", systemImage: "shippingbox") }
        Button { app.selectPlate(p.id); actions.importModels() } label: { Label("Add Models", systemImage: "plus.square.on.square") }
        Divider()
        Button { actions.plateMenu(p.id, "plate:reload_all") } label: { Label("Reload All", systemImage: "arrow.clockwise") }
            .disabled(!has)
        Divider()
        // Plater::replace_all_with_stl with the plate selected (no objects): every volume from the file of its name
        Button { app.deselectAll(); actions.plateMenu(p.id, "replace_all") } label: {
            Label("Replace all with 3D files...", systemImage: "arrow.triangle.2.circlepath")
        }
        Divider()
        // The app's own: the plate's icons (PartPlate settings, move to front), the selection, Duplicate.
        Button { actions.plateIcon("settings", plate: p.id) } label: { Label("Plate Settings…", systemImage: "slider.horizontal.3") }
            .accessibilityIdentifier("plate-settings-\(p.id)")
        if app.filamentMap != nil {
            Button { actions.plateIcon("filament_map", plate: p.id) } label: { Label("Filament grouping…", systemImage: "arrow.left.arrow.right") }
        }
        Button { actions.plateIcon("move_front", plate: p.id) } label: { Label("Move plate to the front", systemImage: "arrow.left.to.line") }
            .disabled(p.id == 0)
        Button { app.moveSelection(toPlate: p.id) } label: { Label("Move selection to this plate", systemImage: "arrow.right.square") }
            .disabled(!app.hasSelection)
        Button { app.act("plate.duplicate", ["plate": p.id]) } label: { Label("Duplicate plate", systemImage: "plus.square.on.square") }
            .disabled(!app.canAddPlate)
    }
}

/// T77: the strip on top of a tool's panel. A tap, or a drag towards the edge the panel stands at, folds the panel to
/// this strip with the tool's name, so the model under it can be reached; another one opens it again.
private struct PanelHandle: View {
    let title: String
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel

    var body: some View {
        let folded = win.panelFolded, d = density.current
        let flip = { win.panelFolded.toggle() }
        ZStack {
            Capsule().fill(Color(uiColor: .tertiaryLabel)).frame(width: 40, height: 5)
            HStack {
                if folded { Text(title).font(.system(size: d.font, weight: .semibold)) }
                Spacer()
                Image(systemName: folded == win.panelLow ? "chevron.up" : "chevron.down")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 14)
        }
        .frame(height: d.isMac ? 24 : folded ? 44 : 28)
        // A finger's 44 pt reach down between the panel's first row, whose own buttons lie above it
        .contentShape(Rectangle().size(width: d.isMac ? 380 : 440, height: d.isMac ? 24 : 44))
        .hoverEffect(.highlight)
        // Not a Button: that also acts at the end of a drag
        .onTapGesture(perform: flip)
        .gesture(DragGesture(minimumDistance: 12).onEnded { g in
            let y = g.translation.height
            if abs(y) > 20 { win.panelFolded = (y > 0) == win.panelLow }
        })
        .tip(folded ? "Show the tool's settings" : "Hide the tool's settings")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(folded ? "Show the tool's settings" : "Hide the tool's settings")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { flip() }
        .flowTarget("gizmo-fold", flip)
    }
}

/// T77: a panel as high as its rows where there is room, and scrolling where there is not (a short window, the keyboard).
private struct PanelScroll<Rows: View>: View {
    let on: Bool   // false: the panel has its own scrolling part
    @ViewBuilder let rows: Rows
    @State private var height: CGFloat = 0

    var body: some View {
        if on {
            ScrollView {
                rows.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(idealHeight: height, maxHeight: height)
        } else {
            rows
        }
    }
}

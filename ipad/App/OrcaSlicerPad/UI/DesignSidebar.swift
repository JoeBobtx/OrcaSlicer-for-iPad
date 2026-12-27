// OrcaSlicer for iPad: the Design tab's sidebar (T72): the document's buttons, the feature tree, bodies, variables and,
// while a sketch is open, its constraints. The other canvas tabs keep SidebarView.
import SwiftUI

/// The sidebar column's content for the tab.
struct SidebarColumn: View {
    @EnvironmentObject var win: WindowModel
    var body: some View {
        if win.tab == .design { DesignSidebar() } else { SidebarView() }
    }
}

struct DesignSidebar: View {
    @EnvironmentObject var design: DesignModel
    @EnvironmentObject var density: DensityModel
    @State private var clearing = false
    @State private var texts: [String] = []

    var body: some View {
        let d = density.current
        VStack(spacing: 0) {
            document(d)
            if !design.note.isEmpty {
                Text(design.note).font(.system(size: d.smallFont)).foregroundStyle(design.noteIsError ? Color.red : .secondary)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 12).padding(.vertical, 6)
                    .flowTarget("design-note")
            }
            List {
                if design.sketching { constraints(d) }
                features(d)
                bodies(d)
                variables(d)
            }
            .listStyle(.sidebar)
            .environment(\.defaultMinListRowHeight, d.hit)
        }
        .font(.system(size: d.font))
        .background(Theme.sidebarBackground)
        .tint(Theme.accent)
        .alert(design.ask?.title ?? "", isPresented: Binding(get: { design.ask != nil }, set: { if !$0 { design.ask = nil } }), presenting: design.ask) { a in
            ForEach(a.fields.indices, id: \.self) { i in
                TextField(a.fields[i].label, text: Binding(get: { i < texts.count ? texts[i] : a.fields[i].text }, set: { t in
                    if texts.count != a.fields.count { texts = a.fields.map(\.text) }
                    texts[i] = t
                }))
            }
            Button("OK") { a.done(texts.count == a.fields.count ? texts : a.fields.map(\.text)); texts = [] }
            Button("Cancel", role: .cancel) { texts = [] }
        } message: { a in if !a.message.isEmpty { Text(a.message) } }
        .confirmationDialog("New Design", isPresented: $clearing) {
            Button("Clear the feature tree", role: .destructive) { design.send("clear") }
        } message: { Text("The design's features and bodies are removed.") }
    }

    private func document(_ d: Density) -> some View {
        HStack(spacing: 2) {
            icon("design_new", "New Design", d, id: "new") { if design.features.isEmpty { design.send("clear") } else { clearing = true } }
            Menu {
                Button { design.importModel(step: true) } label: { Label("Import STEP", image: "design_step") }
                Button { design.importModel(step: false) } label: { Label("Import mesh (STL/OBJ)", image: "design_import_mesh") }
            } label: { OrcaIcon("design_import_mesh", size: d.icon).frame(width: d.hit, height: d.hit) }
            .accessibilityLabel("Import").flowTarget("design-import")
            icon("design_export", "Export STEP", d, id: "export", enabled: !design.bodies.isEmpty) { design.exportStep() }
            Spacer()
            Menu {
                Button("As separate objects") { design.commit(assembly: false) }
                Button("As one object") { design.commit(assembly: true) }
            } label: { Text("Commit to Plate").fontWeight(.medium).frame(minHeight: d.hit) }
            .disabled(design.bodies.isEmpty || design.sketching)
            .flowTarget("design-commit") { design.commit(assembly: false) }
        }
        .padding(.horizontal, 10).padding(.vertical, 4)
    }

    private func icon(_ name: String, _ label: String, _ d: Density, id: String, enabled: Bool = true, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { OrcaIcon(name, size: d.icon, enabled: enabled).frame(width: d.hit, height: d.hit) }
            .buttonStyle(.pointer).disabled(!enabled).tip(label).accessibilityLabel(label).flowTarget("design-\(id)", action)
    }

    // MARK: Feature tree

    private func features(_ d: Density) -> some View {
        let list = design.features
        return Section("Feature tree") {
            fixedRow("Origin", "design_plane", "planes", d)
            fixedRow("Bed", "design_bed", "bed", d)
            if list.isEmpty { Text("Nothing here yet").foregroundStyle(.secondary) }
            ForEach(list) { f in
                HStack(spacing: 8) {
                    OrcaIcon(Self.symbol(f.type), size: d.smallIcon, enabled: f.on)
                    Text(f.name).foregroundStyle(f.on ? .primary : .secondary).strikethrough(!f.on).lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
                .onTapGesture(count: 2) { design.edit(f) }
                .onTapGesture { design.select(design.feature == f.id ? nil : f) }
                .listRowBackground(design.feature == f.id ? Theme.accent.opacity(0.2) : nil)
                .contextMenu { featureMenu(f, count: list.count) }
                .swipeActions { Button("Delete", role: .destructive) { design.send("feature.remove", ["index": f.id]) } }
                .flowTarget("design-feature-\(f.id)") { design.select(f) }
            }
        }
    }

    /// The tree's two rows that are no features: the origin planes and the bed, each with its eye.
    private func fixedRow(_ name: String, _ icon: String, _ what: String, _ d: Density) -> some View {
        let on = design.shows(what)
        return HStack(spacing: 8) {
            OrcaIcon(icon, size: d.smallIcon, enabled: on)
            Text(name).foregroundStyle(on ? .primary : .secondary)
            Spacer(minLength: 0)
            Button { design.toggleShown(what) } label: {
                OrcaIcon(on ? "design_eye" : "design_eye_off", size: d.smallIcon).frame(width: d.hit, height: d.hit)
            }
            .buttonStyle(.pointer).accessibilityLabel(on ? "Hide" : "Show")
            .flowTarget("design-show-\(what)") { design.toggleShown(what) }
        }
    }

    @ViewBuilder private func featureMenu(_ f: DesignModel.Feature, count: Int) -> some View {
        Button { design.edit(f) } label: { Label("Edit", image: "design_edit") }
        Button("Rename") { design.rename(f) }
        Button { design.send("feature.move", ["index": f.id, "delta": -1]) } label: { Label("Move up", image: "design_moveup") }.disabled(f.id == 0)
        Button { design.send("feature.move", ["index": f.id, "delta": 1]) } label: { Label("Move down", image: "design_movedown") }.disabled(f.id == count - 1)
        Button { design.send("feature.enable", ["index": f.id, "enabled": !f.on]) } label: {
            Label(f.on ? "Hide" : "Show", image: f.on ? "design_eye_off" : "design_eye")
        }
        Button { design.select(f); design.zoom(selection: true) } label: { Label("Zoom to selection", image: "design_zoom") }
        Button(role: .destructive) { design.send("feature.remove", ["index": f.id]) } label: { Label("Delete", image: "design_delete") }
    }

    private static let icons = ["Fillet": "design_filletedge", "DeleteFace": "design_dressup", "CoordSys": "design_point", "Transform": "design_move", "Import": "design_step",
                                "SurfaceExtrude": "design_surface", "SurfaceRevolve": "design_surface", "SurfaceLoft": "design_surface",
                                "SurfaceFill": "design_surface", "SurfaceOffset": "design_surface", "ThickenSurface": "design_thicken",
                                "Axis": "design_line", "Helix": "design_thread", "Project": "design_plane", "Mate": "design_constrain"]
    static func symbol(_ type: String) -> String { icons[type] ?? "design_" + type.lowercased() }

    // MARK: Bodies

    private func bodies(_ d: Density) -> some View {
        let picked = design.pickedBody
        return Section("Bodies") {
            ForEach(design.bodies) { b in
                HStack(spacing: 8) {
                    if b.color.count >= 3 {
                        Circle().fill(Color(red: b.color[0], green: b.color[1], blue: b.color[2])).frame(width: d.smallIcon * 0.8, height: d.smallIcon * 0.8)
                    } else { OrcaIcon(b.sheet ? "design_surface" : "design_loft", size: d.smallIcon) }
                    Text(b.label).foregroundStyle(b.hidden ? .secondary : .primary).lineLimit(1)
                    Spacer(minLength: 0)
                    Button { design.send("body.set", ["index": b.id, "hidden": !b.hidden]) } label: {
                        OrcaIcon(b.hidden ? "design_eye_off" : "design_eye", size: d.smallIcon).frame(width: d.hit, height: d.hit)
                    }
                    .buttonStyle(.pointer).accessibilityLabel(b.hidden ? "Show" : "Hide")
                }
                .contentShape(Rectangle())
                .onTapGesture { design.send("view.select", ["body": b.id]) }
                .listRowBackground(picked?.id == b.id ? Theme.accent.opacity(0.2) : nil)
                .contextMenu {
                    Button("Rename") { design.rename(b) }
                    Button("Color") { design.pickColor(b) }
                    Button { design.send("move", ["body": b.id]) } label: { Label("Move", image: "design_move") }
                    Button("Mass properties") { design.massProperties(b) }
                    Button("Check interference") { design.checkInterference() }.disabled(design.bodies.count < 2)
                    Button(role: .destructive) { design.delete(b) } label: { Label("Delete", image: "design_delete") }
                }
                .flowTarget("design-body-\(b.id)") { design.send("view.select", ["body": b.id]) }
            }
        }
    }

    // MARK: Variables and constraints

    private func variables(_ d: Density) -> some View {
        Section("Variables") {
            ForEach(design.variables, id: \.name) { v in
                HStack {
                    Text(v.name)
                    Spacer()
                    Text(v.expr).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .onTapGesture { design.editVariable(v.name, v.expr) }
                .swipeActions { Button("Delete", role: .destructive) { design.send("remove_variable", ["name": v.name]) } }
                .contextMenu {
                    Button("Edit variable") { design.editVariable(v.name, v.expr) }
                    Button("Delete variable", role: .destructive) { design.send("remove_variable", ["name": v.name]) }
                }
            }
            Button { design.editVariable() } label: { Label("Add variable", systemImage: "plus") }.flowTarget("design-add-variable") { design.editVariable() }
        }
    }

    private func constraints(_ d: Density) -> some View {
        let list = design.constraints, chosen = JSON.int(design.sketch, "selected_constraint", -1)
        let solve = JSON.dict(design.sketch, "solve")
        return Section("Constraints") {
            if list.isEmpty { Text("No constraints yet").foregroundStyle(.secondary) }
            else if JSON.bool(solve, "any") {
                let dof = JSON.int(solve, "dof")
                Text(!JSON.bool(solve, "ok") ? "The constraints conflict" : dof == 0 ? "Fully constrained" : "\(dof) degrees of freedom left")
                    .font(.system(size: d.smallFont)).foregroundStyle(JSON.bool(solve, "ok") ? Color.secondary : .red)
            }
            ForEach(list) { c in
                HStack {
                    Text(c.name)
                    Spacer()
                    if c.value != 0 { Text(DesignNumber.format(c.value)).foregroundStyle(.secondary) }
                }
                .contentShape(Rectangle())
                .onTapGesture { design.send("sketch.constraint.select", ["index": c.id]) }
                .listRowBackground(chosen == c.id ? Theme.accent.opacity(0.2) : nil)
                .swipeActions { Button("Delete", role: .destructive) { design.send("sketch.constraint.remove", ["index": c.id]) } }
                .contextMenu { Button("Delete constraint", role: .destructive) { design.send("sketch.constraint.remove", ["index": c.id]) } }
            }
        }
    }
}

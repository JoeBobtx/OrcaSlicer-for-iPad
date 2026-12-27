import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Round 6 T13: the SVG tool, OrcaSlicer 2.5.1 GLGizmoSVG::draw_window (the desktop draws it in ImGui). The core's
// SvgGizmo (svg.open / state / set / file) keeps the edited volume and its shape; the 3D view's drags go to the core
// too: the rotation ring's grabber turns the SVG, a drag on the SVG slides it over the object's surface.

extension ToolState {
    static let svg = ToolState()
}

/// What the panel keeps between replies: the SVG volume being edited ([obj, vol]), to tell a selection of another
/// SVG from the same one.
@MainActor final class SvgPanelModel: ObservableObject {
    static let shared = SvgPanelModel()
    var edited: [Int]?
}

/// GLGizmoSVG::create_volume's choose_svg_file and draw_filename's Change file / Save as: the system picker for one
/// .svg. The core keeps the path (the panel's file name, Reload), so the pick is copied into the app's caches
/// (Caches/SVG/<time>/<name>, the name kept) where the core can read it again.
@MainActor final class SvgFilePicker: NSObject, UIDocumentPickerDelegate {
    static let shared = SvgFilePicker()
    /// The scripted flow's file in place of the system picker (a flow cannot drive it); used once.
    static var testPick: URL?
    private var picked: ((URL) -> Void)?
    private var exported: (() -> Void)?

    private static func folder() -> URL? {
        let fm = FileManager.default
        let dir = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("SVG").appendingPathComponent(String(Int(Date().timeIntervalSince1970 * 1000)))
        return (try? fm.createDirectory(at: dir, withIntermediateDirectories: true)) != nil ? dir : nil
    }

    /// A copy of `url` in the caches (security-scoped when the picker gave the original).
    static func cacheCopy(_ url: URL) -> URL? {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard let dir = folder() else { return nil }
        let copy = dir.appendingPathComponent(url.lastPathComponent)
        return (try? FileManager.default.copyItem(at: url, to: copy)) != nil ? copy : nil
    }

    /// One .svg from the Files picker (or the flow's file), as a copy in the caches.
    func pick(from vc: UIViewController, _ done: @escaping (URL) -> Void) {
        if let u = Self.testPick {
            Self.testPick = nil
            if let c = Self.cacheCopy(u) { done(c) }
            return
        }
        picked = done
        exported = nil
        let p = UIDocumentPickerViewController(forOpeningContentTypes: [.svg], asCopy: true)
        p.delegate = self
        vc.present(p, animated: true)
    }

    /// Save as: the file's data written under `name` in the caches, then the Files export sheet; `done` with the
    /// cache copy's path once it was saved (the readable copy becomes the volume's source, as the saved file does).
    func export(_ data: String, name: String, from vc: UIViewController, _ done: @escaping (URL) -> Void) {
        guard let dir = Self.folder() else { return }
        let url = dir.appendingPathComponent(name.isEmpty ? "shape.svg" : name)
        guard (try? data.write(to: url, atomically: true, encoding: .utf8)) != nil else { return }
        picked = nil
        exported = { done(url) }
        let p = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
        p.delegate = self
        vc.present(p, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if let e = exported { exported = nil; e(); return }
        guard let done = picked, let url = urls.first else { return }
        picked = nil
        if let c = Self.cacheCopy(url) { done(c) }
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        picked = nil
        exported = nil
    }
}

extension MainViewController {
    /// Add part / negative part / modifier ▸ SVG, Add ▸ SVG on the empty canvas, and the toolbar's SVG without an SVG
    /// selected (GLGizmoSVG::create_volume): the file first, then the core embosses it as that volume type
    /// (gizmo.set "SVG" {path, type, x, y}) and the tool opens on it. A cancelled picker adds nothing.
    func addSVG(_ args: [String: Any]) {
        SvgFilePicker.shared.pick(from: topPresenter) { [weak self] url in
            var a = args
            a["path"] = url.path
            self?.openGizmo(SvgPanelView.gizmo, a)
        }
    }
}

/// GLGizmoSVG::draw_window: the shape's preview, the file name with its warning, Reload and the file menu (Change
/// file, Forget the file path, Bake, Save as), then Depth, Size (width x height with the ratio lock, Reset scale), Use
/// surface, From surface, Rotation (with keep up), Mirror, Face the camera, and the operation (join / cut / modifier,
/// unless the SVG is the object's only part); "?" (the drags) and Done.
struct SvgPanelView: View {
    /// The core's name for the tool (gizmo.set).
    static let gizmo = "SVG"

    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @EnvironmentObject var actions: WindowActions
    @ObservedObject private var tool = ToolState.svg
    @ObservedObject private var model = SvgPanelModel.shared
    @State private var help = false
    @State private var wasActive = false
    /// gizmoRevision when the panel appeared: a state read after the core opened the tool that has no SVG closes it.
    @State private var openRevision = 0

    private var s: [String: Any] { tool.s }
    private var active: Bool { JSON.bool(s, "active") }
    private func label(_ k: String, _ fallback: String) -> String {
        let v = JSON.string((s["labels"] as? [String: Any]) ?? [:], k)
        return v.isEmpty ? fallback : v
    }
    private var units: String { JSON.string(s, "units", "mm") }
    /// ImGuiWrapper::COL_MODIFIED: a caption whose value differs from the shape's own (scale, distance, rotation).
    private static let modified = Color(red: 253 / 255, green: 111 / 255, blue: 40 / 255)

    // MARK: Commands

    private func set(_ values: [String: Any]) { tool.set(app, "svg.set", values) }

    /// draw_filename's buttons and menu: the reply is the new state (Bake's closes the tool).
    private func file(_ what: String, _ extra: [String: Any] = [:]) {
        var a = extra
        a["what"] = what
        Task {
            guard let r = await app.run("svg.file", a) else { return }
            if JSON.bool(r, "close") { win.gizmo = nil; return }
            tool.take(r)
            app.redraw.send()
        }
    }

    private func changeFile() {
        guard let vc = actions.vc else { return }
        SvgFilePicker.shared.pick(from: vc.topPresenter) { url in file("change", ["path": url.path]) }
    }

    private func saveAs() {
        Task {
            guard let vc = actions.vc, let r = await app.run("svg.file", ["what": "data"]) else { return }
            SvgFilePicker.shared.export(JSON.string(r, "data"), name: JSON.string(r, "name"), from: vc.topPresenter) { url in
                file("saved", ["path": url.path])
            }
        }
    }

    /// The selection as the one SVG volume it holds ([obj, vol]), as GLGizmoSVG::set_volume_by_selection finds it: an
    /// SVG part, or a whole object whose only part is an SVG. Nil for anything else.
    static func svgSelection(_ app: AppModel) -> [Int]? {
        var vols: [[Int]] = []
        for it in app.selectionItems where it.count == 3 {
            guard let o = app.objects.first(where: { $0.id == it[0] }) else { continue }
            for p in o.parts where it[2] < 0 || it[2] == p.id { vols.append([o.id, p.id]) }
        }
        guard vols.count == 1, let v = vols.first,
              app.objects.first(where: { $0.id == v[0] })?.parts.first(where: { $0.id == v[1] })?.svg == true else { return nil }
        return v
    }

    /// set_volume_by_selection: the core reads the selected SVG volume again (after undo / redo it is a restored copy
    /// with another id), then the panel reads the state.
    private func reopen() async {
        if Self.svgSelection(app) != nil { _ = await app.run("svg.open") }
        await tool.load(app, "svg.state")
        if JSON.bool(tool.s, "active") { model.edited = Self.svgSelection(app) }
    }

    /// data_changed: the edited volume is gone or no longer selected: read it again if the selection is one SVG, else
    /// close the tool.
    private func followSelection() {
        guard wasActive, win.gizmo == Self.gizmo else { return }
        if let v = Self.svgSelection(app) {
            if v != model.edited || !active { Task { await reopen(); if !JSON.bool(tool.s, "active") { win.gizmo = nil } } }
        } else {
            win.gizmo = nil
        }
    }

    // MARK: Layout

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ToolPanelTitle(title: label("title", "SVG"))
                Spacer()
                let flip = { help.toggle() }
                Button(action: flip) { Image(systemName: "questionmark.circle") }.buttonStyle(.pointer).flowTarget("svg-help", flip)
            }
            if help { shortcuts(d) }
            if active {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) { controls(d) }.padding(.trailing, 4)
                }
                .frame(maxHeight: d.isMac ? 460 : 540)
                Divider()
            } else if !s.isEmpty {
                Text("Select an SVG part, or add one from an object's menu.").font(.system(size: d.smallFont)).foregroundStyle(texDim)
            }
            HStack {
                Spacer()
                let done = { win.gizmo = nil }   // reset_all_gizmos
                Button(label("done", "Done"), action: done).buttonStyle(.borderedProminent).smallControl().flowTarget("svg-done", done)
            }
        }
        .flowTarget("svg-panel")
        .onAppear { tool.s = [:]; model.edited = nil; wasActive = false; openRevision = app.gizmoRevision }
        .task(id: app.gizmoRevision) {
            await tool.load(app, "svg.state")
            // GLGizmoSVG::data_changed: the core opened the tool without an SVG (none selected, or the file failed:
            // the error was shown) → it closes.
            if app.gizmoRevision != openRevision, !wasActive, !JSON.bool(tool.s, "active"), win.gizmo == Self.gizmo { win.gizmo = nil }
        }
        .onChange(of: active) { _, on in
            if on { wasActive = true; model.edited = Self.svgSelection(app) } else { followSelection() }
        }
        .onChange(of: app.selectionItems) { _, _ in followSelection() }
        .onChange(of: app.undoRevision) { _, _ in
            guard wasActive else { return }
            Task { await reopen(); if !JSON.bool(tool.s, "active") { followSelection() } }
        }
    }

    @ViewBuilder private func shortcuts(_ d: Density) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
            GridRow { Text("Drag").foregroundStyle(texDim); Text("Position on surface") }
            GridRow { Text("Drag the ring's grabber").foregroundStyle(texDim); Text("Rotate") }
        }
        .font(.system(size: d.smallFont))
    }

    /// A row's caption, as the desktop's labels before input_offset (orange when its value was changed).
    private func caption(_ text: String, _ d: Density, modified: Bool = false, enabled: Bool = true) -> some View {
        Text(text).font(.system(size: d.smallFont))
            .foregroundStyle(!enabled ? texDim : modified ? Self.modified : Color.primary)
            .frame(width: 96, alignment: .leading)
    }

    /// One of the desktop's clickable icons (draw_clickable: reset, reload, lock, mirror).
    private func iconButton(_ icon: String, on: Bool = false, help: String, id: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(icon).resizable().renderingMode(.original).scaledToFit().frame(width: 18, height: 18)
                .padding(5)
                .background(on ? Color.accentColor.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(on ? Color.accentColor : Color(uiColor: .separator), lineWidth: 1))
        }
        .buttonStyle(.pointer).tip(help).accessibilityLabel(help)
        .flowTarget(id, action)
    }

    @ViewBuilder private func controls(_ d: Density) -> some View {
        let small = Font.system(size: d.smallFont)
        preview
        fileRow(d)
        ForEach(Array(((s["warnings"] as? [String]) ?? []).enumerated()), id: \.offset) { _, w in
            Text(w).font(small).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        let err = JSON.string(s, "error")
        if !err.isEmpty { Text(err).font(small).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        Divider()
        // draw_depth
        HStack(spacing: 8) {
            caption(label("depth", "Depth"), d)
            NumberField(value: JSON.double(s, "depth")) { set(["depth": $0]) }.frame(width: 90).flowTarget("svg-depth")
            Text(units).font(small).foregroundStyle(texDim)
        }
        .tip("Size in emboss direction.")
        sizeRow(d)
        // draw_use_surface
        let useSurface = JSON.bool(s, "use_surface")
        let flipSurface = { set(["use_surface": !useSurface]) }
        HStack(spacing: 8) {
            caption(label("use_surface", "Use surface"), d, enabled: JSON.bool(s, "can_use_surface"))
            Toggle("", isOn: Binding(get: { useSurface }, set: { _ in flipSurface() })).labelsHidden()
                .disabled(!JSON.bool(s, "can_use_surface")).flowTarget("svg-use-surface", flipSurface)
            Spacer()
        }
        distanceRow(d)
        rotationRow(d)
        // draw_mirroring
        HStack(spacing: 6) {
            caption(label("mirror", "Mirror"), d)
            iconButton("reflection_x", help: label("mirror_x", "Mirror vertically"), id: "svg-mirror-x") { set(["mirror": "x"]) }
            iconButton("reflection_y", help: label("mirror_y", "Mirror horizontally"), id: "svg-mirror-y") { set(["mirror": "y"]) }
        }
        // draw_face_the_camera
        let face = { set(["face_camera": true]) }
        Button(label("face_camera", "Face the camera"), action: face).buttonStyle(.bordered).smallControl()
            .flowTarget("svg-face-camera", face)
        // draw_model_type: not for an SVG that is the object's only part
        if JSON.bool(s, "show_type") {
            Divider()
            HStack(spacing: 12) {
                caption(label("operation", "Operation"), d)
                let type = JSON.string(s, "type")
                ForEach([("part", "join", "Join"), ("negative", "cut", "Cut"), ("modifier", "modifier", "Modifier")], id: \.0) { key, l, fb in
                    ToolRadio(label: label(l, fb), on: type == key, id: "svg-type-\(key)") { if type != key { set(["type": key]) } }
                }
            }
        }
    }

    /// draw_preview: the shapes (the core's polygons in the unit square, y down), filled even-odd as the desktop's
    /// texture shows them, centred and at most 120 pt tall.
    static func previewPolygons(_ s: [String: Any]) -> [[Double]] {
        ((s["preview"] as? [Any]) ?? []).map { (($0 as? [Any]) ?? []).compactMap { ($0 as? NSNumber)?.doubleValue } }
    }

    private var preview: some View {
        let polys = Self.previewPolygons(s)
        let ratio = max(0.05, JSON.double(s, "preview_ratio", 1))
        let side: CGFloat = 120
        let w = ratio > 1 ? side / ratio : side, h = ratio > 1 ? side : side * ratio
        return Path { p in
            for poly in polys where poly.count >= 6 {
                p.move(to: CGPoint(x: poly[0] * side, y: poly[1] * side))
                for i in stride(from: 2, to: poly.count - 1, by: 2) { p.addLine(to: CGPoint(x: poly[i] * side, y: poly[i + 1] * side)) }
                p.closeSubpath()
            }
        }
        // a UIColor-backed label colour: the panel's glass drew Color.primary's fill as nothing (as .secondary, see texDim)
        .fill(Color(uiColor: .label), style: FillStyle(eoFill: true))
        .frame(width: w, height: h, alignment: .topLeading)
        .clipped()
        .flowTarget("svg-preview")
        .frame(maxWidth: .infinity)
    }

    /// draw_filename: the warning icon, the file's name (its path as the help), Reload when it has a path, and the
    /// file menu.
    @ViewBuilder private func fileRow(_ d: Density) -> some View {
        HStack(spacing: 6) {
            if !((s["warnings"] as? [String]) ?? []).isEmpty {
                Image("obj_warning").resizable().scaledToFit().frame(width: 16, height: 16)
                    .tip(((s["warnings"] as? [String]) ?? []).joined(separator: "\n"))
            }
            Text(JSON.string(s, "name")).font(.system(size: d.smallFont)).lineLimit(1).truncationMode(.middle)
                .tip(label("path", JSON.string(s, "path")))
                .flowTarget("svg-name")
            if JSON.bool(s, "can_reload") {
                iconButton("refresh", help: label("reload", "Reload SVG file from disk."), id: "svg-reload") { file("reload") }
            }
            Spacer()
            Menu {
                Button { changeFile() } label: { Label(label("change_file", "Change file..."), image: "open") }
                Button { file("forget") } label: { Text(label("forget", "Forget the file path")) }
                    .disabled(!JSON.bool(s, "can_forget"))
                Button { file("bake") } label: { Label(label("bake", "Bake"), image: "burn") }
                Button { saveAs() } label: { Label(label("save_as", "Save as..."), image: "save") }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 8).padding(.vertical, 5)
                    .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 5))
            }
            .flowTarget("svg-file-menu")
        }
    }

    /// draw_size: with the ratio locked one slider (5–100 mm) shown as "W x H mm", else width and height boxes; the
    /// lock and, once scaled, Reset scale.
    @ViewBuilder private func sizeRow(_ d: Density) -> some View {
        let keep = JSON.bool(s, "keep_ratio"), scaled = JSON.bool(s, "scaled")
        let width = JSON.double(s, "width"), height = JSON.double(s, "height")
        let r = JSON.doubles(s, "size_range")
        let range = r.count == 2 && r[1] > r[0] ? r[0]...r[1] : 5...100
        HStack(spacing: 6) {
            caption(label("size", "Size"), d, modified: scaled)
                .tip(label("points", "Scale also changes amount of curve samples"))
            if keep {
                let k = width > 0 ? height / width : 1, u = units
                TextureSlider(value: width, range: range, format: "%.2f", id: "svg-size") { set(["width": $0]) } text: {
                    String(format: "%.2f x %.2f %@", $0, $0 * k, u)
                }
            } else {
                NumberField(value: width) { set(["width": $0]) }.frame(width: 76).flowTarget("svg-width").tip("Width of SVG.")
                NumberField(value: height) { set(["height": $0]) }.frame(width: 76).flowTarget("svg-height").tip("Height of SVG.")
                Spacer()
            }
            iconButton(keep ? "lock_closed" : "lock_open", on: keep, help: label("lock_ratio", "Lock/unlock the aspect ratio of the SVG."),
                       id: "svg-lock-ratio") { set(["keep_ratio": !keep]) }
            if scaled {
                iconButton("undo", help: label("reset_scale", "Reset scale"), id: "svg-reset-scale") { set(["reset_scale": true]) }
            }
        }
    }

    /// draw_distance: the slider (± twice the depth), off while the surface is used or the SVG is the only part; Reset.
    @ViewBuilder private func distanceRow(_ d: Density) -> some View {
        let set_ = JSON.bool(s, "distance_set"), enabled = JSON.bool(s, "can_distance")
        let r = JSON.doubles(s, "distance_range")
        HStack(spacing: 6) {
            caption(label("distance", "From surface"), d, modified: set_, enabled: enabled)
            TextureSlider(value: JSON.double(s, "distance"), range: r.count == 2 && r[1] > r[0] ? r[0]...r[1] : -10...10,
                          format: "%.2f " + units, enabled: enabled, id: "svg-distance") { set(["distance": $0]) }
            if set_ && enabled {
                iconButton("undo", help: label("reset_distance", "Reset distance"), id: "svg-reset-distance") { set(["reset_distance": true]) }
            }
        }
        .tip("Distance of the center of the SVG to the model surface.")
    }

    /// draw_rotation: the slider (degrees, clockwise), Reset once turned, and the keep-up lock unless it is the only part.
    @ViewBuilder private func rotationRow(_ d: Density) -> some View {
        let set_ = JSON.bool(s, "rotation_set")
        HStack(spacing: 6) {
            caption(label("rotation", "Rotation"), d, modified: set_)
            TextureSlider(value: JSON.double(s, "rotation"), range: -180...180, format: "%.2f °", id: "svg-rotation") { set(["rotation": $0]) }
            if set_ {
                iconButton("undo", help: label("reset_rotation", "Reset rotation"), id: "svg-reset-rotation") { set(["reset_rotation": true]) }
            }
            if JSON.bool(s, "show_keep_up") {
                let up = JSON.bool(s, "keep_up")
                iconButton(up ? "lock_closed" : "lock_open", on: up,
                           help: label("keep_up", "Lock/unlock rotation angle when dragging above the surface."),
                           id: "svg-keep-up") { set(["keep_up": !up]) }
            }
        }
    }
}

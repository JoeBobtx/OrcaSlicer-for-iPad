import ImageIO
import SwiftUI
import UIKit

// Round 6 T12: the Texture displacement tool (GLGizmoTextureDisplacement::on_render_input_window, OrcaSlicer 2.5.1),
// laid out after the Android client's prepare/TextureDisplacementPanel.kt (LucasCoraca/orcaslicer-android, AGPL-3.0).
// The layer stack lives on the object's textured volume and is edited through the core's texdisp.* commands; the brush
// is the core Painter's ("texture" kind, the active layer's mask), so a finger stroke on the model paints it.

/// Secondary text and outlines as a plain colour: the hierarchical (vibrant) secondary style draws nothing inside the
/// panel's ScrollView over the material background.
let texDim = Color(uiColor: .secondaryLabel)

extension ToolState {
    static let texture = ToolState()
}

/// Texture images at thumbnail size (THUMBNAIL_MAX_PX 128), decoded off the main thread once per file.
@MainActor final class TextureThumbs {
    static let shared = TextureThumbs()
    private var cache: [String: UIImage] = [:]
    /// How many thumbnails have been decoded (the flow checks the picker drew the library).
    var count: Int { cache.count }

    func cached(_ path: String) -> UIImage? { cache[path] }

    func load(_ path: String) async -> UIImage? {
        guard !path.isEmpty else { return nil }
        if let i = cache[path] { return i }
        let img = await Task.detached(priority: .userInitiated) { Self.decode(path, max: 128) }.value
        if let img { cache[path] = img }
        return img
    }

    nonisolated static func decode(_ path: String, max: Int) -> UIImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: max,
                                     kCGImageSourceCreateThumbnailWithTransform: true]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { return nil }
        return UIImage(cgImage: cg)
    }
}

/// A texture's thumbnail, square and cropped (the Android Thumb), "?" while it loads or when the file is missing.
struct TextureThumb: View {
    let path: String
    var size: CGFloat = 34
    /// The adjust window's image changes under the same few file names: never cached.
    var live = false
    @State private var img: UIImage?

    var body: some View {
        ZStack {
            if let img {
                Image(uiImage: img).resizable().scaledToFill()
            } else {
                texDim.opacity(0.18)
                Text("?").font(.caption).foregroundStyle(texDim)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .task(id: path) {
            if live {
                let p = path
                img = await Task.detached { TextureThumbs.decode(p, max: 384) }.value
            } else {
                img = TextureThumbs.shared.cached(path)
                if img == nil { img = await TextureThumbs.shared.load(path) }
            }
        }
    }
}

/// A slider that sends its value when the finger lifts (the Android ValueSlider: each change rebuilds the preview
/// and takes a snapshot, so not on every step of a drag); `log` for the ranges ImGui shows logarithmically.
struct TextureSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    let format: String
    var log = false
    var enabled = true
    let id: String
    let commit: (Double) -> Void
    /// The value's text in place of `format` (the SVG tool's size slider shows "W x H mm").
    var text: ((Double) -> String)? = nil
    @EnvironmentObject var density: DensityModel
    @State private var pos: Double?

    private func toPos(_ v: Double) -> Double {
        let v = min(max(v, range.lowerBound), range.upperBound)
        if log { return (Foundation.log(v) - Foundation.log(range.lowerBound)) / (Foundation.log(range.upperBound) - Foundation.log(range.lowerBound)) }
        return (v - range.lowerBound) / (range.upperBound - range.lowerBound)
    }
    private func fromPos(_ p: Double) -> Double {
        if log { return exp(Foundation.log(range.lowerBound) + p * (Foundation.log(range.upperBound) - Foundation.log(range.lowerBound))) }
        return range.lowerBound + p * (range.upperBound - range.lowerBound)
    }

    var body: some View {
        HStack(spacing: 6) {
            Slider(value: Binding(get: { pos ?? toPos(value) }, set: { pos = $0 }), in: 0...1) { editing in
                if !editing, let p = pos { commit(fromPos(p)) }
            }
            .disabled(!enabled)
            .flowTarget(id)
            Text(text.map { $0(pos.map(fromPos) ?? value) } ?? String(format: format, pos.map(fromPos) ?? value))
                .font(.system(size: density.current.smallFont)).monospacedDigit()
                .foregroundStyle(enabled ? Color.primary : texDim)
                .frame(width: text == nil ? 78 : 124, alignment: .trailing)
        }
        .onChange(of: value) { _, _ in pos = nil }   // the core's (clamped) value has arrived
    }
}

/// GLGizmoTextureDisplacement::on_render_input_window: Standard / Pro, Paint / Erase into the active layer and the
/// tools (Brush with its size and shape, Face, Connected area with its angle, Select / Erase whole model), the View
/// row (true preview, fast preview, checker, distortion, wireframe, Auto), the texture layers (the active one as a card
/// with its image, name, Adjust image, move up / down, remove, Depth / Tile size / Rotation and More settings, the others
/// as rows), Add layer, Pro mode's Subdivision / Remeshing / Result, then Bake and Close. The layer's image opens the
/// texture library (render_texture_library_popup: Built-in, the plugins' texture libraries, My textures).
struct TextureDisplacementPanelView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject private var tool = ToolState.texture
    /// The slot whose texture is being chosen in the library, -1 when the library is closed.
    @State private var picker = -1
    /// texdisp.bake runs in the command: busy until its reply.
    @State private var baking = false

    private var s: [String: Any] { tool.s }
    private var layers: [[String: Any]] { JSON.array(s, "layers") }
    private var activeSlot: Int { JSON.int(s, "active", -1) }
    private var active: [String: Any]? { layers.first { JSON.int($0, "slot", -1) == activeSlot } }
    private var busy: Bool { JSON.bool(s, "busy") || baking }
    private var paintState: [String: Any] { JSON.dict(s, "paint") }

    // MARK: Commands (every reply is the whole new state)

    /// A texdisp.* command; a reply that carries the project (Bake, the Pro mesh actions) has the project read again.
    static func send(_ app: AppModel, _ cmd: String, _ args: [String: Any] = [:]) async {
        if let r = await app.run(cmd, args) {
            ToolState.texture.s = r
            if r["project"] != nil { _ = await app.run(Cmd.projectState) }
        }
        app.redraw.send()
    }

    /// The layer card's controls: one setting of one layer (the slider's release, a check box, a mapping).
    static func setLayer(_ app: AppModel, slot: Int, _ key: String, _ value: Any) {
        Task { await send(app, "texdisp.layer", ["slot": slot, key: value]) }
    }

    private func cmd(_ name: String, _ args: [String: Any] = [:]) { Task { await Self.send(app, name, args) } }
    private func options(_ key: String, _ value: Any) { cmd("texdisp.options", [key: value]) }
    /// The brush's tool, size and fill angle are the Painter's (paint.set), then the panel reads its state again.
    private func paint(_ key: String, _ value: Any) {
        Task {
            _ = await app.run("paint.set", [key: value])
            await Self.send(app, "texdisp.state")
        }
    }

    private func bake() {
        guard !busy else { return }
        baking = true
        Task {
            await Self.send(app, "texdisp.bake")
            baking = false
        }
    }

    // MARK: Layout

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ToolPanelTitle(title: "Texture displacement")
                Spacer()
                Text("Pro").font(.system(size: d.smallFont)).foregroundStyle(texDim)
                Toggle("", isOn: Binding(get: { JSON.bool(s, "pro") }, set: { options("pro", $0) })).labelsHidden()
                    .flowTarget("texture-pro") { options("pro", !JSON.bool(s, "pro")) }
            }
            if !s.isEmpty && !JSON.bool(s, "has_volume") {
                Text("Select an object first.").font(.system(size: d.smallFont)).foregroundStyle(texDim)
            } else if !s.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        if let adj = s["adjust"] as? [String: Any] {
                            adjustWindow(adj, d)
                        } else if picker >= 0 {
                            library(d)
                        } else {
                            paintRows(d)
                            viewRow(d)
                            Divider()
                            layerList(d)
                            if JSON.bool(s, "pro") {
                                proPrepare(d)
                                proResult(d)
                            }
                        }
                    }
                    .padding(.trailing, 4)
                }
                .frame(maxHeight: d.isMac ? 460 : 540)
                Divider()
                footer(d)
            }
        }
        .flowTarget("texture-panel")
        .onReceive(UVEditorModel.shared.pick) { picker = $0 }   // the UV editor's texture button
        // The selection, undo / redo (the project) and the tool's own switch change what the panel shows.
        .task(id: "\(app.gizmoRevision)|\(app.selection)|\(app.projectRevision)") { await tool.load(app, "texdisp.state") }
    }

    private func label(_ text: String, _ d: Density, width: CGFloat = 80) -> some View {
        Text(text).font(.system(size: d.smallFont)).foregroundStyle(texDim).frame(width: width, alignment: .leading)
    }

    /// An icon button as ImGui's image buttons (the Android IconToggle): tinted and outlined when on.
    private func icon(_ name: String, on: Bool, size: CGFloat = 32, enabled: Bool = true, help: String, id: String,
                      _ action: @escaping () -> Void) -> some View {
        let run = { if enabled { action() } }
        return Button(action: run) {
            Image(name).resizable().scaledToFit().frame(width: size * 0.62, height: size * 0.62)
                .frame(width: size, height: size)
                .background(on ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(on ? Color.accentColor : Color.clear, lineWidth: 1))
                .opacity(enabled ? 1 : 0.35)
        }
        .buttonStyle(.pointer).disabled(!enabled).tip(help).accessibilityLabel(help).fingerRoom(w: max(0, (41 - size) / 2))
        .flowTarget(id, run)
    }

    private func check(_ title: String, _ on: Bool, enabled: Bool = true, id: String, _ set: @escaping (Bool) -> Void) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { set($0) })) { Text(title).font(.system(size: density.current.smallFont)) }
            .toggleStyle(CheckToggleStyle()).disabled(!enabled)
            .flowTarget(id) { if enabled { set(!on) } }
    }

    // MARK: Paint and the tools

    @ViewBuilder private func paintRows(_ d: Density) -> some View {
        let erase = JSON.bool(s, "erase")
        HStack(spacing: 4) {
            Text("Paint").font(.system(size: d.font, weight: .semibold))
            Text(active.map { "into \(JSON.string($0, "name"))" } ?? "add a layer to paint")
                .font(.system(size: d.smallFont)).foregroundStyle(texDim).lineLimit(1).padding(.leading, 4)
            Spacer()
            icon("texture_displacement_add", on: !erase, size: 30, help: "Paint", id: "texture-paint") { options("erase", false) }
            icon("texture_displacement_add_negative", on: erase, size: 30, help: "Erase", id: "texture-erase") { options("erase", true) }
        }
        let t = JSON.string(paintState, "tool", "circle")
        let brush = t == "circle" || t == "sphere"
        let painted = JSON.bool(active ?? [:], "painted")
        HStack(spacing: 4) {
            icon("texture_displacement_brush", on: brush, size: 36, help: "Brush", id: "texture-tool-brush") { paint("tool", "circle") }
            icon("texture_displacement_face", on: t == "pointer", size: 36, help: "Face", id: "texture-tool-face") { paint("tool", "pointer") }
            icon("texture_displacement_connected_area", on: t == "smart_fill", size: 36, help: "Connected area",
                 id: "texture-tool-fill") { paint("tool", "smart_fill") }
            icon("texture_displacement_select_all", on: false, size: 36, enabled: !busy && active != nil, help: "Select whole model",
                 id: "texture-select-all") { cmd("texdisp.select_all", ["paint": true]) }
            icon("texture_displacement_erase_all", on: false, size: 36, enabled: !busy && painted, help: "Erase whole model",
                 id: "texture-erase-all") { cmd("texdisp.select_all", ["paint": false]) }
        }
        if brush {
            HStack(spacing: 4) {
                TextureSlider(value: JSON.double(paintState, "radius", 2), range: 0.4...8, format: "%.2f mm", id: "texture-brush-size") { paint("radius", $0) }
                icon("circle_paint", on: t == "circle", size: 30, help: "Circle", id: "texture-brush-circle") { paint("tool", "circle") }
                icon("toolbar_modifier_sphere", on: t == "sphere", size: 30, help: "Sphere", id: "texture-brush-sphere") { paint("tool", "sphere") }
            }
        } else if t == "smart_fill" {
            TextureSlider(value: JSON.double(paintState, "smart_fill_angle", 30), range: 0...90, format: "%.0f°", id: "texture-fill-angle") {
                paint("smart_fill_angle", $0)
            }
        } else {
            Text("Click a triangle to paint it").font(.system(size: d.smallFont)).foregroundStyle(texDim)
        }
    }

    /// View: the true preview, the fast (shaded) one, and for an unwrapped layer the checker and distortion views; the
    /// wireframe; Auto rebuilds the preview on every change.
    @ViewBuilder private func viewRow(_ d: Density) -> some View {
        let v = JSON.int(s, "view"), lscm = JSON.string(active ?? [:], "projection") == "lscm"
        HStack(spacing: 4) {
            label("View", d, width: 46)
            icon("texture_displacement_real_preview", on: v == 0, help: "True preview", id: "texture-view-real") { cmd("texdisp.uv", ["view": 0]) }
            icon("texture_displacement_fast_preview", on: v == 1, help: "Fast preview", id: "texture-view-fast") { cmd("texdisp.uv", ["view": 1]) }
            icon("texture_displacement_checker", on: v == 2, enabled: lscm, help: "Checker", id: "texture-view-checker") {
                cmd("texdisp.uv", ["open": true, "view": 2])
            }
            icon("texture_displacement_distortion", on: v == 3, enabled: lscm, help: "Distortion", id: "texture-view-distortion") {
                cmd("texdisp.uv", ["open": true, "view": 3])
            }
            Divider().frame(height: 22).padding(.horizontal, 3)
            let wire = JSON.bool(s, "wireframe")
            icon("texture_displacement_wireframe", on: wire, help: "Wireframe", id: "texture-wireframe") { options("wireframe", !wire) }
            Spacer()
            check("Auto", JSON.bool(s, "auto", true), id: "texture-auto") { options("auto", $0) }
        }
    }

    // MARK: Layers

    @ViewBuilder private func layerList(_ d: Density) -> some View {
        let maxLayers = JSON.int(s, "max_layers", 8)
        HStack {
            Text("Texture layers").font(.system(size: d.font, weight: .semibold))
            Spacer()
            Text("\(layers.count) / \(maxLayers)").font(.system(size: d.smallFont)).foregroundStyle(texDim)
        }
        ForEach(Array(layers.enumerated()), id: \.offset) { i, l in
            if JSON.int(l, "slot", -1) == activeSlot { layerCard(l, index: i, d) } else { layerRow(l, d) }
        }
        let full = layers.count >= maxLayers
        let add = { if !busy && !full { cmd("texdisp.add_layer") } }
        Button(action: add) {
            Text(full ? JSON.string(s, "layers_full_text") : "+  Add layer").font(.system(size: d.smallFont))
                .foregroundStyle(full ? texDim : Color.primary)
                .frame(maxWidth: .infinity, minHeight: 32)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(texDim.opacity(0.4)))
        }
        .buttonStyle(.pointer).disabled(busy || full).flowTarget("texture-add-layer", add)
    }

    /// A layer that is not being edited: its image, name and depth (or "not painted"); a tap makes it the active one.
    private func layerRow(_ l: [String: Any], _ d: Density) -> some View {
        let slot = JSON.int(l, "slot")
        let pick = { cmd("texdisp.activate", ["slot": slot]) }
        return Button(action: pick) {
            HStack(spacing: 8) {
                TextureThumb(path: JSON.string(l, "image"), size: 28)
                Text(JSON.string(l, "name")).font(.system(size: d.smallFont)).lineLimit(1)
                Spacer()
                Text(JSON.bool(l, "painted") ? String(format: "%.3f mm", JSON.double(l, "depth")) : "not painted")
                    .font(.system(size: d.smallFont)).foregroundStyle(texDim)
            }
            .padding(.horizontal, 8).frame(height: 40)
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(texDim.opacity(0.4)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pointer).flowTarget("texture-layer-row-\(slot)", pick)
    }

    /// The active layer: its image and name (the texture library), Adjust image, move up / down, remove; Depth, Tile size,
    /// Rotation; More settings (Midlevel, Smoothing, Edge fade, Invert, Colors, Mapping, Tile, Blend, Adjust placement).
    @ViewBuilder private func layerCard(_ l: [String: Any], index: Int, _ d: Density) -> some View {
        let slot = JSON.int(l, "slot"), image = JSON.string(l, "image")
        let set = { (k: String, v: Any) in Self.setLayer(app, slot: slot, k, v) }
        let expanded = JSON.bool(l, "expanded")
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 4) {
                let open = { picker = slot }
                Button(action: open) {
                    HStack(spacing: 8) {
                        TextureThumb(path: image, size: 34).overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.accentColor))
                        Text(JSON.string(l, "name")).font(.system(size: d.smallFont)).lineLimit(1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.pointer).flowTarget("texture-layer-image", open)
                Spacer(minLength: 2)
                if !JSON.bool(l, "painted") { Text("not painted").font(.system(size: d.smallFont - 1)).foregroundStyle(texDim) }
                icon("cog", on: false, size: 30, enabled: !busy && !image.isEmpty, help: "Adjust image", id: "texture-adjust-image") {
                    cmd("texdisp.adjust", ["action": "open", "slot": slot])
                }
                icon("texture_displacement_move_up", on: false, size: 30, enabled: !busy && index > 0, help: "Move up", id: "texture-layer-up") {
                    cmd("texdisp.move_layer", ["slot": slot, "to": index - 1])
                }
                icon("texture_displacement_move_down", on: false, size: 30, enabled: !busy && index + 1 < layers.count, help: "Move down",
                     id: "texture-layer-down") { cmd("texdisp.move_layer", ["slot": slot, "to": index + 2]) }
                icon("texture_displacement_cross", on: false, size: 30, enabled: !busy, help: "Remove layer", id: "texture-layer-remove") {
                    cmd("texdisp.remove_layer", ["slot": slot])
                }
            }
            let modelUV = JSON.string(l, "projection") == "model_uv"
            HStack { label("Depth", d); TextureSlider(value: JSON.double(l, "depth"), range: 0.01...10, format: "%.3f mm", log: true, id: "texture-depth") { set("depth", $0) } }
            HStack {
                label("Tile size", d)
                TextureSlider(value: JSON.double(l, "tile_size"), range: 0.2...200, format: "%.2f mm", log: true, enabled: !modelUV, id: "texture-tile-size") { set("tile_size", $0) }
            }
            HStack { label("Rotation", d); TextureSlider(value: JSON.double(l, "rotation"), range: 0...360, format: "%.0f°", id: "texture-rotation") { set("rotation", $0) } }
            if expanded { moreSettings(l, index: index, d, set) }
            HStack {
                Spacer()
                let flip = { set("expanded", !expanded) }
                Button(expanded ? "Fewer settings" : "More settings", action: flip).font(.system(size: d.smallFont)).buttonStyle(.pointer)
                    .foregroundStyle(Color.accentColor).flowTarget("texture-more", flip).fingerRoom(h: 12)
                Spacer()
            }
        }
        .padding(8)
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: 1.5))
    }

    @ViewBuilder private func moreSettings(_ l: [String: Any], index: Int, _ d: Density, _ set: @escaping (String, Any) -> Void) -> some View {
        let small = Font.system(size: d.smallFont)
        Divider()
        HStack { label("Midlevel", d); TextureSlider(value: JSON.double(l, "midlevel"), range: 0...10, format: "%.2f", id: "texture-midlevel") { set("midlevel", $0) } }
        if JSON.double(l, "midlevel") > 0 && JSON.double(l, "depth") > 1 {
            Text("Deep inward displacement may self-intersect.").font(small).foregroundStyle(.orange)
        }
        HStack { label("Smoothing", d); TextureSlider(value: JSON.double(l, "smoothing"), range: 0...1, format: "%.2f", id: "texture-smoothing") { set("smoothing", $0) } }
        HStack {
            check("Edge fade", JSON.bool(l, "edge_smoothing"), id: "texture-edge-fade") { set("edge_smoothing", $0) }.frame(width: 110, alignment: .leading)
            TextureSlider(value: JSON.double(l, "edge_amount"), range: 0.02...1, format: "%.2f", enabled: JSON.bool(l, "edge_smoothing"),
                          id: "texture-edge-amount") { set("edge_amount", $0) }
        }
        HStack {
            check("Invert", JSON.bool(l, "invert"), id: "texture-invert") { set("invert", $0) }
            Spacer()
            check("Colors", JSON.bool(l, "color"), enabled: JSON.bool(l, "has_color"), id: "texture-colors") { set("color", $0) }
            Spacer()
        }
        if JSON.bool(l, "color") { colorOptions(d) }
        mapping(l, d, set)
        HStack {
            check("Tile", JSON.bool(l, "tile"), id: "texture-tile") { set("tile", $0) }
            Spacer()
            let tile = JSON.bool(l, "tile"), m = JSON.int(l, "tile_method")
            icon("texture_displacement_tile_repeat", on: m == 0, size: 30, enabled: tile, help: "Repeat", id: "texture-tile-repeat") { set("tile_method", 0) }
            icon("menu_mirror_x", on: m == 1, size: 30, enabled: tile, help: "Mirror", id: "texture-tile-mirror") { set("tile_method", 1) }
        }
        // Blend: what a layer does over the ones before it (the base layer always adds); Adjust placement beside it
        HStack {
            label("Blend", d)
            let names = ["Add", "Subtract", "Multiply", "Divide", "Override"], b = JSON.int(l, "blend")
            Menu {
                ForEach(names.indices, id: \.self) { i in Button(names[i]) { set("blend", i) } }
            } label: {
                Text(names.indices.contains(b) ? names[b] : names[0]).font(small).frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(index == 0).flowTarget("texture-blend")
            let on = JSON.bool(s, "adjust_placement")
            icon("texture_displacement_adjust", on: on, size: 32, help: "Adjust placement", id: "texture-adjust-placement") {
                cmd("texdisp.adjust_placement", ["on": !on])
            }
        }
    }

    @ViewBuilder private func colorOptions(_ d: Density) -> some View {
        let o = JSON.dict(s, "options")
        check("Mix filaments", JSON.bool(o, "mix"), id: "texture-mix") { options("mix", $0) }
        if JSON.bool(o, "mix") {
            HStack {
                label("Mixed colors", d)
                TextureSlider(value: JSON.double(o, "mix_count"), range: 1...Double(max(2, JSON.int(s, "max_mixes", 1))), format: "%.0f",
                              id: "texture-mix-count") { options("mix_count", Int($0.rounded())) }
            }
            Text(JSON.string(s, "palette_text")).font(.system(size: d.smallFont)).foregroundStyle(texDim)
        }
        HStack {
            label("Denoise", d)
            TextureSlider(value: JSON.double(o, "despeckle"), range: 0...6, format: "%.0f", id: "texture-denoise") { options("despeckle", Int($0.rounded())) }
        }
    }

    /// Mapping: how the texture is laid onto the painted area (Box, Cylinder, Sphere, Unwrap, From view, Model UV).
    @ViewBuilder private func mapping(_ l: [String: Any], _ d: Density, _ set: @escaping (String, Any) -> Void) -> some View {
        let p = JSON.string(l, "projection")
        let maps: [(String, String, String)] = [("triplanar", "menu_obj_cube", "Box"), ("cylindrical", "menu_obj_cylinder", "Cylinder"),
                                                ("spherical", "menu_obj_sphere", "Sphere"), ("lscm", "texture_displacement_map_unwrap", "Unwrap"),
                                                ("view", "texture_displacement_map_view", "From view"),
                                                ("model_uv", "texture_displacement_map_model_uv", "Model UV")]
        HStack(spacing: 3) {
            label("Mapping", d, width: 64)
            ForEach(maps, id: \.0) { key, img, name in
                icon(img, on: p == key, size: 32, enabled: key != "model_uv" || JSON.bool(s, "has_uv"), help: name, id: "texture-map-\(key)") {
                    set("projection", key)
                }
            }
        }
        if p == "lscm" {
            HStack {
                Text(JSON.string(s, "unwrap_text")).font(.system(size: d.smallFont)).foregroundStyle(texDim)
                Spacer()
                let open = { UVEditorModel.shared.open(app) }
                Button("Open UV editor", action: open).buttonStyle(.bordered).smallControl().flowTarget("texture-uv-open", open)
            }
        }
        if p == "view" {
            let capture = { cmd("texdisp.capture_view") }
            Button("Capture current view", action: capture).buttonStyle(.bordered).smallControl().flowTarget("texture-capture-view", capture)
            check("Project only on visible", JSON.bool(s, "only_visible"), id: "texture-only-visible") { cmd("texdisp.capture_view", ["only_visible": $0]) }
            if JSON.bool(l, "projective") {
                HStack {
                    Text("Placed by projection frame.").font(.system(size: d.smallFont)).foregroundStyle(texDim)
                    Spacer()
                    let clear = { cmd("texdisp.projector", ["action": "clear"]) }
                    Button("Clear", action: clear).buttonStyle(.bordered).smallControl().flowTarget("texture-projector-clear", clear)
                }
            }
        }
    }

    // MARK: Pro mode

    /// Subdivision (uniform steps, or adaptive over the painted area) with its wireframe preview, then Remeshing.
    @ViewBuilder private func proPrepare(_ d: Density) -> some View {
        let p = JSON.dict(s, "prep")
        let set = { (k: String, v: Any) in cmd("texdisp.prepare", [k: v]) }
        Divider()
        Text("Subdivision").font(.system(size: d.font, weight: .semibold))
        let adaptive = JSON.bool(p, "adaptive"), feature = JSON.bool(p, "feature")
        check("Only painted area (adaptive)", adaptive, id: "texture-adaptive") { set("adaptive", $0) }
        if adaptive {
            check("Follow texture detail", feature, id: "texture-feature") { set("feature", $0) }
            HStack {
                label(feature ? "Max edge" : "Target edge", d)
                TextureSlider(value: JSON.double(p, "target"), range: 0.001...20, format: "%.3f mm", log: true, id: "texture-target") { set("target", $0) }
            }
            if feature {
                HStack { label("Detail", d); TextureSlider(value: JSON.double(p, "detail"), range: 0.001...1, format: "%.3f mm", log: true, id: "texture-detail") { set("detail", $0) } }
                HStack { label("Min edge", d); TextureSlider(value: JSON.double(p, "min_edge"), range: 0.001...20, format: "%.3f mm", log: true, id: "texture-min-edge") { set("min_edge", $0) } }
            }
            HStack { label("Edge detail", d); TextureSlider(value: JSON.double(p, "border"), range: 0...5, format: "%.3f mm", id: "texture-border") { set("border", $0) } }
            if JSON.bool(p, "any_colors") {
                HStack { label("Color detail", d); TextureSlider(value: JSON.double(p, "color"), range: 0...5, format: "%.3f mm", id: "texture-color-detail") { set("color", $0) } }
            }
            Text("Triangle budget: set with Triangles, below.").font(.system(size: d.smallFont)).foregroundStyle(texDim)
        } else {
            HStack { label("Steps", d); TextureSlider(value: JSON.double(p, "steps"), range: 0...5, format: "%.0f", id: "texture-steps") { set("steps", Int($0.rounded())) } }
        }
        if JSON.bool(p, "editing") && JSON.int(p, "preview_tris") > 0 {
            Text(JSON.string(s, "preview_tris_text")).font(.system(size: d.smallFont))
        }
        HStack {
            let preview = { set("action", "preview") }, subdivide = { set("action", "subdivide") }
            Button(JSON.bool(p, "editing") ? "Hide preview" : "Preview subdivision", action: preview).buttonStyle(.bordered).smallControl()
                .disabled(busy).flowTarget("texture-preview-subdivision", preview)
            Button("Subdivide", action: subdivide).buttonStyle(.bordered).smallControl()
                .disabled(busy || (adaptive ? JSON.double(p, "target") <= 0 : JSON.int(p, "steps") < 1)).flowTarget("texture-subdivide", subdivide)
        }
        Divider()
        Text("Remeshing").font(.system(size: d.font, weight: .semibold))
        HStack { label("Target edge", d); TextureSlider(value: JSON.double(p, "remesh_edge"), range: 0.1...20, format: "%.2f mm", log: true, id: "texture-remesh-edge") { set("remesh_edge", $0) } }
        HStack {
            check("Keep sharp edges", JSON.bool(p, "keep_sharp"), id: "texture-keep-sharp") { set("keep_sharp", $0) }.frame(width: 150, alignment: .leading)
            TextureSlider(value: JSON.double(p, "sharp_angle"), range: 5...90, format: "%.0f°", enabled: JSON.bool(p, "keep_sharp"), id: "texture-sharp-angle") {
                set("sharp_angle", $0)
            }
        }
        let remesh = { set("action", "remesh") }
        Button("Remesh", action: remesh).buttonStyle(.bordered).smallControl().disabled(busy).flowTarget("texture-remesh", remesh)
    }

    /// Result: Displace up to the border, Smooth result (Strength, Passes, Ignore outer ring), the bake pipeline and Budget.
    @ViewBuilder private func proResult(_ d: Density) -> some View {
        let o = JSON.dict(s, "options")
        Divider()
        Text("Result").font(.system(size: d.font, weight: .semibold))
        check("Displace up to the border", JSON.bool(o, "displace_border"), id: "texture-displace-border") { options("displace_border", $0) }
        check("Smooth result", JSON.bool(o, "smooth"), id: "texture-smooth") { options("smooth", $0) }
        if JSON.bool(o, "smooth") {
            HStack {
                label("Strength", d)
                TextureSlider(value: JSON.double(o, "smooth_strength") * 100, range: 1...100, format: "%.0f %%", id: "texture-smooth-strength") {
                    options("smooth_strength", min(max($0 / 100, 0.01), 1))
                }
            }
            HStack { label("Passes", d); TextureSlider(value: JSON.double(o, "smooth_iterations"), range: 1...10, format: "%.0f", id: "texture-passes") { options("smooth_iterations", Int($0.rounded())) } }
            check("Ignore outer ring", JSON.bool(o, "smooth_skip_border"), id: "texture-skip-border") { options("smooth_skip_border", $0) }
            let smooth = { cmd("texdisp.prepare", ["action": "smooth"]) }
            Button("Smooth baked mesh now", action: smooth).buttonStyle(.bordered).smallControl().flowTarget("texture-smooth-now", smooth)
        }
        check("Experimental: classic bake pipeline", JSON.bool(o, "classic"), id: "texture-classic") { options("classic", $0) }
        if !JSON.bool(o, "classic") {
            let k = JSON.int(o, "budget_k", -1)
            HStack {
                label("Budget", d)
                TextureSlider(value: k < 0 ? 750 : Double(k), range: 0...4000, format: k < 0 ? "%.0f k (auto)" : "%.0f k", id: "texture-budget") {
                    options("budget_k", Int($0.rounded()))
                }
            }
        }
    }

    // MARK: Bake and Close

    @ViewBuilder private func footer(_ d: Density) -> some View {
        let painted = JSON.bool(s, "painted")
        HStack {
            if !painted { Text("Nothing is painted yet.").font(.system(size: d.smallFont)).foregroundStyle(texDim) }
            Spacer()
            let close = { win.gizmo = nil }
            Button(busy ? "Baking..." : "Bake", action: bake).buttonStyle(.borderedProminent).smallControl()
                .disabled(busy || !painted).flowTarget("texture-bake", bake)
            Button("Close", action: close).buttonStyle(.bordered).smallControl().flowTarget("texture-close", close)
        }
    }

    // MARK: The texture library (render_texture_library_popup)

    @ViewBuilder private func library(_ d: Density) -> some View {
        let lib = JSON.array(s, "library")
        let current = JSON.string(layers.first { JSON.int($0, "slot", -1) == picker } ?? [:], "image")
        HStack {
            Text("Choose a texture").font(.system(size: d.font, weight: .semibold))
            Spacer()
            let close = { picker = -1 }
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.pointer).foregroundStyle(texDim).flowTarget("texture-picker-close", close)
        }
        .flowTarget("texture-picker")
        librarySection("Built-in", lib.enumerated().filter { JSON.int($0.element, "source") == 0 }, current: current, user: false, d)
        let packs = Dictionary(grouping: lib.enumerated().filter { JSON.int($0.element, "source") == 2 }) { JSON.string($0.element, "pack") }
        if !packs.isEmpty {
            Text("Texture libraries").font(.system(size: d.smallFont, weight: .semibold)).padding(.top, 4)
            ForEach(packs.keys.sorted(), id: \.self) { pack in librarySection(pack, packs[pack] ?? [], current: current, user: false, d) }
        }
        librarySection("My textures", lib.enumerated().filter { JSON.int($0.element, "source") == 1 }, current: current, user: true, d)
        Text("PNG, JPG or BMP - converted to a height map on import.").font(.system(size: d.smallFont - 1)).foregroundStyle(texDim)
    }

    private func librarySection(_ title: String, _ items: [EnumeratedSequence<[[String: Any]]>.Element], current: String, user: Bool,
                                _ d: Density) -> some View {
        let cols = Array(repeating: GridItem(.fixed(70), spacing: 6), count: 5)
        return VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: d.smallFont, weight: .semibold)).padding(.top, 6)
            if items.isEmpty && !user { Text("No textures found.").font(.system(size: d.smallFont)).foregroundStyle(texDim) }
            LazyVGrid(columns: cols, alignment: .leading, spacing: 6) {
                ForEach(items, id: \.offset) { i, e in
                    let path = JSON.string(e, "path")
                    let pick = { pickTexture(path) }
                    ZStack(alignment: .topTrailing) {
                        Button(action: pick) {
                            VStack(spacing: 2) {
                                TextureThumb(path: path, size: 66)
                                    .overlay(RoundedRectangle(cornerRadius: 3).stroke(path == current ? Color.accentColor : texDim.opacity(0.4),
                                                                                      lineWidth: path == current ? 2 : 1))
                                Text(JSON.string(e, "name")).font(.system(size: 10)).lineLimit(1)
                            }
                            .frame(width: 70)
                        }
                        .buttonStyle(.pointer).flowTarget("texture-lib-\(i)", pick)
                        if user {
                            let remove = { cmd("texdisp.remove_texture", ["path": path]) }
                            Button(action: remove) { Image(systemName: "xmark.circle.fill") }.buttonStyle(.pointer).foregroundStyle(texDim)
                                .flowTarget("texture-lib-remove-\(i)", remove)
                        }
                    }
                }
                if user {
                    // the import tile: the core asks for the file (open_file)
                    let slot = picker
                    let importTile = { picker = -1; cmd("texdisp.import_texture", ["slot": slot]) }
                    Button(action: importTile) {
                        Text("+").font(.system(size: 24)).foregroundStyle(texDim).frame(width: 66, height: 66)
                            .overlay(RoundedRectangle(cornerRadius: 4).stroke(texDim.opacity(0.4)))
                    }
                    .buttonStyle(.pointer).flowTarget("texture-lib-import", importTile)
                }
            }
        }
    }

    private func pickTexture(_ path: String) {
        let slot = picker
        picker = -1
        cmd("texdisp.set_texture", ["slot": slot, "path": path])
    }

    // MARK: Adjust image (render_image_adjust_window)

    @ViewBuilder private func adjustWindow(_ adj: [String: Any], _ d: Density) -> some View {
        let set = { (k: String, v: Any) in cmd("texdisp.adjust", [k: v]) }
        let cancel = { cmd("texdisp.adjust", ["action": "cancel"]) }
        HStack {
            Text("Adjust image").font(.system(size: d.font, weight: .semibold))
            Spacer()
            Button(action: cancel) { Image(systemName: "xmark") }.buttonStyle(.pointer).foregroundStyle(texDim).flowTarget("texture-adjust-close", cancel)
        }
        HStack { Spacer(); TextureThumb(path: JSON.string(adj, "image"), size: 180, live: true); Spacer() }
        HStack { label("Brightness", d); TextureSlider(value: JSON.double(adj, "brightness"), range: -1...1, format: "%.2f", id: "texture-brightness") { set("brightness", $0) } }
        HStack { label("Contrast", d); TextureSlider(value: JSON.double(adj, "contrast"), range: -1...1, format: "%.2f", id: "texture-contrast") { set("contrast", $0) } }
        HStack { label("Sharpness", d); TextureSlider(value: JSON.double(adj, "sharpness"), range: 0...1, format: "%.2f", id: "texture-sharpness") { set("sharpness", $0) } }
        HStack { label("Blur", d); TextureSlider(value: JSON.double(adj, "blur"), range: 0...1, format: "%.2f", id: "texture-blur") { set("blur", $0) } }
        let color = JSON.bool(adj, "has_color")
        HStack { label("Hue", d); TextureSlider(value: JSON.double(adj, "hue"), range: -180...180, format: "%.0f°", enabled: color, id: "texture-hue") { set("hue", $0) } }
        if !color { Text("This texture is grayscale, so it has no hue to shift.").font(.system(size: d.smallFont)).foregroundStyle(texDim) }
        let reset = { set("action", "reset") }
        Button("Reset", action: reset).buttonStyle(.bordered).smallControl().flowTarget("texture-adjust-reset", reset)
        Divider()
        Text("The model updates when you release a slider. Save as copy writes the adjusted image to your texture library and points this layer at it.")
            .font(.system(size: d.smallFont)).foregroundStyle(texDim).fixedSize(horizontal: false, vertical: true)
        HStack {
            Spacer()
            let save = { cmd("texdisp.adjust", ["action": "save"]) }
            Button("Cancel", action: cancel).buttonStyle(.bordered).smallControl().flowTarget("texture-adjust-cancel", cancel)
            Button("Save as copy", action: save).buttonStyle(.borderedProminent).smallControl()
                .disabled(JSON.bool(adj, "identity")).flowTarget("texture-adjust-save", save)
        }
    }
}

/// A check box as ImGui draws it (a square, ticked when on); iOS has no checkbox toggle style.
struct CheckToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: configuration.isOn ? "checkmark.square.fill" : "square")
                    .foregroundStyle(configuration.isOn ? Color.accentColor : texDim)
                configuration.label
            }
        }
        .buttonStyle(.pointer).fingerRoom(h: 11)
    }
}

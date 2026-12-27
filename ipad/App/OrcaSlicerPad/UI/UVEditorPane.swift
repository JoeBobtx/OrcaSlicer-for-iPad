import Combine
import SwiftUI
import UIKit

// Round 6 T64: the Texture displacement tool's UV editor (GLGizmoTextureDisplacement's UV editor window, OrcaSlicer
// 2.5.1). The layout and the touch mapping follow the Android client's prepare/UVEditorPane.kt
// (LucasCoraca/orcaslicer-android, AGPL-3.0). The engine keeps the view, the selection and the edits (`texdisp.uv`);
// this pane draws what it returns and sends touches, the pointer and keys as canvas events.

/// The engine's view of the UV canvas (`uv_view` of texdisp.uv), read once per reply and then drawn.
struct UVCanvasView {
    var pan = CGPoint.zero, half = CGSize(width: 1, height: 1)
    var uvs: [Double] = [], tris: [Int] = [], island: [Int] = [], boundary: [Int] = []
    var islands = 0, mode = 0
    var fills: [UIColor] = []
    var selection: Set<Int> = [], selected = -1
    var hoverIsland = -1, hoverVertex = -1, hoverEdge = [-1, -1]
    var selVertices: [Int] = [], selEdges: [Int] = [], activeVertex = -1, activeEdge = [-1, -1]
    var dial: (at: CGPoint, deg: Double)?
    var modal = false, mirrored = false, tile = false
    var background = "", backgroundRevision = 0
    var lo = CGPoint.zero, hi = CGPoint(x: 1, y: 1)
    var status = ""

    init(_ d: [String: Any]) {
        func nums(_ k: String) -> [Double] { (d[k] as? [NSNumber])?.map(\.doubleValue) ?? [] }
        func ints(_ k: String) -> [Int] { (d[k] as? [NSNumber])?.map(\.intValue) ?? [] }
        func point(_ k: String, _ def: CGPoint) -> CGPoint { let v = nums(k); return v.count == 2 ? CGPoint(x: v[0], y: v[1]) : def }
        pan = point("pan", .zero)
        let h = point("half", CGPoint(x: 1, y: 1))
        half = CGSize(width: max(h.x, 1e-9), height: max(h.y, 1e-9))
        uvs = nums("uvs")
        tris = ints("tris")
        island = ints("vertex_island")
        boundary = ints("boundary")
        islands = JSON.int(d, "islands")
        mode = JSON.int(d, "mode")
        fills = (d["fills"] as? [[NSNumber]] ?? []).map { c in
            c.count < 4 ? .clear : UIColor(red: c[0].doubleValue, green: c[1].doubleValue, blue: c[2].doubleValue, alpha: c[3].doubleValue)
        }
        selection = Set(ints("selection"))
        selected = JSON.int(d, "selected", -1)
        if selected >= 0 { selection.insert(selected) }
        hoverIsland = JSON.int(d, "hover_island", -1)
        hoverVertex = JSON.int(d, "hover_vertex", -1)
        hoverEdge = ints("hover_edge")
        selVertices = ints("sel_vertices")
        selEdges = ints("sel_edges")
        activeVertex = JSON.int(d, "active_vertex", -1)
        activeEdge = ints("active_edge")
        if let v = d["dial"] as? [String: Any] {
            dial = (CGPoint(x: JSON.double(v, "x"), y: JSON.double(v, "y")), JSON.double(v, "deg"))
        }
        modal = JSON.bool(d, "modal")
        mirrored = JSON.bool(d, "mirrored")
        tile = JSON.bool(d, "tile")
        background = JSON.string(d, "background")
        backgroundRevision = JSON.int(d, "bg_revision")
        lo = point("bg_lo", .zero)
        hi = point("bg_hi", CGPoint(x: 1, y: 1))
        status = JSON.string(d, "status")
    }

    func screen(_ u: Double, _ v: Double, _ size: CGSize) -> CGPoint {
        CGPoint(x: ((u - pan.x) / half.width + 1) * 0.5 * size.width, y: ((v - pan.y) / half.height + 1) * 0.5 * size.height)
    }
    func vertex(_ i: Int, _ size: CGSize) -> CGPoint? {
        i >= 0 && 2 * i + 1 < uvs.count ? screen(uvs[2 * i], uvs[2 * i + 1], size) : nil
    }
    /// The middle of an island on screen (the flow test taps it).
    func centre(of k: Int, _ size: CGSize) -> CGPoint? {
        var x = 0.0, y = 0.0, n = 0.0
        for i in island.indices where island[i] == k {
            guard let p = vertex(i, size) else { continue }
            x += p.x; y += p.y; n += 1
        }
        return n > 0 ? CGPoint(x: x / n, y: y / n) : nil
    }
}

/// The UV editor's connection to the engine. The canvas logic is upstream's UVEditorCanvas (texdisp.uv): the touches go
/// there as its mouse events, one call at a time, and the view comes back to draw. A move that still waits is replaced
/// by the next one, so a drag never lags behind the finger.
@MainActor final class UVEditorModel: ObservableObject {
    static let shared = UVEditorModel()

    /// UVEditorCanvas::Command
    enum Command: Int {
        case frameAll, toggleSnap, averageScale, cut, projectFromView, join, unjoin, unwrap, seamAngle, connectIslands
        case selectMode, markSeams, seamPath, clearSeams, clearEdits, background, pickTexture, paneClosed, selectionChanged
    }

    @Published var view: UVCanvasView?
    /// The Add button: a touch counts as a click with Shift held.
    @Published var add = false
    /// R or S pressed on the pane: the next drag turns or scales the island ("" none).
    @Published var armed = ""
    @Published var expanded = false
    /// The layer whose image the texture library opens for.
    let pick = PassthroughSubject<Int, Never>()

    private(set) var size = CGSize.zero
    private(set) var replies = 0
    private var queue: [[String: Any]] = []
    private var running = false
    weak var app: AppModel?

    static var state: [String: Any]? { ToolState.texture.s["uv"] as? [String: Any] }

    func resized(_ s: CGSize) {
        guard s.width > 1, s.height > 1, s != size else { return }
        size = s
        post()
    }

    func run(_ c: Command, _ value: Double = 0) { post(["cmd": c.rawValue, "value": value]) }
    func key(_ code: Int) { post(["key": code]) }

    func event(_ name: String, _ p: CGPoint, held: Bool = false, shift: Bool = false, ctrl: Bool = false, wheel: Double = 0) {
        var a: [String: Any] = ["event": name, "x": Double(p.x), "y": Double(p.y), "shift": shift || add, "ctrl": ctrl, "held": held]
        if wheel != 0 { a["wheel"] = wheel }
        if let last = queue.last, last["event"] as? String == name, last["held"] as? Bool == held {
            if name == "move" { queue[queue.count - 1] = a; return }
            if name == "wheel" { a["wheel"] = wheel + JSON.double(last, "wheel"); queue[queue.count - 1] = a; return }
        }
        post(a)
    }

    func open(_ app: AppModel) {
        self.app = app
        armed = ""
        add = false
        post(["open": true])
    }

    func close() {
        expanded = false
        run(.paneClosed)
    }

    /// Reads the view again: another command changed the layer, the paint or the unwrap.
    func refresh() { if queue.isEmpty { post() } }

    var idle: Bool { queue.isEmpty && !running }

    private func post(_ args: [String: Any] = [:]) {
        queue.append(args)
        guard !running else { return }
        running = true
        Task { await drain() }
    }

    private func drain() async {
        while !queue.isEmpty {
            var a = queue.removeFirst()
            guard let app else { queue = []; break }
            if size.width > 1 { a["w"] = Int(size.width); a["h"] = Int(size.height) }
            let moving = a["event"] != nil && a["event"] as? String != "up"
            guard var r = await reply(app, a) else { continue }
            view = (r.removeValue(forKey: "uv_view") as? [String: Any]).map(UVCanvasView.init)
            replies += 1
            if !NSDictionary(dictionary: r).isEqual(to: ToolState.texture.s) { ToolState.texture.s = r }
            if !moving || view?.modal == true || view?.dial != nil || a["held"] as? Bool == true { app.redraw.send() }
        }
        running = false
    }

    /// Pointer events go straight to the engine (no busy mark, no project reread); the rest as every other command.
    private func reply(_ app: AppModel, _ a: [String: Any]) async -> [String: Any]? {
        if a["event"] != nil { return try? await app.engine.call("texdisp.uv", a) }
        return await app.run("texdisp.uv", a)
    }
}

/// Where the tool strip's content ends, seen from its window: below the window's end there are tools out of view.
private struct StripEnd: PreferenceKey {
    static let defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = nextValue() }
}

/// UVEditorPanel: the active Unwrap layer (its image, name and tile size), the backdrop (Height / Checker / Distortion),
/// Unwrap with Seam angle and Connect islands, the selection modes, seam marking, the island tools, Snap and Frame all,
/// the canvas and its status line. Touch, as in the Android port's UVEditorPane: one finger = the left button (Add =
/// Shift), two fingers pan and pinch, a long press then drag = the right button (rotate the island); R and S on the
/// strip start the desktop's modal rotate and scale with the next drag. A pointer has the desktop's three buttons and
/// the wheel, and the pane takes R, S, F, Home, Return and Esc after a click in it.
struct UVEditorPaneView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject private var tool = ToolState.texture
    @ObservedObject private var uv = UVEditorModel.shared
    @State private var stripEnd: CGFloat = 0

    private var p: [String: Any] { tool.s["uv"] as? [String: Any] ?? [:] }
    private var hasLayer: Bool { JSON.bool(p, "has_layer") }
    private var mode: Int { JSON.int(p, "select_mode") }

    /// What another command can change under the pane: the view is read again when one of these does.
    private var signature: String {
        ["layer_name", "unwrapped", "stale", "island_count", "background", "image", "tile_mm", "select_mode", "has_seams", "has_uv_edits"]
            .map { "\(p[$0] ?? "")" }.joined(separator: "|") + "|\(JSON.int(tool.s, "active", -1))|\(app.gizmoRevision)|\(app.projectRevision)"
    }

    var body: some View {
        let d = density.current
        if tool.s["uv"] is [String: Any] {
            VStack(alignment: .leading, spacing: 6) {
                header(d)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { backdrops; unwrap(d); angle(d); connect(d) }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) { backdrops; unwrap(d) }
                        HStack(spacing: 8) { angle(d); connect(d) }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) { backdrops; unwrap(d) }
                        angle(d)
                        connect(d)
                    }
                }
                HStack(alignment: .top, spacing: 6) {
                    GeometryReader { g in strip(g.size.height) }.frame(width: 70)
                    canvas
                }
                HStack(alignment: .top) {
                    Text(hint).lineLimit(2).flowFrame("uv-status")
                    Spacer(minLength: 8)
                    Text(JSON.string(p, "stats")).lineLimit(1).layoutPriority(1)
                }
                .font(.system(size: d.smallFont)).foregroundStyle(texDim).monospacedDigit()
            }
            .padding(10)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12))
            .accessibilityElement(children: .contain).accessibilityLabel("UV Editor")
            .onChange(of: signature) { _, _ in uv.refresh() }
            .flowFrame("uv-pane")
        }
    }

    private var hint: String {
        switch uv.armed {
        case "R": return "Drag on the canvas to rotate the island. A second finger cancels."
        case "S": return "Drag on the canvas to scale the island. A second finger cancels."
        default:
            let text = uv.view?.status ?? ""
            guard !density.pointerInUse, let bar = text.range(of: "  |  ") else { return text }
            // The desktop's line names the mouse; without one, the fingers that do the same
            return text[..<bar.lowerBound].replacingOccurrences(of: "Click", with: "Tap") + "  |  Add = multi-select, pinch = zoom, two fingers = pan"
        }
    }

    // MARK: The rows above the canvas

    private func header(_ d: Density) -> some View {
        let pick = { if hasLayer { uv.pick.send(JSON.int(tool.s, "active", -1)) } }
        let close = { uv.close() }
        let grow = { uv.expanded.toggle() }
        return HStack(spacing: 8) {
            Button(action: pick) { TextureThumb(path: JSON.string(p, "image"), size: 30) }
                .buttonStyle(.pointer).disabled(!hasLayer).flowTarget("uv-texture", pick)
                .tip("Change texture - choose another one from the texture library").accessibilityLabel("Change texture")
            VStack(alignment: .leading, spacing: 0) {
                Text(hasLayer ? JSON.string(p, "layer_name") : "No layer mapped with Unwrap")
                    .font(.system(size: d.font, weight: .semibold)).lineLimit(1)
                if hasLayer {
                    Text(String(format: "%.1f mm tile", JSON.double(p, "tile_mm"))).font(.system(size: d.smallFont)).foregroundStyle(texDim)
                        .tip("The active layer's tile size: how much of the model one repeat of the texture covers. The canvas is measured in tiles, so one grid cell is one repeat. Change it with Tile size in the layer's settings.")
                }
            }
            Spacer(minLength: 4)
            Button(action: grow) {
                Image(systemName: uv.expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right").hitArea(d)
            }
            .buttonStyle(.pointer).foregroundStyle(texDim).flowTarget("uv-expand", grow)
            .accessibilityLabel(uv.expanded ? "Smaller" : "Larger").tip(uv.expanded ? "Dock the UV editor" : "Fill the canvas with the UV editor")
            Button(action: close) { Image(systemName: "xmark").hitArea(d) }
                .buttonStyle(.pointer).foregroundStyle(texDim).flowTarget("uv-close", close).accessibilityLabel("Close")
        }
    }

    private var backdrops: some View {
        let on = JSON.int(p, "background")
        return HStack(spacing: 2) {
            tool("texture_displacement_uv_bg_height", on: on == 0, why: noLayer, id: "uv-bg-0",
                 help: "Height map - show the layer's texture under the islands") { uv.run(.background, 0) }
            tool("texture_displacement_checker", on: on == 1, why: noLayer, id: "uv-bg-1",
                 help: "Checker - a test grid; squares stay square where the unwrap does not stretch") { uv.run(.background, 1) }
            tool("texture_displacement_distortion", on: on == 2, why: noLayer, id: "uv-bg-2",
                 help: "Distortion - color each island by how much the unwrap stretches it") { uv.run(.background, 2) }
        }
    }

    private func unwrap(_ d: Density) -> some View {
        let stale = JSON.bool(p, "stale"), due = stale || !JSON.bool(p, "unwrapped")
        let go = { if hasLayer { uv.run(.unwrap) } }
        return Button(action: go) {
            HStack(spacing: 5) {
                Image("texture_displacement_map_unwrap").resizable().scaledToFit().frame(width: 18, height: 18)
                Text("Unwrap").font(.system(size: d.smallFont, weight: due ? .semibold : .regular))
                if stale { Circle().fill(.orange).frame(width: 7, height: 7).accessibilityLabel("Out of date") }
            }
            .padding(.horizontal, 8).frame(height: 32)
            .background(due && hasLayer ? Color.accentColor.opacity(0.22) : Color.gray.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
            .opacity(hasLayer ? 1 : 0.4)
        }
        .buttonStyle(.pointer).disabled(!hasLayer).flowTarget("uv-unwrap", go)
        .tip(!hasLayer ? noLayer
              : stale ? "Out of date - the paint, the seams or the seam angle changed since this unwrap was made. Press to unwrap again."
              : "Flatten the painted area into UV islands. It is computed only when you press this, not on every edit - so paint, change the seam angle or mark seams first, then press Unwrap.")
    }

    private func angle(_ d: Density) -> some View {
        let v = JSON.double(p, "seam_angle", 45)
        func step(_ by: Double) -> () -> Void { { if hasLayer { uv.run(.seamAngle, min(90, max(5, v + by))) } } }
        return HStack(spacing: 4) {
            Text("Seam angle").font(.system(size: d.smallFont)).lineLimit(1).fixedSize()
            Button(action: step(-5)) { Image(systemName: "minus").frame(width: 28, height: 32).contentShape(Rectangle()) }
                .disabled(!hasLayer || v <= 5).flowTarget("uv-angle-less", step(-5)).accessibilityLabel("Lower seam angle")
            Text(String(format: "%.0f°", v)).font(.system(size: d.smallFont)).monospacedDigit().frame(width: 30).flowFrame("uv-angle")
            Button(action: step(5)) { Image(systemName: "plus").frame(width: 28, height: 32).contentShape(Rectangle()) }
                .disabled(!hasLayer || v >= 90).flowTarget("uv-angle-more", step(5)).accessibilityLabel("Raise seam angle")
        }
        .buttonStyle(.pointer)
        .tip("Edges sharper than this are cut, and the pieces either side of them are flattened separately. Lower it to cut more. Takes effect at the next Unwrap.")
    }

    private func connect(_ d: Density) -> some View {
        let on = JSON.bool(p, "connect")
        return Toggle(isOn: Binding(get: { on }, set: { uv.run(.connectIslands, $0 ? 1 : 0) })) {
            Text("Connect islands").font(.system(size: d.smallFont)).lineLimit(1).fixedSize()
        }
        .toggleStyle(CheckToggleStyle()).disabled(!hasLayer)
        .flowTarget("uv-connect") { if hasLayer { uv.run(.connectIslands, on ? 0 : 1) } }
        .tip("Lay the unwrap out as a connected net: pieces that share an edge are unfolded next to each other (a cube becomes a joined net rather than six loose squares). They stay separate islands, so you can still move any of them by hand afterwards.")
    }

    // MARK: The strip beside the canvas

    private struct StripTool: Identifiable {
        let id: String, icon: String, on: Bool, why: String, help: String
        var symbol = ""
        let run: () -> Void
    }

    /// Why a tool is off, as the desktop's tooltip says ("" = it is on).
    private var noLayer: String {
        hasLayer ? "" : "The pane follows the active texture layer, and that layer has to be mapped with Unwrap (LSCM). Add a layer and set its Mapping to Unwrap."
    }
    private func first(_ whys: String...) -> String { whys.first { !$0.isEmpty } ?? "" }

    private var tools: [[StripTool]] {
        let marking = JSON.bool(p, "mark_seams"), snap = JSON.bool(p, "snap")
        let islands = first(noLayer, JSON.bool(p, "has_islands") ? "" : "Press Unwrap first - there are no islands to work on yet.")
        let one = first(islands, mode == 0 && JSON.int(p, "selected", -1) >= 0 ? "" : "Click an island on the canvas first, in Island mode.")
        func ic(_ n: String) -> String { "texture_displacement_uv_\(n)" }
        func t(_ id: String, _ icon: String, _ on: Bool, _ why: String, _ help: String, symbol: String = "", _ run: @escaping () -> Void) -> StripTool {
            StripTool(id: id, icon: icon, on: on, why: why, help: help, symbol: symbol, run: run)
        }
        func arm(_ k: String) -> () -> Void { { uv.armed = uv.armed == k ? "" : k } }
        return [
            [t("uv-mode-0", ic("select_island"), mode == 0, islands, "Island - work on whole islands. Click one to select it, then drag to move it, right-drag to rotate it, or press R to rotate and S to scale with the mouse (click or Enter to confirm, Esc to cancel).") { uv.run(.selectMode, 0) },
             t("uv-mode-1", ic("select_vertex"), mode == 1, islands, "Vertex - drag vertices to reshape an island by hand; Shift adds to the selection, Ctrl toggles one in or out of it.") { uv.run(.selectMode, 1) },
             t("uv-mode-2", ic("select_edge"), mode == 2, islands, "Edge - drag edges to reshape an island by hand; Shift adds to the selection, Ctrl toggles one in or out of it.") { uv.run(.selectMode, 2) },
             t("uv-add", "", uv.add, islands, "Add - every touch adds to the selection, as a click with Shift held", symbol: "plus.square.on.square") { uv.add.toggle() },
             t("uv-rotate", "", uv.armed == "R", one, "Rotate - the next drag on the canvas turns the island (R)", symbol: "arrow.clockwise", arm("R")),
             t("uv-scale", "", uv.armed == "S", one, "Scale - the next drag on the canvas scales the island (S)", symbol: "arrow.up.left.and.arrow.down.right.square", arm("S"))],
            [t("uv-seam", ic("seam"), marking, noLayer, "Mark seams - click edges on the model to cut the unwrap along them. The edge under the cursor is highlighted yellow; click to mark it red, click a red edge again to unmark it. Painting is paused while this is on.") { uv.run(.markSeams, marking ? 0 : 1) },
             t("uv-path", ic("path"), JSON.bool(p, "seam_path"), first(noLayer, marking ? "" : "Turn Mark seams on first - Path is a quicker way of marking them."), "Path - instead of clicking every edge, click a start point and then an end point: the whole shortest path between them is seamed at once. Available while marking seams.") { uv.run(.seamPath, JSON.bool(p, "seam_path") ? 0 : 1) },
             t("uv-clear-seams", "texture_displacement_cross", false, first(noLayer, JSON.bool(p, "has_seams") ? "" : "No seams are marked on this layer."), "Clear seams - remove every seam marked on this layer") { uv.run(.clearSeams) }],
            [t("uv-average", ic("avg_scale"), false, islands, "Average scale - give every island the same texel density") { uv.run(.averageScale) },
             t("uv-cut", ic("cut"), false, one, "Cut - split the selected island across its long axis") { uv.run(.cut) },
             t("uv-join", ic("join"), false, one, "Join - unfold the selected island onto its nearest neighbour along their shared edge") { uv.run(.join) },
             t("uv-unjoin", ic("unjoin"), false, one, "Unjoin - send the selected island back to its own packed position") { uv.run(.unjoin) }],
            [t("uv-clear-edits", ic("clear_edits"), false, first(noLayer, JSON.bool(p, "has_uv_edits") ? "" : "No islands have been reshaped by hand, so there is nothing to discard."), "Clear UV edits - discard all manual vertex/edge moves and return the unwrap to its automatic shape") { uv.run(.clearEdits) },
             t("uv-snap", ic("snap"), snap, noLayer, "Snap - stick islands together when dragging one against another") { uv.run(.toggleSnap) },
             t("uv-frame", ic("frame"), false, noLayer, "Frame all islands, fitting every one of them in view (Home or F).") { uv.run(.frameAll) }],
        ]
    }

    /// Two columns, so that the strip stands beside a canvas of the docked pane's height; it scrolls when that is less,
    /// and then fades at the bottom until its last tools are in view.
    private func strip(_ height: CGFloat) -> some View {
        ScrollView(.vertical, showsIndicators: false) {
            VStack(spacing: 5) {
                ForEach(Array(tools.enumerated()), id: \.offset) { i, group in
                    if i > 0 { Divider().frame(width: 60) }
                    VStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(stride(from: 0, to: group.count, by: 2)), id: \.self) { row in
                            HStack(spacing: 2) {
                                ForEach(group[row..<min(row + 2, group.count)]) { t in
                                    tool(t.icon, symbol: t.symbol, on: t.on, why: t.why, id: t.id, help: t.help, t.run).frame(width: 34)
                                }
                            }
                        }
                    }
                    .frame(width: 70, alignment: .leading)
                }
            }
            .background(GeometryReader { g in
                Color.clear.preference(key: StripEnd.self, value: g.frame(in: .named("uv-strip")).maxY)
            })
            .frame(minHeight: height, alignment: .top)
        }
        .coordinateSpace(name: "uv-strip")
        .onPreferenceChange(StripEnd.self) { stripEnd = $0 }
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, stripEnd > height + 4 ? .clear : .black], startPoint: .top, endPoint: .bottom).frame(height: 26)
            }
        }
    }

    private func tool(_ image: String, symbol: String = "", on: Bool, why: String, id: String, help: String,
                      _ action: @escaping () -> Void) -> some View {
        let enabled = why.isEmpty
        let run = { if enabled { action() } }
        return Button(action: run) {
            Group {
                if symbol.isEmpty { Image(image).resizable().scaledToFit() } else { Image(systemName: symbol).resizable().scaledToFit().padding(2) }
            }
            .frame(width: 21, height: 21).frame(width: 34, height: 34)
            .background(on && enabled ? Color.accentColor.opacity(0.18) : Color.clear, in: RoundedRectangle(cornerRadius: 4))
            .overlay(RoundedRectangle(cornerRadius: 4).stroke(on && enabled ? Color.accentColor : Color.clear, lineWidth: 1))
            .opacity(enabled ? 1 : 0.35).contentShape(Rectangle())
        }
        .buttonStyle(.pointer).disabled(!enabled).tip(enabled ? help : why)
        .accessibilityLabel(help.components(separatedBy: " - ").first ?? help).accessibilityAddTraits(on ? .isSelected : [])
        .flowTarget(id, run)
    }

    private var canvas: some View {
        UVCanvasRepresentable(view: uv.view)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay {
                if !hasLayer {
                    Text(noLayer).font(.system(size: density.current.smallFont)).foregroundStyle(.white.opacity(0.8))
                        .multilineTextAlignment(.center).padding(20)
                }
            }
            .flowFrame("uv-canvas")
    }
}

private struct UVCanvasRepresentable: UIViewRepresentable {
    let view: UVCanvasView?
    func makeUIView(context: Context) -> UVTouchCanvas { UVTouchCanvas(frame: .zero) }
    func updateUIView(_ v: UVTouchCanvas, context: Context) { v.content = view }
}

/// UVEditorCanvas::render from the engine's view, and the touches as its mouse events.
final class UVTouchCanvas: UIView {
    static weak var current: UVTouchCanvas?

    var content: UVCanvasView? { didSet { loadBackground(); setNeedsDisplay() } }
    private var model: UVEditorModel { .shared }
    private var image: UIImage?, imageKey = ""

    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = true
        isMultipleTouchEnabled = true
        contentMode = .redraw
        accessibilityIdentifier = "uv-canvas-view"
        let scroll = UIPanGestureRecognizer(target: self, action: #selector(onScroll(_:)))
        scroll.allowedTouchTypes = []
        scroll.allowedScrollTypesMask = .all
        addGestureRecognizer(scroll)
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinch(_:)))
        pinch.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        addGestureRecognizer(pinch)
        addGestureRecognizer(UIHoverGestureRecognizer(target: self, action: #selector(onHover(_:))))
        Self.current = self
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layoutSubviews() {
        super.layoutSubviews()
        model.resized(bounds.size)
    }

    private func loadBackground() {
        let key = content.map { "\($0.background)#\($0.backgroundRevision)" } ?? ""
        guard key != imageKey else { return }
        imageKey = key
        image = content.flatMap { $0.background.isEmpty ? nil : (try? Data(contentsOf: URL(fileURLWithPath: $0.background))).flatMap { UIImage(data: $0) } }
    }

    // MARK: Touches

    private enum Gesture { case none, left, two, right, middle, modal }
    private var gesture = Gesture.none
    private var fingers: [UITouch] = []
    private var start = CGPoint.zero, last = CGPoint.zero, span = CGFloat(0), moved = false
    private var press: Task<Void, Never>?

    private func modifiers(_ e: UIEvent?) -> (shift: Bool, ctrl: Bool) {
        let m = e?.modifierFlags ?? []
        return (m.contains(.shift), m.contains(.control) || m.contains(.command))
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        becomeFirstResponder()
        for t in touches where !fingers.contains(t) { fingers.append(t) }
        let p = fingers[0].location(in: self), m = modifiers(event)
        if fingers.count >= 2 {
            press?.cancel()
            switch gesture {
            case .modal:   // the second finger takes the turn or the scale back
                model.key(27)
                gesture = .none
            case .left, .right, .none:
                if gesture == .left { model.event("up", last) } else if gesture == .right { model.event("rup", last) }
                let (c, s) = pair()
                model.event("mdown", c)
                gesture = .two
                last = c
                span = s
            default: break
            }
            return
        }
        start = p
        last = p
        moved = false
        if !model.armed.isEmpty {   // R or S on the strip: the turn starts where the finger lands
            let key = model.armed == "R" ? 82 : 83
            model.armed = ""
            model.event("move", p)
            model.key(key)
            gesture = .modal
            return
        }
        let buttons = event?.buttonMask ?? []
        if buttons.contains(.secondary) {
            model.event("rdown", p, shift: m.shift, ctrl: m.ctrl)
            gesture = .right
        } else if buttons.contains(.button(3)) {
            model.event("mdown", p)
            gesture = .middle
        } else {
            model.event("down", p, shift: m.shift, ctrl: m.ctrl)
            gesture = .left
            if fingers[0].type != .indirectPointer, content?.mode == 0 { waitForPress() }
        }
    }

    /// A long press is the right button: the island under the finger turns with the drag.
    private func waitForPress() {
        press?.cancel()
        press = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled, let self, self.gesture == .left, !self.moved else { return }
            self.model.event("up", self.last)
            self.model.event("rdown", self.last)
            self.gesture = .right
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
    }

    private func pair() -> (CGPoint, CGFloat) {
        let a = fingers[0].location(in: self), b = fingers[1].location(in: self)
        return (CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2), hypot(a.x - b.x, a.y - b.y))
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let f = fingers.first else { return }
        if gesture == .two {
            guard fingers.count >= 2 else { return }
            let (c, s) = pair()
            model.event("move", c)
            if span > 0, s > 0, abs(s / span - 1) > 0.01 {
                // m_zoom *= 0.9 ^ (rotation / 120): spreading the fingers zooms in
                model.event("wheel", c, wheel: 120 * log(Double(s / span)) / -log(0.9))
                span = s
            }
            last = c
            return
        }
        let p = f.location(in: self), m = modifiers(event)
        guard gesture != .none, p != last else { return }
        if !moved, hypot(p.x - start.x, p.y - start.y) > 8 { moved = true; press?.cancel() }
        if gesture == .left, !moved, f.type != .indirectPointer { return }   // a resting finger trembles: no drag yet
        model.event("move", p, held: gesture == .left, shift: m.shift, ctrl: m.ctrl)
        last = p
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, event) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { lift(touches, event) }

    private func lift(_ touches: Set<UITouch>, _ event: UIEvent?) {
        fingers.removeAll { touches.contains($0) }
        let m = modifiers(event)
        if gesture == .two, fingers.count < 2 {
            model.event("mup", last)
            gesture = .none
        }
        guard fingers.isEmpty else { return }
        press?.cancel()
        switch gesture {
        case .left: model.event("up", last, shift: m.shift, ctrl: m.ctrl)
        case .right: model.event("rup", last)
        case .middle: model.event("mup", last)
        case .modal: model.key(13)   // lifting confirms, as Return does
        default: break
        }
        gesture = .none
    }

    @objc private func onScroll(_ g: UIPanGestureRecognizer) {
        let d = g.translation(in: self).y
        guard g.state == .changed, d != 0 else { return }
        g.setTranslation(.zero, in: self)
        model.event("wheel", g.location(in: self), wheel: Double(d) * 4)
    }
    @objc private func onPinch(_ g: UIPinchGestureRecognizer) {
        guard g.state == .changed, g.scale > 0 else { return }
        model.event("wheel", g.location(in: self), wheel: 120 * log(Double(g.scale)) / -log(0.9))
        g.scale = 1
    }
    @objc private func onHover(_ g: UIHoverGestureRecognizer) {
        guard gesture == .none, g.state == .began || g.state == .changed else { return }
        model.event("move", g.location(in: self))
    }

    // MARK: Keys

    override var canBecomeFirstResponder: Bool { true }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let rest = presses.filter { !take($0.key) }
        if !rest.isEmpty { super.pressesBegan(rest, with: event) }
    }

    /// R, S, F, Home, Return and Esc are the canvas's; every other key goes on to the app.
    private func take(_ k: UIKey?) -> Bool {
        guard let k, k.modifierFlags.isDisjoint(with: [.command, .control, .alternate]) else { return false }
        switch k.keyCode {
        case .keyboardR: model.key(82)
        case .keyboardS: model.key(83)
        case .keyboardF, .keyboardHome: model.key(70)
        case .keyboardReturnOrEnter, .keypadEnter:
            guard content?.modal == true else { return false }
            model.key(13)
        case .keyboardEscape:
            guard content?.modal == true else { return false }
            model.key(27)
        default: return false
        }
        return true
    }

    // MARK: Drawing

    private static func grey(_ v: CGFloat, _ a: CGFloat = 1) -> UIColor { UIColor(white: v, alpha: a) }
    private static let halo = UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1)
    private static let boundary = UIColor(red: 0.93, green: 0.93, blue: 0.94, alpha: 1)
    private static let hover = UIColor(red: 0.72, green: 0.98, blue: 0.93, alpha: 1)
    private static let selFill = UIColor(red: 0.15, green: 0.85, blue: 0.75, alpha: 0.24)
    private static let selWire = UIColor(red: 0.55, green: 1, blue: 0.92, alpha: 0.55)
    private static let selEdge = UIColor(red: 0.16, green: 0.90, blue: 0.78, alpha: 1)
    private static let dialColor = UIColor(red: 1, green: 0.85, blue: 0.2, alpha: 0.9)

    override func draw(_ rect: CGRect) {
        guard let c = UIGraphicsGetCurrentContext() else { return }
        Self.grey(0.16).setFill()
        c.fill(bounds)
        guard let v = content else { return }
        let size = bounds.size
        backdrop(c, v, size)

        // the islands' triangles, by how they are drawn
        let all = CGMutablePath(), plain = CGMutablePath(), chosen = CGMutablePath(), hovered = CGMutablePath()
        var filled: [Int: CGMutablePath] = [:]
        for t in stride(from: 0, to: v.tris.count - 2, by: 3) {
            guard let a = v.vertex(v.tris[t], size), let b = v.vertex(v.tris[t + 1], size), let d = v.vertex(v.tris[t + 2], size) else { continue }
            let k = v.tris[t] < v.island.count ? v.island[v.tris[t]] : -1
            func put(_ p: CGMutablePath) { p.move(to: a); p.addLine(to: b); p.addLine(to: d); p.closeSubpath() }
            put(all)
            if v.selection.contains(k) { put(chosen) } else { put(plain) }
            if k >= 0, k == v.hoverIsland, !v.selection.contains(k) { put(hovered) }
            if k >= 0, k < v.fills.count {
                let p = filled[k] ?? CGMutablePath()
                put(p)
                filled[k] = p
            }
        }
        if v.islands > 0 {   // what no island covers is dimmed
            c.beginTransparencyLayer(auxiliaryInfo: nil)
            Self.grey(0.16, 0.72).setFill()
            c.fill(bounds)
            c.setBlendMode(.clear)
            c.addPath(all)
            c.fillPath()
            c.endTransparencyLayer()
        }
        grid(c, v, size)

        func fill(_ p: CGPath, _ color: UIColor) { c.addPath(p); color.setFill(); c.fillPath() }
        func stroke(_ p: CGPath, _ color: UIColor, _ width: CGFloat) {
            c.addPath(p); color.setStroke(); c.setLineWidth(width); c.setLineCap(.square); c.strokePath()
        }
        for (k, p) in filled { fill(p, v.fills[k]) }
        fill(chosen, Self.selFill)
        if v.fills.isEmpty { fill(hovered, Self.grey(1, 0.12)) }
        let px = 1 / max(1, contentScaleFactor)
        c.saveGState()
        c.translateBy(x: 1, y: 1)
        stroke(all, Self.grey(0, 0.35), px)
        c.restoreGState()
        stroke(plain, Self.grey(1, 0.30), px)
        stroke(chosen, Self.selWire, px)

        // the islands' outlines: plain, under the pointer, selected
        let lines = [CGMutablePath(), CGMutablePath(), CGMutablePath()]
        for e in stride(from: 0, to: v.boundary.count - 1, by: 2) {
            guard let a = v.vertex(v.boundary[e], size), let b = v.vertex(v.boundary[e + 1], size) else { continue }
            let k = v.boundary[e] < v.island.count ? v.island[v.boundary[e]] : -1
            let p = lines[v.selection.contains(k) ? 2 : k >= 0 && k == v.hoverIsland ? 1 : 0]
            p.move(to: a)
            p.addLine(to: b)
        }
        func outlined(_ p: CGPath, _ color: UIColor, _ width: CGFloat, _ halo: CGFloat) {
            guard !p.isEmpty else { return }
            stroke(p, Self.halo, width + 2 * halo)
            stroke(p, color, width)
        }
        outlined(lines[0], Self.boundary, 1.5, 1.25)
        outlined(lines[1], Self.hover, 2.5, 1.5)
        outlined(lines[2], Self.selEdge, 3, 1.75)

        func handle(_ i: Int, _ s: CGFloat, _ color: UIColor) {
            guard let p = v.vertex(i, size) else { return }
            for (w, col) in [(s + 4, Self.halo), (s, color)] {
                col.setFill()
                c.fill(CGRect(x: p.x - w / 2, y: p.y - w / 2, width: w, height: w))
            }
        }
        func edge(_ a: Int, _ b: Int, _ color: UIColor, _ width: CGFloat) -> Bool {
            guard let p = v.vertex(a, size), let q = v.vertex(b, size) else { return false }
            let l = CGMutablePath()
            l.move(to: p)
            l.addLine(to: q)
            outlined(l, color, width, 2)
            return true
        }
        if v.mode == 1 {
            if v.hoverVertex >= 0, !v.selVertices.contains(v.hoverVertex) { handle(v.hoverVertex, 7, Self.hover) }
            for i in v.selVertices.isEmpty ? [v.activeVertex] : v.selVertices { handle(i, 8, Self.selEdge) }
        } else if v.mode == 2 {
            if v.hoverEdge.count == 2 { _ = edge(v.hoverEdge[0], v.hoverEdge[1], Self.hover, 3) }
            let e = v.selEdges.isEmpty ? v.activeEdge : v.selEdges
            for i in stride(from: 0, to: e.count - 1, by: 2) where edge(e[i], e[i + 1], Self.selEdge, 4) {
                handle(e[i], 6, Self.selEdge)
                handle(e[i + 1], 6, Self.selEdge)
            }
        }
        if let dial = v.dial { draw(dial: dial.deg, at: v.screen(dial.at.x, dial.at.y, size), c) }
    }

    private func backdrop(_ c: CGContext, _ v: UVCanvasView, _ size: CGSize) {
        guard let image else { return }
        let u0 = Int(v.lo.x.rounded(.down)), u1 = Int(v.hi.x.rounded(.up)), v0 = Int(v.lo.y.rounded(.down)), v1 = Int(v.hi.y.rounded(.up))
        guard u1 > u0, v1 > v0, (u1 - u0) * (v1 - v0) <= 400 else { return }
        c.interpolationQuality = .medium
        for i in u0..<u1 {
            for j in v0..<v1 {
                let a = v.screen(Double(i), Double(j), size), b = v.screen(Double(i + 1), Double(j + 1), size)
                let r = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
                guard r.intersects(bounds) else { continue }
                let fx = v.mirrored && i % 2 != 0, fy = v.mirrored && j % 2 != 0
                c.saveGState()
                c.translateBy(x: fx ? r.maxX : r.minX, y: fy ? r.maxY : r.minY)
                c.scaleBy(x: fx ? -1 : 1, y: fy ? -1 : 1)
                image.draw(in: CGRect(origin: .zero, size: r.size))
                c.restoreGState()
            }
        }
    }

    /// One cell is one repeat of the texture; the step doubles or halves so that 4 to 40 cells are in view.
    private func grid(_ c: CGContext, _ v: UVCanvasView, _ size: CGSize) {
        let span = 2 * min(v.half.width, v.half.height)
        var step = 1.0
        while span / step > 40 { step *= 2 }
        while step > 0.01, span / step < 4 { step /= 2 }
        let p = CGMutablePath()
        var u = ((v.pan.x - v.half.width) / step).rounded(.down) * step
        while u <= v.pan.x + v.half.width {
            let x = v.screen(u, 0, size).x
            p.move(to: CGPoint(x: x, y: 0))
            p.addLine(to: CGPoint(x: x, y: size.height))
            u += step
        }
        var w = ((v.pan.y - v.half.height) / step).rounded(.down) * step
        while w <= v.pan.y + v.half.height {
            let y = v.screen(0, w, size).y
            p.move(to: CGPoint(x: 0, y: y))
            p.addLine(to: CGPoint(x: size.width, y: y))
            w += step
        }
        c.addPath(p)
        Self.grey(1, 0.08).setStroke()
        c.setLineWidth(1)
        c.strokePath()
        let a = v.screen(0, 0, size), b = v.screen(1, 1, size)   // the texture's first tile
        let r = CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
        for (width, color) in [(CGFloat(3.5), Self.halo), (1.5, UIColor(red: 0.70, green: 0.70, blue: 0.72, alpha: 1))] {
            color.setStroke()
            c.stroke(r, width: width)
        }
    }

    private func draw(dial deg: Double, at o: CGPoint, _ c: CGContext) {
        let r = 90.0
        func at(_ degrees: Double, _ k: Double) -> CGPoint {
            let a = degrees * .pi / 180
            return CGPoint(x: o.x + cos(a) * r * k, y: o.y + sin(a) * r * k)
        }
        let p = CGMutablePath()
        p.addEllipse(in: CGRect(x: o.x - r, y: o.y - r, width: 2 * r, height: 2 * r))
        for t in stride(from: 0.0, to: 360, by: 15) {
            let main = t.truncatingRemainder(dividingBy: 90) == 0
            p.move(to: at(t, main ? 0.80 : 0.90))
            p.addLine(to: at(t, main ? 1.08 : 1.0))
        }
        p.move(to: o)
        p.addLine(to: at(deg, 1.12))
        c.addPath(p)
        Self.dialColor.setStroke()
        c.setLineWidth(2)
        c.strokePath()
        let text = String(format: "%.0f°", deg) as NSString
        text.draw(at: CGPoint(x: o.x + 6, y: o.y + 6), withAttributes: [.font: UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
                                                                        .foregroundColor: Self.dialColor])
    }
}

/// Where the pane stands: docked at the canvas's lower right beside the tool's panel, or over the whole canvas.
@MainActor final class UVEditorDock {
    private var watch: Set<AnyCancellable> = []
    private var docked: [NSLayoutConstraint] = [], full: [NSLayoutConstraint] = [], above: [NSLayoutConstraint] = []
    private var big = false
    private weak var pane: UIView?
    /// The panel stands at the bottom (T77): the pane goes above it.
    var low = false { didSet { if low != oldValue { place() } } }

    private func place() {
        NSLayoutConstraint.deactivate(docked + full + above)
        NSLayoutConstraint.activate(big ? full : low ? above : docked)
        pane?.superview?.setNeedsLayout()
    }

    init(_ pane: UIView, panel: UIView, safe: UILayoutGuide) {
        pane.isHidden = true
        // the hosted view's own width must not win over the place beside the panel
        for axis in [NSLayoutConstraint.Axis.horizontal, .vertical] {
            pane.setContentCompressionResistancePriority(.fittingSizeLevel, for: axis)
            pane.setContentHuggingPriority(.fittingSizeLevel, for: axis)
        }
        let beside = pane.leadingAnchor.constraint(greaterThanOrEqualTo: panel.trailingAnchor, constant: 10)
        beside.priority = .defaultHigh   // a narrow canvas has no room beside the panel: the pane covers its lower part
        let wide = pane.widthAnchor.constraint(equalToConstant: 560)
        wide.priority = .defaultLow
        docked = [
            pane.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -10),
            pane.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -10),
            pane.heightAnchor.constraint(equalTo: safe.heightAnchor, multiplier: 0.58),
            pane.widthAnchor.constraint(greaterThanOrEqualToConstant: 330),
            pane.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 10),
            beside, wide,
        ]
        full = [
            pane.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 10),
            pane.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -10),
            pane.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            pane.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -10),
        ]
        let tall = pane.heightAnchor.constraint(equalTo: safe.heightAnchor, multiplier: 0.5)
        tall.priority = UILayoutPriority(700)   // the panel's rows hold at 750
        above = [
            pane.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 10),
            pane.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -10),
            pane.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            pane.bottomAnchor.constraint(lessThanOrEqualTo: panel.topAnchor, constant: -10),
            tall,
        ]
        self.pane = pane
        place()
        ToolState.texture.$s.map { $0["uv"] is [String: Any] }.removeDuplicates()
            .sink { [weak pane] shown in pane?.isHidden = !shown }.store(in: &watch)
        UVEditorModel.shared.$expanded.removeDuplicates().sink { [weak self] big in
            self?.big = big
            self?.place()
        }.store(in: &watch)
    }
}

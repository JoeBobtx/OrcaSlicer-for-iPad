import SwiftUI
import UIKit

/// T64: 2.5.1's TextureImportDialog "Import Model" (question kind `texture_import`): a textured or vertex-coloured model
/// becomes painted filaments. Preview with its Original and Multi-Color tabs, Color Count, Smooth Level, Auto and Apply,
/// and the Filament Mapping rows. The core runs the dialog's code and draws the preview; every change comes back as a new
/// question (`LoopingQuestion`).
@MainActor final class TextureImportModel: LoopingQuestion {
    static weak var current: TextureImportModel?

    struct Filament: Identifiable {
        let id: Int, number: Int, name: String, color: String, kind: Int
        let parts: [(color: String, number: Int, ratio: Int)]
    }
    struct Row: Identifiable { let id: Int; let source: String; let target: Int }
    struct Camera: Equatable { var yaw = 0.6, pitch = 0.5, zoom = 1.0, panX = 0.0, panY = 0.0 }

    @Published private(set) var image: UIImage?
    /// The sliders while they move; the core's values otherwise.
    @Published var count = 4.0
    @Published var smooth = 5.0
    /// The row whose filament list is open (-1 none).
    @Published var openRow = -1
    private(set) var camera = Camera()
    private var cameraMoved = false
    /// Opens the colour picker of "+ Add Material" (set by the presenter).
    var pickColor: (_ done: @escaping (String) -> Void) -> Void = { _ in }

    override init(question: [String: Any]) {
        super.init(question: question)
        arrived()
    }

    var filaments: [Filament] {
        JSON.array(q, "filaments").map { f in
            let ratios = JSON.doubles(f, "ratios")
            return Filament(id: JSON.int(f, "index"), number: JSON.int(f, "number"), name: JSON.string(f, "name"),
                            color: JSON.string(f, "color"), kind: JSON.int(f, "kind"),
                            parts: JSON.array(f, "components").enumerated().map { i, c in
                                (JSON.string(c, "color"), JSON.int(c, "number"), i < ratios.count ? Int(ratios[i]) : 0)
                            })
        }
    }
    var rows: [Row] {
        JSON.array(q, "rows").enumerated().map { Row(id: $0.offset, source: JSON.string($0.element, "source"), target: JSON.int($0.element, "target", -1)) }
    }
    var maxColors: Int { max(1, JSON.int(q, "max_colors", 16)) }
    var original: Bool { JSON.int(q, "view", 2) == 0 }
    var dirty: Bool { JSON.bool(q, "dirty") }
    var canConfirm: Bool { JSON.bool(q, "ok") }
    var canAdd: Bool { JSON.bool(q, "can_add") }

    override func arrived() {
        image = UIImage(contentsOfFile: JSON.string(q, "image"))
        count = Double(JSON.int(q, "color_count", 4))
        smooth = Double(JSON.int(q, "smooth", 5))
        guard !cameraMoved else { return }
        let c = JSON.dict(q, "camera")
        camera = Camera(yaw: JSON.double(c, "yaw", 0.6), pitch: JSON.double(c, "pitch", 0.5), zoom: JSON.double(c, "zoom", 1),
                        panX: JSON.double(c, "pan_x"), panY: JSON.double(c, "pan_y"))
    }

    override func settled() { if cameraMoved { sendCamera() } }

    // The preview's camera: the desktop canvas turns 0.5° for each point dragged and zooms 0.1–20.
    func rotate(_ dx: Double, _ dy: Double) {
        move { c in
            c.yaw -= dx * 0.5 * .pi / 180
            c.pitch = min(1.5, max(-1.5, c.pitch + dy * 0.5 * .pi / 180))
        }
    }
    func pan(_ dx: Double, _ dy: Double) { move { $0.panX += dx; $0.panY += dy } }   // fractions of the preview
    func zoom(_ f: Double) { move { $0.zoom = min(20, max(0.1, $0.zoom * f)) } }
    func resetView() { move { $0 = Camera() } }
    private func move(_ change: (inout Camera) -> Void) {
        guard !busy, !ended else { return }
        change(&camera)
        cameraMoved = true
        if !waiting { sendCamera() }   // else once the picture on its way is here
    }
    private func sendCamera(mode: Int? = nil) {
        cameraMoved = false
        var r: [String: Any] = ["action": "view", "yaw": camera.yaw, "pitch": camera.pitch, "zoom": camera.zoom,
                                "pan_x": camera.panX, "pan_y": camera.panY]
        if let mode { r["mode"] = mode }
        post(r, quiet: mode == nil)
    }

    func show(original o: Bool) { if o != original { sendCamera(mode: o ? 0 : 2) } }
    func setCount(_ v: Int) { if v != JSON.int(q, "color_count") { post(["action": "color_count", "value": v]) } }
    func setSmooth(_ v: Int) { if v != JSON.int(q, "smooth") { post(["action": "smooth", "value": v]) } }
    func apply() { post(["action": "apply"]) }
    func auto() { post(["action": "auto"]) }
    func toggleMerge() { post(["action": "auto_merge", "value": !JSON.bool(q, "auto_merge")]) }
    func autoMix(_ mode: Int) { post(["action": "auto_mix", "mode": mode]) }
    func resetMix() { post(["action": "reset_mix"]) }
    func select(row: Int, index: Int) { openRow = -1; post(["action": "select", "row": row, "index": index]) }
    func decompose(row: Int) { openRow = -1; post(["action": "decompose", "row": row]) }
    func add(row: Int) {
        guard canAdd else { return }
        openRow = -1
        pickColor { [weak self] hex in self?.post(["action": "add", "row": row, "color": hex]) }
    }
    func confirm() { if canConfirm { post(["action": "ok"], last: true) } }
    func skip() { post(["action": "skip"], last: true) }
    func cancel() { post(["action": "cancel"], last: true) }
}

struct TextureImportView: View {
    @EnvironmentObject var density: DensityModel
    @EnvironmentObject var app: AppModel
    @ObservedObject var model: TextureImportModel

    var body: some View {
        let d = density.current
        VStack(spacing: 0) {
            HStack {
                Text(JSON.string(model.q, "title", "Import Model")).font(.system(size: d.font + 2, weight: .semibold))
                Spacer()
                Button { model.cancel() } label: { Image(systemName: "xmark").frame(width: d.tool, height: d.tool).hitArea(d) }
                    .buttonStyle(.pointer).accessibilityLabel("Cancel").flowTarget("texture-cancel") { model.cancel() }
            }
            .padding(.horizontal, d.pad + 4).padding(.vertical, 6)
            Divider()
            GeometryReader { g in
                if g.size.width >= 640 {
                    HStack(alignment: .top, spacing: 12) {
                        preview(d).frame(maxWidth: .infinity)
                        controls(d).frame(width: min(400, g.size.width * 0.44))
                    }
                    .padding(d.pad)
                } else {
                    VStack(spacing: 10) {
                        preview(d).frame(maxHeight: g.size.height * 0.4)
                        controls(d)
                    }
                    .padding(d.pad)
                }
            }
        }
        .onAppear { TextureImportModel.current = model }
    }

    // MARK: Preview

    private func preview(_ d: Density) -> some View {
        ZStack {
            if let i = model.image {
                Image(uiImage: i).resizable().interpolation(.high)
            } else {
                Color(uiColor: .secondarySystemBackground)
            }
            PreviewTouches(model: model)
        }
        .aspectRatio(1.2, contentMode: .fit)   // the core draws 480 x 400 points
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.35)))
        .overlay(alignment: .topLeading) {
            HStack(spacing: 2) {
                tab(model.string("original", "Original"), on: model.original, id: "texture-original", d) { model.show(original: true) }
                tab(model.string("multicolor", "Multi-Color"), on: !model.original, id: "texture-multicolor", d) { model.show(original: false) }
            }
            .padding(8)
        }
        .overlay(alignment: .topTrailing) {
            Button { model.resetView() } label: { OrcaIcon("canvas_zoom", size: d.icon).frame(width: d.tool, height: d.tool).hitArea(d) }
                .buttonStyle(.pointer).padding(8).accessibilityLabel("Reset view")
                .flowTarget("texture-reset-view") { model.resetView() }
        }
        .overlay {
            if let p = app.textureProgress {
                VStack(spacing: 8) {
                    Text(p.text).font(.system(size: d.smallFont))
                    ProgressView(value: Double(p.percent), total: 100).tint(Theme.accent)
                    Button("Cancel") { app.cancelTextureImport() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered).flowTarget("texture-stop") { app.cancelTextureImport() }
                }
                .padding(12).frame(width: 260).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
            } else if model.busy {
                ProgressView().controlSize(.large)
            }
        }
        .flowFrame("texture-preview")
    }

    private func tab(_ title: String, on: Bool, id: String, _ d: Density, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(title).font(.system(size: d.smallFont, weight: on ? .semibold : .regular)).foregroundStyle(on ? Color.white : Color.primary)
                .padding(.horizontal, 10).frame(minHeight: d.tool)
                .background(on ? Theme.accent : Color(uiColor: .systemBackground).opacity(0.85), in: RoundedRectangle(cornerRadius: 5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.pointer).disabled(model.busy).flowTarget(id, act)
    }

    // MARK: Controls

    private func controls(_ d: Density) -> some View {
        let q = model.q
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 4) {
                Text(model.string("color_count", "Color Count")).font(.system(size: d.font, weight: .medium))
                Spacer()
                ForEach([4, 8, 16], id: \.self) { n in
                    let on = JSON.int(q, "color_count") == n
                    Button { model.setCount(min(n, model.maxColors)) } label: {
                        Text("\(n)").font(.system(size: d.smallFont, weight: .medium)).foregroundStyle(on ? Color.white : Color.primary)
                            .frame(width: d.tool, height: d.row - 6)
                            .background(on ? Theme.accent : Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 5))
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.pointer).flowTarget("texture-count-\(n)") { model.setCount(min(n, model.maxColors)) }
                }
            }
            number($model.count, 1...Double(max(2, model.maxColors)), "texture-count", d) { model.setCount($0) }
            Text(model.string("smooth", "Smooth Level")).font(.system(size: d.font, weight: .medium))
            number($model.smooth, 0...10, "texture-smooth", d) { model.setSmooth($0) }
            HStack {
                if model.dirty {
                    Text(model.string("reminder")).font(.system(size: d.smallFont)).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button(model.string("auto", "Auto")) { model.auto() }.buttonStyle(.bordered).tip(model.string("auto_tip"))
                    .flowTarget("texture-auto") { model.auto() }
                Button(model.string("apply", "Apply")) { model.apply() }.buttonStyle(.bordered).tip(model.string("apply_tip"))
                    .flowTarget("texture-apply") { model.apply() }
            }
            Divider()
            HStack(spacing: 6) {
                Text(model.string("mapping", "Filament Mapping")).font(.system(size: d.font, weight: .medium))
                if JSON.bool(q, "mix_applied") {
                    Button { model.resetMix() } label: { OrcaIcon("undo", size: d.smallIcon).frame(width: d.tool, height: d.row).hitArea(d) }
                        .buttonStyle(.pointer).tip(model.string("reset_mix")).accessibilityLabel(model.string("reset_mix"))
                        .flowTarget("texture-reset-mix") { model.resetMix() }
                }
                Spacer()
                mixMenu(d)
            }
            Button { model.toggleMerge() } label: {
                let on = JSON.bool(q, "auto_merge")
                HStack(spacing: 8) {
                    Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? Theme.accent : Color.secondary)
                    Text(model.string("auto_merge", "Auto-merge same filament")).font(.system(size: d.font))
                }
                .frame(minHeight: d.row).contentShape(Rectangle())
            }
            .buttonStyle(.pointer).tip(model.string("auto_merge_tip")).flowTarget("texture-merge") { model.toggleMerge() }
            ScrollView {
                let filaments = Dictionary(model.filaments.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                VStack(spacing: 8) { ForEach(model.rows) { row($0, filaments[$0.target], d) } }.padding(1)
            }
            if JSON.bool(q, "dropped") {
                Text(model.string("dropped")).font(.system(size: d.smallFont)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(model.string("ok", "Confirm")) { model.confirm() }.buttonStyle(.borderedProminent)
                    .disabled(!model.canConfirm || model.busy)
                    .tip(model.dirty ? model.string("reminder") : "")
                    .flowTarget("texture-ok") { model.confirm() }
                Button(model.string("skip", "Skip Matching")) { model.skip() }.buttonStyle(.bordered).tip(model.string("skip_tip"))
                    .flowTarget("texture-skip") { model.skip() }
            }
        }
        .disabled(model.busy)
    }

    /// A slider with its number and - / +; the core hears about it when the finger lifts.
    private func number(_ value: Binding<Double>, _ range: ClosedRange<Double>, _ id: String, _ d: Density, _ set: @escaping (Int) -> Void) -> some View {
        HStack(spacing: 8) {
            Slider(value: value, in: range, step: 1) { editing in if !editing { set(Int(value.wrappedValue)) } }
                .tint(Theme.accent).flowFrame("\(id)-slider")
            Text("\(Int(value.wrappedValue))").font(.system(size: d.font)).monospacedDigit().frame(minWidth: 26, alignment: .trailing)
            Stepper("", value: Binding(get: { value.wrappedValue }, set: { value.wrappedValue = $0; set(Int($0)) }), in: range).labelsHidden()
        }
    }

    private func mixMenu(_ d: Density) -> some View {
        let mode = JSON.int(model.q, "mix_mode")
        let names = [model.string("cmyw", "One-click CMYW auto-mix"), model.string("rybw", "One-click RYBW auto-mix")]
        return Menu {
            ForEach(0..<2, id: \.self) { m in
                Button { model.autoMix(m) } label: { if m == mode { Label(names[m], systemImage: "checkmark") } else { Text(names[m]) } }
            }
        } label: {
            HStack(spacing: 4) {
                Text(names[mode == 1 ? 1 : 0]).font(.system(size: d.smallFont)).lineLimit(1).minimumScaleFactor(0.8)
                Image(systemName: "chevron.down").font(.system(size: d.smallFont - 3))
            }
            .padding(.horizontal, 8).frame(minHeight: d.row - 4)
            .background(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.4))).contentShape(Rectangle())
        }
        .buttonStyle(.pointer).tip("Choose the one-click auto-mix mode for texture color import").flowFrame("texture-mix")
    }

    // MARK: Mapping rows

    private func row(_ r: TextureImportModel.Row, _ f: TextureImportModel.Filament?, _ d: Density) -> some View {
        HStack(spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(Theme.color(hex: r.source)).overlay(Circle().stroke(Color.primary.opacity(0.2))).frame(width: 20, height: 20)
                Text("# " + r.source.replacingOccurrences(of: "#", with: "")).font(.system(size: d.smallFont)).monospaced().lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 6).frame(minHeight: d.row)
            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.6), style: StrokeStyle(lineWidth: 1, dash: [3, 3])))
            Image(systemName: "arrow.right").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
            Button { model.openRow = r.id } label: {
                HStack(spacing: 6) {
                    if let f { FilamentLine(f: f, d: d) } else { Text(" ") }
                    Spacer(minLength: 2)
                    Image(systemName: "chevron.down").font(.system(size: d.smallFont - 3)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 6).frame(maxWidth: .infinity, minHeight: d.row)
                .background(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.4))).contentShape(Rectangle())
            }
            .buttonStyle(.pointer).tip(f.map { $0.name.isEmpty ? "Filament \($0.number)" : $0.name } ?? "")
            .flowTarget("texture-row-\(r.id)") { model.openRow = r.id }
            .popover(isPresented: Binding(get: { model.openRow == r.id }, set: { if !$0, model.openRow == r.id { model.openRow = -1 } })) {
                FilamentChoice(model: model, row: r).environmentObject(density).presentationCompactAdaptation(.popover)
            }
        }
    }
}

/// A filament in the mapping: its square and name, or a mix's components with their shares.
private struct FilamentLine: View {
    let f: TextureImportModel.Filament
    let d: Density
    var body: some View {
        NumberedSwatch(hex: f.color, number: f.number)
        if f.parts.isEmpty {
            Text(f.name.isEmpty ? "Filament \(f.number)" : f.name).font(.system(size: d.smallFont)).lineLimit(1).truncationMode(.tail)
        } else {
            HStack(spacing: 3) {
                ForEach(Array(f.parts.enumerated()), id: \.offset) { i, p in
                    if i > 0 { Text("+").font(.system(size: d.smallFont)) }
                    NumberedSwatch(hex: p.color, number: p.number, size: 16)
                    Text("\(p.ratio)%").font(.system(size: d.smallFont - 1)).monospacedDigit()
                }
            }
            .lineLimit(1).minimumScaleFactor(0.7)
        }
    }
}

/// FilamentSelectPopup: the filaments under their headings, then Decompose Color and + Add Material.
private struct FilamentChoice: View {
    @EnvironmentObject var density: DensityModel
    @ObservedObject var model: TextureImportModel
    let row: TextureImportModel.Row

    var body: some View {
        let d = density.current
        let all = model.filaments
        let sections = [(0, model.string("physical")), (2, model.string("new_physical")), (1, model.string("mixed")), (3, model.string("new_mixed"))]
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(sections, id: \.0) { kind, title in
                        let list = all.filter { $0.kind == kind }
                        if !list.isEmpty {
                            Text(title).font(.system(size: d.smallFont)).foregroundStyle(.secondary).padding(.top, 6)
                            ForEach(list) { f in
                                Button { model.select(row: row.id, index: f.id) } label: {
                                    HStack(spacing: 6) {
                                        FilamentLine(f: f, d: d)
                                        Spacer()
                                        if f.id == row.target { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                                    }
                                    .frame(minHeight: d.row).contentShape(Rectangle())
                                }
                                .buttonStyle(.pointer).flowTarget("texture-filament-\(f.id)") { model.select(row: row.id, index: f.id) }
                            }
                        }
                    }
                }
                .padding(.horizontal, 12).padding(.bottom, 6)
            }
            .frame(minHeight: 120, idealHeight: min(360, CGFloat(all.count) * (d.row + 2) + 70), maxHeight: 360)
            Divider()
            Button { model.decompose(row: row.id) } label: {
                Text(model.string("decompose", "Decompose Color")).font(.system(size: d.font)).frame(maxWidth: .infinity, minHeight: d.hit).contentShape(Rectangle())
            }
            .buttonStyle(.pointer).flowTarget("texture-decompose") { model.decompose(row: row.id) }
            Divider()
            Button { model.add(row: row.id) } label: {
                Text(model.string("add", "+ Add Material")).font(.system(size: d.font)).foregroundStyle(model.canAdd ? Theme.accent : Color.secondary)
                    .frame(maxWidth: .infinity, minHeight: d.hit).contentShape(Rectangle())
            }
            .buttonStyle(.pointer).disabled(!model.canAdd).tip(model.canAdd ? "" : model.string("dropped"))
            .flowTarget("texture-add") { model.add(row: row.id) }
        }
        .frame(width: 300)
    }
}

/// The preview's gestures: one finger turns the model, two fingers move it, a pinch zooms; with a mouse the left button
/// turns, the right button moves and the wheel zooms, as on the desktop.
private struct PreviewTouches: UIViewRepresentable {
    let model: TextureImportModel
    func makeUIView(context: Context) -> TextureTouchView { TextureTouchView(model: model) }
    func updateUIView(_ v: TextureTouchView, context: Context) { v.model = model }
}

final class TextureTouchView: UIView, UIGestureRecognizerDelegate {
    var model: TextureImportModel
    private weak var rightPan: UIPanGestureRecognizer?
    static weak var current: TextureTouchView?

    init(model: TextureImportModel) {
        self.model = model
        super.init(frame: .zero)
        isMultipleTouchEnabled = true
        let turn = UIPanGestureRecognizer(target: self, action: #selector(turn(_:)))
        turn.maximumNumberOfTouches = 1
        let move = UIPanGestureRecognizer(target: self, action: #selector(slide(_:)))
        move.minimumNumberOfTouches = 2
        move.maximumNumberOfTouches = 2
        let moveMouse = UIPanGestureRecognizer(target: self, action: #selector(slide(_:)))
        moveMouse.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)]
        moveMouse.maximumNumberOfTouches = 1
        rightPan = moveMouse
        let wheel = UIPanGestureRecognizer(target: self, action: #selector(wheel(_:)))
        wheel.allowedScrollTypesMask = .all
        wheel.allowedTouchTypes = []
        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(pinch(_:)))
        for g in [turn, move, moveMouse, wheel, pinch] { g.delegate = self; addGestureRecognizer(g) }
        Self.current = self
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The right mouse button only moves (the turn recogniser would take it too).
    override func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard g is UIPanGestureRecognizer else { return true }
        let right = g.buttonMask.contains(.secondary)
        return g === rightPan ? right : !right
    }
    func gestureRecognizer(_ a: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith b: UIGestureRecognizer) -> Bool {
        a.view === self && b.view === self
    }

    @objc private func turn(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if g.state == .changed { model.rotate(t.x, t.y) }
    }
    @objc private func slide(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if g.state == .changed, bounds.width > 0 { model.pan(t.x / bounds.width, t.y / bounds.height) }
    }
    @objc private func wheel(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: self)
        g.setTranslation(.zero, in: self)
        if g.state == .changed, t.y != 0 { model.zoom(pow(1.1, Double(t.y) / 20)) }
    }
    @objc private func pinch(_ g: UIPinchGestureRecognizer) {
        if g.state == .changed { model.zoom(Double(g.scale)) }
        g.scale = 1
    }
}

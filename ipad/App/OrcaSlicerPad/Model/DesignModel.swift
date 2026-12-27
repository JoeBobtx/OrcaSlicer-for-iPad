// OrcaSlicer for iPad: the Design tab's state (T72), the app's side of the core's CAD tool (Docs/contracts/cad.md).
// The core keeps the document, the sketch, the open tool and the 3D view; this model mirrors the `cad.*` events and
// sends the commands of DesignPanel's buttons and menus.
import Combine
import UIKit

@MainActor final class DesignModel: ObservableObject {
    /// One row of the desktop's DesignOffer table (`cad.verbs`).
    struct Verb: Identifiable {
        let id, name, action, refusal, family, icon, hint: String
        let row, accepts, bodies, sketches: Int
        let sheet, sketch: Bool

        init(_ d: [String: Any]) {
            id = JSON.string(d, "id"); name = JSON.string(d, "name"); action = JSON.string(d, "action")
            refusal = JSON.string(d, "refusal"); family = JSON.string(d, "family"); hint = JSON.string(d, "hint")
            icon = JSON.string(d, "icon")
            row = JSON.int(d, "row"); accepts = JSON.int(d, "accepts")
            bodies = JSON.int(d, "bodies"); sketches = JSON.int(d, "sketches")
            sheet = JSON.bool(d, "sheet"); sketch = JSON.bool(d, "sketch")
        }
    }

    struct Feature: Identifiable, Equatable {
        let id: Int
        let type, name: String
        let on: Bool
    }

    struct Body: Identifiable, Equatable {
        let id: Int
        let name: String
        let sheet, hidden: Bool
        let feature: Int
        let color: [Double]
        /// The tree's text (DesignPanel::refresh_bodies): the number the messages use, then the name.
        var label: String { name.isEmpty ? "Body \(id + 1)" : "Body \(id + 1) — \(name)" }
    }

    struct Constraint: Identifiable, Equatable {
        let id: Int
        let name: String
        let value: Double
    }

    /// What one of DesignPanel's small dialogs asks for: a name, an expression, a number.
    struct Ask: Identifiable {
        struct Field { let label: String; var text: String }
        let id = UUID()
        let title: String
        var message = ""
        var fields: [Field]
        let done: ([String]) -> Void
    }

    weak var app: AppModel?
    /// Preferences' "Enable CAD features": the tab is there only when it is on (GUI_App: cad_can_show).
    @Published var enabled = false
    @Published private(set) var scene: [String: Any] = [:]
    @Published private(set) var sketch: [String: Any] = [:]
    @Published private(set) var tool: [String: Any] = [:]
    @Published private(set) var note = ""
    @Published private(set) var noteIsError = false
    /// The feature row chosen in the tree, -1 without one.
    @Published var feature = -1
    /// The text card is open (its words may still be empty, so the core has no art yet).
    @Published var textOpen = false
    @Published var ask: Ask?
    @Published private(set) var rows: [(name: String, flat: Bool)] = []
    @Published private(set) var verbs: [Verb] = []
    @Published private(set) var threads: [String] = []
    @Published private(set) var fonts: [(name: String, path: String)] = []
    /// The latest `cad.context` (a long press on the view): the point's menu.
    private(set) var context: (at: CGPoint, offer: Int, count: Int) = (.zero, 0, 0)

    // MARK: What the core says

    var open: Bool { JSON.bool(sketch, "open") }
    var sketching: Bool { JSON.bool(sketch, "active") }
    var choosingPlane: Bool { JSON.bool(sketch, "choosing_plane") }
    var mode: String { JSON.string(sketch, "mode") }
    private var lastTool = "line"

    /// The Pencil's double tap in a sketch: Select and the last drawing tool in turn.
    func switchTool() {
        guard sketching else { return }
        if mode != "select" { lastTool = mode; send("sketch.tool", ["mode": "select"]) } else { send("sketch.tool", ["mode": lastTool]) }
    }
    var offer: Int { JSON.int(sketch, "offer") }
    var toolOn: Bool { JSON.bool(tool, "on") }
    var art: [String: Any] { JSON.dict(sketch, "art") }
    var artOn: Bool { JSON.bool(art, "on") }
    var section: [String: Any] { JSON.dict(sketch, "section") }
    var pick: [String: Any] { JSON.dict(sketch, "pick") }

    var features: [Feature] {
        JSON.array(scene, "features").enumerated().map { i, f in
            Feature(id: JSON.int(f, "index", i), type: JSON.string(f, "type"), name: JSON.string(f, "name"), on: JSON.bool(f, "enabled", true))
        }
    }

    var bodies: [Body] {
        let hidden = Set((scene["bodies_hidden"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue })
        return JSON.array(scene, "bodies").enumerated().map { i, b in
            let index = JSON.int(b, "index", i)
            return Body(id: index, name: JSON.string(b, "name"), sheet: JSON.bool(b, "sheet"),
                        hidden: hidden.contains(index), feature: JSON.int(b, "feature", -1), color: JSON.doubles(b, "color"))
        }
    }

    var constraints: [Constraint] {
        JSON.array(sketch, "constraints").enumerated().map { i, c in
            Constraint(id: i, name: Self.constraintNames.first { $0.id == JSON.string(c, "name") }?.title ?? JSON.string(c, "name"),
                       value: JSON.double(c, "value"))
        }
    }

    var variables: [(name: String, expr: String)] {
        JSON.dict(scene, "variables").map { ($0.key, $0.value as? String ?? "") }.sorted { $0.0 < $1.0 }
    }

    /// The sketches and the coordinate systems of the tree, for the cards' choices.
    func features(of type: String) -> [Feature] { features.filter { $0.type == type } }

    /// DesignOffer: whether a verb fits what is picked, and the document.
    func applies(_ v: Verb, offer: Int? = nil) -> Bool {
        if v.sketch && Self.modes[v.id] != nil { return true }
        let o = offer ?? self.offer
        return !v.action.isEmpty && v.accepts & (1 << o) != 0 && bodies.count >= v.bodies
            && features(of: "Sketch").count >= v.sketches && (!v.sheet || bodies.contains { $0.sheet })
    }

    // MARK: Commands

    /// One `cad.*` command; the answer's scene and tool are taken over, a refusal is shown as DesignPanel's status line.
    @discardableResult func cad(_ name: String, _ args: [String: Any] = [:]) async -> [String: Any]? {
        guard let app, let r = await app.run("cad." + name, args) else { return nil }
        if let s = r["scene"] as? [String: Any] { takeScene(s) }
        if let t = r["tool"] as? [String: Any] { tool = t }
        if let s = r["sketch"] as? [String: Any] { sketch = s }
        let why = JSON.string(r, "error")
        if !why.isEmpty && !JSON.bool(r, "ok", true) { say(why, error: true) }
        app.redraw.send()
        return r
    }

    func send(_ name: String, _ args: [String: Any] = [:]) { Task { await cad(name, args) } }

    func say(_ text: String, error: Bool = false) {
        note = text
        noteIsError = error
    }

    private func takeScene(_ s: [String: Any]) {
        scene = s
        if feature >= features.count { feature = -1 }
    }

    /// The preference at the start of the app, and the tables that never change.
    func start() async {
        guard let app else { return }
        if let r = await app.run("prefs.get") {
            enabled = Self.preference(in: r)
        }
    }

    private static func preference(in reply: Any) -> Bool {
        if let d = reply as? [String: Any] {
            if d["key"] as? String == "enable_cad_feature" {
                return JSON.bool(d, "on") || JSON.bool(d, "value") || ["1", "true"].contains(JSON.string(d, "value"))
            }
            return d.values.contains { preference(in: $0) }
        }
        return (reply as? [Any])?.contains { preference(in: $0) } ?? false
    }

    /// The tab came up or went away.
    func show(_ on: Bool) async {
        guard on else { await cad("view.close"); return }
        await cad("view.open")
        await cad("view.state")
        if verbs.isEmpty, let r = await cad("verbs") {
            rows = JSON.array(r, "rows").map { (JSON.string($0, "name"), JSON.bool($0, "flat")) }
            verbs = JSON.array(r, "verbs").map(Verb.init)
        }
        if threads.isEmpty, let r = await cad("thread_standards") {
            threads = JSON.array(r, "standards").map { JSON.string($0, "name") }
        }
        if features.isEmpty { say(Self.startNote) }
    }

    private static let startNote = "Press Sketch to start drawing."

    /// The switches of the view: the origin planes, the bed, the world axes.
    func shows(_ what: String) -> Bool { JSON.bool(JSON.dict(sketch, "show"), what, what == "bed") }

    func toggleShown(_ what: String) {
        let on = !shows(what)
        send("view.show", [what: on])
        say((["planes": "Origin planes", "bed": "Bed", "axes": "World axes"][what] ?? what) + (on ? " shown" : " hidden"))
    }

    /// The lines of a sketch a Revolve can turn around, as the desktop's Axis list names them.
    func axisLines(of sketchIndex: Int) -> [(Int, String)] {
        JSON.array(scene, "features").first { JSON.int($0, "index", -1) == sketchIndex }.map { f in
            JSON.array(f, "lines").map { l in
                let e = JSON.int(l, "entity", -1)
                return (e, JSON.bool(l, "construction") ? "Centerline E\(e)" : "Line E\(e)")
            }
        } ?? []
    }

    func loadFonts() async {
        guard fonts.isEmpty, let app, let r = await app.run("text.fonts") else { return }
        fonts = ((r["result"] as? [[String: Any]]) ?? []).map { (JSON.string($0, "name"), JSON.string($0, "path")) }.filter { !$0.0.isEmpty }
    }

    private let exporter = ExportPicker()   // the document picker holds its delegate weakly

    /// The Design tab's keys (DesignPanel's key handling): the step keys, then the letters of the open sketch or of the
    /// model tools (m_keys_sketch, m_keys_feature). `chars` follows the keyboard's layout.
    func key(_ code: UIKeyboardHIDUsage, chars: String = "", mods: UIKeyModifierFlags = []) -> Bool {
        if mods.isEmpty && stepKey(code) { return true }
        let letter = chars.uppercased()
        if sketching { return mods.isSubset(of: .shift) && sketchKey(letter) }
        if mods == [.command, .shift] || mods == [.control, .shift] {
            switch letter {
            case "P": commit(assembly: false)
            case "B": toggleShown("bed")
            case "O": toggleShown("planes")
            default: return false
            }
            return true
        }
        if mods == .shift {
            guard let id = Self.toolKeys[letter] else { return false }
            switch id {
            case "import_step": importModel(step: true)
            case "import_mesh": importModel(step: false)
            default: run(id)
            }
            return true
        }
        guard mods.isEmpty else { return false }
        if JSON.bool(section, "on") {   // the section view's own keys come first
            let step: Double? = code == .keyboardPageUp ? 2 : code == .keyboardPageDown ? -2 : nil
            if let step { send("view.section", ["on": true, "z": JSON.double(section, "z") + step]); return true }
            if letter == "F" { send("view.section", ["on": true, "upper": !JSON.bool(section, "upper")]); return true }
        }
        switch code {
        case .keyboardHome:
            host?.canvas.viewport?.setView("iso")
            zoom(selection: false)
            say("Axonometric view, fitted")
            return true
        case .keyboardF2: run("rename"); return true
        default: break
        }
        switch letter {
        case "P": toggleShown("planes")
        case "A": toggleShown("axes")
        case "X": send("view.section")
        case "F": send("place_on_face")
        default: return false
        }
        return true
    }

    /// The letters while a sketch is open.
    func sketchKey(_ letter: String) -> Bool {
        if let mode = Self.sketchKeys[letter] { send("sketch.tool", ["mode": mode]); return true }
        switch letter {
        case "V": send("sketch.dimension")
        case "N": send("view.normal")
        case "Q": run("sk_construct")
        default: return false
        }
        return true
    }

    /// Delete has something to remove: the open sketch says what it is missing, else a feature of the tree is chosen.
    var canDelete: Bool { sketching || !toolOn && features.contains { $0.id == feature } }

    static let sketchKeys = ["L": "line", "R": "corner_rect", "C": "center_circle", "A": "three_point_arc", "S": "slot", "E": "ellipse",
                             "B": "bspline", "P": "point", "D": "dimension", "T": "trim", "X": "extend", "O": "offset", "M": "mirror",
                             "F": "fillet", "H": "chamfer", "G": "polygon", "K": "constrain"]
    /// ⇧ and the letter, with no sketch open.
    static let toolKeys = ["S": "sketch", "E": "extrude", "R": "revolve", "W": "sweep", "L": "loft", "N": "pattern", "G": "surf_extrude",
                           "J": "surf_revolve", "O": "surf_loft", "Q": "surf_fill", "U": "surf_offset", "V": "thicken_surf", "P": "plane",
                           "A": "axis", "C": "coordsys_v", "Y": "transform", "Z": "mirror", "B": "boolean", "X": "cut", "F": "fillet",
                           "D": "draft", "K": "shell", "H": "hole", "T": "thread", "I": "import_step", "M": "import_mesh"]

    /// The key beside a tool's name in its menu, as the desktop's tool tips show it.
    static let keyHints: [String: String] = {
        var h = Dictionary(uniqueKeysWithValues: toolKeys.map { ($0.value, "⇧" + $0.key) })
        for (id, mode) in modes { if let k = sketchKeys.first(where: { $0.value == mode })?.key { h[id] = k } }
        h["sk_construct"] = "Q"; h["rename"] = "F2"
        return h
    }()

    /// Esc steps back, Return confirms, Delete removes the picked sketch entities or the chosen feature.
    private func stepKey(_ code: UIKeyboardHIDUsage) -> Bool {
        let value = JSON.bool(JSON.dict(sketch, "value"), "open")
        switch code {
        case .keyboardEscape:
            if value { send("value.cancel") }
            else if artOn { send("art.cancel") }
            else if toolOn { send("tool.cancel") }
            else if JSON.bool(sketch, "pending") { send("sketch.abort") }
            else if sketching && mode != "select" { send("sketch.tool", ["mode": "select"]) }
            else { send(sketching ? "sketch.clear_selection" : "view.select") }
        case .keyboardReturnOrEnter, .keypadEnter:
            if value { return false }
            if artOn { send("art.confirm") }
            else if toolOn { send("tool.confirm") }
            else if JSON.bool(sketch, "pending") { send("sketch.confirm") }
            else if sketching { send("sketch.end_chain") }
            else { return false }
        case .keyboardDeleteOrBackspace, .keyboardDeleteForward:
            if sketching { send("sketch.delete") }
            else if canDelete { run("delete") }
            else { return false }
        default: return false
        }
        return true
    }

    func event(_ kind: String, _ d: [String: Any]) {
        switch kind {
        case EventKind.cadSketch: sketch = d
        case EventKind.cadChanged: takeScene(d)
        case EventKind.cadTool: tool = d
        case EventKind.cadNotice: say(JSON.string(d, "text"), error: JSON.bool(d, "error"))
        case EventKind.cadToolOpen:
            send("tool.set", ["type": JSON.string(d, "type"), "fields": ["sketch_ref": JSON.int(d, "sketch_ref", -1)]])
        case EventKind.cadContext:
            context = (CGPoint(x: JSON.double(d, "x"), y: JSON.double(d, "y")), JSON.int(d, "offer"), context.count + 1)
        default: break
        }
        if note == Self.startNote && (sketching || !features.isEmpty) { say("") }
        app?.redraw.send()
    }

    // MARK: What DesignPanel's buttons do

    func undo(redo: Bool = false) {
        let what = redo ? "redo" : "undo"
        send(sketching ? "sketch." + what : what)
    }
    var canUndo: Bool { sketching ? JSON.bool(sketch, "can_undo") : JSON.int(scene, "undo") > 0 && !toolOn }
    var canRedo: Bool { sketching ? JSON.bool(sketch, "can_redo") : JSON.int(scene, "redo") > 0 && !toolOn }

    /// S: on the picked face or plane, else the view asks for one.
    func newSketch() {
        let body = JSON.int(pick, "body", -1), face = JSON.int(pick, "face", -1), plane = JSON.int(pick, "plane", -1)
        if face >= 0 && body >= 0 { send("sketch.begin", ["face": ["body": body, "face": face]]) }
        else if plane >= 0 { send("sketch.begin", ["base": plane]) }
        else { send("sketch.begin") }
    }

    func openTool(_ type: String, _ fields: [String: Any] = [:]) {
        textOpen = false
        send("tool.set", fields.isEmpty ? ["type": type] : ["type": type, "fields": fields])
    }

    /// A card's field: the preview follows.
    func set(_ fields: [String: Any]) { send("tool.set", ["fields": fields]) }

    /// Double tap on a tree row, its Edit entry: a sketch opens for drawing, text and drawings for placement, the rest their card.
    func edit(_ f: Feature) {
        feature = f.id
        Task {
            guard f.type == "Sketch" else { await cad("tool.set", ["index": f.id]); return }
            let r = await cad("feature.get", ["index": f.id])
            let fields = r?["fields"] as? [String: Any] ?? r?["feature"] as? [String: Any] ?? r
            if !JSON.string(fields, "text_string").isEmpty {
                textOpen = true
                await cad("text", ["index": f.id])
            } else if !((fields?["imported_regions"] as? [Any]) ?? []).isEmpty {
                await cad("art.edit", ["index": f.id])
            } else {
                await cad("sketch.edit", ["index": f.id])
            }
        }
    }

    func select(_ f: Feature?) {
        feature = f?.id ?? -1
        send("view.highlight", ["feature": feature])
    }

    func rename(_ f: Feature) {
        ask = Ask(title: "Rename", fields: [.init(label: "Name", text: f.name)]) { [weak self] v in
            self?.send("feature.rename", ["index": f.id, "name": v[0]])
        }
    }

    func rename(_ b: Body) {
        ask = Ask(title: "Rename", fields: [.init(label: "Name", text: b.name)]) { [weak self] v in
            self?.send("body.set", ["index": b.id, "name": v[0]])
        }
    }

    func editVariable(_ name: String = "", _ expr: String = "") {
        let new = name.isEmpty
        ask = Ask(title: new ? "Add variable" : "Edit variable",
                  fields: new ? [.init(label: "Name", text: ""), .init(label: "Expression", text: "")] : [.init(label: "Expression", text: expr)]) { [weak self] v in
            self?.send("set_variable", ["name": new ? v[0] : name, "expr": v.last ?? ""])
        }
    }

    /// on_delete_body: a body goes with the feature it was made from.
    func delete(_ b: Body) {
        guard b.feature >= 0 else { say("This body has no feature to delete. Use New Design to start over.", error: true); return }
        send("feature.remove", ["index": b.feature])
    }

    var pickedBody: Body? {
        let i = JSON.int(pick, "body", -1)
        return bodies.first { $0.id == i }
    }

    func massProperties(_ b: Body?) {
        guard let b = b ?? pickedBody ?? (bodies.count == 1 ? bodies[0] : nil) else { say("Select a body first", error: true); return }
        Task {
            guard let r = await cad("mass_properties", ["body": b.id]) else { return }
            let area = JSON.double(r, "surface_area", JSON.double(r, "area"))
            say(String(format: "%@: volume %.2f mm³, surface %.2f mm²", b.name, JSON.double(r, "volume"), area))
        }
    }

    func checkInterference() {
        Task {
            guard let r = await cad("check_interference") else { return }
            let hits = JSON.array(r, "interferences"), all = bodies
            let name = { (i: Int) in all.first { $0.id == i }?.name ?? "Body \(i + 1)" }
            say(hits.isEmpty ? "No overlapping bodies" : hits.map {
                String(format: "%@ and %@ overlap by %.2f mm³", name(JSON.int($0, "body_a")), name(JSON.int($0, "body_b")), JSON.double($0, "volume"))
            }.joined(separator: "\n"), error: !hits.isEmpty)
        }
    }

    /// "Commit to Plate": each body as its own object, or all of them as one; then the Prepare tab.
    func commit(assembly: Bool) {
        Task {
            guard let r = await cad("commit", ["mode": assembly ? "assembly" : "bodies"]), JSON.bool(r, "ok", true) else { return }
            app?.tabRequest.send(.prepare)
        }
    }

    // MARK: The verb table

    /// The sketch tools and their mode.
    static let modes: [String: String] = [
        "sk_line_t": "line", "sk_polyline": "polyline", "sk_rect": "corner_rect", "sk_rect_center": "center_rect",
        "sk_rect_oblique": "oblique_rect", "sk_rect_rounded": "rounded_rect", "sk_circle": "center_circle",
        "sk_circle_2pt": "two_point_circle", "sk_circle_3pt": "three_point_circle", "sk_arc_t": "three_point_arc",
        "sk_arc_tangent": "tangent_arc", "sk_arc_center": "center_arc", "sk_slot": "slot", "sk_slot_arc": "arc_slot",
        "sk_ellipse": "ellipse", "sk_ellipse_arc": "ellipse_arc", "sk_spline": "bspline", "sk_point_t": "point",
        "sk_poly_3": "polygon", "sk_poly_4": "polygon", "sk_poly_5": "polygon", "sk_polygon": "polygon", "sk_poly_8": "polygon",
        "sk_poly_12": "polygon", "sk_offset": "offset", "sk_trim": "trim", "sk_extend": "extend", "sk_fillet": "fillet",
        "sk_chamfer": "chamfer", "sk_array": "array", "sk_array_polar": "polar_array", "sk_mirror": "mirror", "sk_move": "move",
        "sk_rotate": "rotate", "sk_scale": "scale", "sk_dimension": "dimension", "sk_constrain": "constrain",
    ]
    private static let sides = ["sk_poly_3": 3, "sk_poly_4": 4, "sk_poly_5": 5, "sk_polygon": 6, "sk_poly_8": 8, "sk_poly_12": 12]

    /// The verbs that open a tool's card, with what they set in it.
    private static let tools: [String: (String, [String: Any])] = [
        "extrude": ("Extrude", [:]), "revolve": ("Revolve", [:]), "sweep": ("Sweep", [:]), "loft": ("Loft", [:]),
        "thicken": ("Thicken", [:]), "rib": ("Rib", [:]), "boolean": ("Boolean", ["mode": 1]), "bool_subtract": ("Boolean", ["mode": 2]),
        "bool_intersect": ("Boolean", ["mode": 3]), "surf_extrude": ("SurfaceExtrude", [:]), "surf_revolve": ("SurfaceRevolve", [:]),
        "surf_loft": ("SurfaceLoft", [:]), "surf_fill": ("SurfaceFill", [:]), "surf_offset": ("SurfaceOffset", [:]),
        "thicken_surf": ("ThickenSurface", [:]), "hole": ("Hole", [:]), "thread": ("Thread", [:]), "shell": ("Shell", [:]), "cut": ("Cut", [:]),
        "fillet": ("Fillet", [:]), "chamfer": ("Chamfer", [:]), "draft": ("Draft", [:]), "pattern": ("Pattern", ["pattern_circular": false]),
        "pattern_circular": ("Pattern", ["pattern_circular": true]), "mirror": ("Mirror", [:]), "transform": ("Transform", [:]),
        "mate": ("Mate", [:]), "plane": ("Plane", [:]), "axis": ("Axis", [:]), "coordsys_v": ("CoordSys", [:]), "helix": ("Helix", [:]),
        "project": ("Project", [:]), "delete_face": ("DeleteFace", [:]),
    ]

    func run(_ id: String) { if let v = verbs.first(where: { $0.id == id }) { run(v) } }

    func run(_ v: Verb) {
        if let mode = Self.modes[v.id] {
            Task {
                if let n = Self.sides[v.id] { await cad("sketch.polygon", ["sides": n]) }
                await cad("sketch.tool", ["mode": mode])
            }
            return
        }
        if let (type, fields) = Self.tools[v.id] { openTool(type, fields); return }
        let chosen = features.first { $0.id == feature }
        switch v.id {
        case "sketch": newSketch()
        case "sk_poly_inscribed": send("sketch.polygon", ["circumscribed": false])
        case "sk_poly_circumscribed": send("sketch.polygon", ["circumscribed": true])
        case "sk_construct":
            if !((sketch["selection"] as? [Any]) ?? []).isEmpty { send("sketch.construction_selection") }
            else { send("sketch.construction", ["on": !JSON.bool(sketch, "construction")]) }
        case "sk_delete": send("sketch.delete")
        case "sk_length", "sk_radius", "sk_angdist": send("sketch.dimension")
        case "sk_text": textOpen = true
        case "sk_svg": importSvg()
        case "mass_props": massProperties(nil)
        case "interference": checkInterference()
        case "edit_feature": if let f = chosen ?? sourceOfPick { edit(f) } else { say("Select a feature first", error: true) }
        case "rename":
            if let b = pickedBody { rename(b) } else if let f = chosen { rename(f) } else { say("Select a feature first", error: true) }
        case "colour": if let b = pickedBody { pickColor(b) } else { say("Select a body first", error: true) }
        case "zoom_to": zoom(selection: true)
        case "delete":
            if let f = chosen { send("feature.remove", ["index": f.id]) } else { say("Select a feature first", error: true) }
        case "delete_body": if let b = pickedBody { delete(b) } else { say("Select a body first", error: true) }
        case "constrain":
            guard let f = chosen?.type == "Sketch" ? chosen : features(of: "Sketch").last else { return }
            Task {
                await cad("sketch.edit", ["index": f.id])
                await cad("sketch.tool", ["mode": "constrain"])
            }
        default: if !v.refusal.isEmpty { say(v.refusal, error: true) }
        }
    }

    /// The feature the picked body was made from.
    private var sourceOfPick: Feature? {
        guard let b = pickedBody else { return nil }
        return features.first { $0.id == b.feature }
    }

    static let constraintNames: [(id: String, title: String, icon: String)] = [
        ("coincident", "Coincident", "design_c_coincident"), ("horizontal", "Horizontal", "design_c_horizontal"),
        ("vertical", "Vertical", "design_c_vertical"), ("parallel", "Parallel", "design_c_parallel"),
        ("perpendicular", "Perpendicular", "design_c_perpendicular"), ("tangent", "Tangent", "design_c_tangent"),
        ("collinear", "Collinear", "design_c_collinear"), ("concentric", "Concentric", "design_c_concentric"),
        ("equal_length", "Equal length", "design_c_equal"), ("equal_radius", "Equal radius", "design_c_equal_radius"),
        ("midpoint", "Midpoint", "design_c_midpoint"), ("symmetric", "Symmetric", "design_c_symmetric"),
        ("symmetric_about_x", "Symmetric about X", "design_c_sym_h"), ("symmetric_about_y", "Symmetric about Y", "design_c_sym_v"),
        ("fix", "Fix", "design_c_fix"), ("distance", "Distance", "design_dimension"), ("distance_x", "Horizontal distance", "design_c_dist_x"),
        ("distance_y", "Vertical distance", "design_c_dist_y"), ("angle", "Angle", "design_c_angle"), ("radius", "Radius", "design_c_radius"),
        ("diameter", "Diameter", "design_c_diameter"), ("point_on_line", "Point on line", "design_c_coincident"),
        ("point_on_object", "Point on object", "design_c_coincident"), ("lock_x", "Lock X", "design_c_fix"), ("lock_y", "Lock Y", "design_c_fix"),
    ]

    // MARK: What needs a window (set by the shell)

    /// The view controller the pickers are shown from, and the camera.
    weak var host: MainViewController?

    func zoom(selection: Bool) {
        host?.canvas.viewport?.zoom(to: selection ? "selection" : "all")
        app?.redraw.send()
    }

    func importSvg() {
        guard let host else { return }
        SvgFilePicker.shared.pick(from: host) { [weak self] url in self?.send("svg", ["path": url.path]) }
    }

    func importModel(step: Bool) {
        guard let host else { return }
        DesignFilePicker.shared.pick(step ? ["step", "stp"] : ["stl", "obj"], from: host) { [weak self] url in
            self?.send(step ? "import_step" : "import_mesh", ["path": url.path])
        }
    }

    func exportStep() {
        let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("model.step")
        Task {
            guard let r = await cad("export_step", ["path": file.path]), JSON.bool(r, "ok", true) else { return }
            exporter.save(file) { [weak self] in self?.say("Exported STEP") }
        }
    }

    func pickColor(_ b: Body) {
        guard let host else { return }
        DesignColorPicker.shared.pick(b.color, from: host) { [weak self] rgba in
            self?.send("body.set", ["index": b.id, "color": rgba])
        }
    }
}

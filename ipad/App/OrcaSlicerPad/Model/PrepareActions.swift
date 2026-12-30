import Foundation
import UIKit

/// Round 5b: the Prepare workflow's core calls (plates, Printable, context menus, the Move, Rotate
/// and Scale panels), translated from the Android client: the same commands,
/// argument names and reply keys. Every call goes through `run`, which applies a project.state reply.
extension AppModel {
    // MARK: Plates (PartPlate's on-bed icons; Android's plate bar and Speed Dial)

    func addPlate() { act("plate.add") }

    /// The Assembly view (Plater::priv::select_view_3D "Assembly"): assemble.set {view}. Its explosion
    /// slider and Return are the core's own controls, drawn by Metal; their touches go through the
    /// navigator's touch path, so after such a touch the app reads the state again (refreshAssemble).
    func setAssembleView(_ on: Bool) {
        Task {
            if let r = await run("assemble.set", ["view": on]) { assembleView = JSON.bool(r, "view"); assembleExplosion = JSON.double(r, "explosion", 1) }
            redraw.send()
        }
    }

    func refreshAssemble() {
        Task { if let r = await run("assemble.set") { assembleView = JSON.bool(r, "view"); assembleExplosion = JSON.double(r, "explosion", 1) } }
    }

    /// Selection::volumes_count as the toolbar's enable rules need it: one part chosen in the list is one volume,
    /// whole objects count all their parts.
    var selectedVolumes: Int {
        if !partSelection.isEmpty { return 1 }
        return objects.filter { selection.contains($0.id) }.reduce(0) { $0 + $1.parts.count }
    }
    func selectPlate(_ i: Int) { act("plate.select", ["plate": i]) }
    /// Preview's plate list (the desktop shows each plate's thumbnail beside the G-code preview):
    /// that plate becomes current, then its toolpaths and legend load (after Slice all, every plate has some).
    func previewPlate(_ i: Int) {
        Task {
            _ = await run("plate.select", ["plate": i])
            showPreviewSlicingIfNeeded()   // that plate's result, or a slice when it has none
            redraw.send()
        }
    }
    func deletePlate(_ i: Int) { act("plate.delete", ["plate": i]) }
    func renamePlate(_ i: Int, _ name: String) { act("plate.set", ["plate": i, "name": name]) }
    func lockPlate(_ i: Int, _ on: Bool) { act("plate.set", ["plate": i, "locked": on]) }
    /// The plate's own Arrange and Auto orient icons (arrange/orient {plate}).
    func arrange(plate: Int) { Task { _ = await run(Cmd.arrange, ["plate": plate], busy: true) } }
    func orient(plate: Int) { Task { _ = await run(Cmd.orient, ["plate": plate], busy: true) } }
    /// Moves the selected objects onto another plate (the desktop drags them there):
    /// selection.to_plate {plate} (round5b-core) puts each selected instance at the same spot
    /// relative to the target plate's origin, one "Move Object" undo step.
    func moveSelection(toPlate p: Int) {
        guard hasSelection, plates.indices.contains(p) else { return }
        act("selection.to_plate", ["plate": p])
    }

    // MARK: Objects

    /// The toolbar's Remove instance (Plater::decrease_instances).
    func removeInstance() { guard canDecreaseInstances else { return }; act(Cmd.objectsInstances, ["delta": -1]) }
    /// Plater::can_decrease_instances: a selected object has an instance to remove (1 is the minimum).
    var canDecreaseInstances: Bool { selection.contains { $0 < objects.count && objects[$0].instances > 1 } }
    /// Split to objects / to parts (menu ids "split:objects", "split:parts", Menu.cpp).
    func split(toParts: Bool) { Task { _ = await menuRun(toParts ? "split:parts" : "split:objects") } }

    /// Printable on or off for the selection (ObjectList's Printable check, the V key):
    /// menu.run "printable" turns every selected instance off when all are on, else on.
    func togglePrintable() {
        guard hasSelection else { return }
        Task { _ = await menuRun("printable") }
    }
    /// The object list's check mark: selects that object, then toggles it.
    func togglePrintable(object index: Int) {
        Task {
            if selection != [index] { _ = await run(Cmd.selectionSet, ["items": [["obj": index, "inst": -1, "vol": -1]]]) }
            _ = await menuRun("printable")
        }
    }

    // MARK: Context menus (menu.get / menu.run, Android prepare/ContextMenu.kt)

    /// menu.get: the selection's menu, or with `plate` PartPlate's right-click menu (the core selects that
    /// plate first, as the desktop does; a core without the plate menu answers with the empty canvas's).
    func menuItems(plate: Int? = nil) async -> [[String: Any]] {
        JSON.array(await run("menu.get", plate.map { ["plate": $0] } ?? [:]), "items")
    }

    /// T16: an object-list row's long press (ObjectList::show_context_menu): menu.get {row: "list"} on the current
    /// selection (several instances of one object: the instance menu). Empty for kind "none" (Preview: no menu).
    func listMenu() async -> [[String: Any]] {
        let r = await run("menu.get", ["row": "list"])
        return JSON.string(r, "kind") == "none" ? [] : JSON.array(r, "items")
    }

    func menuRun(_ id: String, _ extra: [String: Any] = [:]) async -> [String: Any]? {
        var a = extra
        a["id"] = id
        return await run("menu.run", a)
    }

    func renameObject(obj: Int, vol: Int, name: String) { Task { _ = await rename(obj: obj, vol: vol, name: name) } }

    /// T37: object.rename (ObjectList::rename_item): an object (vol -1) or a part. False when the core did nothing (an
    /// empty name, or an illegal one: the core shows its Error message).
    @discardableResult
    func rename(obj: Int, vol: Int, name: String) async -> Bool {
        var a: [String: Any] = ["obj": obj, "name": name]
        if vol >= 0 { a["vol"] = vol }
        guard let r = await run("object.rename", a) else { return false }
        return r["renamed"] == nil ? true : JSON.bool(r, "renamed")
    }

    // MARK: Object list selection (T37, ObjectList::selection_changed)

    /// A tap on a list row, as wxDataViewCtrl's click makes the selection: a plain tap selects the row; ⌘ or ⌃ toggles
    /// it in the list's rows (kept in `order`, the rows as the list shows them); ⇧ selects from the anchor (the last
    /// tap without ⇧) to it. The core applies 2.5.1's multi-select rules (list.select; a conflict comes back as
    /// `message` and the core's Info message). A core without list.select (the mock) gets the old selection.set.
    @discardableResult
    func listSelect(_ row: ListRow, order: [ListRow], mods: UIKeyModifierFlags) async -> [String: Any]? {
        let shift = mods.contains(.shift)
        var rows: [ListRow]
        if shift, let a = listAnchor, let i = order.firstIndex(of: a), let j = order.firstIndex(of: row) {
            rows = Array(order[min(i, j)...max(i, j)])
        } else if mods.contains(.command) || mods.contains(.control) {
            var set = listSelection
            if let k = set.firstIndex(of: row) { set.remove(at: k) } else { set.append(row) }
            rows = order.filter(set.contains) + set.filter { !order.contains($0) }
        } else {
            rows = [row]
        }
        if !shift || listAnchor == nil { listAnchor = row }
        renamingRow = nil
        let r: [String: Any]?
        if engine.isMock {
            let items: [[String: Any]] = rows.map { x in
                switch x.kind {
                case "part": return ["obj": x.obj, "inst": 0, "vol": x.vol]
                case "instance": return ["obj": x.obj, "inst": x.inst, "vol": -1]
                default: return ["obj": x.obj, "inst": -1, "vol": -1]
                }
            }
            r = await run(Cmd.selectionSet, ["items": items])
        } else {
            r = await run("list.select", ["rows": rows.map(\.json), "last": row.json, "shift": shift])
        }
        // The part panel follows a single part (after the core applied it, so it reads the part's default_coords).
        let one = selectionItems.count == 1 && selectionItems[0][2] >= 0
        let part = one ? [selectionItems[0][0], selectionItems[0][2]] : []
        if part != partSelection { partSelection = part }
        return r
    }

    /// T37: an instance row's printable check (object.printable {obj, inst, printable}).
    func setInstancePrintable(obj: Int, inst: Int, _ on: Bool) { act("object.printable", ["obj": obj, "inst": inst, "printable": on]) }

    // MARK: Object list parts and filaments (round 6, ObjectList)

    /// A part row's selection (the core selects a volume with inst 0).
    func selectPart(obj: Int, vol: Int) {
        Task {
            _ = await run(Cmd.selectionSet, ["items": [["obj": obj, "inst": 0, "vol": vol]]])
            partSelection = [obj, vol]   // after the core applied it, so the panel reads the part's default_coords
        }
    }
    /// The Fila. column: an object's or a part's filament (0 for a part: the object's). One undo step, "Change Filament".
    func setFilament(obj: Int, vol: Int?, extruder: Int) {
        var a: [String: Any] = ["obj": obj, "extruder": extruder]
        if let vol { a["vol"] = vol }
        act(Cmd.objectExtruder, a)
    }
    /// T26: the Fila. cell's editor picked a filament (list.set_filament {row, filament}: 1-based, 0 = "default" for
    /// modifiers and height ranges; ItemValueChanged -> update_filament_in_config). The mock keeps object.extruder.
    func listSetFilament(_ row: ListRow, _ filament: Int) async {
        if engine.isMock {
            if row.kind == "object" || row.kind == "part" { setFilament(obj: row.obj, vol: row.vol >= 0 ? row.vol : nil, extruder: filament) }
            return
        }
        _ = await run(Cmd.listSetFilament, ["row": row.json, "filament": filament])
    }
    /// Add Part / Negative Part / Modifier / Support Blocker / Support Enforcer ▸ a shape: the object
    /// selected, then the part menu's own item (menu.run add:<type>:<shape>).
    func addPart(obj: Int, type: String, shape: String) {
        Task {
            guard let extra = await shapeSizeArgs(shape) else { return }
            _ = await run(Cmd.selectionSet, ["items": [["obj": obj, "inst": -1, "vol": -1]]])
            // ObjectList::load_generic_subobject ends with switch_to_object, so the new part shows in the list.
            if await menuRun("add:\(type):\(shape)", extra) != nil { objectsRequest.send() }
        }
    }
    /// T29: 2.5.1's PrimitiveSizeDialog before a shape is added: `object.shape_size {shape}`; with `dialog` the app
    /// asks (shapeSizeAsk) and answers {size, save_as_default, dont_show_again}, nil on Cancel; without it [:].
    /// Only the primitives ask (2.5.1 primitive_size: Load, Text and SVG never show the dialog).
    func shapeSizeArgs(_ shape: String) async -> [String: Any]? {
        guard Self.primitiveShapes.contains(shape.lowercased()) else { return [:] }
        guard !engine.isMock, let r = await run("object.shape_size", ["shape": shape]), JSON.bool(r, "dialog") else { return [:] }
        return await shapeSizeAsk?(r) ?? nil
    }
    /// The shapes 2.5.1's PrimitiveSizeDialog knows (core Menu.cpp shape_name).
    static let primitiveShapes: Set<String> = ["cube", "cylinder", "sphere", "slab", "cone", "disc", "torus"]
    /// The part menu's Change type (menu.run type:<ModelVolumeType>).
    func setPartType(obj: Int, vol: Int, type: Int) {
        Task {
            _ = await run(Cmd.selectionSet, ["items": [["obj": obj, "inst": 0, "vol": vol]]])
            _ = await menuRun("type:\(type)")
        }
    }
    // MARK: Per-object and per-part settings (objconfig.*, ObjectList's settings items)

    /// objconfig.get / set / add / delete for an item; nil and an alert on a refusal. Add and delete
    /// change the list's counts, so project.state is read again.
    func objconfig(_ cmd: String, _ target: SettingsTarget, _ extra: [String: Any] = [:]) async -> [String: Any]? {
        do {
            let r = try await engine.call(cmd, target.args.merging(extra) { $1 })
            if cmd == Cmd.objconfigAdd || cmd == Cmd.objconfigDelete { _ = await run(Cmd.projectState) }
            return r
        } catch { report(error); return nil }
    }

    /// ObjectSettings::update_settings_list: what the settings of the selection are about. With an object's row selected, all
    /// the selected objects; else the selected parts, else the selected height ranges, of one object (D61: several are edited
    /// together). Instance rows don't count beside those; alone they stand for their object, as does the canvas selection.
    var settingsTarget: SettingsTarget? {
        func rows(_ kind: String) -> [ListRow] {
            listSelection.filter { $0.kind == kind }.sorted { ($0.obj, $0.vol, $0.range.first ?? 0) < ($1.obj, $1.vol, $1.range.first ?? 0) }
        }
        func objectTarget(_ ids: [Int]) -> SettingsTarget? {
            let all = objects.filter { ids.contains($0.id) }.map { SettingsTarget(obj: $0.id, vol: nil, title: $0.name) }
            return .together(all, title: "\(all.count) objects")
        }
        if let t = objectTarget(rows("object").map(\.obj)) { return t }
        for kind in ["part", "layer"] {
            let r = rows(kind)
            guard let first = r.first, let o = objects.first(where: { $0.id == first.obj }) else { continue }
            guard r.allSatisfy({ $0.obj == o.id }) else { return nil }
            let items = r.compactMap { row -> SettingsTarget? in
                if kind == "part" {
                    return o.parts.first { $0.id == row.vol }.map { SettingsTarget(obj: o.id, vol: $0.id, title: "\(o.name) ▸ \($0.name)") }
                }
                return o.ranges.first { [$0.min, $0.max] == row.range }.map { SettingsTarget(obj: o.id, vol: nil, title: Self.rangeName($0), range: row.range) }
            }
            if let t = SettingsTarget.together(items, title: "\(o.name) ▸ \(items.count) \(kind == "part" ? "parts" : "height ranges")") { return t }
        }
        return objectTarget(listSelection.isEmpty ? Array(selection) : listSelection.map(\.obj))
    }

    /// D60: a value set or reset in an item's settings: the list's counts, the stale slices, the prime tower on the canvas.
    func itemSettingsChanged() {
        itemSettingsRevision &+= 1
        Task { _ = await run(Cmd.projectState); redraw.send() }
    }

    func deletePart(obj: Int, vol: Int) {
        Task {
            _ = await run(Cmd.selectionSet, ["items": [["obj": obj, "inst": 0, "vol": vol]]])
            _ = await run(Cmd.selectionDelete)
        }
    }

    /// Lay on Face: a tap on one of the gizmo's faces (pick's `flatten`: obj, inst, normal) lays the
    /// instance on it, one undo step "Gizmo-Place on Face" (GLGizmoFlatten::on_mouse).
    func layOnFace(_ plane: [String: Any]) {
        Task {
            _ = await run("object.lay_on_face", ["obj": JSON.int(plane, "obj"), "inst": JSON.int(plane, "inst"), "normal": JSON.doubles(plane, "normal")])
            redraw.send()
        }
    }

    /// The Cut gizmo's commands (`gizmo.<cmd>`: cut_info, cut_set, cut_groove, cut_perform, the connector
    /// commands). Each replies with gizmo.cut_info, cut_perform with project.state. The reply's
    /// `editing` says whether connectors are being edited; the canvas redraws.
    @discardableResult
    func cut(_ cmd: String, _ args: [String: Any] = [:]) async -> [String: Any] {
        guard let r = await run("gizmo." + cmd, args) else { return [:] }
        if r["valid"] != nil { cutEditing = JSON.bool(r, "editing") }
        redraw.send()
        return r
    }

    // MARK: Move, Rotate and Scale as number panels (Android prepare/GizmoPanel.kt)

    /// GLGizmosManager: the core's active gizmo ("Move", "Rotate", "Scale"; "" closes it). `args` go with it: the Text
    /// tool's volume type and screen point from a menu's Add text (add_volume_with_gizmo).
    func setGizmo(_ name: String?, _ args: [String: Any] = [:]) {
        var a = args
        a["name"] = name ?? ""
        Task {
            guard let r = await run("gizmo.set", a) else { return }
            let e = JSON.string(r, "error")
            if !e.isEmpty { toast(e, error: true) }
            gizmoRevision &+= 1   // a panel that read its state before the core switched (Cut's cut_info) reads it again
            redraw.send()
        }
    }

    /// coords nil reads the panel without changing the core's coordinate type (the tool opened in
    /// default_coords, which the reply names).
    func gizmoInfo(coords: String?) async -> [String: Any] {
        (try? await engine.call("gizmo.info", coords.map { ["coords": $0] } ?? [:])) ?? [:]
    }

    func gizmoInput(field: String, axis: Int, value: Double, coords: String, uniform: Bool) {
        act("gizmo.input", ["field": field, "axis": axis, "value": value, "coords": coords, "uniform": uniform])
    }
}

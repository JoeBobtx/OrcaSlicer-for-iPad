import Combine
import Foundation
import UIKit

struct PresetItem: Identifiable, Hashable {
    /// The core's label puts "(modified)" first; the desktop's combo shows "0.24mm Draft (modified)".
    static func desktopLabel(_ s: String) -> String {
        let plain = plainLabel(s)
        return plain == s.trimmingCharacters(in: .whitespaces) ? s : plain + " (modified)"
    }
    /// The label without the "(modified)" mark (a header that marks changes itself).
    static func plainLabel(_ raw: String) -> String {
        let s = raw.trimmingCharacters(in: .whitespaces)   // Preset::label: " (modified)" + the name
        if s.hasPrefix("(modified)") { return String(s.dropFirst("(modified)".count)).trimmingCharacters(in: .whitespaces) }
        if s.hasSuffix(" (modified)") { return String(s.dropLast(" (modified)".count)) }
        return s
    }
    var id: String { name }
    let name: String
    let label: String
    let color: String?
    let selected: Bool
    let compatible: Bool
}

/// T29: one sidebar combo (presets.combo): groups with title headers, rows by label, a sub-menu per non-empty `submenu`.
struct PresetCombo: Equatable {
    struct Row: Hashable, Identifiable {
        var id: String { name }
        let name: String, label: String, submenu: String, tooltip: String
        let disabled: Bool, selected: Bool
    }
    struct Group: Hashable, Identifiable {
        var id: String { key }
        let key: String, title: String
        let rows: [Row]
        /// The group's top-level rows and sub-menus in list order (a sub-menu where its first row is).
        enum Entry: Hashable, Identifiable {
            case row(Row), menu(String, [Row])
            var id: String { switch self { case .row(let r): return "r:" + r.name; case .menu(let m, _): return "m:" + m } }
        }
        var entries: [Entry] {
            var out: [Entry] = [], seen = Set<String>()
            for r in rows {
                if r.submenu.isEmpty { out.append(.row(r)); continue }
                guard seen.insert(r.submenu).inserted else { continue }
                out.append(.menu(r.submenu, rows.filter { $0.submenu == r.submenu }))
            }
            return out
        }
    }
    var tooltip = ""
    var selected = ""
    var groups: [Group] = []

    init(_ r: [String: Any]) {
        tooltip = JSON.string(r, "tooltip")
        selected = JSON.string(r, "selected")
        groups = JSON.array(r, "groups").map { g in
            Group(key: JSON.string(g, "key"), title: JSON.string(g, "title"), rows: JSON.array(g, "items").map {
                Row(name: JSON.string($0, "name"), label: JSON.string($0, "label", JSON.string($0, "name")),
                    submenu: JSON.string($0, "submenu"), tooltip: JSON.string($0, "tooltip"),
                    disabled: JSON.bool($0, "disabled"), selected: JSON.bool($0, "selected"))
            })
        }.filter { !$0.rows.isEmpty }
    }
    /// All rows, for the flow.
    var rows: [Row] { groups.flatMap(\.rows) }
}

struct FilamentSlot: Identifiable, Hashable {
    let id: Int
    let name: String
    let color: String
    let type: String
    /// T38: a mixed filament (filament_is_mixed): listed in the Mixed Filament panel, not as a combo.
    var mixed = false
    /// T69: read from the printer (the badge's tooltip); nil once it was chosen by hand
    var synced: String?
    /// T70: a filament of several colours (side by side, or a gradient); empty: `color` alone
    var colors: [String] = []
    var gradient = false

    var swatch: FilamentColors { FilamentColors(colors.isEmpty ? [color] : colors, gradient: gradient) }
}

/// T38: the sidebar's filament area as 2.5.1 shows it (filaments.state, also presets.state.filament_area):
/// the per-slot edit button (a menu for a SEMM/BBL printer with 2+ filaments), the mixed filaments and their
/// panel, the flushing volumes' modified mark.
struct FilamentArea: Equatable {
    struct Mixed: Equatable, Identifiable {
        let id: Int              // the filament index (0-based)
        let color: String
        let components: [Int]    // 1-based physical filaments
        let ratios: [Double]
        let gradient: Bool
        let broken: Bool
        let ramp: [String]
    }
    var editMenu = false
    var editIcon = "edit"
    var editTooltip = "Click to edit preset"
    var editing = -1
    var semm = false
    var physical: [Int] = []
    var mixed: [Mixed] = []
    var addShown = false
    var titleShown = false
    var addEnabled = true
    var strings: [String: String] = [:]
    var atLimit = false
    var flushModified = false
    var purgeMode = false

    init() {}
    init(_ d: [String: Any]) {
        let eb = JSON.dict(d, "edit_button")
        editMenu = JSON.bool(eb, "menu")
        editIcon = JSON.string(eb, "icon", "edit")
        editTooltip = JSON.string(eb, "tooltip", "Click to edit preset")
        editing = JSON.int(d, "editing", -1)
        semm = JSON.bool(d, "semm")
        physical = (d["physical"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue }
        mixed = JSON.array(d, "mixed").map { m in
            Mixed(id: JSON.int(m, "index"), color: JSON.string(m, "color", "#888888"),
                  components: (m["components"] as? [Any] ?? []).compactMap { ($0 as? NSNumber)?.intValue },
                  ratios: JSON.doubles(m, "ratios"), gradient: JSON.bool(m, "gradient"), broken: JSON.bool(m, "broken"),
                  ramp: (m["ramp"] as? [Any] ?? []).compactMap { $0 as? String })
        }
        let p = JSON.dict(d, "mixed_panel")
        addShown = JSON.bool(p, "add_shown")
        titleShown = JSON.bool(p, "title_shown")
        addEnabled = JSON.bool(p, "add_enabled", true)
        strings = (p["strings"] as? [String: Any] ?? [:]).compactMapValues { $0 as? String }
        atLimit = JSON.bool(d, "at_limit")
        flushModified = JSON.bool(d, "flush_modified")
        purgeMode = JSON.bool(d, "purge_mode")
    }
    func text(_ key: String, _ fallback: String) -> String { strings[key] ?? fallback }
}

struct ObjectItem: Identifiable, Hashable {
    let id: Int              // 0-based object index (commands.md)
    let name: String
    let size: [Double]
    let facets: Int
    let outside: Bool
    /// Round 5b: Printable (ModelInstance::printable, all instances) and the first instance's plate.
    var printable = true
    var plate = 0
    var instances = 1
    /// Round 6: ObjectList's rows under the object (project.state volumes, layer_ranges) and its
    /// columns: the filament (object.extruder) and the count of its own settings (objconfig).
    var parts: [PartItem] = []
    var extruder = 1
    var settings = 0
    var ranges: [RangeItem] = []
    /// T37: the plate whose list row holds the object (objects[].group; -1 = Outside), the instance rows' names and
    /// printable checks, and the warning icon ("obj_warning" or "") with its tooltip.
    var group = 0
    var instanceNames: [String] = []
    var instancePrintable: [Bool] = []
    var warningIcon = ""
    var warningTip = ""
    /// T37 columns (2.5.1 ObjectList colHeight / colSupportPaint / colColorPaint / colSinking): project.state's
    /// variable_layer_height, supports_painted, mm_painted, sinking.
    var variableHeight = false
    var supportPainted = false
    var colorPainted = false
    var sinking = false
    /// T37: objects[].info_items: the Cut connectors row's label ("" = none; 2.5.1 ObjectList::update_info_items).
    var cutConnectorsLabel = ""
    /// T26: the Fila. cell (objects[].filament; nil = no cell).
    var filamentCell: FilamentCell?
    /// The desktop lists the parts once an object has more than one volume, or any that isn't a plain part.
    var showsParts: Bool { parts.count > 1 || parts.contains { $0.type != "part" } }
    func instanceName(_ i: Int) -> String { instanceNames.indices.contains(i) ? instanceNames[i] : "Instance \(i + 1)" }
    func instanceIsPrintable(_ i: Int) -> Bool { instancePrintable.indices.contains(i) ? instancePrintable[i] : printable }
}

/// T26: an object-list row's Fila. cell (ObjectDataViewModel, project.state `filament: {icon, value, default}`): `icon` the
/// swatch drawn (a filament number, 0 = the "default" icon), `value` the editor's current entry (0 = "default"),
/// `hasDefault` whether the editor lists "default" first (modifiers and height ranges).
struct FilamentCell: Hashable {
    var icon: Int
    var value: Int
    var hasDefault: Bool
    init(icon: Int, value: Int, hasDefault: Bool) { self.icon = icon; self.value = value; self.hasDefault = hasDefault }
    /// nil when the row has no cell (null / absent).
    init?(_ v: Any?) {
        guard let d = v as? [String: Any] else { return nil }
        icon = JSON.int(d, "icon"); value = JSON.int(d, "value"); hasDefault = JSON.bool(d, "default")
    }
}

/// T37: an object-list row as the core names it ({kind, obj, vol?, inst?, range?}): object, part, instance,
/// instance_root, layer_root, layer or settings.
struct ListRow: Hashable {
    var kind: String
    var obj: Int
    var vol = -1
    var inst = -1
    var range: [Double] = []

    static func object(_ o: Int) -> ListRow { ListRow(kind: "object", obj: o) }
    static func part(_ o: Int, _ v: Int) -> ListRow { ListRow(kind: "part", obj: o, vol: v) }
    static func instance(_ o: Int, _ i: Int) -> ListRow { ListRow(kind: "instance", obj: o, inst: i) }
    static func instanceRoot(_ o: Int) -> ListRow { ListRow(kind: "instance_root", obj: o) }
    static func layer(_ o: Int, _ r: [Double]) -> ListRow { ListRow(kind: "layer", obj: o, range: r) }
    static func layerRoot(_ o: Int) -> ListRow { ListRow(kind: "layer_root", obj: o) }
    /// T37: the Cut connectors row (kind info): selects the object's connector volumes.
    static func info(_ o: Int) -> ListRow { ListRow(kind: "info", obj: o) }

    init(kind: String, obj: Int, vol: Int = -1, inst: Int = -1, range: [Double] = []) {
        self.kind = kind; self.obj = obj; self.vol = vol; self.inst = inst; self.range = range
    }
    init(_ d: [String: Any]) {
        obj = JSON.int(d, "obj", -1); vol = JSON.int(d, "vol", -1); inst = JSON.int(d, "inst", -1); range = JSON.doubles(d, "range")
        let k = JSON.string(d, "kind")
        kind = !k.isEmpty ? k : !range.isEmpty ? "layer" : vol >= 0 ? "part" : inst >= 0 ? "instance" : "object"
    }
    /// T37: the row's id in the sidebar's scroll view (a search pick scrolls to it).
    var scrollID: String { "lrow-\(kind)-\(obj)-\(vol)-\(inst)-" + range.map { String($0) }.joined(separator: "_") }
    var json: [String: Any] {
        var d: [String: Any] = ["kind": kind, "obj": obj]
        if vol >= 0 { d["vol"] = vol }
        if inst >= 0 { d["inst"] = inst }
        if !range.isEmpty { d["range"] = range }
        return d
    }
}

/// A volume of an object (ObjectList's part row): a model part, a negative part, a modifier or a
/// support blocker / enforcer; `extruder` 0 = the object's filament; `settings` = its own keys.
struct PartItem: Identifiable, Hashable {
    let id: Int
    let name: String
    let type: String
    let extruder: Int
    let settings: Int
    var text = false
    var svg = false
    /// T37: volumes[].warning (icon "obj_warning" or "", tooltip).
    var warningIcon = ""
    var warningTip = ""
    /// T26: the Fila. cell (volumes[].filament; nil = no cell).
    var filamentCell: FilamentCell?
    /// ModelVolumeType as menu.run "type:<n>" takes it (ModelVolumeType: part 0, negative 1, modifier 2, blocker 3, enforcer 4).
    static let types: [(id: String, label: String, number: Int)] = [("part", "Part", 0), ("negative", "Negative Part", 1), ("modifier", "Modifier", 2),
                                                                   ("support_blocker", "Support Blocker", 3), ("support_enforcer", "Support Enforcer", 4)]
    /// T16: the six Precise Seam subtypes project.state names (Change Type ▸ Precise Seam, then Precise Seam Type ▸).
    static let seamTypes: [(id: String, label: String)] = [("precise_seam_center", "Seam Center"), ("precise_seam_left", "Seam Left"),
                                                          ("precise_seam_right", "Seam Right"), ("precise_seam_enforced", "Seam Enforced"),
                                                          ("precise_seam_blocked", "Seam Blocked"), ("precise_seam_neutral", "Seam Neutral")]
    var label: String { Self.types.first { $0.id == type }?.label ?? Self.seamTypes.first { $0.id == type }?.label ?? type }
    var symbol: String {
        if type.hasPrefix("precise_seam") { return "scope" }
        switch type {
        case "negative": return "minus.square"
        case "modifier": return "slider.horizontal.3"
        case "support_blocker": return "nosign"
        case "support_enforcer": return "checkmark.shield"
        default: return text ? "textformat" : svg ? "scribble" : "cube"
        }
    }
}

/// A height range modifier (ObjectList's Layers rows): from, to, filament, own settings.
struct RangeItem: Hashable {
    let min: Double
    let max: Double
    let extruder: Int
    let settings: Int
    /// T26: the Fila. cell (layer_ranges[].filament).
    var filamentCell: FilamentCell? = nil
    /// T35: the range's add button (layer_ranges[].add_enabled / add_tooltip: 2.5.1 can_add_new_range_after_current;
    /// a core without them: enabled, "Add height range").
    var addEnabled = true
    var addTooltip = ""
}

/// One plate of project.state's `plates` (PartPlate: name, lock, instance count, slice state).
struct PlateItem: Identifiable, Hashable {
    let id: Int              // 0-based plate index
    let name: String
    let locked: Bool
    let count: Int
    var sliced: Bool         // also set by that plate's slice "done" (no project event follows Slice all)
    let outside: Bool
    /// The plate's origin in world mm (round5b-core): moving to another plate is a translate by
    /// the difference of the origins.
    var origin: [Double] = []
    /// T37: plates[].list_name, the core's plate row label ("" from a core without it).
    var listName = ""
    /// T37: plates[].settings, how many of the plate tab's options the plate has of its own (the row's editing icon).
    var settings = 0
    var title: String { name.isEmpty ? "Plate \(id + 1)" : "\(id + 1) \(name)" }
    /// ObjectDataViewModel::AddPlate: "Plate 2", or "Plate 2 (name)" for a named plate.
    var listTitle: String { !listName.isEmpty ? listName : name.isEmpty ? "Plate \(id + 1)" : "Plate \(id + 1) (\(name))" }
}

enum SliceStatus: Equatable {
    case idle, running(percent: Int, text: String), done, error(String), empty(String), canceled
    var isRunning: Bool { if case .running = self { return true }; return false }
}

struct SliceResult: Equatable {
    var time: Double = 0, weight: Double = 0, filamentM: Double = 0, cost: Double = 0
}

struct PreviewInfo: Equatable {
    var loaded = false
    var layers: [Double] = []
    var range = 0...0
    /// The legend's line types: preview.info `roles` (libvgcode role number, colour, visible).
    var roles: [LegendRole] = []
    /// The desktop's whole legend (preview.info `legend`): view types, tables, times.
    var legend = PreviewLegend()
    /// T34: the horizontal moves slider (preview.info `moves`), nil with no toolpaths.
    var moves: PreviewMoves?
    /// T34: the tool marker's world position (mm), nil while the core hides it (the thumb at the end since the load).
    var marker: [Double]?
    /// T34: the marker's position window, only while the moves thumb is short of the end.
    var position: PreviewPosition?
    /// T33: the layer slider's labels (preview.info `slider`).
    var slider = SliderLabels()
    /// T65: a belt printer's print (GCodeViewer::is_belt_view): true = the designed, upright view, false = the raw machine
    /// frame; nil for every other printer (preview.info `belt`).
    var beltDesigned: Bool?

    /// T84: only what the layer and moves sliders change differs from `old`.
    func isSliderStep(from old: PreviewInfo) -> Bool {
        guard loaded, old.loaded else { return false }
        var a = self
        a.range = old.range; a.moves = old.moves; a.marker = old.marker; a.position = old.position
        return a == old
    }
}

/// T84: what the sliders over the Preview canvas observe (AppModel.preview).
final class PreviewStore: ObservableObject {
    @Published var info = PreviewInfo()
}

/// T33 by-object labels: 2.5.1 IMSlider::get_label as the core sends it (preview.info `slider`). By object the layers
/// are in print order (Z restarts at each further object) while the numbers keep counting, so a thumb's label comes from
/// its index here, never from a Z lookup. Without the core's arrays (the mock) the label is index + 1 over "%.2f" of Z.
struct SliderLabels: Equatable {
    /// The loaded plate prints by object (IMSlider::SetDrawMode(dmSequentialFffPrint)).
    var sequential = false
    var numbers: [Int] = []
    var heights: [String] = []
    /// ltEstimatedTime: the layer times summed up to layer i, as short_and_splitted_time.
    var times: [String] = []

    init() {}
    init(_ d: [String: Any]) {
        sequential = JSON.bool(d, "sequential")
        numbers = (d["numbers"] as? [NSNumber])?.map(\.intValue) ?? []
        heights = d["heights"] as? [String] ?? []
        times = d["times"] as? [String] ?? []
    }

    /// The thumb label's upper line (2.5.1 "%5s\n%5s": the number above the height).
    func number(_ i: Int) -> String { numbers.indices.contains(i) ? "\(numbers[i])" : "\(i + 1)" }
    func height(_ i: Int, layers: [Double]) -> String {
        if heights.indices.contains(i) { return heights[i] }
        return String(format: "%.2f", layers.indices.contains(i) ? layers[i] : 0)
    }
    /// "" with no time for that layer (2.5.1 get_label(ltEstimatedTime) past m_layers_times).
    func time(_ i: Int) -> String { times.indices.contains(i) ? times[i] : "" }
}

/// 2.5.1 GCodeViewer::update_moves_slider as the core sends it: `count` values over the enabled range, the thumb at
/// `high` (its label), `enabled` false when the range has one move, the thumb's G-code `line` and `vertex`.
struct PreviewMoves: Equatable {
    var count = 0, low = 0, high = 0
    var enabled = false
    var line = 0, vertex = 0
}

/// SequentialView::Marker's position window (preview.info `position`): the axes, the speed line and the properties table.
struct PreviewPosition: Equatable {
    var x = "", y = "", z = "", speed = "", detail = ""
    var properties: [[String]] = []
}

/// 2.5.1 render_all_plates_stats / the plate toolbar's stats item (preview.all_plates_stats).
struct AllPlatesStats: Equatable {
    struct Row: Equatable, Identifiable { let id: Int; let color: [Double]; let cells: [String] }
    var showItem = false, valid = false
    var percent = 0.0
    var state = "unsliced"
    var plates: [Int] = []
    /// The window's content: nil unless every non-empty plate is sliced.
    var hasStats = false
    var title = "", columns: [String] = [], rows: [Row] = []
    var estimationTitle = "", timeLabel = "", timeText = "", costLabel = "", costText = ""

    init() {}
    init(_ d: [String: Any]) {
        showItem = JSON.bool(d, "show_item")
        valid = JSON.bool(d, "valid")
        percent = JSON.double(d, "percent")
        state = JSON.string(d, "state", "unsliced")
        plates = (d["plates"] as? [NSNumber])?.map(\.intValue) ?? []
        guard let st = d["stats"] as? [String: Any] else { return }
        hasStats = true
        title = JSON.string(st, "title")
        columns = (st["columns"] as? [String]) ?? []
        rows = JSON.array(st, "rows").map {
            Row(id: JSON.int($0, "filament"), color: JSON.doubles($0, "color"), cells: ($0["cells"] as? [String]) ?? [])
        }
        estimationTitle = JSON.string(st, "estimation_title")
        timeLabel = JSON.string(st, "time_label")
        timeText = JSON.string(st, "time_text")
        costLabel = JSON.string(st, "cost_label")
        costText = JSON.string(st, "cost_text")
    }
    /// The stats window opens on a tap only when every plate is sliced and each result has moves (2.5.1).
    var opens: Bool { state == "sliced" && valid && hasStats }
}

/// GCodeViewer::render_legend as the core sends it (preview.info `legend`): the view type combo's
/// entries and the legend's sections (a title, column headers, rows with a colour and an optional
/// line type / option toggle, key-value pairs such as the three time rows, the time mode button).
struct PreviewLegend: Equatable {
    struct ViewType: Equatable, Identifiable { let id: Int; let name: String }
    struct Row: Equatable, Identifiable {
        let id: Int
        let color: [Double]
        let cols: [String]
        let role: Int?
        let option: Int?
        let visible: Bool?
    }
    enum Section: Equatable {
        case title(String)
        case headers([String])
        case rows([Row])
        case pairs([[String]])
        case button(String, timeMode: Int)
        case grouping(Grouping)
    }
    /// 2.5.1 render_legend_color_arr_recommen (BBL multi-nozzle printers, Summary and Filament views): the filaments per
    /// nozzle, the note, the tips and the panel's links (MainViewController.groupingLink).
    struct Grouping: Equatable {
        struct Filament: Equatable { let type: String; let color: [Double]; let id: Int }
        struct Nozzle: Equatable { let title: String; let filaments: [Filament] }
        var title = "", note = "", wiki = ""
        var left = Nozzle(title: "", filaments: []), right = Nozzle(title: "", filaments: [])
        var tips: [String] = []
        var optimal = true
        var links: [[String]] = []   // [id, label]
        init(_ d: [String: Any]) {
            func nozzle(_ n: [String: Any]) -> Nozzle {
                Nozzle(title: JSON.string(n, "title"), filaments: JSON.array(n, "filaments").map {
                    Filament(type: JSON.string($0, "type"), color: PreviewLegend.color($0["color"]), id: JSON.int($0, "id"))
                })
            }
            title = JSON.string(d, "title"); note = JSON.string(d, "note"); wiki = JSON.string(d, "wiki")
            left = nozzle(JSON.dict(d, "left")); right = nozzle(JSON.dict(d, "right"))
            tips = (d["tips"] as? [String]) ?? []
            optimal = (d["optimal"] as? NSNumber)?.boolValue ?? true
            links = JSON.array(d, "links").map { [JSON.string($0, "id"), JSON.string($0, "label")] }
        }
    }
    /// A colour as the core sends it: [r, g, b] (bytes or 0-1) or "#RRGGBB".
    static func color(_ v: Any?) -> [Double] {
        if let a = v as? [NSNumber] { return LegendRole.unit(a.map(\.doubleValue)) }
        guard var h = v as? String else { return [] }
        if h.hasPrefix("#") { h.removeFirst() }
        guard h.count >= 6, let n = UInt32(h.prefix(6), radix: 16) else { return [] }
        return [Double((n >> 16) & 255) / 255, Double((n >> 8) & 255) / 255, Double(n & 255) / 255]
    }
    var viewTypes: [ViewType] = []
    var viewType = 0
    var sections: [Section] = []
    var viewTypeName: String { viewTypes.first { $0.id == viewType }?.name ?? "" }

    init() {}
    init(_ d: [String: Any]) {
        viewTypes = JSON.array(d, "view_types").map { ViewType(id: JSON.int($0, "id"), name: JSON.string($0, "name")) }
        viewType = JSON.int(d, "view_type")
        var n = 0
        sections = JSON.array(d, "sections").compactMap { s in
            if let t = s["title"] as? String { return .title(t) }
            if let h = s["headers"] as? [String] { return .headers(h) }
            if let p = s["pairs"] as? [[String]] { return .pairs(p) }
            if let b = s["button"] as? String { return .button(b, timeMode: JSON.int(s, "time_mode")) }
            if let g = s["grouping"] as? [String: Any] { return .grouping(Grouping(g)) }
            if s["rows"] != nil {
                return .rows(JSON.array(s, "rows").map { r in
                    n += 1
                    let toggle = JSON.dict(r, "toggle")
                    return Row(id: n, color: LegendRole.unit(JSON.doubles(r, "color")), cols: (r["cols"] as? [String]) ?? [],
                               role: (toggle["role"] as? NSNumber)?.intValue, option: (toggle["option"] as? NSNumber)?.intValue,
                               visible: (r["visible"] as? NSNumber)?.boolValue)
                })
            }
            return nil
        }
    }
}

struct LegendRole: Equatable, Identifiable {
    let role: Int
    let color: [Double]
    let visible: Bool
    var id: Int { role }
    /// Upstream's legend names (GCodeViewer), by libvgcode's EGCodeExtrusionRole number.
    static let names = ["None", "Inner wall", "Outer wall", "Overhang wall", "Sparse infill", "Internal solid infill", "Top surface",
                        "Ironing", "Bridge", "Gap infill", "Skirt", "Support", "Support interface", "Prime tower", "Custom",
                        "Bottom surface", "Internal Bridge", "Brim", "Support transition", "Mixed"]
    var name: String { role >= 0 && role < Self.names.count ? Self.names[role] : "Role \(role)" }
    /// libvgcode's colours are bytes (0-255, Types.hpp `Color = std::array<uint8_t, 3>`), as the
    /// Android client reads them (Color(Int, Int, Int)); SwiftUI wants 0-1.
    static func unit(_ c: [Double]) -> [Double] { c.contains { $0 > 1 } ? c.map { $0 / 255 } : c }
}

struct Toast: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let isError: Bool
}

struct AlertInfo: Identifiable {
    let id = UUID()
    let title: String
    let message: String
}

/// App-wide state (one engine and one project per process in round 2). Every window observes it;
/// per-window state lives in WindowModel.
@MainActor
final class AppModel: ObservableObject {
    static private(set) var shared: AppModel!

    let engine: Engine
    let design = DesignModel()   // T72
    let plugins = PluginsModel() // T78
    let drive: DriveFolder
    /// The presets backup in the folder (a live, one-way copy of every user preset).
    let mirror: PresetMirror
    /// Orca Cloud: sign-in, preset sync, bundles, stealth mode.
    private(set) var cloud: CloudModel!
    private(set) var help: HelpModel!   // T43
    private var subscription: Engine.Subscription?
    private var mirrorTriggers: [AnyCancellable] = []
    private var backgroundNotes: [AnyCancellable] = []

    // Presets (sidebar)
    @Published var printer: PresetItem?
    @Published var printPreset: PresetItem?
    @Published var filaments: [FilamentSlot] = []
    /// T38: filaments.state (presets.state.filament_area).
    @Published var filamentArea = FilamentArea()
    @Published var printerList: [PresetItem] = []
    @Published var printList: [PresetItem] = []
    @Published var filamentList: [PresetItem] = []
    /// T29: the sidebar combos as 2.5.1 PlaterPresetComboBox::update fills them (presets.combo): "printer", "print",
    /// "filament:<slot>". Empty (the mock, an older core): the combos list printerList / printList / filamentList.
    @Published var presetCombos: [String: PresetCombo] = [:]
    @Published var plateType = "Textured PEI Plate"
    /// The printer's plate types (presets.state printer.bed_types: name and label).
    @Published var plateTypes: [(name: String, label: String)] = []
    @Published var plateTypeEnabled = true

    // Project
    @Published var objects: [ObjectItem] = []
    @Published var selection: Set<Int> = []
    /// The part chosen in the object list ([obj, vol]; empty for whole objects). A new part selection resets
    /// the gizmo panel's coordinate system, as the desktop's change_cs_by_selection does.
    @Published var partSelection: [Int] = []
    /// project.state's selection as [obj, inst, vol] (inst / vol -1: all of them), for tools that follow the edited
    /// volume (the Text tool: GLGizmoEmboss::set_volume_by_selection).
    @Published var selectionItems: [[Int]] = []
    /// T37: the object list's selected rows (project.state list_selection; from a core without it, the canvas
    /// selection as rows), its strings, the row whose name is being edited and the ⇧ range's anchor.
    @Published var listSelection: [ListRow] = []
    @Published var listInstancesTitle = "Instances"
    @Published var listOutsideTitle = "Outside"
    /// T26: the Fila. column (project.state filament_column, list_strings filament_column / default_filament), the
    /// canvas' ObjectClashed error text (outside_warning; "" when none) and the selection info (object_info).
    @Published var filamentColumn = false
    @Published var listFilamentTitle = "Fila."
    @Published var listDefaultFilament = "default"
    /// T37: project.state list_columns (support_paint, color_paint, sinking); nil from a core without it.
    @Published var listColumnsCore: (support: Bool, color: Bool, sinking: Bool)?
    /// T37: list_strings.cut_connectors_info, the side panel's title while the Cut connectors row is selected.
    @Published var listCutConnectorsInfo = "Cut Connectors information"
    @Published var outsideWarning = ""
    /// T29 (d): the `shared_profiles` notification (2.5.1 SharedProfilesNotification); a new one replaces the old.
    struct SharedProfilesNotice: Equatable { var text, hypertext, dontShow, url, printer: String }
    @Published var sharedProfiles: SharedProfilesNotice?
    /// Its "Don't show again": Preferences show_shared_profiles_notification off, and it closes.
    func sharedProfilesDontShow() {
        sharedProfiles = nil
        Task { _ = await run("prefs.set", ["kind": "checkbox", "key": "show_shared_profiles_notification", "value": false]) }
    }
    struct ObjectInfo: Equatable {
        var text: String, errors: String, warning: Bool, multi: Bool
        init?(_ v: Any?) {
            guard let d = v as? [String: Any] else { return nil }
            text = JSON.string(d, "text"); errors = JSON.string(d, "errors"); warning = JSON.bool(d, "warning"); multi = JSON.bool(d, "multi")
        }
    }
    @Published var objectInfo: ObjectInfo?
    @Published var renamingRow: ListRow?
    var listAnchor: ListRow?
    /// Counts undo / redo replies: a tool that keeps its own copy of the edited volume (the Text tool) reads it again,
    /// as the desktop's gizmos do in data_changed(is_serializing).
    @Published var undoRevision = 0
    /// Counts the values set or reset in any item's settings: every open editor of that item reads them again.
    @Published var itemSettingsRevision = 0
    /// The Move / Rotate / Scale panel's coordinate system: "world", "instance" (Object) or "local" (Part);
    /// "" until the open tool's default_coords is read.
    @Published var gizmoCoords = ""
    @Published var canUndo = false
    @Published var canRedo = false
    @Published var projectName = "Untitled"
    @Published var plateSliced = false
    /// The project's current plate (project.state `current_plate`): slice, Preview and export use it.
    @Published var currentPlate = 0 { didSet { if currentPlate != oldValue { filamentMapChanged() } } }
    @Published var plateCount = 1
    /// PartPlateList's maximum (project.state `plates_max`); 0 while the core doesn't report it (no limit).
    @Published var platesMax = 0
    var canAddPlate: Bool { platesMax == 0 || plateCount < platesMax }
    /// The Assembly view (assemble.set {view}); the toolbar's button is enabled by assemble.available.
    @Published var assembleView = false
    @Published var canAssemble = false
    /// The Assembly view's explosion ratio (assemble.state explosion): Assemble needs 1 there (GLGizmoAssembly::on_is_activable).
    @Published var assembleExplosion: Double = 1
    @Published var plates: [PlateItem] = []
    /// Bumped on every project.state: the gizmo panel re-reads gizmo.info on it (Android: app.project).
    @Published var projectRevision = 0
    /// T35: layers.state's labels (Height ranges, Layers, Add / Remove height range), kept from the last layers.* reply.
    @Published var layerLabels: [String: String] = [:]
    /// Bumped when the open gizmo changed its own state on the canvas (a drag of the cut plane or a
    /// connector, a connector tap): its panel reads the state again (Android: app.gizmoRevision).
    @Published var gizmoRevision = 0
    /// The Cut gizmo is editing connectors (gizmo.cut_info `editing`): a canvas tap adds or selects one.
    @Published var cutEditing = false
    /// Unsaved changes in the project (project.state `dirty`).
    @Published var projectDirty = false
    /// T44: counts loads, saves and new projects: the Project tab shows its page again and reads it anew
    /// (2.5.1 ProjectPanel::update_model_data on these).
    @Published private(set) var projectInfoEpoch = 0
    /// 2.5.1 Plater::only_gcode_mode: a G-code file is previewed; no models can be added and nothing saved.
    @Published private(set) var onlyGcode = false

    // Jobs, slicing, preview
    @Published var progress: (text: String, percent: Int)?
    /// T64: the texture import's computation (2.5.1's "Processing" progress dialog), nil when none runs.
    @Published var textureProgress: (text: String, percent: Int)?
    func cancelTextureImport() { _ = try? engine.core.pure(Cmd.textureCancel, args: [:]) }
    @Published var slice: SliceStatus = .idle
    @Published var sliceResult: SliceResult?
    /// Each plate's result from its slice "done" event (Slice all sends one per plate), so the
    /// legend's totals follow the plate Preview shows, not the last plate sliced.
    private var plateResults: [Int: SliceResult] = [:]
    /// T84: the Preview data. `previewStore` alone publishes a slider step (the range, the moves thumb, the marker and its
    /// window), to the sliders and the G-code window that observe it; everything else also publishes the app model, whose
    /// change makes every open panel evaluate again (that held the layer slider at 15 frames a second).
    let previewStore = PreviewStore()
    var preview: PreviewInfo {
        get { previewStore.info }
        set {
            let old = previewStore.info
            guard newValue != old else { return }
            let step = newValue.isSliderStep(from: old)
            if !step { objectWillChange.send() }
            previewStore.info = newValue
            if !step { redraw.send() }
        }
    }
    /// T34: the plate toolbar's all-plates stats item and window (preview.all_plates_stats), after slices and plate changes.
    @Published var allPlatesStats = AllPlatesStats()
    /// T30: the Arrange options popup's state (arrange.options), fetched when it opens and after each change.
    @Published var arrangeOptions: ArrangeOptions?
    private var allPlatesStatsTask: Task<Void, Never>?
    private var allPlatesSignature = ""
    /// The flow's counters: slice.start sent by the app, and the core's slice_started events (its own auto re-slice too).
    /// (slice_started comes only from the core's auto re-slice; every slice ends with a "done" slice event.)
    private(set) var sliceStartsSent = 0, sliceStartedEvents = 0, sliceDoneEvents = 0
    /// T33: the layer slider's custom G-code ticks (ticks.get `ticks`) and the core's Add / Edit menu for one layer.
    @Published var ticks: [LayerTick] = []
    @Published var tickMenu: TickMenu?
    /// T33: the plate whose toolpaths stay shown after a tick made its slice invalid (2.5.1 "set to invalid state only":
    /// the preview and the slider stay for the next tick until the plate is sliced again or edited).
    @Published var previewKeptPlate: Int?
    /// A ticks.change is running: the plate's invalidation it causes keeps the preview.
    var tickChangeRunning = false
    @Published var busy = false
    @Published var lastExport: URL?
    @Published var coreVersion = ""
    /// core.info `build_time` (UTC ISO 8601, round5b-core): Preferences ▸ This build.
    @Published var coreBuildTime = ""

    // Feedback
    @Published var toasts: [Toast] = []
    @Published var alert: AlertInfo?
    /// A preset switch waiting for the unsaved-changes answer (the desktop's UnsavedChangesDialog).
    @Published var unsavedSwitch: PendingSwitch?
    struct PendingSwitch: Identifiable {
        let id = UUID()
        let kind: SettingsStore.Kind
        let name: String
        let slot: Int?
        let current: String
    }
    /// Printer presets with a connection (`printers.physical`, no keys): the selected printer
    /// preset first when it has a host, then other user presets with their own host. Host types,
    /// the upload queue.
    @Published var physicalPrinters: [[String: Any]] = []
    @Published var hostTypes: [[String: Any]] = []
    @Published var uploads: [[String: Any]] = []
    /// Upload error dialogs shown (one per job that failed, from `upload_queue`'s `error_dialog`).
    private(set) var uploadErrorDialogs = 0
    /// 2.5.1 ErrorDialog's text: the heading above the error.
    static func errorDialogText(_ d: [String: Any]) -> String {
        [JSON.string(d, "heading"), JSON.string(d, "message")].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
    /// Upload jobs already announced as done: the core sends upload_queue more than once for a
    /// finished job (the job's state, then the queue's), which showed "Uploaded …" twice.
    private var announcedUploads = Set<String>()
    /// Async answers: printhost.test → `printhost_test`, printhost.send_prepare → `printhost_send`.
    @Published var hostTest: [String: Any]?
    @Published var sendPrepared: [String: Any]?
    /// printhost.send_prepare's `reading` (CrealityPrint), shown in the send dialog until `printhost_send` arrives.
    @Published var sendReading = ""
    /// Test stand-in for printhost.send_prepare's reply (t45-vendor: a vendor dialog without a printer on the LAN).
    var sendPrepareStandIn: [String: Any]?
    /// The connection dialog's state from a `physical_printer` event (the core changed it on its own).
    @Published var hostDialog: [String: Any]?
    /// The printhost_browse event (Browse ... in the physical printer dialog).
    @Published var hostBrowse: [String: Any]?
    /// project.restore_check found an unsaved project of an earlier session that ended in a crash (the window asks).
    @Published var restoreOffer: [String: Any]?
    /// T43: how the last `presets.migrate_legacy` call ended (by_user, ok, error), for the flow.
    private(set) var lastMigrate: (byUser: Bool, ok: Bool, error: String)?

    /// T43 Help > Migrate Filament Presets (`byUser`) and the startup check: 2.5.1 check_legacy_user_filament_presets.
    /// The core asks its own `message` questions (caption "Migrate Filament Presets") and replies once they are answered.
    func migrateLegacyPresets(byUser: Bool) async {
        do {
            _ = try await engine.call(Cmd.presetsMigrateLegacy, ["by_user": byUser])
            lastMigrate = (byUser, true, "")
        } catch {
            lastMigrate = (byUser, false, error.localizedDescription)
            log("presets.migrate_legacy: \(error.localizedDescription)")
        }
    }

    /// T51: iPadOS suspends an app in the background and may end it there without a word, so unsaved changes are backed up
    /// at once (the desktop's timer backs up every 10 s and stands still here). The core writes it on its backup thread.
    func backupForBackground() {
        guard !engine.isMock else { return }
        var id = UIBackgroundTaskIdentifier.invalid
        let end = { [weak self] in
            self?.backupWritten = nil
            if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid }
        }
        backupWritten = end   // the core's `backup_done`; the time limit only if none comes
        id = UIApplication.shared.beginBackgroundTask(withName: "project backup") { MainActor.assumeIsolated { end() } }
        Task {
            _ = try? await engine.call(Cmd.projectBackupNow)
            try? await Task.sleep(for: .seconds(25))
            if id != .invalid { end() }
        }
    }
    private var backupWritten: (() -> Void)?

    /// The app was in the background when its last run ended. iPadOS ends a suspended app to free memory without a word:
    /// that is no crash. Read before this run becomes active, which clears it.
    let closedInBackground = UserDefaults.standard.bool(forKey: AppModel.backgroundKey)
    private static let backgroundKey = "app.inBackground"
    func noteBackground(_ on: Bool) { UserDefaults.standard.set(on, forKey: Self.backgroundKey) }
    /// A file from outside was opened in this run: at launch it wins over the last session's project.
    var openedExternal = false

    /// The last session's project, at start. Ended in the background, it comes back without a question, one without
    /// unsaved changes too. After a crash the window asks about unsaved changes, as the desktop does.
    func restoreLastSession(closedInBackground: Bool) async {
        let silent = closedInBackground && !openedExternal
        guard let r = try? await engine.call(Cmd.projectRestoreCheck, ["saved": silent]), JSON.bool(r, "available") else { return }
        if silent { await restoreProject(silent: true) } else { restoreOffer = r }
    }

    /// The window's answer. A project opened meanwhile is asked about first; Cancel there keeps it (`canceled`), and the
    /// backup for the next start.
    func restoreProject(_ yes: Bool) {
        Task { if yes { await restoreProject(silent: false) } else { _ = await run(Cmd.projectRestore, ["restore": false]) } }
    }

    private func restoreProject(silent: Bool) async {
        guard let r = await run(Cmd.projectRestore, ["restore": true, "silent": silent], busy: true) else { return }
        applyLoadReply(r)
        let path = JSON.string(r, "document")
        guard !JSON.bool(r, "canceled"), !path.isEmpty, let document = projectDocument(URL(fileURLWithPath: path)) else { return }
        if let date = Self.documentDate(document), let last = lastDocumentDate, abs(date.timeIntervalSince(last)) < 0.01 {
            openDocument = document   // Save writes the document the project came from, as before the app was ended
        } else if silent, !JSON.bool(r, "dirty"), DriveFolder.exists(document) {
            await openProject(document)   // changed since, on another device: nothing here is newer
        }   // else changed or gone: Save asks before it replaces a file of that name
    }

    /// When the open project's document was last written, as this app read or wrote it; the last run's, read at launch.
    private let lastDocumentDate = UserDefaults.standard.object(forKey: AppModel.documentDateKey) as? Date
    static let documentDateKey = "app.openDocumentDate"
    private static func documentDate(_ url: URL) -> Date? {
        try? FileManager.default.attributesOfItem(atPath: url.path)[.modificationDate] as? Date
    }

    /// printhost.test: the core answers with a `printhost_test` event (the mock answers at once).
    func testHost() async -> [String: Any] {
        hostTest = nil
        guard let r = await run(Cmd.printhostTest) else { return ["ok": false, "message": "The test could not start."] }
        if r["ok"] != nil { return r }
        let end = Date().addingTimeInterval(20)
        while hostTest == nil && Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
        return hostTest ?? ["ok": false, "message": "No answer from the host test."]
    }

    /// The message the connection dialog shows now: "Generate API Key" answers with two in turn (2.5.1
    /// PhysicalPrinterDialog: "API Key created." with the printer's answer, then "Success!" or "Error").
    struct HostMessage { let title: String; let message: String }
    @Published var hostCredsMessage: HostMessage?
    /// T69: the printer's filament slots and the dialog that maps them
    let filamentSync = FilamentSyncModel()
    @Published var hostCredsRunning = false
    private var hostCredsQueue: [HostMessage] = []

    /// printhost.generate_creds (UltiMaker): the answer comes as a `printhost_creds` event.
    func generateHostCreds() async {
        guard !hostCredsRunning else { return }
        hostCredsRunning = true
        if await run(Cmd.printhostGenerateCreds) == nil { hostCredsRunning = false }
    }

    func hostCredsAnswered(_ d: [String: Any]) {
        hostCredsRunning = false
        let created = d["created"] as? [String: Any] ?? [:]
        hostCredsQueue = [HostMessage(title: JSON.string(created, "title"), message: JSON.string(created, "message")),
                          HostMessage(title: JSON.string(d, "title"), message: JSON.string(d, "message"))]
        hostCredsMessage = hostCredsQueue.removeFirst()
    }

    /// OK on the shown message: the next one follows once the alert has gone.
    func answerHostCreds() {
        hostCredsMessage = nil
        guard !hostCredsQueue.isEmpty else { return }
        let next = hostCredsQueue.removeFirst()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.hostCredsMessage = next }
    }

    /// printhost.send_prepare: the core answers with a `printhost_send` event (the mock at once).
    func prepareSend() async -> [String: Any]? {
        sendPrepared = nil
        sendReading = ""
        defer { sendReading = "" }
        let standIn = sendPrepareStandIn; sendPrepareStandIn = nil
        guard let r = standIn != nil ? standIn : await run(Cmd.sendPrepare, ["plate": currentPlate]) else { return nil }
        if r["filename"] != nil { return r }
        sendReading = JSON.string(r, "reading")   // CrealityPrint (T45 set C): shown until the event
        guard JSON.bool(r, "started") else {   // {result: null}: no objects or no print host, and no event follows
            return ["error": hasObjects ? "The selected printer has no print host to send to." : "There is nothing to send."]
        }
        let end = Date().addingTimeInterval(20)
        while sendPrepared == nil && Date() < end { try? await Task.sleep(for: .milliseconds(100)) }
        return sendPrepared ?? ["error": "The printer host did not answer."]
    }

    /// What the send dialog does after printhost.send (2.5.1 PrintHostSendDialog::EndModal + send_gcode_legacy).
    enum SendOutcome: String { case queued, keepOpen, cancelled, failed }

    /// printhost.send: the core asks 2.5.1's questions itself (`message`: the file-suffix warning Yes/No, PrusaConnect's
    /// "Is the printer ready?" OK/Cancel) and answers {status} when queued, {cancelled, keep_open} when the suffix
    /// warning got No (the dialog stays open), {cancelled} when the ready check got Cancel (the dialog closes, nothing
    /// queued); null means nothing was queued.
    @discardableResult
    func send(_ args: [String: Any]) async -> SendOutcome {
        var a = args
        if a["plate"] == nil { a["plate"] = currentPlate }
        guard let r = await run(Cmd.send, a) else { return .failed }
        if JSON.bool(r, "cancelled") { return JSON.bool(r, "keep_open") ? .keepOpen : .cancelled }
        let status = JSON.string(r, "status")
        guard !status.isEmpty else {
            report(EngineError(kind: "Send", message: "Nothing was uploaded: the selected printer has no print host.", command: Cmd.send))
            return .failed
        }
        toast(status)
        return .queued
    }
    /// The generated settings editor's data (pages, schema, values) for this app.
    private(set) lazy var settings: SettingsStore = {
        let s = SettingsStore(engine: engine)
        s.report = { [weak self] in self?.report($0) }
        s.onUnavailable = { [weak self] in self?.alert = AlertInfo(title: "Setting unavailable", message: $0) }
        settingsChange = s.configChanged.receive(on: DispatchQueue.main).sink { [weak self] in
            self?.invalidateSlices("a setting changed")
            self?.schedulePlateCheck()
            self?.redraw.send()   // the paused canvas draws the change (bed tilt's gravity arrow, bed shape, tower)
            Task { await self?.refreshPrintActions() }   // use_3mf is a printer setting (config.set sends no presets event)
        }
        return s
    }()
    private var settingsChange: AnyCancellable?
    private var plateCheck: Task<Void, Never>?
    /// Plater::priv::schedule_background_process (its 500 ms one-shot timer): after a preset, setting or flushing change the
    /// plate is validated again. The core's own project event comes only when a slice went stale, so an unsliced plate
    /// kept its old notices.
    func schedulePlateCheck() {
        plateCheck?.cancel()
        plateCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled, let self, let p = await self.projectNow() else { return }
            self.applyProject(p)
        }
    }
    /// Each kind's selected preset as presets.state last named it (a change reloads that settings panel).
    private var lastPresetNames: [SettingsStore.Kind: String] = [:]
    /// The objects as project.state last described them (sorted-key JSON): a change means the sliced
    /// result is stale, whatever the core's plates[].sliced says.
    private var objectsPrint = ""
    /// Plates whose result an edit made stale: they stay unsliced in the app until their own next
    /// slice "done", even when the core's plates[].sliced still says sliced.
    private var stalePlates = Set<Int>()
    /// Slices whose "done" came back stale: the plate changed while they ran (the scripted flow checks it).
    private(set) var staleSlices = 0
    /// Slices that ended with a result. A reply takes one more turn of the main queue than an event: a project state the
    /// core wrote just before a slice ended can come in after "done" and would mark the plate as not sliced again.
    private(set) var slicesEnded = 0
    private(set) var outdatedStates = 0

    /// project.state as it is now: asked again when a slice ended on the way.
    private func projectNow() async -> [String: Any]? {
        while true {
            let asked = slicesEnded
            guard let p = try? await engine.call(Cmd.projectState) else { return nil }
            if asked == slicesEnded { return p }
            outdatedStates += 1
            log("project state: a slice ended on the way, asked again")
        }
    }

    /// Applies a command's project state. `asked`: `slicesEnded` when the command was sent; the reply keeps its own keys
    /// (show_preview, slice_notices), the state itself is asked for again when a slice ended since.
    func applyProjectReply(_ d: [String: Any], asked: Int) async {
        guard asked != slicesEnded else { return applyProject(d) }
        outdatedStates += 1
        log("project state: a slice ended before the reply came, asked again")
        guard let now = await projectNow() else { return applyProject(d) }
        applyProject(d.merging(now) { _, new in new })
    }

    /// Drops every plate's sliced state and the Preview's result, as the desktop greys its preview and
    /// asks to slice again after an edit. The next Slice, or entering Preview, slices anew.
    func invalidateSlices(_ why: String) {
        guard plateSliced || preview.loaded || !plateResults.isEmpty || plates.contains(where: \.sliced) else {
            stalePlates.formUnion(0..<max(plates.count, 1)); return
        }
        log("slice result dropped: \(why)")
        plateSliced = false
        preview = PreviewInfo()
        previewKeptPlate = nil
        sliceResult = nil
        plateResults.removeAll()
        for i in plates.indices { plates[i].sliced = false }
        stalePlates.formUnion(0..<max(plates.count, 1))
        if slice == .done { slice = .idle }
        redraw.send()
    }

    let redraw = PassthroughSubject<Void, Never>()
    let tabRequest = PassthroughSubject<WindowModel.Tab, Never>()
    /// ParamsPanel::switch_to_object: the window in use shows the Process panel's Objects side (the object list).
    let objectsRequest = PassthroughSubject<Void, Never>()
    /// T25: the Speed Dial's runs (speed_dial_run, jump_to_option) for the main view controller.
    let speedDialRequest = PassthroughSubject<(String, [String: Any]), Never>()

    init(engine: Engine, drive: DriveFolder) {
        self.engine = engine
        self.drive = drive
        mirror = PresetMirror(engine: engine, drive: drive)
        AppModel.shared = self
        help = HelpModel(self)
        cloud = CloudModel(engine: engine) { [weak self] in self?.report($0) }
        mirror.signedIn = { [weak self] in self?.cloud.loggedIn ?? false }
        subscription = engine.subscribe { [weak self] in self?.handle($0) }
        // Round 5 (core item F): the core's questions wait for the app's answer.
        // Through the Objective-C runtime: both methods are @optional in the round-5 OrcaCore.h,
        // which this branch does not carry yet (no-ops on a core without them).
        (engine.core as AnyObject).setAnswersQuestions?(true)
        // The mirror follows every command that can change user preset files, and a new folder.
        mirrorTriggers = [
            engine.completed.receive(on: DispatchQueue.main)
                .sink { [weak self] cmd in if PresetMirror.isTrigger(cmd) { self?.mirror.schedule() } },
            drive.$root.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in self?.mirror.schedule() },
        ]
        backgroundNotes = [(UIApplication.didEnterBackgroundNotification, true), (UIApplication.didBecomeActiveNotification, false)].map { name, on in
            NotificationCenter.default.publisher(for: name).sink { [weak self] _ in self?.noteBackground(on) }
        }
    }

    var hasSelection: Bool { !selection.isEmpty }
    var hasObjects: Bool { !objects.isEmpty }
    /// The print button's options (MainFrame::available_print_actions) for a third-party printer,
    /// from the core's device.state: "Print" (send G-code), "Export plate sliced file" when the
    /// printer preset has use_3mf ("Support 3MF as gcode"), then "Export G-code file". Read again whenever the
    /// presets or a setting change.
    @Published private(set) var printActions: [MenuAction] = [.sendGcode, .exportGcode]
    /// T25: what the button shows (2.5.1 set_print_button_to_default: the remembered pick when "Remember last print
    /// action" is on and the printer offers it, else the default: Print once the printer has a host, else Export plate
    /// sliced file with use_3mf, else Export G-code file). nil until the core answered.
    @Published private(set) var printSelected: MenuAction?
    private(set) var printDefault: MenuAction?
    private(set) var printRemembered = false
    static let printActionKeys: [String: MenuAction] = ["send_gcode": .sendGcode, "export_sliced_file": .exportSlicedFile, "export_gcode": .exportGcode]
    static func printActionKey(_ a: MenuAction) -> String? { printActionKeys.first { $0.value == a }?.key }

    /// T27: the Device tab's page (device.state's url, apikey, page), and the scripts the core sends it (device_page).
    @Published private(set) var devicePage = DevicePage()
    let devicePageScript = PassthroughSubject<String, Never>()
    /// The last `device_status` event: {id, online, host_type, message}.
    @Published private(set) var deviceStatus: [String: Any] = [:]

    /// `reload`: the connection is read again (the Device tab's Reload and F5).
    func refreshPrintActions(reload: Bool = false) async {
        guard let r = try? await engine.call(Cmd.deviceState, reload ? ["reload": true] : [:]) else { return }
        let page = DevicePage(r)
        if page != devicePage { devicePage = page }
        let acts = (r["actions"] as? [[String: Any]] ?? []).compactMap { Self.printActionKeys[JSON.string($0, "key")] }
        if !acts.isEmpty, acts != printActions { printActions = acts }
        printDefault = Self.printActionKeys[JSON.string(r, "default")]
        printRemembered = JSON.bool(r, "remembered")
        let sel = Self.printActionKeys[JSON.string(r, "selected")]
        if sel != printSelected { printSelected = sel }
    }

    /// T25: a pick in the print button's dropdown (2.5.1 MainFrame::select_print_action): the button shows it, and the
    /// core stores it when "Remember last print action" is on. The core's reply {selected, label, stored}.
    @discardableResult
    func selectPrintAction(_ a: MenuAction) async -> [String: Any]? {
        printSelected = a
        guard let key = Self.printActionKey(a), !engine.isMock else { return nil }
        return await run(Cmd.printActionSelect, ["key": key])
    }

    /// T25: ⌘F (Shortcut::Search): the sidebar's process settings search takes the focus (SettingsEditorView).
    @Published var settingsSearchRequest = 0

    /// T25: the Import picker's types from the core (2.5.1 file_wildcards_by_type FT_MODEL, "Supported files").
    func loadModelWildcards() async {
        guard !engine.isMock, let r = try? await engine.call(Cmd.fileWildcards, ["type": "model"]) else { return }
        let exts = (r["extensions"] as? [String] ?? []).map { $0.hasPrefix(".") ? String($0.dropFirst()) : $0 }.map { $0.lowercased() }
        if !exts.isEmpty { DriveFolder.modelExtensions = exts }
    }

    /// T46: the core's chord table (shortcuts.table: per context "key,mods" -> {key, step, repeat}), read at start and
    /// after the Keyboard Shortcuts sheet binds or resets a shortcut, so the window matches its Global keys
    /// (MainFrame::dispatch_shortcut: go_to_<tab>, tab_next / tab_previous) as they come, with no round trip.
    private(set) var shortcutTable: [String: [String: Any]] = [:]
    /// Counts the key changes: the views that name keys draw again.
    @Published private(set) var shortcutRevision = 0
    func loadShortcutTable() async {
        guard !engine.isMock, let r = try? await engine.call(Cmd.shortcutsTable) else { return }
        shortcutTable = ((r["result"] as? [String: Any]) ?? r).compactMapValues { $0 as? [String: Any] }
        // T67: the canvas, the menu bar's key commands and the key labels follow it (MenuSpec, CanvasToolbar)
        if ShortcutKeys.load(shortcutTable) {
            UIMainMenuSystem.shared.setNeedsRebuild()
            shortcutRevision += 1
        }
    }
    /// The Global shortcut a key press (wx key code, wxMOD_*) runs: its config key and whether it repeats; nil: none.
    func globalShortcut(key: Int, mods: Int) -> (key: String, repeat: Bool)? {
        guard let e = shortcutTable["global"]?["\(key),\(mods)"] as? [String: Any] else { return nil }
        return (JSON.string(e, "key"), JSON.bool(e, "repeat"))
    }

    /// The connection Send, the Device tab and the Connection sheet use: the selected printer
    /// preset's host, as on the desktop (MainFrame::can_send_gcode reads the edited printer preset).
    /// Other listed presets are connections of printers that aren't selected.
    var currentPhysicalPrinter: [String: Any]? { physicalPrinters.first { JSON.bool($0, "selected") } }
    var hasPhysicalPrinter: Bool { currentPhysicalPrinter != nil }
    /// The selected printer preset is the user's own (presets.state `printer.user`): its host was
    /// set by the user, not inherited as a vendor profile's default.
    @Published var printerIsUser = false

    /// T19: the printer card's Variant box (presets.state `printer.nozzle`, 2.5.1 Sidebar combo_nozzle_dia).
    struct NozzleBox: Equatable {
        var shown = false
        var title = "Variant"
        var choices: [String] = []
        var selected = -1
        var type = ""
        /// Bambu dual-extruder printers: the Left / Right nozzle cards (the box is hidden then).
        var left: NozzleCard?
        var right: NozzleCard?
        /// The single "Nozzle" card under the box (flow variants, or a non-Bambu multi-extruder printer).
        var cardShown = false
        var cardTitle = "Nozzle"
        var rows: [NozzleRow] = []
        /// The single card's `nozzle_count` badge (-1 = none; never editable).
        var cardCount = -1
    }
    /// A nozzle's Flow combo (`nozzle_volume_type`): `value` is what presets.nozzle_flow takes.
    struct NozzleFlow: Equatable {
        struct Choice: Equatable, Hashable { var label: String; var value: String }
        var shown = false
        var choices: [Choice] = []
        var selected = -1
        var current: Choice? { choices.indices.contains(selected) ? choices[selected] : nil }
        init() {}
        init(_ d: [String: Any]) {
            shown = JSON.bool(d, "shown")
            choices = JSON.array(d, "choices").map { Choice(label: JSON.string($0, "label", JSON.string($0, "value")), value: JSON.string($0, "value")) }
            selected = JSON.int(d, "selected", -1)
        }
    }
    struct NozzleCard: Equatable {
        var extruder = 0, title = "", choices: [String] = [], selected = -1, diameter = ""
        var flow = NozzleFlow()
        var n4 = 0, n1 = 0, max4 = 4, max1 = 8, notInstalled = true
        /// T19 H2C: the title's "( N )" badge (`nozzle_count.count`, -1 = none) and its edit icon (`nozzle_count.edit`).
        var count = -1, countEdit = false
        init(_ d: [String: Any]) {
            extruder = JSON.int(d, "extruder"); title = JSON.string(d, "title")
            choices = (d["choices"] as? [Any] ?? []).map { "\($0)" }; selected = JSON.int(d, "selected", -1)
            diameter = d["diameter"].map { "\($0)" } ?? ""
            flow = NozzleFlow(JSON.dict(d, "flow"))
            let a = JSON.dict(d, "ams")
            n4 = JSON.int(a, "n4"); n1 = JSON.int(a, "n1"); max4 = JSON.int(a, "max4", 4); max1 = JSON.int(a, "max1", 8)
            notInstalled = JSON.bool(a, "not_installed", n4 == 0 && n1 == 0)
            let nc = JSON.dict(d, "nozzle_count")
            count = JSON.int(nc, "count", -1); countEdit = JSON.bool(nc, "edit")
        }
    }
    struct NozzleRow: Equatable { var prefix: String; var diameter: String; var flow: NozzleFlow }
    @Published var nozzle = NozzleBox()

    /// A nozzle card's Flow combo (TabPrinter::set_extruder_volume_type).
    func setNozzleFlow(_ extruder: Int, _ type: String) async -> [String: Any]? {
        let r = await run(Cmd.presetsNozzleFlow, ["extruder": extruder, "type": type])
        if r != nil { invalidateSlices("the nozzle flow type changed") }
        await refreshPresets()
        return r
    }

    /// A dual card's AMS count popup (AMSCountPopupWindow::SetAMSCount).
    func setAMSCount(_ extruder: Int, n4: Int, n1: Int) async -> [String: Any]? {
        let r = await run(Cmd.presetsAMSCount, ["extruder": extruder, "n4": n4, "n1": n1])
        if r != nil { invalidateSlices("the AMS count changed") }
        await refreshPresets()
        return r
    }

    /// The dual cards' diameter combos: different diameters set both nozzles; equal ones switch the variant.
    func switchNozzles(left: String, right: String) async -> [String: Any]? {
        let r = await run(Cmd.presetsSwitchNozzle, ["left": left, "right": right])
        if r != nil { invalidateSlices("the nozzle diameters changed") }
        await refreshPresets()
        if settings.states[.printer] != nil { await settings.load(.printer) }
        return r
    }

    /// T19: a pick in the Variant box (Sidebar::priv::switch_diameter_to). The core may ask unsaved_changes first;
    /// the reply is presets.state plus `switched` / `canceled`.
    @discardableResult
    func switchNozzle(_ diameter: String) async -> [String: Any]? {
        let r = await run(Cmd.presetsSwitchNozzle, ["diameter": diameter])
        if JSON.bool(r, "switched") { invalidateSlices("the printer variant changed") }
        await refreshPresets()
        if JSON.bool(r, "switched"), settings.states[.printer] != nil { await settings.load(.printer) }
        return r
    }

    // MARK: Projects (3MF in the folder's Projects/, recent projects on Home)

    /// T21: the core's recent projects (`home.recent`, 2.5.1 MainFrame::get_recent_projects), newest first, as the
    /// home page's grid draws them: {project_name, path, time ("%Y-%m-%d %H:%M:%S", or "File is missing"),
    /// image? (a data URI of the plate thumbnail), published "0"/"1"}. The core adds a project on open and save.
    @Published var recentItems: [[String: Any]] = []

    func refreshRecent() async {
        guard let r = try? await engine.call(Cmd.homeRecent) else { return }
        recentItems = r["result"] as? [[String: Any]] ?? []
    }

    /// T21: the home page's messages (2.5.1 home.js -> GUI_App::handle_web_request): homepage_open_recentfile
    /// ({action: "open_recent", path}; a gone file: the core's 'Error' message question, the entry stays, T44),
    /// homepage_explore_recentfile ({action: "show_folder", path, folder}),
    /// homepage_delete_recentfile, homepage_delete_all_recentfile. The grid is read again after each.
    func homeMessage(_ command: String, path: String? = nil) async -> [String: Any] {
        var msg: [String: Any] = ["sequence_id": Int(Date().timeIntervalSince1970), "command": command]
        if let path { msg["data"] = ["path": path] }
        guard let data = try? JSONSerialization.data(withJSONObject: msg),
              let text = String(data: data, encoding: .utf8) else { return [:] }
        let r = await run(Cmd.homeMessage, ["message": text]) ?? [:]
        await refreshRecent()
        return r
    }

    /// T21: a recent project the core said to open (MainFrame::open_recent_project -> load_project). A path in the
    /// app's own working copies (the core records the file it read or wrote) loads in place, so the list keeps one
    /// entry for it; any other path is a document, read through a working copy as File > Open Project does.
    func openRecentPath(_ path: String) async {
        guard path.hasPrefix(drive.local.path + "/") else { return await openProject(URL(fileURLWithPath: path)) }
        // T29 (c): the core asks the save question itself, then the load behaviour (2.5.1 load_project order).
        if let r = await run(Cmd.projectLoad, ["paths": [path], "new_project": true], busy: true) { applyLoadReply(r) }
        await refreshRecent()
    }

    /// T44: "Show in folder" (2.5.1 home.js OnExploreRecentFile -> homepage_explore_recentfile -> desktop_open_any_folder):
    /// the core answers `action: "show_folder"` with the file's `path` and `folder`; the Files app opens there (a working
    /// copy: its Projects folder, as `recentFolder`). An older core without the action: the app's own folder for it.
    func exploreRecent(_ path: String) async -> URL? {
        let r = await homeMessage("homepage_explore_recentfile", path: path)
        lastExplore = r
        guard JSON.string(r, "action") == "show_folder" else { return recentFolder(path) }
        let p = JSON.string(r, "path", path), folder = JSON.string(r, "folder")
        if p.hasPrefix(drive.local.path + "/") { return recentFolder(p) }
        return folder.isEmpty ? URL(fileURLWithPath: p).deletingLastPathComponent() : URL(fileURLWithPath: folder)
    }
    /// The last `homepage_explore_recentfile` reply (the flow checks `action`).
    private(set) var lastExplore: [String: Any]?

    /// T21: "Show in folder" (2.5.1 desktop_open_any_folder): the folder the Files app opens at. A working copy has
    /// none of its own: its Projects folder document of that name, if there is one; nil disables the button.
    func recentFolder(_ path: String) -> URL? {
        let url = URL(fileURLWithPath: path)
        guard path.hasPrefix(drive.local.path + "/") else { return url.deletingLastPathComponent() }
        guard let doc = drive.folder(.projects)?.appendingPathComponent(url.lastPathComponent),
              FileManager.default.fileExists(atPath: doc.path) else { return nil }
        return doc.deletingLastPathComponent()
    }

    /// File ▸ Save Project / Save Project as: the core writes the 3MF into the local working copy,
    /// then a coordinated copy puts it in "OrcaSlicer for iPad/Projects".
    /// The open project's own document is replaced; another file of that name only when the user says so.
    @discardableResult
    func saveProject(as name: String? = nil) async -> URL? {
        // iPadOS must not end the app between the core's save and the document's: the project would count as saved
        var id = UIBackgroundTaskIdentifier.invalid
        let end = { if id != .invalid { UIApplication.shared.endBackgroundTask(id); id = .invalid } }
        id = UIApplication.shared.beginBackgroundTask(withName: "save project") { MainActor.assumeIsolated { end() } }
        defer { end() }
        do {
            let folder = try drive.chosenFolder(.projects)
            guard let file = await projectFile(name ?? projectName) else { return nil }
            try FileManager.default.createDirectory(at: drive.workingProjects, withIntermediateDirectories: true)
            // The core writes a new file: a save that fails leaves the last working copy and the document as they were.
            let part = drive.workingProjects.appendingPathComponent(".\(UUID().uuidString).3mf")
            defer { try? FileManager.default.removeItem(at: part) }
            // T21: `recent` = the Projects document the copy below writes, so the recent list holds the user's file
            // (2.5.1 records the file it saved), not the working copy.
            _ = try await engine.call(Cmd.projectSave, ["path": part.path, "name": file, "recent": folder.appendingPathComponent(file).path])
            let dest: URL
            do { dest = try await drive.exportFromWorkingCopy(part, to: .projects, as: file) } catch {
                _ = await run(Cmd.projectMarkDirty)   // the core takes it as saved, but the document was not written
                throw error
            }
            openDocument = dest
            let local = drive.workingProjects.appendingPathComponent(file)
            if FileManager.default.fileExists(atPath: local.path) { try? DriveFolder.replaceFile(at: local, with: part) }
            await refreshRecent()
            toast("Project saved to \(drive.displayName(of: dest))")
            return dest
        } catch {
            report(error)
            return nil
        }
    }

    /// The document in "Projects" the open project was read from or last saved to, which Save may replace without a
    /// question; nil for a new project and for one opened from anywhere else.
    private(set) var openDocument: URL? {
        didSet { UserDefaults.standard.set(openDocument.flatMap(Self.documentDate), forKey: Self.documentDateKey) }
    }

    /// The name in "Projects" a project called `name` is saved under: its own document's, a free one, or the user's
    /// answer about the file that has it; nil = canceled.
    private func projectFile(_ name: String) async -> String? {
        let base = name.replacingOccurrences(of: ".3mf", with: "").replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        let file = (base.isEmpty ? "Untitled" : base) + ".3mf"
        if openDocument?.lastPathComponent == file { return file }
        return await exportNames([file], to: .projects)?.first
    }

    enum ExistingFile { case replace, keepBoth, cancel }
    /// Asks what to do about files of these names that are already in the folder named second; set by
    /// MainViewController. Without it both files are kept.
    var askExistingFile: (([String], String) async -> ExistingFile)?

    /// The names the files `names` get in the folder `sub`: their own, or, when some are taken, what the user answers
    /// (the same names to replace the files, new ones to keep both); nil = canceled.
    func exportNames(_ names: [String], to sub: DriveFolder.Sub) async -> [String]? {
        guard let dir = drive.folder(sub) else { return names }   // the copy reports the missing folder
        let taken = names.filter { DriveFolder.exists(dir.appendingPathComponent($0)) }
        guard !taken.isEmpty else { return names }
        switch await askExistingFile?(taken, sub.rawValue) ?? .keepBoth {
        case .cancel: return nil
        case .replace: return names
        case .keepBoth:
            var used = Set(names)
            return names.map { name in
                guard taken.contains(name) else { return name }
                let free = DriveFolder.unique(dir.appendingPathComponent(name), besides: used).lastPathComponent
                used.insert(free)
                return free
            }
        }
    }

    /// File ▸ Open Project: a 3MF from the folder (or anywhere), as a new project.
    func openProject(_ url: URL) async {
        do {
            let local = try await drive.importToWorkingCopy(url)
            // T29 (c), 2.5.1 Plater::load_project: the core asks the save question (close_with_confirm, Yes saves through
            // `save_project`), then the load behaviour (`project_drop` with always_ask), then resets; a Cancel in either
            // keeps the open project (`canceled`), so nothing clears it before.
            // T21: `recent` = the document the user opened (one in the app folder), else the kept copy in Models a later
            // open can still read (an outside file's access ends with the picker).
            var args: [String: Any] = ["paths": [local.path], "new_project": true]
            if let root = drive.appFolder?.path, url.path.hasPrefix(root + "/") { args["recent"] = url.path }
            else { args["recent"] = (drive.importedDocument(local.path) ?? url).path }
            if let r = await run(Cmd.projectLoad, args, busy: true) {
                applyLoadReply(r)
                if !JSON.bool(r, "canceled") {
                    openDocument = projectDocument(url)
                    // Plater::load_project ends with switch_to_object_if_has_object_configs.
                    if objects.contains(where: { $0.settings > 0 || $0.parts.contains { $0.settings > 0 } }) { objectsRequest.send() }
                }
            }
            await refreshRecent()
        } catch { report(error) }
    }

    /// `url` when it is a file in "Projects" itself: the document Save writes.
    private func projectDocument(_ url: URL) -> URL? {
        guard let dir = drive.folder(.projects), url.pathExtension.lowercased() == "3mf",
              url.deletingLastPathComponent().resolvingSymlinksInPath().path == dir.resolvingSymlinksInPath().path else { return nil }
        return dir.appendingPathComponent(url.lastPathComponent)
    }

    /// A `project.load` reply: `canceled` changes nothing; `select_tab: "prepare"` (after an answered `project_drop`)
    /// switches to Prepare (T29 (c)).
    func applyLoadReply(_ r: [String: Any]) {
        lastLoadReply = r
        if JSON.bool(r, "canceled") { return }
        applyProject(r)
        projectInfoEpoch &+= 1
        if JSON.string(r, "select_tab") == "prepare" { tabRequest.send(.prepare) }
    }
    /// The last project.load reply of Open Project or a drop (the flow checks `canceled` / `select_tab`).
    var lastLoadReply: [String: Any]?

    func openRecent(_ name: String) async {
        guard let url = drive.folder(.projects)?.appendingPathComponent(name) else { return }
        await openProject(url)
    }

    /// Called at launch (through refreshPresets), after every printer preset select, save or
    /// connection change, and on `presets` events: the list follows the selected printer.
    func refreshPhysicalPrinters() async {
        if let r = try? await engine.call(Cmd.printersPhysical) { physicalPrinters = r["printers"] as? [[String: Any]] ?? [] }
        if hostTypes.isEmpty, let r = try? await engine.call(Cmd.printhostTypes) { hostTypes = r["types"] as? [[String: Any]] ?? [] }
    }

    // MARK: Startup

    /// The system's light or dark appearance. The core draws the 3D view and its own pages in it (upstream's
    /// dark_color_mode); before `start()` has the core up, it is only noted and start() sends it.
    private(set) var dark: Bool?
    private var coreUp = false

    func setAppearance(dark: Bool) {
        guard dark != self.dark else { return }
        self.dark = dark
        if coreUp { sendAppearance() }
    }

    private func sendAppearance() {
        guard let dark else { return }
        Task { _ = try? await engine.call(Cmd.appAppearance, ["dark": dark]) }
    }

    func start() async {
        #if DEBUG
        // Scripted flows on the real core: the mock cloud's endpoints before anything else, local only.
        if ScriptedFlow.isRequested, !engine.isMock, let mock = ScriptedFlow.mockCloud {
            _ = try? await engine.call(Cmd.cloudSetEndpoints, ["api": mock, "auth": mock, "cloud": mock, "local_only": true])
        }
        #endif
        var firstRun = false
        do {
            let info = try await engine.call(Cmd.coreInfo)
            coreUp = true
            sendAppearance()
            coreVersion = JSON.string(info, "version")
            coreBuildTime = JSON.string(info, "build_time")
            firstRun = JSON.bool(info, "first_run")
            let err = JSON.string(info, "error")
            if !err.isEmpty { report(EngineError(kind: "Preset load", message: err, command: Cmd.coreInfo)) }
        } catch { log("core.info: \(error.localizedDescription)") }
        await refreshPresets()
        if let p = try? await engine.call(Cmd.projectState) { applyProject(p) }
        // The project of the last session (not during scripted flows: their data is a test's).
        if !ScriptedFlow.isRequested { await restoreLastSession(closedInBackground: closedInBackground) }
        // T43: 2.5.1 GUI_App.cpp 1145 checks legacy user filament presets once at startup (silent when none). Not during scripted flows: t43-migrate calls it itself.
        if !ScriptedFlow.isRequested { Task { await migrateLegacyPresets(byUser: false) } }
        if firstRun, !engine.isMock, !ScriptedFlow.isRequested { help.firstStart.send() }
        Task { await mirror.reconcile() }   // a full reconcile at launch
        await cloud.refresh()
        await refreshViewOptions()
        await refreshRecent()
        await loadModelWildcards()
        await loadShortcutTable()
        design.app = self
        plugins.app = self
        await plugins.loadPages()
        await design.start()
        await refreshPrintActions()
    }

    private var listsRefresh: Task<Void, Never>?
    private var listsDirty = false

    /// Re-reads the printer, process and filament lists after the core changed presets on its own.
    /// Coalesced (a pull sends several events) and never re-entered: changes during a refresh
    /// run it once more.
    func schedulePresetLists() {
        if listsRefresh != nil { listsDirty = true; return }
        listsRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(150))
            guard let self else { return }
            repeat {
                self.listsDirty = false
                await self.refreshPresetLists()
            } while self.listsDirty
            self.listsRefresh = nil
        }
    }

    private func refreshPresetLists() async {
        scheduleCombos()
        if let r = try? await engine.call(Cmd.presetsList, ["type": "printer"]) { printerList = Self.items(r) }
        if let r = try? await engine.call(Cmd.presetsList, ["type": "print"]) { printList = Self.items(r) }
        if let r = try? await engine.call(Cmd.presetsList, ["type": "filament"]) { filamentList = Self.items(r) }
    }

    private var combosRefresh: Task<Void, Never>?
    private var combosDirty = false

    /// Re-reads the sidebar combos (presets.combo) after the presets, the filament slots or the Preferences rows that
    /// group them changed. Coalesced like schedulePresetLists.
    func scheduleCombos() {
        guard !engine.isMock else { return }
        if combosRefresh != nil { combosDirty = true; return }
        combosRefresh = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self else { return }
            repeat {
                self.combosDirty = false
                await self.refreshCombos()
            } while self.combosDirty
            self.combosRefresh = nil
        }
    }

    func refreshCombos() async {
        var out: [String: PresetCombo] = [:]
        var calls: [(String, [String: Any])] = [("printer", ["type": "printer"]), ("print", ["type": "print"])]
        for f in filaments where !f.mixed { calls.append(("filament:\(f.id)", ["type": "filament", "slot": f.id])) }
        for (key, args) in calls {
            guard let r = try? await engine.call(Cmd.presetsCombo, args) else { continue }
            let c = PresetCombo(JSON.dict(r, "result").isEmpty ? r : JSON.dict(r, "result"))
            if !c.groups.isEmpty { out[key] = c }
        }
        if out != presetCombos { presetCombos = out }
    }

    func refreshPresets() async {
        do {
            applyPresets(try await engine.call(Cmd.presetsState))
            printerList = Self.items(try await engine.call(Cmd.presetsList, ["type": "printer"]))
            printList = Self.items(try await engine.call(Cmd.presetsList, ["type": "print"]))
            filamentList = Self.items(try await engine.call(Cmd.presetsList, ["type": "filament"]))
        } catch { report(error) }
        await refreshPhysicalPrinters()
    }

    /// After the selected printer preset changed under the app (printhost.ok can save the
    /// connection as a new user preset and select it): presets, connection, printer settings.
    func printerPresetChanged() async {
        await refreshPresets()
        if settings.states[.printer] != nil { await settings.load(.printer) }
    }

    private static func items(_ r: [String: Any]) -> [PresetItem] {
        JSON.list(r).filter { JSON.bool($0, "visible", true) }.map {
            PresetItem(name: JSON.string($0, "name"), label: PresetItem.desktopLabel(JSON.string($0, "label", JSON.string($0, "name"))),
                       color: $0["color"] as? String, selected: JSON.bool($0, "selected"), compatible: JSON.bool($0, "compatible", true))
        }
    }

    // MARK: Actions (every engine error ends in an alert, never a crash)

    func run(_ command: String, _ args: [String: Any] = [:], busy showBusy: Bool = false) async -> [String: Any]? {
        if showBusy { busy = true }
        defer { if showBusy { busy = false } }
        do {
            let asked = slicesEnded
            let r = try await engine.call(command, args)
            if r["objects"] != nil { await applyProjectReply(r, asked: asked) }
            if r["printer"] != nil && r["filaments"] != nil { applyPresets(r) }
            // T38: the filament commands (merge, delete, decompose, mixed.*) reply {presets, project}.
            if let p = r["presets"] as? [String: Any], p["printer"] != nil, p["filaments"] != nil { applyPresets(p) }
            if let p = r["project"] as? [String: Any], p["objects"] != nil { await applyProjectReply(p, asked: asked) }
            if let p = r["filaments_state"] as? [String: Any], p["edit_button"] != nil {
                let a = FilamentArea(p)
                if a != filamentArea { filamentArea = a }
            }
            if command == Cmd.projectUndo || command == Cmd.projectRedo { undoRevision &+= 1 }
            return r
        } catch {
            report(error)
            return nil
        }
    }

    func act(_ command: String, _ args: [String: Any] = [:]) { Task { _ = await run(command, args) } }

    /// Selects a preset. When the current one of that kind has unsaved changes, asks first
    /// (Save as… / Discard / Cancel), as the desktop's unsaved-changes dialog does.
    /// With unsaved edits the core asks first (Tab::may_discard_current_dirty_preset), with the
    /// changes and their old and new values: the app's UnsavedChangesView answers it.
    /// `tab`: the settings Tab's combo (T29 (d): the core sends `shared_profiles` only for the sidebar's printer combo).
    func selectPreset(type: String, name: String, slot: Int? = nil, force: Bool = false, tab: Bool = false) {
        Task { await switchPreset(type: type, name: name, slot: slot, tab: tab) }
    }

    /// The switch itself (no unsaved-changes question): select, then refresh presets, the
    /// connection list and that kind's settings.
    func switchPreset(type: String, name: String, slot: Int? = nil, tab: Bool = false) async {
        var a: [String: Any] = ["type": type, "name": name]
        if let slot { a["slot"] = slot }
        if tab { a["tab"] = true }
        let r = await run(Cmd.presetsSelect, a)
        if r != nil && !JSON.bool(r, "canceled") { invalidateSlices("the \(type) preset changed") }
        if JSON.bool(r, "canceled") {
            // The core kept the old preset (an unsaved-changes question it could not ask).
            report(EngineError(kind: "Presets", message: "\(name) was not selected: another preset has unsaved changes. Save or discard them first.",
                               command: Cmd.presetsSelect))
        }
        await refreshPresets()
        if let kind = SettingsStore.Kind(rawValue: type), settings.states[kind] != nil { await settings.load(kind) }
    }

    /// The answer to the unsaved-changes question.
    func resolveUnsaved(_ p: PendingSwitch, discard: Bool) {
        unsavedSwitch = nil
        guard discard else { return }
        Task {
            await settings.discard(p.kind)
            selectPreset(type: p.kind.rawValue, name: p.name, slot: p.slot, force: true)
        }
    }

    // MARK: Printer selection (staged in the core until vendors.apply)

    /// Toggles sent to vendors.set_enabled and not applied yet: vendor|model|nozzle → the state before.
    private var stagedVendors: [String: (vendor: String, model: String, nozzle: String, was: Bool)] = [:]

    func setVendorModel(vendor: String, model: String, nozzle: String, on: Bool) async -> [String: Any]? {
        let k = "\(vendor)|\(model)|\(nozzle)"
        if let s = stagedVendors[k] { if s.was == on { stagedVendors[k] = nil } }   // back where it was
        else { stagedVendors[k] = (vendor, model, nozzle, !on) }
        return await run(Cmd.vendorsSetEnabled, ["vendor": vendor, "model": model, "nozzle": nozzle, "enabled": on])
    }

    /// Printer selection's Cancel: every staged toggle back to its state before.
    func cancelVendorChanges() async {
        for s in stagedVendors.values {
            _ = try? await engine.call(Cmd.vendorsSetEnabled, ["vendor": s.vendor, "model": s.model, "nozzle": s.nozzle, "enabled": s.was])
        }
        stagedVendors = [:]
    }

    func vendorChangesApplied() { stagedVendors = [:] }

    /// The sidebar's plate type: the project's curr_bed_type through the core's setter (the reply
    /// is presets.state, so the picker shows what the core holds).
    func setPlateType(_ name: String) { act(Cmd.projectSetBedType, ["bed_type": name]) }

    /// The end of an object drag: run the commit the core returned (selection.translate {delta}).
    /// A drag the gizmo applied itself (`{gizmo}`: the cut plane, text, SVG, brim ears) or a connector
    /// move (its commit replies with gizmo.cut_info): the gizmo's panel reads its state again.
    func commitDrag(_ r: [String: Any]) {
        let c = JSON.dict(r, "commit"), cmd = JSON.string(c, "command")
        let gizmo = JSON.string(r, "gizmo")
        if gizmo == "cut" || (cmd.isEmpty && !gizmo.isEmpty) {
            Task {
                if !cmd.isEmpty { _ = await run(cmd, JSON.dict(c, "args")) }
                gizmoRevision &+= 1
            }
            return
        }
        guard !cmd.isEmpty else { return }
        act(cmd, JSON.dict(c, "args"))
    }

    /// File ▸ New Project. The window asked about the project itself, so the core skips its own question; with
    /// `checkPresets` (T23, Plater::new_project) the core still asks `unsaved_presets` about modified presets (Transfer
    /// keeps them in the new project, Discard drops them, Save saves them; no Save when `saved`: the project question
    /// just saved the project). The presets and open settings are re-read after, since the answer may change them.
    /// T40 `askProject` (File ▸ New Project): the core asks the project question itself (2.5.1 close_with_confirm, with
    /// "Remember my choice." and the remembered `save_project_choise`), then the modified presets; its Yes saves through
    /// the `save_project` question (answerSaveProject).
    func newProject(checkPresets: Bool = false, saved: Bool = false, askProject: Bool = false) {
        var a: [String: Any] = askProject ? [:] : ["skip_confirm": true]
        if checkPresets && !askProject { a["check_presets"] = true; a["saved"] = saved }
        Task {
            let r = await run(Cmd.projectNew, a)
            // Plater::new_project: a Cancel changes nothing, a new project shows Prepare
            if let r, !JSON.bool(r, "canceled") {
                projectInfoEpoch &+= 1
                if askProject { tabRequest.send(.prepare) }
            }
            lastNewProject = r
            guard checkPresets || askProject else { return }
            await refreshPresets()
            for kind in settings.states.keys { await settings.load(kind) }
        }
    }
    /// The last New Project reply (the flow checks `canceled`).
    var lastNewProject: [String: Any]?
    func arrange() { Task { _ = await run(Cmd.arrange, [:], busy: true) } }
    func orient() { Task { _ = await run(Cmd.orient, [:], busy: true) } }
    func undo() { act(Cmd.projectUndo) }
    func redo() { act(Cmd.projectRedo) }
    func selectAll(allPlates: Bool = false) { act(Cmd.selectionAll, ["all_plates": allPlates]) }

    // MARK: Clipboard (Edit ▸ Cut / Copy / Paste: the core's own clipboard)

    /// The core's clipboard has objects (set by a cut or copy in this app run).
    @Published private(set) var canPaste = false

    func clipboard(_ cmd: String) {
        Task {
            if await run(cmd) != nil, cmd != Cmd.clipboardPaste { canPaste = true }
        }
    }

    /// T26: a key the focused object list takes first (list.key {key, mods, char, visible}; wx key code and wxMOD_*).
    /// Applies the action's project.state; nil when the core is the mock or the call failed (the canvas keys run then).
    func listKey(key: Int, mods: Int, char: Bool, visible: [[String: Any]]) async -> [String: Any]? {
        guard !engine.isMock else { return nil }
        listKeysSent &+= 1
        let asked = slicesEnded
        guard let r = await run(Cmd.listKey, ["key": key, "mods": mods, "char": char, "visible": visible]) else { return nil }
        let action = JSON.string(r, "action")
        if let st = r["result"] as? [String: Any] {
            if st["objects"] != nil { await applyProjectReply(st, asked: asked) }
            if action == "undo" || action == "redo" { undoRevision &+= 1 }
        }
        if action == "copy" || action == "cut" { canPaste = true }
        // The part panel follows a single part, as after a row tap.
        let one = selectionItems.count == 1 && selectionItems[0][2] >= 0
        let part = one ? [selectionItems[0][0], selectionItems[0][2]] : []
        if part != partSelection { partSelection = part }
        lastListKey = r
        return r
    }
    /// Flow counters: list.key calls and the last reply.
    var listKeysSent = 0
    var lastListKey: [String: Any] = [:]

    /// A mock state's Fila. cell from the volume's extruder (the core sends `filament`).
    static func mockCell(_ v: [String: Any], _ objectExtruder: Int) -> FilamentCell? {
        let own = JSON.int(v, "extruder")
        switch JSON.string(v, "type", "part") {
        case "part": let e = own > 0 ? own : max(1, objectExtruder); return FilamentCell(icon: e, value: e, hasDefault: false)
        case "modifier": return FilamentCell(icon: own, value: own, hasDefault: true)
        default: return nil
        }
    }

    // MARK: Camera options (view.set / view.options)

    @Published private(set) var viewOptions: [String: Any] = [:]

    func refreshViewOptions() async {
        if let r = try? await engine.call(Cmd.viewOptions) { viewOptions = r }
    }

    private var cameraTypeCheck: Task<Void, Never>?

    /// Camera::set_type saves use_perspective_camera, and the View menu's Perspective/Orthographic marks read it
    /// (MainFrame's wxEVT_UPDATE_UI). With Auto Perspective the core switches the type on its next frame after a view
    /// key, a navigator click or a turn, so the app reads the options again just after (feature list T61).
    func cameraMayHaveChanged() {
        guard JSON.bool(viewOptions, "auto_perspective") else { return }
        cameraTypeCheck?.cancel()
        cameraTypeCheck = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            await self?.refreshViewOptions()
        }
    }

    func setViewOption(_ key: String, _ on: Bool) {
        Task {
            if let r = await run(Cmd.viewSet, ["key": key, "on": on]) { viewOptions = r }
            redraw.send()
        }
    }

    // MARK: Section view (the canvas toolbar's button and panel; section.*)

    /// GLCanvas3D's section view ratio: 0 is off; above 0 the plane cuts that far through the scene.
    @Published private(set) var sectionRatio: Double = 0
    var sectionActive: Bool { sectionRatio > 0 }

    func refreshSection() async {
        if let r = try? await engine.call(Cmd.sectionState) { sectionRatio = JSON.double(r, "ratio") }
    }

    /// The panel's slider and field (set_section_view_ratio): clamped to 0…1, shown at once and sent in order.
    func setSectionRatio(_ ratio: Double) {
        let r = min(max(ratio, 0), 1)
        guard r != sectionRatio else { return }
        sectionRatio = r
        sectionCall(Cmd.sectionSet, ["ratio": r])
    }

    /// The icon's right click (toggle_section_view) and the panel's Set viewing angle (align_section_view_to_camera).
    func toggleSection() { sectionCall(Cmd.sectionToggle) }
    func alignSection() { sectionCall(Cmd.sectionAlign) }

    private var sectionQueue: Task<Void, Never>?
    private var sectionGeneration = 0
    /// The calls go to the core one after another; only the newest one's answer is shown, so a fast
    /// slider drag doesn't step back through the earlier values as their answers arrive.
    private func sectionCall(_ cmd: String, _ args: [String: Any] = [:]) {
        let previous = sectionQueue
        sectionGeneration += 1
        let generation = sectionGeneration
        sectionQueue = Task {
            await previous?.value
            if let r = try? await engine.call(cmd, args), generation == sectionGeneration { sectionRatio = JSON.double(r, "ratio") }
            redraw.send()
        }
    }

    // MARK: Printer ▸ Printable space (BedShapeDialog)

    /// The edited printer preset's bed shape (printable_area, as BedShape reads it).
    func bedShape() async -> [String: Any]? { try? await engine.call(Cmd.printerBedShape) }

    /// BedShapeDialog's OK: printable_area through config.set (dirty marks, slices invalidated), then
    /// the printer settings reload so the page shows the change.
    @discardableResult
    func setBedShape(_ args: [String: Any]) async -> [String: Any]? {
        do {
            let r = try await engine.call(Cmd.printerBedShapeSet, args)
            invalidateSlices("the printable area changed")
            if settings.states[.printer] != nil { await settings.load(.printer) }
            return r
        } catch { report(error); return nil }
    }

    // MARK: Exports of the models (File ▸ Export)

    /// export.stl (one file, or one per object into a folder: `dir`), export.generic_3mf. The
    /// files go to the folder's Models (STL/DRC) or Projects (3MF).
    /// `selectionOnly`: the context menu's More ▸ Export as one STL / as STLs / one DRC / as DRCs
    /// (Plater::export_stl with selection_only). One selected object names the file, as on the desktop.
    @discardableResult
    func exportModels(_ cmd: String, format: String? = nil, multi: Bool = false, selectionOnly: Bool = false) async -> [URL] {
        busy = true
        defer { busy = false }
        let selected = selectionOnly && selection.count == 1 ? objects.first(where: { selection.contains($0.id) })?.name : nil
        let named = selected.map { ($0 as NSString).deletingPathExtension } ?? (projectName.isEmpty ? "Untitled" : projectName)
        let base = named.replacingOccurrences(of: "/", with: "-")
        let ext = cmd == Cmd.exportGeneric3mf ? "3mf" : (format ?? "stl")
        let sub: DriveFolder.Sub = ext == "3mf" ? .projects : .models
        do {
            try FileManager.default.createDirectory(at: drive.workingExports, withIntermediateDirectories: true)
            var locals: [URL] = []
            if multi {
                let dir = drive.workingExports.appendingPathComponent("\(base)-objects", isDirectory: true)
                try? FileManager.default.removeItem(at: dir)
                var a: [String: Any] = ["dir": dir.path]
                if let format { a["format"] = format }
                if selectionOnly { a["selection_only"] = true }
                _ = try await engine.call(cmd, a)
                locals = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            } else {
                let local = drive.workingExports.appendingPathComponent("\(base).\(ext)")
                try? FileManager.default.removeItem(at: local)
                var a: [String: Any] = ["path": local.path]
                if let format { a["format"] = format }
                if selectionOnly { a["selection_only"] = true }
                _ = try await engine.call(cmd, a)
                locals = [local]
            }
            busy = false   // the question about files of these names
            guard let names = await exportNames(locals.map(\.lastPathComponent), to: sub) else { return [] }
            busy = true
            var out: [URL] = []
            for (l, name) in zip(locals, names) { out.append(try await drive.exportFromWorkingCopy(l, to: sub, as: name)) }
            if let first = out.first { toast(out.count == 1 ? "Exported to \(drive.displayName(of: first))" : "\(out.count) files exported to Models") }
            return out
        } catch {
            report(error)
            return []
        }
    }

    /// File ▸ Export all plate sliced file: every plate in one .gcode.3mf (project.export_sliced {all}).
    @discardableResult
    func exportAllSliced() async -> URL? {
        let base = (projectName.isEmpty ? "Untitled" : projectName).replacingOccurrences(of: "/", with: "-")
        guard let name = await exportNames(["\(base).gcode.3mf"], to: .gcode)?.first else { return nil }
        busy = true
        defer { busy = false }
        do {
            try FileManager.default.createDirectory(at: drive.workingExports, withIntermediateDirectories: true)
            let local = drive.workingExports.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: local)
            _ = try await engine.call(Cmd.projectExportSliced, ["path": local.path, "all": true])
            let dest = try await drive.exportFromWorkingCopy(local, to: .gcode)
            toast("Sliced file exported to \(drive.displayName(of: dest))")
            return dest
        } catch {
            report(error)
            return nil
        }
    }
    func deselectAll() { act(Cmd.selectionSet, ["items": [Any]()]) }
    func deleteSelected() { act(Cmd.selectionDelete) }
    func deleteAll() { act(Cmd.objectsDeleteAll) }
    /// The toolbar's Add instance (Plater::increase_instances).
    func addInstance() { guard hasSelection else { return }; act(Cmd.objectsInstances, ["delta": 1]) }
    /// Arrow keys (GLCanvas3D: 10 mm, 1 mm with Shift; along the camera with ⌘, the desktop's Ctrl).
    /// The arrow keys (selection.key_move). `snapshot` false for a held key's repeats, so the whole
    /// hold is one undo step (GLCanvas3D::finish_selection_edit "Tool move"); a core without the key
    /// ignores it and makes a step per repeat.
    func moveSelection(dir: [Double], slow: Bool, camera: Bool, snapshot: Bool = true) {
        guard hasSelection else { return }
        act(Cmd.selectionKeyMove, ["dir": dir, "slow": slow, "camera": camera, "snapshot": snapshot])
    }

    /// Page Up / Down (selection.key_rotate {angle}): 45° about Z around the selection's centre.
    func rotateSelection(by angle: Double, snapshot: Bool = true) {
        guard hasSelection else { return }
        act(Cmd.selectionKeyRotate, ["angle": angle, "snapshot": snapshot])
    }

    func select(object index: Int, instance: Int = -1, add: Bool = false) {
        partSelection = []
        act(Cmd.selectionSet, ["items": [["obj": index, "inst": instance, "vol": -1]], "add": add])
    }

    /// How many copies an object has.
    func copies(of object: Int) -> Int { objects.first { $0.id == object }?.instances ?? 1 }

    /// The item a long press on the canvas selects before its menu opens, as 2.5.1's right click does (Selection::add,
    /// single, checked for already contained); nil keeps the selection. The copy under the finger, a modifier on its own,
    /// or the part under it while parts are selected.
    func pressSelection(obj: Int, inst: Int, vol: Int) -> [Int]? {
        let types = objects.first { $0.id == obj }?.parts ?? []
        let isPart = { (v: Int) in (types.first { $0.id == v }?.type ?? "part") == "part" }
        let modifier = vol >= 0 && !isPart(vol)
        let covered = selectionItems.contains { i in
            i[0] == obj && (i[1] < 0 || inst < 0 || i[1] == inst) && (i[2] == vol || i[2] < 0 && !modifier)
        }
        if covered { return nil }
        let copy = copies(of: obj) > 1 ? inst : -1
        let partMode = selectionItems.contains { $0[2] >= 0 }
        return [obj, copy, vol >= 0 && (modifier || partMode) ? vol : -1]
    }

    /// T42: File > Export > Export toolpaths as OBJ (2.5.1 Plater::export_toolpaths_to_obj: get_export_file(FT_OBJ),
    /// then GLCanvas3D::export_toolpaths_to_obj). The core writes the working copy; it goes to the Models folder.
    @discardableResult
    func exportToolpathsOBJ() async -> URL? {
        let base = (projectName.isEmpty ? "Untitled" : projectName).replacingOccurrences(of: "/", with: "-")
        guard let name = await exportNames(["\(base).obj"], to: .models)?.first else { return nil }
        busy = true
        defer { busy = false }
        let local = drive.workingExports.appendingPathComponent(name)
        do {
            try FileManager.default.createDirectory(at: drive.workingExports, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: local)
            _ = try await engine.call(Cmd.previewExportObj, ["path": local.path])
            let out = try await drive.exportFromWorkingCopy(local, to: .models)
            toast("Exported to \(drive.displayName(of: out))")
            return out
        } catch {
            report(error)
            return nil
        }
    }

    /// Copies each file into the working copy (through the iCloud folder) and imports it, one file
    /// per call so the core never needs to ask a question (commands.md).
    @discardableResult
    /// `asImport`: File ▸ Import / ⌘I only (never a drop or Open): T29 `add_file` + `recents`, so with Preferences
    /// `recent_models` the user's model file joins the recent list (2.5.1 Plater::add_file).
    /// `dropped` (T29 (c), 2.5.1 Plater::load_files on a drop): every file in one load with `dropped: true`; the first
    /// 3MF follows Preferences "Load behaviour" (`project_drop` asks Open as project / Import geometry only).
    func importFiles(_ urls: [URL], asImport: Bool = false, dropped: Bool = false) async -> Bool {
        if dropped {
            do {
                var paths: [String] = []
                for url in urls { paths.append(try await drive.importToWorkingCopy(url).path) }
                let r = try await engine.call(Cmd.projectLoad, ["paths": paths, "new_project": false, "dropped": true])
                applyLoadReply(r)
                // T51: a G-code file shows in the Preview (Plater::load_gcode's select_tab(TAB_ID_PREVIEW), `show_preview`).
                if !JSON.bool(r, "canceled"), !JSON.bool(r, "show_preview") { tabRequest.send(.prepare) }
                return true
            } catch {
                report(error)
                return false
            }
        }
        var ok = true
        for url in urls {
            do {
                let local = try await drive.importToWorkingCopy(url)
                var a: [String: Any] = ["paths": [local.path], "new_project": false]
                if asImport { a["add_file"] = true; a["recents"] = [url.path] }
                let r = try await engine.call(Cmd.projectLoad, a)
                if JSON.bool(r, "canceled") { ok = false; break }   // nothing came in (T51: a G-code file is previewed)
                applyProject(r)
            } catch {
                report(error)
                ok = false
            }
        }
        return ok
    }

    /// Slice pressed but the core's job has not started yet (no `slice_started`): a Cancel in that
    /// window is held and sent when the job starts (the core ignores a cancel for a job not yet
    /// running, so a stale cancel can't hit the next slice).
    @Published private(set) var sliceJobStarted = false
    /// T29: shows the primitive size dialog for an `object.shape_size` reply and answers its extra args (nil = Cancel);
    /// set by MainViewController.
    var shapeSizeAsk: (([String: Any]) async -> [String: Any]?)?
    private var cancelPending = false

    /// T71: the filament grouping of the current plate (nil: not a two-nozzle Bambu printer), for the Slice menu.
    @Published private(set) var filamentMap: FilamentMapState?
    /// T71: try_pop_up_before_slice, set by MainViewController: with the Custom mode the grouping dialog comes first;
    /// false: it was cancelled.
    var filamentMapAsk: ((_ all: Bool) async -> Bool)?
    private var askingFilamentMap = false

    func refreshFilamentMap() async {
        guard !engine.isMock else { return }
        let s = FilamentMapState(try? await engine.call(Cmd.filamentMapState, ["plate": currentPlate]))
        if s != filamentMap { filamentMap = s }
    }

    /// After a change of the printer, the filaments, the plate or the project: one read for a burst of changes.
    private var filamentMapRead: Task<Void, Never>?
    private func filamentMapChanged() {
        filamentMapRead?.cancel()
        filamentMapRead = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            await self?.refreshFilamentMap()
        }
    }

    /// FilamentGroupPopup: the mode of the plate, or of every plate while the button slices all.
    func setFilamentMapMode(_ mode: String, all: Bool) async {
        _ = await run(Cmd.filamentMapSet, ["plate": currentPlate, "all": all, "mode": mode])
        await refreshFilamentMap()
    }

    func slicePlate(all: Bool = false) {
        guard filamentMap != nil, let ask = filamentMapAsk else { return startSlice(all: all) }
        guard !slice.isRunning, !askingFilamentMap else { return }
        askingFilamentMap = true
        Task {
            let go = await ask(all)
            askingFilamentMap = false
            if go { startSlice(all: all) }
        }
    }

    func startSlice(all: Bool = false) {
        guard !slice.isRunning else { return }
        sliceJobStarted = false
        cancelPending = false
        slice = .running(percent: 0, text: "Slicing…")
        sliceResult = nil
        Task {
            // {plate: -1} slices every plate (Slicer.cpp). {result: false} (a slice already runs) or
            // {canceled: true} (the pre-slice check stopped it) mean no slice events follow.
            sliceStartsSent += 1
            guard let r = await run(Cmd.sliceStart, ["plate": all ? -1 : currentPlate]) else { slice = .idle; log("slice.start: no reply (error)"); return }
            log("slice.start reply: \(r)")
            if JSON.bool(r, "canceled") || (r["result"] as? NSNumber)?.boolValue == false {
                if !sliceJobStarted { slice = .idle }
                toast(JSON.bool(r, "canceled") ? "Slicing was canceled before it started." : "Slicing did not start: a slice is already running.", error: true)
            }
        }
    }

    func cancelSlice() {
        if slice.isRunning && !sliceJobStarted { cancelPending = true }
        do { _ = try engine.core.pure(Cmd.sliceCancel, args: [:]) }
        catch { act(Cmd.sliceCancel) }
    }

    /// Exports the sliced plate: the core writes into the local working copy, then the file is
    /// copied into "OrcaSlicer for iPad/G-code" with a coordinated write.
    @discardableResult
    func exportGcode() async -> URL? {
        guard plateSliced || slice == .done else {
            report(EngineError(kind: "Export", message: "Slice the plate before exporting G-code."))
            return nil
        }
        busy = true
        defer { busy = false }
        do {
            let nameResult = try await engine.call(Cmd.sliceGcodeName, ["plate": currentPlate])
            var name = JSON.string(nameResult, "result", "plate_1.gcode")
            if !name.lowercased().hasSuffix(".gcode") { name += ".gcode" }
            busy = false   // the question about a file of this name
            guard let name = await exportNames([name.replacingOccurrences(of: "/", with: "-")], to: .gcode)?.first else { return nil }
            busy = true
            let local = drive.workingExports.appendingPathComponent(name)
            try? FileManager.default.removeItem(at: local)
            let r = try await engine.call(Cmd.sliceExportGcode, ["plate": currentPlate, "path": local.path])
            let written = URL(fileURLWithPath: JSON.string(r, "result", local.path))
            let dest = try await drive.exportFromWorkingCopy(written, to: .gcode)
            lastExport = dest
            toast("G-code exported to \(drive.displayName(of: dest))")
            return dest
        } catch {
            report(error)
            return nil
        }
    }

    /// File ▸ Export plate sliced file: the plate's G-code in a .gcode.3mf (project.export_sliced).
    @discardableResult
    func exportSlicedFile() async -> URL? {
        guard plateSliced else {
            report(EngineError(kind: "Export", message: "Slice the plate before exporting it."))
            return nil
        }
        let base = (projectName.isEmpty ? "Untitled" : projectName).replacingOccurrences(of: "/", with: "-"), plate = currentPlate
        guard let name = await exportNames(["\(base)_plate_\(plate + 1).gcode.3mf"], to: .gcode)?.first else { return nil }
        busy = true
        defer { busy = false }
        do {
            let local = drive.workingExports.appendingPathComponent(name)
            try? FileManager.default.createDirectory(at: drive.workingExports, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: local)
            _ = try await engine.call(Cmd.projectExportSliced, ["path": local.path, "plate": plate])
            let dest = try await drive.exportFromWorkingCopy(local, to: .gcode)
            lastExport = dest
            toast("Sliced file exported to \(drive.displayName(of: dest))")
            return dest
        } catch {
            report(error)
            return nil
        }
    }

    /// GCodeWindow's lines: `count` lines of the G-code centred on the current move (preview.gcode_lines);
    /// empty when nothing is sliced or the core has no current move.
    func gcodeLines(count: Int) async -> [GcodeLine] {
        guard count > 0, let r = try? await engine.call(Cmd.previewGcodeLines, ["count": count]),
              let rows = r["result"] as? [[String: Any]] else { return [] }
        return rows.map { GcodeLine(id: JSON.int($0, "id"), command: JSON.string($0, "command"), parameters: JSON.string($0, "parameters"),
                                    comment: JSON.string($0, "comment"), current: JSON.bool($0, "current")) }
    }

    /// T34: preview.all_plates_stats, coalesced (slice events and project changes come in bursts).
    func scheduleAllPlatesStats() {
        allPlatesStatsTask?.cancel()
        allPlatesStatsTask = Task {
            try? await Task.sleep(for: .milliseconds(150))
            guard !Task.isCancelled else { return }
            await refreshAllPlatesStats()
        }
    }

    func refreshAllPlatesStats() async {
        guard !engine.isMock else { return }
        if let r = try? await engine.call(Cmd.previewAllPlatesStats, [:]) { allPlatesStats = AllPlatesStats(r) }
    }

    func refreshPreview() async {
        // A stale plate's old toolpaths must not come back (the core may still hold them).
        guard !stalePlates.contains(currentPlate) else { preview = PreviewInfo(); redraw.send(); return }
        if let r = try? await engine.call(Cmd.previewInfo, ["plate": currentPlate]) { applyPreview(r) }
    }

    /// The desktop's Preview tab: a plate without a valid result is sliced on entering it; a valid
    /// result is only shown.
    func showPreviewSlicingIfNeeded() {
        if hasObjects && !plateSliced && !slice.isRunning {
            log("Preview: plate \(currentPlate + 1) has no valid result, slicing")
            startSlice()   // set_current_panel's own reslice(): only the Slice button asks for the filament grouping
        } else {
            Task { await refreshPreview() }
        }
        scheduleAllPlatesStats()
    }

    func raiseTestError() async {
        do { _ = try await engine.call(Cmd.debugRaise, ["reason": "scripted flow"]) } catch { report(error) }
    }

    // MARK: Feedback

    func report(_ error: Error) {
        let e = EngineError(error)
        if e.isCanceled { return }
        var message = e.message
        if let c = e.command { message += "\n\nCommand: \(c)" }
        if let t = e.cxxType, !t.isEmpty { message += "\nType: \(t)" }
        alert = AlertInfo(title: e.kind, message: message)
    }

    func toast(_ text: String, error: Bool = false) {
        let t = Toast(text: text, isError: error)
        toasts.append(t)
        if toasts.count > 4 { toasts.removeFirst() }
        DispatchQueue.main.asyncAfter(deadline: .now() + (error ? 7 : 3.5)) { [weak self] in
            self?.toasts.removeAll { $0.id == t.id }
        }
    }

    // MARK: Events

    /// The scripted flow hands the app an event the core sends only by timing (a stale slice "done").
    func deliverForFlow(_ e: EngineEvent) { handle(e) }

    private func handle(_ e: EngineEvent) {
        if cloud.handle(e) {
            // Login, logout, bundle installs and the end of a sync pass can change the loaded presets.
            if e.kind == EventKind.cloud || e.kind == EventKind.cloudBundles
                || (e.kind == EventKind.cloudSync && JSON.string(e.data, "phase", "idle") == "idle") {
                schedulePresetLists()
            }
            return
        }
        let d = e.data
        switch e.kind {
        case EventKind.progress:
            let text = JSON.string(d, "text"), pct = JSON.int(d, "percent")
            progress = (!text.isEmpty && pct < 100) ? (text, pct) : nil
        case EventKind.textureProgress:   // T64 {percent, text} or {done: true}
            textureProgress = JSON.bool(d, "done") ? nil : (JSON.string(d, "text"), min(100, max(0, JSON.int(d, "percent"))))
        case EventKind.shortcuts: Task { await loadShortcutTable() }
        case EventKind.cadSketch, EventKind.cadChanged, EventKind.cadTool, EventKind.cadNotice, EventKind.cadToolOpen,
             EventKind.cadContext: design.event(e.kind, d)   // T72
        case EventKind.toast: toast(JSON.string(d, "text"), error: JSON.string(d, "kind") == "error")
        // The core's Return (drawn in the Assembly view) left it: the toolbar button follows (events.md assemble)
        case EventKind.assemble:
            assembleView = JSON.bool(d, "view")
            if d["explosion"] != nil { assembleExplosion = JSON.double(d, "explosion", 1) }
            redraw.send()
        case EventKind.project: applyProject(d)
        case EventKind.backupDone: backupWritten?()
        case EventKind.calibPrepare: tabRequest.send(.prepare)
        case EventKind.presets:
            applyPresets(d)
            Task { await refreshPhysicalPrinters() }   // the selected printer (or its host) may have changed
            Task { await refreshPrintActions() }       // Print ▾ follows the printer's use_3mf
            schedulePresetLists()   // a cloud pull, login or logout changes the lists without an app command
            mirror.schedule()
        case EventKind.sliceStarted:
            sliceStartedEvents += 1
            scheduleAllPlatesStats()
            slice = .running(percent: 0, text: "Slicing…")
            sliceResult = nil
            sliceJobStarted = true
            if cancelPending {
                cancelPending = false
                _ = try? engine.core.pure(Cmd.sliceCancel, args: [:])
            }
        case EventKind.slice:
            if JSON.string(d, "state") != "progress" {
                log("slice event: plate \(JSON.int(d, "plate", -1)) \(JSON.string(d, "state")) \(JSON.string(d, "text"))")
                scheduleAllPlatesStats()   // T34: the plate toolbar's stats item follows every slice
                if JSON.string(d, "state") == "done" { sliceDoneEvents += 1 }
            }
            switch JSON.string(d, "state") {
            case "progress":
                slice = .running(percent: JSON.int(d, "percent"), text: JSON.string(d, "text"))
                // This core sends no slice_started: the first progress means the job runs.
                if !sliceJobStarted {
                    sliceJobStarted = true
                    if cancelPending {
                        cancelPending = false
                        _ = try? engine.core.pure(Cmd.sliceCancel, args: [:])
                    }
                }
            case "warning": toast(JSON.string(d, "text"))
            case "done" where JSON.bool(d, "stale"):
                // The core (round5b-core): the plate changed while this slice ran, so its result is
                // already out of date and plates[].sliced stays false. Nothing is shown; Slice again.
                let stalePlate = JSON.int(d, "plate", currentPlate)
                log("slice event: plate \(stalePlate) done but stale (changed while slicing)")
                staleSlices += 1
                slicesEnded += 1
                stalePlates.insert(stalePlate)
                if plates.indices.contains(stalePlate) { plates[stalePlate].sliced = false }
                if stalePlate == currentPlate { plateSliced = false; preview = PreviewInfo(); previewKeptPlate = nil }
                slice = .idle
            case "done":
                let donePlate = JSON.int(d, "plate", currentPlate)
                sliceResult = SliceResult(time: JSON.double(d, "time"), weight: JSON.double(d, "weight"),
                                          filamentM: JSON.double(d, "filament_m"), cost: JSON.double(d, "cost"))
                slicesEnded += 1
                plateResults[donePlate] = sliceResult
                stalePlates.remove(donePlate)
                if plates.indices.contains(donePlate) { plates[donePlate].sliced = true }
                // Before .done: its observer switches to Preview, which must find the plate sliced.
                if donePlate == currentPlate { plateSliced = true; previewKeptPlate = nil }   // Slice all: each plate's own "done"
                slice = .done
                for w in (d["warnings"] as? [String]) ?? [] { toast(w) }
                // T73: conflicts and the other toolpath notices stand in the Preview until the next change
                if donePlate == currentPlate { sliceNotices = JSON.array(d, "notices").map { ValidationWarning(json: $0) } }
                Task { await refreshPreview() }
            case "error":
                slice = .error(JSON.string(d, "text"))
                toast(JSON.string(d, "text"), error: true)
            case "empty":
                slice = .empty(JSON.string(d, "text"))
                toast(JSON.string(d, "text"), error: true)
            case "canceled": slice = .canceled
            default: break
            }
        case EventKind.sliceFinished:
            if JSON.bool(d, "error") && !JSON.bool(d, "canceled") {
                // The job stopped outside the per-plate errors (no "error" slice event came first).
                let why = JSON.string(d, "message", "Slicing stopped with an unexpected error.")
                if slice.isRunning || slice == .idle { slice = .error(why) }
                toast(why, error: true)
            } else if slice.isRunning { slice = JSON.bool(d, "canceled") ? .canceled : .idle }
        case EventKind.preview: applyPreview(d)
        case EventKind.redraw: redraw.send()
        case EventKind.benchmark, EventKind.networkTest, EventKind.restartApp, EventKind.tipAction: help.event(e.kind, d)
        case EventKind.printhostTest: hostTest = d
        case EventKind.filamentSync: filamentSync.answered(d, self)
        case EventKind.printhostSend: sendPrepared = d
        case EventKind.printhostCreds: hostCredsAnswered(d)
        case EventKind.printhostBrowse: hostBrowse = d
        case EventKind.physicalPrinter: hostDialog = d   // the dialog's state after the core changed it (a cloud host's sign-in)
        case EventKind.uploadQueue:
            uploads = d["jobs"] as? [[String: Any]] ?? []
            // The job the event is about (`id`), else the last one: {file, state: queued|progress|completed|error|cancelled}.
            let job = uploads.first { JSON.int($0, "id", -1) == JSON.int(d, "id", -2) } ?? uploads.last
            if let last = job, JSON.string(last, "state") == "completed", d["id"] != nil || uploads.count == 1,
               announcedUploads.insert("\(JSON.int(last, "id", -1))|\(JSON.string(last, "file"))").inserted {
                toast("Uploaded \(JSON.string(last, "file"))")
            }
            // 2.5.1 PrintHostQueueDialog::on_error pops an ErrorDialog once, on the job's error transition: the core
            // sends `error_dialog` only on that event (T20).
            if let pop = d["error_dialog"] as? [String: Any] {
                uploadErrorDialogs += 1
                alert = AlertInfo(title: JSON.string(pop, "title"), message: Self.errorDialogText(pop))
            }
        case EventKind.wipeTowerRelocated:
            // 2.5.0: a saved tower position no longer fitted (or it overlaps objects).
            let fallback = JSON.bool(d, "overlaps_objects") ? "The wipe tower overlaps objects on this plate." : "The wipe tower was moved to fit on the plate."
            toast(JSON.string(d, "message", fallback), error: JSON.bool(d, "overlaps_objects"))
        case EventKind.speedDialRun, EventKind.jumpToOption:
            speedDialRequest.send((e.kind, d))
        case EventKind.pluginWindow, EventKind.pluginDock, EventKind.pluginProgress, EventKind.pluginNotification, EventKind.pluginPages,
             EventKind.pluginPage, EventKind.pluginPageSelect, EventKind.openWebDialog, EventKind.webdialogRun:
            plugins.event(e.kind, d)   // T78
        case EventKind.modeChanged:
            settings.coreModeChanged(JSON.string(d, "mode"))
        case EventKind.sharedProfiles:
            sharedProfiles = SharedProfilesNotice(text: JSON.string(d, "text", "Shared profiles may be available for this printer."),
                                                  hypertext: JSON.string(d, "hypertext", "Browse shared profiles"),
                                                  dontShow: JSON.string(d, "dont_show", "Don't show again"),
                                                  url: JSON.string(d, "url"), printer: JSON.string(d, "printer"))
        case EventKind.devicePage: devicePageScript.send(JSON.string(d, "script"))
        case EventKind.deviceStatus: deviceStatus = d
        case EventKind.printerURL: Task { await refreshPrintActions() }
        case EventKind.selectTab:
            switch JSON.string(d, "tab") {
            case "prepare": tabRequest.send(.prepare)
            case "preview": tabRequest.send(.preview)
            case "device", "monitor": tabRequest.send(.device)
            default: break
            }
        case EventKind.error:
            toast("\(JSON.string(d, "kind")): \(JSON.string(d, "message"))", error: true)
        case EventKind.ask:
            showAsk(d)
        default: break
        }
    }

    /// The core's questions that wait for an answer (ask {wait: true}), oldest first. The window
    /// shows the first (CoreQuestions.swift) and answers it with answerQuestion.
    @Published private(set) var questions: [[String: Any]] = []

    /// T40: the core saves the project inside another command (close_with_confirm's Yes, the Troubleshoot Center). It has
    /// written the 3MF at `path`; as File ▸ Save Project, that goes to "OrcaSlicer for iPad/Projects" (asking about another
    /// file of its name), and only then does the core take the project as saved. An empty answer: it was not saved.
    private func answerSaveProject(_ id: Int, _ path: String) {
        Task {
            do {
                _ = try drive.chosenFolder(.projects)
                guard let file = await projectFile(projectName) else { return answerQuestion(id, [:]) }
                let dest = try await drive.exportFromWorkingCopy(URL(fileURLWithPath: path), to: .projects, as: file)
                openDocument = dest
                lastCoreSavedProject = dest
                answerQuestion(id, ["saved": true, "name": file, "recent": dest.path])
                toast("Project saved to \(drive.displayName(of: dest))")
                await refreshRecent()
            } catch {
                report(error)
                answerQuestion(id, [:])
            }
        }
    }
    /// The last project the core saved through `save_project` (the flow checks it).
    private(set) var lastCoreSavedProject: URL?

    #if DEBUG
    var lastAnswer: (id: Int, answer: [String: Any])?   // flow tests
    #endif
    func answerQuestion(_ id: Int, _ answer: [String: Any]) {
        #if DEBUG
        lastAnswer = (id, answer)
        #endif
        _ = (engine.core as AnyObject).answerQuestion?(id, answer: answer)
        questions.removeAll { JSON.int($0, "id", -1) == id }
    }

    /// A question the core asked. With wait: every kind goes to the queue and is shown (round 5b,
    /// Done 10: none is answered behind the user's back; kinds without a dialog yet say so and
    /// answer the default). Without wait (already answered): only a notice is shown, a message
    /// whose only button is OK (load errors, info notices).
    private func showAsk(_ d: [String: Any]) {
        let kind = JSON.string(d, "kind")
        log("ask \(kind) id \(JSON.int(d, "id", -1)) wait \(JSON.bool(d, "wait"))")
        if kind == "save_project" && JSON.bool(d, "wait") { return answerSaveProject(JSON.int(d, "id"), JSON.string(d, "path")) }
        if JSON.bool(d, "wait") {
            questions.append(d)
            questions.sort { JSON.int($0, "id") < JSON.int($1, "id") }
            return
        }
        guard kind == "message" else { return }
        let buttons = JSON.array(d, "buttons").map { JSON.string($0, "label") }
        guard buttons.count <= 1 else { return }
        let caption = JSON.string(d, "caption")
        alert = AlertInfo(title: caption.isEmpty ? (JSON.string(d, "icon") == "error" ? "Error" : "OrcaSlicer") : caption,
                          message: JSON.string(d, "message"))
    }

    private func applyPresets(_ d: [String: Any]) {
        scheduleCombos()
        schedulePlateCheck()
        filamentMapChanged()
        func item(_ p: [String: Any]) -> PresetItem? {
            let n = JSON.string(p, "name")
            return n.isEmpty ? nil : PresetItem(name: n, label: PresetItem.desktopLabel(JSON.string(p, "label", n)), color: p["color"] as? String,
                                                selected: true, compatible: JSON.bool(p, "compatible", true))
        }
        printer = item(JSON.dict(d, "printer"))
        printerIsUser = JSON.bool(JSON.dict(d, "printer"), "user")
        let nz = JSON.dict(JSON.dict(d, "printer"), "nozzle")
        let box = NozzleBox(shown: JSON.bool(nz, "shown"), title: JSON.string(nz, "title", "Variant"),
                            choices: (nz["choices"] as? [Any] ?? []).map { "\($0)" }, selected: JSON.int(nz, "selected", -1),
                            type: JSON.string(nz, "type"))
        var box2 = box
        if let dual = nz["dual"] as? [String: Any] {
            box2.left = (dual["left"] as? [String: Any]).map(NozzleCard.init)
            box2.right = (dual["right"] as? [String: Any]).map(NozzleCard.init)
        }
        if let card = nz["card"] as? [String: Any] {
            box2.cardShown = JSON.bool(card, "shown"); box2.cardTitle = JSON.string(card, "title", "Nozzle")
            box2.cardCount = JSON.int(JSON.dict(card, "nozzle_count"), "count", -1)
            box2.rows = JSON.array(card, "rows").map { NozzleRow(prefix: JSON.string($0, "prefix"), diameter: $0["diameter"].map { "\($0)" } ?? "",
                                                               flow: NozzleFlow(JSON.dict($0, "flow"))) }
        }
        if box2 != nozzle { nozzle = box2 }
        printPreset = item(JSON.dict(d, "print"))
        let filamentCount0 = filaments.count, colours0 = filaments.map(\.color)
        filamentSync.available = JSON.bool(d, "filament_sync")
        filaments = JSON.array(d, "filaments").enumerated().map { i, f in
            FilamentSlot(id: i, name: JSON.string(f, "name"), color: JSON.string(f, "color", "#FFFFFF"), type: JSON.string(f, "type"),
                         mixed: JSON.bool(f, "mixed"), synced: f["synced"] as? String,
                         colors: f["colors"] as? [String] ?? [], gradient: JSON.bool(f, "gradient"))
        }
        if filaments.map(\.color) != colours0 { redraw.send() }   // the idle 3D view shows the objects in the new colours
        if let fa = d["filament_area"] as? [String: Any] {
            let a = FilamentArea(fa)
            if a != filamentArea { filamentArea = a }
        }
        // T26: a filament more or less (Sidebar::on_filaments_change → ObjectList::update_objects_list_filament_column):
        // the project state brings the Fila. column's flag and the rows' remapped cells; the presets event alone does not.
        if filamentCount0 > 0, filaments.count != filamentCount0 { Task { _ = await run(Cmd.projectState) } }
        // A preset the core picked itself (a printer change brings a compatible process and filament):
        // an open settings panel reloads, as the desktop's tabs follow their combos.
        let names: [SettingsStore.Kind: String] = [.printer: printer?.name ?? "", .print: printPreset?.name ?? "",
                                                   .filament: filaments.first?.name ?? ""]
        let changed = names.filter { k, n in !n.isEmpty && lastPresetNames[k] != nil && lastPresetNames[k] != n }.map(\.key)
        lastPresetNames = names
        if settingsChange != nil, !changed.isEmpty {   // (settingsChange: the settings store exists)
            Task {
                for k in changed where settings.states[k] != nil {
                    log("settings: the \(k.rawValue) preset changed to \(names[k] ?? ""), reloading")
                    await settings.load(k)
                }
            }
        }
        // The project's plate type and the printer's choices (core item B).
        let pr = JSON.dict(d, "printer")
        let bt = JSON.string(pr, "bed_type")
        if !bt.isEmpty { plateType = bt }
        plateTypes = JSON.array(pr, "bed_types").map { (JSON.string($0, "name"), JSON.string($0, "label", JSON.string($0, "name"))) }
        plateTypeEnabled = JSON.bool(pr, "bed_type_enabled", true)
    }

    /// The current plate's Print::validate (project.state.validation): the desktop's red validate notification
    /// (error, with the object it names) and its yellow warnings, shown over the canvas.
    @Published private(set) var validationError = ""
    @Published private(set) var validationObject = -1
    @Published private(set) var validationInstance = -1   // r6-core 3dab316: the clashing instance a by-object collision names
    @Published private(set) var validationOptKey = ""
    /// One yellow validate warning (project.state.validation.warning_items, r6-core 608eaae): its text, the setting it
    /// names ("" when none) and the object / instance it names (-1 when none).
    /// T73: `link` is the notice's own link instead ("flushing", "regroup" or a web address), `linkText` its words; `error`
    /// draws it as an error.
    struct ValidationWarning: Equatable {
        var text: String; var optKey = ""; var object = -1; var instance = -1
        var link = "", linkText = "", error = false

        init(text: String) { self.text = text }
        init(json: [String: Any]) {
            text = JSON.string(json, "text"); optKey = JSON.string(json, "opt_key")
            object = JSON.int(json, "object", -1); instance = JSON.int(json, "instance", -1)
            link = JSON.string(json, "link"); linkText = JSON.string(json, "link_text"); error = JSON.bool(json, "error")
        }
    }
    /// T73: what the current plate's toolpaths raise (the slice event's `notices`, project.state.slice_notices): paths too high
    /// or off the plate, conflicts, a nozzle's reach, filaments the plate cannot take. Shown in the Preview.
    @Published private(set) var sliceNotices: [ValidationWarning] = []
    @Published private(set) var validationWarnings: [ValidationWarning] = []

    /// The desktop's hyperlink under a validate notification ("Jump to [object] (opt_key)", push_validate_error_notification
    /// and 2.5.1 process_validation_warning), shown when it names an object or a setting; "" otherwise.
    func jumpLink(_ w: ValidationWarning) -> String { w.link.isEmpty ? jumpLink(object: w.object, optKey: w.optKey) : w.linkText }
    func jumpLink(object o: Int, optKey k: String) -> String {
        let name = objects.indices.contains(o) ? objects[o].name : ""
        guard !name.isEmpty || !k.isEmpty else { return "" }
        return "Jump to" + (name.isEmpty ? "" : " [\(name)]") + (k.isEmpty ? "" : " (\(k))")
    }
    /// T71: a nozzle cannot reach an object with the filament assigned to it: the link opens the grouping dialog.
    @Published private(set) var validationErrorLink = ""   // "regroup" or "plugins:<kind>" (T78)
    private(set) var validationErrorLinkText = ""
    var validationRegroup: Bool { validationErrorLink == "regroup" }
    var validationLink: String { validationRegroup ? "Click here to regroup" : !validationErrorLink.isEmpty ? validationErrorLinkText : jumpLink(object: validationObject, optKey: validationOptKey) }

    private func applyProject(_ d: [String: Any]) {
        filamentMapChanged()
        // T32, Plater::load_gcode: a G-code file's result is the file itself (plate 1 sliced), never a slice an earlier
        // edit made stale; the core asks for the Preview with `show_preview`.
        let gcodeFile = JSON.bool(d, "only_gcode")
        if onlyGcode != gcodeFile { onlyGcode = gcodeFile }
        if gcodeFile { stalePlates.removeAll() }
        if JSON.bool(d, "show_preview") { tabRequest.send(.preview) }
        if d["slice_notices"] != nil {
            let n = JSON.array(d, "slice_notices").map { ValidationWarning(json: $0) }
            if n != sliceNotices { sliceNotices = n }
        }
        if let v = d["validation"] as? [String: Any] {
            let e = JSON.string(v, "error"), o = JSON.int(v, "object", -1)
            let i = JSON.int(v, "instance", -1), k = JSON.string(v, "opt_key")
            if i != validationInstance { validationInstance = i }
            if k != validationOptKey { validationOptKey = k }
            let items = JSON.array(v, "warning_items")   // the same warnings in the same order, with what they name
            let w = items.isEmpty
                ? (v["warnings"] as? [String] ?? []).filter { !$0.isEmpty }.map { ValidationWarning(text: $0) }
                : items.map { ValidationWarning(json: $0) }.filter { !$0.text.isEmpty }
            if e != validationError { validationError = e }
            validationErrorLinkText = JSON.string(v, "link_text")
            let link = JSON.string(v, "link")
            if link != validationErrorLink { validationErrorLink = link }
            if o != validationObject { validationObject = o }
            if w != validationWarnings { validationWarnings = w }
        }
        let plateTotal = JSON.array(d, "plates").count
        objects = JSON.array(d, "objects").enumerated().map { i, o in
            let inst = JSON.array(o, "instances").first
            let insts = JSON.array(o, "instances")
            let plate = JSON.int(inst, "plate", 0)
            let warn = JSON.dict(o, "warning")
            var item = ObjectItem(id: i, name: JSON.string(o, "name"), size: JSON.doubles(o, "size"),
                              facets: JSON.int(o, "facets"), outside: JSON.bool(inst, "outside"),
                              printable: JSON.bool(o, "printable", true),   // round5b-core: any instance printable, as the desktop's list
                              plate: JSON.int(inst, "plate", 0), instances: max(1, insts.count),
                              parts: JSON.array(o, "volumes").enumerated().map { vi, v in
                                  let w = JSON.dict(v, "warning")
                                  return PartItem(id: vi, name: JSON.string(v, "name"), type: JSON.string(v, "type", "part"),
                                                  extruder: JSON.int(v, "extruder"), settings: JSON.int(v, "settings"),
                                                  text: JSON.bool(v, "text"), svg: JSON.bool(v, "svg"),
                                                  warningIcon: JSON.string(w, "icon"), warningTip: JSON.string(w, "tooltip"),
                                                  filamentCell: v.keys.contains("filament") ? FilamentCell(v["filament"]) : Self.mockCell(v, JSON.int(o, "extruder", 1)))
                              },
                              extruder: JSON.int(o, "extruder", 1), settings: JSON.int(o, "settings"),
                              ranges: JSON.array(o, "layer_ranges").map {
                                  RangeItem(min: JSON.double($0, "min", 0), max: JSON.double($0, "max", 0),
                                            extruder: JSON.int($0, "extruder"), settings: JSON.int($0, "override_count"),
                                            filamentCell: $0.keys.contains("filament") ? FilamentCell($0["filament"])
                                                : FilamentCell(icon: JSON.int($0, "extruder"), value: JSON.int($0, "extruder"), hasDefault: true),
                                            addEnabled: $0["add_enabled"] as? Bool ?? true, addTooltip: JSON.string($0, "add_tooltip"))
                              })
            // T37: a core without objects[].group groups by the first instance's plate (Outside off every plate).
            item.group = o["group"] != nil ? JSON.int(o, "group", -1) : (plate >= 0 && plate < plateTotal ? plate : -1)
            item.instanceNames = insts.enumerated().map { k, x in JSON.string(x, "name", "Instance \(k + 1)") }
            item.instancePrintable = insts.map { JSON.bool($0, "printable", true) }
            item.warningIcon = JSON.string(warn, "icon")
            item.warningTip = JSON.string(warn, "tooltip")
            item.variableHeight = JSON.bool(o, "variable_layer_height")
            item.supportPainted = JSON.bool(o, "supports_painted")
            item.colorPainted = JSON.bool(o, "mm_painted")
            item.sinking = JSON.bool(o, "sinking")
            item.cutConnectorsLabel = JSON.array(o, "info_items").first { JSON.string($0, "type") == "cut_connectors" }
                .map { JSON.string($0, "label", "Cut connectors") } ?? ""
            let e = max(1, JSON.int(o, "extruder", 1))
            item.filamentCell = o.keys.contains("filament") ? FilamentCell(o["filament"]) : FilamentCell(icon: e, value: e, hasDefault: false)
            return item
        }
        selection = Set(JSON.array(d, "selection").map { JSON.int($0, "obj", -1) }.filter { $0 >= 0 })
        let items = JSON.array(d, "selection").map { [JSON.int($0, "obj", -1), JSON.int($0, "inst", -1), JSON.int($0, "vol", -1)] }
        if items != selectionItems { selectionItems = items }
        // T37: the list's rows; a core without list_selection: the canvas selection as rows (ObjectList::update_selections).
        let rows: [ListRow]
        if let ls = d["list_selection"] as? [[String: Any]] {
            rows = ls.map(ListRow.init)
        } else {
            var r: [ListRow] = []
            for it in items where objects.indices.contains(it[0]) {
                let o = objects[it[0]]
                let row: ListRow = it[2] >= 0 && o.showsParts ? .part(it[0], it[2]) : it[1] >= 0 && o.instances > 1 ? .instance(it[0], it[1]) : .object(it[0])
                if !r.contains(row) { r.append(row) }
            }
            rows = r
        }
        if rows != listSelection { listSelection = rows }
        let strings = JSON.dict(d, "list_strings")
        if let t = strings["instances"] as? String, t != listInstancesTitle { listInstancesTitle = t }
        if let t = strings["outside"] as? String, t != listOutsideTitle { listOutsideTitle = t }
        if let t = strings["filament_column"] as? String, t != listFilamentTitle { listFilamentTitle = t }
        if let t = strings["default_filament"] as? String, t != listDefaultFilament { listDefaultFilament = t }
        if let t = strings["cut_connectors_info"] as? String, t != listCutConnectorsInfo { listCutConnectorsInfo = t }
        if let c = d["list_columns"] as? [String: Any] {
            let cols = (JSON.bool(c, "support_paint"), JSON.bool(c, "color_paint"), JSON.bool(c, "sinking"))
            if listColumnsCore.map({ $0 != cols }) ?? true { listColumnsCore = cols }
        }
        // T26: the Fila. column (two or more filaments; a mock state has no flag), the canvas' ObjectClashed error, the
        // selection info (Plater::show_object_info).
        let column = d["filament_column"] != nil ? JSON.bool(d, "filament_column") : filaments.count > 1
        if column != filamentColumn { filamentColumn = column }
        let outside = JSON.string(JSON.dict(d, "outside_warning"), "text")
        if outside != outsideWarning { outsideWarning = outside }
        let info = ObjectInfo(d["object_info"])
        if info != objectInfo { objectInfo = info }
        if let r = renamingRow, !objects.indices.contains(r.obj) || (r.vol >= 0 && !objects[r.obj].parts.indices.contains(r.vol)) { renamingRow = nil }
        // T16: Change Type re-sorts the parts and reselects the changed one at its new index: the part panel follows it.
        if partSelection.count == 2, items.count == 1, items[0][0] == partSelection[0], items[0][2] >= 0, items[0][2] != partSelection[1] {
            partSelection = [items[0][0], items[0][2]]
        }
        canUndo = JSON.bool(d, "can_undo")
        canRedo = JSON.bool(d, "can_redo")
        let name = JSON.string(d, "project")
        projectName = name.isEmpty ? "Untitled" : name
        if name.isEmpty { openDocument = nil }   // Plater::reset: a new project, or the one a load is about to bring
        let plates = JSON.array(d, "plates")
        let platesBefore = self.plates.count
        currentPlate = min(max(0, JSON.int(d, "current_plate")), max(0, plates.count - 1))
        plateCount = max(1, plates.count)
        platesMax = JSON.int(d, "plates_max")
        Task { canAssemble = JSON.bool(try? await engine.call("assemble.available"), "result") }   // Plater::has_assemble_view
        self.plates = plates.enumerated().map { i, p in
            PlateItem(id: i, name: JSON.string(p, "name"), locked: JSON.bool(p, "locked"), count: JSON.int(p, "count"),
                      sliced: JSON.bool(p, "sliced") && !stalePlates.contains(i), outside: JSON.bool(p, "outside"), origin: JSON.doubles(p, "origin"),
                      listName: JSON.string(p, "list_name"), settings: JSON.int(p, "settings"))
        }
        projectRevision &+= 1
        projectDirty = JSON.bool(d, "dirty")
        for (i, p) in plates.enumerated() where !JSON.bool(p, "sliced") { plateResults[i] = nil }   // an edit invalidated it
        plateResults = plateResults.filter { $0.key < plates.count }
        let sliced = JSON.bool(plates.indices.contains(currentPlate) ? plates[currentPlate] : nil, "sliced") && !stalePlates.contains(currentPlate)
        if plateSliced && !sliced && tickChangeRunning && preview.loaded {
            // T33, 2.5.1's EVT_CUSTOMEVT_TICKSCHANGED: a pause, custom G-code, template or filament change sets the
            // plate's result to invalid only; the toolpaths and the slider stay (the core keeps them) for the next tick.
            previewKeptPlate = currentPlate
            sliceResult = nil
            if !slice.isRunning { slice = .idle }
        } else if plateSliced && !sliced {           // an edit invalidated the G-code
            sliceResult = nil
            preview = PreviewInfo()
            previewKeptPlate = nil
            if !slice.isRunning { slice = .idle }
        }
        plateSliced = sliced
        // T34: the all-plates stats item after a plate add / delete, an object moved to another plate, an invalidation
        let signature = self.plates.map { "\($0.count > 0 ? 1 : 0)\($0.sliced ? 1 : 0)" }.joined()
        if signature != allPlatesSignature { allPlatesSignature = signature; scheduleAllPlatesStats() }
        let objs = JSON.array(d, "objects")
        let print = (try? JSONSerialization.data(withJSONObject: objs, options: [.sortedKeys])).map { String(decoding: $0, as: UTF8.self) } ?? ""
        // T56 (core c04a4df): a plate add or delete moves the objects of the plates whose grid place changed, but 2.5.1
        // keeps each PartPlate's result (create_plate applies only the new plate; select_plate re-applies a moved one):
        // the core's per-plate `sliced` decides then, not the objects' offsets.
        if !objectsPrint.isEmpty && print != objectsPrint && !gcodeFile && plates.count == platesBefore { invalidateSlices("the objects changed") }
        objectsPrint = print
        redraw.send()
    }

    private func applyPreview(_ d: [String: Any]) {
        guard JSON.bool(d, "loaded") else { preview = PreviewInfo(); previewKeptPlate = nil; return }
        let layers = JSON.doubles(d, "layers")
        let r = (d["layer_range"] as? [NSNumber])?.map(\.intValue) ?? [0, max(0, layers.count - 1)]
        let lo = max(0, r.first ?? 0), hi = max(lo, r.count > 1 ? r[1] : lo)
        let roles = JSON.array(d, "roles").map {
            LegendRole(role: JSON.int($0, "role"), color: LegendRole.unit(JSON.doubles($0, "color")), visible: JSON.bool($0, "visible", true))
        }.filter { $0.role != 0 }
        var p = PreviewInfo(loaded: true, layers: layers, range: lo...hi, roles: roles, legend: PreviewLegend(JSON.dict(d, "legend")))
        p.slider = SliderLabels(JSON.dict(d, "slider"))
        p.beltDesigned = (d["belt"] as? [String: Any]).map { JSON.bool($0, "designed", true) }
        if let m = d["moves"] as? [String: Any] {
            p.moves = PreviewMoves(count: JSON.int(m, "count"), low: JSON.int(m, "low"), high: JSON.int(m, "high"),
                                   enabled: JSON.bool(m, "enabled"), line: JSON.int(m, "line"), vertex: JSON.int(m, "vertex"))
        }
        if let k = d["marker"] as? [String: Any] { p.marker = [JSON.double(k, "x"), JSON.double(k, "y"), JSON.double(k, "z")] }
        if let w = d["position"] as? [String: Any] {
            p.position = PreviewPosition(x: JSON.string(w, "x"), y: JSON.string(w, "y"), z: JSON.string(w, "z"), speed: JSON.string(w, "speed"),
                                         detail: JSON.string(w, "detail"), properties: (w["properties"] as? [[String]]) ?? [])
        }
        preview = p   // redraws, unless only a slider moved: that event comes from the frame that shows it
        // The totals of the plate shown: its own slice result, else its time alone (filament unknown).
        var total = sliceResult
        if let p = d["plate"] as? NSNumber {
            if let r = plateResults[p.intValue] { total = r }
            else if d["time"] != nil { total = SliceResult(time: JSON.double(d, "time")) }
        } else if total == nil, d["time"] != nil {
            total = SliceResult(time: JSON.double(d, "time"))
        }
        if total != sliceResult { sliceResult = total }
    }
}

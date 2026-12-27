import UIKit

/// T67: the keys every shortcut has now (2.5.1 ShortcutRegistry). The core's shortcuts.table (the user's changed, added and
/// removed keys) fills it at start and after each change; until then, and with the mock engine, the 2.5.1 defaults hold.
/// The canvas keys, the menu bar's key commands and the key labels of menus and toolbar all read it, so a changed key
/// takes effect everywhere at once.
enum ShortcutKeys {
    /// A key as wx names it: the wx key code (letters upper case) and the wxMOD_* modifiers.
    struct Chord: Hashable { let key: Int; let mods: Int }
    /// What a chord runs: the shortcut's config key, the modifiers held for a step variant (0: the plain key), and
    /// whether a held key runs it again.
    struct Hit { let id: String; let step: Int; let repeats: Bool }

    /// Context (global, plater, preview, objectlist, painting) -> chord -> shortcut.
    private(set) static var table: [String: [Chord: Hit]] = builtInTable
    /// Config key -> its chord; a shortcut without a key is not in it.
    private(set) static var bound: [String: Chord] = builtInBound
    /// The menu actions whose key the menu bar's key commands hold; the others' keys come through pressesBegan.
    private(set) static var menuChords: [MenuAction: Chord] = holders(builtInBound)
    /// The chords UIKit gives to a key command (the menu bar's, and MainViewController.keyCommands').
    private static var held: Set<Chord> = heldChords(builtInBound)

    /// Reads shortcuts.table. True: a key changed, so the menu bar has to be built again.
    static func load(_ t: [String: [String: Any]]) -> Bool {
        guard !t.isEmpty else { return false }
        var table: [String: [Chord: Hit]] = [:], bound: [String: Chord] = [:]
        for (context, entries) in t {
            var c: [Chord: Hit] = [:]
            for (k, v) in entries {
                let p = k.split(separator: ",").compactMap { Int($0) }
                guard p.count == 2, let e = v as? [String: Any] else { continue }
                let chord = Chord(key: p[0], mods: p[1]), hit = Hit(id: JSON.string(e, "key"), step: JSON.int(e, "step"), repeats: JSON.bool(e, "repeat"))
                c[chord] = hit
                if hit.step == 0 { bound[hit.id] = chord }
            }
            table[context] = c
        }
        Self.table = table
        guard bound != Self.bound else { return false }
        Self.bound = bound
        menuChords = holders(bound)
        held = heldChords(bound)
        return true
    }

    static func hit(_ context: String, _ c: Chord) -> Hit? { table[context]?[c] }

    /// A key command holds this chord, so a press of it is not the canvas's.
    static func isHeld(_ c: Chord) -> Bool { held.contains(c) }

    // MARK: Menu commands

    /// The shortcuts that are a menu command of the app.
    static let actions: [String: MenuAction] = [
        "new_project": .newProject, "open_project": .openProject, "save_project": .saveProject, "save_project_as": .saveProjectAs,
        "import_model": .importModel, "publish_3mf": .publish3mf, "slice_plate": .slicePlate, "export_sliced_file": .exportSlicedFile,
        "print_plate": .printPlate, "print_host_queue": .printHostQueue, "view_default": .viewDefault, "view_top": .viewTop,
        "view_bottom": .viewBottom, "view_front": .viewFront, "view_rear": .viewRear, "view_left": .viewLeft, "view_right": .viewRight,
        "view_plate": .viewPlate, "show_labels": .showLabels, "show_collision_volumes": .showCollisionVolumes,
        "preferences": .preferences, "speed_dial": .speedDial, "select_all": .selectAll, "select_all_plates": .selectAllPlates,
        "undo": .undo, "redo": .redo, "cut": .cut, "copy": .copy, "paste": .paste, "delete_selected": .deleteSelected,
        "delete_all": .deleteAll, "clone_selected": .cloneSelected, "show_wireframe": .showWireframe,
        "keyboard_shortcuts": .keyboardShortcuts, "zoom_in": .zoomIn, "zoom_out": .zoomOut, "switch_view": .switchView,
        "collapse_sidebar": .collapseSidebar, "toggle_gcode_window": .showGcodeWindow, "toggle_belt_raw_gcode": .showBeltRaw]
    static let ids: [MenuAction: String] = Dictionary(uniqueKeysWithValues: actions.map { ($0.value, $0.key) })

    private static let inMenus: Set<MenuAction> = {
        func flat(_ e: [MenuSpec.Entry]) -> [MenuAction] {
            e.flatMap { (x: MenuSpec.Entry) -> [MenuAction] in
                switch x {
                case .item(let a): return [a]
                case .submenu(_, let c): return flat(c)
                default: return []
                }
            }
        }
        return Set((MenuSpec.all + [MenuSpec.app]).flatMap { flat($0.items) })
    }()

    /// The iPad's own second key for Keyboard Shortcuts, ⇧⌘/ (as Mac apps have it), beside 2.5.1's "?".
    private static let help = Chord(key: 63, mods: 0), helpCommand = Chord(key: 63, mods: 2)

    /// Reload from disk and Search: key commands of the window (not menu items), so that no system key takes them.
    static let windowCommands = ["reload_from_disk", "search"]

    /// Only a chord with ⌘, ⌃ or ⌥, Delete or a function key is a key command: UIKit would take a plain letter from the
    /// canvas on every tab. A chord two views use for different shortcuts is not one either: the view decides (pressesBegan).
    private static func holders(_ bound: [String: Chord]) -> [MenuAction: Chord] {
        var out: [MenuAction: Chord] = [:]
        for (id, a) in actions where inMenus.contains(a) {
            if let c = commandChord(id, bound) { out[a] = c }
        }
        if bound["keyboard_shortcuts"] == help, !bound.values.contains(helpCommand) { out[.keyboardShortcuts] = helpCommand }
        return out
    }

    private static func heldChords(_ bound: [String: Chord]) -> Set<Chord> {
        Set(holders(bound).values).union(windowCommands.compactMap { commandChord($0, bound) })
    }

    /// The shortcut's chord when a key command can hold it.
    static func commandChord(_ id: String, _ bound: [String: Chord] = ShortcutKeys.bound) -> Chord? {
        guard let c = bound[id], isCommand(c), keyInput(c) != nil, bound.values.filter({ $0 == c }).count == 1 else { return nil }
        return c
    }

    static func isCommand(_ c: Chord) -> Bool { c.mods & (1 | 2 | 16) != 0 || c.key == 8 || (340...351).contains(c.key) }

    // MARK: Conversions

    /// US keyboard: the character Shift makes of a key, and back.
    static let shifted: [Character: Character] = [
        "`": "~", "1": "!", "2": "@", "3": "#", "4": "$", "5": "%", "6": "^", "7": "&", "8": "*", "9": "(", "0": ")", "-": "_", "=": "+",
        "[": "{", "]": "}", "\\": "|", ";": ":", "'": "\"", ",": "<", ".": ">", "/": "?"]
    private static let unshifted: [Character: Character] = Dictionary(uniqueKeysWithValues: shifted.map { ($0.value, $0.key) })

    private static let functionKeys = [UIKeyCommand.f1, UIKeyCommand.f2, UIKeyCommand.f3, UIKeyCommand.f4, UIKeyCommand.f5, UIKeyCommand.f6,
                                       UIKeyCommand.f7, UIKeyCommand.f8, UIKeyCommand.f9, UIKeyCommand.f10, UIKeyCommand.f11, UIKeyCommand.f12]

    /// The chord as a UIKeyCommand's input and modifiers; nil: a key UIKit has no input for (Forward Delete, the keypad).
    static func keyInput(_ c: Chord) -> (input: String, mods: UIKeyModifierFlags)? {
        var m: UIKeyModifierFlags = []
        if c.mods & 1 != 0 { m.insert(.alternate) }
        if c.mods & 2 != 0 { m.insert(.command) }
        if c.mods & 4 != 0 { m.insert(.shift) }
        if c.mods & 16 != 0 { m.insert(.control) }
        switch c.key {
        case 8: return (UIKeyCommand.inputDelete, m)
        case 9: return ("\t", m)
        case 13: return ("\r", m)
        case 27: return (UIKeyCommand.inputEscape, m)
        case 32: return (" ", m)
        case 312: return (UIKeyCommand.inputEnd, m)
        case 313: return (UIKeyCommand.inputHome, m)
        case 314: return (UIKeyCommand.inputLeftArrow, m)
        case 315: return (UIKeyCommand.inputUpArrow, m)
        case 316: return (UIKeyCommand.inputRightArrow, m)
        case 317: return (UIKeyCommand.inputDownArrow, m)
        case 366: return (UIKeyCommand.inputPageUp, m)
        case 367: return (UIKeyCommand.inputPageDown, m)
        case 340...351: return (functionKeys[c.key - 340], m)
        case 33...126:
            let ch = Character(UnicodeScalar(UInt8(c.key)))
            if let base = unshifted[ch] { return (String(base), m.union(.shift)) }
            return (String(ch).lowercased(), m)
        default: return nil
        }
    }

    /// The key as Mac menus write it (⌃⌥⇧⌘, then the key); `words`: the toolbar tooltip's "Shift+A".
    static func label(_ c: Chord, words: Bool = false) -> String {
        let marks: [(Int, String, String)] = [(16, "⌃", "Control+"), (1, "⌥", "Alt+"), (4, "⇧", "Shift+"), (2, "⌘", "⌘")]
        let m = marks.filter { c.mods & $0.0 != 0 }.map { words ? $0.2 : $0.1 }.joined()
        let names: [Int: String] = [8: "⌫", 9: "Tab", 13: "↩", 27: "Esc", 32: "Space", 127: "⌦", 312: "End", 313: "Home", 314: "←", 315: "↑",
                                    316: "→", 317: "↓", 322: "Insert", 366: "Page Up", 367: "Page Down"]
        if let n = names[c.key] { return m + n }
        if (340...351).contains(c.key) { return m + "F\(c.key - 339)" }
        if (324...333).contains(c.key) { return m + "Num \(c.key - 324)" }
        if (33...126).contains(c.key) { return m + String(UnicodeScalar(UInt8(c.key))) }
        return m + "#\(c.key)"
    }

    /// A shortcut's key now; nil: it has none.
    static func label(_ id: String, words: Bool = false) -> String? { bound[id].map { label($0, words: words) } }

    /// A menu item's key as text: the shortcut's own chord (not ⇧⌘/ for Keyboard Shortcuts, whose key command says it).
    static func menuLabel(_ a: MenuAction) -> String? {
        if let c = menuChords[a] { return label(c == helpCommand && a == .keyboardShortcuts ? Chord(key: 47, mods: 6) : c) }
        if let id = ids[a] { return label(id) }
        return a.canvasKey
    }

    // MARK: 2.5.1's defaults (Shortcuts.cpp, the Mac build)

    /// The toolbar buttons' shortcuts (CanvasTool id).
    static let tools: [String: String] = [
        "add": "import_model", "orient": "orient", "arrange": "arrange", "more": "add_instance", "fewer": "remove_instance", "move": "gizmo_move",
        "rotate": "gizmo_rotate", "scale": "gizmo_scale", "flatten": "gizmo_flatten", "cut": "gizmo_cut", "meshboolean": "gizmo_mesh_boolean",
        "support": "gizmo_fdm_supports", "seam": "gizmo_seam", "fuzzyskin": "gizmo_fuzzy_skin", "mmu": "gizmo_mmu_segmentation",
        "emboss": "gizmo_emboss", "measure": "gizmo_measure", "assembly": "gizmo_assembly", "brimears": "gizmo_brim_ears", "texture": "gizmo_displacement"]
    /// The tools a gizmo_* shortcut opens.
    static let gizmoTools: [String: String] = Dictionary(uniqueKeysWithValues: tools.filter { $0.value.hasPrefix("gizmo_") }.map { ($0.value, $0.key) })

    private struct Default { let id: String; let key: Int; let mods: Int; let contexts: [String]; let repeats: Bool; let stepping: Bool }

    private static let defaults: [Default] = {
        var out: [Default] = []
        func k(_ s: String) -> Int { Int(s.unicodeScalars.first!.value) }
        func add(_ contexts: [String], _ list: [(String, Int, Int)], repeats: Bool = false, stepping: Bool = false) {
            out += list.map { Default(id: $0.0, key: $0.1, mods: $0.2, contexts: contexts, repeats: repeats || stepping, stepping: stepping) }
        }
        add(["global"], [("new_project", k("N"), 2), ("open_project", k("O"), 2), ("save_project", k("S"), 2), ("save_project_as", k("S"), 6),
                         ("import_model", k("I"), 2), ("publish_3mf", k("E"), 6), ("slice_plate", k("R"), 2), ("export_sliced_file", k("G"), 2),
                         ("print_plate", k("G"), 6), ("print_host_queue", k("J"), 2), ("view_default", k("0"), 2), ("view_top", k("1"), 2),
                         ("view_bottom", k("2"), 2), ("view_front", k("3"), 2), ("view_rear", k("4"), 2), ("view_left", k("5"), 2),
                         ("view_right", k("6"), 2), ("view_plate", k("7"), 2), ("show_labels", k("E"), 2), ("show_collision_volumes", k("K"), 6),
                         ("preferences", k(","), 2), ("search", k("F"), 2), ("tab_next", 9, 16), ("tab_previous", 9, 20), ("speed_dial", 32, 0)])
        add(["plater", "objectlist"], [("select_all", k("A"), 2), ("select_all_plates", k("A"), 6), ("cut", k("X"), 2), ("copy", k("C"), 2),
                                       ("paste", k("V"), 2), ("delete_selected", 8, 0), ("delete_all", k("D"), 2), ("clone_selected", k("K"), 2),
                                       ("toggle_printable", k("V"), 0), ("reload_from_disk", k("R"), 6)])
        add(["plater", "objectlist"], [("undo", k("Z"), 2), ("redo", k("Y"), 2), ("add_instance", k("+"), 0), ("remove_instance", k("-"), 0)], repeats: true)
        add(["objectlist"], [("toggle_auto_drop", k("D"), 0)])
        add(["plater"], [("arrange", k("A"), 0), ("arrange_plate", k("A"), 4), ("orient", k("Q"), 0), ("orient_plate", k("Q"), 4),
                         ("gizmo_move", k("M"), 0), ("gizmo_rotate", k("R"), 0), ("gizmo_scale", k("S"), 0), ("gizmo_flatten", k("F"), 0),
                         ("gizmo_cut", k("C"), 0), ("gizmo_mesh_boolean", k("B"), 0), ("gizmo_fdm_supports", k("L"), 0), ("gizmo_seam", k("P"), 0),
                         ("gizmo_fuzzy_skin", k("H"), 0), ("gizmo_mmu_segmentation", k("N"), 0), ("gizmo_emboss", k("T"), 0),
                         ("gizmo_measure", k("U"), 0), ("gizmo_assembly", k("Y"), 0), ("gizmo_brim_ears", k("E"), 0), ("gizmo_displacement", k("D"), 0)])
        add(["plater"], [("move_selection_left", 314, 0), ("move_selection_right", 316, 0), ("move_selection_up", 315, 0), ("move_selection_down", 317, 0)],
            stepping: true)
        add(["plater"], [("rotate_selection_left", 366, 0), ("rotate_selection_right", 367, 0)], repeats: true)
        add(["preview"], [("go_to_layer", k("G"), 4), ("toggle_gcode_window", k("C"), 0), ("toggle_one_layer_mode", k("L"), 0), ("toggle_belt_raw_gcode", k("B"), 0)])
        add(["preview"], [("layer_slider_up", 315, 0), ("layer_slider_down", 317, 0), ("moves_slider_left", 314, 0), ("moves_slider_right", 316, 0)], stepping: true)
        add(["preview"], [("moves_slider_start", 313, 0), ("moves_slider_end", 312, 0)], repeats: true)
        add(["painting"], [("paint_tool_circle", k("C"), 0), ("paint_tool_sphere", k("S"), 0), ("paint_tool_fill", k("F"), 0), ("paint_tool_gap_fill", k("G"), 0),
                           ("paint_tool_triangle", k("T"), 0), ("paint_tool_height_range", k("H"), 0)])
        add(["plater", "preview"], [("zoom_in", k("I"), 0), ("zoom_out", k("O"), 0)], repeats: true)
        add(["plater", "preview"], [("mouse3d_settings", k("M"), 6), ("show_wireframe", 13, 6), ("switch_view", 9, 0), ("collapse_sidebar", 9, 4),
                                    ("reload_device_page", 344, 0), ("keyboard_shortcuts", k("?"), 0)])
        return out
    }()

    private static let builtInBound: [String: Chord] = Dictionary(uniqueKeysWithValues: defaults.map { ($0.id, Chord(key: $0.key, mods: $0.mods)) })
    private static let builtInTable: [String: [Chord: Hit]] = {
        var t: [String: [Chord: Hit]] = [:]
        for d in defaults {
            for c in d.contexts {
                for step in d.stepping ? [0, 2, 4, 6] : [0] {
                    t[c, default: [:]][Chord(key: d.key, mods: d.mods | step)] = Hit(id: d.id, step: step, repeats: d.repeats)
                }
            }
        }
        return t
    }()
}

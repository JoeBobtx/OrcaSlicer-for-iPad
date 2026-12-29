import UIKit

/// Every menu command of Mac OrcaSlicer's menu bar, with the Mac's names and shortcuts.
/// Sources: upstream src/slic3r/GUI/MainFrame.cpp (menus) and Shortcuts.cpp (shortcut table).
/// The same spec builds the iPad menu bar (UIMainMenuSystem) and the top bar's ≡ menu for touch.
/// Items that round 2 cannot do yet stay visible and dimmed (never hidden), as on the desktop.
enum MenuAction: String, CaseIterable {
    // App menu
    case about, preferences, changeFolder
    // File
    case newWindow, newProject, openProject, saveProject, saveProjectAs, publish3mf
    case importModel, importZip, importConfigs
    case presetBundle, syncPresets, plugins
    case speedDial   // T25 2.5.1 MainFrame on the Mac: File > Open Speed Dial (Space)
    case exportAllOneSTL, exportAllSTLs, exportAllOneDRC, exportAllDRCs, exportGeneric3mf
    case exportAllSliced, exportGcode, exportToolpathsOBJ, exportPresetBundle
    case slicePlate, exportSlicedFile, printPlate
    // Top bar side buttons only (MainFrame: Slice plate ▾ / print ▾), not in the menu bar
    case sliceAll, sendGcode
    // The canvas toolbar and context menu only
    case addInstance
    // Edit
    case undo, redo, cut, copy, paste, deleteSelected, deleteAll, cloneSelected
    case duplicatePlate, selectAll, selectAllPlates, deselectAll
    // View
    case viewDefault, viewTop, viewBottom, viewFront, viewRear, viewLeft, viewRight, viewPlate
    case perspective, orthogonal, autoPerspective
    case showGcodeWindow, show3DNavigator, showGridlines, showLabels, showOverhang, showOutline, showWireframe
    // MainFrame's "Show IDEX/IQEX Toolhead" (Preview, an IDEX/IQEX printer)
    case showIdexToolhead
    // The canvas popup's last item, only in the Preview of a belt printer's print (GLCanvas3D.cpp:11367, key B)
    case showBeltRaw
    // GLCanvas3D's canvas popup (the ≫ button's view toggles); collision volumes is also in the View menu
    case showXray, showRealistic, showAxes, showCenterOfMass, showZoomButton, focusMode, showCollisionVolumes
    case switchView, collapseSidebar, zoomIn, zoomOut, zoomToSelection
    // Calibration
    case calTemperature, calMaxFlow, calPressureAdvance, calFlowRatio, calRetraction, calCornering
    case calInputShapingFreq, calInputShapingDamp, calVFA, calGuide
    // Help
    case keyboardShortcuts, setupWizard, showConfigFolder, migrateFilamentPresets, troubleshoot, networkTest, benchmark, tipOfTheDay, checkUpdates
    // Window (2.5.1: shortcut print_host_queue ⌘J opens PrintHostQueueDialog, "See Window -> Print Host Upload Queue")
    case printHostQueue

    var title: String {
        switch self {
        case .about: return "About OrcaSlicer"
        case .preferences: return "Preferences…"
        case .changeFolder: return "Change OrcaSlicer Folder…"
        case .newWindow: return "New Window"
        case .newProject: return "New Project"
        case .openProject: return "Open Project…"
        case .saveProject: return "Save Project"
        case .saveProjectAs: return "Save Project as…"
        case .publish3mf: return "Publish 3MF…"
        case .importModel: return "Import 3MF/STL/STEP/SVG/OBJ/AMF…"
        case .importZip: return "Import ZIP Archive…"
        case .importConfigs: return "Import Configs…"
        case .speedDial: return "Open Speed Dial"
        case .presetBundle: return "Preset Bundle…"
        case .plugins: return "Plugins"
        case .syncPresets: return "Sync Presets"
        case .exportAllOneSTL: return "Export all objects as one STL…"
        case .exportAllSTLs: return "Export all objects as STLs…"
        case .exportAllOneDRC: return "Export all objects as one DRC…"
        case .exportAllDRCs: return "Export all objects as DRCs…"
        case .exportGeneric3mf: return "Export Generic 3MF…"
        case .exportAllSliced: return "Export all plate sliced file…"
        case .exportGcode: return "Export G-code…"
        case .exportToolpathsOBJ: return "Export toolpaths as OBJ…"
        case .exportPresetBundle: return "Export Preset Bundle…"
        case .slicePlate: return "Slice plate"
        case .exportSlicedFile: return "Export plate sliced file"
        case .printPlate: return "Print plate"
        case .sliceAll: return "Slice all"
        case .sendGcode: return "Print"   // _L_CONTEXT("Print", "Verb"): third-party hosts
        case .undo: return "Undo"
        case .redo: return "Redo"
        case .cut: return "Cut"
        case .copy: return "Copy"
        case .paste: return "Paste"
        case .deleteSelected: return "Delete Selected"
        case .deleteAll: return "Delete All"
        case .cloneSelected: return "Clone Selected"
        case .addInstance: return "Add instance"
        case .duplicatePlate: return "Duplicate Current Plate"
        case .selectAll: return "Select All"
        case .selectAllPlates: return "Select All Plates"
        case .zoomToSelection: return "Zoom to Selection"
        case .deselectAll: return "Deselect All"
        case .viewDefault: return "Default View"
        case .viewTop: return "Top View"
        case .viewBottom: return "Bottom View"
        case .viewFront: return "Front View"
        case .viewRear: return "Rear View"
        case .viewLeft: return "Left View"
        case .viewRight: return "Right View"
        case .viewPlate: return "Current Plate"
        case .perspective: return "Use Perspective View"
        case .orthogonal: return "Use Orthogonal View"
        case .autoPerspective: return "Auto Perspective"
        case .showGcodeWindow: return "Show G-code Window"
        case .show3DNavigator: return "Show 3D Navigator"
        case .showGridlines: return "Show Gridlines"
        case .showLabels: return "Show Labels"
        case .showOverhang: return "Show Overhang"
        case .showOutline: return "Show Selected Outline (beta)"
        case .showWireframe: return "Show Wireframe"
        case .showXray: return "X-Ray"
        case .showRealistic: return "Realistic View"
        case .showAxes: return "Show Axes"
        case .showCenterOfMass: return "Show Center of Mass"
        case .showZoomButton: return "Show Zoom Button"
        case .focusMode: return "Focus Mode"
        case .showCollisionVolumes: return "Show all collision volumes"
        case .showIdexToolhead: return "Show IDEX/IQEX Toolhead"
        case .showBeltRaw: return "Show raw G-code (belt only)"
        case .switchView: return "Switch between Prepare/Preview"
        case .collapseSidebar: return "Collapse/Expand the sidebar"
        case .zoomIn: return "Zoom in"
        case .zoomOut: return "Zoom out"
        case .calTemperature: return "Temperature"
        case .calMaxFlow: return "Max flowrate"
        case .calPressureAdvance: return "Pressure advance"
        case .calFlowRatio: return "Flow ratio"
        case .calRetraction: return "Retraction"
        case .calCornering: return "Cornering"
        case .calInputShapingFreq: return "Input Shaping Frequency"
        case .calInputShapingDamp: return "Input Shaping Damping/zeta factor"
        case .calVFA: return "VFA"
        case .calGuide: return "Calibration Guide"
        case .keyboardShortcuts: return "Keyboard Shortcuts"
        case .printHostQueue: return "Print Host Upload Queue"
        case .setupWizard: return "Setup Wizard"
        case .showConfigFolder: return "Show Configuration Folder"
        case .migrateFilamentPresets: return "Migrate Filament Presets"
        case .troubleshoot: return "Troubleshoot Center"
        case .networkTest: return "Open Network Test"
        case .benchmark: return "Benchmark 3D Scene"
        case .tipOfTheDay: return "Show Tip of the Day"
        case .checkUpdates: return "Check for Updates"
        }
    }

    /// The key command the menu bar gives this item: the shortcut's key now (ShortcutKeys: 2.5.1's default or the user's
    /// changed key). nil: it has none, or a key the canvas handles in pressesBegan (A, Q, M, …), as 2.5.1's GLCanvas3D does.
    var key: (input: String, mods: UIKeyModifierFlags)? {
        if self == .deselectAll { return (UIKeyCommand.inputEscape, []) }
        return ShortcutKeys.menuChords[self].flatMap(ShortcutKeys.keyInput)
    }

    /// Upstream's shortcut label for actions the canvas handles itself (shown in the shortcut list).
    var canvasKey: String? {
        switch self {
        case .switchView: return "Tab"
        case .collapseSidebar: return "⇧Tab"
        case .zoomIn: return "I"
        case .zoomOut: return "O"
        case .zoomToSelection: return "Z"   // upstream: zoom to the selection, or to all objects
        default: return nil
        }
    }

    /// Standard UIKit edit actions keep their selectors, so text fields in the sidebar still get
    /// ⌘C/⌘V while the canvas routes them to the engine.
    var selector: Selector {
        switch self {
        case .cut: return #selector(UIResponderStandardEditActions.cut(_:))
        case .copy: return #selector(UIResponderStandardEditActions.copy(_:))
        case .paste: return #selector(UIResponderStandardEditActions.paste(_:))
        case .deleteSelected: return #selector(UIResponderStandardEditActions.delete(_:))
        case .selectAll: return #selector(UIResponderStandardEditActions.selectAll(_:))
        default: return #selector(MainViewController.performMenuAction(_:))
        }
    }

    /// The canvas view flag a toggle flips (view.set {key, on}; view.options reads it).
    var viewKey: String? {
        switch self {
        case .showLabels: return "labels"
        case .showOverhang: return "overhang"
        case .showWireframe: return "wireframe"
        case .showXray: return "xray"
        case .showOutline: return "show_outline"
        case .showGridlines: return "show_plate_gridlines"
        case .show3DNavigator: return "show_3d_navigator"
        case .showGcodeWindow: return "show_gcode_window"
        case .showAxes: return "show_axes"
        case .showRealistic: return "opengl_realistic_mode"
        case .showCenterOfMass: return "show_center_of_mass"
        case .showZoomButton: return "show_canvas_zoom_button"
        case .focusMode: return "focus_mode"
        case .showCollisionVolumes: return "collision_volumes"
        case .showIdexToolhead: return "show_imex_toolhead_boxes"
        default: return nil
        }
    }

    /// The canvas popup's toggles, in the desktop's order (GLCanvas3D::_render_canvas_popup).
    /// GLCanvas3D's canvas popup (GLCanvas3D.cpp:11255-11392), in its groups and order. Collision volumes is
    /// in the View menu only; Perspective here toggles use_perspective_camera.
    static let canvasPopupGroups: [[MenuAction]] = [[.show3DNavigator, .showZoomButton],
                                                    [.showOverhang, .showOutline, .showWireframe, .showXray, .showRealistic],
                                                    [.perspective],
                                                    [.showAxes, .showGridlines, .focusMode],
                                                    [.showLabels, .showCenterOfMass]]
    static var canvasPopup: [MenuAction] { canvasPopupGroups.flatMap { $0 } }

    /// The popup's own titles (create_menu_item names).
    var popupTitle: String {
        switch self {
        case .show3DNavigator: return "3D Navigator"
        case .showZoomButton: return "Zoom button"
        case .showOverhang: return "Overhangs"
        case .showOutline: return "Outline"
        case .showWireframe: return "Wireframe"
        case .showXray: return "X-Ray"
        case .showRealistic: return "Realistic View"
        case .perspective: return "Perspective"
        case .showAxes: return "Axes"
        case .showGridlines: return "Gridlines"
        case .focusMode: return "Focus mode"
        case .showLabels: return "Labels"
        case .showCenterOfMass: return "Center of mass"
        default: return title
        }
    }

    var isToggle: Bool {
        switch self {
        case .showGcodeWindow, .show3DNavigator, .showGridlines, .showLabels, .showOverhang, .showOutline,
             .showWireframe, .autoPerspective, .perspective, .orthogonal,
             .showXray, .showRealistic, .showAxes, .showCenterOfMass, .showZoomButton, .focusMode, .showCollisionVolumes,
             .showIdexToolhead, .showBeltRaw: return true
        default: return false
        }
    }

    /// `taken`: the keys the system's own menu bar items hold; the bar would refuse a second command with one of them.
    func command(taken: Set<MenuKey> = []) -> UICommand {
        let plist = rawValue
        if let k = key, !taken.contains(MenuKey(input: k.input.lowercased(), mods: k.mods.rawValue)) {
            let c = UIKeyCommand(title: title, action: selector, input: k.input, modifierFlags: k.mods, propertyList: plist)
            return c
        }
        let c = UICommand(title: title, action: selector, propertyList: plist)
        // T67: a key the canvas handles is only named (the menu bar has no key command for it)
        if ShortcutKeys.ids[self] != nil, let l = ShortcutKeys.menuLabel(self) { c.subtitle = l }
        return c
    }
}

/// The Mac menu bar's structure (MainFrame::init_menubar_as_editor), as nested groups.
enum MenuSpec {
    struct Group { let title: String; let items: [Entry] }
    indirect enum Entry { case item(MenuAction), separator, submenu(String, [Entry]), recent }

    static let file = Group(title: "File", items: [
        .item(.newWindow), .separator, .item(.newProject), .item(.openProject), .recent, .separator,
        .item(.saveProject), .item(.saveProjectAs), .item(.publish3mf), .separator,
        .submenu("Import", [.item(.importModel), .item(.importZip), .item(.importConfigs)]),
        .submenu("Export", [.item(.exportAllOneSTL), .item(.exportAllSTLs), .item(.exportAllOneDRC), .item(.exportAllDRCs),
                            .item(.exportGeneric3mf), .item(.exportAllSliced), .item(.exportGcode),
                            .item(.exportToolpathsOBJ), .item(.exportPresetBundle)]),
        .separator, .item(.speedDial), .item(.presetBundle), .item(.plugins), .item(.syncPresets),
        .separator, .item(.slicePlate), .item(.exportSlicedFile), .item(.printPlate),
    ])
    static let edit = Group(title: "Edit", items: [
        .item(.undo), .item(.redo), .separator,
        .item(.cut), .item(.copy), .item(.paste), .item(.deleteSelected), .item(.deleteAll), .separator,
        .item(.cloneSelected), .separator, .item(.duplicatePlate), .separator,
        .item(.selectAll), .item(.selectAllPlates), .item(.deselectAll),
    ])
    static let view = Group(title: "View", items: [
        .item(.viewDefault), .item(.viewTop), .item(.viewBottom), .item(.viewFront), .item(.viewRear),
        .item(.viewLeft), .item(.viewRight), .item(.viewPlate), .item(.zoomToSelection), .separator,
        .item(.perspective), .item(.orthogonal), .item(.autoPerspective), .separator,
        .item(.showGcodeWindow), .item(.show3DNavigator), .item(.showGridlines), .item(.showIdexToolhead), .separator,
        .item(.showLabels), .item(.showOverhang), .item(.showOutline), .item(.showWireframe), .item(.showCollisionVolumes), .separator,
        .item(.switchView), .item(.collapseSidebar),
    ])
    static let calibration = Group(title: "Calibration", items: [
        .item(.calTemperature), .item(.calMaxFlow), .item(.calPressureAdvance), .item(.calFlowRatio),
        .item(.calRetraction), .item(.calCornering),
        .submenu("Input Shaping", [.item(.calInputShapingFreq), .item(.calInputShapingDamp)]),
        .item(.calVFA), .separator, .item(.calGuide),
    ])
    static let help = Group(title: "Help", items: [
        // 2.5.1 MainFrame.cpp generate_help_menu (2916-2922: Show Configuration Folder, Migrate Filament Presets, a separator)
        .item(.keyboardShortcuts), .item(.setupWizard), .separator, .item(.showConfigFolder), .item(.migrateFilamentPresets),
        .separator, .item(.troubleshoot), .item(.networkTest), .item(.benchmark), .separator, .item(.tipOfTheDay), .item(.checkUpdates),
    ])
    static let window = Group(title: "Window", items: [.item(.printHostQueue)])
    static let app = Group(title: "OrcaSlicer", items: [.item(.about), .separator, .item(.preferences), .item(.changeFolder)])
    static let all = [file, edit, view, calibration, window, help]

    @MainActor static func elements(_ entries: [Entry], taken: Set<MenuKey> = []) -> [UIMenuElement] {
        var out: [UIMenuElement] = []
        var run: [UIMenuElement] = []
        func flush() { if !run.isEmpty { out.append(UIMenu(title: "", options: .displayInline, children: run)); run = [] } }
        for e in entries {
            switch e {
            case .item(let a): run.append(a.command(taken: taken))
            case .separator: flush()
            case .submenu(let t, let children): run.append(UIMenu(title: t, children: elements(children, taken: taken)))
            case .recent: run.append(recentMenu())
            }
        }
        flush()
        return out
    }

    /// T42: File > Recent files (2.5.1 MainFrame m_recent_projects: wxFileHistory of 18, wxFH_PATH_SHOW_ALWAYS, filled from
    /// get_recent_projects; open_recent_project on a pick). The core's `home.recent` list, newest first: "N name" with
    /// the path below it. A pick goes through the core as Home's card does (a gone file: Error "The project is no longer
    /// available."), in the window that asked: the one whose ≡ menu it is, or for the menu bar the one in use, which
    /// UIKit finds through the responder chain (MainViewController.provider(for:)). Empty while the list is (2.5.1 greys
    /// the submenu).
    static let recentID = UIDeferredMenuElement.Identifier("dev.orcaslicerpad.menu.recent")
    static let recentMax = 18

    static func recentEntries(_ items: [[String: Any]]) -> [(title: String, path: String)] {
        items.prefix(recentMax).enumerated().map { i, it in ("\(i + 1) \(JSON.string(it, "project_name"))", JSON.string(it, "path")) }
    }

    @MainActor static func recentActions(_ window: WindowActions) -> [UIAction] {
        guard let app = AppModel.shared else { return [] }
        return recentEntries(app.recentItems).map { e in
            let a = UIAction(title: e.title) { [weak window] _ in window?.openRecentPath(e.path) }
            a.subtitle = e.path
            if app.slice.isRunning { a.attributes = .disabled }   // T44: can_open_project
            return a
        }
    }

    /// `window`: the ≡ menu's own; none for the menu bar, which is the same for every window.
    @MainActor static func recentMenu(_ window: WindowActions? = nil) -> UIMenu {
        let list = window.map { w in
            UIDeferredMenuElement.uncached { [weak w] done in done(w.map { recentActions($0) } ?? []) }
        } ?? .usingFocus(identifier: recentID, shouldCacheItems: false)
        return UIMenu(title: "Recent files", children: [list])
    }
}

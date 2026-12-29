import Combine
import Foundation

/// Per-window state: each UIScene window has its own tab, width tier, sidebar and canvas.
@MainActor
final class WindowModel: ObservableObject {
    /// The Mac's main tabs (MainFrame.cpp), with Orca's tab icons. Home has no label on the Mac.
    enum Tab: String, CaseIterable, Identifiable {
        case home = "Home", design = "Design", prepare = "Prepare", preview = "Preview", device = "Device", project = "Project"
        case plugin = "Plugin"   // T78: the plugin page `pluginPage`; not one of the built-in tabs
        static let builtIn = allCases.filter { $0 != .plugin }
        var id: String { rawValue }
        var icon: String {
            switch self {
            case .home: return "tab_home_active"
            case .design: return "tab_design_active"
            case .prepare: return "tab_3d_active"
            case .preview: return "tab_preview_active"
            case .device: return "tab_monitor_active"
            case .project: return "tab_auxiliary_active"
            case .plugin: return "puzzlepiece.extension"
            }
        }
    }

    /// Window-width tiers (Docs/UI-ADAPTATION.md "Size tiers"), from the window's own size, never
    /// from orientation or the device: a rotation is just a size change.
    enum Tier: String, Comparable {
        case compact, medium, wide
        static func of(width: CGFloat) -> Tier { width >= 1180 ? .wide : width >= 820 ? .medium : .compact }
        static func < (a: Tier, b: Tier) -> Bool { a.rank < b.rank }
        private var rank: Int { self == .compact ? 0 : self == .medium ? 1 : 2 }
    }

    @Published var tab: Tab = .prepare
    @Published var tier: Tier = .wide
    /// Taller than wide (portrait iPad, tall Stage Manager window).
    @Published var portraitShape = false
    /// The sidebar is visible: tiled beside the canvas (wide, or pinned) or over it (medium).
    @Published var sidebarShown = true
    /// Medium tier: keep the sidebar docked beside the canvas. Remembered per window shape
    /// (portrait / landscape), as UI-ADAPTATION.md asks.
    @Published var sidebarPinned = false
    @Published var legendShown = true
    /// 2.5.1 GCodeViewer m_fold: the legend folded to its view type combo; a view type pick unfolds it.
    @Published var legendFolded = false
    /// 2.5.1 IMSlider m_is_one_layer: the layer slider's one-layer mode (its button under the slider, key L): one thumb,
    /// the shown range one layer.
    @Published var oneLayer = false
    /// The section view's panel is open under the canvas toolbar (GLCanvas3D's section view panel_open).
    @Published var sectionPanel = false
    /// IMSlider m_one_layer_value: the layer one-layer mode comes back to; nil = the middle (SetSelectionSpan's value).
    var oneLayerBackup: Int?
    /// T22, IMSlider m_selection: the layer slider's active thumb is the lower one (a touch on the lower thumb selects
    /// it, one on the upper thumb or a tick the upper one); ↑ / ↓ move the active thumb.
    var lowerThumbActive = false
    /// The Preview legend's width on the canvas (0 when it isn't drawn).
    @Published var legendWidth: CGFloat = 0
    /// The Process panel's Global / Objects switch (ParamsPanel). A double tap on an object turns it to
    /// Objects, on the background to Global (EVT_GLCANVAS_SWITCH_TO_OBJECT / _TO_GLOBAL).
    @Published var processObjectsMode = false
    /// The printer combo's "Add/Remove Printers…" sheet (the flow opens it and taps its buttons).
    @Published var printerSelection = false
    /// T19/T38: the filament set sheet ("Set filaments to use", the filament combo's "Add/Remove filament").
    @Published var filamentSet = false
    /// T70: the "Select Filament" sheet with a Bambu filament's official colours.
    @Published var officialColors: OfficialFilamentColors?
    /// T38: the Flushing volumes sheet (FlushingVolumesView).
    @Published var flushingVolumes = false
    /// Round 5b: the open number panel ("Move", "Rotate", "Scale"; GLGizmosManager's current gizmo).
    @Published var gizmo: String? { didSet { if gizmo != oldValue { previousGizmo = oldValue } } }
    /// The tool open before `gizmo` (nil: none), which the Pencil's double tap goes back to.
    private(set) var previousGizmo: String? = "Move"
    /// gizmo.set's other arguments for the tool being opened (taken by the panel host when `gizmo` changes).
    var gizmoArgs: [String: Any] = [:]
    /// T77: the tool's panel stands at the bottom of the canvas (portrait and narrow windows), and is folded to its handle.
    @Published var panelLow = false
    @Published var panelFolded = false
    /// The desktop's keyboard focus on the object list (a click on a row; a click in the 3D view takes it back):
    /// keys in the list's context (Shortcuts.cpp OBJECT_LIST, D = Auto Drop) act there. The canvas keeps the first
    /// responder either way, so the other keys still reach the window.
    var objectListKeys = false
    /// The object list's folded plate rows (plate index; -1 is Outside): T26's Up / Down move in the rows it shows.
    @Published var collapsedPlates: Set<Int> = []
    /// T37: a search pick's row to scroll the list to (ListRow.scrollID or "lplate-<n>"; 2.5.1 ensure_current_item_visible).
    @Published var listJump: String?
    /// T37: the plate row a search pick selected (2.5.1 select_item on the plate node; -1 = Outside): drawn selected
    /// until a row or plate is tapped or the list selection changes.
    @Published var searchPlate: Int?
    @Published var showOnboarding = false
    @Published var windowSize: CGSize = .zero
    /// Tabs the top bar folded away for lack of width (set by the layout that fits); they appear
    /// in the ≡ menu or under "…", in the same order.
    @Published var foldedTabs: [Tab] = []
    /// Account controls (Log in / avatar) on screen in this window's top bar: never 0 at any tier.
    @Published var accountControls = 0
    /// Upstream remembers the last print action (MainFrame::select_print_action) and shows it on
    /// the print button; nil = the printer's first action.
    @Published var printAction: MenuAction?
    /// Slice ▾ (MainFrame::m_slice_select): the slice button's mode, set by the dropdown; the button slices per mode.
    @Published var sliceAll = false

    /// T27: the printer's web page in this window's Device tab (kept while another tab shows).
    lazy var printerPage = PrinterPageModel()

    /// T78: the plugin page the Plugin tab shows, and the pages opened so far (kept while another tab shows).
    @Published var pluginPage: String?
    var pluginControllers: [String: PluginHTMLController] = [:]

    var isCanvasTab: Bool { tab == .prepare || tab == .preview || tab == .design }
    var compact: Bool { tier == .compact }

    func toggleSidebar() { sidebarShown.toggle() }

    /// The sidebar's width as the user dragged it (its trailing edge: SidebarResizeHandle), kept for the next window
    /// and launch; nil = the density's own width.
    private(set) var sidebarUserWidth: CGFloat? = {
        let w = UserDefaults.standard.double(forKey: WindowModel.sidebarWidthKey)
        return w > 0 ? w : nil
    }()
    private static let sidebarWidthKey = "SidebarWidth"
    static let sidebarMinWidth: CGFloat = 280
    /// Half the window at most, so the 3D view keeps the larger part.
    var sidebarMaxWidth: CGFloat { windowSize.width > 0 ? max(Self.sidebarMinWidth, min(560, (windowSize.width / 2).rounded())) : 560 }
    func sidebarWidth(standard: CGFloat) -> CGFloat {
        sidebarUserWidth.map { min(max($0, Self.sidebarMinWidth), sidebarMaxWidth) } ?? standard
    }
    /// A drag passes `save` at its end only; nil goes back to the density's width.
    func setSidebarWidth(_ width: CGFloat?, save: Bool) {
        sidebarUserWidth = width.map { min(max($0.rounded(), Self.sidebarMinWidth), sidebarMaxWidth) }
        guard save else { return }
        if let w = sidebarUserWidth { UserDefaults.standard.set(Double(w), forKey: Self.sidebarWidthKey) }
        else { UserDefaults.standard.removeObject(forKey: Self.sidebarWidthKey) }
    }

    private var pinKey: String { portraitShape ? "SidebarPinnedPortrait" : "SidebarPinnedLandscape" }

    func setPinned(_ on: Bool) {
        sidebarPinned = on
        UserDefaults.standard.set(on, forKey: pinKey)
        if on { sidebarShown = true }
    }

    /// Applies the window's size; returns true when the tier or shape changed. Wide windows show
    /// the sidebar; medium ones fold it away unless it is pinned for this shape.
    @discardableResult
    func setSize(_ size: CGSize) -> Bool {
        windowSize = size
        let t = Tier.of(width: size.width), shape = size.height > size.width
        guard t != tier || shape != portraitShape else { return false }
        tier = t
        portraitShape = shape
        sidebarPinned = UserDefaults.standard.bool(forKey: pinKey)
        sidebarShown = t == .wide || (t == .medium && sidebarPinned)
        legendShown = t == .wide
        return true
    }
}

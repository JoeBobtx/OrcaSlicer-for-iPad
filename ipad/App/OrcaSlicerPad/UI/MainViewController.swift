import Combine
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Bridge from SwiftUI panels to the window's UIKit controller.
@MainActor
final class WindowActions: ObservableObject {
    weak var vc: MainViewController?
    func perform(_ a: MenuAction) { vc?.perform(a) }
    func isEnabled(_ a: MenuAction) -> Bool { vc?.isEnabled(a) ?? false }
    func setLayerRange(_ lo: Int, _ hi: Int) { vc?.setLayerRange(lo, hi) }
    /// The layer slider's one-layer button (IMSlider::switch_one_layer_mode).
    func toggleOneLayer() { vc?.toggleOneLayer() }
    /// The canvas as first responder: the menu's key commands (⌫, ⌘A, …) reach the window again.
    func focusCanvas() { _ = vc?.canvas.becomeFirstResponder() }
    /// A click on an object list row: the list has the keys (D toggles Auto Drop) until the 3D view is clicked.
    func objectListTookKeys() { vc?.win.objectListKeys = true; focusCanvas() }
    /// A click in the 3D view takes the keys back from the object list.
    func canvasTookKeys() { vc?.win.objectListKeys = false }
    /// A touch going down on the canvas closes the Arrange options window first (T30); true when it did.
    func canvasDownClosesMenu() -> Bool { vc?.canvasController?.closeArrangeOnCanvasDown() ?? false }
    /// A tap on one of a plate's icons (PartPlate: close, orient, arrange, lock, settings, move_front).
    func plateIcon(_ icon: String, plate: Int) { vc?.plateIcon(icon, plate: plate) }
    /// Edit Plate Name (the plate's name label, the object list's plate row).
    func renamePlate(_ plate: Int) { vc?.renamePlatePrompt(plate) }
    /// A plate menu item of the chip or a plate row: the core's plate menu id on that plate (made current).
    func plateMenu(_ plate: Int, _ id: String) { vc?.runPlateMenu(plate, id) }
    /// The Measure distance label's pencil (T12).
    func editMeasuredDistance(_ value: Double) { vc?.askMeasuredDistance(value) }
    func jumpToValidation() { Task { await vc?.jumpToValidation() } }
    func groupingLink(_ id: String) { Task { await vc?.groupingLink(id) } }
    func jumpToWarning(_ w: AppModel.ValidationWarning) { Task { await vc?.jumpToWarning(w) } }
    /// An object's or a part's own settings in a sheet (ObjectList's settings item).
    func editObjectSettings(_ t: SettingsTarget) { vc?.showSheet(ObjectSettingsSheet(target: t), id: "objectSettings") }
    func previewSet(_ args: [String: Any]) { vc?.previewSetFromLegend(args) }
    /// T34: the moves slider's thumb (IMSlider SetHigherValue).
    func setMoves(_ k: Int) { vc?.setMoves(k) }
    /// T34: the plate toolbar's all-plates stats item.
    func allPlatesStatsTapped() { vc?.allPlatesStatsTapped() }
    func setView(_ name: String) { vc?.canvas.setView(name) }
    func chooseFolder() { vc?.presentFolderPicker() }
    func importModels() { vc?.presentImportPicker() }
    /// Home's recent projects: asks about unsaved work first, as Open Project does.
    /// T29 (c): the core asks the save question itself (2.5.1 load_project), after the pick.
    func openRecent(_ name: String) { Task { [weak vc] in await vc?.app.openRecent(name) } }
    /// T21: a card of Home's recent grid (2.5.1 home.js OnOpenRecentFile).
    func openRecentPath(_ path: String) { Task { await vc?.openRecentFromHome(path) } }
    /// A system sheet (picker, viewer) over whatever the window shows.
    func present(_ c: UIViewController) { vc?.topPresenter.present(c, animated: true) }
    /// T44: Home's New Project / Open Project tiles (home.js SendMsg homepage_newproject, homepage_openproject).
    func homeTile(_ command: String) { Task { await vc?.homeTile(command) } }
}

/// One window, laid out like Mac OrcaSlicer:
/// - the Mac's tab bar (tabs, Slice plate ▾, print ▾) as a full-width band on top;
/// - under it a column-style UISplitViewController: the sidebar (primary, ~340 pt) and the canvas
///   (secondary, with the desktop-class editor toolbar).
/// Layout follows only the window's size and size classes (UI-ADAPTATION.md "Landscape and
/// portrait"); a rotation is just a resize:
/// - wide (≥ 1180 pt): the sidebar tiles beside the canvas;
/// - medium: it slides over the canvas, unless pinned for this window shape;
/// - horizontally compact: the split view collapses to one column (canvas, with the sidebar one
///   step back).
final class MainViewController: UIViewController, UIDocumentPickerDelegate, UISplitViewControllerDelegate {
    let app: AppModel
    let win = WindowModel()
    let actions = WindowActions()
    let canvas = CanvasView()
    private(set) var split: UISplitViewController?
    private(set) var canvasController: CanvasController!
    private var sidebarController: UIViewController!
    private var cancellables = Set<AnyCancellable>()
    var cloudBag = Set<AnyCancellable>()
    var benchmarkHost: UIViewController?   // T43: the benchmark's dialog, over the whole window
    private var placeholderHost: UIViewController!
    private var topBarHeight: NSLayoutConstraint!
    private let topBackground = UIView()
    private var pickerPurpose: UTType?
    private var configsPick = false
    private var zipPick = false
    private var presentingAlert = false
    private weak var hostCredsAlert: UIAlertController?
    private var applyingLayout = false
    private var density: Density { DensityModel.shared.current }

    init(app: AppModel) {
        self.app = app
        super.init(nibName: nil, bundle: nil)
        actions.vc = self
    }
    required init?(coder: NSCoder) { fatalError() }

    /// A hosting controller for a SwiftUI panel with this window's environment.
    func hosting<V: View>(_ v: V) -> UIHostingController<some View> {
        let h = UIHostingController(rootView: v.environmentObject(app).environmentObject(win)
            .environmentObject(actions).environmentObject(app.drive).environmentObject(DensityModel.shared)
            .environmentObject(app.settings).environmentObject(app.design).environmentObject(app.previewStore))
        h.view.backgroundColor = .clear
        return h
    }

    private func embed(_ c: UIViewController) {
        addChild(c)
        c.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(c.view)
        c.didMove(toParent: self)
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        watchActiveWindow()
        watchDialogs()
        app.design.host = self
        app.shapeSizeAsk = { [weak self] r in
            await withCheckedContinuation { c in
                guard let self else { return c.resume(returning: nil) }
                let m = PrimitiveSizeModel(r) { c.resume(returning: $0) }
                self.showSheet(PrimitiveSizeSheet(m: m), id: "primitiveSize")
            }
        }
        app.filamentMapAsk = { [weak self] all in
            guard let self, let s = FilamentMapState(await self.app.run(Cmd.filamentMapState, ["plate": self.app.currentPlate, "all": all])), s.isManual else { return true }
            return await self.showFilamentMap(plate: self.app.currentPlate, all: all, state: s) != nil
        }
        app.askExistingFile = { [weak self] names, folder in await self?.askExistingFile(names, in: folder) ?? .keepBoth }
        view.backgroundColor = UIColor(Theme.canvasBackground)
        canvas.attach(viewport: EngineFactory.makeViewport(for: app.engine), app: app, actions: actions)
        // T37: the modifiers held with a touch or click (the object list's ⌘ / ⇧ taps); passive, it never recognises.
        view.addGestureRecognizer(TouchModifiers.Recognizer())

        // Sidebar and canvas in a column-style split view.
        let sidebar = hosting(SidebarColumn())
        sidebar.view.backgroundColor = UIColor(Theme.sidebarBackground)
        sidebar.view.accessibilityIdentifier = "sidebarColumn"
        sidebar.navigationItem.title = "Prepare"
        sidebarController = sidebar
        canvasController = CanvasController(main: self)
        let s = UISplitViewController(style: .doubleColumn)
        s.delegate = self
        s.setViewController(sidebar, for: .primary)
        s.setViewController(canvasController, for: .secondary)
        s.displayModeButtonVisibility = .never     // Orca's collapse button is in the canvas toolbar
        s.presentsWithGesture = true
        s.primaryBackgroundStyle = .none
        setColumnWidth(s, sidebarWidth)
        split = s
        sidebar.navigationController?.setNavigationBarHidden(true, animated: false)
        embed(s)
        sidebarHandle.attach(to: s.view, in: view, main: self)   // over the split view, under the top bar and the other tabs' pages

        topBackground.backgroundColor = UIColor(Theme.topBar)
        topBackground.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBackground)
        // Window controls (iPadOS 26) sit at the leading edge of the bar: the corner-adapted
        // safe area keeps the bar's content clear of them.
        let corner = view.layoutGuide(for: .safeArea(cornerAdaptation: .horizontal))
        let topBar = hosting(TopBarView())
        embed(topBar)
        placeholderHost = hosting(PlaceholderTabView())
        embed(placeholderHost)
        placeholderHost.view.backgroundColor = UIColor(Theme.sidebarBackground)
        topBarHeight = topBar.view.heightAnchor.constraint(equalToConstant: density.topBar)
        NSLayoutConstraint.activate([
            topBackground.topAnchor.constraint(equalTo: view.topAnchor),
            topBackground.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            topBackground.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            topBackground.bottomAnchor.constraint(equalTo: topBar.view.bottomAnchor),
            topBar.view.topAnchor.constraint(equalTo: corner.topAnchor),
            topBar.view.leadingAnchor.constraint(equalTo: corner.leadingAnchor),
            topBar.view.trailingAnchor.constraint(equalTo: corner.trailingAnchor),
            topBarHeight,
            s.view.topAnchor.constraint(equalTo: topBar.view.bottomAnchor),
            s.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            s.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            s.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            placeholderHost.view.topAnchor.constraint(equalTo: topBar.view.bottomAnchor),
            placeholderHost.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            placeholderHost.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            placeholderHost.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        observe()
        applyLayout(animated: false)
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        becomeFirstResponder()
    }

    override var canBecomeFirstResponder: Bool { true }

    /// What iPadOS's three-finger gestures undo and redo (T76); the 3D view and the panels find it through this controller.
    private(set) lazy var appUndo = AppUndoManager(self)
    override var undoManager: UndoManager? { appUndo }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layoutPluginPanels()
        let size = view.bounds.size
        guard size != win.windowSize, size.width > 0 else { return }
        if win.setSize(size) {
            log("window \(Int(size.width))×\(Int(size.height)) pt: \(win.tier) tier\(win.portraitShape ? ", portrait shape" : "")")
            applyLayout(animated: false)
        } else if split?.preferredPrimaryColumnWidth != sidebarWidth {
            applyLayout(animated: false)   // half of a narrower window is less than the user's width
        }
    }

    /// Rotation is a resize; the canvas presents in step with the transition (no stretched frame).
    override func viewWillTransition(to size: CGSize, with coordinator: any UIViewControllerTransitionCoordinator) {
        super.viewWillTransition(to: size, with: coordinator)
        canvas.animateResize(alongside: coordinator)
    }

    /// Whether the viewport draws toolpaths now (the scripted flow checks a stale plate's are hidden).
    private(set) var viewportShowsToolpaths = false

    private func observe() {
        win.$tab.removeDuplicates().sink { [weak self] tab in
            guard let self else { return }
            // After this change settles (a finished slice switches here with its result marked).
            if tab == .preview { DispatchQueue.main.async { self.app.showPreviewSlicingIfNeeded() } }
            DispatchQueue.main.async { self.applyLayout(animated: false) }
        }.store(in: &cancellables)
        // The viewport draws the current plate's toolpaths only while its result is valid. After an edit or
        // a setting change the core still holds the old paths, so the objects show instead (the desktop's
        // Preview after an invalidation) until the next slice of that plate is done.
        // T33: a tick's invalidation keeps the plate's toolpaths shown (previewKeptPlate).
        var resultShown = -1   // T56: the plate whose valid result Preview shows (-1: none)
        Publishers.CombineLatest4(win.$tab, app.$plateSliced, app.$currentPlate, app.$previewKeptPlate)
            .map { tab, sliced, plate, kept in PreviewMode(tab: tab == .preview, sliced: sliced || kept == plate, plate: plate) }
            .removeDuplicates()
            .sink { [weak self] m in
                // (win.tab still holds the old tab here: @Published sends before it sets.)
                guard let self else { return }
                if m.tab && !m.sliced { log("Preview: plate \(m.plate + 1) has no valid result, objects shown") }
                // T26 (core 041e321): `shown` tells the core's auto re-slice (Preferences > Auto slice after changes) that the
                // Preview tab shows, also while it draws the objects of a plate with no valid result (on NO, shown YES);
                // it replaces T34's slice.preview_shown.
                // T56, 2.5.1 Plater::select_plate in Preview: a plate with a valid result shows its G-code again
                // (update_gcode_result + reload_print), whichever control selected it (sidebar rows, plate menus).
                if m.tab && m.sliced {
                    if m.plate != resultShown { Task { await self.app.refreshPreview() } }
                    resultShown = m.plate
                } else { resultShown = -1 }
                canvas.viewport.setPreview(m.on, plate: m.plate, shown: m.tab)
                viewportShowsToolpaths = m.on
                canvas.setNeedsRedraw()
            }.store(in: &cancellables)
        // T72: the Design tab has the 3D view to itself (DesignPanel's own canvas)
        win.$tab.map { $0 == .design }.removeDuplicates().dropFirst().sink { [weak self] on in
            guard let self else { return }
            if on { self.win.gizmo = nil }
            Task { await self.app.design.show(on); self.canvas.setNeedsRedraw() }
        }.store(in: &cancellables)
        app.design.$enabled.dropFirst().sink { [weak self] on in
            if !on, self?.win.tab == .design { self?.win.tab = .prepare }
        }.store(in: &cancellables)
        Publishers.CombineLatest3(win.$tier, win.$sidebarShown, win.$sidebarPinned).dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.applyLayout(animated: true) }
        }.store(in: &cancellables)
        DensityModel.shared.$current.removeDuplicates().dropFirst().sink { [weak self] d in
            log("density: \(d.isMac ? "Mac" : "touch")")
            DispatchQueue.main.async { self?.applyLayout(animated: true) }
        }.store(in: &cancellables)
        Publishers.CombineLatest(app.$projectName, app.$projectDirty).removeDuplicates { $0 == $1 }
            .sink { [weak self] in self?.updateWindowTitle($0, dirty: $1) }.store(in: &cancellables)
        app.redraw.sink { [weak self] in self?.canvas.setNeedsRedraw() }.store(in: &cancellables)
        app.$viewOptions.sink { [weak self] o in self?.canvas.applyGraphics(o["graphics"] as? [String: Any] ?? [:]) }.store(in: &cancellables)
        app.tabRequest.sink { [weak self] in if let self, self.isActiveWindow { self.openTab($0) } }.store(in: &cancellables)
        app.objectsRequest.sink { [weak self] in if let self, self.isActiveWindow { self.win.processObjectsMode = true } }.store(in: &cancellables)
        app.plugins.request.sink { [weak self] in self?.pluginEvent($0.0, $0.1) }.store(in: &cancellables)   // T78
        app.plugins.$progress.map { !$0.isEmpty }.removeDuplicates().sink { [weak self] in self?.showPluginProgress($0) }.store(in: &cancellables)
        app.plugins.$pages.dropFirst().sink { [weak self] in self?.pluginPagesChanged($0) }.store(in: &cancellables)
        app.speedDialRequest.sink { [weak self] in self?.speedDialEvent($0.0, $0.1) }.store(in: &cancellables)
        app.$alert.compactMap { $0 }.sink { [weak self] in self?.show($0) }.store(in: &cancellables)
        app.$hostCredsMessage.sink { [weak self] in self?.showHostCreds($0) }.store(in: &cancellables)
        observeCloud()
        observeRestore()
        observeQuestions()
        installDropTarget()
        app.$unsavedSwitch.compactMap { $0 }.sink { [weak self] in self?.askUnsaved($0) }.store(in: &cancellables)
        // T34: the all-plates stats window after a Slice all started from its item, once every plate is sliced
        app.$allPlatesStats.removeDuplicates().sink { [weak self] s in
            guard let self, self.allPlatesStatsPending, !self.app.slice.isRunning else { return }
            if s.opens { self.allPlatesStatsPending = false; DispatchQueue.main.async { self.showAllPlatesStats() } }
            else if s.state == "failed" { self.allPlatesStatsPending = false }
        }.store(in: &cancellables)
        app.$slice.removeDuplicates().sink { [weak self] s in
            // The desktop switches to Preview when a slice finishes (not when another window shows it already).
            if s == .done, let self, self.isActiveWindow, self.win.tab == .prepare { self.openTab(.preview) }
        }.store(in: &cancellables)
        // A window that is not key (another Stage Manager window is active) draws at a low rate.
        for (name, key) in [(UIWindow.didBecomeKeyNotification, true), (UIWindow.didResignKeyNotification, false)] {
            NotificationCenter.default.publisher(for: name).sink { [weak self] n in
                guard let self, (n.object as? UIWindow) === self.view.window else { return }
                if key { self.markActiveWindow() }
                self.canvas.setKeyWindow(key)
            }.store(in: &cancellables)
        }
    }

    /// Applies the tier and the sidebar state to the split view.
    private func applyLayout(animated: Bool) {
        guard let s = split, !applyingLayout else { return }
        applyingLayout = true
        defer { applyingLayout = false }
        let canvasTab = win.isCanvasTab
        topBarHeight.constant = density.topBar
        let width = sidebarWidth
        if s.preferredPrimaryColumnWidth != width {
            // A new width alone (touch 320 ↔ Mac 300) left the shown column at its old width,
            // slid left under the canvas: the sidebar's left edge was cut off. Lay it out again.
            setColumnWidth(s, width)
            s.view.setNeedsLayout()
            s.view.layoutIfNeeded()
        }
        placeholderHost.view.isHidden = canvasTab
        s.view.isHidden = !canvasTab
        canvasController.refreshToolbar()
        // The sidebar column has a bar (title + Done) only as the collapsed layout's sidebar page.
        sidebarController.navigationController?.setNavigationBarHidden(!s.isCollapsed, animated: false)
        sidebarHandle.isHidden = s.isCollapsed || !canvasTab
        guard !s.isCollapsed else { setCanvasOverlayInset(0); return }
        let tile = win.tier == .wide || win.sidebarPinned
        s.preferredSplitBehavior = tile ? .tile : .overlay
        let mode: UISplitViewController.DisplayMode =
            win.sidebarShown && canvasTab ? (tile ? .oneBesideSecondary : .oneOverSecondary) : .secondaryOnly
        let inset = mode == .oneOverSecondary ? width : 0
        guard s.preferredDisplayMode != mode || s.displayMode != mode else {
            setCanvasOverlayInset(inset)
            sidebarHandle.place(edge: width, shown: mode != .secondaryOnly)
            return
        }
        if animated {
            UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) {
                s.preferredDisplayMode = mode
                self.setCanvasOverlayInset(inset)
                self.sidebarHandle.place(edge: width, shown: mode != .secondaryOnly)
            }
        } else {
            s.preferredDisplayMode = mode
            setCanvasOverlayInset(inset)
            sidebarHandle.place(edge: width, shown: mode != .secondaryOnly)
        }
        canvas.setNeedsRedraw()
    }

    /// The sidebar's width in this window: the user's own, else the density's (320 pt touch, 300 pt Mac).
    var sidebarWidth: CGFloat { win.sidebarWidth(standard: density.sidebarWidth) }
    let sidebarHandle = SidebarResizeHandle()

    /// The handle's drag, double tap (nil: the standard width) and accessibility steps.
    func resizeSidebar(_ width: CGFloat?, save: Bool) {
        win.setSidebarWidth(width, save: save)
        applyLayout(animated: false)
        if save { log("sidebar width \(Int(sidebarWidth)) pt\(width == nil ? " (standard)" : "")") }
    }

    /// The column at exactly this width: the system's own divider has no range left, only the handle resizes.
    private func setColumnWidth(_ s: UISplitViewController, _ width: CGFloat) {
        s.minimumPrimaryColumnWidth = min(width, s.minimumPrimaryColumnWidth)
        s.maximumPrimaryColumnWidth = max(width, s.maximumPrimaryColumnWidth)
        s.preferredPrimaryColumnWidth = width
        s.minimumPrimaryColumnWidth = width
        s.maximumPrimaryColumnWidth = width
    }

    /// The unpinned sidebar slides over the canvas (portrait, medium tier) and covered the left of
    /// the canvas toolbar (Add, Add plate, Auto orient) and the floating panels. The canvas column's
    /// safe area starts after the sidebar instead: the bar items and the panels move right of it,
    /// what does not fit goes into the toolbar's » overflow, and the 3D view still fills the column.
    /// T78: the plugins' windows, dock panels and progress card of this window (UI/PluginWindows.swift).
    var pluginWindows: [Int: PluginHTMLController] = [:]
    lazy var pluginDocks = PluginDocks(canvas: canvasController)
    var pluginProgress: UIViewController?

    private func setCanvasOverlayInset(_ left: CGFloat) {
        let host: UIViewController = canvasController.navigationController ?? canvasController
        guard host.additionalSafeAreaInsets.left != left else { return }
        host.additionalSafeAreaInsets.left = left
        host.view.layoutIfNeeded()
    }

    /// Shows or hides the sidebar: in the collapsed (single-column) split view this moves
    /// between the canvas and the sidebar page.
    func toggleSidebar() {
        guard let s = split else { return }
        if s.isCollapsed {
            s.show(sidebarIsFront ? .secondary : .primary)
        } else {
            win.toggleSidebar()
        }
    }

    var sidebarIsFront: Bool {
        guard let s = split, s.isCollapsed, let nav = s.viewController(for: .primary)?.navigationController else { return false }
        return nav.topViewController === sidebarController
    }

    // MARK: UISplitViewControllerDelegate

    func splitViewController(_ svc: UISplitViewController,
                             topColumnForCollapsingToProposedTopColumn proposedTopColumn: UISplitViewController.Column) -> UISplitViewController.Column {
        .secondary   // a narrow window opens on the canvas; the sidebar is one step back
    }

    func splitViewControllerDidCollapse(_ svc: UISplitViewController) {
        log("split view collapsed (compact width)")
        sidebarController.navigationItem.rightBarButtonItem = UIBarButtonItem(systemItem: .done, primaryAction: UIAction { [weak self] _ in
            self?.split?.show(.secondary)
        })
        sidebarController.navigationController?.setNavigationBarHidden(false, animated: false)
        // A drag on the 3D view that moves no camera (right button set to None) must not go back to the sidebar page:
        // only the edge swipe and the toolbar's button do.
        sidebarController.navigationController?.interactiveContentPopGestureRecognizer?.isEnabled = false
        canvasController.refreshToolbar()
    }

    func splitViewControllerDidExpand(_ svc: UISplitViewController) {
        log("split view expanded")
        sidebarController.navigationItem.rightBarButtonItem = nil
        sidebarController.navigationController?.setNavigationBarHidden(true, animated: false)
        DispatchQueue.main.async { self.applyLayout(animated: false) }
    }

    func splitViewController(_ svc: UISplitViewController, willChangeTo displayMode: UISplitViewController.DisplayMode) {
        // Keep the model in step when the system changes the mode (tap outside an overlay, swipe).
        guard !applyingLayout, !svc.isCollapsed else { return }
        let shown = displayMode != .secondaryOnly
        if shown != win.sidebarShown { DispatchQueue.main.async { self.win.sidebarShown = shown } }
    }

    // MARK: Alerts

    private func show(_ info: AlertInfo) {
        guard isActiveWindow, !presentingAlert else { return }
        presentingAlert = true
        let a = UIAlertController(title: info.title, message: info.message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.presentingAlert = false
            self?.app.alert = nil
        })
        // Waits out a closing sheet; if UIKit still drops it, later alerts must not stay blocked.
        presentWhenFree(a) { [weak self] in
            self?.presentingAlert = false
            self?.app.alert = nil
        }
    }

    func resetAlertState() { presentingAlert = false }

    /// T21: Home's recent card (2.5.1 home.js OnOpenRecentFile -> MainFrame::open_recent_project): the core opens a
    /// file that is there (asking about unsaved work first, as load_project does) and asks its own 'Error' message
    /// question "The project is no longer available." for a gone one, whose card stays (T44, as 2.5.1). `notice`: an
    /// older core's answer for a gone file.
    func openRecentFromHome(_ path: String) async {
        let r = await app.homeMessage("homepage_open_recentfile", path: path)
        let notice = JSON.string(r, "notice")
        if !notice.isEmpty { app.alert = AlertInfo(title: "Error", message: notice); return }
        if JSON.string(r, "action") == "open" { perform(.openProject); return }   // T44: no path: the Open dialog
        guard JSON.string(r, "action") == "open_recent" else { return }
        let target = JSON.string(r, "path", path)
        openTab(.prepare)
        await app.openRecentPath(target)   // T29 (c): the core asks the save question
    }

    /// T44: Home's New Project and Open Project (GUI_App::handle_web_request): the core answers `new` or `open`, or
    /// while it slices shows "new or open project file is not allowed during the slicing process!" and answers nothing.
    func homeTile(_ command: String) async {
        if app.engine.isMock { perform(command == "homepage_newproject" ? .newProject : .openProject); return }
        switch JSON.string(await app.homeMessage(command), "action") {
        case "new": perform(.newProject)   // it shows Prepare unless the save question was cancelled
        case "open": perform(.openProject)
        default: break
        }
    }

    /// 2.5.1 MainFrame::update_title: the project's name, "*" before it while it has unsaved changes (the window's name
    /// in the app switcher and Stage Manager).
    func updateWindowTitle(_ name: String? = nil, dirty: Bool? = nil) {
        viewIfLoaded?.window?.windowScene?.title = ((dirty ?? app.projectDirty) ? "*" : "") + (name ?? app.projectName)
    }

    /// "Generate API Key"'s two messages in turn (2.5.1 PhysicalPrinterDialog). A UIKit alert: the next one is
    /// drawn only once the shown one has gone (a SwiftUI alert re-shown while closing stayed on screen).
    private func showHostCreds(_ m: AppModel.HostMessage?) {
        guard isActiveWindow else { return }
        if let a = hostCredsAlert { hostCredsAlert = nil; if a.presentingViewController != nil { a.dismiss(animated: false) } }
        guard let m else { return }
        let a = UIAlertController(title: m.title, message: m.message, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .default) { [weak self] _ in
            self?.hostCredsAlert = nil
            self?.app.answerHostCreds()
        })
        hostCredsAlert = a
        presentWhenFree(a, still: { [weak self, weak a] in a != nil && self?.hostCredsAlert === a })
    }

    /// The desktop's unsaved-changes question before switching presets.
    private func askUnsaved(_ p: AppModel.PendingSwitch) {
        guard isActiveWindow else { return }
        let a = UIAlertController(title: "Unsaved Changes",
                                  message: "The \(p.kind.title.lowercased()) preset “\(p.current)” has unsaved changes. Discard them and switch to “\(p.name)”?",
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Discard", style: .destructive) { [weak self] _ in self?.app.resolveUnsaved(p, discard: true) })
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { [weak self] _ in self?.app.resolveUnsaved(p, discard: false) })
        topPresenter.present(a, animated: true)
    }

    var topPresenter: UIViewController {
        var p: UIViewController = self
        while let next = p.presentedViewController { p = next }
        return p
    }

    // MARK: Pickers (iCloud Drive folder, import)

    func presentFolderPicker() {
        let p = UIDocumentPickerViewController(forOpeningContentTypes: [.folder])
        p.delegate = self
        p.directoryURL = app.drive.root
        pickerPurpose = .folder
        presentWhenFree(p)
    }

    func presentImportPicker() {
        let p = DriveFolder.modelPicker()
        p.allowsMultipleSelection = true
        p.delegate = self
        p.directoryURL = app.drive.folder(.models)
        pickerPurpose = .threeDContent
        replacePick = nil
        loadPartType = nil
        topPresenter.present(p, animated: true)
    }

    /// T42: File > Import > Import Configs (2.5.1 MainFrame::load_config_file): "Config files" .json, .zip,
    /// .orca_printer, .orca_filament, several at once, copied in.
    func presentConfigsPicker() {
        let types = DriveFolder.types(for: ["json", "zip", "orca_printer", "orca_filament"])
        let p = UIDocumentPickerViewController(forOpeningContentTypes: types.isEmpty ? [.data] : types, asCopy: true)
        p.allowsMultipleSelection = true
        p.delegate = self
        configsPick = true
        topPresenter.present(p, animated: true)
    }

    /// T42: File > Import > Import ZIP Archive (2.5.1 Plater::import_zip_archive, GUI_App::import_zip): one .zip,
    /// copied in, then its "Archive preview" (FileArchiveDialog) and the ticked models loaded (preview_zip_archive).
    func presentZipPicker() {
        let p = UIDocumentPickerViewController(forOpeningContentTypes: [.zip], asCopy: true)
        p.delegate = self
        p.directoryURL = app.drive.folder(.models)
        zipPick = true
        topPresenter.present(p, animated: true)
    }

    /// `zip.list` -> the sheet; Open -> `zip.extract` with the ticked entries (the core unzips them to its temporary
    /// folder and loads them as project.load does).
    func importZip(_ url: URL) async {
        guard let r = await app.run(Cmd.zipList, ["path": url.path]) else { return }
        showSheet(ArchivePreviewSheet(reply: r) { [weak self] picked in
            guard let self else { return }
            // The sheet goes before the load (its own dismiss could be lost to the tab change and the busy state).
            var p = self.presentedViewController
            while let c = p, c.view.accessibilityIdentifier != "archivePreview" { p = c.presentedViewController }
            p?.dismiss(animated: true)
            guard !picked.isEmpty else { return }
            Task {
                try? await Task.sleep(for: .milliseconds(400))
                self.openTab(.prepare)
                _ = await self.app.run(Cmd.zipExtract, ["path": url.path, "entries": picked], busy: true)
            }
        }, id: "archivePreview")
    }

    /// T42 File > Export > Export Preset Bundle (2.5.1 MainFrame::export_config: ExportConfigsDialog) on `bundle.state`.
    func showExportConfigs() async {
        guard let r = await app.run(Cmd.bundleState) else { return }
        showSheet(ExportConfigsSheet(reply: r) { [weak self] in
            guard let self else { return nil }
            return await FolderPicker.choose(over: self.topPresenter, start: self.app.drive.folder(.presets))
        }, id: "exportConfigs")
    }

    /// T42 File > Publish 3MF... (2.5.1 MainFrame::publish_project: PublishSettingsDialog) on `publish.open` with the
    /// app's settings pages.
    func showPublish() async {
        let store = app.settings
        await store.loadAll()
        let args: [String: Any] = ["print": PublishSheet.pages(store.pages[.print] ?? []),
                                   "filament": PublishSheet.pages(store.pages[.filament] ?? []),
                                   "printer": PublishSheet.pages(store.pages[.printer] ?? [])]
        guard let r = await app.run(Cmd.publishOpen, args) else { return }
        showSheet(PublishSheet(reply: r), id: "publish3mf", style: .pageSheet)
    }

    /// load_config_file after the picker: PresetBundle::import_presets (a name already taken asks 2.5.1's
    /// "Overwrite config" question, No / Yes / No to All / Yes to All), then its "Import result" message.
    func importConfigs(_ urls: [URL]) async {
        guard let r = await app.run(Cmd.configsImport, ["paths": urls.map(\.path)]) else { return }
        await app.refreshPresets()
        app.alert = AlertInfo(title: JSON.string(r, "caption", "Import result"), message: JSON.string(r, "message"))
    }

    /// File ▸ Open Project and Home's button. The desktop's chooser takes only a .3mf; here it is the one button on Home, so
    /// a model works too and is imported, as when it is opened from Files (`openExternal`).
    func presentProjectPicker() {
        let p = DriveFolder.modelPicker()
        p.delegate = self
        p.directoryURL = app.drive.folder(.projects)
        pickerPurpose = .data
        topPresenter.present(p, animated: true)
    }

    /// File ▸ Save Project as: the name, then the 3MF goes to "OrcaSlicer for iPad/Projects".
    private func askProjectName() {
        let a = UIAlertController(title: "Save Project as", message: nil, preferredStyle: .alert)
        a.addTextField { [weak self] t in t.text = self?.app.projectName; t.clearButtonMode = .whileEditing }
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.addAction(UIAlertAction(title: "Save", style: .default) { [weak self, weak a] _ in
            let name = a?.textFields?.first?.text ?? ""
            Task { await self?.app.saveProject(as: name.isEmpty ? nil : name) }
        })
        topPresenter.present(a, animated: true)
    }

    /// Replace with 3D file / Replace all with 3D files (Plater::replace_with_stl, replace_all_with_stl): a model
    /// file or a folder, read from a copy in the app's caches (the core keeps the path as the volume's source).
    func presentReplacePicker(all: Bool) {
        let p = all ? UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false) : DriveFolder.modelPicker()
        p.delegate = self
        p.directoryURL = app.drive.folder(.models)
        pickerPurpose = nil
        loadPartType = nil
        replacePick = all ? .all : .one
        topPresenter.present(p, animated: true)
    }

    enum ReplacePick { case one, all }
    private var replacePick: ReplacePick?
    /// T35: the volume type a Load… picker adds (menu.run add:<type>:load → {ui: "load_part", type}).
    private var loadPartType: String?

    /// Add Part / Negative Part / Modifier / Support Blocker / Support Enforcer ▸ Load… (ObjectList::load_subobject): model
    /// files, several at once, added to the selected object as volumes of that type (object.load_part).
    func presentLoadPartPicker(type: String) {
        let p = DriveFolder.modelPicker()
        p.allowsMultipleSelection = true
        p.delegate = self
        p.directoryURL = app.drive.folder(.models)
        pickerPurpose = nil
        replacePick = nil
        loadPartType = type
        topPresenter.present(p, animated: true)
    }

    /// object.replace {path} or object.replace_all {dir, dir_name} on a copy of `url`; Replace all shows the
    /// core's report (✔ Replaced / ✖ Skipped per volume) as the desktop's "Replaced volumes" message box.
    func replaceFrom(_ url: URL, all: Bool) async {
        if !all {   // an import like any other, so Reload from disk finds the new file's document
            do { _ = await app.run("object.replace", ["path": try await app.drive.importToWorkingCopy(url).path]) } catch { app.report(error) }
            return
        }
        let fm = FileManager.default
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Replace")
        let copy = cache.appendingPathComponent(url.lastPathComponent)
        do {
            try fm.createDirectory(at: cache, withIntermediateDirectories: true)
            try? fm.removeItem(at: copy)
            try fm.copyItem(at: url, to: copy)
        } catch { app.report(EngineError(kind: "Replace", message: error.localizedDescription)); return }
        guard let r = await app.run("object.replace_all", ["dir": copy.path, "dir_name": url.lastPathComponent]) else { return }
        app.alert = AlertInfo(title: JSON.string(r, "caption"), message: JSON.string(r, "message"))
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        configsPick = false
        zipPick = false
        replacePick = nil
        loadPartType = nil
        pickerPurpose = nil
    }

    /// The picked files OrcaSlicer can import; the others are named in an alert. nil: none.
    private func importable(_ urls: [URL]) -> [URL]? {
        let files = urls.filter(DriveFolder.canImport), others = urls.filter { !DriveFolder.canImport($0) }
        if !others.isEmpty { app.report(EngineError(kind: "Open", message: "OrcaSlicer can't open \(others.map(\.lastPathComponent).joined(separator: ", ")).")) }
        return files.isEmpty ? nil : files
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        if configsPick {
            configsPick = false
            if !urls.isEmpty { Task { await importConfigs(urls) } }
            return
        }
        if zipPick {
            zipPick = false
            if let url = urls.first { Task { await importZip(url) } }
            return
        }
        if let t = loadPartType {
            loadPartType = nil
            if let files = importable(urls) { Task { await app.loadParts(files, type: t) } }
            return
        }
        if let r = replacePick {
            replacePick = nil
            if let url = r == .all ? urls.first : importable(urls)?.first { Task { await replaceFrom(url, all: r == .all) } }
            return
        }
        if pickerPurpose == .data {
            openExternal(urls)
        } else if pickerPurpose == .folder, let url = urls.first {
            do {
                try app.drive.adopt(url)
                app.toast("Folder: \(app.drive.displayPath)")
            } catch { app.report(EngineError(kind: "Folder", message: error.localizedDescription)) }
        } else if let files = importable(urls) {
            openTab(.prepare)
            Task { await app.importFiles(files, asImport: true) }
        }
        pickerPurpose = nil
    }

    // MARK: Menu commands (menu bar, ≡ menu, keyboard)

    @objc func performMenuAction(_ sender: Any?) {
        guard let raw = (sender as? UICommand)?.propertyList as? String, let a = MenuAction(rawValue: raw), !dialogHasKeys, !keyIsDialogs else { return }
        menuCommand(a)
    }

    override func cut(_ sender: Any?) { menuCommand(.cut) }
    override func copy(_ sender: Any?) { menuCommand(.copy) }
    override func paste(_ sender: Any?) { menuCommand(.paste) }
    override func delete(_ sender: Any?) { menuCommand(.deleteSelected) }
    override func selectAll(_ sender: Any?) { menuCommand(.selectAll) }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(performMenuAction(_:)) { return true }
        if let a = MenuAction.allCases.first(where: { $0.selector == action && $0.selector != #selector(performMenuAction(_:)) }) {
            return !dialogHasKeys && (isEnabled(a) || listTakes(a))
        }
        return super.canPerformAction(action, withSender: sender)
    }

    override func validate(_ command: UICommand) {
        super.validate(command)
        guard let raw = command.propertyList as? String, let a = MenuAction(rawValue: raw) else { return }
        command.attributes = !dialogHasKeys && (isEnabled(a) || listTakes(a)) ? [] : [.disabled]
        if a.isToggle {
            let o = app.viewOptions
            switch a {
            case .perspective: command.state = JSON.bool(o, "use_perspective_camera", true) ? .on : .off
            case .orthogonal: command.state = JSON.bool(o, "use_perspective_camera", true) ? .off : .on
            case .autoPerspective: command.state = JSON.bool(o, "auto_perspective") ? .on : .off
            case .showBeltRaw: command.state = app.preview.beltDesigned == false ? .on : .off
            default: command.state = a.viewKey.map { JSON.bool(o, $0) } == true ? .on : .off
            }
        }
    }

    /// The menu bar's File > Recent files: the bar belongs to every window, so the one in use fills it and opens the pick.
    override func provider(for element: UIDeferredMenuElement) -> UIDeferredMenuElement.Provider? {
        guard element.identifier == MenuSpec.recentID else { return super.provider(for: element) }
        return UIDeferredMenuElement.Provider { [weak self] done in
            guard let self, !self.dialogHasKeys else { return done([]) }
            done(MenuSpec.recentActions(self.actions))
        }
    }

    func isEnabled(_ a: MenuAction) -> Bool {
        let canvasTab = win.isCanvasTab, prepare = win.tab == .prepare
        // A view flag the core reports (view.options): on the canvas tabs; the G-code window in Preview;
        // the IDEX/IQEX toolhead in Preview on an IDEX/IQEX printer (MainFrame: is_imex).
        if let key = a.viewKey {
            guard app.viewOptions[key] != nil else { return false }
            switch a {
            case .showGcodeWindow: return win.tab == .preview
            case .showIdexToolhead: return win.tab == .preview && JSON.bool(app.viewOptions, "is_imex")
            default: return canvasTab
            }
        }
        switch a {
        case .setupWizard, .showConfigFolder, .troubleshoot, .networkTest, .tipOfTheDay: return true
        case .showBeltRaw: return win.tab == .preview && app.preview.beltDesigned != nil   // GCodeViewer::is_belt_view
        case .benchmark: return app.help.benchmark == nil
        case .about, .preferences, .changeFolder, .newWindow, .keyboardShortcuts, .printHostQueue, .collapseSidebar, .switchView:
            return true
        // 2.5.1 MainFrame::can_start_new_project, can_open_project, can_add_models: not while slicing
        case .newProject, .openProject: return !app.slice.isRunning
        case .importModel, .importZip: return !app.slice.isRunning && !app.onlyGcode
        // can_save, can_save_as: a project of only information or attached files too, not a previewed G-code file
        case .saveProject: return (app.hasObjects || app.projectDirty) && !app.busy && !app.onlyGcode
        case .saveProjectAs: return !app.busy && !app.onlyGcode
        case .publish3mf: return app.hasObjects && !app.busy   // 2.5.1: enabled as Export 3MF (can_export_model)
        case .plugins: return !app.engine.isMock
        case .presetBundle, .importConfigs, .exportPresetBundle, .speedDial: return true   // 2.5.1: Import Configs and Export Preset Bundle always enabled
        case .migrateFilamentPresets: return true   // 2.5.1: a plain menu item, always enabled
        case .syncPresets: return app.cloud.loggedIn && !app.cloud.stealth && !app.cloud.syncing
        case .slicePlate, .sliceAll: return app.hasObjects && !app.slice.isRunning   // one plate in round 2
        case .exportGcode, .exportSlicedFile: return app.plateSliced && !app.busy
        case .sendGcode: return app.plateSliced && !app.busy && app.hasPhysicalPrinter
        // MainFrame Shortcut::PrintPlate (⌘⇧G): with no Bambu network or printer agents, the desktop sends the G-code
        // (EVT_GLTOOLBAR_SEND_GCODE), the app's Print button with a physical printer.
        case .printPlate: return isEnabled(.sendGcode)
        case .undo: return win.tab == .design ? app.design.canUndo : app.canUndo && prepare
        case .redo: return win.tab == .design ? app.design.canRedo : app.canRedo && prepare
        case .deleteSelected where win.tab == .design: return app.design.canDelete
        case .deleteSelected, .cloneSelected, .addInstance: return app.hasSelection && prepare
        case .deleteAll, .selectAll: return app.hasObjects && prepare
        case .deselectAll: return app.hasSelection && prepare || win.sectionPanel   // Esc closes the section view's panel first
        case .viewDefault, .viewTop, .viewBottom, .viewFront, .viewRear, .viewLeft, .viewRight, .viewPlate, .zoomIn, .zoomOut,
             .zoomToSelection, .perspective, .orthogonal, .autoPerspective:
            return canvasTab
        case .cut, .copy: return app.hasSelection && prepare
        case .paste: return app.canPaste && prepare
        case .selectAllPlates: return app.hasObjects && prepare
        case .duplicatePlate: return prepare && app.canAddPlate   // PartPlateList's maximum (plates_max)
        case .exportAllOneSTL, .exportAllSTLs, .exportAllOneDRC, .exportAllDRCs, .exportGeneric3mf: return app.hasObjects && !app.busy
        case .exportAllSliced: return app.plateSliced && !app.busy
        // 2.5.1 can_export_toolpaths: the Preview shown and loaded, with toolpaths
        case .exportToolpathsOBJ: return win.tab == .preview && app.plateSliced && !app.busy
        // 2.5.1 MainFrame: every Calibration item, the guide too, only on the Prepare tab
        case .calTemperature, .calMaxFlow, .calPressureAdvance, .calFlowRatio, .calRetraction, .calCornering, .calInputShapingFreq,
             .calInputShapingDamp, .calVFA, .calGuide: return prepare
        default: return false   // later rounds; dimmed, never hidden
        }
    }

    func perform(_ a: MenuAction) {
        markActiveWindow()
        guard isEnabled(a) else { return }
        switch a {
        case .about: showAbout()
        case .preferences: showPreferences()
        case .changeFolder: presentFolderPicker()
        case .newWindow:
            UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(role: .windowApplication)) { error in
                log("new window: \(error.localizedDescription)")
            }
        case .newProject: app.newProject(askProject: true)   // T40: the core asks (2.5.1 close_with_confirm, "Remember my choice.")
        case .importModel: presentImportPicker()
        case .showBeltRaw: toggleBeltRaw()
        case .openProject: presentProjectPicker()   // T29 (c): the file first, then the core's save question (2.5.1 load_project)
        case .saveProject: Task { await app.saveProject() }
        case .saveProjectAs: askProjectName()
        case .speedDial: Task { await openSpeedDial() }   // T25 2.5.1 MainFrame (Mac: File menu) open_speed_dial
        case .presetBundle:   // 2.5.1 PresetBundleDialog: the core's web page (webdialog.open preset_bundle); the mock keeps the list
            if app.engine.isMock { showSheet(PresetBundleView(), id: "presetBundle") }
            else { Task { await WebDialogController.present("preset_bundle", app: app, over: self, id: "presetBundle") } }
        case .plugins: Task { await WebDialogController.present("plugins", app: app, over: self, id: "plugins") }   // T78 open_plugins_dialog
        case .importConfigs: presentConfigsPicker()
        case .importZip: presentZipPicker()
        case .exportPresetBundle: Task { await showExportConfigs() }
        case .publish3mf: Task { await showPublish() }
        case .syncPresets: Task { await app.cloud.syncPresets() }
        case .slicePlate, .sliceAll: win.tab = win.tab == .preview ? .preview : .prepare; app.slicePlate(all: a == .sliceAll)
        case .exportGcode: Task { await app.exportGcode() }
        case .exportSlicedFile: Task { await app.exportSlicedFile() }
        case .sendGcode, .printPlate: showSheet(SendDialogView(), id: "sendDialog")
        case .calTemperature: showCalibration("temp")
        case .calMaxFlow: showCalibration("max_flowrate")
        case .calPressureAdvance: showCalibration("pa")
        case .calFlowRatio: showCalibration("flowrate")
        case .calRetraction: showCalibration("retraction")
        case .calCornering: showCalibration("cornering")
        case .calInputShapingFreq: showCalibration("is_freq")
        case .calInputShapingDamp: showCalibration("is_damp")
        case .calVFA: showCalibration("vfa")
        case .calGuide: UIApplication.shared.open(URL(string: "https://www.orcaslicer.com/wiki/calibration_guide")!)
        case .undo: if win.tab == .design { app.design.undo() } else { app.undo() }
        case .redo: if win.tab == .design { app.design.undo(redo: true) } else { app.redo() }
        // GLGizmoMeasure::gizmo_event Delete: Restart selection, not a delete, while Measure is open
        case .deleteSelected where win.tab == .design: _ = app.design.key(.keyboardDeleteOrBackspace)   // the menu holds the key
        case .deleteSelected: if win.gizmo == "Measure" || win.gizmo == "Assemble" { MeasurePanelView.command(app, ["what": "reset_all"]) } else { app.deleteSelected() }
        case .deleteAll: app.deleteAll()
        case .cloneSelected: askCloneCount()
        case .duplicatePlate: app.act("plate.duplicate", ["plate": app.currentPlate])
        case .addInstance: app.addInstance()
        case .selectAll: app.selectAll()
        case .selectAllPlates: app.selectAll(allPlates: true)
        case .cut: app.clipboard(Cmd.clipboardCut)
        case .copy: app.clipboard(Cmd.clipboardCopy)
        case .paste: app.clipboard(Cmd.clipboardPaste)
        case .zoomToSelection: canvas.zoom(to: app.hasSelection ? "selection" : "all")
        case .perspective: app.setViewOption("use_perspective_camera", true)
        case .orthogonal: app.setViewOption("use_perspective_camera", false)
        case .autoPerspective: app.setViewOption("auto_perspective", !JSON.bool(app.viewOptions, "auto_perspective"))
        case _ where a.viewKey != nil:
            let key = a.viewKey!
            app.setViewOption(key, !JSON.bool(app.viewOptions, key))
        case .exportAllOneSTL: Task { await app.exportModels(Cmd.exportSTL) }
        case .exportAllSTLs: Task { await app.exportModels(Cmd.exportSTL, multi: true) }
        case .exportAllOneDRC: Task { await app.exportModels(Cmd.exportSTL, format: "drc") }
        case .exportAllDRCs: Task { await app.exportModels(Cmd.exportSTL, format: "drc", multi: true) }
        case .exportGeneric3mf: Task { await app.exportModels(Cmd.exportGeneric3mf) }
        case .exportAllSliced: Task { await app.exportAllSliced() }
        case .exportToolpathsOBJ: Task { await app.exportToolpathsOBJ() }
        // Measure's Esc drops the last feature first (gizmo_event Escape); with none picked it falls through
        case .deselectAll:
            if win.sectionPanel { win.sectionPanel = false } else if !((win.gizmo == "Measure" || win.gizmo == "Assemble") && MeasurePanelView.escape(app)) { app.deselectAll() }
        case .viewDefault: canvas.setView("topfront"); canvas.zoom(to: "plate")   // MainFrame: select_view("plate") + zoom_to_bed
        case .viewTop: canvas.setView("top")
        case .viewBottom: canvas.setView("bottom")
        case .viewFront: canvas.setView("front")
        case .viewRear: canvas.setView("rear")
        case .viewLeft: canvas.setView("left")
        case .viewRight: canvas.setView("right")
        case .viewPlate: canvas.zoom(to: "plate_view")   // MainFrame ViewPlate: the plate centre, top-front, distance kept (core 09:25)
        // Camera::update_zoom(±1) from the I / O keys: zoom / (1 ∓ 0.1), ×1.11 in and ×0.91 out
        case .zoomIn: canvas.zoomStep(1 / 0.9)
        case .zoomOut: canvas.zoomStep(1 / 1.1)
        case .switchView: win.tab = win.tab == .preview ? .prepare : .preview
        case .collapseSidebar: toggleSidebar()
        case .keyboardShortcuts: showShortcuts()
        // 2.5.1 check_legacy_user_filament_presets(true): the core asks its own `message` questions
        case .migrateFilamentPresets: Task { await app.migrateLegacyPresets(byUser: true) }
        case .printHostQueue: showSheet(UploadQueueView(), id: "uploadQueue", style: .pageSheet)
        case .setupWizard: showSetupWizard()
        case .showConfigFolder: showSheet(ConfigFolderView(root: app.drive.dataDir), id: "configFolder", style: .pageSheet)
        case .troubleshoot: showSheet(TroubleshootSheet(), id: "troubleshoot", style: .pageSheet)
        case .networkTest: showSheet(NetworkTestSheet(help: app.help), id: "networkTest", style: .pageSheet)
        case .benchmark: app.help.startBenchmark()
        case .tipOfTheDay:   // the window is drawn over the 3D view
            if !win.isCanvasTab { win.tab = .prepare }
            app.help.showTip()
        default: break
        }
    }

    /// Edit ▸ Clone Selected: 2.5.1's CloneDialog, from the core (menu.run {id: "clone"}, the same path as the
    /// object menu's Clone).
    private func askCloneCount() { runMenu("clone") }

    /// The clone dialog's OK with `text` copies and no arrange (the scripted flow's answer).
    func cloneAnswered(_ text: String) {
        guard let n = Int(text.trimmingCharacters(in: .whitespaces)), n >= 1 else { return }
        runMenu("clone", ["value": min(n, 1000), "arrange": false])
    }

    /// Arrow keys on the canvas (GLCanvas3D::apply_selection_move): 10 mm, Shift 1 mm; with ⌘
    /// (the desktop's Ctrl) along the camera's screen axes.
    func arrowMove(_ dir: [Double], shift: Bool, command: Bool) {
        app.moveSelection(dir: dir, slow: shift, camera: command)
    }

    /// The legend's controls (view type, a line type's or an option's visibility, the time mode):
    /// the core applies them to the viewer, then the legend reloads from preview.info.
    /// PartPlate's icons: Delete plate, Auto orient and Arrange this plate, Lock / Unlock, Plate Settings,
    /// Move plate to the front.
    func plateIcon(_ icon: String, plate: Int) {
        log("plate icon \(icon) on plate \(plate + 1)")
        switch icon {
        case "close": app.deletePlate(plate)
        case "orient": app.orient(plate: plate)
        case "arrange": app.arrange(plate: plate)
        case "lock": app.lockPlate(plate, !(app.plates.indices.contains(plate) && app.plates[plate].locked))
        case "settings": showSheet(PlateSettingsSheet(plate: plate), id: "plateSettings")
        case "filament_map": Task { await showFilamentMap(plate: plate) }
        case "move_front": app.act("plate.move_front", ["plate": plate])
        case "name": renamePlatePrompt(plate)
        default: app.toast("\(icon): not built yet")
        }
    }

    /// The canvas toolbar's Fit button (GLCanvas3D, zoom button): the plate's view direction, then the
    /// selection, or the bed (all objects in the Assembly view) when nothing is selected.
    func fitCamera() {
        canvas.setView("topfront")
        canvas.zoom(to: app.hasSelection ? "selection" : app.assembleView ? "all" : "plate")
    }

    /// A tool by its gizmo name: the panels the app has open, the others say they're not built yet
    /// (as the context menu's tool items do).
    func openTool(_ g: String) {
        if ["Move", "Rotate", "Scale", "Lay on face", "Cut", "Support painting", "Seam painting", "Color painting", "Fuzzy skin painting", "Texture displacement",
            TextPanelView.gizmo, SvgPanelView.gizmo, LayersPanelView.gizmo].contains(g) { win.gizmo = g } else { app.toast("\(g): not built yet") }
    }

    /// A tool with gizmo.set's other arguments (the Text tool's volume type and point from a menu's Add text). When
    /// it is already open the core opens it again with them (another Add text while editing a text).
    func openGizmo(_ g: String, _ args: [String: Any] = [:]) {
        if win.gizmo == g { app.setGizmo(g, args) } else { win.gizmoArgs = args; win.gizmo = g }
    }

    /// The Pencil's double tap: the tool used before, "none" counting as one.
    func switchGizmo() {
        guard let g = win.previousGizmo else { win.gizmo = nil; return }
        guard app.hasSelection else { app.toast("Select an object first.", error: false); return }
        openGizmo(g)
    }

    /// PartPlate's name label and its pencil: the plate name dialog (plate.set {name}), as the plate
    /// chip's Rename does.
    func renamePlatePrompt(_ plate: Int) {
        let a = UIAlertController(title: "Edit Plate Name", message: nil, preferredStyle: .alert)
        a.addTextField { [app] f in
            f.text = app.plates.indices.contains(plate) ? app.plates[plate].name : ""
            f.placeholder = "Plate name"
            f.accessibilityIdentifier = "plate-name-field"
        }
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.addAction(UIAlertAction(title: "OK", style: .default) { [weak self, weak a] _ in
            self?.app.renamePlate(plate, a?.textFields?.first?.text ?? "")
        })
        topPresenter.present(a, animated: true)
    }

    func previewSetFromLegend(_ args: [String: Any]) {
        canvas.viewport.previewSet(args)
        canvas.setNeedsRedraw()
        Task { try? await Task.sleep(for: .milliseconds(60)); await app.refreshPreview() }
    }

    func setLayerRange(_ lo: Int, _ hi: Int, movesToEnd: Bool = false) {
        // One-layer mode: the lower value follows the upper one (IMSlider::correct_higher_value with m_is_one_layer).
        let lo = win.oneLayer ? hi : lo
        // 2.5.1 puts the moves thumb at the end on a layer key (the core does so on any layer range change too)
        canvas.viewport.previewSet(movesToEnd ? ["layer_range": [lo, hi], "moves_step": "end"] : ["layer_range": [lo, hi]])
        app.preview.range = lo...max(lo, hi)
        canvas.setNeedsRedraw()   // the core applies it on the next frame and sends a "preview" event (the moves slider's new range)
    }

    /// T34: the moves slider's thumb to index `k`; the core moves the visible range, the tool marker and the G-code
    /// window's current line on its next frame, then sends a "preview" event (a preview.info read could come back
    /// before that frame with the old thumb).
    func setMoves(_ k: Int) {
        guard app.preview.moves != nil else { return }
        canvas.viewport.previewSet(["moves": k])
        canvas.setNeedsRedraw()
    }

    /// T34: GLCanvas3D::handle_shortcut's MovesSliderLeft / Right / Start / End (left at 0 and right at the end cross
    /// to the next layer); `increment` 5 with ⇧ or ⌘ (T22: 2.5.1's step_modifiers; a held key repeats the same step).
    func stepMoves(_ step: String, increment: Int = 1) {
        guard app.preview.loaded, app.preview.moves != nil else { return }
        canvas.viewport.previewSet(["moves_step": step, "increment": increment, "one_layer": win.oneLayer])
        canvas.setNeedsRedraw()
    }

    /// T33 / T34: IMSlider::switch_one_layer_mode (the button under the layer slider, Shortcuts.cpp ToggleOneLayerMode
    /// 'L' in Preview). On: the range becomes one layer: the backup layer when the thumb is at the top, else the thumb's
    /// layer; a backup that doesn't fit gives the middle. Off: the thumb's layer is kept as the backup and the whole
    /// print shows again.
    func toggleOneLayer() {
        guard win.tab == .preview, app.preview.loaded, app.preview.layers.count > 1 else { return }
        let top = app.preview.layers.count - 1, hi = app.preview.range.upperBound
        if win.oneLayer {
            win.oneLayerBackup = hi
            win.oneLayer = false
            setLayerRange(0, top)
        } else {
            let backup = win.oneLayerBackup ?? top / 2
            let layer = backup == 0 || backup > top ? top / 2 : hi == top ? backup : hi
            win.oneLayer = true
            setLayerRange(layer, layer)
        }
        log("one-layer mode \(win.oneLayer ? "on" : "off"): layers \(app.preview.range.lowerBound)…\(app.preview.range.upperBound)")
    }

    /// T65: a belt printer's preview changes between the designed, upright view and the raw machine frame (the canvas
    /// popup's "Show raw G-code (belt only)", Shortcuts.cpp ToggleBeltRawGcode 'B'). The core converts the toolpaths again;
    /// the layer range stays.
    func toggleBeltRaw() {
        guard win.tab == .preview, let designed = app.preview.beltDesigned else { return }
        canvas.viewport.previewSet(["belt_raw": designed])
        canvas.setNeedsRedraw()
    }

    /// T34: the all-plates stats item. 2.5.1: a tap (not while slicing, not after a failure) selects it and slices every
    /// plate; its window shows once every plate is sliced and valid (here a sheet, opened then or at once).
    private(set) var allPlatesStatsPending = false
    func allPlatesStatsTapped() {
        let s = app.allPlatesStats
        log("all plates stats: \(s.state) \(Int(s.percent))% valid \(s.valid)")
        if s.opens { allPlatesStatsPending = false; showAllPlatesStats(); return }
        guard s.state != "failed", !app.slice.isRunning else { return }
        allPlatesStatsPending = true
        app.slicePlate(all: true)
    }

    func showAllPlatesStats() {
        guard app.allPlatesStats.opens else { return }
        showSheet(AllPlatesStatsView(), id: "allPlatesStats")
    }

    /// T25: Help > About as 2.5.1 AboutDialog, from the core's app.about (AboutSheet).
    private func showAbout() {
        showSheet(AboutSheet(), id: "about")
    }

    func showPreferences() {
        // Every object PreferencesView reads: a missing one is a crash on open (AppModel for "This build").
        let h = UIHostingController(rootView: PreferencesView().environmentObject(app).environmentObject(app.drive).environmentObject(app.mirror)
            .environmentObject(app.cloud).environmentObject(actions).environmentObject(DensityModel.shared))
        h.modalPresentationStyle = .formSheet
        topPresenter.present(h, animated: true)
    }

    /// T41: one of 2.5.1's calibration dialogs, with the core's fields.
    func showCalibration(_ kind: String) {
        Task {
            guard let d = await app.run(Cmd.calibDialog, ["kind": kind]) else { return }
            showSheet(CalibrationSheet(m: CalibrationModel(kind: kind, dialog: d, app: app)), id: "calibration")
        }
    }

    /// A SwiftUI dialog as a sheet with this window's environment.
    func showSheet<V: View>(_ v: V, id: String, style: UIModalPresentationStyle = .formSheet) {
        let h = hosting(v)
        h.view.backgroundColor = .systemBackground
        h.modalPresentationStyle = style
        h.view.accessibilityIdentifier = id
        topPresenter.present(h, animated: true)
    }

    /// T71: the "Filament grouping" dialog; answers what OK stored (`filament_map.set`), nil when it was cancelled.
    @discardableResult
    func showFilamentMap(plate: Int, all: Bool = false, state: FilamentMapState? = nil) async -> [String: Any]? {
        var s = state
        if s == nil { s = FilamentMapState(await app.run(Cmd.filamentMapState, ["plate": plate, "all": all])) }
        guard let s else { return nil }
        let r: [String: Any]? = await withCheckedContinuation { c in
            let m = FilamentMapModel(state: s, plate: plate, all: all, app: app) { c.resume(returning: $0) }
            let h = hosting(FilamentMapView(m: m))
            h.view.backgroundColor = .systemBackground
            h.modalPresentationStyle = .formSheet
            h.view.accessibilityIdentifier = "filamentMap"
            presentWhenFree(h, dropped: { m.finish(nil) })
        }
        await app.refreshFilamentMap()
        return r
    }

    /// A save or an export would write files that are already in "OrcaSlicer for iPad/<folder>": as the Files app, Keep Both,
    /// Replace or Cancel.
    func askExistingFile(_ names: [String], in folder: String) async -> AppModel.ExistingFile {
        let one = names.count == 1
        let a = UIAlertController(title: one ? "“\(names[0])” already exists in \(folder)." : "\(names.count) of these files already exist in \(folder).",
                                  message: one ? "Do you want to replace it with the new one?" : "Do you want to replace them with the new ones?", preferredStyle: .alert)
        a.view.accessibilityIdentifier = "existingFile"
        return await withCheckedContinuation { c in
            a.addAction(UIAlertAction(title: "Keep Both", style: .default) { _ in c.resume(returning: .keepBoth) })
            a.addAction(UIAlertAction(title: "Replace", style: .destructive) { _ in c.resume(returning: .replace) })
            a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in c.resume(returning: .cancel) })
            presentWhenFree(a, dropped: { c.resume(returning: .cancel) })
        }
    }

    /// The preview legend's grouping links: "Regroup filament" (a changed grouping slices the plate again) and "Set to
    /// optimal" (Filament-Saving Mode after a question, then a slice).
    func groupingLink(_ id: String) async {
        let plate = app.currentPlate
        if id == "regroup" {
            guard let r = await showFilamentMap(plate: plate), !((r["changed"] as? [Any]) ?? []).isEmpty else { return }
        } else {
            let a = UIAlertController(title: "Filament grouping", message: "Automatically re-slice according to the optimal filament grouping, and the grouping results will be displayed after slicing.", preferredStyle: .alert)
            let ok: Bool = await withCheckedContinuation { c in
                a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in c.resume(returning: false) })
                a.addAction(UIAlertAction(title: "OK", style: .default) { _ in c.resume(returning: true) })
                presentWhenFree(a, dropped: { c.resume(returning: false) })
            }
            guard ok, await app.run(Cmd.filamentMapSet, ["plate": plate, "mode": "flush"]) != nil else { return }
            await app.refreshFilamentMap()
        }
        app.startSlice()
    }

    /// The validate notice's "Jump to" (push_validate_error_notification's callback): the object it names is selected
    /// (the clashing instance of a by-object collision), then the setting it names opens (Sidebar::jump_to_option):
    /// a print option in the object's own settings when that object overrides it (get_tab_for_option), else in the
    /// Process panel's Global pages; a printer or filament option in its settings dialog.
    func jumpToValidation() async {
        if app.validationRegroup { await showFilamentMap(plate: app.currentPlate); return }
        if resolvePlugins(app.validationErrorLink) { return }
        let o = app.validationObject, key = app.validationOptKey
        if o >= 0 { app.select(object: o, instance: app.validationInstance) }
        guard !key.isEmpty else { return }
        await jumpToOption(key, object: o)
    }

    /// The yellow validate warning's "Jump to" (2.5.1 process_validation_warning, Plater.cpp:11248): the object or instance
    /// it names is selected, then its setting opens as a print option (jump_to_option with TYPE_PRINT): in that object's own
    /// settings when the object overrides it (switch_to_object, get_tab_for_option), else in the Process panel's Global pages.
    /// T73: a plate notice's own link: the flushing volumes, the filament grouping, or a wiki page. A conflict's object is
    /// selected in the 3D editor.
    func jumpToWarning(_ w: AppModel.ValidationWarning) async {
        switch w.link {
        case "": break
        case "flushing": win.flushingVolumes = true; return
        case "regroup": await showFilamentMap(plate: app.currentPlate); return
        default:
            if resolvePlugins(w.link) { return }
            if let u = URL(string: w.link), u.scheme == "https" { await UIApplication.shared.open(u) }
            return
        }
        if w.object >= 0, win.tab == .preview { win.tab = .prepare }
        if w.object >= 0 { app.select(object: w.object, instance: w.instance) }
        guard !w.optKey.isEmpty else { return }
        await jumpToOption(w.optKey, object: w.object, kind: .print)
    }

    /// Sidebar::jump_to_option for `key` (resolve_validation_option_type: printer, then filament, else print), or as
    /// `forced` (a validate warning always names a print option).
    func jumpToOption(_ key: String, object o: Int = -1, kind forced: SettingsStore.Kind? = nil) async {
        let store = app.settings
        // the core's layouts (the bundled one lacks the per-extruder lines libslic3r expands) and current values
        for k in SettingsStore.Kind.allCases { await store.load(k) }
        let kind: SettingsStore.Kind = forced ?? (store.page(of: key, .printer) != nil ? .printer
            : store.page(of: key, .filament) != nil ? .filament : .print)
        if kind == .print {
            let own = o >= 0 ? await app.objconfig(Cmd.objconfigGet, SettingsTarget(obj: o, vol: nil, title: "")) : nil
            let overridden = JSON.array(own, "overrides").contains { JSON.string($0, "key") == key }
            win.processObjectsMode = overridden   // switch_to_object, or switch_to_global
            win.sidebarShown = true
        } else {
            showSettings(kind)   // its editor takes the jump as it appears
        }
        store.jump(to: key, kind)   // a hidden option's answer: SettingsStore.onUnavailable
    }

    /// The printer / filament / process settings dialog as a sheet (also used by the scripted flow).
    func showSettings(_ kind: SettingsStore.Kind, page: String? = nil) {
        let h = hosting(SettingsEditorView(kind: kind, initialPage: page))
        h.view.backgroundColor = .systemBackground
        h.modalPresentationStyle = .formSheet
        h.view.accessibilityIdentifier = "settingsSheet"
        topPresenter.present(h, animated: true)
    }

    /// T25: Help > Keyboard Shortcuts as 2.5.1 KBShortcutsDialog, from the core's shortcuts.pages (ShortcutsSheet).
    private func showShortcuts() {
        showSheet(ShortcutsSheet(openPreferences: { [weak self] in self?.showPreferences() }), id: "shortcuts")
    }

    /// T25 ⌘F (Shortcut::Search, GLOBAL): the process settings search in the sidebar takes the focus; from Home,
    /// Device or Project the Prepare tab opens first, and a hidden sidebar shows.
    @objc func searchKey() {
        if !win.isCanvasTab || win.tab == .design { win.tab = .prepare }
        if !win.sidebarShown { win.sidebarShown = true }
        if win.processObjectsMode { win.processObjectsMode = false }   // the process pages hold the search
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(150))   // the sidebar's editor is on screen before it takes the focus
            app.settingsSearchRequest += 1
        }
    }

    // MARK: Raw keys (upstream canvas shortcuts: no modifiers, or Shift)

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        if dialogTakes(presses.first?.key?.keyCode) {
            // UIKit runs the menu bar's key commands inside this call.
            keyIsDialogs = true
            defer { keyIsDialogs = false }
            return super.pressesBegan(presses, with: event)
        }
        if !acceptsCanvasKeys {
            // T27: F5 also while the printer's page has the keys (a web view counts as a text field).
            if let key = presses.first?.key, reloadsDevicePage(keyCode: key.keyCode, chars: key.charactersIgnoringModifiers, mods: key.modifierFlags) { return }
            return super.pressesBegan(presses, with: event)
        }
        var handled = false
        for p in presses {
            guard let key = p.key else { continue }
            if key.keyCode == .keyboardLeftShift || key.keyCode == .keyboardRightShift {
                canvas.router.setShift(true)
                continue
            }
            if Self.controlKeys.contains(key.keyCode) {
                canvas.router.setControl(true)
                continue
            }
            if key.keyCode == .keyboardLeftAlt || key.keyCode == .keyboardRightAlt { canvas.router.setAlt(true) }   // T37: ⇧⌥ rectangle
            // T26: the object list takes its keys first (the menu's key commands go through menuCommand).
            if keyDown(keyCode: key.keyCode, chars: key.charactersIgnoringModifiers, mods: key.modifierFlags) { handled = true; startRepeat(key) }
        }
        if !handled { super.pressesBegan(presses, with: event) }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        for p in presses where p.key?.keyCode == .keyboardLeftShift || p.key?.keyCode == .keyboardRightShift {
            canvas.router.setShift(false)
        }
        for p in presses where p.key.map({ Self.controlKeys.contains($0.keyCode) }) == true {
            canvas.router.setControl(false)
        }
        for p in presses where p.key?.keyCode == .keyboardLeftAlt || p.key?.keyCode == .keyboardRightAlt { canvas.router.setAlt(false) }
        for p in presses where p.key?.keyCode == heldKey?.code { stopRepeat() }
        super.pressesEnded(presses, with: event)
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        canvas.router.setShift(false)
        canvas.router.setControl(false)
        canvas.router.setAlt(false)
        stopRepeat()
        super.pressesCancelled(presses, with: event)
    }

    /// Control and Command: the desktop's Ctrl (Command on its Mac build) for single-sided scaling.
    private static let controlKeys: Set<UIKeyboardHIDUsage> = [.keyboardLeftControl, .keyboardRightControl, .keyboardLeftGUI, .keyboardRightGUI]

    // MARK: Held keys (Shortcuts.cpp REPEATING / STEPPING: a held key runs again on every auto-repeat)

    /// UIKit sends one pressesBegan per press, with no auto-repeat, so the app repeats a held canvas key
    /// itself: after the first delay, every interval until its key-up (macOS's default repeat rates).
    private static let repeatDelay: TimeInterval = 0.375, repeatInterval: TimeInterval = 0.05
    private var heldKey: (code: UIKeyboardHIDUsage, timer: Timer)?

    /// The key repeats while held: the shortcut it runs now does (ShortcutInfo::repeatable), or it moves through the
    /// object list's rows.
    private func repeats(_ code: UIKeyboardHIDUsage, _ chars: String, _ mods: UIKeyModifierFlags) -> Bool {
        if listKeysActive, [.keyboardLeftArrow, .keyboardRightArrow, .keyboardUpArrow, .keyboardDownArrow].contains(code) { return true }
        return Self.chord(keyCode: code, chars: chars, mods: mods).flatMap { shortcutHits($0).first }?.repeats ?? false
    }

    private func startRepeat(_ key: UIKey) {
        stopRepeat()
        let code = key.keyCode, chars = key.charactersIgnoringModifiers, mods = key.modifierFlags
        guard repeats(code, chars, mods) else { return }
        let start = Date()
        let t = Timer(timeInterval: Self.repeatInterval, repeats: true) { [weak self] _ in
            guard Date().timeIntervalSince(start) >= Self.repeatDelay else { return }
            MainActor.assumeIsolated { _ = self?.routeKey(keyCode: code, chars: chars, mods: mods, repeating: true) }
        }
        RunLoop.main.add(t, forMode: .common)
        heldKey = (code, t)
    }

    private func stopRepeat() {
        heldKey?.timer.invalidate()
        heldKey = nil
    }

    /// GLCanvas3D::m_timer_set_color: "1" waits 500 ms for a second digit (filaments 10 to 16).
    private var setColorTimer: Timer?

    /// GLCanvas3D::on_char '0'…'9': the digit sets the selection's filament (ObjectList::
    /// set_extruder_for_selected_items, menu.run filament:<n>). "1" then 0…6 within 500 ms is 10…16;
    /// "1" alone is filament 1 when the timer runs out. A number past the filament count does nothing.
    func filamentDigit(_ n: Int) {
        if n == 1 && setColorTimer == nil {
            setColorTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.setColorTimer = nil
                    self?.setSelectionFilament(1)
                }
            }
            return
        }
        var e = n
        if let t = setColorTimer {
            if n < 7 { e += 10 }
            t.invalidate()
            setColorTimer = nil
        }
        setSelectionFilament(e)
    }

    private func setSelectionFilament(_ e: Int) {
        // T67: with Color painting open the digit picks the paint filament (GLGizmoMmuSegmentation::on_number_key_down)
        if win.gizmo == "Color painting" {
            if (1...max(app.filaments.count, 1)).contains(e) { PaintModel.shared.set(app, ["extruder": e - 1]) }
            return
        }
        guard app.hasSelection, e <= max(app.filaments.count, 1) else { return }
        log("filament key: \(e)")
        runMenu("filament:\(e)")
    }

    /// Shortcuts.cpp ReloadFromDisk (Ctrl+Shift+R; ⌘⇧R here): only where the context menu offers it,
    /// the 3D view's selection with no tool open (GLCanvas3D::handle_shortcut).
    override var keyCommands: [UIKeyCommand]? {
        let own: [String: (title: String, action: Selector)] = ["reload_from_disk": ("Reload from disk", #selector(reloadFromDiskKey)),
                                                                "search": ("Search", #selector(searchKey))]
        var out = super.keyCommands ?? []
        for id in ShortcutKeys.windowCommands {
            guard let o = own[id], let k = ShortcutKeys.commandChord(id).flatMap(ShortcutKeys.keyInput) else { continue }
            let c = UIKeyCommand(title: o.title, action: o.action, input: k.input, modifierFlags: k.mods)
            c.wantsPriorityOverSystemBehavior = true
            out.append(c)
        }
        // T67: text keeps its own ⌘X ⌘C ⌘V ⌘A ⌘Z when those commands have other keys in the 3D view (Chord::edits_text)
        if !acceptsCanvasKeys {
            let text: [(id: String, action: Selector, key: String)] = [
                ("cut", #selector(UIResponderStandardEditActions.cut(_:)), "x"), ("copy", #selector(UIResponderStandardEditActions.copy(_:)), "c"),
                ("paste", #selector(UIResponderStandardEditActions.paste(_:)), "v"), ("select_all", #selector(UIResponderStandardEditActions.selectAll(_:)), "a")]
            for t in text {
                let c = ShortcutKeys.Chord(key: Int(t.key.uppercased().unicodeScalars.first!.value), mods: Self.wxControl)
                guard ShortcutKeys.bound[t.id] != c, !ShortcutKeys.isHeld(c) else { continue }
                out.append(UIKeyCommand(input: t.key, modifierFlags: .command, action: t.action))
            }
        }
        return out
    }

    @objc func reloadFromDiskKey() {
        // T26: the object list's Cmd+Shift+R (reload_from_disk) while it has the keys
        if listKeysActive {
            guard let c = ShortcutKeys.bound["reload_from_disk"] else { return }
            sendListKey(key: c.key, mods: c.mods, char: false) { [weak self] in self?.reloadFromDiskCanvas() }
            return
        }
        reloadFromDiskCanvas()
    }

    private func reloadFromDiskCanvas() {
        guard win.tab == .prepare, win.gizmo == nil, !app.assembleView, app.hasSelection else { return }
        Task {
            func offered(_ items: [[String: Any]]) -> Bool {
                items.contains { (JSON.string($0, "id") == "reload" && JSON.bool($0, "enabled", true)) || offered(JSON.array($0, "children")) }
            }
            guard offered(await app.menuItems()) else { log("reload key: not offered"); return }
            runMenu("reload")
        }
    }

    /// A raw canvas key by key code, characters and modifiers (the scripted flow drives this with the
    /// same values a key press carries). T67: what a key does comes from ShortcutKeys, so a changed, added or removed
    /// key takes effect here; only the digits (GLCanvas3D::on_char) and the iPad's own Z are fixed.
    func handleCanvasKey(keyCode: UIKeyboardHIDUsage, chars: String, mods allMods: UIKeyModifierFlags, repeating: Bool = false) -> Bool {
        let mods = allMods.intersection([.command, .control, .alternate, .shift])
        guard let c = Self.chord(keyCode: keyCode, chars: chars, mods: mods), !ShortcutKeys.isHeld(c) else { return false }
        if win.tab == .design { return !repeating && app.design.key(keyCode, chars: chars, mods: mods) }   // Prepare's canvas keys mean nothing there
        for h in shortcutHits(c) {
            // A held key's repeat of a shortcut that does not repeat is taken and does nothing (GLCanvas3D::on_key)
            if repeating && !h.repeats { return true }
            if runShortcut(h.id, step: h.step, repeating: repeating) { return true }
        }
        guard win.isCanvasTab, !repeating, mods.isSubset(of: .shift) else { return false }
        // 0…9: the selection's filament (on_char; no modifiers)
        if win.tab == .prepare, mods.isEmpty, chars.count == 1, let n = Int(chars) {
            filamentDigit(n)
            return true
        }
        if c.key == Int(UInt8(ascii: "Z")) { perform(.zoomToSelection); return true }
        return false
    }

    /// The key as the shortcut table names it.
    static func chord(keyCode: UIKeyboardHIDUsage, chars: String, mods: UIKeyModifierFlags) -> ShortcutKeys.Chord? {
        wxKey(keyCode: keyCode, chars: chars, mods: mods).map { ShortcutKeys.Chord(key: $0.key, mods: $0.mods) }
    }

    /// The shortcuts a chord may run here, in 2.5.1's order: the window's (MainFrame::dispatch_shortcut), the open paint
    /// tool's (GLGizmoPainterBase::on_tool_shortcut), then the view's (GLCanvas3D::handle_shortcut), where the object
    /// list's own come first while it has the keys.
    private func shortcutHits(_ c: ShortcutKeys.Chord) -> [ShortcutKeys.Hit] {
        var contexts = ["global"]
        if win.tab == .prepare {
            if win.gizmo.map({ Self.paintTools[$0] != nil }) ?? false { contexts.append("painting") }
            if win.objectListKeys { contexts.append("objectlist") }
            contexts.append("plater")
        } else if win.tab == .preview {
            contexts.append("preview")
        }
        return contexts.compactMap { ShortcutKeys.hit($0, c) }
    }

    /// The paint tools each painting panel gives a key to (on_tool_shortcut; Fuzzy skin has none), by the panel's tool id.
    private static let paintTools: [String: [String: String]] = [
        "Support painting": ["paint_tool_circle": "circle", "paint_tool_sphere": "sphere", "paint_tool_fill": "fill", "paint_tool_gap_fill": "gap_fill"],
        "Seam painting": ["paint_tool_circle": "circle", "paint_tool_sphere": "sphere"],
        "Color painting": ["paint_tool_circle": "circle", "paint_tool_sphere": "sphere", "paint_tool_fill": "fill", "paint_tool_gap_fill": "gap_fill",
                           "paint_tool_triangle": "pointer", "paint_tool_height_range": "height_range"]]

    /// Runs a shortcut by its config key (2.5.1 Shortcuts.cpp); false: it does nothing here, so the key goes on. `step`:
    /// the modifiers held for its step variant (⇧, or ⌘ for the desktop's Ctrl).
    private func runShortcut(_ id: String, step: Int, repeating: Bool) -> Bool {
        if id.hasPrefix("paint_tool_") {
            guard let tool = win.gizmo.flatMap({ Self.paintTools[$0]?[id] }) else { return false }
            PaintModel.shared.set(app, ["tool": tool])
            return true
        }
        let shift = step & Self.wxShift != 0, camera = step & Self.wxControl != 0
        switch id {
        // The arrows move the selection; ⌘ along the camera. A held arrow makes one undo step (GLCanvas3D::
        // finish_selection_edit on key-up): its repeats send snapshot false. The Assembly view has no key moves.
        case "move_selection_left", "move_selection_right", "move_selection_up", "move_selection_down":
            guard app.hasSelection, !app.assembleView else { return false }
            let dir: [Double] = ["left": [-1, 0], "right": [1, 0], "up": [0, 1]][String(id.dropFirst(15))] ?? [0, -1]
            app.moveSelection(dir: dir, slow: shift, camera: camera, snapshot: !repeating)
            return true
        // 45° about Z (apply_selection_rotate)
        case "rotate_selection_left", "rotate_selection_right":
            guard app.hasSelection, !app.assembleView else { return false }
            app.rotateSelection(by: id.hasSuffix("left") ? .pi / 4 : -.pi / 4, snapshot: !repeating)
            return true
        // T22, Preview's sliders (handle_shortcut's step_slider): the active thumb one step, with ⇧ or ⌘ five
        case "layer_slider_up": stepLayer(step == 0 ? 1 : 5); return true
        case "layer_slider_down": stepLayer(step == 0 ? -1 : -5); return true
        case "moves_slider_left", "moves_slider_right":
            stepMoves(id.hasSuffix("left") ? "left" : "right", increment: step == 0 ? 1 : 5)
            return true
        // T34: the moves slider's thumb at the start / end
        case "moves_slider_start": stepMoves("start"); return true
        case "moves_slider_end": stepMoves("end"); return true
        case "go_to_layer":
            guard app.preview.loaded else { return false }
            askJumpLayer("Jump to layer", "Please enter the layer number.")
            return true
        case "toggle_one_layer_mode": toggleOneLayer(); return true
        case "toggle_belt_raw_gcode": toggleBeltRaw(); return true   // nothing unless the preview is a belt view
        // T25: while Preferences' Enable Speed Dial is on
        case "speed_dial": speedDialKey(); return true
        case "search": searchKey(); return true
        case "reload_from_disk": reloadFromDiskCanvas(); return true
        // Every plate, or the current one; not with a tool open
        case "arrange", "arrange_plate":
            guard win.gizmo == nil else { return false }
            if id == "arrange" { app.arrange() } else { app.arrange(plate: app.currentPlate) }
            return true
        case "orient": app.orient(); return true
        case "orient_plate": app.orient(plate: app.currentPlate); return true
        case "toggle_printable": app.togglePrintable(); return true
        case "add_instance": app.addInstance(); return app.hasSelection
        case "remove_instance": app.removeInstance(); return app.hasSelection
        // ObjectList::toggle_auto_drop, only while the object list has the keys
        case "toggle_auto_drop":
            guard app.hasSelection else { return false }
            runMenu("auto_drop")
            return true
        // These open their panel for the selection, or close it
        case "gizmo_move", "gizmo_rotate", "gizmo_scale", "gizmo_flatten", "gizmo_cut":
            guard app.hasSelection else { return false }
            let g = ["gizmo_move": "Move", "gizmo_rotate": "Rotate", "gizmo_scale": "Scale", "gizmo_flatten": "Lay on face", "gizmo_cut": "Cut"][id]
            win.gizmo = win.gizmo == g ? nil : g
            return true
        // Not while painting (GLCanvas3D::handle_shortcut)
        case "select_all", "select_all_plates", "cut", "copy", "paste":
            if let g = win.gizmo, PaintPanelView.gizmos.contains(g) { return false }
        default: break
        }
        // The other tools: the toolbar button's own action, so a tool that cannot open says why as its button does
        if let tool = ShortcutKeys.gizmoTools[id] { return canvasController.tapTool(tool) }
        guard let a = ShortcutKeys.actions[id] else { return false }
        perform(a)
        return true
    }

    // MARK: T26, the object list's keys (2.5.1 ObjectList::key_event, the Mac build's accelerators, dispatch_shortcut)

    /// The object list has the keys (a row was tapped, the 3D view not since), in Prepare, with no name being edited.
    var listKeysActive: Bool { win.objectListKeys && win.tab == .prepare && !app.engine.isMock && app.renamingRow == nil }

    /// wxMOD_* as the core's shim names them (wxMOD_CONTROL is Cmd on the Mac build; wxMOD_RAW_CONTROL the real Control).
    static let wxAlt = 0x1, wxControl = 0x2, wxShift = 0x4, wxRawControl = 0x10

    /// Keys the key commands take (the menu bar's chords, Esc): they reach the list through menuCommand, not pressesBegan.
    static func isMenuKey(_ c: ShortcutKeys.Chord) -> Bool { c.key == 27 || ShortcutKeys.isHeld(c) }

    /// A key press as wx names it for shortcuts.match / list.key: the wx key code (letters upper case, WXK_* for the
    /// others), the wxMOD_* modifiers, and `char` for printable punctuation (its Shift already in the character). nil: a
    /// modifier alone or a key wx has no code for.
    static func wxKey(keyCode: UIKeyboardHIDUsage, chars: String, mods: UIKeyModifierFlags) -> (key: Int, mods: Int, char: Bool)? {
        var m = 0
        if mods.contains(.command) { m |= wxControl }
        if mods.contains(.control) { m |= wxRawControl }
        if mods.contains(.alternate) { m |= wxAlt }
        if mods.contains(.shift) { m |= wxShift }
        let raw = Int(keyCode.rawValue)
        let special: [UIKeyboardHIDUsage: Int] = [
            .keyboardDeleteOrBackspace: 8, .keyboardTab: 9, .keyboardReturnOrEnter: 13, .keyboardEscape: 27, .keyboardSpacebar: 32,
            .keyboardDeleteForward: 127, .keyboardEnd: 312, .keyboardHome: 313, .keyboardLeftArrow: 314, .keyboardUpArrow: 315,
            .keyboardRightArrow: 316, .keyboardDownArrow: 317, .keyboardInsert: 322, .keyboardPageUp: 366, .keyboardPageDown: 367]
        if let k = special[keyCode] { return (k, m, false) }
        // The letter typed (Dvorak, AZERTY); the key's US letter for a layout without Latin letters
        let typed = chars.unicodeScalars.count == 1 ? chars.unicodeScalars.first.flatMap { $0.isASCII ? Character($0) : nil } : nil
        if let t = typed, t.isLetter { return (Int(t.uppercased().unicodeScalars.first!.value), m, false) }
        let a = Int(UIKeyboardHIDUsage.keyboardA.rawValue), z = Int(UIKeyboardHIDUsage.keyboardZ.rawValue)
        if (a...z).contains(raw), !(typed.map { $0.isPunctuation || $0.isSymbol } ?? false) { return (Int(UInt8(ascii: "A")) + raw - a, m, false) }
        let f1 = Int(UIKeyboardHIDUsage.keyboardF1.rawValue)
        if (f1...(f1 + 11)).contains(raw) { return (340 + raw - f1, m, false) }   // WXK_F1…F12
        let k1 = Int(UIKeyboardHIDUsage.keypad1.rawValue)
        if (k1...(k1 + 8)).contains(raw) { return (325 + raw - k1, m, false) }    // WXK_NUMPAD1…9
        if keyCode == .keypad0 { return (324, m, false) }
        if keyCode == .keypadPlus { return (Int(UInt8(ascii: "+")), m & ~wxShift, true) }
        if keyCode == .keypadHyphen { return (Int(UInt8(ascii: "-")), m & ~wxShift, true) }
        let d1 = Int(UIKeyboardHIDUsage.keyboard1.rawValue)
        if !mods.contains(.shift) {
            if (d1...(d1 + 8)).contains(raw) { return (Int(UInt8(ascii: "1")) + raw - d1, m, false) }
            if keyCode == .keyboard0 { return (Int(UInt8(ascii: "0")), m, false) }
        }
        // Shift+= types "+" on a US keyboard (charactersIgnoringModifiers may still say "=").
        if keyCode == .keyboardEqualSign && mods.contains(.shift) { return (Int(UInt8(ascii: "+")), m & ~wxShift, true) }
        if let t = typed, let u = t.unicodeScalars.first, u.value > 32, u.value < 127 {
            // The same for ⇧/ ("?") and the other keys: the character Shift types
            let c = mods.contains(.shift) ? ShortcutKeys.shifted[t]?.unicodeScalars.first ?? u : u
            return (Int(c.value), m & ~wxShift, true)
        }
        return nil
    }

    /// Typing in a text field (a setting's value, the settings search, a name): the keys are text. The canvas's
    /// single-letter shortcuts took "i" (zoom in), "o" (zoom out), "a" (Arrange) and the others out of what was typed:
    /// "skirt loops" became "skrt lps". T22: the same keeps Preview's slider keys off while a field edits.
    var acceptsCanvasKeys: Bool { !(UIResponder.currentFirst is UITextInput) }

    private var dialogWasUp = false, keyIsDialogs = false
    private weak var keysGivenTo: UIViewController?

    /// T74: a dialog is up. As on the desktop it has the keyboard to itself: a presented controller's responder chain ends
    /// here, so without this ⌫ or Esc in a sheet would also delete or deselect the model behind it. A popover (Arrange
    /// options, a menu's panel) is not modal: only Esc, which closes it, is its own.
    var dialogHasKeys: Bool {
        guard let p = presentedViewController, !p.isBeingDismissed else { return false }
        return p.modalPresentationStyle != .popover
    }
    /// A press that belongs to the dialog: one is up, or it went away by this very key (Esc or Return runs the dialog's
    /// button first and arrives here afterwards).
    func dialogTakes(_ code: UIKeyboardHIDUsage?) -> Bool {
        if dialogHasKeys { return true }
        guard code == .keyboardEscape || code == .keyboardReturnOrEnter || code == .keypadEnter else { return false }
        return presentedViewController != nil || dialogWasUp
    }

    /// Notes, at the end of every pass of the run loop, whether a dialog is up: at a key's arrival the state before that key.
    private func watchDialogs() {
        let o = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, 0) { [weak self] o, _ in
            MainActor.assumeIsolated {
                guard let self else { return CFRunLoopObserverInvalidate(o) }
                self.dialogWasUp = self.presentedViewController != nil
                let top = self.topPresenter
                guard !top.isBeingPresented, !top.isBeingDismissed else { return }
                // UIKit hands the keyboard back to the window or the view when an earlier dialog goes, sometimes after the next one is up.
                if top !== self.keysGivenTo || top !== self && (self.isFirstResponder || self.canvas.isFirstResponder) {
                    self.keysGivenTo = top
                    self.giveKeys(to: top)
                }
            }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), o, .commonModes)
    }

    /// The keyboard goes to the dialog on top: SwiftUI's Esc and Return buttons are key commands of its hosting controller,
    /// which UIKit asks only when nothing behind the dialog is first responder. It comes back when the dialog is gone.
    private func giveKeys(to top: UIViewController) {
        let first = UIResponder.currentFirst
        if top === self {
            if first.map({ $0 === self || !($0 is UIView) }) ?? true { becomeFirstResponder() }
        } else if top.modalPresentationStyle != .popover, let first,
                  !sequence(first: first, next: \.next).contains(where: { $0 === top }) {
            first.resignFirstResponder()   // the view, a slider or a text box behind the dialog
        }
    }

    /// A key press as pressesBegan gets it (the scripted flow sends the same values): nothing while a text field edits.
    @discardableResult
    func keyDown(keyCode: UIKeyboardHIDUsage, chars: String, mods: UIKeyModifierFlags, repeating: Bool = false) -> Bool {
        guard acceptsCanvasKeys else { return reloadsDevicePage(keyCode: keyCode, chars: chars, mods: mods) }
        return routeKey(keyCode: keyCode, chars: chars, mods: mods, repeating: repeating)
    }

    /// T27/T45: reload_device_page (F5) of the core's Prepare shortcuts, only on the Device tab (GLCanvas3D.cpp:4293).
    func reloadsDevicePage(keyCode: UIKeyboardHIDUsage, chars: String, mods: UIKeyModifierFlags) -> Bool {
        guard win.tab == .device, let k = Self.wxKey(keyCode: keyCode, chars: chars, mods: mods), k.key >= 340 || acceptsCanvasKeys,
              let s = app.shortcutTable["plater"]?["\(k.key),\(k.mods)"] as? [String: Any], JSON.string(s, "key") == "reload_device_page" else { return false }
        Task { await win.printerPage.reload() }
        return true
    }

    /// One key press (pressesBegan, its auto-repeat, the scripted flow): the object list first while it has the keys
    /// (list.key, then the canvas when it does not take the key), else the canvas shortcuts. True: the key was taken.
    @discardableResult
    func routeKey(keyCode: UIKeyboardHIDUsage, chars: String, mods: UIKeyModifierFlags, repeating: Bool = false) -> Bool {
        if reloadsDevicePage(keyCode: keyCode, chars: chars, mods: mods) { return true }
        // T46: the window's Global shortcuts come first (MainFrame::dispatch_shortcut: go_to_<tab>, tab_next / tab_previous).
        if let k = Self.wxKey(keyCode: keyCode, chars: chars, mods: mods), let s = windowShortcut(key: k.key, mods: k.mods) {
            if !repeating || s.repeat, let t = Self.tabTarget(s.key, from: win.tab, design: app.design.enabled) {
                log("shortcut \(s.key): \(t.rawValue)")
                win.tab = t
            }
            return true
        }
        // T67: its other Global shortcuts too, before the object list; a plain Space stays with the list (MainFrame's
        // focus_keeps_space)
        if let c = Self.chord(keyCode: keyCode, chars: chars, mods: mods), let id = ShortcutKeys.hit("global", c)?.id,
           !(listKeysActive && id == "speed_dial" && keyCode == .keyboardSpacebar && mods.isEmpty) {
            return handleCanvasKey(keyCode: keyCode, chars: chars, mods: mods, repeating: repeating)
        }
        if listKeysActive, !(Self.chord(keyCode: keyCode, chars: chars, mods: mods).map(Self.isMenuKey) ?? false) {
            pressListKey(keyCode: keyCode, chars: chars, mods: mods, repeating: repeating)
            return true
        }
        return handleCanvasKey(keyCode: keyCode, chars: chars, mods: mods, repeating: repeating)
    }

    /// T46: a Global shortcut the window dispatches itself (go_to_<tab>, tab_next / tab_previous) from the core's
    /// shortcuts.table. The default tab chords are the physical Control key (RawCtrl+Tab / RawCtrl+Shift+Tab, as on
    /// 2.5.1's Mac build, where ⌘Tab is the app switcher, as on the iPad).
    func windowShortcut(key: Int, mods: Int) -> (key: String, repeat: Bool)? {
        guard let s = app.globalShortcut(key: key, mods: mods), Self.tabTarget(s.key, from: win.tab, design: app.design.enabled) != nil else { return nil }
        return s
    }

    /// The tab a go_to_<tab> / tab_next / tab_previous shortcut selects from `tab`; nil for a tab the iPad does not
    /// have (Multi-device, Calibration, and Design while it is off), so that key goes on to the views. tab_next / tab_previous wrap around
    /// (MainFrame: every iPad tab accepts the switch, none is skipped).
    static func tabTarget(_ key: String, from tab: WindowModel.Tab, design: Bool = false) -> WindowModel.Tab? {
        let all = WindowModel.Tab.builtIn.filter { $0 != .design || design }
        switch key {
        case "go_to_home": return .home
        case "go_to_design": return design ? .design : nil
        case "go_to_prepare": return .prepare
        case "go_to_preview": return .preview
        case "go_to_device": return .device
        case "go_to_project": return .project
        case "tab_next", "tab_previous":
            let i = all.firstIndex(of: tab) ?? 0
            return all[(i + (key == "tab_next" ? 1 : all.count - 1)) % all.count]
        default: return nil
        }
    }

    /// A key while the object list has the keys: list.key first; `handled: false` runs the canvas shortcut as before.
    func pressListKey(keyCode: UIKeyboardHIDUsage, chars: String, mods: UIKeyModifierFlags, repeating: Bool = false) {
        guard let k = Self.wxKey(keyCode: keyCode, chars: chars, mods: mods) else {
            _ = handleCanvasKey(keyCode: keyCode, chars: chars, mods: mods, repeating: repeating)
            return
        }
        sendListKey(key: k.key, mods: k.mods, char: k.char) { [weak self] in
            _ = self?.handleCanvasKey(keyCode: keyCode, chars: chars, mods: mods, repeating: repeating)
        }
    }

    /// list.key {key, mods, char, visible}, then the reply's UI side; `fallback` when the list does not take the key.
    func sendListKey(key: Int, mods: Int, char: Bool, fallback: @escaping () -> Void) {
        let visible = app.listVisibleRows(collapsed: win.collapsedPlates)
        Task { @MainActor in
            guard let r = await app.listKey(key: key, mods: mods, char: char, visible: visible), JSON.bool(r, "handled") else {
                fallback()
                return
            }
            log("list key \(key) mods \(mods): \(JSON.string(r, "action"))")
            let result = JSON.dict(r, "result")
            switch JSON.string(result, "ui") {
            case "clone": handleMenuResult(result, "clone")     // Cmd+K: menu.run clone's CloneDialog
            case "reload": handleMenuResult(result, "reload")   // Cmd+Shift+R
            case "rename":                                       // F2: the row's name in place, then object.rename
                if let row = result["row"] as? [String: Any] {
                    win.processObjectsMode = true   // the list shows under Objects only
                    win.sidebarShown = true
                    app.renamingRow = ListRow(row)
                }
            default: break
            }
        }
    }

    /// The menu's commands with a chord the object list binds (ShortcutContext::ObjectList), as it is now.
    private static let listActions: Set<MenuAction> = [.deleteSelected, .selectAll, .copy, .cut, .paste, .undo, .redo, .cloneSelected]
    private static func listChord(_ a: MenuAction) -> ShortcutKeys.Chord? {
        listActions.contains(a) ? ShortcutKeys.ids[a].flatMap { ShortcutKeys.bound[$0] } : nil
    }

    /// True when the list takes this menu command now (it is offered even where the 3D view's would be greyed).
    func listTakes(_ a: MenuAction) -> Bool { listKeysActive && Self.listChord(a) != nil }

    /// A menu command (the menu bar, its key commands): the object list's chord through list.key while it has the
    /// keys, else (and when the list leaves it) the 3D view's action.
    func menuCommand(_ a: MenuAction) {
        guard listTakes(a), let c = Self.listChord(a) else { return perform(a) }
        sendListKey(key: c.key, mods: c.mods, char: false) { [weak self] in self?.perform(a) }
    }

    /// Shortcuts.cpp's Gizmo* keys beyond M R S F C, by toolbar id (CanvasTool).
    static let toolKeys: [String: String] = ["b": "meshboolean", "l": "support", "p": "seam", "h": "fuzzyskin", "n": "mmu",
                                             "t": "emboss", "u": "measure", "y": "assembly", "e": "brimears", "d": "texture"]

    /// T22: LayerSliderUp / Down. The upper thumb (the moves thumb back at the end) or, once a touch selected it, the
    /// lower one; IMSlider::correct_higher_value / correct_lower_value: clamped to the print, and a thumb pushes the
    /// other one along instead of stopping at it.
    private func stepLayer(_ d: Int) {
        guard app.preview.loaded, !app.preview.layers.isEmpty else { return }
        let top = app.preview.layers.count - 1, r = app.preview.range
        if win.lowerThumbActive && !win.oneLayer {
            let lo = min(top, max(0, r.lowerBound + d))
            setLayerRange(lo, max(lo, r.upperBound))
        } else {
            let hi = min(top, max(0, r.upperBound + d))
            setLayerRange(min(r.lowerBound, hi), hi, movesToEnd: true)
        }
    }
}

extension UIResponder {
    private static weak var foundFirst: UIResponder?
    /// The window's first responder (a nil-targeted action reaches it first).
    static var currentFirst: UIResponder? {
        foundFirst = nil
        UIApplication.shared.sendAction(#selector(captureFirstResponder), to: nil, from: nil, for: nil)
        return foundFirst
    }
    @objc private func captureFirstResponder() { UIResponder.foundFirst = self }
}

/// The Preview tab's viewport: the toolpaths of `plate` while its result is valid, else the objects.
private struct PreviewMode: Equatable {
    let tab: Bool, sliced: Bool, plate: Int
    var on: Bool { tab && sliced }
}

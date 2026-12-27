import Combine
import SwiftUI
import UIKit

/// The split view's secondary column: the 3D canvas with its floating panels, and Orca's canvas
/// toolbar as a desktop-class editor toolbar (UINavigationItem.style = .editor).
///
/// The tools are `centerItemGroups` in upstream order (main toolbar, then the instance/split
/// group, the gizmos, the assembly view). When the column is too narrow, iPadOS folds groups
/// into the overflow menu from the end, keeping their order: the spec's "fold, never rename or
/// reorder", done by the system. The instance/split group collapses into its "More" item first.
/// `customizationIdentifier` lets the user rearrange the bar as on a Mac toolbar.
final class CanvasController: UIViewController {
    unowned let main: MainViewController
    private var cancellables = Set<AnyCancellable>()
    private var items: [String: UIBarButtonItem] = [:]
    /// Each item's tooltip as built (UIKit may keep no primaryAction on a titled item).
    private var itemTips: [String: String] = [:]
    private var toolGroups: [UIBarButtonItemGroup] = []
    private var collapseItem: UIBarButtonItem!
    private var pinItem: UIBarButtonItem!
    private var viewItem: UIBarButtonItem!
    private var fitItem: UIBarButtonItem!
    private var sectionItem: UIBarButtonItem!

    init(main: MainViewController) {
        self.main = main
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError() }

    private var app: AppModel { main.app }
    private var win: WindowModel { main.win }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = UIColor(Theme.canvasBackground)
        let canvas = main.canvas
        canvas.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(canvas)
        // The canvas fills the column, under the bar's glass; panels sit in the safe area.
        NSLayoutConstraint.activate([
            canvas.topAnchor.constraint(equalTo: view.topAnchor),
            canvas.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        let safe = view.safeAreaLayoutGuide
        // T80: the bar's glass takes on what lies under it, so over the dark mode's mid-grey 3D view it was mid-grey too and
        // its icons hard to see: a dark band under the bar, fading out below it. Light mode needs none.
        let shade = BarShade()
        shade.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(shade)
        NSLayoutConstraint.activate([
            shade.topAnchor.constraint(equalTo: view.topAnchor),
            shade.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            shade.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            shade.bottomAnchor.constraint(equalTo: safe.topAnchor, constant: 14),
        ])
        // T56: the legend top right, left of the layer slider's column (2.5.1 render_legend: pivot (1, 0) at canvas width
        // − the slider's margin, 4 px down), at most 3/4 of the canvas high (its max_height; a taller one scrolls).
        let legend = overlay(PreviewLegendView()) { [
            $0.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            $0.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -88),
            $0.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 12),
            $0.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, multiplier: 0.75),
        ] }
        // The legend keeps its own height (folded, or shorter than the cap): the G-code window under it, pinned to the
        // moves slider at 999, takes the slack. With equal hugging the solver stretched the legend instead and its
        // content sat centred in a tall box (a folded legend halfway down the canvas, no room left for the window).
        legend.setContentHuggingPriority(.required, for: .vertical)
        // T72: the Design tab's tool bar, value box and tool card
        overlay(DesignToolbarView()) { [
            $0.topAnchor.constraint(equalTo: safe.topAnchor, constant: 8),
            $0.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            $0.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 10),
            $0.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -10),
        ] }
        overlay(DesignValueView()) { [
            $0.topAnchor.constraint(equalTo: safe.topAnchor, constant: 72),
            $0.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
        ] }
        overlay(DesignToolCardView()) { [
            $0.topAnchor.constraint(equalTo: safe.topAnchor, constant: 72),
            $0.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -10),
            $0.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -10),
        ] }
        overlay(LayerSliderView()) { [
            $0.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            $0.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -90),
            $0.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -10),
        ] }
        // The G-code window under the legend, right-aligned with it (2.5.1 GCodeWindow::render: top = legend height + 2,
        // + 6 gap; right = the legend's right; as wide as its lines, up to the canvas's left edge), down to the moves
        // slider (T34). Under a legend that leaves no room it shrinks to nothing rather than overlap it.
        overlay(GcodeWindowView()) { v in
            let bottom = v.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -128)
            bottom.priority = UILayoutPriority(999)
            v.setContentHuggingPriority(UILayoutPriority(1), for: .vertical)
            return [
                v.topAnchor.constraint(equalTo: legend.bottomAnchor, constant: 8),
                bottom,
                v.heightAnchor.constraint(greaterThanOrEqualToConstant: 0),
                v.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -88),
                v.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 12),
            ]
        }
        // T34: the moves slider, at the bottom above the plate bar, clear of the layer slider's column (88 pt).
        overlay(MovesSliderView()) { v in
            let w = v.widthAnchor.constraint(equalToConstant: 640)
            w.priority = UILayoutPriority(999)
            let c = v.centerXAnchor.constraint(equalTo: safe.centerXAnchor)
            c.priority = .defaultHigh
            return [
                v.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -62),
                v.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 12),
                v.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -88),
                w, c,
            ]
        }
        let toasts = overlay(ToastStackView()) { [
            // Above the plate bar (bottom left), which a wide toast covered ("Slicing complete"); in Preview above the
            // moves slider too
            self.toastBottom($0, safe),
            $0.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            // Clear of Preview's layer slider on the right edge
            $0.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -200),
        ] }
        toasts.isUserInteractionEnabled = false   // no buttons in them: a touch goes to what lies under
        let gizmo = overlay(GizmoPanelView()) { _ in [] }   // placed by PanelDock (T77)
        // One stack, as the desktop's notifications: the object's card stood on top of a job's progress
        overlay(VStack(alignment: .trailing, spacing: 0) { ValidationNoticesView(); SliceStatusView() }.noticeCards(in: notices), in: notices) { v in
            let bottom = v.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -14)
            bottom.priority = UILayoutPriority(700)   // gives way to a tool's panel at the bottom (PanelDock), whose rows hold at 750
            return [
                bottom,
                self.rightEdge(v, safe),
                v.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 14),
            ]
        }
        overlay(PlateBarView()) { [
            $0.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -14),
            $0.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 14),
        ] }
        // T64: the texture UV editor, shown while the core has it open (Checker, Distortion and Unwrap open it by themselves)
        UVEditorModel.shared.app = app
        let uv = main.hosting(UVEditorPaneView())
        addChild(uv)
        uv.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(uv.view)
        uv.didMove(toParent: self)
        let uvDock = UVEditorDock(uv.view, panel: gizmo, safe: safe)
        self.uvDock = uvDock
        panelDock = PanelDock(gizmo, notices: notices, in: view, canvas: canvas, win: win) { uvDock.low = $0 }
        overlay(DailyTipsPanel(help: app.help)) { [   // T43
            $0.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -76),
            self.rightEdge($0, safe),
        ] }
        overlay(OnboardingCardView()) { [
            $0.centerXAnchor.constraint(equalTo: safe.centerXAnchor),
            $0.centerYAnchor.constraint(equalTo: safe.centerYAnchor),
            $0.widthAnchor.constraint(lessThanOrEqualTo: safe.widthAnchor, constant: -24),
        ] }
        // T83: left of the legend in Preview, over it only where a narrow window has no room beside it; in Prepare the
        // tools' panels stand at the left or the bottom
        overlay(SectionOverlay()) { v in
            let beside = v.trailingAnchor.constraint(equalTo: legend.leadingAnchor, constant: -8)
            beside.priority = .defaultHigh
            return [
                v.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
                beside,
                v.leadingAnchor.constraint(greaterThanOrEqualTo: safe.leadingAnchor, constant: 10),
                v.trailingAnchor.constraint(lessThanOrEqualTo: safe.trailingAnchor, constant: -10),
            ]
        }
        buildToolbar()
        observe()
    }

    /// The toasts' bottom: above the plate bar, in Preview above the moves slider (T34).
    private func toastBottom(_ v: UIView, _ safe: UILayoutGuide) -> NSLayoutConstraint {
        let c = v.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -76)
        win.$tab.removeDuplicates()
            .sink { [weak c] t in c?.constant = t == .preview ? -132 : -76 }
            .store(in: &cancellables)
        return c
    }

    @discardableResult
    private func overlay<V: View>(_ v: V, in cards: NoticeCardsView? = nil, _ place: (UIView) -> [NSLayoutConstraint]) -> UIView {
        let h = main.hosting(v)
        h.sizingOptions = .intrinsicContentSize
        addChild(h)
        h.view.translatesAutoresizingMaskIntoConstraints = false
        let placed: UIView = cards ?? h.view
        cards?.embed(h.view)
        view.addSubview(placed)
        h.didMove(toParent: self)
        NSLayoutConstraint.activate(place(placed))
        return placed
    }

    private let notices = NoticeCardsView()

    private var uvDock: UVEditorDock?   // T64
    private(set) var panelDock: PanelDock?   // T77

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        let window = main.view.bounds.size
        panelDock?.layout(window: window, canvas: view.safeAreaLayoutGuide.layoutFrame.width)
    }

    /// The overlays at the right edge of Prepare: they stand clear of the layer height bar (70 pt) while it is open (T63).
    private var rightEdges: [NSLayoutConstraint] = []
    private func rightEdge(_ v: UIView, _ safe: UILayoutGuide) -> NSLayoutConstraint {
        let c = v.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -14)
        rightEdges.append(c)
        return c
    }

    // MARK: Toolbar

    private func buildToolbar() {
        let nav = navigationItem
        nav.style = .editor
        nav.title = ""
        nav.customizationIdentifier = "dev.orcaslicerpad.canvas-toolbar"

        let labels = ToolbarPrefs.shared.labels
        func item(_ t: CanvasTool) -> UIBarButtonItem {
            let img = Self.glyph(t.icon, alpha: t.built ? 1 : 0.35)
            let action = UIAction(title: t.tooltip, image: img) { [weak self] _ in self?.perform(t) }
            let it: UIBarButtonItem
            if labels {
                // The name under the icon (Preferences ▸ Toolbar labels): a button as the item's view.
                var c = UIButton.Configuration.plain()
                c.image = img
                c.imagePlacement = .top
                c.imagePadding = 2
                c.cornerStyle = .fixed   // iPadOS 26 cuts a button's content with its capsule: the names' first and last letters
                c.background.cornerRadius = 0
                c.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 3, bottom: 2, trailing: 3)
                var title = AttributedString(t.title)
                title.font = .systemFont(ofSize: 11, weight: .medium)
                c.attributedTitle = title
                c.baseForegroundColor = t.built ? .label : .tertiaryLabel
                // Not init(configuration:primaryAction:): that takes the action's title (the tooltip,
                // with its shortcut) over the configuration's small name.
                let b = UIButton(configuration: c)
                b.addAction(action, for: .primaryActionTriggered)
                b.toolTip = t.tooltip; b.pointerTip(t.tooltip)
                b.accessibilityIdentifier = "tool-\(t.id)"
                it = UIBarButtonItem(customView: b)
                it.title = t.title
                it.image = img
                // What the toolbar's » overflow lists for this tool once it no longer fits: a
                // custom-view item has no menu entry of its own (the overflow stayed empty, so » did nothing).
                let entry = UIAction(title: t.title, image: img, attributes: t.built ? [] : [.disabled]) { [weak self] _ in
                    self?.perform(t)
                }
                if !t.built { entry.subtitle = "Not built yet" }   // as the context menus say it
                it.menuRepresentation = entry
            } else {
                it = UIBarButtonItem(title: t.title, image: img, primaryAction: action)
            }
            it.accessibilityLabel = t.title + (t.built ? "" : ", not built yet")
            it.accessibilityIdentifier = "tool-\(t.id)"
            items[t.id] = it
            itemTips[t.id] = t.tooltip
            return it
        }
        items = [:]
        let byGroup = Dictionary(grouping: CanvasTool.all, by: \.group)
        var groups: [UIBarButtonItemGroup] = []
        groups.append(.fixedGroup(items: byGroup[.main, default: []].map(item)))
        let more = UIBarButtonItem(title: "More", image: UIImage(systemName: "ellipsis.circle"))
        more.accessibilityIdentifier = "toolbar-more-group"
        groups.append(.optionalGroup(customizationIdentifier: "edit", isInDefaultCustomization: true,
                                     representativeItem: more, items: byGroup[.edit, default: []].map(item)))
        // One group per gizmo, so they fold into the overflow one at a time, from the end.
        for t in byGroup[.gizmo, default: []] {
            groups.append(.optionalGroup(customizationIdentifier: t.id, isInDefaultCustomization: true, items: [item(t)]))
        }
        for t in byGroup[.assembly, default: []] {
            groups.append(.optionalGroup(customizationIdentifier: t.id, isInDefaultCustomization: true, items: [item(t)]))
        }
        toolGroups = groups

        // Orca's collapse-sidebar button (GLCanvas3D's collapse toolbar, ⇧Tab) and, in a medium
        // window, the pin that keeps the sidebar docked.
        collapseItem = UIBarButtonItem(title: "Collapse/Expand the sidebar",
                                       image: Self.glyph("collapse"),
                                       primaryAction: UIAction { [weak self] _ in self?.main.perform(.collapseSidebar) })
        collapseItem.accessibilityIdentifier = "collapseSidebar"
        pinItem = UIBarButtonItem(title: "Keep the sidebar open", image: UIImage(systemName: "pin"),
                                  primaryAction: UIAction { [weak self] _ in
                                      guard let self else { return }
                                      self.win.setPinned(!self.win.sidebarPinned)
                                  })
        pinItem.accessibilityIdentifier = "pinSidebar"
        // GLCanvas3D's canvas popup (the desktop's ≫ at the canvas's top right): the view toggles,
        // each with its check mark from view.options, built when it opens.
        viewItem = UIBarButtonItem(title: "View options", image: UIImage(systemName: "eye"), menu: UIMenu(children: [
            UIDeferredMenuElement.uncached { [weak self] done in
                done(self?.canvasPopupMenus() ?? [])
            }
        ]))
        viewItem.accessibilityIdentifier = "canvasPopup"
        // The canvas toolbar's Fit button, shown while the popup's Zoom button is on (show_canvas_zoom_button)
        fitItem = UIBarButtonItem(title: "Fit camera to scene or selected object.", image: Self.glyph("canvas_zoom"),
                                  primaryAction: UIAction { [weak self] _ in self?.main.fitCamera() })
        fitItem.accessibilityIdentifier = "canvasFit"
        // The canvas toolbar's Section view, on top of the desktop's toolbar: a tap opens its panel, a long
        // press (the icon's right and middle clicks) toggles the cut or turns the plane to the camera.
        sectionItem = UIBarButtonItem(title: "Section view", image: Self.glyph("canvas_section"),
                                      primaryAction: UIAction { [weak self] _ in self?.toggleSectionPanel() },
                                      menu: sectionMenu(on: app.sectionActive))
        sectionItem.accessibilityIdentifier = "canvasSection"
        Task { await app.refreshSection() }
        refreshToolbar()
    }

    /// Orca's vector icon drawn at the density's glyph size (21 pt touch / 18 pt Mac): bar items
    /// show an image at its own size, and the SVGs are 40 units.
    static func glyph(_ name: String, alpha: CGFloat = 1) -> UIImage? {
        .orcaIcon(name, side: DensityModel.shared.current.icon, alpha: alpha)
    }

    private func applyDensity() {
        if ToolbarPrefs.shared.labels { buildToolbar(); return }   // the labelled buttons carry their own image
        for t in CanvasTool.all { items[t.id]?.image = Self.glyph(t.icon, alpha: t.built ? 1 : 0.35) }
        collapseItem?.image = Self.glyph("collapse")
        fitItem?.image = Self.glyph("canvas_zoom")
        sectionItem?.image = Self.glyph(app.sectionActive ? "canvas_section_active" : "canvas_section")
    }

    // MARK: Section view panel (GLCanvas3D::_render_section_view_panel)

    /// Open or close the panel under the bar (SectionOverlay). The canvas stays live beside it, so the view can be
    /// turned before Set viewing angle, as on the desktop where the panel stays up until the icon is clicked again or
    /// Esc is pressed.
    func toggleSectionPanel() {
        arrangePanel?.dismiss(animated: false)
        win.sectionPanel.toggle()
    }

    var sectionPanelOpen: Bool { win.sectionPanel }

    /// The icon's long press: the toggle says what it will do.
    private func sectionMenu(on: Bool) -> UIMenu {
        UIMenu(children: [
            UIAction(title: on ? "Turn off section view" : "Turn on section view") { [weak self] _ in self?.app.toggleSection() },
            UIAction(title: "Set viewing angle") { [weak self] _ in self?.app.alignSection() },
        ])
    }

    // MARK: Arrange options (GLCanvas3D::_render_arrange_menu, T30)

    /// The toolbar's Arrange item: opens the Arrange options window under it, or closes it (the desktop's toggled item).
    /// A tap elsewhere closes it too (_deactivate_arrange_menu on any canvas click), so nothing passes through.
    func toggleArrangePanel() {
        if let open = presentedViewController as? ArrangeOptionsController { open.dismiss(animated: true); return }
        win.sectionPanel = false
        guard presentedViewController == nil else { return }
        let panel = ArrangeOptionsController(app: app)
        panel.onClose = { [weak self] in self?.setArrangeItemPressed(false) }
        if let pop = panel.popoverPresentationController {
            // Under the bar at the Arrange button, as the section panel: a popover from the glass bar item covers the bar.
            let top = view.safeAreaLayoutGuide.layoutFrame.minY
            let x = toolItemView("arrange").map { $0.convert(CGPoint(x: $0.bounds.midX, y: 0), to: view).x } ?? view.bounds.midX
            pop.sourceView = view
            pop.sourceRect = CGRect(x: x, y: top, width: 1, height: 1)
            pop.permittedArrowDirections = [.up]
        }
        setArrangeItemPressed(true)
        present(panel, animated: true)
    }

    var arrangePanel: ArrangeOptionsController? { presentedViewController as? ArrangeOptionsController }

    /// GLCanvas3D::on_mouse's _deactivate_arrange_menu: a touch down on the canvas closes the window and is not a pick.
    /// True while it is open or closing (the system's own outside-tap dismissal may have started it).
    func closeArrangeOnCanvasDown() -> Bool {
        guard let open = arrangePanel else { return false }
        if !open.isBeingDismissed { open.dismiss(animated: true) }
        return true
    }
    /// The Arrange item drawn pressed while its window is open (the desktop's toggled item).
    var arrangeItemPressed: Bool { items["arrange"]?.isSelected ?? false }

    /// The tooltip a toolbar item was given (the labelled button's toolTip, else its action's title), nil without the item.
    func toolItemTooltip(_ id: String) -> String? {
        guard let it = items[id] else { return nil }
        if let b = it.customView as? UIButton, let t = b.toolTip { return t }
        return it.primaryAction?.title ?? itemTips[id]
    }

    /// A toolbar item's view on screen (the custom button with labels on), nil when it is folded into the overflow.
    func toolItemView(_ id: String) -> UIView? {
        guard let it = items[id] else { return nil }
        if let v = it.customView, v.window != nil { return v }
        let key = NSSelectorFromString("view")
        let v = it.responds(to: key) ? it.value(forKey: "view") as? UIView : nil
        return v?.window == nil || (v?.bounds.width ?? 0) < 1 ? nil : v
    }

    private func setArrangeItemPressed(_ on: Bool) {
        items["arrange"]?.isSelected = on
        (items["arrange"]?.customView as? UIButton)?.isSelected = on
    }

    func refreshToolbar() {
        guard collapseItem != nil else { return }
        var leading: [UIBarButtonItem] = []
        if !(main.split?.isCollapsed ?? false) { leading.append(collapseItem) }
        if win.tier != .wide && !(main.split?.isCollapsed ?? false) {
            pinItem.image = UIImage(systemName: win.sidebarPinned ? "pin.fill" : "pin")
            leading.append(pinItem)
        }
        navigationItem.leadingItemGroups = leading.isEmpty ? [] : [.fixedGroup(items: leading)]
        let fit = JSON.bool(app.viewOptions, "show_canvas_zoom_button")
        let canvasItems: [UIBarButtonItem] = (win.tab == .design ? [] : [sectionItem]) + [viewItem] + (fit ? [fitItem] : [])
        navigationItem.trailingItemGroups = win.isCanvasTab ? [.fixedGroup(items: canvasItems)] : []
        if !win.isCanvasTab || win.tab == .design, sectionPanelOpen { win.sectionPanel = false }
        if win.tab != .prepare, let open = arrangePanel { open.dismiss(animated: false) }
        // The Mac shows the canvas toolbar in Prepare only.
        navigationItem.centerItemGroups = win.tab == .prepare ? toolGroups : []
        for t in CanvasTool.all {
            let on = isEnabled(t)
            items[t.id]?.isEnabled = on
            (items[t.id]?.customView as? UIButton)?.isEnabled = on
            (items[t.id]?.menuRepresentation as? UIAction)?.attributes = on && t.built ? [] : [.disabled]
        }
    }

    private func observe() {
        Publishers.MergeMany(app.$objects.map { _ in () }.eraseToAnyPublisher(),
                             app.$selection.map { _ in () }.eraseToAnyPublisher(),
                             app.$filaments.map { _ in () }.eraseToAnyPublisher(),   // colour painting: 2+ filaments
                             app.$partSelection.map { _ in () }.eraseToAnyPublisher(),   // Assemble: volumes in the selection
                             app.$assembleView.map { _ in () }.eraseToAnyPublisher(),
                             app.$listSelection.map { _ in () }.eraseToAnyPublisher(),   // T37: the Cut connectors row
                             app.$assembleExplosion.map { _ in () }.eraseToAnyPublisher(),
                             win.$tab.map { _ in () }.eraseToAnyPublisher(),
                             win.$tier.map { _ in () }.eraseToAnyPublisher(),
                             win.$sidebarPinned.map { _ in () }.eraseToAnyPublisher(),
                             app.$viewOptions.map { _ in () }.eraseToAnyPublisher())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] in self?.refreshToolbar() }
            .store(in: &cancellables)
        app.$sectionRatio.map { $0 > 0 }.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] on in
                self?.sectionItem?.image = Self.glyph(on ? "canvas_section_active" : "canvas_section")
                self?.sectionItem?.menu = self?.sectionMenu(on: on)
            }
            .store(in: &cancellables)
        // A tool that opens closes Arrange options (the desktop's _deactivate_arrange_menu while a gizmo runs).
        win.$gizmo.removeDuplicates().receive(on: DispatchQueue.main)
            .sink { [weak self] g in
                if g != nil, let open = self?.arrangePanel { open.dismiss(animated: true) }
                self?.rightEdges.forEach { $0.constant = g == LayersPanelView.gizmo ? -94 : -14 }
            }
            .store(in: &cancellables)
        ToolbarPrefs.shared.$labels.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.buildToolbar() }
            .store(in: &cancellables)
        // T67: a changed key is in the tools' tooltips
        app.$shortcutRevision.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.buildToolbar() }
            .store(in: &cancellables)
        DensityModel.shared.$current.removeDuplicates().dropFirst().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.applyDensity() }
            .store(in: &cancellables)
    }

    /// The canvas popup's items as they are now; T65: "Show raw G-code (belt only)" is last, only in the Preview of a belt
    /// printer's print (GLCanvas3D.cpp:11367).
    func canvasPopupMenus() -> [UIMenu] {
        let belt: [[MenuAction]] = main.isEnabled(.showBeltRaw) ? [[.showBeltRaw]] : []
        return (MenuAction.canvasPopupGroups + belt).map { group in
            UIMenu(options: .displayInline, children: group.map { a in
                let perspective = a == .perspective   // the popup's Perspective is a toggle, not the View menu's radio
                let on = perspective ? JSON.bool(app.viewOptions, "use_perspective_camera", true)
                                     : a == .showBeltRaw ? app.preview.beltDesigned == false   // lit = the raw view
                                     : a.viewKey.map { JSON.bool(app.viewOptions, $0) } ?? false
                let act = UIAction(title: a.popupTitle, state: on ? .on : .off) { [weak self] _ in
                    guard let self else { return }
                    if perspective { self.app.setViewOption("use_perspective_camera", !on) } else { self.main.perform(a) }
                }
                if !popupEnabled(a) { act.attributes = .disabled }
                act.accessibilityIdentifier = "view-\(a.rawValue)"
                return act
            })
        }
    }

    /// The popup's enable rules (create_menu_item's conditions): Overhangs, Focus mode and Labels in
    /// Prepare only; Outline, Wireframe and X-Ray not in Preview; the navigator, axes, gridlines and centre
    /// of mass not in the Assembly view; a flag the core doesn't report stays disabled.
    func popupEnabled(_ a: MenuAction) -> Bool {
        let preview = win.tab == .preview, assembly = app.assembleView
        if a == .perspective { return win.isCanvasTab && app.viewOptions["use_perspective_camera"] != nil }
        guard main.isEnabled(a) else { return false }
        switch a {
        case .showOverhang, .focusMode, .showLabels: return !preview && !assembly
        case .showOutline, .showWireframe, .showXray: return !preview
        case .show3DNavigator, .showAxes, .showGridlines, .showCenterOfMass: return !assembly
        default: return true
        }
    }

    // MARK: Tool actions (round 5b: every tool works or is dimmed and says "not built yet")

    private func isEnabled(_ t: CanvasTool) -> Bool {
        guard t.built else { return true }   // dimmed, but a tap explains
        switch t.id {
        case "add": return true
        case "addplate": return app.canAddPlate   // PartPlateList's maximum (plates_max)
        case "orient", "arrange": return app.hasObjects
        case "fewer": return app.canDecreaseInstances   // Plater::can_decrease_instances: a selected object with 2 or more
        // T37: the Cut connectors row selected: Move / Rotate / Scale off (2.5.1 part_selection_changed)
        case "move", "rotate", "scale": return app.hasSelection && !app.cutConnectorsSelected
        case "more", "splitobjects", "splitvolumes", "flatten", "cut": return app.hasSelection
        case "assembly_view": return app.canAssemble || app.assembleView
        // GLGizmoPainterBase::on_is_activable: one full instance selected; colour painting also needs 2+ filaments.
        case "support", "seam", "fuzzyskin": return app.selection.count == 1
        case "mmu": return app.selection.count == 1 && app.filaments.count > 1
        // T12 on_is_activable rules: GLGizmoSimplify one full object or one part.
        case "simplify": return app.selection.count == 1
        // GLGizmoMeshBoolean: one full instance of an object with more than one part.
        case "meshboolean": return app.selection.count == 1 && (app.objects.first { app.selection.contains($0.id) }?.parts.count ?? 0) > 1
        // GLGizmoBrimEars: one full instance selected.
        case "brimears": return app.selection.count == 1
        // GLGizmoMeasure: any selection with a volume (selection.volumes_count() > 0).
        case "measure": return app.hasSelection
        // GLGizmoAssembly: two or more volumes in the selection; in the Assembly view also an explosion ratio of 1.
        case "assembly":
            if app.assembleView && abs(app.assembleExplosion - 1) >= 0.01 { return false }
            return app.selectedVolumes >= 2
        // GLGizmoTextureDisplacement: a painter (one full instance selected), never in the Assembly view.
        case "texture": return app.selection.count == 1 && !app.assembleView
        // GLGizmoEmboss: always (GLGizmoBase::on_is_activable); with nothing selected it makes a new text object.
        case "emboss": return true
        // GLGizmoSVG: always (on_is_activable); without an SVG selected it asks for a file and adds it.
        case "svg": return true
        // T63: GLCanvas3D's layersediting item: Plater::can_layers_editing (one object), never in the Assembly view.
        case "layersediting": return app.selection.count == 1 && !app.assembleView
        default: return false
        }
    }

    /// Whether the toolbar button is enabled (the flow: a disabled tool's key does nothing, as its button).
    func isToolEnabled(_ id: String) -> Bool { items[id]?.isEnabled ?? false }

    /// A tap on a toolbar button (the scripted flow): the button's own action, and only when the
    /// button is enabled. False when it is disabled or missing.
    func tapTool(_ id: String) -> Bool {
        guard let it = items[id], it.isEnabled, let t = CanvasTool.all.first(where: { $0.id == id }) else { return false }
        perform(t)
        return true
    }

    private func perform(_ t: CanvasTool) {
        guard t.built else { app.toast("\(t.title): not built yet"); return }
        // SVG: the selected SVG volume opens in the tool; otherwise the file comes first and is embossed as a part of
        // the selected object, or as a new object with nothing (or several) selected (GLGizmoSVG::create_volume).
        if t.id == "svg", win.gizmo != SvgPanelView.gizmo, SvgPanelView.svgSelection(app) == nil {
            main.addSVG(["type": app.selection.count == 1 ? "part" : "invalid"])
            return
        }
        if let g = t.gizmo { win.gizmo = win.gizmo == g ? nil : g; return }   // a second tap closes it, as on the desktop
        switch t.id {
        case "add": main.presentImportPicker()
        case "addplate": app.addPlate()
        case "assembly_view": win.gizmo = nil; app.setAssembleView(!app.assembleView)
        case "orient": app.orient()
        case "arrange": toggleArrangePanel()   // T30: 2.5.1's toolbar item opens Arrange options (A / ⇧A arrange)
        case "more": main.perform(.addInstance)   // Plater::increase_instances (objects.instances {delta: 1})
        case "fewer": app.removeInstance()
        case "splitobjects": app.split(toParts: false)
        case "splitvolumes": app.split(toParts: true)
        default: app.toast("\(t.title): not built yet")
        }
    }
}

/// T80: the dark band under the canvas toolbar in dark mode. It takes no touches.
final class BarShade: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        let g = layer as! CAGradientLayer
        let ink = UIColor(red: 0.07, green: 0.07, blue: 0.09, alpha: 1)
        g.colors = [0.88, 0.88, 0].map { ink.withAlphaComponent($0).cgColor }
        g.locations = [0, 0.72, 1]
        show()
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: BarShade, _) in v.show() }
    }
    required init?(coder: NSCoder) { fatalError() }

    private func show() { isHidden = traitCollection.userInterfaceStyle != .dark }
}

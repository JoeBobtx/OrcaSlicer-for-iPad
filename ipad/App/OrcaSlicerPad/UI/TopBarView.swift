import SwiftUI
import UIKit

enum Theme {
    /// Orca's brand green (#009688).
    static let accent = Color(red: 0, green: 0.588, blue: 0.533)
    static let topBar = Color(red: 0.16, green: 0.18, blue: 0.20)
    static let topBarText = Color(white: 0.92)
    /// The 3D view's own background (upstream's DEFAULT_BG_LIGHT_COLOR and _DARK): what shows before its first frame.
    static let canvasBackground = Color(uiColor: UIColor { t in
        t.userInterfaceStyle == .dark ? UIColor(red: 0.329, green: 0.329, blue: 0.353, alpha: 1) : UIColor(white: 0.906, alpha: 1)
    })
    static let sidebarBackground = Color(uiColor: .systemBackground)
    static let sectionHeader = Color(uiColor: .secondarySystemBackground)

    static func color(hex: String) -> Color {
        Color(uiColor: UIColor(hex: hex) ?? .black)   // "#RRGGBB" or "#RRGGBBAA"
    }

    static func time(_ s: Double) -> String {
        let t = Int(s), h = t / 3600, m = (t % 3600) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m \(t % 60)s"
    }
}

/// The desktop's top bar: the main tabs (MainFrame's tab panel: Home, Prepare, Preview, Device,
/// Project with Orca's tab icons) and the two side buttons on the right, "Slice plate ▾" and the
/// print button ▾ (MainFrame::create_side_tools). Touch adds the ≡ menu (the menu bar's menus)
/// and Orca's save/undo/redo top-bar icons. It starts after the iPadOS window controls.
///
/// `ViewThatFits` picks the largest arrangement that fits the window; smaller ones fold items
/// away, never renaming or reordering them:
/// 1. everything, as on the Mac;
/// 2. Home folded into the ≡ menu;
/// 3. tabs as icons with tooltips (always, in short windows);
/// 4. compact: Prepare · Preview · Device plus "…", Slice plus one ▾ menu, undo/redo in ≡ ▸ Edit.
struct TopBarView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var actions: WindowActions
    @EnvironmentObject var density: DensityModel
    @EnvironmentObject var design: DesignModel
    @Environment(\.verticalSizeClass) private var vSize

    /// The desktop makes the Design page only while its preference is on (MainFrame, enable_cad_feature).
    private var allTabs: [WindowModel.Tab] { WindowModel.Tab.builtIn.filter { $0 != .design || design.enabled } }

    private enum TabStyle { case labels, icons }

    var body: some View {
        let d = density.current
        let short = vSize == .compact
        HStack(spacing: d.isMac ? 0 : 4) {
            AppMenuButton(actions: actions, win: win)
                .frame(width: d.isMac ? d.tool + 4 : d.hit, height: d.hit)
                .accessibilityLabel("Menu")
            ViewThatFits(in: .horizontal) {
                if !short {
                    arrangement(d, tabs: allTabs, style: .labels)
                    arrangement(d, tabs: allTabs.filter { $0 != .home }, style: .labels)
                    // Portrait: save/undo/redo (touch additions, not Mac items) fold into ≡ first.
                    arrangement(d, tabs: allTabs.filter { $0 != .home }, style: .labels, edits: false)
                }
                arrangement(d, tabs: allTabs, style: .icons)
                compactArrangement(d)
            }
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.topBar)
    }

    private func arrangement(_ d: Density, tabs: [WindowModel.Tab], style: TabStyle, edits: Bool = true) -> some View {
        HStack(spacing: d.isMac ? 4 : 8) {
            if edits {
                barIcon("topbar_save", "Save Project", .saveProject, d)
                barIcon("topbar_undo", "Undo", .undo, d)
                barIcon("topbar_redo", "Redo", .redo, d)
                Rectangle().fill(Color.white.opacity(0.18)).frame(width: 1, height: d.tool * 0.6).padding(.horizontal, 4)
            }
            HStack(spacing: 2) {
                ForEach(tabs) { tabButton($0, d, style: style) }
                PluginTabButtons(plugins: app.plugins, d: d, labels: style == .labels)
            }
            Spacer(minLength: 12)
            AccountButton(cloud: app.cloud, d: d)
            sliceButton(d)
            printButton(d)
        }
        .onAppear { setFolded(allTabs.filter { !tabs.contains($0) }) }
    }

    private func compactArrangement(_ d: Density) -> some View {
        HStack(spacing: 4) {
            compactTabs(d)
            Spacer(minLength: 4)
            AccountButton(cloud: app.cloud, d: d, compact: true)
            compactSideButtons(d)
        }
        .onAppear { setFolded([.home, .project]) }
    }

    private func setFolded(_ tabs: [WindowModel.Tab]) {
        if win.foldedTabs != tabs { DispatchQueue.main.async { win.foldedTabs = tabs } }
    }

    // MARK: Tabs

    private func tabButton(_ tab: WindowModel.Tab, _ d: Density, style: TabStyle) -> some View {
        let on = win.tab == tab
        return Button { win.tab = tab } label: {
            HStack(spacing: 6) {
                OrcaIcon(tab.icon, size: d.smallIcon)
                if tab != .home && style == .labels {
                    Text(tab.rawValue).font(.system(size: d.font, weight: on ? .semibold : .regular)).lineLimit(1)
                }
            }
            .foregroundStyle(on ? Color.white : Theme.topBarText.opacity(0.85))
            .padding(.horizontal, style == .labels ? (d.isMac ? 8 : 12) : 10).frame(height: d.tool)
            .background(on ? Theme.accent : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .hitArea(d)
        }
        .buttonStyle(.pointer)
        .tip(tab.rawValue)
        .accessibilityLabel(tab.rawValue)
        .accessibilityIdentifier("tab-\(tab.rawValue)")
        .flowTarget("tab-\(tab.rawValue)") { win.tab = tab }
    }

    private func compactTabs(_ d: Density) -> some View {
        let visible: [WindowModel.Tab] = [.prepare, .preview, .device]
        return HStack(spacing: 4) {
            Picker("Tab", selection: Binding(get: { visible.contains(win.tab) ? win.tab : .prepare },
                                             set: { win.tab = $0 })) {
                ForEach(visible) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .frame(minWidth: 220, maxWidth: 300)
            Menu {
                ForEach([WindowModel.Tab.home, .project] + (design.enabled ? [.design] : [])) { t in
                    Button { win.tab = t } label: { Label(t.rawValue, image: t.icon) }
                }
                PluginTabMenu(plugins: app.plugins)
            } label: {
                Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold))
                    .frame(width: d.tool, height: d.tool)
                    .foregroundStyle(visible.contains(win.tab) ? Theme.topBarText : Theme.accent)
            }
            .accessibilityLabel("More tabs")
            .accessibilityIdentifier("tabs-more")
        }
    }

    // MARK: Side buttons (Slice plate ▾, print ▾)

    private var canSlice: Bool { app.hasObjects && !app.slice.isRunning }

    private func sliceButton(_ d: Density) -> some View {
        SideButton(height: d.tool, hit: d.hit, filled: true, enabled: canSlice, fontSize: d.font) {
            actions.perform(Self.sliceAction(win))
        } label: {
            if case .running(let pct, _) = app.slice {
                ProgressView().tint(.white).controlSize(.small)
                Text("\(pct)%").monospacedDigit()
            } else {
                Text(Self.sliceAction(win).title)
            }
        } menu: {
            sliceModeButton(all: true)
            sliceModeButton(all: false)
            groupingItems
        }
        .accessibilityIdentifier("slicePlate")
        .flowTarget("slicePlate") { actions.perform(Self.sliceAction(win)) }
    }

    /// T25: the print button's action: a window's scripted override, else the core's (device.state `selected`), else the first.
    static func printCurrent(_ app: AppModel, _ win: WindowModel) -> MenuAction {
        win.printAction ?? app.printSelected.flatMap { app.printActions.contains($0) ? $0 : nil } ?? app.printActions.first ?? .sendGcode
    }

    /// T25: a dropdown pick (2.5.1 MainFrame::select_print_action: print_action.select stores it when remembered).
    static func pickPrint(_ a: MenuAction, _ app: AppModel, _ win: WindowModel) {
        win.printAction = nil
        Task { await app.selectPrintAction(a) }
    }

    private func printButton(_ d: Density) -> some View {
        let current = Self.printCurrent(app, win)
        return SideButton(height: d.tool, hit: d.hit, filled: false, enabled: actions.isEnabled(current), fontSize: d.font) {
            actions.perform(current)
        } label: {
            Text(Self.printLabel(current))
        } menu: {
            ForEach(app.printActions, id: \.self) { a in
                Button(Self.printLabel(a)) { Self.pickPrint(a, app, win) }
            }
        }
        .accessibilityIdentifier("printButton")
        .flowTarget("printButton") { actions.perform(current) }
    }

    private func compactSideButtons(_ d: Density) -> some View {
        HStack(spacing: 4) {
            Button { actions.perform(Self.sliceAction(win)) } label: {
                Group {
                    if case .running(let pct, _) = app.slice { Text("\(pct)%").monospacedDigit() } else { Text("Slice") }
                }
                .font(.system(size: d.font, weight: .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 12).frame(height: d.tool)
                .background(canSlice ? Theme.accent : Color.gray.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                .hitArea(d)
            }
            .buttonStyle(.pointer)
            .disabled(!canSlice)
            .accessibilityIdentifier("slicePlate")
            Menu {
                sliceModeButton(all: true)
                sliceModeButton(all: false)
                groupingItems
                Divider()
                ForEach(app.printActions, id: \.self) { a in
                    Button(Self.printLabel(a)) { Self.pickPrint(a, app, win); actions.perform(a) }
                        .disabled(!actions.isEnabled(a))
                }
            } label: {
                Image(systemName: "chevron.down").font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Theme.topBarText)
                    .frame(width: d.tool, height: d.tool)
                    .hitArea(d)
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.white.opacity(0.3)))
            }
            .accessibilityLabel("Slice and print options")
            .accessibilityIdentifier("sideMenu")
        }
    }

    /// T71: FilamentGroupPopup, which the desktop opens at the Slice button of a two-nozzle Bambu printer: how the filaments
    /// are grouped to the nozzles, for the plate or for every plate while the button slices all.
    @ViewBuilder private var groupingItems: some View {
        if let g = app.filamentMap {
            Section("Filament grouping") {
                ForEach(g.modes) { m in
                    Button { Task { await app.setFilamentMapMode(m.id, all: win.sliceAll) } } label: {
                        if g.mode == m.id || (g.isManual && m.id == "manual") { Image(systemName: "checkmark") }
                        Text(m.name)
                        Text(m.note.isEmpty ? m.text : m.note)
                    }
                    .disabled(!m.enabled)
                    .accessibilityIdentifier("grouping-\(m.id)")
                }
            }
        }
    }

    /// Slice ▾'s entries set the button's mode and label, as MainFrame's slice option popup does; the button slices.
    private func sliceModeButton(all: Bool) -> some View {
        let a: MenuAction = all ? .sliceAll : .slicePlate
        return Button { win.sliceAll = all } label: {
            if win.sliceAll == all { Label(a.title, systemImage: "checkmark") } else { Text(a.title) }
        }
        .accessibilityIdentifier(all ? "sliceModeAll" : "sliceModePlate")
    }

    /// What the slice button does now: Slice all or Slice plate (the dropdown's mode).
    static func sliceAction(_ win: WindowModel) -> MenuAction { win.sliceAll ? .sliceAll : .slicePlate }

    /// The print dropdown's own labels (print_select_type_label), which differ from the menu bar's.
    static func printLabel(_ a: MenuAction) -> String {
        switch a {
        case .exportGcode: return "Export G-code file"
        case .exportSlicedFile: return "Export plate sliced file"
        default: return a.title
        }
    }

    private func barIcon(_ icon: String, _ label: String, _ a: MenuAction, _ d: Density) -> some View {
        let enabled = actions.isEnabled(a)
        return Button { actions.perform(a) } label: {
            OrcaIcon(icon, size: d.icon, enabled: enabled)
                .frame(width: d.tool, height: d.tool)
                .hitArea(d)
        }
        .buttonStyle(.pointer)
        .disabled(!enabled)
        .accessibilityLabel(label)
        .tip(label)
        .hoverEffect(.highlight)
        .flowTarget("bar-\(label)") { actions.perform(a) }
    }
}

/// Upstream's SideButton pair: a wide button and a narrow ▾ part that opens the options.
struct SideButton<L: View, M: View>: View {
    let height: CGFloat
    /// The touch target (≥ 44 pt with touch); the visible button stays `height` tall.
    let hit: CGFloat
    let filled: Bool
    let enabled: Bool
    let fontSize: CGFloat
    let action: () -> Void
    @ViewBuilder let label: () -> L
    @ViewBuilder let menu: () -> M

    var body: some View {
        let fg: Color = filled ? .white : (enabled ? Theme.topBarText : Color.gray)
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 6) { label() }
                    .font(.system(size: fontSize, weight: .semibold))
                    .foregroundStyle(fg)
                    .padding(.horizontal, 12).frame(height: height)
                    .contentShape(Rectangle().inset(by: -max(0, hit - height) / 2))
            }
            .buttonStyle(.pointer)
            .disabled(!enabled)
            Rectangle().fill(fg.opacity(0.35)).frame(width: 1, height: height * 0.55)
            Menu { menu() } label: {
                Image(systemName: "chevron.down").font(.system(size: fontSize - 3, weight: .bold))
                    .foregroundStyle(filled ? .white : Theme.topBarText)
                    .frame(width: height * 0.8, height: height)
                    .contentShape(Rectangle().inset(by: -max(0, hit - height) / 2))
            }
        }
        .background(filled ? (enabled ? Theme.accent : Color.gray.opacity(0.5)) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(filled ? Color.clear : Color.white.opacity(0.3)))
        .hoverEffect(.highlight)
    }
}

/// The ≡ button: the same menus as the menu bar (for touch, where the menu bar is hidden), with
/// unavailable items dimmed, plus the tabs that this window's width folded away. Rebuilt each
/// time it opens so the dimming is current.
struct AppMenuButton: UIViewRepresentable {
    let actions: WindowActions
    let win: WindowModel

    func makeUIView(context: Context) -> UIButton {
        let b = UIButton(type: .system)
        b.setImage(UIImage(systemName: "line.3.horizontal"), for: .normal)
        b.tintColor = UIColor(Theme.topBarText)
        b.showsMenuAsPrimaryAction = true
        b.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak actions, weak win] done in
            guard let actions, let win else { return done([]) }
            var items: [UIMenuElement] = []
            let folded = win.foldedTabs.contains(.project) ? [] : win.foldedTabs   // compact: they are under "…"
            if !folded.isEmpty {
                items.append(UIMenu(options: .displayInline, children: folded.map { t in
                    UIAction(title: t.rawValue, image: UIImage(named: t.icon)) { [weak win] _ in win?.tab = t }
                }))
            }
            items += (MenuSpec.all + [MenuSpec.app]).map { g in
                UIMenu(title: g.title, children: Self.elements(g.items, actions))
            }
            done(items)
        }])
        b.accessibilityIdentifier = "appMenu"
        return b
    }

    func updateUIView(_ uiView: UIButton, context: Context) {}

    @MainActor
    static func elements(_ entries: [MenuSpec.Entry], _ actions: WindowActions) -> [UIMenuElement] {
        var out: [UIMenuElement] = [], run: [UIMenuElement] = []
        func flush() { if !run.isEmpty { out.append(UIMenu(options: .displayInline, children: run)); run = [] } }
        for e in entries {
            switch e {
            case .item(let a):
                let act = UIAction(title: a.title) { [weak actions] _ in actions?.perform(a) }
                if let l = ShortcutKeys.menuLabel(a) { act.subtitle = l }
                if !actions.isEnabled(a) { act.attributes = .disabled }
                run.append(act)
            case .separator: flush()
            case .submenu(let t, let c): run.append(UIMenu(title: t, children: elements(c, actions)))
            case .recent: run.append(MenuSpec.recentMenu(actions))
            }
        }
        flush()
        return out
    }
}

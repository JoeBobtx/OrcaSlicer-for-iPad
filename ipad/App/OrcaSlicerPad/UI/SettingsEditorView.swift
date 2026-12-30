import SwiftUI

/// The generated settings editor (UI-ADAPTATION.md rules; data from SettingsStore, so no setting
/// is named in code). The desktop shows the process pages in the sidebar and the printer and
/// filament settings in their own dialogs; here the sidebar embeds the pages (`embedded`), and
/// the dialogs are sheets with the same pages, search, and save / save as / discard.
struct SettingsEditorView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @Environment(\.dismiss) private var dismiss
    let kind: SettingsStore.Kind
    var embedded = false
    var initialPage: String? = nil
    @State private var page: SettingsStore.Page?
    @State private var search = ""
    @State private var saving = false
    /// T39: the Compare presets sheet (2.5.1 DiffPresetDialog).
    @State private var comparing = false
    /// This editor instance (the sheet's or the sidebar's embedded one), the owner of the tooltips its rows open.
    @State private var instance = UUID().uuidString
    @FocusState private var searchFocused: Bool
    /// T25: the kind whose search field has the focus (⌘F), for the flow step.
    static var focusedSearch: SettingsStore.Kind?

    @EnvironmentObject var store: SettingsStore

    var body: some View {
        let d = density.current
        Group {
            if embedded {
                content(d)
            } else {
                NavigationStack {
                    ScrollViewReader { proxy in
                        ScrollView { content(d).padding(.bottom, 20) }
                            .onChange(of: store.jump) { _, j in scroll(proxy, to: j) }
                            .onChange(of: page) { _, _ in scroll(proxy, to: store.jump) }
                    }
                        .onScrollPhaseChange { _, phase in if phase != .idle { store.openTip = nil } }
                        .navigationTitle("\(kind.title) settings")
                        .navigationBarTitleDisplayMode(.inline)
                        .toolbar { toolbar }
                }
                .sheet(isPresented: $saving) {
                    SavePresetSheet(kind: kind).environmentObject(app).environmentObject(density).environmentObject(store)
                }
                .sheet(isPresented: $comparing) {
                    ComparePresetsSheet(kind: kind).environmentObject(app).environmentObject(density)
                }
            }
        }
        .onChange(of: search) { _, _ in store.openTip = nil }
        // T25 ⌘F (Shortcut::Search): the sidebar's embedded pages take it.
        .onChange(of: app.settingsSearchRequest) { _, _ in if embedded, store.item == nil { searchFocused = true } }
        .onChange(of: searchFocused) { _, f in
            if f { Self.focusedSearch = kind } else if Self.focusedSearch == kind { Self.focusedSearch = nil }
        }
        // Only a tooltip this editor's rows opened: another instance disappearing (an embedded editor or an earlier
        // sheet torn down while a sheet settles) leaves the one on screen.
        .onDisappear { if store.openTipOwner == instance { store.openTip = nil; store.openTipOwner = nil } }
        .onAppear { if !embedded { store.sheetEditor = instance } }
        .environment(\.settingsEditorID, instance)
        .onChange(of: store.jump) { _, j in take(j) }
        .task {
            await store.load(kind)
            if let t = initialPage { page = store.pages[kind]?.first { $0.title == t } }
            else { take(store.jump) }   // a sheet opened for a jump
        }
    }

    /// Tab::activate_option: the page holding the option, with the search cleared so the page shows.
    private func take(_ j: SettingsStore.Jump?) {
        guard let j, j.kind == kind, let p = store.page(of: j.key, kind) else { return }
        search = ""
        page = p
        store.jumpedPage[kind] = p.title
    }

    /// The sheet scrolls to the jumped-to field (the sidebar's own scroll view does it for the embedded pages).
    private func scroll(_ proxy: ScrollViewProxy, to j: SettingsStore.Jump?) {
        guard let j, j.kind == kind, store.highlightKey == j.key else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))   // the page's lines laid out first
            withAnimation { proxy.scrollTo("opt-\(j.key)", anchor: .center) }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) {
            Button("Discard") { Task { await store.discard(kind); await app.refreshPresets() } }
                .disabled(!(store.states[kind]?.isDirty ?? false))
        }
        ToolbarItem(placement: .primaryAction) {
            Button("Save as…") { saving = true }.accessibilityIdentifier("settings-save-as")
        }
        ToolbarItem(placement: .confirmationAction) {
            Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).accessibilityIdentifier("settings-done")
        }
    }

    private func content(_ d: Density) -> some View {
        // Simple mode drops the pages with nothing to show (Speed); the open page falls back to the first shown.
        let pages = store.shownPages(kind)
        let current = page.flatMap { p in pages.contains(p) ? p : nil } ?? pages.first
        return VStack(alignment: .leading, spacing: d.isMac ? 6 : 8) {
            if !embedded { presetHeader(d) }
            searchField(d)
            if search.isEmpty {
                PageTabs(pages: pages, modified: Set(pages.filter { store.pageModified(kind, $0) }.map(\.title)), selection: Binding(get: { current }, set: { page = $0; store.openTip = nil }))
                if let current {
                    VariantBar(kind: kind, page: current.title, d: d)
                    pageBody(current, d)
                }
            } else {
                // Search runs over every page, grouped by page as in the desktop's search results.
                ForEach(pages.filter { $0.id != SettingsStore.frequentPage }) { p in
                    let hits = p.groups.filter { !store.lines(kind, $0, search: search).isEmpty }
                    let hidden = store.hiddenHits(kind, p, search: search)
                    if !hits.isEmpty || !hidden.isEmpty {
                        Text(p.title).font(.system(size: d.font + 2, weight: .bold)).foregroundStyle(Theme.accent)
                        pageBody(p, d)
                        ForEach(hidden, id: \.self) { f in hiddenHit(f, d) }
                    }
                }
            }
            if let e = store.lastError { Text(e).font(.system(size: d.smallFont)).foregroundStyle(.red) }
        }
        .padding(.horizontal, embedded ? 0 : d.pad)
        .controlSize(d.controlSize)
        .alert(store.rangeNotice?.title ?? "", isPresented: Binding(get: { store.rangeNotice != nil },
                                                                   set: { if !$0 && store.rangeNotice != nil { store.answerRange(false) } }),
               presenting: store.rangeNotice) { n in
            if n.asks {
                Button("Yes") { store.answerRange(true) }
                Button("No", role: .cancel) { store.answerRange(false) }
            } else {
                Button("OK") { store.answerRange(true) }
            }
        } message: { n in Text(n.text) }
    }

    /// 2.5.1 Tab::m_presets_choice: the title is the preset combo of this tab (a pick is Tab::select_preset, which may
    /// ask about unsaved changes; a filament goes to the slot the sheet edits).
    private func presetHeader(_ d: Density) -> some View {
        let s = store.states[kind]
        let items = kind == .printer ? app.printerList : kind == .print ? app.printList : app.filamentList
        return HStack(spacing: 6) {
            Menu {
                ForEach(items) { p in
                    Button { app.selectPreset(type: kind.rawValue, name: p.name, tab: true) } label: {
                        if p.selected { Label(p.label, systemImage: "checkmark") } else { Text(p.label) }
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(PresetItem.plainLabel(s?.label ?? "")).font(.system(size: d.font, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.system(size: d.smallFont - 2, weight: .semibold)).foregroundStyle(.secondary)
                }
                .foregroundStyle(.primary)
            }
            .disabled(items.isEmpty)
            .accessibilityIdentifier("settings-title-combo-\(kind.rawValue)")
            .flowFrame("settings-title-combo-\(kind.rawValue)")
            if s?.isDirty == true {
                Text("(modified)").font(.system(size: d.smallFont)).foregroundStyle(.orange).flowFrame("settings-modified-\(kind.rawValue)")
            }
            Spacer()
            // T39: 2.5.1 ParamsPanel's compare button ("Compare presets", DiffPresetDialog)
            Button { comparing = true } label: {
                Image(systemName: "arrow.left.arrow.right").font(.system(size: d.font)).frame(width: d.row, height: d.row)
            }
            .buttonStyle(.pointer).foregroundStyle(.secondary)
            .tip("Compare presets")
            .accessibilityLabel("Compare presets")
            .accessibilityIdentifier("settings-compare-\(kind.rawValue)")
            .flowTarget("settings-compare-\(kind.rawValue)") { comparing = true }
            // T39: 2.5.1 Tab::m_btn_delete_preset, shown for a preset that can be overwritten (Tab::update_btns_enabling);
            // the core runs Tab::delete_preset with its refusal and confirmation questions.
            if s?.canOverwrite == true {
                Button { deletePreset() } label: {
                    Image(systemName: "trash").font(.system(size: d.font)).frame(width: d.row, height: d.row)
                }
                .buttonStyle(.pointer).foregroundStyle(.red)
                .tip("Delete this preset")
                .accessibilityLabel("Delete this preset")
                .accessibilityIdentifier("settings-delete-\(kind.rawValue)")
                .flowTarget("settings-delete-\(kind.rawValue)") { deletePreset() }
            }
        }
        .padding(.top, 6)
    }

    private func deletePreset() { Task { _ = await store.deletePreset(kind); await app.refreshPresets() } }

    private func searchField(_ d: Density) -> some View {
        HStack(spacing: 6) {
            searchBox(d)
            // 2.5.1 Tab::m_undo_btn: the revert arrow while the preset is modified (all pages back to the saved
            // preset, Tab::on_roll_back_value), in the sheet and on the sidebar's embedded pages.
            if store.states[kind]?.isDirty == true {
                Button { revertAll() } label: {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: d.font, weight: .semibold))
                        .frame(width: d.row, height: d.row)
                }
                .buttonStyle(.pointer).foregroundStyle(.orange)
                .tip(store.item == nil ? "Click to reset all settings to the last saved preset."
                     : "Click to reset all values and attach them to the global values.")
                .accessibilityLabel(store.item == nil ? "Reset all settings to the last saved preset" : "Reset all settings to the global values")
                .flowTarget("settings-revert-all-\(kind.rawValue)") { revertAll() }
            }
        }
    }

    private func revertAll() { Task { await store.discard(kind); if store.item == nil { await app.refreshPresets() } } }

    private func searchBox(_ d: Density) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search settings", text: $search)
                .font(.system(size: d.font))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .accessibilityIdentifier("settings-search-\(kind.rawValue)")
                .focused($searchFocused)
            if !search.isEmpty {
                Button { search = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }.buttonStyle(.pointer)
            }
        }
        .padding(.horizontal, 8).frame(height: d.row)
        .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 8))
        .hitArea(d, visible: d.row)
    }

    /// T50: 2.5.1's search also finds an option the current settings hide: its name with the reason under it; a tap
    /// jumps to it, which answers with the "Setting unavailable" box.
    private func hiddenHit(_ f: SettingsStore.Field, _ d: Density) -> some View {
        let o = store.option(f.key)
        let title = o?.label.isEmpty == false ? o!.label : f.key
        return Button { store.jump(to: f.key, kind) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.system(size: d.font)).foregroundStyle(Color.primary.opacity(0.5))
                availabilityText(store.availability(kind, f) ?? "", d)
            }
            .frame(maxWidth: .infinity, minHeight: d.row, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .flowTarget("search-hidden-\(f.key)") { store.jump(to: f.key, kind) }
    }

    private func availabilityText(_ why: String, _ d: Density) -> some View {
        Text(why.prefix { $0 != "\n" }).font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary).lineLimit(1)
    }

    private func pageBody(_ p: SettingsStore.Page, _ d: Density) -> some View {
        VStack(alignment: .leading, spacing: d.isMac ? 14 : 18) {
            ForEach(p.groups) { g in
                let lines = store.lines(kind, g, search: search)
                if !lines.isEmpty {
                    VStack(alignment: .leading, spacing: 0) {
                        if !g.title.isEmpty {
                            SettingsHeading(title: g.title, icon: g.icon, d: d)
                                .padding(.bottom, d.isMac ? 4 : 6)
                                .flowFrame("settings-heading-\(kind.rawValue)-\(g.title)")
                        }
                        ForEach(lines) { line in
                            LineView(kind: kind, line: line, searching: !search.isEmpty)
                            if !search.isEmpty, let why = line.fields.lazy.compactMap({ store.availability(kind, $0) }).first {
                                availabilityText(why, d).flowFrame("search-why-\(line.fields[0].key)")
                            }
                        }
                    }
                    .flowFrame("settings-group-\(kind.rawValue)-\(g.title)")
                }
            }
        }
    }
}

/// T19 / T39: 2.5.1's extruder variant switch above the Process and Printer pages (Tab::m_extruder_switch; the
/// Filament tab: its variant combo), tags in orange where the open page differs from the preset in that column, and
/// the copy button (Tab::m_extruder_sync, greyed unless `sync.enabled`): `settings.variant.sync` may ask
/// `copy_parameters` (UnsavedChangesView, sync mode) or answer with an information box.
struct VariantBar: View {
    @EnvironmentObject var store: SettingsStore
    let kind: SettingsStore.Kind
    let page: String
    let d: Density
    @State private var info: (title: String, message: String)?
    /// The last copy button reply (the flow checks `copied` / `info`).
    static var lastReply: [String: Any]?

    var body: some View {
        // a real container: an empty Group would drop the .task below, and the state would never load
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: 0)
            if let v = store.variants[kind], v.shown, v.page == page, !v.options.isEmpty {
                HStack(spacing: 8) {
                    if v.isCombo { combo(v) } else { tags(v) }
                    if v.syncShown {
                        Button { sync() } label: {
                            Image("extruder_sync").resizable().scaledToFit().frame(width: d.font + 4, height: d.font + 4)
                                .opacity(v.syncEnabled ? 1 : 0.35)
                        }
                        .buttonStyle(.pointer).disabled(!v.syncEnabled)
                        .accessibilityLabel("Copy parameters")
                        .hitArea(d, visible: d.font + 4)
                        .flowTarget("variant-sync-\(kind.rawValue)") { if v.syncEnabled { sync() } }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.vertical, 2)
            }
        }
        .task(id: page) { await store.loadVariant(kind, page: page) }
        .alert(info?.title ?? "", isPresented: Binding(get: { info != nil }, set: { if !$0 { info = nil } })) {
            Button("OK") { info = nil }
        } message: { Text(info?.message ?? "") }
    }

    private func tags(_ v: SettingsStore.Variant) -> some View {
        HStack(spacing: 0) {
            ForEach(v.options.indices, id: \.self) { i in
                let on = i == v.selection, changed = i < v.modified.count && v.modified[i]
                Button { pick(i) } label: {
                    Text(v.options[i]).font(.system(size: d.smallFont, weight: on ? .semibold : .regular))
                        .foregroundStyle(changed ? Color.orange : on ? Color.white : Color.primary)
                        .lineLimit(1).padding(.horizontal, 10).frame(minHeight: d.row - 8)
                        .background(on ? Theme.accent : Color.clear, in: Capsule())
                }
                .buttonStyle(.pointer).disabled(!v.enabled)
                .flowTarget("variant-tag-\(kind.rawValue)-\(i)") { pick(i) }
            }
        }
        .padding(2)
        .background(Color(uiColor: .tertiarySystemFill), in: Capsule())
        .hitArea(d, visible: d.row - 4)
    }

    private func combo(_ v: SettingsStore.Variant) -> some View {
        let sel = v.options.indices.contains(v.selection) ? v.selection : 0
        return Menu {
            ForEach(v.options.indices, id: \.self) { i in
                Button { pick(i) } label: { if i == sel { Label(v.options[i], systemImage: "checkmark") } else { Text(v.options[i]) } }
            }
        } label: {
            HStack(spacing: 4) {
                Text(v.options[sel]).font(.system(size: d.font)).foregroundStyle(sel < v.modified.count && v.modified[sel] ? Color.orange : Color.primary)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 8).frame(minHeight: d.row - 6)
            .background(Color(uiColor: .tertiarySystemFill), in: RoundedRectangle(cornerRadius: 6))
        }
        .disabled(!v.enabled)
        .flowTarget("variant-combo-\(kind.rawValue)") { pick((sel + 1) % max(v.options.count, 1)) }
    }

    private func pick(_ i: Int) { Task { await store.selectVariant(kind, i, page: page) } }

    private func sync() {
        Task {
            guard let r = await store.syncVariant(kind, page: page) else { return }
            let m = JSON.string(r, "info")
            Self.lastReply = r
            if !m.isEmpty { info = (JSON.string(r, "info_title", "Copy parameters"), m) }
        }
    }
}

/// A section's heading in the settings pages ("Layer height", "Line width", …): the desktop's icon and bold title
/// (Tab::new_optgroup) on a band across the column, so a section's start stands out from its rows while scrolling.
struct SettingsHeading: View {
    let title: String
    var icon: String?
    let d: Density
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 7) {
            if let icon, UIImage(named: icon) != nil { OrcaIcon(icon, size: d.smallIcon) }
            Text(title).font(.system(size: d.font + 1, weight: .bold)).foregroundStyle(.primary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.leading, 10).padding(.trailing, 8).padding(.vertical, 4)
        .frame(maxWidth: .infinity, minHeight: d.row, alignment: .leading)
        .background(Theme.accent.opacity(scheme == .dark ? 0.30 : 0.14))
        .overlay(alignment: .leading) { Rectangle().fill(Theme.accent).frame(width: 4) }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// Page tabs in the Mac's order; those that don't fit fold into "More" (same names).
struct PageTabs: View {
    @EnvironmentObject var density: DensityModel
    let pages: [SettingsStore.Page]
    /// Pages with a modified option: drawn in the modified colour (2.5.1 Tab::update_changed_tree_ui).
    var modified: Set<String> = []
    @Binding var selection: SettingsStore.Page?
    /// The page titles last drawn with the modified mark (flow step t17-page-marks).
    static var drawnModified: Set<String> = []

    var body: some View {
        let d = density.current
        ViewThatFits(in: .horizontal) {
            ForEach(Array((1...max(1, pages.count)).reversed()), id: \.self) { n in tabs(d, shown: n) }
        }
    }

    private func tabs(_ d: Density, shown n: Int) -> some View {
        let folded = Array(pages.dropFirst(n))
        Self.drawnModified = modified
        return HStack(spacing: 2) {
            ForEach(pages.prefix(n)) { p in
                Button { selection = p } label: { label(p.title, icon: p.icon, on: selection == p, d, modified: modified.contains(p.title)) }
                    .buttonStyle(.pointer)
                    .accessibilityIdentifier("settings-page-\(p.title)")
            }
            if !folded.isEmpty {
                Menu {
                    ForEach(folded) { p in Button(modified.contains(p.title) ? "\(p.title) •" : p.title) { selection = p } }
                } label: {
                    let on = selection.map { folded.contains($0) } ?? false
                    label(on ? "More: \(selection?.title ?? "")" : "More", icon: nil, on: on, d, chevron: true,
                          modified: folded.contains { modified.contains($0.title) })
                }
                .accessibilityIdentifier("settings-more")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func label(_ title: String, icon: String?, on: Bool, _ d: Density, chevron: Bool = false, modified: Bool = false) -> some View {
        HStack(spacing: 4) {
            if let icon, UIImage(named: icon) != nil { OrcaIcon(icon, size: d.smallIcon - 2) }
            Text(title).font(.system(size: d.smallFont, weight: on ? .bold : .regular)).lineLimit(1)
            if chevron { Image(systemName: "chevron.down").font(.system(size: d.smallFont - 3, weight: .semibold)) }
        }
        .padding(.horizontal, 6).frame(height: d.row)
        .foregroundStyle(modified ? Color.orange : on ? Theme.accent : Color.primary)
        .background { if on { UnevenRoundedRectangle(topLeadingRadius: 6, topTrailingRadius: 6).fill(Theme.accent.opacity(0.16)) } }
        .overlay(alignment: .bottom) { if on { Rectangle().fill(Theme.accent).frame(height: 3) } }
        .hitArea(d, visible: d.row)
    }
}

/// One layout line: a single option row, or a labelled line with several fields.
struct LineView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @EnvironmentObject var store: SettingsStore
    let kind: SettingsStore.Kind
    let line: SettingsStore.Line
    /// T50: a search result: a greyed option's reason shows under its name (2.5.1 SearchItem's second line).
    var searching = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let d = density.current
        if line.separator {
            Divider().padding(.vertical, 4)
        } else if line.custom == "printable_area" {
            BedShapeRow()
        } else if let c = line.custom, c == "compatible_printers" || c == "compatible_prints" {
            CompatibleRow(kind: kind, key: c)
        } else if line.custom == "filament_ramming_parameters" {
            RammingRow(kind: kind, label: line.label ?? "Ramming parameters")   // T39: RammingDialog
                .modifier(JumpMark(kind: kind, key: "filament_ramming_parameters"))
        } else if line.custom == "widget:Modes" {
            if store.states[kind]?.visible["imex_modes"] ?? false { ImexModesView().modifier(JumpMark(kind: kind, key: "imex_modes")) }
        } else if line.custom == "imex_pre_slice_warnings" {
            AppConfigToggle(key: "imex_pre_slice_warnings", wiki: line.wiki)
        } else if let custom = line.custom, line.fields.isEmpty || custom.hasPrefix("widget") {
            Text("\(line.label ?? custom): edited on the desktop for now")
                .font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary).frame(minHeight: d.row)
        } else if let label = line.label, line.fields.count > 1 {
            VStack(alignment: .leading, spacing: 2) {
                Text(label).font(.system(size: d.font))
                    .onTapGesture { if let w = line.wiki { FieldRow.openWiki(w, openURL) } }   // T39: the label opens its wiki page
                ForEach(line.fields, id: \.self) { f in FieldRow(kind: kind, field: f, code: line.isCode, indent: true, editGcode: line.editGcode, wiki: line.wiki).modifier(JumpMark(kind: kind, key: f.key)) }
            }
            .padding(.vertical, 2)
        } else if line.isOverride {
            ForEach(line.fields, id: \.self) { f in
                HStack(spacing: 6) {
                    OverrideBox(kind: kind, field: f)
                    FieldRow(kind: kind, field: f, code: line.isCode, indent: false, editGcode: line.editGcode, wiki: line.wiki)
                }
                .modifier(JumpMark(kind: kind, key: f.key))
            }
        } else {
            ForEach(line.fields, id: \.self) { f in FieldRow(kind: kind, field: f, code: line.isCode, indent: false, editGcode: line.editGcode, wiki: line.wiki).modifier(JumpMark(kind: kind, key: f.key)) }
        }
    }
}

/// Tab::activate_option's mark on the option it jumps to: the field's scroll id and, for a few seconds after the
/// jump, a highlight (the desktop focuses the field and its highlighter blinks it).
struct JumpMark: ViewModifier {
    @EnvironmentObject var store: SettingsStore
    let kind: SettingsStore.Kind
    let key: String

    func body(content: Content) -> some View {
        let on = store.highlightKey == key && store.jump?.kind == kind
        content
            .id("opt-\(key)")
            .background(on ? Theme.accent.opacity(0.16) : Color.clear, in: RoundedRectangle(cornerRadius: 6))
            .overlay { if on { RoundedRectangle(cornerRadius: 6).stroke(Theme.accent, lineWidth: 1.5) } }
            .animation(.easeOut(duration: 0.3), value: on)
    }
}

/// Filament ▸ Setting Overrides: the check box before each override (TabFilament::add_filament_overrides_page).
/// Ticked, the filament's own value applies and its field is editable; unticked, the printer's.
struct OverrideBox: View {
    @EnvironmentObject var store: SettingsStore
    @EnvironmentObject var density: DensityModel
    let kind: SettingsStore.Kind
    let field: SettingsStore.Field

    var body: some View {
        let on = store.isOverridden(kind, field)
        Button { Task { await store.setOverride(kind, field, on: !on) } } label: {
            Image(systemName: on ? "checkmark.square.fill" : "square")
                .font(.system(size: density.current.font + 3))
                .foregroundStyle(on ? Theme.accent : Color.secondary)
                .frame(minWidth: density.current.row * 0.8, minHeight: density.current.row)
                .contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .disabled(!store.overrideBoxEnabled(kind, field))   // 2.5.1: e.g. retraction keys while filament_retraction_length is 0
        .opacity(store.overrideBoxEnabled(kind, field) ? 1 : 0.4)
        .flowTarget("override-\(field.key)") {
            if store.overrideBoxEnabled(kind, field) { Task { await store.setOverride(kind, field, on: !on) } }
        }
        .accessibilityIdentifier("override-\(field.key)")
        .accessibilityLabel("Override \(store.option(field.key)?.label ?? field.key)")
        .accessibilityValue(on ? "on" : "off")
    }
}

/// One option: label, control by type, sidetext; dirty marks with reset. A disabled option says why
/// (2.5.0's toggle reasons) only when asked, as the desktop's hover tooltip does: a tap on the greyed
/// row or its info button opens the row's popover with the reason first.
struct FieldRow: View {
    /// T17: whether Edit opens the G-code editor (EditGCodeDialog) rather than the plain code editor: 2.5.1 draws it only
    /// for lines with `edit_gcode` (filename_format, post_process and the two model fields are is_code without it).
    static func opensGCodeEditor(key: String, editGcode: Bool?, isCode: Bool, multiline: Bool) -> Bool {
        editGcode ?? (isCode || (key.hasSuffix("_gcode") && multiline))
    }
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    let kind: SettingsStore.Kind
    let field: SettingsStore.Field
    let code: Bool
    let indent: Bool
    var editGcode: Bool? = nil
    /// T39: the line's wiki page (2.5.1 Line::label_path): a tap on the label opens it, as a click does on the desktop.
    var wiki: String? = nil
    @Environment(\.settingsEditorID) private var editorID
    /// The sidebar behind the settings sheet may draw the same row: only the editor whose row was tapped shows the
    /// tooltip (the covered one can't present it, and closed it for both).
    private var ownsTip: Bool { store.openTipOwner == nil || store.openTipOwner == editorID }
    @Environment(\.openURL) private var openURL
    /// T39: the wiki page a label tap opened last (the flow checks it; under the flow nothing is opened).
    static var lastWiki: URL?

    /// T39: 2.5.1 OptionsGroup::launch_browser on a label click.
    static func openWiki(_ path: String, _ open: OpenURLAction) {
        guard let u = SettingsStore.wikiURL(path) else { return }
        lastWiki = u
        if !ScriptedFlow.isRequested { open(u) }
    }
    @State private var text = ""
    @State private var editingCode = false
    @State private var sent: String?
    @FocusState private var focused: Bool
    @EnvironmentObject var store: SettingsStore

    var body: some View {
        let d = density.current
        let o = store.option(field.key)
        let enabled = store.isEnabled(kind, field)
        let dirty = store.isDirty(kind, field)
        let shown = store.optionLabel(kind, field.key) ?? o?.label   // T39: a label the core changed (set_option_label)
        let title = indent ? (shown ?? field.key) : (shown?.isEmpty == false ? shown! : field.key)
        VStack(alignment: .leading, spacing: 2) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) {
                    label(title, dirty: dirty, d).frame(minWidth: 110, alignment: .leading)
                    Spacer(minLength: 4)
                    control(o, d)
                }
                VStack(alignment: .leading, spacing: 4) {
                    label(title, dirty: dirty, d)
                    control(o, d)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(minHeight: d.row)
            .disabled(!enabled)
            .opacity(enabled ? 1 : 0.45)
            // Over the greyed row, outside .disabled: a tap anywhere on it (its info button included)
            // opens the popover with the reason.
            .overlay {
                if !enabled && !tipText(o, enabled: enabled).isEmpty {
                    Color.clear.contentShape(Rectangle())
                        .onTapGesture { store.toggleTip(field.key, owner: editorID) }
                        .accessibilityLabel("Why \(title) is off")
                }
            }
        }
        .padding(.leading, indent ? 12 : 0)
        .tip(tipText(o, enabled: enabled))
        // The popover hangs off the whole row, not the info button: the label is built twice inside
        // ViewThatFits (both layouts are measured), which made two popovers share one switch.
        .popover(isPresented: Binding(get: { store.openTip == field.key && ownsTip && !tipText(o, enabled: enabled).isEmpty },
                                      set: { if !$0 && store.openTip == field.key && ownsTip { store.openTip = nil } }),
                 attachmentAnchor: .point(UnitPoint(x: 0.2, y: 1)), arrowEdge: .top) {   // below the label, not over the row
            VStack(alignment: .leading, spacing: 8) {
                Text(tipText(o, enabled: enabled)).font(.system(size: d.smallFont))
                if let wiki, let u = SettingsStore.wikiURL(wiki) {   // T39: the label's wiki page, reachable by touch here too
                    Link("Wiki Guide", destination: u).font(.system(size: d.smallFont, weight: .semibold))
                }
            }
            .padding(14).frame(idealWidth: 340, maxWidth: 420)
            .fixedSize(horizontal: false, vertical: true).presentationCompactAdaptation(.popover)
            .accessibilityIdentifier("tip-\(field.key)")
        }
        .accessibilityIdentifier("field-\(field.key)")
    }

    /// The popover's text: why a disabled option is off (first), then the option's tooltip (2.5.1 update_option_tooltip).
    private func tipText(_ o: SettingsStore.Option?, enabled: Bool) -> String {
        let tip = o?.tooltip ?? ""
        guard !enabled, let why = store.availability(kind, field) else { return tip }
        return tip.isEmpty ? why : why + "\n\n" + tip
    }

    private func label(_ title: String, dirty: Bool, _ d: Density) -> some View {
        HStack(spacing: 4) {
            Text(title).font(.system(size: d.font)).foregroundStyle(dirty ? Color.orange : Color.primary).lineLimit(2)
                .onTapGesture { if let wiki { Self.openWiki(wiki, openURL) } }   // T39: the label opens its wiki page
                .flowTarget("wiki-\(field.key)") { if let wiki { Self.openWiki(wiki, openURL) } }
            if store.isPerVariant(kind, field.key) {   // T19: 2.5.1's multi_extruder icon on a per-nozzle option
                Image("multi_extruder").resizable().scaledToFit().frame(width: d.smallFont + 2, height: d.smallFont + 2)
                    .tip(store.variants[kind]?.tooltip ?? "")
                    .accessibilityLabel(store.variants[kind]?.tooltip ?? "Per nozzle")
                    .flowTarget("variant-icon-\(field.key)")
            }
            // Tooltips by touch: .help shows only on pointer hover, so an info button opens the
            // option's tooltip in a popover.
            if let tip = store.option(field.key)?.tooltip, !tip.isEmpty {
                Button { store.toggleTip(field.key, owner: editorID) } label: {
                    Image(systemName: "info.circle").font(.system(size: d.smallFont - 1))
                }
                .buttonStyle(.pointer).foregroundStyle(.secondary)
                .accessibilityLabel("About \(title)")
            }
            if dirty {
                Button { Task { await store.reset(kind, store.resetKey(kind, field)) } } label: {
                    Image(systemName: "arrow.uturn.backward").font(.system(size: d.smallFont - 1, weight: .semibold))
                }
                .buttonStyle(.pointer).foregroundStyle(.orange)
                // 2.5.4 Tab::m_tt_value_unlock for an item's own value
                .tip(store.item == nil ? "Reset to the preset's value" : "Click to reset current value and attach to the global value.")
                .accessibilityLabel("Reset \(title)")
                .flowTarget("reset-\(field.key)") { Task { await store.reset(kind, store.resetKey(kind, field)) } }
            }
        }
    }

    private func menuLabel(_ text: String, _ d: Density) -> some View {
        HStack(spacing: 4) {
            Text(text.isEmpty ? " " : text).lineLimit(1).truncationMode(.middle)
                .frame(minWidth: text.isEmpty ? 60 : nil)   // D61: a list whose value the selected items do not share
            Image(systemName: "chevron.down").font(.system(size: d.smallFont - 3, weight: .semibold))
        }
        .font(.system(size: d.font))
        .padding(.horizontal, 8).frame(minHeight: d.row - 6)
        .background(RoundedRectangle(cornerRadius: 6).stroke(Color(uiColor: .separator)))
    }

    @ViewBuilder private func control(_ o: SettingsStore.Option?, _ d: Density) -> some View {
        let type = o?.type ?? "string"
        let value = store.shownValue(kind, field)   // a nil value draws its stand-in (2.5.1 m_na_value)
        switch ["color", "printer_agent_select", "plugin_picker", "plugin_config"].contains(o?.guiType ?? "") ? o?.guiType ?? "" : type {
        case "color":
            // Field::ColourPicker: the colour as #RRGGBB
            ColorPicker("", selection: Binding(get: { Color(uiColor: UIColor(hex: value) ?? .gray) },
                                               set: { c in let hex = UIColor(c).hexRGB; Task { await store.set(kind, field, hex) } }),
                        supportsOpacity: false)
                .labelsHidden()
                .accessibilityIdentifier("color-\(field.key)")
            Text(value).font(.system(size: d.smallFont).monospaced()).foregroundStyle(.secondary)
        case "bool", "bools":
            if store.isMixed(kind, field) {
                // D61: a click on wx's half-ticked box takes the opposite of the value behind it, for every item.
                let v = store.value(kind, field)
                let tap = { Task { await store.set(kind, field, v == "1" || v == "true" ? "0" : "1") } }
                Button { _ = tap() } label: { MixedSwitch() }
                    .buttonStyle(.pointer)
                    .accessibilityLabel(o?.label ?? field.key)
                    .accessibilityValue("Mixed")
                    .accessibilityAddTraits(.isToggle)
                    .flowTarget("mixed-\(field.key)") { _ = tap() }
            } else {
                Toggle("", isOn: Binding(get: { value == "1" || value == "true" },
                                         set: { v in Task { await store.set(kind, field, v ? "1" : "0") } }))
                    .labelsHidden().tint(Theme.accent)
            }
        case "enum", "enums":
            // The list as the current settings allow it (2.5.1 fills support_style by the support type, the input
            // shaper list by the firmware, imex_tool_layout by the gantry count).
            Menu {
                ForEach(store.choices(kind, field.key), id: \.value) { c in
                    Button(c.label) { Task { await store.set(kind, field, c.value) } }
                }
            } label: { menuLabel(store.isMixed(kind, field) ? "" : store.enumLabel(kind, field.key, value), d) }
                .accessibilityValue(store.isMixed(kind, field) ? "Mixed" : store.enumLabel(kind, field.key, value))
        case "plugin_picker":
            PluginPickerSetting(app: app, key: field.key, d: d,
                                picked: ((store.states[kind]?.values[field.key] as? [Any]) ?? []).map { "\($0)" }.filter { !$0.isEmpty }) { names in
                Task { await store.set(kind, field, names) }
            }
        case "plugin_config":
            // PluginConfigField: the number of entries in the preset's overrides, a JSON array
            let n = ((try? JSONSerialization.jsonObject(with: Data(value.utf8))) as? [Any])?.count ?? 0
            let edit = { app.plugins.editOverrides(field.key, value) { v in Task { await store.set(kind, field, v) } } }
            Button(action: edit) { menuLabel(n > 0 ? "Configure (\(n))" : "Configure…", d) }
                .flowTarget("setting-\(field.key)", edit)
        case "printer_agent_select":
            // 2.5.4 PrinterAgentChoice: the built-in agents under "System agents" (the core lists them; the vendor's
            // default has the value ""); an id nobody registered shows as missing.
            Menu {
                Section("System agents") {
                    ForEach(store.choices(kind, field.key), id: \.value) { c in
                        Button { Task { await store.set(kind, field, c.value) } } label: {
                            if c.value == value { Label(c.label, systemImage: "checkmark") } else { Text(c.label) }
                        }
                    }
                }
            } label: {
                menuLabel(store.choices(kind, field.key).first { $0.value == value }?.label ?? "\(value) (missing)", d)
            }
            .flowFrame("setting-\(field.key)")
        default:
            if code || (o?.multiline ?? false) || (o?.isCode ?? false) {
                Button("Edit…") { editingCode = true }
                    .font(.system(size: d.font))
                    .flowTarget("code-edit-\(field.key)") { editingCode = true }
                    .sheet(isPresented: $editingCode) {
                        // 2.5.1 sets is_code per Tab line (Tab.cpp), not in the option's def, and draws Edit only where the
                        // group has edit_custom_gcode: the multiline *_gcode options. config.schema carries no is_code.
                        // The core's line flag `edit_gcode` decides (T17); without it, the multiline *_gcode guess.
                        if Self.opensGCodeEditor(key: field.key, editGcode: editGcode, isCode: o?.isCode ?? false, multiline: o?.multiline ?? false) {
                            // 2.5.1 Tab::edit_custom_gcode: EditGCodeDialog with the placeholder list (T17)
                            GCodeEditSheet(key: field.key, fallbackTitle: o?.label ?? field.key, text: value) { new in
                                Task { await store.set(kind, field, new) }
                            }
                        } else {
                            CodeEditorSheet(title: o?.label ?? field.key, text: value) { new in
                                Task { await store.set(kind, field, new) }
                            }
                        }
                    }
            } else {
                HStack(spacing: 4) {
                    TextField("", text: $text)
                        .font(.system(size: d.font).monospacedDigit())
                        .multilineTextAlignment(.trailing)
                        .keyboardType(Self.numeric(type) ? .numbersAndPunctuation : .default)
                        .textInputAutocapitalization(.never)
                        .focused($focused)
                        .frame(width: Self.numeric(type) ? 80 : 150)
                        .padding(.horizontal, 6).frame(minHeight: d.row - 6)
                        .background(RoundedRectangle(cornerRadius: 6).stroke(Color(uiColor: .separator)))
                        .onAppear { text = value }
                        // A new value (undo, the reset arrow, another window) also replaces the text of a field that still has
                        // the keyboard, unless something else was typed there: leaving it would send the old text back.
                        .onChange(of: value) { old, v in
                            if !focused || text == old || text == sent { text = v }
                            sent = nil
                        }
                        .onSubmit { commit(value) }
                        .onChange(of: focused) { _, f in if !f { commit(value) } }
                        .numberSteps($text, min: store.option(field.key)?.min, max: store.option(field.key)?.max,
                                     focused: focused, enabled: Self.numeric(type) && !text.contains(",")) { commit(value) }
                        .flowFrame("field-\(field.key)")
                    if let o, ["select_open", "f_enum_open", "i_enum_open"].contains(o.guiType), !o.enumValues.isEmpty {
                        // Choice (wxComboBox): type any value, or pick one of the list
                        Menu {
                            ForEach(store.choices(kind, field.key), id: \.value) { c in
                                Button(c.label) { text = c.value; Task { await store.set(kind, field, c.value) } }
                            }
                        } label: {
                            Image(systemName: "chevron.down").font(.system(size: d.smallFont - 1, weight: .semibold))
                                .frame(width: d.row * 0.8, height: d.row - 6)
                        }
                        .accessibilityIdentifier("combo-\(field.key)")
                    }
                    if let side = o?.sidetext, !side.isEmpty {
                        Text(side).font(.system(size: d.smallFont)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
        }
    }

    private func commit(_ old: String) {
        // Return and the focus loss that follows both commit, before the first reply has updated
        // `old`: send each typed value once.
        guard text != old, text != sent else { return }
        sent = text
        let new = text
        Task {
            await store.set(kind, field, new)
            // A value refused or corrected back to the one the field already had changes nothing it could follow.
            if text == new { text = store.shownValue(kind, field); sent = nil }
        }
    }

    static func numeric(_ type: String) -> Bool {
        ["float", "floats", "int", "ints", "percent", "percents", "float_or_percent", "floats_or_percents"].contains(type)
    }
}

/// D61: the switch of an option the selected items do not agree on (wx's half-ticked checkbox): the knob in the middle,
/// with a dash.
private struct MixedSwitch: View {
    var body: some View {
        // As large as the switch it stands for, whatever size the system draws that.
        Toggle("", isOn: .constant(false)).labelsHidden().hidden()
            .overlay {
                Capsule().fill(Theme.accent.opacity(0.45))
                    .overlay {
                        GeometryReader { g in
                            Capsule().fill(.white).padding(2).frame(width: g.size.width * 0.6)
                                .overlay { Image(systemName: "minus").font(.system(size: g.size.height * 0.5, weight: .bold)).foregroundStyle(Theme.accent) }
                                .frame(maxWidth: .infinity)
                        }
                    }
            }
            .contentShape(Rectangle())
            .accessibilityHidden(true)
    }
}

/// The desktop's G-code editor dialog: a monospaced text editor.
struct CodeEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    @State var text: String
    let onSave: (String) -> Void

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .font(.system(size: 13, design: .monospaced))
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .padding(8)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                    ToolbarItem(placement: .confirmationAction) { Button("OK") { onSave(text); dismiss() }.keyboardShortcut(.return, modifiers: .command) }
                }
        }
    }
}

/// Save preset (the desktop's SavePresetDialog): a suggested name, the core's validation, save.
struct SavePresetSheet: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var store: SettingsStore
    let kind: SettingsStore.Kind
    @State private var name = ""
    @State private var check: SettingsStore.NameCheck?
    /// T39: 2.5.1 SavePresetDialog's RadioGroup (User Preset / Preset Inside Project) and Developer mode's detach box.
    @State private var toProject = false
    @State private var detach = false
    @State private var suggested = ""
    /// T39: the last Save's options, for the flow.
    static var lastSave: (name: String, toProject: Bool, detach: Bool)?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                        .accessibilityIdentifier("save-preset-name")
                        .onChange(of: name) { _, n in Task { check = await app.settings.validate(kind, name: n) } }
                } header: { Text("Save \(kind.title.lowercased()) preset as") } footer: {
                    if let check { Text(check.text).foregroundStyle(check.blocks ? .red : .orange).accessibilityIdentifier("save-preset-check") }
                }
                Section {
                    Picker("Save to", selection: $toProject) {
                        Text("User Preset").tag(false)
                        Text("Preset Inside Project").tag(true)
                    }
                    .pickerStyle(.inline).labelsHidden()
                    .accessibilityIdentifier("save-preset-where")
                }
                if store.mode == "develop" {   // 2.5.1: the detach box only in Developer mode (comDevelop)
                    let s = store.states[kind]
                    let parent = s?.isSystem == true ? (s?.preset ?? "") : (s?.parent ?? "")
                    Section {
                        Toggle(parent.isEmpty ? "Save without parent" : "Detach from parent", isOn: $detach)
                            .accessibilityIdentifier("save-preset-detach")
                        Text(parent.isEmpty ? "Unique preset" : parent).font(.footnote).foregroundStyle(.secondary)
                    } footer: {
                        Text("Copies all inherited values from the parent into this preset and removes the parent relationship. Presets compatible only with the parent may become unsupported.")
                    }
                }
            }
            .onChange(of: detach) { _, on in
                Task {   // a name the user hasn't typed follows the detach choice (presets.suggest_name {detach})
                    let n = await app.settings.suggestName(kind, detach: on)
                    if name == suggested { name = n }
                    suggested = n
                }
            }
            .navigationTitle("Save preset")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        Task {
                            Self.lastSave = (name, toProject, detach)
                            if await app.settings.save(kind, as: name, toProject: toProject, detach: detach) {
                                await app.refreshPresets()   // presets.save also updates the presets backup
                                dismiss()
                            }
                        }
                    }.keyboardShortcut(.defaultAction)
                    .disabled(name.isEmpty || check?.blocks == true)
                    .accessibilityIdentifier("save-preset-confirm")
                }
            }
            .task {
                toProject = store.states[kind]?.isProject ?? false   // 2.5.1: selected when the edited preset is in the project
                suggested = await app.settings.suggestName(kind)
                name = suggested
            }
        }
        .presentationDetents([.medium, .large])
    }
}

private struct SettingsEditorIDKey: EnvironmentKey { static let defaultValue = "" }
extension EnvironmentValues {
    /// The SettingsEditorView a row is drawn in (its tooltip owner id).
    var settingsEditorID: String {
        get { self[SettingsEditorIDKey.self] }
        set { self[SettingsEditorIDKey.self] = newValue }
    }
}

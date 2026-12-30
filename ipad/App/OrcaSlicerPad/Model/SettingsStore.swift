import Combine
import Foundation

/// The generated settings editor's data: nothing here names a setting.
/// - Pages, groups and lines come from the core's `settings_layout.json` (generated from
///   upstream Tab.cpp, in the Mac's order).
/// - Field metadata (type, label, sidetext, mode, enums, limits) comes from `config.schema`.
/// - Values, dirty marks, enabled/visible and the 2.5.0 disabled reasons come from `config.get`.
/// - Edits go through `config.set` / `config.reset`; presets through `presets.save` / `discard`.
@MainActor
final class SettingsStore: ObservableObject {
    enum Kind: String, CaseIterable, Identifiable {
        case print, filament, printer
        var id: String { rawValue }
        /// The desktop's names for the three tabs/dialogs.
        var title: String { self == .print ? "Process" : self == .filament ? "Filament" : "Printer" }
    }

    struct Option {
        let key: String
        let type: String
        let label: String
        let fullLabel: String
        let tooltip: String
        let sidetext: String
        let mode: String
        let enumValues: [String]
        let enumLabels: [String]
        let multiline: Bool
        let isCode: Bool
        /// ConfigOptionDef::gui_type: "color" (a colour picker), "select_open" / "f_enum_open" /
        /// "i_enum_open" (an editable combo: free text or one of enum_values), "slider", …
        var guiType = ""
        /// ConfigOptionDef min / max (the core sends them only when set) and nullable (nil allowed).
        var min: Double? = nil
        var max: Double? = nil
        var nullable = false
        /// ConfigOptionDef::readonly (2.5.1: only start_end_points): Field disables it (T17).
        var readonly = false
    }

    /// One editable field of a line: the option key and, for a vector option, the element.
    struct Field: Hashable {
        let key: String
        let index: Int?
    }

    struct Line: Identifiable {
        var id: String
        let label: String?        // a multi-option line's own label ("Overhang speed")
        var fields: [Field]
        let isCode: Bool
        let fullWidth: Bool
        let separator: Bool
        let custom: String?       // a desktop-only widget (shown as a note)
        /// Filament ▸ Setting Overrides (TabFilament::add_filament_overrides_page): a check box before
        /// the field; off = nil, the printer's value.
        var isOverride = false
        /// T17: the core's `edit_gcode` (2.5.1 OptionsGroup.cpp:124: the group has edit_custom_gcode and the option
        /// is_code, 16 options): Edit opens the G-code editor. nil when the layout carries no flag (mock, older core).
        var editGcode: Bool? = nil
        /// T39: the line's wiki page (2.5.1 Line::label_path; a click on the label opens OptionsGroup::get_url).
        var wiki: String? = nil
    }

    struct Group: Identifiable {
        let id: String
        let title: String
        let icon: String?
        var lines: [Line]
    }

    struct Page: Identifiable, Hashable {
        let id: String
        let title: String
        let icon: String?
        var groups: [Group]
        static func == (a: Page, b: Page) -> Bool { a.id == b.id }
        func hash(into h: inout Hasher) { h.combine(id) }
    }

    struct State {
        var preset = ""
        var label = ""
        var isSystem = true
        var isUser = false
        /// T39 config.get: Preset::can_overwrite (Tab::update_btns_enabling shows Delete), is_project_embedded (the
        /// Save dialog's initial "Preset Inside Project"), the parent preset (the Save dialog's detach line).
        var canOverwrite = false
        var isProject = false
        var parent = ""
        /// T39 config.get `labels`: ConfigManipulation::set_option_label (2.5.1: brim_width is "Brim ear radius" with
        /// ear brims).
        var labels: [String: String] = [:]
        var dirty: Set<String> = []
        var sysDiff: Set<String> = []
        /// D61 objconfig.* `mixed`: options ("key", "key#i") that several items edited together do not agree on.
        var mixed: Set<String> = []
        var enabled: [String: Bool] = [:]
        var visible: [String: Bool] = [:]
        var reasons: [String: String] = [:]
        var values: [String: Any] = [:]
        /// config.get `pages_hidden`: 2.5.1 TabPrinter::build_unregular_pages leaves "Motion ability" out unless
        /// the G-code flavor is Marlin-like.
        var pagesHidden: Set<String> = []
        /// config.get `override_enabled` (filament): the Setting Overrides box's Enable (2.5.1
        /// update_filament_overrides_page): false = the box is disabled and unticked, reasons[key] says why.
        var overrideEnabled: [String: Bool] = [:]
        /// T48 / T50 config.get `hidden` (2.5.1 OptionStateRegistry::hidden_reason): why a rule took the option off its
        /// page, as "Hidden: …"; `enums` / `enum_labels`: the values a list offers now (support styles by support type,
        /// input shapers by firmware), with their own labels where they differ from the schema's.
        var hidden: [String: String] = [:]
        var enums: [String: [String]] = [:]
        var enumLabels: [String: [String]] = [:]
        var isDirty: Bool { !dirty.isEmpty }
    }

    private let engine: Engine
    @Published private(set) var pages: [Kind: [Page]] = [:]
    @Published private(set) var schema: [String: Option] = [:]
    @Published private(set) var states: [Kind: State] = [:]
    /// 2.5.1 ParamsPanel's ModeSwitchButton (Simple / Advanced / Expert, app_config "user_mode", GUI_App::save_mode),
    /// kept in the app's defaults and sent to the core (`config.set_mode`: its toggles read it). "develop" after the
    /// core's `mode_changed` (developer mode): every option shows and the switch sits on Expert.
    @Published private(set) var mode = SettingsStore.savedMode()
    static let modes = ["simple", "advanced", "expert"]
    static let modeTitles = ["simple": "Simple", "advanced": "Advanced", "expert": "Expert"]
    private static func savedMode() -> String {
        let m = UserDefaults.standard.string(forKey: "settings_mode") ?? "simple"
        return modes.contains(m) ? m : "simple"
    }
    private var modeSent = false
    /// The old two-state switch (flow steps): on = Expert, every option of the mode switch shown.
    var advanced: Bool {
        get { mode != "simple" }
        set { setMode(newValue ? "expert" : "simple") }
    }
    /// The mode switch's position (develop shows as Expert, 2.5.1 SetDevMode).
    var modeIndex: Int { Self.modes.firstIndex(of: mode == "develop" ? "expert" : mode) ?? 0 }
    /// GUI_App::set_mode: the new mode is saved (developer mode left), the core told, the open panels' states reloaded.
    func setMode(_ m: String) {
        guard Self.modes.contains(m), m != mode else { return }
        mode = m
        UserDefaults.standard.set(m, forKey: "settings_mode")
        let prior = modeTask
        modeTask = Task { await prior?.value; await sendMode(m, reload: true) }
    }
    /// The last mode change's config.set_mode + reload: await it before acting on the reloaded rows (an edit sent
    /// while the reload's config.get is in flight would be overwritten by the older values).
    private(set) var modeTask: Task<Void, Never>?
    /// The mode icon's "Cycle settings visibility": Simple -> Advanced -> Expert -> Simple.
    func cycleMode() { setMode(Self.modes[(modeIndex + 1) % Self.modes.count]) }
    /// The core's `mode_changed` (developer mode on: "develop"): follow it without sending it back.
    func coreModeChanged(_ m: String) {
        guard m != mode, m == "develop" || Self.modes.contains(m) else { return }
        mode = m
        if m != "develop" { UserDefaults.standard.set(m, forKey: "settings_mode") }
        Task { await reloadStates() }
    }
    /// `m` as it was set (a quick cycle sends each step in order, not the latest mode three times).
    private func sendMode(_ m: String, reload: Bool) async {
        modeSent = true
        do { _ = try await engine.call(Cmd.configSetMode, ["mode": m]) }
        catch { lastError = EngineError(error, command: Cmd.configSetMode).message }
        if reload { await reloadStates() }
    }
    private func reloadStates() async {
        for k in Kind.allCases where states[k] != nil {
            if let r = try? await engine.call(Cmd.configGet, ["type": k.rawValue]) { apply(k, r) }
        }
    }
    @Published var lastError: String?
    private var layoutFromCore: Set<Kind> = []

    /// The app's alert path (AppModel.report): a failed save must not look like a saved preset.
    var report: ((Error) -> Void)?

    /// The desktop's jump to an option (Sidebar::jump_to_option, then Tab::activate_option): the editor of `kind`
    /// shows the page that holds `key`, scrolls the field into view and highlights it for a moment. `serial` makes
    /// a repeated jump to the same option count again.
    struct Jump: Equatable { let kind: Kind; let key: String; let serial: Int }
    @Published private(set) var jump: Jump?
    /// The option highlighted after a jump (JumpMark), cleared after a few seconds.
    @Published private(set) var highlightKey: String?
    /// The page a jump opened, per editor kind (the scripted flow reads it).
    @Published var jumpedPage: [Kind: String] = [:]

    /// 2.5.1's "Setting unavailable" box (Tab::activate_option): the page opens, but the option a rule hides can't be shown.
    var onUnavailable: ((String) -> Void)?

    func jump(to key: String, _ kind: Kind) {
        let n = (jump?.serial ?? 0) + 1
        let parts = key.split(separator: "#")
        let f = Field(key: parts.first.map(String.init) ?? key, index: parts.count > 1 ? Int(parts[1]) : nil)
        let hidden = schema[f.key] != nil && states[kind] != nil && hiddenReason(kind, f) != nil
        highlightKey = hidden ? nil : key
        jump = Jump(kind: kind, key: key, serial: n)
        if hidden { onUnavailable?(availability(kind, f) ?? "") }
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(3))
            if self?.jump?.serial == n { self?.highlightKey = nil }
        }
    }

    /// The page whose lines list `key` (Tab::activate_option looks through the pages in order).
    func page(of key: String, _ kind: Kind) -> Page? {
        let k = key.split(separator: "#").first.map(String.init) ?? key
        return pages[kind]?.first { $0.id != Self.frequentPage && !isHidden(kind, $0) && $0.groups.contains { $0.lines.contains { $0.custom == k || $0.fields.contains { $0.key == k } } } }
    }

    /// Whether the option's line shows in the current mode and by the option rules (else the desktop says
    /// "Setting unavailable").
    func isShown(_ key: String, _ kind: Kind) -> Bool {
        guard let p = page(of: key, kind) else { return false }
        return p.groups.contains { g in lines(kind, g, search: "").contains { $0.fields.contains { $0.key == key } } }
    }

    init(engine: Engine) {
        self.engine = engine
        item = nil
        presets = nil
        loadLayout()
    }

    // MARK: D60: an item's own settings (2.5.4 TabPrintModel: TabPrintObject, TabPrintPart, TabPrintLayer)

    /// The object, part or height range this store edits; nil: the presets. The Process pages then show every option
    /// the item may have, with the value that applies to it (the process preset's, or the item's own, marked).
    let item: SettingsTarget?
    /// The presets' store, whose schema and mode an item's editor follows.
    private let presets: SettingsStore?
    /// All Process pages, before the options the item can't have are left out.
    private var itemLayout: [Page] = []
    /// TabPrintModel::build's first page. Its options are on their own pages too, so search and jumps skip it.
    static let frequentPage = "print.frequent"
    /// After an edit of the item, also when its editor is already gone (a value sent on leaving it).
    var itemChanged: (() -> Void)?
    /// The flow's probe: the item editor last shown.
    static weak var shownItem: SettingsStore?
    private static let frequentKeys = ["layer_height", "sparse_infill_density", "wall_loops", "enable_support"]

    init(item: SettingsTarget, of presets: SettingsStore) {
        engine = presets.engine
        self.item = item
        self.presets = presets
        customDefs = presets.customDefs
        schema = presets.schema
        mode = presets.mode
        modeSent = true
        report = presets.report
        onUnavailable = presets.onUnavailable
    }

    private func loadItem() async {
        guard let presets else { return }
        await presets.loadSchema()
        if !presets.modeSent { await presets.sendMode(presets.mode, reload: false) }
        await presets.modeTask?.value   // a mode just picked has reached the core
        if schema.isEmpty { schema = presets.schema }
        if mode != presets.mode { mode = presets.mode }
        if itemLayout.isEmpty { await loadLayout(from: engine, .print) }
        let page = variants[.print]?.page   // the nozzle switch's columns, for the page its bar shows
        if let v = await itemVariant(page: page), variants[.print]?.page == page { variants[.print] = v }
        await callItem(Cmd.objconfigGet)
    }

    /// The Process tab's nozzle switch for an item. Its copy button and its orange tags are about the preset, so they stay out.
    private func itemVariant(page: String?) async -> Variant? {
        var a: [String: Any] = ["type": Kind.print.rawValue]
        if let page { a["page"] = page }
        guard let r = try? await engine.call(Cmd.settingsVariant, a) else { return nil }
        var v = Variant(r, page: page)
        v.syncShown = false
        v.modified = []
        return v
    }

    /// objconfig.get / set / reset for the item: each answers with all its values.
    @discardableResult private func callItem(_ cmd: String, _ extra: [String: Any] = [:]) async -> Bool {
        guard let item else { return false }
        do {
            var r = try await engine.call(cmd, item.args.merging(extra) { $1 })
            let values = JSON.dict(r, "values")
            var own = Set(r["sys_diff"] as? [String] ?? [])
            // A range always holds a layer height: TabPrintLayer::update_custom_dirty marks it only when it differs from the object's.
            let mixed = r["mixed"] as? [String] ?? []
            if item.range != nil, !mixed.contains("layer_height"), let o = try? await engine.call(Cmd.objconfigGet, ["obj": item.obj]),
               let a = values["layer_height"], let b = JSON.dict(o, "values")["layer_height"], "\(a)" == "\(b)" { own.remove("layer_height") }
            r["dirty"] = Array(own)   // TabPrintModel marks every key the item holds
            r["sys_diff"] = [String]()
            pages[.print] = itemPages(Set(values.keys))
            apply(.print, r)
            lastError = nil
            return true
        } catch { lastError = EngineError(error, command: cmd).message; return false }
    }

    /// TabPrintModel::build: the options the item can't have go, then the empty groups and pages; "Frequent" comes first.
    private func itemPages(_ allowed: Set<String>) -> [Page] {
        let lines = itemLayout.flatMap(\.groups).flatMap(\.lines)
        let frequent = Self.frequentKeys.filter(allowed.contains).map { k -> Line in
            var l = lines.first { $0.fields.count == 1 && $0.fields[0].key == k }
                ?? Line(id: "", label: nil, fields: [Field(key: k, index: nil)], isCode: false, fullWidth: false, separator: false, custom: nil)
            l.id = "frequent.\(k)"
            return l
        }
        let first = Page(id: Self.frequentPage, title: "Frequent", icon: nil, groups: [Group(id: "frequent", title: "", icon: nil, lines: frequent)])
        return ([first] + itemLayout).compactMap { page in
            var p = page
            p.groups = page.groups.compactMap { group in
                var g = group
                g.lines = group.lines.compactMap { line in
                    guard !line.separator, line.custom == nil else { return nil }
                    var l = line
                    l.fields = line.fields.filter { allowed.contains($0.key) }
                    return l.fields.isEmpty ? nil : l
                }
                return g.lines.isEmpty ? nil : g
            }
            return p.groups.isEmpty ? nil : p
        }
    }

    /// The core's `settings.layout` (runtime lists expanded) replaces the bundled file's pages.
    func loadLayout(from engine: Engine, _ kind: Kind) async {
        // The lists libslic3r computes ("expand" lines: the printer's Retraction and Z-Hop groups).
        if lists.isEmpty, let l = try? await engine.call(Cmd.layoutLists) {
            lists = l.compactMapValues { $0 as? [String] }
        }
        guard let r = try? await engine.call(Cmd.settingsLayout, ["type": kind.rawValue]),
              let raw = r["pages"] as? [[String: Any]], !raw.isEmpty else { return }
        let all = Self.pages(raw, kind: kind, lists: lists)
        if item == nil { pages[kind] = all } else { itemLayout = all }
    }

    /// layout.lists: the option keys an "expand" line repeats its template for.
    private var lists: [String: [String]] = [:]

    // MARK: Layout (bundle data from the core's resources; the mock has a copy in MockData)

    private func loadLayout() {
        let url = Bundle.main.url(forResource: "settings_layout", withExtension: "json", subdirectory: "OrcaCoreResources")
            ?? Bundle.main.url(forResource: "settings_layout", withExtension: "json", subdirectory: "MockData")
        guard let url, let data = try? Data(contentsOf: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            log("settings: no settings_layout.json in the bundle")
            return
        }
        var out: [Kind: [Page]] = [:]
        for kind in Kind.allCases { out[kind] = Self.pages(root[kind.rawValue] as? [[String: Any]] ?? [], kind: kind) }
        pages = out
        customDefs = root["custom_defs"] as? [String: [String: Any]] ?? [:]
    }

    /// The layout's own option definitions (`custom_defs`), by key.
    private var customDefs: [String: [String: Any]] = [:]

    private static func pages(_ raw: [[String: Any]], kind: Kind, lists: [String: [String]] = [:]) -> [Page] {
        raw.enumerated().map { pi, p in
            let groups = (p["groups"] as? [[String: Any]] ?? []).enumerated().map { gi, g in
                Group(id: "\(pi).\(gi)", title: g["title"] as? String ?? "", icon: g["icon"] as? String,
                      lines: (g["lines"] as? [[String: Any]] ?? []).enumerated().flatMap { li, l in
                          expanded(l, lists).enumerated().compactMap { ei, e in line(e, id: "\(pi).\(gi).\(li).\(ei)") }
                      })
            }
            return Page(id: "\(kind.rawValue).\(pi)", title: p["title"] as? String ?? "", icon: p["icon"] as? String, groups: groups)
        }
    }

    /// An "expand" line becomes one line per key of its list, from its template (as the Android
    /// app's Layout.parseLines); other lines stay as they are.
    private static func expanded(_ l: [String: Any], _ lists: [String: [String]]) -> [[String: Any]] {
        guard let name = l["expand"] as? String else { return [l] }
        let template = l["template"] as? [[String: Any]] ?? []
        return (lists[name] ?? []).flatMap { key in template.map { t in t.merging(["option": key]) { _, b in b } } }
    }

    private static func line(_ l: [String: Any], id: String) -> Line? {
        if l["separator"] as? Bool == true {
            return Line(id: id, label: nil, fields: [], isCode: false, fullWidth: false, separator: true, custom: nil)
        }
        if l["expand"] != nil { return nil }   // not expanded (no layout.lists yet)
        var fields: [Field] = []
        if let k = l["option"] as? String {
            // Per-extruder lines ("idx": "extruder_idx") edit the first extruder's element here.
            let idx: Int? = l["idx"] != nil ? 0 : nil
            fields.append(Field(key: k, index: idx))
        }
        for o in l["options"] as? [Any] ?? [] {
            // The bundled file has {key}; settings.layout has plain keys, "key#i" for an element.
            let k = (o as? [String: Any])?["key"] as? String ?? o as? String
            guard let k else { continue }
            let parts = k.split(separator: "#")
            fields.append(Field(key: String(parts[0]), index: parts.count > 1 ? Int(parts[1]) : nil))
        }
        let custom = l["custom"] as? String
        if fields.isEmpty && custom == nil { return nil }
        return Line(id: id, label: l["label"] as? String, fields: fields,
                    isCode: (l["is_code"] as? Bool ?? false) || (l["multiline"] as? Bool ?? false),
                    fullWidth: l["full_width"] as? Bool ?? false, separator: false, custom: custom,
                    isOverride: l["override"] as? Bool ?? false, editGcode: l["edit_gcode"] as? Bool ?? (l["is_code"] != nil ? false : nil),
                    wiki: (l["wiki"] as? String).flatMap { $0.isEmpty ? nil : $0 })   // is_code without it: no editor
    }

    // MARK: Engine

    func loadSchema() async {
        guard schema.isEmpty else { return }
        do {
            let r = try await engine.call(Cmd.configSchema)
            var out: [String: Option] = [:]
            for (k, v) in r {
                guard let d = v as? [String: Any] else { continue }
                out[k] = Option(key: k, type: JSON.string(d, "type"), label: JSON.string(d, "label"),
                                fullLabel: JSON.string(d, "full_label"), tooltip: JSON.string(d, "tooltip"),
                                sidetext: JSON.string(d, "sidetext"), mode: JSON.string(d, "mode", "simple"),
                                enumValues: d["enum_values"] as? [String] ?? [], enumLabels: d["enum_labels"] as? [String] ?? [],
                                multiline: JSON.bool(d, "multiline"), isCode: JSON.bool(d, "is_code"), guiType: JSON.string(d, "gui_type"),
                                min: (d["min"] as? NSNumber)?.doubleValue, max: (d["max"] as? NSNumber)?.doubleValue,
                                nullable: JSON.bool(d, "nullable"), readonly: JSON.bool(d, "readonly"))
            }
            // Lines with an option of their own (2.5.1 TabPrinter: "Extruders", "Pre-slice warnings") are no PrintConfig keys.
            for (k, d) in customDefs where out[k] == nil {
                out[k] = Option(key: k, type: JSON.string(d, "type"), label: JSON.string(d, "label"), fullLabel: JSON.string(d, "label"),
                                tooltip: JSON.string(d, "tooltip"), sidetext: "", mode: JSON.string(d, "mode", "simple"),
                                enumValues: [], enumLabels: [], multiline: false, isCode: false,
                                min: (d["min"] as? NSNumber)?.doubleValue, max: (d["max"] as? NSNumber)?.doubleValue)
            }
            schema = out
        } catch { lastError = EngineError(error, command: Cmd.configSchema).message }
    }

    func load(_ kind: Kind) async {
        if item != nil { await loadItem(); return }
        compatibleUnticked = compatibleUnticked.filter { !$0.hasPrefix(kind.rawValue + ".") }   // compatible_widget_reload
        await loadSchema()
        if !modeSent { await sendMode(mode, reload: false) }   // the core starts in the app's saved mode
        if !layoutFromCore.contains(kind) {
            layoutFromCore.insert(kind)
            await loadLayout(from: engine, kind)
        }
        do { apply(kind, try await engine.call(Cmd.configGet, ["type": kind.rawValue])) }
        catch { lastError = EngineError(error, command: Cmd.configGet).message }
        if let v = variants[kind] { await loadVariant(kind, page: v.page) }   // another printer / preset rebuilds the switch
    }

    /// Every kind's pages from the core's layout (Publish 3MF and Speed Dial send all three; a kind never opened
    /// still has the bundled pages, whose "expand" lines are not expanded).
    func loadAll() async {
        for kind in Kind.allCases where !layoutFromCore.contains(kind) { await load(kind) }
    }

    /// A setting changed (set, reset, discard): the sliced result no longer matches (AppModel drops it).
    let configChanged = PassthroughSubject<Void, Never>()
    /// The one option tooltip on screen (its key): a scroll, a page change or a search closes it, so
    /// a popover never stays behind detached from its row (a trackpad scroll moved the list under it).
    @Published var openTip: String?
    /// The sidebar scrolled: an item editor's own store closes its tooltip too.
    let scrolled = PassthroughSubject<Void, Never>()
    /// The editor instance whose row opened `openTip` (SettingsEditorView's id): only that editor's disappearing closes
    /// it, as a 2.5.1 tooltip belongs to its own control (another settings view closing leaves it). nil: opened by code.
    var openTipOwner: String?
    /// The settings sheet's editor (SettingsEditorView's id), for the scripted flow.
    var sheetEditor: String?
    /// A row's info button or greyed-row tap: opens its tooltip (owned by `owner`), or closes it when it is open.
    func toggleTip(_ key: String, owner: String) {
        if openTip == key { openTip = nil; openTipOwner = nil } else { openTipOwner = owner; openTip = key }
    }

    func set(_ kind: Kind, _ f: Field, _ value: Any) async {
        // Return and the focus loss that follows both commit a field: the same value twice was two
        // config.set calls (and two undo-able edits on the desktop's side). Skip a value already held.
        // 2.5.1 Field::get_value_by_opt_type: "N/A" typed into a nullable option's field is its nil value.
        let typed: Any = schema[f.key]?.nullable == true && "\(value)".trimmingCharacters(in: .whitespaces) == Self.naText ? "nil" : value
        // D61: a mixed option holds no value yet, so any value is new to some of the items.
        if !isMixed(kind, f), "\(typed)" == self.value(kind, f) { return }
        let value = await rangeChecked(f, typed)
        if !isMixed(kind, f), "\(value)" == self.value(kind, f) { return }
        let f = mapped(kind, f)
        var a: [String: Any] = ["type": kind.rawValue, "key": f.key, "value": value]
        if let i = f.index { a["index"] = i }
        if item != nil {
            a["type"] = nil
            if await callItem(Cmd.objconfigSet, a) { itemChanged?() }
            return
        }
        do { apply(kind, try await engine.call(Cmd.configSet, a)); configChanged.send() }
        catch { lastError = EngineError(error, command: Cmd.configSet).message }
        if variants[kind] != nil { await loadVariant(kind, page: variants[kind]?.page) }   // its tags' orange follows
    }

    // MARK: T17: range check (2.5.1 Field::get_value_by_opt_type)

    /// An out-of-range number: 2.5.1 shows "Value is out of range." and puts the option's min or max in the field;
    /// filament_flow_ratio asks "Value %s is out of range, continue?" (Yes keeps it, No clamps); a cut retraction
    /// distance warns with the valid range, then clamps. The nil value of a nullable option is not checked.
    struct RangeNotice: Identifiable, Equatable { let id = UUID(); let title: String; let text: String; let asks: Bool }
    @Published var rangeNotice: RangeNotice?
    /// T17 Dependencies: "kind.key" of an "All" box unticked with its list still empty (2.5.1 keeps it until a reload).
    @Published var compatibleUnticked: Set<String> = []
    private var rangeAnswer: CheckedContinuation<Bool, Never>?

    func answerRange(_ yes: Bool) {
        rangeNotice = nil
        rangeAnswer?.resume(returning: yes); rangeAnswer = nil
    }

    /// ConfigOptionDef::is_value_valid: below 0 is out for min 0; min and max themselves are in (4 decimals).
    static func inRange(_ v: Double, min lo: Double, max hi: Double) -> Bool {
        if lo == 0 && v < 0 { return false }
        if abs(v - lo) < 1e-4 || abs(v - hi) < 1e-4 { return true }
        return lo <= v && v <= hi
    }

    /// 2.5.1 double_to_string: at most 4 decimals, trailing zeros dropped.
    static func numberText(_ v: Double, int: Bool) -> String {
        if int { return String(Int(v.rounded())) }
        var t = String(format: "%.4f", v)
        while t.contains(".") && (t.hasSuffix("0") || t.hasSuffix(".")) { t.removeLast() }
        return t
    }

    private func rangeChecked(_ f: Field, _ value: Any) async -> Any {
        guard let o = schema[f.key], o.min != nil || o.max != nil else { return value }
        let base = o.type.hasSuffix("s") ? String(o.type.dropLast()) : o.type
        guard ["int", "float", "percent"].contains(base) else { return value }
        var text = "\(value)".trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        if base == "percent" && text.hasSuffix("%") { text.removeLast() }
        guard let v = Double(text), v.isFinite else { return value }   // not a number, or nil: no range question
        let lo = o.min ?? -Double.greatestFiniteMagnitude, hi = o.max ?? Double.greatestFiniteMagnitude
        guard !Self.inRange(v, min: lo, max: hi) else { return value }
        let clamped = Self.numberText(Swift.min(Swift.max(v, lo), hi), int: base == "int") + (base == "percent" && "\(value)".hasSuffix("%") ? "%" : "")
        let title = "Parameter validation: \(f.key)"
        if f.key == "filament_flow_ratio" {
            return await ask(RangeNotice(title: title, text: "Value \(value) is out of range, continue?", asks: true)) ? value : clamped
        }
        if f.key == "filament_retraction_distances_when_cut" || f.key == "retraction_distances_when_cut" {
            _ = await ask(RangeNotice(title: title, text: "Value \(value) is out of range. The valid range is from \(Int(lo)) to \(Int(hi)).", asks: false))
            return clamped
        }
        rangeAnswer?.resume(returning: false); rangeAnswer = nil
        rangeNotice = RangeNotice(title: "Error", text: "Value is out of range.", asks: false)   // show_error, then set_value(min/max)
        return clamped
    }

    private func ask(_ n: RangeNotice) async -> Bool {
        rangeAnswer?.resume(returning: false); rangeAnswer = nil
        return await withCheckedContinuation { c in rangeAnswer = c; rangeNotice = n }
    }

    // MARK: T19 / T39: the extruder variant switch above the Process / Printer pages, the Filament tab's combo

    /// `settings.variant` for the open page (2.5.1 Tab::m_extruder_switch, TabFilament::m_variant_combo).
    struct Variant {
        var isCombo: Bool
        var options: [String]
        var selection: Int
        var enabled: Bool
        var shown: Bool
        /// The column each per-variant option edits now (Motion ability: the normal value; +1 the silent one).
        var keys: [String: Int]
        var modified: [Bool]
        var tooltip: String
        var syncShown: Bool
        var syncEnabled: Bool
        var page: String?
        init(_ d: [String: Any], page: String?) {
            isCombo = JSON.string(d, "kind") == "combo"
            options = (d["options"] as? [Any] ?? []).map { "\($0)" }
            selection = JSON.int(d, "selection")
            enabled = JSON.bool(d, "enabled")
            shown = JSON.bool(d, "shown")
            keys = (d["keys"] as? [String: Any] ?? [:]).compactMapValues { ($0 as? NSNumber)?.intValue }
            modified = (d["modified"] as? [Any] ?? []).map { ($0 as? Bool) ?? (($0 as? NSNumber)?.boolValue ?? false) }
            tooltip = JSON.string(d, "tooltip")
            let s = JSON.dict(d, "sync")
            syncShown = JSON.bool(s, "shown")
            syncEnabled = JSON.bool(s, "enabled")
            self.page = page
        }
    }
    @Published private(set) var variants: [Kind: Variant] = [:]

    func loadVariant(_ kind: Kind, page: String?) async {
        if item != nil {
            if let v = await itemVariant(page: page) { variants[kind] = v }
            return
        }
        var a: [String: Any] = ["type": kind.rawValue]
        if let page { a["page"] = page }
        if let r = try? await engine.call(Cmd.settingsVariant, a) { variants[kind] = Variant(r, page: page) }
    }

    /// A tag picked: the per-variant fields move to its column; the tab's enabled / visible states read it.
    func selectVariant(_ kind: Kind, _ selection: Int, page: String?) async {
        if item != nil, let presets {   // one switch for the Process tab: the presets' pages follow it too
            await presets.selectVariant(kind, selection, page: page)
            await loadVariant(kind, page: page)
            await callItem(Cmd.objconfigGet)
            return
        }
        var a: [String: Any] = ["type": kind.rawValue, "selection": selection]
        if let page { a["page"] = page }
        do {
            variants[kind] = Variant(try await engine.call(Cmd.settingsVariantSelect, a), page: page)
            apply(kind, try await engine.call(Cmd.configGet, ["type": kind.rawValue]))
        } catch { lastError = EngineError(error, command: Cmd.settingsVariantSelect).message }
    }

    /// The copy button (2.5.1 Tab::sync_excluder): the core may ask `copy_parameters` (UnsavedChangesView, sync mode);
    /// the reply's `info` / `info_title` is the information box when nothing needs copying.
    func syncVariant(_ kind: Kind, page: String?) async -> [String: Any]? {
        var a: [String: Any] = ["type": kind.rawValue]
        if let page { a["page"] = page }
        do {
            let r = try await engine.call(Cmd.settingsVariantSync, a)
            variants[kind] = Variant(r, page: page)
            apply(kind, try await engine.call(Cmd.configGet, ["type": kind.rawValue]))
            if !(r["copied"] as? [Any] ?? []).isEmpty { configChanged.send() }
            return r
        } catch { lastError = EngineError(error, command: Cmd.settingsVariantSync).message; return nil }
    }

    /// The field as the switch's column places it: a per-variant option (`keys`) edits element keys[key] (+ the
    /// layout's element: Motion ability's silent value is +1); other options are unchanged.
    func mapped(_ kind: Kind, _ f: Field) -> Field {
        guard let col = variants[kind]?.keys[f.key] else { return f }
        return Field(key: f.key, index: col + (f.index ?? 0))
    }

    /// A per-variant field while the switch is on: its label carries the multi_extruder icon.
    func isPerVariant(_ kind: Kind, _ key: String) -> Bool {
        guard let v = variants[kind], v.enabled else { return false }
        return v.keys[key] != nil
    }

    /// A Setting Overrides field holds the filament's own value (not nil, "nil" in config.get).
    func isOverridden(_ kind: Kind, _ f: Field) -> Bool {
        guard overrideBoxEnabled(kind, f) else { return false }   // 2.5.1: a disabled box is unticked
        let v = value(kind, f)
        return !v.isEmpty && v != "nil"
    }

    /// The override box's Enable (config.get `override_enabled`; true when the core does not say).
    func overrideBoxEnabled(_ kind: Kind, _ f: Field) -> Bool { states[kind]?.overrideEnabled[f.key] ?? true }

    /// The override's check box: on takes the printer's value for the option (filament_X → X, the
    /// value the desktop's field shows before it is ticked), off sets nil so the printer's applies.
    func setOverride(_ kind: Kind, _ f: Field, on: Bool) async {
        guard on else { return await set(kind, f, "nil") }
        let printerKey = f.key.hasPrefix("filament_") ? String(f.key.dropFirst("filament_".count)) : f.key
        let src: Kind = printerKey.hasPrefix("ironing_") ? .print : .printer   // the ironing overrides: the process's
        var v = ""
        if let printer = try? await engine.call(Cmd.configGet, ["type": src.rawValue]),
           let raw = JSON.dict(printer, "values")[printerKey] {
            if let arr = raw as? [Any] { v = arr.first.map { "\($0)" } ?? "" } else { v = "\(raw)" }
        }
        if v.isEmpty || v == "nil" { v = "0" }
        await set(kind, f, v)
    }

    func reset(_ kind: Kind, _ key: String) async {
        if item != nil {   // TabPrintModel::on_value_change: the key leaves the item's config
            if await callItem(Cmd.objconfigReset, ["key": key]) { itemChanged?() }
            return
        }
        do { apply(kind, try await engine.call(Cmd.configReset, ["type": kind.rawValue, "key": key])); configChanged.send() }
        catch { lastError = EngineError(error, command: Cmd.configReset).message }
    }

    func discard(_ kind: Kind) async {
        if item != nil {   // TabPrintModel::reset_model_config
            if await callItem(Cmd.objconfigReset, ["key": "", "all": true]) { itemChanged?() }
            return
        }
        do { _ = try await engine.call(Cmd.presetsDiscard, ["type": kind.rawValue]); await load(kind); configChanged.send() }
        catch { lastError = EngineError(error, command: Cmd.presetsDiscard).message }
    }

    func suggestName(_ kind: Kind, detach: Bool = false) async -> String {
        (try? await engine.call(Cmd.presetsSuggestName, ["type": kind.rawValue, "detach": detach])).map { JSON.string($0, "result") } ?? ""
    }

    /// T39: the tab's Delete button (2.5.1 Tab::delete_preset in the core: its refusal and Yes/No are `message`
    /// questions). True when the preset is gone (the parent or first visible preset is selected).
    func deletePreset(_ kind: Kind) async -> Bool {
        let before = states[kind]?.preset
        do { _ = try await engine.call(Cmd.presetsDeleteAsk, ["type": kind.rawValue]) }
        catch {
            let e = EngineError(error, command: Cmd.presetsDeleteAsk)
            lastError = e.message
            report?(e)
            return false
        }
        await load(kind)
        configChanged.send()
        return states[kind]?.preset != before
    }

    /// T39: a label the core changed for this option (ConfigManipulation::set_option_label), else nil.
    func optionLabel(_ kind: Kind, _ key: String) -> String? { states[kind]?.labels[key].flatMap { $0.isEmpty ? nil : $0 } }

    /// T39: 2.5.1 OptionsGroup::get_url: the wiki page of a line's label_path.
    static func wikiURL(_ path: String) -> URL? { URL(string: "https://www.orcaslicer.com/wiki/" + path) }

    /// presets.validate_name's answer: an error blocks Save; a warning (it overwrites a preset) does not.
    struct NameCheck: Equatable { let blocks: Bool; let text: String }

    /// nil when the name is fine, else the core's reason and whether it blocks Save.
    func validate(_ kind: Kind, name: String) async -> NameCheck? {
        guard let r = try? await engine.call(Cmd.presetsValidateName, ["type": kind.rawValue, "name": name]) else { return nil }
        // SavePresetDialog: level "error" blocks Save, "warning" (an existing preset) only warns.
        switch JSON.string(r, "level", "ok") {
        case "error": return NameCheck(blocks: true, text: JSON.string(r, "info", "This name cannot be used."))
        case "warning": return NameCheck(blocks: false, text: JSON.string(r, "info"))
        default: return nil
        }
    }

    /// T39: 2.5.1 SavePresetDialog's "Preset Inside Project" (`to_project`) and Developer mode's "Detach from parent".
    func save(_ kind: Kind, as name: String, toProject: Bool = false, detach: Bool = false) async -> Bool {
        do {
            _ = try await engine.call(Cmd.presetsSave, ["type": kind.rawValue, "name": name, "to_project": toProject, "detach": detach])
            await load(kind)
            return true
        } catch {
            let e = EngineError(error, command: Cmd.presetsSave)
            lastError = e.message
            report?(e)   // e.g. io "the presets folder is not writable": an alert over the Save sheet
            return false
        }
    }

    private func apply(_ kind: Kind, _ r: [String: Any]) {
        var s = State()
        s.preset = JSON.string(r, "preset")
        s.label = JSON.string(r, "label", s.preset)
        s.isSystem = JSON.bool(r, "is_system")
        s.isUser = JSON.bool(r, "is_user")
        s.canOverwrite = JSON.bool(r, "can_overwrite")
        s.isProject = JSON.bool(r, "project")
        s.parent = JSON.string(r, "parent")
        s.labels = r["labels"] as? [String: String] ?? [:]
        s.dirty = Set(r["dirty"] as? [String] ?? [])
        s.sysDiff = Set(r["sys_diff"] as? [String] ?? [])
        s.mixed = Set(r["mixed"] as? [String] ?? [])
        s.enabled = r["enabled"] as? [String: Bool] ?? [:]
        s.visible = r["visible"] as? [String: Bool] ?? [:]
        s.reasons = r["reasons"] as? [String: String] ?? [:]
        s.values = r["values"] as? [String: Any] ?? [:]
        s.pagesHidden = Set(r["pages_hidden"] as? [String] ?? [])
        s.overrideEnabled = r["override_enabled"] as? [String: Bool] ?? [:]
        s.hidden = r["hidden"] as? [String: String] ?? [:]
        s.enums = r["enums"] as? [String: [String]] ?? [:]
        s.enumLabels = r["enum_labels"] as? [String: [String]] ?? [:]
        states[kind] = s
    }

    /// The `config` part of another command's reply (`imex.edit`): a config.set reply for `kind`.
    func take(_ kind: Kind, _ config: [String: Any]?) {
        guard let config, config["values"] != nil else { return }
        apply(kind, config)
        configChanged.send()
    }

    // MARK: Queries for the editor

    /// The entries an enum's list offers now: the core's restricted list (`enums`) or every value of the option.
    func choices(_ kind: Kind, _ key: String) -> [(value: String, label: String)] {
        guard let o = schema[key] else { return [] }
        return Self.choices(o, only: states[kind]?.enums[key], labels: states[kind]?.enumLabels[key])
    }

    static func choices(_ o: Option, only: [String]?, labels: [String]?) -> [(value: String, label: String)] {
        let all = o.enumValues.enumerated().map { i, v in (value: v, label: i < o.enumLabels.count ? o.enumLabels[i] : v) }
        guard let only else { return all }
        return only.enumerated().map { i, v in
            (value: v, label: labels.flatMap { i < $0.count ? $0[i] : nil } ?? all.first { $0.value == v }?.label ?? v)
        }
    }

    /// An enum value's label, also of a value the list no longer offers.
    func enumLabel(_ kind: Kind, _ key: String, _ value: String) -> String {
        if let c = choices(kind, key).first(where: { $0.value == value }) { return c.label }
        guard let o = schema[key], let i = o.enumValues.firstIndex(of: value), i < o.enumLabels.count else { return value }
        return o.enumLabels[i]
    }

    /// 2.5.1 OptionStateRegistry::description: "Hidden: …" and "Disabled: …" (nil for an option on its page and
    /// editable). The search results, the option's tooltip and the "Setting unavailable" box show it.
    func availability(_ kind: Kind, _ f: Field) -> String? {
        var out: [String] = []
        if let h = hiddenReason(kind, f) { out.append(h) }
        if !isEnabled(kind, f), schema[f.key]?.readonly != true {
            let why = reason(kind, f) ?? ""
            out.append(why.isEmpty ? "Disabled by the current configuration." : "Disabled: \(why)")
        }
        return out.isEmpty ? nil : out.joined(separator: "\n\n")
    }

    /// Why a rule hides the option (nil when it is on its page).
    func hiddenReason(_ kind: Kind, _ f: Field) -> String? {
        guard !isVisible(kind, f) else { return nil }
        let m = mapped(kind, f), s = states[kind]
        return s?.hidden[fieldKey(m)] ?? s?.hidden[m.key] ?? "Hidden by the current configuration."
    }

    /// The options of a page a rule hides that match a search: 2.5.1's search still lists them, with the reason.
    func hiddenHits(_ kind: Kind, _ p: Page, search: String) -> [Field] {
        let q = search.lowercased()
        guard !q.isEmpty else { return [] }
        var seen = Set<String>()
        return p.groups.flatMap(\.lines).flatMap { l in l.fields.filter { matches($0, l, q) } }
            .filter { inMode($0.key) && !isVisible(kind, $0) && seen.insert($0.key).inserted }
    }

    private func matches(_ f: Field, _ line: Line, _ q: String) -> Bool {
        let o = schema[f.key]
        return (line.label ?? "").lowercased().contains(q) || f.key.contains(q) || (o?.label.lowercased().contains(q) ?? false)
            || (o?.fullLabel.lowercased().contains(q) ?? false)
    }

    func option(_ key: String) -> Option? { schema[key] }

    /// Shown in the current mode (2.5.1 Field::set_visible by ConfigOptionMode): an option's mode at or below the
    /// switch's; develop options only in developer mode.
    func inMode(_ key: String) -> Bool {
        guard let o = schema[key] else { return true }
        let rank = ["simple": 0, "advanced": 1, "expert": 2, "develop": 3]
        return (rank[o.mode] ?? 0) <= (rank[mode] ?? 0)
    }

    func isVisible(_ kind: Kind, _ f: Field) -> Bool {
        let f = mapped(kind, f), s = states[kind]
        return s?.visible[fieldKey(f)] ?? s?.visible[f.key] ?? firstNozzle(f, s?.visible) ?? true
    }

    func isEnabled(_ kind: Kind, _ f: Field) -> Bool {
        let f = mapped(kind, f), s = states[kind]
        if let list = Self.compatibleList(ofCondition: f.key), !compatibleAll(kind, list) { return false }
        if schema[f.key]?.readonly == true { return false }   // 2.5.1 Field: a read-only option is drawn disabled
        return s?.enabled[fieldKey(f)] ?? s?.enabled[f.key] ?? firstNozzle(f, s?.enabled) ?? true
    }

    func reason(_ kind: Kind, _ f: Field) -> String? {
        let f = mapped(kind, f), s = states[kind]
        if let list = Self.compatibleList(ofCondition: f.key), !compatibleAll(kind, list) { return Self.compatibleConditionReason }
        return s?.reasons[fieldKey(f)] ?? s?.reasons[f.key] ?? firstNozzle(f, s?.reasons)
    }

    /// An item's per-nozzle option before the nozzle switch is read: the core reports its state as "key#0".
    private func firstNozzle<T>(_ f: Field, _ states: [String: T]?) -> T? { item != nil && f.index == nil ? states?["\(f.key)#0"] : nil }

    private func fieldKey(_ f: Field) -> String { f.index.map { "\(f.key)#\($0)" } ?? f.key }

    /// Changed from the preset (the orange label): the core lists a vector element as "key#i".
    /// A field with no index is element 0 of a vector option (filament options, machine limits:
    /// the layout drops a literal index 0), which current_dirty_options reports as "key#0".
    /// 2.5.1 Tab::update_changed_tree_ui: a page holding a modified option gets the modified colour in the page list.
    func pageModified(_ kind: Kind, _ p: Page) -> Bool {
        p.groups.contains { $0.lines.contains { $0.fields.contains { isDirty(kind, $0) } } }
    }

    func isDirty(_ kind: Kind, _ f: Field) -> Bool { lists(states[kind]?.dirty, mapped(kind, f)) }

    private func lists(_ keys: Set<String>?, _ f: Field) -> Bool {
        guard let keys, !keys.isEmpty else { return false }
        return keys.contains(f.key) || keys.contains(fieldKey(f)) || (f.index == nil && keys.contains("\(f.key)#0"))
    }

    /// D61: the selected items do not agree on the option (2.5.4 TabPrintModel's m_null_keys): the field is drawn blank, a
    /// checkbox half ticked. `value` still holds the one the core gave it, which the options depending on it follow.
    func isMixed(_ kind: Kind, _ f: Field) -> Bool { lists(states[kind]?.mixed, mapped(kind, f)) }

    /// The key the reset arrow sends: "key#i" for one element of a vector option (config.reset).
    func resetKey(_ kind: Kind, _ f: Field) -> String {
        let f = mapped(kind, f)
        return f.index != nil && states[kind]?.values[f.key] is [Any] ? fieldKey(f) : f.key
    }

    /// The value as the field shows it: a string, or one element of a vector option.
    func value(_ kind: Kind, _ f: Field) -> String {
        let f = mapped(kind, f), v = states[kind]?.values[f.key]
        if let arr = v as? [Any] { return arr.isEmpty ? "" : "\(arr[min(f.index ?? 0, arr.count - 1)])" }
        return v.map { "\($0)" } ?? ""
    }

    // MARK: T17: nil values (2.5.1 Field::m_na_value, OptionsGroup::get_config_value)

    /// The text 2.5.1 shows for a nil value (Field::m_na_value).
    static let naText = "N/A"

    /// A nullable option's element holds nil ("nil" in config.get).
    func isNil(_ kind: Kind, _ f: Field) -> Bool { schema[f.key]?.nullable == true && value(kind, f) == "nil" }

    /// What a nil field shows: a Setting Overrides field the value that applies instead (TabFilament::
    /// update_filament_overrides_page: filament_X shows the printer's X, filament_ironing_X the process's
    /// ironing_X), any other nil "N/A". The stand-in is "N/A" too when that value is nil or not loaded.
    func naValue(_ kind: Kind, _ f: Field) -> String {
        guard kind == .filament, f.key.hasPrefix("filament_") else { return Self.naText }
        let base = String(f.key.dropFirst("filament_".count))
        let src: Kind = base.hasPrefix("ironing_") ? .print : .printer
        guard states[src]?.values[base] != nil else { return Self.naText }
        let v = value(src, Field(key: base, index: f.index))
        return v.isEmpty || v == "nil" ? Self.naText : v
    }

    /// The value as the field draws it: the value, or a nil value's stand-in; nothing where the selected items differ.
    func shownValue(_ kind: Kind, _ f: Field) -> String { isMixed(kind, f) ? "" : isNil(kind, f) ? naValue(kind, f) : value(kind, f) }

    /// Lines of a page that have something to show in the current mode (and match a search).
    /// 2.5.1 ConfigOptionsGroup::update_visibility: a group whose option lines are all hidden (by the mode or
    /// toggle_line) hides whole, its separators and widgets with it; a group of widgets only always shows.
    func lines(_ kind: Kind, _ g: Group, search: String) -> [Line] {
        let options = g.lines.filter { !$0.separator && $0.custom == nil && !$0.fields.isEmpty }
        guard options.isEmpty || options.contains(where: { l in l.fields.contains { inMode($0.key) && isVisible(kind, $0) } })
        else { return [] }
        return g.lines.filter { line in
            if line.separator || line.custom != nil { return search.isEmpty }
            let shown = line.fields.filter { inMode($0.key) && isVisible(kind, $0) }
            guard !shown.isEmpty else { return false }
            guard !search.isEmpty else { return true }
            let q = search.lowercased()
            return shown.contains { matches($0, line, q) }
        }
    }

    /// 2.5.1 Page::update_visibility: a page with no group to show in the current mode leaves the page tree
    /// (every Speed option is Advanced, so Simple mode has no Speed page).
    func hasContent(_ kind: Kind, _ p: Page) -> Bool { !isHidden(kind, p) && p.groups.contains { !lines(kind, $0, search: "").isEmpty } }

    /// A page the core's config.get leaves out (`pages_hidden`): not listed, not searched, never jumped to.
    func isHidden(_ kind: Kind, _ p: Page) -> Bool { states[kind]?.pagesHidden.contains(p.title) ?? false }

    /// The pages the tab bar lists (all of them when none has anything to show, e.g. before the schema loads).
    func shownPages(_ kind: Kind) -> [Page] {
        let all = pages[kind] ?? []
        let shown = all.filter { hasContent(kind, $0) }
        return shown.isEmpty ? all.filter { !isHidden(kind, $0) } : shown
    }
}

import SwiftUI

/// The desktop's plater sidebar in the Mac order (Plater.cpp + ParamsPanel.cpp):
///   Printer (preset, plate type, nozzle) · Filament (slots) · Process (title with
///   Global/Objects and Advanced), then under Global the process preset and its settings tabs, under
///   Objects the object list and the selected object's own settings (Sidebar::show_object_list).
/// Orca's own icons; rows follow the touch/Mac density. The same view is pinned (wide), slides
/// over the canvas (medium) or fills a sheet (compact): fold, never reorder.
struct SidebarView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var drive: DriveFolder
    @EnvironmentObject var actions: WindowActions
    @EnvironmentObject var store: SettingsStore
    @EnvironmentObject var density: DensityModel
    @State private var editing: SettingsStore.Kind?
    @State private var comparingPrint = false
    @State private var physical = false
    /// The dual nozzle card whose AMS count popup is open (its extruder).
    @State private var amsEditing: Int?
    /// T38: the combos' last rows (menu.get {combo}): "Add/Remove filament"; "Select/Remove printers", "Create printer".
    @State private var comboExtras: [String: [ComboExtra]] = [:]

    var body: some View {
        let d = density.current
        ScrollViewReader { proxy in
        GeometryReader { column in
        ScrollView {
            VStack(spacing: 0) {
                printerSection(d)
                filamentSection(d)
                processHeader(d)
                // ParamsPanel::set_active_tab: the search bar, the list and the height ranges show under Objects only.
                if win.processObjectsMode {
                    objectList(d)
                    heightRangesPanel(d)
                    cutConnectorsPanel(d)
                    objectSettingsPanel(d)
                } else {
                    processSettings(d)
                }
                folderFooter(d)
            }
            // Exactly the column's width: a wide field can't widen (and clip) the whole sidebar. Not
            // containerRelativeFrame: that kept its first width when the user drags the sidebar's edge (D55).
            .frame(width: column.size.width)
        }
        // T37: a search pick's row into view (its group unfolds first, so wait a layout pass).
        .onChange(of: win.listJump) { _, j in
            guard let j else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(150))
                withAnimation { proxy.scrollTo(j, anchor: .center) }
                ObjectSearchProbe.jumped = j
                win.listJump = nil
            }
        }
        .onChange(of: app.listSelection) { _, rows in if !rows.isEmpty, win.searchPlate != nil { win.searchPlate = nil } }
        // A jump to a process option (the validate notice's link): its field into view once its page is shown.
        .onChange(of: store.jump) { _, j in
            guard let j, j.kind == .print else { return }
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(350))
                withAnimation { proxy.scrollTo("opt-\(j.key)", anchor: .center) }
            }
        }
        }
        }
        // No bar sits above the docked sidebar, so no top scroll-edge blur (iOS 26).
        .scrollEdgeEffectHidden(true, for: .top)
        // A scroll closes an option's tooltip (a trackpad scroll does not dismiss the popover itself).
        .onScrollPhaseChange { _, phase in if phase != .idle { app.settings.openTip = nil; app.settings.scrolled.send() } }
        .controlSize(d.controlSize)
        .background(Theme.sidebarBackground)
        .overlay(alignment: .trailing) { Rectangle().fill(Color(uiColor: .separator)).frame(width: 0.5) }
        .accessibilityIdentifier("sidebar")
        .sheet(isPresented: $win.printerSelection) {
            PrinterSelectionView().environmentObject(app).environmentObject(density)
        }
        .sheet(isPresented: $win.filamentSet) {
            FilamentSetView().environmentObject(app).environmentObject(density).environmentObject(actions)
        }
        .modifier(FilamentSyncSheet(m: app.filamentSync))
        .sheet(item: $win.officialColors) {
            OfficialFilamentColorsView(m: $0).environmentObject(app).environmentObject(actions)
        }
        .sheet(isPresented: $win.flushingVolumes) {
            FlushingVolumesView().environmentObject(app).environmentObject(density)
        }
        .sheet(isPresented: $physical) {
            PhysicalPrinterView().environmentObject(app)
        }
        .sheet(item: $editing) { kind in
            SettingsEditorView(kind: kind).environmentObject(app).environmentObject(density).environmentObject(store)
        }
        .task { await loadComboExtras() }
    }

    struct ComboExtra: Hashable { let id: String; let label: String; let enabled: Bool }

    /// The combos' last entries, as the core lists them (PlaterPresetComboBox::update's edit_preset_list rows).
    private func loadComboExtras() async {
        for type in ["filament", "printer"] where comboExtras[type] == nil {
            guard let r = try? await app.engine.call("menu.get", ["combo": type]) else { continue }
            comboExtras[type] = JSON.array(r, "items").filter { !JSON.bool($0, "separator") }.map {
                ComboExtra(id: JSON.string($0, "id"), label: JSON.string($0, "label"), enabled: JSON.bool($0, "enabled", true))
            }
        }
    }

    /// The rows after a combo's presets; menu.run gives the sheet to open (filament_set, printer_wizard, create_printer).
    @ViewBuilder private func comboExtraRows(_ type: String) -> some View {
        if let extras = comboExtras[type], !extras.isEmpty {
            Divider()
            ForEach(extras, id: \.self) { x in
                Button(x.label) { actions.runMenu(x.id) }.disabled(!x.enabled)
            }
        } else if type == "printer" {
            Divider()
            Button("Add/Remove Printers…") { win.printerSelection = true }   // (no core: the old entry)
        }
    }

    /// T38: a slot's edit button (init_filament_combo): a SEMM / BBL printer with 2+ filaments gets the filament menu
    /// (Edit, Merge with, Decompose Color, Delete), any other the slot's Filament settings at once.
    @ViewBuilder private func filamentEditButton(_ slot: FilamentSlot, _ d: Density) -> some View {
        let area = app.filamentArea
        if area.editMenu {
            CoreMenuButton(title: area.editTooltip, image: area.editIcon, font: max(8, d.smallIcon - 6), id: "filament-edit-\(slot.id)",
                           load: { [app] in JSON.array(await app.run("menu.get", ["filament": slot.id]), "items") },
                           elements: { [actions] in actions.coreMenuElements($0) }, iconOnly: true)
                .fixedSize()
                .frame(width: d.row, height: d.row)
        } else {
            let edit = { [actions] in actions.runMenu("filament_edit:\(slot.id)") }   // filaments.edit, then the Filament settings
            iconButton(area.editIcon, area.editTooltip, enabled: true, d, edit)
                .flowTarget("filament-edit-\(slot.id)", edit)
        }
    }

    // MARK: Printer

    private func printerSection(_ d: Density) -> some View {
        VStack(spacing: 0) {
            header("Printer", "printer", d) {
                iconButton("monitor_signal_strong", "Connection (physical printer)", enabled: true, d) { physical = true }
                iconButton("settings", "Printer settings", enabled: true, d) { editing = .printer }
            }
            VStack(spacing: d.isMac ? 6 : 8) {
                HStack(spacing: 6) {
                    presetMenu(comboLabel(app.printer?.label, .printer), items: app.printerList, type: "printer", d)
                    iconButton("edit", "Edit preset", enabled: true, d) { editing = .printer }   // the desktop opens the printer tab
                }
                labeledRow("Plate type", d) {
                    Menu {
                        ForEach(app.plateTypes, id: \.name) { t in
                            Button { app.setPlateType(t.name) } label: { check(t.label, on: t.name == app.plateType) }
                        }
                    } label: { comboLabel(app.plateType, d) }
                    .disabled(!app.plateTypeEnabled || app.plateTypes.isEmpty)
                    .accessibilityIdentifier("plateType")
                }
                // T19: 2.5.1's Variant box (combo_nozzle_dia): the printer model's variants, a pick switches the printer
                // preset (presets.switch_nozzle); the nozzle type is the read-only label under it.
                if app.nozzle.shown {
                    let nz = app.nozzle
                    labeledRow(nz.title, d) {
                        VStack(alignment: .leading, spacing: 2) {
                            Menu {
                                ForEach(nz.choices.indices, id: \.self) { i in
                                    Button { Task { await app.switchNozzle(nz.choices[i]) } } label: { check(nz.choices[i], on: i == nz.selected) }
                                }
                            } label: { comboLabel(nz.choices.indices.contains(nz.selected) ? nz.choices[nz.selected] : "—", d) }
                            .flowTarget("nozzle-variant")
                            if !nz.type.isEmpty && nz.type != "-" {
                                Text(nz.type).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                                    .flowTarget("nozzle-type")
                            }
                        }
                    }
                }
                // T19: a Bambu dual-extruder printer's Left / Right nozzle cards (Sidebar::priv::layout_printer).
                if let l = app.nozzle.left, let r = app.nozzle.right {
                    HStack(alignment: .top, spacing: 8) { dualCard(l, other: r, d); dualCard(r, other: l, d) }
                }
                // T19: the single "Nozzle" card: a row per extruder, its diameter and Flow combo.
                if app.nozzle.cardShown {
                    labeledRow(app.nozzle.cardCount >= 0 ? "\(app.nozzle.cardTitle) ( \(app.nozzle.cardCount) )" : app.nozzle.cardTitle, d) {
                        VStack(alignment: .leading, spacing: 4) {
                            ForEach(Array(app.nozzle.rows.enumerated()), id: \.offset) { i, row in
                                HStack(spacing: 6) {
                                    if !row.prefix.isEmpty { Text(row.prefix).font(.system(size: d.smallFont, weight: .semibold)) }
                                    Text(row.diameter).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                                    if row.flow.shown { flowMenu(row.flow, extruder: i, id: "nozzle-flow-\(i)", d) }
                                }
                            }
                        }
                        .flowTarget("nozzle-card")
                    }
                }
            }
            .padding(d.pad)
        }
    }

    // MARK: Filament

    /// The Filament title bar. With "Flushing volumes" and every icon it is wider than the standard column: the button then
    /// takes a second line of the same band, and in the narrowest column the icons also stand closer together.
    private func filamentHeader(_ d: Density) -> some View {
        ViewThatFits(in: .horizontal) {
            filamentHeader(d, gap: 8, flushingBelow: false)
            filamentHeader(d, gap: 8, flushingBelow: true)
            filamentHeader(d, gap: 2, flushingBelow: true)
        }
    }

    private func filamentHeader(_ d: Density, gap: CGFloat, flushingBelow: Bool) -> some View {
        // T38: 2.5.1's m_flushing_volume_btn, shown on a SEMM/BBL printer with 2+ filaments.
        let flushing = app.filamentArea.editMenu
        return VStack(alignment: .trailing, spacing: 0) {
            header("Filament", "filament", d, gap: gap) {
                if flushing && !flushingBelow { flushingButton(d) }
                iconButton("add_filament", "Add one filament", enabled: true, d) { app.act(Cmd.filamentsAdd) }
                iconButton("delete_filament", "Remove last filament", enabled: app.filaments.filter { !$0.mixed }.count > 1, d) { app.act(Cmd.filamentsDelete) }.fingerRoom(w: 1)
                FilamentSyncButton(m: app.filamentSync)
                // T19: 2.5.1's m_bpButton_set_filament ("Set filaments to use"); each combo's own edit button opens the tab.
                iconButton("settings", "Set filaments to use", enabled: true, d) { win.filamentSet = true }
                    .flowTarget("filament-set") { win.filamentSet = true }
            }
            if flushing && flushingBelow {
                flushingButton(d).frame(height: d.row - 4, alignment: .top).padding(.trailing, d.pad)
            }
        }
        .background(Theme.sectionHeader)
    }

    /// T38: Confirm style, or Regular with an orange border once the volumes differ from the calculated ones
    /// (set_flushing_volume_warning).
    @ViewBuilder private func flushingButton(_ d: Density) -> some View {
        let warn = app.filamentArea.flushModified
        Button { win.flushingVolumes = true } label: {
            Text("Flushing volumes").font(.system(size: d.smallFont, weight: .medium)).lineLimit(1)
                .padding(.horizontal, 8).padding(.vertical, 3)
                .foregroundStyle(warn ? Color.primary : Color.white)
                .background(RoundedRectangle(cornerRadius: 5).fill(warn ? Color(uiColor: .secondarySystemBackground) : Theme.accent))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(warn ? Color(red: 1, green: 0x6F / 255.0, blue: 0) : .clear, lineWidth: 1.5))
        }
        .buttonStyle(.pointer).fixedSize()
        .accessibilityValue(warn ? "modified" : "")
        .flowTarget("flushing-button") { win.flushingVolumes = true }
    }

    private func filamentSection(_ d: Density) -> some View {
        VStack(spacing: 0) {
            filamentHeader(d)
            VStack(spacing: d.isMac ? 4 : 6) {
                // T38: mixed filaments are listed in their own panel (Sidebar::update_mixed_filament_list).
                ForEach(app.filaments.filter { !$0.mixed }) { slot in
                    HStack(spacing: 8) {
                        // T38: the swatch opens the colour picker (show_default_color_picker).
                        let pick = { [app, actions] in actions.pickFilamentColor(app, slot: slot.id) }
                        Button(action: pick) {
                            ZStack {
                                slot.swatch.swatch.clipShape(RoundedRectangle(cornerRadius: 4))
                                RoundedRectangle(cornerRadius: 4).stroke(Color.black.opacity(0.2))
                                Text("\(slot.id + 1)").font(.system(size: d.smallFont, weight: .bold))
                                    .foregroundStyle(FlushingVolumesView.luminance(slot.color) < 0.51 ? Color.white : .black.opacity(0.7))
                            }
                            .frame(width: d.row - 8, height: d.row - 8)
                            .overlay(alignment: .bottomTrailing) {
                                if slot.synced != nil {
                                    Image(systemName: "checkmark.circle.fill").font(.system(size: 11)).foregroundStyle(.white, Theme.accent).offset(x: 4, y: 4)
                                }
                            }
                        }
                        .buttonStyle(.pointer)
                        .accessibilityLabel("Filament \(slot.id + 1) colour")
                        .accessibilityHint(slot.synced ?? "")
                        .tip(slot.synced ?? "")
                        .flowTarget("filament-color-\(slot.id)", pick)
                        let combo = app.presetCombos["filament:\(slot.id)"]
                        Menu {
                            if let combo {
                                comboGroups(combo) { app.selectPreset(type: "filament", name: $0, slot: slot.id) }
                            } else {
                                ForEach(app.filamentList) { f in
                                    Button { app.selectPreset(type: "filament", name: f.name, slot: slot.id) } label: {
                                        check(f.label, on: f.name == slot.name)
                                    }
                                }
                            }
                            comboExtraRows("filament")
                        } label: { comboLabel(slot.name, d) }
                        .tip(combo?.tooltip ?? "")
                        .flowFrame("filament-combo-\(slot.id)")
                        filamentEditButton(slot, d)
                    }
                }
                mixedPanel(d)
            }
            .padding(d.pad)
        }
    }

    // MARK: Mixed filaments (T38: Sidebar::update_mixed_filament_list)

    /// "Add Mixed Filament" (2+ physical filaments, none mixed yet), else the "Mixed Filament" title row (remove last,
    /// remove all, add) and the mixed slots in two columns: a numbered swatch (the blend, or its gradient ramp) and the
    /// component swatches with their ratios, joined by "+" ("→" for a gradient). A finger on a row edits it.
    @ViewBuilder private func mixedPanel(_ d: Density) -> some View {
        let area = app.filamentArea
        if area.addShown {
            let add = { [app] in app.act(Cmd.mixedAdd) }
            Button(action: add) {
                HStack(spacing: 6) {
                    OrcaIcon("add_filament", size: d.smallIcon)
                    Text(area.text("add_button", "Add Mixed Filament")).font(.system(size: d.font))
                }
                .frame(maxWidth: .infinity, minHeight: d.row)
                .background(RoundedRectangle(cornerRadius: 5).stroke(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                .contentShape(Rectangle())
            }
            .buttonStyle(.pointer)
            .accessibilityIdentifier("mixed-add-button")
            .flowTarget("mixed-add-button", add)
        }
        if area.titleShown {
            HStack(spacing: 4) {
                Text(area.text("title", "Mixed Filament")).font(.system(size: d.font, weight: .semibold)).lineLimit(1).layoutPriority(1)
                Rectangle().fill(Color.secondary.opacity(0.3)).frame(height: 1)
                let last = { [app] in app.act(Cmd.mixedDeleteLast) }, all = { [app] in app.act(Cmd.mixedRemoveAll) },
                    add = { [app] in app.act(Cmd.mixedAdd) }
                HStack(spacing: d.isMac ? 4 : 9) {   // 44 pt apart with touch
                    iconButton("delete_filament", area.text("remove_last", "Remove last mixed filament"), enabled: true, d, last)
                        .flowTarget("mixed-remove-last", last)
                    iconButton("delete_all_filaments", area.text("remove_all", "Remove all mixed filaments"), enabled: true, d, all)
                        .flowTarget("mixed-remove-all", all)
                    iconButton("add_filament", area.text("add", "Add mixed filament"), enabled: area.addEnabled, d, add)
                        .flowTarget("mixed-add", add)
                }
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 8, alignment: .leading), GridItem(.flexible(), spacing: 8, alignment: .leading)],
                      alignment: .leading, spacing: 6) {
                ForEach(Array(area.mixed.enumerated()), id: \.element.id) { i, m in mixedRow(m, panel: i, d) }
            }
            if area.mixed.contains(where: \.broken) {
                Text("Mixed filament has invalid or mismatched components. Please re-edit affected entries.")
                    .font(.system(size: d.smallFont)).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func mixedRow(_ m: FilamentArea.Mixed, panel: Int, _ d: Density) -> some View {
        let edit = { [app] in app.act(Cmd.mixedEdit, ["index": panel]) }
        let side = d.row - 8
        let fill = m.swatch ?? AnyShapeStyle(Theme.color(hex: m.color))
        let light = FlushingVolumesView.luminance(m.gradient ? (m.ramp.first ?? m.color) : m.color) > 0.5
        return Button(action: edit) {
            HStack(spacing: 4) {
                ZStack {
                    RoundedRectangle(cornerRadius: 4).fill(fill)
                    RoundedRectangle(cornerRadius: 4).stroke(Color.black.opacity(0.2))
                    Text("\(m.id + 1)").font(.system(size: d.smallFont, weight: .bold))
                        .foregroundStyle(light ? Color(red: 50 / 255, green: 58 / 255, blue: 61 / 255) : .white)
                }
                .frame(width: side, height: side)
                ForEach(Array(m.components.enumerated()), id: \.offset) { k, c in
                    if k > 0 { Text(m.gradient ? "→" : "+").font(.system(size: d.smallFont)).foregroundStyle(.secondary) }
                    let slot = app.filaments.first { !$0.mixed && $0.id == c - 1 }
                    RoundedRectangle(cornerRadius: 3).fill(m.broken || slot == nil ? Color(white: 0xD9 / 255.0) : Theme.color(hex: slot!.color))
                        .overlay(RoundedRectangle(cornerRadius: 3).stroke(Color.black.opacity(0.2)))
                        .overlay(Text("\(c)").font(.system(size: d.smallFont - 3, weight: .semibold)).foregroundStyle(.black.opacity(0.7)))
                        .frame(width: side * 0.6, height: side * 0.6)
                    if !m.gradient, k < m.ratios.count { Text("\(Int((m.ratios[k] * 100).rounded()))%").font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .accessibilityIdentifier("mixed-row-\(panel)")
        .accessibilityLabel(m.broken ? "Mixed filament \(m.id + 1): broken component references" : "Mixed filament \(m.id + 1)")
        .flowTarget("mixed-row-\(panel)", edit)
    }

    // MARK: Process title (ParamsPanel's top panel)

    /// The title and its three controls are wider than the 320 pt column at the normal size: the segments get narrower
    /// first, then (large text, a narrow sidebar) the word goes and the icon stays.
    private func processHeader(_ d: Density) -> some View {
        ViewThatFits(in: .horizontal) {
            processHeaderRow(d, title: true, segments: d.isMac ? 120 : 140, spacing: 8)
            processHeaderRow(d, title: true, segments: d.isMac ? 112 : 124, spacing: 5)
            processHeaderRow(d, title: false, segments: d.isMac ? 112 : 124, spacing: 5)   // under 124 pt "Objects" is cut short
        }
        .padding(.horizontal, d.pad).frame(maxWidth: .infinity).frame(height: d.sectionHeader)
        .background(Theme.sectionHeader)
    }

    private func processHeaderRow(_ d: Density, title: Bool, segments: CGFloat, spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            OrcaIcon("process", size: d.smallIcon).flowFrame("process-header-icon")
            if title { Text("Process").font(.system(size: d.font, weight: .semibold)).lineLimit(1).fixedSize() }
            Spacer(minLength: 0)
            Picker("", selection: $win.processObjectsMode) {
                Text("Global").tag(false)
                Text("Objects").tag(true)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: segments)
            .accessibilityIdentifier("process-global-objects")
            // 2.5.1 ParamsPanel: the mode icon cycles the visibility, the three-position switch picks it.
            Button { store.cycleMode() } label: { OrcaIcon("advanced", size: d.smallIcon) }
                .buttonStyle(.pointer)
                .tip("Cycle settings visibility")
                .accessibilityLabel("Cycle settings visibility")
                .flowTarget("settings-mode-cycle") { store.cycleMode() }
            ModeSwitch(d: d).flowFrame("settings-mode-switch")
        }
    }

    // MARK: Object list (ObjectList under the process title)

    private func objectList(_ d: Density) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text("Name").font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary)
                Spacer()
                // T26: the Fila. column's title (2.5.1 shows the column with two or more filaments).
                if app.filamentColumn {
                    Text(app.listFilamentTitle).font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary)
                        .flowTarget("fila-column-title")
                }
                iconButton("toolbar_open", "Add", enabled: true, d) { actions.importModels() }
            }
            .padding(.horizontal, d.pad).frame(height: d.isMac ? 26 : 34)
            // T37: 2.5.1's object search bar above the list.
            ObjectSearchBar(font: d.font, row: d.row, pad: d.pad) { searchPick($0, text: $1) }
            if app.objects.isEmpty {
                Text("No objects. Add a model (⌘I).")
                    .font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, d.pad).padding(.bottom, d.pad)
            } else {
                // ObjectDataViewModel: a row per plate with its objects under it, then Outside (objects not
                // fully on any plate), as the desktop's object list groups them (T37: by the core's objects[].group).
                ForEach(app.plates) { p in
                    plateRow(p, count: objects(in: p.id).count, d)
                    if !win.collapsedPlates.contains(p.id) {
                        ForEach(objects(in: p.id)) { o in objectRows(o, d) }
                    }
                }
                let outside = objects(in: -1)
                outsideRow(count: outside.count, d)
                if !win.collapsedPlates.contains(-1) { ForEach(outside) { o in objectRows(o, d) } }
            }
            Divider()
        }
    }

    /// T37: a plate group's objects (objects[].group; -1 = Outside, also a group past the last plate).
    private func objects(in plate: Int) -> [ObjectItem] { app.listObjects(in: plate) }

    /// T37: the rows a tap can select, in the order the list shows them (⇧ selects a run of them; ⌘ keeps this order).
    private var listOrder: [ListRow] {
        var rows: [ListRow] = []
        for p in app.plates where !win.collapsedPlates.contains(p.id) { objects(in: p.id).forEach { rows += app.listRows(of: $0) } }
        if !win.collapsedPlates.contains(-1) { objects(in: -1).forEach { rows += app.listRows(of: $0) } }
        return rows
    }

    /// T37: a row's tap (ObjectList::selection_changed after wxDataViewCtrl's click; ⌘ / ⌃ / ⇧ from TouchModifiers).
    /// A plain tap on the row that is already the list's only selection starts editing its name (object and part rows,
    /// not in Preview), as a click on a selected wx item does.
    private func listTap(_ row: ListRow) {
        // A value still being typed goes to its own item before another one's settings show (wx: the field's kill focus).
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
        let mods = TouchModifiers.current
        win.searchPlate = nil
        if mods.isDisjoint(with: [.command, .control, .shift]), app.listSelection == [row], row.kind == "object" || row.kind == "part",
           win.tab != .preview {
            app.renamingRow = row
            return
        }
        let order = listOrder
        Task { await app.listSelect(row, order: order, mods: mods) }
        // T26: any row's tap gives the list the keys (list.key first, then the canvas shortcuts).
        actions.objectListTookKeys()
    }

    /// T37: a search pick (wxCUSTOMEVT_JUMP_TO_OBJECT -> Sidebar::jump_to_object -> ObjectList::selected_object, the
    /// core's list.search pick): a row becomes the list's only selection, a plate result selects the plate's row (the
    /// canvas selection unchanged); the list scrolls to it, its plate group unfolded (ensure_current_item_visible).
    private func searchPick(_ e: ObjectSearchEntry, text: String) {
        Task { @MainActor in
            guard let p = await app.listSearchPick(text, e) else { return }
            switch p {
            case .plate(let id): win.searchPlate = id; win.listJump = "lplate-\(id)"
            case .outside: win.searchPlate = -1; win.listJump = "lplate--1"
            case .row(let r):
                win.searchPlate = nil
                if let g = (app.plates.map(\.id) + [-1]).first(where: { app.listObjects(in: $0).contains { $0.id == r.obj } }) {
                    win.collapsedPlates.remove(g)
                }
                win.listJump = r.scrollID
            }
        }
        actions.objectListTookKeys()
    }

    /// T37: the inline editor's answer: object.rename (the core refuses an illegal name with its Error message).
    private func renameField(_ row: ListRow, _ name: String, _ d: Density) -> some View {
        RenameField(text: name, font: d.font,
                    commit: { [app] text in
                        Task { @MainActor in
                            let t = text.trimmingCharacters(in: .whitespaces)
                            if !t.isEmpty { _ = await app.rename(obj: row.obj, vol: row.vol, name: t) }
                            if app.renamingRow == row { app.renamingRow = nil }
                        }
                    },
                    cancel: { [app] in if app.renamingRow == row { app.renamingRow = nil } })
            .frame(height: d.row - 6)
    }

    /// T37: the warning column (ObjectList's obj_warning icon with its tooltip); a tap runs Fix Model on the row.
    @ViewBuilder private func warningIcon(_ icon: String, _ tip: String, _ row: ListRow, id: String, _ d: Density) -> some View {
        if !icon.isEmpty {
            let fix: () -> Void = { [app, actions] in
                Task { @MainActor in
                    _ = await app.listSelect(row, order: [row], mods: [])
                    actions.runMenu("fix")
                }
            }
            Button(action: fix) { OrcaIcon(icon, size: d.smallIcon) }
                .buttonStyle(.pointer)
                .tip(tip)
                .accessibilityLabel(tip)
                .flowTarget(id, fix)
        }
    }

    /// An object's rows: the object, its parts, and its settings rows.
    @ViewBuilder private func objectRows(_ o: ObjectItem, _ d: Density) -> some View {
        objectRow(o, d).id(ListRow.object(o.id).scrollID)
        if !o.cutConnectorsLabel.isEmpty { cutConnectorsRow(o, d).id(ListRow.info(o.id).scrollID) }
        if o.showsParts { ForEach(o.parts) { p in partRow(o, p, d).id(ListRow.part(o.id, p.id).scrollID) } }
        if o.instances > 1 {
            instancesRootRow(o, d).id(ListRow.instanceRoot(o.id).scrollID)
            ForEach(0..<o.instances, id: \.self) { i in instanceRow(o, i, d).id(ListRow.instance(o.id, i).scrollID) }
        }
        if !o.ranges.isEmpty {
            layersRootRow(o, d).id(ListRow.layerRoot(o.id).scrollID)
            ForEach(Array(o.ranges.enumerated()), id: \.offset) { i, r in rangeRow(o, i, r, d).id(ListRow.layer(o.id, [r.min, r.max]).scrollID) }
        }
        if o.settings > 0 { settingsRow(SettingsTarget(obj: o.id, vol: nil, title: o.name), o.settings, indent: 1, d) }
        if o.showsParts {
            ForEach(o.parts.filter { $0.settings > 0 }) { p in
                settingsRow(SettingsTarget(obj: o.id, vol: p.id, title: "\(o.name) ▸ \(p.name)"), p.settings, indent: 2, d)
            }
        }
    }

    /// A plate row (ObjectList's itPlate node): a tap makes the plate current and clears the selection
    /// (ObjectList: select_plate, deselect_all); its menu is the plate menu; the chevron folds its objects.
    private func plateRow(_ p: PlateItem, count: Int, _ d: Density) -> some View {
        let current = p.id == app.currentPlate
        let tap = { win.searchPlate = nil; app.selectPlate(p.id); if app.hasSelection { app.deselectAll() }; actions.objectListTookKeys() }
        let picked = win.searchPlate == p.id
        return Button(action: tap) {
            HStack(spacing: 6) {
                foldButton(p.id, d)
                Text(p.listTitle).font(.system(size: d.font, weight: .semibold)).lineLimit(1)
                    .foregroundStyle(current ? Theme.accent : .primary)
                if p.locked { Image(systemName: "lock.fill").font(.system(size: d.smallFont)).foregroundStyle(.secondary) }
                Spacer()
                Text("\(count)").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                // T37: colEditing on a plate row (TabPrintPlate): lock_normal while the plate has options of its own; its
                // tap makes the plate current and clears them all (plate.reset, one undo step "Reset Options").
                columnCell(p.settings > 0 ? "lock_normal" : "dot", tip: p.settings > 0 ? "Click the icon to reset all settings of the object" : "",
                           id: "col-edit-plate-\(p.id)", d, p.settings > 0 ? { [app] in
                               tap()
                               Task { @MainActor in _ = await app.run("plate.reset", ["plate": p.id]) }
                           } : nil)
            }
            .padding(.horizontal, d.pad).frame(minHeight: d.row)
            .hitArea(d, visible: d.row)
        }
        .buttonStyle(.pointer)
        .background(Color(uiColor: picked ? UIColor(Theme.accent).withAlphaComponent(0.2) : .clear))
        .contextMenu { PlateMenuItems(p: p) { actions.renamePlate(p.id) } }
        .flowTarget("plate-row-\(p.id)", tap)
        .id("lplate-\(p.id)")
    }

    /// The Outside group (ObjectDataViewModel::AddOutsidePlate).
    private func outsideRow(count: Int, _ d: Density) -> some View {
        HStack(spacing: 6) {
            foldButton(-1, d)
            Text(app.listOutsideTitle).font(.system(size: d.font, weight: .semibold)).foregroundStyle(count > 0 ? .primary : .secondary)
            Spacer()
            Text("\(count)").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
        }
        .padding(.horizontal, d.pad).frame(minHeight: d.row)
        .background(Color(uiColor: win.searchPlate == -1 ? UIColor(Theme.accent).withAlphaComponent(0.2) : .clear))
        .flowTarget("plate-row-outside")
        .id("lplate--1")
    }

    private func foldButton(_ id: Int, _ d: Density) -> some View {
        let fold = { if win.collapsedPlates.contains(id) { win.collapsedPlates.remove(id) } else { win.collapsedPlates.insert(id) } }
        return Button(action: fold) {
            Image(systemName: win.collapsedPlates.contains(id) ? "chevron.right" : "chevron.down")
                .font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary).frame(width: 16)
        }
        .buttonStyle(.pointer)
        .accessibilityLabel(win.collapsedPlates.contains(id) ? "Expand" : "Collapse")
        .flowTarget("plate-fold-\(id)", fold)
    }

    /// An object row. T16: its long press is the core's list menu (menu.get {row: "list"}): the object is selected
    /// first unless the selection already holds it (or its instances: then the instance menu).
    private func objectRow(_ o: ObjectItem, _ d: Density) -> some View {
        let row = ListRow.object(o.id)
        let selected = app.listSelection.contains(row)
        return CoreMenuHost(id: "object-\(o.id)", active: { [win, app] in win.tab != .preview && app.renamingRow != row },
                            drag: row,
                            load: { [app] in
                                if !app.selectionItems.contains(where: { $0[0] == o.id && $0[2] < 0 }) {
                                    _ = await app.run(Cmd.selectionSet, ["items": [["obj": o.id, "inst": -1, "vol": -1]]])
                                    app.partSelection = []
                                }
                                return await app.listMenu()
                            },
                            elements: { [actions] in $0.isEmpty ? [] : actions.coreMenuElements($0) }) {
            objectRowContent(o, selected: selected, d)
                .environmentObject(app).environmentObject(win).environmentObject(actions).environmentObject(density)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func objectRowContent(_ o: ObjectItem, selected: Bool, _ d: Density) -> some View {
        let row = ListRow.object(o.id)
        if app.renamingRow == row {
            objectRowLabel(o, selected: selected, editing: true, d)
        } else {
            // The canvas takes the keys again (⌫ deletes, as the desktop's object list does on Delete).
            Button { listTap(row) } label: { objectRowLabel(o, selected: selected, editing: false, d) }
                .buttonStyle(.pointer)
                .flowTarget("object-\(o.id)") { listTap(row) }
        }
    }

    private func objectRowLabel(_ o: ObjectItem, selected: Bool, editing: Bool, _ d: Density) -> some View {
        HStack(spacing: 8) {
            // ObjectList's Printable column: a check mark per object (V toggles the selection).
            Button { app.togglePrintable(object: o.id) } label: {
                Image(systemName: o.printable ? "checkmark.square.fill" : "square")
                    .foregroundStyle(selected ? .white : (o.printable ? Theme.accent : .secondary))
            }
            .buttonStyle(.pointer)
            .accessibilityLabel(o.printable ? "Printable" : "Not printable")
            .accessibilityIdentifier("printable-\(o.id)")
            .flowTarget("printable-\(o.id)") { app.togglePrintable(object: o.id) }
            warningIcon(o.warningIcon, o.warningTip, .object(o.id), id: "warning-\(o.id)", d)
            VStack(alignment: .leading, spacing: 1) {
                if editing { renameField(.object(o.id), o.name, d) } else {
                    Text(o.name).font(.system(size: d.font)).lineLimit(1).opacity(o.printable ? 1 : 0.5)
                }
                if !d.isMac, o.size.count == 3 {
                    Text(String(format: "%.1f × %.1f × %.1f mm · %d facets", o.size[0], o.size[1], o.size[2], o.facets))
                        .font(.system(size: d.smallFont - 1)).foregroundStyle(selected ? .white.opacity(0.85) : .secondary)
                }
            }
            Spacer()
            // T26: no outside mark (2.5.1 has none: the row moves to Outside); the Fila. cell.
            // T37: 2.5.1's icon columns around it (colHeight before Fila.; support / colour paint, sinking, editing after).
            let cols = app.listColumns, row = ListRow.object(o.id)
            if cols.vlh {
                columnCell(o.variableHeight ? "obj_variable_layer_height" : "", tip: "", id: "col-vlh-\(o.id)", d,
                           o.variableHeight ? { columnTap(row) { toggleTool(LayersPanelView.gizmo) } } : nil)
            }
            filamentCell(.object(o.id), o.filamentCell, id: "filament-\(o.id)--1", d)
            if cols.support {
                columnCell(o.supportPainted ? "objlist_support_painting" : "dot", tip: o.supportPainted ? "Click the icon to edit support painting of the object" : "",
                           id: "col-support-\(o.id)", d, o.supportPainted ? { columnTap(row) { toggleTool("Support painting") } } : nil)
            }
            if cols.color {
                columnCell(o.colorPainted ? "objlist_color_painting" : "dot", tip: o.colorPainted ? "Click the icon to edit color painting for the object" : "",
                           id: "col-color-\(o.id)", d, o.colorPainted && !app.assembleView ? { columnTap(row) { toggleTool("Color painting") } } : nil)
            }
            if cols.sinking {
                columnCell(o.sinking ? "objlist_sinking" : "dot", tip: o.sinking ? "Click the icon to shift this object to the bed" : "",
                           id: "col-sinking-\(o.id)", d, o.sinking && win.tab != .preview ? { columnTap(row) { [actions] in actions.runMenu("drop") } } : nil)
            }
            editingCell(row, settings: o.settings, id: "col-edit-\(o.id)", d)
        }
        .foregroundStyle(selected ? .white : .primary)
        .padding(.horizontal, d.pad).frame(minHeight: d.row)
        .background(Color(uiColor: selected ? UIColor(Theme.accent) : .clear))
        .hitArea(d, visible: d.row)
    }

    /// T37: one of 2.5.1 ObjectList's bitmap columns (AppendBitmapColumn, 3 em): the icon with its tooltip
    /// (ObjectList::show_tooltip), a tap runs `action` (nil: no action, as an icon 2.5.1 ignores). "" keeps the
    /// column's space empty (a part row under an object-only column).
    @ViewBuilder private func columnCell(_ icon: String, tip: String, id: String, _ d: Density, _ action: (() -> Void)?) -> some View {
        let _ = ListColumnProbe.note(id, icon, tip)
        if icon.isEmpty {
            Color.clear.frame(width: d.smallIcon, height: d.smallIcon)
        } else if let action {
            Button(action: action) { OrcaIcon(icon, size: d.smallIcon) }
                .buttonStyle(.pointer)
                .tip(tip)
                .accessibilityLabel(tip.isEmpty ? icon : tip)
                .flowTarget(id, action)
        } else {
            OrcaIcon(icon, size: d.smallIcon).flowTarget(id)
        }
    }

    /// T37: colEditing (always shown): "lock_normal" on a row with its own settings (the extruder and a range's layer
    /// height aside), else "dot"; its tap resets them all (TabPrintModel / TabPrintLayer::reset_model_config:
    /// objconfig.reset {all: true}, one undo step "Reset Options").
    private func editingCell(_ row: ListRow, settings: Int, id: String, _ d: Density) -> some View {
        columnCell(settings > 0 ? "lock_normal" : "dot", tip: settings > 0 ? "Click the icon to reset all settings of the object" : "", id: id, d,
                   settings > 0 ? { columnTap(row) { [app] in
                       Task { @MainActor in
                           var a: [String: Any] = ["obj": row.obj, "all": true, "key": ""]   // the core reads `key` even with `all`
                           if row.kind == "part" { a["vol"] = row.vol }
                           if row.kind == "layer" { a["range"] = row.range }
                           _ = await app.run("objconfig.reset", a)
                           _ = await app.run("project.state")
                       }
                   } } : nil)
    }

    /// T37: a column icon's click selects its row first (ObjectList::OnSelect / list_manipulation), then acts.
    private func columnTap(_ row: ListRow, _ then: @escaping () -> Void) {
        Task { @MainActor in
            if app.listSelection != [row] { _ = await app.listSelect(row, order: [row], mods: []) }
            then()
        }
        actions.objectListTookKeys()
    }

    /// T37: the paint columns open their tool, or close it when it is the open one (gizmos_mgr.reset_all_states).
    private func toggleTool(_ g: String) {
        if win.gizmo == g { win.gizmo = nil } else { actions.vc?.openTool(g) }
    }

    /// T26: the Fila. column's cell (ObjectDataViewModel, BitmapChoiceRenderer) while project.state.filament_column: the
    /// row's swatch (a filament number on its colour, 0 the "default" icon); its editor lists "default" first when the
    /// cell offers it, then the filaments, the current one checked; a pick is list.set_filament {row, filament}. No cell
    /// (nil): negative volumes, support blockers / enforcers, instance rows. The flow action picks the next entry.
    @ViewBuilder private func filamentCell(_ row: ListRow, _ cell: FilamentCell?, id: String, _ d: Density) -> some View {
        if app.filamentColumn, let cell {
            let pick: (Int) -> Void = { [app] f in Task { await app.listSetFilament(row, f) } }
            let entries = (cell.hasDefault ? [0] : []) + Array(1...max(1, app.filaments.count))
            Menu {
                ForEach(entries, id: \.self) { f in
                    Button { pick(f) } label: {
                        check(f == 0 ? app.listDefaultFilament
                              : "\(f)  \(app.filaments.indices.contains(f - 1) ? app.filaments[f - 1].name : "")", on: f == cell.value)
                    }
                }
            } label: { FilamentSwatch(icon: cell.icon, defaultTitle: app.listDefaultFilament, font: d.smallFont) }
            .accessibilityIdentifier(id)
            .flowTarget(id) {
                let i = entries.firstIndex(of: cell.value) ?? -1
                pick(entries[(i + 1) % entries.count])
            }
        }
    }

    /// A part row (ObjectList's volume rows): its type's icon, name, filament; tap selects the part.
    /// T16: its long press is the core's part menu (menu.get {row: "list"}: Change Type ▸ Part / Negative Part /
    /// Modifier / Support Blocker / Support Enforcer / Precise Seam, Precise Seam Type ▸ …); the part is selected first
    /// unless the selection holds it. After Change Type the state's selection names the part at its new index.
    private func partRow(_ o: ObjectItem, _ p: PartItem, _ d: Density) -> some View {
        let row = ListRow.part(o.id, p.id)
        return CoreMenuHost(id: "part-\(o.id)-\(p.id)", active: { [win, app] in win.tab != .preview && app.renamingRow != row },
                            drag: row,
                     load: { [app] in
                         if !app.selectionItems.contains(where: { $0[0] == o.id && $0[2] == p.id }) {
                             _ = await app.run(Cmd.selectionSet, ["items": [["obj": o.id, "inst": 0, "vol": p.id]]])
                             app.partSelection = [o.id, p.id]
                         }
                         return await app.listMenu()
                     },
                     elements: { [actions] in $0.isEmpty ? [] : actions.coreMenuElements($0) }) {
            partRowContent(o, p, d)
                .environmentObject(app).environmentObject(win).environmentObject(actions).environmentObject(density)
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func partRowContent(_ o: ObjectItem, _ p: PartItem, _ d: Density) -> some View {
        let row = ListRow.part(o.id, p.id)
        let selected = app.listSelection.contains(row)
        if app.renamingRow == row {
            partRowLabel(o, p, selected: selected, editing: true, d)
        } else {
            Button { listTap(row) } label: { partRowLabel(o, p, selected: selected, editing: false, d) }
                .buttonStyle(.pointer)
                .flowTarget("part-\(o.id)-\(p.id)") { listTap(row) }
        }
    }

    private func partRowLabel(_ o: ObjectItem, _ p: PartItem, selected: Bool, editing: Bool, _ d: Density) -> some View {
        HStack(spacing: 8) {
            Image(systemName: p.symbol).foregroundStyle(p.type == "part" ? Theme.accent : .secondary).frame(width: 18)
            warningIcon(p.warningIcon, p.warningTip, .part(o.id, p.id), id: "warning-\(o.id)-\(p.id)", d)
            if editing { renameField(.part(o.id, p.id), p.name, d) } else { Text(p.name).font(.system(size: d.font)).lineLimit(1) }
            if p.type != "part" { Text(p.label).font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary) }
            Spacer()
            let cols = app.listColumns
            if cols.vlh { columnCell("", tip: "", id: "", d, nil) }
            filamentCell(.part(o.id, p.id), p.filamentCell, id: "filament-\(o.id)-\(p.id)", d)
            ForEach(0..<cols.spacers, id: \.self) { _ in columnCell("", tip: "", id: "", d, nil) }
            editingCell(.part(o.id, p.id), settings: p.settings, id: "col-edit-\(o.id)-\(p.id)", d)
        }
        .padding(.leading, d.pad + 22).padding(.trailing, d.pad).frame(minHeight: d.row)
        .background(Color(uiColor: selected ? UIColor(Theme.accent).withAlphaComponent(0.2) : .clear))
        .contentShape(Rectangle())
    }

    /// T36 / T37: an instance row (ObjectList's itInstance) under the Instances row: the core's name, a printable check
    /// (object.printable {obj, inst}); a tap selects it through list.select (⌘ / ⇧ as the other rows); a long press
    /// selects it (unless it is already selected) and shows the core's instance menu (menu.get {row: "instance"}).
    private func instanceRow(_ o: ObjectItem, _ i: Int, _ d: Density) -> some View {
        let item = [o.id, i, -1], row = ListRow.instance(o.id, i)
        let select = { [app] in
            if !app.selectionItems.contains(item) { _ = await app.run(Cmd.selectionSet, ["items": [["obj": o.id, "inst": i, "vol": -1]]]) }
        }
        let printable = o.instanceIsPrintable(i)
        return CoreMenuRow(title: o.instanceName(i), selected: app.listSelection.contains(row), indent: d.pad + 44, font: d.font,
                           id: "instance-\(o.id)-\(i)", onTap: { listTap(row) },
                           load: { [app] in await select(); return JSON.array(await app.run("menu.get", ["row": "instance"]), "items") },
                           elements: { [actions] in actions.coreMenuElements($0) },
                           checked: printable, checkId: "inst-printable-\(o.id)-\(i)",
                           onCheck: { [app] in app.setInstancePrintable(obj: o.id, inst: i, !printable) })
            .frame(maxWidth: .infinity, minHeight: d.row)
    }

    /// T37: the Cut connectors row (2.5.1 ObjectList itInfo, InfoItemType::CutConnectors), first under its object: a tap
    /// selects the connector volumes (list.select kind info); Delete on it goes through list.key (the core asks 2.5.1's
    /// "Delete connector from object which is a part of cut").
    private func cutConnectorsRow(_ o: ObjectItem, _ d: Density) -> some View {
        let row = ListRow.info(o.id)
        let selected = app.listSelection.contains(row)
        return Button { listTap(row) } label: {
            HStack(spacing: 6) {
                Image("cut_connectors").resizable().scaledToFit().frame(width: 16, height: 16).frame(width: 18)
                Text(o.cutConnectorsLabel).font(.system(size: d.font)).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.leading, d.pad + 22)
            .frame(maxWidth: .infinity, minHeight: d.row).contentShape(Rectangle())
            .background(selected ? Theme.accent.opacity(0.18) : Color.clear)
        }
        .buttonStyle(.pointer)
        .flowTarget("info-\(o.id)") { listTap(row) }
    }

    /// T37: the Instances row (ObjectList's itInstanceRoot, list_strings.instances): a tap selects every instance.
    private func instancesRootRow(_ o: ObjectItem, _ d: Density) -> some View {
        let row = ListRow.instanceRoot(o.id)
        return CoreMenuRow(title: app.listInstancesTitle, selected: app.listSelection.contains(row), indent: d.pad + 22, font: d.font,
                           id: "instances-\(o.id)", onTap: { listTap(row) }, load: { [] }, elements: { _ in [] }, hasMenu: false)
            .frame(maxWidth: .infinity, minHeight: d.row)
    }

    /// T35: the Layers row (ObjectList's itLayerRoot, layers.state labels.layers): a tap selects it and the height ranges
    /// panel lists every range.
    private func layersRootRow(_ o: ObjectItem, _ d: Density) -> some View {
        let row = ListRow.layerRoot(o.id)
        return CoreMenuRow(title: app.layerLabels["layers"] ?? "Layers", selected: app.listSelection.contains(row), indent: d.pad + 22,
                           font: d.font, id: "layers-\(o.id)", onTap: { listTap(row) }, load: { [] }, elements: { _ in [] }, hasMenu: false)
            .frame(maxWidth: .infinity, minHeight: d.row)
    }

    /// T37: while the Cut connectors row is the selection, the side panel is titled list_strings.cut_connectors_info
    /// (2.5.1 part_selection_changed); Move / Rotate / Scale are off on the toolbar.
    @ViewBuilder private func cutConnectorsPanel(_ d: Density) -> some View {
        if win.tab != .preview, app.cutConnectorsSelected {
            Text(app.listCutConnectorsInfo).font(.system(size: d.font, weight: .semibold))
                .padding(.horizontal, d.pad).frame(maxWidth: .infinity, minHeight: d.row, alignment: .leading)
                .flowTarget("cut-connectors-info")
            Divider()
        }
    }

    /// T35: the height ranges panel (2.5.1 ObjectLayers) while the list's one selected row is a Layers or a range row.
    @ViewBuilder private func heightRangesPanel(_ d: Density) -> some View {
        if win.tab != .preview, app.listSelection.count == 1, let row = app.listSelection.first,
           row.kind == "layer_root" || row.kind == "layer",
           let o = app.objects.first(where: { $0.id == row.obj }), !o.ranges.isEmpty {
            HeightRangesPanel(obj: o.id, range: row.kind == "layer" ? row.range : nil)
            Divider()
        }
    }

    /// A height range row as 2.5.1's ObjectList itLayer: icon, "Range a-b (mm)" at its full width, filament and editing
    /// cells. Its Add Settings button (T36) sits in the height ranges panel's row, after the Min Z / Max Z fields.
    private func rangeRow(_ o: ObjectItem, _ i: Int, _ r: RangeItem, _ d: Density) -> some View {
        let range = [r.min, r.max], row = ListRow.layer(o.id, range)
        let selected = app.listSelection.contains(row)
        return HStack(spacing: 6) {
            // T37: a tap selects the range (list.select kind layer; the canvas selects its object).
            Button { listTap(row) } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.3.layers.3d").foregroundStyle(Color(uiColor: .secondaryLabel)).frame(width: 18)
                    Text(AppModel.rangeName(r)).font(.system(size: d.font)).lineLimit(1).fixedSize()
                    if r.settings > 0 { Text("(\(r.settings))").font(.system(size: d.smallFont)).foregroundStyle(Color(uiColor: .secondaryLabel)) }
                    Spacer(minLength: 0)
                }
                .frame(minHeight: d.row).contentShape(Rectangle())
            }
            .buttonStyle(.pointer)
            .flowTarget("range-tap-\(o.id)-\(i)") { listTap(row) }
            filamentCell(row, r.filamentCell, id: "filament-range-\(o.id)-\(i)", d)
            editingCell(row, settings: r.settings, id: "col-edit-range-\(o.id)-\(i)", d)
        }
        .padding(.leading, d.pad + 44).padding(.trailing, d.pad).frame(minHeight: d.row)
        .background(Color(uiColor: selected ? UIColor(Theme.accent).withAlphaComponent(0.2) : .clear))
        .accessibilityIdentifier("range-\(o.id)-\(i)")
    }

    /// ObjectList's settings item under an object or a part: its own keys' count; tap edits them.
    private func settingsRow(_ t: SettingsTarget, _ count: Int, indent: Int, _ d: Density) -> some View {
        Button { actions.editObjectSettings(t) } label: {
            HStack(spacing: 6) {
                Image(systemName: "gearshape").foregroundStyle(.secondary)
                Text("Settings (\(count))").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.leading, d.pad + CGFloat(indent) * 22).frame(minHeight: d.row * 0.8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.pointer)
        .accessibilityIdentifier("settings-\(t.id)")
    }

    /// The Process panel in Objects mode: the selected item's settings, inline (a single height range's are in its panel above).
    @ViewBuilder private func objectSettingsPanel(_ d: Density) -> some View {
        if let t = app.settingsTarget {
            if t.range == nil || !t.others.isEmpty || win.tab == .preview { ObjectSettingsContent(target: t).padding(d.pad) }
        } else {
            Text("Select an object to edit its own settings.").font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(d.pad)
        }
    }

    // MARK: Process preset and settings tabs

    private func processSettings(_ d: Density) -> some View {
        VStack(spacing: d.isMac ? 6 : 10) {
            HStack(spacing: 6) {
                presetMenu(comboLabel(app.printPreset?.label, .print), items: app.printList, type: "print", d)
                iconButton("edit", "Edit process settings", enabled: true, d) { editing = .print }
                // T39: the embedded process tab's compare button (2.5.1 ParamsPanel m_compare_btn, DiffPresetDialog)
                Button { comparingPrint = true } label: {
                    Image(systemName: "arrow.left.arrow.right").font(.system(size: d.font)).foregroundStyle(.secondary)
                        .frame(width: d.row, height: d.row).hitArea(d, visible: d.row)
                }
                .buttonStyle(.pointer)
                .tip("Compare presets")
                .accessibilityLabel("Compare presets")
                .hoverEffect(.highlight)
                .flowTarget("sidebar-compare-print") { comparingPrint = true }
                .sheet(isPresented: $comparingPrint) {
                    ComparePresetsSheet(kind: .print).environmentObject(app).environmentObject(density)
                }
            }
            // The process pages in the sidebar, as on the Mac (generated from settings_layout.json).
            SettingsEditorView(kind: .print, embedded: true)
        }
        .padding(d.pad)
    }

    private func folderFooter(_ d: Density) -> some View {
        Label(drive.displayPath, systemImage: drive.root == nil ? "folder.badge.questionmark" : "icloud")
            .font(.system(size: d.smallFont - 1)).foregroundStyle(.secondary).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(d.pad)
    }

    // MARK: Pieces

    private func header<A: View>(_ title: String, _ icon: String, _ d: Density, gap: CGFloat = 8, @ViewBuilder accessory: () -> A) -> some View {
        HStack(spacing: gap) {
            HStack(spacing: 8) {
                OrcaIcon(icon, size: d.smallIcon)
                Text(title).font(.system(size: d.font, weight: .semibold)).lineLimit(1).fixedSize()
            }
            Spacer(minLength: 4)
            accessory()
        }
        .padding(.horizontal, d.pad).frame(height: d.sectionHeader)
        .background(Theme.sectionHeader)
    }

    /// Label beside the control when the column is wide enough, above it otherwise (ViewThatFits).
    private func labeledRow<C: View>(_ label: String, _ d: Density, @ViewBuilder content: () -> C) -> some View {
        let text = Text(label).font(.system(size: d.font)).foregroundStyle(.secondary)
        let control = content()
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                text.frame(width: d.isMac ? 80 : 96, alignment: .leading)
                control.frame(minWidth: 160)
            }
            VStack(alignment: .leading, spacing: 4) { text; control }
        }
    }

    private func iconButton(_ icon: String, _ label: String, enabled: Bool, _ d: Density, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            OrcaIcon(icon, size: d.smallIcon, enabled: enabled)
                .frame(width: d.row, height: d.row)
                .hitArea(d, visible: d.row)
        }
        .buttonStyle(.pointer)
        .disabled(!enabled)
        .tip(label)
        .accessibilityLabel(label)
        .hoverEffect(.highlight)
        .flowTarget("icon-\(label)", action)
    }

    /// The combo's title as the desktop shows it: "0.20mm Standard (modified)" as soon as an edit
    /// makes the preset dirty (presets.state's label only changes on its next refresh).
    private func comboLabel(_ label: String?, _ kind: SettingsStore.Kind) -> String {
        guard let label else { return "—" }
        let plain = PresetItem.plainLabel(label)
        let dirty = store.states[kind]?.isDirty ?? (plain != label)
        return dirty ? plain + " (modified)" : plain
    }

    private func presetMenu(_ title: String, items: [PresetItem], type: String, _ d: Density) -> some View {
        let combo = app.presetCombos[type]
        return Menu {
            if let combo {
                comboGroups(combo) { app.selectPreset(type: type, name: $0) }
            } else {
                ForEach(items) { p in
                    Button { app.selectPreset(type: type, name: p.name) } label: { check(p.label, on: p.selected) }
                }
            }
            // The desktop's combos end with these entries (T38: from the core).
            comboExtraRows(type)
        } label: { comboLabel(title, d) }
        .tip(combo?.tooltip ?? "")
        .accessibilityIdentifier("preset-\(type)")
        .flowFrame("preset-combo-\(type)")
    }

    /// T29: a combo's rows as presets.combo groups them (2.5.1 PlaterPresetComboBox::update): a header per group,
    /// a sub-menu per `submenu` (filament vendor / type, bundle, "Project", "Unsupported"), disabled rows greyed.
    @ViewBuilder private func comboGroups(_ combo: PresetCombo, select: @escaping (String) -> Void) -> some View {
        ForEach(combo.groups) { g in
            Section(g.title) {
                ForEach(g.entries) { e in
                    switch e {
                    case .row(let r): comboRow(r, select)
                    case .menu(let m, let rows):
                        Menu(m.trimmingCharacters(in: .whitespaces)) { ForEach(rows) { comboRow($0, select) } }
                    }
                }
            }
        }
    }

    private func comboRow(_ r: PresetCombo.Row, _ select: @escaping (String) -> Void) -> some View {
        Button { select(r.name) } label: { check(PresetItem.desktopLabel(r.label), on: r.selected) }
            .disabled(r.disabled)
            .tip(r.tooltip)
    }

    private func comboLabel(_ text: String, _ d: Density) -> some View {
        HStack {
            Text(text).font(.system(size: d.font)).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: 4)
            Image(systemName: "chevron.down").font(.system(size: d.smallFont - 2, weight: .semibold)).foregroundStyle(.secondary)
        }
        .modifier(ComboInk())
        .padding(.horizontal, 10).frame(minHeight: d.row)
        .background(RoundedRectangle(cornerRadius: 6).stroke(Color(uiColor: .systemGray3)))
        .hitArea(d, visible: d.row)
    }

    /// A nozzle's Flow combo (presets.nozzle_flow).
    private func flowMenu(_ f: AppModel.NozzleFlow, extruder: Int, id: String, _ d: Density) -> some View {
        Menu {
            ForEach(f.choices, id: \.self) { c in
                Button { Task { _ = await app.setNozzleFlow(extruder, c.value) } } label: { check(c.label, on: c == f.current) }
            }
        } label: { comboLabel(f.current?.label ?? "—", d) }
        .flowTarget(id)
    }

    /// A dual nozzle card: its title, diameter combo, Flow combo and AMS count ("Not installed" when none).
    private func dualCard(_ c: AppModel.NozzleCard, other: AppModel.NozzleCard, _ d: Density) -> some View {
        let pick = { (dia: String) in
            Task { _ = await app.switchNozzles(left: c.extruder == 0 ? dia : other.diameter, right: c.extruder == 0 ? other.diameter : dia) }
        }
        let toggle = { amsEditing = amsEditing == c.extruder ? nil : c.extruder }
        return VStack(alignment: .leading, spacing: 4) {
            nozzleTitle(c, d)
            Menu {
                ForEach(c.choices, id: \.self) { dia in Button { pick(dia) } label: { check(dia, on: dia == c.diameter) } }
            } label: { comboLabel(c.diameter.isEmpty ? "—" : c.diameter, d) }
            .flowTarget("nozzle-dual-\(c.extruder)-diameter")
            if c.flow.shown { flowMenu(c.flow, extruder: c.extruder, id: "nozzle-dual-\(c.extruder)-flow", d) }
            Button(action: toggle) {
                Label(c.notInstalled ? "Not installed" : "AMS \(c.n4) · \(c.n1)", systemImage: "square.stack.3d.up")
                    .font(.system(size: d.smallFont))
            }
            .buttonStyle(.borderless)
            .flowTarget("nozzle-dual-\(c.extruder)-ams", toggle)
            .popover(isPresented: Binding(get: { amsEditing == c.extruder }, set: { if !$0 { amsEditing = nil } })) {
                amsPopup(c.extruder, d).environmentObject(app)
            }
        }
        .padding(6)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.4)))
        .flowTarget("nozzle-dual-\(c.extruder)")
    }

    /// A dual card's title (2.5.1 Sidebar::set_extruder_nozzle_count's HoverLabel): "<title> ( <count> )" on a
    /// multi-nozzle printer, with the edit icon that opens "Set nozzle count" (ManualNozzleCountDialog).
    @ViewBuilder private func nozzleTitle(_ c: AppModel.NozzleCard, _ d: Density) -> some View {
        let open = { actions.openNozzleCount(c.extruder) }
        HStack(spacing: 4) {
            Text(c.count >= 0 ? "\(c.title) ( \(c.count) )" : c.title).font(.system(size: d.smallFont, weight: .semibold))
                .flowTarget("nozzle-count-label-\(c.extruder)")
            if c.count >= 0 && c.countEdit {
                Button(action: open) {
                    Image(systemName: "square.and.pencil").font(.system(size: d.smallFont))
                }
                .buttonStyle(.borderless)
                .hitArea(d, visible: d.smallFont + 4)
                .accessibilityLabel("Set nozzle count")
                .flowTarget("nozzle-count-\(c.extruder)", open)
            }
        }
    }

    /// AMSCountPopupWindow: the AMS(4 slots) and AMS(1 slot) counts of one nozzle, within the spins' limits.
    private func amsPopup(_ extruder: Int, _ d: Density) -> some View {
        let c = (extruder == 0 ? app.nozzle.left : app.nozzle.right)
        let n4 = c?.n4 ?? 0, n1 = c?.n1 ?? 0
        return VStack(alignment: .leading, spacing: 10) {
            Text("Set the number of AMS installed on the nozzle.").font(.system(size: d.font))
            Stepper(value: Binding(get: { n4 }, set: { v in Task { _ = await app.setAMSCount(extruder, n4: v, n1: n1) } }), in: 0...max(0, c?.max4 ?? 4)) {
                Text("AMS(4 slots): \(n4)").font(.system(size: d.font))
            }
            Stepper(value: Binding(get: { n1 }, set: { v in Task { _ = await app.setAMSCount(extruder, n4: n4, n1: v) } }), in: 0...max(0, c?.max1 ?? 8)) {
                Text("AMS(1 slot): \(n1)").font(.system(size: d.font))
            }
            Button("Done") { amsEditing = nil }.frame(maxWidth: .infinity, alignment: .trailing)
                .flowTarget("nozzle-ams-done") { amsEditing = nil }
        }
        .padding(16)
        .frame(minWidth: 300)
        .flowTarget("nozzle-ams-popup")
    }

    @ViewBuilder private func check(_ text: String, on: Bool) -> some View {
        if on { Label(text, systemImage: "checkmark") } else { Text(text) }
    }
}


/// T26: the Fila. cell's swatch (2.5.1 get_extruder_color_icons, wide): the filament's number on its colour; 0 is the
/// "default" icon (get_default_extruder_color_icon: the word in a frame).
struct FilamentSwatch: View {
    @EnvironmentObject var app: AppModel
    let icon: Int
    let defaultTitle: String
    let font: CGFloat

    var body: some View {
        if icon <= 0 {
            Text(defaultTitle).font(.system(size: font - 1)).foregroundStyle(Color(uiColor: .label))
                .lineLimit(1).fixedSize()
                .padding(.horizontal, 4).frame(minWidth: 40, minHeight: 18)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color(uiColor: .separator)))
        } else {
            let hex = app.filaments.indices.contains(icon - 1) ? app.filaments[icon - 1].color : nil
            let ui = hex.flatMap { UIColor(hex: $0) } ?? .systemGray
            Text("\(icon)").font(.system(size: font, weight: .semibold))
                .foregroundStyle(Color(uiColor: Self.light(ui) ? .black : .white))
                .frame(width: 40, height: 18)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color(uiColor: ui)))
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.black.opacity(0.2)))
        }
    }

    /// Dark text on a light swatch (the desktop's number colour follows the swatch's brightness).
    static func light(_ c: UIColor) -> Bool {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return 0.299 * r + 0.587 * g + 0.114 * b > 0.6
    }
}

extension AppModel {
    /// T37: a plate group's objects (objects[].group; -1 = Outside, also a group past the last plate).
    func listObjects(in plate: Int) -> [ObjectItem] {
        plate < 0 ? objects.filter { $0.group < 0 || $0.group >= plates.count } : objects.filter { $0.group == plate }
    }

    /// T37: which of 2.5.1's hidden-when-unused columns show (ObjectList::update_info_items, update_variable_layer_obj_num):
    /// each while some object has a variable layer height / support paint / colour paint / sinks. `spacers`: the
    /// object-only columns after Fila. (a part row keeps their space empty).
    /// T37: the list's one selected row is a Cut connectors row.
    var cutConnectorsSelected: Bool { listSelection.count == 1 && listSelection.first?.kind == "info" }

    var listColumns: (vlh: Bool, support: Bool, color: Bool, sinking: Bool, spacers: Int) {
        let v = objects.contains { $0.variableHeight }
        // the core's list_columns (2.5.1 update_info_items) when it sends them
        let s = listColumnsCore?.support ?? objects.contains { $0.supportPainted }
        let c = listColumnsCore?.color ?? objects.contains { $0.colorPainted }, k = listColumnsCore?.sinking ?? objects.contains { $0.sinking }
        return (v, s, c, k, [s, c, k].filter { $0 }.count)
    }

    /// An object's selectable rows in list order: the object, its parts, Instances and its instances, Layers and its ranges.
    func listRows(of o: ObjectItem) -> [ListRow] {
        var rows: [ListRow] = [.object(o.id)]
        if !o.cutConnectorsLabel.isEmpty { rows.append(.info(o.id)) }
        if o.showsParts { rows += o.parts.map { .part(o.id, $0.id) } }
        if o.instances > 1 { rows.append(.instanceRoot(o.id)); rows += (0..<o.instances).map { .instance(o.id, $0) } }
        if !o.ranges.isEmpty { rows.append(.layerRoot(o.id)); rows += o.ranges.map { .layer(o.id, [$0.min, $0.max]) } }
        return rows
    }

    /// T26: list.key's `visible`: the rows as the list shows them, each plate row (`{kind: "plate", plate}`) with its
    /// objects' rows unless folded, then the Outside group's objects (its header is no plate). Settings rows are left
    /// out (the app's open a sheet, they are not selected).
    func listVisibleRows(collapsed: Set<Int>) -> [[String: Any]] {
        var rows: [[String: Any]] = []
        for p in plates {
            rows.append(["kind": "plate", "plate": p.id])
            if !collapsed.contains(p.id) { for o in listObjects(in: p.id) { rows += listRows(of: o).map(\.json) } }
        }
        if !collapsed.contains(-1) { for o in listObjects(in: -1) { rows += listRows(of: o).map(\.json) } }
        return rows
    }
}

/// T37: the flow's view of the icon columns drawn last (flow id -> icon, tooltip).
@MainActor enum ListColumnProbe {
    static var shown: [String: (icon: String, tip: String)] = [:]
    static func note(_ id: String, _ icon: String, _ tip: String) { if !id.isEmpty { shown[id] = (icon, tip) } }
}

/// 2.5.1 ModeSwitchButton: a three-position switch (Simple / Advanced / Expert); a tap on a third of it picks that
/// mode. Developer mode shows it on Expert.
struct ModeSwitch: View {
    @EnvironmentObject var store: SettingsStore
    let d: Density

    var body: some View {
        let w: CGFloat = d.isMac ? 42 : 54, h: CGFloat = d.isMac ? 16 : 22, i = store.modeIndex
        let title = SettingsStore.modeTitles[SettingsStore.modes[i]] ?? ""
        ZStack(alignment: .leading) {
            Capsule().fill(i == 0 ? Color(uiColor: .systemGray4) : Theme.accent)
            Circle().fill(.white).shadow(radius: 0.5).padding(2)
                .frame(width: h, height: h)
                .offset(x: CGFloat(i) * (w - h) / 2)
                .animation(.easeOut(duration: 0.15), value: i)
        }
        .frame(width: w, height: h)
        .contentShape(Rectangle())
        .gesture(SpatialTapGesture().onEnded { e in
            let pick = min(2, max(0, Int(e.location.x / (w / 3))))
            store.setMode(SettingsStore.modes[pick])
        })
        .tip(title)
        .accessibilityElement()
        .accessibilityLabel("Settings visibility")
        .accessibilityValue(title)
        .accessibilityAdjustableAction { dir in
            let n = min(2, max(0, i + (dir == .increment ? 1 : -1)))
            store.setMode(SettingsStore.modes[n])
        }
        .accessibilityIdentifier("settings-mode")
    }
}

extension FilamentArea.Mixed {
    /// A gradient filament's swatch: its fade over the model's height, bottom to top (mixed_gradient_ramp). nil: one colour.
    var swatch: AnyShapeStyle? {
        guard gradient, ramp.count > 1 else { return nil }
        return AnyShapeStyle(LinearGradient(colors: ramp.map { Theme.color(hex: $0) }, startPoint: .bottom, endPoint: .top))
    }
}

/// T80: a combo's text in the label colour. `.primary` inside a Menu's label means the menu's tint, so the preset names
/// were blue on black; the desktop writes them in the text colour. Disabled ones are dimmed.
private struct ComboInk: ViewModifier {
    @Environment(\.isEnabled) private var enabled
    func body(content: Content) -> some View { content.foregroundStyle(Color.primary.opacity(enabled ? 1 : 0.5)) }
}

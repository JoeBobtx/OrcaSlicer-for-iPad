import SwiftUI

/// Preview's vertical layer slider (upstream IMSlider / the Android port's LayerSlider.kt):
/// two thumbs, the top one shows the layer number and height. Drives OCViewport.previewSet.
struct LayerSliderView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var previews: PreviewStore   // publishes the slider steps behind app.preview
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var actions: WindowActions

    var body: some View {
        if win.tab == .preview, app.preview.loaded, app.preview.layers.count > 1 {
            let n = app.preview.layers.count
            let r = app.preview.range
            let toolChange = app.ticks.contains { $0.type == LayerTick.toolChange }
            let labels = app.preview.slider
            VStack(spacing: 6) {
                // T33: the upper label opens the core's Add / Edit menu for the upper thumb's layer.
                // T33 by object: the label is the core's number and height for the thumb's index (print order).
                TickMenuButton(layer: r.upperBound, number: labels.number(r.upperBound),
                               height: labels.height(r.upperBound, layers: app.preview.layers), menu: app.tickMenu,
                               hasTick: app.ticks.contains { $0.layer == r.upperBound },
                               elements: { [weak vc = actions.vc] items, layer in vc?.tickMenuElements(items, layer: layer) ?? [] })
                    .fixedSize()
                GeometryReader { geo in
                    let h = geo.size.height
                    let y: (Int) -> CGFloat = { h - CGFloat($0) / CGFloat(max(1, n - 1)) * h }
                    let layer: (CGFloat) -> Int = { Int(((h - $0) / h * CGFloat(n - 1)).rounded()).clamped(0, n - 1) }
                    ZStack(alignment: .top) {
                        Capsule().fill(Color.black.opacity(0.15)).frame(width: 6)
                        if toolChange {
                            // IMSlider::draw_colored_band: the groove in the plate's filament colour, above each filament
                            // change in its colour (no range fill then, as 2.5.1).
                            Capsule().fill(Color(uiColor: filamentColor(1))).frame(width: 6)
                            ForEach(app.ticks.filter { $0.type == LayerTick.toolChange }) { t in
                                Capsule().fill(Color(uiColor: tickColor(t))).frame(width: 6, height: max(6, y(t.layer)))
                            }
                        } else {
                            Capsule().fill(Theme.accent).frame(width: 6, height: max(6, y(r.lowerBound) - y(r.upperBound)))
                                .offset(y: y(r.upperBound))
                        }
                        ForEach(app.ticks) { t in
                            // IMSlider::show_tooltip(TickCode): the time up to the layer before the tick on top.
                            LayerTickMark(tick: t, color: tickColor(t), time: t.layer > 0 ? labels.time(t.layer - 1) : "") {
                                win.lowerThumbActive = false
                                actions.setLayerRange(min(app.preview.range.lowerBound, t.layer), t.layer)
                            }
                            .offset(y: y(t.layer) - 8)
                        }
                        // IMSlider::draw_tick_on_mouse_position: a pointer over the slider (no button down) shows grey
                        // marks at the layer under it and that layer's estimated time (ltEstimatedTime).
                        if let hl = hoverLayer, hl < n, !labels.time(hl).isEmpty {
                            HoverTimeMark(time: labels.time(hl)).offset(y: y(hl) - 8).allowsHitTesting(false)
                        }
                        thumb.offset(y: y(r.upperBound) - 14)
                            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                                win.lowerThumbActive = false   // T22: the touched thumb is the one the keys move
                                hoverLayer = nil
                                actions.setLayerRange(r.lowerBound, max(r.lowerBound, layer(g.location.y)))
                            })
                            .accessibilityIdentifier("layerThumbHigh")
                        // One-layer mode: one thumb (IMSlider vertical_slider's one_layer_flag); the upper thumb moves both.
                        if !win.oneLayer {
                            thumb.offset(y: y(r.lowerBound) - 14)
                                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                                    win.lowerThumbActive = true
                                    hoverLayer = nil
                                    actions.setLayerRange(min(r.upperBound, layer(g.location.y)), r.upperBound)
                                })
                        }
                    }
                    .frame(width: 44)
                    .frame(maxWidth: .infinity)
                    .contentShape(Rectangle())
                    .onContinuousHover { phase in
                        switch phase {
                        case .active(let p): hoverLayer = layer(p.y)
                        case .ended: hoverLayer = nil
                        }
                    }
                }
                .frame(width: 56)
                if !win.oneLayer { label(layer: r.lowerBound, n: n) }   // one_layer_flag: no lower label
                // IMSlider's "one_layer_button" under the slider (one_layer_on / _off icons), as the L key.
                Button { actions.toggleOneLayer() } label: {
                    OrcaIcon(win.oneLayer ? "one_layer_on" : "one_layer_off", size: 28).frame(width: 44, height: 36)
                }
                .buttonStyle(.pointer)
                .flowTarget("one-layer") { actions.toggleOneLayer() }
            }
            .padding(.vertical, 10)
            .frame(width: 70)
            .canvasGlass(RoundedRectangle(cornerRadius: 18))
            .flowFrame("layer-slider")
            // T33: the ticks and the upper layer's menu, again after every project change (a tick, an undo); a drag's
            // steps wait out each other, so only where it stops asks the core.
            // A new print height (IMSlider::SetSelectionSpan on a reload): one-layer mode off, its layer back to the middle.
            .onChange(of: n) { win.oneLayer = false; win.oneLayerBackup = nil; win.lowerThumbActive = false }
            .task(id: TicksKey(revision: app.projectRevision, layers: n, plate: app.currentPlate, upper: r.upperBound)) {
                try? await Task.sleep(for: .milliseconds(120))
                guard !Task.isCancelled else { return }
                await app.loadTicks(layer: r.upperBound)
            }
        }
    }

    private struct TicksKey: Equatable { let revision: Int, layers: Int, plate: Int, upper: Int }

    /// The layer under the pointer (iPad trackpad / mouse hover), nil without one.
    @State private var hoverLayer: Int?

    private func filamentColor(_ extruder: Int) -> UIColor {
        let f = app.filaments
        return f.indices.contains(extruder - 1) ? UIColor(hex: f[extruder - 1].color) ?? .gray : .gray
    }

    private func tickColor(_ t: LayerTick) -> UIColor { UIColor(hex: t.color) ?? filamentColor(t.extruder) }

    private var thumb: some View {
        Circle().fill(.white).frame(width: 28, height: 28)
            .overlay(Circle().stroke(Theme.accent, lineWidth: 3))
            .shadow(radius: 2)
            .contentShape(Circle().inset(by: -10))
    }

    private func label(layer: Int, n: Int) -> some View {
        let labels = app.preview.slider
        return VStack(spacing: 0) {
            Text(labels.number(layer)).font(.system(size: 13, weight: .bold)).monospacedDigit()
            Text(labels.height(layer, layers: app.preview.layers)).font(.system(size: 10)).monospacedDigit().foregroundStyle(.secondary)
        }
        .flowFrame("layer-label-low")
        .accessibilityIdentifier("layerLabelLow")
        .accessibilityLabel("Layer \(labels.number(layer))")
        .accessibilityValue(labels.height(layer, layers: app.preview.layers))
    }
}

/// The pointer's mark on the slider (IMSlider::draw_tick_on_mouse_position): grey marks either side of the groove and
/// the layer's estimated time in a dark tooltip box to the left (show_tooltip).
private struct HoverTimeMark: View {
    let time: String

    var body: some View {
        let grey = Color(uiColor: UIColor(red: 144 / 255, green: 144 / 255, blue: 144 / 255, alpha: 1))
        HStack(spacing: 0) {
            Rectangle().fill(grey).frame(width: 8, height: 1)
            Spacer(minLength: 0)
            Rectangle().fill(grey).frame(width: 8, height: 1)
        }
        .frame(width: 44, height: 16)
        .overlay(alignment: .trailing) {
            Text(time).font(.system(size: 10, weight: .medium)).monospacedDigit().foregroundStyle(Color(uiColor: .white))
                .padding(.horizontal, 6).padding(.vertical, 3)
                .background(Color(uiColor: UIColor(white: 0.15, alpha: 0.92)), in: RoundedRectangle(cornerRadius: 3))
                .fixedSize()
                .offset(x: -52)
        }
    }
}

/// The legend's view type combo (2.5.1 GCodeViewer::render_legend's ImGui combo), compared by what it shows.
/// The legend redraws on every `preview` event / preview.info reply and on any AppModel change, and a SwiftUI Menu whose
/// items are rebuilt while it is open swaps its rows under the finger: the tap is lost and the menu stays open (T32: a
/// preview.info round trip during the touch lost 10 taps of 10). With the same types and current type, `.equatable()`
/// skips this body, so an open menu is left alone; it rebuilds only when its entries or the check mark change.
struct LegendViewTypeMenu: View, Equatable {
    let types: [PreviewLegend.ViewType]
    let current: Int
    let pick: (Int) -> Void

    static func == (a: Self, b: Self) -> Bool { a.types == b.types && a.current == b.current }

    /// Flow probe: how often the menu's items were built (t32-types reads it around each finger pick).
    nonisolated(unsafe) static var builds = 0
    static func noteBuild() { builds += 1 }

    var body: some View {
        Menu {
            let _ = Self.noteBuild()
            ForEach(types) { t in
                Button { pick(t.id) } label: {
                    if t.id == current { Label(t.name, systemImage: "checkmark") } else { Text(t.name) }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(types.first { $0.id == current }?.name ?? "").font(.system(size: 13, weight: .semibold))
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(.primary)
        }
    }
}

/// Preview's legend (upstream GCodeViewer legend): line types, estimated time, filament.
/// - Wide windows show it as on the Mac.
/// - Medium windows collapse it to a button.
/// - In a horizontally compact window the button opens it in a sheet.
/// Short windows (vertical size class compact) lay it out as one line: `AnyLayout` switches
/// VStack ↔ HStack without losing state.
struct PreviewLegendView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var actions: WindowActions
    @Environment(\.horizontalSizeClass) private var hSize
    @Environment(\.verticalSizeClass) private var vSize
    @State private var sheet = false

    private var short: Bool { vSize == .compact }

    var body: some View {
        panel.onGeometryChange(for: CGFloat.self) { $0.size.width } action: { win.legendWidth = $0 }
    }

    @ViewBuilder private var panel: some View {
        if win.tab == .preview {
            if win.legendShown && hSize != .compact {
                legend.overlay(alignment: .topTrailing) {
                    if win.tier != .wide {
                        Button { win.legendShown = false } label: {
                            Image(systemName: "xmark").font(.system(size: 11, weight: .bold)).frame(width: 30, height: 30)
                        }
                        .buttonStyle(.pointer).foregroundStyle(.secondary)
                    }
                }
            } else {
                Button { if hSize == .compact { sheet = true } else { win.legendShown = true } } label: {
                    Label("Legend", systemImage: "list.bullet.rectangle").font(.system(size: 13, weight: .semibold))
                        .padding(.horizontal, 12).frame(height: 36)
                }
                .buttonStyle(.pointer)
                .canvasGlass(Capsule(), interactive: true)
                .flowTarget("legendButton")
                .sheet(isPresented: $sheet) {
                    legendContent(oneLine: false).padding(20).presentationDetents([.medium])
                }
            }
        }
    }

    private var legend: some View {
        legendContent(oneLine: short)
            .padding(short ? 8 : 12)
            .frame(width: short ? nil : (app.preview.legend.sections.isEmpty ? 220 : 380), alignment: .leading)
            .canvasGlass(RoundedRectangle(cornerRadius: 14))
            .flowTarget("previewLegend")
    }

    private func legendContent(oneLine: Bool) -> some View {
        let layout = oneLine ? AnyLayout(HStackLayout(spacing: 12)) : AnyLayout(VStackLayout(alignment: .leading, spacing: 6))
        return layout {
            if app.preview.loaded && !oneLine && !app.preview.legend.sections.isEmpty {
                fullLegend(app.preview.legend)
            } else {
                compactLegend(oneLine: oneLine)
            }
        }
    }

    /// The desktop's legend (2.5.1 GCodeViewer::render_legend): the view type combo with the fold arrow, then the core's
    /// sections (colour scale, role stats, options, times, Settings, Filament Grouping). A row with a toggle (a line type
    /// or an option such as Travel) shows or hides it with its eye, as a click does on the Mac. A tall legend scrolls.
    private func fullLegend(_ lg: PreviewLegend) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                // its own Equatable view: a refresh that leaves the types alone doesn't rebuild an open menu
                LegendViewTypeMenu(types: lg.viewTypes, current: lg.viewType) { [win, actions] id in
                    win.legendFolded = false   // 2.5.1: a pick unfolds the legend (m_fold = false)
                    actions.previewSet(["view_type": id])   // the core saves it as Last used
                }
                .equatable()
                .flowTarget("legend-view-type")
                Spacer(minLength: 0)
                Button { win.legendFolded.toggle() } label: {
                    Image(systemName: win.legendFolded ? "chevron.down" : "chevron.up").font(.system(size: 11, weight: .semibold))
                        .frame(width: 26, height: 22).contentShape(Rectangle())
                }
                .buttonStyle(.pointer).foregroundStyle(.secondary)
                .accessibilityLabel(win.legendFolded ? "Unfold legend" : "Fold legend")
                .flowTarget("legend-fold") { win.legendFolded.toggle() }
                .padding(.trailing, win.tier != .wide ? 30 : 0)   // clear of the close button
            }
            if !win.legendFolded {
                let tail = Self.totals(lg.sections)
                ViewThatFits(in: .vertical) {
                    legendSections(lg.sections)
                    if tail < lg.sections.count {   // too tall: the lines scroll, the totals stay in sight
                        VStack(alignment: .leading, spacing: 5) {
                            ScrollView { legendSections(Array(lg.sections[..<tail])) }.scrollIndicators(.visible)
                                .frame(minHeight: 140, idealHeight: 140, maxHeight: .infinity)
                            legendSections(Array(lg.sections[tail...])).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    ScrollView { legendSections(lg.sections) }.scrollIndicators(.visible)
                }
            }
        }
    }

    /// Where the estimates after the last list of lines start; the count when there are none to keep in sight.
    private static func totals(_ sections: [PreviewLegend.Section]) -> Int {
        guard let last = sections.lastIndex(where: { if case .rows = $0 { true } else { false } }), last + 1 < sections.count,
              !sections[last...].contains(where: { if case .grouping = $0 { true } else { false } }) else { return sections.count }
        return last + 1
    }

    private func legendSections(_ sections: [PreviewLegend.Section]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach(Array(sections.enumerated()), id: \.offset) { _, section in
                switch section {
                case .title(let t):
                    Text(t).font(.system(size: 12, weight: .semibold)).padding(.top, 2).flowTarget("legend-title-\(t)")
                case .headers(let h):
                    columns(h.first ?? "", Array(h.dropFirst()), swatch: false)
                        .font(.system(size: 11, weight: .semibold)).foregroundStyle(Self.dim).padding(.top, 2)
                case .rows(let rows):
                    VStack(alignment: .leading, spacing: density.current.isMac ? 5 : 0) { ForEach(rows) { r in legendRow(r) } }
                case .pairs(let pairs):
                    if !pairs.isEmpty { Divider() }
                    ForEach(Array(pairs.enumerated()), id: \.offset) { _, kv in
                        row(kv.first ?? "", kv.count > 1 ? kv[1] : "").accessibilityIdentifier("legend-pair-\(kv.first ?? "")")
                    }
                case .button(let t, let mode):
                    Button(t) { actions.previewSet(["time_mode": mode]) }.font(.system(size: 12))
                        .flowTarget("legend-time-mode") { actions.previewSet(["time_mode": mode]) }
                case .grouping(let g):
                    groupingPanel(g)
                }
            }
        }
    }

    private func toggle(_ r: PreviewLegend.Row) {
        if let role = r.role { actions.previewSet(["toggle_role": role]) } else if let o = r.option { actions.previewSet(["toggle_option": o]) }
    }

    private func legendRow(_ r: PreviewLegend.Row) -> some View {
        let id = r.role.map { "legend-role-\($0)" } ?? r.option.map { "legend-option-\($0)" } ?? "legend-row-\(r.id)"
        let canToggle = r.role != nil || r.option != nil
        return Button { toggle(r) } label: {
            HStack(spacing: 4) {
                columns(r.cols.first ?? "", Array(r.cols.dropFirst()), swatch: true, color: r.color).font(.system(size: 12))
                if canToggle {
                    Image(systemName: r.visible ?? true ? "eye" : "eye.slash").font(.system(size: 10)).foregroundStyle(Self.dim)
                        .frame(width: 16)
                }
            }
            // With touch a line type is 28 pt high and touches the next one: 44 pt would push the times out of the card.
            .frame(minHeight: density.current.isMac ? nil : canToggle ? 28 : 19)
        }
        .buttonStyle(.pointer)
        .disabled(!canToggle)
        .opacity(r.visible ?? true ? 1 : 0.4)
        .accessibilityValue(canToggle ? (r.visible ?? true ? "shown" : "hidden") : "")
        .flowTarget(id, canToggle ? { toggle(r) } : nil)
    }

    /// 2.5.1 render_legend_color_arr_recommen: the filaments of each nozzle, the note, the tips and the links.
    private func groupingPanel(_ g: PreviewLegend.Grouping) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Divider()
            Text(g.title).font(.system(size: 12, weight: .semibold))
            HStack(alignment: .top, spacing: 12) {
                ForEach([g.left, g.right], id: \.title) { n in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(n.title).font(.system(size: 11, weight: .semibold)).foregroundStyle(Self.dim)
                        ForEach(Array(n.filaments.enumerated()), id: \.offset) { _, f in
                            HStack(spacing: 4) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 3).fill(Self.color(f.color)).frame(width: 18, height: 14)
                                    Text("\(f.id)").font(.system(size: 9, weight: .bold)).foregroundStyle(Self.contrast(f.color))
                                }
                                Text(f.type).font(.system(size: 11)).lineLimit(1)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Text(g.note).font(.system(size: 11)).foregroundStyle(Self.dim).fixedSize(horizontal: false, vertical: true)
            ForEach(g.tips, id: \.self) { Text($0).font(.system(size: 11)).fixedSize(horizontal: false, vertical: true) }
            HStack(spacing: 12) {
                ForEach(g.links.filter { $0.count > 1 }, id: \.self) { l in
                    Button(l[1]) { actions.groupingLink(l[0]) }.font(.system(size: 11)).padding(.vertical, 6).contentShape(Rectangle())
                        .flowTarget("legend-\(l[0])") { actions.groupingLink(l[0]) }
                }
            }
        }
        .accessibilityIdentifier("legend-grouping")
    }

    static func contrast(_ c: [Double]) -> Color {
        c.count >= 3 && (0.299 * c[0] + 0.587 * c[1] + 0.114 * c[2]) > 0.6 ? .black : .white
    }

    /// One legend line: a colour swatch (rows) or its space (headers), the name, then right-aligned columns.
    private func columns(_ first: String, _ rest: [String], swatch: Bool, color: [Double] = []) -> some View {
        HStack(spacing: 6) {
            if swatch { RoundedRectangle(cornerRadius: 3).fill(Self.color(color)).frame(width: 12, height: 12) } else { Color.clear.frame(width: 12, height: 1) }
            Text(first).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
            ForEach(Array(rest.enumerated()), id: \.offset) { _, c in
                Text(c).lineLimit(1).monospacedDigit().frame(width: rest.count > 2 ? 50 : 70, alignment: .trailing)
            }
        }
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private func compactLegend(oneLine: Bool) -> some View {
            Text("Line Type").font(.system(size: 13, weight: .semibold))
            if app.preview.loaded {
                // The core's line types and colours (preview.info roles), not a fixed list.
                ForEach(app.preview.roles) { role in
                    HStack(spacing: 6) {
                        RoundedRectangle(cornerRadius: 3).fill(Self.color(role.color)).frame(width: 14, height: 14)
                        Text(role.name).font(.system(size: 12)).lineLimit(1)
                    }
                    .opacity(role.visible ? 1 : 0.4)
                    .accessibilityIdentifier("legend-role-\(role.role)")
                }
                if let r = app.sliceResult {
                    if !oneLine { Divider() }
                    row("Estimated time", Theme.time(r.time))
                    if r.filamentM > 0 && !oneLine { row("Filament", String(format: "%.2f m / %.1f g", r.filamentM, r.weight)) }
                    if !oneLine { row("Layers", "\(app.preview.layers.count)") }
                }
            } else {
                Text("Slice the plate to see the toolpaths.").font(.system(size: 12)).foregroundStyle(.secondary)
            }
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k).foregroundStyle(Self.dim); Spacer(); Text(v).monospacedDigit() }.font(.system(size: 12))
    }

    /// Secondary text as a UIColor: `.secondary` draws nothing in a ScrollView over the glass (the tall legend scrolls).
    static let dim = Color(uiColor: .secondaryLabel)

    static func color(_ c: [Double]) -> Color {
        c.count >= 3 ? Color(red: c[0], green: c[1], blue: c[2]) : .gray
    }
}

/// The desktop's slicing notification (bottom right of the canvas): progress with Cancel, the
/// result, or the error. Also shows other jobs' progress (import, arrange, export).
struct SliceStatusView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var actions: WindowActions

    var body: some View {
        VStack(alignment: .trailing, spacing: 0) {
            if let p = app.progress {
                card {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(p.text).font(.system(size: 13, weight: .medium)).lineLimit(1)
                        ProgressView(value: Double(p.percent), total: 100).tint(Theme.accent)
                    }
                }
            }
            if let p = app.textureProgress {   // T64: the texture import's "Processing" dialog, with its Cancel
                card {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text(p.text).font(.system(size: 13, weight: .medium)).lineLimit(1)
                            Spacer()
                            Button("Cancel") { app.cancelTextureImport() }.font(.system(size: 13, weight: .semibold))
                                .flowTarget("texture-progress-cancel") { app.cancelTextureImport() }
                        }
                        ProgressView(value: Double(p.percent), total: 100).tint(Theme.accent)
                    }
                }
            }
            switch app.slice {
            case .running(let pct, let text):
                card {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Text("Slicing plate \(app.currentPlate + 1)").font(.system(size: 13, weight: .semibold))
                            Spacer()
                            // Enabled once the core's job has started (slice_started); a cancel before is lost.
                            Button("Cancel") { app.cancelSlice() }.font(.system(size: 13, weight: .semibold))
                                .disabled(!app.sliceJobStarted && !app.engine.isMock)
                                .accessibilityIdentifier("cancelSlice")
                        }
                        ProgressView(value: Double(pct), total: 100).tint(Theme.accent)
                        Text("\(text) · \(pct)%").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            case .done where win.tab == .prepare:
                card {
                    HStack(spacing: 10) {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Slicing complete").font(.system(size: 13, weight: .semibold))
                            if let r = app.sliceResult { Text("\(Theme.time(r.time)) · \(String(format: "%.1f g", r.weight))").font(.system(size: 12)).foregroundStyle(.secondary) }
                        }
                        Spacer()
                        Button("Preview") { win.tab = .preview }.font(.system(size: 13, weight: .semibold))
                    }
                }
            case .error(let t), .empty(let t):
                card {
                    HStack(alignment: .top, spacing: 10) {
                        Image(systemName: "xmark.octagon.fill").foregroundStyle(.red)
                        Text(t).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                    }
                }
            default: EmptyView()
            }
        }
        .frame(maxWidth: 340, alignment: .trailing)
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        c().padding(12).frame(width: 320, alignment: .leading)
            .noticeCard(14)
            .padding(.top, 8)   // from the card or notice above
    }
}

struct ToastStackView: View {
    @EnvironmentObject var app: AppModel

    var body: some View {
        VStack(spacing: 6) {
            ForEach(app.toasts) { t in
                HStack(spacing: 8) {
                    Image(systemName: t.isError ? "exclamationmark.triangle.fill" : "info.circle.fill")
                        .foregroundStyle(t.isError ? Color.red : Theme.accent)
                    Text(t.text).font(.system(size: 13)).lineLimit(3)
                }
                .padding(.horizontal, 14).padding(.vertical, 9)
                .canvasGlass(Capsule())
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.2), value: app.toasts)
        .accessibilityIdentifier("toasts")
    }
}

/// First run: the user picks the folder (normally in iCloud Drive) that holds OrcaSlicer for iPad's files.
struct OnboardingCardView: View {
    @EnvironmentObject var drive: DriveFolder
    @EnvironmentObject var actions: WindowActions
    @EnvironmentObject var win: WindowModel

    var body: some View {
        if drive.root == nil && win.tab == .prepare {
            VStack(spacing: 12) {
                Image(systemName: "icloud.and.arrow.down").font(.system(size: 34)).foregroundStyle(Theme.accent)
                Text("Choose a folder for OrcaSlicer").font(.headline)
                Text("Pick a folder in iCloud Drive. The app keeps Projects, Models and G-code in “OrcaSlicer for iPad” inside it, plus a live copy of all your presets, so your Mac sees them too.")
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                if let e = drive.lastError { Text(e).font(.caption).foregroundStyle(.red) }
                Button { actions.chooseFolder() } label: {
                    Text("Choose Folder…").font(.headline).padding(.horizontal, 18).frame(height: 40)
                }
                .buttonStyle(.glassProminent)
                .tint(Theme.accent)
            }
            .padding(24)
            .frame(width: 380)
            .canvasGlass(RoundedRectangle(cornerRadius: 22))
        }
    }
}

/// The tabs without the canvas: Home, Device, Project.
struct PlaceholderTabView: View {
    @EnvironmentObject var win: WindowModel

    var body: some View {
        switch win.tab {
        case .device: DeviceTabView()
        case .home: HomeTabView()
        case .project: ProjectTabView()
        case .plugin: PluginTabView()
        default: Color.clear
        }
    }
}

extension Comparable {
    func clamped(_ lo: Self, _ hi: Self) -> Self { min(max(self, lo), hi) }
}

/// The Home tab: recent projects from "OrcaSlicer for iPad/Projects", and New / Open (the desktop's
/// home page in short).
struct HomeTabView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var actions: WindowActions
    @EnvironmentObject var drive: DriveFolder
    @EnvironmentObject var density: DensityModel

    var body: some View {
        let d = density.current
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HomeAccountCard(cloud: app.cloud, d: d)
                HStack(spacing: 10) {
                    // T44: the page's own messages, so the core refuses both while it slices (GUI_App::request_open_project).
                    Button { actions.homeTile("homepage_newproject") } label: { Label("New Project", systemImage: "doc.badge.plus") }
                        .buttonStyle(.borderedProminent).tint(Theme.accent)
                        .flowTarget("home-new") { actions.homeTile("homepage_newproject") }
                    Button { actions.homeTile("homepage_openproject") } label: { Label("Open Project…", systemImage: "folder") }
                        .buttonStyle(.bordered)
                        .flowTarget("home-open") { actions.homeTile("homepage_openproject") }
                }
                // T21: 2.5.1 home page's "Recently opened" (index.html #RecentTitle) with "Clear all" while the list has cards.
                HStack {
                    Text("Recently opened").font(.system(size: d.font + 2, weight: .semibold))
                    Spacer()
                    if !app.recentItems.isEmpty {
                        let clear = { Task { _ = await app.homeMessage("homepage_delete_all_recentfile") } }
                        Button("Clear all") { _ = clear() }
                            .buttonStyle(.bordered).flowTarget("recent-clear-all") { _ = clear() }
                    }
                }
                if app.recentItems.isEmpty {
                    Text("Projects you save or open in \(drive.displayPath) appear here.")
                        .font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                }
                // A grid of plate thumbnails, as on the desktop's home page.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: d.isMac ? 150 : 170, maximum: 230), spacing: 14, alignment: .top)],
                          alignment: .leading, spacing: 14) {
                    // Keyed by path (FileHistory holds each path once): with offsets, removing a card moved the next
                    // one into its cell, and the cell that left could drop that card's flow target (the ebf2a39 hold).
                    let items = app.recentItems
                    ForEach(items.map { JSON.string($0, "path") }, id: \.self) { path in
                        if let item = items.first(where: { JSON.string($0, "path") == path }) {
                            RecentProjectCard(item: item, d: d)
                        }
                    }
                }
            }
            .padding(24)
            .frame(maxWidth: 720, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("homeTab")
        .task { await app.refreshRecent() }
    }
}

/// T21: one card of Home's recent grid (2.5.1 home.js ShowRecentFileList): the plate thumbnail (the cube icon when
/// the 3MF has none, as img/d.png), the "PUB" badge for a published project, its name, the date line (or "File is
/// missing"), "Show in folder" (disabled for a missing file) and the red remove button (homepage_delete_recentfile).
struct RecentProjectCard: View {
    let item: [String: Any]
    let d: Density
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var actions: WindowActions
    @State private var image: UIImage?

    /// Cards drawn last, by name: {time, image, published, reveal (enabled)}; read by the flow step.
    static var drawn: [String: [String: Any]] = [:]

    var body: some View {
        let path = JSON.string(item, "path"), name = JSON.string(item, "project_name"), time = JSON.string(item, "time")
        let exists = time.first?.isNumber ?? false   // home.js: isExist = !isNaN(sTime[0])
        let published = JSON.string(item, "published") == "1"
        let folder = exists ? app.recentFolder(path) : nil
        let dataURI = JSON.string(item, "image")
        let open = { actions.openRecentPath(path) }
        let remove = { Task { _ = await app.homeMessage("homepage_delete_recentfile", path: path) } }
        // T44: the core's homepage_explore_recentfile -> show_folder.
        let explore = { Task { if let f = await app.exploreRecent(path) { Self.reveal(f) } } }
        VStack(alignment: .leading, spacing: 6) {
            Button { open() } label: {
                VStack(alignment: .leading, spacing: 4) {
                    ZStack(alignment: .topLeading) {
                        RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.secondarySystemBackground))
                        if let image {
                            Image(uiImage: image).resizable().scaledToFit().padding(6).frame(maxWidth: .infinity, maxHeight: .infinity)
                                .accessibilityIdentifier("recent-thumbnail")
                        } else {
                            Image(systemName: "cube.transparent").font(.system(size: 30)).foregroundStyle(Theme.accent.opacity(0.7))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    }
                    .aspectRatio(1, contentMode: .fit)
                    HStack(spacing: 4) {
                        if published {
                            Text("PUB").font(.system(size: d.smallFont - 1, weight: .bold)).foregroundStyle(.white)
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Theme.accent, in: RoundedRectangle(cornerRadius: 3))
                        }
                        Text(name).font(.system(size: d.font)).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    Text(time).font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.pointer)
            .tip(path)   // home.js FileTip: the path as the card's tooltip
            .flowTarget("recent-\(name)") { open() }
            HStack(spacing: 6) {
                Button("Show in folder") { _ = explore() }
                    .font(.system(size: d.smallFont)).buttonStyle(.bordered).disabled(folder == nil)
                    .accessibilityIdentifier("recent-reveal-\(name)")
                    .flowTarget("recent-reveal-\(name)") { if folder != nil { _ = explore() } }
                Spacer(minLength: 0)
                Button(role: .destructive) { _ = remove() } label: { Image(systemName: "trash").accessibilityLabel("Remove") }
                    .buttonStyle(.bordered).tint(.red)
                    .flowTarget("recent-remove-\(name)") { _ = remove() }
            }
        }
        .onAppear { Self.drawn[name] = ["time": time, "published": published, "reveal": folder != nil, "image": image != nil] }
        .task(id: path + "|" + time) {
            image = Self.decode(dataURI)
            Self.drawn[name] = ["time": time, "published": published, "reveal": folder != nil, "image": image != nil]
        }
    }

    /// The `data:image/png;base64,…` thumbnail the core sends (FileHistory::GetThumbnailUrl).
    static func decode(_ uri: String) -> UIImage? {
        guard let comma = uri.firstIndex(of: ","), uri.hasPrefix("data:image") else { return nil }
        return Data(base64Encoded: String(uri[uri.index(after: comma)...])).flatMap { UIImage(data: $0) }
    }

    /// The Files app at the folder (the iPad's desktop_open_any_folder). The flow sets `revealHook` to read the folder
    /// instead of leaving the app.
    static var revealHook: ((URL) -> Void)?
    static func reveal(_ folder: URL) {
        if let revealHook { return revealHook(folder) }
        var c = URLComponents(); c.scheme = "shareddocuments"; c.path = folder.path
        if let url = c.url { UIApplication.shared.open(url) }
    }
}


/// The desktop's validate notifications (NotificationManager, Plater::priv::process_validation_warning): the red
/// error and the yellow warnings for the current plate, stacked at the canvas's bottom right. An error reads
/// "Error:" and its text; when it names an object or a setting, the desktop's "Jump to [name] (opt_key)" link under it
/// selects that object (the clashing instance for a by-object collision, r6-core 3dab316) and opens the setting. A
/// warning reads "WARNING:" and its text, with the same link when it names one (2.5.1 process_validation_warning).
struct ValidationNoticesView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var actions: WindowActions
    @ObservedObject private var texture = ToolState.texture

    var body: some View {
        VStack(alignment: .trailing, spacing: 6) {
            PluginNoticesView(plugins: app.plugins)   // T78
            if win.tab == .prepare {
                // T26: Plater::show_object_info (BBLObjectInfo, the 3D view only): several items as their count alone; one
                // object or part with its mesh errors under it, the warning look and " (Repair)" with non-manifold edges.
                // T64: the UV editor's pane stands in the same corner, so the card waits until it closes.
                if let info = app.objectInfo, !app.assembleView, !(texture.s["uv"] is [String: Any]) {
                    objectInfoNotice(info)
                }
                // T29 (d): SharedProfilesNotification after a sidebar printer pick.
                if let n = app.sharedProfiles { sharedProfilesNotice(n) }
                // T26: GLCanvas3D's ObjectClashed error (push_plater_error_notification) while an object lies over the plate's edge.
                if !app.outsideWarning.isEmpty {
                    notice("Error:\n" + app.outsideWarning, error: true, link: "", linkID: "outside-warning-link") {}
                        .flowTarget("outside-warning")
                }
                if !app.validationError.isEmpty {
                    notice("Error:\n" + app.validationError, error: true, link: app.validationLink, linkID: "validation-link") {
                        actions.jumpToValidation()
                    }
                }
                ForEach(Array(app.validationWarnings.enumerated()), id: \.offset) { i, w in
                    notice((w.error ? "Error:\n" : "WARNING:\n") + w.text, error: w.error, link: app.jumpLink(w),
                           linkID: "validation-warning-link-\(i)") { actions.jumpToWarning(w) }
                }
            }
            // T73: what the toolpaths raise (GCodeViewer's checks, GLCanvas3D::_set_warning_notification: the Preview only)
            if win.tab == .preview, app.plateSliced {
                ForEach(Array(app.sliceNotices.enumerated()), id: \.offset) { i, w in
                    notice((w.error ? "Error:\n" : "WARNING:\n") + w.text, error: w.error, link: app.jumpLink(w),
                           linkID: "slice-notice-link-\(i)") { actions.jumpToWarning(w) }
                        .flowTarget("slice-notice-\(i)")
                }
            }
        }
        .frame(maxWidth: 380, alignment: .trailing)
        .animation(.easeOut(duration: 0.2), value: app.validationError)
        .animation(.easeOut(duration: 0.2), value: app.outsideWarning)
        .animation(.easeOut(duration: 0.2), value: app.sharedProfiles)
        .accessibilityIdentifier("validation-notices")
    }

    /// T26: the selection info notification (PrintInfoNotificationLevel; use_warn_color with non-manifold edges): its
    /// text, the mesh errors in the error colour (2.5.1's <Error> span), " (Repair)" running Fix Model.
    private func objectInfoNotice(_ info: AppModel.ObjectInfo) -> some View {
        let text = info.text.trimmingCharacters(in: .newlines)
        let errors = info.multi ? "" : info.errors.trimmingCharacters(in: .newlines)
        let repair = { [actions] in actions.runMenu("fix") }
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: info.warning ? "exclamationmark.triangle.fill" : "info.circle.fill")
                .foregroundStyle(info.warning ? Color.orange : Color(uiColor: .secondaryLabel))
            VStack(alignment: .leading, spacing: 4) {
                Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("object-info-text")
                if !errors.isEmpty {
                    Text(errors).font(.system(size: 13)).foregroundStyle(Color(uiColor: .systemRed)).fixedSize(horizontal: false, vertical: true)
                }
                if info.warning {
                    Text("(Repair)").font(.system(size: 13)).underline().foregroundStyle(Color.accentColor)
                        .flowTarget("object-info-repair", repair)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(uiColor: info.warning ? UIColor.systemOrange.withAlphaComponent(0.18) : .clear)))
        .noticeCard()
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture { if info.warning { repair() } }
        .flowTarget("object-info")
    }

    /// T29 (d): 2.5.1 SharedProfilesNotification (NotificationManager.cpp 2334-2489): its text, "Browse shared profiles"
    /// (opens the OrcaCloud explore page for the printer), "Don't show again" (Preferences off, closes) and a close box.
    private func sharedProfilesNotice(_ n: AppModel.SharedProfilesNotice) -> some View {
        let browse = { if let u = URL(string: n.url), !n.url.isEmpty { UIApplication.shared.open(u) } }
        let dontShow = { [app] in app.sharedProfilesDontShow() }
        let close = { [app] in app.sharedProfiles = nil }
        return HStack(alignment: .top, spacing: 8) {
            Image(systemName: "info.circle.fill").foregroundStyle(Color(uiColor: .secondaryLabel))
            VStack(alignment: .leading, spacing: 4) {
                Text(n.text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("shared-profiles-text")
                Text(n.hypertext).font(.system(size: 13)).underline().foregroundStyle(Color.accentColor)
                    .onTapGesture(perform: browse).flowTarget("shared-profiles-browse", browse)
                Text(n.dontShow).font(.system(size: 13)).underline().foregroundStyle(Color.accentColor)
                    .onTapGesture(perform: dontShow).flowTarget("shared-profiles-dont-show", dontShow)
            }
            Button(action: close) { Image(systemName: "xmark").font(.system(size: 11, weight: .semibold)) }
                .buttonStyle(.pointer).foregroundStyle(.secondary).flowTarget("shared-profiles-close", close)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .noticeCard()
        .flowTarget("shared-profiles")
    }

    /// A notice; a tap on it runs `jump` when it shows a link (the desktop's hyperlink callback).
    private func notice(_ text: String, error: Bool, link: String, linkID: String, jump: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(error ? Color.red : Color.orange)
            VStack(alignment: .leading, spacing: 4) {
                Text(text).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                if !link.isEmpty {
                    Text(link).font(.system(size: 13)).underline().foregroundStyle(Color.accentColor)
                        .flowTarget(linkID, jump)
                }
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .noticeCard()
        .contentShape(RoundedRectangle(cornerRadius: 12))
        .onTapGesture { if !link.isEmpty { jump() } }
    }
}

/// One line of the G-code window (preview.gcode_lines).
struct GcodeLine: Equatable, Identifiable {
    let id: Int
    let command, parameters, comment: String
    let current: Bool
}

/// Preview's G-code window (GCodeViewer::SequentialView::GCodeWindow::render): the G-code around the current
/// move, as many lines as fit the height, the current line framed. It sits under the legend, right-aligned with it
/// left of the layer slider (2.5.1 render_overlay: GCodeWindow::render(legend_height + 2, …, canvas width − the
/// slider's margin) at top + 6, as wide as its lines). View > Show G-code Window or
/// C in Preview (show_gcode_window). The desktop's colours: line numbers orange, the command yellow,
/// parameters white, the comment grey, on ImGui's 80 % dark window with 8 pt corners.
struct GcodeWindowView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var previews: PreviewStore   // publishes the slider steps behind app.preview
    @EnvironmentObject var win: WindowModel
    @State private var lines: [GcodeLine] = []
    @State private var height: CGFloat = 0

    static let font = UIFont.systemFont(ofSize: 13), digits = UIFont.monospacedDigitSystemFont(ofSize: 13, weight: .regular)
    static let padding: CGFloat = 8, spacing: CGFloat = 4   // ImGui's WindowPadding and ItemSpacing.y
    private static let numberColor = Color(red: 0.923, green: 0.504, blue: 0.264)   // COL_ORANGE_LIGHT (ColorRGBA::ORANGE)
    private static let frameColor = Color(red: 0.757, green: 0.404, blue: 0.216)    // COL_ORANGE_DARK
    private static let commandColor = Color(red: 0.8, green: 0.8, blue: 0)
    private static let commentColor = Color(white: 0.7)

    private var shown: Bool { win.tab == .preview && app.preview.loaded && JSON.bool(app.viewOptions, "show_gcode_window") }
    /// GCodeWindow::render's lines_count: (height − 2 padding + spacing) / (text height + spacing).
    static func lineCount(_ h: CGFloat) -> Int { max(0, Int((h - 2 * padding + spacing) / (font.lineHeight + spacing))) }

    private struct Key: Equatable { let shown: Bool; let count: Int; let preview: PreviewInfo }

    var body: some View {
        content
            .frame(maxHeight: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .task(id: Key(shown: shown, count: Self.lineCount(height), preview: app.preview)) {
                guard shown else { lines = []; return }
                try? await Task.sleep(for: .milliseconds(80))   // a preview.set reaches the viewer with the next frame
                guard !Task.isCancelled else { return }
                lines = await app.gcodeLines(count: Self.lineCount(height))
            }
    }

    @ViewBuilder private var content: some View {
        if shown, !lines.isEmpty {
            let idWidth = (String(lines.map(\.id).max() ?? 0) as NSString).size(withAttributes: [.font: Self.digits]).width.rounded(.up)
            VStack(alignment: .leading, spacing: Self.spacing) {
                ForEach(lines) { row($0, idWidth) }
            }
            .padding(Self.padding)
            .frame(maxHeight: .infinity)   // the text block centred in the window's height, as the desktop pushes it down
            .background(RoundedRectangle(cornerRadius: 8).fill(Color(white: 0.1).opacity(0.8)))
            .accessibilityElement(children: .combine)
            .flowTarget("gcodeWindow")
        }
    }

    private func row(_ l: GcodeLine, _ idWidth: CGFloat) -> some View {
        var command = AttributedString(l.command), parameters = AttributedString(l.parameters), comment = AttributedString(l.comment)
        command.foregroundColor = Self.commandColor
        parameters.foregroundColor = .white
        comment.foregroundColor = Self.commentColor
        return HStack(spacing: 8) {   // ImGui::SameLine after the number; the rest joins with no gap
            Text(verbatim: String(l.id)).font(Font(Self.digits)).foregroundStyle(Self.numberColor).frame(width: idWidth, alignment: .trailing)
            Text(command + parameters + comment).lineLimit(1).truncationMode(.tail)
        }
        .font(Font(Self.font))
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay {
            if l.current { Rectangle().stroke(Self.frameColor, lineWidth: 1).padding(.horizontal, -4).padding(.vertical, -2) }
        }
    }
}

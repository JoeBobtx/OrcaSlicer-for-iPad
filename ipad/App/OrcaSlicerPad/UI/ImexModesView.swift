import SwiftUI

/// Printer ▸ Multimaterial ▸ IDEX/IQEX Configuration ▸ Modes: 2.5.1's IMEXModesCtrl. The core keeps the rows and their
/// rules (`imex.state`, `imex.edit`: a tile's next role, name suggestions, what a removed mode does to the plates); this
/// draws them: Add Mode with the "?" overview, the colour legend, and per mode its name, tool tiles and G-code.
struct ImexModesView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var store: SettingsStore
    @EnvironmentObject var density: DensityModel
    @State private var state: [String: Any] = [:]
    @State private var tip: String?
    @State private var editing: Int?
    @State private var working = false

    private var strings: [String: Any] { JSON.dict(state, "strings") }
    private var rows: [[String: Any]] { JSON.array(state, "rows") }
    private var cols: Int { max(1, JSON.int(state, "cols", 2)) }
    private static let nameWidth: CGFloat = 130, tile: CGFloat = 30

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Button { edit(["what": "add"]) } label: {
                    Text(text("add")).font(.system(size: d.font, weight: .medium)).frame(width: Self.nameWidth, height: d.row - 6)
                        .foregroundStyle(.white).background(Theme.accent, in: RoundedRectangle(cornerRadius: 6))
                }
                .buttonStyle(.pointer).flowTarget("imex-add") { edit(["what": "add"]) }
                Button { tip = tip == text("help") ? nil : text("help") } label: { Image(systemName: "questionmark.circle") }
                    .buttonStyle(.pointer).foregroundStyle(.secondary).tip(text("help")).accessibilityLabel("About the modes")
                    .flowTarget("imex-help")
            }
            HStack(spacing: 14) {
                ForEach(Array(JSON.array(state, "legend").enumerated()), id: \.offset) { _, l in
                    let hint = JSON.string(l, "hint")
                    Button { tip = tip == hint ? nil : hint } label: {
                        HStack(spacing: 4) {
                            RoundedRectangle(cornerRadius: 2).fill(Self.color(JSON.string(l, "color"))).frame(width: d.smallFont, height: d.smallFont)
                            Text(JSON.string(l, "label")).font(.system(size: d.smallFont))
                        }
                    }
                    .buttonStyle(.pointer).tip(hint)
                }
            }
            if let tip {   // the desktop's hover tooltips, by touch
                Text(tip).font(.system(size: d.smallFont)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    .flowFrame("imex-tip")
            }
            HStack(spacing: 8) {
                header("mode", d).frame(width: Self.nameWidth, alignment: .leading)
                header("tools", d).frame(width: gridWidth, alignment: .leading)
                header("gcode", d)
            }
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in row(i, r, d) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .flowFrame("imex-modes")
        .task { await load() }
        .onReceive(store.configChanged) { if !working { Task { await load() } } }   // another option (tools per gantry) or a reset
        .sheet(item: Binding(get: { editing.map { Row(id: $0) } }, set: { editing = $0?.id })) { r in
            GCodeEditSheet(key: "imex_mode_gcode", fallbackTitle: text("gcode"), text: r.id < rows.count ? JSON.string(rows[r.id], "gcode") : "") { new in
                edit(["what": "gcode", "row": r.id, "value": new])
            }
        }
    }

    private struct Row: Identifiable { let id: Int }
    private var gridWidth: CGFloat { max(CGFloat(cols) * (Self.tile + 2) - 2, 40) }
    private func text(_ key: String) -> String { JSON.string(strings, key) }

    private func header(_ key: String, _ d: Density) -> some View {
        Button { tip = tip == text(key + "_tip") ? nil : text(key + "_tip") } label: {
            Text(text(key)).font(.system(size: d.smallFont, weight: .semibold)).foregroundStyle(.secondary)
        }
        .buttonStyle(.pointer).tip(text(key + "_tip"))
    }

    private func row(_ i: Int, _ r: [String: Any], _ d: Density) -> some View {
        let primary = JSON.bool(r, "primary"), reset = JSON.string(r, "reset")
        return HStack(alignment: .top, spacing: 8) {
            VStack(alignment: .leading, spacing: 4) {
                if primary {
                    Text(JSON.string(r, "name")).font(.system(size: d.font)).frame(height: d.row)
                } else {
                    HStack(spacing: 2) {
                        ModeText(value: JSON.string(r, "name"), hint: text("name_hint"), font: d.font) { name(i, $0) }
                            .frame(height: d.row).flowFrame("imex-name-\(i)")
                        Menu {
                            ForEach(r["suggestions"] as? [String] ?? [], id: \.self) { s in Button(s) { name(i, s) } }
                        } label: { Image(systemName: "chevron.down").frame(width: 22, height: d.row) }
                    }
                    Button { edit(["what": "remove", "row": i]) } label: { Image(systemName: "trash").frame(width: 28, height: 28) }
                        .buttonStyle(.pointer).foregroundStyle(.secondary).tip(text("remove_tip")).accessibilityLabel(text("remove_tip"))
                        .flowTarget("imex-remove-\(i)") { edit(["what": "remove", "row": i]) }
                }
            }
            .frame(width: Self.nameWidth, alignment: .leading)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(Self.tile), spacing: 2), count: cols), alignment: .leading, spacing: 2) {
                ForEach(Array(JSON.array(r, "tiles").enumerated()), id: \.offset) { t, tile in
                    let on = JSON.bool(tile, "enabled")
                    Button { edit(["what": "tile", "row": i, "tile": t]) } label: {
                        Text(JSON.string(tile, "label")).font(.system(size: 11, weight: .semibold))
                            .frame(width: Self.tile, height: Self.tile)
                            .foregroundStyle(Self.color(JSON.string(tile, "fg")))
                            .background(Self.color(JSON.string(tile, "bg")), in: RoundedRectangle(cornerRadius: 3))
                    }
                    .buttonStyle(.pointer).disabled(!on)
                    .flowTarget("imex-tile-\(i)-\(t)") { if on { edit(["what": "tile", "row": i, "tile": t]) } }
                }
            }
            .frame(width: gridWidth)
            ModeText(value: JSON.string(r, "gcode"), hint: "", font: d.smallFont, mono: true) { edit(["what": "gcode", "row": i, "value": $0]) }
                .frame(minHeight: 64).flowFrame("imex-gcode-\(i)")
            VStack(spacing: 4) {
                Button { editing = i } label: { Image(systemName: "square.and.pencil").frame(width: 28, height: 28) }
                    .buttonStyle(.pointer).tip(text("edit_tip")).accessibilityLabel(text("edit_tip"))
                    .flowTarget("imex-edit-\(i)") { editing = i }
                if reset == "undo" {   // the desktop's "dot" (nothing to take back) needs no button here
                    Button { edit(["what": "reset", "row": i]) } label: { Image(systemName: "arrow.uturn.backward").frame(width: 28, height: 28) }
                        .buttonStyle(.pointer).foregroundStyle(.orange).tip(text("reset_tip")).accessibilityLabel(text("reset_tip"))
                        .flowTarget("imex-reset-\(i)") { edit(["what": "reset", "row": i]) }
                }
            }
        }
    }

    private func name(_ i: Int, _ value: String) {
        Task {
            await send(["what": "name", "row": i, "value": value])
            await send(["what": "name_commit", "row": i])   // the focus leaving the field: an empty or taken name is put right
        }
    }

    private func edit(_ args: [String: Any]) { Task { await send(args) } }

    private func send(_ args: [String: Any]) async {
        working = true
        defer { working = false }
        guard let r = await app.run(Cmd.imexEdit, args) else { return }
        state = r
        store.take(.printer, r["config"] as? [String: Any])
    }

    private func load() async {
        if let r = try? await app.engine.call(Cmd.imexState), r["rows"] != nil { state = r }
    }

    private static func color(_ hex: String) -> Color {
        let v = UInt32(hex.dropFirst().prefix(6), radix: 16) ?? 0x5A5A5A
        return Color(red: Double(v >> 16 & 255) / 255, green: Double(v >> 8 & 255) / 255, blue: Double(v & 255) / 255)
    }
}

/// A mode's name or G-code: sent when the editing ends.
private struct ModeText: View {
    let value: String
    let hint: String
    let font: CGFloat
    var mono = false
    let commit: (String) -> Void
    @State private var text = ""
    @FocusState private var focused: Bool

    var body: some View {
        TextField(hint, text: $text, axis: mono ? .vertical : .horizontal)
            .lineLimit(mono ? 2...8 : 1...1)
            .font(.system(size: font, design: mono ? .monospaced : .default))
            .autocorrectionDisabled().textInputAutocapitalization(.never)
            .padding(6).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: mono ? .topLeading : .leading)
            .overlay { RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4)) }
            .focused($focused)
            .onAppear { text = value }
            .onChange(of: value) { _, v in if !focused { text = v } }
            .onChange(of: focused) { _, on in if !on, text != value { commit(text) } }
            .onSubmit { if text != value { commit(text) } }
    }
}

/// A switch line over an app setting instead of a preset option (2.5.1's "Pre-slice warnings": on unless "false").
struct AppConfigToggle: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var store: SettingsStore
    @EnvironmentObject var density: DensityModel
    @Environment(\.openURL) private var openURL
    let key: String
    let wiki: String?
    @State private var on = true
    @State private var tip = false

    var body: some View {
        let d = density.current, o = store.option(key)
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text(o?.label ?? key).font(.system(size: d.font))
                    .onTapGesture { if let wiki { FieldRow.openWiki(wiki, openURL) } }
                Button { tip.toggle() } label: { Image(systemName: "info.circle").font(.system(size: d.smallFont - 1)) }
                    .buttonStyle(.pointer).foregroundStyle(.secondary).accessibilityLabel("About \(o?.label ?? key)")
                Spacer(minLength: 8)
                Toggle("", isOn: Binding(get: { on }, set: { set($0) })).labelsHidden().tint(Theme.accent)
                    .flowTarget("appconfig-\(key)") { set(!on) }
            }
            .frame(minHeight: d.row)
            if tip { Text(o?.tooltip ?? "").font(.system(size: d.smallFont)).foregroundStyle(.secondary) }
        }
        .task { on = JSON.string((try? await app.engine.call(Cmd.appGet, ["key": key])) ?? [:], "result") != "false" }
    }

    private func set(_ v: Bool) {
        on = v
        app.act(Cmd.appSet, ["key": key, "value": v ? "true" : "false"])
    }
}

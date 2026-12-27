import SwiftUI
import UIKit

// Round 6 T13: the Text tool, OrcaSlicer 2.5.1 GLGizmoEmboss::draw_window (the desktop draws it in ImGui), laid out
// after the Android client's prepare/TextPanel.kt (LucasCoraca/orcaslicer-android, AGPL-3.0). The core's TextGizmo
// (text.open / state / set / style / fonts) keeps the edited volume, the style list and the font; the 3D view's
// drags go to the core too: the rotation ring's grabber turns the text, a drag on the text slides it over the surface.

extension ToolState {
    static let text = ToolState()
}

/// What the panel keeps between replies: the text being typed, the font list and its search, the Advanced fold.
/// The flow sets these as the controls' bindings do.
@MainActor final class TextPanelModel: ObservableObject {
    static let shared = TextPanelModel()
    @Published var text = ""
    @Published var fontsOpen = false
    @Published var fontSearch = ""
    @Published var fonts: [String] = []
    @Published var advanced = false
    /// The core's edit session the text field shows (a new volume, or the same one read again, starts a new one).
    var session = -1
    /// The text volume being edited ([obj, vol]), to tell a selection of another text from the same one.
    var edited: [Int]?

    var filteredFonts: [String] {
        let q = fontSearch.trimmingCharacters(in: .whitespaces)
        return q.isEmpty ? fonts : fonts.filter { $0.localizedCaseInsensitiveContains(q) }
    }
}

/// GLGizmoEmboss::draw_window: the text, the style list with rename / save / save as / remove, the font with italic
/// and bold, Height and Depth, Advanced (use surface, per glyph, alignment, char / line gap, boldness, skew, from
/// surface, rotation with keep up, collection, face the camera), the operation (join / cut / modifier, unless the
/// text is the object's only part), then "?" (the shortcuts), Reset and Done.
struct TextPanelView: View {
    /// The core's name for the tool (gizmo.set).
    static let gizmo = "Text shape"

    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject private var tool = ToolState.text
    @ObservedObject private var model = TextPanelModel.shared
    @State private var help = false
    @State private var wasActive = false
    /// A question the panel asks: "save_as" / "rename" (a name), "remove", or "select:<index>" (discard changes).
    @State private var ask: String?
    @State private var askName = ""

    private var s: [String: Any] { tool.s }
    private var active: Bool { JSON.bool(s, "active") }
    private func label(_ k: String, _ fallback: String) -> String {
        let v = JSON.string((s["labels"] as? [String: Any]) ?? [:], k)
        return v.isEmpty ? fallback : v
    }
    private var units: String { JSON.string(s, "units", "mm") }

    // MARK: Commands

    private func set(_ values: [String: Any]) { tool.set(app, "text.set", values) }
    private func style(_ what: String, _ extra: [String: Any] = [:]) {
        var a = extra
        a["what"] = what
        tool.set(app, "text.style", a)
    }

    /// The selection as the one text volume it holds ([obj, vol]), as GLGizmoEmboss::set_volume_by_selection finds it:
    /// a text part, or a whole object whose only part is a text. Nil for anything else.
    static func textSelection(_ app: AppModel) -> [Int]? {
        var vols: [[Int]] = []
        for it in app.selectionItems where it.count == 3 {
            guard let o = app.objects.first(where: { $0.id == it[0] }) else { continue }
            for p in o.parts where it[2] < 0 || it[2] == p.id { vols.append([o.id, p.id]) }
        }
        guard vols.count == 1, let v = vols.first,
              app.objects.first(where: { $0.id == v[0] })?.parts.first(where: { $0.id == v[1] })?.text == true else { return nil }
        return v
    }

    /// set_volume_by_selection: the core reads the selected text volume again (after undo / redo it is a restored copy,
    /// and the tool's own copy of its text and style is stale), then the panel reads the state.
    private func reopen() async {
        if Self.textSelection(app) != nil { _ = await app.run("text.open") }
        await tool.load(app, "text.state")
        if JSON.bool(tool.s, "active") { model.edited = Self.textSelection(app) }
    }

    /// The edited volume is gone or no longer selected: read it again if the selection is one text, else close the
    /// tool (GLGizmoEmboss::on_render_input_window closes when its volume is gone; data_changed when none is selected).
    private func followSelection() {
        guard wasActive, win.gizmo == Self.gizmo else { return }
        if let t = Self.textSelection(app) {
            if t != model.edited || !active { Task { await reopen(); if !JSON.bool(tool.s, "active") { win.gizmo = nil } } }
        } else {
            win.gizmo = nil
        }
    }

    // MARK: Layout

    var body: some View {
        let d = density.current
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                ToolPanelTitle(title: "Emboss")
                Spacer()
                let flip = { help.toggle() }
                Button(action: flip) { Image(systemName: "questionmark.circle") }.buttonStyle(.pointer).flowTarget("text-help", flip)
            }
            if help { shortcuts(d) }
            if active {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        if model.fontsOpen { fontList(d) } else { controls(d) }
                    }
                    .padding(.trailing, 4)
                }
                .frame(maxHeight: d.isMac ? 460 : 540)
                Divider()
            } else if !s.isEmpty {
                Text("Select a text, or an object to add one to.").font(.system(size: d.smallFont)).foregroundStyle(texDim)
            }
            footer(d)
        }
        .flowTarget("text-panel")
        .onAppear { tool.s = [:]; model.fontsOpen = false; model.edited = nil; model.session = -1 }
        .task(id: app.gizmoRevision) { await tool.load(app, "text.state") }
        .onReceive(tool.$s) { st in
            // A new edit session (another volume, or the same one read again): the field shows its text.
            let session = JSON.int(st, "session", -1)
            if JSON.bool(st, "active"), session != model.session {
                model.session = session
                model.text = JSON.string(st, "text")
            }
        }
        .onChange(of: active) { _, on in
            if on { wasActive = true; model.edited = Self.textSelection(app) } else { followSelection() }
        }
        .onChange(of: app.selectionItems) { _, _ in followSelection() }
        .onChange(of: app.undoRevision) { _, _ in
            guard wasActive else { return }
            Task { await reopen(); if !JSON.bool(tool.s, "active") { followSelection() } }
        }
        // draw_text_input: the text goes to the core a moment after typing stops (each change re-embosses the volume).
        .task(id: model.text) {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, active, model.text != JSON.string(tool.s, "text") else { return }
            set(["text": model.text])
        }
        .alert(ask == "rename" ? label("rename", "Rename") : label("save_as", "Save as"),
               isPresented: Binding(get: { ask == "rename" || ask == "save_as" }, set: { if !$0 { ask = nil } })) {
            TextField("New name of style", text: $askName)
            Button("OK") { if let what = ask, !askName.trimmingCharacters(in: .whitespaces).isEmpty { style(what, ["name": askName]) }; ask = nil }
            Button("Cancel", role: .cancel) { ask = nil }
        }
    }

    @ViewBuilder private func shortcuts(_ d: Density) -> some View {
        Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 2) {
            GridRow { Text("Drag").foregroundStyle(texDim); Text("Position on surface") }
            GridRow { Text("Drag the ring's grabber").foregroundStyle(texDim); Text("Rotate") }
        }
        .font(.system(size: d.smallFont))
    }

    /// A row's caption, as the desktop's labels before input_offset.
    private func caption(_ text: String, _ d: Density, enabled: Bool = true) -> some View {
        Text(text).font(.system(size: d.smallFont)).foregroundStyle(enabled ? Color.primary : texDim)
            .frame(width: 104, alignment: .leading)
    }

    /// One of the desktop's image buttons (style, bold / italic, alignment, keep up), with its pressed look.
    private func iconButton(_ icon: String, on: Bool = false, enabled: Bool = true, help: String, id: String,
                            _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(icon).resizable().renderingMode(.original).scaledToFit().frame(width: 18, height: 18)
                .padding(5)
                .background(on ? Color.accentColor.opacity(0.22) : Color.clear, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(on ? Color.accentColor : Color(uiColor: .separator), lineWidth: 1))
                .opacity(enabled ? 1 : 0.35)
        }
        .buttonStyle(.pointer).disabled(!enabled).tip(help).accessibilityLabel(help).fingerRoom(w: 6)
        .flowTarget(id, enabled ? action : nil)
    }

    /// The text field in the style's look (the face when the device has it, bold / italic).
    private var inputFont: Font {
        let face = JSON.string(s, "face"), size: CGFloat = 16
        var f: Font = UIFont(name: face, size: size).map { Font($0 as CTFont) } ?? .system(size: size)
        if JSON.bool(s, "bold") { f = f.bold() }
        if JSON.bool(s, "italic") { f = f.italic() }
        return f
    }

    @ViewBuilder private func controls(_ d: Density) -> some View {
        let small = Font.system(size: d.smallFont)
        let unknown = JSON.bool(s, "unknown_font")   // a .3mf's font this device lacks: only the font can change
        // draw_text_input
        TextEditor(text: $model.text)
            .font(inputFont)
            .frame(minHeight: 56, maxHeight: 110)
            .scrollContentBackground(.hidden)
            .padding(4)
            .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(uiColor: .separator), lineWidth: 1))
            .disabled(unknown)
            .flowTarget("text-input")
        ForEach(Array(((s["warnings"] as? [String]) ?? []).enumerated()), id: \.offset) { _, w in
            Text(w).font(small).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
        }
        let err = JSON.string(s, "error")
        if !err.isEmpty { Text(err).font(small).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true) }
        styleRow(d)
        fontRow(d)
        // draw_height / draw_depth
        HStack(spacing: 8) {
            caption(label("height", "Height"), d)
            NumberField(value: JSON.double(s, "height")) { set(["height": $0]) }.frame(width: 90).flowTarget("text-height")
            Text(units).font(small).foregroundStyle(texDim)
        }
        .disabled(unknown)
        HStack(spacing: 8) {
            caption(label("depth", "Depth"), d)
            NumberField(value: JSON.double(s, "depth")) { set(["depth": $0]) }.frame(width: 90).flowTarget("text-depth")
            Text(units).font(small).foregroundStyle(texDim)
        }
        .disabled(unknown)
        // the Advanced tree node
        let fold = { model.advanced.toggle() }
        Button(action: fold) {
            HStack(spacing: 4) {
                Image(systemName: model.advanced ? "chevron.down" : "chevron.right").font(.system(size: 11, weight: .semibold))
                Text(label("advanced", "Advanced")).font(.system(size: d.font, weight: .semibold))
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.pointer).disabled(unknown).flowTarget("text-advanced", fold).fingerRoom(h: 10)
        if model.advanced && !unknown { advanced(d) }
        // draw_model_type: not for a text that is the object's only part
        if JSON.bool(s, "show_type") {
            Divider()
            HStack(spacing: 12) {
                caption(label("operation", "Operation"), d)
                let type = JSON.string(s, "type")
                ForEach([("part", "join", "Join"), ("negative", "cut", "Cut"), ("modifier", "modifier", "Modifier")], id: \.0) { key, l, fb in
                    ToolRadio(label: label(l, fb), on: type == key, id: "text-type-\(key)") { if type != key { set(["type": key]) } }
                }
            }
            .disabled(unknown)
        }
    }

    /// draw_style_list: the style combo ("(*)" when modified) and the rename / save / save as / remove buttons.
    @ViewBuilder private func styleRow(_ d: Density) -> some View {
        let styles = (s["styles"] as? [String]) ?? []
        let index = JSON.int(s, "style_index", -1), modified = JSON.bool(s, "modified")
        let name = JSON.string(s, "style_name")
        HStack(spacing: 6) {
            caption(label("style", "Style"), d, enabled: index >= 0)
            Menu {
                ForEach(Array(styles.enumerated()), id: \.offset) { i, n in
                    Button { pickStyle(i) } label: { if i == index { Label(n, systemImage: "checkmark") } else { Text(n) } }
                }
            } label: {
                HStack {
                    Text(name + (modified && index >= 0 ? " (*)" : "")).lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.up.chevron.down").font(.system(size: 10))
                }
                .font(.system(size: d.smallFont))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 5))
            }
            .flowTarget("text-style")
            let rename = { askName = name; ask = "rename" }
            iconButton("edit_button", enabled: index >= 0, help: index >= 0 ? "Rename current style." : "Can't rename temporary style.",
                       id: "text-style-rename", rename)
            let save = { style("save") }
            iconButton("save", enabled: modified, help: modified ? "Save \(name) style" : "No changes to save.", id: "text-style-save", save)
            let saveAs = { askName = name; ask = "save_as" }
            iconButton("add_copies", help: "Save as new style.", id: "text-style-save-as", saveAs)
            let remove = { ask = "remove" }
            iconButton("delete", enabled: index >= 0 && styles.count > 1,
                       help: styles.count > 1 ? "Delete \"\(name)\" style." : "Can't delete \"\(name)\". It is last style.",
                       id: "text-style-remove", remove)
        }
    }

    /// A style from the list; a modified style asks first, as the desktop does.
    func pickStyle(_ i: Int) {
        guard i != JSON.int(s, "style_index", -1) else { return }
        if JSON.bool(s, "modified") && JSON.int(s, "style_index", -1) >= 0 { ask = "select:\(i)" } else { style("select", ["index": i]) }
    }

    /// draw_font_list_line: the font (opens the list), italic and bold.
    @ViewBuilder private func fontRow(_ d: Density) -> some View {
        let open = { model.fontsOpen = true }
        HStack(spacing: 6) {
            caption(label("font", "Font"), d)
            Button(action: open) {
                HStack {
                    Text(JSON.string(s, "face")).lineLimit(1).foregroundStyle(JSON.bool(s, "unknown_font") ? Color.orange : Color.primary)
                    Spacer()
                    Image(systemName: "chevron.down").font(.system(size: 10))
                }
                .font(.system(size: d.smallFont))
                .padding(.horizontal, 8).padding(.vertical, 5)
                .background(Color(uiColor: .secondarySystemBackground), in: RoundedRectangle(cornerRadius: 5))
            }
            .buttonStyle(.pointer).flowTarget("text-font", open).fingerRoom(h: 5)
            if !JSON.bool(s, "unknown_font") {
                let italic = JSON.bool(s, "italic"), bold = JSON.bool(s, "bold")
                let flipItalic = { set(["italic": !italic]) }, flipBold = { set(["bold": !bold]) }
                iconButton(italic ? "make_unitalic" : "make_italic", on: italic, help: italic ? "Unset italic" : "Set italic",
                           id: "text-italic", flipItalic)
                iconButton(bold ? "make_unbold" : "make_bold", on: bold, help: bold ? "Unset bold" : "Set bold", id: "text-bold", flipBold)
            }
        }
    }

    /// draw_font_list: every face the core found on the device (text.fonts), with a search.
    @ViewBuilder private func fontList(_ d: Density) -> some View {
        let current = JSON.string(s, "face")
        HStack {
            Text(label("font", "Font")).font(.system(size: d.font, weight: .semibold))
            Spacer()
            let close = { model.fontsOpen = false }
            Button(action: close) { Image(systemName: "xmark") }.buttonStyle(.pointer).foregroundStyle(texDim).flowTarget("text-font-close", close)
        }
        TextField("Search", text: $model.fontSearch)
            .textFieldStyle(.roundedBorder).autocorrectionDisabled().textInputAutocapitalization(.never)
            .font(.system(size: d.smallFont)).flowTarget("text-font-search")
        let fonts = model.filteredFonts
        if model.fonts.isEmpty {
            ProgressView().frame(maxWidth: .infinity)
        } else if fonts.isEmpty {
            Text("No font matches.").font(.system(size: d.smallFont)).foregroundStyle(texDim)
        }
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(Array(fonts.enumerated()), id: \.offset) { i, f in
                let pick = { model.fontsOpen = false; if f != current { set(["face": f]) } }
                Button(action: pick) {
                    HStack {
                        Text(f).font(UIFont(name: f, size: 15).map { Font($0 as CTFont) } ?? .system(size: 15)).lineLimit(1)
                            .foregroundStyle(f == current ? Color.accentColor : Color.primary)
                        Spacer()
                        if f == current { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                    }
                    .padding(.vertical, 6).contentShape(Rectangle())
                }
                .buttonStyle(.pointer).flowTarget("text-font-\(i)", pick)
            }
        }
        .task(id: model.fontsOpen) {
            guard model.fontsOpen, model.fonts.isEmpty, let r = await app.run("text.fonts") else { return }
            let list = (r["result"] as? [[String: Any]]) ?? []
            model.fonts = list.map { JSON.string($0, "name") }.filter { !$0.isEmpty }
        }
    }

    /// draw_advanced.
    @ViewBuilder private func advanced(_ d: Density) -> some View {
        let small = Font.system(size: d.smallFont)
        let points = label("points", "points")
        let useSurface = JSON.bool(s, "use_surface"), perGlyph = JSON.bool(s, "per_glyph")
        let flipSurface = { set(["use_surface": !useSurface]) }, flipGlyph = { set(["per_glyph": !perGlyph]) }
        Toggle(label("use_surface", "Use surface"), isOn: Binding(get: { useSurface }, set: { _ in flipSurface() }))
            .font(small).disabled(!JSON.bool(s, "can_use_surface")).flowTarget("text-use-surface", flipSurface)
        Toggle(label("per_glyph", "Per glyph"), isOn: Binding(get: { perGlyph }, set: { _ in flipGlyph() }))
            .font(small).disabled(!JSON.bool(s, "can_per_glyph")).flowTarget("text-per-glyph", flipGlyph)
        HStack(spacing: 4) {
            caption(label("alignment", "Alignment"), d)
            let h = JSON.int(s, "align_h"), v = JSON.int(s, "align_v")
            ForEach(Array(["align_horizontal_left", "align_horizontal_center", "align_horizontal_right"].enumerated()), id: \.offset) { i, icon in
                iconButton(icon, on: h == i, help: icon, id: "text-align-h-\(i)") { set(["align_h": i]) }
            }
            Spacer().frame(width: 8)
            ForEach(Array(["align_vertical_top", "align_vertical_center", "align_vertical_bottom"].enumerated()), id: \.offset) { i, icon in
                iconButton(icon, on: v == i, help: icon, id: "text-align-v-\(i)") { set(["align_v": i]) }
            }
        }
        let gap = JSON.doubles(s, "gap_range"), bold = JSON.doubles(s, "boldness_range"), dist = JSON.doubles(s, "distance_range")
        let gapRange = gap.count == 2 && gap[1] > gap[0] ? gap[0]...gap[1] : -500...500
        sliderRow(label("char_gap", "Char gap"), "char_gap", gapRange, "%.0f " + points, d) { Int($0.rounded()) }
        sliderRow(label("line_gap", "Line gap"), "line_gap", gapRange, "%.0f " + points, d, enabled: JSON.bool(s, "multiline")) { Int($0.rounded()) }
        sliderRow(label("boldness", "Boldness"), "boldness", bold.count == 2 && bold[1] > bold[0] ? bold[0]...bold[1] : -200...200,
                  "%.0f " + points, d) { $0 }
        sliderRow(label("skew", "Skew ratio"), "skew", -1...1, "%.2f", d) { $0 }
        sliderRow(label("from_surface", "From surface"), "distance", dist.count == 2 && dist[1] > dist[0] ? dist[0]...dist[1] : -10...10,
                  "%.2f " + units, d, enabled: JSON.bool(s, "can_distance")) { $0 }
        HStack(spacing: 6) {
            sliderRow(label("rotation", "Rotation"), "rotation", -180...180, "%.1f°", d) { $0 }
            if JSON.bool(s, "show_keep_up") {
                let up = JSON.bool(s, "keep_up")
                iconButton(up ? "lock_closed" : "lock_open", on: up,
                           help: up ? "Unlock the text's rotation when moving text along the object's surface."
                                    : "Lock the text's rotation when moving text along the object's surface.",
                           id: "text-keep-up") { set(["keep_up": !up]) }
            }
        }
        let collections = JSON.int(s, "collections", 1)
        if collections > 1 {
            HStack(spacing: 6) {
                caption(label("collection", "Collection"), d)
                Picker("", selection: Binding(get: { JSON.int(s, "collection") }, set: { set(["collection": $0]) })) {
                    ForEach(0..<collections, id: \.self) { Text("\($0 + 1)").tag($0) }
                }
                .labelsHidden().pickerStyle(.menu).flowTarget("text-collection")
            }
        }
        let face = { set(["face_camera": true]) }
        Button(label("face_camera", "Set text to face camera"), action: face).buttonStyle(.bordered).smallControl()
            .tip("Orient the text towards the camera.").flowTarget("text-face-camera", face)
    }

    /// rev_slider: the value goes to the core when the slider is let go (one undo step per change; a slider that sent
    /// while moving would leave the undo step at the last preview).
    private func sliderRow(_ title: String, _ key: String, _ range: ClosedRange<Double>, _ format: String, _ d: Density,
                           enabled: Bool = true, send: @escaping (Double) -> Any) -> some View {
        HStack(spacing: 6) {
            caption(title, d, enabled: enabled)
            TextureSlider(value: JSON.double(s, key), range: range, format: format, enabled: enabled, id: "text-\(key)") { set([key: send($0)]) }
        }
    }

    /// "?" is in the title row; Reset (all options except the text and operation) and Done.
    @ViewBuilder private func footer(_ d: Density) -> some View {
        HStack {
            let reset = { style("reset") }
            if active {
                Button(label("reset", "Reset"), action: reset).buttonStyle(.bordered).smallControl()
                    .disabled(!(JSON.bool(s, "modified") && JSON.int(s, "style_index", -1) >= 0))
                    .tip("Reset all options except the text and operation").flowTarget("text-reset", reset)
            }
            Spacer()
            let done = { win.gizmo = nil }   // reset_all_gizmos
            Button(label("done", "Done"), action: done).buttonStyle(.borderedProminent).smallControl().flowTarget("text-done", done)
        }
        // a second alert on another view than the name alert (one view presents one alert)
        .alert(ask == "remove" ? "Remove style" : "Warning",
               isPresented: Binding(get: { ask == "remove" || (ask ?? "").hasPrefix("select:") }, set: { if !$0 { ask = nil } })) {
            Button(ask == "remove" ? "Remove" : "Yes", role: ask == "remove" ? .destructive : nil) {
                if ask == "remove" { style("remove") } else if let i = Int((ask ?? "").dropFirst(7)) { style("select", ["index": i]) }
                ask = nil
            }
            Button(ask == "remove" ? "Cancel" : "No", role: .cancel) { ask = nil }
        } message: {
            let styles = (s["styles"] as? [String]) ?? []
            if ask == "remove" {
                Text("Are you sure you want to permanently remove the \"\(JSON.string(s, "style_name"))\" style?")
            } else if let i = Int((ask ?? "").dropFirst(7)), styles.indices.contains(i) {
                Text("Changing style to \"\(styles[i])\" will discard current style modification.\n\nWould you like to continue anyway?")
            }
        }
    }
}

import SwiftUI
import UIKit

// T33: the layer slider's custom G-code ticks (2.5.1 IMSlider: render_add_menu, render_edit_menu,
// render_input_custom_gcode, render_go_to_layer_dialog), on the core's ticks.get / ticks.change.

/// The upper thumb's label (layer number and height) as the menu button: 2.5.1 opens the Add menu (no tick at the
/// layer) or the Edit menu (a tick there) with a right click on the thumb. The menu is the core's for this layer;
/// with no items (a ColorChange tick) the button opens nothing and shows no symbol.
struct TickMenuButton: UIViewRepresentable {
    let layer: Int
    /// T33: the label's lines (preview.info slider.numbers / heights for this index; by object Z restarts per object).
    let number: String
    let height: String
    /// The core's menu for `layer` (nil: not loaded for this layer yet).
    let menu: TickMenu?
    let hasTick: Bool
    let elements: @MainActor ([[String: Any]], Int) -> [UIMenuElement]

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UIButton {
        let b = UIButton(configuration: .plain())
        b.showsMenuAsPrimaryAction = true
        b.accessibilityIdentifier = "layerTickMenu"
        b.setContentHuggingPriority(.required, for: .vertical)
        return b
    }

    func updateUIView(_ b: UIButton, context: Context) {
        let items = menu?.layer == layer ? menu?.items ?? [] : []
        var c = UIButton.Configuration.plain()
        c.titleAlignment = .center
        c.imagePlacement = .bottom
        c.imagePadding = 2
        c.contentInsets = NSDirectionalEdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 2)
        var t = AttributedString(number)
        t.font = .monospacedDigitSystemFont(ofSize: 13, weight: .bold)
        t.foregroundColor = .label
        c.attributedTitle = t
        var s = AttributedString(height)
        s.font = .monospacedDigitSystemFont(ofSize: 10, weight: .regular)
        s.foregroundColor = .secondaryLabel
        c.attributedSubtitle = s
        if !items.isEmpty {
            let cfg = UIImage.SymbolConfiguration(pointSize: 14, weight: .semibold)
            c.image = UIImage(systemName: hasTick ? "pencil.circle" : "plus.circle", withConfiguration: cfg)?
                .withTintColor(UIColor(Theme.accent), renderingMode: .alwaysOriginal)
        }
        b.configuration = c
        b.accessibilityLabel = "Layer \(number)"
        b.accessibilityHint = height
        b.accessibilityValue = items.isEmpty ? "no menu" : hasTick ? "edit" : "add"
        let key = items.isEmpty ? "" : (menu?.signature ?? "")
        if context.coordinator.key != key {
            context.coordinator.key = key
            b.menu = items.isEmpty ? nil : UIMenu(children: elements(items, layer))
        }
    }

    final class Coordinator { var key: String? }
}

/// One tick on the slider (IMSlider::draw_ticks): grey marks either side of the groove, the pause / custom icon or the
/// filament colour on the right, the orange label block on the left. A tap moves the upper thumb to its layer (2.5.1's
/// click on a tick).
struct LayerTickMark: View {
    let tick: LayerTick
    let color: UIColor?
    /// T33: the estimated time up to the layer before the tick (slider.times[layer - 1]), "" on the first layer.
    let time: String
    let jump: () -> Void

    /// IMSlider::show_tooltip(TickCode): the time line, then the tick's text (none for a ColorChange).
    var tooltip: String { tick.tooltip.isEmpty || time.isEmpty ? tick.tooltip : time + "\n" + tick.tooltip }

    /// Flow probe: the tooltip each drawn tick carries, by layer (t33-byobject reads it).
    nonisolated(unsafe) static var shownTooltips: [Int: String] = [:]
    static func noteTooltip(_ layer: Int, _ text: String) { shownTooltips[layer] = text }

    var body: some View {
        let grey = Color(uiColor: UIColor(red: 144 / 255, green: 144 / 255, blue: 144 / 255, alpha: 1))
        let _ = Self.noteTooltip(tick.layer, tooltip)
        ZStack {
            HStack(spacing: 0) {
                Rectangle().fill(grey).frame(width: 8, height: 1.5)
                Spacer(minLength: 0)
                Rectangle().fill(grey).frame(width: 8, height: 1.5)
            }
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                icon.frame(width: 12, height: 12)
            }
        }
        .frame(width: 44, height: 16)
        .overlay(alignment: .trailing) {
            Text(tick.label).font(.system(size: 9, weight: .semibold)).foregroundStyle(Color(uiColor: .white))
                .padding(.horizontal, 3).padding(.vertical, 1)
                .background(Color(uiColor: UIColor(red: 1, green: 111 / 255, blue: 0, alpha: 1)), in: RoundedRectangle(cornerRadius: 2))
                .fixedSize()
                .offset(x: -36)
                .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: jump)
        .tip(tooltip)
        .flowTarget("tick-\(tick.layer)", jump)
    }

    @ViewBuilder private var icon: some View {
        switch tick.type {
        case LayerTick.pause:
            Image(systemName: "pause.circle.fill").resizable().foregroundStyle(Color(uiColor: UIColor(Theme.accent)))
        case LayerTick.custom, LayerTick.template:
            Image(systemName: "chevron.left.forwardslash.chevron.right").resizable().scaledToFit()
                .foregroundStyle(Color(uiColor: UIColor(Theme.accent)))
        default:
            Circle().fill(Color(uiColor: color ?? .gray)).overlay(Circle().stroke(Color(uiColor: .separator), lineWidth: 0.5))
                .frame(width: 9, height: 9)
        }
    }
}

/// 2.5.1's "Custom G-code" popup: the prompt, a multi-line text (6 lines), OK (off while empty) and Cancel.
struct CustomGcodeSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let prompt: String
    @State var text: String
    let onOK: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(prompt).font(.system(size: 13))
            GcodeTextView(text: $text)
                .frame(height: 6 * 18 + 12)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(uiColor: .separator)))
            HStack {
                Spacer()
                Button("OK", action: ok).keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent).disabled(text.isEmpty).flowTarget("tick-gcode-ok", ok)
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction).buttonStyle(.bordered).flowTarget("tick-gcode-cancel") { dismiss() }
            }
            Spacer(minLength: 0)
        }
        .padding(20)
    }

    private func ok() {
        guard !text.isEmpty else { return }
        onOK(text)
        dismiss()
    }
}

/// A monospaced UITextView (focused on open, as 2.5.1 focuses the field).
struct GcodeTextView: UIViewRepresentable {
    @Binding var text: String

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> UITextView {
        let v = UITextView()
        v.font = .monospacedSystemFont(ofSize: 13, weight: .regular)
        v.autocapitalizationType = .none
        v.autocorrectionType = .no
        v.smartQuotesType = .no
        v.smartDashesType = .no
        v.backgroundColor = .clear
        v.accessibilityIdentifier = "tick-gcode-text"
        v.delegate = context.coordinator
        v.text = text
        DispatchQueue.main.async { v.becomeFirstResponder() }
        return v
    }

    func updateUIView(_ v: UITextView, context: Context) {
        context.coordinator.parent = self
        if v.text != text { v.text = text }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: GcodeTextView
        init(_ p: GcodeTextView) { parent = p }
        func textViewDidChange(_ v: UITextView) { parent.text = v.text }
    }
}

extension MainViewController {
    /// The core's tick menu items as UIKit menu elements: `children` a submenu (Change Filament ▸ Filament N with its
    /// colour swatch), `enabled: false` greyed (a greyed submenu does not open, as 2.5.1's disabled begin_menu).
    func tickMenuElements(_ items: [[String: Any]], layer: Int) -> [UIMenuElement] {
        items.map { n -> UIMenuElement in
            let label = JSON.string(n, "label"), id = JSON.string(n, "id")
            let on = JSON.bool(n, "enabled", true), icon = Self.menuIcon(n)
            if n["children"] != nil && on {
                return UIMenu(title: label, image: icon, children: tickMenuElements(JSON.array(n, "children"), layer: layer))
            }
            let a = UIAction(title: label, image: icon) { [weak self] _ in self?.runTickMenu(id, layer: layer) }
            if !on { a.attributes.insert(.disabled) }
            if id == "delete" { a.attributes.insert(.destructive) }
            a.accessibilityIdentifier = "tick-menu-\(id)"
            return a
        }
    }

    func runTickMenu(_ id: String, layer: Int) {
        let labels = app.tickMenu?.labels ?? [:]
        switch id {
        case "custom", "edit":   // render_input_custom_gcode: Add starts empty, Edit with the tick's text
            let text = id == "edit" && app.tickMenu?.layer == layer ? app.tickMenu?.custom ?? "" : ""
            let sheet = CustomGcodeSheet(title: JSON.string(labels, "custom_title", "Custom G-code"),
                                         prompt: JSON.string(labels, "custom_prompt", "Enter Custom G-code used on current layer:"),
                                         text: text) { [weak self] g in
                Task { await self?.app.changeTick(layer: layer, what: id, gcode: g) }
            }
            showSheet(sheet, id: "tickGcodeSheet")
        case "jump": askJumpLayer(JSON.string(labels, "jump_title", "Jump to layer"), JSON.string(labels, "jump_prompt", "Please enter the layer number."))
        case "": break
        default: Task { await app.changeTick(layer: layer, what: id) }
        }
    }

    /// render_go_to_layer_dialog: a layer number (1 to the last), OK off until it is one; the upper thumb goes there.
    func askJumpLayer(_ title: String, _ prompt: String) {
        let n = app.preview.layers.count
        guard n > 0 else { return }
        let a = UIAlertController(title: title, message: "\(prompt) (1 - \(n)):", preferredStyle: .alert)
        a.view.accessibilityIdentifier = "tickJumpLayer"
        let valid = { (s: String?) -> Int? in
            guard let s, !s.isEmpty, s.allSatisfy(\.isNumber), let v = Int(s), v >= 1, v <= n else { return nil }
            return v - 1
        }
        let ok = UIAlertAction(title: "OK", style: .default) { [weak self, weak a] _ in
            guard let self, let l = valid(a?.textFields?.first?.text) else { return }
            let lo = app.preview.range.lowerBound
            setLayerRange(min(lo, l), l)   // do_go_to_layer: the selected (upper) thumb
        }
        ok.isEnabled = false
        a.addTextField { f in
            f.keyboardType = .numberPad
            f.addAction(UIAction { [weak ok, weak f] _ in ok?.isEnabled = valid(f?.text) != nil }, for: .editingChanged)
        }
        a.addAction(ok)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.preferredAction = ok
        presentWhenFree(a)
    }

    /// T12: GLGizmoMeasure::render_dimensioning's "distance_popup" ("Edit to scale"): the distance to have, then
    /// "Scale all" scales the whole selection by new / old about its centre. The value and `old` are in the
    /// preferences' unit, as in the label.
    func askMeasuredDistance(_ old: Double) {
        let inches = canvas.measureLabelTexts.contains { $0.hasSuffix("in") }
        let shown = String(format: "%.3f", old)
        let a = UIAlertController(title: "Edit to scale", message: inches ? "Distance (in)" : "Distance (mm)", preferredStyle: .alert)
        a.view.accessibilityIdentifier = "measureScale"
        let value = { (s: String?) -> Double? in
            Double((s ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")).flatMap { $0 > 0 && $0.isFinite ? $0 : nil }
        }
        let ok = UIAlertAction(title: "Scale all", style: .default) { [weak self, weak a] _ in
            guard let self, let text = a?.textFields?.first?.text, text != shown, let v = value(text) else { return }
            MeasurePanelView.command(app, ["what": "scale", "value": v, "old": old])
        }
        a.addTextField { f in
            f.text = shown
            f.keyboardType = .decimalPad
            f.addAction(UIAction { [weak ok, weak f] _ in ok?.isEnabled = value(f?.text) != nil }, for: .editingChanged)
            f.addAction(UIAction { [weak f] _ in f?.selectAll(nil) }, for: .editingDidBegin)
        }
        a.addAction(ok)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.preferredAction = ok
        presentWhenFree(a)
    }
}

import SwiftUI
import UIKit

/// A UIKit text field that commits a changed text on Return or on focus loss, and shows the core's value again whenever
/// that (or `epoch`) changes while it is not being edited (2.5.1's LayerRangeEditor and the settings' value fields).
/// UIKit, so the flow finds it by its identifier and types into it.
struct CommitField: UIViewRepresentable {
    let value: String
    var id = ""
    var font: CGFloat = 15
    var epoch = 0
    let commit: (String) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> UITextField {
        let f = StepTextField()
        f.stepped = { [weak f, weak c = context.coordinator] in if let f { c?.send(f) } }
        f.text = value
        f.font = .monospacedDigitSystemFont(ofSize: font, weight: .regular)
        f.textAlignment = .right
        f.autocorrectionType = .no
        f.autocapitalizationType = .none
        f.returnKeyType = .done
        f.accessibilityIdentifier = id.isEmpty ? nil : id
        f.delegate = context.coordinator
        f.setContentHuggingPriority(.defaultLow, for: .horizontal)
        f.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        context.coordinator.parent = self
        context.coordinator.shownValue = value
        context.coordinator.shownEpoch = epoch
        return f
    }

    func updateUIView(_ f: UITextField, context: Context) {
        let c = context.coordinator
        c.parent = self
        if !id.isEmpty && f.accessibilityIdentifier != id { f.accessibilityIdentifier = id }
        if !f.isFirstResponder && (c.shownValue != value || c.shownEpoch != epoch) {
            f.text = value
            c.shownValue = value; c.shownEpoch = epoch; c.sent = nil
        }
    }

    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: CommitField?
        var shownValue = ""
        var shownEpoch = 0
        var sent: String?

        func send(_ f: UITextField) {
            let t = f.text ?? ""
            guard let p = parent, t != p.value, t != sent else { return }
            sent = t
            p.commit(t)
        }
        func textFieldShouldReturn(_ f: UITextField) -> Bool {
            send(f)
            f.resignFirstResponder()
            return false
        }
        func textFieldDidEndEditing(_ f: UITextField) { send(f) }
    }
}

/// T35: 2.5.1 ObjectLayers (GUI_ObjectLayers) under the object list. With the Layers root row selected: every range as
/// [icon] "Range" | Min Z | "-" | Max Z | delete and add (create_layers_list); with one range row selected: that range's
/// editors only (create_layer with no buttons), then its own settings (TabPrintLayer: layer_height and the rest go
/// through objconfig.* {obj, range}). The editors commit on Return or focus loss (LayerRangeEditor); the core applies
/// 2.5.1's rules (a Min Z at or past the end moves the end 0.5 mm above it, a Max Z below the start is ignored) and the
/// fields show what it made of the range.
struct HeightRangesPanel: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @EnvironmentObject var actions: WindowActions
    let obj: Int
    /// nil: the Layers root (every range); else the one selected range.
    let range: [Double]?
    /// Bumped after a refused text or a reply, so the fields show the core's values again.
    @State private var bump = 0
    /// The flow's probe: each add button as last drawn (enabled, tooltip), by its identifier.
    @MainActor static var shownAdd: [String: (enabled: Bool, tip: String)] = [:]
    @MainActor static func noteAdd(_ id: String, _ enabled: Bool, _ tip: String) { shownAdd[id] = (enabled, tip) }

    private var ranges: [RangeItem] { app.objects.first { $0.id == obj }?.ranges ?? [] }

    var body: some View {
        let d = density.current
        let all = Array(ranges.enumerated())
        let shown = range == nil ? all : all.filter { [$0.element.min, $0.element.max] == range }
        VStack(alignment: .leading, spacing: 6) {
            Text(range == nil ? (app.layerLabels["title"] ?? "Height ranges") : "Settings for height range")
                .font(.system(size: d.font, weight: .semibold))
            ForEach(shown, id: \.offset) { i, r in row(i, r, d) }
            if let range, let r = shown.first?.element {
                ObjectSettingsContent(target: SettingsTarget(obj: obj, vol: nil, title: AppModel.rangeName(r), range: range))
                    .padding(.top, 4)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(d.pad)
        .accessibilityIdentifier("heightRanges")
    }

    private func row(_ i: Int, _ r: RangeItem, _ d: Density) -> some View {
        let epoch = app.projectRevision &+ bump
        return HStack(spacing: 6) {
            OrcaIcon("height_range", size: d.smallIcon)
            Text("Range").font(.system(size: d.font)).lineLimit(1).fixedSize()
            zField(AppModel.layerZText(r.min), id: "range-min-\(obj)-\(i)", epoch: epoch, d) { edit(r, "min", $0) }
            Text("-").font(.system(size: d.font))
            zField(AppModel.layerZText(r.max), id: "range-max-\(obj)-\(i)", epoch: epoch, d) { edit(r, "max", $0) }
            settingsButton(i, r, d)
            if range == nil {
                // 2.5.1 create_layers_list: the add button is enabled when can_add_new_range_after_current gives no
                // tooltip, and shows that tooltip, else "Add height range" (the core's add_enabled / add_tooltip).
                let label = app.layerLabels["add"] ?? "Add height range"
                let tip = r.addTooltip.isEmpty ? label : r.addTooltip
                let del = { delete(r) }, add = { if r.addEnabled { addAfter(r) } }
                let _ = Self.noteAdd("range-add-\(obj)-\(i)", r.addEnabled, tip)
                Button(action: del) { OrcaIcon("delete", size: d.smallIcon).frame(width: d.row - 8, height: d.row - 8) }
                    .buttonStyle(.pointer)
                    .tip(app.layerLabels["delete"] ?? "Remove height range")
                    .accessibilityLabel(app.layerLabels["delete"] ?? "Remove height range")
                    .flowTarget("range-delete-\(obj)-\(i)", del)
                Button(action: add) {
                    Image(systemName: "plus.circle").font(.system(size: d.smallIcon - 2))
                        .foregroundStyle(r.addEnabled ? Theme.accent : Color(uiColor: .tertiaryLabel))
                        .frame(width: d.row - 8, height: d.row - 8)
                }
                .buttonStyle(.pointer)
                .disabled(!r.addEnabled)
                .tip(tip)
                .accessibilityLabel(label)
                .accessibilityHint(tip == label ? "" : tip)
                .flowTarget("range-add-\(obj)-\(i)", add)
            }
        }
        .frame(minHeight: d.row)
    }

    /// T36: the range's Add Settings (menu.get {row: "layer", obj, range} lists the categories; one opens the "Select
    /// settings" dialog, settings_choice) after the Min Z / Max Z fields, as an icon so the fields keep their width.
    private func settingsButton(_ i: Int, _ r: RangeItem, _ d: Density) -> some View {
        let range = [r.min, r.max], obj = obj
        return CoreMenuButton(title: "Add Settings", image: "cog", font: d.smallFont, id: "range-settings-\(obj)-\(i)",
                              load: { [app] in
                                  let items = JSON.array(await app.run("menu.get", ["row": "layer", "obj": obj, "range": range]), "items")
                                  // the one "Add Settings" submenu: its categories go straight under the button
                                  return items.count == 1 && items[0]["children"] != nil ? JSON.array(items[0], "children") : items
                              },
                              elements: { [actions] in actions.coreMenuElements($0, extra: ["obj": obj, "range": range]) },
                              iconOnly: true)
            .fixedSize()
    }

    /// A Min Z / Max Z editor (2.5.1's TextInput with "mm").
    private func zField(_ value: String, id: String, epoch: Int, _ d: Density, commit: @escaping (String) -> Void) -> some View {
        HStack(spacing: 2) {
            CommitField(value: value, id: id, font: d.font, epoch: epoch, commit: commit)
            Text("mm").font(.system(size: d.smallFont)).foregroundStyle(Color(uiColor: .secondaryLabel)).fixedSize()
        }
        .padding(.horizontal, 6)
        .frame(minWidth: 56, maxWidth: 96, minHeight: d.row - 8)
        .background(RoundedRectangle(cornerRadius: 5).stroke(Color(uiColor: .separator)))
    }

    /// layers.edit with the editor's text: the core reads it as 2.5.1 LayerRangeEditor::get_value (the first "," as
    /// ".", "." as 0); a bad value changes nothing and the reply's `error` is shown as 2.5.1's ErrorDialog (caption
    /// `error_title`, the bare message), then the old text comes back. With one range shown, the panel follows the
    /// range the edit made.
    private func edit(_ r: RangeItem, _ key: String, _ text: String) {
        let old = [r.min, r.max], before = ranges, one = range != nil
        Task { @MainActor in
            let reply = await app.layersRun("layers.edit", ["obj": obj, "range": old, key: text])
            bump &+= 1
            if let reply, !JSON.string(reply, "error").isEmpty {
                let title = JSON.string(reply, "error_title")
                app.alert = AlertInfo(title: title.isEmpty ? "Error" : title, message: JSON.string(reply, "error"))
                return
            }
            if one, let new = app.editedRange(obj: obj, before: before, old: old), new != old {
                _ = await app.listSelect(.layer(obj, new), order: [.layer(obj, new)], mods: [])
            }
        }
    }

    /// ObjectList::del_layer_range (undo step "Remove height range").
    private func delete(_ r: RangeItem) {
        Task { @MainActor in _ = await app.layersRun("layers.delete", ["obj": obj, "range": [r.min, r.max]]); bump &+= 1 }
    }

    /// ObjectList::add_layer_range_after_current.
    private func addAfter(_ r: RangeItem) {
        Task { @MainActor in _ = await app.layersRun("layers.add_after", ["obj": obj, "range": [r.min, r.max]]); bump &+= 1 }
    }
}

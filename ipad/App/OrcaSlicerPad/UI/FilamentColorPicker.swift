import SwiftUI
import UIKit

extension String {
    /// "#RRGGBB" in upper case, "#RRGGBBAA" only when it is not opaque (the project's form).
    var canonicalHex: String {
        let h = trimmingCharacters(in: CharacterSet(charactersIn: "#")).uppercased()
        return "#" + (h.count == 8 && h.hasSuffix("FF") ? String(h.prefix(6)) : h)
    }
}

/// A filament's colour as the project stores it (T70): one colour, two or more side by side, or a gradient through them.
struct FilamentColors: Equatable {
    var colors: [String]
    var gradient = false

    init(_ colors: [String], gradient: Bool = false) {
        self.colors = colors.map(\.canonicalHex)
        self.gradient = gradient && colors.count > 1
    }

    /// `presets.filament_color_get` / `presets.state.filaments[]`.
    init(json: [String: Any]?, fallback: String) {
        let list = json?["colors"] as? [String] ?? []
        self.init(list.isEmpty ? [fallback] : list, gradient: JSON.bool(json, "gradient"))
    }

    /// FilamentBitmapUtils create_filament_bitmap: a gradient fades from left to right; 2 and 3 colours stand side by
    /// side, 4 in quarters; more than 4 fade as well.
    @ViewBuilder var swatch: some View {
        let c = colors.map { Theme.color(hex: $0) }
        if c.count > 1, gradient || c.count > 4 {
            LinearGradient(colors: c, startPoint: .leading, endPoint: .trailing)
        } else if c.count == 4 {
            VStack(spacing: 0) { HStack(spacing: 0) { c[0]; c[1] }; HStack(spacing: 0) { c[2]; c[3] } }
        } else {
            HStack(spacing: 0) { ForEach(c.indices, id: \.self) { c[$0] } }
        }
    }
}

/// T38, T70: 2.5.4's ColorPickerDialog "Color Picker" (OK / Cancel) for a filament slot. It starts from the slot's colours
/// (`presets.filament_color_get {slot}`); OK with a changed selection hands it back, Cancel or an unchanged one nothing.
/// UIKit's colour picker (its own palettes, saved colours, screen sampler and opacity) under a Solid / Gradient switch
/// and the gradient's stops: a tap chooses the stop the picker edits, + and − add and remove one (2 to 7 stops).
/// It cannot be swiped away (OK or Cancel decides). The texture import's new materials take one opaque colour (`solid`).
@MainActor final class FilamentColorPicker: NSObject, UIColorPickerViewControllerDelegate {
    /// The flow's probe: the picker on screen, nil once closed.
    static var shown: FilamentColorPicker?
    static let maxStops = 7   // COLOR_PICKER_MAX_GRADIENT_COLORS
    let slot: Int
    let start: String
    let picker = UIColorPickerViewController()
    let nav: UINavigationController
    private let host = UIViewController()
    private let done: (FilamentColors?) -> Void
    /// The selection OK is measured against; nil: OK always hands back the colour (a new material may well be black).
    private let initial: FilamentColors?
    private(set) var gradient = false
    private var solid: String
    private(set) var stops: [String] = []
    private(set) var active = 0

    let modeSwitch = UISegmentedControl(items: ["Solid", "Gradient"])
    private let stopRow = UIStackView()
    let add = UIButton(type: .system), remove = UIButton(type: .system)
    private let fade = GradientBar()

    /// One opaque colour: the texture import's materials.
    convenience init(solid start: String, done: @escaping (String) -> Void) {
        self.init(slot: 0, value: FilamentColors([start]), initial: nil, solidOnly: true) { if let c = $0?.colors.first { done(c) } }
    }

    init(slot: Int, value: FilamentColors, initial: FilamentColors?, solidOnly: Bool = false, done: @escaping (FilamentColors?) -> Void) {
        self.slot = slot
        self.done = done
        self.initial = initial
        start = value.colors.first ?? "#000000"
        solid = start
        nav = UINavigationController(rootViewController: host)
        super.init()
        // filament_color_picker_initial: a gradient of 2 to 7 colours as it is, anything else by its first colour
        if value.gradient, value.colors.count <= Self.maxStops { gradient = true; stops = value.colors }
        picker.supportsAlpha = !solidOnly
        picker.title = "Color Picker"
        picker.delegate = self
        host.title = "Color Picker"
        host.view.backgroundColor = .systemBackground
        host.navigationItem.leftBarButtonItem = UIBarButtonItem(systemItem: .cancel, primaryAction: UIAction { [weak self] _ in
            self?.finish(ok: false)
        })
        host.navigationItem.rightBarButtonItem = UIBarButtonItem(title: "OK", primaryAction: UIAction { [weak self] _ in
            self?.finish(ok: true)
        })
        host.navigationItem.rightBarButtonItem?.style = .done
        layOut(solidOnly: solidOnly)
        nav.modalPresentationStyle = .formSheet
        nav.isModalInPresentation = true
        nav.view.accessibilityIdentifier = "filament-color-picker"
        render()
    }

    private func layOut(solidOnly: Bool) {
        modeSwitch.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            setGradient(modeSwitch.selectedSegmentIndex == 1)
        }, for: .valueChanged)
        remove.setImage(UIImage(systemName: "minus"), for: .normal)
        remove.accessibilityLabel = "Remove color"
        remove.addAction(UIAction { [weak self] _ in self?.removeStop() }, for: .primaryActionTriggered)
        add.setImage(UIImage(systemName: "plus"), for: .normal)
        add.addAction(UIAction { [weak self] _ in self?.addStop() }, for: .primaryActionTriggered)
        for b in [remove, add] {
            b.widthAnchor.constraint(equalToConstant: 44).isActive = true
            b.heightAnchor.constraint(equalToConstant: 44).isActive = true
        }
        stopRow.distribution = .equalSpacing
        stopRow.alignment = .center
        fade.layer.cornerRadius = 6
        fade.clipsToBounds = true
        let track = UIView()
        for v in [fade, stopRow] {
            v.translatesAutoresizingMaskIntoConstraints = false
            track.addSubview(v)
            v.leadingAnchor.constraint(equalTo: track.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: track.trailingAnchor).isActive = true
            v.centerYAnchor.constraint(equalTo: track.centerYAnchor).isActive = true
        }
        fade.heightAnchor.constraint(equalToConstant: 12).isActive = true
        stopRow.heightAnchor.constraint(equalToConstant: 44).isActive = true
        track.heightAnchor.constraint(equalToConstant: 44).isActive = true
        let row = UIStackView(arrangedSubviews: [remove, track, add])
        row.spacing = 8
        row.alignment = .center
        gradientRow = row
        let column = UIStackView(arrangedSubviews: solidOnly ? [picker.view] : [modeSwitch, row, picker.view])
        column.axis = .vertical
        column.spacing = 8
        column.translatesAutoresizingMaskIntoConstraints = false
        host.addChild(picker)
        host.view.addSubview(column)
        let safe = host.view.safeAreaLayoutGuide
        NSLayoutConstraint.activate([
            column.topAnchor.constraint(equalTo: safe.topAnchor, constant: solidOnly ? 0 : 8),
            column.bottomAnchor.constraint(equalTo: host.view.bottomAnchor),
            column.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 16),
            column.trailingAnchor.constraint(equalTo: safe.trailingAnchor, constant: -16),
        ])
        picker.didMove(toParent: host)
    }
    private var gradientRow: UIStackView?

    // MARK: colorpicker-model.js

    /// A new gradient starts at the solid colour and ends at its contrast colour.
    func setGradient(_ on: Bool) {
        keep()
        if on, stops.isEmpty { stops = [solid, Self.contrast(solid)]; active = 0 }
        gradient = on
        render()
    }

    func addStop() {
        keep()
        guard gradient, stops.count < Self.maxStops else { return }
        stops.insert(Self.contrast(stops[active]), at: active + 1)
        active += 1
        render()
    }

    func removeStop() {
        guard gradient, stops.count > 2 else { return }
        stops.remove(at: active)
        active = min(active, stops.count - 1)
        render()
    }

    func select(stop: Int) {
        keep()
        guard stops.indices.contains(stop) else { return }
        active = stop
        render()
    }

    /// contrastColor(color, 75): the hue turned by 75°, the lightness (and a grey's black or white) moved 75/180 of the way
    /// to its opposite.
    static func contrast(_ hex: String) -> String {
        let v = UInt64(hex.canonicalHex.dropFirst().prefix(6), radix: 16) ?? 0
        let r = Double(v >> 16 & 255) / 255, g = Double(v >> 8 & 255) / 255, b = Double(v & 255) / 255
        let hi = max(r, g, b), lo = min(r, g, b), delta = hi - lo, l = (hi + lo) / 2
        var h = 0.0, s = 0.0
        if delta > 0 {
            s = delta / (1 - abs(2 * l - 1))
            h = hi == r ? (g - b) / delta + (g < b ? 6 : 0) : hi == g ? (b - r) / delta + 2 : (r - g) / delta + 4
        }
        let grey = s < 0.1
        let l2 = l + ((grey ? (l < 0.5 ? 1 : 0) : 1 - l) - l) * 75 / 180
        let h2 = (h + 75.0 / 60).truncatingRemainder(dividingBy: 6), s2 = grey ? 0 : s
        let c = (1 - abs(2 * l2 - 1)) * s2, x = c * (1 - abs(h2.truncatingRemainder(dividingBy: 2) - 1)), m = l2 - c / 2
        let rgb = [[c, x, 0], [x, c, 0], [0, c, x], [0, x, c], [x, 0, c], [c, 0, x]][Int(h2) % 6]
        return "#" + rgb.map { String(format: "%02X", Int((($0 + m) * 255).rounded())) }.joined() + hex.canonicalHex.dropFirst(7)
    }

    /// The picker's colour goes to the solid colour or the chosen stop.
    private func keep() {
        let hex = picker.supportsAlpha ? picker.selectedColor.hexRGBA : picker.selectedColor.hexRGB
        if !gradient { solid = hex } else if stops.indices.contains(active) { stops[active] = hex }
    }

    private func render() {
        let color = gradient ? stops[active] : solid
        if picker.selectedColor.hexRGBA != color { picker.selectedColor = UIColor(hex: color) ?? .white }
        modeSwitch.selectedSegmentIndex = gradient ? 1 : 0
        // kept in the layout, so the picker does not jump between the two modes
        gradientRow?.alpha = gradient ? 1 : 0
        gradientRow?.isUserInteractionEnabled = gradient
        gradientRow?.accessibilityElementsHidden = !gradient
        let full = stops.count >= Self.maxStops
        add.isEnabled = !full
        add.accessibilityLabel = full ? "Up to \(Self.maxStops) colors supported." : "Add color"
        remove.isEnabled = stops.count > 2
        fade.colors = stops
        stopRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for (i, hex) in stops.enumerated() {
            let b = UIButton(type: .custom, primaryAction: UIAction { [weak self] _ in self?.select(stop: i) })
            b.backgroundColor = UIColor(hex: hex)
            b.layer.cornerRadius = 14
            b.layer.borderWidth = i == active ? 3 : 1
            b.layer.borderColor = (i == active ? UIColor(Theme.accent) : UIColor.separator).cgColor
            b.widthAnchor.constraint(equalToConstant: 28).isActive = true
            b.heightAnchor.constraint(equalToConstant: 28).isActive = true
            b.accessibilityLabel = stops.count == 2 ? (i == 0 ? "Gradient start" : "Gradient end") : "Gradient color \(i + 1)"
            if i == active { b.accessibilityTraits.insert(.selected) }
            stopRow.addArrangedSubview(b)
        }
    }

    /// OK (`ok`) or Cancel: closes the picker; OK hands back the selection when it differs from the start.
    func finish(ok: Bool) {
        guard Self.shown === self else { return }
        Self.shown = nil
        keep()
        let value = gradient ? FilamentColors(stops, gradient: true) : FilamentColors([solid])
        nav.dismiss(animated: true)
        done(ok && value != initial ? value : nil)
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
        keep()
        render()
    }

    /// The picker's own close box reads as Cancel.
    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) { finish(ok: false) }
}

/// The gradient behind its stops.
private final class GradientBar: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }
    var colors: [String] = [] {
        didSet {
            guard let g = layer as? CAGradientLayer else { return }
            g.startPoint = CGPoint(x: 0, y: 0.5)
            g.endPoint = CGPoint(x: 1, y: 0.5)
            g.colors = colors.map { (UIColor(hex: $0) ?? .white).cgColor }
        }
    }
}

extension WindowActions {
    /// The swatch's tap (PlaterPresetComboBox): a Bambu filament the catalogue knows opens "Select Filament" with its
    /// official colours, every other one the colour picker.
    func pickFilamentColor(_ app: AppModel, slot: Int) {
        Task { @MainActor in
            if let r = await app.run("presets.filament_official_colors", ["slot": slot]), JSON.bool(r, "official") {
                let now = await filamentColors(app, slot: slot)
                vc?.win.officialColors = OfficialFilamentColors(slot: slot, type: JSON.string(r, "type"), json: JSON.array(r, "colors"),
                                                                current: JSON.int(r, "current", -1), now: now)
            } else {
                pickAnyFilamentColor(app, slot: slot)
            }
        }
    }

    private func filamentColors(_ app: AppModel, slot: Int) async -> FilamentColors {
        let value = await app.run("presets.filament_color_get", ["slot": slot])
        let primary = JSON.string(value, "primary")
        return FilamentColors(json: value, fallback: primary.isEmpty ? (app.filaments.first { $0.id == slot }?.color ?? "#FFFFFF") : primary)
    }

    /// show_default_color_picker: starts from the slot's colours; OK stores the new ones.
    func pickAnyFilamentColor(_ app: AppModel, slot: Int) {
        Task { @MainActor in
            let now = await filamentColors(app, slot: slot)
            colorPicker(slot: slot, now: now) { [self] in setFilamentColors(app, slot: slot, $0) }
        }
    }

    /// `always`: OK hands back an unchanged colour as well.
    func colorPicker(slot: Int, now: FilamentColors, always: Bool = false, done: @escaping (FilamentColors) -> Void) {
        // several colours that are no gradient cannot be edited: the picker shows the first, and OK on it changes nothing
        let start = now.gradient ? now : FilamentColors([now.colors.first ?? "#000000"])
        let p = FilamentColorPicker(slot: slot, value: start, initial: always ? nil : start) { if let v = $0 { done(v) } }
        FilamentColorPicker.shown = p
        vc?.presentWhenFree(p.nav, dropped: { if FilamentColorPicker.shown === p { FilamentColorPicker.shown = nil } })
    }

    func setFilamentColors(_ app: AppModel, slot: Int, _ value: FilamentColors) {
        Task { @MainActor in
            let r = await app.run("presets.filament_color", ["slot": slot, "colors": value.colors, "gradient": value.gradient])
            if JSON.bool(r, "changed") { app.invalidateSlices("a filament colour changed") }
            await app.refreshPresets()
        }
    }
}

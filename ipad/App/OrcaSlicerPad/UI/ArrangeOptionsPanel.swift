import Combine
import SwiftUI
import UIKit

/// T30: 2.5.1's Arrange options window (GLCanvas3D::_render_arrange_menu), opened by the toolbar's Arrange item (its tap
/// no longer arranges; A / ⇧A still do). Top to bottom: "Spacing", a slider 0-100 and a number box beside it (no upper
/// limit), the note "0 means auto spacing.", a separator, the check boxes Auto rotate for arrangement, Allow multiple
/// materials on same plate, Avoid extrusion calibration region (only when the core shows it) and Align to Y axis
/// (greyed while the core disables it), a separator, then Arrange (every plate) and Reset. Each change goes to
/// arrange.options.set and the window redraws from the reply; it refetches when it opens, since the print sequence picks
/// the set (by layer / by object). As on the desktop, a tap elsewhere or Esc closes it.
///
/// UIKit controls (the slider, the box, the check boxes and buttons), so a finger works on each in the popover.
final class ArrangeOptionsController: UIViewController, UITextFieldDelegate {
    private let app: AppModel
    var onClose: (() -> Void)?
    private var cancellables = Set<AnyCancellable>()
    private let stack = UIStackView()
    private let spacingLabel = UILabel()
    let slider = UISlider()
    let field = UITextField()
    private let note = UILabel()
    private var checks: [String: UIButton] = [:]
    private let arrangeButton = UIButton(type: .system)
    private let resetButton = UIButton(type: .system)
    /// What the window shows (the core's last reply).
    private(set) var shown = ArrangeOptions()
    static let checkKeys = ["enable_rotation", "allow_multi_materials_on_same_plate", "avoid_extrusion_cali_region", "align_to_y_axis"]

    init(app: AppModel) {
        self.app = app
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .popover
    }
    required init?(coder: NSCoder) { fatalError() }

    override var keyCommands: [UIKeyCommand]? {
        [UIKeyCommand(title: "Close", action: #selector(close), input: UIKeyCommand.inputEscape)]
    }
    @objc private func close() { dismiss(animated: true) }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.accessibilityIdentifier = "arrangeOptions"
        stack.axis = .vertical
        stack.alignment = .fill
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 14),
            stack.leadingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: view.safeAreaLayoutGuide.trailingAnchor, constant: -16),
            stack.bottomAnchor.constraint(lessThanOrEqualTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -14),
        ])

        // Spacing: the slider and its number box on one line
        spacingLabel.font = .preferredFont(forTextStyle: .callout)
        spacingLabel.setContentHuggingPriority(.required, for: .horizontal)
        slider.accessibilityIdentifier = "arrange-spacing-slider"
        slider.minimumTrackTintColor = UIColor(Theme.accent)
        slider.isContinuous = true
        slider.widthAnchor.constraint(equalToConstant: 190).isActive = true
        slider.addAction(UIAction { [weak self] _ in self?.sliderMoved() }, for: .valueChanged)
        slider.addAction(UIAction { [weak self] _ in self?.sliderReleased() }, for: [.touchUpInside, .touchUpOutside, .touchCancel])
        field.accessibilityIdentifier = "arrange-spacing-field"
        field.font = .monospacedDigitSystemFont(ofSize: 15, weight: .regular)
        field.textAlignment = .right
        field.borderStyle = .roundedRect
        field.keyboardType = .numbersAndPunctuation
        field.returnKeyType = .done
        field.autocorrectionType = .no
        field.delegate = self
        field.widthAnchor.constraint(equalToConstant: 76).isActive = true
        let row = UIStackView(arrangedSubviews: [spacingLabel, slider, field])
        row.axis = .horizontal
        row.alignment = .center
        row.spacing = 10
        stack.addArrangedSubview(row)
        note.font = .preferredFont(forTextStyle: .footnote)
        note.textColor = .secondaryLabel
        note.accessibilityIdentifier = "arrange-auto-note"
        stack.addArrangedSubview(note)
        stack.addArrangedSubview(separator())

        for key in Self.checkKeys {
            let b = checkButton(key)
            checks[key] = b
            stack.addArrangedSubview(b)
        }
        stack.addArrangedSubview(separator())

        // Arrange (every plate: Plater::arrange with PREPARE_STATE_DEFAULT) and Reset, side by side
        arrangeButton.configuration = .borderedProminent()
        arrangeButton.configuration?.baseBackgroundColor = UIColor(Theme.accent)
        arrangeButton.accessibilityIdentifier = "arrange-run"
        arrangeButton.addAction(UIAction { [weak self] _ in self?.app.arrange() }, for: .primaryActionTriggered)
        resetButton.configuration = .bordered()
        resetButton.accessibilityIdentifier = "arrange-reset"
        resetButton.addAction(UIAction { [weak self] _ in
            guard let self else { return }
            Task { await self.app.resetArrangeOptions() }
        }, for: .primaryActionTriggered)
        let buttons = UIStackView(arrangedSubviews: [arrangeButton, resetButton, UIView()])
        buttons.axis = .horizontal
        buttons.spacing = 15
        stack.addArrangedSubview(buttons)

        render(app.arrangeOptions ?? ArrangeOptions())
        app.$arrangeOptions.compactMap { $0 }.receive(on: DispatchQueue.main)
            .sink { [weak self] o in self?.render(o) }
            .store(in: &cancellables)
        // The core's current set: the print sequence may have changed since it was last open.
        Task { await app.refreshArrangeOptions() }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        if presentingViewController == nil || isBeingDismissed { onClose?() }
    }

    private func separator() -> UIView {
        let v = UIView()
        v.backgroundColor = .separator
        v.heightAnchor.constraint(equalToConstant: 1 / max(1, UIScreen.main.scale)).isActive = true
        return v
    }

    /// 2.5.1's bbl_checkbox: a box and its label, one tap toggles.
    private func checkButton(_ key: String) -> UIButton {
        var c = UIButton.Configuration.plain()
        c.imagePadding = 8
        c.contentInsets = NSDirectionalEdgeInsets(top: 5, leading: 0, bottom: 5, trailing: 0)
        c.baseForegroundColor = .label
        let b = UIButton(configuration: c)
        b.contentHorizontalAlignment = .leading
        b.accessibilityIdentifier = "arrange-\(key)"
        b.addAction(UIAction { [weak self] _ in self?.toggle(key) }, for: .primaryActionTriggered)
        return b
    }

    private func value(_ key: String, _ o: ArrangeOptions) -> Bool {
        switch key {
        case "enable_rotation": return o.enableRotation
        case "allow_multi_materials_on_same_plate": return o.allowMultiMaterials
        case "avoid_extrusion_cali_region": return o.avoidCaliRegion
        default: return o.alignToY
        }
    }

    private func toggle(_ key: String) {
        let on = !value(key, shown)
        Task { await app.setArrangeOption(key, on) }
    }

    // MARK: Spacing

    private func stepped(_ v: Float) -> Double {
        let step = shown.sliderStep > 0 ? shown.sliderStep : 0.05
        return (Double(v) / step).rounded() * step
    }
    private func sliderMoved() { field.text = ArrangeOptions.distanceText(stepped(slider.value)) }
    private func sliderReleased() {
        let d = stepped(slider.value)
        guard abs(d - shown.distance) > 1e-6 else { return }
        Task { await app.setArrangeOption("distance", d) }
    }

    /// The box: a number (the first "," read as "."), at least 0 and no upper limit; other text puts the value back.
    private func commitField() {
        let t = (field.text ?? "").trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let d = Double(t), d.isFinite else { field.text = ArrangeOptions.distanceText(shown.distance); return }
        let v = max(0, d)
        if abs(v - shown.distance) < 1e-6 { field.text = ArrangeOptions.distanceText(shown.distance); return }
        Task { await app.setArrangeOption("distance", v) }
    }
    func textFieldShouldReturn(_ f: UITextField) -> Bool {
        if f.isFirstResponder { f.resignFirstResponder() } else { commitField() }   // the end of editing commits
        return false
    }
    func textFieldDidEndEditing(_ f: UITextField) { commitField() }

    // MARK: Drawing

    private func render(_ o: ArrangeOptions) {
        shown = o
        view.accessibilityLabel = o.title
        spacingLabel.text = o.label("spacing")
        slider.minimumValue = Float(o.sliderMin)
        slider.maximumValue = Float(o.sliderMax)
        if !slider.isTracking { slider.value = Float(min(max(o.distance, o.sliderMin), o.sliderMax)) }
        if !field.isFirstResponder && !slider.isTracking { field.text = ArrangeOptions.distanceText(o.distance) }
        note.text = o.label("auto_spacing")
        for key in Self.checkKeys {
            guard let b = checks[key] else { continue }
            let on = value(key, o)
            var c = b.configuration ?? .plain()
            c.image = UIImage(systemName: on ? "checkmark.square.fill" : "square")
            c.imageColorTransformer = UIConfigurationColorTransformer { _ in on ? UIColor(Theme.accent) : .secondaryLabel }
            var title = AttributedString(o.label(key))
            title.font = .preferredFont(forTextStyle: .callout)
            c.attributedTitle = title
            b.configuration = c
            b.accessibilityValue = on ? "1" : "0"   // (isSelected would tint the whole row)
            switch key {
            case "avoid_extrusion_cali_region": b.isHidden = !o.showAvoidCaliRegion
            case "align_to_y_axis": b.isEnabled = o.alignToYEnabled
            default: break
            }
        }
        arrangeButton.configuration?.title = o.label("arrange")
        resetButton.configuration?.title = o.label("reset")
        view.setNeedsLayout()
        view.layoutIfNeeded()
        let size = stack.systemLayoutSizeFitting(UIView.layoutFittingCompressedSize)
        preferredContentSize = CGSize(width: ceil(size.width) + 32, height: ceil(size.height) + 28)
    }
}

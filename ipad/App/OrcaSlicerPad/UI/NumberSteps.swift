import SwiftUI
import UIKit

/// T74: the desktop's spin controls in a text field: ↑ and ↓ on a keyboard and the wheel over the field being edited step
/// the number (2.5.1 SpinInput::keyPressed, mouseWheelMoved). ⇧ steps ten times as far. The wheel works only on the field
/// that has the focus: over any other field it scrolls the page, as the hand expects on the iPad.
enum NumberStep {
    /// How far one press goes.
    enum Size {
        case fixed(Double)
        /// One of the last digit written: 0.2 → 0.3, 0.25 → 0.26, 60 → 61, 50% → 51%.
        case lastDigit
    }

    /// The text after `steps` presses, nil when it is not a single number. A unit behind the number (%) stays.
    static func next(_ text: String, steps: Int, by size: Size, min lo: Double? = nil, max hi: Double? = nil) -> String? {
        let t = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let num = String(t.prefix { "+-.0123456789".contains($0) }), unit = String(t.dropFirst(num.count))
        guard let v = Double(num), !unit.contains(where: \.isNumber) else { return nil }
        var decimals = num.split(separator: ".", omittingEmptySubsequences: false).dropFirst().first?.count ?? 0
        let step: Double
        switch size {
        case .fixed(let s): step = s
        case .lastDigit: step = pow(10, -Double(decimals))
        }
        var d = 0
        while d < 4, abs((step * pow(10, Double(d))).rounded() - step * pow(10, Double(d))) > 1e-9 { d += 1 }
        decimals = Swift.max(decimals, d)
        var n = v + Double(steps) * step
        if let lo, n < lo { n = v < lo ? v : lo }
        if let hi, n > hi { n = v > hi ? v : hi }
        let s = String(format: "%.\(decimals)f", n)
        return (Double(s) == 0 && s.hasPrefix("-") ? String(s.dropFirst()) : s) + unit
    }
}

extension View {
    /// On a number's TextField: ↑/↓ and the wheel change `text` and commit it a moment after the last step, so a held key
    /// is one change (one undo step), not thirty. `focused` is the field's own focus state where it has one.
    func numberSteps(_ text: Binding<String>, by size: NumberStep.Size = .lastDigit, min lo: Double? = nil, max hi: Double? = nil,
                     focused: Bool? = nil, enabled: Bool = true, commit: @escaping () -> Void = {}) -> some View {
        modifier(ArrowSteps(focused: focused, enabled: enabled, commit: commit) { n in
            guard let t = NumberStep.next(text.wrappedValue, steps: n, by: size, min: lo, max: hi) else { return false }
            text.wrappedValue = t
            return true
        })
    }

    /// The same for a `TextField(value:format:)`, which keeps what is being typed to itself until Return: a step starts
    /// from the typed text.
    func numberSteps(value: Binding<Int>, min lo: Int? = nil, max hi: Int? = nil, commit: @escaping () -> Void = {}) -> some View {
        numberSteps(value: Binding(get: { Double(value.wrappedValue) }, set: { value.wrappedValue = Int($0) }), by: 1,
                    min: lo.map(Double.init), max: hi.map(Double.init), commit: commit)
    }
    func numberSteps(value: Binding<Double>, by step: Double, min lo: Double? = nil, max hi: Double? = nil,
                     commit: @escaping () -> Void = {}) -> some View {
        modifier(ArrowSteps(focused: nil, enabled: true, commit: commit) { n in
            let typed = (UIResponder.firstResponder as? UITextField)?.text ?? ""
            let from = Double(typed.replacingOccurrences(of: ",", with: ".")) ?? value.wrappedValue
            guard let v = NumberStep.next(String(from), steps: n, by: .fixed(step), min: lo, max: hi).flatMap(Double.init) else { return false }
            value.wrappedValue = v
            return true
        })
    }
}

extension UIResponder {
    private static weak var found: UIResponder?
    /// The view being typed in.
    static var firstResponder: UIResponder? {
        found = nil
        UIApplication.shared.sendAction(#selector(noteFirstResponder), to: nil, from: nil, for: nil)
        return found
    }
    @objc private func noteFirstResponder() { UIResponder.found = self }
}

private struct ArrowSteps: ViewModifier {
    let focused: Bool?
    let enabled: Bool
    let commit: () -> Void
    let step: (Int) -> Bool
    @FocusState private var mine: Bool
    @State private var pending: Task<Void, Never>?

    func body(content: Content) -> some View {
        Group { if focused == nil { content.focused($mine) } else { content } }
            .onKeyPress(keys: [.upArrow, .downArrow], phases: [.down, .repeat]) { k in
                guard enabled, k.modifiers.isDisjoint(with: [.command, .control, .option]) else { return .ignored }
                return go((k.key == .upArrow ? 1 : -1) * (k.modifiers.contains(.shift) ? 10 : 1)) ? .handled : .ignored
            }
            .overlay { if focused ?? mine, enabled { WheelSteps { _ = go($0) } } }
    }

    private func go(_ n: Int) -> Bool {
        guard step(n) else { return false }
        pending?.cancel()
        pending = Task {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled { commit() }
        }
        return true
    }
}

/// The same for a UIKit number field.
final class StepTextField: UITextField {
    /// After a step (the text is already changed).
    var stepped: () -> Void = {}
    override var keyCommands: [UIKeyCommand]? {
        let keys: [(String, UIKeyModifierFlags)] = [(UIKeyCommand.inputUpArrow, []), (UIKeyCommand.inputDownArrow, []),
                                                    (UIKeyCommand.inputUpArrow, .shift), (UIKeyCommand.inputDownArrow, .shift)]
        let c = keys.map { key, mods -> UIKeyCommand in
            let k = UIKeyCommand(input: key, modifierFlags: mods, action: #selector(stepKey))
            k.wantsPriorityOverSystemBehavior = true
            return k
        }
        return (super.keyCommands ?? []) + c
    }
    @objc func stepKey(_ k: UIKeyCommand) {
        let n = (k.input == UIKeyCommand.inputUpArrow ? 1 : -1) * (k.modifierFlags.contains(.shift) ? 10 : 1)
        guard let t = NumberStep.next(text ?? "", steps: n, by: .lastDigit) else { return }
        text = t
        NSObject.cancelPreviousPerformRequests(withTarget: self, selector: #selector(settle), object: nil)
        perform(#selector(settle), with: nil, afterDelay: 0.35)
    }
    @objc private func settle() { stepped() }
}

/// The wheel (or two fingers on a trackpad) over the field; touches and clicks pass through to the field.
private struct WheelSteps: UIViewRepresentable {
    let step: (Int) -> Void
    func makeUIView(context: Context) -> WheelStepView { WheelStepView() }
    func updateUIView(_ v: WheelStepView, context: Context) { v.step = step }
}

final class WheelStepView: UIView, UIGestureRecognizerDelegate {
    var step: (Int) -> Void = { _ in }
    private var rest: CGFloat = 0
    override init(frame: CGRect) {
        super.init(frame: frame)
        let pan = UIPanGestureRecognizer(target: self, action: #selector(scrolled))
        pan.allowedScrollTypesMask = .all
        pan.allowedTouchTypes = []
        addGestureRecognizer(pan)
    }
    required init?(coder: NSCoder) { nil }

    override func hitTest(_ p: CGPoint, with event: UIEvent?) -> UIView? { event?.type == .scroll ? super.hitTest(p, with: event) : nil }

    @objc private func scrolled(_ g: UIPanGestureRecognizer) {
        if g.state == .began { rest = 0 }
        scroll(g.translation(in: self).y)
        g.setTranslation(.zero, in: self)
    }
    /// Ten points of scrolling are one step; the wheel turned away from the hand counts up.
    func scroll(_ dy: CGFloat) {
        rest += dy
        let n = Int(rest / 10)
        if n != 0 { rest -= CGFloat(n) * 10; step(n) }
    }
}

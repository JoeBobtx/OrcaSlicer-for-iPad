import SwiftUI
import UIKit

// T74: what a mouse, a trackpad or a hovering Apple Pencil adds to the panels. The desktop highlights the button under the
// pointer and shows its tooltip after a moment; on iPadOS a `.plain` button does neither, and `.help` shows nothing.

/// `.plain` with the pointer's highlight: the look and the disabled dimming stay as they are.
struct PointerPlainButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Styled(configuration: configuration) }

    private struct Styled: View {
        let configuration: PrimitiveButtonStyleConfiguration
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            Button(configuration).buttonStyle(RoomButtonStyle(enabled: enabled))   // T76: a 44 pt target
                .contentShape(.hoverEffect, RoundedRectangle(cornerRadius: 6))
                .hoverEffect(.highlight, isEnabled: enabled)
        }
    }
}

extension PrimitiveButtonStyle where Self == PointerPlainButtonStyle {
    /// A plain button that lights up under the pointer.
    static var pointer: PointerPlainButtonStyle { PointerPlainButtonStyle() }
}

extension View {
    /// The desktop's tooltip: shown under the control once the pointer has rested on it, read out as a hint by VoiceOver.
    @ViewBuilder func tip(_ text: String) -> some View {
        if text.isEmpty { self } else { modifier(TipModifier(text: text)) }
    }
}

struct TipModifier: ViewModifier {
    let text: String
    @State private var over: Bool
    /// `over` true from the start is for the scripted flow: nothing inside the app can move the pointer.
    init(text: String, over: Bool = false) { self.text = text; _over = State(initialValue: over) }
    func body(content: Content) -> some View {
        content
            .accessibilityHint(text)
            .onHover { over = $0 }
            .background { if over { TipAnchor(text: text).allowsHitTesting(false).accessibilityHidden(true) } }
    }
}

/// Lives only while the pointer is over the control, so 90 tooltips cost nothing until then. It knows the window and the
/// control's frame, which a SwiftUI hover does not.
private struct TipAnchor: UIViewRepresentable {
    let text: String
    func makeUIView(context: Context) -> TipAnchorView { TipAnchorView() }
    func updateUIView(_ v: TipAnchorView, context: Context) { v.text = text }
    static func dismantleUIView(_ v: TipAnchorView, coordinator: ()) { TipCenter.shared.leave(v) }
}

final class TipAnchorView: UIView {
    var text = ""
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { TipCenter.shared.leave(self) } else { TipCenter.shared.enter(self) { [weak self] in self?.text ?? "" } }
    }
}

/// One tooltip at a time, above everything around the control, never taking a touch.
@MainActor final class TipCenter {
    static let shared = TipCenter()
    static let delay = 0.7
    private weak var owner: UIView?
    private var wait: Task<Void, Never>?
    private(set) var label: TipLabel?

    func enter(_ v: UIView, text: @escaping () -> String) {
        hide()
        owner = v
        // Moving along a toolbar shows the next tooltip at once, as on the Mac.
        let pause = Date().timeIntervalSince(lastShown) < 0.5 ? 0.05 : Self.delay
        wait = Task { [weak self, weak v] in
            try? await Task.sleep(for: .seconds(pause))
            guard !Task.isCancelled, let self, let v, self.owner === v else { return }
            self.show(text(), for: v)
        }
    }

    func leave(_ v: UIView) { if owner === v { hide() } }

    private var lastShown = Date.distantPast

    func hide() {
        wait?.cancel(); wait = nil; owner = nil
        if let l = label { lastShown = Date(); l.removeFromSuperview(); label = nil }
    }

    private func show(_ text: String, for v: UIView) {
        guard let w = v.window, !text.isEmpty else { return }
        // The outermost view turned the same way as the control: the window and its own containers can be in the panel's
        // portrait coordinates while the app's views are turned.
        var top = v, up = v.superview
        while let u = up, u !== w {
            let a = v.convert(CGPoint.zero, to: u), b = v.convert(CGPoint(x: 10, y: 0), to: u)
            if b.x - a.x > 1, abs(b.y - a.y) < 0.01 { top = u }
            up = u.superview
        }
        let l = TipLabel(text)
        let room = top.bounds.inset(by: top.safeAreaInsets).insetBy(dx: 6, dy: 6), at = v.convert(v.bounds, to: top)
        let size = l.fit(min(340, room.width))
        var o = CGPoint(x: at.midX - size.width / 2, y: at.maxY + 6)
        if o.y + size.height > room.maxY { o.y = at.minY - 6 - size.height }   // no room below: above the control
        o.x = max(room.minX, min(o.x, room.maxX - size.width))
        o.y = max(room.minY, min(o.y, room.maxY - size.height))
        l.frame = CGRect(origin: o, size: size)
        top.addSubview(l)
        label = l
    }
}

final class TipLabel: UIView {
    let text: String
    private let label = UILabel()

    init(_ text: String) {
        self.text = text
        super.init(frame: .zero)
        label.text = text
        label.numberOfLines = 0
        label.font = .systemFont(ofSize: 12)
        label.textColor = .label
        addSubview(label)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 6
        layer.borderWidth = 0.5
        layer.borderColor = UIColor.separator.cgColor
        layer.shadowOpacity = 0.25; layer.shadowRadius = 5; layer.shadowOffset = CGSize(width: 0, height: 2)
        accessibilityIdentifier = "tooltip"
    }
    required init?(coder: NSCoder) { nil }

    func fit(_ width: CGFloat) -> CGSize {
        let s = label.sizeThatFits(CGSize(width: width - 16, height: .greatestFiniteMagnitude))
        return CGSize(width: ceil(min(s.width, width - 16)) + 16, height: ceil(s.height) + 10)
    }
    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 8, dy: 5)
    }
    /// Every touch passes through, and the first one takes the tooltip away (a click hides it on the desktop too).
    override func hitTest(_ p: CGPoint, with event: UIEvent?) -> UIView? {
        if event?.type == .touches { DispatchQueue.main.async { TipCenter.shared.hide() } }
        return nil
    }
}

extension UIButton {
    /// The same highlight and tooltip for a UIKit button.
    func pointerTip(_ text: String) {
        isPointerInteractionEnabled = true
        accessibilityHint = text
        if let h = gestureRecognizers?.compactMap({ $0 as? TipHover }).first { h.text = text } else { addGestureRecognizer(TipHover(text)) }
    }
}

final class TipHover: UIHoverGestureRecognizer {
    var text: String
    init(_ text: String) {
        self.text = text
        super.init(target: nil, action: nil)
        addTarget(self, action: #selector(moved))
        cancelsTouchesInView = false
    }
    @objc private func moved() {
        guard let v = view else { return }
        switch state {
        case .began: TipCenter.shared.enter(v) { [weak self] in self?.text ?? "" }
        case .ended, .cancelled, .failed: TipCenter.shared.leave(v)
        default: break
        }
    }
}

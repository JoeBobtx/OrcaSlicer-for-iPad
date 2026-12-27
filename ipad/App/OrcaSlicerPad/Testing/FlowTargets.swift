import SwiftUI
import UIKit

/// Where the scripted flow's SwiftUI controls are, for SyntheticTouch. SwiftUI builds no accessibility tree
/// unless an assistive technology runs, and its `.global` space starts at the hosting view (not the window), so
/// each marked control carries a tiny UIKit probe view laid out over it: UIKit converts that view's bounds into
/// any other view's coordinates, whatever hosting controller, transform or rotation lies between.
@MainActor final class FlowTargets {
    static let shared = FlowTargets()
    private let probes = NSMapTable<NSString, UIView>.strongToWeakObjects()
    private let all = NSHashTable<FlowProbeView>.weakObjects()

    /// The control's probe: the last one recorded, or another that is really drawn when that one is not (a Form keeps a
    /// removed or changed row's hidden cell, whose probe may have been updated last).
    private func probe(_ id: String) -> UIView? {
        let last = probes.object(forKey: id as NSString)
        if let last, Self.isShown(last) { return last }
        return all.allObjects.first { $0.id == id && Self.isShown($0) } ?? last
    }

    private static func isShown(_ p: UIView) -> Bool {
        guard p.window != nil else { return false }
        var v: UIView? = p
        while let x = v { if x.isHidden || x.alpha < 0.01 { return false }; v = x.superview }
        return true
    }
    /// The marked controls' own actions (a Button's closure), for `activate`.
    private var actions: [String: () -> Void] = [:]

    /// The control's frame in `view`, or nil when it is not on screen.
    func frame(_ id: String, in view: UIView) -> CGRect? {
        // `view` may be the window itself (a sheet's controls are outside the main view), whose own `window` is nil.
        guard let p = probe(id), p.window != nil, p.window === ((view as? UIWindow) ?? view.window),
              p.bounds.width > 0, p.bounds.height > 0 else { return nil }
        return view.convert(p.bounds, from: p)
    }

    /// Whether the control is really drawn: a List keeps the cells of removed rows hidden in its window.
    func isDrawn(_ id: String, in view: UIView) -> Bool {
        guard frame(id, in: view) != nil, let p = probe(id) else { return false }
        return Self.isShown(p)
    }

    /// Whether the hit test at `p` (in `view`) lands in a view that holds the control's probe: on screen, not covered.
    func isUncovered(_ id: String, at p: CGPoint, in view: UIView) -> Bool {
        guard let probe = self.probe(id), let hit = view.hitTest(p, with: nil) else { return false }
        // The hosting view the control is drawn in: the hit must land in it (not on whatever lies behind).
        var host: UIView? = probe.superview
        while let h = host, !String(describing: type(of: h)).contains("HostingView") { host = h.superview }
        guard let host else { return false }
        return probe.isDescendant(of: hit) && hit.isDescendant(of: host)
    }

    /// Scrolls the control's enclosing scroll view (a Form's list) so the control shows; false when it is not in one.
    @discardableResult
    func scrollIntoView(_ id: String) -> Bool {
        guard let p = probe(id), p.window != nil else { return false }
        var v: UIView? = p.superview
        while let x = v, !(x is UIScrollView) { v = x.superview }
        guard let sv = v as? UIScrollView else { return false }
        sv.scrollRectToVisible(sv.convert(p.bounds, from: p).insetBy(dx: 0, dy: -40), animated: false)
        sv.layoutIfNeeded()
        return true
    }

    /// `scrollIntoView` for a row a Form has not built yet (it builds only those near its visible part, so a row further
    /// down has no probe): steps the front-most sheet's list from its top until the control is drawn.
    @discardableResult
    func reveal(_ id: String, in w: UIWindow) async -> Bool {
        if scrollIntoView(id) {
            try? await Task.sleep(for: .milliseconds(120))
            if isDrawn(id, in: w) { return true }
        }
        var top = w.rootViewController
        while let p = top?.presentedViewController { top = p }
        func all(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(all) }
        guard let root = top?.view, let sv = all(root).compactMap({ $0 as? UIScrollView })
            .filter({ $0.window != nil && $0.contentSize.height > $0.bounds.height + 1 })
            .max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }) else { return isDrawn(id, in: w) }
        var y = -sv.adjustedContentInset.top
        for _ in 0..<60 {
            sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: y), animated: false)
            sv.layoutIfNeeded()
            try? await Task.sleep(for: .milliseconds(120))
            if isDrawn(id, in: w) { scrollIntoView(id); return true }
            let bottom = sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom   // grows as rows are built
            if y >= bottom { return false }
            y = min(bottom, y + max(44, sv.bounds.height * 0.5))
        }
        return false
    }

    /// Runs the control's own action; false when it has none or is not on screen.
    func activate(_ id: String) -> Bool {
        guard probe(id)?.window != nil, let a = actions[id] else { return false }
        a()
        return true
    }

    fileprivate func record(_ id: String, _ v: UIView, _ action: (() -> Void)?) {
        probes.setObject(v, forKey: id as NSString)
        if let p = v as? FlowProbeView { all.add(p) }
        if let action { actions[id] = action }
    }
    fileprivate func forget(_ id: String, _ v: UIView) {
        if probes.object(forKey: id as NSString) === v { probes.removeObject(forKey: id as NSString) }
    }
}

private final class FlowProbeView: UIView {
    var id = ""
    var action: (() -> Void)?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { FlowTargets.shared.record(id, self, action) } else { FlowTargets.shared.forget(id, self) }
    }
}

private struct FlowProbe: UIViewRepresentable {
    let id: String
    let action: (() -> Void)?
    func makeUIView(context: Context) -> FlowProbeView {
        let v = FlowProbeView()
        v.id = id
        v.action = action
        v.isUserInteractionEnabled = false
        v.isAccessibilityElement = false
        return v
    }
    func updateUIView(_ v: FlowProbeView, context: Context) {
        if v.id != id { FlowTargets.shared.forget(v.id, v); v.id = id }
        v.action = action
        if v.window != nil { FlowTargets.shared.record(id, v, action) }
    }
}

extension View {
    /// Marks a control for the scripted flow (accessibility identifier plus its on-screen frame); `action` is the
    /// control's own action, which the flow runs in place of a finger.
    func flowTarget(_ id: String, _ action: (() -> Void)? = nil) -> some View {
        accessibilityIdentifier(id).background(FlowProbe(id: id, action: action).allowsHitTesting(false))
    }

    /// Only the on-screen frame for the scripted flow (no accessibility identifier, which a container would hand down
    /// to its controls).
    func flowFrame(_ id: String) -> some View {
        background(FlowProbe(id: id, action: nil).allowsHitTesting(false))
    }
}

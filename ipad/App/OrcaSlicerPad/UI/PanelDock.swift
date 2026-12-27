import Combine
import UIKit

/// T77: where a tool's panel stands on the canvas (Docs/UI-ADAPTATION.md): at the top left in a wide window; in
/// portrait and in a narrow window at the bottom, at most 60 % of the canvas high, so that the model stays in sight
/// above it and the hand does not cover it. There it is clear of the view cube and the plate bar, the notices move
/// above it, and it rises with the on-screen keyboard.
@MainActor final class PanelDock {
    let panel: UIView, notices: UIView
    private let win: WindowModel
    private var high: [NSLayoutConstraint] = [], low: [NSLayoutConstraint] = []
    private let leading: NSLayoutConstraint, lift: NSLayoutConstraint
    private let moved: (Bool) -> Void
    private var watch: AnyCancellable?
    private(set) var isLow: Bool?
    private weak var canvas: CanvasView?
    private var small = false
    private var clearing: Task<Void, Never>?

    init(_ panel: UIView, notices: UIView, in view: UIView, canvas: CanvasView, win: WindowModel, moved: @escaping (Bool) -> Void) {
        self.panel = panel
        self.notices = notices
        self.win = win
        self.canvas = canvas
        self.moved = moved
        let safe = view.safeAreaLayoutGuide
        leading = panel.leadingAnchor.constraint(equalTo: safe.leadingAnchor, constant: 12)
        lift = notices.bottomAnchor.constraint(lessThanOrEqualTo: panel.topAnchor, constant: -8)
        high = [
            panel.topAnchor.constraint(equalTo: safe.topAnchor, constant: 10),
            panel.bottomAnchor.constraint(lessThanOrEqualTo: safe.bottomAnchor, constant: -10),
        ]
        let rest = panel.bottomAnchor.constraint(equalTo: safe.bottomAnchor, constant: -62)
        rest.priority = UILayoutPriority(999)
        low = [
            rest,
            panel.bottomAnchor.constraint(lessThanOrEqualTo: view.keyboardLayoutGuide.topAnchor, constant: -8),
            panel.topAnchor.constraint(greaterThanOrEqualTo: safe.topAnchor, constant: 10),
            panel.heightAnchor.constraint(lessThanOrEqualTo: safe.heightAnchor, multiplier: 0.6),
        ]
        leading.isActive = true
        NSLayoutConstraint.activate(high)
        watch = win.$gizmo.combineLatest(win.$tab).sink { [weak self] g, tab in self?.raise(g != nil && tab == .prepare) }
    }

    private func raise(_ open: Bool) {
        lift.isActive = open && isLow == true
        // in a narrow window the notices would cover the little room above the panel: they wait for the tool to close
        notices.isHidden = lift.isActive && small
        clearing?.cancel()
        if lift.isActive { clearing = Task { [weak self] in await self?.clear() } }
    }

    /// The view moves, in about a third of a second, until the selected model is clear of the panel at the bottom.
    private func clear() async {
        try? await Task.sleep(for: .milliseconds(250))   // the panel's rows arrive with the tool's state
        for _ in 0..<60 {
            guard !Task.isCancelled, let canvas, let view = panel.superview, panel.frame.height > 0 else { return }
            let safe = view.safeAreaLayoutGuide.layoutFrame
            let top = view.convert(CGPoint(x: 0, y: safe.minY + 8), to: canvas).y
            let bottom = view.convert(CGPoint(x: 0, y: panel.frame.minY - 8), to: canvas).y
            guard canvas.viewport.revealSelection(top: top, bottom: bottom, share: 0.2) else { return }
            canvas.setNeedsRedraw()
            try? await Task.sleep(for: .milliseconds(16))
        }
    }

    /// `window` decides between the two places, the canvas' own width how far the panel stands from its left edge.
    func layout(window: CGSize, canvas: CGFloat) {
        guard window.width > 0 else { return }
        let l = window.height > window.width || window.width < 820
        let x: CGFloat = l && canvas >= 640 ? 150 : 12   // beside the view cube where there is room
        if leading.constant != x { leading.constant = x }
        let s = canvas < 640
        guard l != isLow || s != small else { return }
        small = s
        guard l != isLow else { return raise(win.gizmo != nil && win.tab == .prepare) }
        isLow = l
        NSLayoutConstraint.deactivate(l ? high : low)
        NSLayoutConstraint.activate(l ? low : high)
        raise(win.gizmo != nil && win.tab == .prepare)
        moved(l)
        let win = self.win
        DispatchQueue.main.async { if win.panelLow != l { win.panelLow = l } }   // not inside a layout pass
    }
}

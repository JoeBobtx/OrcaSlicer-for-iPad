import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// T37: an object or part row of the object list that can be dragged (CoreMenuHost's UIKit view).
final class RowHostView: UIView {
    /// The row as the core names it (nil: this row does not drag).
    var dragRow: ListRow?
    /// Read at the press (CoreMenuHost's `active`: not in Preview, not while the row's name is edited).
    var dragEnabled: @MainActor () -> Bool = { false }
}

/// The row drag's press: a finger held still for `hold` and then moved lifts the row. No timer: the press begins on
/// the first move after the hold, so a press held still stays the context menu's and a quick release stays the row's
/// SwiftUI tap; an early move (the list's scrolling) fails it.
final class RowPressRecognizer: UIGestureRecognizer {
    var hold: TimeInterval = 0.35
    private(set) var startPoint = CGPoint.zero
    private var t0: TimeInterval = 0

    override func touchesBegan(_ t: Set<UITouch>, with e: UIEvent) {
        guard t.count == 1, numberOfTouches <= 1, let touch = t.first else { state = .failed; return }
        startPoint = touch.location(in: nil); t0 = ProcessInfo.processInfo.systemUptime
    }

    override func touchesMoved(_ t: Set<UITouch>, with e: UIEvent) {
        guard let touch = t.first else { return }
        let p = touch.location(in: nil), d = hypot(p.x - startPoint.x, p.y - startPoint.y)
        let held = ProcessInfo.processInfo.systemUptime - t0 >= hold
        switch state {
        case .possible:
            if held, d > 6 { state = .began } else if !held, d > 10 { state = .failed }
        case .began, .changed: state = .changed
        default: break
        }
    }

    override func touchesEnded(_ t: Set<UITouch>, with e: UIEvent) {
        state = state == .began || state == .changed ? .ended : .failed
    }

    override func touchesCancelled(_ t: Set<UITouch>, with e: UIEvent) {
        state = state == .began || state == .changed ? .cancelled : .failed
    }

}

/// T37: the object list's row drag and drop (2.5.1 ObjectList::OnBeginDrag / OnDropPossible / OnDrop on the core's
/// `list.can_drop` / `list.drop`). A press held 0.35 s and then moved a few points lifts the row: the row dims,
/// a copy follows the finger, and the row under the finger shows as the drop target only when the core's `can_drop`
/// allows it. The release over an allowed row sends `list.drop` (one undo step "Object order changed"); anywhere else,
/// or over the dragged row itself, nothing is sent. A press held still opens the row's menu as before, and a tap stays
/// the row's tap (RowPressRecognizer begins only on a move after the hold, alongside the menu's own recognizers, never
/// with the list's scrolling).
@MainActor final class ListRowDrag: NSObject, UIGestureRecognizerDelegate {
    static let shared = ListRowDrag()

    /// A release over a row (test probe): `sent` = list.drop went out, `dropped` = the core's answer.
    struct Drop { var from: ListRow; var to: ListRow; var sent: Bool; var dropped: Bool }

    /// A row is lifted (CoreMenuHost shows no menu meanwhile).
    private(set) var dragging = false
    /// The row shown as the drop target (can_drop said yes), and every can_drop answer of the current drag.
    private(set) var highlighted: ListRow?
    private(set) var answers: [ListRow: Bool] = [:]
    private(set) var lastDrop: Drop?

    private weak var source: RowHostView?
    private weak var targetView: RowHostView?
    private var target: ListRow?
    private var snapshot: UIView?
    private var start = CGPoint.zero, snapStart = CGPoint.zero
    private var pending: [ListRow: Task<Bool, Never>] = [:]

    func attach(to v: RowHostView) {
        let g = RowPressRecognizer(target: self, action: #selector(press(_:)))
        g.name = "list-row-drag"
        g.delegate = self
        v.addGestureRecognizer(g)
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let v = g.view as? RowHostView, v.dragRow != nil, v.dragEnabled(), let app = AppModel.shared else { return false }
        return !app.engine.isMock
    }

    /// Alongside the context menu interactions' press observers (the row's own and the list's, which begin first);
    /// never with a pan (the list's scrolling, the split view's column swipe): a scroll that started first keeps the
    /// touch, and a lifted row stops the list from scrolling.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        !(other is UIPanGestureRecognizer)
    }

    @objc private func press(_ g: RowPressRecognizer) {
        guard let v = g.view as? RowHostView, let w = v.window else { finish(); return }
        let p = g.location(in: w)
        switch g.state {
        case .began:
            start = g.startPoint; source = v
            lift(v, in: w)
            follow(p, in: w)
        case .changed:
            if dragging { follow(p, in: w) }
        case .ended:
            if dragging { release(at: p, in: w) }
            finish()
        default:
            finish()
        }
    }

    private func lift(_ v: RowHostView, in w: UIWindow) {
        dragging = true
        answers = [:]; pending = [:]; highlighted = nil; target = nil; targetView = nil
        var up: UIView? = v
        while let u = up { u.interactions.compactMap { $0 as? UIContextMenuInteraction }.forEach { $0.dismissMenu() }; up = u.superview }
        // The row's own menu interaction asked for its menu at the touch-down (before the lift), so a finger brought back
        // over the row and held there would open the menu over the drag: its recognizers (every one on the row but the
        // drag's) are cancelled for this touch by turning them off and on (a later press opens the menu as before).
        for g in v.gestureRecognizers ?? [] where !(g is RowPressRecognizer) && g.isEnabled { g.isEnabled = false; g.isEnabled = true }
        if let s = v.snapshotView(afterScreenUpdates: false) {
            s.frame = v.convert(v.bounds, to: w)
            s.isUserInteractionEnabled = false
            s.alpha = 0.9
            s.layer.shadowColor = UIColor.black.cgColor
            s.layer.shadowOpacity = 0.25; s.layer.shadowRadius = 8; s.layer.shadowOffset = CGSize(width: 0, height: 3)
            w.addSubview(s)
            snapshot = s; snapStart = s.center
        }
        v.alpha = 0.45
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
    }

    /// The copy follows the finger; the row under it becomes the target (ObjectList::OnDropPossible).
    private func follow(_ p: CGPoint, in w: UIWindow) {
        snapshot?.center = CGPoint(x: snapStart.x + p.x - start.x, y: snapStart.y + p.y - start.y)
        var hit = w.hitTest(p, with: nil)
        while let h = hit, !(h is RowHostView) { hit = h.superview }
        let tv = (hit as? RowHostView).flatMap { $0 === source || $0.dragRow == nil || $0.dragRow == source?.dragRow ? nil : $0 }
        if tv === targetView, tv?.dragRow == target { return }
        unhighlight()
        targetView = tv; target = tv?.dragRow
        guard let tv, let to = tv.dragRow, let from = source?.dragRow else { return }
        let task = verdict(from, to)
        Task { @MainActor in
            let ok = await task.value
            if ok, self.dragging, self.targetView === tv, self.target == to { self.highlight(tv, to) }
        }
    }

    /// can_drop for this target, asked once per drag.
    private func verdict(_ from: ListRow, _ to: ListRow) -> Task<Bool, Never> {
        if let t = pending[to] { return t }
        let t = Task { @MainActor () -> Bool in
            guard let app = AppModel.shared else { return false }
            let r = (try? await app.engine.call(Cmd.listCanDrop, ["from": from.json, "to": to.json])) ?? [:]
            let ok = JSON.bool(r, "result")
            self.answers[to] = ok
            return ok
        }
        pending[to] = t
        return t
    }

    /// ObjectList::OnDrop: only over another row that can_drop allows (never the dragged row itself).
    private func release(at p: CGPoint, in w: UIWindow) {
        follow(p, in: w)
        guard let from = source?.dragRow, let to = target, to != from, let app = AppModel.shared else { return }
        let task = verdict(from, to)
        Task { @MainActor in
            guard await task.value else { self.lastDrop = Drop(from: from, to: to, sent: false, dropped: false); return }
            let r = await app.run(Cmd.listDrop, ["from": from.json, "to": to.json])
            self.lastDrop = Drop(from: from, to: to, sent: true, dropped: JSON.bool(r ?? [:], "dropped"))
        }
    }

    private func highlight(_ v: RowHostView, _ row: ListRow) {
        highlighted = row
        v.layer.borderWidth = 2
        v.layer.borderColor = UIColor(Theme.accent).cgColor
        v.layer.cornerRadius = 6
        v.backgroundColor = UIColor(Theme.accent).withAlphaComponent(0.15)
    }

    private func unhighlight() {
        if let v = targetView { v.layer.borderWidth = 0; v.backgroundColor = nil }
        highlighted = nil
    }

    private func finish() {
        unhighlight()
        snapshot?.removeFromSuperview(); snapshot = nil
        source?.alpha = 1
        dragging = false; source = nil; targetView = nil; target = nil
    }
}

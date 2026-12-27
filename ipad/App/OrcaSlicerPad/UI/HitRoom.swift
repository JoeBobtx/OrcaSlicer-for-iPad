import Combine
import SwiftUI
import UIKit

// T76: Docs/UI-ADAPTATION.md "Density": controls are drawn smaller than 44 pt, the finger's target is not. Every pointer
// button (PointerStyle.swift) takes the empty room around it, up to 44 x 44 pt, and never a neighbour's: two buttons side
// by side share the gap between them. With a pointer (Mac density) the target is the drawn size.

/// A rectangle that reaches past the control's own bounds.
struct RoomShape: Shape {
    var grow = EdgeInsets()
    func path(in r: CGRect) -> Path {
        Path(CGRect(x: r.minX - grow.leading, y: r.minY - grow.top,
                    width: r.width + grow.leading + grow.trailing, height: r.height + grow.top + grow.bottom))
    }
}

/// A system button in a panel: small under a pointer, the system's regular size under a finger.
private struct SmallControl: ViewModifier {
    @ObservedObject private var density = DensityModel.shared
    func body(content: Content) -> some View { content.controlSize(density.current.controlSize) }
}
/// Room around a small control in a crowded row: only with touch, so that its target finds its 44 pt.
private struct FingerRoom: ViewModifier {
    let w: CGFloat, h: CGFloat
    @ObservedObject private var density = DensityModel.shared
    func body(content: Content) -> some View {
        content.padding(.horizontal, density.current.isMac ? 0 : w).padding(.vertical, density.current.isMac ? 0 : h)
    }
}
extension View {
    /// `w` and `h` points more on each side with touch.
    func fingerRoom(w: CGFloat = 0, h: CGFloat = 0) -> some View { modifier(FingerRoom(w: w, h: h)) }
    func smallControl() -> some View { modifier(SmallControl()) }
}

/// `.plain`'s look with the grown target. A ButtonStyle, not a rebuilt Button: a Menu keeps opening its menu.
struct RoomButtonStyle: ButtonStyle {
    let enabled: Bool
    func makeBody(configuration: Configuration) -> some View { Body(label: configuration.label, look: enabled ? (configuration.isPressed ? 0.5 : 1) : Self.disabledLook) }
    /// What `.plain` does to a disabled label (measured by flow group t76).
    static let disabledLook = 0.5

    private struct Body<L: View>: View {
        let label: L
        let look: Double
        @State private var grow = EdgeInsets()
        var body: some View {
            label.opacity(look)
                .contentShape(.interaction, RoomShape(grow: grow))
                .background(HitProbe(grow: $grow).allowsHitTesting(false).accessibilityHidden(true))
        }
    }
}

private struct HitProbe: UIViewRepresentable {
    @Binding var grow: EdgeInsets
    func makeUIView(context: Context) -> HitProbeView { HitProbeView() }
    func updateUIView(_ v: HitProbeView, context: Context) { v.set = { grow = $0 } }
    static func dismantleUIView(_ v: HitProbeView, coordinator: ()) { v.set = nil; HitRoom.shared.changed() }
}

final class HitProbeView: UIView {
    var set: ((EdgeInsets) -> Void)?
    fileprivate(set) var grow = EdgeInsets()
    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        HitRoom.shared.add(self)
    }
    required init?(coder: NSCoder) { nil }
    override func didMoveToWindow() { super.didMoveToWindow(); HitRoom.shared.changed() }
    override func layoutSubviews() { super.layoutSubviews(); HitRoom.shared.changed() }

    /// The hosting view the button is drawn in: a touch reaches the button only inside it.
    var host: UIView? {
        var v = superview
        while let x = v, !String(describing: type(of: x)).contains("HostingView") { v = x.superview }
        return v
    }
}

/// Shares out the room, a moment after the buttons of a window were laid out.
@MainActor final class HitRoom {
    static let shared = HitRoom()
    static let target: CGFloat = 44
    private let probes = NSHashTable<HitProbeView>.weakObjects()
    private var due: Task<Void, Never>?
    private var density: AnyCancellable?

    func add(_ v: HitProbeView) {
        probes.add(v)
        if density == nil {
            density = DensityModel.shared.$current.map(\.isMac).removeDuplicates().dropFirst().sink { [weak self] _ in self?.changed() }
        }
    }

    func changed() {
        guard due == nil else { return }
        due = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self else { return }
            self.due = nil
            self.share()
        }
    }

    struct Button { let view: HitProbeView; let frame: CGRect; let host: UIView }

    /// The buttons on screen, each in its hosting view's coordinates.
    func buttons() -> [Button] {
        probes.allObjects.compactMap { v in
            guard v.window != nil, v.set != nil, !v.bounds.isEmpty, let h = v.host else { return nil }
            return Button(view: v, frame: h.convert(v.bounds, from: v), host: h)
        }
    }

    private func share() {
        let mac = DensityModel.shared.current.isMac
        for (_, group) in Dictionary(grouping: buttons(), by: { ObjectIdentifier($0.host) }) {
            // Fields, switches, sliders and steppers are UIKit's: they keep their own room too.
            let others = mac ? [] : Self.controls(in: group[0].host)
            for (i, b) in group.enumerated() {
                var g = EdgeInsets()
                if !mac, b.frame.width < Self.target || b.frame.height < Self.target {
                    g = Self.room(for: b.frame, among: group.indices.filter { $0 != i }.map { group[$0].frame } + others)
                }
                if g != b.view.grow { b.view.grow = g; b.view.set?(g) }
            }
        }
    }

    private static func controls(in host: UIView) -> [CGRect] {
        var out: [CGRect] = []
        func walk(_ v: UIView) {
            for s in v.subviews where !s.isHidden && s.alpha > 0.01 {
                if s is UIControl { out.append(host.convert(s.bounds, from: s)) } else { walk(s) }
            }
        }
        walk(host)
        return out
    }

    /// How far a button may reach on each side: to 44 pt in all, to the middle of the gap where a neighbour lies (the
    /// whole gap when that one needs none of it). What one side cannot give the other side takes.
    static func room(for f: CGRect, among near: [CGRect]) -> EdgeInsets {
        let wantX = max(0, target - f.width), wantY = max(0, target - f.height)
        var left = wantX, right = wantX, up = wantY, down = wantY
        // A row that holds the button, or an icon inside it, is no neighbour.
        let near = near.filter { !$0.insetBy(dx: -1, dy: -1).contains(f) && !f.insetBy(dx: -1, dy: -1).contains($0) }
        for n in near {
            let shareX = n.width < target ? 0.5 : 1, shareY = n.height < target ? 0.5 : 1
            let besideY = n.maxY > f.minY + 0.5 && n.minY < f.maxY - 0.5, besideX = n.maxX > f.minX + 0.5 && n.minX < f.maxX - 0.5
            if besideY, !besideX {
                if n.midX < f.midX { left = min(left, max(0, f.minX - n.maxX) * shareX) } else { right = min(right, max(0, n.minX - f.maxX) * shareX) }
            } else if besideX, !besideY {
                if n.midY < f.midY { up = min(up, max(0, f.minY - n.maxY) * shareY) } else { down = min(down, max(0, n.minY - f.maxY) * shareY) }
            }
        }
        func split(_ want: CGFloat, _ a: CGFloat, _ b: CGFloat) -> (CGFloat, CGFloat) {
            var x = min(a, want / 2), y = min(b, want / 2)
            x = min(a, max(x, want - y)); y = min(b, max(y, want - x))
            return (x, y)
        }
        var (l, r) = split(wantX, left, right)
        let (u, d) = split(wantY, up, down)
        // A neighbour across the corner: the target's corner must not reach over it.
        for n in near {
            let t = CGRect(x: f.minX - l, y: f.minY - u, width: f.width + l + r, height: f.height + u + d)
            guard t.insetBy(dx: 0.5, dy: 0.5).intersects(n), !f.intersects(n) else { continue }
            if n.midX < f.midX { l = min(l, max(0, f.minX - n.maxX)) } else { r = min(r, max(0, n.minX - f.maxX)) }
        }
        return EdgeInsets(top: u, leading: l, bottom: d, trailing: r)
    }
}

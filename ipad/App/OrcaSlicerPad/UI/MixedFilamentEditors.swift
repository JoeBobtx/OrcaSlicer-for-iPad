import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

/// T68: the drawn parts of the Mixed Filament sheet (MixedFilamentDialog.cpp, desktop 2.5.1): the ratio triangle for
/// three materials, the gradient curve editor for two, and the "Mixing Recommendations" swatches. The colours and the
/// curve's shape come from the core (mixed.triangle, mixed.curve, mixed.lerp, mixed.blend), the rules are the dialog's.

/// One point of the gradient curve: height 0...1, material 1's share, the tangents (nil: automatic, the core's NaN).
struct CurvePoint: Equatable {
    var x: Double, y: Double
    var mIn: Double?, mOut: Double?

    init(x: Double, y: Double, mIn: Double? = nil, mOut: Double? = nil) { self.x = x; self.y = y; self.mIn = mIn; self.mOut = mOut }
    init?(json a: [Any]) {
        guard a.count > 1, let x = (a[0] as? NSNumber)?.doubleValue, let y = (a[1] as? NSNumber)?.doubleValue else { return nil }
        self.init(x: x, y: y, mIn: a.count > 2 ? (a[2] as? NSNumber)?.doubleValue : nil, mOut: a.count > 3 ? (a[3] as? NSNumber)?.doubleValue : nil)
    }
    var json: [Any] { [x, y, mIn.map { $0 as Any } ?? NSNull(), mOut.map { $0 as Any } ?? NSNull()] }
}

struct Recommendation: Identifiable, Equatable {
    let id: Int
    let components: [Int], ratios: [Int]
    let color: String, name: String
}

extension MixedFilamentModel {
    // MARK: The triangle (apply_dragged_triangle_ratio)

    /// Barycentric weights to percentages: whole numbers, each at least 10, sum 100.
    static func triangleRatios(_ w: [Double]) -> [Int] {
        let a = Int(w[0] * 100 + 0.5), b = Int(w[1] * 100 + 0.5)
        var r = [a, b, min(max(100 - a - b, 0), 100)].map { min(max($0, minRatio), 100) }
        while r.reduce(0, +) > 100, let top = r.max(), top > minRatio { r[r.firstIndex(of: top)!] -= 1 }
        while r.reduce(0, +) < 100, let low = r.min() { r[r.firstIndex(of: low)!] += 1 }
        return r
    }
    func setTriangle(_ w: [Double]) {
        guard components.count == 3, w.count == 3 else { return }
        let r = Self.triangleRatios(w)
        if r != ratios { setMix(components, r) }
    }

    // MARK: The gradient curve (GradientCurveEditor)

    static let shareRange = 0.1...0.9
    static func straight(_ direction: Int) -> [CurvePoint] {
        direction == 0 ? [CurvePoint(x: 0, y: 0.9), CurvePoint(x: 1, y: 0.1)] : [CurvePoint(x: 0, y: 0.1), CurvePoint(x: 1, y: 0.9)]
    }
    var curvePoints: [CurvePoint] { points.count >= 2 ? points : Self.straight(direction) }

    /// Material 1's share at steps + 1 heights, and the colours of the print there.
    func curveSamples(_ steps: Int, colours: Bool = false) -> (y: [Double], ramp: [String]) {
        var args: [String: Any] = ["curve": curvePoints.map(\.json), "steps": steps]
        if colours, components.count == 2 { args["first"] = color(components[0]); args["second"] = color(components[1]) }
        guard let r = pure("mixed.curve", args) as? [String: Any], let y = r["y"] as? [Any], y.count == steps + 1 else {
            let p = curvePoints
            return ((0...steps).map { i in p[0].y + (p[p.count - 1].y - p[0].y) * Double(i) / Double(steps) }, [])
        }
        return (y.map { ($0 as? NSNumber)?.doubleValue ?? 0.5 }, (r["ramp"] as? [Any] ?? []).map { "\($0)" })
    }
    /// A new point on the line at that height; its index, nil when a point is there already or at the ends.
    func insertPoint(x: Double) -> Int? {
        var p = curvePoints
        guard x > 1e-4, x < 1 - 1e-4, !p.contains(where: { abs($0.x - x) < 2e-4 }) else { return nil }
        let y = curveSamples(256).y
        let f = x * 256, k = min(Int(f), 255)
        let share = y[k] + (y[k + 1] - y[k]) * (f - Double(k))
        let i = p.firstIndex { $0.x > x } ?? p.count - 1
        p.insert(CurvePoint(x: x, y: min(max(share, Self.shareRange.lowerBound), Self.shareRange.upperBound)), at: i)
        setPoints(p)
        return i
    }
    /// The ends keep their height, a point between stays between its neighbours; moving makes its tangents automatic.
    func movePoint(_ i: Int, x: Double, share: Double) {
        var p = curvePoints
        guard p.indices.contains(i) else { return }
        let end = i == 0 || i == p.count - 1
        p[i] = CurvePoint(x: end ? p[i].x : min(max(x, p[i - 1].x + 1e-4), p[i + 1].x - 1e-4),
                          y: min(max(share, Self.shareRange.lowerBound), Self.shareRange.upperBound))
        if p != points { setPoints(p) }
    }
    @discardableResult func deletePoint(_ i: Int) -> Bool {
        var p = curvePoints
        guard i > 0, i < p.count - 1 else { return false }
        p.remove(at: i); setPoints(p)
        return true
    }

    // MARK: Mixing Recommendations

    /// Two materials: every pair of the same type at 50/50. Three: every triple, each material once at 50 with the others
    /// at 25. Types ending in "-S" (support materials) are left out; at most 100.
    var recommendations: [Recommendation] {
        let n = components.count
        if let r = recommendationCache[n] { return r }
        var groups: [String: [Int]] = [:]
        for slot in 1...max(1, physicalCount) where slot <= types.count && !types[slot - 1].hasSuffix("-S") { groups[types[slot - 1], default: []].append(slot) }
        var mixes: [([Int], [Int], String)] = []   // components, ratios, name
        func name(_ s: [Int]) -> String { s.map { $0 <= names.count ? names[$0 - 1] : "\($0)" }.joined(separator: " + ") }
        for type in groups.keys.sorted() {
            let g = groups[type]!
            for i in g.indices {
                for j in g.indices where j > i {
                    if n == 2 { mixes.append(([g[i], g[j]], [50, 50], name([g[i], g[j]]))); continue }
                    for k in g.indices where k > j {
                        let t = [g[i], g[j], g[k]]
                        for d in 0..<3 { mixes.append(([t[(d + 1) % 3], t[(d + 2) % 3], t[d]], [25, 25, 50], name(t))) }
                    }
                }
            }
        }
        mixes = Array(mixes.prefix(100))
        let cols: [String]
        if n == 2 {
            let pairs = mixes.map { [color($0.0[0]), color($0.0[1]), 0.5] as [Any] }
            cols = (pure("mixed.lerp", ["pairs": pairs]) as? [Any])?.map { "\($0)" } ?? []
        } else {
            cols = mixes.map { m in pure("mixed.blend", ["colors": m.0.map(color), "weights": m.1.map { Double($0) / 100 }]) as? String ?? color(m.0[2]) }
        }
        let r = mixes.indices.map { i in
            Recommendation(id: i, components: mixes[i].0, ratios: mixes[i].1, color: i < cols.count ? cols[i] : color(mixes[i].0[0]), name: mixes[i].2)
        }
        recommendationCache[n] = r
        return r
    }

    /// A filament's colour for drawing: a transparent one is drawn half see-through, as the dialog does.
    func uiColor(_ slot: Int) -> UIColor {
        let hex = color(slot).trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        let c = UIColor(hex: hex) ?? .systemGray3
        guard hex.count == 8, let a = UInt8(hex.suffix(2), radix: 16), a < 255 else { return c }
        return c.withAlphaComponent(150 / 255)
    }
}

/// A finger or the pointer from the moment it lands, where the view wants it (`wants`), else the form scrolls. A long
/// press of no duration would begin some points into a quick drag, and the grabbed point would trail the finger by them.
final class PressDragRecognizer: UIGestureRecognizer {
    private(set) var landed = CGPoint.zero     // in the view
    private weak var finger: UITouch?

    static func attach(to view: UIView & UIGestureRecognizerDelegate, _ action: Selector) -> PressDragRecognizer {
        let g = PressDragRecognizer(target: view, action: action)
        g.delegate = view
        view.addGestureRecognizer(g)
        return g
    }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for t in touches {
            guard finger == nil, state == .possible else { ignore(t, for: event); continue }
            finger = t; landed = t.location(in: view); state = .began
        }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let f = finger, touches.contains(f) { state = .changed }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        if let f = finger, touches.contains(f) { state = .ended }
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        if let f = finger, touches.contains(f) { state = .cancelled }
    }
    override func reset() { super.reset(); finger = nil }
}

private extension UIColor {
    static func pair(_ light: UInt32, _ dark: UInt32) -> UIColor {
        func c(_ v: UInt32) -> UIColor { UIColor(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1) }
        return UIColor { $0.userInterfaceStyle == .dark ? c(dark) : c(light) }
    }
}

// MARK: - The triangle

/// Top: material 1, bottom left: 2, bottom right: 3. The handle is the mix; the dashed triangle is the 10 % limit.
final class MixTrianglePad: UIView, UIGestureRecognizerDelegate {
    static let side: CGFloat = 220, margin: CGFloat = 14
    static let size = CGSize(width: side + 2 * margin, height: (side * 0.866).rounded() + 2 * margin)
    var model: MixedFilamentModel? { didSet { setNeedsDisplay() } }
    private var fill: (key: [String], image: CGImage?) = ([], nil)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityLabel = "Ratio"
        accessibilityIdentifier = "mixed-triangle"
        _ = PressDragRecognizer.attach(to: self, #selector(press(_:)))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    var vertices: [CGPoint] {
        let h = Self.size.height - 2 * Self.margin, x = bounds.midX, y = bounds.midY - h / 2
        return [CGPoint(x: x, y: y), CGPoint(x: x - Self.side / 2, y: y + h), CGPoint(x: x + Self.side / 2, y: y + h)]
    }
    func point(_ w: [Double]) -> CGPoint {
        let v = vertices
        return CGPoint(x: zip(w, v).reduce(0) { $0 + CGFloat($1.0) * $1.1.x }, y: zip(w, v).reduce(0) { $0 + CGFloat($1.0) * $1.1.y })
    }
    private func weights(_ p: CGPoint) -> [Double] {
        let v = vertices
        let det = (v[1].y - v[2].y) * (v[0].x - v[2].x) + (v[2].x - v[1].x) * (v[0].y - v[2].y)
        let a = ((v[1].y - v[2].y) * (p.x - v[2].x) + (v[2].x - v[1].x) * (p.y - v[2].y)) / det
        let b = ((v[2].y - v[0].y) * (p.x - v[2].x) + (v[0].x - v[2].x) * (p.y - v[2].y)) / det
        return [Double(a), Double(b), Double(1 - a - b)]
    }
    /// The nearest point of the triangle (tri_clamp).
    private func clamped(_ p: CGPoint) -> [Double] {
        let w = weights(p)
        if w.allSatisfy({ $0 >= 0 }) { return w }
        let v = vertices
        var best = (d: CGFloat.infinity, w: w)
        for i in 0..<3 {
            let j = (i + 1) % 3, a = v[i], b = v[j]
            let e = CGPoint(x: b.x - a.x, y: b.y - a.y)
            let t = min(max(((p.x - a.x) * e.x + (p.y - a.y) * e.y) / (e.x * e.x + e.y * e.y), 0), 1)
            let d = hypot(a.x + t * e.x - p.x, a.y + t * e.y - p.y)
            if d < best.d { var n = [0.0, 0, 0]; n[i] = Double(1 - t); n[j] = Double(t); best = (d, n) }
        }
        return best.w
    }
    private var shares: [Double] { (model?.ratios ?? []).count == 3 ? model!.ratios.map { Double($0) / 100 } : [1 / 3.0, 1 / 3.0, 1 / 3.0] }

    /// Only a press inside the triangle (or on the handle's reach) starts a drag.
    private func wants(_ p: CGPoint) -> Bool {
        let h = point(shares)
        return weights(p).allSatisfy { $0 >= 0 } || hypot(p.x - h.x, p.y - h.y) <= 22
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool { wants(touch.location(in: self)) }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }
    @objc private func press(_ g: PressDragRecognizer) {
        guard g.state == .began || g.state == .changed else { return }
        model?.setTriangle(clamped(g.location(in: self)))
        setNeedsDisplay()
    }

    private func image(_ m: MixedFilamentModel) -> CGImage? {
        let key = m.components.map(m.color)
        if fill.key == key { return fill.image }
        fill = (key, nil)
        guard key.count == 3, let r = m.pure("mixed.triangle", ["colors": key, "width": 220, "height": 190]) as? [String: Any],
              let px = r["pixels"] as? [Any] else { return nil }
        let w = JSON.int(r, "width"), h = JSON.int(r, "height")
        guard w > 0, h > 0, px.count == w * h else { return nil }
        let words = px.map { UInt32(truncatingIfNeeded: ($0 as? NSNumber)?.int64Value ?? 0) }   // ARGB
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let data = CGDataProvider(data: words.withUnsafeBufferPointer { Data(buffer: $0) } as CFData) else { return nil }
        fill.image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(),
                             bitmapInfo: info, provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
        return fill.image
    }

    override func draw(_ rect: CGRect) {
        guard let m = model, m.components.count == 3 else { return }
        let v = vertices
        accessibilityValue = m.ratios.map { "\($0)%" }.joined(separator: ", ")
        func triangle(_ p: [CGPoint]) -> UIBezierPath {
            let b = UIBezierPath(); b.move(to: p[0]); b.addLine(to: p[1]); b.addLine(to: p[2]); b.close(); return b
        }
        let outer = triangle(v)
        let ctx = UIGraphicsGetCurrentContext()!
        ctx.saveGState()
        outer.addClip()
        if let i = image(m) {
            // Slightly larger than the triangle, so that its soft edge pixels fall outside the clip.
            UIImage(cgImage: i).draw(in: outer.bounds.insetBy(dx: -1.5, dy: -1.5))
        } else { m.uiColor(m.components[0]).setFill(); outer.fill() }
        ctx.restoreGState()
        UIColor.pair(0xCECECE, 0x65656A).setStroke(); outer.lineWidth = 1; outer.stroke()

        let inner = triangle((0..<3).map { i in var w = [0.1, 0.1, 0.1]; w[i] = 0.8; return point(w) })
        let light = m.components.map { s -> Double in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            m.uiColor(s).getRed(&r, green: &g, blue: &b, alpha: nil)
            return 0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)
        }.reduce(0, +) / 3
        (light > 0.5 ? UIColor(red: 38 / 255, green: 46 / 255, blue: 48 / 255, alpha: 1) : .white).setStroke()
        inner.setLineDash([4, 3], count: 2, phase: 0); inner.lineWidth = 1; inner.stroke()

        let c = point(shares)
        let knob = UIBezierPath(arcCenter: c, radius: 9, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
        UIColor.white.setFill(); knob.fill()
        UIColor(red: 38 / 255, green: 46 / 255, blue: 48 / 255, alpha: 1).setStroke(); knob.lineWidth = 2.5; knob.stroke()
    }
}

struct MixTriangle: UIViewRepresentable {
    @ObservedObject var model: MixedFilamentModel
    func makeUIView(context: Context) -> MixTrianglePad { MixTrianglePad(frame: CGRect(origin: .zero, size: MixTrianglePad.size)) }
    func updateUIView(_ v: MixTrianglePad, context: Context) { v.model = model }
}

// MARK: - The gradient curve

/// The model's height to the right, each material's share upwards; the selected line shows its points.
final class GradientCurvePad: UIView, UIGestureRecognizerDelegate {
    static let height: CGFloat = 270
    static let hold: Duration = .milliseconds(400), slop: CGFloat = 8     // TOUCH_UX_SPEC.md: the right-click of a finger
    var model: MixedFilamentModel? { didSet { setNeedsDisplay() } }
    private enum Hit { case anchor(Int), line(Int) }
    private var grabbed: (index: Int, offset: CGPoint, start: CGPoint, moving: Bool)?
    private var holding: Task<Void, Never>?
    private var pressing: PressDragRecognizer!

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        contentMode = .redraw
        isAccessibilityElement = true
        accessibilityLabel = "Gradient curve"
        accessibilityIdentifier = "mixed-curve"
        pressing = PressDragRecognizer.attach(to: self, #selector(press(_:)))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:)") }

    var plot: CGRect {
        let left: CGFloat = 40, right: CGFloat = 92, top: CGFloat = 30, bottom: CGFloat = 26
        let s = max(40, min(bounds.width - left - right, bounds.height - top - bottom))
        return CGRect(x: left + max(0, (bounds.width - left - right - s) / 2), y: top, width: s, height: s)
    }
    /// A share of the given line's material at a height, on screen; both lines are the same points.
    func position(x: Double, share: Double, line: Int) -> CGPoint {
        let p = plot, y = line == 0 ? share : 1 - share
        return CGPoint(x: p.minX + CGFloat(x) * p.width, y: p.maxY - CGFloat(y) * p.height)
    }
    private func value(_ p: CGPoint, line: Int) -> (x: Double, share: Double) {
        let y = Double((plot.maxY - p.y) / plot.height)
        return (Double((p.x - plot.minX) / plot.width), line == 0 ? y : 1 - y)
    }

    private func distance(_ p: CGPoint, toLine line: Int, _ ys: [Double]) -> CGFloat {
        let n = ys.count - 1
        var best = CGFloat.infinity
        for i in 0..<n {
            let a = position(x: Double(i) / Double(n), share: ys[i], line: line), b = position(x: Double(i + 1) / Double(n), share: ys[i + 1], line: line)
            let e = CGPoint(x: b.x - a.x, y: b.y - a.y), l = e.x * e.x + e.y * e.y
            let t = l > 0 ? min(max(((p.x - a.x) * e.x + (p.y - a.y) * e.y) / l, 0), 1) : 0
            best = min(best, hypot(a.x + t * e.x - p.x, a.y + t * e.y - p.y))
        }
        return best
    }
    /// A point of the selected line first, then the nearer line; the selected one where they cross.
    private func hit(_ p: CGPoint, pointer: Bool) -> Hit? {
        guard let m = model else { return nil }
        let sel = m.selectedCurve
        let near = m.curvePoints.enumerated().map { ($0.offset, { (c: CGPoint) in hypot(c.x - p.x, c.y - p.y) }(position(x: $0.element.x, share: $0.element.y, line: sel))) }
            .min { $0.1 < $1.1 }
        if let n = near, n.1 <= (pointer ? 8 : 22) { return .anchor(n.0) }
        let ys = m.curveSamples(64).y, reach: CGFloat = pointer ? 6 : 18
        let a = distance(p, toLine: sel, ys), b = distance(p, toLine: 1 - sel, ys)
        if a <= reach, a <= b + 2 { return .line(sel) }
        return b <= reach ? .line(1 - sel) : nil
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        hit(touch.location(in: self), pointer: touch.type == .indirectPointer) != nil
    }
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool { other is UIPanGestureRecognizer }

    @objc private func press(_ g: PressDragRecognizer) {
        guard let m = model else { return }
        let p = g.state == .began ? g.landed : g.location(in: self)
        switch g.state {
        case .began:
            let secondary = g.buttonMask.contains(.secondary)
            switch hit(p, pointer: g.buttonMask != []) {
            case .anchor(let i):
                if secondary { m.deletePoint(i); break }
                grab(i, at: p)
                guard i > 0, i < m.curvePoints.count - 1 else { break }
                holding = Task { [weak self] in
                    try? await Task.sleep(for: Self.hold)
                    guard !Task.isCancelled, let self, let k = self.grabbed, !k.moving else { return }
                    self.grabbed = nil
                    if self.model?.deletePoint(k.index) == true { UIImpactFeedbackGenerator(style: .medium).impactOccurred() }
                    self.setNeedsDisplay()
                }
            case .line(let l) where l != m.selectedCurve: m.selectedCurve = l
            case .line(let l):
                if !secondary, let i = m.insertPoint(x: value(p, line: l).x) { grab(i, at: p) }
            case nil: break
            }
        case .changed:
            guard var k = grabbed else { break }
            if !k.moving, hypot(p.x - k.start.x, p.y - k.start.y) <= (g.buttonMask != [] ? 2 : Self.slop) { break }
            if !k.moving { k.moving = true; grabbed = k; holding?.cancel() }
            let v = value(CGPoint(x: p.x + k.offset.x, y: p.y + k.offset.y), line: m.selectedCurve)
            m.movePoint(k.index, x: v.x, share: v.share)
        default:
            holding?.cancel(); holding = nil
            grabbed = nil
        }
        setNeedsDisplay()
    }
    private func grab(_ i: Int, at p: CGPoint) {
        guard let m = model else { return }
        let a = m.curvePoints[i], c = position(x: a.x, share: a.y, line: m.selectedCurve)
        grabbed = (i, CGPoint(x: c.x - p.x, y: c.y - p.y), p, false)
    }

    override func draw(_ rect: CGRect) {
        guard let m = model, m.components.count == 2 else { return }
        let p = plot, axis = UIColor.pair(0x6B6B6B, 0x818183), strong = UIColor.pair(0x262E30, 0xEFEFF0)
        let ctx = UIGraphicsGetCurrentContext()!
        func line(_ a: CGPoint, _ b: CGPoint, _ c: UIColor, _ w: CGFloat, dash: [CGFloat] = []) {
            let path = UIBezierPath(); path.move(to: a); path.addLine(to: b)
            path.lineWidth = w; if !dash.isEmpty { path.setLineDash(dash, count: dash.count, phase: 0) }
            c.setStroke(); path.stroke()
        }
        let grid = UIColor.pair(0xEEEEEE, 0x4C4C55)
        for i in 1...10 {
            let f = CGFloat(i) / 10
            line(CGPoint(x: p.minX + f * p.width, y: p.minY), CGPoint(x: p.minX + f * p.width, y: p.maxY), grid, 1)
            line(CGPoint(x: p.minX, y: p.maxY - f * p.height), CGPoint(x: p.maxX, y: p.maxY - f * p.height), grid, 1)
        }
        for s in [0.1, 0.9] {
            let y = p.maxY - CGFloat(s) * p.height
            line(CGPoint(x: p.minX, y: y), CGPoint(x: p.maxX, y: y), axis, 1, dash: [4, 3])
        }
        // The axes with their arrows
        line(CGPoint(x: p.minX, y: p.maxY), CGPoint(x: p.minX, y: p.minY - 10), axis, 2)
        line(CGPoint(x: p.minX, y: p.maxY), CGPoint(x: p.maxX + 10, y: p.maxY), axis, 2)
        axis.setFill()
        for t in [[CGPoint(x: p.minX, y: p.minY - 16), CGPoint(x: p.minX - 4, y: p.minY - 8), CGPoint(x: p.minX + 4, y: p.minY - 8)],
                  [CGPoint(x: p.maxX + 16, y: p.maxY), CGPoint(x: p.maxX + 8, y: p.maxY - 4), CGPoint(x: p.maxX + 8, y: p.maxY + 4)]] {
            let a = UIBezierPath(); a.move(to: t[0]); a.addLine(to: t[1]); a.addLine(to: t[2]); a.close(); a.fill()
        }
        func text(_ s: String, _ c: UIColor, bold: Bool = false, _ at: (CGSize) -> CGPoint) {
            let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 12, weight: bold ? .semibold : .regular), .foregroundColor: c]
            let n = s as NSString
            n.draw(at: at(n.size(withAttributes: a)), withAttributes: a)
        }
        text("Material Ratio", axis) { CGPoint(x: p.minX + 10, y: p.minY - 12 - $0.height / 2 - 4) }
        text("Model Height", axis) { CGPoint(x: p.maxX + 18, y: p.maxY - $0.height / 2) }
        text("100%", strong, bold: true) { CGPoint(x: p.minX - $0.width - 6, y: p.minY - $0.height / 2) }
        text("100%", strong, bold: true) { CGPoint(x: p.maxX - $0.width / 2, y: p.maxY + 6) }

        // The lines, the selected one on top and thicker; a colour close to the background gets an outline.
        let ys = m.curveSamples(96).y, sel = m.selectedCurve
        let back = UIColor.secondarySystemGroupedBackground.resolvedColor(with: traitCollection)
        func rgb(_ c: UIColor) -> [CGFloat] { var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0; c.getRed(&r, green: &g, blue: &b, alpha: nil); return [r, g, b] }
        for l in [1 - sel, sel] {
            let path = UIBezierPath()
            for (i, y) in ys.enumerated() {
                let c = position(x: Double(i) / Double(ys.count - 1), share: y, line: l)
                if i == 0 { path.move(to: c) } else { path.addLine(to: c) }
            }
            path.lineJoinStyle = .round; path.lineCapStyle = .round
            let color = m.uiColor(m.components[l]), width: CGFloat = l == sel ? 4 : 2
            if zip(rgb(color), rgb(back)).map({ abs($0 - $1) }).max() ?? 1 < 0.15 {
                UIColor.pair(0xACACAC, 0x65656A).setStroke(); path.lineWidth = width + 2; path.stroke()
            }
            color.setStroke(); path.lineWidth = width; path.stroke()
        }
        ctx.setLineWidth(2)
        for a in m.curvePoints {
            let c = position(x: a.x, share: a.y, line: sel)
            let dot = UIBezierPath(arcCenter: c, radius: 6, startAngle: 0, endAngle: 2 * .pi, clockwise: true)
            back.setFill(); dot.fill(); strong.setStroke(); dot.lineWidth = 2; dot.stroke()
        }
        accessibilityValue = m.curvePoints.map { "\(Int(($0.x * 100).rounded()))%: \(Int(($0.y * 100).rounded()))%" }.joined(separator: ", ")
    }
}

struct GradientCurve: UIViewRepresentable {
    @ObservedObject var model: MixedFilamentModel
    func makeUIView(context: Context) -> GradientCurvePad { GradientCurvePad(frame: .zero) }
    func updateUIView(_ v: GradientCurvePad, context: Context) { v.model = model }
}

// MARK: - Mixing Recommendations

struct MixRecommendations: View {
    @ObservedObject var model: MixedFilamentModel

    var body: some View {
        let list = model.recommendations
        if !list.isEmpty {
            Section("Mixing Recommendations") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 36), spacing: 8)], spacing: 8) {
                    ForEach(list) { r in
                        Button { model.setMix(r.components, r.ratios) } label: {
                            RoundedRectangle(cornerRadius: 5).fill(Theme.color(hex: r.color))
                                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.black.opacity(0.2)))
                                .frame(height: 36).contentShape(Rectangle())
                        }
                        .buttonStyle(.pointer)
                        .tip(r.name).accessibilityLabel(r.name)
                        .flowTarget("mixed-recommend-\(r.id)") { model.setMix(r.components, r.ratios) }
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }
}

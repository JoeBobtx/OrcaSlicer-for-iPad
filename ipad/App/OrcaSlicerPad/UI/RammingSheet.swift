import SwiftUI

/// 2.5.1 RammingDialog / RammingPanel / Chart (WipeTowerDialog.cpp, RammingChart.cpp): Filament > Multimaterial >
/// "Tool change parameters with single extruder MM printers" > Ramming parameters "Set…". The chart's points are
/// (time s, volumetric speed mm³/s); only their speed moves (Chart::fixed_x). The curve is the chart's cubic spline with
/// a zero first derivative at both ends, computed in the desktop chart's own pixel grid (430 × 310 px inside its
/// 480 × 360 window, legend 50 px), so the sampled speeds written back match what the desktop dialog writes.
struct RammingModel: Equatable {
    var widthMult = 100      // "Ramming line" Width %, 10…300
    var stepMult = 100       // Spacing %, 10…300
    var buttons: [CGPoint] = []   // math coordinates
    var time = 0.0           // visible_area width in s, a multiple of 0.25
    static let height = 60.0 // visible_area height, mm³/s
    static let sampling = 0.25

    // the desktop chart's screen rectangle (m_rect): left 50, top 0, 430 × 310
    static let left = 50, top = 0, width = 430, heightPx = 310
    static var right: Int { left + width - 1 }
    static var bottom: Int { top + heightPx - 1 }

    private(set) var line: [Int] = []     // m_line_to_draw: a screen y for every x from left to right
    private(set) var volume = 0.0         // m_total_volume, mm³

    init() {}

    /// RammingPanel's constructor: "<width%> <spacing%> <speeds…>| <x y> …".
    init(_ parameters: String) {
        let halves = parameters.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
        let head = (halves.first.map(String.init) ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
        widthMult = head.count > 0 ? Int(Double(head[0]) ?? 100) : 100
        stepMult = head.count > 1 ? Int(Double(head[1]) ?? 100) : 100
        let speeds = head.dropFirst(2).filter { Double($0) != nil }.count
        let nums = halves.count > 1 ? halves[1].split(whereSeparator: \.isWhitespace).compactMap { Double($0) } : []
        buttons = stride(from: 0, to: nums.count - 1, by: 2).map { CGPoint(x: nums[$0], y: nums[$0 + 1]) }
        time = Self.sampling * Double(speeds)
        recalculate()
    }

    // Chart::math_to_screen / screen_to_math (wxPoint truncates toward zero)
    static func toScreen(_ p: CGPoint, time: Double) -> (x: Int, y: Int) {
        let x = Int(Double(p.x) * (Double(width) / time))
        let y = -Int(Double(p.y) * (Double(heightPx) / height))
        return (x + left, y + bottom)
    }
    static func speed(atScreenY y: Int) -> Double { Double(bottom - y) * (height / Double(heightPx)) }

    /// Chart::set_xy_range: the time spin, cut to a multiple of 0.25 s.
    mutating func setTime(_ seconds: Double) {
        let t = Double(Int(seconds / 0.25)) * 0.25
        if t >= 0 { time = t }
        recalculate()
    }

    /// Chart::mouse_moved: the dragged point (or every point, for a constant flow rate) takes the new speed.
    mutating func move(_ index: Int, toSpeed y: Double, uniform: Bool) {
        guard buttons.indices.contains(index) else { return }
        let ny = min(max(y, 0), Self.height)
        if uniform {
            let dy = ny - Double(buttons[index].y)
            for i in buttons.indices { buttons[i].y = CGFloat(min(max(Double(buttons[i].y) + dy, 0), Self.height)) }
        } else {
            buttons[index].y = CGFloat(ny)
        }
        recalculate()
    }

    /// Chart::recalculate_line: the spline through the visible points, in screen pixels, and the volume under it.
    mutating func recalculate() {
        line = []
        volume = 0
        guard time > 0 else { return }
        var points: [(x: Int, y: Int)] = []
        for b in buttons {
            points.append(Self.toScreen(b, time: time))
            if points.count > 1, points[points.count - 1].x == points[points.count - 2].x { points.removeLast() }
            if points.count > 1, points[points.count - 1].x > Self.right { points.removeLast(); break }
        }
        guard points.count > 1 else { return }
        points.sort { $0.x < $1.x }
        let n = points.count - 1
        var diag = [Float](repeating: 2, count: n + 1), mu = [Float](repeating: 0, count: n + 1)
        var lambda = [Float](repeating: 0, count: n + 1), h = [Float](repeating: 0, count: n + 1)
        var rhs = [Float](repeating: 0, count: n + 1)
        for i in 1...n { h[i] = Float(points[i].x - points[i - 1].x) }
        if n >= 2 {
            for i in 1...(n - 1) {
                mu[i] = h[i] / (h[i] + h[i + 1])
                lambda[i] = 1 - mu[i]
                let span = Float(points[i + 1].x - points[i - 1].x)
                rhs[i] = 6 * (Float(points[i + 1].y - points[i].y) / (h[i + 1] * span) - Float(points[i].y - points[i - 1].y) / (h[i] * span))
            }
        }
        lambda[0] = 1
        mu[n] = 1
        rhs[0] = (6 / h[1]) * (Float(points[0].y - points[1].y) / Float(points[0].x - points[1].x) - 0)
        rhs[n] = (6 / h[n]) * (0 - Float(points[n - 1].y - points[n].y) / Float(points[n - 1].x - points[n].x))
        for i in 1...n {
            let m = mu[i] / diag[i - 1]
            diag[i] -= m * lambda[i - 1]
            rhs[i] -= m * rhs[i - 1]
        }
        rhs[n] /= diag[n]
        for i in stride(from: n - 1, through: 0, by: -1) { rhs[i] = (rhs[i] - lambda[i] * rhs[i + 1]) / diag[i] }
        var i = 1
        let cell = (time / Double(Self.width)) * (Self.height / Double(Self.heightPx))
        for x in Self.left...Self.right {
            if i < points.count - 1, points[i].x < x { i += 1 }
            var y: Float
            if points[0].x > x { y = Float(points[0].y) }
            else if points[n].x < x { y = Float(points[n].y) }
            else {
                let a = Float(points[i].x - x), b = Float(x - points[i - 1].x)
                y = (rhs[i - 1] * pow(a, 3) + rhs[i] * pow(b, 3)) / (6 * h[i])
                    + (Float(points[i - 1].y) - rhs[i - 1] * h[i] * h[i] / 6) * a / h[i]
                    + (Float(points[i].y) - rhs[i] * h[i] * h[i] / 6) * b / h[i]
            }
            var v = Int(y)
            v = max(v, Self.top - 1)
            v = min(v, Self.bottom - 1)
            line.append(v)
            volume += Double(Self.bottom - v) * cell
        }
    }

    /// Chart::get_ramming_speed: the curve's mean over each 0.25 s.
    var speeds: [Double] {
        let samples = Int((time / Self.sampling).rounded())
        guard samples > 0, line.count > 1 else { return [] }
        let dx = (line.count - 1) / samples
        return (0..<samples).map { j in
            Double(Float((Self.speed(atScreenY: line[j * dx]) + Self.speed(atScreenY: line[(j + 1) * dx])) / 2))
        }
    }

    /// RammingPanel::get_parameters (floats as a C++ stream writes them: six significant digits).
    var parameters: String {
        func f(_ v: Double) -> String { String(format: "%g", Double(Float(v))) }
        var s = "\(widthMult) \(stepMult)"
        for v in speeds { s += " " + f(v) }
        s += "|"
        for b in buttons { s += " " + f(Double(b.x)) + " " + f(Double(b.y)) }
        return s
    }
}

/// The settings row: "Set…" opens the dialog (TabFilament's create_line_with_widget button).
struct RammingRow: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var density: DensityModel
    @EnvironmentObject var store: SettingsStore
    let kind: SettingsStore.Kind
    let label: String
    @State private var shown = false
    static let field = SettingsStore.Field(key: "filament_ramming_parameters", index: 0)

    var body: some View {
        let d = density.current
        HStack {
            Text(label).font(.system(size: d.font))
            Spacer()
            Button("Set…") { shown = true }.font(.system(size: d.font))
                .flowTarget("ramming-set") { shown = true }
        }
        .frame(minHeight: d.row)
        .sheet(isPresented: $shown) {
            RammingSheet(initial: store.value(kind, Self.field)) { s in
                Task { await store.set(kind, Self.field, s) }
            }
            .environmentObject(density)
        }
    }
}

struct RammingSheet: View {
    @EnvironmentObject var density: DensityModel
    @Environment(\.dismiss) private var dismiss
    let initial: String
    let save: (String) -> Void
    @State private var m = RammingModel()
    @State private var warned = false
    @State private var uniform = false
    @State private var dragged: Int?
    /// The open sheet's model (the flow drives it) and the last string OK wrote.
    static var current: Binding<RammingModel>?
    static var lastSaved: String?
    static var ok: (() -> Void)?

    static let warning = "Ramming denotes the rapid extrusion just before a tool change in a single-extruder MM printer. Its purpose is to "
        + "properly shape the end of the unloaded filament so it does not prevent insertion of the new filament and can itself "
        + "be reinserted later. This phase is important and different materials can require different extrusion speeds to get "
        + "the good shape. For this reason, the extrusion rates during ramming are adjustable.\n\nThis is an expert-level "
        + "setting, incorrect adjustment will likely lead to jams, extruder wheel grinding into filament etc."

    var body: some View {
        let d = density.current
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    chart.frame(height: 300)
                    Text("For constant flow rate, turn on “Move all points” while dragging.")
                        .font(.system(size: d.smallFont)).foregroundStyle(.secondary)
                    Toggle("Move all points", isOn: $uniform).font(.system(size: d.font))
                    Text("Total ramming").font(.system(size: d.font, weight: .semibold))
                    Stepper(value: Binding(get: { Int(m.time * 1000) }, set: { m.setTime(Double($0) / 1000) }), in: 0...5000, step: 250) {
                        row("Time", "\(Int(m.time * 1000)) ms", d)
                    }
                    .flowTarget("ramming-time")
                    row("Volume", "\(Int(m.volume)) mm³", d)
                    Text("Ramming line").font(.system(size: d.font, weight: .semibold)).padding(.top, 6)
                    Stepper(value: $m.widthMult, in: 10...300) { row("Width", "\(m.widthMult) %", d) }
                    Stepper(value: $m.stepMult, in: 10...300) { row("Spacing", "\(m.stepMult) %", d) }
                }
                .padding()
            }
            .navigationTitle("Ramming customization")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction) }
                ToolbarItem(placement: .confirmationAction) { Button("OK") { commit() }.keyboardShortcut(.defaultAction).flowTarget("ramming-ok") { commit() } }
            }
        }
        .accessibilityIdentifier("rammingSheet")
        .presentationDetents([.large])
        .onAppear {
            m = RammingModel(initial)
            Self.current = $m
            Self.ok = { commit() }
            // RammingDialog shows its warning as it opens
            if !ScriptedFlow.isRequested { warned = true }
        }
        .onDisappear { Self.current = nil; Self.ok = nil }
        .alert("Warning", isPresented: $warned) { Button("OK") {} } message: { Text(Self.warning) }
    }

    private func commit() {
        let s = m.parameters
        Self.lastSaved = s
        save(s)
        dismiss()
    }

    private func row(_ title: String, _ value: String, _ d: Density) -> some View {
        HStack {
            Text(title).font(.system(size: d.font)).frame(width: 90, alignment: .leading)
            Text(value).font(.system(size: d.font).monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    // The chart: the desktop's pixel grid scaled to the view.
    private var chart: some View {
        GeometryReader { geo in
            let legend: CGFloat = 44
            let plot = CGRect(x: legend, y: 4, width: max(geo.size.width - legend - 8, 10), height: max(geo.size.height - legend - 4, 10))
            let sx = plot.width / CGFloat(RammingModel.width), sy = plot.height / CGFloat(RammingModel.heightPx)
            let view: (Int, Int) -> CGPoint = { px, py in
                CGPoint(x: plot.minX + CGFloat(px - RammingModel.left) * sx, y: plot.minY + CGFloat(py - RammingModel.top) * sy)
            }
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    ctx.fill(Path(plot), with: .color(Color(uiColor: .secondarySystemBackground)))
                    // grid: every 0.5 s and every 10 mm³/s
                    let gridColor = Color.secondary.opacity(0.25)
                    if m.time > 0 {
                        var t = 0.0
                        while t <= m.time + 1e-6 {
                            let p = view(RammingModel.toScreen(CGPoint(x: t, y: 0), time: m.time).x, RammingModel.bottom)
                            ctx.stroke(Path { $0.move(to: CGPoint(x: p.x, y: plot.minY)); $0.addLine(to: CGPoint(x: p.x, y: plot.maxY)) }, with: .color(gridColor))
                            ctx.draw(Text(String(format: "%.1f", t)).font(.caption2), at: CGPoint(x: p.x, y: plot.maxY + 10))
                            t += 0.5
                        }
                    }
                    for v in stride(from: 0, through: 60, by: 10) {
                        let y = plot.maxY - CGFloat(Double(v) / RammingModel.height) * plot.height
                        ctx.stroke(Path { $0.move(to: CGPoint(x: plot.minX, y: y)); $0.addLine(to: CGPoint(x: plot.maxX, y: y)) }, with: .color(gridColor))
                        ctx.draw(Text("\(v)").font(.caption2), at: CGPoint(x: plot.minX - 12, y: y))
                    }
                    ctx.draw(Text("Time (s)").font(.caption), at: CGPoint(x: plot.midX, y: plot.maxY + 28))
                    if m.time < 0.499 {
                        ctx.draw(Text("NO RAMMING AT ALL").font(.headline), at: CGPoint(x: plot.midX, y: plot.midY))
                    } else if !m.line.isEmpty {
                        var path = Path()
                        for (i, y) in m.line.enumerated() {
                            let p = view(RammingModel.left + i, y)
                            i == 0 ? path.move(to: p) : path.addLine(to: p)
                        }
                        ctx.stroke(path, with: .color(Theme.accent), lineWidth: 2)
                        for b in m.buttons where Double(b.x) <= m.time && b.x >= 0 {
                            let s = RammingModel.toScreen(b, time: m.time)
                            let p = view(s.x, s.y)
                            ctx.fill(Path(CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12)), with: .color(Theme.accent))
                            ctx.draw(Text(String(format: "%.1f", Double(b.y))).font(.caption2), at: CGPoint(x: p.x, y: p.y - 14))
                        }
                    }
                }
                Text("Volumetric speed (mm³/s)").font(.caption).rotationEffect(.degrees(-90)).fixedSize()
                    .position(x: 8, y: plot.midY)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                if dragged == nil {
                    // the nearest visible point within 30 pt of the touch (a 10 px button on the desktop)
                    var best: (Int, CGFloat)?
                    for (i, b) in m.buttons.enumerated() where Double(b.x) <= m.time {
                        let s = RammingModel.toScreen(b, time: m.time)
                        let p = view(s.x, s.y)
                        let dist = hypot(p.x - g.startLocation.x, p.y - g.startLocation.y)
                        if dist < 30, dist < (best?.1 ?? .infinity) { best = (i, dist) }
                    }
                    dragged = best?.0
                }
                guard let i = dragged, plot.height > 0 else { return }
                let speed = Double((plot.maxY - g.location.y) / plot.height) * RammingModel.height
                m.move(i, toSpeed: speed, uniform: uniform)
            }.onEnded { _ in dragged = nil })
        }
    }
}

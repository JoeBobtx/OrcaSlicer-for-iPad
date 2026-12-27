import SwiftUI
import UIKit

// T34 (feature list): 2.5.1's horizontal moves slider (GCodeViewer::update_moves_slider, IMSlider in
// dmSequentialGCodeView), the tool marker's position window (SequentialView::Marker) and the plate toolbar's
// all-plates stats item and window (GLCanvas3D::_render_imgui_select_plate_toolbar, GCodeViewer::render_all_plates_stats),
// on the core's data (commands.md "The moves slider, tool marker, G-code window, all-plates stats, auto re-slice (T34)").
// The marker itself is drawn by the core.

/// The moves slider: one thumb at `moves.high` of `count` values, its index as the label above it; disabled when the
/// enabled range has one move. A drag sends previewSet {moves: k}; the core moves the visible range, the marker and the
/// G-code window's current line. The position window sits above it while the thumb is short of the end.
struct MovesSliderView: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var previews: PreviewStore   // publishes the slider steps behind app.preview
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var actions: WindowActions
    @State private var expanded = false

    var body: some View {
        if win.tab == .preview, app.preview.loaded, let m = app.preview.moves {
            VStack(spacing: 6) {
                if let p = app.preview.position { positionWindow(p) }
                MovesSliderControl(moves: m) { actions.setMoves($0) }
                    .frame(height: 50)
                    .padding(.horizontal, 16).padding(.vertical, 4)
                    .frame(maxWidth: .infinity)
                    .canvasGlass(RoundedRectangle(cornerRadius: 18))
            }
        }
    }

    /// SequentialView::Marker::render_position_window ("ToolPosition"): 2.5.1 puts it at the bottom centre of the
    /// sequential view (the canvas above the moves slider; pivot 0.5, 1), not at the marker. The fold button left of
    /// two lines (X / Y / Z, then the speed and the view type's detail); unfolded, the properties table (Type, Line Type,
    /// Width, … Time; labels in Orca green) sits above them in the same window, which grows upwards.
    private func positionWindow(_ p: PreviewPosition) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if expanded && !p.properties.isEmpty {
                Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 2) {
                    ForEach(Array(p.properties.enumerated()), id: \.offset) { _, row in
                        GridRow {
                            Text(row.first ?? "").foregroundStyle(Theme.accent)
                            Text(row.count > 1 ? row[1] : "")
                        }
                    }
                }
                .flowTarget("marker-properties-table")
                Divider()
            }
            HStack(alignment: .center, spacing: 8) {
                if !p.properties.isEmpty {
                    Button { expanded.toggle() } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.up").frame(width: 24, height: 24)
                    }
                    .buttonStyle(.pointer)
                    .flowTarget("marker-properties") { expanded.toggle() }
                }
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) { Text("X: \(p.x)"); Text("Y: \(p.y)"); Text("Z: \(p.z)") }
                    HStack(spacing: 12) {
                        if !p.speed.isEmpty { Text(p.speed) }
                        if !p.detail.isEmpty { Text(p.detail) }
                    }
                    .foregroundStyle(Color(uiColor: .secondaryLabel))
                }
            }
        }
        .fixedSize()   // as wide as its rows (AlwaysAutoResize): the divider would take the whole width
        .font(.system(size: 12)).monospacedDigit()
        .padding(10)
        .canvasGlass(RoundedRectangle(cornerRadius: 8))
        .flowTarget("marker-window")
    }
}

/// A UISlider (whole-number thumb) with its value as a label riding above the thumb, as IMSlider draws the horizontal
/// slider's label. UIKit, so the system's tracking (and SyntheticTouch in the flow) drives it.
struct MovesSliderControl: UIViewRepresentable {
    let moves: PreviewMoves
    let onChange: (Int) -> Void

    func makeUIView(context: Context) -> MovesSliderUIView { MovesSliderUIView() }
    func updateUIView(_ v: MovesSliderUIView, context: Context) {
        v.onChange = onChange
        v.update(count: moves.count, high: moves.high, enabled: moves.enabled)
    }
}

final class MovesSliderUIView: UIView {
    let slider = UISlider()
    let label = UILabel()
    var onChange: ((Int) -> Void)?
    private var sent = -1
    private static let labelHeight: CGFloat = 16
    /// The scripted flow's record of what the slider sent and when the finger lifted (nil, nothing kept, outside it).
    static var flowTrace: [String]?
    /// Sliders made so far, for the flow to tell a slider rebuilt under the finger.
    static var made = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        Self.made += 1
        slider.minimumValue = 0
        slider.minimumTrackTintColor = UIColor(Theme.accent)
        slider.accessibilityIdentifier = "movesSlider"
        slider.addTarget(self, action: #selector(changed), for: .valueChanged)
        slider.addTarget(self, action: #selector(released), for: [.touchUpInside, .touchUpOutside, .touchCancel])
        label.font = .monospacedDigitSystemFont(ofSize: 12, weight: .bold)
        label.textAlignment = .center
        label.textColor = .label
        label.accessibilityIdentifier = "movesSliderLabel"
        addSubview(slider)
        addSubview(label)
    }
    required init?(coder: NSCoder) { fatalError() }

    /// The core's state; a thumb the finger holds stays where the finger is.
    func update(count: Int, high: Int, enabled: Bool) {
        slider.maximumValue = Float(max(1, count - 1))
        slider.isEnabled = enabled && count > 1
        if !slider.isTracking {
            slider.value = Float(high)
            sent = high
            label.text = "\(high)"
        }
        setNeedsLayout()
    }

    @objc private func changed() {
        let k = Int(slider.value.rounded())
        label.text = "\(k)"
        setNeedsLayout()
        guard k != sent else { return }
        sent = k
        Self.flowTrace?.append("\(k)")
        onChange?(k)
    }

    /// IMSlider snaps the thumb to a value: on release the thumb sits on the index last sent.
    @objc private func released() {
        if sent >= 0 { slider.setValue(Float(sent), animated: false) }
        Self.flowTrace?.append("up@\(sent)")
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = Self.labelHeight
        slider.frame = CGRect(x: 0, y: h, width: bounds.width, height: max(0, bounds.height - h))
        let track = slider.trackRect(forBounds: slider.bounds)
        let thumb = slider.thumbRect(forBounds: slider.bounds, trackRect: track, value: slider.value)
        let w = max(28, (label.text as NSString? ?? "").size(withAttributes: [.font: label.font!]).width + 10)
        label.frame = CGRect(x: min(max(0, thumb.midX - w / 2), max(0, bounds.width - w)), y: 0, width: w, height: h)
    }
}

/// The plate toolbar's all-plates stats item (shown when more than one plate has objects): "Slice all" or "Slicing: n"
/// with "sliced / total" and a progress bar while not every plate is sliced, "Failed" after a failed plate, "All Plates /
/// Stats" when all are. A tap slices every plate (EVT_GLTOOLBAR_SLICE_ALL; not while slicing or after a failure) and the
/// window shows once every plate is sliced and valid.
struct AllPlatesStatsChip: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var actions: WindowActions
    @EnvironmentObject var density: DensityModel

    var body: some View {
        let s = app.allPlatesStats
        let total = s.plates.count, sliced = Int((s.percent * Double(total) / 100).rounded())
        let (top, bottom) = Self.texts(s, sliced: sliced, total: total, running: app.slice.isRunning)
        Button { actions.allPlatesStatsTapped() } label: {
            HStack(spacing: 6) {
                Image(systemName: Self.icon(s.state)).font(.system(size: 13)).foregroundStyle(s.state == "failed" ? Color.orange : Theme.accent)
                VStack(alignment: .leading, spacing: 1) {
                    Text(top).font(.system(size: 11, weight: .semibold)).lineLimit(1)
                    Text(bottom).font(.system(size: 10)).monospacedDigit().foregroundStyle(Color(uiColor: .secondaryLabel)).lineLimit(1)
                    if s.state == "unsliced" || s.state == "slicing" {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color(uiColor: .systemGray3))
                                Capsule().fill(Theme.accent).frame(width: g.size.width * min(1, s.percent / 100))
                            }
                        }
                        .frame(width: 56, height: 3)
                    }
                }
            }
            .padding(.horizontal, 10).frame(height: density.current.isMac ? 30 : 38)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 7))
        }
        .buttonStyle(.pointer)
        .tip("All Plates Stats")
        .flowTarget("all-plates-stats") { actions.allPlatesStatsTapped() }
        .accessibilityIdentifier("plate-all-stats")
    }

    static func texts(_ s: AllPlatesStats, sliced: Int, total: Int, running: Bool) -> (String, String) {
        switch s.state {
        case "sliced": return ("All Plates", "Stats")
        case "failed": return ("Failed", "\(sliced) / \(total)")
        default: return (running ? "Slicing: \(min(total, sliced + 1))" : "Slice all", "\(sliced) / \(total)")
        }
    }

    static func icon(_ state: String) -> String {
        switch state {
        case "sliced": return "chart.bar.doc.horizontal"
        case "failed": return "exclamationmark.triangle"
        case "slicing": return "square.stack.3d.up.fill"
        default: return "square.stack.3d.up"
        }
    }
}

/// GCodeViewer::render_all_plates_stats: the filaments used over every plate (one row per filament, the displayed
/// columns), then the estimation: total time and cost.
struct AllPlatesStatsView: View {
    @EnvironmentObject var app: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let s = app.allPlatesStats
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
                        GridRow {
                            ForEach(Array(s.columns.enumerated()), id: \.offset) { _, c in Text(c).font(.system(size: 13, weight: .semibold)) }
                        }
                        Divider()
                        ForEach(s.rows) { r in
                            GridRow {
                                ForEach(Array(r.cells.enumerated()), id: \.offset) { i, c in
                                    if i == 0 {
                                        HStack(spacing: 6) {
                                            RoundedRectangle(cornerRadius: 3).fill(PreviewLegendView.color(r.color)).frame(width: 16, height: 16)
                                            Text(c)
                                        }
                                    } else {
                                        Text(c).monospacedDigit()
                                    }
                                }
                            }
                            .font(.system(size: 13))
                        }
                    }
                    Divider()
                    Text(s.estimationTitle).font(.system(size: 14, weight: .semibold))
                    HStack { Text(s.timeLabel); Spacer(); Text(s.timeText).monospacedDigit() }.font(.system(size: 13))
                    if !s.costLabel.isEmpty {
                        HStack { Text(s.costLabel); Spacer(); Text(s.costText).monospacedDigit() }.font(.system(size: 13))
                    }
                }
                .padding(20)
            }
            .navigationTitle(s.title.isEmpty ? "All Plates Stats" : s.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }.keyboardShortcut(.cancelAction).flowTarget("all-plates-stats-done") { dismiss() }
                }
            }
        }
    }
}

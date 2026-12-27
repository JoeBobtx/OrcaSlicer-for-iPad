import SwiftUI

/// The section view on the canvas, under the bar (T83): its panel while `win.sectionPanel`, else, while the view is cut,
/// a small card that says so and turns it off. It stands in the canvas controller's own view. As a popover it had to let
/// touches through to the canvas, which lies under the glass bar as well: the bar's buttons got none, so the icon could
/// neither close the panel nor open its menu.
struct SectionOverlay: View {
    @EnvironmentObject var app: AppModel
    @EnvironmentObject var win: WindowModel

    var body: some View {
        if win.isCanvasTab, win.tab != .design {
            if win.sectionPanel {
                SectionViewPanel(app: app) { win.sectionPanel = false }
            } else if app.sectionActive {
                HStack(spacing: 4) {
                    Button { win.sectionPanel = true } label: {
                        Label("Section view", systemImage: "square.split.diagonal").padding(.leading, 14).frame(minHeight: 44)
                    }
                    .accessibilityHint("Opens the section view panel")
                    .flowTarget("section-card-open") { win.sectionPanel = true }
                    Button { app.setSectionRatio(0) } label: {
                        Text("Turn off").fontWeight(.semibold).foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 14).frame(minHeight: 44)
                    }
                    .accessibilityLabel("Turn off section view")
                    .flowTarget("section-card-off") { app.setSectionRatio(0) }
                }
                .buttonStyle(.pointer)
                .font(.callout)
                .fixedSize()
                .canvasGlass(Capsule())
                .flowFrame("section-card")
            }
        }
    }
}

/// GLCanvas3D::_render_section_view_panel: the tips, "Section view", the ratio slider and its field (0…1, two decimals),
/// Set viewing angle, and the desktop's Reset, here named by what it does (disabled while the view isn't cut). The
/// desktop's panel closes with its icon or Esc; this one has a close button too.
struct SectionViewPanel: View {
    @ObservedObject var app: AppModel
    let close: () -> Void

    var body: some View {
        let ratio = Binding(get: { app.sectionRatio }, set: { app.setSectionRatio($0) })
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text("Section view").font(.headline)
                // The desktop's tips button; the iPad's inputs for the same actions.
                Menu {
                    Text("⌥ + Scroll: Move section plane")
                    Text("Long press on icon: Toggle section view")
                    Text("Long press on icon: Set viewing angle")
                } label: { Image(systemName: "questionmark.circle").frame(width: 36, height: 36).contentShape(Rectangle()) }
                    .accessibilityLabel("Tips")
                    .accessibilityIdentifier("section-tips")
                Spacer(minLength: 0)
                Button(action: close) { Image(systemName: "xmark").fontWeight(.semibold).frame(width: 44, height: 36) }
                    .buttonStyle(.pointer)
                    .accessibilityLabel("Close")
                    .flowTarget("section-close", close)
            }
            HStack(spacing: 10) {
                Slider(value: ratio, in: 0...1)
                    .accessibilityIdentifier("section-slider")
                TextField("", value: ratio, format: .number.precision(.fractionLength(2)))
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)
                    .numberSteps(value: ratio, by: 0.01, min: 0, max: 1)
                    .frame(width: 64)
                    .accessibilityIdentifier("section-field")
            }
            HStack(spacing: 10) {
                Button { app.alignSection() } label: { Text("Set viewing angle").frame(minHeight: 28) }
                    .accessibilityIdentifier("section-align")
                Spacer(minLength: 0)
                Button { app.setSectionRatio(0) } label: { Text("Turn off").frame(minHeight: 28) }
                    .disabled(!app.sectionActive)
                    .flowTarget("section-reset") { app.setSectionRatio(0) }
            }
            .buttonStyle(.bordered)
        }
        .font(.callout)
        .padding(.leading, 16).padding(.trailing, 10).padding(.top, 6).padding(.bottom, 12)
        .frame(width: 330)
        .canvasGlass(RoundedRectangle(cornerRadius: 18))
        .flowFrame("section-panel")
    }
}

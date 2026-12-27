import SwiftUI
import UIKit

/// 2.5.1's CloneDialog (src/slic3r/GUI/CloneDialog.cpp), from the core's spec (menu.run {id: "clone"}, T14):
/// "Number of copies:" (a spin box, 1 to 1000), "Auto arrange plate after cloning:" (a check box that starts from the
/// app config's auto_arrange), then Fill (tooltip "Fill bed with instances"), OK and Cancel. The object menu's Clone
/// and Edit ▸ Clone Selected both open it.
@MainActor final class CloneDialogModel: ObservableObject {
    @Published var count: Int
    @Published var arrange: Bool
    let title: String, label: String, arrangeLabel: String, firstLabel: String
    let id: String, firstID: String
    let range: ClosedRange<Int>
    /// The dialog on screen, for the scripted flow.
    static weak var shown: CloneDialogModel?

    init(spec r: [String: Any]) {
        let lo = JSON.int(r, "min", 1), hi = max(lo, JSON.int(r, "max", 1000))
        range = lo...hi
        count = min(max(JSON.int(r, "value", 1), lo), hi)
        arrange = JSON.bool(r, "arrange")
        title = JSON.string(r, "title", "Clone")
        label = JSON.string(r, "label", "Number of copies:")
        arrangeLabel = JSON.string(r, "arrange_label", "Auto arrange plate after cloning:")
        let first = JSON.dict(r, "first")
        firstLabel = JSON.string(first, "label", "Fill bed with instances")
        firstID = JSON.string(first, "id", "fill_bed")
        id = JSON.string(r, "id", "clone")
    }

    /// The spin box's value as OK reads it (SpinInput clamps to its range).
    var copies: Int { min(max(count, range.lowerBound), range.upperBound) }
    func step(_ d: Int) { count = min(max(copies + d, range.lowerBound), range.upperBound) }
}

struct CloneDialogView: View {
    enum Answer { case ok(Int, Bool), fill, cancel }
    @ObservedObject var model: CloneDialogModel
    let answer: (Answer) -> Void

    var body: some View {
        let ok = { answer(.ok(model.copies, model.arrange)) }
        let fill = { answer(.fill) }
        let cancel = { answer(.cancel) }
        let up = { model.step(1) }, down = { model.step(-1) }
        let flip = { model.arrange.toggle() }
        VStack(alignment: .leading, spacing: 18) {
            Text(model.title).font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 20, verticalSpacing: 14) {
                GridRow {
                    Text(model.label)
                    HStack(spacing: 8) {
                        TextField("", value: $model.count, format: .number)
                            .onSubmit(ok)   // Return in the field is OK, as in the desktop's dialog
                            .keyboardType(.numberPad)
                            .multilineTextAlignment(.trailing)
                            .textFieldStyle(.roundedBorder)
                            .numberSteps(value: $model.count, min: model.range.lowerBound, max: model.range.upperBound)
                            .frame(width: 80)
                            .flowTarget("clone-count")
                        // The spin box's arrows.
                        HStack(spacing: 0) {
                            Button(action: down) { Image(systemName: "minus").frame(width: 34, height: 28) }
                                .disabled(model.copies <= model.range.lowerBound).flowTarget("clone-count-down", down)
                            Divider().frame(height: 18)
                            Button(action: up) { Image(systemName: "plus").frame(width: 34, height: 28) }
                                .disabled(model.copies >= model.range.upperBound).flowTarget("clone-count-up", up)
                        }
                        .buttonStyle(.pointer)
                        .background(RoundedRectangle(cornerRadius: 8).fill(Color(uiColor: .tertiarySystemFill)))
                    }
                }
                GridRow {
                    Text(model.arrangeLabel).fixedSize(horizontal: false, vertical: true)
                    // The desktop's CheckBox.
                    Button(action: flip) {
                        Image(systemName: model.arrange ? "checkmark.square.fill" : "square").font(.title3)
                            .foregroundStyle(model.arrange ? Color.accentColor : Color(uiColor: .secondaryLabel))
                    }
                    .buttonStyle(.pointer).accessibilityValue(model.arrange ? "on" : "off").flowTarget("clone-arrange", flip)
                }
            }
            HStack {
                Button("Fill", action: fill).tip(model.firstLabel).accessibilityHint(model.firstLabel).flowTarget("clone-fill", fill)
                Spacer()
                Button("Cancel", role: .cancel, action: cancel).flowTarget("clone-cancel", cancel)
                Button("OK", action: ok).buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction).flowTarget("clone-ok", ok)
            }
        }
        .padding(22)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .flowTarget("clone-dialog")
    }
}

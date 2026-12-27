import SwiftUI

/// T64: 2.5.1's ColorDecomposeDialog "Decompose Color" (question kind `color_decompose`): the material type, the target
/// colour beside the mix that comes closest, and the mixes to choose from: "Material List" (Arbitrary Mode), CMYW and RYBW
/// (Standard Mode). The core computes; every choice comes back as a new question.
@MainActor final class ColorDecomposeModel: LoopingQuestion {
    static weak var current: ColorDecomposeModel?

    struct Card: Identifiable { let id: Int; let title: String; let parts: [(color: String, ratio: Int)] }
    var cards: [Card] {
        JSON.array(q, "cards").filter { JSON.bool($0, "visible") }.map { c in
            let mode = JSON.int(c, "mode")
            return Card(id: mode, title: mode == 0 ? string("material_list", "Material List") : mode == 1 ? "CMYW" : "RYBW",
                        parts: JSON.array(c, "components").map { (JSON.string($0, "color"), JSON.int($0, "ratio")) })
        }
    }
    var items: [(index: Int, label: String, group: Bool)] {
        JSON.array(q, "items").enumerated().map { ($0.offset, JSON.string($0.element, "label"), JSON.bool($0.element, "group")) }
    }
    var selection: Int { JSON.int(q, "selection", -1) }
    var mode: Int { JSON.int(q, "mode") }
    var canConfirm: Bool { JSON.bool(q, "ok") }

    func choose(type: Int) { if type != selection { post(["action": "type", "selection": type]) } }
    func choose(mode m: Int) { if m != mode { post(["action": "mode", "mode": m]) } }
    func confirm() { if canConfirm { post(["action": "ok"], last: true) } }
    func cancel() { post(["action": "cancel"], last: true) }

    static func rgb(_ hex: String) -> String {
        guard let v = Int(hex.dropFirst().prefix(6), radix: 16) else { return "" }
        return "RGB: \(v >> 16 & 255), \(v >> 8 & 255), \(v & 255)"
    }
}

struct ColorDecomposeView: View {
    @EnvironmentObject var density: DensityModel
    @ObservedObject var model: ColorDecomposeModel

    var body: some View {
        let d = density.current
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(JSON.string(model.q, "title", "Decompose Color")).font(.system(size: d.font + 2, weight: .semibold))
                typeMenu(d)
                VStack(alignment: .leading, spacing: 8) {
                    Text(model.string("target", "Target Color")).font(.system(size: d.font, weight: .medium))
                    HStack(spacing: 10) {
                        color(JSON.string(model.q, "target"), d)
                        Image(systemName: "arrow.right").foregroundStyle(.secondary)
                        color(JSON.string(model.q, "matched"), d)
                    }
                }
                Divider()
                Text(model.string("select", "Select Color Decomposition")).font(.system(size: d.font, weight: .medium))
                let cards = model.cards
                HStack(alignment: .top, spacing: 16) {
                    if JSON.bool(model.q, "arbitrary") {
                        column(model.string("arbitrary", "Arbitrary Mode"), cards.filter { $0.id == 0 }, d)
                    }
                    if cards.contains(where: { $0.id != 0 }) {
                        column(model.string("standard", "Standard Mode"), cards.filter { $0.id != 0 }, d)
                    }
                }
                let hint = JSON.string(model.q, "hint"), warning = JSON.string(model.q, "warning")
                if !hint.isEmpty { Text(hint).font(.system(size: d.font - 1)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
                if !warning.isEmpty {
                    Label(warning, systemImage: "exclamationmark.triangle").font(.system(size: d.font - 1))
                        .padding(8).frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 6))
                }
                HStack {
                    Spacer()
                    Button(model.string("cancel", "Cancel")) { model.cancel() }.buttonStyle(.bordered)
                        .flowTarget("decompose-cancel") { model.cancel() }
                    Button(model.string("ok", "OK")) { model.confirm() }.buttonStyle(.borderedProminent)
                        .disabled(!model.canConfirm || model.busy)
                        .flowTarget("decompose-ok") { model.confirm() }
                }
            }
            .padding(d.pad + 6)
        }
        .onAppear { ColorDecomposeModel.current = model }
    }

    private func color(_ hex: String, _ d: Density) -> some View {
        HStack(spacing: 6) {
            NumberedSwatch(hex: hex, size: 28)
            Text(ColorDecomposeModel.rgb(hex)).font(.system(size: d.font - 1)).monospacedDigit()
        }
    }

    /// The material selector: group headings ("Project Filament List", "Standard Mode Recommendations") and their types.
    private func typeMenu(_ d: Density) -> some View {
        let items = model.items
        return Menu {
            ForEach(items, id: \.index) { it in
                if it.group { Text(it.label) } else {
                    Button { model.choose(type: it.index) } label: {
                        if it.index == model.selection { Label(it.label, systemImage: "checkmark") } else { Text(it.label) }
                    }
                }
            }
        } label: {
            HStack {
                Text(items.first { $0.index == model.selection }?.label ?? " ").font(.system(size: d.font)).lineLimit(1)
                Spacer()
                Image(systemName: "chevron.down").font(.system(size: d.font - 3)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).frame(minHeight: max(32, d.row))
            .background(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.4)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pointer).disabled(model.busy).flowFrame("decompose-type")
    }

    private func column(_ title: String, _ cards: [ColorDecomposeModel.Card], _ d: Density) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: d.font - 1)).foregroundStyle(.secondary)
            HStack(alignment: .top, spacing: 10) { ForEach(cards) { card($0, d) } }
        }
    }

    private func card(_ c: ColorDecomposeModel.Card, _ d: Density) -> some View {
        let on = c.id == model.mode
        return Button { model.choose(mode: c.id) } label: {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(c.title).font(.system(size: d.font - 1, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
                    Spacer(minLength: 4)
                    Image(systemName: on ? "checkmark.square.fill" : "square").foregroundStyle(on ? Theme.accent : Color.secondary)
                }
                Divider()
                HStack(alignment: .top, spacing: 6) {
                    ForEach(Array(c.parts.enumerated()), id: \.offset) { _, p in
                        VStack(spacing: 3) {
                            NumberedSwatch(hex: p.color, size: 22)
                            Text("\(p.ratio)%").font(.system(size: max(10, d.font - 4))).monospacedDigit().fixedSize()
                        }
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(8).frame(minWidth: 128, minHeight: 111, alignment: .topLeading).fixedSize(horizontal: true, vertical: false)
            .background(RoundedRectangle(cornerRadius: 8).stroke(on ? Theme.accent : Color.secondary.opacity(0.35), lineWidth: on ? 2 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(.pointer).disabled(model.busy)
        .flowTarget("decompose-mode-\(c.id)") { model.choose(mode: c.id) }
    }
}

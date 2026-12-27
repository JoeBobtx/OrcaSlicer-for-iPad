import GameController
// OrcaSlicer for iPad: the Design tab's tools over the 3D view (T72). Modelling shows one button per row of the
// desktop's verb table, a sketch shows its drawing tools; both are filled from `cad.verbs`.
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct DesignToolbarView: View {
    @EnvironmentObject var design: DesignModel
    @EnvironmentObject var win: WindowModel
    @EnvironmentObject var density: DensityModel
    @ObservedObject private var pencil = PencilModel.shared

    private static let rowIcons = ["design_sketch", "design_extrude", "design_hole", "design_filletedge", "design_pattern", "design_move", "design_plane", "design_edit", "design_zoom"]

    var body: some View {
        if win.tab == .design, !design.verbs.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    if design.sketching { sketchTools } else { modelTools }
                }
                .padding(.horizontal, 6)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .fixedSize(horizontal: false, vertical: true)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
            .tint(Theme.accent)
        }
    }

    @ViewBuilder private var modelTools: some View {
        button("design_new_sketch", "Create a new sketch", id: "sketch", on: design.choosingPlane) { design.newSketch() }
        ForEach(design.rows.indices, id: \.self) { r in
            let list = design.verbs.filter { !$0.sketch && $0.row == r }
            if !list.isEmpty {
                group(design.rows[r].name, Self.rowIcons[min(r, 8)], id: "row-\(r)") {
                    ForEach(list) { item($0) }
                    if r == 0 {
                        Button { design.textOpen = true } label: { Label("Text", image: "design_text") }
                        Button { design.importSvg() } label: { Label("SVG", image: "design_svg") }
                    }
                }
            }
        }
        Divider().frame(height: 24)
        history
        button("design_cut", "Section View", id: "section", on: JSON.bool(design.section, "on")) { design.send("view.section") }
        button("toolbar_flatten", "Place on Face", id: "place", enabled: JSON.int(design.pick, "face", -1) >= 0) { design.send("place_on_face") }
    }

    @ViewBuilder private var sketchTools: some View {
        button("design_check", "Finish the sketch", id: "finish") { design.send("sketch.finish") }
        button("design_delete", "Discard the sketch", id: "cancel") { discard() }
        if pencil.seen {
            button("", "Draw with Apple Pencil only", system: "applepencil", id: "pencil-only", on: pencil.only) { pencil.only.toggle() }
        }
        Divider().frame(height: 24)
        button("design_select", "Select", id: "select", on: design.mode == "select") { design.send("sketch.tool", ["mode": "select"]) }
        let list = design.verbs.filter(\.sketch)
        ForEach(families(list), id: \.self) { f in
            let tools = list.filter { ($0.family.isEmpty ? $0.id : $0.family) == f }
            let live = tools.first { DesignModel.modes[$0.id] == design.mode }
            if f == "sk_constrain" || tools.contains(where: { $0.id == "sk_constrain" }) { constrain }
            else if tools.count == 1 {
                let v = tools[0]
                button(v.icon, v.name, id: v.id, on: live != nil || v.id == "sk_construct" && JSON.bool(design.sketch, "construction"),
                       enabled: design.applies(v) || v.id == "sk_construct" || v.id == "sk_text" || v.id == "sk_svg") { design.run(v) }
            } else {
                group(f, (live ?? tools[0]).icon, id: "family-\(f)", on: live != nil) { ForEach(tools) { item($0) } }
            }
        }
        Divider().frame(height: 24)
        history
    }

    /// The sketch's families in the table's order.
    private func families(_ list: [DesignModel.Verb]) -> [String] {
        var out: [String] = []
        for v in list {
            let f = v.family.isEmpty ? v.id : v.family
            if !out.contains(f) { out.append(f) }
        }
        return out
    }

    /// The constraints of the selected lines and points (DesignPanel's constraint row).
    private var constrain: some View {
        group("Constrain", "design_constrain", id: "constrain", on: design.mode == "constrain") {
            ForEach(DesignModel.constraintNames.prefix(21), id: \.id) { c in
                Button { design.send("sketch.constrain", ["type": c.id]) } label: { Label(c.title, image: c.icon) }
            }
        }
    }

    @ViewBuilder private var history: some View {
        button("design_undo", "Undo", system: "arrow.uturn.backward", id: "undo", enabled: design.canUndo) { design.undo() }
        button("design_redo", "Redo", system: "arrow.uturn.forward", id: "redo", enabled: design.canRedo) { design.undo(redo: true) }
    }

    private func discard() {
        guard JSON.int(design.sketch, "entities") > 0, let host = design.host else { design.send("sketch.cancel"); return }
        let a = UIAlertController(title: "Discard sketch", message: "Discard this sketch and everything drawn in it?", preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Discard", style: .destructive) { _ in design.send("sketch.cancel") })
        a.addAction(UIAlertAction(title: "Keep drawing", style: .cancel))
        host.topPresenter.present(a, animated: true)
    }

    /// One verb of a menu; what does not fit the pick is grey, and one without an action says why.
    @ViewBuilder private func item(_ v: DesignModel.Verb) -> some View {
        Button { design.run(v) } label: {
            Label { Text(v.name) } icon: { Image(v.icon) }
            if v.action.isEmpty && !v.refusal.isEmpty { Text(v.refusal) }
            else if let k = DesignModel.keyHints[v.id], GCKeyboard.coalesced != nil { Text(k) }
        }
        .disabled(v.action.isEmpty)
    }

    private func face(_ icon: String, _ system: String?, _ d: Density, _ on: Bool, _ enabled: Bool) -> some View {
        Group {
            if let system { Image(systemName: system).font(.system(size: d.font, weight: .medium)) } else { OrcaIcon(icon, size: d.icon, enabled: enabled) }
        }
        .frame(width: d.hit, height: d.hit)
        .background(on ? Theme.accent.opacity(0.25) : .clear, in: RoundedRectangle(cornerRadius: 7))
        .opacity(enabled ? 1 : 0.4)
        .contentShape(Rectangle())
    }

    private func button(_ icon: String, _ label: String, system: String? = nil, id: String, on: Bool = false, enabled: Bool = true,
                        _ action: @escaping () -> Void) -> some View {
        Button(action: action) { face(icon, system, density.current, on, enabled) }
            .buttonStyle(.pointer).disabled(!enabled).tip(label).accessibilityLabel(label).flowTarget("design-\(id)", action)
    }

    private func group<C: View>(_ label: String, _ icon: String, id: String, on: Bool = false, @ViewBuilder _ items: () -> C) -> some View {
        Menu(content: items) { face(icon, nil, density.current, on, true) }
            .menuOrder(.fixed).buttonStyle(.pointer).tip(label).accessibilityLabel(label).flowTarget("design-\(id)")
    }
}

/// A STEP or mesh file for "Import STEP" and "Import mesh", copied into the caches.
@MainActor final class DesignFilePicker: NSObject, UIDocumentPickerDelegate {
    static let shared = DesignFilePicker()
    /// The scripted flow's file in place of the system picker; used once.
    static var testPick: URL?
    private var picked: ((URL) -> Void)?

    func pick(_ extensions: [String], from vc: MainViewController, _ done: @escaping (URL) -> Void) {
        if let u = Self.testPick {
            Self.testPick = nil
            if let c = SvgFilePicker.cacheCopy(u) { done(c) }
            return
        }
        picked = { [weak vc] url in
            if extensions.contains(url.pathExtension.lowercased()) { return done(url) }
            vc?.app.report(EngineError(kind: "Open", message: "OrcaSlicer can't open \(url.lastPathComponent)."))
        }
        let p = UIDocumentPickerViewController(forOpeningContentTypes: DriveFolder.types(for: extensions) + [.data], asCopy: true)   // .data: see DriveFolder.pickerTypes
        p.delegate = self
        vc.topPresenter.present(p, animated: true)
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let url = urls.first, let copy = SvgFilePicker.cacheCopy(url) else { return }
        picked?(copy)
        picked = nil
    }
}

/// The system colour panel for a body's colour; sent once, when it closes.
@MainActor final class DesignColorPicker: NSObject, UIColorPickerViewControllerDelegate {
    static let shared = DesignColorPicker()
    private var done: (([Double]) -> Void)?
    private var chosen: UIColor?

    func pick(_ now: [Double], from vc: MainViewController, _ done: @escaping ([Double]) -> Void) {
        self.done = done
        chosen = nil
        let p = UIColorPickerViewController()
        p.supportsAlpha = false
        if now.count >= 3 { p.selectedColor = UIColor(red: now[0], green: now[1], blue: now[2], alpha: 1) }
        p.delegate = self
        vc.topPresenter.present(p, animated: true)
    }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) { chosen = color }

    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        if let c = chosen, c.getRed(&r, green: &g, blue: &b, alpha: &a) { done?([r, g, b, 1].map { min(1, max(0, Double($0))) }) }
        done = nil
    }
}

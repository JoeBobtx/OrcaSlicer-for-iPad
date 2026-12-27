import UIKit

/// One button of the canvas toolbar, in upstream order: GLCanvas3D::_init_main_toolbar (add …
/// variable layer height), then GLGizmosManager::init's gizmos (move … brim ears), then the
/// assembly-view toolbar. Names are upstream's tooltips; icons are upstream's SVGs.
struct CanvasTool: Identifiable, Hashable {
    enum Group: Int { case main, edit, gizmo, assembly }
    let id: String
    let icon: String
    let title: String
    let group: Group

    static let all: [CanvasTool] = [
        .init(id: "add", icon: "toolbar_open", title: "Add", group: .main),
        .init(id: "addplate", icon: "toolbar_add_plate", title: "Add plate", group: .main),
        .init(id: "orient", icon: "toolbar_orient", title: "Auto orient", group: .main),
        .init(id: "arrange", icon: "toolbar_arrange", title: "Arrange all objects", group: .main),
        .init(id: "more", icon: "instance_add", title: "Add instance", group: .edit),
        .init(id: "fewer", icon: "instance_remove", title: "Remove instance", group: .edit),
        .init(id: "splitobjects", icon: "split_objects", title: "Split to objects", group: .edit),
        .init(id: "splitvolumes", icon: "split_parts", title: "Split to parts", group: .edit),
        .init(id: "layersediting", icon: "toolbar_variable_layer_height", title: "Variable layer height", group: .edit),
        .init(id: "move", icon: "toolbar_move", title: "Move", group: .gizmo),
        .init(id: "rotate", icon: "toolbar_rotate", title: "Rotate", group: .gizmo),
        .init(id: "scale", icon: "toolbar_scale", title: "Scale", group: .gizmo),
        .init(id: "flatten", icon: "toolbar_flatten", title: "Lay on Face", group: .gizmo),
        .init(id: "cut", icon: "toolbar_cut", title: "Cut", group: .gizmo),
        .init(id: "meshboolean", icon: "toolbar_meshboolean", title: "Mesh Boolean", group: .gizmo),
        .init(id: "support", icon: "toolbar_support", title: "Support Painting", group: .gizmo),
        .init(id: "seam", icon: "toolbar_seam", title: "Seam painting", group: .gizmo),
        .init(id: "fuzzyskin", icon: "toolbar_fuzzy_skin_paint", title: "Paint-on fuzzy skin", group: .gizmo),
        .init(id: "mmu", icon: "mmu_segmentation", title: "Color Painting", group: .gizmo),
        .init(id: "texture", icon: "toolbar_texture_displacement", title: "Texture displacement", group: .gizmo),
        .init(id: "emboss", icon: "toolbar_text", title: "Emboss", group: .gizmo),
        .init(id: "svg", icon: "svg_part", title: "SVG", group: .gizmo),
        .init(id: "measure", icon: "toolbar_measure", title: "Measure", group: .gizmo),
        .init(id: "assembly", icon: "toolbar_assembly", title: "Assemble", group: .gizmo),
        .init(id: "simplify", icon: "reduce_triangles", title: "Simplify", group: .gizmo),
        .init(id: "brimears", icon: "toolbar_brimears", title: "Brim Ears", group: .gizmo),
        .init(id: "assembly_view", icon: "toolbar_assemble", title: "Assembly View", group: .assembly),
    ]

    /// Upstream's shortcut hint in the tooltip, where the Mac shows one.
    var shortcut: String? {
        ShortcutKeys.tools[id].flatMap { ShortcutKeys.label($0) }
    }
    var tooltip: String {
        let tip = shortcut.map { "\(title) [\($0)]" } ?? title
        // GLCanvas3D::_init_main_toolbar (2.5.1): the Arrange item names both of its shortcuts, one per line.
        return id == "arrange" ? tip + "\nArrange objects on selected plates" + (ShortcutKeys.label("arrange_plate", words: true).map { " [\($0)]" } ?? "") : tip
    }

    /// Round 5b: tools this build cannot do yet. They stay in place, dimmed, and a tap says
    /// "not built yet" (Done 9: no dead controls).
    static let notBuilt: Set<String> = []
    var built: Bool { !Self.notBuilt.contains(id) }
    /// The number panels (GizmoPanel.kt): the core's gizmo name.
    var gizmo: String? { ["move": "Move", "rotate": "Rotate", "scale": "Scale", "flatten": "Lay on face", "cut": "Cut", "support": "Support painting", "seam": "Seam painting", "fuzzyskin": "Fuzzy skin painting", "mmu": "Color painting",
                         "simplify": "Simplify", "meshboolean": "Mesh boolean", "brimears": "Brim ears",
                         "measure": "Measure", "assembly": "Assemble", "texture": "Texture displacement",
                         "emboss": "Text shape", "svg": "SVG",
                         "layersediting": LayersPanelView.gizmo][id] }
}

/// Preferences ▸ Interface ▸ Toolbar labels (off by default): the canvas toolbar shows each
/// tool's name under its icon, at every width (the system folds tools into the overflow menu).
final class ToolbarPrefs: ObservableObject {
    static let shared = ToolbarPrefs()
    @Published var labels: Bool = UserDefaults.standard.bool(forKey: "ToolbarLabels") {
        didSet { UserDefaults.standard.set(labels, forKey: "ToolbarLabels") }
    }
}

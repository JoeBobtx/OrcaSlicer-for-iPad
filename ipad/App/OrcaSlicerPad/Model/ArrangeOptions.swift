import Foundation

/// T30: 2.5.1's Arrange options window (GLCanvas3D::_render_arrange_menu over GLCanvas3D::ArrangeSettings), as the core
/// reports it in `arrange.options`. The core keeps the settings, their app config keys and the window's rules (two sets
/// picked by the print sequence: `mode` "fff" by layer, "fff_seq_print" by object; Align to Y axis off and disabled
/// under Auto rotate; Avoid extrusion calibration region only for a BBL printer that scans the first layer).
struct ArrangeOptions: Equatable {
    var title = "Arrange options"
    var mode = "fff"
    var distance = 0.0
    var sliderMin = 0.0, sliderMax = 100.0, sliderStep = 0.05
    var enableRotation = false
    var allowMultiMaterials = false
    var avoidCaliRegion = false, showAvoidCaliRegion = false
    var alignToY = false, alignToYEnabled = true
    var labels: [String: String] = [:]

    init() {}
    init(_ r: [String: Any]) {
        title = JSON.string(r, "title", title)
        mode = JSON.string(r, "mode", mode)
        distance = JSON.double(r, "distance")
        let s = JSON.dict(r, "distance_slider")
        sliderMin = JSON.double(s, "min", 0)
        sliderMax = JSON.double(s, "max", 100)
        sliderStep = JSON.double(s, "step", 0.05)
        enableRotation = JSON.bool(r, "enable_rotation")
        allowMultiMaterials = JSON.bool(r, "allow_multi_materials_on_same_plate")
        avoidCaliRegion = JSON.bool(r, "avoid_extrusion_cali_region")
        showAvoidCaliRegion = JSON.bool(r, "show_avoid_extrusion_cali_region")
        alignToY = JSON.bool(r, "align_to_y_axis")
        alignToYEnabled = JSON.bool(r, "align_to_y_axis_enabled", true)
        labels = (r["labels"] as? [String: String]) ?? [:]
    }

    /// 2.5.1's English text when the core sends no label.
    func label(_ key: String) -> String {
        if let l = labels[key], !l.isEmpty { return l }
        return ["spacing": "Spacing", "auto_spacing": "0 means auto spacing.",
                "enable_rotation": "Auto rotate for arrangement",
                "allow_multi_materials_on_same_plate": "Allow multiple materials on same plate",
                "avoid_extrusion_cali_region": "Avoid extrusion calibration region",
                "align_to_y_axis": "Align to Y axis", "arrange": "Arrange", "reset": "Reset"][key] ?? key
    }

    /// The number box's text (2.5.1's BBLDragFloat "%.2f").
    static func distanceText(_ d: Double) -> String { String(format: "%.2f", d) }
}

extension AppModel {
    /// The popup opens on the core's current set (the print sequence may have changed since).
    func refreshArrangeOptions() async {
        if let r = await run(Cmd.arrangeOptions) { arrangeOptions = ArrangeOptions(r) }
    }

    /// One control's change (arrange.options.set); the popup redraws from the reply. False on an error (shown).
    @discardableResult
    func setArrangeOption(_ key: String, _ value: Any) async -> Bool {
        guard let r = await run(Cmd.arrangeOptionsSet, [key: value]) else { await refreshArrangeOptions(); return false }
        arrangeOptions = ArrangeOptions(r)
        return true
    }

    /// The popup's Reset: defaults, Align to Y axis for an i3 printer, the stored keys erased.
    func resetArrangeOptions() async {
        if let r = await run(Cmd.arrangeOptionsReset) { arrangeOptions = ArrangeOptions(r) }
    }
}

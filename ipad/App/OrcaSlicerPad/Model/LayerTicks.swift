import Foundation

/// T33: one custom G-code tick of Preview's layer slider (ticks.get `ticks`; 2.5.1 IMSlider's TickCode).
struct LayerTick: Equatable, Identifiable {
    let layer: Int
    let z: Double
    /// CustomGCode::Type: 0 ColorChange, 1 PausePrint, 2 ToolChange, 3 Template, 4 Custom.
    let type: Int
    let extruder: Int
    let color: String
    let extra: String
    var id: Int { layer }

    static let colorChange = 0, pause = 1, toolChange = 2, template = 3, custom = 4

    /// IMSlider::draw_custom_label_block's text.
    var label: String {
        switch type {
        case Self.colorChange, Self.toolChange: return "Color"
        case Self.pause: return "Pause"
        case Self.template: return "Template"
        case Self.custom: return "Custom"
        default: return ""
        }
    }

    /// IMSlider::show_tooltip(TickCode)'s text; LayerTickMark puts the time line (slider.times) on top.
    var tooltip: String {
        switch type {
        case Self.pause: return "Pause:"
        case Self.toolChange: return "Change Filament"
        case Self.template: return "Custom Template:"
        case Self.custom: return "Custom G-code: \"\(extra)\""
        default: return ""
        }
    }
}

/// T33: the core's Add / Edit menu for one layer of the slider (ticks.get with `layer`): its items (label, id, enabled,
/// tooltip, color, children), a Custom tick's text, and the dialogs' strings.
struct TickMenu {
    let layer: Int
    let items: [[String: Any]]
    let custom: String
    let labels: [String: Any]

    /// What the menu shows (a menu button rebuilds its UIMenu only when this changes).
    var signature: String {
        func sig(_ items: [[String: Any]]) -> String {
            items.map { n in
                "\(JSON.string(n, "id"))|\(JSON.string(n, "label"))|\(JSON.bool(n, "enabled", true))|\(JSON.string(n, "color"))"
                    + (n["children"] != nil ? "[\(sig(JSON.array(n, "children")))]" : "")
            }.joined(separator: ";")
        }
        return "\(layer):\(sig(items))"
    }
}

extension AppModel {
    private func tickArgs(_ layer: Int) -> [String: Any] {
        ["plate": currentPlate, "layers": preview.layers, "layer": layer]
    }

    /// ticks.get for the slider's layers: the ticks, and the menu for `layer` (the upper thumb's).
    func loadTicks(layer: Int) async {
        guard !engine.isMock, preview.loaded, preview.layers.count > 1 else {
            if !ticks.isEmpty { ticks = [] }
            tickMenu = nil
            return
        }
        guard let r = try? await engine.call("ticks.get", tickArgs(layer)) else { return }
        let t = JSON.array(r, "ticks").map {
            LayerTick(layer: JSON.int($0, "layer"), z: JSON.double($0, "z"), type: JSON.int($0, "type"), extruder: JSON.int($0, "extruder"),
                      color: JSON.string($0, "color"), extra: JSON.string($0, "extra"))
        }
        if t != ticks { ticks = t }
        tickMenu = TickMenu(layer: layer, items: JSON.array(r, "menu"), custom: JSON.string(r, "custom"), labels: JSON.dict(r, "labels"))
    }

    /// ticks.change at `layer` (`what`: pause, custom with `gcode`, edit, template, tool:N, delete; anything else adds a
    /// ColorChange). False when the core refuses it (a null result: the item is off, or another kind of tick is there):
    /// no error is shown, as 2.5.1's greyed item does nothing.
    @discardableResult
    func changeTick(layer: Int, what: String, gcode: String? = nil) async -> Bool {
        guard !engine.isMock, preview.loaded else { return false }
        var args = tickArgs(layer)
        args["what"] = what
        if let gcode { args["gcode"] = gcode }
        tickChangeRunning = true
        defer { tickChangeRunning = false }
        do {
            let r = try await engine.call("ticks.change", args)
            guard JSON.bool(r, "changed") else {
                log("ticks.change \(what) at layer \(layer + 1): refused")
                return false
            }
            await loadTicks(layer: layer)
            return true
        } catch {
            report(error)
            return false
        }
    }
}

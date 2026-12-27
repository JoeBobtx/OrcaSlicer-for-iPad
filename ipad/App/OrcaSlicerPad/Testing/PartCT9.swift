import UIKit

/// FLOW_ONLY=t9 (feature list T9): the View menu's Preview items, Show G-code Window (C in Preview,
/// show_gcode_window) and Show IDEX/IQEX Toolhead (show_imex_toolhead_boxes, offered on an IDEX/IQEX printer).
extension ScriptedFlow {
    static let t9Steps = ["t9-gcode-window", "t9-idex-toolhead"]

    static func partCT9(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.hasObjects else {
            for s in t9Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core's G-code and printer" : "fixtures missing") }
            return
        }
        vc.win.gizmo = nil
        let canvas = vc.canvas
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func enabled(_ a: MenuAction) -> Bool { let c = a.command(); vc.validate(c); return !c.attributes.contains(.disabled) }
        func checked(_ a: MenuAction) -> Bool { let c = a.command(); vc.validate(c); return c.state == .on }
        func option(_ k: String) async -> Bool { await app.refreshViewOptions(); return JSON.bool(app.viewOptions, k) }
        func items(_ es: [MenuSpec.Entry]) -> [MenuAction] {
            es.flatMap { e -> [MenuAction] in
                switch e { case .item(let a): return [a]; case .separator: return []; case .submenu(_, let s): return items(s); case .recent: return [] }
            }
        }

        if want("t9-gcode-window") {
            // GCodeWindow: the lines around the current move, at the canvas's right edge left of the layer slider.
            let key = "show_gcode_window"
            if await option(key) { app.setViewOption(key, false); _ = await wait(3) { !JSON.bool(app.viewOptions, key) } }
            vc.win.tab = .prepare; await settle()
            let prepEnabled = enabled(.showGcodeWindow)
            app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }
            _ = vc.handleCanvasKey(keyCode: .keyboardC, chars: "c", mods: [])   // Prepare: GizmoCut's C, not the window
            let cPrepare = await option(key)
            vc.win.tab = .preview
            if !app.plateSliced { app.slicePlate(); _ = await wait(240) { app.slice == .done } }
            let loaded = await wait(15) { app.preview.loaded }
            // Folded, the legend leaves the window its room (under a long one not even a line may fit, T34).
            let folded = vc.win.legendFolded
            vc.win.legendFolded = true
            defer { vc.win.legendFolded = folded }
            await settle(800)
            let prevEnabled = enabled(.showGcodeWindow)
            await screen("t9-gcode-off"); let off = shot("t9-gcode-off")
            vc.perform(.showGcodeWindow)
            let on = await wait(3) { JSON.bool(app.viewOptions, key) }
            let menuOn = checked(.showGcodeWindow)
            await settle(900)
            await screen("t9-gcode-on"); let shown = shot("t9-gcode-on")
            // The window's side of the canvas: its right half up to the layer slider (88 pt from the edge).
            let f = canvas.convert(canvas.bounds, to: vc.view), s = vc.view.bounds.size
            let area = CGRect(x: f.midX / s.width, y: f.minY / s.height, width: (f.width / 2 - 88) / s.width, height: f.height / s.height)
            let px = off.flatMap { o in shown.map { $0.diff(o, area) } } ?? -1
            // The legend (top right since T56) stays clear: the window sits under it, and a covered legend would change nearly
            // all its pixels (its text may move by one).
            let lf = FlowTargets.shared.frame("previewLegend", in: vc.view) ?? .zero, lw = lf.width
            let legendArea = CGRect(x: lf.minX / s.width, y: lf.minY / s.height, width: lw / s.width, height: lf.height / s.height)
            let gf = FlowTargets.shared.frame("gcodeWindow", in: vc.view) ?? .zero, clear = gf.height > 100 && !gf.insetBy(dx: 1, dy: 1).intersects(lf)
            let pxLegend = lw > 0 ? (off.flatMap { o in shown.map { $0.diff(o, legendArea) } } ?? -1) : 0
            let lines = await app.gcodeLines(count: 21), cur = lines.first { $0.current }
            // A layer down: the window follows the new current move.
            let r = app.preview.range
            vc.setLayerRange(r.lowerBound, max(r.lowerBound, r.upperBound - 1)); await settle(300)
            let lines2 = await app.gcodeLines(count: 21), cur2 = lines2.first { $0.current }
            vc.setLayerRange(r.lowerBound, r.upperBound); await settle(300)
            // C in Preview turns it off again.
            let took = vc.handleCanvasKey(keyCode: .keyboardC, chars: "c", mods: [])
            let offAgain = await wait(3) { !JSON.bool(app.viewOptions, key) }
            await settle(600)
            await screen("t9-gcode-c-off"); let cOff = shot("t9-gcode-c-off")
            let pxBack = off.flatMap { o in cOff.map { $0.diff(o, area) } } ?? -1
            vc.win.tab = .prepare; await settle()
            func line(_ l: GcodeLine?) -> String { l.map { "\($0.id) \($0.command)\($0.parameters)" } ?? "none" }
            let ok = !prepEnabled && !cPrepare && loaded && prevEnabled && on && menuOn && px > 15000 && clear && pxLegend >= 0 && pxLegend < 1500 && lines.count >= 15 && cur != nil
                && cur2 != nil && cur2?.id != cur?.id && took && offAgain && pxBack >= 0 && pxBack < px / 10
            check("t9-gcode-window", ok,
                  "menu: Prepare \(prepEnabled ? "enabled" : "dimmed"), Preview \(prevEnabled ? "enabled" : "dimmed"), checked \(menuOn); "
                  + "C in Prepare: \(cPrepare ? "turned it on" : "not the window"); sliced \(loaded); on \(on): \(px) px differ "
                  + "in the window's area, \(pxLegend) on the legend (\(Int(lw)) pt wide, clear of the window \(clear)); \(lines.count) lines, current \(line(cur)); a layer down: \(line(cur2)); C: \(took), off \(offAgain), "
                  + "\(pxBack) px left")
        }

        if want("t9-idex-toolhead") {
            // MainFrame: after Show Gridlines; enabled in Preview on a printer with is_imex (here: the edited printer's
            // is_imex set, then put back); it flips show_imex_toolhead_boxes, which the core reads as on unless "false".
            let key = "show_imex_toolhead_boxes", imexField = SettingsStore.Field(key: "is_imex", index: nil)
            let view = items(MenuSpec.view.items)
            let at = view.firstIndex(of: .showIdexToolhead), grid = view.firstIndex(of: .showGridlines)
            let placed = at != nil && grid != nil && at! == grid! + 1 && MenuAction.showIdexToolhead.title == "Show IDEX/IQEX Toolhead"
            vc.win.tab = .preview; await settle()
            let imex0 = await option("is_imex"), plain = enabled(.showIdexToolhead)
            await app.settings.set(.printer, imexField, "1")
            let imex1 = await option("is_imex")
            let idex = enabled(.showIdexToolhead), shown0 = JSON.bool(app.viewOptions, key), menu0 = checked(.showIdexToolhead)
            vc.win.tab = .prepare; let inPrepare = enabled(.showIdexToolhead); vc.win.tab = .preview
            vc.perform(.showIdexToolhead)
            let flipped = await wait(3) { JSON.bool(app.viewOptions, key) != shown0 }, menu1 = checked(.showIdexToolhead)
            vc.perform(.showIdexToolhead)
            let back = await wait(3) { JSON.bool(app.viewOptions, key) == shown0 }
            if !shown0 { app.setViewOption(key, true); _ = await wait(3) { JSON.bool(app.viewOptions, key) } }   // the default: on
            await app.settings.set(.printer, imexField, "0")
            let imexEnd = await option("is_imex")
            vc.win.tab = .prepare; await settle()
            let ok = placed && !imex0 && !plain && imex1 && idex && menu0 == shown0 && !inPrepare && flipped && menu1 != menu0 && back && !imexEnd
            check("t9-idex-toolhead", ok,
                  "after Show Gridlines with its title: \(placed); Preview, is_imex \(imex0): \(plain ? "enabled" : "dimmed"); "
                  + "is_imex \(imex1): \(idex ? "enabled" : "dimmed"), checked \(menu0) (boxes \(shown0)); Prepare: \(inPrepare ? "enabled" : "dimmed"); "
                  + "toggle: \(flipped) (checked \(menu1)), again: \(back); is_imex put back: \(!imexEnd)")
        }
    }
}

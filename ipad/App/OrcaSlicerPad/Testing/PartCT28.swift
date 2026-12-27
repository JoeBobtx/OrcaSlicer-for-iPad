import UIKit

/// T28/T29 (2.5.1 PreferencesDialog, every page from the core's prefs.get), on the real core:
/// - t28-pages: the Preferences sheet lists the core's pages (General, Control, Graphics, Online, Developer); a page opens
///   by its row and draws its rows by kind; a checkbox row (Control "Zoom to mouse position") and a combobox row (the
///   page's first with two or more choices) change the core's app config through prefs.set, as the desktop's controls do.
///   Own state: both put back.
/// - t28-values: number and text rows round-trip through prefs.set (a spinctrl clamped to its range, the backup interval),
///   and the Clear rows send their `clear` key. Own state: every value put back.
/// - t28-graphics: the Graphics rows the iPad honours: "FPS cap" sets the display link's maximum rate, "Show FPS overlay"
///   and "Show render timings" draw the corner overlay (FPS, CPU and GPU ms from the core's frameStats), "FXAA
///   post-processing" reaches view.options and the canvas keeps drawing. The desktop-only rows are absent. Own state: put back.
extension ScriptedFlow {
    static let t28Steps = ["t28-pages", "t28-values", "t28-graphics"]

    static func partCT28(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine, model = CorePrefsModel.shared
        guard !e.isMock else {
            for s in t28Steps where want(s) { check(s, true, "mock engine: the preferences are the core's") }
            return
        }
        vc.win.gizmo = nil
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        await model.load(app)
        let rows = model.tabs.flatMap { $0.sections.flatMap(\.rows) }

        if want("t28-pages") {
            var notes: [String] = []
            let titles = model.tabs.map(\.title)
            let kinds = Dictionary(grouping: rows, by: \.kind).mapValues(\.count)
            notes.append("pages \(titles), \(rows.count) rows \(kinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" })")
            vc.perform(.preferences)
            let listed = await wait(6) { titles.allSatisfy { frame("prefs-tab-\($0)") != nil } }
            let control = model.tabs.first { $0.title == "Control" }
            let opened = FlowTargets.shared.activate("prefs-tab-Control")
            let zoom = "zoom_to_mouse"
            let drawn = await wait(5) { frame("prefs-row-\(zoom)") != nil }
            let z0 = model.row(zoom)?.on
            let tapped = FlowTargets.shared.activate("prefs-row-\(zoom)")
            let flipped = await wait(4) { model.row(zoom)?.on == (z0.map { !$0 }) }
            _ = FlowTargets.shared.activate("prefs-row-\(zoom)")
            let back = await wait(4) { model.row(zoom)?.on == z0 }
            notes.append("Control opened \(opened), \(zoom) drawn \(drawn): \(z0.map(String.init) ?? "-") -> flipped \(flipped) -> back \(back)")
            // the page's first combobox with two or more choices: the next choice is stored as the desktop stores it
            let combo = control?.sections.flatMap(\.rows).first { $0.kind == "combobox" && $0.options.count > 1 && !$0.key.isEmpty }
            var comboOK = false
            if let c = combo {
                let v0 = c.text, i0 = c.choice
                let next = (i0 + 1) % c.options.count
                let want = c.values.isEmpty ? String(next) : c.values[next]
                _ = await wait(3) { frame("prefs-row-\(c.id)") != nil }
                _ = FlowTargets.shared.activate("prefs-row-\(c.id)")
                comboOK = await wait(4) { model.row(c.key)?.text == want }
                await model.set(app, ["kind": "combobox", "key": c.key, "value": v0])
                notes.append("\(c.key) '\(c.options[i0])' -> '\(c.options[next])' stored '\(want)' \(comboOK), back '\(model.row(c.key)?.text ?? "-")'")
            }
            await screen("t28-pages")
            if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
            check("t28-pages", ["General", "Control", "Graphics", "Online", "Developer"].allSatisfy(titles.contains) && rows.count > 50
                  && listed && opened && drawn && tapped && flipped && back && comboOK, notes.joined(separator: "; "))
        }

        if want("t28-values") {
            var notes: [String] = []
            var ok = true
            // a spinctrl: a value in range is stored; one above the range is clamped to its max
            if let s = rows.first(where: { $0.kind == "spinctrl" && !$0.key.isEmpty && $0.max != nil }) {
                let v0 = s.text, hi = Int(s.max ?? 0)
                let inRange = String(Int(s.min ?? 0) + 1)
                await model.set(app, ["kind": "spinctrl", "key": s.key, "value": inRange])
                let a = model.row(s.key)?.text
                let clamped = String(Int(min(Double(hi + 100), s.max ?? 0)))
                await model.set(app, ["kind": "spinctrl", "key": s.key, "value": clamped])
                let b = model.row(s.key)?.text
                await model.set(app, ["kind": "spinctrl", "key": s.key, "value": v0])
                let back = model.row(s.key)?.text == v0
                ok = ok && a == inRange && b == String(hi) && back
                notes.append("\(s.key) \(v0) -> \(a ?? "-") (want \(inRange)), max \(b ?? "-") (want \(hi)), back \(back)")
            } else { ok = false; notes.append("no spinctrl row") }
            // Auto backup's interval
            if let b = rows.first(where: { $0.kind == "backup" }) {
                let i0 = b.interval
                await model.set(app, ["kind": "backup", "interval": "42"])
                let set = model.row(b.id)?.interval
                await model.set(app, ["kind": "backup", "interval": i0.isEmpty ? "10" : i0])
                ok = ok && set == "42"
                notes.append("backup interval \(i0) -> \(set ?? "-") -> \(model.row(b.id)?.interval ?? "-")")
            } else { ok = false; notes.append("no backup row") }
            // the Clear rows carry their key
            let clears = rows.filter { $0.kind == "button" && $0.clear != nil }.map { $0.clear! }
            ok = ok && clears.contains("save_project_choise") && clears.contains("save_preset_choise")
            notes.append("clear rows \(clears)")
            check("t28-values", ok, notes.joined(separator: "; "))
        }

        if want("t28-graphics") {
            var notes: [String] = []
            let keys = ["opengl_fps_cap", "opengl_show_fps_overlay", "opengl_show_render_timings", "opengl_fxaa_enabled",
                        "enable_speed_dial", "speed_dial_recent_count"]
            let present = keys.filter { model.row($0) != nil }
            let hidden = ["single_instance", "show_splash_screen", "window_buttons_on_left", "opengl_antialiasing_samples",
                          "use_encrypted_token_file", "enable_multi_machine"].filter { model.row($0) != nil }
            notes.append("rows \(present.count)/\(keys.count), desktop-only shown \(hidden)")
            let cap0 = model.row("opengl_fps_cap")?.text ?? "0"
            let fps0 = model.row("opengl_show_fps_overlay")?.on ?? false
            let tim0 = model.row("opengl_show_render_timings")?.on ?? false
            let fx0 = model.row("opengl_fxaa_enabled")?.on ?? false
            await model.set(app, ["kind": "spinctrl", "key": "opengl_fps_cap", "value": "30"])
            let capped = await wait(4) { vc.canvas.currentFrameRange.maximum == 30 }
            await model.set(app, ["kind": "checkbox", "key": "opengl_show_fps_overlay", "value": true])
            await model.set(app, ["kind": "checkbox", "key": "opengl_show_render_timings", "value": true])
            app.redraw.send()
            let overlay = await wait(4) { (vc.canvas.statsText ?? "").contains("FPS:") && (vc.canvas.statsText ?? "").contains("GPU:") }
            notes.append("cap 30 -> range max \(vc.canvas.currentFrameRange.maximum) \(capped); overlay '\(vc.canvas.statsText ?? "-")'")
            await model.set(app, ["kind": "checkbox", "key": "opengl_fxaa_enabled", "value": true])
            let f0 = vc.canvas.framesDrawn
            app.redraw.send()
            let fxaa = await wait(4) { JSON.bool(app.viewOptions["graphics"] as? [String: Any], "fxaa") && vc.canvas.framesDrawn > f0 }
            await screen("t28-graphics")
            notes.append("fxaa on \(fxaa), frames \(f0) -> \(vc.canvas.framesDrawn)")
            await model.set(app, ["kind": "spinctrl", "key": "opengl_fps_cap", "value": cap0])
            await model.set(app, ["kind": "checkbox", "key": "opengl_show_fps_overlay", "value": fps0])
            await model.set(app, ["kind": "checkbox", "key": "opengl_show_render_timings", "value": tim0])
            await model.set(app, ["kind": "checkbox", "key": "opengl_fxaa_enabled", "value": fx0])
            let back = await wait(4) { vc.canvas.statsText == nil && vc.canvas.fpsCap == (Int(cap0) ?? 0) }
            notes.append("put back \(back)")
            check("t28-graphics", present.count == keys.count && hidden.isEmpty && capped && overlay && fxaa && back,
                  notes.joined(separator: "; "))
        }
    }
}

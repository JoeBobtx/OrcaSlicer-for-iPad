import UIKit

/// FLOW_ONLY=t64 (feature list T64): the dialogs the core asks for.
/// - t64-texture: a model with vertex colours opens the "Import Model" sheet on the real core: a finger turns the
///   preview, two fingers move it, the colour count and Apply compute anew in the same sheet, a row takes another
///   filament and a new material, Confirm imports the model.
/// - t64-decompose: "Decompose" of a row opens the colour decomposition on top of the sheet; its answer comes back to it.
/// - t64-texture-end: Skip imports the plain model, Cancel imports nothing.
/// - t64-hosts: the 3DPrinterOS options, the plugin choice and the login page answer as their desktop dialogs do.
/// - t64-file: a plugin's file dialog answers with a copy of the picked document, or nothing.
/// - t64-progress: the import's and a plugin's progress boxes appear, and go.
extension ScriptedFlow {
    static let t64Steps = ["t64-texture", "t64-decompose", "t64-texture-end", "t64-hosts", "t64-file", "t64-progress", "t64-views", "t64-uv", "t64-uv-tools"]

    /// A closed 20 mm cube with four vertex colours (the core test's model).
    static func colorCubeOBJ() -> String {
        let n = 8, colors = ["1 0 0", "0 0.6 0", "0 0 1", "1 0.9 0"]
        var v = "", f = "", base = 1
        for side in 0..<2 { for axis in 0..<3 {
            for i in 0...n { for j in 0...n {
                var p = [0.0, 0.0, 0.0]
                p[axis] = side == 0 ? 0 : 20
                p[(axis + 1) % 3] = 20 * Double(i) / Double(n)
                p[(axis + 2) % 3] = 20 * Double(j) / Double(n)
                let c = colors[(p[0] > 10 ? 1 : 0) + (p[2] > 10 ? 2 : 0)]
                v += "v \(p[0]) \(p[1]) \(p[2]) \(c)\n"
            } }
            for i in 0..<n { for j in 0..<n {
                let a = base + i * (n + 1) + j, b = a + n + 1, c = b + 1, d = a + 1
                f += side == 1 ? "f \(a) \(b) \(c)\nf \(a) \(c) \(d)\n" : "f \(a) \(c) \(b)\nf \(a) \(d) \(c)\n"
            } }
            base += (n + 1) * (n + 1)
        } }
        return v + f
    }

    static func partCT64(_ vc: MainViewController) async {
        #if DEBUG   // its hooks into the app are only in test builds
        let app = vc.app
        guard !app.engine.isMock else {
            for s in t64Steps where want(s) { check(s, true, "mock engine: the core asks these questions") }
            return
        }
        guard t64Steps.contains(where: { want($0) }) else { return }
        holdQuestions = true   // the steps answer the sheets themselves (the flow answers after 3 s)
        defer { holdQuestions = false }
        while let p = vc.presentedViewController { p.dismiss(animated: false); _ = await wait(3) { p.presentingViewController == nil } }
        vc.win.tab = .prepare
        let dir = FileManager.default.temporaryDirectory
        let obj = dir.appendingPathComponent("t64-colors.obj")
        try? colorCubeOBJ().write(to: obj, atomically: true, encoding: .utf8)
        func press(_ id: String) -> Bool { FlowTargets.shared.activate(id) }
        func ask(_ id: Int, _ kind: String, _ more: [String: Any]) {
            var d = more; d["id"] = id; d["kind"] = kind; d["wait"] = true
            app.deliverForFlow(EngineEvent(kind: EventKind.ask, data: d))
        }
        func sheetGone() async -> Bool { await wait(8) { vc.presentedViewController == nil && app.questions.isEmpty } }
        typealias Import = TextureImportModel
        func ready(_ m: Import?, _ seconds: Double = 60) async -> Bool {
            await wait(seconds) { m != nil && Import.current === m && !m!.busy && app.textureProgress == nil }
        }
        func openImport() async -> Import? {
            Import.current = nil
            Task { _ = await app.importFiles([obj], asImport: true, dropped: false) }
            guard await wait(60, { Import.current != nil && FlowTargets.shared.frame("texture-ok", in: vc.view.window!) != nil }) else { return nil }
            _ = await ready(Import.current)
            return Import.current
        }

        if want("t64-texture") || want("t64-decompose") {
            _ = await app.run("project.new", ["skip_confirm": true])
            let slots = app.filaments.count
            var notes: [String] = []
            func note(_ name: String, _ ok: Bool) { if !ok { notes.append(name) } }
            guard let m = await openImport() else {
                check("t64-texture", false, "no import sheet: question \(app.questions.first.map { JSON.string($0, "kind") } ?? "-")")
                check("t64-decompose", false, "no import sheet")
                return
            }
            note("preview image", m.image != nil && m.rows.count >= 2)
            await screen("t64-texture")
            let host = vc.presentedViewController
            // one finger turns the picture, two move it, and the core draws the new view
            if let v = TextureTouchView.current {
                let before = m.camera, first = m.image
                let t = SyntheticTouch(v), c = CGPoint(x: v.bounds.midX, y: v.bounds.midY)
                t.down(0, at: c); for i in 1...6 { t.move([0: CGPoint(x: c.x + CGFloat(i) * 12, y: c.y + CGFloat(i) * 4)]); try? await Task.sleep(for: .milliseconds(20)) }
                t.up(0)
                note("a finger turns the preview", await wait(5) { m.camera.yaw != before.yaw && m.image !== first })
                _ = await ready(m)
                let turned = m.camera
                let two = SyntheticTouch(v)
                two.down(0, at: c); two.down(1, at: CGPoint(x: c.x + 60, y: c.y))
                for i in 1...6 {
                    let dx = CGFloat(i) * 8
                    two.move([0: CGPoint(x: c.x + dx, y: c.y), 1: CGPoint(x: c.x + 60 + dx, y: c.y)]); try? await Task.sleep(for: .milliseconds(20))
                }
                two.up(0); two.up(1)
                note("two fingers move it", await wait(5) { m.camera.panX != turned.panX && m.camera.yaw == turned.yaw })
                _ = await ready(m)
                note("Reset view", press("texture-reset-view"))
                note("the camera is back", await wait(5) { m.camera.panX == 0 && m.camera.yaw == before.yaw })
                _ = await ready(m)
            } else { notes.append("no preview view") }
            note("Original", press("texture-original"))
            note("shows the original", await wait(5) { m.original })
            _ = await ready(m)
            _ = press("texture-multicolor"); _ = await wait(5) { !m.original }
            _ = await ready(m)
            // a new count waits for Apply, and Confirm with it
            m.setCount(2)
            note("a new count waits for Apply", await wait(8) { m.dirty && !m.busy } && !m.canConfirm)
            note("Apply", press("texture-apply"))
            note("computed in the same sheet", await wait(60) { !m.dirty && !m.busy && m.rows.count == 2 } && vc.presentedViewController === host)
            _ = await ready(m)
            // a new material for the first colour
            m.pickColor = { $0("#FF00FF") }
            let filamentsBefore = m.filaments.count
            m.openRow = 0
            note("the row's choice opens", await wait(5) { FlowTargets.shared.frame("texture-add", in: vc.view.window!) != nil })
            await screen("t64-texture-row")
            note("Add Material", press("texture-add"))
            note("the row takes the new material", await wait(8) { !m.busy && m.filaments.count == filamentsBefore + 1
                && m.filaments.first { $0.id == m.rows[0].target }?.color.uppercased().hasPrefix("#FF00FF") == true })
            _ = await ready(m)

            // the row's decomposition opens over the sheet and answers it
            ColorDecomposeModel.current = nil
            m.decompose(row: 1)
            let opened = await wait(10) { ColorDecomposeModel.current != nil && FlowTargets.shared.frame("decompose-cancel", in: vc.view.window!) != nil }
            var d: [String] = []
            if opened, let c = ColorDecomposeModel.current {
                try? await Task.sleep(for: .milliseconds(600))
                await screen("t64-decompose")
                let over = vc.presentedViewController === host && host?.presentedViewController != nil
                if !over { d.append("not on top of the import sheet") }
                // another type of the list ("Standard Mode Recommendations" bring CMYW and RYBW), then another mix
                let first = c.selection
                for t in c.items where !t.group && t.index != first {
                    c.choose(type: t.index)
                    if !(await wait(8) { c.selection == t.index && !c.busy }) { d.append("type \(c.selection), not \(t.index) \(t.label)"); break }
                    if c.cards.contains(where: { $0.id != c.mode }) { break }
                }
                if c.selection == first { d.append("one type only: \(c.items.map(\.label))") }
                await screen("t64-decompose-type")
                if let other = c.cards.first(where: { $0.id != c.mode })?.id {
                    if !press("decompose-mode-\(other)") { d.append("the mode does not answer") }
                    if !(await wait(8) { c.mode == other && !c.busy }) { d.append("mode \(c.mode), not \(other)") }
                } else { d.append("no type offers a second mix") }
                if host?.presentedViewController == nil { d.append("closed after a change") }
                if !press(c.canConfirm ? "decompose-ok" : "decompose-cancel") { d.append("no way to close") }
                if !(await wait(10) { host?.presentedViewController == nil && !m.busy }) { d.append("still open") }
                if vc.presentedViewController !== host { d.append("the import sheet closed with it") }
            } else { d.append("no decomposition sheet") }
            check("t64-decompose", d.isEmpty, d.isEmpty ? "opens over the import sheet, changes its mode and hands back" : d.joined(separator: "; "))

            _ = await ready(m)
            let n = app.objects.count
            note("Confirm", m.canConfirm && press("texture-ok"))
            note("the model is imported", await wait(60) { app.objects.count == n + 1 })
            note("the sheet closes", await sheetGone())
            note("the new material is a filament", await wait(5) { app.filaments.contains { $0.color.uppercased().hasPrefix("#FF00FF") } })
            check("t64-texture", notes.isEmpty, notes.isEmpty ? "\(slots) → \(app.filaments.count) filaments, model imported" : "failed: " + notes.joined(separator: "; "))
        }

        if want("t64-texture-end") {
            var notes: [String] = []
            _ = await app.run("project.new", ["skip_confirm": true])
            if let m = await openImport() {
                await both(vc, "t64-texture")
                _ = await ready(m)
                if !press("texture-skip") { notes.append("no Skip") }
                if !(await wait(60) { app.objects.count == 1 }) { notes.append("Skip imported \(app.objects.count) models") }
                if !(await sheetGone()) { notes.append("open after Skip") }
            } else { notes.append("no sheet") }
            if await openImport() != nil {
                if !press("texture-cancel") { notes.append("no Cancel") }
                if !(await sheetGone()) { notes.append("open after Cancel") }
                if !(await wait(10) { app.progress == nil }) { notes.append("the loading card stays") }
                try? await Task.sleep(for: .seconds(1))
                if app.objects.count != 1 { notes.append("Cancel left \(app.objects.count) models") }
            } else { notes.append("no second sheet") }
            check("t64-texture-end", notes.isEmpty, notes.isEmpty ? "Skip: the plain model; Cancel: nothing" : notes.joined(separator: "; "))
        }

        if want("t64-hosts") {
            var notes: [String] = []
            func shown(_ target: String) async -> Bool { await wait(8) { FlowTargets.shared.frame(target, in: vc.view.window!) != nil } }
            func reply(_ id: Int) async -> [String: Any]? {
                _ = await wait(5) { app.lastAnswer?.id == id }
                _ = await sheetGone()
                return app.lastAnswer?.id == id ? app.lastAnswer?.answer : nil
            }
            let os: [String: Any] = ["title": "3DPrinterOS Cloud upload options", "projects": ["Alpha", "Beta"], "printer_types": ["Printer A", "Printer B"],
                                     "selected": -1, "warning": "Printer type not found, please select manually.", "single": "Single file",
                                     "project_file": "Project File", "project_label": "Project:", "printer_label": "Printer type:"]
            ask(900_001, "3dprinteros_upload", os)
            if await shown("printeros-ok"), let m = PrinterOSUploadModel.current {
                _ = press("printeros-project"); _ = await wait(2) { m.asProject }
                _ = press("printeros-ok"); try? await Task.sleep(for: .milliseconds(300))
                if app.lastAnswer?.id == 900_001 { notes.append("OK without a printer type") }
                m.project = "Beta"; m.type = 1
                await screen("t64-printeros")
                _ = press("printeros-ok")
                let r = await reply(900_001) ?? [:]
                if JSON.string(r, "project") != "Beta" || JSON.string(r, "printer_type") != "Printer B" || !JSON.bool(r, "ok") { notes.append("3DPrinterOS answered \(r)") }
            } else { notes.append("no 3DPrinterOS sheet") }
            // the login page: its token message answers, any other command closes without one
            let page = dir.appendingPathComponent("t64-login.html")
            try? "<html><body><h1>Login</h1></body></html>".write(to: page, atomically: true, encoding: .utf8)
            for (id, js, token) in [(900_004, #"window.wx.postMessage({command: "login_token", data: {token: "abc"}})"#, "abc"),
                                    (900_005, #"window.wx.postMessage('{"command": "close"}')"#, "")] {
                HostLoginController.current = nil
                ask(id, "cloud_auth", ["title": "Login", "url": page.absoluteString])
                guard await wait(8, { HostLoginController.current?.view.window != nil }), let c = HostLoginController.current else { notes.append("no login page \(id)"); continue }
                var there = false
                for _ in 0..<40 where !there { there = (await c.evaluate("typeof window.wx")) as? String == "object"; if !there { try? await Task.sleep(for: .milliseconds(200)) } }
                if !token.isEmpty { await screen("t64-login") }
                _ = await c.evaluate(js + "; 1")
                let r = await reply(id)
                if r == nil || JSON.string(r ?? [:], "token") != token { notes.append("login \(id) answered \(r.map { "\($0)" } ?? "nothing")") }
            }
            check("t64-hosts", notes.isEmpty, notes.isEmpty ? "upload options and login page answer" : notes.joined(separator: "; "))
        }

        if want("t64-file") {
            var notes: [String] = []
            let file = dir.appendingPathComponent("t64-file.json")
            try? "{}".write(to: file, atomically: true, encoding: .utf8)
            for (id, pick) in [(900_011, true), (900_012, false)] {
                ask(id, "open_file", ["title": "Choose a file", "wildcard": "JSON files (*.json)|*.json"])
                guard await wait(10, { vc.topPresenter is UIDocumentPickerViewController }), let p = vc.topPresenter as? UIDocumentPickerViewController
                else { notes.append("no picker"); continue }
                if pick { p.delegate?.documentPicker?(p, didPickDocumentsAt: [file]) } else { p.delegate?.documentPickerWasCancelled?(p) }
                if p.presentingViewController != nil { p.dismiss(animated: false) }
                _ = await wait(5) { app.lastAnswer?.id == id }
                let path = app.lastAnswer?.id == id ? JSON.string(app.lastAnswer?.answer ?? [:], "path") : "?"
                if pick ? !(path.hasSuffix("t64-file.json") && path != file.path && FileManager.default.fileExists(atPath: path)) : !path.isEmpty { notes.append("answered \(path)") }
                _ = await sheetGone()
            }
            check("t64-file", notes.isEmpty, notes.isEmpty ? "a copy of the document, or nothing" : notes.joined(separator: "; "))
        }

        if want("t64-progress") {
            var notes: [String] = []
            func on(_ id: String) -> Bool { FlowTargets.shared.isDrawn(id, in: vc.view.window!) }
            func event(_ kind: String, _ d: [String: Any]) { app.deliverForFlow(EngineEvent(kind: kind, data: d)) }
            event(EventKind.textureProgress, ["percent": 40, "text": "Computing texture colors..."])
            if !(await wait(3) { on("texture-progress-cancel") }) { notes.append("no import progress") }
            await screen("t64-progress")
            event(EventKind.textureProgress, ["done": true])
            if !(await wait(3) { !on("texture-progress-cancel") }) { notes.append("still shown") }
            check("t64-progress", notes.isEmpty, notes.isEmpty ? "the box comes and goes" : notes.joined(separator: "; "))
        }
        if ["t64-views", "t64-uv", "t64-uv-tools"].contains(where: { want($0) }) { await uvSteps(vc) }
        _ = await app.run("project.new", ["skip_confirm": true])
        #endif
    }

    /// The texture UV editor on a painted cube: opened from the layer's Unwrap mapping, an island picked and moved by
    /// touch, two fingers for the view; then the tool strip, the seam angle, the full size and Close.
    @MainActor private static func uvSteps(_ vc: MainViewController) async {
        let app = vc.app, canvas = vc.canvas, tool = ToolState.texture, uv = UVEditorModel.shared
        var notes: [String] = []
        func settle(_ ms: Int = 500) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func on(_ id: String) -> Bool { FlowTargets.shared.frame(id, in: vc.view.window!) != nil }
        func press(_ id: String) -> Bool { FlowTargets.shared.activate(id) }
        func int(_ k: String) -> Int { JSON.int(UVEditorModel.state ?? [:], k, -1) }
        func bool(_ k: String) -> Bool { JSON.bool(UVEditorModel.state ?? [:], k) }
        func still() async { await settle(150); _ = await wait(20) { uv.idle && !JSON.bool(tool.s, "busy") }; await settle(100) }
        _ = await app.run("project.new", ["skip_confirm": true])
        vc.win.tab = .prepare; vc.win.gizmo = nil
        vc.runMenu("add:invalid:Cube")
        _ = await wait(6) { app.objects.count == 1 }
        if await wait(2, { vc.topPresenter is UIAlertController }) { vc.dismissAlertForTest(); await settle(500) }
        guard let cube = app.objects.first?.id else { return check("t64-uv", false, "no cube") }
        app.select(object: cube); _ = await wait(3) { app.selection == [cube] }
        _ = vc.canvasController.tapTool("texture")
        _ = await wait(8) { !JSON.array(tool.s, "layers").isEmpty }
        canvas.setView("top"); canvas.zoom(to: "selection"); await settle(900)
        var run: [CGPoint] = [], best: [CGPoint] = []
        for y in stride(from: canvas.bounds.minY + 20, to: canvas.bounds.maxY - 20, by: 24) {
            run = []
            for x in stride(from: canvas.bounds.minX + 20, to: canvas.bounds.maxX - 20, by: 12) {
                let q = CGPoint(x: x, y: y)
                let hit = JSON.string(canvas.viewport!.pickAt(x: x, y: y), "kind") == "object"
                    && canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas
                if hit { run.append(q); if run.count > best.count { best = run } } else { run = [] }
            }
        }
        if best.count >= 4 { await SyntheticTouch(canvas).drag(0, from: best[best.count / 5], to: best[best.count * 4 / 5], steps: 16) } else { notes.append("no free row on the cube") }
        await settle(800)
        let slot = JSON.int(tool.s, "active", -1)
        TextureDisplacementPanelView.setLayer(app, slot: slot, "projection", "lscm")
        if !(await wait(8) { on("texture-uv-open") }) { notes.append("no Open UV editor") }
        if want("t64-views") {
            var bad: [String] = []
            // the View row: each picture is drawn in the 3D view; Checker and Distortion open the UV editor by themselves
            for (id, v) in [("fast", 1), ("checker", 2), ("distortion", 3), ("real", 0)] {
                if !(await wait(8) { on("texture-view-\(id)") }) { bad.append("no \(id) button"); continue }
                _ = press("texture-view-\(id)")
                if !(await wait(20) { JSON.int(tool.s, "view", -1) == v && !JSON.bool(tool.s, "busy") }) { bad.append("\(id) gave view \(JSON.int(tool.s, "view", -1))") }
                if v > 1, !(await wait(8) { (uv.view?.islands ?? 0) > 0 }) { bad.append("\(id): the editor's canvas is empty") }
                await settle(1200); await screen("t64-view-\(id)")
            }
            check("t64-views", bad.isEmpty, bad.isEmpty ? "Fast, Checker, Distortion and True preview" : bad.joined(separator: "; "))
            if UVEditorModel.state != nil { _ = press("uv-close"); _ = await wait(6) { UVEditorModel.state == nil } }
        }
        guard want("t64-uv") || want("t64-uv-tools") else { vc.win.gizmo = nil; return await settle(500) }
        _ = press("texture-uv-open")
        if !(await wait(8) { UVEditorModel.state != nil && UVTouchCanvas.current?.window != nil && uv.view != nil }) { notes.append("the pane did not open") }
        guard let pad = UVTouchCanvas.current, UVEditorModel.state != nil else { return check("t64-uv", false, notes.joined(separator: "; ")) }
        await still()
        if want("t64-uv") {
            _ = press("uv-unwrap")
            if !(await wait(40) { int("island_count") > 0 && (uv.view?.islands ?? 0) > 0 }) { notes.append("Unwrap left \(int("island_count")) islands, drawn \(uv.view?.islands ?? -1)") }
            await still()
            await both(vc, "t64-uv")
            await still()
            let touch = SyntheticTouch(pad)
            if let c = uv.view?.centre(of: 0, pad.bounds.size) {
                await touch.tap(at: c, count: 1); await still()
                if int("selected") != 0 { notes.append("a tap selected island \(int("selected"))") }
                if let a = uv.view?.centre(of: 0, pad.bounds.size) {
                    await touch.drag(0, from: a, to: CGPoint(x: a.x + 40, y: a.y + 24), steps: 10); await still()
                    let b = uv.view?.centre(of: 0, pad.bounds.size) ?? .zero
                    if abs(b.x - a.x - 40) > 14 || abs(b.y - a.y - 24) > 14 { notes.append("a 40, 24 drag moved the island \(Int(b.x - a.x)), \(Int(b.y - a.y))") }
                }
            } else { notes.append("no island to tap") }
            let v0 = uv.view?.half ?? .zero, m = CGPoint(x: pad.bounds.midX, y: pad.bounds.midY)
            touch.down(0, at: CGPoint(x: m.x - 40, y: m.y)); touch.down(1, at: CGPoint(x: m.x + 40, y: m.y)); await settle(60)
            for i in 1...10 { touch.move([0: CGPoint(x: m.x - 40 - Double(i) * 6, y: m.y), 1: CGPoint(x: m.x + 40 + Double(i) * 6, y: m.y)]); await settle(20) }
            touch.up(0); touch.up(1); await still()
            if let h = uv.view?.half, !(h.width < v0.width * 0.9) { notes.append("a pinch out kept the view's \(v0.width) → \(h.width)") }
            await screen("t64-uv-zoomed")
            check("t64-uv", notes.isEmpty, notes.isEmpty ? "\(int("island_count")) islands; tap selects, a drag moves, a pinch zooms" : notes.joined(separator: "; "))
        }
        if want("t64-uv-tools") {
            notes = []
            if int("island_count") < 1 { _ = press("uv-unwrap"); _ = await wait(40) { int("island_count") > 0 }; await still() }
            for i in [1, 2, 0] { _ = press("uv-mode-\(i)"); await still(); if int("select_mode") != i { notes.append("mode \(i) gave \(int("select_mode"))") } }
            let angle = JSON.double(UVEditorModel.state ?? [:], "seam_angle")
            _ = press("uv-angle-less"); await still()
            if !(JSON.double(UVEditorModel.state ?? [:], "seam_angle") < angle) { notes.append("the seam angle stayed \(angle)") }
            _ = press("uv-angle-more"); await still()
            let snap = bool("snap"); _ = press("uv-snap"); await still()
            if bool("snap") == snap { notes.append("Snap stayed \(snap)") }
            _ = press("uv-snap"); await still()
            _ = press("uv-seam"); await still(); if !bool("mark_seams") { notes.append("Mark seams off") }
            _ = press("uv-seam"); await still(); if bool("mark_seams") { notes.append("Mark seams stayed on") }
            for i in [1, 2, 0] { _ = press("uv-bg-\(i)"); await still(); if int("background") != i { notes.append("backdrop \(i) gave \(int("background"))") } }
            _ = press("uv-connect"); await still()
            _ = press("uv-connect"); await still()
            // a vertex dragged by hand is an edit that "Clear UV edits" takes back
            _ = press("uv-frame"); await still(); _ = press("uv-mode-1"); await still()
            if let v = uv.view?.vertex(0, pad.bounds.size) {
                await SyntheticTouch(pad).drag(0, from: v, to: CGPoint(x: v.x + 16, y: v.y + 12), steps: 8); await still()
                if !bool("has_uv_edits") { notes.append("a dragged vertex is no edit") }
            } else { notes.append("no vertex to drag") }
            _ = press("uv-mode-0"); await still()
            if bool("has_uv_edits") { _ = press("uv-clear-edits"); await still(); if bool("has_uv_edits") { notes.append("Clear edits left edits") } }
            _ = press("uv-frame"); await still()
            _ = press("uv-texture"); if !(await wait(4) { on("texture-picker") }) { notes.append("no texture library") }
            let w = pad.bounds.width
            _ = press("uv-expand"); if !(await wait(3) { (UVTouchCanvas.current?.bounds.width ?? 0) > w + 100 }) { notes.append("not enlarged") }
            await still(); await both(vc, "t64-uv-full")
            _ = press("uv-expand"); await settle(400)
            _ = press("uv-close")
            if !(await wait(6) { UVEditorModel.state == nil && !on("uv-pane") }) { notes.append("open after Close") }
            check("t64-uv-tools", notes.isEmpty, notes.isEmpty ? "modes, angle, snap, seams, backdrops, library, full size, Close" : notes.joined(separator: "; "))
        }
        vc.win.gizmo = nil; await settle(500)
    }
}

import UIKit

/// FLOW_ONLY=t13 (feature list T13): the Text tool (GLGizmoEmboss) and the SVG tool (GLGizmoSVG), opened from the
/// toolbar and from the object menu's Add text / SVG items, their panels driven through FlowTargets (SwiftUI ignores
/// SyntheticTouch's touches), and the rotation ring (and the SVG's surface drag) dragged on the canvas by a real
/// SyntheticTouch finger.
extension ScriptedFlow {
    static let t13Steps = ["t13-text", "t13-text-menu", "t13-svg", "t13-svg-menu"]

    static func partCT13(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, let benchy = app.objects.last?.id else {
            for s in t13Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core runs the tool" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas
        let tool = ToolState.text, model = TextPanelModel.shared
        func settle(_ ms: Int = 500) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        var lastHit = ""
        func tap(_ id: String) async -> Bool {
            _ = await wait(3) { axFrame(id, in: vc.view) != nil }
            guard let f = axFrame(id, in: vc.view) else { lastHit = "\(id) not found"; return false }
            let p = CGPoint(x: f.midX, y: f.midY)
            let visible = FlowTargets.shared.isUncovered(id, at: p, in: vc.view)
            let ran = visible && FlowTargets.shared.activate(id)
            lastHit = "\(id) at \(Int(p.x)),\(Int(p.y)) uncovered \(visible), action ran \(ran)"
            await settle()
            return ran
        }
        func obj() -> ObjectItem? { app.objects.first { $0.id == benchy } }
        func facets() -> Int { obj()?.facets ?? -1 }
        func parts() -> Int { obj()?.parts.count ?? 0 }
        func textPart() -> PartItem? { obj()?.parts.first { $0.text } }
        func closeTip() async {
            let tip = await wait(1) { vc.topPresenter is UIAlertController }
            if tip { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        /// Undo until Benchy is back to `p0` parts and `f0` facets (at most 14 steps).
        func undoBack(_ p0: Int, _ f0: Int) async -> Bool {
            for _ in 0..<14 where !(parts() == p0 && facets() == f0) {
                _ = await app.run("project.undo")
                _ = await wait(2) { parts() == p0 && facets() == f0 }
            }
            return parts() == p0 && facets() == f0
        }

        if want("t13-text") {
            // The toolbar opens the tool on Benchy and embosses "Embossed text" on it. The panel's text field, Bold and
            // a font from the list re-emboss it (the facets change), Height and Cut / Join change it; a finger drags the
            // rotation ring's grabber on the canvas and the text turns; undo turns it back (the panel reads the restored
            // volume), Done closes, and undo removes the text.
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            let f0 = facets(), p0 = parts()
            let tapped = vc.canvasController.tapTool("emboss")
            let open = await wait(4) { vc.win.gizmo == TextPanelView.gizmo }
            let added = await wait(10) { parts() == p0 + 1 && textPart() != nil }
            await closeTip()
            let active = await wait(6) { JSON.bool(tool.s, "active") && !JSON.string(tool.s, "text").isEmpty }
            let text0 = JSON.string(tool.s, "text"), face0 = JSON.string(tool.s, "face")
            let panel = await wait(3) { axFrame("text-input", in: vc.view) != nil && model.text == text0 }
            let f1 = facets()
            // draw_text_input: the field's text goes to the core a moment after typing stops
            var r0 = tool.replies
            model.text = "Orca 13"
            let edited = await wait(8) { tool.replies > r0 && JSON.string(tool.s, "text") == "Orca 13" }
            let reMeshed = await wait(5) { facets() != f1 && facets() > f0 }
            let named = await wait(3) { textPart()?.name == "Orca 13" }
            let f2 = facets()
            // draw_bold_button
            r0 = tool.replies
            let boldTap = await tap("text-bold")
            let boldHit = lastHit
            let bold = await wait(5) { tool.replies > r0 && JSON.bool(tool.s, "bold") }
            // The mesh changes only for a bold face in its own file: the core loads a .ttc collection's first face
            // whatever the bold face's index (Helvetica Bold is face 1 of Helvetica.ttc), a core gap; logged, not required.
            let boldMesh = await wait(3) { facets() != f2 }
            let f3 = facets()
            // draw_font_list: the list from text.fonts, a search, a tap on another face
            let fontTap = await tap("text-font")
            let fontsLoaded = await wait(8) { !model.fonts.isEmpty }
            model.fontSearch = "Courier"
            if model.filteredFonts.filter({ $0 != face0 }).isEmpty { model.fontSearch = "" }
            await settle(400)
            let target = model.filteredFonts.firstIndex { $0 != JSON.string(tool.s, "face") } ?? -1
            let targetName = target >= 0 ? model.filteredFonts[target] : ""
            r0 = tool.replies
            let pickTap = target >= 0 ? await tap("text-font-\(target)") : false
            let pickHit = lastHit
            let faced = await wait(8) { tool.replies > r0 && JSON.string(tool.s, "face") == targetName }
            let fontMesh = await wait(5) { facets() != f3 }
            let f4 = facets()
            let listClosed = !model.fontsOpen
            // draw_height (the field's commit)
            r0 = tool.replies
            tool.set(app, "text.set", ["height": 20.0])
            let tall = await wait(5) { tool.replies > r0 && abs(JSON.double(tool.s, "height") - 20) < 0.01 }
            // draw_model_type: Cut, then Join
            let type0 = textPart()?.type ?? ""
            r0 = tool.replies
            let cutTap = await tap("text-type-negative")
            let negative = await wait(6) { tool.replies > r0 && JSON.string(tool.s, "type") == "negative" && (textPart()?.type ?? type0) != type0 }
            r0 = tool.replies
            let joinTap = await tap("text-type-part")
            let joined = await wait(6) { tool.replies > r0 && JSON.string(tool.s, "type") == "part" && textPart()?.type == type0 }
            let stillOpen = vc.win.gizmo == TextPanelView.gizmo && JSON.bool(tool.s, "active")
            // The rotation ring: find its grabber (the core's test hook) where a finger reaches it, then drag it a quarter
            // turn around the text's middle.
            let vp = canvas.viewport!, b = canvas.bounds
            func grabber() -> CGPoint? {
                guard let o = vp as? NSObject, o.responds(to: NSSelectorFromString("ringGrabber")),
                      let d = o.perform(NSSelectorFromString("ringGrabber"))?.takeUnretainedValue() as? [String: NSNumber],
                      let x = d["x"], let y = d["y"] else { return nil }
                return CGPoint(x: x.doubleValue, y: y.doubleValue)
            }
            func reachable(_ q: CGPoint) -> Bool {
                b.insetBy(dx: 24, dy: 24).contains(q) && canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas
            }
            var grab: CGPoint?, centre: CGPoint?, how = ""
            for (view, zoom) in [("iso", "selection"), ("topfront", "selection"), ("front", "selection"), ("iso", "plate")] {
                canvas.setView(view); canvas.zoom(to: zoom); await settle(900)
                guard let g = grabber(), reachable(g), let tv = textPart()?.id else { continue }
                var pts: [CGPoint] = []
                for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 8) {
                    for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 8) {
                        let k = vp.pickAt(x: x, y: y)
                        if JSON.string(k, "kind") == "object", JSON.int(k, "obj") == benchy, JSON.int(k, "vol", -1) == tv { pts.append(CGPoint(x: x, y: y)) }
                    }
                }
                guard pts.count >= 3 else { continue }
                grab = g
                centre = CGPoint(x: pts.map(\.x).reduce(0, +) / CGFloat(pts.count), y: pts.map(\.y).reduce(0, +) / CGFloat(pts.count))
                how = "\(view)/\(zoom), \(pts.count) text points"
                break
            }
            await screen("t13-text")
            let rot0 = JSON.double(tool.s, "rotation")
            var turned = false, dragKind = ""
            if let g = grab, let c = centre {
                let radius = hypot(g.x - c.x, g.y - c.y), a0 = atan2(g.y - c.y, g.x - c.x)
                let touch = SyntheticTouch(canvas)
                touch.down(0, at: g); await SyntheticTouch.pause(30)
                for i in 1...16 {
                    let a = a0 + (.pi / 2) * CGFloat(i) / 16
                    touch.move([0: CGPoint(x: c.x + radius * cos(a), y: c.y + radius * sin(a))]); await SyntheticTouch.pause(25)
                }
                dragKind = canvas.router?.lastDragKind ?? ""
                touch.up(0); await SyntheticTouch.pause(80)
                turned = await wait(5) { abs(JSON.double(tool.s, "rotation") - rot0) > 10 }
            }
            let rot1 = JSON.double(tool.s, "rotation")
            await settle(500)
            await screen("t13-text-turned")
            // undo: the rotation comes back, and the panel shows the restored volume's
            _ = await app.run("project.undo")
            let unturned = await wait(5) { abs(JSON.double(tool.s, "rotation") - rot0) < 1 && JSON.bool(tool.s, "active") }
            let rot2 = JSON.double(tool.s, "rotation")
            let textKept = JSON.string(tool.s, "text") == "Orca 13" && model.text == "Orca 13"
            let doneTap = await tap("text-done")
            let closed = await wait(4) { vc.win.gizmo == nil }
            let removed = await undoBack(p0, f0)
            check("t13-text", tapped && open && added && active && panel && edited && reMeshed && named && boldTap && bold &&
                    fontTap && fontsLoaded && pickTap && faced && fontMesh && listClosed && tall && cutTap && negative && joinTap && joined &&
                    stillOpen && grab != nil && turned && unturned && textKept && doneTap && closed && removed,
                  "toolbar \(tapped), open \(open), text part added \(added) (\(p0) → \(p0 + 1) parts), active \(active) \"\(text0)\" in \"\(face0)\", " +
                  "panel \(panel); text \"Orca 13\" \(edited), facets \(f1) → \(f2) \(reMeshed), part named \(named); bold \(boldHit) \(bold), " +
                  "facets → \(f3) changed \(boldMesh) (not required: core .ttc face index); fonts \(fontTap)/\(model.fonts.count) \(fontsLoaded), \(pickHit) \"\(targetName)\" \(faced), " +
                  "facets → \(f4) \(fontMesh), list closed \(listClosed); height 20 \(tall); cut \(cutTap)/\(negative), join \(joinTap)/\(joined), " +
                  "open \(stillOpen); ring grabber \(grab.map { "\(Int($0.x)),\(Int($0.y))" } ?? "not reached") (\(how)), drag \(dragKind), " +
                  "rotation \(String(format: "%.1f", rot0)) → \(String(format: "%.1f", rot1)) \(turned); undo → \(String(format: "%.1f", rot2)) " +
                  "\(unturned), text kept \(textKept); done \(doneTap)/\(closed); undone to \(parts()) parts, \(facets()) facets \(removed)")
        }

        if want("t13-text-menu") {
            // The object menu's Add negative text (menu.run add:negative:text → ui gizmo with the type) opens the tool on a
            // new negative text; Done; the text part's menu item Edit text opens it again on that text; undo removes it.
            vc.win.gizmo = nil
            _ = await wait(3) { vc.win.gizmo == nil }
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            let f0 = facets(), p0 = parts()
            vc.runMenu("add:negative:text")
            let open = await wait(4) { vc.win.gizmo == TextPanelView.gizmo }
            let added = await wait(10) { parts() == p0 + 1 && textPart() != nil }
            await closeTip()
            let negative = await wait(6) { JSON.bool(tool.s, "active") && JSON.string(tool.s, "type") == "negative" }
            let doneTap = await tap("text-done")
            let closed = await wait(4) { vc.win.gizmo == nil }
            var reopened = false, again = false
            if let tv = textPart()?.id {
                app.selectPart(obj: benchy, vol: tv)
                _ = await wait(3) { TextPanelView.textSelection(app) == [benchy, tv] }
                vc.runMenu("edit_text")
                reopened = await wait(4) { vc.win.gizmo == TextPanelView.gizmo }
                again = await wait(6) { JSON.bool(tool.s, "active") && JSON.string(tool.s, "type") == "negative" && parts() == p0 + 1 }
            }
            let done2 = await tap("text-done")
            let closed2 = await wait(4) { vc.win.gizmo == nil }
            let removed = await undoBack(p0, f0)
            check("t13-text-menu", open && added && negative && doneTap && closed && reopened && again && done2 && closed2 && removed,
                  "Add negative text: open \(open), part added \(added), negative \(negative); done \(doneTap)/\(closed); " +
                  "Edit text reopened \(reopened) on the same text \(again); done \(done2)/\(closed2); undone \(removed) (\(parts()) parts)")
        }
        // The SVG steps' file: a 100-unit square frame with a 40-unit square hole (84 % of the square filled), written
        // into the caches; the flow hands it to SvgFilePicker in place of the Files picker.
        let svgTool = ToolState.svg
        func svgPart() -> PartItem? { obj()?.parts.first { $0.svg } }
        func svgFile() -> URL? {
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("FlowSVG")
            let url = dir.appendingPathComponent("flow-frame.svg")
            let svg = """
            <svg xmlns="http://www.w3.org/2000/svg" width="20mm" height="20mm" viewBox="0 0 100 100">
            <path fill="#000000" d="M0 0 H100 V100 H0 Z M30 30 V70 H70 V30 Z"/>
            </svg>
            """
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            return (try? svg.write(to: url, atomically: true, encoding: .utf8)) != nil ? url : nil
        }
        /// project.state's Benchy: its model parts' mesh volume (mm³) and the undo step's name.
        func meshState() async -> (volume: Double, undo: String) {
            guard let r = await app.run("project.state") else { return (-1, "") }
            let objs = (r["objects"] as? [[String: Any]]) ?? []
            return (objs.indices.contains(benchy) ? JSON.double(objs[benchy], "volume", -1) : -1, JSON.string(r, "undo_name"))
        }
        /// Waits (up to `seconds`) for Benchy's mesh volume to differ from `from`, then returns it.
        func volumeChange(from: Double, _ seconds: Double = 6) async -> Double {
            var v = await meshState().volume
            let end = Date().addingTimeInterval(seconds)
            while abs(v - from) < 1e-3, Date() < end {
                try? await Task.sleep(for: .milliseconds(250))
                v = await meshState().volume
            }
            return v
        }
        func near(_ a: Double, _ b: Double, _ tol: Double) -> Bool { b != 0 && abs(a - b) / abs(b) < tol }
        func f2(_ v: Double) -> String { String(format: "%.2f", v) }
        /// The canvas points the core picks as the SVG part (8 pt grid), where a finger reaches them.
        func svgPoints() -> [CGPoint] {
            guard let vp = canvas.viewport, let sv = svgPart()?.id else { return [] }
            let b = canvas.bounds
            var pts: [CGPoint] = []
            for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 8) {
                for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 8) {
                    let k = vp.pickAt(x: x, y: y)
                    guard JSON.string(k, "kind") == "object", JSON.int(k, "obj") == benchy, JSON.int(k, "vol", -1) == sv else { continue }
                    let q = CGPoint(x: x, y: y)
                    if canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas { pts.append(q) }
                }
            }
            return pts
        }
        /// The share of dark pixels in a flow target's frame, as the window draws it (-1: not on screen).
        func ink(_ id: String) -> Double {
            guard let w = vc.view.window, let f0 = axFrame(id, in: vc.view) else { return -1 }
            let f = vc.view.convert(f0, to: w).integral
            guard f.width >= 4, f.height >= 4 else { return -1 }
            let fmt = UIGraphicsImageRendererFormat()
            fmt.scale = 1
            fmt.opaque = true
            let img = UIGraphicsImageRenderer(size: f.size, format: fmt).image { _ in
                _ = w.drawHierarchy(in: CGRect(origin: CGPoint(x: -f.minX, y: -f.minY), size: w.bounds.size), afterScreenUpdates: true)
            }
            guard let cg = img.cgImage else { return -1 }
            let pw = cg.width, ph = cg.height
            var buf = [UInt8](repeating: 0, count: pw * ph * 4)
            let drawn = buf.withUnsafeMutableBytes { raw -> Bool in
                guard let ctx = CGContext(data: raw.baseAddress, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
                ctx.draw(cg, in: CGRect(x: 0, y: 0, width: pw, height: ph))
                return true
            }
            guard drawn else { return -1 }
            var dark = 0
            for i in stride(from: 0, to: buf.count, by: 4) where Int(buf[i]) + Int(buf[i + 1]) + Int(buf[i + 2]) < 270 { dark += 1 }
            return Double(dark) / Double(pw * ph)
        }
        func centroid(_ pts: [CGPoint]) -> CGPoint {
            CGPoint(x: pts.map(\.x).reduce(0, +) / CGFloat(max(1, pts.count)), y: pts.map(\.y).reduce(0, +) / CGFloat(max(1, pts.count)))
        }

        if want("t13-svg") {
            // The toolbar's SVG with Benchy selected asks for the file and embosses it as a part; the panel shows the
            // shape's preview (the frame and its hole) and the file's name. The mesh follows the panel: Benchy's model
            // volume grows by the frame's area x depth, at the default depth and 3 mm deeper (the field's commit). The ratio lock
            // switches the size slider to width / height boxes and back, the size slider's commit (1.5 x) scales it
            // (area x 2.25), Reset scale undoes it, Mirror takes its undo step, a finger drags the SVG over the surface
            // and turns the ring's grabber; undo steps back to the default depth (the panel reads the restored volume), Done, and
            // undo removes the part.
            vc.win.gizmo = nil
            _ = await wait(3) { vc.win.gizmo == nil }
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            let f0 = facets(), p0 = parts()
            let base = await meshState().volume
            let file = svgFile()
            SvgFilePicker.testPick = file
            let tapped = vc.canvasController.tapTool("svg")
            let open = await wait(5) { vc.win.gizmo == SvgPanelView.gizmo }
            let added = await wait(10) { parts() == p0 + 1 && svgPart() != nil }
            await closeTip()
            let active = await wait(6) { JSON.bool(svgTool.s, "active") }
            let name = JSON.string(svgTool.s, "name")
            let polys = (svgTool.s["preview"] as? [Any])?.count ?? 0
            let panel = await wait(3) { axFrame("svg-preview", in: vc.view) != nil && axFrame("svg-depth", in: vc.view) != nil }
            // draw_preview: the frame drawn filled with its hole open (84 % of the square), not a blank or solid box
            var inkShare = -1.0
            let drawnPreview = await wait(3) { inkShare = ink("svg-preview"); return inkShare > 0.7 && inkShare < 0.95 }
            let previewPoints = SvgPanelView.previewPolygons(svgTool.s).map(\.count)
            let d0 = JSON.double(svgTool.s, "depth"), w0 = JSON.double(svgTool.s, "width"), h0 = JSON.double(svgTool.s, "height")
            let area = w0 * h0 * 0.84
            let v0 = await volumeChange(from: base)
            let mesh0 = near(v0 - base, area * d0, 0.06)
            // draw_depth (the field's commit): the part's mesh is embossed again
            let d1 = d0 + 3
            var r0 = svgTool.replies
            svgTool.set(app, "svg.set", ["depth": d1])
            let deep = await wait(6) { svgTool.replies > r0 && abs(JSON.double(svgTool.s, "depth") - d1) < 0.01 }
            let v1 = await volumeChange(from: v0)
            let mesh1 = near(v1 - base, area * d1, 0.06)
            // draw_size: the lock (width / height boxes while unlocked), then the slider's commit at 1.5 x the width
            let lockTap = await tap("svg-lock-ratio")
            let unlocked = await wait(4) { !JSON.bool(svgTool.s, "keep_ratio") && axFrame("svg-width", in: vc.view) != nil }
            let relockTap = await tap("svg-lock-ratio")
            let relocked = await wait(4) { JSON.bool(svgTool.s, "keep_ratio") && axFrame("svg-size", in: vc.view) != nil }
            r0 = svgTool.replies
            svgTool.set(app, "svg.set", ["width": w0 * 1.5])
            let wider = await wait(6) {
                svgTool.replies > r0 && near(JSON.double(svgTool.s, "width"), w0 * 1.5, 0.01) && near(JSON.double(svgTool.s, "height"), h0 * 1.5, 0.01)
                    && JSON.bool(svgTool.s, "scaled")
            }
            let v2 = await volumeChange(from: v1)
            let mesh2 = near(v2 - base, area * 2.25 * d1, 0.06)
            let resetTap = await tap("svg-reset-scale")
            let reset = await wait(6) { !JSON.bool(svgTool.s, "scaled") && near(JSON.double(svgTool.s, "width"), w0, 0.01) }
            let v3 = await volumeChange(from: v2)
            // draw_mirroring: its own undo step, the mesh unchanged
            let mirrorTap = await tap("svg-mirror-x")
            var mirrorStep = ""
            for _ in 0..<12 where mirrorStep != "Set Mirror" { mirrorStep = await meshState().undo; try? await Task.sleep(for: .milliseconds(250)) }
            let vMirror = await meshState().volume
            let mirrored = mirrorStep == "Set Mirror" && near(vMirror, v3, 0.01)
            // The surface drag: a finger on the SVG slides it over Benchy (the core's SurfaceDrag), so the part's
            // picked area moves on the canvas.
            var how = "", slid = false, dragKind = "", dragStep = ""
            var at0 = CGPoint.zero, at1 = CGPoint.zero
            for (view, zoom) in [("iso", "selection"), ("topfront", "selection"), ("front", "selection"), ("iso", "plate")] {
                canvas.setView(view); canvas.zoom(to: zoom); await settle(900)
                if svgPoints().count >= 6 { how = "\(view)/\(zoom)"; break }
            }
            let pts0 = svgPoints()
            if pts0.count >= 6 {
                at0 = centroid(pts0)
                let start = pts0.min { hypot($0.x - at0.x, $0.y - at0.y) < hypot($1.x - at0.x, $1.y - at0.y) } ?? at0
                // toward Benchy's middle (its picked points), 12 pt at most so the SVG stays on the hull
                var benchyPts: [CGPoint] = []
                let b = canvas.bounds
                for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 16) {
                    for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 16) {
                        let k = canvas.viewport!.pickAt(x: x, y: y)
                        if JSON.string(k, "kind") == "object", JSON.int(k, "obj") == benchy { benchyPts.append(CGPoint(x: x, y: y)) }
                    }
                }
                let mid = centroid(benchyPts)
                let len = max(1, hypot(mid.x - start.x, mid.y - start.y)), step = min(12, len) / len
                let end = CGPoint(x: start.x + (mid.x - start.x) * step, y: start.y + (mid.y - start.y) * step)
                let touch = SyntheticTouch(canvas)
                touch.down(0, at: start); await SyntheticTouch.pause(30)
                for i in 1...10 {
                    let t = CGFloat(i) / 10
                    touch.move([0: CGPoint(x: start.x + (end.x - start.x) * t, y: start.y + (end.y - start.y) * t)]); await SyntheticTouch.pause(25)
                }
                dragKind = canvas.router?.lastDragKind ?? ""
                touch.up(0); await SyntheticTouch.pause(80)
                await settle(700)
                let pts1 = svgPoints()
                at1 = centroid(pts1)
                // SurfaceDrag::end takes "Move over surface" (not an object move that carries the SVG along)
                for _ in 0..<12 where dragStep != "Move over surface" { dragStep = await meshState().undo; try? await Task.sleep(for: .milliseconds(250)) }
                slid = pts1.count >= 3 && hypot(at1.x - at0.x, at1.y - at0.y) > 4 && dragStep == "Move over surface"
            }
            // The rotation ring: its grabber (the core's test hook) dragged a quarter turn around the SVG's middle.
            let vp = canvas.viewport!, b = canvas.bounds
            func grabber() -> CGPoint? {
                guard let o = vp as? NSObject, o.responds(to: NSSelectorFromString("ringGrabber")),
                      let d = o.perform(NSSelectorFromString("ringGrabber"))?.takeUnretainedValue() as? [String: NSNumber],
                      let x = d["x"], let y = d["y"] else { return nil }
                return CGPoint(x: x.doubleValue, y: y.doubleValue)
            }
            func reachable(_ q: CGPoint) -> Bool {
                b.insetBy(dx: 24, dy: 24).contains(q) && canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas
            }
            var grab: CGPoint?, centre: CGPoint?
            for (view, zoom) in [("iso", "selection"), ("topfront", "selection"), ("front", "selection"), ("iso", "plate")] {
                canvas.setView(view); canvas.zoom(to: zoom); await settle(900)
                guard let g = grabber(), reachable(g) else { continue }
                let pts = svgPoints()
                guard pts.count >= 3 else { continue }
                grab = g
                centre = centroid(pts)
                how += ", ring \(view)/\(zoom)"
                break
            }
            await screen("t13-svg")
            let rot0 = JSON.double(svgTool.s, "rotation")
            var turned = false
            if let g = grab, let c = centre {
                let radius = hypot(g.x - c.x, g.y - c.y), a0 = atan2(g.y - c.y, g.x - c.x)
                let touch = SyntheticTouch(canvas)
                touch.down(0, at: g); await SyntheticTouch.pause(30)
                for i in 1...16 {
                    let a = a0 + (.pi / 2) * CGFloat(i) / 16
                    touch.move([0: CGPoint(x: c.x + radius * cos(a), y: c.y + radius * sin(a))]); await SyntheticTouch.pause(25)
                }
                touch.up(0); await SyntheticTouch.pause(80)
                turned = await wait(5) { abs(JSON.double(svgTool.s, "rotation") - rot0) > 10 }
            }
            let rot1 = JSON.double(svgTool.s, "rotation")
            await settle(500)
            await screen("t13-svg-turned")
            // undo: the rotation comes back first (the panel reads the restored volume), then on to the default depth
            _ = await app.run("project.undo")
            let unturned = await wait(5) { abs(JSON.double(svgTool.s, "rotation") - rot0) < 1 && JSON.bool(svgTool.s, "active") }
            for _ in 0..<10 where !(abs(JSON.double(svgTool.s, "depth") - d0) < 0.01) {
                _ = await app.run("project.undo")
                _ = await wait(3) { abs(JSON.double(svgTool.s, "depth") - d0) < 0.01 }
            }
            let shallow = await wait(3) { abs(JSON.double(svgTool.s, "depth") - d0) < 0.01 && JSON.bool(svgTool.s, "active") }
            let v4 = await volumeChange(from: v1, 3)
            let meshBack = near(v4, v0, 0.01)
            let stillOpen = vc.win.gizmo == SvgPanelView.gizmo
            let doneTap = await tap("svg-done")
            let closed = await wait(4) { vc.win.gizmo == nil }
            let removed = await undoBack(p0, f0)
            check("t13-svg", file != nil && tapped && open && added && active && name.contains("flow-frame") && polys == 2 && panel && drawnPreview &&
                    mesh0 && deep && mesh1 && lockTap && unlocked && relockTap && relocked && wider && mesh2 && resetTap && reset &&
                    mirrorTap && mirrored && slid && grab != nil && turned && unturned && shallow && meshBack && stillOpen && doneTap && closed && removed,
                  "toolbar \(tapped), open \(open), SVG part added \(added) (\(p0) → \(p0 + 1) parts), active \(active) \"\(name)\", preview \(polys) " +
                  "polygons \(previewPoints), drawn \(String(format: "%.2f", inkShare)) \(drawnPreview), panel \(panel); size \(f2(w0)) x \(f2(h0)), area \(f2(area)) mm²; volume \(f2(base)) → \(f2(v0)) (SVG \(f2(v0 - base)) " +
                  "vs \(f2(area * d0)) at depth \(f2(d0))) \(mesh0); depth \(f2(d1)) \(deep) → \(f2(v1 - base)) vs \(f2(area * d1)) \(mesh1); " +
                  "lock \(lockTap)/\(unlocked), relock \(relockTap)/\(relocked); width ×1.5 \(wider) → \(f2(v2 - base)) vs \(f2(area * 2.25 * d1)) " +
                  "\(mesh2); reset scale \(resetTap)/\(reset) → \(f2(v3 - base)); mirror \(mirrorTap) step \"\(mirrorStep)\" \(mirrored); " +
                  "surface drag (\(how)) \(Int(at0.x)),\(Int(at0.y)) → \(Int(at1.x)),\(Int(at1.y)) \(dragKind) step \"\(dragStep)\" \(slid); ring grabber " +
                  "\(grab.map { "\(Int($0.x)),\(Int($0.y))" } ?? "not reached"), rotation \(f2(rot0)) → \(f2(rot1)) \(turned); undo → " +
                  "\(f2(JSON.double(svgTool.s, "rotation"))) \(unturned), depth back \(shallow), volume \(f2(v4)) \(meshBack); open \(stillOpen); " +
                  "done \(doneTap)/\(closed); undone to \(parts()) parts, \(facets()) facets \(removed)")
        }

        if want("t13-svg-menu") {
            // The object menu's Add negative part ▸ SVG (menu.run add:negative:svg → ui gizmo with the type) asks for the
            // file and opens the tool on a new negative SVG; Done; the part's Edit SVG opens it again; undo removes it.
            vc.win.gizmo = nil
            _ = await wait(3) { vc.win.gizmo == nil }
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            let f0 = facets(), p0 = parts()
            let built = !MainViewController.menuItemNotBuilt("add:negative:svg") && !MainViewController.menuItemNotBuilt("edit_svg")
            SvgFilePicker.testPick = svgFile()
            vc.runMenu("add:negative:svg")
            let open = await wait(5) { vc.win.gizmo == SvgPanelView.gizmo }
            let added = await wait(10) { parts() == p0 + 1 && svgPart() != nil }
            await closeTip()
            let negative = await wait(6) { JSON.bool(svgTool.s, "active") && JSON.string(svgTool.s, "type") == "negative" && svgPart()?.type == "negative" }
            let doneTap = await tap("svg-done")
            let closed = await wait(4) { vc.win.gizmo == nil }
            var reopened = false, again = false
            if let sv = svgPart()?.id {
                app.selectPart(obj: benchy, vol: sv)
                _ = await wait(3) { SvgPanelView.svgSelection(app) == [benchy, sv] }
                vc.runMenu("edit_svg")
                reopened = await wait(4) { vc.win.gizmo == SvgPanelView.gizmo }
                again = await wait(6) { JSON.bool(svgTool.s, "active") && JSON.string(svgTool.s, "type") == "negative" && parts() == p0 + 1 }
            }
            let done2 = await tap("svg-done")
            let closed2 = await wait(4) { vc.win.gizmo == nil }
            let removed = await undoBack(p0, f0)
            check("t13-svg-menu", built && open && added && negative && doneTap && closed && reopened && again && done2 && closed2 && removed,
                  "menu items built \(built); Add negative SVG: open \(open), part added \(added), negative \(negative); done \(doneTap)/\(closed); " +
                  "Edit SVG reopened \(reopened) on the same SVG \(again); done \(done2)/\(closed2); undone \(removed) (\(parts()) parts)")
        }
        vc.win.gizmo = nil
    }
}

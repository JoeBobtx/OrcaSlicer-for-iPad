import UIKit

/// FLOW_ONLY=t12 (feature list T12): the tool panels the desktop draws in ImGui, opened from the toolbar and
/// the object menu and driven through their buttons with FlowTargets (SwiftUI ignores SyntheticTouch's touches,
/// so each control's registered action stands in for the finger once the control is on screen and uncovered).
extension ScriptedFlow {
    static let t12Steps = ["t12-simplify", "t12-simplify-menu", "t12-boolean", "t12-brim-ears", "t12-measure", "t12-assemble", "t12-texture"]

    static func partCT12(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, let benchy = app.objects.last?.id else {
            for s in t12Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core runs the tools" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas
        func settle(_ ms: Int = 500) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        var lastHit = ""
        func tap(_ id: String) async -> Bool {
            guard let f = axFrame(id, in: vc.view) else { lastHit = "\(id) not found"; return false }
            let p = CGPoint(x: f.midX, y: f.midY)
            let visible = FlowTargets.shared.isUncovered(id, at: p, in: vc.view)
            let ran = visible && FlowTargets.shared.activate(id)
            lastHit = "\(id) at \(Int(p.x)),\(Int(p.y)) uncovered \(visible), action ran \(ran)"
            await settle()
            return ran
        }
        func facets() -> Int { app.objects.first { $0.id == benchy }?.facets ?? -1 }

        app.select(object: benchy); _ = await wait(3) { app.selection.contains(benchy) }

        if want("t12-simplify") {
            // GLGizmoSimplify: the toolbar opens it on Benchy, Decimate ratio at 50 % previews about half the
            // triangles, Show wireframe toggles, Apply replaces the mesh and closes the tool; undo puts it back.
            let tool = ToolState.simplify, f0 = facets()
            let tapped = vc.canvasController.tapTool("simplify")
            let open = await wait(4) { vc.win.gizmo == "Simplify" }
            let loaded = await wait(8) { JSON.int(tool.s, "triangles") > 0 && JSON.bool(tool.s, "ready") }
            let panel = await wait(3) { axFrame("simplify-panel", in: vc.view) != nil }
            // Each check below waits for what the panel shows after the core's reply (ToolState.replies), not for the
            // value the panel sets at once on a tap.
            var r0 = tool.replies
            let ratioTap = await tap("simplify-ratio")
            let ratioHit = lastHit
            let counting = await wait(3) { tool.replies > r0 && JSON.bool(tool.s, "use_count") }
            r0 = tool.replies
            tool.set(app, "simplify.set", ["decimate_ratio": 50.0])   // the ratio slider's binding
            let previewed = await wait(15) {
                tool.replies > r0 &&
                JSON.int(tool.s, "wanted_count") > 0 && JSON.int(tool.s, "wanted_count") < f0 * 6 / 10 &&
                    JSON.bool(tool.s, "ready") && !JSON.bool(tool.s, "running")
            }
            let wanted = JSON.int(tool.s, "wanted_count"), countText = JSON.string(tool.s, "count_text")
            r0 = tool.replies
            let wireTap = await tap("simplify-wireframe")
            let wireOn = await wait(3) { tool.replies > r0 && JSON.bool(tool.s, "wireframe") }
            await settle(400)
            await screen("t12-simplify")
            r0 = tool.replies
            _ = await tap("simplify-wireframe")
            _ = await wait(3) { tool.replies > r0 && !JSON.bool(tool.s, "running") && JSON.bool(tool.s, "ready") }
            let applyTap = await tap("simplify-apply")
            let applyHit = lastHit
            let closed = await wait(10) { vc.win.gizmo == nil }
            let applied = await wait(5) { facets() > 0 && facets() <= wanted && facets() >= wanted * 9 / 10 }
            let f1 = facets()
            _ = await app.run("project.undo")
            let undone = await wait(5) { facets() == f0 }
            check("t12-simplify", tapped && open && loaded && panel && ratioTap && counting && previewed && !countText.isEmpty &&
                    wireTap && wireOn && applyTap && closed && applied && undone,
                  "toolbar \(tapped), open \(open), loaded \(loaded), panel \(panel); ratio \(ratioHit), use_count \(counting); " +
                  "50 %: wanted \(wanted) of \(f0) \"\(countText)\" \(previewed); wireframe \(wireTap)/\(wireOn); " +
                  "apply \(applyHit), closed \(closed), facets \(f1) \(applied); undo \(undone) (\(facets()))")
        }

        if want("t12-simplify-menu") {
            // The object menu's Simplify Model (menu.run → ui "gizmo") opens the same panel; Cancel closes it unchanged.
            app.select(object: benchy); _ = await wait(3) { app.selection.contains(benchy) }
            let f0 = facets()
            vc.runMenu("simplify")
            let open = await wait(4) { vc.win.gizmo == "Simplify" }
            // The state is still there from the check before: wait for the panel itself too.
            let loaded = await wait(8) { JSON.int(ToolState.simplify.s, "triangles") > 0 && FlowTargets.shared.isDrawn("simplify-cancel", in: vc.view) }
            await settle()
            let cancel = await tap("simplify-cancel")
            let closed = await wait(4) { vc.win.gizmo == nil }
            check("t12-simplify-menu", open && loaded && cancel && closed && facets() == f0,
                  "menu opened \(open), loaded \(loaded), cancel \(lastHit), closed \(closed), facets \(facets()) of \(f0)")
        }

        if want("t12-boolean") {
            // GLGizmoMeshBoolean: a cube part added to Benchy, the tool opened from the toolbar, Benchy and then
            // the cube picked by finger taps in the 3D view, Difference shows Delete input, Union merges the two
            // into one part and the tool stays open; undo brings both parts back.
            let tool = ToolState.boolean
            func parts() -> Int { app.objects.first { $0.id == benchy }?.parts.count ?? 0 }
            vc.win.gizmo = nil
            app.select(object: benchy); _ = await wait(3) { app.selection.contains(benchy) }
            let p0 = parts()
            vc.runMenu("add:part:Cube")
            let added = await wait(5) { parts() == p0 + 1 }
            // Adding a part shows the desktop's tip as a real alert: close it as OK does, or the fingers below
            // land on its presentation instead of the canvas (as in t5).
            let tip = await wait(3) { vc.topPresenter is UIAlertController }
            if tip { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } } else { app.alert = nil }
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            let tapped = vc.canvasController.tapTool("meshboolean")
            let open = await wait(4) { vc.win.gizmo == "Mesh boolean" }
            let active = await wait(4) { JSON.bool(tool.s, "active") && JSON.string(tool.s, "selecting") == "source" }
            canvas.zoom(to: "selection"); await settle(800)
            // Each part's points on the canvas, not under a panel (the core's pick names the volume).
            let vp = canvas.viewport!, b = canvas.bounds
            var at: [Int: [CGPoint]] = [:]
            for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 12) {
                for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 12) {
                    let pick = vp.pickAt(x: x, y: y), q = CGPoint(x: x, y: y)
                    guard JSON.string(pick, "kind") == "object", JSON.int(pick, "obj") == benchy,
                          canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas else { continue }
                    at[JSON.int(pick, "vol", -1), default: []].append(q)
                }
            }
            func middle(_ v: Int) -> CGPoint? { at[v].map { $0[$0.count / 2] } }
            let touch = SyntheticTouch(canvas)
            if let q = middle(0) { await touch.tap(at: q) }
            let gotSrc = await wait(3) { !JSON.string(tool.s, "src").isEmpty && JSON.string(tool.s, "selecting") == "tool" }
            if let q = middle(1) { await touch.tap(at: q) }
            let gotTool = await wait(3) { !JSON.string(tool.s, "tool").isEmpty }
            let names = "\(JSON.string(tool.s, "src")) / \(JSON.string(tool.s, "tool"))"
            await screen("t12-boolean")
            var r0 = tool.replies   // each mode check waits for the core's reply, not the value the tap sets at once
            let diffTap = await tap("boolean-mode-difference")
            let diff = await wait(3) { tool.replies > r0 && JSON.string(tool.s, "mode") == "difference" }
            let delShown = await wait(3) { axFrame("boolean-delete-input", in: vc.view) != nil }
            r0 = tool.replies
            let unionTap = await tap("boolean-mode-union")
            let union = await wait(3) { tool.replies > r0 && JSON.string(tool.s, "mode") == "union" }
            let applyTap = await tap("boolean-apply")
            let applyHit = lastHit
            let merged = await wait(20) { parts() == p0 }
            // The objects can arrive (the core's project event) before the apply's reply clears the panel's parts.
            let cleared = await wait(3) { JSON.string(tool.s, "src").isEmpty && JSON.string(tool.s, "tool").isEmpty }
            let stillOpen = vc.win.gizmo == "Mesh boolean"
            _ = await app.run("project.undo")
            let undone = await wait(5) { parts() == p0 + 1 }
            _ = await app.run("project.undo")
            let back = await wait(5) { parts() == p0 }
            check("t12-boolean", added && tapped && open && active && gotSrc && gotTool && diffTap && diff && delShown &&
                    unionTap && union && applyTap && merged && stillOpen && cleared && undone,
                  "cube added \(added) (\(p0) → \(p0 + 1) parts), toolbar \(tapped), open \(open), active \(active); " +
                  "points vol0 \(at[0]?.count ?? 0) vol1 \(at[1]?.count ?? 0); picked \(gotSrc)/\(gotTool) \"\(names)\", tip closed \(tip); " +
                  "difference \(diffTap)/\(diff) delete input \(delShown); union \(unionTap)/\(union); apply \(applyHit), " +
                  "parts \(parts()) merged \(merged), open \(stillOpen), cleared \(cleared); undo \(undone), cube gone \(back)")
        }

        if want("t12-brim-ears") {
            // GLGizmoBrimEars: the toolbar opens it on Benchy. A finger tap low on Benchy adds an ear on the bed under
            // it, a second tap there selects that ear, Remove Selected deletes it, undo brings it back, the long press's
            // Remove takes it away again, Auto-generate adds ears from the first layer, Remove All clears them, Done closes.
            let tool = ToolState.brimEars
            func count() -> Int { JSON.int(tool.s, "count", -1) }
            vc.win.gizmo = nil
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            if vc.topPresenter is UIAlertController { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
            let tapped = vc.canvasController.tapTool("brimears")
            let open = await wait(4) { vc.win.gizmo == "Brim ears" }
            let active = await wait(4) { JSON.bool(tool.s, "active") && count() >= 0 }
            let c0 = count()
            let panel = await wait(3) { axFrame("brimears-panel", in: vc.view) != nil }
            let title = JSON.string(JSON.dict(tool.s, "labels"), "title")
            let notPainted = JSON.bool(tool.s, "brim_not_painted")
            // The link is laid out a frame after the state arrives: wait for it on screen.
            let linkShown = await wait(3) { !notPainted || axFrame("brimears-set-painted", in: vc.view) != nil }
            // A wide ear (the radius slider's release, one snapshot): the ear lies on the bed under the hit, a little off
            // the finger in this view, and the core finds an ear within its screen radius.
            let r0 = JSON.double(tool.s, "radius")
            tool.set(app, "brim_ears.set", ["radius": 12.0, "final": true])
            let wide = await wait(3) { abs(JSON.double(tool.s, "radius") - 12) < 0.01 }
            canvas.zoom(to: "selection"); await settle(800)
            // The lowest row of Benchy a finger reaches (not under a panel or alert), 8 pt up into the hull at that row's
            // middle: the hit is near the bed, so the new ear lies under the finger and the second tap finds it.
            let vp = canvas.viewport!, b = canvas.bounds
            func onBenchy(_ q: CGPoint) -> Bool {
                let pick = vp.pickAt(x: q.x, y: q.y)
                return JSON.string(pick, "kind") == "object" && JSON.int(pick, "obj") == benchy &&
                    canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas
            }
            var q: CGPoint?
            for y in stride(from: b.maxY - 20, to: b.minY + 20, by: -6) {
                let row = stride(from: b.minX + 20, to: b.maxX - 20, by: 6).map { CGPoint(x: $0, y: y) }.filter(onBenchy)
                guard !row.isEmpty else { continue }
                let mid = row[row.count / 2], up = CGPoint(x: mid.x, y: mid.y - 8)
                q = onBenchy(up) ? up : mid
                break
            }
            let touch = SyntheticTouch(canvas)
            if let q { await touch.tap(at: q) }
            let added = await wait(3) { count() == c0 + 1 }
            await settle(400)
            await screen("t12-brim-ears")
            if let q { await touch.tap(at: q) }
            let selected = await wait(3) { JSON.bool(tool.s, "any_selected") }
            let removeTap = await tap("brimears-remove-selected")
            let removed = await wait(3) { count() == c0 }
            _ = await app.run("project.undo")
            let undone = await wait(5) { count() == c0 + 1 }   // the panel reads the state again on the project change
            if let q { canvas.router?.removeBrimEar(at: q) }   // the long press menu's Remove brim ear
            let pressRemoved = await wait(3) { count() == c0 }
            let autoTap = await tap("brimears-auto-generate")
            let generated = await wait(5) { count() > c0 }
            let nAuto = count()
            await settle(300)
            await screen("t12-brim-ears-auto")
            let allTap = await tap("brimears-remove-all")
            let cleared = await wait(3) { count() == 0 }
            tool.set(app, "brim_ears.set", ["radius": r0])
            let restored = await wait(3) { abs(JSON.double(tool.s, "radius") - r0) < 0.01 }
            let doneTap = await tap("brimears-done")
            let closed = await wait(4) { vc.win.gizmo == nil }
            check("t12-brim-ears", tapped && open && active && panel && linkShown && wide && q != nil && added && selected && removeTap &&
                    removed && undone && pressRemoved && autoTap && generated && allTap && cleared && restored && doneTap && closed,
                  "toolbar \(tapped), open \(open), active \(active), panel \(panel) \"\(title)\", ears at start \(c0), " +
                  "not painted \(notPainted) link \(linkShown); radius \(r0) → 12 \(wide); finger at \(q.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none"): " +
                  "added \(added), selected \(selected); remove selected \(removeTap)/\(removed); undo \(undone); " +
                  "long press remove \(pressRemoved); auto-generate \(autoTap) → \(nAuto) ears \(generated); " +
                  "remove all \(allTap)/\(cleared); radius back \(restored); done \(doneTap), closed \(closed)")
        }
        if want("t12-measure") {
            // GLGizmoMeasure: the toolbar opens it on Benchy. A finger tap on the hull picks a feature (point, edge,
            // circle or plane), Select point (Shift on the desktop) on, a second tap far from the first picks a point:
            // the table shows a distance in mm and the canvas its label. Restart selection clears both, Done closes.
            let tool = ToolState.measure
            func rows() -> [[String: Any]] { JSON.array(tool.s, "rows") }
            func distance() -> String {
                rows().first { JSON.string($0, "label").lowercased().contains("distance") && JSON.string($0, "value").hasSuffix("mm") }
                    .map { "\(JSON.string($0, "label")) \(JSON.string($0, "value"))" } ?? ""
            }
            vc.win.gizmo = nil
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            if vc.topPresenter is UIAlertController { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
            let tapped = vc.canvasController.tapTool("measure")
            let open = await wait(4) { vc.win.gizmo == "Measure" }
            let active = await wait(10) { JSON.bool(tool.s, "active") && !JSON.bool(tool.s, "has1") }
            let panel = await wait(3) { axFrame("measure-panel", in: vc.view) != nil }
            canvas.zoom(to: "selection"); await settle(800)
            // Benchy's points a finger reaches (not under the panel or an alert), left to right.
            let vp = canvas.viewport!, b = canvas.bounds
            var pts: [CGPoint] = []
            for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 12) {
                for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 12) {
                    let pick = vp.pickAt(x: x, y: y), q = CGPoint(x: x, y: y)
                    guard JSON.string(pick, "kind") == "object", JSON.int(pick, "obj") == benchy,
                          canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas else { continue }
                    pts.append(q)
                }
            }
            pts.sort { $0.x < $1.x }
            let p1 = pts.isEmpty ? nil : pts[pts.count / 5], p2 = pts.isEmpty ? nil : pts[pts.count * 4 / 5]
            let touch = SyntheticTouch(canvas)
            if let p1 { await touch.tap(at: p1) }
            let got1 = await wait(4) { JSON.bool(tool.s, "has1") && JSON.string(tool.s, "sel1") != "None" }
            let sel1 = JSON.string(tool.s, "sel1")
            let pointTap = await tap("measure-point-selection")
            let pointOn = await wait(3) { JSON.bool(tool.s, "point_selection") }
            if let p2 { await touch.tap(at: p2) }
            let got2 = await wait(4) { JSON.bool(tool.s, "has2") }
            let sel2 = JSON.string(tool.s, "sel2")
            let measured = await wait(3) { !distance().isEmpty }
            let dist = distance(), table = rows().map { "\(JSON.string($0, "label")): \(JSON.string($0, "value"))" }.joined(separator: ", ")
            await settle(400)
            let labelShown = await wait(3) { canvas.measureLabelTexts.contains { $0.hasSuffix("mm") } }
            let labels = canvas.measureLabelTexts.joined(separator: " | ")
            let rowShown = axFrame("measure-row-0", in: vc.view) != nil
            await screen("t12-measure")
            let restartTap = await tap("measure-restart")
            let restarted = await wait(3) { !JSON.bool(tool.s, "has1") && !JSON.bool(tool.s, "has2") && rows().isEmpty }
            await settle(300)
            let labelsGone = await wait(3) { canvas.measureLabelTexts.isEmpty }
            _ = await tap("measure-point-selection")
            let pointOff = await wait(3) { !JSON.bool(tool.s, "point_selection") }
            let doneTap = await tap("measure-done")
            let closed = await wait(4) { vc.win.gizmo == nil }
            check("t12-measure", tapped && open && active && panel && p1 != nil && got1 && pointTap && pointOn && got2 && measured &&
                    labelShown && rowShown && restartTap && restarted && labelsGone && pointOff && doneTap && closed,
                  "toolbar \(tapped), open \(open), active \(active), panel \(panel); \(pts.count) points on Benchy, " +
                  "finger 1 at \(p1.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none") → \(got1) \"\(sel1)\"; select point \(pointTap)/\(pointOn); " +
                  "finger 2 at \(p2.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none") → \(got2) \"\(sel2)\"; distance \(measured) \"\(dist)\" " +
                  "[\(table)]; canvas label \(labelShown) \"\(labels)\", row shown \(rowShown); restart \(restartTap)/\(restarted), " +
                  "labels gone \(labelsGone); select point off \(pointOff); done \(doneTap), closed \(closed)")
        }
        if want("t12-assemble") {
            // GLGizmoAssembly: dimmed with Benchy's one part; a cube part added (two volumes), the toolbar opens Assemble in
            // Face and face mode, finger taps pick Face 1 (Fixed) on Benchy and Face 2 (Moving) on the cube, Center
            // coincidence turns the cube's face against Benchy's and moves it onto it (parallel distance 0). Undo puts the
            // cube back: the picks start over, and the same two taps read the same faces as before. Done closes.
            let tool = ToolState.measure
            func parts() -> Int { app.objects.first { $0.id == benchy }?.parts.count ?? 0 }
            func size() -> [Double] { app.objects.first { $0.id == benchy }?.size ?? [] }
            func same(_ a: [Double], _ b: [Double]) -> Bool { a.count == b.count && zip(a, b).allSatisfy { abs($0 - $1) < 1e-3 } }
            func actions() -> [String: Any]? { tool.s["actions"] as? [String: Any] }
            func sig() -> String {
                guard let a = actions() else { return "none" }
                return (a["parallel_distance"] as? Double).map { String(format: "parallel distance %.2f", $0) } ?? "parallel \(JSON.bool(a, "parallel"))"
            }
            vc.win.gizmo = nil
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            if vc.topPresenter is UIAlertController { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
            await settle(300)
            let p0 = parts()
            let dimmed = p0 >= 2 || !vc.canvasController.tapTool("assembly")   // on_is_activable: 2+ volumes
            if vc.win.gizmo != nil { vc.win.gizmo = nil }
            vc.runMenu("add:part:Cube")
            let added = await wait(5) { parts() == p0 + 1 }
            let tip = await wait(3) { vc.topPresenter is UIAlertController }
            if tip { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } } else { app.alert = nil }
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            await settle(300)
            let tapped = vc.canvasController.tapTool("assembly")
            let open = await wait(4) { vc.win.gizmo == "Assemble" }
            let active = await wait(10) {
                JSON.bool(tool.s, "active") && JSON.bool(tool.s, "assembly") && JSON.int(tool.s, "assembly_mode") == 0 && !JSON.bool(tool.s, "has1")
            }
            await settle(300)
            let panel = await wait(3) { axFrame("assemble-panel", in: vc.view) != nil }
            let modeShown = await wait(3) { axFrame("assemble-mode", in: vc.view) != nil }
            let caption = JSON.string(JSON.dict(tool.s, "labels"), "sel1")
            canvas.zoom(to: "selection"); await settle(800)
            // Each part's points a finger reaches (not under the panel or an alert; the core's pick names the volume).
            let vp = canvas.viewport!, b = canvas.bounds
            var at: [Int: [CGPoint]] = [:]
            for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 12) {
                for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 12) {
                    let pick = vp.pickAt(x: x, y: y), q = CGPoint(x: x, y: y)
                    guard JSON.string(pick, "kind") == "object", JSON.int(pick, "obj") == benchy,
                          canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas else { continue }
                    at[JSON.int(pick, "vol", -1), default: []].append(q)
                }
            }
            let q0 = at[0].map { $0[$0.count / 2] }, q1 = at[1].map { $0[$0.count / 2] }
            let touch = SyntheticTouch(canvas)
            func pickFaces() async -> (Bool, Bool) {
                if let q0 { await touch.tap(at: q0) }
                let a = await wait(4) { JSON.bool(tool.s, "has1") }
                if let q1 { await touch.tap(at: q1) }
                let b = await wait(4) { JSON.bool(tool.s, "has2") && actions() != nil }
                return (a, b)
            }
            let (got1, got2) = await pickFaces()
            let sel = "\(JSON.string(tool.s, "sel1")) / \(JSON.string(tool.s, "sel2"))"
            let sig0 = sig(), size0 = size()
            let warnings = ((tool.s["warnings"] as? [String]) ?? []).joined(separator: " | ")
            let buttons = await wait(3) {
                axFrame("assemble-center-coincidence", in: vc.view) != nil && axFrame("assemble-parallel", in: vc.view) != nil &&
                    axFrame("assemble-flip", in: vc.view) != nil
            }
            await screen("t12-assemble")
            let centerTap = await tap("assemble-center-coincidence")
            let centerHit = lastHit
            let moved = await wait(5) { (actions()?["parallel_distance"] as? Double).map { abs($0) < 0.05 } ?? false }
            let sig1 = sig(), size1 = size()
            await settle(400)
            await screen("t12-assemble-center")
            _ = await app.run("project.undo")
            let reset = await wait(5) { !JSON.bool(tool.s, "has1") }   // the model changed: the picks start over
            let sizeBack = await wait(5) { same(size(), size0) }
            let (again1, again2) = await pickFaces()
            let sig2 = sig()
            let undone = reset && sizeBack && again1 && again2 && sig2 == sig0
            let doneTap = await tap("assemble-done")
            let closed = await wait(4) { vc.win.gizmo == nil }
            _ = await app.run("project.undo")   // the cube goes again: Benchy as the step found it
            let back = await wait(5) { parts() == p0 }
            check("t12-assemble", dimmed && added && tapped && open && active && panel && modeShown && q0 != nil && q1 != nil &&
                    got1 && got2 && buttons && centerTap && moved && undone && doneTap && closed && back,
                  "dimmed with \(p0) part \(dimmed); cube added \(added), tip closed \(tip); toolbar \(tapped), open \(open), active \(active), " +
                  "panel \(panel), mode combo \(modeShown), \"\(caption)\"; points vol0 \(at[0]?.count ?? 0) vol1 \(at[1]?.count ?? 0); " +
                  "picked \(got1)/\(got2) \"\(sel)\" [\(sig0)] warnings [\(warnings)]; buttons \(buttons); center \(centerHit) → " +
                  "\(moved) [\(sig1)] size \(size0.map { String(format: "%.2f", $0) }) → \(size1.map { String(format: "%.2f", $0) }); " +
                  "undo: picks reset \(reset), size back \(sizeBack), same taps \(again1)/\(again2) [\(sig2)] \(undone); " +
                  "done \(doneTap), closed \(closed); cube removed \(back)")
        }

        if want("t12-texture") {
            // GLGizmoTextureDisplacement on a new Cube object (12 triangles, so Bake stays quick): the toolbar opens it with a
            // first layer on the library's first texture; the layer's image opens the library with its thumbnails and a tap
            // picks another; Depth 0.8 mm (the slider's commit); a real finger stroke across the cube paints the layer; Bake
            // replaces the mesh; undo puts the 12 triangles back; Close closes; the cube is deleted again.
            let tool = ToolState.texture
            vc.win.gizmo = nil
            let ids0 = Set(app.objects.map(\.id))
            vc.runMenu("add:invalid:Cube")
            let added = await wait(5) { app.objects.count == ids0.count + 1 }
            if await wait(2, { vc.topPresenter is UIAlertController }) {
                vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) }
            }
            let cube = app.objects.first { !ids0.contains($0.id) }?.id ?? -1
            func facets() -> Int { app.objects.first { $0.id == cube }?.facets ?? -1 }
            func layer() -> [String: Any] {
                JSON.array(tool.s, "layers").first { JSON.int($0, "slot", -2) == JSON.int(tool.s, "active", -1) } ?? [:]
            }
            app.select(object: cube); _ = await wait(3) { app.selection == [cube] }
            let f0 = facets()
            let tapped = vc.canvasController.tapTool("texture")
            let open = await wait(4) { vc.win.gizmo == "Texture displacement" }
            let loaded = await wait(6) { JSON.bool(tool.s, "has_volume") && !JSON.array(tool.s, "layers").isEmpty }
            let lib = JSON.array(tool.s, "library")
            let slot = JSON.int(layer(), "slot", -1), img0 = JSON.string(layer(), "image"), name0 = JSON.string(layer(), "name")
            let panel = await wait(3) { axFrame("texture-panel", in: vc.view) != nil }
            // the library: thumbnails drawn, a tap on another texture
            let thumbs0 = TextureThumbs.shared.count
            _ = await wait(3) { axFrame("texture-layer-image", in: vc.view) != nil }   // the card drawn from the state just read
            let pickTap = await tap("texture-layer-image")
            let pickHit = lastHit
            let pickerShown = await wait(3) { axFrame("texture-picker", in: vc.view) != nil }
            let thumbsDrawn = await wait(6) { TextureThumbs.shared.count >= thumbs0 + min(10, lib.count - 1) }
            let target = lib.firstIndex { JSON.string($0, "path") != img0 } ?? -1
            let wantPath = target >= 0 ? JSON.string(lib[target], "path") : ""
            await screen("t12-texture-library")
            let libTap = target >= 0 ? await tap("texture-lib-\(target)") : false
            let libHit = lastHit
            let picked = await wait(5) { !wantPath.isEmpty && JSON.string(layer(), "image") == wantPath }
            let name1 = JSON.string(layer(), "name")
            let pickerClosed = axFrame("texture-picker", in: vc.view) == nil
            // Depth: the slider's release sends texdisp.layer for the active layer
            TextureDisplacementPanelView.setLayer(app, slot: slot, "depth", 0.8)
            let deep = await wait(4) { abs(JSON.double(layer(), "depth") - 0.8) < 1e-3 }
            // A finger stroke across the cube's top (seen from above nothing else hides it), at points the core's pick puts
            // on the cube and nothing covers.
            canvas.setView("top"); canvas.zoom(to: "selection"); await settle(900)
            let vp = canvas.viewport!, b = canvas.bounds
            var hull: [CGPoint] = []
            for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 8) {
                for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 8) {
                    let q = CGPoint(x: x, y: y), k = vp.pickAt(x: x, y: y)
                    guard JSON.string(k, "kind") == "object", JSON.int(k, "obj", -1) == cube,
                          canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas else { continue }
                    hull.append(q)
                }
            }
            var stroke: (CGPoint, CGPoint)?
            // the longest unbroken run of cube points on one row (the panel and the notices cut the rows)
            var best: [CGPoint] = []
            for (_, row) in Dictionary(grouping: hull, by: \.y) {
                var run: [CGPoint] = []
                for q in row.sorted(by: { $0.x < $1.x }) {
                    if let l = run.last, q.x - l.x > 9 { if run.count > best.count { best = run }; run = [] }
                    run.append(q)
                }
                if run.count > best.count { best = run }
            }
            if best.count >= 4 { stroke = (best[best.count / 5], best[best.count * 4 / 5]) }
            let box = hull.isEmpty ? "none" : "x \(Int(hull.map(\.x).min()!))…\(Int(hull.map(\.x).max()!)) y \(Int(hull.map(\.y).min()!))…\(Int(hull.map(\.y).max()!))"
            log("t12-texture: cube \(cube) hull \(hull.count) points \(box), longest row \(best.count), stroke \(stroke.map { "\($0.0) → \($0.1)" } ?? "none")")
            if let (a, z) = stroke { await SyntheticTouch(canvas).drag(0, from: a, to: z, steps: 16) }
            // the panel reads the state again on the project change the stroke makes
            let selfRefresh = await wait(4) { JSON.bool(tool.s, "painted") && JSON.bool(layer(), "painted") }
            if !selfRefresh { await tool.load(app, "texdisp.state") }
            var how = "stroke"
            if !(JSON.bool(tool.s, "painted") && JSON.bool(layer(), "painted")), let (a, z) = stroke {
                // a finger tap there instead (one dab of the brush: InputRouter.tap → paint_tap)
                how = "tap"
                await SyntheticTouch(canvas).tap(at: CGPoint(x: (a.x + z.x) / 2, y: (a.y + z.y) / 2))
                if !(await wait(3) { JSON.bool(tool.s, "painted") }) { await tool.load(app, "texdisp.state") }
            }
            let painted = JSON.bool(tool.s, "painted") && JSON.bool(layer(), "painted")
            log("t12-texture: painted \(painted) by \(how), panel refreshed itself \(selfRefresh)")
            await settle(1200)
            await screen("t12-texture")
            // Bake: the displaced mesh replaces the cube's
            let bakeTap = painted ? await tap("texture-bake") : false
            let baked = bakeTap ? await wait(180) { facets() > f0 && !JSON.bool(tool.s, "busy") } : false
            let f1 = facets()
            await settle(600)
            await screen("t12-texture-baked")
            _ = await app.run("project.undo")
            let undone = await wait(10) { facets() == f0 }
            let fUndo = facets()
            let paintBack = await wait(4) { JSON.bool(tool.s, "painted") }
            let closeTap = await tap("texture-close")
            let closed = await wait(4) { vc.win.gizmo == nil }
            app.select(object: cube); _ = await wait(3) { app.selection == [cube] }
            _ = await app.run(Cmd.selectionDelete)
            let removed = await wait(5) { !app.objects.contains { $0.id == cube } }
            check("t12-texture", added && cube >= 0 && tapped && open && loaded && lib.count >= 44 && panel && pickTap && pickerShown &&
                    thumbsDrawn && libTap && picked && pickerClosed && deep && stroke != nil && painted && bakeTap && baked && undone &&
                    closeTap && closed && removed,
                  "cube added \(added) (obj \(cube), \(f0) facets); toolbar \(tapped), open \(open), loaded \(loaded), library \(lib.count), " +
                  "layer \(slot) \"\(name0)\", panel \(panel); picker \(pickHit) \(pickTap)/\(pickerShown), thumbnails \(TextureThumbs.shared.count - thumbs0) " +
                  "\(thumbsDrawn); picked #\(target) \(libHit) → \"\(name1)\" \(picked), picker closed \(pickerClosed); depth 0.8 \(deep); " +
                  "stroke \(stroke.map { "\(Int($0.0.x)),\(Int($0.0.y))→\(Int($0.1.x)),\(Int($0.1.y))" } ?? "none") over \(hull.count) points: " +
                  "painted \(painted) by \(how) (panel refreshed itself \(selfRefresh)); bake \(bakeTap) → \(f1) facets \(baked); undo → \(fUndo) " +
                  "\(undone), paint back \(paintBack); close \(closeTap)/\(closed); cube deleted \(removed)")
        }
        vc.win.gizmo = nil
    }
}

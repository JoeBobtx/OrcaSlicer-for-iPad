import UIKit

/// FLOW_ONLY=t12b (feature list T12): what the tools' first version left out. Measure's "Edit to scale" (the pencil in
/// the distance label) and the brim ears' radius with ⌘ / Ctrl + wheel.
extension ScriptedFlow {
    static let t12bSteps = ["t12-measure-scale", "t12-brim-wheel"]

    static func partCT12b(_ vc: MainViewController) async {
        let app = vc.app
        guard !app.engine.isMock, let benchy = app.objects.last?.id else {
            for s in t12bSteps where want(s) { check(s, app.engine.isMock, app.engine.isMock ? "mock engine: the core runs the tools" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas, vp = canvas.viewport!, touch = SyntheticTouch(canvas)
        func settle(_ ms: Int = 500) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func allViews(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(allViews) }
        func onBenchy(_ q: CGPoint) -> Bool {
            let pick = vp.pickAt(x: q.x, y: q.y)
            return JSON.string(pick, "kind") == "object" && JSON.int(pick, "obj") == benchy &&
                canvas.window?.hitTest(canvas.convert(q, to: nil), with: nil) === canvas
        }
        func size() -> [Double] { app.objects.first { $0.id == benchy }?.size ?? [] }
        func open(_ tool: String, _ name: String) async -> Bool {
            vc.win.gizmo = nil
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            if vc.topPresenter is UIAlertController { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
            _ = vc.canvasController.tapTool(tool)
            let shown = await wait(4) { vc.win.gizmo == name }
            canvas.zoom(to: "selection"); await settle(800)
            return shown
        }

        if want("t12-measure-scale") {
            // Two points of Benchy picked by finger; a tap on the pencil asks for the distance (the label's value, OK only for
            // a number above 0); twice the distance, typed with a decimal comma, doubles the object; one undo brings it back.
            let tool = ToolState.measure
            func shown() -> Double {   // the distance label's value
                JSON.array(vp.overlay(), "measure").first { JSON.bool($0, "editable") }.map { JSON.double($0, "value") } ?? 0
            }
            let opened = await open("measure", "Measure")
            _ = await wait(10) { JSON.bool(tool.s, "active") }
            MeasurePanelView.command(app, ["what": "point_selection", "on": true])
            var pointOn = await wait(2) { JSON.bool(tool.s, "point_selection") }
            if !pointOn { _ = FlowTargets.shared.activate("measure-point-selection"); pointOn = await wait(3) { JSON.bool(tool.s, "point_selection") } }
            var pts: [CGPoint] = []
            let b = canvas.bounds
            for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 12) {
                for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 12) where onBenchy(CGPoint(x: x, y: y)) { pts.append(CGPoint(x: x, y: y)) }
            }
            pts.sort { $0.x < $1.x }
            if !pts.isEmpty { await touch.tap(at: pts[pts.count / 5]) }
            _ = await wait(4) { JSON.bool(tool.s, "has1") }
            let noPencil = canvas.measureEditButton == nil   // one feature: no distance yet
            if !pts.isEmpty { await touch.tap(at: pts[pts.count * 4 / 5]) }
            _ = await wait(4) { JSON.bool(tool.s, "has2") }
            await settle()
            let pencil = await wait(4) { canvas.measureEditButton != nil }
            let old = shown(), s0 = size()
            await screen("t12-measure-pencil")
            var asked = false, prefilled = "", offAtZero = false, onAtNumber = false
            if let e = canvas.measureEditButton {
                await touch.tap(at: e.superview!.convert(CGPoint(x: e.frame.maxX - 12, y: e.frame.midY + 16), to: canvas))   // below the label, in the 44 pt area
                asked = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "measureScale" }
            }
            if asked, let a = vc.topPresenter as? UIAlertController, let f = a.textFields?.first {
                prefilled = f.text ?? ""
                let go = a.actions.first { $0.title == "Scale all" }
                f.text = "0"; f.sendActions(for: .editingChanged)
                offAtZero = go?.isEnabled == false
                f.text = String(format: "%.3f", old * 2).replacingOccurrences(of: ".", with: ","); f.sendActions(for: .editingChanged)
                onAtNumber = go?.isEnabled == true
                await settle(300)
                await screen("t12-measure-ask")
                if let l = allViews(a.view).compactMap({ $0 as? UILabel }).first(where: { $0.text == "Scale all" }) {
                    await SyntheticTouch(l).tap(at: CGPoint(x: l.bounds.midX, y: l.bounds.midY))
                }
            }
            let grown = await wait(5) { zip(size(), s0).allSatisfy { abs($0 / $1 - 2) < 0.01 } && size().count == 3 }
            let s1 = size()
            await settle()
            let label = await wait(3) { abs(shown() - 2 * old) < 0.01 * old }
            let now = shown()
            await screen("t12-measure-scaled")
            _ = await app.run("project.undo")
            let back = await wait(5) { zip(size(), s0).allSatisfy { abs($0 - $1) < 0.01 } && size().count == 3 }
            vc.win.gizmo = nil
            let gone = await wait(3) { canvas.measureEditButton == nil }
            check("t12-measure-scale", opened && pointOn && noPencil && pencil && old > 0 && asked && prefilled == String(format: "%.3f", old) && offAtZero &&
                    onAtNumber && grown && label && back && gone,
                  "open \(opened), select point \(pointOn), no pencil at one point \(noPencil), pencil \(pencil), distance \(old); asked \(asked) with \"\(prefilled)\", " +
                  "off at 0 \(offAtZero), on at a number \(onAtNumber); size \(s0) → \(s1) \(grown), label \(now) \(label); undo \(back); pencil gone \(gone)")
        }

        if want("t12-brim-wheel") {
            // ⌘ / Ctrl + wheel over a selected ear: 0.1 mm a notch, the view does not zoom, one undo step for the whole turn
            // of the wheel; without the key the wheel zooms and the radius stays.
            let tool = ToolState.brimEars
            func count() -> Int { JSON.int(tool.s, "count", -1) }
            func radius() -> Double { JSON.double(tool.s, "radius") }
            func width(_ y: CGFloat) -> Int { stride(from: canvas.bounds.minX, to: canvas.bounds.maxX, by: 4).filter { JSON.string(vp.pickAt(x: $0, y: y), "kind") == "object" }.count }
            let opened = await open("brimears", "Brim ears")
            _ = await wait(4) { JSON.bool(tool.s, "active") && count() >= 0 }
            let r0 = radius(), c0 = count()
            tool.set(app, "brim_ears.set", ["radius": 12.0, "final": true])
            _ = await wait(3) { abs(radius() - 12) < 0.01 }
            let b = canvas.bounds
            var q: CGPoint?
            for y in stride(from: b.maxY - 20, to: b.minY + 20, by: -6) {
                let row = stride(from: b.minX + 20, to: b.maxX - 20, by: 6).map { CGPoint(x: $0, y: y) }.filter(onBenchy)
                guard !row.isEmpty else { continue }
                let mid = row[row.count / 2], up = CGPoint(x: mid.x, y: mid.y - 8)
                q = onBenchy(up) ? up : mid
                break
            }
            guard let q else { check("t12-brim-wheel", false, "Benchy not found by pick"); return }
            await touch.tap(at: q)
            let added = await wait(3) { count() == c0 + 1 }
            await settle(400)
            await touch.tap(at: q)
            let selected = await wait(3) { JSON.bool(tool.s, "any_selected") }
            let wy = q.y - 30, w0 = width(wy)
            canvas.router.setControl(true)
            for _ in 0..<10 { canvas.router.scroll(by: CGPoint(x: 0, y: 5), at: q, alt: false); try? await Task.sleep(for: .milliseconds(20)) }
            canvas.router.setControl(false)
            let stepped = await wait(3) { abs(radius() - 12.5) < 0.01 }
            let r1 = radius()
            await settle(900)   // the end of the change: its undo step
            let w1 = width(wy)
            await screen("t12-brim-wheel")
            canvas.router.scroll(by: CGPoint(x: 0, y: 30), at: q, alt: false, control: false); await settle()
            let w2 = width(wy), r2 = radius()
            canvas.router.scroll(by: CGPoint(x: 0, y: -30), at: q, alt: false); await settle()
            _ = await app.run("project.undo")
            _ = await wait(4) { !JSON.bool(tool.s, "any_selected") }
            let kept = count() == c0 + 1
            await touch.tap(at: q)
            let undone = await wait(3) { JSON.bool(tool.s, "any_selected") && abs(radius() - 12) < 0.01 }
            let r3 = radius()
            canvas.router.scroll(by: CGPoint(x: 0, y: -3000), at: q, alt: false, control: true)   // not below 0.1 mm
            let least = await wait(3) { abs(radius() - 0.1) < 0.001 }
            _ = await app.run("brim_ears.action", ["what": "remove_all"])
            tool.set(app, "brim_ears.set", ["radius": r0, "final": true])
            _ = await wait(3) { abs(radius() - r0) < 0.01 }
            vc.win.gizmo = nil; await settle()
            check("t12-brim-wheel", opened && added && selected && stepped && w0 > 5 && abs(w1 - w0) <= 1 && w2 > w1 + 2 && abs(r2 - r1) < 0.001 && kept && undone && least,
                  "open \(opened), ear added \(added), selected \(selected); five notches with Ctrl: 12 → \(r1) \(stepped), Benchy's width \(w0) → \(w1); " +
                  "without: width \(w2), radius \(r2); one undo: ear kept \(kept), radius \(r3) \(undone); lowest \(least)")
        }
    }
}

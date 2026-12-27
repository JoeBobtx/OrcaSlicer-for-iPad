import SwiftUI
import UIKit

/// T68: the drawn parts of the Mixed Filament sheet, by touch: the ratio triangle, the gradient curve editor and the
/// recommendations, and what the core kept of them. FLOW_ONLY=t68.
extension ScriptedFlow {
    static let t68Steps = ["t68-triangle", "t68-curve", "t68-recommend"]

    @MainActor private static func t68Find<T: UIView>(_ v: UIView, _ t: T.Type) -> T? {
        if let m = v as? T { return m }
        for s in v.subviews { if let m = t68Find(s, t) { return m } }
        return nil
    }
    /// The form's list, scrolled until `found` gives a view that lies whole on screen.
    @MainActor private static func t68Shown<T: UIView>(_ vc: MainViewController, _ t: T.Type) async -> T? {
        guard let list = t68Find(vc.topPresenter.view, UICollectionView.self) else { return nil }
        func whole(_ v: T) -> Bool {
            let r = v.convert(v.bounds, to: list), b = list.bounds.inset(by: list.adjustedContentInset)
            return v.window != nil && r.minY >= b.minY - 1 && r.maxY <= b.maxY + 1
        }
        for i in 0..<40 {
            if let v = t68Find(list, t), whole(v) { try? await Task.sleep(for: .milliseconds(400)); return v }
            let top = -list.adjustedContentInset.top, end = max(top, list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)
            list.setContentOffset(CGPoint(x: 0, y: i == 0 ? top : min(list.contentOffset.y + 60, end)), animated: false)
            try? await Task.sleep(for: .milliseconds(60))
        }
        return nil
    }

    static func partCT68(_ vc: MainViewController) async {
        let app = vc.app
        guard t68Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock else {
            for s in t68Steps where want(s) { check(s, true, "mock engine: no mixed filaments") }
            return
        }
        func physical() -> Int { app.filaments.filter { !$0.mixed }.count }
        func mixed() -> [FilamentArea.Mixed] { app.filamentArea.mixed }
        func settle(_ ms: Int = 250) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func percents() -> [Int] { mixed().first?.ratios.map { Int(($0 * 100).rounded()) } ?? [] }
        func sheet(_ target: String) async -> MixedFilamentModel? {
            let how = await t38Touch(vc, target)
            guard how == "shown" else { log("t68: \(target) \(how)"); return nil }
            _ = await wait(8) {
                MainViewController.shownMixed != nil && vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" && !vc.topPresenter.isBeingPresented
            }
            await settle(500)
            return MainViewController.shownMixed
        }
        func close(_ button: String) async {
            vc.answerShownQuestion(button)
            _ = await wait(8) { vc.topPresenter === vc && app.questions.isEmpty }
            await settle(600)
        }

        holdQuestions = true
        defer { holdQuestions = false }
        let added = max(0, 3 - physical())
        for _ in 0..<added { _ = await app.run(Cmd.filamentCount, ["delta": 1]); await app.refreshPresets() }
        if !mixed().isEmpty {
            Task { _ = await app.run(Cmd.mixedRemoveAll) }
            if await wait(6, { vc.shownQuestionKind == "message" }) { vc.answerShownQuestion("Yes") }
        }
        let ready = await wait(8) { physical() >= 3 && app.filamentArea.addShown }
        // Three colours that can be told apart.
        for (i, c) in ["#E03030", "#30B050", "#3060E0"].enumerated() { _ = await app.run("presets.filament_color", ["slot": i, "color": c]) }
        await app.refreshPresets()

        // The triangle: a tap, a drag past the edge, a press outside, a typed percentage; then the core's slot.
        var bad: [String] = ready ? [] : ["fixture: \(physical()) filaments"]
        if let m = await sheet("mixed-add-button") {
            m.addMaterial()
            await settle()
            if m.components != [1, 2, 3] || m.ratios.reduce(0, +) != 100 { bad.append("three materials \(m.components) \(m.ratios)") }
            if let pad = await t68Shown(vc, MixTrianglePad.self) {
                if (m.pure("mixed.triangle", ["colors": m.components.map(m.color), "width": 40, "height": 34]) as? [String: Any])?["pixels"] == nil { bad.append("no colours in the triangle") }
                let list = t68Find(vc.topPresenter.view, UICollectionView.self), y0 = list?.contentOffset.y ?? 0
                let t = SyntheticTouch(pad)
                await t.tap(at: pad.point([0.5, 0.25, 0.25])); await settle()
                if zip(m.ratios, [50, 25, 25]).contains(where: { abs($0 - $1) > 1 }) { bad.append("tap at 50/25/25 gave \(m.ratios)") }
                let top = pad.vertices[0]
                await t.drag(0, from: pad.point([0.5, 0.25, 0.25]), to: CGPoint(x: top.x, y: top.y - 40)); await settle()
                if m.ratios != [80, 10, 10] { bad.append("drag past the top gave \(m.ratios)") }
                await t.tap(at: CGPoint(x: 4, y: 4)); await settle()
                if m.ratios != [80, 10, 10] { bad.append("a tap outside changed it to \(m.ratios)") }
                await t.drag(0, from: pad.point([0.8, 0.1, 0.1]), to: pad.point([0.2, 0.5, 0.3])); await settle()
                if zip(m.ratios, [20, 50, 30]).contains(where: { abs($0 - $1) > 1 }) { bad.append("drag to 20/50/30 gave \(m.ratios)") }
                if abs((list?.contentOffset.y ?? 0) - y0) > 1 { bad.append("the form scrolled \(Int((list?.contentOffset.y ?? 0) - y0)) under the triangle") }
                await both(vc, "t68-triangle")
                _ = FlowTargets.shared.activate("mixed-percent-1")
                let typing = await wait(4) { vc.topPresenter is UIAlertController }
                if !typing { bad.append("no field for a typed percentage") } else { await screen("t68-percent"); vc.dismissAlertForTest(); _ = await wait(4) { !(vc.topPresenter is UIAlertController) } }
            } else { bad.append("no triangle on screen") }
            let kept = m.ratios
            await close("OK")
            if !(await wait(8) { mixed().first?.components == [1, 2, 3] && percents() == kept }) { bad.append("the core has \(mixed().first?.components ?? []) \(percents()), the sheet \(kept)") }
        } else { bad.append("no sheet") }
        if want("t68-triangle") { check("t68-triangle", bad.isEmpty, bad.isEmpty ? "tap, drag past the edge, outside press, percentage field; core \(percents())" : bad.joined(separator: "; ")) }

        // The curve: a new point, the other line, an end point, a held point; then the core's curve in a new sheet.
        bad = []
        var stored: [CurvePoint] = []
        if let m = await sheet("mixed-row-0") {
            m.removeMaterial(); m.setGradient(true)
            await settle(500)
            let plain = m.previewColors
            if let pad = await t68Shown(vc, GradientCurvePad.self) {
                let list = t68Find(vc.topPresenter.view, UICollectionView.self), y0 = list?.contentOffset.y ?? 0
                let t = SyntheticTouch(pad)
                func near(_ a: Double, _ b: Double) -> Bool { abs(a - b) < 0.03 }
                await t.drag(0, from: pad.position(x: 0.3, share: 0.66, line: 0), to: pad.position(x: 0.35, share: 0.85, line: 0)); await settle()
                if m.curvePoints.count != 3 || !near(m.curvePoints[1].x, 0.35) || !near(m.curvePoints[1].y, 0.85) { bad.append("a new point: \(m.curvePoints.map(\.json))") }
                if m.previewColors.count < 16 || m.previewColors == plain { bad.append("the preview kept its \(m.previewColors.count) colours") }
                let before = m.points
                await t.tap(at: CGPoint(x: pad.plot.midX, y: pad.plot.minY + 6)); await settle()
                if m.points != before || m.selectedCurve != 0 { bad.append("a tap on the empty plot changed the curve") }
                let ys = m.curveSamples(100).y
                await t.tap(at: pad.position(x: 0.8, share: ys[80], line: 1)); await settle()
                if m.selectedCurve != 1 || m.points != before { bad.append("a tap on the other line: line \(m.selectedCurve), \(m.points.count) points") }
                await t.drag(0, from: pad.position(x: 0, share: 0.9, line: 1), to: pad.position(x: 0.4, share: 0.7, line: 1)); await settle()
                if m.curvePoints[0].x != 0 || !near(m.curvePoints[0].y, 0.7) { bad.append("the first point went to \(m.curvePoints[0].json)") }
                await both(vc, "t68-curve")
                let p = m.curvePoints[1], n = m.curvePoints.count
                t.down(0, at: pad.position(x: p.x, share: p.y, line: 1)); _ = await wait(2) { m.curvePoints.count == n - 1 }
                let held = m.curvePoints.count
                t.up(0); await settle()
                if held != n - 1 { bad.append("holding a point left \(held) of \(n)") }
                t.down(0, at: pad.position(x: 1, share: 0.1, line: 1)); await settle(700); t.up(0); await settle()
                if m.curvePoints.count != held { bad.append("holding an end point deleted it") }
                let y2 = m.curveSamples(100).y[60]
                await t.drag(0, from: pad.position(x: 0.6, share: y2, line: 1), to: pad.position(x: 0.6, share: 0.25, line: 1)); await settle()
                if m.curvePoints.count != 3 || !near(m.curvePoints[1].y, 0.25) { bad.append("a point on the second line: \(m.curvePoints.map(\.json))") }
                if abs((list?.contentOffset.y ?? 0) - y0) > 1 { bad.append("the form scrolled under the curve") }
            } else { bad.append("no curve editor on screen") }
            stored = m.curvePoints
            await close("OK")
            if !(await wait(8) { mixed().first?.components == [1, 2] }) { bad.append("the core has \(mixed().first?.components ?? [])") }
            if let again = await sheet("mixed-row-0") {
                let same = again.points.count == stored.count && zip(again.points, stored).allSatisfy { abs($0.x - $1.x) < 0.002 && abs($0.y - $1.y) < 0.002 }
                if !again.gradient || !same { bad.append("reopened: gradient \(again.gradient), \(again.points.map(\.json)) for \(stored.map(\.json))") }
                await close("Cancel")
            } else { bad.append("the slot did not open again") }
        } else { bad.append("no sheet") }
        if want("t68-curve") { check("t68-curve", bad.isEmpty, bad.isEmpty ? "new point, other line, end point, held point; the core kept \(stored.count) points" : bad.joined(separator: "; ")) }

        // The recommendations: a pair, then a triple.
        bad = []
        if let m = await sheet("mixed-row-0") {
            m.setGradient(false)
            await settle()
            if let list = t68Find(vc.topPresenter.view, UICollectionView.self) {
                for _ in 0..<4 {
                    list.setContentOffset(CGPoint(x: 0, y: max(-list.adjustedContentInset.top, list.contentSize.height + list.adjustedContentInset.bottom - list.bounds.height)), animated: false)
                    await settle(150)
                }
            }
            let pairs = m.recommendations
            let n = physical()
            if pairs.isEmpty || pairs.contains(where: { $0.ratios != [50, 50] || !$0.color.hasPrefix("#") }) { bad.append("\(pairs.count) pairs for \(n) filaments") }
            if let p = pairs.last {
                let how = await t38Touch(vc, "mixed-recommend-\(p.id)"); await settle()
                if how != "shown" || m.components != p.components || m.ratios != [50, 50] { bad.append("pair \(how) \(m.components) \(m.ratios) for \(p.components)") }
            }
            m.addMaterial(); await settle(400)
            let triples = m.recommendations
            if triples.isEmpty || triples.count % 3 != 0 && triples.count != 100 { bad.append("\(triples.count) triples") }
            await both(vc, "t68-recommend")
            if triples.count > 1 {
                let p = triples[1], how = await t38Touch(vc, "mixed-recommend-1"); await settle()
                if how != "shown" || m.components != p.components || m.ratios != [25, 25, 50] { bad.append("triple \(how) \(m.components) \(m.ratios) for \(p.components)") }
            }
            let c = m.components
            await close("OK")
            if !(await wait(8) { mixed().first?.components == c && percents() == [25, 25, 50] }) { bad.append("the core has \(mixed().first?.components ?? []) \(percents()) for \(c)") }
            if want("t68-recommend") { check("t68-recommend", bad.isEmpty, bad.isEmpty ? "\(pairs.count) pairs, \(triples.count) triples; core \(c) 25/25/50" : bad.joined(separator: "; ")) }
        } else if want("t68-recommend") { check("t68-recommend", false, "no sheet") }

        Task { _ = await app.run(Cmd.mixedRemoveAll) }
        if await wait(6, { vc.shownQuestionKind == "message" }) { vc.answerShownQuestion("Yes") }
        _ = await wait(6) { mixed().isEmpty }
        for _ in 0..<added { _ = await app.run(Cmd.filamentCount, ["delta": -1]); await app.refreshPresets() }
    }
}

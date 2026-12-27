import UIKit

/// T77: a tool's panel at the bottom of the canvas in portrait and in a narrow window, and its fold, and the model kept clear of it. FLOW_ONLY=t77.
extension ScriptedFlow {
    static let t77Steps = ["t77-wide", "t77-portrait", "t77-notices", "t77-clear", "t77-fold", "t77-narrow", "t77-back"]

    static func partCT77(_ vc: MainViewController) async {
        let app = vc.app, canvas = vc.canvas, win = vc.win, density = DensityModel.shared, was = density.mode
        guard t77Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock, let ctl = vc.canvasController, let dock = ctl.panelDock, let window = vc.parent as? TestFrameController else {
            for s in t77Steps where want(s) { check(s, app.engine.isMock, "mock engine, or no panel dock or test frame") }
            return
        }
        func settle(_ ms: Int = 600) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        _ = await wait(6) { vc.presentedViewController == nil }
        density.mode = .touch
        let cube = NSTemporaryDirectory() + "t77-cube.stl"
        try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
        _ = await app.run(Cmd.projectLoad, ["paths": [cube], "new_project": true])
        _ = await wait(10) { !app.objects.isEmpty }
        guard let first = app.objects.first else { check("t77-wide", false, "no object"); return }
        let tools = CanvasTool.all.filter(\.built).compactMap(\.gizmo)
        var area: CGRect { ctl.view.safeAreaLayoutGuide.layoutFrame }
        var panel: CGRect { dock.panel.frame }
        func text(_ r: CGRect) -> String { "\(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))×\(Int(r.height))" }
        // the SVG tool opens with a file (without one it asks for it and shows no panel)
        let svg = NSTemporaryDirectory() + "t77-square.svg"
        try? "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"10mm\" height=\"10mm\" viewBox=\"0 0 10 10\"><path fill=\"#000000\" d=\"M0 0 H10 V10 H0 Z\"/></svg>"
            .write(toFile: svg, atomically: true, encoding: .utf8)
        func open(_ g: String) async {
            win.gizmo = nil; await settle(200)
            app.select(object: first.id)
            vc.openGizmo(g, g == SvgPanelView.gizmo ? ["path": svg] : [:])
            await settle(g == SvgPanelView.gizmo ? 1500 : 600)
        }
        /// The heights of the canvas (its own points) with the model under them.
        func model() -> ClosedRange<CGFloat>? {
            var ys: [CGFloat] = []
            for y in stride(from: CGFloat(2), to: canvas.bounds.height, by: 6) {
                for x in stride(from: CGFloat(2), to: canvas.bounds.width, by: 6) where (canvas.viewport.pickAt(x: x, y: y)["kind"] as? String) == "object" { ys.append(y); break }
            }
            return ys.isEmpty ? nil : ys[0]...ys[ys.count - 1]
        }
        func clear() -> (ok: Bool, text: String) {
            guard let m = model() else { return (false, "no model in sight") }
            let edge = ctl.view.convert(CGPoint(x: 0, y: panel.minY), to: canvas).y
            return (m.upperBound <= edge, "model \(Int(m.lowerBound))–\(Int(m.upperBound)), panel from \(Int(edge))")
        }
        /// The tools whose panel is not at the bottom, inside the canvas and at most 60 % of it high.
        func low(_ shots: [String: String]) async -> (bad: [String], tallest: Int) {
            var bad: [String] = [], tallest: CGFloat = 0
            for g in tools {
                await open(g)
                let p = panel, a = area
                tallest = max(tallest, p.height)
                if p.height < 60 || p.height > a.height * 0.6 + 1 || abs(p.maxY - (a.maxY - 62)) > 1 || p.minX < a.minX || p.maxX > a.maxX + 1
                    || (a.width >= 640 && p.minX < 149) { bad.append("\(g) \(text(p))") }
                if let s = shots[g] { await screen(s) }
            }
            return (bad, Int(tallest))
        }

        await open("Move")
        check("t77-wide", dock.isLow == false && abs(panel.minY - area.minY - 10) < 1 && abs(panel.minX - area.minX - 12) < 1,
              "landscape: panel \(text(panel)) in the canvas \(text(area))")

        let turned = await rotate(vc, .portrait)
        let up = await low(["Move": "t77-move", "Support painting": "t77-paint", TextPanelView.gizmo: "t77-text", "Cut": "t77-cut"])
        check("t77-portrait", turned && dock.isLow == true && up.bad.isEmpty,
              "\(tools.count) tools, the tallest \(up.tallest) of \(Int(area.height)) pt\(up.bad.isEmpty ? "" : "; wrong: " + up.bad.joined(separator: "; "))")

        await open("Move")
        let above = dock.notices.frame.maxY <= panel.minY - 7
        win.gizmo = nil; await settle()
        let down = abs(dock.notices.frame.maxY - (area.maxY - 14)) < 1
        check("t77-notices", above && down, "above the open panel: \(above); at the bottom without one: \(down)")

        canvas.setView("iso"); canvas.zoom(to: "plate"); win.gizmo = nil; await settle(900)
        let free = model()
        await open("Cut"); await settle(1200)
        let cut = clear()
        await screen("t77-clear")
        check("t77-clear", cut.ok, "Cut: \(cut.text); before \(free.map { "\(Int($0.lowerBound))–\(Int($0.upperBound))" } ?? "-")")

        await open("Move")
        let full = panel.height
        let hit = FlowTargets.shared.activate("gizmo-fold"); await settle()
        let shut = panel
        await screen("t77-folded")
        await open("Rotate")
        check("t77-fold", hit && shut.height < 50 && abs(shut.maxY - (area.maxY - 62)) < 1 && panel.height > 100,
              "\(Int(full)) pt open, \(Int(shut.height)) pt folded, \(Int(panel.height)) pt with the next tool")

        window.setSize(width: 600, height: 620); await settle(900)
        let small = await low(["Cut": "t77-narrow-cut", "Move": "t77-narrow-move"])
        await open("Cut"); await settle(1200)
        let seen = clear(), quiet = dock.notices.isHidden
        await screen("t77-narrow-clear")
        win.gizmo = nil; await settle()
        check("t77-narrow", dock.isLow == true && small.bad.isEmpty && seen.ok && quiet && !dock.notices.isHidden,
              "600×620: \(seen.text), notices wait \(quiet), then \(!dock.notices.isHidden); the tallest \(small.tallest) of \(Int(area.height)) pt\(small.bad.isEmpty ? "" : "; wrong: " + small.bad.joined(separator: "; "))")

        window.setSize(width: nil, height: nil)
        let back = await rotate(vc, .landscape)
        await open("Move")
        check("t77-back", back && dock.isLow == false && abs(panel.minY - area.minY - 10) < 1, "landscape again: panel \(text(panel))")
        win.gizmo = nil
        density.mode = was
    }
}

import UIKit

/// T83: Section view answers real taps and long presses in Prepare and in Preview, and can always be turned off. FLOW_ONLY=t83.
extension ScriptedFlow {
    static let t83Steps = ["t83-prepare", "t83-preview"]

    static func partCT83(_ vc: MainViewController) async {
        let app = vc.app
        guard t83Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock, let window = vc.view.window, let cc = vc.canvasController else {
            for s in t83Steps where want(s) { check(s, app.engine.isMock, "mock engine, or no window") }
            return
        }
        _ = await wait(6) { vc.presentedViewController == nil }
        let cube = NSTemporaryDirectory() + "t83-cube.stl"
        try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
        _ = await app.run(Cmd.projectLoad, ["paths": [cube], "new_project": true])
        _ = await wait(10) { !app.objects.isEmpty }
        vc.win.tab = .prepare

        func settle(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }
        /// The Section view button's own view, on screen.
        func button() -> UIView? {
            visibleBarItem("canvasSection", title: "Section view", inside: cc.navigationController?.view ?? cc.view)?.value(forKey: "view") as? UIView
        }
        func centre(_ v: UIView) -> CGPoint { v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: window) }
        func menuShown() -> Bool {
            var found = false
            func walk(_ v: UIView) { if "\(type(of: v))".contains("ContextMenu") { found = true }; v.subviews.forEach(walk) }
            for s in UIApplication.shared.connectedScenes { (s as? UIWindowScene)?.windows.forEach(walk) }
            return found
        }
        let finger = SyntheticTouch(vc.view)
        func at(_ p: CGPoint) -> CGPoint { vc.view.convert(p, from: window) }
        func tap(_ p: CGPoint) async { await finger.tap(at: at(p)); await settle(700) }
        func hold(_ p: CGPoint) async -> Bool { finger.down(0, at: at(p)); await settle(900); let m = menuShown(); finger.up(0); await settle(300); return m }

        /// A control of the panel or the card: on screen, at least 34 pt, and a touch at its centre lands in the overlay (SwiftUI
        /// ignores synthetic touches); then its own action.
        func press(_ id: String) async -> Bool {
            var r: CGRect?
            _ = await wait(3) { r = FlowTargets.shared.frame(id, in: window); return r != nil }
            guard let r, min(r.width, r.height) >= 34, FlowTargets.shared.isUncovered(id, at: CGPoint(x: r.midX, y: r.midY), in: window)
            else { NSLog("t83 %@ missing or covered: %@", id, "\(r ?? .null)"); return false }
            let done = FlowTargets.shared.activate(id)
            await settle(700)
            return done
        }

        func probe(_ step: String) async {
            _ = await wait(4) { button() != nil }
            guard let b = button() else { check(step, false, "no button: \(barItemsDescription(inside: cc.navigationController?.view ?? cc.view))"); return }
            let icon = { button().map(centre) ?? centre(b) }
            await screen(step + "-start")
            var ok = true, said: [String] = []
            func expect(_ what: String, _ good: Bool) { ok = ok && good; said.append("\(what) \(good)") }

            await tap(icon())
            expect("tap opens", cc.sectionPanelOpen)
            app.setSectionRatio(0.5); await settle(800)
            let seen = FlowTargets.shared.frame("section-panel", in: window) ?? .zero
            expect("panel inside the canvas", cc.view.convert(cc.view.bounds, to: window).contains(seen) && max(seen.width, seen.height) > 200)
            await screen(step + "-panel")
            // The icon answers while the panel is open: once nobody could leave the section view in Preview.
            expect("hold with the panel open shows the menu", await hold(icon()))
            await screen(step + "-menu")
            await tap(CGPoint(x: window.bounds.midX, y: window.bounds.midY))   // puts the menu away
            _ = await wait(3) { !menuShown() }
            if !cc.sectionPanelOpen { await tap(icon()) }
            await tap(icon())
            expect("tap closes", !cc.sectionPanelOpen)
            await screen(step + "-card")
            // The card that stays while the view is cut
            expect("card opens the panel", await press("section-card-open") && cc.sectionPanelOpen)
            expect("close button", await press("section-close") && !cc.sectionPanelOpen && app.sectionActive)
            expect("card turns it off", await press("section-card-off") && !app.sectionActive)
            // The panel's own Turn off, then Esc's command
            await tap(icon()); app.setSectionRatio(0.3); await settle(400)
            expect("panel turns it off", await press("section-reset") && !app.sectionActive && cc.sectionPanelOpen)
            vc.perform(.deselectAll); await settle(200)
            expect("Esc closes", !cc.sectionPanelOpen)
            let state = (try? await app.engine.call(Cmd.sectionState)).map { JSON.double($0, "ratio") } ?? -1
            expect("off in the core", state == 0)
            // The menu's own toggle, both ways
            app.toggleSection(); let on = await wait(3) { app.sectionActive }
            app.toggleSection(); let off = await wait(3) { !app.sectionActive }
            expect("menu toggles", on && off)
            check(step, ok, said.joined(separator: ", ") + " \(finger.problem)")
            app.setSectionRatio(0); vc.win.sectionPanel = false
        }

        if want("t83-prepare") { await probe("t83-prepare") }
        if want("t83-preview") {
            app.slicePlate(); _ = await wait(3) { app.slice.isRunning }; _ = await wait(240) { !app.slice.isRunning }
            vc.win.tab = .preview; await settle(1500)
            await probe("t83-preview")
        }
        vc.win.tab = .prepare
    }
}

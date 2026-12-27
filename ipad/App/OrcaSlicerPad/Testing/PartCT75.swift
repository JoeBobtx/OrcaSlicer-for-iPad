import SwiftUI
import UIKit

/// T75: the Apple Pencil beside the fingers: only the Pencil paints and sketches while a finger moves the view, the
/// palm starts nothing, a double tap goes back to the tool before, a squeeze opens the menu at the tip. FLOW_ONLY=t75.
extension ScriptedFlow {
    static let t75Steps = ["t75-finger", "t75-pencil", "t75-palm", "t75-off", "t75-switch", "t75-squeeze", "t75-sketch", "t75-sketch-switch"]

    static func partCT75(_ vc: MainViewController) async {
        let app = vc.app, canvas = vc.canvas, router = canvas.router!, model = PencilModel.shared, design = vc.app.design
        guard t75Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock else {
            for s in t75Steps where want(s) { check(s, true, "mock engine: no painting or sketching") }
            return
        }
        func settle(_ ms: Int = 700) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func painted() async -> Bool {
            JSON.array(await app.run("project.state"), "objects").contains { JSON.bool($0, "supports_painted") }
        }
        /// A stroke of 80 points, `y` right of and below the middle.
        func strokes(_ pencil: Bool, _ y: CGFloat) async {
            let t = SyntheticTouch(canvas); t.pencil = pencil
            router.forgetDrag()
            let c = CGPoint(x: canvas.bounds.midX + y, y: canvas.bounds.midY + y)
            await t.drag(0, from: CGPoint(x: c.x - 40, y: c.y), to: CGPoint(x: c.x + 40, y: c.y), steps: 12)
            await settle(900)
        }
        _ = await wait(6) { vc.presentedViewController == nil }
        model.forget()
        defer { model.forget() }
        let cube = NSTemporaryDirectory() + "t75cube.stl"
        try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
        _ = await app.run("project.new", ["skip_confirm": true])
        _ = await app.run(Cmd.projectLoad, ["paths": [cube], "new_project": true])
        vc.win.tab = .prepare; vc.win.gizmo = nil
        _ = await wait(5) { !app.objects.isEmpty }
        guard let id = app.objects.first?.id else { return check("t75-finger", false, "no cube") }
        app.select(object: id); _ = await wait(3) { app.selection.contains(id) }
        await settle(); canvas.setView("top"); canvas.zoom(to: "selection"); await settle(900)

        // A Pencil touch is seen as one; with "only" on, a finger on the object turns the view and paints nothing.
        vc.openGizmo("Support painting")
        _ = await wait(4) { PaintModel.shared.kind == "support" && JSON.int(PaintModel.shared.state, "object", -1) >= 0 }
        await settle()
        let before = FlowTargets.shared.frame("pencil-only", in: vc.view) != nil
        model.used(); model.only = true
        await settle()
        let shown = FlowTargets.shared.frame("pencil-only", in: vc.view) != nil
        await strokes(false, 100)
        let fingerKind = router.lastDragKind, fingerPainted = await painted()
        await screen("t75-finger")
        check("t75-finger", !before && shown && fingerKind == "orbit" && !fingerPainted,
              "switch before a Pencil \(before), after \(shown); the finger's drag: \(fingerKind), painted \(fingerPainted)")

        canvas.setView("top"); await settle(900)
        model.forget(); model.only = true
        await strokes(true, 100)
        let pencilKind = router.lastDragKind, pencilPainted = await painted()
        await screen("t75-pencil")
        check("t75-pencil", model.seen && pencilKind == "move" && pencilPainted,
              "Pencil seen \(model.seen); its drag: \(pencilKind), painted \(pencilPainted)")

        // The palm lands while the Pencil draws: the stroke goes on, two "fingers" turn nothing.
        PaintModel.shared.eraseAll(app); await settle()
        router.forgetDrag()
        let mid = CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY), c = CGPoint(x: mid.x + 100, y: mid.y + 100)   // clear of the panel
        let tip = SyntheticTouch(canvas); tip.pencil = true
        tip.down(0, at: CGPoint(x: c.x - 40, y: c.y)); await settle(60)
        for i in 1...4 { tip.move([0: CGPoint(x: c.x - 40 + CGFloat(i) * 6, y: c.y)]); await settle(30) }
        tip.pencil = false
        tip.down(1, at: CGPoint(x: c.x + 60, y: c.y + 60)); await settle(60)
        for i in 5...12 { tip.move([0: CGPoint(x: c.x - 40 + CGFloat(i) * 6, y: c.y), 1: CGPoint(x: c.x + 60 + CGFloat(i), y: c.y + 60)]); await settle(30) }
        let during = router.dragging
        tip.up(1); tip.up(0); await settle(900)
        let palmPainted = await painted()
        check("t75-palm", model.seen && during == "move" && palmPainted, "the drag under the palm: \(during), painted \(palmPainted) \(tip.problem)")

        // Switched off: fingers paint again.
        PaintModel.shared.eraseAll(app); await settle()
        let clean = !(await painted())
        let off = await t38Touch(vc, "pencil-only")
        await strokes(false, 100)
        let offPainted = await painted()
        check("t75-off", clean && off == "shown" && !model.only && offPainted, "erased \(clean), switch \(off), only \(model.only); the finger painted \(offPainted)")

        // The double tap: back to the tool before, "none" counting as one.
        vc.win.gizmo = nil; await settle()
        vc.openGizmo("Rotate"); await settle(); vc.win.gizmo = nil; await settle()
        var seen: [String] = []
        for _ in 0..<2 { router.pencil(.switchPrevious, at: nil); await settle(); seen.append(vc.win.gizmo ?? "none") }
        vc.openGizmo("Move"); await settle(); vc.openGizmo("Scale"); await settle()
        router.pencil(.switchEraser, at: nil); await settle(); seen.append(vc.win.gizmo ?? "none")
        router.pencil(.ignore, at: nil); await settle(300); seen.append(vc.win.gizmo ?? "none")
        vc.win.gizmo = nil; await settle()
        check("t75-switch", seen == ["Rotate", "none", "Move", "Move"], "tools after each double tap: \(seen)")

        // The squeeze: the object's menu at the tip.
        canvas.setView("top"); await settle(900)
        router.pencil(.showContextualPalette, at: c)
        let button = router.pencilMenuButton
        let up = await wait(3) { button?.shown == true }
        await settle(900)
        await screen("t75-squeeze")
        let items = router.pendingMenu?.items?.count ?? 0
        button?.contextMenuInteraction?.dismissMenu()
        let gone = await wait(3) { button?.superview == nil }
        check("t75-squeeze", up && items > 3 && gone, "menu up \(up), core items \(items), button gone after it \(gone)")

        // The Design tab's sketch: the finger turns the view, the Pencil places the points.
        guard want("t75-sketch") || want("t75-sketch-switch") else { return }
        _ = await app.run("prefs.set", ["kind": "checkbox", "key": "enable_cad_feature", "value": true])
        await design.start(); vc.win.tab = .design
        _ = await wait(8) { design.open && !design.verbs.isEmpty }
        await design.cad("sketch.begin", ["base": 0])
        _ = await wait(4) { design.sketching }
        await settle(1200)
        await design.cad("sketch.tool", ["mode": "corner_rect"])
        _ = await wait(3) { design.mode == "corner_rect" }
        model.used(); model.only = true; await settle()
        let button2 = FlowTargets.shared.frame("design-pencil-only", in: vc.view) != nil
        await strokes(false, 0)
        let turn = router.lastDragKind
        let f = SyntheticTouch(canvas)
        await f.tap(at: CGPoint(x: mid.x - 90, y: mid.y + 70)); await settle()
        await f.tap(at: CGPoint(x: mid.x + 90, y: mid.y - 70)); await settle()
        let byFinger = JSON.int(design.sketch, "entities")
        f.pencil = true
        await f.tap(at: CGPoint(x: mid.x - 90, y: mid.y + 70)); await settle()
        await f.tap(at: CGPoint(x: mid.x + 90, y: mid.y - 70))
        let byPencil = await wait(4) { JSON.int(design.sketch, "entities") >= 4 }
        await settle()
        if JSON.bool(JSON.dict(design.sketch, "value"), "open") { _ = await t38Touch(vc, "design-value-cancel"); await settle() }
        await screen("t75-sketch")
        check("t75-sketch", button2 && turn == "orbit" && byFinger == 0 && byPencil,
              "switch \(button2); the finger's drag: \(turn), its taps drew \(byFinger); the Pencil's drew \(JSON.int(design.sketch, "entities"))")

        var modes: [String] = []
        for _ in 0..<2 { router.pencil(.switchPrevious, at: nil); await settle(); modes.append(design.mode) }
        check("t75-sketch-switch", modes == ["select", "corner_rect"], "modes after each double tap: \(modes)")
        await design.cad("sketch.cancel"); await settle()
        _ = await app.run("prefs.set", ["kind": "checkbox", "key": "enable_cad_feature", "value": false])
        await design.start(); vc.win.tab = .prepare
    }
}

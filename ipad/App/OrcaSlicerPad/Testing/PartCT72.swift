import SwiftUI
import UIKit

/// T72: the Design tab (OrcaSlicer 2.5.4's experimental CAD tool): the preference shows the tab, a rectangle is
/// sketched by touch, extruded with the tool card, undone and redone, and sent to the plate. FLOW_ONLY=t72.
extension ScriptedFlow {
    static let t72Steps = ["t72-tab", "t72-eyes", "t72-sketch", "t72-sketch-keys", "t72-draw", "t72-finish", "t72-extrude", "t72-pick", "t72-axis", "t72-keys", "t72-undo", "t72-commit", "t72-off"]

    static func partCT72(_ vc: MainViewController) async {
        let app = vc.app, design = vc.app.design
        guard t72Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock else {
            for s in t72Steps where want(s) { check(s, true, "mock engine: no CAD tool") }
            return
        }
        func settle(_ ms: Int = 700) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func enable(_ on: Bool) async {
            _ = await app.run("prefs.set", ["kind": "checkbox", "key": "enable_cad_feature", "value": on])
            await design.start()
            await settle()
        }
        func note() -> String { design.note + (design.noteIsError ? " (error)" : "") }
        _ = await app.run("project.new", ["skip_confirm": true])
        vc.win.tab = .prepare; vc.win.gizmo = nil

        // Off: no tab. On: the tab is there and opens with its tool bar, its feature list and the three planes.
        await enable(false)
        let hidden = MainViewController.tabTarget("go_to_design", from: .prepare, design: design.enabled) == nil
        await enable(true)
        vc.win.tab = .design
        let opened = await wait(8) { design.open && !design.verbs.isEmpty }
        await settle(1200)
        let bar = FlowTargets.shared.frame("design-sketch", in: vc.view) != nil
        let side = FlowTargets.shared.frame("design-new", in: vc.view) != nil
        await screen("t72-tab")
        check("t72-tab", hidden && design.enabled && opened && bar && side,
              "hidden while off \(hidden), on \(design.enabled), open \(opened), verbs \(design.verbs.count), bar \(bar), list \(side); \(note())")

        // The tree's Origin and Bed rows, each with its eye.
        var eyes: [String] = []
        for what in ["planes", "bed"] {
            let was = design.shows(what), eye = await t38Touch(vc, "design-show-\(what)")
            let turned = await wait(3) { design.shows(what) != was }
            if turned { design.toggleShown(what); _ = await wait(3) { design.shows(what) == was } }
            eyes.append("\(what) \(was ? "on" : "off"), eye \(eye), turns \(turned)")
        }
        check("t72-eyes", eyes.allSatisfy { $0.contains("shown") && $0.contains("turns true") }, eyes.joined(separator: "; "))

        // Sketch asks for a plane; the XY plane starts the sketch, the camera looks straight at it.
        let sketch = await t38Touch(vc, "design-sketch")
        let asked = await wait(4) { design.choosingPlane || design.sketching }
        if design.choosingPlane { await design.cad("sketch.begin", ["base": 0]) }
        let sketching = await wait(4) { design.sketching }
        await settle(1200)
        await screen("t72-sketch")
        check("t72-sketch", sketch == "shown" && asked && sketching, "button \(sketch), plane asked \(asked), sketching \(sketching), mode \(design.mode); \(note())")

        // The keyboard's letters choose the sketch tools; the note asking for a sketch is gone.
        func press(_ code: UIKeyboardHIDUsage, _ chars: String = "", _ mods: UIKeyModifierFlags = []) -> Bool {
            vc.handleCanvasKey(keyCode: code, chars: chars, mods: mods)
        }
        var letters: [String] = []
        for (code, letter, mode) in [(UIKeyboardHIDUsage.keyboardL, "l", "line"), (.keyboardC, "c", "center_circle"), (.keyboardT, "t", "trim")] {
            let taken = press(code, letter), ok = await wait(3) { design.mode == mode }
            if !taken || !ok { letters.append("\(letter): taken \(taken), mode \(design.mode)") }
        }
        check("t72-sketch-keys", letters.isEmpty && !design.note.contains("Press Sketch"), "\(letters.joined(separator: "; ")); \(note())")

        // The rectangle tool (its key), two taps in the 3D view.
        _ = press(.keyboardR, "r")
        let tool = await wait(4) { design.mode == "corner_rect" }
        let c = CGPoint(x: vc.canvas.bounds.midX, y: vc.canvas.bounds.midY)
        let finger = SyntheticTouch(vc.canvas)
        await finger.tap(at: CGPoint(x: c.x - 90, y: c.y + 70)); await settle()
        await finger.tap(at: CGPoint(x: c.x + 90, y: c.y - 70))
        let drawn = await wait(4) { JSON.int(design.sketch, "entities") >= 4 }
        await settle()
        if JSON.bool(JSON.dict(design.sketch, "value"), "open") { _ = await t38Touch(vc, "design-value-cancel"); await settle() }
        await screen("t72-draw")
        check("t72-draw", tool && drawn, "tool \(tool), entities \(JSON.int(design.sketch, "entities")), constraints \(design.constraints.count); \(note())")

        let finish = await t38Touch(vc, "design-finish")
        let kept = await wait(5) { !design.sketching && design.features.count == 1 }
        await settle()
        let row = FlowTargets.shared.frame("design-feature-0", in: vc.view) != nil
        await screen("t72-finish")
        check("t72-finish", finish == "shown" && kept && row, "button \(finish), features \(design.features.map(\.name)), row \(row); \(note())")

        // Extrude: the card opens with a preview, the distance is set, the tick makes the body.
        if let v = design.verbs.first(where: { $0.name == "Extrude" && !$0.sketch }) { design.run(v) }
        let card = await wait(5) { design.toolOn }
        await settle()
        design.set(["distance": 15])
        await settle(1200)
        let field = FlowTargets.shared.frame("design-field-distance", in: vc.view) != nil
        await screen("t72-card")
        let confirm = await t38Touch(vc, "design-card-confirm")
        let body = await wait(6) { !design.toolOn && design.bodies.count == 1 }
        await settle()
        await screen("t72-extrude")
        let bbox = JSON.array(design.scene, "bodies").first?["bbox"]
        check("t72-extrude", card && field && confirm == "shown" && body,
              "card \(card), distance row \(field), confirm \(confirm), bodies \(design.bodies.map(\.name)), box \(bbox.map { "\($0)".components(separatedBy: .whitespacesAndNewlines).joined() } ?? "-"); \(note())")

        // A tap on the body picks it.
        vc.canvas.viewport.setView("iso")
        vc.canvas.viewport.zoom(to: "all")
        vc.canvas.setNeedsRedraw()
        await settle(1200)
        var picked = false
        for _ in 0 ..< 3 where !picked {
            await finger.tap(at: c)
            picked = await wait(2) { design.pickedBody != nil }
        }
        await screen("t72-pick")
        check("t72-pick", picked, "picked \(design.pickedBody.map { "\($0)" } ?? "-"), \(note())")

        // Revolve lists the lines of the sketch as axes; Esc closes the card.
        let revolve = press(.keyboardR, "R", .shift), revolving = await wait(4) { design.toolOn }
        await settle()
        let lines = design.axisLines(of: 0)
        if let l = lines.first { design.set(["revolve_axis_entity": l.0]) }
        await settle(1200)
        let chosen = JSON.int(JSON.dict(design.tool, "fields"), "revolve_axis_entity", -1)
        await screen("t72-axis")
        let closed = press(.keyboardEscape), gone = await wait(4) { !design.toolOn }
        check("t72-axis", revolve && revolving && lines.count == 4 && chosen == lines.first?.0 && closed && gone,
              "key \(revolve), card \(revolving), lines \(lines.map(\.1)), chosen \(chosen), closed \(closed && gone); \(note())")

        // P and A turn the planes and the axes, X the section with PageDown moving it, Backspace removes the chosen feature.
        let planes = design.shows("planes"), axes = design.shows("axes")
        let p = press(.keyboardP, "p"), pOK = await wait(3) { design.shows("planes") != planes }
        let a = press(.keyboardA, "a"), aOK = await wait(3) { design.shows("axes") != axes }
        await settle(); await screen("t72-axes")
        _ = press(.keyboardP, "p"); _ = press(.keyboardA, "a"); await settle()
        let x = press(.keyboardX, "x"), xOK = await wait(3) { JSON.bool(design.section, "on") }
        let z = JSON.double(design.section, "z")
        _ = press(.keyboardPageDown); let zOK = await wait(3) { abs(JSON.double(design.section, "z") - z + 2) < 0.01 }
        _ = press(.keyboardX, "x"); _ = await wait(3) { !JSON.bool(design.section, "on") }
        let home = press(.keyboardHome); await settle()
        design.select(design.features.last)
        let can = vc.isEnabled(.deleteSelected)
        vc.menuCommand(.deleteSelected)
        let removed = await wait(5) { design.features.count == 1 && design.bodies.isEmpty }
        design.undo(); let back = await wait(5) { design.features.count == 2 && design.bodies.count == 1 }
        check("t72-keys", p && pOK && a && aOK && x && xOK && zOK && home && can && removed && back,
              "P \(p && pOK), A \(a && aOK), X \(x && xOK), PageDown \(zOK), Home \(home), Delete \(can && removed), undo \(back); label \(design.bodies.first?.label ?? "-"); \(note())")

        design.undo()
        let undone = await wait(5) { design.bodies.isEmpty && design.features.count == 1 }
        design.undo(redo: true)
        let redone = await wait(5) { design.bodies.count == 1 && design.features.count == 2 }
        check("t72-undo", undone && redone, "undone \(undone), redone \(redone); \(note())")

        // To the plate: the tab changes to Prepare with the body as an object.
        let before = app.objects.count
        design.commit(assembly: false)
        let sent = await wait(8) { app.objects.count == before + 1 && vc.win.tab == .prepare }
        await settle(1200)
        await screen("t72-commit")
        check("t72-commit", sent, "objects \(before) to \(app.objects.count), tab \(vc.win.tab.rawValue); \(note())")

        // Switched off inside the tab: back to Prepare, the tab is gone.
        vc.win.tab = .design; await settle()
        await enable(false)
        let left = await wait(3) { vc.win.tab == .prepare }
        check("t72-off", left && !design.enabled, "tab \(vc.win.tab.rawValue), on \(design.enabled)")
        _ = await app.run("project.new", ["skip_confirm": true])
        await settle()
    }
}

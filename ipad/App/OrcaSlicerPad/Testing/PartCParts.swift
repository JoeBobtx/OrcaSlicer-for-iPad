import UIKit

/// IP.5 (FLOW_ONLY=parts): a part in Object and Part coordinates. The object is turned 90° about Z so its
/// axes differ from the world's; a Cube part is added through the object menu's own action (Add Part ▸
/// Cube); the part chosen in the list opens Move in Object and Scale in Part, read from the panel's own
/// state (app.gizmoCoords); a position typed in Object X moves the part along the object's X, which is
/// world Y after the turn. Everything is undone at the end.
extension ScriptedFlow {
    static func partCParts(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock else { check("part-coords", true, "mock engine: checked on the real core only"); return }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        guard let o = app.objects.first else { check("part-coords", false, "no object"); return }
        func info(_ c: String) async -> [String: Any] { await app.gizmoInfo(coords: c) }
        func parts() -> [PartItem] { app.objects.first { $0.id == o.id }?.parts ?? [] }
        func undoName() async -> String { JSON.string((try? await e.call(Cmd.projectState)) ?? [:], "undo_name") }
        func panel(_ tool: String) async -> String {
            vc.win.gizmo = tool
            try? await Task.sleep(for: .milliseconds(1200))   // the panel's onChange clears, then its task reads
            _ = await wait(3) { !app.gizmoCoords.isEmpty }
            return app.gizmoCoords
        }

        if want("part-coords") {
            var notes: [String] = []
            var undos = 0
            // Turn the whole object 90° about Z (World), so Object X is world Y.
            app.select(object: o.id); _ = await wait(3) { app.selection == [o.id] }
            vc.win.gizmo = "Rotate"
            _ = await wait(3) { vc.win.gizmo == "Rotate" }
            let u0 = await undoName()
            app.gizmoInput(field: "rotation", axis: 2, value: 90, coords: "world", uniform: true)
            var turned = false
            for _ in 0..<20 where !turned { turned = await undoName() != u0; if !turned { try? await Task.sleep(for: .milliseconds(200)) } }
            if turned { undos += 1 }
            vc.win.gizmo = nil
            // Add Part ▸ Cube: the object menu's button action.
            let before = parts().count
            app.addPart(obj: o.id, type: "part", shape: "Cube")
            let added = await wait(6) { parts().count == before + 1 }
            if added { undos += 1 }
            let vol = parts().map(\.id).max() ?? 0
            notes.append("object turned \(turned); Add Part ▸ Cube \(added) (\(before) → \(parts().count) parts)")
            // The part chosen in the list: Move opens in Object, Scale in Part (the panel's own state), and a
            // part chosen while Move is open resets it the same way (change_cs_by_selection).
            app.selectPart(obj: o.id, vol: vol)
            try? await Task.sleep(for: .milliseconds(500))
            let moveCS = await panel("Move")
            let dm = await app.gizmoInfo(coords: nil)
            notes.append("core with Move open on the part: part \(JSON.bool(dm, "part")), default \(JSON.string(dm, "default_coords")), coords \(JSON.string(dm, "coords"))")
            let scaleCS = await panel("Scale")
            vc.win.gizmo = nil
            app.select(object: o.id); _ = await wait(3) { app.selection == [o.id] }
            let wholeCS = await panel("Move")
            app.selectPart(obj: o.id, vol: vol)
            try? await Task.sleep(for: .milliseconds(1200))
            _ = await wait(3) { app.gizmoCoords == "instance" }
            let dr = await app.gizmoInfo(coords: nil)
            notes.append("core after the part was chosen with Move open: part \(JSON.bool(dr, "part")), default \(JSON.string(dr, "default_coords"))")
            let resetCS = app.gizmoCoords
            notes.append("panel: Move \(moveCS), Scale \(scaleCS); whole object Move \(wholeCS), then the part chosen with Move open → \(resetCS)")
            // A position typed in Object X: +5 in the object's frame is +5 along world Y after the turn.
            _ = await panel("Move")
            let i0 = JSON.doubles(await info("instance"), "position"), w0 = JSON.doubles(await info("world"), "position")
            var dObj = 0.0, dWX = 0.0, dWY = 0.0
            if i0.count == 3, w0.count == 3 {
                app.gizmoInput(field: "position", axis: 0, value: i0[0] + 5, coords: "instance", uniform: true)
                var w1 = w0
                for _ in 0..<20 {
                    w1 = JSON.doubles(await info("world"), "position")
                    if w1.count == 3, abs(w1[1] - w0[1]) > 1 { break }
                    try? await Task.sleep(for: .milliseconds(200))
                }
                let i1 = JSON.doubles(await info("instance"), "position")
                if i1.count == 3, w1.count == 3 { dObj = i1[0] - i0[0]; dWX = w1[0] - w0[0]; dWY = w1[1] - w0[1] }
                if abs(dObj) > 1 { undos += 1 }
            }
            let typed = abs(dObj - 5) < 0.05 && abs(abs(dWY) - 5) < 0.05 && abs(dWX) < 0.05
            notes.append(String(format: "typed Object X +5: object Δx %.2f, world Δx %.2f Δy %.2f", dObj, dWX, dWY))
            vc.win.gizmo = nil
            for _ in 0..<undos { app.undo(); try? await Task.sleep(for: .milliseconds(400)) }
            let restored = await wait(4) { parts().count == before }
            notes.append("undone \(undos) step(s), parts back to \(before) \(restored)")
            check("part-coords", turned && added && moveCS == "instance" && scaleCS == "local" && wholeCS == "world"
                                 && resetCS == "instance" && typed && restored, notes.joined(separator: "; "))
        }
    }
}

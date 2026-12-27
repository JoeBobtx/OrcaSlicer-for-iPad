import SwiftUI
import UIKit

/// T71: filament grouping of a two-nozzle Bambu printer (H2D): the Slice menu's modes, the plate's icon and the dialog, the
/// dialog before slicing with the Custom mode, the preview legend's links and the "cannot reach" error. FLOW_ONLY=t71.
extension ScriptedFlow {
    static let t71Steps = ["t71-none", "t71-menu", "t71-dialog", "t71-custom", "t71-ask", "t71-legend", "t71-reach"]

    static func partCT71(_ vc: MainViewController) async {
        let app = vc.app
        guard t71Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock else {
            for s in t71Steps where want(s) { check(s, true, "mock engine: no filament grouping") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas, vp = canvas.viewport!, touch = SyntheticTouch(canvas)
        func settle(_ ms: Int = 600) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func state(_ all: Bool = false) async -> FilamentMapState? {
            FilamentMapState(await app.run(Cmd.filamentMapState, ["plate": app.currentPlate, "all": all]))
        }
        func select(_ name: String) async { _ = await app.run("presets.select", ["type": "printer", "name": name, "slot": 0, "force": true]) }
        func shown() async -> FilamentMapModel? {
            _ = await wait(6) { FilamentMapView.open != nil && vc.topPresenter !== vc && !vc.topPresenter.isBeingPresented }
            await settle()
            return FilamentMapView.open
        }
        func gone() async -> Bool { let ok = await wait(6) { vc.topPresenter === vc }; await settle(); return ok }
        func close(ok: Bool) async -> Bool {
            if ok { _ = await FilamentMapView.open?.apply() }
            vc.topPresenter.dismiss(animated: true)
            return await gone()
        }
        func groups(_ s: FilamentMapState?) -> String { "\(s?.mode ?? "-") left \(s?.ids("left") ?? []) right \(s?.ids("right") ?? [])" }
        func icon(_ name: String) -> CGPoint? {
            let b = canvas.bounds
            for y in stride(from: b.minY + 10, to: b.maxY - 10, by: 5) { for x in stride(from: b.minX + 10, to: b.maxX - 10, by: 5) {
                if vp.pickAt(x: x, y: y)["plate_icon"] as? String == name { return CGPoint(x: x + 2, y: y + 2) }
            } }
            return nil
        }
        func place(_ obj: Int, _ x: Double, _ y: Double) async { _ = await app.run("object.transform", ["obj": obj, "offset": [x, y, 10]]) }

        // One nozzle: no grouping in the menu, no icon.
        let printer0 = app.printer?.name ?? ""
        await app.refreshFilamentMap()
        check("t71-none", app.filamentMap == nil && icon("filament_map") == nil, "\(printer0): grouping \(app.filamentMap == nil ? "none" : "offered")")

        let models = (await app.run(Cmd.vendorsModels, ["vendor": "BBL"]))?["models"] as? [[String: Any]] ?? []
        let h2d = models.first { JSON.string($0, "name") == "Bambu Lab H2D" || JSON.string($0, "id") == "Bambu Lab H2D" }.map { JSON.string($0, "id") } ?? "Bambu Lab H2D"
        func bambu(_ on: Bool) async {
            _ = await app.run(Cmd.vendorsSetEnabled, ["vendor": "BBL", "model": h2d, "nozzle": "0.4", "enabled": on])
            _ = await app.run(Cmd.vendorsApply, [:])
        }
        await bambu(true)
        await select("Bambu Lab H2D 0.4 nozzle")
        await app.refreshPresets()
        let cube = NSHomeDirectory() + "/tmp/t71-cube.stl"
        try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
        _ = await app.run(Cmd.projectLoad, ["paths": [cube, cube], "new_project": true])
        _ = await wait(8) { app.objects.count == 2 }
        for _ in 0 ..< 3 where app.filaments.count < 2 { _ = await app.run(Cmd.filamentsAdd, [:]) }
        _ = await app.run("object.extruder", ["obj": 1, "extruder": 2])
        await place(0, 150, 120); await place(1, 200, 220)
        app.deselectAll()

        // The Slice menu's three modes; Convenience Mode needs a synced printer.
        _ = await wait(6) { app.filamentMap?.filaments.count == 2 }
        let names = app.filamentMap?.modes.map { "\($0.name)\($0.enabled ? "" : " (off)")" } ?? []
        await app.setFilamentMapMode("manual", all: false)
        let manual = app.filamentMap?.isManual == true
        await app.setFilamentMapMode("flush", all: false)
        check("t71-menu", names.count == 3 && names.filter { $0.hasSuffix("(off)") }.count == 1 && manual && app.filamentMap?.mode == "flush",
              "\(names), custom \(manual), then \(app.filamentMap?.mode ?? "-"), objects \(app.objects.count), filaments \(app.filaments.count)")

        // The plate's icon opens the dialog; Cancel stores nothing.
        canvas.setView("top"); canvas.zoom(to: "plate"); await settle(900)
        let at = icon("filament_map")
        await screen("t71-icon")
        if let at { await touch.tap(at: at) }
        let m = await shown()
        let auto = m?.custom == false
        await screen("t71-auto")
        m?.custom = true
        await settle()
        let before = groups(m?.state)
        let id = m?.state.ids("left").first ?? m?.state.filaments.first?.id ?? 1
        let tapped = await t38Touch(vc, "filament-map-\(id)")
        _ = await wait(4) { groups(m?.state) != before }
        let after = groups(m?.state)
        await screen("t71-custom")
        let closed = await close(ok: false)
        let kept = await state()
        check("t71-dialog", at != nil && m != nil && auto && tapped == "shown" && before != after && closed && kept?.mode == "flush",
              "icon \(at.map { "\($0)" } ?? "not found"), Auto page \(auto), tap \(tapped): \(before) then \(after); after Cancel \(kept?.mode ?? "-")")

        // Custom: swap, OK stores the groups.
        vc.plateIcon("filament_map", plate: 0)
        let c = await shown()
        c?.custom = true
        await settle()
        await c?.move(1, to: "left"); await c?.move(2, to: "right")
        let swapped = await t38Touch(vc, "filament-map-swap")
        _ = await wait(4) { c?.state.ids("left") == [2] }
        let done = await close(ok: true)
        let own = await state()
        check("t71-custom", swapped == "shown" && done && own?.isManual == true && own?.ids("left") == [2] && own?.ids("right") == [1], "swap \(swapped), stored \(groups(own))")

        // Custom mode: Slice shows the grouping first. Cancel: no slice. OK: it slices.
        app.slicePlate()
        let a = await shown()
        let first = a != nil && !app.slice.isRunning && a?.custom == true
        await screen("t71-ask")
        _ = await close(ok: false)
        let idle = !app.slice.isRunning
        app.slicePlate()
        _ = await shown()
        _ = await close(ok: true)
        let sliced = await wait(90) { app.slice == .done }
        check("t71-ask", first && idle && sliced, "dialog first \(first), nothing sliced after Cancel \(idle), after OK \(app.slice)")

        // The preview legend's links.
        vc.win.tab = .preview
        guard let w = vc.view.window else { return }
        let link = await wait(15) { FlowTargets.shared.frame("legend-regroup", in: w) != nil }
        await settle(900)
        await screen("t71-legend")
        let press = await t38Touch(vc, "legend-regroup")
        let r = await shown()
        let opened = r?.custom == true
        _ = await close(ok: false)
        let best = await t38Touch(vc, "legend-set_optimal")
        let asked = await wait(4) { (vc.topPresenter as? UIAlertController)?.message?.hasPrefix("Automatically re-slice") == true }
        await screen("t71-optimal")
        if asked { vc.topPresenter.dismiss(animated: true); _ = await gone() }
        check("t71-legend", link && press == "shown" && opened && (best == "missing" || asked), "Regroup filament \(press), dialog \(opened); optimal \(best), question \(asked)")

        // An object only the left nozzle reaches, printed by the right one: the error names it, its link opens the dialog,
        // which allows any grouping (FilamentMapDialog checks nozzle counts only; slicing refuses the rest).
        vc.win.tab = .prepare
        await place(0, 12, 120)
        let error = await wait(8) { app.validationRegroup && app.validationLink == "Click here to regroup" }
        await settle(900)
        await screen("t71-reach")
        Task { await vc.jumpToValidation() }
        let e = await shown()
        let stored = e?.custom == true && e?.state.ids("right") == [1]
        await screen("t71-reach-dialog")
        await e?.swap()
        let free = e?.canApply == true
        _ = await close(ok: true)
        let cleared = await wait(8) { app.validationError.isEmpty }
        check("t71-reach", error && stored && free && cleared, "error \(error), dialog with the stored groups \(stored), OK after the swap \(free), cleared \(cleared) “\(app.validationError)”")

        // back to the printer before
        _ = await app.run("presets.discard", ["type": "printer"])
        _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
        await select(printer0)
        await bambu(false)
        await app.refreshPresets()
        try? FileManager.default.removeItem(atPath: cube)
    }

    /// A 20 mm cube (ASCII STL).
    static func t71Cube() -> String {
        let q: [[[Int]]] = [[[0, 0, 0], [0, 1, 0], [1, 1, 0], [1, 0, 0]], [[0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]], [[0, 0, 0], [1, 0, 0], [1, 0, 1], [0, 0, 1]],
                            [[1, 0, 0], [1, 1, 0], [1, 1, 1], [1, 0, 1]], [[1, 1, 0], [0, 1, 0], [0, 1, 1], [1, 1, 1]], [[0, 1, 0], [0, 0, 0], [0, 0, 1], [0, 1, 1]]]
        var s = "solid cube\n"
        for f in q { for t in [[0, 1, 2], [0, 2, 3]] {
            s += "facet normal 0 0 0\nouter loop\n" + t.map { "vertex \(f[$0][0] * 20) \(f[$0][1] * 20) \(f[$0][2] * 20)\n" }.joined() + "endloop\nendfacet\n"
        } }
        return s + "endsolid cube\n"
    }
}

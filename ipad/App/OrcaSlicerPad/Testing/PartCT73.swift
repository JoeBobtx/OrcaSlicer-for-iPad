import SwiftUI
import UIKit

/// T73: the plate's warnings about filaments and nozzles over the 3D editor with their links (wiki, flushing volumes,
/// regroup), and what the toolpaths raise in the Preview. On the H2D. FLOW_ONLY=t73.
extension ScriptedFlow {
    static let t73Steps = ["t73-mix", "t73-flush", "t73-group", "t73-conflict", "t73-clean"]

    static func partCT73(_ vc: MainViewController) async {
        let app = vc.app
        guard t73Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock else {
            for s in t73Steps where want(s) { check(s, true, "mock engine: no plate warnings") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        func settle(_ ms: Int = 700) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func select(_ name: String) async { _ = await app.run("presets.select", ["type": "printer", "name": name, "slot": 0, "force": true]) }
        func filament(_ slot: Int, _ name: String) async {
            _ = await app.run("presets.select", ["type": "filament", "name": name, "slot": slot, "force": true]); await app.refreshPresets()
        }
        func place(_ obj: Int, _ x: Double, _ y: Double) async { _ = await app.run("object.transform", ["obj": obj, "offset": [x, y, 10]]) }
        func warning(_ part: String) -> (Int, AppModel.ValidationWarning)? {
            app.validationWarnings.enumerated().first { $0.element.text.contains(part) }.map { ($0.offset, $0.element) }
        }
        func drawn(_ id: String) -> Bool { FlowTargets.shared.frame(id, in: vc.view) != nil }
        func gone() async -> Bool { let ok = await wait(6) { vc.topPresenter === vc }; await settle(); return ok }

        let printer0 = app.printer?.name ?? ""
        let models = (await app.run(Cmd.vendorsModels, ["vendor": "BBL"]))?["models"] as? [[String: Any]] ?? []
        let h2d = models.first { JSON.string($0, "name") == "Bambu Lab H2D" || JSON.string($0, "id") == "Bambu Lab H2D" }.map { JSON.string($0, "id") } ?? "Bambu Lab H2D"
        func bambu(_ on: Bool) async {
            _ = await app.run(Cmd.vendorsSetEnabled, ["vendor": "BBL", "model": h2d, "nozzle": "0.4", "enabled": on])
            _ = await app.run(Cmd.vendorsApply, [:])
        }
        await bambu(true)
        await select("Bambu Lab H2D 0.4 nozzle")
        await app.refreshPresets()
        let cube = NSHomeDirectory() + "/tmp/t73-cube.stl"
        try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
        _ = await app.run(Cmd.projectLoad, ["paths": [cube, cube], "new_project": true])
        _ = await wait(8) { app.objects.count == 2 }
        for _ in 0 ..< 3 where app.filaments.count < 2 { _ = await app.run(Cmd.filamentsAdd, [:]) }
        _ = await app.run("object.extruder", ["obj": 1, "extruder": 2])
        await place(0, 150, 120); await place(1, 200, 220)
        app.deselectAll()

        // the H2D changes tools (machine_tool_change_time), where the desktop leaves the PLA with PETG notice out
        _ = await app.run("config.set", ["type": "printer", "key": "machine_tool_change_time", "value": "0"])
        // PLA with PETG: the yellow notice with the wiki link (not followed here: it leaves the app).
        await filament(0, "Bambu PLA Basic @BBL H2D"); await filament(1, "Bambu PLA Basic @BBL H2D")
        let none = await wait(6) { app.validationWarnings.isEmpty && app.validationError.isEmpty }
        await filament(1, "Bambu PETG HF @BBL H2D 0.4 nozzle")
        let mixed = await wait(6) { warning("PLA and PETG") != nil }
        await settle(); await screen("t73-mix")
        let mix = warning("PLA and PETG")
        check("t73-mix", none && mixed && mix.map { $0.1.link.hasPrefix("https://wiki.bambulab.com/") && drawn("validation-warning-link-\($0.0)") } == true,
              "none before \(none); “\(mix?.1.linkText ?? "-")” \(mix?.1.link ?? "-")")
        await filament(1, "Bambu PLA Basic @BBL H2D")

        // No flushing volume between the two: the link opens the flushing volumes.
        let table = (await app.run("flushing.init"))?["table"] as? [String: Any]
        let volumes = table?["flush_volume_matrixs"] as? [[Any]] ?? []
        func store(_ raw: [[Any]]) async {
            _ = await app.run("flushing.store", ["raw_matrix": raw, "flush_multiplier": table?["flush_multiplier"] ?? [1, 1], "number_of_extruders": table?["extruder_num"] ?? 2])
            await app.refreshPresets()
        }
        await store(volumes.map { $0.map { _ in 0 } })
        let zero = await wait(6) { warning("Partial flushing volume") != nil }
        await settle(); await screen("t73-flush")
        let press = await t38Touch(vc, "validation-warning-link-\(warning("Partial flushing volume")?.0 ?? 0)")
        let sheet = await wait(8) { vc.win.flushingVolumes && vc.topPresenter !== vc && FlushingVolumesView.open?.loaded == true }
        await settle()
        vc.win.flushingVolumes = false
        let closed = await gone()
        _ = await app.run("flushing.init")   // the dialog closed its copy; flushing.store needs one
        await store(volumes)
        let cleared = await wait(6) { warning("Partial flushing volume") == nil }
        check("t73-flush", zero && press == "shown" && sheet && closed && cleared, "notice \(zero), link \(press), dialog \(sheet), cleared \(cleared)")

        // PPS-CF grouped to the right nozzle, which cannot print it: the error's link opens the grouping dialog.
        await filament(0, "Bambu PPS-CF @BBL H2D")
        _ = await app.run(Cmd.filamentMapSet, ["mode": "manual", "left": [2], "right": [1]])
        let refused = await wait(6) { app.validationError == "The right nozzle cannot print PPS-CF." && app.validationRegroup }
        await settle(); await screen("t73-group")
        let tap = await t38Touch(vc, "validation-link")
        let dialog = await wait(6) { FilamentMapView.open != nil && vc.topPresenter !== vc && !vc.topPresenter.isBeingPresented }
        await settle()
        await FilamentMapView.open?.swap()
        _ = await FilamentMapView.open?.apply()
        vc.topPresenter.dismiss(animated: true)
        let back = await gone()
        let fixed = await wait(6) { app.validationError.isEmpty }
        check("t73-group", refused && tap == "shown" && dialog && back && fixed, "error \(refused), link \(tap), dialog \(dialog), closed \(back) \(vc.topPresenter === vc ? "" : vc.topPresenter.view.accessibilityIdentifier ?? "\(type(of: vc.topPresenter))"), after the swap “\(app.validationError)”")

        // Two cubes in each other: after slicing, the Preview shows the conflict; its link selects the object in Prepare.
        await filament(0, "Bambu PLA Basic @BBL H2D")
        _ = await app.run("object.extruder", ["obj": 1, "extruder": 1])
        func slice() async -> Bool {
            _ = await app.run("slice.start", ["plate": 0])
            return await wait(180) { app.plateSliced && app.slice == .done }
        }
        let good = await slice()
        vc.win.tab = .preview; await settle(1200)
        let quiet = app.sliceNotices.isEmpty && !drawn("slice-notice-0")
        vc.win.tab = .prepare
        await place(1, 160, 130)
        let stale = await wait(6) { !app.plateSliced }
        let again = await slice()
        vc.win.tab = .preview
        let conflict = await wait(6) { app.sliceNotices.contains { $0.text.hasPrefix("Conflicts of G-code paths") } && drawn("slice-notice-0") }
        await settle(1200); await screen("t73-conflict")
        app.deselectAll()
        let jump = await t38Touch(vc, "slice-notice-link-0")
        let there = await wait(6) { vc.win.tab == .prepare && app.selection.count == 1 }
        check("t73-conflict", good && quiet && stale && again && conflict && jump == "shown" && there,
              "plain plate quiet \(quiet); conflict \(conflict) “\(app.sliceNotices.first?.text ?? "-")”, link \(jump), object selected \(there)")

        // Moved apart: the notice is gone at once.
        await place(1, 200, 220)
        let clean = await wait(6) { app.sliceNotices.isEmpty }
        vc.win.tab = .preview; await settle(900)
        // Entering the Preview slices a stale plate without asking for the (manual) filament grouping, as on the desktop.
        let asked = vc.topPresenter !== vc
        check("t73-clean", clean && !drawn("slice-notice-0") && !asked, "notices \(app.sliceNotices.count), grouping dialog \(asked)")
        vc.win.tab = .prepare

        // back to the printer before
        _ = await app.run("presets.discard", ["type": "printer"])
        _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
        await select(printer0)
        await bambu(false)
        await app.refreshPresets()
        try? FileManager.default.removeItem(atPath: cube)
    }
}

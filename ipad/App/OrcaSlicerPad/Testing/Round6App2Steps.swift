import Foundation

/// Round 6 Part B, the second app session (round6-app2): its fixes through the code their controls run.
extension ScriptedFlow {
    static func round6App2Steps(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        if e.isMock {   // bedshape.load_stl, use_3mf and the legend's costs are the core's
            for step in ["bed-shape-stl", "slice-mode", "print-actions", "remove-instance", "view-default", "legend-cost"] {
                check(step, true, "mock engine: checked on the real core only")
            }
            return
        }
        // Printer ▸ Printable space ▸ Custom ▸ Load shape from STL...: a 120 x 80 mm box's outline becomes the bed
        // (through the sheet's own loader and OK call), read back as a 120 x 80 rectangle; Discard puts it back.
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("r6app2-bed.stl")
        try? Self.boxSTL(120, 80, 5).write(to: url, atomically: true, encoding: .utf8)
        let pts = (try? await BedShapeSheet.outline(fromSTL: url, engine: e)) ?? []
        let set = pts.count >= 3 ? await app.setBedShape(["type": "custom", "points": pts]) : nil
        let back = await app.bedShape() ?? [:]
        let size = JSON.doubles(back, "size")
        _ = try? await e.call(Cmd.presetsDiscard, ["type": "printer"])
        let ok = pts.count >= 4 && set != nil && size.count == 2 && abs(size[0] - 120) < 0.01 && abs(size[1] - 80) < 0.01
        check("bed-shape-stl", ok, "outline \(pts.count) points; bed read back \(JSON.string(back, "type")) \(size)")
        try? FileManager.default.removeItem(at: url)

        var calls: [(command: String, args: [String: Any])] = []
        e.callObserver = { c, a in calls.append((c, a)) }
        defer { e.callObserver = nil }
        vc.win.tab = .prepare

        // Remove instance (Plater::can_decrease_instances): off with one instance, on with two, back to one.
        if !app.hasObjects, let models = app.drive.folder(.models) {
            let cube = models.appendingPathComponent("r6app2-cube.stl")
            try? Self.boxSTL(20, 20, 20).write(to: cube, atomically: true, encoding: .utf8)
            _ = await app.importFiles([cube])
            _ = await wait(10) { app.hasObjects }
        }
        app.select(object: 0)
        _ = await wait(3) { app.selection.contains(0) }
        let offAtOne = !vc.canvasController.tapTool("fewer")
        app.addInstance()
        _ = await wait(5) { app.objects.first?.instances == 2 }
        let onAtTwo = await wait(3) { vc.canvasController.tapTool("fewer") }   // the toolbar follows the project event
        let backToOne = await wait(5) { app.objects.first?.instances == 1 }
        check("remove-instance", offAtOne && onAtTwo && backToOne,
              "1 instance: disabled \(offAtOne); 2: removes one \(onAtTwo), back to 1 \(backToOne)")

        // View ▸ Default (⌘0): MainFrame's select_view("plate"), the top-front angle, then zoom_to_bed.
        var viewCommands: [String] = []
        vc.canvas.viewCommandObserver = { viewCommands.append($0) }
        vc.perform(.viewDefault)
        vc.canvas.viewCommandObserver = nil
        check("view-default", viewCommands == ["view:topfront", "zoom:plate"], "sent \(viewCommands)")

        // Print ▾ (MainFrame::available_print_actions, a third-party printer): "Export plate sliced file" joins
        // when the printer has use_3mf, through a settings edit (no presets event), and leaves on discard.
        let before = app.printActions
        _ = try? await e.call(Cmd.configSet, ["type": "printer", "key": "use_3mf", "value": "1"])
        await app.refreshPrintActions()
        let with3mf = app.printActions
        _ = try? await e.call(Cmd.presetsDiscard, ["type": "printer"])
        let dropped = await wait(6) { !app.printActions.contains(.exportSlicedFile) }
        check("print-actions", !before.contains(.exportSlicedFile) && with3mf == [.sendGcode, .exportSlicedFile, .exportGcode] && dropped,
              "\(before.map(TopBarView.printLabel)) → use_3mf: \(with3mf.map(TopBarView.printLabel)); discarded \(dropped)")

        // Slice ▾: "Slice all" sets the button's mode and label; the button then slices every plate (slice.start -1).
        vc.win.sliceAll = true   // the dropdown entry's action
        let label = TopBarView.sliceAction(vc.win).title
        calls.removeAll()
        vc.perform(TopBarView.sliceAction(vc.win))   // the button (slicePlate sends slice.start from a Task)
        _ = await wait(5) { calls.contains { $0.command == Cmd.sliceStart } }
        let start = calls.first { $0.command == Cmd.sliceStart }?.args
        let sliced = await wait(120) { !app.slice.isRunning && app.sliceResult != nil }
        vc.win.sliceAll = false
        check("slice-mode", label == "Slice all" && (start?["plate"] as? NSNumber)?.intValue == -1 && TopBarView.sliceAction(vc.win) == .slicePlate,
              "button \(label); slice.start \(start ?? [:]); sliced \(sliced); back to \(TopBarView.sliceAction(vc.win).title)")

        // Preview's legend: Total Filament, Model Filament and Cost (GCodeViewer's total estimation).
        vc.win.tab = .preview
        _ = await wait(60) { app.preview.loaded && !app.preview.legend.sections.isEmpty }
        var keys: [String] = []
        for section in app.preview.legend.sections { if case .pairs(let p) = section { keys += p.compactMap(\.first) } }
        let cost = keys.contains { $0.hasPrefix("Cost") }, model = keys.contains { $0.hasPrefix("Model Filament") }, total = keys.contains { $0.hasPrefix("Total Filament") }
        vc.win.tab = .prepare
        check("legend-cost", cost && model && total, "legend pairs: \(keys)")
    }

    /// An ASCII STL box from (0, 0, 0) to (x, y, z): 12 facets.
    static func boxSTL(_ x: Double, _ y: Double, _ z: Double) -> String {
        let v = [[0, 0, 0], [x, 0, 0], [x, y, 0], [0, y, 0], [0, 0, z], [x, 0, z], [x, y, z], [0, y, z]]
        let faces = [[0, 2, 1], [0, 3, 2], [4, 5, 6], [4, 6, 7], [0, 1, 5], [0, 5, 4], [1, 2, 6], [1, 6, 5], [2, 3, 7], [2, 7, 6], [3, 0, 4], [3, 4, 7]]
        var s = "solid box\n"
        for f in faces {
            s += "facet normal 0 0 0\nouter loop\n"
            for i in f { s += "vertex \(v[i][0]) \(v[i][1]) \(v[i][2])\n" }
            s += "endloop\nendfacet\n"
        }
        return s + "endsolid box\n"
    }
}

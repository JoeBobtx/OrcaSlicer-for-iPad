import UIKit

/// Round 6 Part B: each fix of the hands-on pass through the control a user touches. These are the
/// canvas key handler with a key press's own values, the context menu's own UIAction, and the
/// override check box's action. Run after the round-5a fix steps.
extension ScriptedFlow {
    static func round6Steps(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        // These fixes rest on the real core (plate arguments, the 2.5.1 menu, nil overrides, gui types,
        // the legend), which the mock engine doesn't model: the real-core flow checks them.
        if e.isMock {
            for step in ["keys-plate", "gizmo-drag", "ctx-export", "reload", "object-settings", "part-rows", "filament-override", "plate-tap", "import-svg", "bed-shape", "filament-basic", "legend-full"] {
                check(step, true, "mock engine: checked on the real core only")
            }
            return
        }
        var calls: [(command: String, args: [String: Any])] = []
        e.callObserver = { c, a in calls.append((c, a)) }
        defer { e.callObserver = nil }
        func firstCall(_ c: String) -> [String: Any]? { calls.first { $0.command == c }?.args }
        vc.win.tab = .prepare
        for _ in 0..<3 where vc.topPresenter is UIAlertController { vc.dismissAlertForTest(); try? await Task.sleep(for: .milliseconds(300)) }

        // ⇧A / ⇧Q act on the current plate (GLCanvas3D: arrange_current_plate, orient {plate});
        // A acts on every plate (and, as on the desktop, drops plates left empty).
        if app.plates.count < 2 { app.addPlate(); _ = await wait(4) { app.plates.count >= 2 } }
        app.selectPlate(1)
        _ = await wait(3) { app.currentPlate == 1 }
        calls.removeAll()
        _ = vc.handleCanvasKey(keyCode: .keyboardA, chars: "A", mods: .shift)
        _ = await wait(4) { firstCall(Cmd.arrange) != nil }
        _ = await wait(8) { !app.busy }
        _ = vc.handleCanvasKey(keyCode: .keyboardQ, chars: "Q", mods: .shift)
        _ = await wait(4) { firstCall(Cmd.orient) != nil }
        _ = await wait(8) { !app.busy }
        let plateA = firstCall(Cmd.arrange)?["plate"] as? Int, plateQ = firstCall(Cmd.orient)?["plate"] as? Int
        calls.removeAll()
        _ = vc.handleCanvasKey(keyCode: .keyboardA, chars: "a", mods: [])
        _ = await wait(4) { firstCall(Cmd.arrange) != nil }
        _ = await wait(8) { !app.busy }
        let all = firstCall(Cmd.arrange)
        check("keys-plate", plateA == 1 && plateQ == 1 && all != nil && all?["plate"] == nil,
              "plate 2 current: ⇧A → arrange {plate: \(plateA.map(String.init) ?? "none")}, ⇧Q → orient {plate: \(plateQ.map(String.init) ?? "none")}; A → arrange \(all.map { $0.isEmpty ? "{}" : "\($0)" } ?? "not sent")")
        if app.plates.count > 1 { app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 } }

        // Move gizmo: a one-finger drag that starts on the X arrow's grabber (the core's pick kind "gizmo")
        // goes through InputRouter.drag to the gizmo, and only X changes.
        if !app.objects.isEmpty {
            func offset() async -> [Double] {
                let st = (try? await e.call(Cmd.projectState)) ?? [:]
                return JSON.doubles(JSON.array(JSON.array(st, "objects").first, "instances").first, "offset")
            }
            app.select(object: 0)
            _ = await wait(3) { app.selection == [0] }
            vc.canvas.setView("iso"); vc.canvas.zoom(to: "selection")
            vc.win.gizmo = "Move"
            try? await Task.sleep(for: .milliseconds(800))
            let vp = vc.canvas.viewport!, b = vc.canvas.bounds
            var spot: CGPoint?, grabber = ""
            scan: for y in stride(from: b.minY + 20, to: b.maxY - 20, by: 6) {
                for x in stride(from: b.minX + 20, to: b.maxX - 20, by: 6) {
                    let pk = vp.pickAt(x: x, y: y)
                    if JSON.string(pk, "kind") == "gizmo", JSON.string(pk, "gizmo").lowercased() == "move" {
                        let g = "\(pk["grabber"] ?? "")"
                        if g == "0" || g.lowercased() == "x" { spot = CGPoint(x: x, y: y); grabber = g; break scan }
                    }
                }
            }
            let before = await offset()
            var kind = "", moved = false, onlyX = false
            if let p0 = spot {
                let r = vc.canvas.router!
                r.drag(.began, at: p0, translation: .zero)
                for i in 1...8 {
                    r.drag(.changed, at: CGPoint(x: p0.x + CGFloat(i) * 8, y: p0.y - CGFloat(i) * 3), translation: CGPoint(x: CGFloat(i) * 8, y: -CGFloat(i) * 3))
                    try? await Task.sleep(for: .milliseconds(30))
                }
                kind = r.lastDragKind
                r.drag(.ended, at: CGPoint(x: p0.x + 64, y: p0.y - 24), translation: CGPoint(x: 64, y: -24))
                try? await Task.sleep(for: .milliseconds(600))
                let after = await offset()
                if before.count == 3 && after.count == 3 {
                    moved = abs(after[0] - before[0]) > 0.5
                    onlyX = abs(after[1] - before[1]) < 0.01 && abs(after[2] - before[2]) < 0.01
                }
                if moved { app.undo(); try? await Task.sleep(for: .milliseconds(400)) }
            }
            vc.win.gizmo = nil
            check("gizmo-drag", spot != nil && kind == "move" && moved && onlyX,
                  "X grabber \(grabber) at \(spot.map { "\(Int($0.x)),\(Int($0.y))" } ?? "not found"): drag \(kind), X moved \(moved), Y and Z unchanged \(onlyX)")
        }

        // Context menu More ▸ Export as one STL / one DRC (one object), Export as STLs (two objects):
        // the menu's own actions export the selection into Models.
        func menuActions(_ els: [UIMenuElement]) -> [UIAction] {
            els.flatMap { el -> [UIAction] in (el as? UIMenu).map { menuActions($0.children) } ?? [el as? UIAction].compactMap { $0 } }
        }
        func newModels(since t: Date, ext: String) -> [URL] {
            guard let dir = app.drive.folder(.models) else { return [] }
            let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
            return files.filter { $0.pathExtension == ext && ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) >= t }
        }
        func runExport(_ id: String, ext: String, expect n: Int) async -> (Bool, String) {
            let items = await app.menuItems()
            guard let a = menuActions(vc.menuElements(items)).first(where: { $0.accessibilityIdentifier == "menu-\(id)" }) else { return (false, "\(id): not in the menu") }
            guard !a.attributes.contains(.disabled) else { return (false, "\(id): greyed (\(a.subtitle ?? ""))") }
            let t = Date().addingTimeInterval(-1)
            a.performWithSender(nil, target: nil)
            let made = await wait(10) { newModels(since: t, ext: ext).count >= n }
            _ = await wait(5) { !app.busy }
            let names = newModels(since: t, ext: ext).map(\.lastPathComponent).sorted()
            return (made, "\(id) → \(names.isEmpty ? "no file" : names.joined(separator: ", "))")
        }
        app.select(object: 0)
        _ = await wait(3) { app.selection.contains(0) }
        let (stlOK, stlText) = await runExport("export_stl", ext: "stl", expect: 1)
        let (drcOK, drcText) = await runExport("export_drc", ext: "drc", expect: 1)
        let n0 = app.objects.count
        _ = await app.run(Cmd.objectsClone, ["copies": 1])
        _ = await wait(4) { app.objects.count == n0 + 1 }
        app.selectAll()
        _ = await wait(3) { app.selection.count >= 2 }
        let (stlsOK, stlsText) = await runExport("export_stls", ext: "stl", expect: 2)
        if app.objects.count > n0 { app.undo(); _ = await wait(4) { app.objects.count == n0 } }
        check("ctx-export", stlOK && drcOK && stlsOK, [stlText, drcText, stlsText].joined(separator: "; "))
        for _ in 0..<3 where vc.topPresenter is UIAlertController { vc.dismissAlertForTest(); try? await Task.sleep(for: .milliseconds(300)) }

        // Reload from disk: the document in Models changes, the context menu's Reload re-reads it
        // (the app refreshes its working copy from the document, then object.reload).
        if let models = app.drive.folder(.models),
           let fixture = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures") {
            let doc = models.appendingPathComponent("flow-reload.stl")
            try? FileManager.default.removeItem(at: doc)
            try? FileManager.default.copyItem(at: fixture, to: doc)
            let n0 = app.objects.count
            _ = await app.importFiles([doc])
            _ = await wait(10) { app.objects.count == n0 + 1 }
            let idx = app.objects.last?.id ?? 0, before = app.objects.last?.facets ?? 0
            let v = ["0 0 0", "20 0 0", "0 20 0", "0 0 20"]
            let tetra = "solid t\n" + [[0, 2, 1], [0, 1, 3], [0, 3, 2], [1, 2, 3]].map { f in
                "facet normal 0 0 0\n outer loop\n" + f.map { "  vertex \(v[$0])\n" }.joined() + " endloop\nendfacet\n"
            }.joined() + "endsolid t\n"
            try? tetra.write(to: doc, atomically: true, encoding: .utf8)
            app.select(object: idx)
            _ = await wait(3) { app.selection == [idx] }
            let reloadAction = menuActions(vc.menuElements(await app.menuItems())).first { $0.accessibilityIdentifier == "menu-reload" }
            let enabled = reloadAction.map { !$0.attributes.contains(.disabled) } ?? false
            reloadAction?.performWithSender(nil, target: nil)
            let reloaded = await wait(10) { app.objects.first { $0.id == idx }?.facets == 4 }
            check("reload", enabled && reloaded,
                  "flow-reload.stl, \(before) facets; the document replaced by a tetrahedron; Reload from disk enabled \(enabled) → \(app.objects.first { $0.id == idx }?.facets ?? 0) facets")
            app.select(object: idx)
            _ = await wait(3) { app.selection == [idx] }
            app.deleteSelected()
            _ = await wait(4) { app.objects.count == n0 }
        }

        // Per-object settings: the categories, Add (objconfig.add), a value (objconfig.set), Delete, and
        // the canvas menu's Edit Process Settings opening the object's settings sheet.
        if !app.objects.isEmpty {
            let t = SettingsTarget(obj: 0, vol: nil, title: app.objects[0].name)
            let cats = JSON.array(await app.objconfig(Cmd.objconfigCategories, t) ?? [:], "categories")
            let hasKey = cats.contains { c in JSON.array(c, "keys").contains { JSON.string($0, "key") == "sparse_infill_density" } }
            let added = await app.objconfig(Cmd.objconfigAdd, t, ["keys": ["sparse_infill_density"]])
            let own = JSON.array(added ?? [:], "overrides").contains { JSON.string($0, "key") == "sparse_infill_density" }
            let setR = await app.objconfig(Cmd.objconfigSet, t, ["key": "sparse_infill_density", "value": "35%"])
            let value = "\(JSON.dict(setR ?? [:], "values")["sparse_infill_density"] ?? "")"
            let counted = app.objects.first?.settings ?? 0
            let deleted = await app.objconfig(Cmd.objconfigDelete, t, ["keys": ["sparse_infill_density"]])
            let gone = !JSON.array(deleted ?? [:], "overrides").contains { JSON.string($0, "key") == "sparse_infill_density" }
            app.select(object: 0)
            _ = await wait(3) { app.selection == [0] }
            let edit = menuActions(vc.menuElements(await app.menuItems())).first { $0.accessibilityIdentifier == "menu-edit_process" }
            let editEnabled = edit.map { !$0.attributes.contains(.disabled) } ?? false
            edit?.performWithSender(nil, target: nil)
            let sheet = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "objectSettings" }
            if sheet { vc.topPresenter.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
            check("object-settings", hasKey && own && value.contains("35") && gone && editEnabled && sheet,
                  "\(cats.count) categories, sparse_infill_density offered \(hasKey); added \(own), set to \(value), list count \(counted); deleted \(gone); Edit Process Settings enabled \(editEnabled), opened the settings sheet \(sheet)")
        }

        // The object list's part rows: Add Modifier ▸ Cube (the list's menu action), Change type, the
        // part's own settings categories, Delete.
        if let o = app.objects.first {
            let v0 = o.parts.count
            app.addPart(obj: o.id, type: "modifier", shape: "Cube")
            let added = await wait(6) { (app.objects.first?.parts.count ?? 0) == v0 + 1 }
            let part = app.objects.first?.parts.last
            let isModifier = part?.type == "modifier", shows = app.objects.first?.showsParts ?? false
            var typed = false, partCats = 0
            if let p = part, added {
                app.setPartType(obj: o.id, vol: p.id, type: 3)
                typed = await wait(5) { app.objects.first?.parts.last?.type == "support_blocker" }
                app.setPartType(obj: o.id, vol: p.id, type: 2)
                _ = await wait(5) { app.objects.first?.parts.last?.type == "modifier" }
                partCats = JSON.array(await app.objconfig(Cmd.objconfigCategories, SettingsTarget(obj: o.id, vol: p.id, title: p.name)) ?? [:], "categories").count
                await screen("02a-part-rows")
                app.deletePart(obj: o.id, vol: p.id)
            }
            let removed = await wait(6) { (app.objects.first?.parts.count ?? 0) == v0 }
            check("part-rows", added && isModifier && shows && typed && partCats > 0 && removed,
                  "parts \(v0) → \(v0 + (added ? 1 : 0)): \(part?.name ?? "-") a \(part?.type ?? "-"), rows shown \(shows); Change type → support blocker \(typed); \(partCats) part setting categories; deleted \(removed)")
        }

        // Filament ▸ Setting Overrides: the check box's action. Off = nil (greyed, the printer's value),
        // ticked = the printer's value and an editable field, unticked again = nil.
        let store = app.settings
        await store.load(.filament)
        let lines = (store.pages[.filament] ?? []).flatMap(\.groups).flatMap(\.lines).filter(\.isOverride)
        let pick = lines.first { $0.fields.first?.key == "filament_retraction_speed" } ?? lines.first
        if let f = pick?.fields.first {
            if store.isOverridden(.filament, f) { await store.setOverride(.filament, f, on: false) }
            let offNil = store.value(.filament, f) == "nil" && !store.isEnabled(.filament, f)
            await store.setOverride(.filament, f, on: true)
            let onValue = store.value(.filament, f), onEnabled = store.isEnabled(.filament, f)
            await store.set(.filament, f, "37")
            let edited = store.value(.filament, f) == "37"
            await store.setOverride(.filament, f, on: false)
            let back = store.value(.filament, f) == "nil"
            await store.discard(.filament)
            check("filament-override", offNil && onValue != "nil" && onEnabled && edited && back,
                  "\(lines.count) override lines; \(f.key): off = nil, greyed \(offNil); ticked → \(onValue), editable \(onEnabled); 37 kept \(edited); unticked → nil \(back)")
        } else {
            check("filament-override", false, "no override lines in the filament layout")
        }

        // A tap on another plate's empty bed makes it current (PartPlate picking: pick's bed_plate).
        if app.plates.count < 2 { app.addPlate(); _ = await wait(4) { app.plates.count >= 2 } }
        app.selectPlate(0)
        _ = await wait(3) { app.currentPlate == 0 }
        vc.canvas.setView("top"); vc.canvas.zoom(to: "plate"); vc.canvas.zoomStep(0.35)
        try? await Task.sleep(for: .milliseconds(500))
        let vp = vc.canvas.viewport!, b = vc.canvas.bounds
        var spot: CGPoint?
        scan: for y in stride(from: b.minY + 40, to: b.maxY - 40, by: 30) {
            for x in stride(from: b.minX + 40, to: b.maxX - 40, by: 30) {
                let pick = vp.pickAt(x: x, y: y)
                if JSON.string(pick, "kind") != "object", (pick["bed_plate"] as? NSNumber)?.intValue == 1 { spot = CGPoint(x: x, y: y); break scan }
            }
        }
        if let spot { vc.canvas.router.tap(at: spot, add: false) }
        let became = await wait(4) { app.currentPlate == 1 }
        check("plate-tap", spot != nil && became, "plate 2's bed at \(spot.map { "\(Int($0.x)),\(Int($0.y))" } ?? "not found"): current plate \(app.currentPlate + 1)")
        app.selectPlate(0)
        _ = await wait(3) { app.currentPlate == 0 }
        vc.canvas.setView("iso"); vc.canvas.zoom(to: "plate")

        // Import of an SVG (the desktop's Import 3MF/STL/STEP/SVG/OBJ/AMF): project.load makes an object.
        if let models = app.drive.folder(.models) {
            let svg = models.appendingPathComponent("flow-square.svg")
            try? #"<svg xmlns="http://www.w3.org/2000/svg" width="16mm" height="16mm" viewBox="0 0 16 16"><rect x="0" y="0" width="16" height="16" fill="black"/></svg>"#
                .write(to: svg, atomically: true, encoding: .utf8)
            let n0 = app.objects.count
            let accepted = DriveFolder.importTypes.contains(.svg) && MainViewController.openableExtensions.contains(svg.pathExtension)
            _ = await app.importFiles([svg])
            let made = await wait(10) { app.objects.count == n0 + 1 }
            let size = app.objects.last?.size ?? []
            check("import-svg", accepted && made, "flow-square.svg accepted by the picker and Open In \(accepted); objects \(n0) → \(app.objects.count), size \(size.map { String(format: "%.0f", $0) }.joined(separator: "×")) mm")
            if made { app.undo(); _ = await wait(4) { app.objects.count == n0 } }
        }

        // Printer ▸ Printable space (BedShapeDialog): a rectangle 10 mm wider through the dialog's calls, then discarded.
        await store.load(.printer)
        if let s0 = await app.bedShape(), JSON.string(s0, "type") == "rectangle", JSON.doubles(s0, "size").count == 2 {
            let size = JSON.doubles(s0, "size"), origin = JSON.doubles(s0, "origin")
            let r = await app.setBedShape(["type": "rectangle", "size": [size[0] + 10, size[1]], "origin": origin])
            let wider = JSON.doubles(r ?? [:], "size").first == size[0] + 10
            let dirty = store.states[.printer]?.isDirty ?? false
            await store.discard(.printer)
            let back = JSON.doubles(await app.bedShape() ?? [:], "size") == size
            check("bed-shape", wider && dirty && back,
                  "\(BedShapeSheet.describe(s0)) → \(r.map(BedShapeSheet.describe) ?? "refused"): printer marked changed \(dirty); discarded, back to \(size.map { String(format: "%g", $0) }.joined(separator: " × ")) \(back)")
        } else {
            check("bed-shape", false, "printer.bed_shape: no rectangle to edit")
        }

        // Filament ▸ Basic information: Type is an editable combo (select_open), Default color a colour picker.
        let typeOpt = store.option("filament_type"), colorOpt = store.option("default_filament_colour")
        let combo = ["select_open", "f_enum_open", "i_enum_open"].contains(typeOpt?.guiType ?? "") && (typeOpt?.enumValues.contains("PETG") ?? false)
        if let f = (store.pages[.filament] ?? []).flatMap(\.groups).flatMap(\.lines).flatMap(\.fields).first(where: { $0.key == "filament_type" }) {
            await store.set(.filament, f, "PETG")
        }
        let typed = store.states[.filament]?.values["filament_type"].map { "\($0)" }?.contains("PETG") ?? false
        await store.discard(.filament)
        check("filament-basic", combo && colorOpt?.guiType == "color" && typed,
              "filament_type: \(typeOpt?.guiType ?? "-") with \(typeOpt?.enumValues.count ?? 0) types, PETG picked \(typed); default_filament_colour: \(colorOpt?.guiType ?? "-")")

        // Preview's legend (GCodeViewer::render_legend): view types, the Line Type table, a role toggle, the time rows.
        vc.win.tab = .preview
        let loaded = await wait(90) { app.preview.loaded && !app.preview.legend.sections.isEmpty }
        let lg = app.preview.legend
        let speedID = lg.viewTypes.first { $0.name == "Speed" }?.id
        let featureID = lg.viewTypes.first { $0.name == "Line Type" }?.id
        let headers: [String] = lg.sections.compactMap { s -> [String]? in if case .headers(let h) = s { return h }; return nil }.first ?? []
        let pairs = lg.sections.flatMap { s -> [[String]] in if case .pairs(let p) = s { return p } else { return [] } }
        let rows = lg.sections.flatMap { s -> [PreviewLegend.Row] in if case .rows(let r) = s { return r } else { return [] } }
        var toggled = false, speedShown = false
        if let role = rows.first(where: { $0.role != nil && $0.visible == true })?.role {
            vc.actions.previewSet(["toggle_role": role])
            toggled = await wait(4) { app.preview.legend.sections.contains { if case .rows(let r) = $0 { return r.contains { $0.role == role && $0.visible == false } } else { return false } } }
            vc.actions.previewSet(["toggle_role": role])
            _ = await wait(4) { app.preview.legend.sections.contains { if case .rows(let r) = $0 { return r.contains { $0.role == role && $0.visible == true } } else { return false } } }
        }
        if let speedID {
            vc.actions.previewSet(["view_type": speedID])
            speedShown = await wait(4) { app.preview.legend.viewType == speedID && app.preview.legend.sections.contains { if case .title(let t) = $0 { return t.hasPrefix("Speed") } else { return false } } }
            await screen("05a-legend-speed")
            if let featureID { vc.actions.previewSet(["view_type": featureID]); _ = await wait(4) { app.preview.legend.viewType == featureID } }
        }
        let times = ["Model printing time:", "Total time:"].allSatisfy { k in pairs.contains { $0.first == k } }
        check("legend-full", loaded && lg.viewTypes.count >= 10 && headers.contains("Time") && headers.contains("%") && toggled && speedShown && times,
              "\(lg.viewTypes.count) view types; Line Type columns \(headers.filter { !$0.isEmpty }.joined(separator: "/")); a role hidden and shown \(toggled); Speed view \(speedShown); \(pairs.map { $0.first ?? "" }.joined(separator: " "))")
        vc.win.tab = .prepare
    }
}

import UIKit
import UniformTypeIdentifiers

/// FLOW_ONLY=t5 (feature list T5): the rest of the plate menu (MenuFactory::create_plate_menu) on a second plate,
/// and dragging an object across the bed onto another plate (GLCanvas3D: the drop reassigns the plate).
/// - t5-replace: an object's More ▸ Replace 3D file (enabled, asks for a file, replaces the mesh, undoable).
/// - t5-plate-rows: the object list's plate rows (titles = core list_name, objects grouped, tap = current plate, fold).
extension ScriptedFlow {
    static let t5Steps = ["t5-delete-all", "t5-add-on-plate", "t5-fix-all", "t5-replace-all", "t5-replace", "t5-plate-rows", "t5-drag-across", "t8-drop-files"]

    static func partCT5(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2, let benchy = app.objects.last?.id else {
            for s in t5Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core runs the plate menu" : "fixtures missing") }
            return
        }
        vc.win.processObjectsMode = true   // D55: the object list shows under Objects only
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas, vp = canvas.viewport!
        func settle(_ ms: Int = 600) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func on(_ plate: Int) -> [Int] { app.objects.filter { $0.plate == plate }.map(\.id) }
        func undo(until done: () -> Bool) async {
            for _ in 0..<6 where !done() { app.undo(); try? await Task.sleep(for: .milliseconds(500)) }
        }
        // Two plates, Benchy alone on plate 2 (index 1): the plate menu then acts on a plate that is not the first.
        let addedPlate = app.plates.count < 2
        if addedPlate { app.addPlate(); _ = await wait(4) { app.plates.count >= 2 } }
        let home = app.objects.last?.plate ?? 0
        if home != 1 {
            app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
            app.moveSelection(toPlate: 1); _ = await wait(5) { app.objects.last?.plate == 1 }
        }
        let plate0 = on(0), plate1 = on(1)

        if want("t5-delete-all") {
            // Plate 2 ▸ Delete All: only plate 2 is emptied; one undo brings it back.
            vc.actions.plateMenu(1, "plate:delete_all")
            let emptied = await wait(5) { on(1).isEmpty }
            let kept = on(0).count == plate0.count
            await undo { on(1).count == plate1.count }
            check("t5-delete-all", !plate1.isEmpty && emptied && kept && on(1).count == plate1.count,
                  "plate 2 had \(plate1.count) object(s): emptied \(emptied), plate 1 kept \(plate0.count) \(kept); undone to \(on(1).count)")
        }

        if want("t5-add-on-plate") {
            // Plate 2 ▸ Add Primitive ▸ Cube: the cube lands on plate 2 (the menu makes that plate current first).
            let n0 = app.objects.count
            vc.actions.plateMenu(1, "add:invalid:Cube")
            let added = await wait(6) { app.objects.count == n0 + 1 }
            let where_ = app.objects.last?.plate ?? -1
            await undo { app.objects.count == n0 }
            check("t5-add-on-plate", added && where_ == 1 && app.objects.count == n0,
                  "Cube added \(added) on plate index \(where_) (want 1); undone to \(app.objects.count) object(s)")
        }

        if want("t5-fix-all") {
            // Modify ▸ Fix All (this plate) and Fix All Plates run the core's repair without an error.
            _ = await app.run("plate.select", ["plate": 1])
            let one = await app.menuRun("plate:fix_all", [:]), all = await app.menuRun("plate:fix_all_plates", [:])
            let notes = [one, all].map { r in r.map { JSON.string($0, "notice") } ?? "error" }
            check("t5-fix-all", one != nil && all != nil && app.objects.count == plate0.count + plate1.count,
                  "Fix All \(notes[0].isEmpty ? "ok" : notes[0]); Fix All Plates \(notes[1].isEmpty ? "ok" : notes[1]); \(app.objects.count) object(s)")
        }

        if want("t5-replace-all"), let models = app.drive.folder(.models) {
            // Replace all with 3D files: a box imported from Models, then a folder holding a tetrahedron of the same
            // name. The core replaces that volume (4 facets) and skips the fixtures (not in the folder).
            let fm = FileManager.default
            let doc = models.appendingPathComponent("t5-replace.stl")
            let dir = fm.temporaryDirectory.appendingPathComponent("t5-replace-dir")
            try? fm.removeItem(at: dir); try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try? Self.boxSTL(20, 20, 20).write(to: doc, atomically: true, encoding: .utf8)
            let v = ["0 0 0", "20 0 0", "0 20 0", "0 0 20"]
            let tetra = "solid t\n" + [[0, 2, 1], [0, 1, 3], [0, 3, 2], [1, 2, 3]].map { f in
                "facet normal 0 0 0\n outer loop\n" + f.map { "  vertex \(v[$0])\n" }.joined() + " endloop\nendfacet\n"
            }.joined() + "endsolid t\n"
            try? tetra.write(to: dir.appendingPathComponent("t5-replace.stl"), atomically: true, encoding: .utf8)
            let n0 = app.objects.count
            _ = await app.importFiles([doc]); _ = await wait(10) { app.objects.count == n0 + 1 }
            let idx = app.objects.last?.id ?? -1, before = app.objects.last?.facets ?? 0
            app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }
            await vc.replaceFrom(dir, all: true)
            let replaced = await wait(6) { app.objects.first { $0.id == idx }?.facets == 4 }
            let report = app.alert?.message ?? ""
            // The report is a real UIAlertController: close it as OK does. Clearing app.alert alone leaves it on
            // screen, and the next step's finger then lands on the alert instead of the canvas.
            let shown = await wait(3) { vc.topPresenter is UIAlertController }
            if shown { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } } else { app.alert = nil }
            await undo { app.objects.count == n0 }
            if app.objects.count > n0 { app.select(object: idx); app.deleteSelected(); _ = await wait(4) { app.objects.count == n0 } }
            try? fm.removeItem(at: dir); try? fm.removeItem(at: doc)
            try? fm.removeItem(at: fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Replace"))
            check("t5-replace-all", replaced && report.contains("✔") && shown && app.objects.count == n0,
                  "report shown \(shown); box \(before) facets → \(app.objects.first { $0.id == idx }?.facets ?? -1) replaced \(replaced); report: \(report.replacingOccurrences(of: "\n", with: " | ")); back to \(app.objects.count) object(s)")
        }

        if want("t5-replace"), let models = app.drive.folder(.models) {
            // Replace 3D file (the object menu's More, 2.5.1 Plater::priv::replace_with_stl): enabled for one object and
            // no longer greyed as "Not built yet"; its menu.run asks the app for a file ({ui: "replace"}); the picked
            // tetrahedron replaces the box's mesh (4 facets), the object count stays; one undo brings the box back.
            let fm = FileManager.default
            let doc = models.appendingPathComponent("t5-replace-one.stl")
            let tetraURL = fm.temporaryDirectory.appendingPathComponent("t5-replace-one-tetra.stl")
            try? Self.boxSTL(20, 20, 20).write(to: doc, atomically: true, encoding: .utf8)
            let v = ["0 0 0", "20 0 0", "0 20 0", "0 0 20"]
            let tetra = "solid t\n" + [[0, 2, 1], [0, 1, 3], [0, 3, 2], [1, 2, 3]].map { f in
                "facet normal 0 0 0\n outer loop\n" + f.map { "  vertex \(v[$0])\n" }.joined() + " endloop\nendfacet\n"
            }.joined() + "endsolid t\n"
            try? tetra.write(to: tetraURL, atomically: true, encoding: .utf8)
            let n0 = app.objects.count
            _ = await app.importFiles([doc]); _ = await wait(10) { app.objects.count == n0 + 1 }
            let idx = app.objects.last?.id ?? -1, before = app.objects.last?.facets ?? 0
            func facets() -> Int { app.objects.first { $0.id == idx }?.facets ?? -1 }
            app.select(object: idx); _ = await wait(3) { app.selection == [idx] }
            func find(_ items: [[String: Any]], _ id: String) -> [String: Any]? {
                for n in items {
                    if JSON.string(n, "id") == id { return n }
                    if let c = find(JSON.array(n, "children"), id) { return c }
                }
                return nil
            }
            let item = find(await app.menuItems(), "replace")
            let enabled = item.map { JSON.bool($0, "enabled") } ?? false
            let built = !MainViewController.menuItemNotBuilt("replace") && !MainViewController.menuItemNotBuilt("replace_all")
            let asks = JSON.string(await app.menuRun("replace"), "ui") == "replace"
            await vc.replaceFrom(tetraURL, all: false)
            let replaced = await wait(6) { facets() == 4 }
            let kept = app.objects.count == n0 + 1
            await undo { facets() == before }
            let afterUndo = facets(), undone = afterUndo == before
            await undo { app.objects.count == n0 }
            if app.objects.count > n0 { app.select(object: idx); app.deleteSelected(); _ = await wait(4) { app.objects.count == n0 } }
            try? fm.removeItem(at: doc); try? fm.removeItem(at: tetraURL)
            try? fm.removeItem(at: models.appendingPathComponent(tetraURL.lastPathComponent))   // the copy a replacement keeps in Models
            check("t5-replace", item != nil && enabled && built && asks && replaced && kept && undone && app.objects.count == n0,
                  "menu item \(item.map { JSON.string($0, "label") } ?? "missing") enabled \(enabled), built \(built); menu.run asks for a file \(asks); "
                  + "box \(before) facets → \(replaced ? 4 : facets()) replaced \(replaced), objects kept \(kept); undo → \(afterUndo) \(undone); "
                  + "back to \(app.objects.count) object(s)")
        }

        if want("t5-plate-rows") {
            // The object list's plate rows (2.5.1 ObjectDataViewModel's plate nodes): a row per plate titled as the core's
            // list_name, each plate's objects under its row; a tap on plate 2's row makes it current with nothing
            // selected (ObjectList: select_plate, deselect_all); its chevron folds the plate's objects away and back.
            vc.win.sidebarShown = true
            vc.win.collapsedPlates.removeAll()
            var notes: [String] = [], ok = true
            func note(_ good: Bool, _ text: String) { ok = ok && good; notes.append(text + (good ? "" : " ✗")) }
            func f(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
            let st = await app.run("project.state") ?? [:]
            let coreNames = JSON.array(st, "plates").map { JSON.string($0, "list_name") }
            let titles = app.plates.map(\.listTitle)
            FlowTargets.shared.scrollIntoView("plate-row-0")
            let rows = await wait(4) { f("plate-row-0") != nil && f("plate-row-1") != nil }
            note(rows && titles == coreNames && titles.count >= 2, "rows \(rows): [\(titles.joined(separator: ", "))], core [\(coreNames.joined(separator: ", "))]")
            // Each object's row lies between its plate's row and the next plate's.
            var placed: [String] = [], grouped = true
            let tops = app.plates.map { f("plate-row-\($0.id)")?.minY ?? -1 }
            for o in app.objects where o.group >= 0 && o.group < tops.count {
                guard let r = f("object-\(o.id)") else { grouped = false; placed.append("\(o.name) no row"); continue }
                let below = r.minY > tops[o.group], above = o.group + 1 >= tops.count || tops[o.group + 1] < 0 || r.minY < tops[o.group + 1]
                if !(below && above) { grouped = false }
                placed.append("\(o.name) under plate \(o.group + 1) \(below && above)")
            }
            note(grouped && !placed.isEmpty, placed.joined(separator: ", "))
            // A tap on plate 2's row.
            let o0 = on(0).first ?? benchy
            app.selectPlate(0); app.select(object: o0)
            _ = await wait(3) { app.selection == [o0] && app.currentPlate == 0 }
            let tapped = FlowTargets.shared.activate("plate-row-1")
            let current = await wait(4) { app.currentPlate == 1 && app.selection.isEmpty }
            note(tapped && current, "plate 2's row tapped \(tapped): current plate \(app.currentPlate + 1), selection \(app.selection.count)")
            await screen("t5-plate-rows")
            // Fold and unfold plate 2 (Benchy's).
            let fold1 = FlowTargets.shared.activate("plate-fold-1")
            let folded = await wait(4) { vc.win.collapsedPlates.contains(1) && f("object-\(benchy)") == nil }
            let fold2 = FlowTargets.shared.activate("plate-fold-1")
            let unfolded = await wait(4) { !vc.win.collapsedPlates.contains(1) && f("object-\(benchy)") != nil }
            note(fold1 && fold2 && folded && unfolded, "plate 2 folded \(folded) (Benchy's row hidden), unfolded \(unfolded)")
            app.selectPlate(0)
            check("t5-plate-rows", ok, notes.joined(separator: "; "))
        }

        if want("t5-drag-across") {
            // A real finger drags Benchy from plate 2 onto plate 1's empty bed: Benchy then belongs to plate 1.
            app.deselectAll(); canvas.setView("top"); canvas.zoom(to: "all"); await settle(900)
            let bd = canvas.bounds
            var from: CGPoint?, to: CGPoint?, bed0: [CGPoint] = [], hull: [CGPoint] = []
            for y in stride(from: bd.minY + 20, to: bd.maxY - 20, by: 8) { for x in stride(from: bd.minX + 20, to: bd.maxX - 20, by: 8) {
                let k = vp.pickAt(x: x, y: y)
                if JSON.string(k, "kind") == "object", JSON.int(k, "obj", -1) == benchy { hull.append(CGPoint(x: x, y: y)) }
                if JSON.string(k, "kind") != "object", JSON.int(k, "bed_plate", -1) == 0, k["plate_icon"] == nil { bed0.append(CGPoint(x: x, y: y)) }
            } }
            // Benchy's point nearest the middle of its points (not an edge, where a pixel of drift misses it)
            if !hull.isEmpty {
                let m = CGPoint(x: hull.map(\.x).reduce(0, +) / CGFloat(hull.count), y: hull.map(\.y).reduce(0, +) / CGFloat(hull.count))
                from = hull.min { hypot($0.x - m.x, $0.y - m.y) < hypot($1.x - m.x, $1.y - m.y) }
            }
            // plate 1's bed centre (the middle of the points that pick its bed), clear of the block at its centre
            if !bed0.isEmpty {
                let xs = bed0.map(\.x).sorted(), ys = bed0.map(\.y).sorted()
                let c = CGPoint(x: xs[xs.count / 2], y: ys[ys.count / 2])
                to = bed0.filter { abs($0.y - c.y) < 6 }.min { abs($0.x - (c.x - (xs.last! - xs.first!) / 4)) < abs($1.x - (c.x - (xs.last! - xs.first!) / 4)) }
            }
            var moved = false, busyMoved = false, back = false, landed = "-", kinds: [String] = []
            let router = canvas.router!
            let clear = await wait(3) { vc.presentedViewController == nil }
            if let a = from, let b = to {
                // where the finger lands: the canvas, or something over it (an alert left by an earlier step)
                if let w = canvas.window {
                    landed = w.hitTest(canvas.convert(a, to: w), with: nil).map { $0.isDescendant(of: canvas) ? "canvas" : String(describing: type(of: $0)) } ?? "nothing"
                }
                await SyntheticTouch(canvas).drag(0, from: a, to: b, steps: 16)
                moved = await wait(5) { app.objects.last?.plate == 0 }
                kinds.append(router.lastDragKind)
                await undo { app.objects.last?.plate == 1 }
                back = app.objects.last?.plate == 1
                // The same drag while the core's engine lock is busy (a background call holds it): drag_start then
                // refuses an unselected object. The router must retry the grab, not turn the camera. The refusal is
                // made on purpose, since a script cannot hit that window (it is how the merge runs failed).
                app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }; await settle(300)
                router.refuseNextDragStart = true
                await SyntheticTouch(canvas).drag(0, from: a, to: b, steps: 16)
                router.refuseNextDragStart = false
                busyMoved = await wait(5) { app.objects.last?.plate == 0 }
                kinds.append(router.lastDragKind)
                await undo { app.objects.last?.plate == 1 }
                back = back && app.objects.last?.plate == 1
            }
            check("t5-drag-across", moved && busyMoved && back && landed == "canvas",
                  "nothing presented \(clear); finger on \(landed); drags \(kinds.joined(separator: ", ")) (2nd: first grab refused as busy), moved \(moved) \(busyMoved); Benchy at \(from.map { "\(Int($0.x)),\(Int($0.y))" } ?? "not found") dragged to plate 1's bed \(to.map { "\(Int($0.x)),\(Int($0.y))" } ?? "not found"): on plate index \(moved ? 0 : app.objects.last?.plate ?? -1), undone \(back)")
        }

        if want("t8-drop-files"), let fixture = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures") {
            // T8: a file dropped on the window (the main view's UIDropInteraction) is imported. The drop session's item
            // provider is built from a file, as Files hands one over; canHandle accepts its type.
            let fm = FileManager.default, file = fm.temporaryDirectory.appendingPathComponent("t8-dropped.stl")
            try? fm.removeItem(at: file); try? fm.copyItem(at: fixture, to: file)
            let installed = vc.view.interactions.contains { $0 is UIDropInteraction }
            let provider = NSItemProvider(contentsOf: file)
            // Files names a dragged item (no extension); NSItemProvider(contentsOf:) leaves it nil on iOS 27
            provider?.suggestedName = "t8-dropped"
            let accepts = provider.map { p in p.registeredTypeIdentifiers.contains { t in
                MainViewController.dropTypes.contains { UTType(t)?.conforms(to: UTType($0) ?? .data) == true } } } ?? false
            let n0 = app.objects.count
            if let provider { vc.importDropped([provider]) }
            let added = await wait(10) { app.objects.count == n0 + 1 }
            let name = app.objects.last?.name ?? ""
            await undo { app.objects.count == n0 }
            try? fm.removeItem(at: file)
            check("t8-drop-files", installed && accepts && added && name.contains("t8-dropped") && app.objects.count == n0,
                  "drop interaction on the window \(installed); type accepted \(accepts) (\(provider?.registeredTypeIdentifiers ?? [])); imported \(added) as \"\(name)\"; undone to \(app.objects.count)")
        }

        // Back to the fixtures' layout: Benchy home, the added plate removed.
        if home != 1 {
            app.select(object: benchy); app.moveSelection(toPlate: home); _ = await wait(5) { app.objects.last?.plate == home }
        }
        if addedPlate, app.plates.count > 1, on(1).isEmpty { app.deletePlate(1); _ = await wait(4) { app.plates.count == 1 } }
        app.deselectAll()
        canvas.zoom(to: "plate"); await settle()
    }
}

import UIKit

/// T56 (Preview basics, 2.5.1 Plater::priv::on_select_preview / select_plate / IMSlider):
/// - t56-auto-slice: a plate whose result went stale (a cube added) is sliced on entering Preview; leaving and
///   entering again with a valid result only shows it (no new slice).
/// - t56-plate-switch: in Preview, an empty new plate shows no toolpaths and starts no slice; back on the sliced plate
///   its result shows again with the same layers, no slice.
/// - t56-slider: the vertical slider spans every layer (range 0…n−1) and its labels are 2.5.1 IMSlider::get_label:
///   number = index + 1, height "%.2f" of the layer Z, as the core's preview.info sends them.
/// - t56-moved-plate (core c04a4df): a sliced plate that `plate.add` moves (4 -> 5 plates: the columns change, plate 3
///   moves) keeps its result until it is selected (2.5.1 create_plate applies only the new plate); selecting it in
///   Preview makes it unsliced (select_plate applies its print: the instance shift changed) and Preview slices it again.
///   Own state: trailing empty plates dropped, plates added to 4, a cube on plate 3; all put back afterwards. The
///   re-slice is read from the slice counters (a small plate slices faster than a poll).
extension ScriptedFlow {
    static let t56Steps = ["t56-auto-slice", "t56-plate-switch", "t56-slider", "t56-moved-plate"]

    static func partCT56(_ vc: MainViewController) async {
        let app = vc.app
        guard !app.engine.isMock, app.hasObjects else {
            for s in t56Steps where want(s) { check(s, app.engine.isMock, app.engine.isMock ? "mock engine: slicing is the core's" : "fixtures missing") }
            return
        }
        vc.win.gizmo = nil
        func sliced() async -> Bool {
            _ = await wait(3) { app.slice.isRunning }
            let done = await wait(300) { !app.slice.isRunning && app.plateSliced }
            let loaded = await wait(30) { app.preview.loaded && !app.preview.layers.isEmpty }
            return done && loaded
        }
        if want("t56-auto-slice") {
            var notes: [String] = []
            vc.win.tab = .prepare
            let n0 = app.objects.count
            _ = await app.run("object.add_shape", ["shape": "Cube"])
            let added = await wait(8) { app.objects.count == n0 + 1 }
            let stale = await wait(4) { !app.plateSliced }
            vc.win.tab = .preview
            let started = await wait(5) { app.slice.isRunning }
            let done = await sliced()
            notes.append("cube added \(added), result stale \(stale); Preview: slice started \(started), done \(done) (\(app.preview.layers.count) layers)")
            vc.win.tab = .prepare
            try? await Task.sleep(for: .milliseconds(500))
            vc.win.tab = .preview
            let again = await wait(3) { app.slice.isRunning }
            let shown = await wait(10) { app.preview.loaded && !app.preview.layers.isEmpty }
            notes.append("Preview again with a valid result: new slice \(again), shown \(shown)")
            vc.win.tab = .prepare
            if let id = app.objects.last?.id, added {
                app.select(object: id); _ = await wait(3) { app.selection == [id] }
                app.deleteSelected(); _ = await wait(4) { app.objects.count == n0 }
            }
            app.deselectAll()
            check("t56-auto-slice", added && stale && started && done && !again && shown && app.objects.count == n0, notes.joined(separator: "; "))
        }
        if want("t56-plate-switch") || want("t56-slider") {
            vc.win.tab = .preview
            var ready = false
            if app.plateSliced { ready = await wait(10) { app.preview.loaded && !app.preview.layers.isEmpty } } else { ready = await sliced() }
            let p0 = app.currentPlate, c0 = app.plateCount, layers0 = app.preview.layers.count
            if want("t56-slider") {
                let s = app.preview.slider, l = app.preview.layers, n = l.count
                let numbersOK = s.numbers == Array(1...max(n, 1)) && n > 0
                let heightsOK = s.heights == l.map { String(format: "%.2f", $0) }
                let i = await app.run(Cmd.previewInfo, ["plate": p0]) ?? [:]
                let coreSlider = JSON.dict(i, "slider")
                let sameAsCore = (coreSlider["heights"] as? [String] ?? []) == s.heights
                let rangeOK = app.preview.range == 0...max(n - 1, 0)
                check("t56-slider", ready && numbersOK && heightsOK && sameAsCore && rangeOK,
                      "\(n) layers: numbers 1…n \(numbersOK) (\(s.numbers.first ?? -1)…\(s.numbers.last ?? -1)), heights %.2f \(heightsOK) (\(s.heights.first ?? "-")…\(s.heights.last ?? "-")), same as preview.info \(sameAsCore); range \(app.preview.range) full \(rangeOK)")
            }
            if want("t56-plate-switch") {
                var notes: [String] = ["plate \(p0 + 1) ready \(ready), \(layers0) layers"]
                app.addPlate()
                let addedPlate = await wait(5) { app.plateCount == c0 + 1 }
                app.selectPlate(c0)
                let onNew = await wait(5) { app.currentPlate == c0 }
                let sliceOnEmpty = await wait(3) { app.slice.isRunning }
                try? await Task.sleep(for: .milliseconds(500))
                let emptyShown = app.preview.layers.isEmpty
                notes.append("new plate \(addedPlate) current \(onNew): slice \(sliceOnEmpty), no toolpaths \(emptyShown)")
                app.selectPlate(p0)
                let back = await wait(5) { app.currentPlate == p0 }
                let sliceBack = await wait(3) { app.slice.isRunning }
                let shownBack = await wait(10) { app.preview.loaded && app.preview.layers.count == layers0 }
                notes.append("back on plate \(p0 + 1) \(back): slice \(sliceBack), same \(layers0) layers \(shownBack)")
                if !shownBack {   // app or core: what the app holds, and what the core answers for that plate now
                    let r = (try? await app.engine.call(Cmd.previewInfo, ["plate": p0])) ?? [:]
                    notes.append("diag: app loaded \(app.preview.loaded) \(app.preview.layers.count) layers, plateSliced \(app.plateSliced), plates sliced \(app.plates.map(\.sliced)); "
                                 + "core preview.info plate \(p0): loaded \(JSON.bool(r, "loaded")) keys \(r.keys.sorted().prefix(12)) layers \(JSON.array(r, "layers").count)")
                }
                if addedPlate { app.deletePlate(c0); _ = await wait(5) { app.plateCount == c0 } }
                check("t56-plate-switch", ready && addedPlate && onNew && !sliceOnEmpty && emptyShown && back && !sliceBack && shownBack && app.plateCount == c0,
                      notes.joined(separator: "; "))
            }
            vc.win.tab = .prepare
        }
        if want("t56-moved-plate") {
            var notes: [String] = []
            vc.win.tab = .prepare
            app.deselectAll()
            let c0 = app.plateCount, n0 = app.objects.count, mp = 2
            // Own state: earlier groups may leave extra plates; drop the trailing empty ones (the layout then has
            // only the plates that hold objects), add plates up to 4; the count is put back to c0 afterwards.
            for i in stride(from: app.plateCount - 1, through: 1, by: -1) where !app.objects.contains(where: { $0.plate >= i }) {
                let c = app.plateCount
                app.deletePlate(i)
                if !(await wait(4) { app.plateCount < c }) { break }
            }
            let c1 = app.plateCount
            for _ in 0..<6 where app.plateCount < 4 {
                let c = app.plateCount
                app.addPlate()
                if !(await wait(4) { app.plateCount > c }) { break }
            }
            let four = app.plateCount == 4
            app.selectPlate(mp)
            let onMoved = await wait(4) { app.currentPlate == mp }
            _ = await app.run("object.add_shape", ["shape": "Cube"])
            let cube = await wait(8) { app.objects.count == n0 + 1 && app.objects.last?.plate == mp }
            notes.append("plates \(c0) (\(c1) without empty ones) -> 4 \(four), cube on plate \(mp + 1) \(cube) (current \(onMoved))")
            vc.win.tab = .preview
            let slicedMoved = await sliced() && app.currentPlate == mp
            let origin0 = app.plates.indices.contains(mp) ? app.plates[mp].origin : []
            app.selectPlate(1)   // an empty plate that keeps its place (column 1, row 0)
            _ = await wait(4) { app.currentPlate == 1 }
            app.addPlate()
            let five = await wait(5) { app.plateCount == 5 }
            let origin1 = app.plates.indices.contains(mp) ? app.plates[mp].origin : []
            let moved = !origin0.isEmpty && origin0 != origin1
            let keptFlag = await wait(3) { app.plates.indices.contains(mp) && app.plates[mp].sliced }
            let info = (try? await app.engine.call(Cmd.previewInfo, ["plate": mp])) ?? [:]
            let st = (try? await app.engine.call(Cmd.projectState)) ?? [:]
            let corePlates = JSON.array(st, "plates")
            let coreSliced = corePlates.indices.contains(mp) && JSON.bool(corePlates[mp], "sliced")
            let keptCore = coreSliced && JSON.bool(info, "loaded")
            notes.append("sliced \(slicedMoved); add -> 5 plates \(five), current \(app.currentPlate + 1), plate \(mp + 1) moved \(moved) "
                         + "(\(origin0.map { Int($0) }) -> \(origin1.map { Int($0) })), still sliced \(keptFlag), core: sliced \(coreSliced), preview.info loaded \(JSON.bool(info, "loaded")) (\(JSON.array(info, "layers").count) layers)")
            // A small plate slices in under the poll interval, so the counters decide, not a sampled state:
            // the app sends slice.start on a Preview plate only when the plate has no valid result.
            let sent0 = app.sliceStartsSent, done0 = app.sliceDoneEvents
            app.previewPlate(mp)
            let selected = await wait(5) { app.currentPlate == mp }
            let resliced = await wait(5) { app.sliceStartsSent > sent0 }
            let unsliced = resliced || !app.plateSliced
            _ = await wait(300) { app.sliceDoneEvents > done0 && !app.slice.isRunning }
            let done = await wait(30) { app.plateSliced && app.preview.loaded && !app.preview.layers.isEmpty }
            notes.append("select plate \(mp + 1) in Preview \(selected): unsliced \(unsliced), slice again \(resliced), done \(done) (\(app.preview.layers.count) layers)")
            vc.win.tab = .prepare
            if cube, let id = app.objects.last?.id {
                app.select(object: id); _ = await wait(3) { app.selection == [id] }
                app.deleteSelected(); _ = await wait(4) { app.objects.count == n0 }
            }
            app.deselectAll()
            for i in stride(from: app.plateCount - 1, through: c0, by: -1) where !app.objects.contains(where: { $0.plate == i }) {
                let c = app.plateCount
                app.deletePlate(i)
                _ = await wait(4) { app.plateCount < c }
            }
            for _ in 0..<6 where app.plateCount < c0 {
                let c = app.plateCount
                app.addPlate()
                if !(await wait(4) { app.plateCount > c }) { break }
            }
            app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 }
            check("t56-moved-plate", four && cube && slicedMoved && five && moved && keptFlag && keptCore && selected && unsliced && resliced && done
                  && app.plateCount == c0 && app.objects.count == n0, notes.joined(separator: "; "))
        }
    }
}

import UIKit

/// D61: several items' process settings edited together in the sidebar's Objects mode (2.5.4 TabPrintModel with more
/// than one config).
/// - d61-objects: two objects' rows selected: what they agree on is shown, a number, a list and a switch they differ in are
///   blank or half set; a typed value, a tap on the switch, an arrow and Reset all go to both, each as one undo step.
/// - d61-typing: a value still being typed when ⌘ adds the second object's row goes to the first object only.
/// - d61-parts: two modifiers of one object together, the object left alone; with an object's row selected too, the object.
/// - d61-ranges: two height ranges together, with their layer height blank where it differs.
/// Own state: the objects' settings, the modifiers and the ranges are removed again.
extension ScriptedFlow {
    static let d61Steps = ["d61-objects", "d61-typing", "d61-parts", "d61-ranges"]

    static func partCD61(_ vc: MainViewController) async {
        let app = vc.app
        guard !app.engine.isMock, app.objects.count > 1 else {
            for s in d61Steps where want(s) { check(s, app.engine.isMock, "mock engine or fewer than two objects") }
            return
        }
        let a = app.objects[0], b = app.objects[1]
        await app.settings.load(.print)
        let mode0 = app.settings.mode
        if mode0 != "expert" { app.settings.setMode("expert"); await app.settings.modeTask?.value }
        vc.win.tab = .prepare; vc.win.gizmo = nil; vc.win.sidebarShown = true; vc.win.processObjectsMode = true
        defer { TouchModifiers.override = nil }
        let ta = SettingsTarget(obj: a.id, vol: nil, title: a.name), tb = SettingsTarget(obj: b.id, vol: nil, title: b.name)
        func on(_ id: String) -> Bool { vc.view.window.map { FlowTargets.shared.isDrawn(id, in: $0) } ?? false }
        func own(_ t: SettingsTarget) async -> Set<String> { Set(await app.objconfig(Cmd.objconfigGet, t)?["sys_diff"] as? [String] ?? []) }
        func value(_ t: SettingsTarget, _ k: String) async -> String { "\(JSON.dict(await app.objconfig(Cmd.objconfigGet, t) ?? [:], "values")[k] ?? "-")" }
        func put(_ t: SettingsTarget, _ k: String, _ v: String) async { _ = await app.objconfig(Cmd.objconfigSet, t, ["key": k, "value": v]) }
        func clear() async {
            for t in [ta, tb] { _ = await app.objconfig(Cmd.objconfigReset, t, ["key": "", "all": true]) }
            app.itemSettingsChanged()
            _ = await app.run(Cmd.projectState)
        }
        func shown(_ n: Int) async -> SettingsStore? {
            func now() -> SettingsStore? { SettingsStore.shownItem?.item.map { $0.all.count == n } == true ? SettingsStore.shownItem : nil }
            _ = await wait(6) { now()?.states[.print] != nil }
            try? await Task.sleep(for: .milliseconds(500))
            return now()
        }
        func text(_ k: String) -> String { settingField(k, vc)?.text ?? "none" }
        func field(_ s: SettingsStore, _ k: String) -> SettingsStore.Field? {
            (s.pages[.print] ?? []).flatMap(\.groups).flatMap(\.lines).flatMap(\.fields).first { $0.key == k }
        }
        func pick(_ rows: [ListRow]) async {
            for (i, r) in rows.enumerated() { _ = await app.listSelect(r, order: rows, mods: i == 0 ? [] : .command) }
        }
        await clear()

        if want("d61-objects") {
            var ok = false, note = "no editor"
            await put(ta, "wall_loops", "5"); await put(tb, "wall_loops", "7")
            await put(ta, "enable_support", "1"); await put(tb, "enable_support", "0")
            await put(ta, "sparse_infill_pattern", "gyroid"); await put(tb, "sparse_infill_pattern", "cubic")
            await put(ta, "sparse_infill_density", "33%"); await put(tb, "sparse_infill_density", "33%")
            _ = await app.run(Cmd.projectState)
            await pick([.object(a.id)])
            // The second row by its tap with ⌘ held.
            TouchModifiers.override = .command
            _ = FlowTargets.shared.activate("object-\(b.id)")
            TouchModifiers.override = nil
            if let s = await shown(2) {
                _ = await wait(4) { settingField("wall_loops", vc) != nil && on("mixed-enable_support") }
                let title = s.item?.title == "2 objects" && s.item?.objs == [a.id, b.id]
                let blank = text("wall_loops") == "" && on("mixed-enable_support")
                    && field(s, "sparse_infill_pattern").map { s.shownValue(.print, $0) } == ""
                let agree = text("sparse_infill_density") == "33%" && on("reset-sparse_infill_density") && on("reset-wall_loops")
                if let w = vc.view.window { _ = await FlowTargets.shared.reveal("mixed-enable_support", in: w) }
                await screen("d61-objects-mixed")
                let typed = await typeSetting("wall_loops", "6", vc)
                let both = await [value(ta, "wall_loops"), value(tb, "wall_loops")]
                let follows = await wait(4) { text("wall_loops") == "6" }
                app.undo()
                let undone = await wait(5) { text("wall_loops") == "" }
                let before = await [value(ta, "wall_loops"), value(tb, "wall_loops")]
                // The lower of the two values typed: still a change, as the second object has another one.
                let typed2 = await typeSetting("wall_loops", "5", vc)
                let five = await [value(ta, "wall_loops"), value(tb, "wall_loops")]
                _ = FlowTargets.shared.activate("mixed-enable_support")
                let set = await wait(4) { !on("mixed-enable_support") }
                let support = await [value(ta, "enable_support"), value(tb, "enable_support")]
                await screen("d61-objects-set")
                _ = FlowTargets.shared.activate("reset-wall_loops")
                let reset = await wait(4) { !on("reset-wall_loops") }
                let ownA = await own(ta), ownB = await own(tb)
                let gone = !ownA.contains("wall_loops") && !ownB.contains("wall_loops") && ownA.contains("sparse_infill_pattern") && ownB.contains("sparse_infill_pattern")
                _ = FlowTargets.shared.activate("settings-revert-all-print")
                _ = await wait(4) { !on("settings-revert-all-print") }
                let none = await [own(ta), own(tb)] == [[], []]
                app.undo()
                _ = await wait(5) { on("settings-revert-all-print") }
                let restored = await [own(ta), own(tb)] == [ownA, ownB]
                ok = title && blank && agree && both == ["6", "6"] && follows && undone && before == ["5", "7"] && five == ["5", "5"]
                    && set && support[0] == support[1] && reset && gone && none && restored
                note = "\(s.item?.title ?? "-") \(title), blank where they differ \(blank), shared value shown \(agree); \(typed): \(both), shown \(follows); one undo \(undone) \(before); \(typed2): \(five); switch tapped \(set) \(support); arrow \(reset) \(gone); Reset all \(none), one undo \(restored)"
            } else { note = "not both shown (\(SettingsStore.shownItem?.item?.id ?? "-"), list \(app.listSelection.map(\.kind)))" }
            await clear()
            check("d61-objects", ok, note)
        }

        if want("d61-typing") {
            var ok = false, note = "no editor"
            await pick([.object(a.id)])
            if await shown(1) != nil {
                let before = await value(tb, "wall_loops")
                let open = await typeSetting("wall_loops", "9", vc, leave: false)
                TouchModifiers.override = .command
                _ = FlowTargets.shared.activate("object-\(b.id)")
                TouchModifiers.override = nil
                let two = await shown(2) != nil
                let blank = await wait(4) { text("wall_loops") == "" }
                let v = await [value(ta, "wall_loops"), value(tb, "wall_loops")]
                ok = two && blank && v == ["9", before]
                note = "\(open), then ⌘ on \(b.name): both shown \(two), blank \(blank), core \(v)"
            }
            await clear()
            check("d61-typing", ok, note)
        }

        if want("d61-parts") {
            var ok = false, note = "no parts"
            app.select(object: a.id)
            _ = await wait(3) { app.selection == [a.id] }
            func parts() -> [PartItem] { app.objects.first { $0.id == a.id }?.parts ?? [] }
            let n0 = parts().count
            for i in 1...2 {
                app.addPart(obj: a.id, type: "modifier", shape: "Cube")
                _ = await wait(6) { parts().count == n0 + i }
            }
            let new = parts().suffix(2).map(\.id)
            if parts().count == n0 + 2 {
                let one = SettingsTarget(obj: a.id, vol: new[0], title: ""), two = SettingsTarget(obj: a.id, vol: new[1], title: "")
                let object = await value(ta, "wall_loops")
                await put(one, "wall_loops", "4")
                await pick(new.map { .part(a.id, $0) })
                if let s = await shown(2) {
                    let blank = await wait(4) { text("wall_loops") == "" }
                    let region = !on("wiki-layer_height") && s.item?.vol != nil
                    await screen("d61-parts")
                    let typed = await typeSetting("wall_loops", "8", vc)
                    let v = await [value(one, "wall_loops"), value(two, "wall_loops"), value(ta, "wall_loops")]
                    // The object's row with a part's: the desktop shows the object alone.
                    let mixedRows = app.listSelection
                    app.listSelection = [.object(b.id), .part(a.id, new[0])]
                    let objectWins = app.settingsTarget == tb
                    app.listSelection = mixedRows
                    ok = blank && region && v == ["8", "8", object] && objectWins
                    note = "\(s.item?.title ?? "-"): blank \(blank), part options only \(region); \(typed): \(v); an object's row wins \(objectWins)"
                } else { note = "not both shown (\(SettingsStore.shownItem?.item?.id ?? "-"), list \(app.listSelection.map(\.kind)))" }
            }
            for id in new.reversed() where parts().count > n0 {
                let n = parts().count
                app.deletePart(obj: a.id, vol: id)
                _ = await wait(6) { parts().count == n - 1 }
            }
            await clear()
            check("d61-parts", ok, note)
        }

        if want("d61-ranges") {
            var ok = false, note = "no ranges"
            app.select(object: a.id)
            _ = await wait(3) { app.selection == [a.id] }
            func ranges() -> [[Double]] { app.objects.first { $0.id == a.id }?.ranges.map { [$0.min, $0.max] } ?? [] }
            _ = await app.run("layers.add", ["obj": a.id])
            _ = await wait(5) { ranges().count == 1 }
            if let r = ranges().first {
                _ = await app.run("layers.add_after", ["obj": a.id, "range": r])
                _ = await wait(5) { ranges().count == 2 }
            }
            let rs = ranges()
            if rs.count == 2 {
                let t = rs.map { SettingsTarget(obj: a.id, vol: nil, title: "", range: $0) }
                await put(t[0], "layer_height", "0.12"); await put(t[1], "layer_height", "0.16")
                await pick(rs.map { .layer(a.id, $0) })
                if let s = await shown(2) {
                    let blank = await wait(4) { text("layer_height") == "" && on("reset-layer_height") }
                    await screen("d61-ranges")
                    let typed = await typeSetting("layer_height", "0.14", vc)
                    let v = await [value(t[0], "layer_height"), value(t[1], "layer_height")]
                    ok = blank && v == ["0.14", "0.14"]
                    note = "\(s.item?.title ?? "-"): layer height blank \(blank); \(typed): \(v)"
                } else { note = "not both shown (\(SettingsStore.shownItem?.item?.id ?? "-"), list \(app.listSelection.map(\.kind)))" }
            }
            for r in rs { _ = await app.run("layers.delete", ["obj": a.id, "range": r]) }
            _ = await wait(5) { ranges().isEmpty }
            await clear()
            check("d61-ranges", ok, note)
        }

        _ = await app.run(Cmd.projectState)
        vc.win.processObjectsMode = false
        if mode0 != "expert" { app.settings.setMode(mode0); await app.settings.modeTask?.value }
    }
}

import UIKit

/// D60: an item's process settings in the sidebar's Objects mode, as the desktop's Objects tab (2.5.4 TabPrintModel).
/// - d60-object: every option objconfig.get offers has a row, "Frequent" first; a value typed there becomes the object's
///   own (marked, counted, the process preset untouched); its arrow and Reset all attach the global values again.
/// - d60-part: a modifier's row shows its settings, without the object-only options and with the object's value applied.
/// - d60-range: a height range's row shows its settings alone; its layer height is marked only when it differs.
/// - d60-follow: "Flush into this object" has its row; undo and a change made elsewhere reach a field that is being
///   edited, and leaving it sends nothing back; a layer height of 0 is corrected with the desktop's message; the overhang
///   speeds go with their switch.
/// Own state: the object's settings, the modifier and the range are removed again.
extension ScriptedFlow {
    static let d60Steps = ["d60-object", "d60-part", "d60-range", "d60-follow"]

    /// The text field of an option's row in the shown settings.
    static func settingField(_ key: String, _ vc: MainViewController) -> UITextField? {
        guard let w = vc.view.window, let r = FlowTargets.shared.frame("field-\(key)", in: w) else { return nil }
        func all(_ v: UIView) -> [UITextField] { ((v as? UITextField).map { [$0] } ?? []) + v.subviews.flatMap(all) }
        return all(w).first { f in
            let b = f.convert(f.bounds, to: w)
            return abs(b.midY - r.midY) < 8 && b.midX > r.minX && b.midX < r.maxX
        }
    }

    /// Types into an option's row; `leave` false keeps the caret in it.
    static func typeSetting(_ key: String, _ text: String, _ vc: MainViewController, leave: Bool = true) async -> String {
        _ = await wait(4) { settingField(key, vc) != nil }
        FlowTargets.shared.scrollIntoView("field-\(key)")
        try? await Task.sleep(for: .milliseconds(300))
        guard let f = settingField(key, vc), f.becomeFirstResponder() else {
            return "\(key): no field at \(vc.view.window.flatMap { FlowTargets.shared.frame("field-\(key)", in: $0) }.map { "\($0)" } ?? "-")"
        }
        let before = f.text ?? ""
        f.selectAll(nil); f.insertText(text)
        try? await Task.sleep(for: .milliseconds(200))
        if leave { f.resignFirstResponder() }
        try? await Task.sleep(for: .milliseconds(700))
        return "\(key) \(before) → \(text)"
    }

    static func partCD60(_ vc: MainViewController) async {
        let app = vc.app
        guard !app.engine.isMock, let o = app.objects.first else {
            for s in d60Steps where want(s) { check(s, app.engine.isMock, "mock engine or no object") }
            return
        }
        await app.settings.load(.print)
        let mode0 = app.settings.mode
        if mode0 != "expert" { app.settings.setMode("expert"); await app.settings.modeTask?.value }
        vc.win.tab = .prepare; vc.win.gizmo = nil; vc.win.sidebarShown = true; vc.win.processObjectsMode = true
        let object = SettingsTarget(obj: o.id, vol: nil, title: o.name)
        func on(_ id: String) -> Bool { vc.view.window.map { FlowTargets.shared.isDrawn(id, in: $0) } ?? false }
        func own(_ t: SettingsTarget) async -> Set<String> { Set(await app.objconfig(Cmd.objconfigGet, t)?["sys_diff"] as? [String] ?? []) }
        func value(_ t: SettingsTarget, _ k: String) async -> String { "\(JSON.dict(await app.objconfig(Cmd.objconfigGet, t) ?? [:], "values")[k] ?? "-")" }
        func count() -> Int { app.objects.first { $0.id == o.id }?.settings ?? -1 }
        func shown(_ t: SettingsTarget) async -> SettingsStore? {
            _ = await wait(6) { SettingsStore.shownItem?.item?.id == t.id && SettingsStore.shownItem?.states[.print] != nil }
            try? await Task.sleep(for: .milliseconds(500))
            return SettingsStore.shownItem?.item?.id == t.id ? SettingsStore.shownItem : nil
        }
        func type(_ key: String, _ text: String, leave: Bool = true) async -> String { await typeSetting(key, text, vc, leave: leave) }
        /// The options of the shown pages, and those with no row drawn on their page.
        func rows(_ s: SettingsStore) async -> (keys: Set<String>, missing: [String]) {
            var keys: Set<String> = [], missing: [String] = []
            for p in s.shownPages(.print) where p.id != SettingsStore.frequentPage {
                let lines = p.groups.flatMap { s.lines(.print, $0, search: "") }
                if let f = lines.flatMap(\.fields).first { s.jump(to: f.key, .print) }
                _ = await wait(3) { s.jumpedPage[.print] == p.title }
                try? await Task.sleep(for: .milliseconds(500))
                for l in lines {
                    for f in l.fields where s.inMode(f.key) && s.isVisible(.print, f) {
                        keys.insert(f.key)
                        if l.fields.count == 1, !l.isCode, !on("wiki-\(f.key)") { missing.append("\(p.title)/\(f.key)") }
                    }
                }
            }
            return (keys, missing)
        }

        _ = await app.objconfig(Cmd.objconfigReset, object, ["key": "", "all": true])
        app.select(object: o.id)
        _ = await wait(3) { app.selection == [o.id] }

        if want("d60-object") {
            var ok = false, note = "no editor"
            if let s = await shown(object) {
                let first = s.shownPages(.print).first?.title == "Frequent"
                    && ["layer_height", "sparse_infill_density", "wall_loops", "enable_support"].allSatisfy { on("wiki-\($0)") }
                await screen("d60-object-frequent")
                let global = app.settings.states[.print]?.values["wall_loops"].map { "\($0)" } ?? "-"
                let typed = await type("wall_loops", "7")
                let set = await wait(4) { count() == 1 && on("reset-wall_loops") }
                let core = await [own(object) == ["wall_loops"], value(object, "wall_loops") == "7"] == [true, true]
                let marked = PageTabs.drawnModified.isSuperset(of: ["Frequent", "Strength"])
                await app.settings.load(.print)
                let untouched = app.settings.states[.print]?.values["wall_loops"].map { "\($0)" } == global
                await screen("d60-object-own-value")
                _ = FlowTargets.shared.activate("reset-wall_loops")
                let reset = await wait(4) { count() == 0 && !on("reset-wall_loops") }
                let back = await value(object, "wall_loops") == global
                let typed2 = await [type("wall_loops", "8"), type("layer_height", "0.16")].joined(separator: ", ")
                let two = await wait(4) { count() == 2 && on("settings-revert-all-print") }
                _ = FlowTargets.shared.activate("settings-revert-all-print")
                let none = await wait(4) { count() == 0 && !on("settings-revert-all-print") }
                let empty = await own(object).isEmpty
                // Typed without Return, then another object's row: the value goes to the first object, the panel to the second.
                var left = true, leftNote = "one object only"
                if let o2 = app.objects.first(where: { $0.id != o.id }) {
                    let other = SettingsTarget(obj: o2.id, vol: nil, title: o2.name)
                    let before2 = await value(other, "wall_loops")
                    let open = await type("wall_loops", "6", leave: false)
                    _ = FlowTargets.shared.activate("object-\(o2.id)")
                    let follows = await wait(5) { SettingsStore.shownItem?.item?.id == other.id }
                    let kept = await wait(4) { count() == 1 }
                    let v1 = await value(object, "wall_loops"), v2 = await value(other, "wall_loops")
                    _ = FlowTargets.shared.activate("object-\(o.id)")
                    let again = await wait(5) { SettingsStore.shownItem?.item?.id == object.id && settingField("wall_loops", vc)?.text == "6" }
                    left = follows && kept && v1 == "6" && v2 == before2 && again
                    leftNote = "\(open), then \(o2.name)'s row: panel follows \(follows), counted \(kept), core \(v1) and \(v2) (was \(before2)); back: 6 shown \(again)"
                    _ = await app.objconfig(Cmd.objconfigReset, object, ["key": "", "all": true])
                    _ = await app.run(Cmd.projectState)
                }
                // Every option the core allows an object, on the page it has in the Process settings.
                let allowed = Set(s.states[.print]?.values.keys.map { $0 } ?? [])
                let laid = Set((s.pages[.print] ?? []).flatMap(\.groups).flatMap(\.lines).flatMap(\.fields).map(\.key))
                let inProcess = Set((app.settings.pages[.print] ?? []).flatMap(\.groups).flatMap(\.lines).flatMap(\.fields).map(\.key))
                let lost = allowed.intersection(inProcess).subtracting(laid), extra = laid.subtracting(allowed)
                let (keys, missing) = await rows(SettingsStore.shownItem ?? s)
                await screen("d60-object-page")
                ok = first && set && core && marked && untouched && reset && back && two && none && empty && left && lost.isEmpty && extra.isEmpty && missing.isEmpty && keys.count > 100
                note = "pages \(s.shownPages(.print).map(\.title)), Frequent first with its four rows \(first); \(typed): counted and marked \(set), core \(core), page marks \(marked), process preset untouched \(untouched); arrow \(reset), global value back \(back); \(typed2): 2 own \(two), Reset all \(none) \(empty); \(leftNote); \(keys.count) options have a row, not drawn \(missing), left out \(lost.sorted()), not allowed \(extra.sorted())"
            }
            check("d60-object", ok, note)
        }

        if want("d60-part") {
            var ok = false, note = "no part"
            _ = await app.objconfig(Cmd.objconfigSet, object, ["key": "wall_loops", "value": "5"])
            let n0 = o.parts.count
            app.addPart(obj: o.id, type: "modifier", shape: "Cube")
            _ = await wait(6) { (app.objects.first { $0.id == o.id }?.parts.count ?? 0) == n0 + 1 }
            if let p = app.objects.first(where: { $0.id == o.id })?.parts.last, app.objects.first(where: { $0.id == o.id })?.parts.count == n0 + 1 {
                let part = SettingsTarget(obj: o.id, vol: p.id, title: p.name)
                if let s = await shown(part) {
                    let v = s.states[.print]?.values ?? [:]
                    let region = v["layer_height"] == nil && !on("wiki-layer_height") && !on("wiki-enable_support") && on("wiki-wall_loops")
                    let inherits = "\(v["wall_loops"] ?? "-")" == "5" && !on("reset-wall_loops")
                    let typed = await type("wall_loops", "9")
                    let set = await wait(4) { on("reset-wall_loops") }
                    let core = await [own(part) == ["wall_loops"], value(part, "wall_loops") == "9", value(object, "wall_loops") == "5"] == [true, true, true]
                    await screen("d60-part")
                    _ = FlowTargets.shared.activate("reset-wall_loops")
                    let reset = await wait(4) { !on("reset-wall_loops") }
                    let back = await value(part, "wall_loops") == "5"
                    ok = region && inherits && set && core && reset && back
                    note = "\(p.name): \(v.count) options, no object-only ones \(region), the object's 5 walls apply \(inherits); \(typed): own \(set), core \(core); arrow \(reset), 5 again \(back)"
                } else { note = "the part's settings not shown (\(SettingsStore.shownItem?.item?.id ?? "-"), list \(app.listSelection.map(\.kind)))" }
                app.deletePart(obj: o.id, vol: p.id)
                _ = await wait(6) { (app.objects.first { $0.id == o.id }?.parts.count ?? 0) == n0 }
            }
            _ = await app.objconfig(Cmd.objconfigReset, object, ["key": "", "all": true])
            check("d60-part", ok, note)
        }

        if want("d60-range") {
            var ok = false, note = "no range"
            app.select(object: o.id)
            _ = await wait(3) { app.selection == [o.id] }
            _ = await app.run("layers.add", ["obj": o.id])
            _ = await wait(5) { !(app.objects.first { $0.id == o.id }?.ranges.isEmpty ?? true) }
            if let r = app.objects.first(where: { $0.id == o.id })?.ranges.first {
                let range = SettingsTarget(obj: o.id, vol: nil, title: AppModel.rangeName(r), range: [r.min, r.max])
                _ = await app.listSelect(.layer(o.id, [r.min, r.max]), order: [.layer(o.id, [r.min, r.max])], mods: [])
                if let s = await shown(range) {
                    let one = SettingsStore.shownItem === s && on("wiki-layer_height") && !on("wiki-enable_support")
                    let plain = !on("reset-layer_height")
                    let typed = await type("layer_height", "0.12")
                    let set = await wait(4) { on("reset-layer_height") }
                    let core = await value(range, "layer_height") == "0.12"
                    await screen("d60-range")
                    _ = FlowTargets.shared.activate("reset-layer_height")
                    let reset = await wait(4) { !on("reset-layer_height") }
                    let same = await value(range, "layer_height") == value(object, "layer_height")
                    ok = one && plain && set && core && reset && same
                    note = "\(range.title): its own editor \(one), layer height unmarked while equal \(plain); \(typed): marked \(set), core \(core); arrow \(reset), the object's again \(same)"
                } else { note = "the range's settings not shown (\(SettingsStore.shownItem?.item?.id ?? "-"), list \(app.listSelection.map(\.kind)))" }
                _ = await app.run("layers.delete", ["obj": o.id, "range": [r.min, r.max]])
            }
            check("d60-range", ok, note)
        }

        if want("d60-follow") {
            var ok = false, note = "no editor"
            app.select(object: o.id)
            _ = await wait(3) { app.selection == [o.id] }
            _ = await app.objconfig(Cmd.objconfigReset, object, ["key": "", "all": true])
            app.itemSettingsChanged()
            if let s = await shown(object) {
                func text() -> String { settingField("wall_loops", vc)?.text ?? "-" }
                func field(_ k: String) -> SettingsStore.Field? {
                    (s.pages[.print] ?? []).flatMap(\.groups).flatMap(\.lines).flatMap(\.fields).first { $0.key == k }
                }
                let flush = ["flush_into_objects", "flush_into_infill"].map { k in field(k).map { s.isVisible(.print, $0) } ?? false }
                let global = await value(object, "wall_loops")
                let typed = await type("wall_loops", "7")
                _ = await wait(4) { count() == 1 }
                // The field has the caret when the undo comes, as after typing and then using the Undo button.
                let caret = settingField("wall_loops", vc)?.becomeFirstResponder() ?? false
                app.undo()
                let undone = await wait(5) { count() == 0 && text() == global }
                settingField("wall_loops", vc)?.resignFirstResponder()
                try? await Task.sleep(for: .milliseconds(700))
                let stays = await own(object).isEmpty
                // The same object changed elsewhere (the object table, a second window).
                let caret2 = settingField("wall_loops", vc)?.becomeFirstResponder() ?? false
                _ = await app.objconfig(Cmd.objconfigSet, object, ["key": "wall_loops", "value": "5"])
                app.itemSettingsChanged()
                let follows = await wait(5) { text() == "5" }
                settingField("wall_loops", vc)?.resignFirstResponder()
                try? await Task.sleep(for: .milliseconds(700))
                let five = await value(object, "wall_loops") == "5"
                // The desktop's correction: the message, then the smallest layer height in the field.
                let zero = await type("layer_height", "0")
                let asked = await wait(6) { vc.shownQuestionKind == "message" }
                let message = JSON.string(app.questions.first ?? [:], "message")
                await screen("d60-follow-message")
                vc.answerShownQuestion(JSON.array(app.questions.first ?? [:], "buttons").first.map { JSON.string($0, "label") } ?? "OK")
                let fixed = await wait(6) { (Double(settingField("layer_height", vc)?.text ?? "") ?? 0) > 0.01 && on("reset-layer_height") }
                let height = await value(object, "layer_height")
                // The overhang speeds with their switch off and on.
                func overhang(_ v: String) async -> Bool? {
                    _ = await app.objconfig(Cmd.objconfigSet, object, ["key": "enable_overhang_speed", "value": v])
                    app.itemSettingsChanged()
                    try? await Task.sleep(for: .milliseconds(900))
                    return field("overhang_2_4_speed").map { s.isVisible(.print, $0) && s.isEnabled(.print, $0) }
                }
                let off = await overhang("0"), back = await overhang("1")
                ok = flush == [true, true] && caret && undone && stays && caret2 && follows && five && asked && message.hasPrefix("Layer height is too small")
                    && fixed && off == false && back == true
                note = "flush rows \(flush); \(typed), undo with the caret in it \(caret): \(global) again \(undone), nothing sent back \(stays); changed elsewhere: 5 shown \(follows), kept \(five); \(zero): \"\(message)\" \(asked), then \(height) \(fixed); overhang speeds usable with the switch off \(off.map { "\($0)" } ?? "-"), on \(back.map { "\($0)" } ?? "-")"
            }
            check("d60-follow", ok, note)
        }

        _ = await app.objconfig(Cmd.objconfigReset, object, ["key": "", "all": true])
        _ = await app.run(Cmd.projectState)
        vc.win.processObjectsMode = false
        if mode0 != "expert" { app.settings.setMode(mode0); await app.settings.modeTask?.value }
    }
}

import UIKit

/// T67: a changed, added or removed keyboard shortcut takes effect (2.5.1 ShortcutRegistry, GUI_App::on_shortcuts_changed).
/// The keys are changed through the core, as the Keyboard Shortcuts window does, and the app hears of it from the core's
/// own event. The old key then does nothing and the new one acts: in the 3D view, for menu commands (the menu bar's key,
/// the ≡ menu's label), with a painting tool open, and in the Preview. Digits pick the paint filament in Color painting.
extension ScriptedFlow {
    static let t67Steps = ["t67-prepare", "t67-menu", "t67-paint", "t67-digit", "t67-preview", "t67-reset"]

    static func partCT67(_ vc: MainViewController) async {
        let app = vc.app
        guard !app.engine.isMock else {
            for s in t67Steps where want(s) { check(s, true, "mock engine: the shortcuts are the core's") }
            return
        }
        let canvas = vc.canvas, paint = PaintModel.shared
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func closeAlerts() async {
            for _ in 0..<3 where await wait(0.5, { vc.topPresenter is UIAlertController }) {
                vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) }
            }
        }
        await closeAlerts()
        vc.win.gizmo = nil
        vc.win.objectListKeys = false
        vc.win.tab = .prepare
        let rows = JSON.array(await app.run(Cmd.shortcutsPages) ?? [:], "pages").flatMap { JSON.array($0, "rows") }
        func number(_ name: String) -> Int {
            rows.first { JSON.string($0, "description") == name && JSON.int($0, "shortcut", -1) >= 0 }.map { JSON.int($0, "shortcut", -1) } ?? -1
        }
        /// Config key, the window's name for it, the new chord as the config writes it, the chord the app must have then.
        typealias C = ShortcutKeys.Chord
        func letter(_ c: Character, _ mods: Int = 0) -> C { C(key: Int(c.asciiValue!), mods: mods) }
        let changes: [(id: String, name: String, chord: String, want: C?)] = [
            ("gizmo_move", "Gizmo move", "J", letter("J")), ("gizmo_cut", "Gizmo cut", "", nil),
            ("select_all", "Select all objects", "Ctrl+L", letter("L", 2)), ("show_labels", "Show object labels in 3D scene.", "W", letter("W")),
            ("paint_tool_circle", "Circle", "X", letter("X")),
            ("toggle_one_layer_mode", "On/Off one layer mode of the vertical slider", "J", letter("J")),
            ("go_to_layer", "Jump to layer", "K", letter("K")), ("moves_slider_start", "Horizontal slider - Move to start position", "Shift+J", letter("J", 4))]
        let missing = changes.filter { number($0.name) < 0 }.map(\.name)
        guard missing.isEmpty else {
            for s in t67Steps where want(s) { check(s, false, "rows not found: \(missing)") }
            return
        }
        for c in changes { _ = await app.run(Cmd.shortcutsReset, ["shortcut": number(c.name)]) }   // a clean start
        await app.loadShortcutTable()
        let start = ShortcutKeys.bound

        if !app.hasObjects, let u = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures") {
            _ = await app.importFiles([u], asImport: true, dropped: false)
        }
        guard let object = app.objects.first?.id else {
            for s in t67Steps where want(s) { check(s, false, "no object") }
            return
        }
        // One key of each, as a keyboard sends it; "took" is what the view answers.
        func key(_ c: Character, _ mods: UIKeyModifierFlags = []) -> Bool {
            let code = UIKeyboardHIDUsage(rawValue: UIKeyboardHIDUsage.keyboardA.rawValue + Int(c.asciiValue!) - 97)!
            return vc.routeKey(keyCode: code, chars: mods.contains(.shift) ? c.uppercased() : String(c), mods: mods, repeating: false)
        }
        func tip(_ id: String) -> String { CanvasTool.all.first { $0.id == id }?.tooltip ?? "" }
        func labels() -> Bool? {
            vc.canvasController.canvasPopupMenus().flatMap(\.children).compactMap { $0 as? UIAction }
                .first { $0.accessibilityIdentifier == "view-\(MenuAction.showLabels.rawValue)" }.map { $0.state == .on }
        }
        app.select(object: object)
        _ = await wait(3) { app.selection == [object] }

        // Changed through the core only: the app follows the core's event by itself.
        let revision = app.shortcutRevision
        var notHeard: [String] = []
        for c in changes {
            _ = await app.run(Cmd.shortcutsApply, ["shortcut": number(c.name), "chord": c.chord])
            let heard = await wait(4) { ShortcutKeys.bound[c.id] == c.want }
            if !heard { notHeard.append("\(c.id) is \(ShortcutKeys.label(c.id) ?? "none")") }
        }
        await settle()

        if want("t67-prepare") {
            let oldMove = key("m"), none = vc.win.gizmo == nil
            let newMove = key("j"), move = vc.win.gizmo == "Move"
            vc.win.gizmo = nil
            let oldCut = key("c"), noCut = vc.win.gizmo == nil
            let tips = tip("move").hasSuffix("[J]") && !tip("cut").contains("[")
            let ok = notHeard.isEmpty && app.shortcutRevision > revision && !oldMove && none && newMove && move && !oldCut && noCut && tips
            check("t67-prepare", ok, "event heard, but for \(notHeard); M took \(oldMove), J opened Move \(move); C without a key took \(oldCut), "
                  + "no tool \(noCut); tooltips '\(tip("move"))', '\(tip("cut"))'")
            vc.win.gizmo = nil
        }
        if want("t67-menu") {
            let k = MenuAction.selectAll.key
            let bar = k?.0 == "l" && k?.1 == .command && ShortcutKeys.isHeld(letter("L", 2)) && !ShortcutKeys.isHeld(letter("A", 2))
            let plain = MenuAction.showLabels.key == nil && ShortcutKeys.menuLabel(.showLabels) == "W" && ShortcutKeys.menuLabel(.selectAll) == "⌘L"
            let was = labels()
            let took = key("w")
            _ = await wait(4) { labels() != was }
            let now = labels()
            _ = key("w")
            let back = await wait(4) { labels() == was }
            check("t67-menu", bar && plain && took && was != nil && now == !(was ?? false) && back,
                  "Select all is ⌘L in the menu bar \(bar); Show Labels has the plain key W \(plain); W took \(took), labels \(was ?? false) → \(now ?? false), back \(back)")
        }

        if want("t67-paint") {
            app.select(object: object)
            _ = await wait(3) { app.selection == [object] }
            vc.openTool("Support painting")
            let open = await wait(5) { vc.win.gizmo == "Support painting" && paint.kind == "support" }
            await settle()
            func tool() -> String { JSON.string(paint.state, "tool") }
            _ = key("s")
            let sphere = await wait(3) { tool() == "sphere" }
            _ = key("c")
            await settle(500)
            let kept = tool() == "sphere"
            _ = key("x")
            let circle = await wait(3) { tool() == "circle" }
            // The panel shows the new tool before the command is sent: ask the core until it has it too.
            var core = ""
            for _ in 0..<15 where core != "circle" {
                try? await Task.sleep(for: .milliseconds(200))
                core = JSON.string(await app.run("paint.state") ?? [:], "tool")
            }
            check("t67-paint", open && sphere && kept && circle && core == "circle",
                  "open \(open); S sphere \(sphere); C no longer the circle \(kept); X circle \(circle), the core has '\(core)'")
            vc.win.gizmo = nil
            await settle()
        }
        if want("t67-digit") {
            let added = app.filaments.count < 2
            if added { _ = await app.run("filaments.add"); _ = await wait(5) { app.filaments.count >= 2 } }
            app.select(object: object)
            _ = await wait(3) { app.selection == [object] }
            vc.openTool("Color painting")
            let open = await wait(5) { vc.win.gizmo == "Color painting" && paint.kind == "mmu" }
            await settle()
            let own = app.objects.first { $0.id == object }?.extruder
            let took = vc.routeKey(keyCode: .keyboard2, chars: "2", mods: [], repeating: false)
            let second = await wait(3) { JSON.int(paint.state, "extruder", -1) == 1 }
            _ = vc.routeKey(keyCode: .keyboard1, chars: "1", mods: [], repeating: false)
            let first = await wait(3) { JSON.int(paint.state, "extruder", -1) == 0 }   // after the 500 ms for "1x"
            let same = app.objects.first { $0.id == object }?.extruder == own
            check("t67-digit", open && took && second && first && same,
                  "open \(open); 2 paints with filament 2 \(second), 1 with filament 1 \(first); the object's own filament unchanged \(same)")
            vc.win.gizmo = nil
            await settle()
            if added { app.act(Cmd.filamentCount, ["delta": -1]); _ = await wait(5) { app.filaments.count < 2 } }
        }

        if want("t67-preview") {
            vc.win.tab = .preview
            if !app.plateSliced, !app.slice.isRunning { app.slicePlate() }
            let sliced = await wait(300) { app.plateSliced && !app.slice.isRunning }
            _ = await wait(20) { app.preview.loaded && app.preview.moves != nil }
            await settle(700)
            await closeAlerts()
            let top = app.preview.layers.count - 1
            vc.setLayerRange(0, top / 2)
            await settle()
            await app.refreshPreview()
            func one() -> Bool { app.preview.range.lowerBound == app.preview.range.upperBound }
            let wasOne = one()
            _ = key("l")
            await settle(500); await app.refreshPreview()
            let still = one() == wasOne
            _ = key("j")
            let single = await wait(4) { one() }
            _ = key("j")
            let range = await wait(4) { !one() }
            _ = key("g", .shift)
            let old = await wait(1) { vc.topPresenter.view.accessibilityIdentifier == "tickJumpLayer" }
            _ = key("k")
            let asked = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "tickJumpLayer" }
            await screen("t67-jump")
            await closeAlerts()
            _ = key("j", .shift)
            await settle(500); await app.refreshPreview()
            let high = app.preview.moves?.high ?? -1, count = app.preview.moves?.count ?? 0
            check("t67-preview", sliced && !wasOne && still && single && range && !old && asked && count > 1 && high <= 1,
                  "sliced \(sliced); L does nothing \(still); J one layer \(single), back \(range); ⇧G asks \(old), K asks for the layer \(asked); ⇧J move \(high) of \(count)")
        }

        for c in changes { _ = await app.run(Cmd.shortcutsReset, ["shortcut": number(c.name)]) }
        let restored = await wait(5) { ShortcutKeys.bound == start }
        vc.win.tab = .prepare
        await settle()
        if want("t67-reset") {
            app.select(object: object)
            _ = await wait(3) { app.selection == [object] }
            let took = key("m"), move = vc.win.gizmo == "Move"
            vc.win.gizmo = nil
            check("t67-reset", restored && took && move && tip("cut").hasSuffix("[C]"),
                  "the default keys are back \(restored); M opens Move \(move); tooltip '\(tip("cut"))'")
        }
        app.deselectAll()
    }
}

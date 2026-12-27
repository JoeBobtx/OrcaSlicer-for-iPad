import UIKit

/// T65: the belt printer preview (2.5.1 GCodeViewer's belt view, GLCanvas3D.cpp:4308 and :11367). An ordinary printer's
/// Preview has no "Show raw G-code (belt only)" in the view menu and B does nothing. A belt printer's print is shown
/// standing on the bed as designed; B and the menu item switch to the raw G-code (the item is lit then) and back, the
/// layer range stays; in Prepare both are off.
extension ScriptedFlow {
    static let t65Steps = ["t65-plain", "t65-designed", "t65-raw", "t65-prepare"]

    static func partCT65(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine, store = app.settings
        guard !e.isMock else {
            for s in t65Steps where want(s) { check(s, true, "mock engine: the belt view is the core's") }
            return
        }
        vc.win.gizmo = nil
        let canvas = vc.canvas
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func F(_ k: String) -> SettingsStore.Field { SettingsStore.Field(key: k, index: nil) }
        func closeTip() async {
            let tip = await wait(1) { vc.topPresenter is UIAlertController }
            if tip { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        func sliced() async -> Bool {
            vc.win.tab = .preview
            if !app.plateSliced {
                if !app.slice.isRunning { app.slicePlate() }
                _ = await wait(3) { app.slice.isRunning }
            }
            let ok = await wait(300) { app.plateSliced && !app.slice.isRunning }
            _ = await wait(20) { app.preview.loaded && app.preview.moves != nil }
            await settle(700)
            await closeTip()
            return ok
        }
        /// The view menu's belt item as it opens now: nil when it is not there, else whether it is lit.
        func item() -> Bool? {
            vc.canvasController.canvasPopupMenus().flatMap(\.children).compactMap { $0 as? UIAction }
                .first { $0.accessibilityIdentifier == "view-\(MenuAction.showBeltRaw.rawValue)" }
                .map { $0.state == .on && !$0.attributes.contains(.disabled) }
        }
        func pressB() -> Bool { vc.keyDown(keyCode: .keyboardB, chars: "b", mods: []) }
        /// The core's view once a frame has applied the last change.
        func designed(_ want: Bool) async -> Bool {
            for _ in 0..<15 {
                await settle(200)
                await app.refreshPreview()
                if app.preview.beltDesigned == want { return true }
            }
            return false
        }

        let before = app.printer?.name
        let printer = await selectPrinterWithoutHost(app, prefer: before)
        if !app.hasObjects, let u = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures") {
            _ = await app.importFiles([u], asImport: true, dropped: false)
        }
        guard printer != nil, app.hasObjects else {
            for s in t65Steps where want(s) { check(s, false, "no printer without a host, or no object") }
            return
        }

        // An ordinary printer
        let plainSliced = await sliced()
        let plainView = app.preview.beltDesigned
        _ = pressB()
        await settle(500)
        await app.refreshPreview()
        if want("t65-plain") {
            let ok = plainSliced && plainView == nil && app.preview.beltDesigned == nil && item() == nil && !vc.isEnabled(.showBeltRaw)
            check("t65-plain", ok, "sliced \(plainSliced), belt view \(plainView != nil), item \(item() != nil), enabled \(vc.isEnabled(.showBeltRaw))")
        }

        // A belt printer
        vc.win.tab = .prepare
        store.setMode("expert"); await store.modeTask?.value
        await store.set(.printer, F("belt_printer"), "1")
        await store.set(.printer, F("belt_slice_rotation"), "x")
        await store.set(.printer, F("belt_slice_rotation_angle"), "45")
        let beltSliced = await sliced()
        let isDesigned = await designed(true)
        if want("t65-designed") {
            let lit = item()
            let zs = app.preview.layers
            let rising = zs.count > 1 && zip(zs, zs.dropFirst()).allSatisfy { $0 < $1 }
            check("t65-designed", beltSliced && isDesigned && lit == false && vc.isEnabled(.showBeltRaw) && rising,
                  "sliced \(beltSliced), designed \(isDesigned), item \(lit.map { $0 ? "lit" : "there" } ?? "missing"), \(zs.count) layers rising \(rising)")
            await both(vc, "t65-designed")
        }
        if want("t65-raw") {
            let top = app.preview.layers.count - 1, mid = top / 2
            vc.setLayerRange(0, mid)
            await settle(400); await app.refreshPreview()
            let start = app.preview.range
            let took = pressB()
            let raw = await designed(false)
            let kept = app.preview.range == start && start == 0...mid
            let lit = item()
            await both(vc, "t65-raw")
            vc.perform(.showBeltRaw)
            let back = await designed(true)
            let unlit = item()
            check("t65-raw", took && raw && kept && lit == true && back && unlit == false && app.preview.range == start,
                  "B took \(took), raw \(raw), lit \(lit == true), range \(start) kept \(kept); item: designed again \(back), unlit \(unlit == false)")
            vc.setLayerRange(0, top)
        }
        vc.win.tab = .prepare
        await settle(400)
        if want("t65-prepare") {
            check("t65-prepare", item() == nil && !vc.isEnabled(.showBeltRaw), "item \(item() != nil), enabled \(vc.isEnabled(.showBeltRaw))")
        }

        // Back as it was
        await store.discard(.printer)
        await app.refreshPresets()
        if let before, app.printer?.name != before { await app.switchPreset(type: "printer", name: before) }
    }
}

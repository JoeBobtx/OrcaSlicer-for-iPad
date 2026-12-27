import SwiftUI
import UIKit

/// T70: a Bambu filament's official colours ("Select Filament") and the colour picker's gradients: the sheet from the
/// sidebar's swatch, a two-colour choice, "+ More Colors" with a gradient, and the plain picker's rules. FLOW_ONLY=t70.
extension ScriptedFlow {
    static let t70Steps = ["t70-sheet", "t70-pick", "t70-more", "t70-cancel", "t70-redraw", "t70-picker"]

    static func partCT70(_ vc: MainViewController) async {
        let app = vc.app, win = vc.win
        guard t70Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock else {
            for s in t70Steps where want(s) { check(s, true, "mock engine: no catalogue") }
            return
        }
        func settle(_ ms: Int = 500) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func stored() async -> FilamentColors { FilamentColors(json: await app.run("presets.filament_color_get", ["slot": 0]), fallback: "#000000") }
        func select(_ type: String, _ name: String) async { _ = await app.run("presets.select", ["type": type, "name": name, "slot": 0, "force": true]) }
        func bambu(_ on: Bool) async {
            _ = await app.run(Cmd.vendorsSetEnabled, ["vendor": "BBL", "model": "Bambu Lab X1 Carbon", "nozzle": "0.4", "enabled": on])
            _ = await app.run(Cmd.vendorsApply, [:])
        }
        func sheet() async -> OfficialFilamentColors? {
            guard await t38Touch(vc, "filament-color-0") == "shown" else { return nil }
            _ = await wait(6) { win.officialColors != nil && vc.topPresenter !== vc && !vc.topPresenter.isBeingPresented }
            await settle(700)
            return win.officialColors
        }
        func gone() async -> Bool { let ok = await wait(6) { win.officialColors == nil && vc.topPresenter === vc }; await settle(); return ok }
        func picker() async -> FilamentColorPicker? {
            _ = await wait(6) { FilamentColorPicker.shown.map { $0.nav.presentingViewController != nil && !$0.nav.isBeingPresented } ?? false }
            await settle()
            return FilamentColorPicker.shown
        }

        let printer0 = (app.printer?.name ?? ""), filament0 = app.filaments.first?.name ?? "", color0 = await stored()
        await bambu(true)
        await select("printer", "Bambu Lab X1 Carbon 0.4 nozzle")
        await select("filament", "Bambu PLA Basic @BBL X1C")
        _ = await app.run("presets.filament_color", ["slot": 0, "color": "#FF6A13"])
        await app.refreshPresets()
        _ = await wait(6) { app.filaments.first?.color == "#FF6A13" }
        await settle()

        // the swatch opens the sheet: Bambu's colours, the slot's own marked
        let m = await sheet()
        let w = m == nil ? nil : vc.topPresenter.view.window
        let cells = (0 ..< (m?.items.count ?? 0)).filter { i in w.map { FlowTargets.shared.frame("official-\(i)", in: $0).map { $0.width >= 34 && $0.height >= 44 } ?? false } ?? false }
        await screen("t70-sheet")
        check("t70-sheet", m?.items.count == 38 && m?.title == "Orange (10300)" && cells.count >= 9,
              "\(m?.items.count ?? -1) colours, “\(m?.title ?? "-")”, type “\(m?.type ?? "-")”, \(cells.count) swatches drawn, filament \(app.filaments.first?.name ?? "-")")

        // a two-colour one: OK stores both, the sidebar's swatch shows both
        let last = (m?.items.count ?? 1) - 1
        let tap = await t38Touch(vc, "official-\(last)")
        let title = m?.title ?? "-"
        await screen("t70-two")
        let ok = await t38Touch(vc, "official-ok"), closed = await gone()
        _ = await wait(6) { app.filaments.first?.colors.count == 2 }
        let two = await stored(), side = app.filaments.first?.colors ?? []
        await screen("t70-sidebar")
        check("t70-pick", tap == "shown" && ok == "shown" && closed && title.hasPrefix("Cotton Candy Cloud") && two.colors == ["#8EC9E9", "#E7C1D5"] && side == two.colors,
              "tap \(tap) “\(title)”, OK \(ok), closed \(closed), stored \(two), sidebar \(side)")

        // "+ More Colors": a gradient of three, back in the sheet, stored by its OK
        let m2 = await sheet()
        let more = await t38Touch(vc, "official-more")
        let p = await picker()
        p?.picker.selectedColor = UIColor(hex: "#3366CC") ?? .blue
        p?.setGradient(true)
        let second = p?.stops.last ?? "-"
        p?.addStop()
        p?.picker.selectedColor = UIColor(hex: "#11223380") ?? .black
        await settle()
        await screen("t70-gradient")
        p?.finish(ok: true)
        _ = await wait(6) { m2?.custom != nil && FilamentColorPicker.shown == nil }
        await settle(800)
        let label = m2?.title ?? "-"
        await screen("t70-custom")
        let ok2 = await t38Touch(vc, "official-ok"), closed2 = await gone()
        let grad = await stored()
        check("t70-more", m2?.selected == last && more == "shown" && ok2 == "shown" && closed2 && label == grad.colors.joined(separator: " / ") && grad == FilamentColors(["#3366CC", "#11223380", second], gradient: true),
              "marked \(m2?.selected ?? -1), more \(more), “\(label)”, OK \(ok2), closed \(closed2), stored \(grad)")

        // Cancel changes nothing
        let m3 = await sheet()
        m3?.pick(0)
        win.officialColors = nil
        let closed3 = await gone(), kept = await stored()
        check("t70-cancel", m3 != nil && m3?.start == grad && closed3 && kept == grad, "sheet \(m3 != nil), closed \(closed3), stored \(kept)")

        // a colour set while the 3D view rests: it draws again (it kept the old colour until it was touched)
        let rested = await wait(10) { vc.canvas.isIdle }
        let frames = vc.canvas.framesDrawn
        _ = await app.run("presets.filament_color", ["slot": 0, "colors": ["#2255CC"], "gradient": false])
        await app.refreshPresets()
        let drew = await wait(5) { vc.canvas.framesDrawn > frames }
        await screen("t70-redraw")
        check("t70-redraw", rested && drew && app.filaments.first?.color == "#2255CC", "at rest \(rested), frames \(frames) → \(vc.canvas.framesDrawn), filament \(app.filaments.first?.color ?? "-")")

        await select("printer", printer0)
        await select("filament", filament0)
        await bambu(false)
        _ = await app.run("presets.filament_color", ["slot": 0, "colors": color0.colors, "gradient": color0.gradient])
        await app.refreshPresets()
        _ = await wait(6) { (app.printer?.name ?? "") == printer0 && app.filaments.first?.color == color0.colors[0] }
        await settle()

        // another filament goes straight to the picker (colorpicker-model.js: contrast, 2 to 7 stops, the solid colour kept)
        _ = await t38Touch(vc, "filament-color-0")
        let q = await picker()
        q?.picker.selectedColor = UIColor(hex: "#FF0000") ?? .red
        q?.setGradient(true)
        let pair = q?.stops ?? []
        for _ in 0 ..< 9 { q?.addStop() }
        let most = q?.stops.count ?? 0, full = q?.add.isEnabled == false
        for _ in 0 ..< 9 { q?.removeStop() }
        let least = q?.stops.count ?? 0, bare = q?.remove.isEnabled == false
        q?.setGradient(false)
        let solid = q?.picker.selectedColor.hexRGB ?? "-"
        q?.finish(ok: false)
        _ = await wait(6) { vc.topPresenter === vc }
        let end = await stored()
        check("t70-picker", win.officialColors == nil && pair == ["#FF0000", "#BFFF00"] && most == 7 && full && least == 2 && bare && solid == "#FF0000" && end == color0,
              "sheet \(win.officialColors != nil), \(pair), most \(most) \(full), least \(least) \(bare), solid \(solid); after Cancel \(end.colors), before \(color0.colors); printer \((app.printer?.name ?? ""))")
    }
}

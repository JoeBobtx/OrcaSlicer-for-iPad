import SwiftUI
import UIKit

/// T69: the sidebar's "Synchronize filament list" on the local mock printer only (Scripts/mock-hosts, base 17125, its
/// filament systems on 17138; never the LAN): the button, the dialog, both ways to apply it, the badges and the answers
/// without a dialog; and the printer page's "Printer Agent". FLOW_ONLY=t69.
extension ScriptedFlow {
    static let t69Steps = ["t69-button", "t69-dialog", "t69-pictures", "t69-map", "t69-overwrite", "t69-badge", "t69-count", "t69-messages", "t69-agent"]

    static func partCT69(_ vc: MainViewController) async {
        let app = vc.app, m = app.filamentSync
        guard t69Steps.contains(where: { want($0) }) else { return }
        guard !app.engine.isMock else {
            for s in t69Steps where want(s) { check(s, true, "mock engine: no printer to read") }
            return
        }
        let mock = "127.0.0.1:17138"
        func system(_ kind: String) async {
            _ = try? await URLSession.shared.data(from: URL(string: "http://\(mock)/mock/system?kind=\(kind)")!)
        }
        func set(_ key: String, _ value: String) async { _ = await app.run(Cmd.configSet, ["type": "printer", "key": key, "value": value]) }
        func rows() -> [String] { app.filaments.filter { !$0.mixed }.map { "\($0.type) \($0.color)\($0.synced == nil ? "" : " synced")" } }
        func settle(_ ms: Int = 400) async { try? await Task.sleep(for: .milliseconds(ms)) }
        /// The button by touch, then the answer: "dialog", the alert's text, or "nothing".
        func sync() async -> String {
            let how = await t38Touch(vc, "filament-sync")
            guard how == "shown" else { return "button \(how)" }
            _ = await wait(3) { m.reading || m.dialog != nil || app.alert != nil }
            _ = await wait(40) { !m.reading && !m.applying && (m.dialog != nil || app.alert != nil) }
            await settle(700)
            return m.dialog != nil ? "dialog" : app.alert?.message ?? "nothing"
        }
        func dismiss() async {
            if m.dialog != nil { _ = await t38Touch(vc, "fsync-cancel") }
            app.alert = nil
            _ = await wait(6) { vc.topPresenter === vc }
            await settle(500)
        }

        // the printer's own preset has no agent: no button; with one: the button
        let before = m.available
        await set("printer_agent", "moonraker"); await set("print_host", mock); await set("printhost_port", "")
        await app.refreshPresets()
        _ = await wait(4) { m.available }
        let icon = UIImage(named: "ams_fila_sync") != nil
        await settle()
        let drawn = vc.view.window.flatMap { FlowTargets.shared.frame("filament-sync", in: $0) }
        check("t69-button", m.available && icon && (drawn?.width ?? 0) >= 20, "before \(before), with an agent \(m.available), icon \(icon), drawn \(drawn.map { "\(Int($0.width))×\(Int($0.height))" } ?? "no")")

        // with nothing on the plates the list is replaced without the dialog
        if app.objects.isEmpty {
            _ = await app.run("object.add_shape", ["shape": "Cube"])
            _ = await wait(8) { !app.objects.isEmpty }
        }
        await system("lanes")
        let first = await sync()
        let dialog = m.dialog
        await screen("t69-dialog")
        let slots = dialog?.slots.filter(\.exists).map { "\($0.name) \($0.type) \($0.colour)" } ?? []
        check("t69-dialog", first == "dialog" && slots.count == 3 && dialog?.used.isEmpty == false && !m.map.isEmpty,
              "\(first.prefix(200)); slots \(slots); used \(dialog?.used.map { "\($0.id + 1) \($0.type) → \($0.slot.map(String.init) ?? "-")" } ?? [])")

        // the green PETG for the first filament, nothing appended
        if let d = dialog, let used = d.used.first, let petg = d.slots.first(where: { $0.exists && $0.type == "PETG" }) {
            // the plate's two pictures follow the mapping and the mode
            _ = await wait(10) { m.before != nil && m.after != nil }
            let proposed = m.after?.pngData()
            m.map[used.id] = petg.id
            let redrawn = await wait(10) { m.after?.pngData() != proposed }
            let mapped = m.after?.pngData()
            await screen("t69-pictures")
            m.overwriting = true
            let other = await wait(10) { m.after?.pngData() != mapped }
            m.overwriting = false
            let back = await wait(10) { m.after?.pngData() == mapped }
            let picker = FlowTargets.shared.frame("fsync-plate", in: vc.topPresenter.view)
            check("t69-pictures", d.plates == [app.currentPlate] && m.before != nil && m.before?.pngData() != mapped && redrawn && other && back && (picker?.width ?? 0) > 20,
                  "plates \(d.plates), \(m.before.map { "\(Int($0.size.width))×\(Int($0.size.height))" } ?? "no picture"), redrawn \(redrawn), overwriting \(other), back \(back), picker \(picker.map { "\(Int($0.width))×\(Int($0.height))" } ?? "no")")
            if m.append { _ = await t38Touch(vc, "fsync-append") }
            if m.merge { _ = await t38Touch(vc, "fsync-merge") }
            await settle()
            let go = await t38Touch(vc, "fsync-apply")
            let closed = await wait(20) { m.dialog == nil && !m.applying }
            await settle(1200)
            let after = rows()
            let text = app.alert?.message ?? ""
            await screen("t69-map")
            check("t69-map", go == "shown" && closed && after.first == "PETG \(petg.colour) synced", "apply \(go), closed \(closed): \(after); told “\(text.prefix(160))”")
        } else { check("t69-map", false, "no dialog, or no PETG slot") }
        await dismiss()

        let second = await sync()
        m.overwriting = true
        await settle(600); await screen("t69-overwrite-dialog")
        // the printer's list replaces the project's; its empty third lane stays a row of its own, without a badge
        let lanes = m.dialog?.slots.prefix(4).map { $0.exists ? "\($0.type) \($0.colour) synced" : "" } ?? []
        let go = await t38Touch(vc, "fsync-apply")
        let closed = await wait(20) { m.dialog == nil && !m.applying }
        await settle(1200)
        let over = rows()
        await screen("t69-overwrite")
        check("t69-overwrite", second == "dialog" && go == "shown" && closed && over.count == 4 && lanes.count == 4 && zip(over, lanes).allSatisfy { $1.isEmpty ? !$0.hasSuffix("synced") : $0 == $1 },
              "\(second.prefix(120)), apply \(go), closed \(closed): \(over), lanes \(lanes)")
        await dismiss()

        // a filament picked by hand loses its badge, the others keep theirs
        if let name = app.filaments.first?.name {
            _ = await app.run("presets.select", ["type": "filament", "name": name, "slot": 0]); await app.refreshPresets()
            _ = await wait(4) { app.filaments.first?.synced == nil }
        }
        let picked = app.filaments.filter { !$0.mixed }.map { $0.synced != nil }
        check("t69-badge", picked == [false, true, false, true], "badges \(picked), tooltip “\(app.filaments.last { !$0.mixed }?.synced ?? "")”")

        // the header's - and + (Sidebar::delete_filament / add_filament)
        let n = rows().count
        let minus = await t38Touch(vc, "icon-Remove last filament"); _ = await wait(6) { rows().count == n - 1 }
        let fewer = rows()
        await settle()
        let plus = await t38Touch(vc, "icon-Add one filament"); _ = await wait(6) { rows().count == n }
        let more = rows()
        check("t69-count", minus == "shown" && plus == "shown" && fewer.count == n - 1 && more.count == n && more.last?.hasSuffix("synced") == false, "- \(minus) \(fewer); + \(plus) \(more)")

        // no filament system, nothing loaded, printer not reachable: said, and nothing changes
        var said: [String] = []
        let kept = rows()
        for kind in ["none", "empty", "down"] {
            await system(kind)
            let s = await sync()
            said.append(s)
            if kind == "none" { await screen("t69-none") }
            await dismiss()
        }
        check("t69-messages", said.allSatisfy { !$0.isEmpty && $0 != "dialog" && $0 != "nothing" && !$0.hasPrefix("button") } && Set(said).count == 3 && rows() == kept,
              said.map { "“\($0.prefix(110))”" }.joined(separator: " | "))

        await system("lanes")
        _ = await app.run("presets.discard", ["type": "printer"])

        // 2.5.4 "Printer Agent" in the printer page: the built-in agents by name, the default stored as "", an unknown id
        // shown as missing; the sidebar's button follows the choice
        let store = app.settings, agent = SettingsStore.Field(key: "printer_agent", index: nil)
        let mode = store.mode   // the option is an Advanced one
        if mode == "simple" { store.setMode("advanced"); await store.modeTask?.value }
        vc.showSettings(.printer, page: nil)
        _ = await wait(6) { vc.topPresenter !== vc }
        await settle(700)
        store.jump(to: "printer_agent", .printer)
        let listed = await wait(5) { vc.view.window.map { FlowTargets.shared.isDrawn("setting-printer_agent", in: $0) } ?? false }
        let names = store.choices(.printer, "printer_agent").map(\.label)
        let start = store.shownValue(.printer, agent)
        var seen: [String] = []
        for id in ["qidi", "", "gone"] {
            await store.set(.printer, agent, id)
            await settle(500)
            let now = store.shownValue(.printer, agent)
            let name = store.choices(.printer, "printer_agent").first { $0.value == now }?.label ?? "\(now) (missing)"
            seen.append("\(name)\(m.available ? " +button" : "")")
            await screen("t69-agent-\(id.isEmpty ? "default" : id)")
        }
        vc.dismiss(animated: false)
        _ = await wait(4) { vc.presentedViewController == nil }
        if mode != store.mode { store.setMode(mode); await store.modeTask?.value }
        check("t69-agent", listed && names == ["Bambu Lab", "CrealityPrint", "Moonraker", "Orca", "Qidi", "Snapmaker"] && seen == ["Qidi +button", "Orca", "gone (missing)"],
              "drawn \(listed), first “\(start)”, \(names); \(seen)")
        _ = await app.run("presets.discard", ["type": "printer"]); await app.refreshPresets()

        while rows().count > 1 { let c = rows().count; _ = await app.run(Cmd.filamentsDelete); await app.refreshPresets(); if rows().count >= c { break } }
    }
}

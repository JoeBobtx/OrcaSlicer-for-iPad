import UIKit

/// T41 app side (2.5.1 calib_dlg.cpp and the Calibration menu), on the real core:
/// - t41-menu: every Calibration item is on in Prepare and greyed in Preview.
/// - t41-dialogs: each item opens its dialog with the core's title, boxes and fields; Cancel closes it.
/// - t41-pa: the PA numbers follow the extruder type and the method (reset_params), accelerations take digits and commas
///   only, the choices stay for the next opening and the numbers start from the defaults again.
/// - t41-temp: a temperature typed with the keyboard is rounded down to 5 when the field is left; a value out of range asks;
///   OK builds the temperature tower and shows Prepare. Own state: a new project.
/// - t41-refused: a value the core refuses keeps the dialog open.
extension ScriptedFlow {
    static let t41Steps = ["t41-menu", "t41-dialogs", "t41-pa", "t41-temp", "t41-refused"]

    static func partCT41(_ vc: MainViewController) async {
        let app = vc.app
        guard !app.engine.isMock else {
            for s in t41Steps where want(s) { check(s, true, "mock engine: the dialogs are the core's") }
            return
        }
        let items: [(MenuAction, String)] = [(.calTemperature, "temp"), (.calMaxFlow, "max_flowrate"), (.calPressureAdvance, "pa"),
                                             (.calFlowRatio, "flowrate"), (.calRetraction, "retraction"), (.calCornering, "cornering"),
                                             (.calInputShapingFreq, "is_freq"), (.calInputShapingDamp, "is_damp"), (.calVFA, "vfa")]
        var shown: Bool { vc.topPresenter.view.accessibilityIdentifier == "calibration" }
        func on(_ id: String) -> Bool { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } != nil }
        func open(_ kind: String) async -> CalibrationModel? {
            guard let a = items.first(where: { $0.1 == kind })?.0 else { return nil }
            vc.win.tab = .prepare
            _ = await wait(4) { vc.isEnabled(a) }
            vc.perform(a)
            _ = await wait(8) { shown && CalibrationModel.current?.kind == kind && on("calib-ok") }
            try? await Task.sleep(for: .milliseconds(500))
            return CalibrationModel.current?.kind == kind && shown ? CalibrationModel.current : nil
        }
        func close() async -> Bool {
            _ = FlowTargets.shared.activate("calib-cancel")
            return await wait(4) { !shown }
        }
        /// The text field of a value on screen.
        func field(_ key: String) -> UITextField? {
            guard let w = vc.view.window, let r = FlowTargets.shared.frame("calib-\(key)", in: w) else { return nil }
            func find(_ v: UIView) -> UITextField? {
                if let f = v as? UITextField, f.convert(f.bounds, to: w).intersects(r.insetBy(dx: 4, dy: 4)) { return f }
                for s in v.subviews { if let f = find(s) { return f } }
                return nil
            }
            return find(vc.topPresenter.view)
        }
        func type(_ key: String, _ text: String) async -> Bool {
            guard await wait(4, { field(key) != nil }), let f = field(key) else { return false }
            _ = f.becomeFirstResponder()
            guard await wait(3, { f.isFirstResponder }) else { return false }
            f.selectAll(nil); f.insertText(text)
            try? await Task.sleep(for: .milliseconds(300))
            return true
        }

        if want("t41-menu") {
            let all = items.map(\.0) + [.calGuide]
            vc.win.tab = .prepare
            let on = all.filter { vc.isEnabled($0) }.count
            vc.win.tab = .preview
            let off = all.filter { !vc.isEnabled($0) }.count
            vc.win.tab = .prepare
            check("t41-menu", on == 10 && off == 10, "Prepare: \(on) of 10 on; Preview: \(off) of 10 greyed")
        }
        if want("t41-dialogs") {
            var ok = true, notes: [String] = []
            for (_, kind) in items {
                guard let m = await open(kind) else { ok = false; notes.append("\(kind) not shown"); continue }
                let rows = m.sections.flatMap(\.rows), keys = rows.flatMap(\.fields).map { JSON.string($0, "key") }.filter { !$0.isEmpty }
                // every editable field is drawn (a radio by its first option); long dialogs scroll, so on the way count what is there
                let drawn = keys.filter { on("calib-\($0)") || on("calib-\($0)-0") }.count
                await screen("t41-\(kind)")
                let closed = await close()
                ok = ok && !m.title.isEmpty && !keys.isEmpty && drawn > 0 && closed && m.wiki.hasPrefix("https://www.orcaslicer.com/wiki/")
                notes.append("\(m.title): \(m.sections.map(\.title).joined(separator: ", ")) (\(drawn)/\(keys.count) drawn)\(closed ? "" : " NOT CLOSED")")
            }
            check("t41-dialogs", ok, notes.joined(separator: "; "))
        }
        if want("t41-pa") {
            var ok = false, note = "not shown"
            if let m = await open("pa") {
                _ = FlowTargets.shared.activate("calib-extruder_type-0"); _ = FlowTargets.shared.activate("calib-method-0")
                _ = await wait(4) { m.text("end") == "0.1" && m.text("step") == "0.002" && !m.isEnabled("print_numbers") }
                let tower = "\(m.text("end"))/\(m.text("step"))/\(m.isEnabled("print_numbers"))"
                _ = FlowTargets.shared.activate("calib-method-2")
                _ = await wait(4) { m.text("end") == "0.08" && m.isEnabled("accels") }
                let pattern = "\(m.text("end"))/\(m.text("step"))/\(m.isEnabled("accels"))"
                m.setText("accels", "500a, 1000 ")
                _ = FlowTargets.shared.activate("calib-extruder_type-1")
                _ = await wait(4) { m.text("end") == "1" || m.text("end") == "1.0" }
                let bowden = "\(m.text("end"))/\(m.text("step"))"
                m.setText("end", "3")
                await screen("t41-pa-pattern")
                _ = await close()
                if let again = await open("pa") {
                    _ = await wait(4) { again.text("end") != "3" }
                    let kept = JSON.int(again.values, "method") == 2 && JSON.int(again.values, "extruder_type") == 1 && again.text("accels") == "500,1000"
                    ok = tower == "0.1/0.002/false" && pattern == "0.08/0.005/true" && bowden.hasSuffix("/0.05") && kept && again.text("end") != "3"
                    note = "tower \(tower), pattern \(pattern), Bowden \(bowden); opened again: choices kept \(kept), accelerations \(again.text("accels")), end \(again.text("end"))"
                    _ = FlowTargets.shared.activate("calib-extruder_type-0"); _ = FlowTargets.shared.activate("calib-method-0")
                    _ = await wait(4) { again.text("end") == "0.1" }
                    _ = await close()
                }
            }
            check("t41-pa", ok, note)
        }
        if want("t41-temp") {
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
            var ok = false, note = "not shown"
            if let m = await open("temp") {
                _ = FlowTargets.shared.activate("calib-filament_type-0")
                _ = await wait(3) { !m.text("start").isEmpty }
                let pla = "\(m.text("start"))-\(m.text("end"))"
                let typed = await type("start", "233")
                field("end")?.becomeFirstResponder()
                let rounded = await wait(5) { m.text("start") == "230" }
                holdQuestions = true
                let typed2 = await type("end", "100")
                field("start")?.becomeFirstResponder()
                let asked = await wait(6) { vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" || vc.topPresenter is UIAlertController }
                try? await Task.sleep(for: .milliseconds(500))
                await screen("t41-range")
                holdQuestions = false
                let clamped = await wait(10) { m.text("end") == "155" && shown }
                m.setText("end", "210")
                vc.win.tab = .prepare
                _ = FlowTargets.shared.activate("calib-ok")
                let closed = await wait(60) { !shown }
                let built = await wait(20) { app.objects.count == 1 && !app.busy }
                await screen("t41-tower")
                ok = typed && rounded && typed2 && asked && clamped && closed && built && vc.win.tab == .prepare
                note = "PLA \(pla); 233 typed \(typed), rounded \(rounded); 100 typed \(typed2), asked \(asked), now 155 \(clamped); "
                    + "OK closed \(closed), objects \(app.objects.map(\.name)), tab \(vc.win.tab)"
            }
            check("t41-temp", ok, note)
        }
        if want("t41-refused") {
            var ok = false, note = "not shown"
            if let m = await open("retraction") {
                let old = m.text("start")
                m.setText("start", "9"); m.setText("end", "1")
                _ = FlowTargets.shared.activate("calib-ok")
                _ = await wait(4) { m.running }
                let done = await wait(20) { !m.running && shown }
                ok = done && shown
                note = "start 9, end 1: still open \(shown)"
                m.setText("start", old); m.setText("end", "2")
                _ = await close()
            }
            check("t41-refused", ok, note)
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
        }
    }
}

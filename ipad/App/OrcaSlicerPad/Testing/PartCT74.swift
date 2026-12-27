import SwiftUI
import UIKit

/// T74: keyboard, mouse and trackpad in the panels and dialogs: Esc and Return by hardware key events, ↑/↓ and the wheel in
/// number fields, the pointer's highlight and tooltips. FLOW_ONLY=t74.
extension ScriptedFlow {
    static let t74Steps = ["t74-esc", "t74-return", "t74-arrows", "t74-wheel", "t74-steps", "t74-tip"]

    static func partCT74(_ vc: MainViewController) async {
        let app = vc.app
        guard t74Steps.contains(where: { want($0) }) else { return }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        func settle(_ ms: Int = 500) async { try? await Task.sleep(for: .milliseconds(ms)) }
        func fields(_ v: UIView) -> [UITextField] {
            v.isHidden || v.alpha == 0 ? [] : ((v as? UITextField).map { [$0] } ?? []) + v.subviews.flatMap(fields)
        }
        func views<T: UIView>(_ t: T.Type, _ v: UIView) -> [T] { ((v as? T).map { [$0] } ?? []) + v.subviews.flatMap { views(t, $0) } }
        func top() async -> Bool { let ok = await wait(4) { vc.topPresenter !== vc && !vc.topPresenter.isBeingPresented }; await settle(); return ok }
        func closed(_ s: Double = 3) async -> Bool { let ok = await wait(s) { vc.topPresenter === vc }; await settle(300); return ok }

        let cube = NSHomeDirectory() + "/tmp/t74-cube.stl"
        try? t71Cube().write(toFile: cube, atomically: true, encoding: .utf8)
        _ = await app.run(Cmd.projectLoad, ["paths": [cube], "new_project": true])
        _ = await wait(8) { app.objects.count == 1 }
        app.select(object: 0); _ = await wait(3) { app.selection == [0] }

        // Esc closes a sheet that only has "Done".
        if want("t74-esc") {
            _ = await wait(6) { vc.presentedViewController == nil }   // a start-up panel
            vc.showPreferences()
            _ = await top()
            let shown = String(describing: type(of: vc.topPresenter)).contains("PreferencesView")
            await screen("t74-prefs")
            let first = UIResponder.currentFirst.map { "\(type(of: $0))" } ?? "none"
            let sent = await SyntheticKey.press(.esc, in: vc.view.window)
            let gone = await closed()
            let kept = app.selection == [0]
            check("t74-esc", shown && gone && kept, "keyboard with \(first.prefix(60)); Preferences shown \(shown); Esc sent \(sent.isEmpty ? "yes" : sent), closed \(gone), the object behind still selected \(kept)")
            if !gone { vc.topPresenter.dismiss(animated: false); await settle() }
        }

        // The Clone dialog: ↑ twice in the count, then Return in the field and Return for OK.
        if want("t74-return") {
            let n = app.objects.count
            app.select(object: 0); _ = await wait(3) { app.selection == [0] }
            vc.perform(.cloneSelected)
            let shown = await top()
            let f = fields(vc.topPresenter.view).first
            _ = f?.becomeFirstResponder(); await settle()
            let before = CloneDialogModel.shown?.copies ?? -1
            for _ in 0 ..< 2 { await SyntheticKey.press(.up, in: vc.view.window) }
            await settle()
            let after = CloneDialogModel.shown?.copies ?? -1
            await screen("t74-clone")
            await SyntheticKey.press(.enter, in: vc.view.window)
            var presses = 1
            if !(await closed(1.5)) { await SyntheticKey.press(.enter, in: vc.view.window); presses = 2 }
            let gone = await closed()
            let made = await wait(6) { app.objects.count == n + 3 }
            check("t74-return", shown && before == 1 && after == 3 && gone && made,
                  "dialog \(shown), field \(f != nil), copies \(before) → \(after) with ↑↑, closed \(gone) after \(presses) Return, objects \(n) → \(app.objects.count)")
            if !gone { vc.topPresenter.dismiss(animated: false); CloneDialogModel.shown = nil; await settle() }
            _ = await app.run(Cmd.projectLoad, ["paths": [cube], "new_project": true])
            _ = await wait(8) { app.objects.count == 1 }
            app.select(object: 0); _ = await wait(3) { app.selection == [0] }
        }

        // The Move panel's X: ↑ three times is +3 mm and one change; ⇧↓ is −10. Then the wheel over the focused field.
        if want("t74-arrows") || want("t74-wheel") {
            vc.win.gizmo = "Move"
            _ = await wait(4) { fields(vc.view).contains { Double($0.text ?? "") != nil && $0.window != nil } }
            await settle()
            let f = fields(vc.view).first { Double($0.text ?? "") != nil && $0.window != nil && $0.isEnabled }
            func num() -> Double { Double(f?.text ?? "") ?? .nan }
            _ = f?.becomeFirstResponder(); await settle()
            let a = num()
            for _ in 0 ..< 3 { await SyntheticKey.press(.up, in: vc.view.window) }
            await settle(1200)
            let b = num()
            await SyntheticKey.press(.down, with: [.shift], in: vc.view.window)
            await settle(1200)
            let c = num()
            await screen("t74-move")
            check("t74-arrows", f != nil && abs(b - a - 3) < 0.01 && abs(c - b + 10) < 0.01 && app.canUndo,
                  "field \(f != nil), \(a) ↑↑↑ \(b) ⇧↓ \(c), undo \(app.canUndo)")
            let w = views(WheelStepView.self, vc.view).first
            w?.scroll(25)
            await settle(900)
            let e = num()
            let passes = w.map { $0.hitTest(CGPoint(x: 2, y: 2), with: nil) == nil } ?? false
            check("t74-wheel", w != nil && abs(e - c - 2) < 0.01 && passes, "wheel over the field \(w != nil), 25 pt: \(c) → \(e), touches pass \(passes)")
            f?.resignFirstResponder(); vc.win.gizmo = nil; await settle()
        }

        if want("t74-steps") {
            let cases: [(String, Int, NumberStep.Size, Double?, Double?, String?)] = [
                ("0.2", 1, .lastDigit, nil, nil, "0.3"), ("0.25", -1, .lastDigit, nil, nil, "0.24"), ("60", 10, .lastDigit, nil, nil, "70"),
                ("50%", 1, .lastDigit, nil, nil, "51%"), ("2", -5, .lastDigit, 0, nil, "0"), ("98", 10, .lastDigit, nil, 100, "100"),
                ("10.50", 1, .fixed(1), nil, nil, "11.50"), ("1", -1, .fixed(0.05), nil, nil, "0.95"), ("", 1, .lastDigit, nil, nil, nil),
                ("nil", 1, .lastDigit, nil, nil, nil), ("0.1", -1, .lastDigit, nil, nil, "0.0"),
            ]
            let bad = cases.filter { NumberStep.next($0.0, steps: $0.1, by: $0.2, min: $0.3, max: $0.4) != $0.5 }
            check("t74-steps", bad.isEmpty, bad.isEmpty ? "\(cases.count) numbers" : bad.map { "\($0.0) → \(NumberStep.next($0.0, steps: $0.1, by: $0.2, min: $0.3, max: $0.4) ?? "nil"), not \($0.5 ?? "nil")" }.joined(separator: "; "))
        }

        // A SwiftUI control's tooltip and a toolbar button's: inside the window, under the control, no touch taken.
        if want("t74-tip"), let win = vc.navigationController?.view ?? vc.view {
            let h = UIHostingController(rootView: Button("Test") {}.buttonStyle(.pointer).modifier(TipModifier(text: "A tooltip of the panels", over: true)))
            h.view.frame = CGRect(x: win.bounds.maxX - 90, y: win.bounds.maxY - 60, width: 80, height: 34)
            win.addSubview(h.view)
            let shown = await wait(3) { TipCenter.shared.label?.text == "A tooltip of the panels" }
            let l = TipCenter.shared.label
            let inside = l.map { win.bounds.contains($0.frame) && $0.frame.maxY <= h.view.frame.maxY } ?? false
            let passes = l.map { $0.hitTest(CGPoint(x: 5, y: 5), with: nil) == nil } ?? false
            await screen("t74-tip")
            h.view.removeFromSuperview()
            let gone = await wait(2) { TipCenter.shared.label == nil }
            let hovers = views(UIButton.self, vc.view).filter { $0.gestureRecognizers?.contains { $0 is TipHover } ?? false }
            check("t74-tip", shown && inside && passes && gone, "shown \(shown), inside the window above the control \(inside), touches pass \(passes), gone with the control \(gone); UIKit buttons with a tooltip \(hovers.count)")
        }
        CanvasFlowReset.t74(vc)
    }
}

private enum CanvasFlowReset { @MainActor static func t74(_ vc: MainViewController) { vc.win.gizmo = nil; vc.app.deselectAll() } }

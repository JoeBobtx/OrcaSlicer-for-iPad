import UIKit

/// T22: Preview's slider keys as 2.5.1 (Shortcuts.cpp STEPPING LayerSliderUp / Down, MovesSliderLeft / Right;
/// GLCanvas3D::handle_shortcut's step_slider): ↑ / ↓ move the layer slider's active thumb one layer, ← / → the moves
/// thumb one move, ⇧ or ⌘ make it 5; the lower thumb once a touch selected it, a thumb pushing the other along; nothing
/// while a text field edits. Each key goes through `keyDown` (what pressesBegan calls), and every layer range is
/// checked in the core's own preview.info.
extension ScriptedFlow {
    static let t22Steps = ["t22-keys"]

    static func partCT22(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.hasObjects else {
            for s in t22Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the layer range is the core's" : "fixtures missing") }
            return
        }
        vc.win.gizmo = nil
        let canvas = vc.canvas
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func closeTip() async {
            let tip = await wait(1) { vc.topPresenter is UIAlertController }
            if tip { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        func span(_ x: ClosedRange<Int>) -> String { "\(x.lowerBound)…\(x.upperBound)" }
        /// The core's layer range once a frame has applied the last previewSet (a read before that frame gives the old one).
        func core(_ want: ClosedRange<Int>) async -> Bool {
            for _ in 0..<15 {
                await settle(200)
                await app.refreshPreview()
                if app.preview.range == want { return true }
            }
            return false
        }
        func press(_ code: UIKeyboardHIDUsage, _ mods: UIKeyModifierFlags = []) -> Bool {
            vc.keyDown(keyCode: code, chars: "", mods: mods)
        }
        var notes: [String] = []
        var results: [Bool] = []
        /// One key, then the core's range: `want`.
        func layerKey(_ name: String, _ code: UIKeyboardHIDUsage, _ mods: UIKeyModifierFlags, _ want: ClosedRange<Int>) async {
            let took = press(code, mods)
            let ok = await core(want)
            results.append(took && ok)
            notes.append("\(name) → \(span(app.preview.range)) (want \(span(want))) \(took && ok)")
        }

        if want("t22-keys") {
            vc.win.tab = .preview
            if !app.plateSliced {
                if !app.slice.isRunning { app.slicePlate() }
                _ = await wait(3) { app.slice.isRunning }
            }
            let ok = await wait(300) { app.plateSliced && !app.slice.isRunning }
            _ = await wait(20) { app.preview.loaded && app.preview.moves != nil }
            await settle(700)
            await closeTip()
            let top = app.preview.layers.count - 1, mid = top / 2
            notes.append("sliced \(ok), \(top + 1) layers")
            vc.win.oneLayer = false; vc.win.oneLayerBackup = nil; vc.win.lowerThumbActive = false
            vc.setLayerRange(0, mid)
            let start = await core(0...mid)
            notes.append("start \(span(app.preview.range)) \(start)")
            // Upper thumb: ↑ one, ⇧↑ five, ⌘↓ five, ⇧⌘↓ five, ↓ one; clamped at the top.
            await layerKey("↑", .keyboardUpArrow, [], 0...(mid + 1))
            await layerKey("⇧↑", .keyboardUpArrow, .shift, 0...(mid + 6))
            await layerKey("⌘↓", .keyboardDownArrow, .command, 0...(mid + 1))
            await layerKey("⇧⌘↓", .keyboardDownArrow, [.shift, .command], 0...(mid - 4))
            await layerKey("↓", .keyboardDownArrow, [], 0...(mid - 5))
            vc.setLayerRange(0, top - 2); _ = await core(0...(top - 2))
            await layerKey("⇧↑ near the top", .keyboardUpArrow, .shift, 0...top)
            // The moves thumb went to the end on each layer key (2.5.1: moves->SetHigherValue(max)).
            let mv = app.preview.moves
            let movesAtEnd = mv.map { $0.high == $0.count - 1 } ?? false
            results.append(movesAtEnd)
            notes.append("moves thumb at the end \(movesAtEnd) (\(mv.map { "\($0.high)/\($0.count)" } ?? "none"))")
            // Moves slider: ⇧← five, ⌘→ five, ← one (the core's moves, from its preview events).
            if let m = mv, m.count > 12 {
                let end = m.count - 1
                let a = press(.keyboardLeftArrow, .shift), a1 = await wait(3) { app.preview.moves?.high == end - 5 }
                let b = press(.keyboardRightArrow, .command), b1 = await wait(3) { app.preview.moves?.high == end }
                let c = press(.keyboardLeftArrow), c1 = await wait(3) { app.preview.moves?.high == end - 1 }
                let movesOK = a && a1 && b && b1 && c && c1
                results.append(movesOK)
                notes.append("moves ⇧← \(a1) ⌘→ \(b1) ← \(c1) → \(app.preview.moves?.high ?? -1)/\(m.count)")
            } else {
                results.append(false)
                notes.append("moves: too few on the top layer (\(mv?.count ?? 0))")
            }
            // Lower thumb selected (a touch on it): ↑ / ⇧↓ move it; ⇧↑ past the upper thumb pushes it up.
            vc.setLayerRange(10, mid); _ = await core(10...mid)
            vc.win.lowerThumbActive = true
            await layerKey("lower ↑", .keyboardUpArrow, [], 11...mid)
            await layerKey("lower ⇧↓", .keyboardDownArrow, .shift, 6...mid)
            vc.setLayerRange(mid - 2, mid); _ = await core((mid - 2)...mid)
            await layerKey("lower ⇧↑ past the upper", .keyboardUpArrow, .shift, (mid + 3)...(mid + 3))
            vc.win.lowerThumbActive = false
            // Upper thumb ⇧↓ past the lower one pushes it down.
            vc.setLayerRange(mid - 2, mid); _ = await core((mid - 2)...mid)
            await layerKey("upper ⇧↓ past the lower", .keyboardDownArrow, .shift, (mid - 5)...(mid - 5))
            // A text field editing: the key is text, the range stays.
            let field = UITextField(frame: CGRect(x: 20, y: 20, width: 200, height: 30))
            vc.view.addSubview(field)
            let editing = field.becomeFirstResponder()
            let before = app.preview.range
            let tookWhileEditing = press(.keyboardUpArrow)
            let kept = await core(before)
            field.resignFirstResponder(); field.removeFromSuperview()
            results.append(editing && !tookWhileEditing && kept)
            notes.append("text field editing \(editing): ↑ taken \(tookWhileEditing), range kept \(kept)")
            vc.setLayerRange(0, top); _ = await core(0...top)
            await screen("t22-keys")
            check("t22-keys", ok && start && results.allSatisfy { $0 }, notes.joined(separator: "; "))
        }
    }
}

import UIKit

/// FLOW_ONLY=t34 (feature list T34): Preview's 2.5.1 moves slider, the tool marker it drives, the G-code window's
/// lines around the current move, the all-plates stats and the auto re-slice (commands.md "The moves slider, tool
/// marker, G-code window, all-plates stats, auto re-slice (T34)").
/// - t34-moves: after a slice the thumb is at the end (`moves.high` = count − 1, the label shows it); a finger drags the
///   UISlider's thumb to ~40 %: preview.info `moves.high` follows, the core's marker and position window appear and the
///   canvas changes (lower layers grey, the marker); → / ← step one move, → held steps 5, End / Home go to the ends, ← at 0
///   steps a layer down with the thumb at the end, ↑ a layer up (thumb at the end).
/// - t34-gcode: with Show G-code Window on, the window's rows follow the thumb (the current row changes with it).
/// - t34-marker: the tool position window sits where 2.5.1 render_position_window puts it (bottom centre of the canvas
///   above the moves slider, not at the marker) and its rows follow the thumb; unfolded, the properties table is above
///   the rows in the same window, which grows upwards; with the thumb at the end the window goes.
/// - t34-one-layer: IMSlider one-layer mode (L, the button under the layer slider): the middle layer alone (thumb at
///   the top), ↑ one layer up, ← at move 0 one layer down (one_layer sent), the button by finger turns it off (whole
///   print), on again restores the layer it left, and with the thumb below the top it keeps the thumb's layer.
/// - t34-stats: two plates with objects: the plate toolbar's all-plates item shows ("Slice all", 1 / 2 after one plate);
///   a finger on it slices every plate, then the stats window opens (filament rows, time); a second tap opens it at once.
/// - t34-reslice: with Preferences > Auto slice after changes on (delay 0), a setting changed while Preview shows (the
///   plate's objects drawn, no valid result) re-slices once, from the core (no slice.start from the app); in Prepare a
///   change slices nothing, and opening Preview then slices once (the app's slice, no second one from the core).
extension ScriptedFlow {
    static let t34Steps = ["t34-moves", "t34-gcode", "t34-marker", "t34-one-layer", "t34-stats", "t34-reslice"]

    static func partCT34(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2, let benchy = app.objects.last?.id else {
            for s in t34Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core's toolpaths and stats" : "fixtures missing") }
            return
        }
        vc.win.gizmo = nil
        let canvas = vc.canvas
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func allViews(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(allViews) }
        func slider() -> UISlider? {
            allViews(vc.view).compactMap { $0 as? UISlider }.first { $0.accessibilityIdentifier == "movesSlider" && $0.window != nil }
        }
        func sliderLabel() -> String? {
            allViews(vc.view).compactMap { $0 as? UILabel }.first { $0.accessibilityIdentifier == "movesSliderLabel" && $0.window != nil }?.text
        }
        func moves() -> PreviewMoves? { app.preview.moves }
        func closeTip() async {
            let tip = await wait(1) { vc.topPresenter is UIAlertController }
            if tip { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        func sliced() async -> Bool {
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
        func key(_ code: UIKeyboardHIDUsage, repeating: Bool = false) -> Bool {
            vc.handleCanvasKey(keyCode: code, chars: "", mods: [], repeating: repeating)
        }
        func m(_ x: PreviewMoves?) -> String { x.map { "\($0.high)/\($0.count)" } ?? "none" }
        /// The canvas area left of the layer slider's column, above the moves slider: fractions of the screen.
        func canvasArea() -> CGRect {
            let f = canvas.convert(canvas.bounds, to: vc.view), s = vc.view.bounds.size
            return CGRect(x: f.minX / s.width, y: f.minY / s.height, width: (f.width - 90) / s.width, height: (f.height - 140) / s.height)
        }

        if want("t34-moves") {
            vc.win.tab = .preview
            let ok = await sliced()
            let m0 = moves(), r0 = app.preview.range
            let s0 = slider()
            let atEnd = m0.map { $0.count > 1 && $0.high == $0.count - 1 && $0.enabled } ?? false
            let sliderOK = s0.map { Int($0.maximumValue) == (m0?.count ?? 0) - 1 && Int($0.value.rounded()) == m0?.high && $0.isEnabled } ?? false
            let label0 = sliderLabel()
            await screen("t34-moves-end"); let endShot = shot("t34-moves-end")
            // A finger on the thumb, dragged to 40 % of the track.
            var by = "none", dragged = false, fingerNote = ""
            if var s = s0, let count = m0?.count {
                // Before the finger: the slider and the core's thumb at rest (the same view, frame and moves twice, 300 ms
                // apart), so the points below are where the thumb and the track still are when the finger lands.
                var last = "", steady = false
                for _ in 0..<15 {
                    await settle(300)
                    guard let now = slider() else { last = ""; continue }
                    let state = "\(ObjectIdentifier(now).hashValue) \(now.convert(now.bounds, to: vc.view)) \(Int(now.maximumValue)) \(m(moves()))"
                    if state == last { s = now; steady = true; break }
                    last = state
                }
                let made0 = MovesSliderUIView.made, frame0 = s.convert(s.bounds, to: vc.view)
                MovesSliderUIView.flowTrace = []
                defer { MovesSliderUIView.flowTrace = nil }
                let track = s.trackRect(forBounds: s.bounds)
                let thumb = s.thumbRect(forBounds: s.bounds, trackRect: track, value: s.value)
                let a = s.convert(CGPoint(x: thumb.midX, y: thumb.midY), to: vc.view)
                let b = s.convert(CGPoint(x: track.minX + track.width * 0.4, y: thumb.midY), to: vc.view)
                let target = Int((Double(count - 1) * 0.4).rounded())
                let touch = SyntheticTouch(vc.view)
                await touch.drag(0, from: a, to: b, steps: 14, lift: false)
                // The finger comes to rest before it lifts, as a real one does. The iOS 26+ (Liquid Glass) UISlider carries
                // the thumb on after a lift with the finger's last speed: lifted straight after the moves, the thumb went
                // on from 41 to 28 (target 36; the merge smoke's 23 of 91 and earlier runs' 25-29 were the same glide).
                // So the finger rests on `b` (moves to the same point, fresh times) until the thumb stops, then lifts.
                let atMove = Int(s.value.rounded()), sentAtMove = MovesSliderUIView.flowTrace?.count ?? 0
                var thumbAt = atMove, still = 0, rests = 0
                while still < 4 && rests < 40 {
                    touch.move([0: b])
                    await SyntheticTouch.pause(40)
                    let v = Int(s.value.rounded())
                    still = v == thumbAt ? still + 1 : 0
                    thumbAt = v; rests += 1
                }
                let reached = abs(thumbAt - target) <= max(2, count / 25)
                let hit = touch.hitView(0).map { String(describing: type(of: $0)) } ?? "nothing"
                touch.up(0)
                // After the lift: the thumb at rest (the same value for 300 ms).
                var afterLift = Int(s.value.rounded()), calm = 0, looks = 0
                while calm < 6 && looks < 40 {
                    await SyntheticTouch.pause(50)
                    let v = Int(s.value.rounded())
                    calm = v == afterLift ? calm + 1 : 0
                    afterLift = v; looks += 1
                }
                let remade = MovesSliderUIView.made - made0
                let frame1 = s.window == nil ? "gone" : "\(s.convert(s.bounds, to: vc.view))"
                fingerNote = "steady \(steady), on \(hit), thumb \(thumbAt) "
                    + "(after the moves \(atMove), \(sentAtMove) sent; rested \(rests)x; after the lift \(afterLift); target \(target), a \(Int(a.x)) b \(Int(b.x)), track \(Int(track.minX))+\(Int(track.width)) thumb w \(Int(thumb.width))) reached \(reached), slider \(remade == 0 ? "kept" : "remade \(remade)x"), frame \(frame0) → \(frame1), "
                    + "sent [\((MovesSliderUIView.flowTrace ?? []).suffix(24).joined(separator: " "))]"
                dragged = await wait(4) { (moves()?.high ?? count - 1) < count - 1 }
                by = dragged ? "finger" : "finger failed"
                if !dragged {
                    vc.setMoves(Int(Double(count - 1) * 0.4))
                    dragged = await wait(4) { (moves()?.high ?? count - 1) < count - 1 }
                    by += dragged ? ", then direct" : ", direct failed"
                }
            }
            try? await Task.sleep(for: .milliseconds(300))   // the last frame's "preview" event
            _ = await wait(2) { sliderLabel() == "\(moves()?.high ?? -1)" }
            let m1 = moves()
            let near = m1.flatMap { x in m0.map { abs(Double(x.high) - Double($0.count - 1) * 0.4) <= Double($0.count) * 0.12 } } ?? false
            let marker = await wait(3) { app.preview.marker != nil }
            let position = await wait(2) { app.preview.position != nil }
            let posText = app.preview.position.map { "X \($0.x) Y \($0.y) Z \($0.z), \($0.properties.count) properties" } ?? "none"
            let label1 = sliderLabel()
            await settle(500)
            await screen("t34-moves-mid"); let midShot = shot("t34-moves-mid")
            let px = endShot.flatMap { o in midShot.map { $0.diff(o, canvasArea()) } } ?? -1
            // Keys: → ← one move, ⇧→ 5 (T22: 2.5.1's step modifier, not the repeat), End, Home, ← at 0 a layer down, ↑ a layer up.
            // The thumb the keys start from: the core's own (preview.info) once it and the app's agree twice, 200 ms apart.
            // The core applies the slider's last value on its next frame, and an older frame's event can come in before it
            // (the app then shows that older index for a moment): m1 was once 34 while the core ended at 33, so the → key
            // went 33 → 34 and its "h1 + 1" check missed (1 of 2 runs).
            var h1 = m1?.high ?? 0, lastCore = -2, settledAt = -1
            for _ in 0..<20 {
                await settle(200)
                let info = await app.run(Cmd.previewInfo, ["plate": app.currentPlate])
                let core = JSON.int(JSON.dict(info, "moves"), "high", -1)
                if core >= 0 && core == lastCore && core == moves()?.high { h1 = core; settledAt = core; break }
                lastCore = core
            }
            var trace: [String] = []
            /// One key, then `cond` within 3 s; a miss notes what the app saw meanwhile, the slider's tracking and the core's thumb.
            func keyed(_ code: UIKeyboardHIDUsage, repeating: Bool = false, _ cond: () -> Bool) async -> Bool {
                let tracking = slider()?.isTracking ?? false
                var seen = [moves()?.high ?? -1]
                let took = key(code, repeating: repeating)
                let met = await wait(3) {
                    if let h = moves()?.high, h != seen.last { seen.append(h) }
                    return cond()
                }
                if !met {
                    let info = await app.run(Cmd.previewInfo, ["plate": app.currentPlate])
                    let core = JSON.int(JSON.dict(info, "moves"), "high", -1)
                    trace.append("key \(code.rawValue) missed: took \(took), tracking \(tracking), app saw \(seen), core's thumb \(core)")
                }
                return took && met
            }
            let right = await keyed(.keyboardRightArrow) { moves()?.high == h1 + 1 }
            let left = await keyed(.keyboardLeftArrow) { moves()?.high == h1 }
            let end = await keyed(.keyboardEnd) { moves().map { $0.high == $0.count - 1 } ?? false }
            let home = await keyed(.keyboardHome) { moves()?.high == 0 }
            let took5 = vc.handleCanvasKey(keyCode: .keyboardRightArrow, chars: "", mods: .shift)
            let held = await wait(3) { moves()?.high == 5 } && took5
            _ = await keyed(.keyboardHome) { moves()?.high == 0 }
            let top = app.preview.range.upperBound
            let down = await keyed(.keyboardLeftArrow) { app.preview.range.upperBound == top - 1 && (moves().map { $0.high == $0.count - 1 } ?? false) }
            let up = await keyed(.keyboardUpArrow) { app.preview.range.upperBound == top && (moves().map { $0.high == $0.count - 1 } ?? false) }
            let pass = settledAt >= 0 && ok && atEnd && sliderOK && label0 == "\(m0?.high ?? -1)" && dragged && by == "finger" && near && marker && position
                && label1 == "\(m1?.high ?? -1)" && px > 2000 && right && left && end && home && held && down && up
            check("t34-moves", pass,
                  "sliced \(ok); layers \(r0.lowerBound)…\(r0.upperBound); moves \(m(m0)) at the end \(atEnd), slider max/value/enabled \(sliderOK), label \(label0 ?? "-"); "
                  + "drag by \(by) → \(m(m1)) (near 40 % \(near))" + " [\(fingerNote)]" + ", label \(label1 ?? "-"), marker \(app.preview.marker.map { $0.map { String(format: "%.1f", $0) }.joined(separator: ",") } ?? "none"), "
                  + "position window \(posText); \(px) px changed; keys → \(right) ← \(left) End \(end) Home \(home) ⇧→ +5 \(held), "
                  + "← at 0 layer \(top) → \(top - 1) \(down), ↑ back \(up); keys from \(settledAt) (core settled)" + (trace.isEmpty ? "" : "; " + trace.joined(separator: "; ")))
        }

        if want("t34-gcode") {
            vc.win.tab = .preview
            let ok = await sliced()
            let k = "show_gcode_window"
            await app.refreshViewOptions()
            let wasOn = JSON.bool(app.viewOptions, k)
            if !wasOn { app.setViewOption(k, true); _ = await wait(3) { JSON.bool(app.viewOptions, k) } }
            let count = moves()?.count ?? 0
            vc.setMoves(count / 2); _ = await wait(3) { moves()?.high == count / 2 }
            await settle(400)
            let ma = moves(), la = await app.gcodeLines(count: 21), ca = la.first { $0.current }
            await screen("t34-gcode-a")
            let step = max(3, count / 5)
            vc.setMoves(min(count - 1, count / 2 + step)); _ = await wait(3) { moves()?.high == min(count - 1, count / 2 + step) }
            await settle(400)
            let mb = moves(), lb = await app.gcodeLines(count: 21), cb = lb.first { $0.current }
            await screen("t34-gcode-b")
            if !wasOn { app.setViewOption(k, false); _ = await wait(3) { !JSON.bool(app.viewOptions, k) } }
            _ = key(.keyboardEnd)
            func row(_ l: GcodeLine?) -> String { l.map { "\($0.id) \($0.command)\($0.parameters)" } ?? "none" }
            let pass = ok && count > 10 && la.count >= 10 && ca != nil && cb != nil && ca?.id != cb?.id && (cb?.id ?? 0) > (ca?.id ?? 0)
            check("t34-gcode", pass,
                  "sliced \(ok); thumb \(m(ma)) line \(ma?.line ?? -1): \(la.count) rows, current \(row(ca)); thumb \(m(mb)) line \(mb?.line ?? -1): current \(row(cb))")
        }

        if want("t34-marker") {
            vc.win.tab = .preview
            let ok = await sliced()
            let count = moves()?.count ?? 0
            func window() -> CGRect? { FlowTargets.shared.frame("marker-window", in: vc.view) }
            func table() -> CGRect? { FlowTargets.shared.frame("marker-properties-table", in: vc.view) }
            func pos() -> String { app.preview.position.map { "\($0.x) \($0.y) \($0.z)" } ?? "none" }
            func r(_ f: CGRect?) -> String { f.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))x\(Int($0.height))" } ?? "none" }
            let k1 = count * 3 / 10, k2 = count * 7 / 10
            vc.setMoves(k1); _ = await wait(3) { moves()?.high == k1 && app.preview.position != nil }
            await settle(400)
            await closeTip()
            let p1 = pos(), w1 = window()
            // The moves slider's box (the UIKit view holding the UISlider and its label) and the canvas, in vc.view.
            let box = slider()?.superview.map { $0.convert($0.bounds, to: vc.view) }
            let cf = canvas.convert(canvas.bounds, to: vc.view)
            vc.setMoves(k2); _ = await wait(3) { moves()?.high == k2 }
            _ = await wait(2) { pos() != p1 }
            await settle(400)
            let p2 = pos(), w2 = window()
            /// 2.5.1: centred on the sequential view, its bottom on the slider's top (pivot 0.5, 1), inside the canvas.
            func placed(_ w: CGRect?) -> Bool {
                guard let w, let b = box else { return false }
                return abs(w.midX - b.midX) <= 3 && w.maxY <= b.minY + 2 && b.minY - w.maxY <= 24 && cf.insetBy(dx: -1, dy: -1).contains(w)
            }
            let follows = p1 != "none" && p2 != "none" && p1 != p2 && placed(w1) && placed(w2)
            await screen("t34-marker")
            // The chevron: the properties table above the rows, the window growing upwards (its bottom stays).
            let folded = window()
            let opened = FlowTargets.shared.activate("marker-properties")
            _ = await wait(2) { table() != nil }
            await settle(300)
            let unfolded = window(), t = table()
            let grows = folded.flatMap { f in unfolded.map { u in abs(u.maxY - f.maxY) <= 2 && u.height > f.height + 40 && placed(u) } } ?? false
            let above = t.flatMap { t in unfolded.map { u in u.insetBy(dx: -1, dy: -1).contains(t) && t.minY - u.minY < 20 } } ?? false
            await screen("t34-marker-properties")
            _ = FlowTargets.shared.activate("marker-properties")
            let closed = await wait(2) { table() == nil }
            // The thumb at the end: no position, no window.
            _ = key(.keyboardEnd)
            let gone = await wait(3) { app.preview.position == nil }
            await settle(300)
            let noWindow = window() == nil
            check("t34-marker", ok && follows && opened && grows && above && closed && gone && noWindow,
                  "sliced \(ok); thumb \(k1)/\(count): \(p1) window \(r(w1)); thumb \(k2): \(p2) window \(r(w2)); slider box \(r(box)), canvas \(r(cf)); "
                  + "bottom centre above the slider, rows follow \(follows); properties: window \(r(folded)) → \(r(unfolded)), table \(r(t)), "
                  + "grows upwards \(grows), table above the rows \(above), folded again \(closed); End: position gone \(gone), window gone \(noWindow)")
        }

        if want("t34-one-layer") {
            vc.win.tab = .preview
            let ok = await sliced()
            let top = app.preview.layers.count - 1, mid = top / 2
            func lKey() -> Bool { vc.handleCanvasKey(keyCode: .keyboardL, chars: "l", mods: []) }
            func span(_ x: ClosedRange<Int>) -> String { "\(x.lowerBound)…\(x.upperBound)" }
            /// The core's own range, read once a frame has applied the last previewSet.
            func coreRange() async -> String { await settle(300); await app.refreshPreview(); return span(app.preview.range) }
            vc.win.oneLayer = false; vc.win.oneLayerBackup = nil
            vc.setLayerRange(0, top); _ = await wait(2) { app.preview.range == 0...top }
            await settle(500)
            await closeTip()
            await screen("t34-one-layer-off"); let offShot = shot("t34-one-layer-off")
            // L with the thumb at the top: the middle layer alone.
            let took = lKey()
            let on = await wait(2) { vc.win.oneLayer && app.preview.range == mid...mid }
            let core1 = await coreRange()
            await settle(400)
            await screen("t34-one-layer-on"); let onShot = shot("t34-one-layer-on")
            let px = offShot.flatMap { o in onShot.map { $0.diff(o, canvasArea()) } } ?? -1
            // ↑: one layer up, still one layer; ← at move 0: one layer down (the core's one_layer), thumb at the end.
            _ = key(.keyboardUpArrow)
            let up = await wait(3) { app.preview.range == (mid + 1)...(mid + 1) }
            _ = key(.keyboardHome); _ = await wait(3) { moves()?.high == 0 }
            _ = key(.keyboardLeftArrow)
            let down = await wait(3) { app.preview.range == mid...mid && (moves().map { $0.high == $0.count - 1 } ?? false) }
            let core2 = await coreRange()
            // The button under the layer slider: a finger, else its action (synthetic taps on SwiftUI buttons over glass don't
            // always take): off, the whole print again.
            var by = "not on screen"
            await closeTip()
            if let f = FlowTargets.shared.frame("one-layer", in: vc.view) {
                await SyntheticTouch(vc.view).tap(at: CGPoint(x: f.midX, y: f.midY))
                if await wait(2, { !vc.win.oneLayer }) { by = "finger" } else { by = FlowTargets.shared.activate("one-layer") ? "action" : "failed" }
            }
            let off = await wait(2) { !vc.win.oneLayer && app.preview.range == 0...top }
            // On again with the thumb at the top: the layer it left (the backup).
            _ = lKey()
            let restored = await wait(2) { vc.win.oneLayer && app.preview.range == mid...mid }
            // Off, the thumb below the top, on: the thumb's layer.
            _ = lKey(); _ = await wait(2) { !vc.win.oneLayer }
            let k = max(1, top / 4)
            vc.setLayerRange(0, k); _ = await wait(2) { app.preview.range == 0...k }
            _ = lKey()
            let kept = await wait(2) { vc.win.oneLayer && app.preview.range == k...k }
            _ = lKey()
            let allBack = await wait(2) { !vc.win.oneLayer && app.preview.range == 0...top }
            let core3 = await coreRange()
            let pass = ok && top > 4 && took && on && core1 == span(mid...mid) && px > 2000 && up && down && core2 == span(mid...mid)
                && ["finger", "action"].contains(by) && off && restored && kept && allBack && core3 == span(0...top)
            check("t34-one-layer", pass,
                  "sliced \(ok); layers 0…\(top); L → one layer \(mid) \(on) (core \(core1)), \(px) px changed; ↑ → \(mid + 1) \(up); "
                  + "← at move 0 → \(mid), thumb at the end \(down) (core \(core2)); button by \(by): whole print \(off); "
                  + "L at the top → back to \(mid) \(restored); thumb at \(k), L → \(k) \(kept); off → 0…\(top) \(allBack) (core \(core3))")
        }

        if want("t34-stats") {
            // Two plates with objects: Benchy alone on plate 2 (index 1), as t5.
            vc.win.tab = .prepare
            await settle()
            let addedPlate = app.plates.count < 2
            if addedPlate { app.addPlate(); _ = await wait(4) { app.plates.count >= 2 } }
            let home = app.objects.last?.plate ?? 0
            if home != 1 {
                app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
                app.moveSelection(toPlate: 1); _ = await wait(5) { app.objects.last?.plate == 1 }
            }
            app.deselectAll()
            if app.currentPlate != 0 { app.selectPlate(0); _ = await wait(3) { app.currentPlate == 0 } }
            vc.win.tab = .preview   // plate 1 sliced on entering Preview
            let one = await sliced()
            let half = await wait(6) { app.allPlatesStats.showItem && app.allPlatesStats.state == "slicing" }
            let s1 = app.allPlatesStats
            await settle(400)
            let chip = FlowTargets.shared.frame("all-plates-stats", in: vc.view)
            await screen("t34-stats-half")
            /// A finger on the item, else its own action (SwiftUI buttons in the plate bar don't always take synthetic taps).
            func tapChip(_ done: () -> Bool) async -> String {
                guard let f = FlowTargets.shared.frame("all-plates-stats", in: vc.view) else { return "not on screen" }
                await closeTip()
                await SyntheticTouch(vc.view).tap(at: CGPoint(x: f.midX, y: f.midY))
                if await wait(3, done) { return "finger" }
                return FlowTargets.shared.activate("all-plates-stats") ? "action" : "failed"
            }
            let sent0 = app.sliceStartsSent
            let by = await tapChip { app.sliceStartsSent > sent0 }
            let all = await wait(400) { app.allPlatesStats.state == "sliced" && !app.slice.isRunning }
            let opened = await wait(10) { vc.topPresenter.view.accessibilityIdentifier == "allPlatesStats" }
            let s2 = app.allPlatesStats
            await settle(600)
            await screen("t34-stats-window")
            if opened { vc.topPresenter.dismiss(animated: false); _ = await wait(3) { vc.topPresenter.view.accessibilityIdentifier != "allPlatesStats" } }
            // A second tap opens it at once (every plate sliced).
            await closeTip()
            let sent1 = app.sliceStartsSent
            let by2 = await tapChip { vc.topPresenter.view.accessibilityIdentifier == "allPlatesStats" }
            let again = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "allPlatesStats" }
            if again { vc.topPresenter.dismiss(animated: false); _ = await wait(3) { vc.topPresenter.view.accessibilityIdentifier != "allPlatesStats" } }
            let noSlice = app.sliceStartsSent == sent1
            // Back to the fixtures' layout.
            vc.win.tab = .prepare
            await settle()
            if home != 1 {
                // moveSelection sends nothing until the selection is back from the core (it was skipped before, so Benchy
                // stayed on plate 2 for the later groups).
                app.select(object: benchy); _ = await wait(3) { app.selection == [benchy] }
                app.moveSelection(toPlate: home); _ = await wait(5) { app.objects.last?.plate == home }
            }
            if addedPlate, app.plates.count > 1, !app.objects.contains(where: { $0.plate == 1 }) { app.deletePlate(1); _ = await wait(4) { app.plates.count == 1 } }
            app.deselectAll()
            let pass = one && half && Int(s1.percent.rounded()) == 50 && chip != nil && ["finger", "action"].contains(by) && all && opened && s2.opens
                && !s2.rows.isEmpty && s2.columns.first == "Filament" && !s2.timeText.isEmpty && again && noSlice
            check("t34-stats", pass,
                  "plate 1 sliced \(one); item \(s1.showItem) \(s1.state) \(Int(s1.percent)) % of \(s1.plates.count) plates, on screen \(chip != nil); "
                  + "tap by \(by) → slice all, \(s2.state) valid \(s2.valid); window opened \(opened): \(s2.title) [\(s2.columns.joined(separator: ", "))] "
                  + "\(s2.rows.count) rows (\(s2.rows.first?.cells.joined(separator: " | ") ?? "-")), \(s2.timeLabel) \(s2.timeText), \(s2.costLabel) \(s2.costText); "
                  + "second tap by \(by2) opened \(again), no slice \(noSlice)")
        }

        if want("t34-reslice") {
            vc.win.tab = .preview
            let ok = await sliced()
            // Preferences > Auto slice after changes (kind auto_reslice: value, interval in seconds)
            func find(_ x: Any) -> [String: Any]? {
                if let d = x as? [String: Any] {
                    if JSON.string(d, "kind") == "auto_reslice" { return d }
                    for v in d.values { if let f = find(v) { return f } }
                } else if let a = x as? [Any] { for v in a { if let f = find(v) { return f } } }
                return nil
            }
            let item = find(await app.run("prefs.get", [:]) ?? [:])
            let was = JSON.bool(item, "value"), wasInterval = JSON.string(item, "interval", "0")
            _ = await app.run("prefs.set", ["kind": "auto_reslice", "value": true, "interval": "0"])
            // In Preview: a setting change re-slices once, from the core.
            let sent0 = app.sliceStartsSent, ev0 = app.sliceStartedEvents, done0 = app.sliceDoneEvents
            _ = await app.run(Cmd.configSet, ["type": "print", "key": "travel_speed", "value": "300"])
            let invalidated = await wait(5) { !app.plateSliced }
            let started = await wait(20) { app.sliceStartedEvents > ev0 }
            let done = await wait(300) { app.plateSliced && !app.slice.isRunning }
            try? await Task.sleep(for: .milliseconds(2500))
            let inPreview = (sent: app.sliceStartsSent - sent0, core: app.sliceStartedEvents - ev0, done: app.sliceDoneEvents - done0)
            await settle(400)
            await screen("t34-reslice-preview")
            // In Prepare: nothing slices; opening Preview slices once (the app's).
            vc.win.tab = .prepare
            await settle(600)
            let sent1 = app.sliceStartsSent, ev1 = app.sliceStartedEvents, done1 = app.sliceDoneEvents
            _ = await app.run(Cmd.configSet, ["type": "print", "key": "travel_speed", "value": "250"])
            let invalidated2 = await wait(5) { !app.plateSliced }
            try? await Task.sleep(for: .milliseconds(2500))
            let inPrepare = app.sliceStartedEvents - ev1
            vc.win.tab = .preview
            let done2 = await wait(300) { app.plateSliced && !app.slice.isRunning }
            try? await Task.sleep(for: .milliseconds(2500))
            let opening = (sent: app.sliceStartsSent - sent1, core: app.sliceStartedEvents - ev1, done: app.sliceDoneEvents - done1)
            // Put things back: the preference first (no re-slice for the discard), then the preset.
            _ = await app.run("prefs.set", ["kind": "auto_reslice", "value": was, "interval": wasInterval])
            _ = await app.run(Cmd.presetsDiscard, ["type": "print"]); await app.refreshPresets()
            await closeTip()
            let pass = ok && item != nil && invalidated && started && done && inPreview.sent == 0 && inPreview.core == 1 && inPreview.done == 1
                && invalidated2 && inPrepare == 0 && done2 && opening.sent == 1 && opening.core == 0 && opening.done == 1
            check("t34-reslice", pass,
                  "sliced \(ok); pref found \(item != nil) (was \(was), \(wasInterval) s); in Preview: invalidated \(invalidated), core slice started \(started), done \(done): "
                  + "app slice.start \(inPreview.sent), core slice_started \(inPreview.core), slices done \(inPreview.done); in Prepare: invalidated \(invalidated2), "
                  + "slice_started \(inPrepare); opening Preview: done \(done2), app slice.start \(opening.sent), core slice_started \(opening.core), slices done \(opening.done); restored")
        }
        vc.win.tab = .prepare
        await settle()
    }
}

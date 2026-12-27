import UIKit

/// FLOW_ONLY=t30 (feature list T30): 2.5.1's Arrange options window on the core's arrange.options*. Every control is
/// UIKit in a popover, so each step uses a real finger (the toolbar item, the slider, the check boxes, the buttons); the
/// number box is typed into, then Return.
/// - t30-open: a finger on the toolbar's Arrange item opens the window and arranges nothing; its rows top to bottom
///   (Spacing slider 0-100 + box, the note, the check boxes with Avoid extrusion calibration region only when the core
///   shows it, Arrange / Reset); a second finger on the item closes it.
/// - t30-options: the slider dragged by finger → the core's distance and the box; the box: 150 (past the slider), "abc"
///   (put back), -5 (→ 0); Auto rotate by finger → Align to Y axis greyed and off; the app config keys hold the values;
///   closed and reopened, the window shows them again.
/// - t30-arrange: spacing 60, Arrange by finger → the objects move and the window stays; spacing 2, Arrange → closer.
/// - t30-sequence: by object printing → the window shows the by-object set (its own spacing, its own key); back to by
///   layer → the by-layer spacing again.
/// - t30-reset: Reset by finger → defaults and the stored keys erased; the arranges undone.
extension ScriptedFlow {
    static let t30Steps = ["t30-open", "t30-options", "t30-arrange", "t30-sequence", "t30-reset"]

    static func partCT30(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.objects.count >= 2, let cc = vc.canvasController else {
            for s in t30Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the core keeps the arrange options" : "fixtures missing") }
            return
        }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        let canvas = vc.canvas
        func settle(_ ms: Int = 300) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func closeAlert(_ s: Double = 1.0) async -> String? {
            guard await wait(s, { vc.topPresenter is UIAlertController }), let a = vc.topPresenter as? UIAlertController else { return nil }
            let text = "\(a.title ?? "") \(a.message ?? "")"
            vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) }
            return text
        }
        func panel() -> ArrangeOptionsController? { cc.arrangePanel.flatMap { $0.viewIfLoaded?.window == nil ? nil : $0 } }
        func allViews(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(allViews) }
        func pv(_ id: String) -> UIView? {
            panel().flatMap { p in allViews(p.view).first { $0.accessibilityIdentifier == id && $0.bounds.height > 0 } }
        }
        func box() -> UITextField? { pv("arrange-spacing-field") as? UITextField }
        func slider() -> UISlider? { pv("arrange-spacing-slider") as? UISlider }
        func checkBox(_ k: String) -> UIButton? { pv("arrange-\(k)") as? UIButton }
        func button(_ id: String) -> UIButton? { pv(id) as? UIButton }
        func title(_ b: UIButton) -> String {
            if let a = b.configuration?.attributedTitle { return String(a.characters) }
            return b.configuration?.title ?? ""
        }
        /// A real finger on a view's centre, when nothing covers it there. "" or what went wrong.
        func finger(_ v: UIView?, _ name: String) async -> String {
            guard let v, let w = v.window else { return "\(name) missing" }
            let mid = v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: nil)
            // The popover's content takes touches once its presentation has ended.
            _ = await wait(2) { w.hitTest(mid, with: nil).map { $0 === v || $0.isDescendant(of: v) } ?? false }
            guard let hit = w.hitTest(mid, with: nil) else { return "\(name): nothing at its centre" }
            guard hit === v || hit.isDescendant(of: v) else { return "\(name) covered by \(String(describing: Swift.type(of: hit)))" }
            await SyntheticTouch(v).tap(at: CGPoint(x: v.bounds.midX, y: v.bounds.midY))
            await settle()
            return ""
        }
        /// The toolbar item by finger. While the window is open a finger there lands on the popover's dimming view, which
        /// closes it; under the emulated landscape the popover draws sideways over the item, so then the item's own action
        /// stands in (said in the result). "" (finger), "action: …", or what went wrong.
        func fingerTool() async -> String {
            guard let v = cc.toolItemView("arrange"), let w = v.window else { return "toolbar item missing" }
            if let p = panel() {
                let pt = v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: w)
                let hit = w.hitTest(pt, with: nil)
                if let h = hit, let container = p.view.superview, h.isDescendant(of: container) {
                    cc.toggleArrangePanel(); await settle()
                    return "action: the item is under the sideways popover"
                }
                await SyntheticTouch(w).tap(at: pt)
                if await wait(2, { panel() == nil }) { return "" }
                cc.toggleArrangePanel(); await settle()
                return "action: a synthetic finger outside the popover is not delivered"
            }
            return await finger(v, "toolbar item")
        }
        /// A finger on an empty spot of the canvas (left of the objects), outside the window: closes it, and is not a pick.
        func fingerCanvas() async -> String {
            guard let w = canvas.window, let p = panel() else { return "no window open" }
            let pt = canvas.convert(CGPoint(x: canvas.bounds.width * 0.08, y: canvas.bounds.height * 0.35), to: w)
            if let h = w.hitTest(pt, with: nil), let container = p.view.superview, h.isDescendant(of: container) { return "the spot is under the window" }
            await SyntheticTouch(w).tap(at: pt)
            await settle()
            return ""
        }
        func open() async -> Bool {
            if panel() != nil { return true }
            _ = await fingerTool()
            return await wait(4) { panel().map { !$0.isBeingPresented && $0.transitionCoordinator == nil } ?? false && app.arrangeOptions != nil }
        }
        /// Esc: the window's key command (the desktop's Esc closes it too).
        func esc() async -> Bool {
            guard let p = panel(), let k = p.keyCommands?.first(where: { $0.input == UIKeyCommand.inputEscape }), let sel = k.action else { return false }
            p.perform(sel)
            return await wait(4) { panel() == nil }
        }
        func shut() async -> Bool { panel() == nil ? true : await esc() }
        func typeBox(_ text: String) async -> String {
            guard let f = box() else { return "box missing" }
            _ = f.becomeFirstResponder()
            _ = await wait(2) { f.isFirstResponder }
            if f.isFirstResponder { f.selectAll(nil); f.insertText(text) } else { f.text = text }
            _ = f.delegate?.textFieldShouldReturn?(f)
            await settle()
            return "\"\(text)\""
        }
        func opts() async -> [String: Any] { (try? await e.call(Cmd.arrangeOptions)) ?? [:] }
        func dist() async -> Double { JSON.double(await opts(), "distance", -1) }
        func cfg(_ key: String) async -> String {
            JSON.string((try? await e.call("app.get", ["key": key, "section": "arrange"])) ?? [:], "result", "?")
        }
        func truthy(_ s: String) -> Bool { s == "true" || s == "1" }
        func state() async -> [String: Any] { (try? await e.call(Cmd.projectState)) ?? [:] }
        func offsets(_ s: [String: Any]) -> [[Double]] {
            JSON.array(s, "objects").map { JSON.doubles(JSON.array($0, "instances").first, "offset") }
        }
        func gap(_ o: [[Double]]) -> Double {
            guard o.count >= 2, o[0].count >= 2, o[1].count >= 2 else { return -1 }
            return hypot(o[0][0] - o[1][0], o[0][1] - o[1][1])
        }
        func fmt(_ o: [[Double]]) -> String { o.map { $0.prefix(2).map { String(format: "%.1f", $0) }.joined(separator: ",") }.joined(separator: " | ") }
        func moved(_ a: [[Double]], _ b: [[Double]]) -> Bool {
            zip(a, b).contains { x, y in zip(x, y).contains { abs($0 - $1) > 0.05 } }
        }
        func shownBox() -> String { box()?.text ?? "-" }
        func checked(_ k: String) -> Bool { checkBox(k)?.accessibilityValue == "1" }

        _ = await closeAlert(0.5)
        app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        canvas.setView("iso"); canvas.zoom(to: "plate"); await settle(500)
        // A known start: the by-layer set at its defaults (the keys erased), as the window's Reset leaves it.
        _ = try? await e.call(Cmd.configSet, ["type": "print", "key": "print_sequence", "value": "by layer"])
        _ = try? await e.call(Cmd.arrangeOptionsReset)
        let start = offsets(await state())

        if want("t30-open") {
            var notes: [String] = []
            let u0 = JSON.string(await state(), "undo_name")
            let f1 = await fingerTool()
            let opened = await wait(4) { panel() != nil && app.arrangeOptions != nil }
            _ = await wait(3) { app.arrangeOptions?.mode == "fff" }
            try? await Task.sleep(for: .milliseconds(800))   // an arrange would have started by now
            let s1 = await state()
            let still = !moved(start, offsets(s1)) && JSON.string(s1, "undo_name") == u0 && !app.busy
            let pressed = cc.arrangeItemPressed
            let o = await opts()
            let labels = JSON.dict(o, "labels")
            var rows = false, texts = "", sliderOK = false, boxText = "-", hiddenOK = false, alignOK = false
            if let p = panel(), let s = slider(), let b = box(), let note = pv("arrange-auto-note") as? UILabel,
               let rot = checkBox("enable_rotation"), let multi = checkBox("allow_multi_materials_on_same_plate"),
               let align = checkBox("align_to_y_axis"), let avoid = pv("arrange-avoid_extrusion_cali_region") ?? allViews(p.view).first(where: { $0.accessibilityIdentifier == "arrange-avoid_extrusion_cali_region" }),
               let run = button("arrange-run"), let reset = button("arrange-reset") {
                // Top to bottom in the window (one common ancestor: the panel's view)
                let ys = [s, note, rot, multi, align, run].map { $0.convert($0.bounds, to: p.view).midY }
                rows = zip(ys, ys.dropFirst()).allSatisfy { $0 < $1 } && abs(s.convert(s.bounds, to: p.view).midY - b.convert(b.bounds, to: p.view).midY) < 4
                    && abs(run.convert(run.bounds, to: p.view).midY - reset.convert(reset.bounds, to: p.view).midY) < 4
                boxText = b.text ?? "-"
                sliderOK = s.minimumValue == 0 && s.maximumValue == 100 && b.text == "0.00"
                hiddenOK = avoid.isHidden == !JSON.bool(o, "show_avoid_extrusion_cali_region")
                alignOK = align.isEnabled == JSON.bool(o, "align_to_y_axis_enabled") && (align.accessibilityValue == "1") == JSON.bool(o, "align_to_y_axis")
                let titles = [rot, multi, align, run, reset].map(title)
                texts = ([note.text ?? ""] + titles).joined(separator: " / ")
                let want = [JSON.string(labels, "auto_spacing"), JSON.string(labels, "enable_rotation"), JSON.string(labels, "allow_multi_materials_on_same_plate"),
                            JSON.string(labels, "align_to_y_axis"), JSON.string(labels, "arrange"), JSON.string(labels, "reset")]
                rows = rows && ([note.text ?? ""] + titles) == want && want.first == "0 means auto spacing."
            }
            await screen("t30-popup")
            // The item again: closed (its toggle); then open by finger and a finger on the empty canvas closes it, no pick.
            let f2 = await fingerTool()
            let closed = await wait(4) { panel() == nil }
            let unpressed = !cc.arrangeItemPressed
            let picked = app.objects[0].id
            app.select(object: picked); _ = await wait(3) { app.selection == [picked] }
            let f3 = await fingerTool()
            let reopened = await wait(4) { panel().map { !$0.isBeingPresented && $0.transitionCoordinator == nil } ?? false }
            // A finger on the empty canvas: UIKit's outside-tap dismissal takes no synthetic touch (it reaches neither the
            // dimming view nor the canvas), so Esc closes it then; the selection shows the touch was no pick.
            let f4 = await fingerCanvas()
            var canvasClosed = await wait(3) { panel() == nil }
            let how = canvasClosed ? "finger" : "Esc (the synthetic finger is not delivered outside a popover)"
            if !canvasClosed { canvasClosed = await esc() }
            try? await Task.sleep(for: .milliseconds(400))
            let noPick = app.selection == [picked]   // a pick on the empty bed would have cleared it
            app.deselectAll(); _ = await wait(3) { !app.hasSelection }
            let s2 = await state()
            // GLCanvas3D::_init_main_toolbar: the item's tooltip names both shortcuts, one per line.
            let tip = cc.toolItemTooltip("arrange") ?? "-"
            let tipOK = tip == "Arrange all objects [A]\nArrange objects on selected plates [Shift+A]"
            let ok = f1.isEmpty && opened && still && pressed && rows && sliderOK && hiddenOK && alignOK && (f2.isEmpty || f2.hasPrefix("action")) && closed && unpressed
                && f3.isEmpty && reopened && f4.isEmpty && canvasClosed && noPick && !moved(start, offsets(s2)) && tipOK
            notes.append("tooltip \(tipOK) \"\(tip.replacingOccurrences(of: "\n", with: " / "))\"")
            notes.append("finger on Arrange \(f1.isEmpty ? "ok" : f1) → window \(opened) (mode \(JSON.string(o, "mode"))), nothing arranged \(still) (undo \"\(u0)\"), item pressed \(pressed)")
            notes.append("rows in order with the core's labels \(rows) [\(texts)]; slider 0-100, box \(boxText) \(sliderOK); avoid-cali hidden as the core says \(hiddenOK); align to Y \(alignOK)")
            notes.append("item again (\(f2.isEmpty ? "finger" : f2)) → closed \(closed), item released \(unpressed); finger → open \(f3.isEmpty ? "ok" : f3) \(reopened); finger on the empty canvas \(f4.isEmpty ? "ok" : f4) → closed by \(how) \(canvasClosed), not a pick (the selection kept) \(noPick)")
            check("t30-open", ok, notes.joined(separator: "; "))
        }

        if want("t30-options") {
            var notes: [String] = []
            let up = await open()
            // The slider's thumb dragged by finger to 30 % of its track.
            var dragOK = false, d1 = -1.0
            if let s = slider() {
                let track = s.trackRect(forBounds: s.bounds)
                let thumb = s.thumbRect(forBounds: s.bounds, trackRect: track, value: s.value)
                await SyntheticTouch(s).drag(0, from: CGPoint(x: thumb.midX, y: thumb.midY),
                                             to: CGPoint(x: track.minX + track.width * 0.3, y: thumb.midY), steps: 14)
                for _ in 0..<20 { d1 = await dist(); if d1 > 5 { break }; try? await Task.sleep(for: .milliseconds(150)) }
                _ = await wait(2) { shownBox() == ArrangeOptions.distanceText(d1) }
                dragOK = d1 > 15 && d1 < 45 && shownBox() == ArrangeOptions.distanceText(d1) && abs(Double(s.value) - d1) < 0.06
            }
            notes.append("window \(up); slider by finger → core \(d1), box \(shownBox()) \(dragOK)")
            // The box: past the slider's end, then not a number, then below 0.
            let k1 = await typeBox("150")
            let big = await wait(4) { app.arrangeOptions?.distance == 150 }
            let d2 = await dist()
            let b2 = shownBox()
            let bigOK = big && d2 == 150 && b2 == "150.00" && slider()?.value == 100
            let k2 = await typeBox("abc")
            _ = await wait(2) { shownBox() == "150.00" }
            let dBad = await dist()
            let badOK = shownBox() == "150.00" && dBad == 150
            let k3 = await typeBox("-5")
            let zero = await wait(4) { app.arrangeOptions?.distance == 0 }
            let dNeg = await dist()
            let negOK = zero && dNeg == 0 && shownBox() == "0.00"
            notes.append("box \(k1) → core \(d2), box \(b2), slider at its end \(bigOK); \(k2) → put back \(badOK); \(k3) → 0 \(negOK)")
            // 30 again by the box, then Auto rotate by finger: Align to Y axis greyed and off.
            _ = await typeBox("30")
            _ = await wait(4) { app.arrangeOptions?.distance == 30 }
            let f1 = await finger(checkBox("enable_rotation"), "Auto rotate")
            let rotOn = await wait(4) { app.arrangeOptions?.enableRotation == true }
            _ = await wait(2) { checked("enable_rotation") }
            let o1 = await opts()
            let rotOK = rotOn && JSON.bool(o1, "enable_rotation") && checked("enable_rotation") && checkBox("align_to_y_axis")?.isEnabled == false
                && !checked("align_to_y_axis") && !JSON.bool(o1, "align_to_y_axis") && !JSON.bool(o1, "align_to_y_axis_enabled")
            await screen("t30-options")
            // 2.5.1's app config keys, section arrange (by layer: _fff)
            let kd = await cfg("min_object_distance_fff"), kr = await cfg("enable_rotation_fff")
            let stored = Double(kd) == 30 && truthy(kr)
            notes.append("Auto rotate by finger \(f1.isEmpty ? "ok" : f1) → \(rotOK) (align to Y greyed, off); stored min_object_distance_fff \"\(kd)\", enable_rotation_fff \"\(kr)\" \(stored)")
            // Closed and reopened: the window refetches and shows the same.
            let c1 = await shut()
            let r1 = await open()
            _ = await wait(3) { shownBox() == "30.00" }
            let again = c1 && r1 && shownBox() == "30.00" && checked("enable_rotation")
            // Auto rotate off again (for the arrange step), Align to Y axis enabled again.
            let f2 = await finger(checkBox("enable_rotation"), "Auto rotate")
            let rotOff = await wait(4) { app.arrangeOptions?.enableRotation == false }
            _ = await wait(2) { checkBox("align_to_y_axis")?.isEnabled == true }
            let kr2 = await cfg("enable_rotation_fff")
            let offOK = rotOff && checkBox("align_to_y_axis")?.isEnabled == true && !truthy(kr2)
            notes.append("closed and reopened \(again) (box \(shownBox())); Auto rotate off by finger \(f2.isEmpty ? "ok" : f2) → \(offOK)")
            check("t30-options", up && dragOK && bigOK && badOK && negOK && f1.isEmpty && rotOK && stored && again && f2.isEmpty && offOK,
                  notes.joined(separator: "; "))
        }

        if want("t30-arrange") {
            var notes: [String] = []
            let up = await open()
            let s0 = offsets(await state())
            _ = await typeBox("60")
            let at60 = await wait(4) { app.arrangeOptions?.distance == 60 }
            let f1 = await finger(button("arrange-run"), "Arrange")
            var s1 = s0
            for _ in 0..<40 { s1 = offsets(await state()); if moved(s0, s1) && !app.busy { break }; try? await Task.sleep(for: .milliseconds(200)) }
            _ = await wait(6) { !app.busy }
            s1 = offsets(await state())
            let undo1 = JSON.string(await state(), "undo_name")
            let stays = panel() != nil
            let err1 = await closeAlert(0.3)
            await screen("t30-arranged-60")
            notes.append("window \(up); spacing 60 \(at60); Arrange by finger \(f1.isEmpty ? "ok" : f1) → moved \(moved(s0, s1)) (\(fmt(s0)) → \(fmt(s1)), centres \(String(format: "%.1f", gap(s1))) mm, undo \"\(undo1)\"), window stays \(stays)\(err1.map { ", alert \($0)" } ?? "")")
            // Spacing 2: the same objects end closer together.
            _ = await typeBox("2")
            let at2 = await wait(4) { app.arrangeOptions?.distance == 2 }
            let f2 = await finger(button("arrange-run"), "Arrange")
            var s2 = s1
            for _ in 0..<40 { s2 = offsets(await state()); if moved(s1, s2) && !app.busy { break }; try? await Task.sleep(for: .milliseconds(200)) }
            _ = await wait(6) { !app.busy }
            s2 = offsets(await state())
            let err2 = await closeAlert(0.3)
            let closer = gap(s2) > 0 && gap(s2) < gap(s1) - 20
            let kd = await cfg("min_object_distance_fff")
            notes.append("spacing 2 \(at2); Arrange \(f2.isEmpty ? "ok" : f2) → moved \(moved(s1, s2)), centres \(String(format: "%.1f", gap(s1))) → \(String(format: "%.1f", gap(s2))) mm closer \(closer); stored \"\(kd)\"\(err2.map { ", alert \($0)" } ?? "")")
            check("t30-arrange", up && at60 && f1.isEmpty && moved(s0, s1) && stays && err1 == nil && at2 && f2.isEmpty && moved(s1, s2) && closer && Double(kd) == 2 && err2 == nil,
                  notes.joined(separator: "; "))
        }

        if want("t30-sequence") {
            var notes: [String] = []
            let layerD = await dist()
            _ = await shut()
            _ = try? await e.call(Cmd.configSet, ["type": "print", "key": "print_sequence", "value": "by object"])
            let up = await open()
            let seq = await wait(4) { app.arrangeOptions?.mode == "fff_seq_print" }
            let seqD = await dist()
            _ = await wait(2) { shownBox() == ArrangeOptions.distanceText(seqD) }
            let b1 = shownBox()
            let shows = b1 == ArrangeOptions.distanceText(seqD)
            _ = await typeBox("25")
            let set25 = await wait(4) { app.arrangeOptions?.distance == 25 }
            let kSeq = await cfg("min_object_distance_fff_seq_print"), kLayer = await cfg("min_object_distance_fff")
            let ownKey = Double(kSeq) == 25 && (Double(kLayer) ?? 0) == layerD
            await screen("t30-by-object")
            // Reset here erases the by-object keys only.
            let f1 = await finger(button("arrange-reset"), "Reset")
            let reset = await wait(4) { app.arrangeOptions?.distance == 0 }
            let kSeq2 = await cfg("min_object_distance_fff_seq_print"), kLayer2 = await cfg("min_object_distance_fff")
            let resetOK = reset && kSeq2.isEmpty && (Double(kLayer2) ?? 0) == layerD
            notes.append("by layer \(layerD) mm; by object → window \(up), mode fff_seq_print \(seq), box \(b1) for \(seqD) \(shows); 25 → stored _fff_seq_print \"\(kSeq)\", _fff still \"\(kLayer)\" \(ownKey); Reset by finger \(f1.isEmpty ? "ok" : f1) → \(resetOK) (_fff_seq_print \"\(kSeq2)\", _fff \"\(kLayer2)\")")
            _ = await shut()
            _ = await app.run(Cmd.presetsDiscard, ["type": "print"]); await app.refreshPresets()
            let back = await open()
            let fff = await wait(4) { app.arrangeOptions?.mode == "fff" && app.arrangeOptions?.distance == layerD }
            _ = await wait(2) { shownBox() == ArrangeOptions.distanceText(layerD) }
            let backOK = back && fff && shownBox() == ArrangeOptions.distanceText(layerD)
            notes.append("print preset discarded → by layer again, box \(shownBox()) \(backOK)")
            check("t30-sequence", up && seq && shows && set25 && ownKey && f1.isEmpty && resetOK && backOK, notes.joined(separator: "; "))
        }

        if want("t30-reset") {
            var notes: [String] = []
            let up = await open()
            _ = await typeBox("12.5")
            _ = await wait(4) { app.arrangeOptions?.distance == 12.5 }
            if !(app.arrangeOptions?.enableRotation ?? false) { _ = await finger(checkBox("enable_rotation"), "Auto rotate") }
            let before = await wait(4) { app.arrangeOptions?.enableRotation == true && app.arrangeOptions?.distance == 12.5 }
            let kd0 = await cfg("min_object_distance_fff"), kr0 = await cfg("enable_rotation_fff")
            let f1 = await finger(button("arrange-reset"), "Reset")
            let reset = await wait(4) { app.arrangeOptions?.distance == 0 && app.arrangeOptions?.enableRotation == false }
            _ = await wait(2) { shownBox() == "0.00" && !checked("enable_rotation") }
            let o = await opts()
            let kd = await cfg("min_object_distance_fff"), kr = await cfg("enable_rotation_fff"), km = await cfg("allow_multi_materials_on_same_plate")
            let ok = reset && shownBox() == "0.00" && !checked("enable_rotation") && JSON.bool(o, "allow_multi_materials_on_same_plate")
                && checked("allow_multi_materials_on_same_plate") && kd.isEmpty && kr.isEmpty && km.isEmpty
            let b3 = shownBox()
            await screen("t30-reset")
            let closed = await shut()
            notes.append("window \(up); 12.5 and Auto rotate \(before) (stored \"\(kd0)\", \"\(kr0)\"); Reset by finger \(f1.isEmpty ? "ok" : f1) → box \(b3), rotate off, multi-material on \(ok) (keys \"\(kd)\" \"\(kr)\" \"\(km)\" erased); align to Y \(JSON.bool(o, "align_to_y_axis")) (printer i3); closed \(closed)")
            check("t30-reset", up && before && f1.isEmpty && ok && closed, notes.joined(separator: "; "))
        }

        // Undo the arranges: the objects back where they started.
        _ = await shut()
        for _ in 0..<6 where moved(start, offsets(await state())) {
            _ = await app.run(Cmd.projectUndo)
            try? await Task.sleep(for: .milliseconds(300))
        }
        _ = try? await e.call(Cmd.arrangeOptionsReset)
        log("t30: objects back at the start \(!moved(start, offsets(await state())))")
    }
}

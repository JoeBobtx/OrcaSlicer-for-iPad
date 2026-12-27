import UIKit
import Combine

/// FLOW_ONLY=t32 (feature list T32): the Preview legend as 2.5.1 GCodeViewer::render_legend on the core's `legend`
/// (commands.md "The Preview legend: view types, colour scales, role stats (T32)"). View types are picked with a finger
/// on the legend's combo (a SwiftUI Menu: its UIKit menu rows); role / option rows with a finger on the row.
/// - t32-types: 16 view types in 2.5.1's order; Speed shows its colour scale (title, 11 descending steps, the Travel
///   option row), Layer Height another scale, Line Type the role stats (Line Type / Time / % / Usage columns); the fold
///   arrow hides the sections and a pick unfolds them. Every pick must land with the first finger while a preview.info
///   refresh arrives during the touch (the open menu must not be rebuilt under it: `LegendViewTypeMenu.builds`). No
///   pick may bring up an error message (D51).
/// - t32-toggle: hiding the Custom role narrows the Width scale (or, without one, a role's eye only); the Travel option
///   widens the Speed scale and back; Line Type shows every role again.
/// - t32-pref: Preferences > G-code Preview > Default view type (the core's combo, Automatic / Last used / the types):
///   a finger on the sheet's picker and its "Last used" row sends the value `last` (prefs.get reads it back); restored.
/// - t32-gcode: the plate's G-code exported and opened as a G-code file preview: the legend's Settings section (Printer:,
///   Print settings:, Filament:) shows; the fixtures come back afterwards.
extension ScriptedFlow {
    static let t32Steps = ["t32-types", "t32-toggle", "t32-layout", "t32-pref", "t32-gcode"]

    static func partCT32(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock, app.hasObjects else {
            for s in t32Steps where want(s) { check(s, e.isMock, e.isMock ? "mock engine: the legend is the core's" : "fixtures missing") }
            return
        }
        vc.win.gizmo = nil
        let canvas = vc.canvas
        func settle(_ ms: Int = 400) async { canvas.setNeedsRedraw(); try? await Task.sleep(for: .milliseconds(ms)) }
        func allViews(_ v: UIView) -> [UIView] { [v] + v.subviews.flatMap(allViews) }
        func windows() -> [UIWindow] { vc.view.window?.windowScene?.windows ?? [] }
        func menuLabel(_ text: String) -> UILabel? {
            func menuViews(_ v: UIView) -> [UIView] { NSStringFromClass(type(of: v)).contains("ContextMenu") ? [v] : v.subviews.flatMap(menuViews) }
            return windows().flatMap(menuViews).flatMap(allViews).compactMap { $0 as? UILabel }
                .filter { $0.text == text && !$0.isHidden && $0.alpha > 0.01 }.last
        }
        func menuViews() -> [UIView] {
            func walk(_ v: UIView) -> [UIView] { NSStringFromClass(type(of: v)).contains("ContextMenu") ? [v] : v.subviews.flatMap(walk) }
            return windows().flatMap(walk)
        }
        /// The label lies inside its scroll view's visible part (a long menu scrolls; its rows off screen don't exist).
        func onScreen(_ l: UILabel) -> Bool {
            var v: UIView? = l.superview
            while let x = v, !(x is UIScrollView) { v = x.superview }
            guard let sv = v as? UIScrollView else { return true }
            let r = l.convert(l.bounds, to: sv), inset = sv.adjustedContentInset
            let shown = sv.bounds.inset(by: UIEdgeInsets(top: inset.top + 6, left: 0, bottom: inset.bottom + 6, right: 0))
            return shown.contains(CGPoint(x: r.midX, y: r.midY))
        }
        /// The menu row's label, scrolling the menu until it shows.
        func revealMenuLabel(_ text: String) async -> UILabel? {
            if let l = menuLabel(text) {
                var v: UIView? = l.superview
                while let x = v, !(x is UIScrollView) { v = x.superview }
                if let sv = v as? UIScrollView, sv.contentSize.height > sv.bounds.height + 1 {
                    let r = l.convert(l.bounds, to: sv), inset = sv.adjustedContentInset
                    let y = min(max(r.midY - sv.bounds.height / 2, -inset.top), sv.contentSize.height - sv.bounds.height + inset.bottom)
                    if abs(y - sv.contentOffset.y) > 1 {
                        sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: y), animated: false)
                        sv.layoutIfNeeded()
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
                if let l2 = menuLabel(text), onScreen(l2) { return l2 }
            }
            let scrolls = menuViews().flatMap(allViews).compactMap { $0 as? UIScrollView }.filter { $0.contentSize.height > $0.bounds.height + 1 }
            for sv in scrolls {
                let top = -sv.adjustedContentInset.top, bottom = sv.contentSize.height - sv.bounds.height + sv.adjustedContentInset.bottom
                var y = top
                while true {
                    sv.setContentOffset(CGPoint(x: sv.contentOffset.x, y: y), animated: false)
                    sv.layoutIfNeeded()
                    try? await Task.sleep(for: .milliseconds(150))
                    if let l = menuLabel(text), onScreen(l) { return l }
                    if y >= bottom { break }
                    y = min(bottom, y + max(44, sv.bounds.height * 0.6))
                }
            }
            return menuLabel(text)
        }
        var menuNotes: [String] = []
        var probeNotes: [String] = []
        var touchBuilds = 0, refreshes = 0   // menu item builds between finger down and up; refreshes under the finger
        /// A finger opens a menu at `open` (vc.view) and taps the row `text` (centred in the menu first); one retry when
        /// the row took no pick. "finger" / "finger-retry", or what went wrong.
        /// - A menu that is still closing (the last pick's) is waited out first: its rows stay in the window for a while
        ///   and take no taps, and a finger on the combo meanwhile opens nothing.
        /// - `refresh`: a preview.info round trip lands while the finger is down (`app.preview` replaced, as a core
        ///   `preview` event does), so the row must take the tap whatever the legend redraws under it.
        func menuPick(open: CGPoint, _ text: String, refresh: Bool = false, until done: @escaping () -> Bool) async -> String {
            var opened = false
            var appChanges = 0, winChanges = 0
            var subs = Set<AnyCancellable>()
            app.objectWillChange.sink { appChanges += 1 }.store(in: &subs)
            vc.win.objectWillChange.sink { winChanges += 1 }.store(in: &subs)
            var probe: [String] = []
            func mark(_ s: String) { probe.append("\(s) b\(LegendViewTypeMenu.builds) a\(appChanges) w\(winChanges)") }
            defer { probeNotes.append("\(text): " + probe.joined(separator: " > ")) }
            func closing() async {
                let t0 = Date()
                if !menuLabels(vc).isEmpty {
                    _ = await wait(3) { menuLabels(vc).isEmpty }
                    mark("closed(\(Int(Date().timeIntervalSince(t0) * 1000)) ms)")
                }
            }
            for attempt in 1...2 {
                if attempt == 1 { await closing() }
                if menuLabels(vc).isEmpty {
                    mark("open")
                    await SyntheticTouch(vc.view).tap(at: open)
                    guard await wait(3, { !menuLabels(vc).isEmpty }) else { mark("no-menu"); continue }
                }
                opened = true
                mark("shown")
                try? await Task.sleep(for: .milliseconds(700))   // the menu's appear animation
                guard let l = await revealMenuLabel(text) else {
                    let ls = menuLabels(vc)
                    mark("no-row")
                    return "no row (\(ls.count) labels \(ls.first ?? "-")…\(ls.last ?? "-"))"
                }
                let t = SyntheticTouch(l)
                mark("down")
                let b0 = LegendViewTypeMenu.builds
                t.down(0, at: CGPoint(x: l.bounds.midX, y: l.bounds.midY))
                if refresh { await app.refreshPreview(); refreshes += 1; mark("refreshed") }
                try? await Task.sleep(for: .milliseconds(120)); t.up(0)
                mark("up(win \(l.window != nil))")
                touchBuilds += LegendViewTypeMenu.builds - b0
                if await wait(5, done) {
                    mark("picked")
                    await closing()
                    return attempt == 1 ? "finger" : "finger-retry"
                }
                mark("no-pick(menu \(menuLabels(vc).count))")
            }
            return opened ? "tapped, no pick" : "no menu"
        }
        /// A core tip or message shows as a real alert that eats taps.
        func closeAlert() async {
            let shown = await wait(1) { vc.topPresenter is UIAlertController }
            if shown { vc.dismissAlertForTest(); _ = await wait(3) { !(vc.topPresenter is UIAlertController) } }
        }
        func closeMenus() async {
            guard !menuLabels(vc).isEmpty else { return }
            await SyntheticTouch(vc.view).tap(at: CGPoint(x: vc.view.bounds.midX, y: vc.view.bounds.midY))
            _ = await wait(3) { menuLabels(vc).isEmpty }
            await settle(300)
        }
        func lg() -> PreviewLegend { app.preview.legend }
        func rows() -> [PreviewLegend.Row] { lg().sections.flatMap { s -> [PreviewLegend.Row] in if case .rows(let r) = s { return r } else { return [] } } }
        func titles() -> [String] { lg().sections.compactMap { s -> String? in if case .title(let t) = s { return t } else { return nil } } }
        func headers() -> [String] { lg().sections.compactMap { s -> [String]? in if case .headers(let h) = s { return h } else { return nil } }.first ?? [] }
        func scale() -> [String] { rows().filter { $0.role == nil && $0.option == nil }.compactMap { $0.cols.first } }
        func roleRow(_ r: Int) -> PreviewLegend.Row? { rows().first { $0.role == r } }
        func optionRow(_ o: Int) -> PreviewLegend.Row? { rows().first { $0.option == o } }
        func typeID(_ name: String) -> Int? { lg().viewTypes.first { $0.name == name }?.id }
        /// The core's own payload (preview.info): its range and the Travel option's eye, beside what the app shows.
        func core() async -> String {
            let i = await app.run(Cmd.previewInfo, ["plate": app.currentPlate]) ?? [:]
            let r = JSON.dict(i, "range"), t = JSON.array(i, "options").first { JSON.int($0, "option") == 0 }
            return "core \(JSON.int(i, "view_type")) range \(JSON.double(r, "min"))-\(JSON.double(r, "max")) travel \(t.map { JSON.bool($0, "visible") ? "on" : "off" } ?? "-")"
        }
        /// A finger on the combo, then on the menu's row; "finger" / "finger-tap", else "direct" (previewSet) or "failed".
        func pick(_ name: String) async -> String {
            guard let id = typeID(name) else { return "no \(name)" }
            if let f = FlowTargets.shared.frame("legend-view-type", in: vc.view) {
                let how = await menuPick(open: CGPoint(x: f.midX, y: f.midY), name, refresh: true) { lg().viewType == id }
                if how.hasPrefix("finger") { await settle(300); return how }
                menuNotes.append("\(name): \(how)")
                await closeMenus()
            }
            vc.actions.previewSet(["view_type": id])
            let ok = await wait(5) { lg().viewType == id }
            await settle(300)
            return ok ? "direct" : "failed"
        }
        /// A finger on a legend row (when it is on screen), else its flow action; "finger" / "action" / "missing".
        func tapRow(_ id: String, until done: () -> Bool) async -> String {
            if let f = FlowTargets.shared.frame(id, in: vc.view), vc.view.bounds.contains(CGPoint(x: f.midX, y: f.midY)),
               FlowTargets.shared.isUncovered(id, at: CGPoint(x: f.midX, y: f.midY), in: vc.view) {
                await SyntheticTouch(vc.view).tap(at: CGPoint(x: f.midX, y: f.midY))
                if await wait(4, done) { await settle(200); return "finger" }
            }
            guard FlowTargets.shared.activate(id) else { return "missing" }
            _ = await wait(4, done)
            await settle(200)
            return done() ? "action" : "no change"
        }

        // Slice, then Preview with the legend open and unfolded.
        vc.win.tab = .preview
        vc.win.legendShown = true
        vc.win.legendFolded = false
        if !app.plateSliced { _ = await wait(3) { app.slice.isRunning }; _ = await wait(300) { app.slice == .done || app.plateSliced } }
        let loaded = await wait(30) { app.preview.loaded && !app.preview.legend.sections.isEmpty }
        await settle(800)

        if want("t32-types") {
            var notes: [String] = ["sliced \(loaded), \(app.preview.layers.count) layers"]
            // D51: no pick may bring up an error (each toast once, also one that is gone again before the check)
            var errors: [String] = [], seenToasts = Set(app.toasts.map(\.id))
            let errorWatch = app.$toasts.sink { for t in $0 where seenToasts.insert(t.id).inserted && t.isError { errors.append(t.text) } }
            let want16 = ["Summary", "Line Type", "Filament", "Speed", "Actual Speed", "Acceleration", "Jerk", "Layer Height", "Line Width",
                          "Flow", "Actual Flow", "Layer Time", "Layer Time (log)", "Fan Speed", "Temperature", "Pressure Advance"]
            let names = lg().viewTypes.map(\.name)
            let order = names == want16
            notes.append("\(names.count) view types in order \(order)")
            // Speed: colour scale + Travel
            let bySpeed = await pick("Speed")
            await screen("t32-speed")
            let sp = scale(), spVals = sp.compactMap(Double.init)
            let speedOK = lg().viewType == 3 && titles().contains { $0.hasPrefix("Speed") } && (sp.count == 11 || (1...2).contains(sp.count))
                && spVals.count == sp.count && spVals == spVals.sorted(by: >) && optionRow(0) != nil
            notes.append("Speed (\(bySpeed)): \(titles().joined(separator: "/")) \(sp.first ?? "-")…\(sp.last ?? "-") (\(sp.count) steps), Travel row \(optionRow(0) != nil)")
            // Layer Height: another scale, two decimals
            let byHeight = await pick("Layer Height")
            let lh = scale()
            let heightOK = lg().viewType == 5 && !lh.isEmpty && lh != sp && lh.allSatisfy { $0.split(separator: ".").last?.count == 2 }
                && !titles().contains { $0.hasPrefix("Speed") }
            notes.append("Layer Height (\(byHeight)): \(titles().joined(separator: "/")) \(lh.joined(separator: " "))")
            // Line Type: the role stats
            let byType = await pick("Line Type")
            await screen("t32-line-type")
            let h = headers(), roleRows = rows().filter { $0.role != nil }
            let typeOK = lg().viewType == 1 && Array(h.prefix(4)) == ["Line Type", "Time", "%", "Usage"] && roleRows.count >= 3
                && roleRows.allSatisfy { $0.cols.count == 5 && $0.visible == true } && optionRow(0) != nil
            notes.append("Line Type (\(byType)): \(h.joined(separator: "/")); \(roleRows.count) roles, e.g. \(roleRows.first?.cols.joined(separator: " ") ?? "-")")
            // Fold, then a pick unfolds
            let roleID = roleRows.first.map { "legend-role-\($0.role ?? 0)" } ?? ""
            let fold = FlowTargets.shared.activate("legend-fold")
            let folded = await wait(3) { vc.win.legendFolded && FlowTargets.shared.frame(roleID, in: vc.view) == nil }
            await screen("t32-folded")
            let byUnfold = await pick("Speed")
            let unfolded = await wait(3) { !vc.win.legendFolded && FlowTargets.shared.frame("legend-option-0", in: vc.view) != nil }
            _ = await pick("Line Type")
            notes.append("fold \(fold) → sections hidden \(folded); Speed pick (\(byUnfold)) unfolds \(unfolded)")
            // every pick by the first finger (no retry): a refresh under the finger must not lose the tap
            let fingers = [bySpeed, byHeight, byType, byUnfold].allSatisfy { $0 == "finger" }
            if !fingers { await screen("t32-menu") }
            if !menuNotes.isEmpty { notes.append("menu: " + menuNotes.joined(separator: ", ")) }
            notes.append("\(refreshes) preview.info refreshes under the finger, menu rebuilt under it \(touchBuilds)×")
            if !fingers { notes.append("probe: " + probeNotes.joined(separator: " | ")) }
            errorWatch.cancel()
            notes.append("error messages \(errors.count)\(errors.first.map { ": \($0)" } ?? "")")
            check("t32-types", loaded && order && speedOK && heightOK && typeOK && folded && unfolded && fingers && errors.isEmpty, notes.joined(separator: "; "))
        }

        if want("t32-toggle") {
            var notes: [String] = []
            func reslice() async -> Bool {
                _ = await wait(3) { !app.plateSliced }
                if !app.slice.isRunning { app.slicePlate() }
                _ = await wait(3) { app.slice.isRunning }
                let ok = await wait(300) { app.plateSliced && !app.slice.isRunning }
                _ = await wait(30) { app.preview.loaded && !lg().sections.isEmpty }
                await settle(800)
                return ok
            }
            func closeAlerts() async {
                for _ in 0..<3 where vc.topPresenter is UIAlertController {
                    vc.dismissAlertForTest(); _ = await wait(2) { !(vc.topPresenter is UIAlertController) }
                }
            }
            // Own state: the Afinia fixture printer (fastest extrusion 200 mm/s, no Custom moves). The Simulator's app data
            // keeps the last run's presets: since 2026-12-16 Qidi X-Plus 4 (t19 and the full flow's round-2 presets pick
            // it), whose 300 mm/s extrusions and purge line left the Travel and Width checks nothing to see.
            let fixture = app.printerList.first { $0.name.hasPrefix("Afinia H+1(HS)") }?.name
                ?? app.printerList.first { $0.name.hasPrefix("Afinia") }?.name
            let was = (printer: app.printer?.name ?? "", print: app.printPreset?.name ?? "", filament: app.filaments.first?.name ?? "")
            var switched = false
            if let fixture, was.printer != fixture {
                for t in ["print", "filament", "printer"] { _ = await app.run(Cmd.presetsDiscard, ["type": t]) }
                await app.switchPreset(type: "printer", name: fixture)
                await closeAlerts()
                switched = app.printer?.name == fixture
                let ok = await reslice()
                notes.append("printer \(was.printer) -> \(app.printer?.name ?? "-") | \(app.printPreset?.name ?? "-"), resliced \(ok)")
            } else {
                notes.append("printer \(was.printer) (fixture \(fixture ?? "none"))")
            }
            if lg().sections.isEmpty { _ = await wait(10) { !lg().sections.isEmpty } }
            _ = await pick("Line Width")
            let w0 = scale()
            _ = await pick("Line Type")
            let custom = 14
            var widthOK = true
            if roleRow(custom) != nil {
                let by = await tapRow("legend-role-\(custom)") { roleRow(custom)?.visible == false }
                await screen("t32-custom-hidden")
                let hidden = roleRow(custom)?.visible == false
                _ = await pick("Line Width")
                _ = await wait(4) { scale() != w0 }
                let w1 = scale()
                widthOK = hidden && w1 != w0 && !w1.isEmpty
                notes.append("Custom hidden by \(by) \(hidden): Width \(w0.first ?? "-")…\(w0.last ?? "-") → \(w1.first ?? "-")…\(w1.last ?? "-")")
            } else {
                // no Custom moves: a role's eye only
                let r = rows().first { $0.role != nil }?.role ?? 0
                let by = await tapRow("legend-role-\(r)") { roleRow(r)?.visible == false }
                widthOK = roleRow(r)?.visible == false
                notes.append("no Custom role; role \(r) hidden by \(by) \(widthOK)")
            }
            // Travel widens the Speed scale (libvgcode update_color_ranges counts the shown travels' feedrates). The fixture
            // printer's travel speed (Afinia HS 200 mm/s) equals its fastest extrusion, so 300 mm/s and a reslice first: the
            // scale must follow the new result too (core b4d4fa4).
            _ = await pick("Speed")
            let before = scale()
            _ = await app.run(Cmd.configSet, ["type": "print", "key": "travel_speed", "value": "300"])
            let resliced = await reslice()
            if lg().viewType != 3 { _ = await pick("Speed") }
            let s0 = scale(), t0 = optionRow(0)?.visible
            let c0 = await core()
            notes.append("travel_speed 300, resliced \(resliced): Speed \(before.first ?? "-") → \(s0.first ?? "-") with travels hidden")
            let byT = await tapRow("legend-option-0") { optionRow(0)?.visible != t0 }
            _ = await wait(4) { scale() != s0 }
            await screen("t32-travel")
            let s1 = scale()
            let c1 = await core()
            let byBack = await tapRow("legend-option-0") { optionRow(0)?.visible == t0 }
            _ = await wait(4) { scale() == s0 }
            let s2 = scale()
            let travelOK = resliced && t0 == false && s1 != s0 && s1.first == "300" && (Double(s1.first ?? "") ?? 0) > (Double(s0.first ?? "") ?? 0) && s2 == s0
            notes.append("Travel \(t0.map { $0 ? "shown" : "hidden" } ?? "-") → toggled by \(byT): Speed \(s0.first ?? "-") → \(s1.first ?? "-"), back by \(byBack) \(s2.first ?? "-") (\(c0); \(c1))")
            _ = await app.run(Cmd.presetsDiscard, ["type": "print"]); await app.refreshPresets()
            if switched {   // the presets this step found, back
                await app.switchPreset(type: "printer", name: was.printer)
                if !was.print.isEmpty && app.printPreset?.name != was.print { await app.switchPreset(type: "print", name: was.print) }
                if !was.filament.isEmpty && app.filaments.first?.name != was.filament { await app.switchPreset(type: "filament", name: was.filament, slot: 0) }
                await closeAlerts()
                notes.append("presets back: \(app.printer?.name == was.printer) \(app.printPreset?.name == was.print) \(app.filaments.first?.name == was.filament)")
            }
            let restored = await reslice()
            notes.append("travel speed restored, resliced \(restored)")
            // Line Type shows every role again
            _ = await pick("Line Type")
            let allShown = await wait(4) { rows().filter { $0.role != nil }.allSatisfy { $0.visible == true } }
            notes.append("Line Type: every role shown \(allShown)")
            check("t32-toggle", widthOK && travelOK && allShown, notes.joined(separator: "; "))
        }

        // T56: 2.5.1's layout (GCodeViewer::render_legend / SequentialView::render_overlay): the legend top right, left of the
        // layer slider; the G-code window under it, right-aligned with it, no longer held short of a top-left legend.
        if want("t32-layout") {
            var notes: [String] = []
            let key = "show_gcode_window", wasOn = JSON.bool(app.viewOptions, key)
            if !wasOn { vc.perform(.showGcodeWindow) }
            let on = await wait(3) { JSON.bool(app.viewOptions, key) }
            vc.win.legendFolded = false
            await settle(800)
            await closeAlert()
            await screen("t32-layout")
            func fr(_ id: String) -> CGRect? { FlowTargets.shared.frame(id, in: vc.view) }
            func r(_ f: CGRect?) -> String { f.map { "\(Int($0.minX)),\(Int($0.minY)) \(Int($0.width))×\(Int($0.height))" } ?? "none" }
            let cf = canvas.convert(canvas.bounds, to: vc.view)
            // The window's room under the legend: from legend bottom + 8 down to the safe area's bottom − 128 (above the
            // moves slider). 2.5.1 GCodeWindow::render draws nothing when not one line fits (lines_count == 0).
            let host = canvas.superview ?? canvas
            let safe = host.convert(host.safeAreaLayoutGuide.layoutFrame, to: vc.view)
            /// The legend top right (8 pt left of the slider, level with it) and the G-code window right under it.
            func layout(_ name: String) async -> Bool {
                let lf0 = fr("previewLegend")
                let room = lf0.map { safe.maxY - 128 - ($0.maxY + 8) } ?? 0
                let fits = GcodeWindowView.lineCount(room) > 0
                let drawn = await wait(fits ? 5 : 2) { fr("gcodeWindow") != nil }
                let lf = fr("previewLegend"), gf = fr("gcodeWindow"), sf = fr("layer-slider")
                var line = "\(name): legend \(r(lf)), G-code \(r(gf)), room \(Int(room)) pt (\(GcodeWindowView.lineCount(room)) lines), layer slider \(r(sf))"
                guard let lf, let sf else { notes.append(line); return false }
                let topRight = lf.midX > cf.midX && abs((sf.minX - lf.maxX) - 8) <= 2 && abs(lf.minY - sf.minY) <= 2
                line += "; top right \(topRight) (\(Int(sf.minX - lf.maxX)) pt left of the slider)"
                var ok = topRight && !lf.intersects(sf)
                if fits {
                    if let gf {
                        let below = gf.minY >= lf.maxY + 6 && gf.minY <= lf.maxY + 10 && !gf.intersects(lf)
                        let aligned = abs(gf.maxX - lf.maxX) <= 1, clear = !gf.intersects(sf)
                        // the old cap kept the window's left edge 8 pt right of a top-left legend; now it may reach the canvas's left
                        let uncapped = gf.minX >= cf.minX + 12 - 1 && gf.minX < lf.maxX - 40
                        line += "; G-code window under it \(below) (gap \(Int(gf.minY - lf.maxY)) pt), right edges aligned \(aligned), "
                            + "clear of the slider \(clear), left edge \(Int(gf.minX - cf.minX)) pt in \(uncapped)"
                        ok = ok && below && aligned && clear && uncapped
                    } else {
                        line += "; G-code window missing though \(GcodeWindowView.lineCount(room)) lines fit"
                        ok = false
                    }
                } else {
                    line += "; no line fits under the legend: no window (2.5.1 lines_count 0) \(!drawn)"
                    ok = ok && !drawn
                }
                notes.append(line)
                return ok
            }
            notes.append("G-code window on \(on); canvas \(r(cf)), safe bottom \(Int(safe.maxY))")
            let unfolded = await layout("unfolded")
            // Folded (2.5.1 legend_height = frame height + 4 paddings): the window takes the room under the title line.
            vc.win.legendFolded = true
            _ = await wait(3) { (fr("previewLegend")?.height ?? 999) < 80 }
            await settle(600)
            let folded = await layout("folded")
            await screen("t32-layout-folded")
            vc.win.legendFolded = false
            if !wasOn { vc.perform(.showGcodeWindow); _ = await wait(3) { !JSON.bool(app.viewOptions, key) } }
            check("t32-layout", on && unfolded && folded, notes.joined(separator: "; "))
        }

        if want("t32-pref") {
            var notes: [String] = []
            let key = "preview_default_view_type"
            func item() async -> [String: Any]? {
                JSON.array(await app.run("prefs.get"), "tabs").flatMap { JSON.array($0, "items") }.first { JSON.string($0, "key") == key }
            }
            let it = await item()
            let options = (it?["options"] as? [String]) ?? [], values = (it?["values"] as? [String]) ?? []
            let original = it.map { JSON.string($0, "value") } ?? ""
            let comboOK = options.count == 18 && values.count == 18 && Array(values.prefix(2)) == ["auto", "last"]
                && Array(options.prefix(2)) == ["Automatic", "Last used"] && options.contains("Speed")
            notes.append("combo: \(options.count) options (\(options.prefix(4).joined(separator: ", "))…), value '\(original)'")
            // The Preferences sheet shows it; a finger on its picker, then on "Last used", sends the value
            if original != "auto" { _ = await app.run("prefs.set", ["kind": "combobox", "key": key, "value": "auto"]) }
            let pid = "prefs-row-\(key)"
            func sent() -> String? { CorePrefsModel.lastSet["key"] as? String == key ? CorePrefsModel.lastSet["value"] as? String : nil }
            let shown = await openPrefsPage(vc, "Graphics", rows: [pid])
            try? await Task.sleep(for: .milliseconds(600))
            await screen("t32-prefs")
            var set = false, how = "no row"
            FlowTargets.shared.scrollIntoView(pid)
            try? await Task.sleep(for: .milliseconds(300))
            if let w = vc.view.window, let f = FlowTargets.shared.frame(pid, in: w) {
                let c = CGPoint(x: f.midX, y: f.midY)
                if FlowTargets.shared.isUncovered(pid, at: c, in: w) {
                    how = await menuPick(open: w.convert(c, to: vc.view), "Last used") { sent() == "last" }
                } else {
                    how = "row off the window"
                }
                if !how.hasPrefix("finger") {
                    await screen("t32-prefs-menu"); await closeMenus()
                    // Under the emulated landscape the sheet draws sideways and its lower rows lie off the window: the
                    // picker's own action then (the next choice, as a Mac popup's arrow key: Automatic → Last used)
                    if vc.presentedViewController == nil {
                        _ = await openPrefsPage(vc, "Graphics", rows: [pid])
                    }
                    if FlowTargets.shared.activate(pid) { how += ", then action" }
                }
                for _ in 0..<20 where !set {
                    set = await item().map { JSON.string($0, "value") } == "last" && sent() == "last"
                    if !set { try? await Task.sleep(for: .milliseconds(200)) }
                }
            }
            if vc.presentedViewController != nil { vc.dismiss(animated: false) }
            _ = await wait(3) { vc.presentedViewController == nil }
            _ = await app.run("prefs.set", ["kind": "combobox", "key": key, "value": original])
            let restored = await item().map { JSON.string($0, "value") } == original
            notes.append("Preferences row shown \(shown); Last used by \(how) \(set), restored \(restored)")
            check("t32-pref", comboOK && shown && set && restored, notes.joined(separator: "; "))
        }
        if want("t32-gcode") {
            // The plate's G-code, opened as a G-code file (2.5.1's G-code preview): the legend's Settings section
            var notes: [String] = []
            vc.win.tab = .preview
            if !app.plateSliced { app.slicePlate(); _ = await wait(3) { app.slice.isRunning }; _ = await wait(300) { app.slice == .done || app.plateSliced } }
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("t32", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let path = dir.appendingPathComponent("t32-plate.gcode")
            try? FileManager.default.removeItem(at: path)
            let exported = (try? await e.call(Cmd.sliceExportGcode, ["plate": app.currentPlate, "path": path.path])) != nil
                && FileManager.default.fileExists(atPath: path.path)
            notes.append("exported \(exported)")
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
            let opened = await app.run(Cmd.projectLoad, ["paths": [path.path], "new_project": true]) != nil
            await closeAlert()
            let onlyGcode = JSON.bool(await app.run(Cmd.projectState), "only_gcode")
            vc.win.legendShown = true
            vc.win.legendFolded = false
            if typeID("Line Type").map({ lg().viewType != $0 }) ?? true { await app.refreshPreview() }
            _ = await wait(20) { app.preview.loaded && titles().contains("Settings") }
            if let lt = typeID("Line Type"), lg().viewType != lt { vc.actions.previewSet(["view_type": lt]); _ = await wait(5) { lg().viewType == lt } }
            _ = await wait(5) { titles().contains("Settings") }
            await settle(600)
            await screen("t32-gcode-settings")
            // the pairs right after the Settings title
            var pairs: [[String]] = []
            if let i = lg().sections.firstIndex(of: .title("Settings")), i + 1 < lg().sections.count, case .pairs(let p) = lg().sections[i + 1] { pairs = p }
            let labels = pairs.compactMap(\.first)
            let printerOK = labels.contains("Printer:") && labels.contains("Print settings:") && labels.contains { $0.hasPrefix("Filament") }
                && pairs.allSatisfy { $0.count > 1 && !$0[1].isEmpty }
            let drawn = FlowTargets.shared.frame("legend-title-Settings", in: vc.view) != nil
            notes.append("opened \(opened), only_gcode \(onlyGcode), view \(lg().viewTypeName); Settings \(pairs.map { $0.joined(separator: " ") }.joined(separator: " | ")); drawn \(drawn)")
            // the fixtures back for later groups
            _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
            let files = [("calibration-block", "stl"), ("3DBenchy", "drc")].compactMap { Bundle.main.url(forResource: $0.0, withExtension: $0.1, subdirectory: "Fixtures") }
            _ = await app.importFiles(files)
            _ = await wait(20) { app.objects.count >= files.count }
            _ = await app.run(Cmd.arrange)
            await closeAlert()
            notes.append("fixtures back \(app.objects.count)")
            check("t32-gcode", exported && opened && onlyGcode && printerOK && drawn, notes.joined(separator: "; "))
        }
        vc.win.tab = .prepare
        await settle(300)
    }
}

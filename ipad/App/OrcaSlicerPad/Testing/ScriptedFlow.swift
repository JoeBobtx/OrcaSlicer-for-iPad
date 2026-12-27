import UIKit

/// The round-2 scripted flow, started by the launch argument `-orcaScriptedFlow YES`
/// (Scripts/app-run-flow.sh). With `-orcaFlowScreens YES` it pauses at each screen and writes
/// Documents/flow/<name>.ready; the host script takes a Simulator screenshot and answers with
/// <name>.done. Results go to Documents/flow/results.json and to the console as "[orca] FLOW …".
@MainActor
enum ScriptedFlow {
    static var isRequested: Bool { UserDefaults.standard.bool(forKey: "orcaScriptedFlow") }
    static var wantsScreens: Bool { UserDefaults.standard.bool(forKey: "orcaFlowScreens") }
    /// The mock cloud's base URL for the real core (`-orcaMockCloud http://127.0.0.1:<port>`).
    static var mockCloud: String? { UserDefaults.standard.string(forKey: "orcaMockCloud") }
    private(set) static var started = false
    /// Set by a step that answers the core's questions itself (the watchdog leaves them).
    static var holdQuestions = false
    private static var results: [[String: Any]] = []
    private static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private static var flowDir: URL { docs.appendingPathComponent("flow", isDirectory: true) }

    /// `-orcaHandCheck YES`: a hand session in the Simulator starts with the flow's two fixtures on the
    /// plate (the calibration block and Benchy, arranged), and nothing else is scripted.
    static var handCheck: Bool { UserDefaults.standard.bool(forKey: "orcaHandCheck") }
    static func startHandCheck(_ vc: MainViewController) {
        started = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            let app = vc.app
            let files = [("calibration-block", "stl"), ("3DBenchy", "drc")].compactMap {
                Bundle.main.url(forResource: $0.0, withExtension: $0.1, subdirectory: "Fixtures")
            }
            _ = await app.importFiles(files)
            _ = await wait(20) { app.objects.count >= files.count }
            _ = await app.run(Cmd.arrange)
            log("hand check: \(app.objects.count) objects on the plate")
            // `-orcaHandAssembly YES` (IP.1's hand tap): open the Assembly view and log Return's centre in
            // screen points, for a real Simulator tap; the tap's result is logged as it comes.
            guard UserDefaults.standard.bool(forKey: "orcaHandAssembly"), let cc = vc.canvasController else { return }
            app.deselectAll()
            guard cc.tapTool("assembly_view"), await wait(5, { app.assembleView }) else { log("hand check: Assembly view did not open"); return }
            try? await Task.sleep(for: .seconds(1))
            let st = await app.run("assemble.state") ?? [:], r = JSON.dict(st, "return_rect")
            let c = CGPoint(x: JSON.double(r, "x") + JSON.double(r, "w") / 2, y: JSON.double(r, "y") + JSON.double(r, "h") / 2)
            let s = vc.view.window.map { vc.canvas.convert(c, to: $0.screen.coordinateSpace) } ?? c
            log("hand check: Return \(Int(JSON.double(r, "w")))×\(Int(JSON.double(r, "h"))) pt (\(JSON.string(st, "return_rect_source"))); tap screen (\(Int(s.x)), \(Int(s.y))), window \(Int(vc.view.bounds.width))×\(Int(vc.view.bounds.height))")
            let left = await wait(120) { !app.assembleView }
            let d = JSON.dict(await app.run("assemble.state") ?? [:], "return_diag")
            log("hand check: Return left the Assembly view \(left); " + ["touches", "inside", "taken", "presses", "exits"].map { "\($0) \(JSON.int(d, $0))" }.joined(separator: ", "))
        }
    }

    static func start(_ vc: MainViewController) {
        started = true
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(1))
            await run(vc)
        }
    }

    private static func run(_ vc: MainViewController) async {
        let app = vc.app
        try? FileManager.default.removeItem(at: flowDir)
        try? FileManager.default.createDirectory(at: flowDir, withIntermediateDirectories: true)
        let frame = vc.parent as? TestFrameController
        vc.win.setPinned(false)   // a pin left by a hand session would change the portrait steps
        app.askExistingFile = { _, _ in .replace }   // the steps write the same files on every run; "save" asks for real
        Contract.record(app.engine)   // the events the contract steps check
        // A core question nobody answers blocks the core: answer the default after 3 s, as a user
        // would, unless a step holds questions to answer them itself.
        Task { @MainActor in
            var since: Date?
            while true {
                try? await Task.sleep(for: .milliseconds(500))
                guard !holdQuestions, vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" else { since = nil; continue }
                if since == nil { since = Date() }
                if Date().timeIntervalSince(since!) > 3 {
                    log("[flow] core question \(vc.shownQuestionKind ?? "?"): default answer")
                    vc.answerShownQuestion(nil)
                    since = nil
                }
            }
        }

        // Both orientations are first-class: rotate the window with requestGeometryUpdate.
        let turned = await rotate(vc, .landscape)
        check("rotate", turned, turned ? "landscape \(Int(vc.view.bounds.width))×\(Int(vc.view.bounds.height)) pt, \(vc.win.tier) tier\(emulated ? " (emulated: \(orientError ?? "rotation refused"))" : "")"
              : "requestGeometryUpdate not applied (\(orientError ?? "no error")); window \(Int(vc.view.bounds.width)) pt")

        // 0. Engine up, presets loaded.
        let inited = await wait(20) { app.printer != nil }
        check("init", inited, "engine \(app.engine.isMock ? "mock" : "OrcaCore \(app.coreVersion)"), printer \(app.printer?.name ?? "none")")
        // T29: 2.5.1 asks for a primitive's size by default (enable_primitive_size_dialog); the steps that add shapes
        // use the default size, so the flow turns the dialog off here. t29-shape turns it on and puts this back.
        if !app.engine.isMock {
            _ = try? await app.engine.call("prefs.set", ["kind": "checkbox", "key": "enable_primitive_size_dialog", "value": false])
        }

        // `-orcaFlowOnly <names>` (FLOW_ONLY=<group or step>[,…] Scripts/app-run-flow.sh): only those on the
        // two fixtures, so a new item is checked without running every step that already passed.
        if let only = UserDefaults.standard.string(forKey: "orcaFlowOnly"), !only.isEmpty {
            try? app.drive.useTestFolder(docs.appendingPathComponent("TestDrive", isDirectory: true))   // no folder card
            let files = [("calibration-block", "stl"), ("3DBenchy", "drc")].compactMap {
                Bundle.main.url(forResource: $0.0, withExtension: $0.1, subdirectory: "Fixtures")
            }
            _ = await app.importFiles(files)
            _ = await wait(20) { app.objects.count >= files.count }
            _ = await app.run(Cmd.arrange)
            await runOnly(vc, only)   // any step group or single step by name (FlowOnly.swift)
            finish(app)
            return
        }

        // Logged core messages lose addresses and host names (made-up names only).
        let samples = ["no route to example-printer.local:7125", "Host test-box.LAN not found", "timeout from mock-host:7125",
                       "resolve printer.example.com:80", "[fe80::1]:7125 refused", "10.0.0.9:80 refused", "box.home.arpa down"]
        let masked = samples.map(Engine.logSafe)
        let kept = Engine.logSafe("The plate is not sliced at 12:30; model.3mf")
        check("account-wide", await wait(2) { vc.win.accountControls > 0 }, "landscape \(vc.win.tier) tier: \(vc.win.accountControls) account control(s) in the top bar")
        check("log-safe", masked.allSatisfy { !$0.contains("example") && !$0.contains("test-box") && !$0.contains("mock-host")
                                                && !$0.contains("fe80") && !$0.contains("10.0") && !$0.contains("box.home") }
                          && kept == "The plate is not sliced at 12:30; model.3mf",
              "\(masked.count) messages masked (\(Set(masked.flatMap { $0.contains("<host>") ? ["<host>"] : $0.contains("<address>") ? ["<address>"] : [] }).sorted().joined(separator: ", "))), plain text kept")

        // 1. A test folder instead of the picker (same bookmark and layout code).
        let testRoot = docs.appendingPathComponent("TestDrive", isDirectory: true)
        do {
            try app.drive.useTestFolder(testRoot)
            let ok = DriveFolder.Sub.allCases.allSatisfy { FileManager.default.fileExists(atPath: app.drive.folder($0)!.path) }
            check("folder", ok, app.drive.displayPath)
        } catch { check("folder", false, error.localizedDescription) }

        // 2. The round-2 presets when they exist (only in the real core's data).
        for (type, name) in [("printer", "Qidi X-Plus"), ("print", "0.20mm Standard @Qidi XPlus4"),
                             ("filament", "Generic PETG @Qidi X-Plus 4 0.4 nozzle")] {
            let list = type == "printer" ? app.printerList : type == "print" ? app.printList : app.filamentList
            if list.contains(where: { $0.name == name }) {
                _ = await app.run(Cmd.presetsSelect, ["type": type, "name": name] as [String: Any])
                await app.refreshPresets()
            }
        }
        check("presets", app.printer != nil && app.printPreset != nil,
              "\(app.printer?.name ?? "-") | \(app.printPreset?.name ?? "-") | \(app.filaments.first?.name ?? "-")")
        await both(vc, "01-prepare-empty")
        await settingsSteps(vc)
        await mirrorSteps(vc)
        await presetErrorSteps(vc)
        await printerSelectionSteps(vc)

        // 3. Import the fixture STL: put it in Models (as the user would), import through the
        //    coordinated copy into the working copy, then arrange.
        if let fixture = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures"),
           let models = app.drive.folder(.models) {
            let placed = models.appendingPathComponent(fixture.lastPathComponent)
            try? FileManager.default.copyItem(at: fixture, to: placed)
            let ok = await app.importFiles([placed])
            let imported = await wait(10) { !app.objects.isEmpty }
            check("import", ok && imported, "\(app.objects.first?.name ?? "-"): \(app.objects.first?.facets ?? 0) facets")
            _ = await app.run(Cmd.arrange, [:])
            _ = await wait(5) { !(app.objects.first?.outside ?? true) }
            check("arrange", !app.objects.isEmpty && !(app.objects.first?.outside ?? true), "inside the plate")
        } else {
            check("import", false, "fixture missing from the bundle (Scripts/app-copy-resources.sh)")
        }
        await both(vc, "02-imported")

        // 4. Slice: first Cancel (the path a C++ CanceledException takes), then a full slice.
        //    The real core slices the small block in about a second, too short to cancel: Benchy
        //    joins the plate for the cancel test (removed again after it).
        let benchy = Bundle.main.url(forResource: "3DBenchy", withExtension: "drc", subdirectory: "Fixtures")
        let addedBenchy = !app.engine.isMock && benchy != nil
        if addedBenchy, let benchy {
            _ = await app.importFiles([benchy])
            _ = await wait(20) { app.objects.count >= 2 }
            _ = await app.run(Cmd.arrange)
        }
        app.slicePlate()
        // Cancel once the job really runs (progress > 0): the button shows "running" before the
        // engine's slice.start has arrived.
        // (the mock's slice.start arrives 20 ms after the button; the real core slices this
        // small part in about a second, so it is cancelled as soon as it runs.)
        _ = await wait(15) { app.engine.isMock ? { if case .running(let p, _) = app.slice { return p > 0 } else { return false } }() : app.sliceJobStarted }
        app.cancelSlice()
        let canceled = await wait(10) { app.slice == .canceled || app.slice == .idle }
        check("cancel", canceled, "state \(app.slice)\(addedBenchy ? " (Benchy + block)" : "")")
        if addedBenchy, let i = app.objects.firstIndex(where: { $0.name.hasSuffix(".drc") }) {
            app.select(object: app.objects[i].id)
            app.deleteSelected()
            _ = await wait(5) { app.objects.count == 1 }
        }
        try? await Task.sleep(for: .milliseconds(300))
        app.slicePlate()
        try? await Task.sleep(for: .milliseconds(700))
        if app.engine.isMock { await screen("03-slicing") }
        let sliced = await wait(240) { app.slice == .done }
        check("slice", sliced, "\(app.slice) time \(Theme.time(app.sliceResult?.time ?? 0)), \(String(format: "%.1f g", app.sliceResult?.weight ?? 0))")

        // 5. Preview: the window switched by itself; move the layer slider.
        let previewOK = await wait(20) { vc.win.tab == .preview && app.preview.loaded }
        await both(vc, "04-preview")
        let n = app.preview.layers.count
        if n > 2 {
            vc.setLayerRange(0, n * 2 / 5)
            try? await Task.sleep(for: .milliseconds(500))
        }
        let overlay = vc.canvas.viewport.overlay()
        check("preview", previewOK && n > 2 && app.preview.range.upperBound == n * 2 / 5,
              "\(n) layers, range \(app.preview.range), viewport \(overlay["layer_range"] ?? "-")")
        await both(vc, "05-preview-layer")

        // 6. Export into the folder (the print button's "Export G-code file").
        vc.win.printAction = .exportGcode
        let exported = await app.exportGcode()
        let gcodeDir = app.drive.folder(.gcode)
        let ok = exported.map { FileManager.default.fileExists(atPath: $0.path) && $0.path.hasPrefix(gcodeDir?.path ?? "/nope") } ?? false
        check("export", ok, exported.map { app.drive.displayName(of: $0) } ?? "no file")
        try? await Task.sleep(for: .milliseconds(400))
        await screen("06-exported")

        await hostSteps(vc)
        await contractSteps(vc)
        await fixSteps(vc)
        await round6Steps(vc)
        await partCSteps(vc)
        await partCChecks(vc)   // audit item 6: the built-but-unchecked items
        await partCSection(vc)  // audit item 2: the Section view button and panel
        await partCLook(vc)     // screens for the hand check of the core's Metal drawing
        await partCTier4(vc)    // r6-core's 14:27 package: coords, Rotate's relative reset, Cut flip and warnings
        await partCParts(vc)    // IP.5: a part in Object / Part coordinates, added through the object menu
        await round6App2Steps(vc)
        await projectSteps(vc)
        await cloudSteps(vc)
        await bedExcludeSteps(vc)

        // 7. A fake error: an NSError through the alert path, no crash.
        await app.raiseTestError()
        let shown = await wait(5) { vc.topPresenter is UIAlertController }
        check("error-alert", shown, (vc.topPresenter as? UIAlertController)?.title ?? "no alert")
        try? await Task.sleep(for: .milliseconds(500))
        await screen("07-error-alert")
        vc.dismissAlertForTest()
        _ = await wait(3) { !(vc.topPresenter is UIAlertController) }

        // 8. Mac density (a mouse or trackpad in use; forced through the Preferences setting,
        //    since the Simulator's pointer arrives as touch).
        vc.win.tab = .prepare
        DensityModel.shared.mode = .mac
        try? await Task.sleep(for: .milliseconds(600))
        check("density-mac", DensityModel.shared.current.isMac, "rows \(Int(Density.mac.row)) pt, tools \(Int(Density.mac.tool)) pt")
        await both(vc, "08-mac-density")
        DensityModel.shared.mode = .auto
        let touch = await wait(3) { !DensityModel.shared.current.isMac }
        check("density-touch", touch, "Auto without a pointer: touch, \(Int(Density.touch.row)) pt rows")

        // 9. Portrait (medium tier): the sidebar slides over the canvas, or stays docked when pinned.
        if await rotate(vc, .portrait) {
            check("portrait", vc.win.tier == .medium && !vc.win.sidebarShown,
                  "\(Int(vc.view.bounds.width))×\(Int(vc.view.bounds.height)) pt, \(vc.win.tier) tier, sidebar folded")
            check("account-portrait", await wait(2) { vc.win.accountControls > 0 }, "portrait \(vc.win.tier) tier: \(vc.win.accountControls) account control(s) in the top bar")
            vc.perform(.collapseSidebar)
            let overlaid = await wait(3) { vc.split?.displayMode == .oneOverSecondary }
            check("portrait-overlay", overlaid, "display mode \(vc.split.map { "\($0.displayMode.rawValue)" } ?? "-") (oneOverSecondary)")
            await screen("09-portrait-sidebar-overlay")
            vc.win.setPinned(true)
            let tiled = await wait(3) { vc.split?.displayMode == .oneBesideSecondary }
            check("portrait-pinned", tiled, "pinned: the sidebar tiles beside the canvas in portrait")
            await screen("10-portrait-sidebar-pinned")
            vc.win.setPinned(false)
            vc.win.sidebarShown = false
            try? await Task.sleep(for: .milliseconds(500))
            _ = await rotate(vc, .landscape)
        } else {
            check("portrait", false, "could not rotate to portrait (\(orientError ?? "no error"))")
        }

        // 10. A narrow window (horizontally compact): the split view collapses to the canvas, the
        //     sidebar one step back. The Simulator runs apps full screen, so the test frame
        //     emulates the window (real smaller view + compact size class).
        frame?.setSize(width: 600, height: nil)
        let collapsed = await wait(4) { vc.split?.isCollapsed == true }
        try? await Task.sleep(for: .milliseconds(600))
        check("narrow", collapsed && vc.win.tier == .compact, "\(Int(vc.view.bounds.width)) pt window: split view collapsed, \(vc.win.tier) tier")
        check("account-narrow", await wait(2) { vc.win.accountControls > 0 }, "narrowest (\(vc.win.tier)) tier: \(vc.win.accountControls) account control(s) in the compact top bar")
        await screen("11-narrow")
        vc.perform(.collapseSidebar)
        let front = await wait(3) { vc.sidebarIsFront }
        try? await Task.sleep(for: .milliseconds(500))
        check("narrow-sidebar", front, "the sidebar page (same sections, same order), Done returns to the canvas")
        await screen("12-narrow-sidebar")
        vc.perform(.collapseSidebar)
        _ = await wait(3) { !vc.sidebarIsFront }

        // 11. A short window (landscape with the keyboard, short Stage Manager window): the tabs
        //     drop their labels, the legend shrinks.
        frame?.setSize(width: nil, height: 500)
        let short = await wait(4) { vc.traitCollection.verticalSizeClass == .compact }
        try? await Task.sleep(for: .milliseconds(600))
        check("short", short, "\(Int(vc.view.bounds.width))×\(Int(vc.view.bounds.height)) pt, vertical size class compact: icon tabs")
        check("account-short", await wait(2) { vc.win.accountControls > 0 }, "short window: \(vc.win.accountControls) account control(s) in the top bar")
        await screen("13-short")
        frame?.setSize(width: nil, height: nil)
        try? await Task.sleep(for: .milliseconds(400))

        finish(app)
    }

    // MARK: Settings editor (round 3): fields are picked from the layout, never named here.

    static func settingsSteps(_ vc: MainViewController) async {
        let app = vc.app, store = app.settings
        await store.load(.print)
        let pages = store.pages[.print] ?? []
        check("settings-load", !pages.isEmpty && !store.schema.isEmpty && store.states[.print] != nil,
              "\(pages.count) process pages (\(pages.first?.title ?? "-") first), \(store.schema.count) options, preset \(store.states[.print]?.label ?? "-")")

        // Change the first numeric field of the first page, check the dirty mark, reset it.
        let numeric = pages.first.flatMap { p in
            p.groups.flatMap(\.lines).flatMap(\.fields).first { f in
                FieldRow.numeric(store.option(f.key)?.type ?? "") && Double(store.value(.print, f).trimmingCharacters(in: CharacterSet(charactersIn: "%"))) != nil
                    && store.isEnabled(.print, f)
            }
        }
        if let f = numeric {
            let old = store.value(.print, f)
            let new = String(format: "%g", (Double(old.trimmingCharacters(in: CharacterSet(charactersIn: "%"))) ?? 0) + 0.04) + (old.hasSuffix("%") ? "%" : "")
            await store.set(.print, f, new)
            let dirty = store.states[.print]?.dirty.contains(f.key) ?? false
            await store.reset(.print, f.key)
            let clean = !(store.states[.print]?.dirty.contains(f.key) ?? true)
            check("settings-edit", dirty && clean, "\(store.option(f.key)?.label ?? f.key): \(old) → \(new) marked changed, reset back")
        } else {
            check("settings-edit", false, "no numeric field on the first page")
        }

        // A disabled field and its 2.5.0 reason.
        var off: (SettingsStore.Page, SettingsStore.Field)?
        for p in pages {
            // Only rows the editor shows (its mode and visibility filter): the reason's popover hangs
            // off the row, so a field the page does not draw cannot show it.
            let shown = p.groups.flatMap { store.lines(.print, $0, search: "") }.flatMap(\.fields).filter { store.isVisible(.print, $0) }
            for f in shown where !store.isEnabled(.print, f) {
                if store.reason(.print, f) != nil { off = (p, f); break }
                if off == nil { off = (p, f) }
            }
            if let o = off, store.reason(.print, o.1) != nil { break }
        }
        if let (p, f) = off {
            let why = store.reason(.print, f)
            check("settings-reason", why != nil || !app.engine.isMock,
                  "\(store.option(f.key)?.label ?? f.key) on \(p.title) is off: \(why ?? "no reason text from this core yet")")
            // Its own state, whatever ran before: nothing left presented over the canvas (a sheet or question a
            // group before left settling swallows the new sheet: the smoke after t37 drew no Support group), then
            // the sheet on the reason's page, presented again if it did not come up.
            let left = vc.presentedViewController.map { "\(type(of: $0)) \($0.view.accessibilityIdentifier ?? "-")" } ?? "none"
            if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
            store.openTip = nil
            var opened = false
            for _ in 0..<2 where !opened {
                vc.showSettings(.print, page: p.title)
                opened = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "settingsSheet" }
            }
            log("settings-reason-popover setup: left presented \(left), sheet opened \(opened)")
            try? await Task.sleep(for: .milliseconds(900))
            // No note under the greyed row any more: the reason opens in the row's popover (a tap on
            // the row sets the open tip), as the desktop shows it only in a hover tooltip.
            let sheetVC = vc.topPresenter
            if why != nil {
                // the row is on the page the sheet opened (the reason's popover hangs off it): wait for its group
                let gTitle = p.groups.first { g in g.lines.contains { l in l.fields.contains { $0.key == f.key } } }?.title ?? ""
                let win = vc.view.window
                let drawn = await wait(4) { win.flatMap { FlowTargets.shared.frame("settings-group-print-\(gTitle)", in: $0) } != nil }
                let shownTitles = store.shownPages(.print).map(\.title)
                store.toggleTip(f.key, owner: store.sheetEditor ?? "")   // as a tap on the sheet's row
                let shown = await wait(3) { vc.topPresenter !== sheetVC && vc.topPresenter.modalPresentationStyle == .popover }
                log("settings-reason-popover diag: group \(gTitle) drawn \(drawn), shown pages \(shownTitles), advanced \(store.advanced), jump \(store.jump?.key ?? "-"), openTip now \(store.openTip ?? "nil")")
                await both(vc, "01a-settings-reason")
                store.openTip = nil
                let closed = await wait(3) { vc.topPresenter === sheetVC }
                check("settings-reason-popover", shown && closed, "\(store.option(f.key)?.label ?? f.key): popover with the reason shown \(shown), closed \(closed)")
            } else {
                await both(vc, "01a-settings-reason")
                check("settings-reason-popover", !app.engine.isMock, "no reason text, nothing to show")
            }
            vc.topPresenter.dismiss(animated: false)
            _ = await wait(3) { vc.presentedViewController == nil }
        } else {
            check("settings-reason", !app.engine.isMock, "no disabled field in this preset")
        }

        // The unsaved-changes prompt before switching presets, then Discard.
        if app.engine.isMock {
            check("settings-unsaved", true, "mock engine: the core's unsaved-changes question is checked on the real core only")
        } else if let f = numeric, let other = app.printList.first(where: { !$0.selected }) {
            let old = store.value(.print, f)
            await store.set(.print, f, String(format: "%g", (Double(old.trimmingCharacters(in: CharacterSet(charactersIn: "%"))) ?? 0) + 0.04) + (old.hasSuffix("%") ? "%" : ""))
            holdQuestions = true
            app.selectPreset(type: "print", name: other.name)
            let asked = await wait(5) { vc.topPresenter.view.accessibilityIdentifier == "coreQuestion" && vc.shownQuestionKind == "unsaved_changes" }
            let q = app.questions.first { JSON.string($0, "kind") == "unsaved_changes" } ?? [:]
            let change = JSON.array(q, "options").first { JSON.string($0, "key") == f.key }
            try? await Task.sleep(for: .milliseconds(500))
            // T23: the one-preset sheet draws the type header, the row and its values under the column titles
            func probe(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
            let m = UnsavedDialogModel.open
            let sheet = m?.multi == false && m?.presets.first?.title == "Process settings" && probe("unsaved-type-print") != nil
                && probe("unsaved-row-print-\(f.key)") != nil && probe("unsaved-old-print-\(f.key)").map { abs($0.midX - (probe("unsaved-col-old")?.midX ?? -99)) < 2 } == true
                && m?.isTicked("print", f.key) == true && m?.buttons.contains("discard") == true
            await screen("01b-unsaved-changes")
            vc.answerShownQuestion("Discard")
            holdQuestions = false
            let switched = await wait(6) { app.printPreset?.name == other.name }
            check("settings-unsaved", asked && change != nil && switched && sheet,
                  "switching to \(other.label): the core's question in the changes sheet (headers, row, columns, box \(sheet); “\(m?.title ?? "-")”), \(JSON.array(q, "options").count) change(s), \(change.map { "\(JSON.string($0, "label")) \(JSON.string($0, "old")) → \(JSON.string($0, "new")) (\(JSON.string($0, "category")))" } ?? "edited option missing"); Discard switched \(switched)")
        }

        // Save as: the core's suggested name, then it is in the list.
        let name = await store.suggestName(.print)
        let saved = await store.save(.print, as: name)
        await app.refreshPresets()
        check("settings-save-as", saved && app.printList.contains { $0.name == name }, "saved as “\(name)”")
    }

    // MARK: Presets backup (round 4): a one-way copy of every user preset in the test folder.

    static func mirrorSteps(_ vc: MainViewController) async {
        let app = vc.app
        if await missing(app, Cmd.presetsUserFiles) { check("mirror-save", true, "presets.user_files not in this core yet"); return }
        guard let backup = app.drive.folder(.presets), let saved = app.printPreset?.name else {
            check("mirror-save", false, "no test folder or print preset"); return
        }
        // settings-save-as just saved a print preset: the presets.save trigger copies it, under
        // the file name the core lists for it.
        let listed = JSON.array(try? await app.engine.call(Cmd.presetsUserFiles), "files")
            .first { JSON.string($0, "type") == "print" && JSON.string($0, "name") == saved }
        let savedFile = backup.appendingPathComponent("process/" + (listed.map { URL(fileURLWithPath: JSON.string($0, "path")).lastPathComponent } ?? "\(saved).json"))
        let copied = await wait(6) { FileManager.default.fileExists(atPath: savedFile.path) }
        // The user's own things in the folder must survive: a foreign .json, a folder, a stray .info.
        plantForeign(backup)
        let first = await app.mirror.reconcile()
        let m1 = await mirrorMatches(app)
        let f1 = foreignKept(app)
        // Where the core wrote the saved preset: the .json files written in the last 3 minutes
        // (upstream names the file from the preset's bare name). Account folder names masked.
        let userDir = app.drive.dataDir.appendingPathComponent("user")
        let recent = (FileManager.default.enumerator(at: userDir, includingPropertiesForKeys: [.contentModificationDateKey])?.allObjects as? [URL] ?? [])
            .filter { $0.pathExtension == "json"
                && ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast) > Date().addingTimeInterval(-180) }
            .map { $0.path.replacingOccurrences(of: userDir.path + "/", with: "user/")
                     .replacingOccurrences(of: #"^user/[^/]+/"#, with: "user/<folder>/", options: .regularExpression) }
        let onDisk = recent.isEmpty ? "no .json written" : recent.joined(separator: ", ")
        check("mirror-save", copied && first != nil && m1.ok && f1,
              "saved preset on disk: \(onDisk), listed by presets.user_files: \(listed != nil), copied by the save trigger: \(copied); the user's own file, folder and .info kept: \(f1); \(m1.detail)")

        // Printer secrets stay out of the copy by default: keys kept, values empty, other keys intact.
        let sample = Data(#"{"print_host": "http://me:pw@example.local:7125", "print_host_webui": "admin@example.local", "printhost_apikey": "k\"ey", "printhost_password": "pw", "printhost_user": "me", "flashforge_serial_number": "SN1", "printhost_cafile": "/ca.pem", "printer_model": "X"}"#.utf8)
        let clean = String(decoding: PresetMirror.sanitized(sample, dir: "machine", keepSecrets: false), as: UTF8.self)
        let unitOK = clean == #"{"print_host": "http://example.local:7125", "print_host_webui": "example.local", "printhost_apikey": "", "printhost_password": "", "printhost_user": "", "flashforge_serial_number": "", "printhost_cafile": "/ca.pem", "printer_model": "X"}"#
            && PresetMirror.sanitized(sample, dir: "process", keepSecrets: false) == sample
        let s = secretsInBackup(app)
        check("mirror-secrets", !app.mirror.includeSecrets && unitOK && s.withSecrets == 0,
              "default leaves secrets out: API key, password, user and serial blanked, user:password@ dropped from the host, host and CA file kept (\(unitOK)); \(s.machine) machine file(s), \(s.withSecrets) with a secret value")

        let again = await app.mirror.reconcile()
        check("mirror-unchanged", again?.written == 0 && again?.removed == 0,
              "second reconcile: \(again?.written ?? -1) written, \(again?.removed ?? -1) removed of \(again?.presets ?? 0)")

        // Delete the saved copy (Tab::delete_preset): the presets.delete trigger removes its file.
        let deleted = await app.run(Cmd.presetsDelete, ["type": "print"]) != nil
        await app.refreshPresets()
        let gone = await wait(6) { !FileManager.default.fileExists(atPath: savedFile.path) }
        let m2 = await mirrorMatches(app)
        let f2 = foreignKept(app)
        check("mirror-delete", deleted && gone && m2.ok && f2, "deleted preset's copy removed: \(gone); the user's own items kept: \(f2); \(m2.detail)")
        if saved.hasSuffix(" - Copy"), let base = app.printList.first(where: { $0.name == String(saved.dropLast(7)) }) {
            _ = await app.run(Cmd.presetsSelect, ["type": "print", "name": base.name])
            await app.refreshPresets()
        }
    }

    // MARK: A save or delete that can't write reaches the user (core: io before any change).

    static func presetErrorSteps(_ vc: MainViewController) async {
        let app = vc.app, fm = FileManager.default
        // The folder print presets go to: the core's user/default/process (signed out), the mock's own.
        let dir = app.drive.dataDir.appendingPathComponent(app.engine.isMock ? "MockUserPresets/process" : "user/default/process")
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        func readOnly(_ on: Bool) { try? fm.setAttributes([.posixPermissions: on ? 0o555 : 0o755], ofItemAtPath: dir.path) }
        let name = "IO error test", before = app.printPreset?.name

        // Save: the editor's save fails, an alert shows the error, and no such preset exists.
        readOnly(true)
        let saved = await app.settings.save(.print, as: name)
        let alerted = await wait(5) { vc.topPresenter is UIAlertController }
        let text = (vc.topPresenter as? UIAlertController).map { "\($0.title ?? ""): \($0.message ?? "")" } ?? "no alert"
        try? await Task.sleep(for: .milliseconds(400))
        await screen("01c-save-error")
        vc.dismissAlertForTest()
        await app.refreshPresets()
        let listed = app.printList.contains { $0.name == name }
        check("preset-save-error", !saved && alerted && !listed, "read-only presets folder: save refused, alert “\(text.prefix(110))”, preset listed: \(listed)")

        // Delete: a real user preset, then a delete that can't write: an alert, and the preset stays.
        readOnly(false)
        let made = await app.settings.save(.print, as: name)
        await app.refreshPresets()
        readOnly(true)
        let deleted = await app.run(Cmd.presetsDelete, ["type": "print"]) != nil
        let alerted2 = await wait(5) { vc.topPresenter is UIAlertController }
        vc.dismissAlertForTest()
        await app.refreshPresets()
        let kept = app.printList.contains { $0.name == name }
        check("preset-delete-error", made && !deleted && alerted2 && kept, "read-only presets folder: delete refused with an alert, preset kept: \(kept)")

        // Clean up: writable again, the test preset deleted, the earlier process selected.
        readOnly(false)
        if kept { _ = await app.run(Cmd.presetsDelete, ["type": "print"]) }
        if let before, app.printList.contains(where: { $0.name == before }) {
            _ = await app.run(Cmd.presetsSelect, ["type": "print", "name": before])
        }
        await app.refreshPresets()
    }

    /// Machine files in the backup, and how many still carry a non-empty secret value.
    private static func secretsInBackup(_ app: AppModel) -> (machine: Int, withSecrets: Int) {
        guard let dir = app.drive.folder(.presets)?.appendingPathComponent("machine") else { return (0, 0) }
        let files = ((try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "json" }
        let carrying = files.filter { f in
            guard let o = (try? JSONSerialization.jsonObject(with: Data(contentsOf: f))) as? [String: Any] else { return false }
            return PresetMirror.secretKeys.contains { !((o[$0] as? String) ?? "").isEmpty }
        }
        return (files.count, carrying.count)
    }

    private static let foreignItems = ["filament/Foreign preset.json", "filament/Foreign folder/inner.json", "process/stray.info"]

    private static func plantForeign(_ backup: URL) {
        for rel in foreignItems {
            let u = backup.appendingPathComponent(rel)
            try? FileManager.default.createDirectory(at: u.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? Data("{}".utf8).write(to: u)
        }
    }

    private static func foreignKept(_ app: AppModel) -> Bool {
        guard let b = app.drive.folder(.presets) else { return false }
        return foreignItems.allSatisfy { FileManager.default.fileExists(atPath: b.appendingPathComponent($0).path) }
    }

    /// The manifest lists exactly the loaded user presets (written byte for byte, secrets left out)
    /// plus the other preset set's kept copies; nothing the app didn't write is ever listed.
    private static func mirrorMatches(_ app: AppModel) async -> (ok: Bool, detail: String, kept: Int) {
        guard let backup = app.drive.folder(.presets)?.resolvingSymlinksInPath(),
              let r = try? await app.engine.call(Cmd.presetsUserFiles) else { return (false, "no folder or file list", 0) }
        let dirOf = ["printer": "machine", "print": "process", "filament": "filament"]
        var expected: [String: URL] = [:]
        for f in JSON.array(r, "files") {
            guard let d = dirOf[JSON.string(f, "type")] else { continue }
            let src = URL(fileURLWithPath: JSON.string(f, "path"))
            expected["\(d)/\(src.lastPathComponent)"] = src
        }
        let manifest = PresetMirror.readManifest(backup), set = app.mirror.currentSet
        let owned = Set(manifest.keys), want = Set(expected.keys)
        let keeping = Set(manifest.filter { $0.value != set }.keys)
        let fm = FileManager.default
        let missing = want.filter { !fm.fileExists(atPath: backup.appendingPathComponent($0).path) }.count
        let unrecorded = want.subtracting(owned).count
        let stale = owned.subtracting(want).subtracting(keeping).count
        let infos = owned.filter { !$0.lowercased().hasSuffix(".json") }.count
        let kept = owned.intersection(keeping).subtracting(want).filter { fm.fileExists(atPath: backup.appendingPathComponent($0).path) }.count
        let keepSecrets = app.mirror.includeSecrets
        let same = expected.allSatisfy { rel, src in
            (try? Data(contentsOf: backup.appendingPathComponent(rel)))
                == (try? Data(contentsOf: src)).map { PresetMirror.sanitized($0, dir: String(rel.prefix { $0 != "/" }), keepSecrets: keepSecrets) }
        }
        let ok = missing == 0 && unrecorded == 0 && stale == 0 && infos == 0 && same
        var detail = "\(expected.count) loaded user presets\(kept > 0 ? " + \(kept) kept copies of the other set" : ""), \(owned.count) in the manifest, 0 .info: \(infos == 0)"
        if !same { detail += ", contents differ" }
        if missing + unrecorded + stale > 0 { detail += ", \(missing) missing, \(unrecorded) unrecorded, \(stale) stale" }
        return (ok, detail, kept)
    }

    // MARK: Orca Cloud (round 4): the mock cloud only, never the real one.

    static func cloudSteps(_ vc: MainViewController) async {
        let app = vc.app, cloud = app.cloud!
        if await missing(app, Cmd.cloudState) { check("cloud-login", true, "cloud.* not in this core yet"); return }
        if !app.engine.isMock {
            let ep = (try? await app.engine.call(Cmd.cloudSetEndpoints)) ?? [:]
            guard mockCloud != nil, JSON.bool(ep, "local_only") else {
                check("cloud-login", false, "the real core is not pointed at a local mock cloud: stopped before any cloud call"); return
            }
        }
        // What a sign-out has to bring back or leave alone: the printers listed now, and the user's own items in the
        // backup when an earlier step put them there.
        let printersBefore = Set(app.printerList.map(\.name)), planted = foreignKept(app)
        cloud.downloadOnly = true    // the default; turned off below only for the conflict test
        defer { cloud.downloadOnly = true }
        vc.win.tab = .home

        // A refused sign-in first: the sheet closes and an alert says why (never a silent return to
        // the login page). Mock: the page's user_login with a refused code. Real core: the loopback
        // with a wrong PKCE challenge, so the code exchange fails.
        if app.engine.isMock {
            await cloud.logIn()
            _ = await wait(5) { vc.topPresenter.view.accessibilityIdentifier == "cloudLogin" }
            #if DEBUG
            for _ in 0..<25 {   // the page has loaded once its button exists
                if await CloudLoginController.current?.evaluate("document.getElementById('mock-login-fail') ? 1 : 0") as? Int == 1 { break }
                try? await Task.sleep(for: .milliseconds(200))
            }
            _ = await CloudLoginController.current?.evaluate("document.getElementById('mock-login-fail').click()")
            #endif
        } else {
            #if DEBUG
            _ = await loopbackLogin(app, refuse: true)
            #endif
        }
        let failShown = await wait(12) { vc.topPresenter.view.accessibilityIdentifier == "cloudLoginFailed" }
        let failText = (vc.topPresenter as? UIAlertController)?.message ?? ""
        if failShown {
            try? await Task.sleep(for: .milliseconds(400))
            await screen("10a0-cloud-login-failed")
            vc.topPresenter.dismiss(animated: false)
            _ = await wait(3) { !(vc.topPresenter is UIAlertController) }
        }
        check("cloud-login-failed", failShown && !cloud.loggedIn && cloud.loginPage == nil,
              "refused code exchange: alert shown: \(failShown) “\(failText.prefix(90))”, login sheet closed: \(cloud.loginPage == nil)")

        // Sign in. Mock: the login sheet with the mock's local page, then the page's user_login.
        // Real core: the PKCE loopback, driven by the test hook (the web sheet can't be scripted).
        var how = "", bridgeOK = true
        if app.engine.isMock {
            await cloud.logIn()
            let sheet = await wait(5) { vc.topPresenter.view.accessibilityIdentifier == "cloudLogin" }
            try? await Task.sleep(for: .milliseconds(1200))
            await screen("10a-cloud-login-sheet")
            var roundTrip = false, closedItself = false
            #if DEBUG
            // The real bridge: the page's get_login_cmd came back as a script that ran in the page;
            // then the page's own button posts user_login, and the sheet closes by itself.
            let config = await CloudLoginController.current?.evaluate("window.mockLoginConfig ? window.mockLoginConfig.action : ''") as? String
            roundTrip = config == "login_config"
            _ = await CloudLoginController.current?.evaluate("document.getElementById('mock-login').click()")
            closedItself = await wait(6) { cloud.loginPage == nil && vc.topPresenter.view.accessibilityIdentifier != "cloudLogin" }
            #endif
            bridgeOK = sheet && roundTrip && closedItself
            how = "login sheet: page script round trip \(roundTrip), sheet closed by itself \(closedItself)"
        } else {
            #if DEBUG
            how = await loopbackLogin(app) ? "PKCE loopback" : "loopback failed"
            #endif
        }
        let loggedIn = await wait(20) { cloud.loggedIn }
        let asked = await wait(5) { vc.topPresenter.view.accessibilityIdentifier == "cloudAskSync" }
        check("cloud-login", loggedIn && !cloud.name.isEmpty && asked && bridgeOK, "\(how): logged in to the mock cloud, sync prompt shown: \(asked)")
        if asked {
            try? await Task.sleep(for: .milliseconds(500))
            await screen("10b-cloud-ask-sync")
            vc.topPresenter.dismiss(animated: false)   // never answered
        }
        guard loggedIn else { return }

        // Download only doesn't depend on the prompt: unanswered, then Sync Presets: nothing written.
        #if DEBUG
        // a sign-out is a write too: those of the steps before this sign-in are not this check's
        let early = app.engine.isMock ? [] : (await mockCloudCall("/__mock/state")?["writes"] as? [[String: Any]] ?? [])
        let signOuts = early.filter { $0["kind"] as? String == "logout" }.count
        #endif
        await cloud.syncPresets()
        _ = await wait(15) { cloud.status["last_pull"] != nil && !cloud.syncing }
        try? await Task.sleep(for: .seconds(2))
        var writes = JSON.int(cloud.status, "pushed") + JSON.int(cloud.status, "deleted")
        #if DEBUG
        if !app.engine.isMock { writes = (await mockCloudCall("/__mock/state")?["writes"] as? [Any]).map { $0.count - signOuts } ?? -1 }
        #endif
        check("cloud-pull-only", writes == 0 && cloud.pullOnly,
              "prompt never answered, Sync Presets: \(writes) write(s) in the cloud, pull-only \(cloud.pullOnly)")
        // "Yes" with Download only on (the default): pushes are skipped and counted, nothing is written.
        await cloud.answerSync(true)
        #if DEBUG
        if !app.engine.isMock {
            _ = await wait(30) { cloud.status["last_pull"] != nil && !cloud.syncing }
            _ = await app.run(Cmd.presetsSave, ["type": "print", "name": cloudTestPreset])   // something to push
            await app.refreshPresets()
        }
        #endif
        let writes0 = await cloudWrites(app), skipped0 = JSON.int(cloud.status, "skipped_push")
        await cloud.pushNow()
        _ = await wait(20) { JSON.int(cloud.status, "skipped_push") > skipped0 && !cloud.syncing }
        await cloud.syncPresets()
        _ = await wait(15) { !cloud.syncing }
        try? await Task.sleep(for: .seconds(2))
        let writes1 = await cloudWrites(app), skipped = JSON.int(cloud.status, "skipped_push") - skipped0
        check("cloud-download-only", skipped > 0 && writes1 == writes0 && writes0 >= 0,
              "answered Yes with Download only on, then push and Sync Presets: \(skipped) push(es) skipped, cloud writes \(writes0) → \(writes1)")

        // Then Download only off (mock cloud only) for the push, pull and conflict steps: the mock
        // cloud starts empty, so the saved preset is pushed, a cloud copy is seeded and pulled.
        // Turning it off lists what will be uploaded first; Cancel leaves it on, Turn Off sends it.
        func uploadsAsked() async -> UIAlertController? {
            await cloud.requestDownloadOnly(false)
            guard await wait(5, { vc.topPresenter.view.accessibilityIdentifier == "cloudUploads" }) else { return nil }
            try? await Task.sleep(for: .milliseconds(500))
            return vc.topPresenter as? UIAlertController
        }
        let asksFor = app.engine.isMock ? "Cloud PLA @Mock" : cloudTestPreset
        let list1 = await uploadsAsked()
        await screen("10c-cloud-uploads")
        let listOK = list1?.message?.contains(asksFor) == true && list1?.actions.map { $0.title ?? "" } == ["Cancel", "Turn Off"]
        let held = cloud.downloadOnly && cloud.turningOffDownloadOnly
        list1?.dismiss(animated: false)
        await cloud.finishTurnOff(false)   // Cancel
        try? await Task.sleep(for: .seconds(2))
        let writes2 = await cloudWrites(app), stillOn = cloud.downloadOnly && cloud.pullOnly && !cloud.turningOffDownloadOnly
        let list2 = await uploadsAsked()
        list2?.dismiss(animated: false)
        await cloud.finishTurnOff(true)    // Turn Off
        let off = await wait(5) { !cloud.pullOnly && !cloud.downloadOnly && !cloud.turningOffDownloadOnly }
        check("cloud-uploads-list", listOK && held && stillOn && writes2 == writes1 && list2 != nil && off,
              "turning Download only off lists \(asksFor): \(listOK), nothing changes before the answer: \(held); Cancel: still on \(stillOn), cloud writes \(writes1) → \(writes2); Turn Off: off \(off)")
        var pullBase = 0
        #if DEBUG
        if !app.engine.isMock {
            // The core's passes start on its next tick: wait on the counters, not on "idle".
            _ = await wait(30) { cloud.status["last_pull"] != nil && !cloud.syncing }
            // A printer and a filament too, like the user's (they inherit vendor presets).
            _ = await app.run(Cmd.presetsSave, ["type": "printer", "name": "Cloud printer"])
            _ = await app.run(Cmd.presetsSave, ["type": "filament", "name": "Cloud filament"])
            await app.refreshPresets()
            let pushed0 = JSON.int(cloud.status, "pushed")
            await cloud.pushNow()
            _ = await wait(30) { JSON.int(cloud.status, "pushed") > pushed0 && !cloud.syncing }
            for _ in 0..<30 {   // all three in the cloud
                if await mockCloudID("Cloud printer") != nil, await mockCloudID("Cloud filament") != nil, await mockCloudID(cloudTestPreset) != nil { break }
                try? await Task.sleep(for: .seconds(1))
            }
            pullBase = JSON.int(cloud.status, "pulled")
            for (from, to) in [(cloudTestPreset, "Cloud pulled test"), ("Cloud printer", "Pulled printer"), ("Cloud filament", "Pulled filament")] {
                if let id = await mockCloudID(from) { _ = await mockCloudCall("/__mock/seed", ["clone": id, "name": to]) }
            }
            await cloud.syncPresets()
        }
        #endif
        let pulled = await wait(40) { JSON.int(cloud.status, "pulled") > pullBase && !cloud.syncing }
        let m = await mirrorAfterChange(app)
        check("cloud-pull", pulled && cloud.syncOn,
              "\(JSON.int(cloud.status, "pulled")) preset(s) pulled, phase \(cloud.phase); sync on: \(cloud.syncOn) (state), \(JSON.bool(cloud.status, "enabled")) (status)")
        check("mirror-pull", pulled && m.ok, m.detail)
        await both(vc, "10c-home-account")

        // The pickers follow the pull without a relaunch (the presets event refreshes the lists),
        // and selecting the pulled printer brings up its pulled filament and process.
        let pulledPrinter = app.engine.isMock ? "Cloud Printer @Mock" : "Pulled printer"
        let pulledFilament = app.engine.isMock ? "Cloud PLA @Mock" : "Pulled filament"
        let pulledProcess = app.engine.isMock ? "0.20mm Cloud @Mock" : "Cloud pulled test"
        let listed = await wait(15) { app.printerList.contains { $0.name == pulledPrinter } }
        var printerWhy = ""
        if !listed { let d = await listDiag(app, "printer", pulledPrinter); printerWhy = "; " + d }
        check("cloud-pull-lists", listed, "pulled printer in the app's printer list without a relaunch: \(listed)\(printerWhy)")
        if listed { await app.switchPreset(type: "printer", name: pulledPrinter) }
        let followed = await wait(10) {
            app.filamentList.contains { $0.name == pulledFilament } && app.printList.contains { $0.name == pulledProcess }
        }
        var why = ""
        if !followed {
            let f = await listDiag(app, "filament", pulledFilament), p = await listDiag(app, "print", pulledProcess)
            why = "; " + f + "; " + p
        }
        check("cloud-pull-select", listed && followed && app.printer?.name == pulledPrinter,
              "selected the pulled printer (\(app.printer?.name == pulledPrinter)): its pulled filament and process listed: \(followed)\(why)")

        // A push meets a newer cloud copy: the conflict dialog, then Force push.
        if app.engine.isMock { await cloud.pushNow() } else { await makeConflict(app) }
        let conflicted = await wait(20) { vc.topPresenter.view.accessibilityIdentifier == "cloudConflict" }
        let id = JSON.string(cloud.conflicts.first ?? cloud.lastConflict, "id")
        if conflicted {
            try? await Task.sleep(for: .milliseconds(500))
            await screen("10d-cloud-conflict")
            vc.topPresenter.dismiss(animated: false)
        }
        let pushedBefore = JSON.int(cloud.status, "pushed")
        if !id.isEmpty { await cloud.resolve(id, action: "force_push") }
        var resolved = app.engine.isMock ? await wait(10) { cloud.conflicts.isEmpty && JSON.int(cloud.status, "pushed") > pushedBefore } : false
        #if DEBUG
        if !app.engine.isMock {   // the real core's proof: a force_push write in the mock cloud's log
            for _ in 0..<20 where !resolved {
                let kinds = (await mockCloudCall("/__mock/state")?["writes"] as? [[String: Any]] ?? []).map { JSON.string($0, "kind") }
                resolved = kinds.contains("force_push")
                if !resolved { try? await Task.sleep(for: .seconds(1)) }
            }
        }
        #endif
        check("cloud-conflict", conflicted && resolved, "conflict dialog shown: \(conflicted); force push: \(resolved), \(JSON.int(cloud.status, "pushed")) pushed")

        // Subscribed bundles: File ▸ Preset Bundle.
        #if DEBUG
        if !app.engine.isMock, let id = await mockCloudID(cloudTestPreset) {
            _ = await mockCloudCall("/__mock/seed", ["bundle": ["id": "flow-bundle", "name": "Flow Bundle", "preset": "Flow Bundle preset"], "from": id])
            await cloud.checkBundles()
        }
        #endif
        await cloud.refreshBundles()
        _ = await wait(15) { !cloud.bundles.isEmpty }   // a new subscription installs after bundle_check (cloud_bundles)
        vc.perform(.presetBundle)
        _ = await wait(3) { vc.topPresenter.view.accessibilityIdentifier == "presetBundle" }
        try? await Task.sleep(for: .milliseconds(900))
        check("cloud-bundles", !cloud.bundles.isEmpty, "\(cloud.bundles.count) subscribed bundle(s), \(cloud.bundles.filter { JSON.bool($0, "update_available") }.count) with an update")
        await screen("10e-preset-bundle")
        vc.topPresenter.dismiss(animated: false)
        _ = await wait(3) { vc.presentedViewController == nil }

        // Download only meets a newer cloud copy of a preset changed here: Pull or Keep, never a silent overwrite.
        if app.engine.isMock {
            check("cloud-keep", true, "mock engine: covered by the real core")
        } else {
            cloud.downloadOnly = true
            await cloud.answerSync(true)
            await makeConflict(app)
            let mine = JSON.string(JSON.dict(try? await app.engine.call(Cmd.configGet, ["type": "print"]), "values"), "wall_loops")
            let before = await cloudWrites(app)
            await cloud.syncPresets()
            let asked = await wait(30) { vc.topPresenter.view.accessibilityIdentifier == "cloudConflict" }
            if asked { try? await Task.sleep(for: .milliseconds(500)); await screen("10f-cloud-keep") }
            let titles = (vc.topPresenter as? UIAlertController)?.actions.map { $0.title ?? "" } ?? []
            if asked { vc.topPresenter.dismiss(animated: false) }
            let kid = JSON.string(cloud.conflicts.first ?? cloud.lastConflict, "id")
            if !kid.isEmpty { await cloud.resolve(kid, action: "keep") }
            await cloud.syncPresets()   // the same cloud version doesn't ask again
            _ = await wait(15) { !cloud.syncing }
            try? await Task.sleep(for: .seconds(3))
            let again = vc.topPresenter.view.accessibilityIdentifier == "cloudConflict" || !cloud.conflicts.isEmpty
            let now = JSON.string(JSON.dict(try? await app.engine.call(Cmd.configGet, ["type": "print"]), "values"), "wall_loops")
            let after = await cloudWrites(app)
            check("cloud-keep", asked && titles == ["Pull", "Keep", "Later"] && !again && now == mine && !mine.isEmpty && after == before,
                  "newer cloud copy under Download only: asked \(asked) \(titles); after Keep: wall loops \(mine) → \(now), asked again \(again), cloud writes \(before) → \(after)")
        }

        // Preferences ▸ Online ▸ Auto sync user presets stops and starts the running sync at once, Download only kept.
        if app.engine.isMock {
            check("cloud-autosync", true, "mock engine: the preferences are the core's")
        } else {
            func now() async -> [String: Any] { (try? await app.engine.call(Cmd.cloudState)) ?? [:] }
            func running() async -> Bool { JSON.bool((try? await app.engine.call(Cmd.cloudSyncStatus)) ?? [:], "running") }
            let only = cloud.downloadOnly, was = cloud.syncOn
            await CorePrefsModel.shared.set(app, ["kind": "checkbox", "key": "sync_user_preset", "value": false])
            let s0 = await now(), r0 = await running()
            let off = !cloud.syncOn && !r0 && !cloud.syncing && !JSON.bool(s0, "sync") && CorePrefsModel.shared.row("sync_user_preset")?.on == false
            await CorePrefsModel.shared.set(app, ["kind": "checkbox", "key": "sync_user_preset", "value": true])
            let s1 = await now(), r1 = await running()
            let on = cloud.syncOn && r1 && JSON.bool(s1, "sync") && CorePrefsModel.shared.row("sync_user_preset")?.on == true
            let done = await wait(15) { !cloud.syncing }
            check("cloud-autosync", was && off && on && done && cloud.downloadOnly == only && JSON.bool(s1, "pull_only") == only,
                  "sync on \(was); the row off: stopped \(off); on: running \(on), pass ended \(done), Download only \(only) -> \(JSON.bool(s1, "pull_only"))")
        }

        // An expired login (core: `cloud` with the signed-out state): the account UI and the sync
        // state clear. The mock drives it; r4-core's tests cover the 401 and expiry paths.
        if app.engine.isMock {
            _ = try? await app.engine.call("cloud.debug_expire")
            let cleared = await wait(5) {
                !cloud.loggedIn && cloud.name.isEmpty && cloud.bundles.isEmpty && cloud.conflicts.isEmpty && cloud.lastConflict == nil && cloud.status.isEmpty
            }
            check("cloud-expired", cleared, "involuntary logout: account, bundles, conflicts and sync status cleared: \(cleared)")
        } else {
            check("cloud-expired", true, "real core: covered by r4-core's 401 and expired-login tests")
        }

        // Sign out: back to the default preset folder; the backup follows the loaded presets.
        await cloud.logOut()
        let out = await wait(10) { !cloud.loggedIn }
        // The account's presets stay on disk, only not loaded: their copies stay in the backup.
        let m2 = await mirrorAfterChange(app)
        let f3 = !planted || foreignKept(app)
        check("cloud-logout", out && cloud.name.isEmpty && m2.ok && m2.kept > 0 && f3, "logged out; the user's own items kept: \(planted ? "\(f3)" : "none in this run"); \(m2.detail)")
        let localBack = await wait(15) {
            !app.printerList.contains { $0.name == pulledPrinter } && printersBefore.isSubset(of: app.printerList.map(\.name))
        }
        check("cloud-logout-lists", localBack && !printersBefore.isEmpty,
              "after sign-out the pulled printer is gone and the \(printersBefore.count) printers from before are back: \(localBack)")
        vc.win.tab = .prepare
    }

    /// The backup once the automatic reconcile has run (presets events, cloud.* commands).
    private static func mirrorAfterChange(_ app: AppModel) async -> (ok: Bool, detail: String, kept: Int) {
        // The core may still be reloading presets after a pull or logout: give the mirror up to
        // three rounds to catch up (it follows every presets event).
        var m: (ok: Bool, detail: String, kept: Int) = (false, "", 0)
        for round in 1...3 {
            try? await Task.sleep(for: .milliseconds(1500))
            await app.mirror.reconcile()
            m = await mirrorMatches(app)
            if m.ok { return round == 1 ? m : (m.ok, m.detail + " (round \(round))", m.kept) }
        }
        return m
    }

    #if DEBUG
    /// Test builds only: the browser's part of a third-party sign-in against the mock cloud. The
    /// page's PKCE values come from get_login_cmd; thirdparty_login starts the core's loopback; the
    /// mock's authorize URL redirects to it, which finishes the login. Nothing is logged.
    private static func loopbackLogin(_ app: AppModel, refuse: Bool = false) async -> Bool {
        guard let base = mockCloud else { return false }
        CloudModel.testSuppressBrowser = true
        _ = try? await app.engine.call(Cmd.cloudLoginStart)
        guard let r = try? await app.engine.call(Cmd.cloudLoginMessage, ["message": #"{"command":"get_login_cmd"}"#]),
              let script = (r["scripts"] as? [String])?.joined(separator: "\n") else { return false }
        func field(_ k: String) -> String? {
            guard let m = script.range(of: "\"\(k)\"\\s*:\\s*\"([^\"]+)\"", options: .regularExpression) else { return nil }
            return String(script[m]).components(separatedBy: "\"").dropLast().last
        }
        guard let challenge = field("code_challenge"), let state = field("state"), let redirect = field("redirect_uri"),
              var c = URLComponents(string: base + "/auth/v1/authorize") else { return false }
        // the page's redirect_to carries the state itself, as orca_state (HttpServer::auth_handle_request)
        c.queryItems = [URLQueryItem(name: "provider", value: "github"), URLQueryItem(name: "redirect_to", value: redirect + "?orca_state=" + state),
                        URLQueryItem(name: "code_challenge", value: refuse ? "refused" + challenge : challenge),
                        URLQueryItem(name: "code_challenge_method", value: "S256")]
        guard let url = c.url, let msg = try? JSONSerialization.data(withJSONObject: ["command": "thirdparty_login", "data": ["url": url.absoluteString]])
        else { return false }
        _ = try? await app.engine.call(Cmd.cloudLoginMessage, ["message": String(decoding: msg, as: UTF8.self)])
        guard let (_, response) = try? await URLSession.shared.data(from: url) else { return false }   // follows the redirect to the loopback
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
    #endif

    private static let cloudTestPreset = "Cloud flow test"

    /// What presets.list (all) says about a preset: for a failed list check.
    private static func listDiag(_ app: AppModel, _ type: String, _ name: String) async -> String {
        let all = JSON.list((try? await app.engine.call(Cmd.presetsList, ["type": type, "all": true])) ?? [:])
        guard let p = all.first(where: { JSON.string($0, "name") == name }) else { return "\(name): not in presets.list (all)" }
        return "\(name): visible \(JSON.bool(p, "visible", true)), compatible \(JSON.bool(p, "compatible", true)), user \(JSON.bool(p, "user")), inherits \(JSON.string(p, "inherits"))"
    }

    /// Writes the cloud has seen: the mock cloud's write log (real core), the mock's counters.
    private static func cloudWrites(_ app: AppModel) async -> Int {
        #if DEBUG
        if !app.engine.isMock { return (await mockCloudCall("/__mock/state")?["writes"] as? [Any])?.count ?? -1 }
        #endif
        return JSON.int(app.cloud.status, "pushed") + JSON.int(app.cloud.status, "deleted")
    }

    /// Truncated and malformed 3MFs (from MockZip) give no thumbnail and no crash; the intact one does.
    private static func malformedThumbnails() -> (ok: Bool, count: Int) {
        let dir = flowDir.appendingPathComponent("zips", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let png = MockZip.plateThumbnail(bed: SIMD2(100, 100), footprints: [], color: .orange)
        let good = dir.appendingPathComponent("good.3mf"), empty = dir.appendingPathComponent("empty.3mf")
        guard (try? MockZip.write([("Metadata/plate_1.png", png)], to: good)) != nil, let data = try? Data(contentsOf: good),
              ThreeMFThumbnail.png(at: good) == png else { return (false, 0) }
        var variants: [Data] = [Data(), data.prefix(10), data.prefix(30), data.prefix(data.count / 2), data.prefix(data.count - 1)]
        if let cd = data.range(of: Data([0x50, 0x4B, 0x01, 0x02]))?.lowerBound, cd + 46 <= data.count {
            var d = data
            d.replaceSubrange((cd + 42)..<(cd + 46), with: [0xFF, 0xFF, 0xFF, 0x7F])   // local header offset past the end
            variants.append(d)
        }
        if (try? MockZip.write([("Metadata/plate_1.png", Data())], to: empty)) != nil, let d = try? Data(contentsOf: empty) {
            variants.append(d)   // an entry with no data
        }
        var none = true
        for (i, v) in variants.enumerated() {
            let u = dir.appendingPathComponent("bad\(i).3mf")
            try? v.write(to: u)
            if ThreeMFThumbnail.png(at: u) != nil { none = false }
        }
        return (none, variants.count)
    }

    /// Real core: the cloud copy gets a newer version (as if edited on the desktop), then a local
    /// edit of the same preset is saved and pushed: the push meets it (code −1, HTTP 409).
    private static func makeConflict(_ app: AppModel) async {
        #if DEBUG
        guard let id = await mockCloudID(cloudTestPreset) else { return }
        _ = await mockCloudCall("/__mock/seed", ["touch": id])
        if app.printPreset?.name != cloudTestPreset {
            _ = await app.run(Cmd.presetsSelect, ["type": "print", "name": cloudTestPreset])
        }
        let walls = JSON.string(JSON.dict(try? await app.engine.call(Cmd.configGet, ["type": "print"]), "values"), "wall_loops")
        _ = await app.run(Cmd.configSet, ["type": "print", "key": "wall_loops", "value": "\((Int(walls) ?? 2) + 1)"])
        _ = await app.run(Cmd.presetsSave, ["type": "print", "name": cloudTestPreset])
        await app.refreshPresets()
        await app.cloud.pushNow()
        #endif
    }

    #if DEBUG
    /// Test builds only: the mock cloud's control API (seed, state) on 127.0.0.1.
    static func mockCloudCall(_ path: String, _ body: [String: Any]? = nil) async -> [String: Any]? {
        guard let base = mockCloud, let url = URL(string: base + path) else { return nil }
        var r = URLRequest(url: url)
        if let body {
            r.httpMethod = "POST"
            r.httpBody = try? JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        guard let (d, _) = try? await URLSession.shared.data(for: r) else { return nil }
        return (try? JSONSerialization.jsonObject(with: d)) as? [String: Any]
    }

    private static func mockCloudID(_ name: String) async -> String? {
        let profiles = await mockCloudCall("/__mock/state")?["profiles"] as? [String: [String: Any]]
        return profiles?.first { JSON.string($0.value, "name") == name }?.key
    }
    #endif

    // MARK: Bed exclusion (round 4): the areas drawn on the plate, as on the desktop.

    static func bedExcludeSteps(_ vc: MainViewController) async {
        let app = vc.app
        // Clear any dialog left over from the cloud steps (late conflict events) before the screenshots.
        for _ in 0..<5 where vc.topPresenter is UIAlertController {
            vc.dismissAlertForTest()   // also resets the app's alert state, so later alerts still show
            try? await Task.sleep(for: .milliseconds(300))
        }
        // Screenshots show the mock printer, never a test preset with a real address.
        if app.printerList.contains(where: { $0.name == "Mock printer" }) {
            _ = await app.run(Cmd.presetsSelect, ["type": "printer", "name": "Mock printer"])
            await app.refreshPresets()
        }
        _ = await app.run(Cmd.configSet, ["type": "printer", "key": "bed_exclude_area", "value": "0x0, 80x0, 80x80, 0x80"])
        let bx = (try? await app.engine.call(Cmd.bedExclude)) ?? [:]
        let areas = (bx["areas"] as? [Any])?.count ?? 0
        vc.win.tab = .prepare
        try? await Task.sleep(for: .milliseconds(900))
        check("bed-exclude", app.engine.isMock || areas > 0,
              app.engine.isMock ? "mock viewport: the area is set, the drawing is the real core's" : "\(areas) keep-out area(s) on \(app.printer?.name ?? "-"), drawn on the plate")
        await both(vc, "10f-bed-exclude")
        _ = await app.run(Cmd.presetsDiscard, ["type": "printer"])   // the edit isn't saved
        await app.refreshPresets()
    }

    // MARK: Printers, hosts, device (round 3). Only local mock hosts; never a real printer.

    /// A round-3 command this core does not answer yet ("unknown command"): recorded, not failed.
    private static func missing(_ app: AppModel, _ cmd: String) async -> Bool {
        do { _ = try await app.engine.call(cmd); return false }
        catch { return !app.engine.isMock && EngineError(error).message.lowercased().contains("unknown command") }
    }

    static func printerSelectionSteps(_ vc: MainViewController) async {
        let app = vc.app
        if await missing(app, Cmd.vendorsList) { check("printer-select", true, "vendors.* not in this core yet"); return }
        let before = app.printerList.count
        guard let vendors = (try? await app.engine.call(Cmd.vendorsList))?["vendors"] as? [[String: Any]] else {
            check("printer-select", false, "vendors.list failed"); return
        }
        // The first vendor/model with a nozzle the profiles list (nothing named here).
        for v in vendors {
            let vid = JSON.string(v, "id")
            guard let models = (try? await app.engine.call(Cmd.vendorsModels, ["vendor": vid]))?["models"] as? [[String: Any]],
                  let m = models.first(where: { !(($0["nozzles"] as? [Any]) ?? []).isEmpty }),
                  let n = (m["nozzles"] as? [[String: Any]])?.first else { continue }
            _ = try? await app.engine.call(Cmd.vendorsSetEnabled, ["vendor": vid, "model": JSON.string(m, "id"),
                                                                  "nozzle": JSON.string(n, "diameter"), "enabled": true])
            vc.showSheet(PrinterSelectionView(), id: "printerSelection", style: .pageSheet)
            try? await Task.sleep(for: .milliseconds(1200))
            await screen("01c-printer-selection")
            vc.topPresenter.dismiss(animated: false)
            _ = await app.run(Cmd.vendorsApply)
            await app.refreshPresets()
            // Its system printers are in the list now (the data folder may keep them from an earlier run).
            let model = JSON.string(m, "name")
            check("printer-select", app.printerList.contains { $0.name.contains(model) },
                  "\(vendors.count) vendors; enabled \(model) \(JSON.string(n, "diameter")) mm: printers \(before) → \(app.printerList.count)")
            return
        }
        check("printer-select", false, "no vendor with models")
    }

    static func hostSteps(_ vc: MainViewController) async {
        let app = vc.app
        if await missing(app, Cmd.printhostTypes) { check("physical-printer", true, "printhost.* not in this core yet"); return }
        await app.refreshPhysicalPrinters()
        // A connection to a local mock host: the first host type with an address field.
        guard let type = app.hostTypes.first(where: { ($0["fields"] as? [String] ?? []).contains("print_host") }) else {
            check("physical-printer", false, "no host types"); return
        }
        // Start from a printer preset without a connection. Test presets of your own can hold real
        // printer addresses: the dialog edits the selected preset's connection, so it must start
        // empty, and every screenshot below shows the mock printer only.
        guard let base = await selectPrinterWithoutHost(app) else {
            check("physical-printer", false, "no printer preset without a connection"); return
        }
        // The local mock server (r3-core's Scripts/mock-hosts) answers Moonraker on 127.0.0.1:17125 (r3-app runs it with --base-port 17125; r3-core uses 7125).
        let dialog = await app.run(Cmd.printhostDialog) ?? [:]
        let typeField = (dialog["fields"] as? [[String: Any]] ?? []).first { JSON.string($0, "key") == "host_type" }
        let options = typeField?["options"] as? [String] ?? []
        let moonraker = options.firstIndex { $0.localizedCaseInsensitiveContains("moonraker") } ?? 0
        _ = await app.run(Cmd.printhostSet, ["key": "host_type", "value": moonraker])
        _ = await app.run(Cmd.printhostSet, ["key": "print_host", "value": "http://127.0.0.1:17125"])
        _ = await app.run(Cmd.printhostSet, ["key": "name", "value": "Mock printer"])
        let test = await app.testHost()
        let ok = await app.run(Cmd.printhostOK)
        // OK saves the connection into a "Mock printer" preset and selects it; always refresh.
        await app.printerPresetChanged()
        func isMock(_ p: [String: Any]?) -> Bool {
            guard let p else { return false }
            return JSON.string(p, "name") == "Mock printer" && JSON.bool(p, "preset") && JSON.bool(p, "selected")
                && JSON.string(p, "host").contains("17125")
        }
        for _ in 0..<25 where !isMock(app.physicalPrinters.first) {   // the core saves on its engine queue
            try? await Task.sleep(for: .milliseconds(200))
            await app.refreshPhysicalPrinters()
        }
        let saved = ok != nil && isMock(app.physicalPrinters.first) && isMock(app.currentPhysicalPrinter)
        // The selected connection reopened for the screenshot, only when it is the mock host's
        // (keys are SecureFields).
        if saved {
            vc.showSheet(PhysicalPrinterView(), id: "physicalPrinter")
            try? await Task.sleep(for: .milliseconds(1200))
            await screen("06a-physical-printer")
            vc.topPresenter.dismiss(animated: false)
            _ = await wait(3) { vc.presentedViewController == nil }
            _ = await app.run(Cmd.printhostClose)
        }
        let first = app.physicalPrinters.first ?? [:]
        check("physical-printer", JSON.bool(test, "ok") && saved,
              "\(moonraker < options.count ? options[moonraker] : JSON.string(type, "label")) on a local mock host: \(JSON.string(test, "message")); "
              + "OK \(ok == nil ? "failed" : "saved"), from \(base) → selected \(app.printer?.name ?? "-"); first of \(app.physicalPrinters.count): "
              + "\(JSON.string(first, "name")) preset \(JSON.bool(first, "preset")) selected \(JSON.bool(first, "selected")) mock port \(JSON.string(first, "host").contains("17125"))")
        guard saved else { return }
        if await missing(app, Cmd.sendPrepare) { check("send", true, "printhost.send not in this core yet"); return }

        // A printer switch invalidates the G-code: slice again, then Send is on.
        if !app.plateSliced {
            app.slicePlate()
            _ = await wait(240) { app.slice == .done }
        }
        let sendOn = vc.isEnabled(.sendGcode)
        // Send the sliced plate (upload only; "start print" stays off).
        let name = (await app.prepareSend()).map { JSON.string($0, "filename") } ?? ""
        _ = await app.run(Cmd.send, ["filename": name, "action": "upload"])
        let uploaded = await wait(10) { app.uploads.contains { JSON.string($0, "state") == "completed" } }
        check("send", sendOn && uploaded, "Send \(sendOn ? "enabled" : "disabled"); \(name) uploaded to the mock host (\(app.uploads.count) job)")

        // The Device tab with the mock host's status.
        vc.win.tab = .device
        try? await Task.sleep(for: .milliseconds(900))
        let status = (try? await app.engine.call(Cmd.deviceStatus)) ?? [:]
        check("device", JSON.bool(status, "online"), "status: \(JSON.string(status, "state", "-")), \(JSON.string(status, "message"))")
        await both(vc, "06b-device")
        vc.win.tab = .preview

        // Back to a printer preset without a connection: Send turns off, although other presets
        // with a host may still be listed (Send follows the selected printer, as on the desktop).
        if let other = await selectPrinterWithoutHost(app, prefer: base) {
            // Sliced again, so only the connection can turn Send off: a gate on "any connection
            // listed" would leave it on, with Mock printer still listed but not selected.
            if !app.plateSliced {
                app.slicePlate()
                _ = await wait(240) { app.slice == .done }
            }
            let mock = app.physicalPrinters.first { JSON.string($0, "name") == "Mock printer" }
            let sendOn = vc.isEnabled(.sendGcode)
            check("send-disabled", !app.hasPhysicalPrinter && app.plateSliced && !sendOn && mock != nil && !JSON.bool(mock, "selected"),
                  "selected \(other): no connection; plate sliced \(app.plateSliced); Mock printer listed \(mock != nil), selected \(JSON.bool(mock, "selected")) "
                  + "(\(app.physicalPrinters.count) listed); Send \(sendOn ? "enabled" : "disabled")")
        } else {
            check("send-disabled", false, "no printer preset without a connection")
        }
    }

    /// Selects a printer preset with an empty connection and returns its name: the current one
    /// (or `prefer`) when it has none, else the first that has none once selected. Listed presets
    /// have a host and are skipped; a system preset whose vendor profile ships a host is listed
    /// only once selected, so it is tried and skipped.
    static func selectPrinterWithoutHost(_ app: AppModel, prefer: String? = nil) async -> String? {
        await app.refreshPhysicalPrinters()
        if !app.hasPhysicalPrinter, let cur = app.printer?.name, prefer == nil || prefer == cur { return cur }
        let listed = Set(app.physicalPrinters.map { JSON.string($0, "name") })
        var names = app.printerList.map(\.name).filter { !listed.contains($0) }
        if let prefer, let i = names.firstIndex(of: prefer) { names.insert(names.remove(at: i), at: 0) }
        for n in names.prefix(6) {
            await app.switchPreset(type: "printer", name: n)
            if app.printer?.name == n && !app.hasPhysicalPrinter { return n }
        }
        return nil
    }

    // MARK: Projects: save a 3MF into the folder, reopen it from Home's recent list.

    static func projectSteps(_ vc: MainViewController) async {
        let app = vc.app
        let count = app.objects.count
        guard let saved = await app.saveProject(as: "flow-project") else { check("project", false, "save failed"); return }
        let inFolder = FileManager.default.fileExists(atPath: saved.path) && saved.path.hasPrefix(app.drive.folder(.projects)?.path ?? "/nope")
        app.newProject()
        _ = await wait(5) { app.objects.isEmpty }
        vc.win.tab = .home
        // Home's recent projects show the 3MF's plate thumbnail (Metadata/plate_1.png).
        let thumb = await ProjectThumbnails.shared.image(for: saved)
        try? await Task.sleep(for: .milliseconds(800))
        let bad = malformedThumbnails()
        check("thumbnail-malformed", bad.ok, "\(bad.count) truncated or malformed 3MFs: no thumbnail, no crash; the intact one decodes")
        check("thumbnail", thumb != nil,
              thumb.map { "plate thumbnail \(Int($0.size.width * $0.scale))×\(Int($0.size.height * $0.scale)) px on Home" } ?? "no plate thumbnail in the saved 3MF")
        await both(vc, "06c-home-recent")
        await app.openRecent(saved.lastPathComponent)
        let reopened = await wait(15) { app.objects.count == count }
        vc.win.tab = .prepare
        check("project", inFolder && reopened, "\(app.drive.displayName(of: saved)) saved, reopened from Home with \(app.objects.count) object(s)")
        // The reopened project is not sliced; slice again for the steps that follow.
        app.slicePlate()
        _ = await wait(240) { app.slice == .done }
    }

    // MARK: Helpers

    private static var orientError: String?

    /// True while landscape is emulated by the test frame (the system refused the rotation).
    private static var emulated: Bool { (ScriptedFlow.frameRef?.landscapeEmulated) ?? false }
    private static weak var frameRef: TestFrameController?

    /// Rotates the window with requestGeometryUpdate. When iPadOS refuses ("the current windowing
    /// mode does not allow programmatic changes to interface orientation", the Simulator's
    /// full-screen mode), landscape is emulated by the test frame: the same window content in a
    /// real 1210×834 view, turned 90° on the portrait screen. True when the window took the shape.
    static func rotate(_ vc: MainViewController, _ o: UIInterfaceOrientationMask) async -> Bool {
        let wantPortrait = o == .portrait || o == .portraitUpsideDown
        func done() -> Bool { (vc.view.bounds.height > vc.view.bounds.width) == wantPortrait }
        frameRef = vc.parent as? TestFrameController
        if wantPortrait, emulated { frameRef?.setLandscapeEmulation(false) }
        if done() { return true }
        (vc.view.window?.rootViewController ?? vc).setNeedsUpdateOfSupportedInterfaceOrientations()
        vc.view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: o)) { error in
            orientError = error.localizedDescription
            log("orientation request: \(error.localizedDescription)")
        }
        var ok = await wait(4) { done() }
        if !ok, !wantPortrait, let frame = frameRef {
            frame.setLandscapeEmulation(true)
            ok = await wait(3) { done() }
            if ok { log("landscape emulated in the test frame: \(Int(vc.view.bounds.width))×\(Int(vc.view.bounds.height)) pt") }
        }
        try? await Task.sleep(for: .milliseconds(700))
        return ok
    }

    /// The same screen in portrait and in landscape (ends in landscape).
    static func both(_ vc: MainViewController, _ name: String) async {
        try? await Task.sleep(for: .milliseconds(500))
        if await rotate(vc, .portrait) { await screen("\(name)-portrait") }
        if await rotate(vc, .landscape) { await screen("\(name)-landscape") }
    }

    /// The step names reported so far, in order (FlowOnly checks a group's steps against its table row).
    static var reportedSteps: [String] { results.compactMap { $0["step"] as? String } }

    static func check(_ step: String, _ ok: Bool, _ detail: String) {
        results.append(["step": step, "ok": ok, "detail": detail])
        log("FLOW \(ok ? "PASS" : "FAIL") \(step): \(detail)")
    }

    /// A navigation-bar button a finger can hit: SwiftUI turns toolbar items into bar button items on the
    /// column's UINavigationBar. Matched by identifier or title, and only when the bar shows it (its view
    /// is on screen and the window's hit-test at its centre lands on that view).
    static func visibleBarItem(_ id: String, title: String, inside container: UIView) -> UIBarButtonItem? {
        guard let window = container.window else { return nil }
        var bars: [UINavigationBar] = []
        func walk(_ v: UIView) { if let b = v as? UINavigationBar { bars.append(b) }; if !v.isHidden { v.subviews.forEach(walk) } }
        walk(container)
        for bar in bars where !bar.isHidden && bar.window != nil {
            for nav in bar.items ?? [] {
                let groups = nav.leadingItemGroups + nav.trailingItemGroups
                let items = (nav.leftBarButtonItems ?? []) + (nav.rightBarButtonItems ?? []) + groups.flatMap(\.barButtonItems)
                for item in items where item.accessibilityIdentifier == id || item.title == title {
                    guard let v = item.value(forKey: "view") as? UIView, v.window === window, v.bounds.width > 1 else { continue }
                    let c = v.convert(CGPoint(x: v.bounds.midX, y: v.bounds.midY), to: window)
                    if let hit = window.hitTest(c, with: nil), hit === v || hit.isDescendant(of: v) || v.isDescendant(of: hit) { return item }
                }
            }
        }
        return nil
    }

    /// What the navigation bars under `container` hold (a failed lookup logs it).
    static func barItemsDescription(inside container: UIView) -> String {
        var out: [String] = []
        func walk(_ v: UIView) {
            if let b = v as? UINavigationBar {
                for nav in b.items ?? [] {
                    let items = (nav.leftBarButtonItems ?? []) + (nav.rightBarButtonItems ?? []) + (nav.leadingItemGroups + nav.trailingItemGroups).flatMap(\.barButtonItems)
                    out.append("bar[\(nav.title ?? "")]: " + items.map { "\($0.title ?? "?")#\($0.accessibilityIdentifier ?? "-")" }.joined(separator: " "))
                }
            }
            v.subviews.forEach(walk)
        }
        walk(container)
        return out.joined(separator: "; ")
    }

    /// Taps a bar button item: its primary action, else its target-action (what a touch on it sends).
    static func tap(_ item: UIBarButtonItem) {
        if let a = item.primaryAction { a.performWithSender(item, target: nil); return }
        if let sel = item.action { UIApplication.shared.sendAction(sel, to: item.target, from: item, for: nil) }
    }

    static func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return cond()
    }

    /// Hands the screen to the host script for a screenshot and waits for its answer.
    static func screen(_ name: String) async {
        guard wantsScreens else { return }
        let ready = flowDir.appendingPathComponent("\(name).ready"), done = flowDir.appendingPathComponent("\(name).done")
        // The host script rotates landscape screenshots (simctl captures the portrait framebuffer).
        let o = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.effectiveGeometry.interfaceOrientation }.first
        let hint = emulated ? "emulatedLandscape" : o == .landscapeLeft ? "landscapeLeft" : o == .landscapeRight ? "landscapeRight" : "portrait"
        FileManager.default.createFile(atPath: ready.path, contents: Data(hint.utf8))
        let taken = await wait(30) { FileManager.default.fileExists(atPath: done.path) }
        if !taken { log("FLOW screenshot \(name) timed out") }
    }

    /// The screenshot `screen(name)` took (the host script copies its 1280-pixel JPEG back into flow/), as RGBA
    /// bytes: pixel counts on what the Simulator really showed. nil without screens or before the shot.
    static func shot(_ name: String) -> Shot? {
        guard wantsScreens, let img = UIImage(contentsOfFile: flowDir.appendingPathComponent("\(name).jpg").path)?.cgImage else { return nil }
        let w = img.width, h = img.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = px.withUnsafeMutableBytes { buf -> Bool in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? Shot(w: w, h: h, px: px) : nil
    }

    /// A screenshot's pixels, top row first (RGBA).
    struct Shot {
        let w: Int, h: Int, px: [UInt8]
        /// Pixels for which `match(r, g, b)` holds, in `area` (fractions of the screen; nil: all of it).
        func count(_ area: CGRect? = nil, _ match: (Int, Int, Int) -> Bool) -> Int {
            let a = area ?? CGRect(x: 0, y: 0, width: 1, height: 1)
            let x0 = max(0, Int(a.minX * CGFloat(w))), x1 = min(w, Int(a.maxX * CGFloat(w)))
            let y0 = max(0, Int(a.minY * CGFloat(h))), y1 = min(h, Int(a.maxY * CGFloat(h)))
            var n = 0
            for y in y0..<max(y0, y1) { for x in x0..<max(x0, x1) {
                let i = (y * w + x) * 4
                if match(Int(px[i]), Int(px[i + 1]), Int(px[i + 2])) { n += 1 }
            } }
            return n
        }
        /// Pixels that differ from `other` by more than `tol` in any channel, in `area` (the JPEG's noise is ~4).
        func diff(_ other: Shot, _ area: CGRect? = nil, tol: Int = 24) -> Int {
            guard other.w == w, other.h == h else { return -1 }
            let a = area ?? CGRect(x: 0, y: 0, width: 1, height: 1)
            let x0 = max(0, Int(a.minX * CGFloat(w))), x1 = min(w, Int(a.maxX * CGFloat(w)))
            let y0 = max(0, Int(a.minY * CGFloat(h))), y1 = min(h, Int(a.maxY * CGFloat(h)))
            var n = 0
            for y in y0..<max(y0, y1) { for x in x0..<max(x0, x1) {
                let i = (y * w + x) * 4
                if abs(Int(px[i]) - Int(other.px[i])) > tol || abs(Int(px[i + 1]) - Int(other.px[i + 1])) > tol
                    || abs(Int(px[i + 2]) - Int(other.px[i + 2])) > tol { n += 1 }
            } }
            return n
        }
    }

    private static func finish(_ app: AppModel) {
        let pass = results.allSatisfy { ($0["ok"] as? Bool) == true }
        let out: [String: Any] = ["pass": pass, "engine": app.engine.isMock ? "mock" : "core", "steps": results,
                                  "date": ISO8601DateFormatter().string(from: Date())]
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: flowDir.appendingPathComponent("results.json"))
        }
        log("FLOW DONE \(pass ? "PASS" : "FAIL") (\(results.filter { ($0["ok"] as? Bool) == true }.count)/\(results.count))")
    }
}

extension MainViewController {
    func dismissAlertForTest() {
        if let a = topPresenter as? UIAlertController, a.view.accessibilityIdentifier == "coreQuestion" {
            answerShownQuestion(nil)   // a core question: dismissing it is its default answer
            app.alert = nil
            resetAlertState()
        } else if let a = topPresenter as? UIAlertController {
            a.dismiss(animated: false)
            app.alert = nil
            resetAlertState()
        }
    }
}

import UIKit

/// T42 (2.5.1 File menu rest), first part:
/// - t42-file: own state (no alert or sheet, the Prepare tab, a 20 mm cube when the plate is empty). File > Recent
///   files sits right after Open Project (MainFrame.cpp init_menubar_as_editor); after saving "t42-recent" its first
///   entry reads "1 t42-recent.3mf" with the core's path below, 18 at most; picking it (the menu's own closure) after
///   a New Project opens it again (the objects come back). File > Import > Import Configs is enabled; a file the core
///   cannot import gives 2.5.1's "Import result" message (0 configs + the Hint). The recent entry and the test file
///   are removed after.
extension ScriptedFlow {
    static let t42Steps = ["t42-file", "t42-obj", "t42-zip", "t42-bundle", "t42-publish", "t42-presetbundle"]

    static func partCT42(_ vc: MainViewController) async {
        await t42File(vc)
        await t42Obj(vc)
        await t42Zip(vc)
        await t42Bundle(vc)
        await t42Publish(vc)
        await t42PresetBundle(vc)
    }

    /// t42-publish: own state (no alert or sheet, the Prepare tab, a 20 mm cube when the plate is empty). File > Publish
    /// 3MF... (enabled as Export 3MF) opens 2.5.1's PublishSettingsDialog from publish.open with the app's settings
    /// pages: "Publish 3MF...", 3+ outer sections, "<project>.published.3mf"; a row's box flips its check; Deselect All
    /// unticks every drawn row and Select All ticks them; the filter "speed" reaches the core and leaves rows holding
    /// it; the Process section draws its page tabs; OK writes the file into Projects (a zip) and the recent list
    /// records it (publish.export recent). The file and its recent entry are removed after.
    /// File ▸ Preset Bundle: 2.5.1's PresetBundleDialog page (webdialog.open preset_bundle) in the web-dialog host.
    /// The page loads and asks request_bundles; the core's list_bundles answer fills the top list (rows = the page's
    /// bundles); Export Presets (export_page) opens Export Preset Bundle over it; Close sends webdialog.close.
    static func t42PresetBundle(_ vc: MainViewController) async {
        #if DEBUG   // its hooks into the app are only in test builds
        let app = vc.app, step = "t42-presetbundle"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the page is the core's") }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        func dialog(_ n: String) -> WebDialogController? { WebDialogController.open.object(forKey: n as NSString) }
        vc.perform(.presetBundle)
        let shown = await wait(10) { dialog("preset_bundle")?.loaded == true }
        let d = dialog("preset_bundle")
        let asked = await wait(8) { d?.messages.contains("request_bundles") == true }
        // a second request, counted: the core's answer runs HandleStudio(list_bundles) in the page
        _ = await d?.evaluate("window.__listed = 0; var __h = HandleStudio; HandleStudio = function (p) { window.__listed++; __h(p); }; RequestBundles(); 1")
        var listed = 0
        for _ in 0..<40 where listed == 0 {
            listed = (await d?.evaluate("window.__listed") as? Int) ?? 0
            if listed == 0 { try? await Task.sleep(for: .milliseconds(200)) }
        }
        let rows = (await d?.evaluate("document.querySelectorAll('#topList .row').length") as? Int) ?? -1
        let size = (await d?.evaluate("bundlesById.size") as? Int) ?? -2
        _ = await d?.evaluate("document.getElementById('export_btn').click(); 1")
        let export = await wait(10) { dialog("export_preset_bundle")?.loaded == true }
        let sent = d?.messages.contains("export_page") == true
        dialog("export_preset_bundle")?.close()
        let back = await wait(5) { vc.topPresenter.view.accessibilityIdentifier == "presetBundle" }
        d?.close()
        let gone = await wait(5) { vc.presentedViewController == nil }
        check(step, shown && asked && listed > 0 && rows == size && sent && export && back && gone,
              "shown \(shown) title '\(d?.title ?? "-")'; request_bundles \(asked); list_bundles \(listed), rows \(rows) = bundles \(size); "
              + "export_page \(sent) → Export Preset Bundle \(export), closed back \(back); closed \(gone)")
        #endif
    }

    static func t42Publish(_ vc: MainViewController) async {
        let app = vc.app, step = "t42-publish"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: publish.open is the core's") }
        func topAlert() -> UIAlertController? { var p = vc.view.window?.rootViewController?.presentedViewController
            while let n = p?.presentedViewController { p = n }; return p as? UIAlertController }
        let win: UIView = vc.view.window ?? vc.view
        func act(_ id: String) -> Bool { FlowTargets.shared.frame(id, in: win) != nil && FlowTargets.shared.activate(id) }
        func d(_ k: String) -> Any? { PublishSheet.drawn[k] }
        func rows() -> [[String: Any]] { d("rows") as? [[String: Any]] ?? [] }
        vc.win.gizmo = nil
        for _ in 0..<3 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        app.alert = nil
        vc.win.tab = .prepare
        if app.objects.isEmpty {
            let doc = FileManager.default.temporaryDirectory.appendingPathComponent("t42-cube.stl")
            try? cube20STL().write(to: doc, atomically: true, encoding: .utf8)
            _ = await app.importFiles([doc]); _ = await wait(10) { !app.objects.isEmpty }
            for _ in 0..<2 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        }
        _ = await wait(5) { !app.busy }
        PublishSheet.drawn = [:]
        let enabled = vc.isEnabled(.publish3mf)
        vc.perform(.publish3mf)
        let open = await wait(8) { d("title") as? String == "Publish 3MF..." && FlowTargets.shared.frame("publish-ok", in: win) != nil }
        let sections = d("sections") as? [String] ?? [], file = d("file_name") as? String ?? ""
        let opened = d("opened") as? [String] ?? []
        // The Process section (2.5.1: Printer, Material, Process) and its page tabs.
        let pi = sections.firstIndex { $0.lowercased().contains("process") } ?? max(0, sections.count - 1)
        let tapOuter = act("publish-outer-\(pi)")
        let outer = await wait(4) { d("selected") as? Int == pi && !(d("tabs") as? [String] ?? []).isEmpty }
        let tabs = d("tabs") as? [String] ?? []
        // A page with rows (the first tab may be the empty extruder page).
        for id in ["publish-inner-1", "publish-inner-2"] where rows().isEmpty { _ = act(id); _ = await wait(3) { !rows().isEmpty } }
        // A row's box flips its check (the first row drawn).
        let first = rows().first { FlowTargets.shared.frame("publish-row-\(JSON.string($0, "key"))", in: win) != nil }
        let key = first.map { JSON.string($0, "key") } ?? "-", was = first.map { JSON.bool($0, "checked") } ?? false
        let tapRow = act("publish-row-\(key)")
        let flipped = await wait(4) { rows().first { JSON.string($0, "key") == key }.map { JSON.bool($0, "checked") != was } ?? false }
        _ = act("publish-deselect-all")
        let none = await wait(4) { !rows().isEmpty && rows().allSatisfy { !JSON.bool($0, "checked") } }
        _ = act("publish-select-all")
        let all = await wait(4) { !rows().isEmpty && rows().allSatisfy { JSON.bool($0, "checked") } }
        // Filament: the material's Enable box.
        var enable = false
        if let fi = sections.firstIndex(where: { $0 == "Filament" || $0 == "Material" }) {
            _ = act("publish-outer-\(fi)")
            _ = await wait(4) { d("selected") as? Int == fi && (d("category_index") as? Int ?? -1) >= 0 }
            let ci = d("category_index") as? Int ?? -1, on = d("category_enable") as? Bool ?? false
            _ = act("publish-enable-\(ci)")
            enable = await wait(4) { d("category_enable") as? Bool == !on }
            _ = act("publish-outer-\(pi)")
            _ = await wait(4) { d("selected") as? Int == pi }
        }
        // The filter: the core filters the rows.
        PublishSheet.drawn["filter"] = nil
        let typed = await setPublishFilter(win, "speed")
        let filtered = await wait(5) { d("filter") as? String == "speed" }
        let filteredRows = rows().map { JSON.string($0, "key") }
        _ = await setPublishFilter(win, "")
        _ = await wait(4) { d("filter") as? String == "" }
        // OK: the file in Projects, and the recent list holds it.
        let dest = app.drive.folder(.projects)?.appendingPathComponent(file)
        if let dest { try? FileManager.default.removeItem(at: dest) }
        _ = act("publish-ok")
        let exported = await wait(20) { (d("exported") as? [String: Any]) != nil }
        let ex = d("exported") as? [String: Any] ?? [:]
        let written = dest.map { FileManager.default.fileExists(atPath: $0.path) } ?? false
        let isZip = dest.flatMap { try? Data(contentsOf: $0) }.map { $0.prefix(2) == Data("PK".utf8) } ?? false
        let closed = await wait(4) { vc.presentedViewController == nil }
        await app.refreshRecent()
        let recent = app.recentItems.contains { JSON.string($0, "path") == dest?.path }
        // T44: Home marks the published project's card (homepage "published" badge)
        let recentName = app.recentItems.first { JSON.string($0, "path") == dest?.path }.map { JSON.string($0, "project_name") } ?? ""
        vc.win.tab = .home
        let badge = await wait(5) { RecentProjectCard.drawn[recentName]?["published"] as? Bool ?? false }
        await screen("t42-published")
        vc.win.tab = .prepare
        if let dest {
            if recent { _ = await app.homeMessage("homepage_delete_recentfile", path: dest.path) }
            try? FileManager.default.removeItem(at: dest)
        }
        try? FileManager.default.removeItem(at: app.drive.workingExports.appendingPathComponent(file))
        func pf(_ b: Bool) -> String { b ? "+" : "-" }
        let openOK = enabled && open && sections.count >= 3 && file.hasSuffix(".published.3mf")
        let parts = "parts open\(pf(openOK)) row\(pf(tapRow && flipped)) none\(pf(none)) all\(pf(all)) process\(pf(tapOuter && outer)) enable\(pf(enable)) "
            + "filter\(pf(typed && filtered)) export\(pf(JSON.bool(ex, "ok") && written && isZip && closed)) recent\(pf(recent)) badge\(pf(badge))"
        check(step, openOK && tapRow && flipped && none && all && tapOuter && outer && enable && typed && filtered
              && JSON.bool(ex, "ok") && written && isZip && closed && recent && badge,
              parts + "; opened \(opened); sections \(sections) file '\(file)'; row '\(key)' was \(was); tabs \(tabs.prefix(4)); filtered \(filteredRows.prefix(4)) (\(filteredRows.count)); exported \(ex)")
    }

    /// Types into the Publish sheet's filter field (its TextField's onChange sends publish.action filter).
    static func setPublishFilter(_ win: UIView, _ text: String) async -> Bool {
        func find(_ v: UIView) -> UITextField? {
            if let t = v as? UITextField, t.placeholder?.hasPrefix("Type to filter") == true { return t }
            for s in v.subviews { if let f = find(s) { return f } }
            return nil
        }
        var root: UIView? = win
        var p = win.window?.rootViewController?.presentedViewController
        while let c = p { root = c.view; p = c.presentedViewController }
        guard let r = root, let field = find(r) else { return false }
        field.becomeFirstResponder()
        field.selectAll(nil)
        if text.isEmpty { field.deleteBackward() } else { field.insertText(text) }
        field.resignFirstResponder()
        return true
    }

    /// t42-bundle: own state. File > Export > Export Preset Bundle opens 2.5.1's ExportConfigsDialog from bundle.state
    /// (5 types, each with its hint); with a user process preset "T42 bundle print" saved, Process presets(.zip) lists
    /// the current system printer; OK with nothing ticked asks "Please select at least one printer or filament.";
    /// ticked, OK exports (folder picker skipped: a test folder) a .zip holding the preset, then "Export successful".
    /// The preset is deleted and the old print preset selected again; the test folder is removed.
    static func t42Bundle(_ vc: MainViewController) async {
        let app = vc.app, step = "t42-bundle", store = app.settings
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: bundle.state is the core's") }
        let win: UIView = vc.view.window ?? vc.view
        func act(_ id: String) -> Bool { FlowTargets.shared.frame(id, in: win) != nil && FlowTargets.shared.activate(id) }
        func d(_ k: String) -> Any? { ExportConfigsSheet.drawn[k] }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        await store.load(.print); await store.load(.printer)
        let oldPrint = store.states[.print]?.preset ?? "", printer = store.states[.printer]?.preset ?? ""
        _ = try? await app.engine.call(Cmd.presetsSave, ["type": "print", "name": "T42 bundle print"])
        await app.refreshPresets()
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("t42-bundle", isDirectory: true)
        try? FileManager.default.removeItem(at: dir); try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ExportConfigsSheet.flowDirectory = dir; ExportConfigsSheet.drawn = [:]
        defer { ExportConfigsSheet.flowDirectory = nil }
        let enabled = vc.isEnabled(.exportPresetBundle)
        vc.perform(.exportPresetBundle)
        let open = await wait(6) { FlowTargets.shared.frame("bundle-type-process_preset", in: win) != nil && d("title") != nil }
        let types = (d("types") as? [String]) ?? []
        let tapType = act("bundle-type-process_preset")
        _ = await wait(3) { d("type") as? String == "process_preset" }
        let items = (d("items") as? [String]) ?? [], hint = (d("hint") as? String) ?? ""
        let pick = items.contains(printer) ? printer : (items.first ?? "-")
        _ = act("bundle-ok")
        let none = await wait(4) { d("notice") as? String == "Please select at least one printer or filament." }
        vc.dismissAlertForTest(); _ = await wait(3) { (d("notice") as? String ?? "").isEmpty }
        let tick = act("bundle-item-\(pick)")
        let ticked = await wait(3) { d("ticked") as? [String] == [pick] }
        _ = act("bundle-ok")
        let done = await wait(15) { d("notice") as? String == "Export successful" }
        let ex = d("exported") as? [String: Any] ?? [:], copied = ex["copied"] as? [String] ?? []
        let zips = copied.filter { $0.hasSuffix(".zip") }
        let holds = zips.contains { (try? Data(contentsOf: dir.appendingPathComponent($0)))?.range(of: Data("T42 bundle print".utf8)) != nil }
        vc.dismissAlertForTest()
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        _ = try? await app.engine.call(Cmd.presetsDelete, ["type": "print"])
        if !oldPrint.isEmpty { _ = try? await app.engine.call(Cmd.presetsSelect, ["type": "print", "name": oldPrint]) }
        await app.refreshPresets(); await store.load(.print)
        let restored = store.states[.print]?.preset == oldPrint
        try? FileManager.default.removeItem(at: dir)
        func pf(_ b: Bool) -> String { b ? "+" : "-" }
        let typesOK = types.count == 5 && types.last == "Process presets(.zip)"
        let parts = "parts menu\(pf(enabled && open)) types\(pf(typesOK)) list\(pf(tapType && items.contains(printer) && hint.hasPrefix("Only printer names with changed process"))) "
            + "none\(pf(none)) export\(pf(tick && ticked && done && JSON.bool(ex, "ok"))) zip\(pf(holds)) restore\(pf(restored))"
        check(step, enabled && open && typesOK && tapType && items.contains(printer) && hint.hasPrefix("Only printer names with changed process")
              && none && tick && ticked && done && holds && restored,
              parts + "; printer '\(printer)' items \(items.count) \(items.prefix(3)); copied \(copied); print '\(oldPrint)' back \(restored)")
    }

    /// t42-zip: own state (no alert or sheet, an empty plate). File > Import > Import ZIP Archive is enabled; a zip of
    /// "t42 parts/a.stl", "t42 parts/sub/b.stl", "__MACOSX/t42 parts/._a.stl" and "notes.txt" gives 2.5.1's
    /// FileArchiveDialog "Archive preview" with rows [t42 parts/, a.stl, sub/, b.stl] and nothing ticked; the sub
    /// folder's row ticks b only, None clears, All ticks both, Cancel loads nothing. A one-model zip starts ticked
    /// and Open loads its object. The test zips are removed after.
    static func t42Zip(_ vc: MainViewController) async {
        let app = vc.app, step = "t42-zip"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: zip.list is the core's") }
        do { _ = try await app.engine.call(Cmd.zipList, ["path": "/nonexistent.zip"]) } catch {
            if EngineError(error).message.lowercased().contains("unknown command") { return check(step, true, "zip.list not in this core yet") }
        }
        func topAlert() -> UIAlertController? { var p = vc.view.window?.rootViewController?.presentedViewController
            while let n = p?.presentedViewController { p = n }; return p as? UIAlertController }
        func clearUp() async {
            for _ in 0..<3 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
            if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
            app.alert = nil
        }
        let win: UIView = vc.view.window ?? vc.view
        func shown(_ id: String) -> Bool { FlowTargets.shared.frame(id, in: win) != nil }
        func ticked() -> [String] { (ArchivePreviewSheet.drawn["ticked"] as? [String]) ?? [] }
        var notes: [String] = []

        // Own state: no alert or sheet, the Prepare tab, an empty plate.
        vc.win.gizmo = nil
        await clearUp()
        vc.win.tab = .prepare
        app.newProject()
        _ = await wait(5) { app.objects.isEmpty }
        await clearUp()
        let enabled = vc.isEnabled(.importZip)

        // The four-entry zip: folders sorted, __MACOSX and the non-model file left out, nothing ticked.
        let tmp = FileManager.default.temporaryDirectory
        let zip1 = tmp.appendingPathComponent("t42-parts.zip"), zip2 = tmp.appendingPathComponent("t42-one.zip")
        let stl = Data(cube20STL().utf8)
        try? MockZip.write([("t42 parts/a.stl", stl), ("t42 parts/sub/b.stl", stl),
                            ("__MACOSX/t42 parts/._a.stl", Data("x".utf8)), ("notes.txt", Data("notes".utf8))], to: zip1)
        try? MockZip.write([("one.stl", stl)], to: zip2)
        ArchivePreviewSheet.drawn = [:]
        Task { await vc.importZip(zip1) }
        let drawn = await wait(10) { !ArchivePreviewSheet.drawn.isEmpty && shown("zip-open") }
        let rows = (ArchivePreviewSheet.drawn["rows"] as? [String]) ?? []
        let title = JSON.string(ArchivePreviewSheet.drawn, "title")
        let rowsOK = drawn && title == "Archive preview" && rows == ["t42 parts/", "  a.stl", "  sub/", "    b.stl"] && ticked().isEmpty
            && JSON.string(ArchivePreviewSheet.drawn, "open") == "Open" && JSON.string(ArchivePreviewSheet.drawn, "cancel") == "Cancel"
            && shown("zip-all") && shown("zip-none") && shown("zip-cancel")
        notes.append("Import ZIP enabled \(enabled); sheet \(drawn) '\(title)' rows \(rows), ticked \(ticked()); buttons '\(JSON.string(ArchivePreviewSheet.drawn, "open"))' '\(JSON.string(ArchivePreviewSheet.drawn, "cancel"))' shown all \(shown("zip-all")) none \(shown("zip-none")) cancel \(shown("zip-cancel"))")

        // The sub folder's row ticks b only; None clears; All ticks both.
        let subTapped = FlowTargets.shared.activate("zip-row-dir:t42 parts/sub")
        let subOK = await wait(3) { ticked() == ["t42 parts/sub/b.stl"] }
        let noneTapped = FlowTargets.shared.activate("zip-none")
        let noneOK = await wait(3) { ticked().isEmpty }
        let allTapped = FlowTargets.shared.activate("zip-all")
        let allOK = await wait(3) { ticked() == ["t42 parts/a.stl", "t42 parts/sub/b.stl"] }
        notes.append("sub tapped \(subTapped) -> b only \(subOK); None \(noneTapped) \(noneOK); All \(allTapped) \(allOK) \(ticked())")

        // Cancel loads nothing.
        let cancelTapped = FlowTargets.shared.activate("zip-cancel")
        let closed = await wait(5) { !shown("zip-open") && vc.presentedViewController == nil }
        try? await Task.sleep(for: .milliseconds(500))
        let cancelOK = cancelTapped && closed && app.objects.isEmpty
        notes.append("Cancel \(cancelTapped) closed \(closed) objects \(app.objects.count)")

        // A one-model zip starts ticked; Open loads it.
        ArchivePreviewSheet.drawn = [:]
        Task { await vc.importZip(zip2) }
        let drawn2 = await wait(10) { !ArchivePreviewSheet.drawn.isEmpty && shown("zip-open") }
        let oneTicked = ticked() == ["one.stl"]
        let openTapped = FlowTargets.shared.activate("zip-open")
        let loaded = await wait(20) { app.objects.count == 1 }
        _ = await wait(5) { !app.busy }
        let gone = await wait(5) { !shown("zip-open") }
        var chain: [String] = [], pc = vc.presentedViewController
        while let c = pc { chain.append("\(type(of: c)) '\(c.view.accessibilityIdentifier ?? "")' beingDismissed \(c.isBeingDismissed)"); pc = c.presentedViewController }
        notes.append("presented after Open: \(chain)")
        let openOK = drawn2 && oneTicked && openTapped && loaded && vc.win.tab == .prepare && gone
        notes.append("one-model sheet \(drawn2) ticked \(ticked()); Open \(openTapped) loaded \(loaded): objects \(app.objects.count), alert '\(app.alert?.message ?? topAlert()?.message ?? "none")', tab \(vc.win.tab), sheet gone \(!shown("zip-open"))")

        await clearUp()
        try? FileManager.default.removeItem(at: zip1)
        try? FileManager.default.removeItem(at: zip2)
        check(step, enabled && rowsOK && subOK && noneOK && allOK && cancelOK && openOK, notes.joined(separator: "; "))
    }

    /// t42-obj: own state (no alert or sheet, a 20 mm cube when the plate is empty, sliced). File > Export > Export
    /// toolpaths as OBJ is dimmed on Prepare and enabled in a loaded Preview (2.5.1 can_export_toolpaths); it writes
    /// "<project>.obj" to Models with vertex and face lines (GLCanvas3D::export_toolpaths_to_obj). The file is removed after.
    static func t42Obj(_ vc: MainViewController) async {
        let app = vc.app, step = "t42-obj"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: toolpaths are the core's") }
        func topAlert() -> UIAlertController? { var p = vc.view.window?.rootViewController?.presentedViewController
            while let n = p?.presentedViewController { p = n }; return p as? UIAlertController }
        vc.win.gizmo = nil
        for _ in 0..<3 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        app.alert = nil
        vc.win.tab = .prepare
        if app.objects.isEmpty {
            let doc = FileManager.default.temporaryDirectory.appendingPathComponent("t42-cube.stl")
            try? cube20STL().write(to: doc, atomically: true, encoding: .utf8)
            _ = await app.importFiles([doc]); _ = await wait(10) { !app.objects.isEmpty }
            for _ in 0..<2 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        }
        _ = await wait(2) { !app.busy }
        let dimmedOnPrepare = !vc.isEnabled(.exportToolpathsOBJ)
        if !app.plateSliced { app.slicePlate(); _ = await wait(240) { app.slice == .done } }
        vc.win.tab = .preview
        let enabled = await wait(15) { vc.isEnabled(.exportToolpathsOBJ) }
        let base = (app.projectName.isEmpty ? "Untitled" : app.projectName).replacingOccurrences(of: "/", with: "-")
        let out = app.drive.folder(.models)?.appendingPathComponent("\(base).obj")
        if let out { try? FileManager.default.removeItem(at: out) }
        vc.perform(.exportToolpathsOBJ)
        let written = await wait(30) { out.map { FileManager.default.fileExists(atPath: $0.path) } ?? false }
        _ = await wait(5) { !app.busy }
        let text = out.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let v = text.components(separatedBy: "\nv ").count - 1, f = text.components(separatedBy: "\nf ").count - 1
        let ok = dimmedOnPrepare && enabled && written && v > 0 && f > 0 && app.alert == nil
        let note = "dimmed on Prepare \(dimmedOnPrepare), enabled in Preview \(enabled); wrote '\(out?.lastPathComponent ?? "no folder")' \(written): \(text.count) chars, v \(v), f \(f); alert '\(app.alert?.message ?? "none")'"
        if let out { try? FileManager.default.removeItem(at: out) }
        try? FileManager.default.removeItem(at: app.drive.workingExports.appendingPathComponent("\(base).obj"))
        vc.win.tab = .prepare
        check(step, ok, note)
    }

    static func t42File(_ vc: MainViewController) async {
        let app = vc.app, step = "t42-file"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the recent list is the core's") }
        func topAlert() -> UIAlertController? { var p = vc.view.window?.rootViewController?.presentedViewController
            while let n = p?.presentedViewController { p = n }; return p as? UIAlertController }
        var notes: [String] = []

        // Own state: no alert or sheet left by an earlier group, the Prepare tab, an object on the plate.
        vc.win.gizmo = nil
        for _ in 0..<3 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        app.alert = nil
        vc.win.tab = .prepare
        if app.objects.isEmpty {
            let doc = FileManager.default.temporaryDirectory.appendingPathComponent("t42-cube.stl")
            try? cube20STL().write(to: doc, atomically: true, encoding: .utf8)
            _ = await app.importFiles([doc]); _ = await wait(10) { !app.objects.isEmpty }
            for _ in 0..<2 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        }
        let count = app.objects.count

        // Recent files: right after Open Project, one entry per recent project, newest first.
        let file = MenuSpec.file.items
        let at = file.firstIndex { if case .recent = $0 { return true }; return false }
        var placeOK = false
        if let at, at > 0, case .item(.openProject) = file[at - 1] { placeOK = true }
        let saved = await app.saveProject(as: "t42-recent")
        await app.refreshRecent()
        let actions = MenuSpec.recentActions(vc.actions), first = actions.first
        let entriesOK = saved != nil && first?.title == "1 t42-recent.3mf" && (first?.subtitle ?? "").hasSuffix("t42-recent.3mf")
            && actions.count <= MenuSpec.recentMax && actions.count == min(app.recentItems.count, MenuSpec.recentMax)
        notes.append("after Open Project \(placeOK); saved \(saved != nil); entries \(actions.prefix(2).map(\.title)) of \(actions.count), path ends '\(((first?.subtitle ?? "") as NSString).lastPathComponent)'")

        // A pick after New Project opens it again.
        let path = MenuSpec.recentEntries(app.recentItems).first?.path ?? ""
        app.newProject()
        _ = await wait(5) { app.objects.isEmpty }
        vc.actions.openRecentPath(path)
        let openOK = await wait(15) { app.objects.count == count && count > 0 }
        for _ in 0..<2 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        notes.append("New Project, then the pick: objects \(app.objects.count)/\(count)")

        // Import Configs: enabled; a file the core cannot import -> 2.5.1's result message.
        let bad = FileManager.default.temporaryDirectory.appendingPathComponent("t42-not-a-config.json")
        try? "{}".write(to: bad, atomically: true, encoding: .utf8)
        app.alert = nil
        let enabledOK = vc.isEnabled(.importConfigs)
        await vc.importConfigs([bad])
        _ = await wait(8) { app.alert != nil }
        let shown = app.alert
        let expected = "There are 0 configs imported. (Only non-system and compatible configs)\nHint: Make sure you have added the corresponding printer before importing the configs."
        let importOK = enabledOK && shown?.title == "Import result" && shown?.message == expected
        notes.append("Import Configs enabled \(enabledOK); '\(shown?.title ?? "none")': '\((shown?.message ?? "").replacingOccurrences(of: "\n", with: " | "))'")
        app.alert = nil
        try? FileManager.default.removeItem(at: bad)
        _ = await app.homeMessage("homepage_delete_recentfile", path: path)

        check(step, placeOK && entriesOK && openOK && importOK, notes.joined(separator: "; "))
    }
}

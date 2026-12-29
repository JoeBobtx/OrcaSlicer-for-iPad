import UIKit

/// D55, the Prepare sidebar. FLOW_ONLY=sidebar.
/// - sidebar-objects-only: a finger on Global/Objects: the plates and objects show under Objects only and the process
///   settings under Global only (ParamsPanel::set_active_tab -> Sidebar::show_object_list); adding a part switches to
///   Objects (ObjectList::load_generic_subobject -> switch_to_object).
/// - sidebar-headings: each section of a process page has its heading band, taller than its text, with room above it.
/// - sidebar-filament-header: with two filaments on a multi-material printer and a printer to synchronise with, all five
///   buttons of the Filament title bar lie inside the column at the narrowest, standard and widest width, none over
///   another, nothing covers them, and they open their windows.
/// - sidebar-width: a finger on the sidebar's edge makes it wider and narrower between its limits, the rows and the 3D
///   view follow, the width is saved and a double tap goes back to the standard width; hidden, the sidebar leaves no handle behind. Own state: the width saved before is put back.
extension ScriptedFlow {
    static let sidebarSteps = ["sidebar-objects-only", "sidebar-headings", "sidebar-filament-header", "sidebar-width"]

    static func partCSidebar(_ vc: MainViewController) async {
        let app = vc.app, win = vc.win
        guard !app.engine.isMock, let window = vc.view.window else {
            for s in sidebarSteps where want(s) { check(s, app.engine.isMock, "mock engine, or no window") }
            return
        }
        _ = await wait(6) { vc.presentedViewController == nil }
        let shown0 = win.sidebarShown, objects0 = win.processObjectsMode, style0 = window.overrideUserInterfaceStyle
        win.gizmo = nil; win.tab = .prepare; win.sidebarShown = true
        defer { win.sidebarShown = shown0; win.processObjectsMode = objects0; window.overrideUserInterfaceStyle = style0 }
        if app.objects.isEmpty {
            let doc = FileManager.default.temporaryDirectory.appendingPathComponent("sidebar-cube.stl")
            try? t71Cube().write(to: doc, atomically: true, encoding: .utf8)
            _ = await app.importFiles([doc])
        }
        _ = await wait(10) { !app.objects.isEmpty }
        await app.settings.load(.print)
        // In the main view, not the window: the Simulator's emulated landscape turns the view inside a portrait window.
        func frame(_ id: String) -> CGRect? { FlowTargets.shared.frame(id, in: vc.view) }
        guard let o = app.objects.first?.id, let page = app.settings.pages[.print]?.first else {
            for s in sidebarSteps where want(s) { check(s, false, "no object or no process page") }
            return
        }
        let groups = page.groups.map(\.title).filter { !$0.isEmpty }
        func headings() -> [CGRect] { groups.compactMap { frame("settings-heading-print-\($0)") } }
        func listShown() -> Bool { frame("object-\(o)") != nil || frame("plate-row-0") != nil }

        if want("sidebar-objects-only") {
            func segmented(_ v: UIView) -> UISegmentedControl? {
                if let s = v as? UISegmentedControl, s.titleForSegment(at: 0) == "Global" { return s }
                for c in v.subviews { if let s = segmented(c) { return s } }
                return nil
            }
            func pick(_ i: Int) async -> Bool {
                guard let s = segmented(window) else { return false }
                await SyntheticTouch(s).tap(at: CGPoint(x: s.bounds.width * (i == 0 ? 0.25 : 0.75), y: s.bounds.midY))
                return await wait(3) { win.processObjectsMode == (i == 1) }
            }
            win.processObjectsMode = false
            _ = await wait(3) { !listShown() && !headings().isEmpty }
            let t1 = await pick(1)
            let objects = await wait(4) { listShown() && headings().isEmpty }
            try? await Task.sleep(for: .milliseconds(500)); await screen("sidebar-objects")
            let t0 = await pick(0)
            let global = await wait(4) { !listShown() && !headings().isEmpty }
            try? await Task.sleep(for: .milliseconds(500)); await screen("sidebar-global")
            let n = app.objects.first?.parts.count ?? 0
            app.addPart(obj: o, type: "modifier", shape: "Cube")
            let added = await wait(6) { (app.objects.first?.parts.count ?? 0) > n && win.processObjectsMode && listShown() }
            for _ in 0..<4 where (app.objects.first?.parts.count ?? 0) > n { _ = await app.run("project.undo") }
            app.deselectAll()
            win.processObjectsMode = false
            check("sidebar-objects-only", t1 && objects && t0 && global && added,
                  "finger on Objects \(t1): list shown, settings hidden \(objects); on Global \(t0): list hidden, settings shown \(global); a new modifier shows Objects \(added)")
        }

        if want("sidebar-headings") {
            win.processObjectsMode = false
            _ = await wait(4) { headings().count >= 2 }
            let h = headings().sorted { $0.minY < $1.minY }
            let row = DensityModel.shared.current.row
            // A band as tall as a row and as wide as the settings under it, with clear room above the next one.
            let bands = h.allSatisfy { $0.height >= row && $0.height < row * 2 && $0.width >= vc.sidebarWidth - 60 }
            let plain = page.groups.filter { g in !g.title.isEmpty && (g.icon.flatMap { UIImage(named: $0) }) == nil }.map(\.title)
            for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
                window.overrideUserInterfaceStyle = style
                try? await Task.sleep(for: .milliseconds(700)); await screen("sidebar-headings-\(name)")
            }
            window.overrideUserInterfaceStyle = style0
            check("sidebar-headings", h.count >= 2 && bands && plain.isEmpty,
                  "\(page.title): \(h.count) heading(s) of \(groups.count) laid out, heights \(h.map { Int($0.height) }), row \(Int(row)); bands \(bands); without an icon: \(plain.isEmpty ? "none" : plain.joined(separator: ", "))")
        }

        if want("sidebar-filament-header") {
            let saved0 = UserDefaults.standard.object(forKey: "SidebarWidth") as? Double, sync0 = app.filamentSync.available
            let start = await t38MultiSetup(vc)
            let ids = ["flushing-button", "icon-Add one filament", "icon-Remove last filament", "filament-sync", "filament-set"]
            var ok = app.filamentArea.editMenu, notes: [String] = []
            /// SwiftUI ignores SyntheticTouch: the button on screen with nothing over its middle, then its own action.
            func press(_ id: String) -> Bool {
                guard let w = vc.view.window, let f = FlowTargets.shared.frame(id, in: w) else { return false }
                let p = CGPoint(x: f.midX, y: f.midY)
                return w.bounds.contains(p) && FlowTargets.shared.isUncovered(id, at: p, in: w) && FlowTargets.shared.activate(id)
            }
            for (name, w) in [("standard", nil), ("narrow", WindowModel.sidebarMinWidth), ("wide", win.sidebarMaxWidth)] as [(String, CGFloat?)] {
                vc.resizeSidebar(w, save: false)
                app.filamentSync.available = true
                _ = await wait(3) { ids.allSatisfy { frame($0) != nil } }
                try? await Task.sleep(for: .milliseconds(500))
                app.filamentSync.available = true
                await screen("sidebar-filament-\(name)")
                let width = vc.sidebarWidth, f = ids.map { frame($0) ?? .zero }
                let inside = f.allSatisfy { $0.width > 10 && $0.minX >= 0 && $0.maxX <= width }
                let apart = !f.indices.contains { i in f.indices.contains { $0 > i && f[i].insetBy(dx: 0.5, dy: 0.5).intersects(f[$0]) } }
                let below = f[0].minY > f[4].midY
                ok = ok && inside && apart && (name != "wide" || !below)
                notes.append("\(name) \(Int(width)): inside \(inside), apart \(apart), Flushing volumes \(below ? "on its own line" : "beside the icons"), ends \(f.map { Int($0.maxX) })")
                // The last icon and the button that moves are reachable and open their windows at every width.
                let a = press("filament-set"), set = await wait(5) { win.filamentSet }
                win.filamentSet = false
                _ = await wait(5) { vc.presentedViewController == nil }
                let b = press("flushing-button"), flush = await wait(5) { win.flushingVolumes }
                win.flushingVolumes = false
                _ = await wait(5) { vc.presentedViewController == nil }
                ok = ok && a && set && b && flush
                notes.append("reached and opened: set filaments \(a)/\(set), flushing volumes \(b)/\(flush)")
            }
            vc.resizeSidebar(saved0.map { CGFloat($0) }, save: true)
            app.filamentSync.available = sync0
            let back = await t38MultiRestore(vc, start)
            check("sidebar-filament-header", ok && back, notes.joined(separator: "; ") + "; restored \(back)")
        }

        if want("sidebar-width") {
            let handle = vc.sidebarHandle, saved0 = UserDefaults.standard.object(forKey: "SidebarWidth") as? Double
            vc.resizeSidebar(nil, save: true)
            try? await Task.sleep(for: .milliseconds(400))
            let std = vc.sidebarWidth
            var notes: [String] = []
            /// The column's real width: the header's mode switch ends 8 pt or more before the edge.
            func column() -> CGFloat { vc.split?.primaryColumnWidth ?? 0 }
            func rowEnd() -> CGFloat { frame("settings-mode-switch")?.maxX ?? 0 }
            func canvasLeft() -> CGFloat { vc.canvas.convert(vc.canvas.bounds, to: vc.view).minX }
            /// A finger on the grip (or on the edge near the top), moved sideways by `dx`.
            func drag(_ dx: CGFloat, y: CGFloat = 0.5) async {
                let a = CGPoint(x: 9, y: handle.bounds.height * y)
                let from = handle.convert(a, to: vc.view)
                let hit = vc.view.hitTest(from, with: nil)
                if hit !== handle { notes.append("the touch at \(Int(from.x)), \(Int(from.y)) lands in \(hit.map { "\(type(of: $0))" } ?? "nothing")") }
                await SyntheticTouch(vc.view).drag(0, from: from, to: CGPoint(x: from.x + dx, y: from.y), steps: 14)
                try? await Task.sleep(for: .milliseconds(400))
            }
            let end0 = rowEnd(), left0 = canvasLeft(), tiled = vc.split?.displayMode == .oneBesideSecondary
            await drag(100)
            let w1 = vc.sidebarWidth, col1 = column(), end1 = rowEnd(), left1 = canvasLeft()
            let wider = w1 > std + 60 && abs(col1 - w1) < 1.5 && abs((end1 - end0) - (w1 - std)) < 2
                && (!tiled || abs((left1 - left0) - (w1 - std)) < 2)
            let kept = UserDefaults.standard.double(forKey: "SidebarWidth") == Double(w1)
            await screen("sidebar-wide")
            await drag(900, y: 0.2)
            let most = vc.sidebarWidth, atMost = most == win.sidebarMaxWidth && abs(column() - most) < 1.5
            await drag(-900)
            let least = vc.sidebarWidth, end2 = rowEnd()
            let atLeast = least == WindowModel.sidebarMinWidth && abs(column() - least) < 1.5
            let icon = frame("process-header-icon")?.minX ?? -1
            let fits = icon >= 6 && end2 <= least - 4
            await screen("sidebar-narrow")
            // Twice on the grip: the standard width, and nothing saved.
            let g = handle.convert(CGPoint(x: 9, y: handle.bounds.midY), to: vc.view)
            await SyntheticTouch(vc.view).tap(at: g, count: 2)
            let reset = await wait(3) { vc.sidebarWidth == std && abs(column() - std) < 1.5 }
            let cleared = UserDefaults.standard.object(forKey: "SidebarWidth") == nil
            // Hidden: no handle over the canvas; shown again: back at the edge.
            win.sidebarShown = false
            let gone = await wait(3) { handle.alpha == 0 && vc.view.hitTest(CGPoint(x: 10, y: vc.view.bounds.midY), with: nil) !== handle }
            win.sidebarShown = true
            let back = await wait(3) { handle.alpha == 1 && abs(handle.convert(CGPoint(x: 8, y: 0), to: vc.view).x - std) < 1.5 }
            try? await Task.sleep(for: .milliseconds(500)); await screen("sidebar-standard")
            vc.resizeSidebar(saved0.map { CGFloat($0) }, save: true)
            check("sidebar-width", wider && kept && atMost && atLeast && fits && reset && cleared && gone && back,
                  "\(tiled ? "beside" : "over") the 3D view; standard \(Int(std)); finger +100: \(Int(w1)) (column \(Int(col1)), rows and canvas follow \(wider), saved \(kept)); "
                  + "most \(Int(most)) \(atMost); least \(Int(least)) \(atLeast), header \(Int(icon))–\(Int(end2)) fits \(fits); double tap back to \(Int(std)) \(reset), cleared \(cleared); "
                  + "hidden without a handle \(gone), shown again \(back)" + (notes.isEmpty ? "" : "; " + notes.joined(separator: ", ")))
        }
    }
}

import UIKit

/// T21 (Home's recent grid, 2.5.1 home page: home.js ShowRecentFileList, OnOpenRecentFile, OnDeleteRecentFile,
/// OnDeleteAllRecentFiles; MainFrame::open_recent_project):
/// - t21-recent: own state (no alert or sheet, a 20 mm cube when the plate is empty). Saves "t21-recent-a" and
///   "t21-recent-b": each tops `home.recent` (as its Projects document, `recent`) with a date line and a plate thumbnail; the Home tab draws their cards
///   (thumbnail, date, "Show in folder" enabled). a's "Show in folder" goes through the core (T44
///   homepage_explore_recentfile -> `action: "show_folder"`) to the Projects folder. Tapping a's card opens it (the
///   objects come back, the list keeps one entry for it, at the top). a's remove button drops it; b's file deleted: its
///   card reads "File is missing" with "Show in folder" disabled, and tapping it asks the core's 'Error' message
///   question "The project is no longer available."; OK keeps the entry (T44, as 2.5.1: only wxID_YES removes it).
///   "Clear all" (drawn only while the list has cards) empties the list. The test 3MFs are removed after.
extension ScriptedFlow {
    static let t21Steps = ["t21-recent"]

    static func partCT21(_ vc: MainViewController) async {
        let app = vc.app, step = "t21-recent"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the recent list is the core's") }
        guard (try? await app.engine.call(Cmd.homeRecent))?["result"] != nil else {
            return check(step, true, "home.recent not in this core yet")
        }
        func topAlert() -> UIAlertController? { var p = vc.view.window?.rootViewController?.presentedViewController
            while let n = p?.presentedViewController { p = n }; return p as? UIAlertController }
        func item(_ name: String) -> [String: Any]? { app.recentItems.first { JSON.string($0, "project_name") == name } }
        func names() -> [String] { app.recentItems.map { JSON.string($0, "project_name") } }
        var notes: [String] = []

        // Own state: no alert or sheet left by an earlier group, the Prepare tab, an object on the plate.
        vc.win.gizmo = nil
        for _ in 0..<3 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        vc.win.tab = .prepare
        if app.objects.isEmpty {
            let doc = FileManager.default.temporaryDirectory.appendingPathComponent("t21-cube.stl")
            try? cube20STL().write(to: doc, atomically: true, encoding: .utf8)
            _ = await app.importFiles([doc]); _ = await wait(10) { !app.objects.isEmpty }
            for _ in 0..<2 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        }
        let count = app.objects.count

        // Two saved projects top the list, newest first, each with a date line and a thumbnail.
        let savedA = await app.saveProject(as: "t21-recent-a"), savedB = await app.saveProject(as: "t21-recent-b")
        await app.refreshRecent()
        let a = item("t21-recent-a.3mf") ?? [:], b = item("t21-recent-b.3mf") ?? [:]
        let aPath = JSON.string(a, "path"), bPath = JSON.string(b, "path")
        let listOK = savedA != nil && savedB != nil && Array(names().prefix(2)) == ["t21-recent-b.3mf", "t21-recent-a.3mf"]
            && JSON.string(a, "time").first?.isNumber == true && JSON.string(b, "time").first?.isNumber == true
            && JSON.string(a, "image").hasPrefix("data:image/png;base64,") && JSON.string(b, "published") == "0"
        // T21 `recent` (pc-core-44): the entries are the Projects documents, not the working copies.
        let projects = app.drive.folder(.projects)?.path ?? "-"
        let recentOK = aPath == projects + "/t21-recent-a.3mf" && bPath == projects + "/t21-recent-b.3mf"
        notes.append("recent paths \(recentOK): a '\(aPath)'")
        notes.append("saved \(savedA != nil)/\(savedB != nil); list \(names().prefix(3)); a time '\(JSON.string(a, "time"))' image \(JSON.string(a, "image").count) chars, published '\(JSON.string(a, "published"))'")

        // The Home tab draws the cards.
        RecentProjectCard.drawn = [:]
        vc.win.tab = .home
        let drawnOK = await wait(8) {
            JSON.bool(RecentProjectCard.drawn["t21-recent-a.3mf"], "image") && JSON.bool(RecentProjectCard.drawn["t21-recent-b.3mf"], "image")
        }
        let da = RecentProjectCard.drawn["t21-recent-a.3mf"] ?? [:]
        let cardOK = drawnOK && JSON.bool(da, "reveal") && JSON.string(da, "time") == JSON.string(a, "time")
            && FlowTargets.shared.frame("recent-t21-recent-a.3mf", in: vc.view) != nil
        notes.append("cards drawn \(drawnOK): a \(da)")

        // T44: a's "Show in folder": the core's show_folder action, the Files app at the Projects folder.
        var revealed: URL?
        RecentProjectCard.revealHook = { revealed = $0 }
        let revealTapped = FlowTargets.shared.activate("recent-reveal-t21-recent-a.3mf")
        _ = await wait(5) { revealed != nil }
        RecentProjectCard.revealHook = nil
        let projectsDir = app.drive.folder(.projects)?.standardizedFileURL.path ?? "-"
        let revealOK = revealTapped && JSON.string(app.lastExplore, "action") == "show_folder"
            && revealed?.standardizedFileURL.path == projectsDir
        notes.append("reveal tapped \(revealTapped) action '\(JSON.string(app.lastExplore, "action"))' folder \(revealed?.lastPathComponent ?? "nil") (projects \(revealed?.standardizedFileURL.path == projectsDir))")

        // Tapping a's card opens it; the list keeps one entry for it, now on top.
        app.newProject()
        _ = await wait(5) { app.objects.isEmpty }
        for _ in 0..<2 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        let entries0 = app.recentItems.count
        let tapped = FlowTargets.shared.activate("recent-t21-recent-a.3mf")
        let opened = await wait(20) { app.objects.count == count && vc.win.tab == .prepare }
        _ = await wait(3) { names().first == "t21-recent-a.3mf" }
        let openOK = tapped && opened && names().first == "t21-recent-a.3mf" && app.recentItems.count == entries0
            && names().filter { $0 == "t21-recent-a.3mf" }.count == 1
        notes.append("open tapped \(tapped) opened \(opened) objects \(app.objects.count)/\(count) tab \(vc.win.tab); list \(names().prefix(3)) (\(entries0) -> \(app.recentItems.count))")

        // a's remove button.
        vc.win.tab = .home
        _ = await wait(5) { FlowTargets.shared.frame("recent-remove-t21-recent-a.3mf", in: vc.view) != nil }
        let removeTapped = FlowTargets.shared.activate("recent-remove-t21-recent-a.3mf")
        let removed = await wait(5) { item("t21-recent-a.3mf") == nil }
        let removeOK = removeTapped && removed && item("t21-recent-b.3mf") != nil
        notes.append("remove tapped \(removeTapped) gone \(removed), b kept \(item("t21-recent-b.3mf") != nil)")

        // b's file is gone: "File is missing", "Show in folder" disabled; a tap asks the core's Error, OK keeps it.
        // Own state: no alert, the Home tab shown, b's card drawn as missing and on screen before the tap.
        for _ in 0..<2 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        try? FileManager.default.removeItem(atPath: bPath)
        RecentProjectCard.drawn = [:]
        vc.win.tab = .home
        await app.refreshRecent()
        let missingTime = JSON.string(item("t21-recent-b.3mf"), "time")
        let missingDrawn = await wait(8) {
            JSON.string(RecentProjectCard.drawn["t21-recent-b.3mf"], "time") == missingTime
                && FlowTargets.shared.frame("recent-t21-recent-b.3mf", in: vc.view) != nil
        }
        let db = RecentProjectCard.drawn["t21-recent-b.3mf"] ?? [:]
        notes.append("b card drawn \(missingDrawn) time '\(JSON.string(db, "time"))' on screen \(FlowTargets.shared.frame("recent-t21-recent-b.3mf", in: vc.view) != nil)")
        let missingTapped = FlowTargets.shared.activate("recent-t21-recent-b.3mf")
        _ = await wait(5) { topAlert() != nil }
        let errTitle = topAlert()?.title ?? "", errText = topAlert()?.message ?? ""
        let fromCore = topAlert()?.view.accessibilityIdentifier == "coreQuestion"
        vc.answerShownQuestion("OK"); _ = await wait(2) { topAlert() == nil }
        _ = await wait(2) { false }   // the home.message reply and its list refresh
        await app.refreshRecent()
        let kept = item("t21-recent-b.3mf") != nil && JSON.string(item("t21-recent-b.3mf"), "time") == "File is missing"
        let stayed = vc.win.tab == .home && topAlert() == nil
        let missingOK = missingTime == "File is missing" && JSON.string(db, "time") == missingTime && !JSON.bool(db, "reveal")
            && missingTapped && fromCore && errTitle == "Error" && errText == "The project is no longer available." && kept && stayed
        notes.append("b time '\(missingTime)' drawn reveal \(JSON.bool(db, "reveal")); tapped \(missingTapped): core \(fromCore) '\(errTitle)' '\(errText)', OK kept \(kept), home \(stayed)")

        // "Clear all", drawn while the list has cards, empties it.
        _ = await app.saveProject(as: "t21-recent-c")
        await app.refreshRecent()
        _ = await wait(5) { FlowTargets.shared.frame("recent-clear-all", in: vc.view) != nil }
        let clearShown = FlowTargets.shared.frame("recent-clear-all", in: vc.view) != nil
        let clearTapped = FlowTargets.shared.activate("recent-clear-all")
        let cleared = await wait(5) { app.recentItems.isEmpty }
        let hidden = await wait(3) { FlowTargets.shared.frame("recent-clear-all", in: vc.view) == nil }
        let clearOK = clearShown && clearTapped && cleared && hidden
        notes.append("Clear all shown \(clearShown) tapped \(clearTapped) empty \(cleared) hidden after \(hidden)")

        // The test projects go (their working copies and Projects documents).
        for n in ["a", "b", "c"] {
            if let doc = app.drive.folder(.projects)?.appendingPathComponent("t21-recent-\(n).3mf") { try? FileManager.default.removeItem(at: doc) }
            try? FileManager.default.removeItem(at: app.drive.workingProjects.appendingPathComponent("t21-recent-\(n).3mf"))
        }
        // Opening a's card read the Projects document through a kept copy in Models (File > Open Project).
        if let models = app.drive.folder(.models), let names = try? FileManager.default.contentsOfDirectory(atPath: models.path) {
            for n in names where n.hasPrefix("t21-recent-") { try? FileManager.default.removeItem(at: models.appendingPathComponent(n)) }
        }
        vc.win.tab = .prepare
        check(step, listOK && recentOK && cardOK && revealOK && openOK && removeOK && missingOK && clearOK,
              "parts list \(listOK) recent \(recentOK) card \(cardOK) reveal \(revealOK) open \(openOK) remove \(removeOK) missing \(missingOK) clear \(clearOK); " + notes.joined(separator: "; "))
    }
}

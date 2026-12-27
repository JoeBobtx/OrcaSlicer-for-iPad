import UIKit

/// FLOW_ONLY=t52 (feature list T52): the Edit menu's items that work on objects (2.5.1 MainFrame's Edit menu), each
/// through the menu's own action, on the real core.
/// - t52-edit-menu: Select all, Deselect all, Cut → Paste, Delete all, each with the selection or object count after
///   it and the items' enabled state before and after; undo brings the project back.
extension ScriptedFlow {
    static let t52Steps = ["t52-edit-menu"]

    static func partCT52(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        guard !e.isMock else {
            for s in t52Steps where want(s) { check(s, true, "mock engine: the clipboard is the core's") }
            return
        }
        guard want("t52-edit-menu") else { return }
        vc.win.tab = .prepare; vc.win.gizmo = nil
        var notes: [String] = []
        app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        let start = app.objects.count
        for _ in 0..<2 {
            let n = app.objects.count
            _ = await app.run("object.add_shape", ["shape": "Cube"])
            _ = await wait(8) { app.objects.count == n + 1 }
        }
        let n0 = app.objects.count
        app.deselectAll(); _ = await wait(3) { !app.hasSelection }
        let offAtFirst = !vc.isEnabled(.cut) && !vc.isEnabled(.copy) && !vc.isEnabled(.deselectAll) && !vc.isEnabled(.deleteSelected)
            && vc.isEnabled(.selectAll) && vc.isEnabled(.deleteAll)
        notes.append("\(start) + 2 objects, nothing selected: Cut, Copy, Deselect all, Delete off and Select all, Delete all on \(offAtFirst)")

        vc.perform(.selectAll)
        let onPlate = await wait(4) { app.selection.count >= 2 && vc.isEnabled(.cut) }
        let picked = app.selection.count
        vc.perform(.deselectAll)
        let none = await wait(4) { !app.hasSelection }
        notes.append("Select all: \(picked) of \(n0) \(onPlate); Deselect all \(none)")

        // Cut takes the last cube out and Paste puts it back (2.5.1: "Cut Selected Objects" / "Paste From Clipboard").
        let last = app.objects.last?.id ?? 0, name = app.objects.last?.name ?? ""
        app.select(object: last); _ = await wait(3) { app.selection == [last] }
        vc.perform(.cut)
        let cut = await wait(5) { app.objects.count == n0 - 1 && app.canPaste }
        vc.perform(.paste)
        let pasted = await wait(5) { app.objects.count == n0 && app.objects.last?.name == name }
        notes.append("Cut \(cut), Paste \(pasted) (“\(app.objects.last?.name ?? "-")”)")

        vc.perform(.deleteAll)
        _ = await wait(1.5) { vc.shownQuestionKind != nil || app.objects.isEmpty }
        let asked = vc.shownQuestionKind != nil
        if asked { vc.answerShownQuestion(nil) }
        let empty = await wait(5) { app.objects.isEmpty }
        let offAtEnd = !vc.isEnabled(.selectAll) && !vc.isEnabled(.deleteAll) && vc.isEnabled(.paste)
        notes.append("Delete all (asked \(asked)): empty \(empty), Select all and Delete all off \(offAtEnd)")
        app.undo()
        let back = await wait(6) { app.objects.count == n0 }
        for _ in 0..<8 where app.objects.count != start { let c = app.objects.count; app.undo(); _ = await wait(3) { app.objects.count != c } }
        let clean = app.objects.count == start
        app.deselectAll()
        notes.append("undo → \(n0) objects \(back), then back to \(start) \(clean)")
        check("t52-edit-menu", offAtFirst && onPlate && none && cut && pasted && empty && offAtEnd && back && clean, notes.joined(separator: "; "))
    }
}

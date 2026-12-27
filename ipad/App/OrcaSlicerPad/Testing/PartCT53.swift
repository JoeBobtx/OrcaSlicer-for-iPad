import UIKit

/// T53 app side (2.5.1 GUI_Factories menus), on the real core:
/// - t53-menus: the empty canvas, one object, two objects and the plate's menus as the app builds them (UIMenu from
///   menu.get) hold exactly the core's items in its order: each label, its submenu and its greyed state, a section per
///   separator or header; no item greyed as "Not built yet". Own state: the selection cleared.
/// - t53-press: what a long press selects before its menu (Selection::add on a right click): the copy under the finger, the
///   selection kept when it holds the press, a modifier on its own. Own state: two objects on a new project.
extension ScriptedFlow {
    static let t53Steps = ["t53-menus", "t53-press"]

    static func partCT53(_ vc: MainViewController) async {
        let app = vc.app
        guard !app.engine.isMock else {
            for s in t53Steps where want(s) { check(s, true, "mock engine: the menus are the core's") }
            return
        }
        if want("t53-press") { await partCT53Press(vc) }
        guard want("t53-menus") else { return }
        vc.win.gizmo = nil
        vc.win.tab = .prepare
        /// (label, enabled) of the core's items, depth first, separators and headers left out.
        func coreLeaves(_ items: [[String: Any]], _ off: Bool = false) -> [String] {
            items.flatMap { n -> [String] in
                if JSON.bool(n, "separator") || JSON.string(n, "id").hasPrefix("header:") { return [] }
                let dis = off || !JSON.bool(n, "enabled", true)
                if n["children"] != nil, !JSON.array(n, "children").isEmpty { return ["[" + JSON.string(n, "label")] + coreLeaves(JSON.array(n, "children"), dis) }
                let emptySub = n["children"] != nil   // 2.5.1 greys an empty submenu ("Merge with" with nothing to merge into)
                return [JSON.string(n, "label") + (dis || emptySub ? " (off)" : "")]
            }
        }
        func uiLeaves(_ els: [UIMenuElement]) -> [String] {
            els.flatMap { e -> [String] in
                if let m = e as? UIMenu { return (m.options.contains(.displayInline) ? [] : ["[" + m.title]) + uiLeaves(m.children) }
                if let a = e as? UIAction { return [a.title + (a.attributes.contains(.disabled) ? " (off)" : "")] }
                return []
            }
        }
        func notBuilt(_ els: [UIMenuElement]) -> Int {
            els.reduce(0) { n, e in
                if let m = e as? UIMenu { return n + notBuilt(m.children) }
                return n + ((e as? UIAction)?.subtitle == "Not built yet" ? 1 : 0)
            }
        }
        var notes: [String] = []
        var ok = app.objects.count >= 2
        let ids = app.objects.map(\.id)
        let cases: [(String, [[String: Any]], Int?)] = [("empty", [], nil), ("object", ids.prefix(1).map { ["obj": $0, "inst": -1, "vol": -1] }, nil),
                                                        ("multi", ids.prefix(2).map { ["obj": $0, "inst": -1, "vol": -1] }, nil), ("plate", [], 0)]
        for (name, sel, plate) in cases {
            _ = await app.run(Cmd.selectionSet, ["items": sel])
            let items = await app.menuItems(plate: plate)
            let els = vc.coreMenuElements(items)
            let core = coreLeaves(items), ui = uiLeaves(els)
            let same = core == ui && !core.isEmpty, nb = notBuilt(els)
            ok = ok && same && nb == 0
            notes.append("\(name): \(core.count) items\(same ? "" : " DIFFER core \(core) app \(ui)")\(nb > 0 ? ", \(nb) not built" : "")")
        }
        _ = await app.run(Cmd.selectionSet, ["items": [Any]()])
        check("t53-menus", ok, notes.joined(separator: "; "))
    }

    private static func partCT53Press(_ vc: MainViewController) async {
        let app = vc.app
        _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
        for _ in 0..<2 { _ = await app.run("object.add_shape", ["shape": "Cube"]) }
        _ = await wait(10) { app.objects.count == 2 }
        func select(_ items: [[Int]]) async {
            _ = await app.run(Cmd.selectionSet, ["items": items.map { ["obj": $0[0], "inst": $0[1], "vol": $0[2]] }])
            _ = await wait(4) { app.selectionItems.count == items.count }
        }
        await select([[0, 0, -1]])
        _ = await app.run("objects.instances", ["delta": 1])
        app.addPart(obj: 0, type: "modifier", shape: "Cube")
        let built = await wait(8) { app.copies(of: 0) == 2 && app.objects.first?.parts.count == 2 }
        var notes: [String] = [], ok = built
        /// A press on `press` with `sel` selected selects `want` (nil: the selection stays).
        func press(_ name: String, _ sel: [[Int]], _ press: [Int], _ want: [Int]?) async {
            await select(sel)
            let got = app.pressSelection(obj: press[0], inst: press[1], vol: press[2])
            ok = ok && got == want
            notes.append("\(name) \(got.map { "\($0)" } ?? "kept")\(got == want ? "" : " (expected \(want.map { "\($0)" } ?? "kept"))")")
        }
        await press("second copy:", [], [0, 1, 0], [0, 1, -1])
        await press("the other copy selected:", [[0, 0, -1]], [0, 1, 0], [0, 1, -1])
        await press("whole object selected:", [[0, -1, -1]], [0, 1, 0], nil)
        await press("both objects selected:", [[0, -1, -1], [1, -1, -1]], [1, 0, 0], nil)
        await press("single copy:", [], [1, 0, 0], [1, -1, -1])
        await press("modifier:", [[0, -1, -1]], [0, 0, 1], [0, 0, 1])
        await press("part while the modifier is selected:", [[0, 0, 1]], [0, 0, 0], [0, 0, 0])
        check("t53-press", ok, notes.joined(separator: "; "))
        _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
        for _ in 0..<2 { _ = await app.run("object.add_shape", ["shape": "Cube"]) }   // t53-menus: two objects
        _ = await wait(10) { app.objects.count == 2 }
    }
}

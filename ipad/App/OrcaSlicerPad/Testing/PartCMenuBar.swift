import UIKit

/// The iPad's menu bar: every item of the app's own menus is in it, and an item acts on the window in use.
/// FLOW_ONLY=menubar. (That the bar draws them is seen from outside the app: UIKit shows it in another process.)
extension ScriptedFlow {
    static let menuBarSteps = ["menubar-items", "menubar-keys", "menubar-no-focus", "menubar-windows"]

    /// What the bar was built with last (MenuBarBuilder), read back from the system's builder.
    static var builtBar: [String: [UICommand]] = [:]

    static func partCMenuBar(_ vc: MainViewController) async {
        guard menuBarSteps.contains(where: { want($0) }) else { return }

        _ = await wait(6) { vc.presentedViewController == nil }
        func entries(_ e: [MenuSpec.Entry]) -> [MenuAction] {
            e.flatMap { x -> [MenuAction] in
                switch x {
                case .item(let a): return [a]
                case .submenu(_, let c): return entries(c)
                default: return []
                }
            }
        }
        func action(_ c: UICommand) -> MenuAction? { (c.propertyList as? String).flatMap(MenuAction.init(rawValue:)) }

        if want("menubar-items") {
            UIMainMenuSystem.shared.setNeedsRebuild()
            _ = await wait(5) { !builtBar.isEmpty }
            var notes: [String] = [], ok = !builtBar.isEmpty
            for g in MenuSpec.all + [MenuSpec.app] {
                let has = Set((builtBar[g.title] ?? []).compactMap(action)), missing = entries(g.items).filter { !has.contains($0) }
                ok = ok && missing.isEmpty
                notes.append("\(g.title) \(entries(g.items).count - missing.count)/\(entries(g.items).count)" + (missing.isEmpty ? "" : " missing \(missing.map(\.title))"))
            }
            check("menubar-items", ok, notes.joined(separator: ", "))
        }

        if want("menubar-keys") {
            // No key twice: UIKit would leave a whole menu out. A key the system holds: the item stays, without it.
            let all = builtBar.values.flatMap { MenuBarBuilder.keys(UIMenu(children: $0)) }
            let open = MenuAction.openProject.command() as? UIKeyCommand
            let key = open.map { MenuKey(input: $0.input ?? "", mods: $0.modifierFlags.rawValue) }
            let bare = key.map { !(MenuAction.openProject.command(taken: [$0]) is UIKeyCommand) } ?? false
            check("menubar-keys", all.count > 10 && Set(all).count == all.count && bare,
                  "\(all.count) keys, \(Set(all).count) different; Open Project's key taken: item without it \(bare)")
        }

        /// What a tap in the bar does: UIKit asks the first responder of the window in use, or that window, for the
        /// item's target. (sendAction(to: nil) would pass over the window's own answer.)
        func pick(_ a: MenuAction, _ w: UIWindow?) -> Bool {
            let c = a.command(), first = UIResponder.currentFirst
            let from: UIResponder? = (first as? UIView)?.window === w || (first as? UIViewController)?.view.window === w ? first ?? w : w
            guard let t = from?.target(forAction: c.action, withSender: c) else { return false }
            return UIApplication.shared.sendAction(c.action, to: t, from: c, for: nil)
        }
        if want("menubar-no-focus") {
            vc.win.tab = .prepare
            UIResponder.currentFirst?.resignFirstResponder()
            vc.view.window?.endEditing(true)
            let none = UIResponder.currentFirst.map { !($0 is UIView || $0 is UIViewController) || $0 is UIWindow } ?? true
            let target = vc.view.window?.target(forAction: MenuAction.switchView.command().action, withSender: MenuAction.switchView.command())
            _ = pick(.switchView, vc.view.window)
            let acts = await wait(3) { vc.win.tab == .preview }
            vc.win.tab = .prepare
            check("menubar-no-focus", none && target as AnyObject? === vc && acts, "nothing has the keyboard \(none); the window names its controller \(target as AnyObject? === vc); Preview opens \(acts)")
        }

        if want("menubar-windows") {
            func mains() -> [MainViewController] {
                UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows.compactMap { $0 as? MainWindow }.first?.main }
            }
            let before = mains().count
            vc.perform(.newWindow)
            let made = await wait(10) { mains().count == before + 1 }
            guard made, let two = mains().first(where: { $0 !== vc }) else { return check("menubar-windows", false, "no second window: \(mains().count)") }
            _ = await wait(5) { two.view.window?.isKeyWindow == true }
            var ok = true, notes: [String] = []
            for (n, w) in [("the second", two), ("the first", vc)] {
                let other = w === vc ? two : vc
                w.view.window?.makeKeyAndVisible(); _ = await wait(3) { w.view.window?.isKeyWindow == true }
                // Opening Preview starts a slice, and its end opens Preview too: the item would then switch back.
                try? await Task.sleep(for: .milliseconds(400))
                _ = await wait(30) { !vc.app.slice.isRunning }
                w.win.tab = .prepare; other.win.tab = .prepare
                try? await Task.sleep(for: .milliseconds(400))
                let sent = pick(.switchView, w.view.window)
                let acts = await wait(3) { w.win.tab == .preview }, still = other.win.tab == .prepare
                ok = ok && sent && acts && still
                notes.append("\(n) in use: it changes \(acts), the other stays \(still)")
            }
            // Recent files: each window answers for itself.
            let recent = MenuSpec.recentMenu().children.first as? UIDeferredMenuElement
            let own = recent.map { r in [vc, two].allSatisfy { $0.provider(for: r) != nil && $0.view.window?.provider(for: r) != nil } } ?? false
            vc.win.tab = .prepare
            if let s = two.view.window?.windowScene?.session { UIApplication.shared.requestSceneSessionDestruction(s, options: nil) }
            let gone = await wait(10) { mains().count == before }
            // The first window is still in the background here; with no window in front iPadOS suspends the app.
            if let s = vc.view.window?.windowScene, s.activationState != .foregroundActive {
                UIApplication.shared.activateSceneSession(for: UISceneSessionActivationRequest(session: s.session))
                _ = await wait(10) { s.activationState == .foregroundActive }
            }
            check("menubar-windows", ok && own, notes.joined(separator: "; ") + "; Recent files per window \(own); closed again \(gone)")
        }

    }
}

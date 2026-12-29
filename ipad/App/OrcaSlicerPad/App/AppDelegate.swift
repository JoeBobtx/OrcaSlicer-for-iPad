import UIKit

@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        UIApplication.shared.applicationSupportsShakeToEdit = false   // T76: undo is the three-finger swipe, not a shaken iPad
        let drive = DriveFolder()
        let engine = EngineFactory.makeEngine(drive: drive)
        let app = AppModel(engine: engine, drive: drive)
        if !ScriptedFlow.isRequested { drive.restore() }
        log("launch: \(engine.isMock ? "MockEngine" : "OrcaCore"), scripted flow \(ScriptedFlow.isRequested)")
        if let e = EngineFactory.startupError { app.report(e) }
        Task { await app.start() }
        Task { let n = await drive.removeOldWorkingCopies(); if n > 0 { log("launch: \(n) old working copies removed") } }
        configureMenuBar()
        return true
    }

    func application(_ application: UIApplication, configurationForConnecting session: UISceneSession,
                     options: UIScene.ConnectionOptions) -> UISceneConfiguration {
        let c = UISceneConfiguration(name: "Default", sessionRole: session.role)
        c.delegateClass = SceneDelegate.self
        return c
    }

    /// The iPad menu bar with Mac OrcaSlicer's menus (File, Edit, View, Calibration, Help) and shortcuts.
    private func configureMenuBar() {
        let config = UIMainMenuSystem.Configuration()
        config.newScenePreference = .removed      // our File ▸ New Window (⌘N is New Project, as on the Mac)
        config.documentPreference = .removed
        config.printingPreference = .removed
        config.findingPreference = .removed
        config.toolbarPreference = .removed
        config.sidebarPreference = .removed
        config.inspectorPreference = .removed
        config.textFormattingPreference = .removed
        UIMainMenuSystem.shared.setBuildConfiguration(config) { builder in
            MenuBarBuilder.build(builder)
        }
    }
}

enum MenuBarBuilder {
    /// The app's menus in the system's bar. UIKit drops a whole menu, without an error, when one key command in it has
    /// a key that is already in the bar: the system's own "Open…" (there because the app opens documents; ⌘O) took all
    /// of File with it. So File keeps only the system's Close Window, and an item whose key the system still holds
    /// (one the user picked, such as ⌘M) comes without its key.
    @MainActor static func build(_ b: UIMenuBuilder) {
        let ours: [UIMenu.Identifier] = [.about, .preferences, .edit, .view, .help]
        for id in ours { b.replaceChildren(ofMenu: id) { _ in [] } }
        b.remove(menu: .format)
        b.replaceChildren(ofMenu: .file) { $0.filter { ($0 as? UIMenu)?.identifier == .close } }
        let taken = Set((b.menu(for: .root).map(keys) ?? []))
        func made(_ e: [MenuSpec.Entry]) -> [UIMenuElement] { MenuSpec.elements(e, taken: taken) }
        b.replaceChildren(ofMenu: .about) { _ in made([.item(.about)]) }
        b.replaceChildren(ofMenu: .preferences) { _ in made([.item(.preferences), .item(.changeFolder)]) }
        b.replaceChildren(ofMenu: .file) { made(MenuSpec.file.items) + $0 }
        b.replaceChildren(ofMenu: .edit) { _ in made(MenuSpec.edit.items) }
        b.replaceChildren(ofMenu: .view) { _ in made(MenuSpec.view.items) }
        b.insertSibling(UIMenu(title: MenuSpec.calibration.title, identifier: calibration, children: made(MenuSpec.calibration.items)),
                        afterMenu: .view)
        b.insertChild(UIMenu(options: .displayInline, children: made(MenuSpec.window.items)), atStartOfMenu: .window)
        b.replaceChildren(ofMenu: .help) { _ in made(MenuSpec.help.items) }
        if ScriptedFlow.isRequested {
            let menus: [(String, UIMenu.Identifier)] = [("OrcaSlicer", .application), ("File", .file), ("Edit", .edit), ("View", .view),
                                                        ("Calibration", calibration), ("Window", .window), ("Help", .help)]
            for (title, id) in menus { ScriptedFlow.builtBar[title] = b.menu(for: id).map(commands) ?? [] }
        }
    }

    static let calibration = UIMenu.Identifier("dev.orcaslicerpad.menu.calibration")

    /// A menu's commands, its submenus' too.
    @MainActor static func commands(_ m: UIMenu) -> [UICommand] {
        m.children.flatMap { e in (e as? UIMenu).map(commands) ?? (e as? UICommand).map { [$0] } ?? [] }
    }

    @MainActor static func keys(_ m: UIMenu) -> [MenuKey] {
        commands(m).compactMap { c in
            (c as? UIKeyCommand).flatMap { k in k.input.map { MenuKey(input: $0.lowercased(), mods: k.modifierFlags.rawValue) } }
        }
    }
}

/// A key command's key, to compare.
struct MenuKey: Hashable { let input: String; let mods: Int }

/// The menu bar asks the responder chain of the window in use. When nothing in the window has the keyboard (a value was
/// typed and confirmed) that chain begins at the window itself, above the view controller that runs the menus, and every
/// item would be dimmed: the window hands them down.
final class MainWindow: UIWindow {
    weak var main: MainViewController?

    override func target(forAction action: Selector, withSender sender: Any?) -> Any? {
        if sender is UICommand, let main, main.canPerformAction(action, withSender: sender) { return main }
        return super.target(forAction: action, withSender: sender)
    }

    override func provider(for element: UIDeferredMenuElement) -> UIDeferredMenuElement.Provider? {
        element.identifier == MenuSpec.recentID ? main?.provider(for: element) : super.provider(for: element)
    }
}

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private weak var main: MainViewController?

    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions) {
        guard let ws = scene as? UIWindowScene, let app = AppModel.shared else { return }
        // Resizable windows and Stage Manager (also on an external display), all four
        // orientations, no full-screen requirement. ~600×500 pt minimum (UI-ADAPTATION.md):
        // narrower than portrait's 834 pt, so the compact layout covers small windows.
        ws.sizeRestrictions?.minimumSize = CGSize(width: 600, height: 500)
        // A file opened from Files goes to a window that is already there, not to a new scene of its own
        // (eight opens left eight hidden windows). As on the desktop, the running app opens it in its project.
        ws.activationConditions.canActivateForTargetContentIdentifierPredicate = NSPredicate(value: true)
        ws.activationConditions.prefersToActivateForTargetContentIdentifierPredicate = NSPredicate(value: true)
        log("scene: connected (\(UIApplication.shared.openSessions.count) session(s)\(options.urlContexts.isEmpty ? "" : ", with a file"))")
        let w = MainWindow(windowScene: ws)
        let vc = MainViewController(app: app)
        main = vc
        w.main = vc
        // The scripted flow wraps the window in a test frame that can narrow it (Testing/TestFrame.swift).
        w.rootViewController = ScriptedFlow.isRequested ? TestFrameController(content: vc) : vc
        w.makeKeyAndVisible()
        window = w
        vc.updateWindowTitle()
        if ScriptedFlow.isRequested && !ScriptedFlow.started { ScriptedFlow.start(vc) }
        if ScriptedFlow.handCheck && !ScriptedFlow.started { ScriptedFlow.startHandCheck(vc) }
        if DeviceRun.isRequested && !DeviceRun.started { DeviceRun.start(vc) }
        // Opened from Files ("Open in OrcaSlicer", a tap on a model or project).
        if !options.urlContexts.isEmpty { vc.openExternal(options.urlContexts.map(\.url)) }
    }

    /// A file handed to the running app (Files, Share sheet, another app).
    func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
        main?.openExternal(URLContexts.map(\.url))
    }

    func sceneDidBecomeActive(_ scene: UIScene) { main?.canvas.applyAppearance() }

    func sceneDidEnterBackground(_ scene: UIScene) { AppModel.shared?.backupForBackground() }

    /// The window's geometry changed (resize, rotation, display move). Layout itself follows the
    /// view's size; here the canvas learns about live Stage Manager resizing, so it keeps its
    /// drawable until the drag ends.
    func windowScene(_ windowScene: UIWindowScene, didUpdateEffectiveGeometry previousEffectiveGeometry: UIWindowScene.Geometry) {
        main?.canvas.isLiveResizing = windowScene.effectiveGeometry.isInteractivelyResizing
    }
}

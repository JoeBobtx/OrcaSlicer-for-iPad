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
    @MainActor static func build(_ b: UIMenuBuilder) {
        b.replaceChildren(ofMenu: .about) { _ in [MenuAction.about.command()] }
        b.replaceChildren(ofMenu: .preferences) { _ in [MenuAction.preferences.command(), MenuAction.changeFolder.command()] }
        b.insertChild(UIMenu(options: .displayInline, children: MenuSpec.elements(MenuSpec.file.items)), atStartOfMenu: .file)
        b.replaceChildren(ofMenu: .edit) { _ in MenuSpec.elements(MenuSpec.edit.items) }
        b.replaceChildren(ofMenu: .view) { _ in MenuSpec.elements(MenuSpec.view.items) }
        b.remove(menu: .format)
        b.insertSibling(MenuSpec.menu(MenuSpec.calibration, id: "calibration"), afterMenu: .view)
        b.insertChild(UIMenu(options: .displayInline, children: MenuSpec.elements(MenuSpec.window.items)), atStartOfMenu: .window)
        b.replaceChildren(ofMenu: .help) { _ in MenuSpec.elements(MenuSpec.help.items) }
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
        let w = UIWindow(windowScene: ws)
        let vc = MainViewController(app: app)
        main = vc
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

import UIKit

/// With two windows open (File > New Window) each keeps the tab it was given. iPadOS counts every scene's own window as
/// key, so the window in use is the one last touched, or last made key.
extension MainViewController {
    private static weak var lastUsed: MainViewController?

    func markActiveWindow() { if view.window != nil { Self.lastUsed = self } }

    #if DEBUG
    /// The scripted flow: every open window counts as on screen, where the Simulator shows one over all of the other.
    static var testAllOnScreen = false
    #endif

    /// The window's scene until iPadOS closes it: a closed window's controller can live on with its last state and tab.
    private var openScene: UIWindowScene? {
        guard let s = view.window?.windowScene, UIApplication.shared.connectedScenes.contains(s) else { return nil }
        return s
    }

    private var isOnScreen: Bool {
        guard let s = openScene else { return false }
        #if DEBUG
        if Self.testAllOnScreen { return true }
        #endif
        return s.activationState == .foregroundActive || s.activationState == .foregroundInactive
    }

    /// The last used window while it is on screen, else another one that is: never two at once, and a window that others
    /// cover (iPadOS puts it in the background) only when none is on screen.
    private static var active: MainViewController? {
        let open = all.filter { $0.openScene != nil }
        if let last = lastUsed, open.contains(last), last.isOnScreen || !open.contains(where: \.isOnScreen) { return last }
        return open.first(where: \.isOnScreen) ?? open.first
    }
    var isActiveWindow: Bool { Self.active === self }

    /// Opens a tab the app asks for (Prepare for a loaded model, Preview for a finished slice) in this window, unless
    /// another window on screen shows it already.
    func openTab(_ t: WindowModel.Tab) {
        guard win.tab != t, !Self.all.contains(where: { $0 !== self && $0.isOnScreen && $0.win.tab == t }) else { return }
        win.tab = t
    }

    private static let windows = NSHashTable<MainViewController>.weakObjects()
    private static var all: [MainViewController] { windows.allObjects }

    func watchActiveWindow() {
        Self.windows.add(self)
        view.addGestureRecognizer(TouchWatcher { [weak self] in self?.markActiveWindow() })
    }

    /// Sees each touch or click begin and never takes it.
    private final class TouchWatcher: UIGestureRecognizer {
        private let began: () -> Void
        init(_ began: @escaping () -> Void) {
            self.began = began
            super.init(target: nil, action: nil)
            cancelsTouchesInView = false; delaysTouchesBegan = false; delaysTouchesEnded = false
        }
        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { began(); state = .failed }
    }
}

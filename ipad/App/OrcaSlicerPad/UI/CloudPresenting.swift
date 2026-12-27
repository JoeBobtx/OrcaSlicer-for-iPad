import AuthenticationServices
import UIKit

/// Orca Cloud's sheets and dialogs, shown by the key window: the login web sheet, a third-party
/// sign-in session, the "synchronize your presets?" prompt and push conflicts.
extension MainViewController: ASWebAuthenticationPresentationContextProviding {
    private static var authSession: ASWebAuthenticationSession?
    private static var authEnded = Date.distantPast

    func observeCloud() {
        observeHelp()   // T43
        let cloud = app.cloud!
        cloud.$loginPage.removeDuplicates().sink { [weak self] in self?.showCloudLogin($0) }.store(in: &cloudBag)
        cloud.$thirdPartyLogin.removeDuplicates().sink { [weak self] in self?.thirdPartyLogin($0) }.store(in: &cloudBag)
        cloud.askSync.sink { [weak self] in Self.askSyncPending = true; self?.askCloudSync() }.store(in: &cloudBag)
        cloud.conflict.sink { [weak self] in self?.showCloudConflict($0) }.store(in: &cloudBag)
        cloud.confirmUploads.sink { [weak self] in self?.showCloudUploads($0) }.store(in: &cloudBag)
        cloud.openLink.sink { [weak self] url in if self?.isKeyWindow == true { UIApplication.shared.open(url) } }.store(in: &cloudBag)
        cloud.loginFailed.sink { [weak self] in self?.showLoginFailed($0) }.store(in: &cloudBag)
    }

    /// The window that shows cloud UI. Not `UIWindow.isKeyWindow`: while a sign-in session is up the
    /// app's window isn't key, and a dialog arriving then would be lost.
    private var isKeyWindow: Bool { isActiveWindow }

    private var cloudLoginNav: UINavigationController? {
        sequence(first: presentedViewController, next: { $0?.presentedViewController }).compactMap { $0 }
            .first { ($0 as? UINavigationController)?.viewControllers.first is CloudLoginController } as? UINavigationController
    }

    private func showCloudLogin(_ url: URL?) {
        if let url {
            guard isKeyWindow, cloudLoginNav == nil else { return }
            let nav = UINavigationController(rootViewController: CloudLoginController(app: app, url: url))
            nav.modalPresentationStyle = .formSheet
            nav.view.accessibilityIdentifier = "cloudLogin"
            topPresenter.present(nav, animated: true)
        } else if let nav = cloudLoginNav, !nav.isBeingDismissed {
            (nav.viewControllers.first as? CloudLoginController)?.finished = true
            nav.dismiss(animated: true)
        }
    }

    /// A third-party sign-in (Google, GitHub, Apple…). The provider redirects to the core's
    /// loopback, which finishes the login; `cloud_login {closed}` then closes this session.
    private func thirdPartyLogin(_ url: URL?) {
        if Self.authSession != nil { Self.authEnded = Date() }
        Self.authSession?.cancel()
        Self.authSession = nil
        guard let url, isKeyWindow else { return }
        let session = ASWebAuthenticationSession(url: url, callback: .customScheme("orcaslicerpad-login")) { [weak self] _, error in
            if (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin { log("third-party sign-in window closed") }
            // Any end (done, error, cancel): clear it, so the same URL can start a new session.
            DispatchQueue.main.async {
                Self.authEnded = Date()
                Self.authSession = nil
                if self?.app.cloud.thirdPartyLogin == url { self?.app.cloud.thirdPartyLogin = nil }
            }
        }
        session.presentationContextProvider = self
        Self.authSession = session
        session.start()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        view.window ?? ASPresentationAnchor()
    }

    /// A sign-in that failed (e.g. the code exchange): the session and the login sheet are closed,
    /// then this says why, with Try Again to reopen the login page.
    private func showLoginFailed(_ message: String) {
        guard isKeyWindow else { return }
        let a = UIAlertController(title: "Sign-in failed",
                                  message: message.isEmpty ? "Orca Cloud didn't complete the sign-in. Please try again." : message,
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "OK", style: .cancel))
        a.addAction(UIAlertAction(title: "Try Again", style: .default) { [weak self] _ in Task { await self?.app.cloud.logIn() } })
        a.view.accessibilityIdentifier = "cloudLoginFailed"
        // The system sign-in window and the login sheet are still closing: wait for them.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.presentWhenFree(a) }
    }

    /// After an online login, as the desktop asks (the answer starts or skips the preset sync).
    /// The post-login prompt is due and no window has shown it yet: a signed-in user is always asked.
    private static var askSyncPending = false

    private func askCloudSync(tries: Int = 60) {
        guard Self.askSyncPending else { return }
        // ask_sync can come before the `cloud` state that says signed in, or while another window
        // is in front: ask again shortly rather than drop it.
        guard isKeyWindow, app.cloud.loggedIn else {
            if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.askCloudSync(tries: tries - 1) } }
            return
        }
        Self.askSyncPending = false
        var text = "Do you want to synchronize your personal data from Orca Cloud?\nIt contains the following information:\n1. The Process presets\n2. The Filament presets\n3. The Printer presets"
        if app.cloud.downloadOnly { text += "\n\nDownload only is on: this iPad won't upload or delete presets in Orca Cloud (Preferences)." }
        let a = UIAlertController(title: "Orca Cloud", message: text, preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "No", style: .cancel) { [weak self] _ in Task { await self?.app.cloud.answerSync(false) } })
        a.addAction(UIAlertAction(title: "Yes", style: .default) { [weak self] _ in Task { await self?.app.cloud.answerSync(true) } })
        a.view.accessibilityIdentifier = "cloudAskSync"
        presentWhenFree(a) { [weak self] in   // dropped by UIKit: queue it again
            Self.askSyncPending = true
            self?.askCloudSync()
        }
    }

    /// A push conflict, with the desktop's two choices. Force push asks again first (the core doesn't).
    private func showCloudConflict(_ c: [String: Any]) {
        // One dialog at a time: a pass can report many conflicts; the rest wait on Home's card.
        guard isKeyWindow, !sequence(first: presentedViewController, next: { $0?.presentedViewController })
            .contains(where: { ["cloudConflict", "cloudForcePush"].contains($0?.view.accessibilityIdentifier) }) else { return }
        let id = JSON.string(c, "id"), name = JSON.string(c, "name")
        let a = UIAlertController(title: "Cloud sync conflict", message: JSON.string(c, "text"), preferredStyle: .alert)
        for action in (c["actions"] as? [String]) ?? ["pull", "force_push"] {
            switch action {
            case "pull": a.addAction(UIAlertAction(title: "Pull", style: .default) { [weak self] _ in Task { await self?.app.cloud.resolve(id, action: "pull") } })
            case "keep": a.addAction(UIAlertAction(title: "Keep", style: .default) { [weak self] _ in Task { await self?.app.cloud.resolve(id, action: "keep") } })
            case "delete": a.addAction(UIAlertAction(title: "Delete", style: .destructive) { [weak self] _ in Task { await self?.app.cloud.resolve(id, action: "pull") } })
            case "force_push":
                // The core refuses a force push under Download only: offer it only when uploads are allowed.
                let push = UIAlertAction(title: "Force push", style: .default) { [weak self] _ in self?.confirmForcePush(id, name) }
                push.isEnabled = !app.cloud.downloadOnly
                a.addAction(push)
                if app.cloud.downloadOnly { a.message = (a.message ?? "") + "\n\nForce push is off while Download only is on (Preferences)." }
            default: break
            }
        }
        a.addAction(UIAlertAction(title: "Later", style: .cancel))
        a.view.accessibilityIdentifier = "cloudConflict"
        presentWhenFree(a)
    }

    /// Before Download only turns off: what the account gets. The desktop has no such mode and no such list.
    private func showCloudUploads(_ p: [String: Any]) {
        guard isKeyWindow else { return }
        let cloud = app.cloud!
        cloud.uploadsShown = true
        let kinds = ["print": "Process", "filament": "Filament", "printer": "Printer"]
        func list(_ title: String, _ rows: [String]) -> String? {
            guard !rows.isEmpty else { return nil }
            let more = rows.count > 12 ? ["and \(rows.count - 12) more"] : []   // an alert's text scrolls, but not for pages
            return ([title] + rows.prefix(12) + more).joined(separator: "\n")
        }
        let up = JSON.array(p, "uploads").map { u in
            "\(kinds[JSON.string(u, "type")] ?? "Preset"): \(JSON.string(u, "name"))" + (JSON.bool(u, "new") ? " (new)" : "")
        }
        let text = [list("Uploaded to Orca Cloud:", up), list("Deleted from Orca Cloud:", JSON.array(p, "deletes").map { JSON.string($0, "name") }),
                    "If a preset is newer in Orca Cloud, you are asked before it is changed there."]
        let a = UIAlertController(title: "Turn off Download only?", message: text.compactMap { $0 }.joined(separator: "\n\n"), preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in Task { await cloud.finishTurnOff(false) } })
        a.addAction(UIAlertAction(title: "Turn Off", style: .default) { _ in Task { await cloud.finishTurnOff(true) } })
        a.view.accessibilityIdentifier = "cloudUploads"
        presentWhenFree(a) { Task { await cloud.finishTurnOff(false) } }
    }

    private func confirmForcePush(_ id: String, _ name: String) {
        let a = UIAlertController(title: "Resolve cloud sync conflict",
                                  message: "Force push will overwrite the cloud copy of preset \"\(name)\" with your local changes. Do you want to continue?",
                                  preferredStyle: .alert)
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        a.addAction(UIAlertAction(title: "Force push", style: .destructive) { [weak self] _ in Task { await self?.app.cloud.resolve(id, action: "force_push") } })
        a.view.accessibilityIdentifier = "cloudForcePush"
        presentWhenFree(a)
    }

    /// The prompt after login arrives while the login sheet is closing; UIKit drops a presentation
    /// on a controller being dismissed, so wait for it to finish (up to 3 s).
    /// `still`: whether `vc` is still wanted (a core question's sheet stops being wanted once it is answered); a wait or
    /// a retry never presents it after that.
    func presentWhenFree(_ vc: UIViewController, tries: Int = 15, still: (() -> Bool)? = nil, dropped: (() -> Void)? = nil) {
        if let still, !still() { return }
        let top = topPresenter
        let closing = cloudLoginNav.map { $0.isBeingDismissed || $0.presentingViewController == nil } ?? false
        // Also wait while a sign-in window is up or has just closed (its system UI is still leaving).
        let signingIn = Self.authSession != nil || Date().timeIntervalSince(Self.authEnded) < 0.8
        if (top.isBeingDismissed || top.isBeingPresented || Self.closingSheets.contains(top) || closing || cloudLoginNav != nil || signingIn) && tries > 0 {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.presentWhenFree(vc, tries: tries - 1, still: still, dropped: dropped) }
            return
        }
        // Shown once means never dropped: a dialog the user answered within the second below must
        // not come back (UIKit calls the completion only for a presentation that happened).
        final class Shown { var yes = false }
        let shown = Shown()
        top.present(vc, animated: true) { shown.yes = true }
        // UIKit drops a presentation onto a controller that is going away: try once more.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
            guard !shown.yes, vc.presentingViewController == nil, !vc.isBeingPresented, still?() ?? true else { return }
            if tries > 0 { self?.presentWhenFree(vc, tries: 0, still: still, dropped: dropped) } else { dropped?() }
        }
    }
}

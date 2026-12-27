import Combine
import Foundation

/// Orca Cloud on the iPad, as on the desktop: sign-in through the login page's `wx` bridge,
/// the "synchronize your presets?" prompt, Sync Presets, conflicts, subscribed bundles and
/// stealth mode. The core does the work (r4-core's contract); this holds the state the UI shows.
///
/// Never logged: the account name, handle and avatar, login page messages and redirect URLs.
@MainActor
final class CloudModel: ObservableObject {
    @Published private(set) var loggedIn = false
    @Published private(set) var stealth = false
    @Published private(set) var syncOn = false
    @Published private(set) var pullOnly = false
    @Published private(set) var name = ""
    @Published private(set) var account = ""
    @Published private(set) var avatar: URL?
    @Published private(set) var status: [String: Any] = [:]
    @Published private(set) var bundles: [[String: Any]] = []
    /// The last conflict the core reported (`cloud_conflict`), until it is resolved.
    @Published private(set) var lastConflict: [String: Any]?
    /// Set while the login sheet should be up (the core's page URL).
    @Published var loginPage: URL?
    /// A third-party sign-in to open in an ASWebAuthenticationSession; nil closes it.
    @Published var thirdPartyLogin: URL?
    /// The post-login prompt is due (`cloud_login {ask_sync}`).
    let askSync = PassthroughSubject<Void, Never>()
    /// A push conflict to show (`cloud_conflict`).
    let conflict = PassthroughSubject<[String: Any], Never>()
    /// Turning Download only off would send these (`cloud.pending_changes`): the key window lists them first.
    let confirmUploads = PassthroughSubject<[String: Any], Never>()
    /// The list is up and not answered: the switch shows off, Download only still holds.
    @Published private(set) var turningOffDownloadOnly = false
    /// Set by the window that shows the list.
    var uploadsShown = false
    /// A sign-in that ended without a login (`cloud_login {closed, logged_in: false, error}`).
    let loginFailed = PassthroughSubject<String, Never>()
    /// A plain link to open in the browser (`open_url` without a purpose).
    let openLink = PassthroughSubject<URL, Never>()

    /// Sync downloads only: no uploads and no deletes (`pull_only`). On by default in this round:
    /// the first test with the real account is pull-only until the user says otherwise.
    var downloadOnly: Bool {
        get { UserDefaults.standard.object(forKey: "CloudDownloadOnly") as? Bool ?? true }
        set {
            UserDefaults.standard.set(newValue, forKey: "CloudDownloadOnly")
            objectWillChange.send()
            Task { await applyDownloadOnly() }
        }
    }

    private let engine: Engine
    private let report: (Error) -> Void
    #if DEBUG
    /// The scripted flow drives third-party sign-ins itself: no browser window.
    static var testSuppressBrowser = false
    #endif

    init(engine: Engine, report: @escaping (Error) -> Void) {
        self.engine = engine
        self.report = report
    }

    var phase: String { JSON.string(status, "phase", "idle") }
    /// A pass is under way. (`running` stays true while the core's sync thread is alive.)
    var syncing: Bool { phase != "idle" }
    var conflicts: [[String: Any]] { JSON.array(status, "conflicts") }
    var initials: String {
        let parts = (name.isEmpty ? account : name).split(separator: " ").prefix(2)
        return parts.compactMap { $0.first.map(String.init) }.joined().uppercased()
    }

    // MARK: State

    /// cloud.state, the sync status and the bundles. Quietly does nothing on a core without Orca Cloud.
    func refresh() async {
        guard let s = try? await engine.call(Cmd.cloudState) else { return }
        apply(s)
        await applyDownloadOnly()
        if let st = try? await engine.call(Cmd.cloudSyncStatus) { status = st }
        if loggedIn, let b = try? await engine.call(Cmd.cloudBundles) { bundles = JSON.array(b, "bundles") }
    }

    func apply(_ s: [String: Any]) {
        loggedIn = JSON.bool(s, "logged_in")
        stealth = JSON.bool(s, "stealth")
        syncOn = JSON.bool(s, "sync")
        pullOnly = JSON.bool(s, "pull_only")
        name = JSON.string(s, "name")
        account = JSON.string(s, "account")
        avatar = URL(string: JSON.string(s, "avatar")).flatMap { ["http", "https"].contains($0.scheme ?? "") ? $0 : nil }
        if !loggedIn { bundles = []; lastConflict = nil; status = [:] }   // also an expired login or a 401 (core: `cloud` signed out)
    }

    /// The cloud events; true when handled.
    func handle(_ e: EngineEvent) -> Bool {
        let d = e.data
        switch e.kind {
        case EventKind.cloud:
            apply(d)
            if loggedIn { Task { await refreshBundles() } }
        case EventKind.cloudLogin:
            if JSON.bool(d, "open") { Task { await logIn() } }
            if JSON.bool(d, "closed") {
                // The sign-in window goes first, then the sheet it may be presented from.
                let hadSession = thirdPartyLogin != nil
                thirdPartyLogin = nil
                if hadSession {
                    Task { try? await Task.sleep(for: .milliseconds(400)); loginPage = nil }
                } else {
                    loginPage = nil
                }
                // A failed code exchange: the sheets close, then the presenter shows why (with Try Again).
                let error = JSON.string(d, "error")
                if !JSON.bool(d, "logged_in"), !error.isEmpty { loginFailed.send(Engine.logSafe(error)) }
            }
            if JSON.bool(d, "ask_sync") { askSync.send() }
        case EventKind.openURL:
            guard let url = URL(string: JSON.string(d, "url")), ["http", "https"].contains(url.scheme ?? "") else { break }
            #if DEBUG
            if Self.testSuppressBrowser { break }
            #endif
            if JSON.string(d, "purpose") == "login" {
                thirdPartyLogin = nil   // a retry of the same URL must still start a session
                thirdPartyLogin = url
            } else { openLink.send(url) }
        case EventKind.cloudSync: status = d
        case EventKind.cloudConflict:
            guard loggedIn else { break }   // a late event after sign-out: nothing to resolve any more
            lastConflict = d
            conflict.send(d)
        case EventKind.cloudBundles: bundles = JSON.array(d, "bundles")
        default: return false
        }
        return true
    }

    /// Download only goes to the core at launch and on every toggle, whether or not sync is on,
    /// so it never depends on the post-login prompt being answered.
    func applyDownloadOnly() async {
        if let s = try? await engine.call(Cmd.cloudSetPullOnly, ["enabled": downloadOnly]) { apply(s) }
    }

    /// The Download only switch. Off first lists what would be uploaded and deleted in the account, if anything.
    func requestDownloadOnly(_ on: Bool) async {
        guard !on, downloadOnly, loggedIn else { return await setDownloadOnly(on) }
        guard !turningOffDownloadOnly else { return }
        turningOffDownloadOnly = true
        do {
            let p = try await engine.call(Cmd.cloudPendingChanges)
            if JSON.array(p, "uploads").isEmpty && JSON.array(p, "deletes").isEmpty { return await finishTurnOff(true) }
            uploadsShown = false
            confirmUploads.send(p)
            if !uploadsShown { await finishTurnOff(false) }   // no window to ask in: nothing changes
        } catch {
            report(error)
            await finishTurnOff(false)
        }
    }

    /// The answer to the list of uploads and deletes.
    func finishTurnOff(_ yes: Bool) async {
        if yes { await setDownloadOnly(false) }
        turningOffDownloadOnly = false
    }

    private func setDownloadOnly(_ on: Bool) async {
        downloadOnly = on
        if syncOn { await answerSync(true) }   // applies to the running sync
    }

    // MARK: Sign-in

    /// Log in: the core's login page in the web sheet.
    func logIn() async {
        guard !loggedIn, loginPage == nil else { return }
        do {
            let r = try await engine.call(Cmd.cloudLoginStart)
            loginPage = URL(string: JSON.string(r, "url"))
        } catch { report(error) }
    }

    /// A message the page posted through `window.wx.postMessage`: the scripts to run in the page.
    func pageMessage(_ message: String) async -> (scripts: [String], closed: Bool) {
        do {
            let r = try await engine.call(Cmd.cloudLoginMessage, ["message": message])
            let closed = JSON.bool(r, "closed")
            if closed { loginPage = nil }
            return ((r["scripts"] as? [String]) ?? [], closed)
        } catch {
            report(error)
            return ([], false)
        }
    }

    /// The user closed the sheet: end the session (a late redirect then fails the state check).
    func cancelLogin() async {
        loginPage = nil
        thirdPartyLogin = nil
        if let s = try? await engine.call(Cmd.cloudLoginCancel) { apply(s) }
    }

    func logOut() async {
        do { apply(try await engine.call(Cmd.cloudLogout)) } catch { report(error) }
        status = (try? await engine.call(Cmd.cloudSyncStatus)) ?? [:]
    }

    // MARK: Sync

    /// The answer to "Do you want to synchronize your personal data from Orca Cloud?".
    func answerSync(_ yes: Bool) async {
        do { apply(try await engine.call(Cmd.cloudSetSync, ["enabled": yes, "pull_only": downloadOnly])) } catch { report(error) }
    }

    /// File ▸ Sync Presets: pull and apply the latest presets.
    func syncPresets() async {
        if !syncOn { await applyDownloadOnly() }   // never a sync without the Download only value
        do { status = try await engine.call(Cmd.cloudSyncPull) } catch { report(error) }
    }

    func pushNow() async {
        do { status = try await engine.call(Cmd.cloudSyncPush) } catch { report(error) }
    }

    /// A conflict's answer: "pull" (or "delete") takes the cloud copy, "force_push" overwrites it,
    /// "keep" (Download only) leaves this iPad's version until the cloud copy changes again.
    func resolve(_ id: String, action: String) async {
        let rawID: Any = Int(id).map { $0 as Any } ?? id   // the core's conflict ids are numbers, the mock's strings
        // {done: false}: a stale id, or the action did not finish; the conflict stays on screen.
        var done = false
        do { done = JSON.bool(try await engine.call(Cmd.cloudConflict, ["id": rawID, "action": action]), "done") } catch { report(error); return }
        if done {
            if JSON.string(lastConflict, "id") == id { lastConflict = nil }
        } else {
            report(EngineError(kind: "Orca Cloud", message: "The conflict was not resolved. Try again after the next sync.", command: Cmd.cloudConflict))
        }
        if let st = try? await engine.call(Cmd.cloudSyncStatus) { status = st }
    }

    func setStealth(_ on: Bool) async {
        do { apply(try await engine.call(Cmd.cloudSetStealth, ["enabled": on])) } catch { report(error) }
    }

    // MARK: Subscribed bundles

    func refreshBundles() async {
        if let b = try? await engine.call(Cmd.cloudBundles) { bundles = JSON.array(b, "bundles") }
    }

    func checkBundles() async {
        do { bundles = JSON.array(try await engine.call(Cmd.cloudBundleCheck), "bundles") } catch { report(error) }
    }

    func updateBundle(_ id: String) async {
        do { bundles = JSON.array(try await engine.call(Cmd.cloudBundleUpdate, ["id": id]), "bundles") } catch { report(error) }
    }

    func unsubscribe(_ id: String) async {
        do { bundles = JSON.array(try await engine.call(Cmd.cloudBundleUnsubscribe, ["id": id]), "bundles") } catch { report(error) }
    }
}

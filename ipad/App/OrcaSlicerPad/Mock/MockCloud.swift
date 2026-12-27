import Foundation

/// The mock engine's Orca Cloud (r4-core's contract): sign-in through the `wx` bridge on a local
/// page (never the real cloud), sync with a pull, a push that meets one conflict, pull-only mode,
/// subscribed bundles, stealth mode. Everything stays in the process.
final class MockCloud {
    struct Hooks {
        let emit: (String, [String: Any]) -> Void
        let presetsState: () -> [String: Any]
        let addUserPreset: (_ type: String, _ name: String) -> Void
        let removeUserPreset: (_ type: String, _ name: String) -> Void
    }

    private let hooks: Hooks
    private var loggedIn = false, stealth = false, sync = false, pullOnly = true   // pull-only by default, as the core
    private var phase = "idle", pulled = 0, pushed = 0, deleted = 0, skippedPush = 0, skippedDelete = 0
    private var lastPull: Int?, lastPush: Int?
    private var conflicts: [[String: Any]] = []
    private var pulledPresets: [(String, String)] = []
    private var conflictShown = false
    private var bundles: [[String: Any]] = [[
        "id": "mock-bundle", "name": "Mock Bundle", "version": "1.0", "author": "Mock", "description": "A subscribed bundle from the mock cloud.",
        "updated_time": 1_794_000_000, "update_available": true, "not_found": false, "unauthorized": false,
        "printers": [] as [String], "filaments": ["Mock Bundle PLA"], "prints": [] as [String], "url": "",
    ]]
    /// What the mock cloud holds for the account: pulled as user presets.
    static let cloudPresets = [("printer", "Cloud Printer @Mock"), ("filament", "Cloud PLA @Mock"), ("print", "0.20mm Cloud @Mock")]

    init(hooks: Hooks) { self.hooks = hooks }

    /// The login page: a local page that talks through `window.wx.postMessage`, as the real one does.
    static let loginPage = "data:text/html;charset=utf-8," + """
        <html><head><meta name="viewport" content="width=device-width"></head>
        <body style="font:17px -apple-system;padding:48px 24px;text-align:center">
        <h2>Mock Orca Cloud</h2><p style="color:#666">The mock engine signs in without any network.</p>
        <button id="mock-login" style="font-size:17px;padding:10px 20px"
         onclick="window.wx.postMessage(JSON.stringify({command:'user_login',data:{code:'mock',state:'mock'}}))">Log in as Mock User</button>
        <p><button id="mock-login-fail" style="font-size:15px"
         onclick="window.wx.postMessage(JSON.stringify({command:'user_login',data:{code:'fail',state:'mock'}}))">Try a refused sign-in</button></p>
        <script>window.wx.postMessage(JSON.stringify({command:'get_login_cmd'}))</script>
        </body></html>
        """.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!

    func state() -> [String: Any] {
        var s: [String: Any] = ["logged_in": loggedIn, "stealth": stealth, "sync": sync, "pull_only": pullOnly, "local_only": true]
        if loggedIn { s["name"] = "Mock User"; s["account"] = "mockuser"; s["avatar"] = "" }
        return s
    }

    func status() -> [String: Any] {
        var s: [String: Any] = ["logged_in": loggedIn, "enabled": sync, "pull_only": pullOnly, "running": phase != "idle", "phase": phase,
                                "pulled": pulled, "pushed": pushed, "deleted": deleted, "skipped_push": skippedPush,
                                "skipped_delete": skippedDelete, "conflicts": conflicts]
        if let lastPull { s["last_pull"] = lastPull }
        if let lastPush { s["last_push"] = lastPush }
        return s
    }

    func handle(_ cmd: String, _ a: [String: Any]) throws -> [String: Any] {
        func usage(_ m: String) -> NSError { MockEngine.error(.usage, m, command: cmd) }
        switch cmd {
        case Cmd.cloudState: return state()
        case Cmd.cloudLoginStart:
            if stealth { throw usage("Stealth mode is on") }
            if loggedIn { throw usage("Already logged in") }
            return ["url": Self.loginPage, "title": "Login"]
        case Cmd.cloudLoginMessage:
            let msg = (try? JSONSerialization.jsonObject(with: Data(JSON.string(a, "message").utf8))) as? [String: Any] ?? [:]
            switch JSON.string(msg, "command") {
            case "get_login_cmd":
                return ["scripts": ["window.mockLoginConfig = {action: 'login_config'};"], "closed": false]
            case "user_login":
                if JSON.string(JSON.dict(msg, "data"), "code") == "fail" {   // a refused code exchange
                    later { self.hooks.emit(EventKind.cloudLogin, ["closed": true, "logged_in": false,
                                                                   "error": "The sign-in code was refused (HTTP 400). Please try again."]) }
                } else {
                    later { self.logIn() }
                }
                return ["scripts": [] as [String], "closed": true]
            case "thirdparty_login":
                later { self.hooks.emit(EventKind.toast, ["text": "Third-party sign-in needs the real core."]) }
                return ["scripts": [] as [String], "closed": false]
            default: return ["scripts": [] as [String], "closed": false]
            }
        case Cmd.cloudLoginCallback: return ["ok": false]
        case Cmd.cloudLoginCancel: return state()
        case Cmd.cloudLogout:
            guard loggedIn else { return state() }
            loggedIn = false; sync = false; conflicts = []
            // Back to the default preset folder: the account's presets are no longer loaded.
            for (type, name) in pulledPresets { hooks.removeUserPreset(type, name) }
            pulledPresets = []
            later { self.hooks.emit(EventKind.cloud, self.state()); self.hooks.emit(EventKind.presets, self.hooks.presetsState()) }
            return state()
        case Cmd.cloudSetPullOnly:
            pullOnly = JSON.bool(a, "enabled")
            later { self.hooks.emit(EventKind.cloud, self.state()) }
            return state()
        case Cmd.cloudSetStealth:
            stealth = JSON.bool(a, "enabled")
            if stealth { sync = false }
            later { self.hooks.emit(EventKind.cloud, self.state()) }
            return state()
        case Cmd.cloudSetSync:
            guard loggedIn else { throw usage("Not logged in") }
            sync = JSON.bool(a, "enabled")
            if a["pull_only"] != nil { pullOnly = JSON.bool(a, "pull_only") }
            later { self.hooks.emit(EventKind.cloud, self.state()) }
            if sync { pull() }
            return state()
        case Cmd.cloudSyncPull, "cloud.sync":
            guard loggedIn, !stealth else { throw usage("Not logged in") }
            pull()
            return status()
        case Cmd.cloudSyncPush:
            guard loggedIn, sync else { throw usage("Sync is off") }
            push()
            return status()
        case Cmd.cloudSyncStatus: return status()
        case Cmd.cloudPendingChanges:   // what Download only held back
            let up: [[String: Any]] = loggedIn && pullOnly ? [["type": "filament", "name": "Cloud PLA @Mock", "new": false]] : []
            return ["uploads": up, "deletes": [] as [Any]]
        case Cmd.cloudConflict:
            let id = JSON.string(a, "id"), action = JSON.string(a, "action")
            guard conflicts.contains(where: { JSON.string($0, "id") == id }) else { return ["done": false] }   // as the core: a stale id
            conflicts.removeAll { JSON.string($0, "id") == id }
            if action == "force_push" {
                if pullOnly { throw usage("Force push writes to your Orca Cloud account: turn off Download only first") }   // as the core
                pushed += 1; lastPush = Int(Date().timeIntervalSince1970)
            }
            later { self.hooks.emit(EventKind.cloudSync, self.status()) }
            return ["done": true]
        case Cmd.cloudBundles, Cmd.cloudBundleCheck:
            guard loggedIn else { return ["bundles": [] as [Any]] }
            return ["bundles": bundles]
        case Cmd.cloudBundleUpdate:
            let id = JSON.string(a, "id")
            if let i = bundles.firstIndex(where: { JSON.string($0, "id") == id }) {
                bundles[i]["version"] = "1.1"; bundles[i]["update_available"] = false
            }
            later { self.hooks.emit(EventKind.cloudBundles, ["bundles": self.bundles]) }
            return ["bundles": bundles]
        case Cmd.cloudBundleUnsubscribe:
            if pullOnly { throw usage("Unsubscribing changes your Orca Cloud account: turn off Download only first") }   // as the core
            bundles.removeAll { JSON.string($0, "id") == JSON.string(a, "id") }
            later { self.hooks.emit(EventKind.cloudBundles, ["bundles": self.bundles]) }
            return ["bundles": bundles]
        case "cloud.debug_expire":   // mock only: an expired login, as the core reports it (`cloud` signed out)
            guard loggedIn else { return state() }
            loggedIn = false; sync = false; conflicts = []
            for (type, name) in pulledPresets { hooks.removeUserPreset(type, name) }
            pulledPresets = []
            later { self.hooks.emit(EventKind.cloud, self.state()); self.hooks.emit(EventKind.presets, self.hooks.presetsState()) }
            return state()
        case Cmd.cloudSetEndpoints:
            return ["api": "http://127.0.0.1/mock", "auth": "http://127.0.0.1/mock", "cloud": "http://127.0.0.1/mock", "local_only": true]
        default: throw usage("unknown command \(cmd)")
        }
    }

    private func logIn() {
        loggedIn = true
        hooks.emit(EventKind.cloud, state())
        hooks.emit(EventKind.cloudLogin, ["closed": true, "logged_in": true])
        hooks.emit(EventKind.presets, hooks.presetsState())
        hooks.emit(EventKind.cloudLogin, ["ask_sync": true])
    }

    /// The desktop's sync thread start: deletes due, then the pull, which adds the account's presets.
    private func pull() {
        phase = "pulling"
        hooks.emit(EventKind.cloudSync, status())
        later(0.4) {
            for p in Self.cloudPresets where !self.pulledPresets.contains(where: { $0 == p }) {
                self.hooks.addUserPreset(p.0, p.1)
                self.pulledPresets.append(p)
                self.pulled += 1
            }
            self.lastPull = Int(Date().timeIntervalSince1970)
            self.phase = "idle"
            self.hooks.emit(EventKind.presets, self.hooks.presetsState())
            self.hooks.emit(EventKind.cloudSync, self.status())
        }
    }

    /// A push pass: the first one meets a newer cloud copy of a pulled preset (code −1).
    private func push() {
        if pullOnly { skippedPush += 1; later { self.hooks.emit(EventKind.cloudSync, self.status()) }; return }
        phase = "pushing"
        later(0.3) {
            self.pushed += 1
            self.lastPush = Int(Date().timeIntervalSince1970)
            self.phase = "idle"
            if !self.conflictShown, let p = self.pulledPresets.last {
                self.conflictShown = true
                let c: [String: Any] = ["id": "mock-conflict-1", "code": -1, "name": p.1,
                                        "text": "The cloud has a newer version of preset \"\(p.1)\".",
                                        "actions": ["pull", "force_push"]]
                self.conflicts.append(c)
                self.hooks.emit(EventKind.cloudConflict, c)
            }
            self.hooks.emit(EventKind.cloudSync, self.status())
        }
    }

    private func later(_ seconds: Double = 0.05, _ f: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: f)
    }
}

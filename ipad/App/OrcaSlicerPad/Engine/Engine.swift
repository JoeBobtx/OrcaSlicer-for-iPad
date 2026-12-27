import Combine
import Foundation

/// One event from the core (OCEngine.onEvent), delivered on the main queue.
struct EngineEvent {
    let kind: String
    let data: [String: Any]
}

/// A failed command as the UI shows it: the kind (from OCErrorCode) plus the core's message.
struct EngineError: LocalizedError {
    let kind: String
    let message: String
    let command: String?
    let cxxType: String?
    let code: Int

    init(kind: String, message: String, command: String? = nil, cxxType: String? = nil, code: Int = 0) {
        self.kind = kind
        self.message = message
        self.command = command
        self.cxxType = cxxType
        self.code = code
    }

    /// Maps an NSError from the bridge (OCErrorDomain) or anything else Swift throws.
    init(_ error: Error, command: String? = nil) {
        if let e = error as? EngineError { self = e; return }
        let ns = error as NSError
        let info = ns.userInfo
        let cmd = (info[OCErrorCommandKey] as? String) ?? command
        let cxx = info[OCErrorCxxTypeKey] as? String
        if ns.domain == OCErrorDomain {
            self.init(kind: EngineError.kindName(ns.code), message: ns.localizedDescription,
                      command: cmd, cxxType: cxx, code: ns.code)
        } else {
            self.init(kind: "Error", message: ns.localizedDescription, command: cmd, cxxType: cxx, code: ns.code)
        }
    }

    var isCanceled: Bool { kind == EngineError.kindName(OCError.Code.canceled.rawValue) }
    var errorDescription: String? { message }

    static func kindName(_ code: Int) -> String {
        switch OCError.Code(rawValue: code) {
        case .usage: return "Usage error"
        case .invalidConfig: return "Invalid configuration"
        case .IO: return "File error"
        case .slicing: return "Slicing error"
        case .canceled: return "Canceled"
        case .outOfMemory: return "Out of memory"
        case .internal: return "Internal error"
        default: return "Error"
        }
    }
}

/// Swift face of OCEngine: async `call`, a multicast event stream (one engine, many windows),
/// and JSON helpers. Everything runs on the main actor; the core does its work on its own queue.
@MainActor
final class Engine {
    let core: any OCEngine
    let isMock: Bool
    private var subscribers: [UUID: (EngineEvent) -> Void] = [:]
    /// The name of each command that finished without an error, on whatever thread it finished
    /// (the preset mirror listens).
    let completed = PassthroughSubject<String, Never>()

    init(core: any OCEngine, isMock: Bool) {
        self.core = core
        self.isMock = isMock
        core.onEvent = { [weak self] kind, data in
            // The contract says main queue; hop anyway so a stray background event cannot race the UI.
            if Thread.isMainThread {
                MainActor.assumeIsolated { self?.dispatch(EngineEvent(kind: kind, data: data)) }
            } else {
                DispatchQueue.main.async { self?.dispatch(EngineEvent(kind: kind, data: data)) }
            }
        }
    }

    /// Runs a command on the core's engine queue. Errors arrive as EngineError (never a crash).
    /// Scripted flow only: sees every command and its arguments before it runs (a step checks what a key sent).
    var callObserver: ((String, [String: Any]) -> Void)?

    func call(_ command: String, _ args: [String: Any] = [:]) async throws -> [String: Any] {
        callObserver?(command, args)
        log("call \(command) \(args.isEmpty ? "" : String(describing: Self.logSafe(args)).prefix(160))")
        let core = self.core
        do {
            let result: [String: Any] = try await withCheckedThrowingContinuation { cont in
                core.call(command, args: args) { result, error in
                    if let error { cont.resume(throwing: error) } else { cont.resume(returning: result ?? [:]) }
                }
            }
            completed.send(command)
            return result
        } catch {
            let e = EngineError(error, command: command)
            log("error \(command): \(e.kind): \(Self.logSafe(e.message))")
            throw e
        }
    }

    /// Fire-and-forget form for UI actions: errors go to the given handler (the alert path).
    func send(_ command: String, _ args: [String: Any] = [:], onError: @escaping (EngineError) -> Void) {
        Task { @MainActor in
            do { _ = try await call(command, args) } catch { onError(EngineError(error, command: command)) }
        }
    }

    func translate(_ text: String) -> String { core.translate(text, context: nil) }

    // MARK: Events

    final class Subscription {
        fileprivate let cancel: () -> Void
        fileprivate init(cancel: @escaping () -> Void) { self.cancel = cancel }
        deinit { cancel() }
    }

    /// Registers an event handler; it stays registered while the returned token lives.
    func subscribe(_ handler: @escaping (EngineEvent) -> Void) -> Subscription {
        let id = UUID()
        subscribers[id] = handler
        return Subscription { [weak self] in
            Task { @MainActor in self?.subscribers[id] = nil }
        }
    }

    private func dispatch(_ event: EngineEvent) {
        if event.kind != EventKind.redraw && event.kind != EventKind.progress && event.kind != EventKind.slice {
            log("event \(event.kind)")
        }
        for handler in subscribers.values { handler(event) }
    }
}

/// The round-5 question methods (`@optional` in round 5's OrcaCore.h, which this branch does not
/// carry yet): declared here so `(engine.core as AnyObject).setAnswersQuestions?(…)` resolves on
/// any engine, and is a no-op on one without them.
@objc protocol OCQuestionAnswering {
    @objc optional func setAnswersQuestions(_ on: Bool)
    @objc optional func answerQuestion(_ questionId: Int, answer: [String: Any]) -> Bool
}

/// Small JSON accessors, tolerant of NSNumber/Int/Double and of the array-in-a-dictionary wrapping
/// the ObjC API needs (results are always dictionaries).
enum JSON {
    static func string(_ d: [String: Any]?, _ k: String, _ def: String = "") -> String {
        if let s = d?[k] as? String { return s }
        if let n = d?[k] as? NSNumber { return n.stringValue }
        return def
    }
    static func int(_ d: [String: Any]?, _ k: String, _ def: Int = 0) -> Int {
        (d?[k] as? NSNumber)?.intValue ?? (d?[k] as? Int) ?? def
    }
    static func double(_ d: [String: Any]?, _ k: String, _ def: Double = 0) -> Double {
        (d?[k] as? NSNumber)?.doubleValue ?? (d?[k] as? Double) ?? def
    }
    static func bool(_ d: [String: Any]?, _ k: String, _ def: Bool = false) -> Bool {
        (d?[k] as? NSNumber)?.boolValue ?? (d?[k] as? Bool) ?? def
    }
    static func dict(_ d: [String: Any]?, _ k: String) -> [String: Any] { d?[k] as? [String: Any] ?? [:] }
    static func array(_ d: [String: Any]?, _ k: String) -> [[String: Any]] { d?[k] as? [[String: Any]] ?? [] }
    static func doubles(_ d: [String: Any]?, _ k: String) -> [Double] {
        (d?[k] as? [Any])?.compactMap { ($0 as? NSNumber)?.doubleValue } ?? []
    }
    /// A list result: the core wraps arrays as {key: [...]}; accept the usual keys.
    static func list(_ d: [String: Any], keys: [String] = ["presets", "items", "result", "list"]) -> [[String: Any]] {
        for k in keys { if let a = d[k] as? [[String: Any]] { return a } }
        return []
    }
}

/// To stderr, unbuffered: the scripted flow's console file must keep every line even when the
/// app is terminated (stdout to a file is block-buffered and was lost).
extension Engine {
    /// Args as they may be logged: API keys, passwords, users, tokens and printer addresses never
    /// reach the console. A value is redacted when its arg name is sensitive, or when the arg
    /// `key` names a sensitive option (`printhost.set` / `config.set {key, value}`).
    static func logSafe(_ args: [String: Any]) -> [String: Any] {
        func sensitive(_ k: String) -> Bool {
            let k = k.lowercased()
            return ["apikey", "password", "user", "token", "secret", "host", "message", "url", "code"].contains { k.contains($0) }
        }
        var out = args
        for k in args.keys where sensitive(k) { out[k] = "<redacted>" }
        if let key = args["key"] as? String, sensitive(key), args["value"] != nil { out["value"] = "<redacted>" }
        return out
    }

    /// A core message as it may be logged: URLs, IPv4 and bracketed IPv6 addresses, local-network
    /// names and any host name followed by a port removed.
    static func logSafe(_ message: String) -> String {
        message.replacingOccurrences(of: #"[a-zA-Z][a-zA-Z0-9+.-]*://[^\s"']+"#, with: "<url>", options: .regularExpression)
            .replacingOccurrences(of: #"\b\d{1,3}(\.\d{1,3}){3}(:\d+)?\b"#, with: "<address>", options: .regularExpression)
            .replacingOccurrences(of: #"\[[0-9a-fA-F:.%a-zA-Z]*:[0-9a-fA-F:.%a-zA-Z]*\](:\d+)?"#, with: "<address>", options: .regularExpression)
            // Bare names on the local network (mDNS and router names), with or without a port.
            .replacingOccurrences(of: #"\b[a-zA-Z0-9][a-zA-Z0-9-]*(\.[a-zA-Z0-9-]+)*\.(home\.arpa|local|lan|home|internal|localdomain|intranet)\b(:\d+)?"#,
                                  with: "<host>", options: [.regularExpression, .caseInsensitive])
            // Any other name followed by a port ("my-printer:7125", "printer.example.com:80").
            .replacingOccurrences(of: #"\b[a-zA-Z][a-zA-Z0-9-]*(\.[a-zA-Z0-9-]+)*:\d{2,5}\b"#, with: "<host>", options: .regularExpression)
    }
}

func log(_ message: String) {
    FileHandle.standardError.write(Data("[orca] \(message)\n".utf8))
}

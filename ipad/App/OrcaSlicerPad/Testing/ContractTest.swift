import UIKit

/// The app↔core contract test (round 5a, item N). Each case is a call the app makes, with the
/// arguments the app sends, and the reply keys the app reads (taken from the app's code, not from
/// the core). It runs in the scripted flow against whichever engine is up: on the real core it
/// says where the app and the core disagree; on the mock it proves the mock replies in the same
/// shape, so a test that passes on the mock means something.
///
/// Key paths: `a.b` (nested), `list[].key` (every element, up to 3), `map.*.key` (every value of a
/// dictionary, up to 3). A type suffix checks the value: `:s` string, `:n` number, `:b` bool,
/// `:a` array, `:o` object, `:x` any. A trailing `?` marks a key the app reads with a default:
/// it may be absent, but when present it must have the type.
@MainActor
enum Contract {
    struct Case {
        let cmd: String
        var args: [String: Any] = [:]
        let reads: [String]
    }

    struct Outcome {
        var failures: [String] = []
        var passed: [String] = []
        var unchecked = 0
        mutating func add(_ name: String, _ problems: [String]) {
            if problems.isEmpty { passed.append(name) } else { failures.append("\(name): \(problems.joined(separator: ", "))") }
        }
        var ok: Bool { failures.isEmpty && !passed.isEmpty }
        var detail: String {
            failures.isEmpty ? "\(passed.count) checked: \(passed.joined(separator: ", "))\(unchecked > 0 ? " (\(unchecked) path(s) on empty lists)" : "")"
                : "\(failures.count) of \(failures.count + passed.count) disagree: \(failures.joined(separator: "; "))"
        }
    }

    // MARK: Events, recorded from the start of the flow (the last payload of each kind)

    private(set) static var events: [String: [String: Any]] = [:]
    private static var token: Engine.Subscription?

    static func record(_ engine: Engine) {
        token = engine.subscribe { e in
            switch e.kind {
            case EventKind.slice: events["slice:" + JSON.string(e.data, "state")] = e.data
            case EventKind.ask: events["ask:" + JSON.string(e.data, "kind")] = e.data
            case EventKind.uploadQueue:
                events[e.kind] = e.data
                // Keep the last payload with a finished job too: its keys are read by the toast.
                if (e.data["jobs"] as? [[String: Any]])?.contains(where: { JSON.string($0, "state") == "completed" }) == true {
                    events["upload_queue:completed"] = e.data
                }
            default: events[e.kind] = e.data
            }
        }
    }

    // MARK: The checker

    /// The problems with `d` against `reads`: missing keys and wrong types.
    static func problems(_ reads: [String], in d: [String: Any], unchecked: inout Int) -> [String] {
        var out: [String] = []
        for spec in reads {
            let optional = spec.hasSuffix("?")
            let body = optional ? String(spec.dropLast()) : spec
            let parts = body.split(separator: ":", maxSplits: 1).map(String.init)
            let path = parts[0], type = parts.count > 1 ? parts[1] : "x"
            var values: [Any] = [d]
            var label = ""
            for seg in path.split(separator: ".").map(String.init) {
                label += label.isEmpty ? seg : "." + seg
                if seg == "*" {
                    values = values.flatMap { (($0 as? [String: Any]).map { Array($0.values.prefix(3)) }) ?? [] }
                    continue
                }
                let isList = seg.hasSuffix("[]"), key = isList ? String(seg.dropLast(2)) : seg
                var next: [Any] = []
                for v in values {
                    guard let dict = v as? [String: Any], let x = dict[key], !(x is NSNull) else {
                        if !optional { out.append("no \(label)") }
                        next = []; values = []; break
                    }
                    if isList {
                        guard let arr = x as? [Any] else { out.append("\(label) not a list"); next = []; break }
                        if arr.isEmpty { unchecked += 1 }
                        next += arr.prefix(3)
                    } else {
                        next.append(x)
                    }
                }
                values = next
                if values.isEmpty { break }
            }
            for v in values where !typeOK(v, type) { out.append("\(path) is \(typeName(v)), not \(typeName(type))"); break }
        }
        return Array(NSOrderedSet(array: out)) as? [String] ?? out
    }

    private static func typeOK(_ v: Any, _ t: String) -> Bool {
        switch t {
        case "s": return v is String
        case "n": if let n = v as? NSNumber { return CFGetTypeID(n) != CFBooleanGetTypeID() }; return false
        case "b": if let n = v as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() }; return false
        case "a": return v is [Any]
        case "o": return v is [String: Any]
        default: return true
        }
    }

    private static func typeName(_ v: Any) -> String {
        if v is String { return "a string" }
        if let n = v as? NSNumber { return CFGetTypeID(n) == CFBooleanGetTypeID() ? "a bool" : "a number" }
        if v is [Any] { return "a list" }
        if v is [String: Any] { return "an object" }
        return "\(type(of: v))"
    }

    private static func typeName(_ t: String) -> String {
        ["s": "a string", "n": "a number", "b": "a bool", "a": "a list", "o": "an object"][t] ?? "set"
    }

    /// Runs one case: the call must succeed and the reply must have every key the app reads.
    static func run(_ engine: Engine, _ c: Case, into o: inout Outcome) async -> [String: Any]? {
        do {
            let r = try await engine.call(c.cmd, c.args)
            var unchecked = 0
            o.add(c.cmd, problems(c.reads, in: r, unchecked: &unchecked))
            o.unchecked += unchecked
            log("[contract] \(c.cmd)")
            return r
        } catch {
            o.add(c.cmd, ["error: \(EngineError(error).message.prefix(90))"])
            return nil
        }
    }

    /// An event the app reads, from the recording.
    static func event(_ key: String, _ reads: [String], into o: inout Outcome) {
        guard let d = events[key] else { o.add("event \(key)", ["never received"]); return }
        var unchecked = 0
        o.add("event \(key)", problems(reads, in: d, unchecked: &unchecked))
        o.unchecked += unchecked
    }

    // MARK: What the app reads (keep in step with the app's code)

    static let presetsState = ["printer.name:s", "printer.label:s?", "printer.color:s?", "printer.compatible:b?", "printer.user:b?",
                               "print.name:s", "filaments[].name:s", "filaments[].color:s?", "filaments[].type:s?"]
    static let presetList = ["result[].name:s", "result[].label:s?", "result[].selected:b?", "result[].compatible:b?",
                             "result[].visible:b?", "result[].color:s?"]
    static let projectState = ["objects[].name:s", "objects[].size:a", "objects[].facets:n", "objects[].printable:b",
                               "objects[].instances[].outside:b?", "objects[].instances[].printable:b", "objects[].instances[].offset:a",
                               "objects[].instances[].plate:n", "selection[].obj:n", "can_undo:b", "can_redo:b", "project:s?",
                               "plates[].sliced:b?", "current_plate:n", "dirty:b"]
    static let configState = ["preset:s", "label:s?", "is_system:b?", "is_user:b?", "dirty:a?", "sys_diff:a?", "enabled:o?",
                              "visible:o?", "reasons:o?", "values:o", "hidden:o?", "enums:o?", "enum_labels:o?"]
    static let layout = ["pages[].title:s?", "pages[].icon:s?", "pages[].groups[].title:s?", "pages[].groups[].lines:a"]
    static let schema = ["*.type:s", "*.label:s?", "*.full_label:s?", "*.tooltip:s?", "*.sidetext:s?", "*.mode:s?",
                         "*.enum_values:a?", "*.enum_labels:a?"]
    static let previewInfo = ["loaded:b", "layers:a", "layer_range:a", "time:n?", "roles[].role:n", "roles[].color:a", "roles[].visible:b"]
    static let sliceDone = ["time:n", "weight:n", "filament_m:n", "cost:n", "warnings:a?", "conflict:s?", "notices:a?"]
    static let cloudState = ["logged_in:b", "stealth:b", "sync:b", "pull_only:b", "local_only:b?", "name:s?", "account:s?", "avatar:s?"]
    static let syncStatus = ["logged_in:b?", "enabled:b?", "pull_only:b?", "running:b", "phase:s", "pulled:n?", "pushed:n?",
                             "conflicts:a", "last_pull:n?"]
    static let dialogState = ["name:s?", "name_label:s?", "valid:s?", "fields[].key:s", "fields[].label:s?", "fields[].kind:s?",
                              "fields[].shown:b?", "fields[].options:a?"]
    static let uploadJobs = ["jobs[].file:s", "jobs[].state:s", "jobs[].progress:n", "jobs[].error:s?", "jobs[].host:s?"]
    static let sendDialog = ["filename:s", "groups:a?", "group:s?", "storage_names:a?", "storage_paths:a?", "storage:s?",
                             "storage_preset:s?", "upload_print:s?", "error:s?"]
}

extension ScriptedFlow {
    /// The contract steps: presets, settings, project and editing, slicing and Preview, hosts and
    /// sending (only on the local mock host), Orca Cloud, events. Run after the host steps, with
    /// the plate sliced and one object.
    static func contractSteps(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        typealias C = Contract.Case

        // Presets and settings.
        var o = Contract.Outcome()
        _ = await Contract.run(e, C(cmd: Cmd.coreInfo, reads: ["version:s", "error:s?"]), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.presetsState, reads: Contract.presetsState), into: &o)
        for type in ["printer", "print", "filament"] {
            _ = await Contract.run(e, C(cmd: Cmd.presetsList, args: ["type": type], reads: Contract.presetList), into: &o)
        }
        if let cur = app.printPreset?.name {
            _ = await Contract.run(e, C(cmd: Cmd.presetsSelect, args: ["type": "print", "name": cur],
                                        reads: Contract.presetsState + ["canceled:b?"]), into: &o)
        }
        check("contract-presets", o.ok, o.detail)

        o = Contract.Outcome()
        _ = await Contract.run(e, C(cmd: Cmd.configSchema, reads: Contract.schema), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.settingsLayout, args: ["type": "print"], reads: Contract.layout), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.layoutLists, reads: ["publishable_printer_retraction_options:a", "publishable_printer_z_hop_options:a"]), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.viewOptions, reads: ["use_perspective_camera:b", "auto_perspective:b"]), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.configGet, args: ["type": "print"], reads: Contract.configState), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.presetsSuggestName, args: ["type": "print"], reads: ["result:s"]), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.presetsValidateName, args: ["type": "print", "name": "Contract test name"],
                                    reads: ["level:s", "info:s?"]), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.presetsUserFiles, reads: ["files:a", "files[].type:s", "files[].name:s", "files[].path:s"]), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.vendorsList, reads: ["vendors[].id:s", "vendors[].name:s"]), into: &o)
        if let v = JSON.array(try? await e.call(Cmd.vendorsList), "vendors").first {
            _ = await Contract.run(e, C(cmd: Cmd.vendorsModels, args: ["vendor": JSON.string(v, "id")],
                                        reads: ["models[].id:s", "models[].name:s", "models[].nozzles[].diameter", "models[].nozzles[].enabled:b?"]), into: &o)
        }
        check("contract-settings", o.ok, o.detail)

        // Project and editing: each change is checked in project.state, then undone.
        o = Contract.Outcome()
        _ = await Contract.run(e, C(cmd: Cmd.selectionSet, args: ["items": [["obj": 0, "inst": -1, "vol": -1]]],
                                    reads: Contract.projectState), into: &o)
        let before = (try? await e.call(Cmd.projectState)) ?? [:]
        func offset(_ s: [String: Any]?) -> [Double] { JSON.doubles(JSON.array(JSON.array(s, "objects").first, "instances").first, "offset") }
        func instances(_ s: [String: Any]?) -> Int { JSON.array(JSON.array(s, "objects").first, "instances").count }
        if let r = await Contract.run(e, C(cmd: Cmd.selectionKeyMove, args: ["dir": [1, 0], "slow": true, "camera": false],
                                           reads: Contract.projectState), into: &o) {
            let a = offset(before), b = offset(r)
            if a.count == 3 && b.count == 3 && abs(b[0] - a[0] - 1) > 0.01 { o.add("key_move effect", ["x moved \(b[0] - a[0]) mm, not 1"]) }
            _ = try? await e.call(Cmd.projectUndo)
        }
        if let r = await Contract.run(e, C(cmd: Cmd.objectsInstances, args: ["delta": 1], reads: Contract.projectState), into: &o) {
            if instances(r) != instances(before) + 1 { o.add("instances effect", ["\(instances(before)) → \(instances(r)) instances"]) }
            _ = try? await e.call(Cmd.projectUndo)
        }
        if let r = await Contract.run(e, C(cmd: Cmd.objectsClone, args: ["copies": 1], reads: Contract.projectState), into: &o) {
            let n0 = JSON.array(before, "objects").count, n1 = JSON.array(r, "objects").count
            if n1 != n0 + 1 { o.add("clone effect", ["\(n0) → \(n1) objects"]) }
            _ = try? await e.call(Cmd.projectUndo)
        }
        let after = (try? await e.call(Cmd.projectState)) ?? [:]
        if offset(after) != offset(before) || JSON.array(after, "objects").count != JSON.array(before, "objects").count {
            o.add("undo", ["the project did not return to its state"])
        }
        _ = await Contract.run(e, C(cmd: Cmd.selectionAll, reads: Contract.projectState), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.selectionSet, args: ["items": [Any]()], reads: Contract.projectState), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.projectState, reads: Contract.projectState), into: &o)
        check("contract-project", o.ok, o.detail)

        // Slicing and Preview: the edits above invalidated the G-code, so slice again first.
        o = Contract.Outcome()
        if !app.plateSliced { app.slicePlate(); _ = await wait(240) { app.slice == .done } }
        _ = await wait(10) { app.preview.loaded }
        let plate = app.currentPlate
        _ = await Contract.run(e, C(cmd: Cmd.sliceGcodeName, args: ["plate": plate], reads: ["result:s"]), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.previewInfo, args: ["plate": plate], reads: Contract.previewInfo), into: &o)
        Contract.event("slice:done", Contract.sliceDone, into: &o)
        Contract.event(EventKind.sliceFinished, ["canceled:b", "error:b?"], into: &o)
        Contract.event(EventKind.preview, ["loaded:b", "layers:a?"], into: &o)
        Contract.event(EventKind.project, Contract.projectState, into: &o)
        Contract.event(EventKind.presets, Contract.presetsState, into: &o)
        check("contract-slice", o.ok, o.detail)

        // Hosts: only with a connection to the local mock host (never a real printer).
        o = Contract.Outcome()
        _ = await Contract.run(e, C(cmd: Cmd.printhostTypes, reads: ["types[].id", "types[].label:s", "types[].fields:a"]), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.printersPhysical, reads: ["printers:a", "printers[].name:s", "printers[].host:s",
                                                                       "printers[].host_type:s?", "printers[].preset:b?", "printers[].selected:b"]), into: &o)
        Contract.event(EventKind.printhostTest, ["ok:b", "message:s"], into: &o)
        Contract.event(EventKind.printhostSend, Contract.sendDialog, into: &o)
        Contract.event("upload_queue:completed", Contract.uploadJobs, into: &o)
        // The host steps end on a printer without a connection: the mock host's preset again.
        if !JSON.string(app.currentPhysicalPrinter, "host").contains("127.0.0.1"), app.printerList.contains(where: { $0.name == "Mock printer" }) {
            await app.switchPreset(type: "printer", name: "Mock printer")
        }
        let local = JSON.string(app.currentPhysicalPrinter, "host").contains("127.0.0.1")
        if local {
            _ = await Contract.run(e, C(cmd: Cmd.deviceStatus, reads: ["online:b", "message:s", "host_type:s?"]), into: &o)
            _ = await Contract.run(e, C(cmd: Cmd.printhostDialog, reads: Contract.dialogState), into: &o)
            _ = try? await e.call(Cmd.printhostClose)
        }
        check("contract-hosts", o.ok, o.detail + (local ? "" : " (no local mock connection selected: device and dialog not called)"))

        // Orca Cloud (signed out here; the round-4 steps covered the signed-in keys).
        o = Contract.Outcome()
        _ = await Contract.run(e, C(cmd: Cmd.cloudState, reads: Contract.cloudState), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.cloudSyncStatus, reads: Contract.syncStatus), into: &o)
        _ = await Contract.run(e, C(cmd: Cmd.cloudBundles, reads: ["bundles:a"]), into: &o)
        check("contract-cloud", o.ok, o.detail)
    }
}

extension ScriptedFlow {
    /// The round-5a fixes, each through the app's own control (a toolbar tap, a menu action, a
    /// key's handler) and checked in the engine's project.state. Run after the contract steps.
    static func fixSteps(_ vc: MainViewController) async {
        let app = vc.app, e = app.engine
        func state() async -> [String: Any] { (try? await e.call(Cmd.projectState)) ?? [:] }
        func firstOffset(_ s: [String: Any]) -> [Double] { JSON.doubles(JSON.array(JSON.array(s, "objects").first, "instances").first, "offset") }
        func instanceCount(_ s: [String: Any]) -> Int { JSON.array(JSON.array(s, "objects").first, "instances").count }
        func dismissAlerts() async {
            for _ in 0..<3 where vc.topPresenter is UIAlertController { vc.dismissAlertForTest(); try? await Task.sleep(for: .milliseconds(300)) }
        }
        vc.win.tab = .prepare
        await dismissAlerts()

        // Run on its own, the group starts with an empty project: the steps below need an object.
        if app.objects.isEmpty, let url = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures") {
            _ = await app.importFiles([url], asImport: true)
            _ = await wait(10) { !app.objects.isEmpty }
        }

        // Arrow key with Shift: 1 mm along X, one undo step; with nothing selected nothing is sent.
        app.select(object: 0)
        _ = await wait(3) { app.selection.contains(0) }
        var s0 = await state()
        vc.arrowMove([1, 0], shift: true, command: false)
        var moved = false
        for _ in 0..<30 {
            let x0 = firstOffset(s0).first ?? 0, x1 = firstOffset(await state()).first ?? 0
            if abs(x1 - x0 - 1) < 0.01 { moved = true; break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let alertAfterMove = vc.topPresenter is UIAlertController
        let undoName = JSON.string(await state(), "undo_name")
        app.undo()
        _ = await wait(3) { !app.canUndo || true }
        try? await Task.sleep(for: .milliseconds(300))
        app.deselectAll()
        _ = await wait(3) { app.selection.isEmpty }
        vc.arrowMove([1, 0], shift: false, command: false)
        try? await Task.sleep(for: .milliseconds(500))
        let alertEmpty = vc.topPresenter is UIAlertController
        check("keys-move", moved && !alertAfterMove && !alertEmpty,
              "⇧→ moved the object 1 mm: \(moved) (undo step “\(undoName)”); no error alert: \(!alertAfterMove); with nothing selected, no call and no alert: \(!alertEmpty)")
        await dismissAlerts()

        // Toolbar: Add instance (its button's own action) adds one instance.
        app.select(object: 0)
        _ = await wait(3) { app.selection.contains(0) }
        try? await Task.sleep(for: .milliseconds(300))
        s0 = await state()
        let tapped = vc.canvasController.tapTool("more")
        var added = false
        for _ in 0..<30 { if instanceCount(await state()) == instanceCount(s0) + 1 { added = true; break }; try? await Task.sleep(for: .milliseconds(100)) }
        let alertInst = vc.topPresenter is UIAlertController
        check("add-instance", tapped && added && !alertInst,
              "tool-more tapped: \(tapped); instances \(instanceCount(s0)) → \(instanceCount(await state())); no error alert: \(!alertInst)")
        await dismissAlerts()
        if added { app.undo(); try? await Task.sleep(for: .milliseconds(400)) }

        // Edit ▸ Clone Selected: the copies prompt, then 2 copies.
        app.select(object: 0)
        _ = await wait(3) { app.selection.contains(0) }
        let n0 = app.objects.count
        vc.perform(.cloneSelected)
        let asked = await wait(4) { vc.topPresenter.view.accessibilityIdentifier == "cloneCount" }
        // UIKit drops a dismiss sent while the prompt is still animating in, which left it on top (91/92 twice)
        let prompt = vc.topPresenter
        _ = await wait(2) { !prompt.isBeingPresented }
        prompt.dismiss(animated: false)
        _ = await wait(2) { !(vc.topPresenter is UIAlertController) }
        vc.cloneAnswered("2")
        let cloned = await wait(5) { app.objects.count == n0 + 2 }
        let alertClone = vc.topPresenter is UIAlertController
        check("clone", asked && cloned && !alertClone, "copies prompt shown: \(asked); objects \(n0) → \(app.objects.count); no error alert: \(!alertClone)")
        await dismissAlerts()
        if cloned { app.undo(); _ = await wait(4) { app.objects.count == n0 } }

        // Save as: the core's verdict on names (an error blocks, an existing user preset warns).
        let system = app.printList.first { !$0.name.isEmpty }?.name ?? ""
        let sysCheck = await app.settings.validate(.print, name: system)
        let emptyCheck = await app.settings.validate(.print, name: "")
        let fresh = await app.settings.validate(.print, name: "Contract fresh name \(Int.random(in: 1000...9999))")
        check("name-check", sysCheck != nil && emptyCheck?.blocks == true && fresh == nil,
              "“\(system.prefix(40))”: \(sysCheck.map { "\($0.blocks ? "blocks" : "warns"): \($0.text.prefix(60))" } ?? "accepted"); empty name blocks: \(emptyCheck?.blocks == true); a new name passes: \(fresh == nil)")

        // Send dialog: storages are shown by name and sent by path (PrusaLink's /local, /usb).
        let multi: [String: Any] = ["filename": "a.gcode", "storage_names": ["Local", "USB"], "storage_paths": ["/local", "/usb"], "storage": "USB"]
        let single: [String: Any] = ["filename": "a.gcode", "storage_info": "Upload to storage: Local", "storage_preset": "/local"]
        let m = SendDialogView.storageChoice(multi), one = SendDialogView.storageChoice(single)
        check("send-storage", m.path == "/usb" && m.name == "USB" && one.path == "/local",
              "two storages: sends \(m.path) (name \(m.name)); one storage: sends \(one.path)")

        // A file that fails to load says so. 2.5.1 Plater::load_files shows the error in a message box (show_error) while
        // the load waits: the core asks a "message" question (wait: true) that the app shows as an alert with the error
        // text; project.load returns once it is answered. A plain error alert (an older core) passes too.
        if let models = app.drive.folder(.models) {
            let bad = models.appendingPathComponent("broken-contract.stl")
            try? Data("solid broken\nthis is not an STL\n".utf8).write(to: bad)
            let before = app.objects.count
            holdQuestions = true   // the step reads and answers the box itself (the flow's handler answers after 3 s)
            let load = Task { await app.importFiles([bad]) }
            let told = await wait(10) { vc.topPresenter is UIAlertController }
            let asked = vc.topPresenter.view.accessibilityIdentifier == "coreQuestion", kind = vc.shownQuestionKind ?? "-"
            let a = vc.topPresenter as? UIAlertController
            let text = a.map { "\($0.title ?? ""): \($0.message ?? "")" } ?? "no message"
            let buttons = a?.actions.compactMap(\.title) ?? []
            // r6-core (2026-12-01): ErrorDialog from load_files' catch: kind message, "Loading of a model file failed.", OK only.
            let boxOK = told && !(a?.message ?? "").isEmpty
                && (!asked || (kind == "message" && (a?.message ?? "").contains("Loading of a model file failed") && buttons == ["OK"]))
            if asked { vc.answerShownQuestion(buttons.first) }
            holdQuestions = false
            let returned = await wait(10) { !app.questions.contains { JSON.string($0, "kind") == "message" } }
            _ = await load.value
            let same = await wait(3) { app.objects.count == before }
            check("load-error", boxOK && returned && same,
                  "broken STL: \(told ? "“\(text.prefix(100))”" : "no message") (\(asked ? "core question \(kind), buttons \(buttons)" : "alert")), answered \(returned); objects \(before) → \(app.objects.count)")
            await dismissAlerts()
        }

        // F: the printer's Extruder page has its Retraction and Z-Hop groups (layout.lists), and a
        // per-extruder option shows its change ("key#0") and resets that element.
        await app.settings.load(.printer)
        let pages = app.settings.pages[.printer] ?? []
        let extruder = pages.first { $0.title.hasPrefix("Extruder") }
        let counts = ["Retraction", "Z-Hop"].map { t in extruder?.groups.first { $0.title == t }?.lines.count ?? 0 }
        check("extruder-groups", counts.allSatisfy { $0 > 0 }, "Extruder page: Retraction \(counts[0]) line(s), Z-Hop \(counts[1]) line(s)")
        let store = app.settings
        if let f = extruder?.groups.flatMap(\.lines).flatMap(\.fields).first(where: { f in
            f.index != nil && FieldRow.numeric(store.option(f.key)?.type ?? "") && store.isEnabled(.printer, f)
                && Double(store.value(.printer, f).trimmingCharacters(in: CharacterSet(charactersIn: "%"))) != nil }) {
            let old = store.value(.printer, f)
            await store.set(.printer, f, String(format: "%g", (Double(old.trimmingCharacters(in: CharacterSet(charactersIn: "%"))) ?? 0) + 0.1))
            let marked = store.isDirty(.printer, f), key = store.resetKey(.printer, f)
            await store.reset(.printer, key)
            let back = !store.isDirty(.printer, f) && store.value(.printer, f) == old
            check("extruder-dirty", marked && key == "\(f.key)#0" && back, "\(f.key)[0]: \(old) changed → marked \(marked), reset key \(key), back to \(store.value(.printer, f)): \(back)")
        } else {
            check("extruder-dirty", false, "no numeric per-extruder option on the Extruder page")
        }
        _ = await app.run(Cmd.presetsDiscard, ["type": "printer"])

        // J: Printer selection's Cancel puts a staged nozzle back.
        if let v = JSON.array(try? await e.call(Cmd.vendorsList), "vendors").first {
            let vid = JSON.string(v, "id")
            func nozzles() async -> [[String: Any]] {
                JSON.array(try? await e.call(Cmd.vendorsModels, ["vendor": vid]), "models").flatMap { m in
                    JSON.array(m, "nozzles").map { $0.merging(["model": JSON.string(m, "id")]) { a, _ in a } }
                }
            }
            if let n = await nozzles().first(where: { !JSON.bool($0, "enabled") }) {
                let model = JSON.string(n, "model"), d = JSON.string(n, "diameter")
                func on() async -> Bool { await nozzles().first { JSON.string($0, "model") == model && JSON.string($0, "diameter") == d }.map { JSON.bool($0, "enabled") } ?? false }
                _ = await app.setVendorModel(vendor: vid, model: model, nozzle: d, on: true)
                let staged = await on()
                await app.cancelVendorChanges()
                let restored = !(await on())
                check("printer-cancel", staged && restored, "\(model) \(d) mm: staged on \(staged), off again after Cancel \(restored)")
            } else { check("printer-cancel", false, "no disabled nozzle in \(vid)") }
        }
        // The sheet itself: Cancel and Done are drawn where a finger can hit them, and Cancel closes it
        // (once both sat on the split view, undrawn, and nothing closed it).
        if vc.view.window != nil {
            // The sheet hangs off the sidebar (its printer combo's menu), so the sidebar is shown first.
            let sidebarWas = vc.win.sidebarShown
            vc.win.sidebarShown = true
            try? await Task.sleep(for: .milliseconds(600))
            vc.win.printerSelection = true
            let presented = await wait(5) { vc.topPresenter !== vc }
            _ = await wait(6) { visibleBarItem("printers-cancel", title: "Cancel", inside: vc.topPresenter.view) != nil }
            let sheet = vc.topPresenter.view!
            let cancel = visibleBarItem("printers-cancel", title: "Cancel", inside: sheet)
            let done = visibleBarItem("printers-apply", title: "Done", inside: sheet)
            if cancel == nil || done == nil { log("printer sheet: \(barItemsDescription(inside: sheet))") }
            if let cancel { tap(cancel) }
            let closed = await wait(5) { !vc.win.printerSelection && vc.topPresenter === vc }
            if !closed { vc.win.printerSelection = false; _ = await wait(3) { vc.topPresenter === vc } }
            vc.win.sidebarShown = sidebarWas
            check("printer-sheet-buttons", presented && cancel != nil && done != nil && closed,
                  "sheet shown \(presented); Cancel drawn \(cancel != nil), Done drawn \(done != nil); Cancel closed the sheet \(closed)")
        }

        // H: Copy and Paste through the menu actions; the camera's perspective; model exports.
        app.select(object: 0)
        _ = await wait(3) { app.selection.contains(0) }
        let before = app.objects.count
        vc.perform(.copy)
        let canPaste = await wait(3) { app.canPaste }
        vc.perform(.paste)
        let pasted = await wait(5) { app.objects.count == before + 1 }
        if pasted { app.undo(); _ = await wait(4) { app.objects.count == before } }
        vc.perform(.orthogonal)
        let ortho = await wait(3) { app.viewOptions["use_perspective_camera"] as? Bool == false || (app.viewOptions["use_perspective_camera"] as? NSNumber)?.boolValue == false }
        vc.perform(.perspective)
        let persp = await wait(3) { JSON.bool(app.viewOptions, "use_perspective_camera") }
        check("menu-edit-view", canPaste && pasted && ortho && persp, "Copy → Paste: \(before) → \(before + (pasted ? 1 : 0)) objects; Orthogonal \(ortho), Perspective \(persp)")
        let stl = await app.exportModels(Cmd.exportSTL)
        let gen = await app.exportModels(Cmd.exportGeneric3mf)
        check("menu-exports", stl.count == 1 && gen.count == 1 && (stl + gen).allSatisfy { FileManager.default.fileExists(atPath: $0.path) },
              (stl + gen).map { app.drive.displayName(of: $0) }.joined(separator: ", "))
        await dismissAlerts()

        // K: a model handed to the app from outside (Files, a drop) is imported.
        if let fixture = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures") {
            let outside = FileManager.default.temporaryDirectory.appendingPathComponent("outside-block.stl")
            try? FileManager.default.removeItem(at: outside)
            try? FileManager.default.copyItem(at: fixture, to: outside)
            let n0 = app.objects.count
            vc.openExternal([outside])
            let opened = await wait(10) { app.objects.count == n0 + 1 }
            check("open-external", opened, "a model from outside the app: objects \(n0) → \(app.objects.count)")
            if opened { app.deleteSelected(); _ = await wait(4) { app.objects.count == n0 } }
        }

        // A: an object drag commits through the core's selection.translate: one undo step.
        vc.canvas.setView("iso"); vc.canvas.zoom(to: "plate")
        try? await Task.sleep(for: .milliseconds(800))
        app.select(object: 0)
        _ = await wait(3) { app.selection.contains(0) }
        let d0 = await state()
        let vp = vc.canvas.viewport!
        // Viewport's busy pick (commands.md "Viewport"): the steps' picks wait out a "busy" answer (the engine busy past
        // 100 ms with a scene copy older than the model), as the router's tap retries after the next frame.
        var busyPicks = 0
        func settledPick(_ p: CGPoint) async -> [String: Any] {
            for _ in 0..<40 {
                let k = vp.pickAt(x: p.x, y: p.y)
                guard JSON.string(k, "kind") == "busy" else { return k }
                busyPicks += 1
                vc.canvas.setNeedsRedraw()
                try? await Task.sleep(for: .milliseconds(16))
            }
            return vp.pickAt(x: p.x, y: p.y)
        }
        // The object near the canvas centre: the first point of a small grid that grabs it.
        var c = CGPoint(x: vc.canvas.bounds.midX, y: vc.canvas.bounds.midY), grabbed = false
        search: for dy in [0, -40, 40, -80, 80] { for dx in [0, -40, 40, -80, 80] {
            let p = CGPoint(x: vc.canvas.bounds.midX + CGFloat(dx), y: vc.canvas.bounds.midY + CGFloat(dy))
            if vp.dragStartAt(x: p.x, y: p.y) { c = p; grabbed = true; break search }
        } }
        if grabbed { vp.dragMoveTo(x: c.x + 40, y: c.y); vp.dragMoveTo(x: c.x + 80, y: c.y + 10); app.commitDrag(vp.dragEnd()) }
        var dragged = false
        for _ in 0..<30 { if firstOffset(await state()) != firstOffset(d0) { dragged = true; break }; try? await Task.sleep(for: .milliseconds(100)) }
        let dUndo = JSON.string(await state(), "undo_name")
        if dragged { app.undo(); try? await Task.sleep(for: .milliseconds(500)) }
        let dBack = firstOffset(await state()) == firstOffset(d0)
        check("drag-commit", grabbed && dragged && dBack, "grabbed near the canvas centre: \(grabbed); offset \(firstOffset(d0).map { Int($0) }) → moved \(dragged) (undo step “\(dUndo)”), one undo back: \(dBack)")
        await dismissAlerts()

        // A2: a drag on an UNSELECTED object selects it and moves it (the desktop's mouse-down on an
        // object), one undo step; a drag on the empty bed still turns the camera. Through the router's
        // drag handler with real canvas points (InputRouter.drag: what the pan recogniser calls).
        do {
            let router = vc.canvas.router!
            app.deselectAll()
            _ = await wait(3) { app.selection.isEmpty }
            let b = vc.canvas.bounds
            func offset(_ s: [String: Any], _ obj: Int) -> [Double] {
                let objs = JSON.array(s, "objects")
                return objs.indices.contains(obj) ? JSON.doubles(JSON.array(objs[obj], "instances").first, "offset") : []
            }
            func drive(from p: CGPoint) {
                router.drag(.began, at: p, translation: .zero)
                router.drag(.changed, at: CGPoint(x: p.x + 40, y: p.y), translation: CGPoint(x: 40, y: 0))
                router.drag(.ended, at: CGPoint(x: p.x + 80, y: p.y + 10), translation: CGPoint(x: 80, y: 10))
            }
            var onObject: CGPoint?, obj = -1, onBed: CGPoint?
            for dy in [0, -40, 40, -80, 80, -160, 160, 240] { for dx in [0, -40, 40, -80, 80, -200, 200, -300] {
                let p = CGPoint(x: b.midX + CGFloat(dx), y: b.midY + CGFloat(dy))
                let pick = await settledPick(p)
                if JSON.string(pick, "kind") == "object" { if onObject == nil { onObject = p; obj = JSON.int(pick, "obj") } }
                else if onBed == nil && abs(dx) >= 200 && JSON.string(pick, "kind") == "plate" { onBed = p }
            } }
            let u0 = await state()
            if let p = onObject { drive(from: p) }
            let uKind = router.lastDragKind
            var uMoved = false
            for _ in 0..<30 { if offset(await state(), obj) != offset(u0, obj) { uMoved = true; break }; try? await Task.sleep(for: .milliseconds(100)) }
            let uSelected = await wait(3) { app.selection == [obj] }
            let uUndo = JSON.string(await state(), "undo_name")
            if uMoved { app.undo(); try? await Task.sleep(for: .milliseconds(500)) }
            let uBack = offset(await state(), obj) == offset(u0, obj)
            let uStart = router.lastDragStart, uPick = router.lastDragPick
            // The drag starts where the scan found the object, whatever earlier steps' fingers left in the router
            // (a t36 long press on object 1, 27 pt away, once became this drag's start).
            check("drag-unselected", onObject != nil && uKind == "move" && uMoved && uSelected && uBack && uPick == "object \(obj)",
                  "object \(obj) not selected, dragged: \(uKind); moved \(uMoved) (undo step “\(uUndo)”), selected after \(uSelected) (list \(app.selection.sorted())), one undo back: \(uBack); "
                  + "scan point \(onObject.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none"), drag start \(Int(uStart.x)),\(Int(uStart.y)) on \(uPick)")

            app.deselectAll()
            _ = await wait(3) { app.selection.isEmpty }
            let e0 = await state()
            if let p = onBed { drive(from: p) }
            let eKind = router.lastDragKind
            try? await Task.sleep(for: .milliseconds(400))
            let eSame = offset(await state(), obj) == offset(e0, obj) && app.selection.isEmpty
            check("drag-empty-bed", onBed != nil && eKind == "orbit" && eSame,
                  "a drag on the empty bed: \(eKind); objects unmoved and nothing selected: \(eSame)")
            vc.canvas.setView("iso"); vc.canvas.zoom(to: "plate")
            await dismissAlerts()
        }

        // C: the plate type from the core, set with project.set_bed_type.
        if let other = app.plateTypes.first(where: { $0.name != app.plateType }) {
            let was = app.plateType
            app.setPlateType(other.name)
            let shown = await wait(4) { app.plateType == other.name }
            let core = JSON.string(JSON.dict(try? await e.call(Cmd.presetsState), "printer"), "bed_type")
            app.setPlateType(was)
            _ = await wait(4) { app.plateType == was }
            check("plate-type", shown && core == other.name, "\(was) → \(other.name): shown \(shown), core holds “\(core)”; \(app.plateTypes.count) types; back to \(app.plateType)")
        } else { check("plate-type", false, "no plate types in presets.state (\(app.plateType))") }

        // D: a STEP file asks for its mesh settings, and Import loads it.
        if let step = Bundle.main.url(forResource: "part", withExtension: "step", subdirectory: "Fixtures"), let models = app.drive.folder(.models) {
            let placed = models.appendingPathComponent("contract-part.step")
            try? FileManager.default.removeItem(at: placed)
            try? FileManager.default.copyItem(at: step, to: placed)
            holdQuestions = true
            let n0 = app.objects.count
            let importing = Task { await app.importFiles([placed]) }
            let asked = await wait(15) { vc.shownQuestionKind == "step_mesh" }
            vc.answerShownQuestion("Import")
            _ = await importing.value
            let loaded = await wait(20) { app.objects.count > n0 }
            holdQuestions = false
            check("step-import", asked && loaded, "mesh question shown: \(asked); objects \(n0) → \(app.objects.count)")
            if loaded { app.undo(); _ = await wait(5) { app.objects.count == n0 } }
            await dismissAlerts()
        } else { check("step-import", false, "no STEP fixture in the bundle") }

        // D: New Project asks before it discards unsaved work; Cancel keeps it.
        let kept = app.objects.count, dirtyBefore = app.projectDirty
        _ = await app.run("prefs.set", ["kind": "button", "clear": "save_project_choise"])   // no remembered answer
        app.lastNewProject = nil
        holdQuestions = true
        vc.perform(.newProject)
        // T40: the core's own project question (2.5.1 close_with_confirm), answered Cancel
        let askedNew = await wait(4) { vc.shownQuestionKind == "message" }
        let cancelLabel = (app.questions.first.map { JSON.array($0, "buttons") } ?? []).first { JSON.int($0, "id") == 5101 }.map { JSON.string($0, "label") }
        vc.answerShownQuestion(cancelLabel ?? "Cancel")
        _ = await wait(4) { app.lastNewProject != nil }
        holdQuestions = false
        try? await Task.sleep(for: .milliseconds(600))
        check("new-asks", dirtyBefore && askedNew && app.objects.count == kept,
              "project dirty \(dirtyBefore): New Project asked \(askedNew); after Cancel \(app.objects.count) of \(kept) object(s) kept")

        // L: the view cube takes a touch only where Metal draws it (bottom left, round 6 Part C) and only
        // while Show 3D Navigator is on; turned off, no corner takes one. A core that doesn't draw it
        // takes none either way.
        let b = vc.canvas.bounds
        let corners = [CGPoint(x: b.maxX - 40, y: b.minY + 40), CGPoint(x: b.minX + 40, y: b.minY + 40),
                       CGPoint(x: b.maxX - 40, y: b.maxY - 40), CGPoint(x: b.minX + 40, y: b.maxY - 40)]
        func claimed() -> [Int] {
            let c = corners.indices.filter { vp.navigatorTouchAt(x: corners[$0].x, y: corners[$0].y, action: 0) }
            for i in c { _ = vp.navigatorTouchAt(x: corners[i].x, y: corners[i].y, action: 2) }
            return c
        }
        await app.refreshViewOptions()
        let navWas = JSON.bool(app.viewOptions, "show_3d_navigator")
        if !navWas { vc.perform(.show3DNavigator); _ = await wait(3) { JSON.bool(app.viewOptions, "show_3d_navigator") } }
        try? await Task.sleep(for: .milliseconds(300))
        let onCorners = claimed()
        vc.perform(.show3DNavigator)
        _ = await wait(3) { !JSON.bool(app.viewOptions, "show_3d_navigator") }
        try? await Task.sleep(for: .milliseconds(300))
        let offCorners = claimed()
        if navWas { vc.perform(.show3DNavigator); _ = await wait(3) { JSON.bool(app.viewOptions, "show_3d_navigator") } }
        check("view-cube-off", (onCorners.isEmpty || onCorners == [3]) && offCorners.isEmpty,
              "corners that take a touch with the navigator on: \(onCorners.map { ["top right", "top left", "bottom right", "bottom left"][$0] }); off: \(offCorners.count) of 4")

        // Export plate sliced file: a .gcode.3mf through project.export_sliced.
        if !app.plateSliced { app.slicePlate(); _ = await wait(240) { app.slice == .done } }
        let sliced = await app.exportSlicedFile()
        // The legend: line types and colours from preview.info, named as upstream names them.
        _ = await wait(10) { app.preview.loaded }
        let roles = app.preview.roles
        check("legend-roles", !roles.isEmpty && roles.allSatisfy { !$0.name.hasPrefix("Role ") && $0.color.count >= 3 },
              "\(roles.count) line types from preview.info: \(roles.map(\.name).joined(separator: ", "))")
        check("export-sliced", sliced.map { $0.lastPathComponent.hasSuffix(".gcode.3mf") && FileManager.default.fileExists(atPath: $0.path) } ?? false,
              sliced.map { app.drive.displayName(of: $0) } ?? "no file")
        await dismissAlerts()

        // Two old faults. (1) A setting change must drop the sliced result, and entering
        // Preview must slice again: Skirt loops 0 → 3, Preview, a new slice whose legend has Skirt.
        do {
            vc.win.tab = .prepare
            _ = await wait(3) { vc.win.tab == .prepare }
            if !app.plateSliced { app.slicePlate(); _ = await wait(240) { app.slice == .done } }
            let skirt = SettingsStore.Field(key: "skirt_loops", index: nil)
            await app.settings.load(.print)
            let was = app.settings.value(.print, skirt)
            await app.settings.set(.print, skirt, was == "3" ? "2" : "3")
            let dropped = await wait(3) { !app.plateSliced && !app.preview.loaded }
            vc.win.tab = .preview   // as the tab does: Preview slices a plate without a valid result
            let started = await wait(10) { app.slice.isRunning || app.slice == .done }
            let finished = await wait(240) { app.slice == .done && app.plateSliced }
            _ = await wait(10) { app.preview.loaded }
            let names = app.preview.roles.map(\.name)
            let skirtShown = app.engine.isMock || names.contains("Skirt")
            check("preview-reslices", dropped && started && finished && skirtShown,
                  "skirt_loops \(was) → \(app.settings.value(.print, skirt)): result dropped \(dropped); Preview sliced \(started && finished); legend \(names.joined(separator: ", "))")
            // A setting change while Preview shows the result: the old toolpaths go (the core still holds
            // them), the objects show, until the next slice.
            let pathsOn = vc.viewportShowsToolpaths
            await app.settings.reset(.print, "skirt_loops")
            let pathsOff = await wait(3) { !vc.viewportShowsToolpaths && !app.plateSliced }
            check("preview-stale-hidden", pathsOn && pathsOff,
                  "toolpaths drawn with the result \(pathsOn); hidden after Skirt loops reset \(pathsOff)")
            // A change while the slice runs: the core's "done" carries stale: true (round5b-core 19:55) and
            // the plate stays unsliced. A real slice of these objects ends in milliseconds, too fast to
            // change a setting in between, so the app gets that event as the core sends it.
            do {
                vc.win.tab = .prepare
                _ = await wait(3) { vc.win.tab == .prepare }
                if !app.plateSliced { app.slicePlate(); _ = await wait(240) { app.slice == .done && app.plateSliced } }
                vc.win.tab = .prepare
                _ = await wait(3) { vc.win.tab == .prepare }
                let before = app.staleSlices, wasSliced = app.plateSliced
                app.slice = .running(percent: 50, text: "Slicing…")
                app.deliverForFlow(EngineEvent(kind: EventKind.slice,
                                               data: ["plate": app.currentPlate, "state": "done", "stale": true, "time": 60.0]))
                let unsliced = !app.plateSliced && app.plates.indices.contains(app.currentPlate) && !app.plates[app.currentPlate].sliced
                check("slice-stale", wasSliced && app.staleSlices == before + 1 && unsliced && app.slice == .idle && vc.win.tab == .prepare,
                      "stale done: plate unsliced \(unsliced), Slice idle \(app.slice == .idle), stayed in Prepare \(vc.win.tab == .prepare)")
            }
            // A preset the core switches by itself reloads the open Process panel (an old fault:
            // a printer change brought 0.08mm Extra Fine, the panel kept 0.16). This
            // flow has only Afinia printers, which share one process, so the core is asked for another
            // process directly, as a printer change does inside it: only presets.state says so.
            do {
                await app.settings.load(.print)
                let before = app.printPreset?.name
                if let other = app.printList.first(where: { $0.name != before && $0.compatible })?.name {
                    _ = await app.run(Cmd.presetsSelect, ["type": "print", "name": other])
                    let followed = await wait(5) { app.settings.states[.print]?.preset == other }
                    check("settings-follow-preset", followed,
                          "process \(before ?? "?") → \(other) from presets.state only; Process panel \(app.settings.states[.print]?.preset ?? "?")")
                    if let before {
                        _ = await app.run(Cmd.presetsSelect, ["type": "print", "name": before])
                        _ = await wait(5) { app.settings.states[.print]?.preset == before }
                    }
                } else { check("settings-follow-preset", false, "no second process preset listed") }
            }
            vc.win.tab = .prepare
            _ = await wait(3) { vc.win.tab == .prepare }
            await dismissAlerts()
        }

        // (2) A drag that starts after the finger rests 400 ms on an object's edge (the long press's
        // menu prefetch runs then) must move the object, not turn the camera: the router's long-press
        // configuration (what UIKit calls), a 400 ms rest, then the drag through InputRouter.drag.
        do {
            let router = vc.canvas.router!
            app.deselectAll()
            _ = await wait(3) { app.selection.isEmpty }
            let b = vc.canvas.bounds
            // The objects framed first (the new core's bed model frames the plate differently, and the object
            // was off the centre column), then an edge point: walk right from the first object point found
            // near the centre to its last one.
            vc.canvas.setView("iso"); vc.canvas.zoom(to: "all")
            try? await Task.sleep(for: .milliseconds(500))
            // The walk stops where the picked object changes: in iso / zoom all two objects can touch on
            // screen, and a walk through both put the edge (the grab) on the second while the step measured
            // the first (r6-core 17:20). The measured object is the one picked at the edge, where the drag starts.
            func objectEdge() async -> (CGPoint, Int)? {
                for dy in stride(from: 0, through: 200, by: 20) { for sign in [1.0, -1.0] { for dx in stride(from: 0, through: 300, by: 20) { for xs in [1.0, -1.0] {
                    var p = CGPoint(x: b.midX + CGFloat(dx) * xs, y: b.midY + CGFloat(dy) * sign)
                    let first = await settledPick(p)
                    guard JSON.string(first, "kind") == "object" else { continue }
                    let start = JSON.int(first, "obj")
                    while p.x < b.maxX {
                        let next = await settledPick(CGPoint(x: p.x + 3, y: p.y))
                        guard JSON.string(next, "kind") == "object" && JSON.int(next, "obj") == start else { break }
                        p.x += 3
                    }
                    let at = await settledPick(p)
                    guard JSON.string(at, "kind") == "object" else { continue }
                    return (p, JSON.int(at, "obj"))
                } } } }
                return nil
            }
            var edge: CGPoint?, obj = -1
            if let (p, o) = await objectEdge() { edge = p; obj = o }
            let s0 = await state()
            func off(_ s: [String: Any]) -> [Double] {
                let objs = JSON.array(s, "objects")
                return objs.indices.contains(obj) ? JSON.doubles(JSON.array(objs[obj], "instances").first, "offset") : []
            }
            var kind = ""
            if let p = edge, let menu = vc.canvas.interactions.compactMap({ $0 as? UIContextMenuInteraction }).first {
                _ = router.contextMenuInteraction(menu, configurationForMenuAtLocation: p)
                try? await Task.sleep(for: .milliseconds(400))
                router.drag(.began, at: CGPoint(x: p.x - 20, y: p.y + 10), translation: CGPoint(x: -20, y: 10))
                for i in 1...6 {
                    try? await Task.sleep(for: .milliseconds(60))
                    router.drag(.changed, at: CGPoint(x: p.x - 20 - CGFloat(i) * 10, y: p.y + 10), translation: CGPoint(x: -20 - CGFloat(i) * 10, y: 10))
                }
                kind = router.lastDragKind
                router.drag(.ended, at: CGPoint(x: p.x - 80, y: p.y + 10), translation: CGPoint(x: -80, y: 10))
            }
            var moved = false
            for _ in 0..<30 { if off(await state()) != off(s0) { moved = true; break }; try? await Task.sleep(for: .milliseconds(100)) }
            if moved { app.undo(); try? await Task.sleep(for: .milliseconds(500)) }
            check("drag-after-rest", edge != nil && kind == "move" && moved,
                  "edge of object \(obj) at \(edge.map { "\(Int($0.x)),\(Int($0.y))" } ?? "none"), 400 ms rest: \(kind); moved \(moved)")
            // An old fault: a 450-500 ms rest, so the menu's prefetch (selection.set,
            // menu.get) is under way when the drag begins and the core refuses the grab (it holds the
            // engine lock). The press, the 450 ms rest and the drag go through the router as a finger's
            // do; the core's one refusal is made on purpose, since a script cannot hit that window.
            var busyKind = "", busyMoved = false
            // The edge found again after the undo, so the press lands on the object this step measures.
            app.deselectAll()
            _ = await wait(3) { app.selection.isEmpty }
            if let (p, o) = await objectEdge() { edge = p; obj = o } else { edge = nil }
            if let p = edge, let menu = vc.canvas.interactions.compactMap({ $0 as? UIContextMenuInteraction }).first {
                let s1 = await state()
                _ = router.contextMenuInteraction(menu, configurationForMenuAtLocation: p)
                try? await Task.sleep(for: .milliseconds(450))
                router.refuseNextDragStart = true
                router.drag(.began, at: CGPoint(x: p.x - 20, y: p.y + 10), translation: CGPoint(x: -20, y: 10))
                let began = router.lastDragKind
                for i in 1...6 {
                    try? await Task.sleep(for: .milliseconds(60))
                    router.drag(.changed, at: CGPoint(x: p.x - 20 - CGFloat(i) * 10, y: p.y + 10), translation: CGPoint(x: -20 - CGFloat(i) * 10, y: 10))
                }
                busyKind = "\(began) → \(router.lastDragKind)"
                router.drag(.ended, at: CGPoint(x: p.x - 80, y: p.y + 10), translation: CGPoint(x: -80, y: 10))
                router.refuseNextDragStart = false
                for _ in 0..<30 { if off(await state()) != off(s1) { busyMoved = true; break }; try? await Task.sleep(for: .milliseconds(100)) }
                if busyMoved { app.undo(); try? await Task.sleep(for: .milliseconds(500)) }
            }
            check("drag-after-rest-busy", edge != nil && busyKind.hasSuffix("move") && busyMoved,
                  "object \(obj), 450 ms rest, the core refused the first grab: \(busyKind); moved \(busyMoved)")
            vc.canvas.setView("iso"); vc.canvas.zoom(to: "plate")
            await dismissAlerts()

            // Viewport's busy pick: a tap the core answers "busy" for changes nothing (no deselect, no empty-bed action)
            // and is tried again after the next frame. The busy answers are made on purpose (fakeBusyPicks: a script
            // cannot hit that window); after them the router's own retry picks for real.
            // tap-busy's own scene, whatever earlier groups left (the merge smoke runs groups back to back: after t30 /
            // t35 / t36 the scan once found object 0 alone): objects 0 and 1 side by side at the current plate's centre,
            // nothing selected, that plate framed.
            func placeTwoAtPlateCentre() async -> String {
                if app.objects.count < 2, let url = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures") {
                    let copy = FileManager.default.temporaryDirectory.appendingPathComponent("tap-busy-block.stl")
                    try? FileManager.default.removeItem(at: copy)
                    try? FileManager.default.copyItem(at: url, to: copy)
                    let n0 = app.objects.count
                    vc.openExternal([copy])
                    _ = await wait(10) { app.objects.count == n0 + 1 }
                }
                let s = await state()
                let objects = JSON.array(s, "objects")
                guard objects.count >= 2 else { return "fixture: \(objects.count) object(s)" }
                let cp = JSON.int(s, "current_plate")
                let plates = JSON.array(s, "plates")
                let origin = cp < plates.count ? JSON.doubles(plates[cp], "origin") : [0, 0]
                // The bed's centre in plate coordinates (printer.bed_shape: the printable area's points, else size and origin)
                let shape = await app.bedShape()
                var lo = [0.0, 0.0], hi = [0.0, 0.0]
                if let pts = shape?["points"] as? [[Double]], !pts.isEmpty {
                    lo = [pts.map { $0[0] }.min()!, pts.map { $0[1] }.min()!]; hi = [pts.map { $0[0] }.max()!, pts.map { $0[1] }.max()!]
                } else {
                    let size = JSON.doubles(shape, "size"), o = JSON.doubles(shape, "origin")
                    if size.count == 2, o.count == 2 { lo = [-o[0], -o[1]]; hi = [size[0] - o[0], size[1] - o[1]] }
                }
                let cx = (origin.first ?? 0) + (lo[0] + hi[0]) / 2, cy = (origin.count > 1 ? origin[1] : 0) + (lo[1] + hi[1]) / 2
                let w0 = JSON.doubles(objects[0], "size").first ?? 40, w1 = JSON.doubles(objects[1], "size").first ?? 40
                var notes: [String] = []
                for (i, tx) in [(0, cx - w0 / 2 - 5), (1, cx + w1 / 2 + 5)] {
                    let off = JSON.doubles(JSON.array(objects[i], "instances").first, "offset")
                    guard off.count >= 2 else { notes.append("object \(i): no offset"); continue }
                    _ = await app.run(Cmd.selectionSet, ["items": [["obj": i, "inst": 0]]])
                    _ = await app.run(Cmd.selectionTranslate, ["delta": [tx - off[0], cy - off[1], 0.0], "snapshot": true])
                    notes.append("\(i) → \(Int(tx)),\(Int(cy))")
                }
                app.deselectAll()
                _ = await wait(3) { app.selection.isEmpty }
                return "fixture: plate \(cp + 1) centre \(Int(cx)),\(Int(cy)), objects " + notes.joined(separator: ", ")
            }
            let fixture = await placeTwoAtPlateCentre()
            vc.canvas.setView("iso"); vc.canvas.zoom(to: "plate")
            await dismissAlerts()
            try? await Task.sleep(for: .milliseconds(500))
            var pts: [Int: CGPoint] = [:], bed: CGPoint?
            for dy in [0, -40, 40, -80, 80, -160, 160] { for dx in [0, -40, 40, -80, 80, -160, 160, -240, 240, -320, 320] {
                let p = CGPoint(x: b.midX + CGFloat(dx), y: b.midY + CGFloat(dy))
                let k = await settledPick(p)
                if JSON.string(k, "kind") == "object" { let o = JSON.int(k, "obj"); if pts[o] == nil { pts[o] = p } }
                else if bed == nil && abs(dx) >= 240 && JSON.string(k, "kind") == "plate" { bed = p }
            } }
            let objs = pts.keys.sorted()
            var tapDetail = "\(fixture); objects on screen \(objs), empty bed \(bed != nil)", tapPass = false
            if objs.count >= 2, let pa = pts[objs[0]], let pb = pts[objs[1]], let bedP = bed {
                let a = objs[0], o = objs[1]
                router.tap(at: pa, add: false); _ = await wait(3) { app.selection == [a] }
                let r0 = router.busyTapRetries
                router.fakeBusyPicks = 20
                router.tap(at: pb, add: false)
                try? await Task.sleep(for: .milliseconds(120))
                let held = router.fakeBusyPicks > 0 && app.selection == [a]   // still answered busy: nothing changed
                let took = await wait(4) { app.selection == [o] }
                let tries = router.busyTapRetries - r0
                let r1 = router.busyTapRetries
                router.fakeBusyPicks = 20
                router.tap(at: bedP, add: false)
                try? await Task.sleep(for: .milliseconds(120))
                let kept = router.fakeBusyPicks > 0 && app.selection == [o]
                let cleared = await wait(4) { app.selection.isEmpty }
                let bedTries = router.busyTapRetries - r1
                router.fakeBusyPicks = 0
                tapPass = held && took && tries == 20 && kept && cleared && bedTries == 20
                tapDetail = "\(fixture); object \(a) selected; a tap on object \(o) answered busy 20 times: unchanged while busy \(held), then \(o) selected \(took) "
                    + "after \(tries) retries; a busy tap on the empty bed: selection kept \(kept), then cleared \(cleared) after \(bedTries) retries; "
                    + "real busy picks met by the steps: \(busyPicks)"
            }
            check("tap-busy", tapPass, tapDetail)

            // A long press the core answers "busy" for: as a busy tap, nothing changes while busy (no deselect), then the
            // menu's fetch picks again after each frame and selects what it found and asks for that menu: the object's
            // menu on object o, the plate's on the empty bed. Before, a busy pick read as the empty canvas (the
            // selection cleared, the canvas menu). The press goes through the router's configuration, as UIKit calls it.
            func menuIds(_ items: [[String: Any]]) -> [String] { items.flatMap { [JSON.string($0, "id")] + menuIds(JSON.array($0, "children")) } }
            var menuPass = false, menuDetail = "\(fixture); objects on screen \(objs), empty bed \(bed != nil)"
            if objs.count >= 2, let pa = pts[objs[0]], let pb = pts[objs[1]], let bedP = bed,
               let menu = vc.canvas.interactions.compactMap({ $0 as? UIContextMenuInteraction }).first {
                let a = objs[0], o = objs[1]
                router.tap(at: pa, add: false); _ = await wait(3) { app.selection == [a] }
                let m0 = router.busyMenuRetries
                router.fakeBusyPicks = 40
                let config = router.contextMenuInteraction(menu, configurationForMenuAtLocation: pb) != nil
                // Past the fetch's 300 ms wait, while its picks still answer busy: nothing changed yet.
                _ = await wait(3) { router.fakeBusyPicks <= 30 }
                let held = router.fakeBusyPicks > 0 && app.selection == [a]
                let items = await router.pendingMenu?.task?.value ?? []
                let took = await wait(3) { app.selection == [o] }
                let tries = router.busyMenuRetries - m0
                let objMenu = menuIds(items).contains("height_range")
                // On the empty bed: kept while busy, then cleared with the plate's menu.
                let m1 = router.busyMenuRetries
                router.fakeBusyPicks = 40
                let config2 = router.contextMenuInteraction(menu, configurationForMenuAtLocation: bedP) != nil
                _ = await wait(3) { router.fakeBusyPicks <= 30 }
                let kept = router.fakeBusyPicks > 0 && app.selection == [o]
                let items2 = await router.pendingMenu?.task?.value ?? []
                let cleared = await wait(3) { app.selection.isEmpty }
                let bedTries = router.busyMenuRetries - m1
                let bedMenu = !items2.isEmpty && !menuIds(items2).contains("height_range")
                router.fakeBusyPicks = 0
                menuPass = config && held && took && tries == 40 && objMenu && config2 && kept && cleared && bedTries == 40 && bedMenu
                menuDetail = "\(fixture); object \(a) selected; a long press on object \(o) answered busy 40 times: menu asked \(config), unchanged while busy \(held), "
                    + "then \(o) selected \(took) after \(tries) picks with the object menu \(objMenu) (\(items.count) items); on the empty bed: asked \(config2), "
                    + "kept while busy \(kept), then cleared \(cleared) after \(bedTries) picks with the plate menu \(bedMenu) (\(items2.count) items)"
                app.deselectAll(); _ = await wait(3) { app.selection.isEmpty }
            }
            check("menu-busy", menuPass, menuDetail)
        }
    }
}

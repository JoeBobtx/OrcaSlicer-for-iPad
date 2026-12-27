import Foundation
import simd
import UIKit

/// Stand-in for the real core (OCCore) until OrcaCore.xcframework exists. It conforms to the
/// same OCEngine protocol, answers the GUESSED command names in CommandNames.swift with payloads
/// shaped like the Android core's (Presets.cpp, Plater.cpp, Slicer.cpp), and runs fake jobs:
/// import (real STL parsing), arrange, slicing with progress + Cancel, a slicing error, export.
final class MockEngine: NSObject, OCEngine {
    var onEvent: ((String, [String: Any]) -> Void)?

    private let scene = MockScene.shared
    private var printer = "Qidi X-Plus 4 0.4 nozzle"
    private var process = "0.20mm Standard @Qidi XPlus4"
    private var filamentSlots = ["Qidi PLA Rapido"]
    private var bedType = "Textured PEI Plate"
    private lazy var settings: MockSettings = {
        let m = MockSettings()
        m.presetName = ["printer": printer, "print": process, "filament": filamentSlots[0]]
        return m
    }()
    private lazy var hosts = MockHosts(
        schema: { [unowned self] in self.settings.schema },
        presets: .init(selected: { [unowned self] in self.printer },
                       all: { [unowned self] in self.presetList("printer").map { JSON.string($0, "name") } },
                       isUser: { [unowned self] in self.settings.userPresets["printer"]?.contains($0) == true },
                       adopt: { [unowned self] name in
                           if !self.presetList("printer").contains(where: { JSON.string($0, "name") == name }) {
                               self.settings.userPresets["printer", default: []].append(name)
                           }
                           self.printer = name
                           self.settings.presetSelected("printer", name)
                       }),
        emit: { [weak self] k, p in self?.emit(k, p) })
    private lazy var cloud = MockCloud(hooks: .init(
        emit: { [weak self] k, p in self?.emit(k, p) },
        presetsState: { [unowned self] in self.presetsState() },
        addUserPreset: { [unowned self] type, name in
            if self.settings.userPresets[type]?.contains(name) != true { self.settings.userPresets[type, default: []].append(name) }
            self.writeUserFile(type, name, values: [:])
        },
        removeUserPreset: { [unowned self] type, name in
            self.settings.userPresets[type]?.removeAll { $0 == name }
            self.removeUserFile(type, name)
        }))
    private var projects: [String: [MockScene.Object]] = [:]
    private var clipboard: [MockScene.Object] = []
    private var arrangeOptions: [String: Any] = [:]
    private var answersQuestions = false
    private var nextAsk = 1
    private var pendingAsks: [Int: ([String: Any]) -> Void] = [:]
    private var sectionRatio = 0.0, sectionLast = 0.0
    private var viewOptions: [String: Any] = ["use_perspective_camera": true, "auto_perspective": true, "show_axes": true,
                                              "show_plate_gridlines": true, "show_3d_navigator": true, "labels": false]
    private let hostCommands: Set<String> = [Cmd.vendorsList, Cmd.vendorsModels, Cmd.vendorsSetEnabled, Cmd.vendorsApply,
        Cmd.printhostTypes, Cmd.printhostDialog, Cmd.printhostSet, Cmd.printhostTest, Cmd.printhostOK, Cmd.printhostClose,
        Cmd.printersPhysical, Cmd.printersPhysicalDelete, Cmd.deviceState, Cmd.deviceStatus, Cmd.uploadJobs]
    private func settingsType(_ a: [String: Any]) -> String { JSON.string(a, "type", "print") }
    private var sliceJob: Int = 0            // id of the running slice job, 0 = none
    private var sliceStats: [String: Any] = [:]

    static let printers = ["Qidi X-Plus 4 0.4 nozzle", "Qidi X-Plus 4 0.6 nozzle", "Qidi Q1 Pro 0.4 nozzle", "Custom Printer"]
    static let processes = ["0.08mm Extra Fine @Qidi XPlus4", "0.12mm Fine @Qidi XPlus4", "0.16mm Optimal @Qidi XPlus4",
                            "0.20mm Standard @Qidi XPlus4", "0.24mm Draft @Qidi XPlus4", "0.28mm Extra Draft @Qidi XPlus4"]
    static let filaments: [(String, String, String)] = [
        ("Qidi PLA Rapido", "#F2A93B", "PLA"), ("Qidi PETG Tough", "#3B8EF2", "PETG"),
        ("Generic PLA", "#E8E8E8", "PLA"), ("Generic PETG", "#5BC0A8", "PETG"),
        ("Generic ABS", "#D9534F", "ABS"), ("Generic TPU", "#6C6C6C", "TPU"),
    ]
    /// The roles the mock's preview draws: libvgcode role numbers and upstream's default colours.
    static let previewRoles: [(Int, [Double])] = [(1, [1, 0.9, 0.3]), (2, [1, 0.49, 0.22]), (4, [0.69, 0.19, 0.16]),
                                                  (8, [0.94, 0.25, 0.25]), (10, [0.4, 0.27, 0.8])]
    static let bedTypes = ["Cool Plate", "Engineering Plate", "Smooth PEI Plate / High Temp Plate", "Textured PEI Plate"]

    /// The engine's data folder (the real core's `user/<id>/` preset files live there).
    private let dataDir: URL?

    init(dataDir: URL? = nil) {
        self.dataDir = dataDir
        super.init()
        scene.onEdit = { [weak self] in self?.projectChanged() }
    }

    // MARK: OCEngine

    func call(_ command: String, args: [String: Any], completion: @escaping @Sendable ([String: Any]?, (any Error)?) -> Void) {
        // The real core runs commands on its serial engine queue and completes on main; the mock
        // keeps its state on main and only adds a little latency.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
            self.run(command, args) { result, error in completion(result, error) }
        }
    }

    func pure(_ command: String, args: [String: Any]) throws -> [String: Any] {
        guard command == Cmd.sliceCancel else { throw Self.error(.usage, "Unknown pure command: \(command)", command: command) }
        cancelSlice()
        return ["result": true]
    }

    private func cancelSlice() {
        guard sliceJob != 0 else { return }
        sliceJob = 0
        emit(EventKind.slice, ev(["state": "canceled"]))
        emit(EventKind.sliceFinished, ["canceled": true])
    }

    /// Every slice event carries {plate, index, count, state} (events.md).
    private func ev(_ extra: [String: Any]) -> [String: Any] {
        ["plate": 0, "index": 0, "count": 1].merging(extra) { _, b in b }
    }

    func translate(_ text: String, context: String?) -> String { text }

    // MARK: Questions (round 5, core item F)

    @objc func setAnswersQuestions(_ on: Bool) {
        answersQuestions = on
        if !on { for (_, k) in pendingAsks { k([:]) }; pendingAsks = [:] }
    }

    @objc func answerQuestion(_ questionId: Int, answer: [String: Any]) -> Bool {
        guard let k = pendingAsks.removeValue(forKey: questionId) else { return false }
        k(answer)
        return true
    }

    /// Host::ask: with answers on, the question waits and `then` runs with the app's answer;
    /// else the default ({}) at once, as an already answered question.
    private func ask(_ q: [String: Any], then: @escaping ([String: Any]) -> Void) {
        let id = nextAsk; nextAsk += 1
        if answersQuestions {
            pendingAsks[id] = then
            emit(EventKind.ask, q.merging(["id": id, "wait": true]) { _, b in b })
        } else {
            emit(EventKind.ask, q.merging(["id": id, "wait": false, "answered": [String: Any]()]) { _, b in b })
            then([:])
        }
    }

    // MARK: Commands

    private func run(_ cmd: String, _ a: [String: Any], _ done: @escaping ([String: Any]?, Error?) -> Void) {
        switch cmd {
        case Cmd.presetsState: done(presetsState(), nil)
        case Cmd.coreInfo: done(["version": "2.5.0-dev (mock)", "first_run": false, "error": "", "init_ms": 1], nil)
        case Cmd.presetsList: done(["result": presetList(JSON.string(a, "type"))], nil)
        case Cmd.presetsSelect:
            let type = JSON.string(a, "type"), name = JSON.string(a, "name")
            switch type {
            case "printer" where Self.printers.contains(name) || hosts.appliedPrinters.contains(name) || settings.userPresets["printer"]?.contains(name) == true:
                if name != printer { invalidateSlice() }   // another printer: the G-code is stale, as in the core
                printer = name
            case "print" where Self.processes.contains(name) || settings.userPresets["print"]?.contains(name) == true:
                process = name
                scene.layerHeight = Float(name.prefix(4)) ?? 0.2
                invalidateSlice()
            case "filament" where Self.filaments.contains { $0.0 == name }:
                let slot = JSON.int(a, "slot")
                if slot >= 0 && slot < filamentSlots.count { filamentSlots[slot] = name }
                if slot == 0 { scene.filamentColor = Self.color(hex: Self.filaments.first { $0.0 == name }!.1); scene.changed() }
                invalidateSlice()
            default:
                return done(nil, Self.error(.invalidConfig, "Preset \"\(name)\" not found", command: cmd))
            }
            settings.presetSelected(type, name)
            emit(EventKind.presets, presetsState())
            emit(EventKind.redraw, [:])
            done(presetsState(), nil)
        case Cmd.configSet where a["type"] == nil:
            done(nil, Self.error(.usage, "missing type", command: cmd, cxx: "orca::CommandError"))   // as the core: str_arg(a, "type")
        case Cmd.filamentCount:
            if JSON.int(a, "delta", 1) > 0 { filamentSlots.append(filamentSlots.last ?? Self.filaments[0].0) }
            else if filamentSlots.count > 1 { filamentSlots.removeLast() }
            emit(EventKind.presets, presetsState())
            done(presetsState(), nil)

        // Settings editor (config.* / presets.save…, MockSettings.swift)
        case Cmd.sendPrepare:
            // As the core: null without objects or a print host; else {started} and the dialog's data as an event.
            guard !scene.objects.isEmpty, hosts.hasHost else { return done(["result": NSNull()], nil) }
            guard scene.isSliced else { return done(nil, Self.error(.usage, "The plate is not sliced", command: cmd)) }
            done(hosts.sendPrepare(gcodeName: "\(scene.objects.first?.name.replacingOccurrences(of: ".stl", with: "") ?? "plate")_mock.gcode"), nil)
        case Cmd.send:
            guard hosts.hasHost else { return done(["result": NSNull()], nil) }
            guard scene.isSliced else { return done(nil, Self.error(.usage, "The plate is not sliced", command: cmd)) }
            done(hosts.send(filename: JSON.string(a, "filename"), action: JSON.string(a, "action", "upload"), storage: JSON.string(a, "storage")), nil)
        case _ where hostCommands.contains(cmd):
            do { done(try hosts.handle(cmd, a, presetsState: { self.presetsState() }), nil) } catch { done(nil, error) }
        case Cmd.configSchema: done(settings.schema, nil)
        case Cmd.settingsLayout: done(["type": settingsType(a), "pages": settings.layoutPages(settingsType(a)), "custom_defs": [String: Any]()], nil)
        case Cmd.layoutLists:   // as the core (Settings.cpp layout_lists): libslic3r's publishable option lists
            done(["publishable_printer_retraction_options": ["retraction_length", "retract_restart_extra", "retraction_speed", "deretraction_speed",
                                                             "retraction_minimum_travel", "retract_when_changing_layer", "wipe", "wipe_distance"],
                  "publishable_printer_z_hop_options": ["z_hop", "z_hop_types", "retract_lift_above", "retract_lift_below"]], nil)
        case Cmd.configGet: done(settings.state(settingsType(a)), nil)
        case Cmd.configSet: done(settings.set(settingsType(a), JSON.string(a, "key"), a["value"] ?? "", index: a["index"] as? Int), nil)
        case Cmd.configReset: done(settings.reset(settingsType(a), JSON.string(a, "key")), nil)
        case Cmd.presetsDiscard:
            settings.discard(settingsType(a))
            done(presetsState(), nil)
        case Cmd.presetsSuggestName: done(["result": settings.suggestName(settingsType(a))], nil)
        case Cmd.presetsValidateName:
            let name = JSON.string(a, "name").trimmingCharacters(in: .whitespaces)
            let taken = presetList(settingsType(a)).contains { JSON.string($0, "name") == name && !JSON.bool($0, "user") }
            let user = presetList(settingsType(a)).contains { JSON.string($0, "name") == name && JSON.bool($0, "user") }
            let (level, info) = name.isEmpty ? ("error", "The name field is not allowed to be empty.")
                : taken ? ("error", "Overwriting a system profile is not allowed.")
                : user ? ("warning", "Preset \"\(name)\" already exists.\nPlease note that saving will overwrite the current preset.") : ("ok", "")
            done(["level": level, "info": info, "existing_project": false], nil)
        case Cmd.presetsSave:
            let type = settingsType(a), name = JSON.string(a, "name")
            // As the core: io before any change when the presets folder can't be written.
            if let dir = userDir?.appendingPathComponent(Self.presetDirs[type] ?? "process", isDirectory: true) {
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                if !FileManager.default.isWritableFile(atPath: dir.path) {
                    return done(nil, Self.error(.IO, "The preset \"\(name)\" could not be saved: the presets folder is not writable.", command: cmd))
                }
            }
            settings.save(type, as: name)
            if type == "printer" { hosts.printerSaved(as: name) }   // Save as… carries the connection
            switch type { case "printer": printer = name; case "print": process = name; default: filamentSlots[0] = name }
            writeUserFile(type, name, values: settings.savedValues(type))
            emit(EventKind.presets, presetsState())
            done(presetsState(), nil)
        case Cmd.presetsDelete:
            // Tab::delete_preset: the selected preset of that type, user presets only; then the
            // first system preset is selected.
            let type = settingsType(a)
            let name = type == "printer" ? printer : type == "print" ? process : filamentSlots[0]
            guard settings.userPresets[type]?.contains(name) == true else {
                return done(nil, Self.error(.usage, "Only user presets can be deleted", command: cmd))
            }
            if let dir = userDir?.appendingPathComponent(Self.presetDirs[type] ?? "process", isDirectory: true),
               FileManager.default.fileExists(atPath: dir.path), !FileManager.default.isWritableFile(atPath: dir.path) {
                return done(nil, Self.error(.IO, "The preset \"\(name)\" could not be deleted: the presets folder is not writable.", command: cmd))
            }
            settings.userPresets[type]?.removeAll { $0 == name }
            removeUserFile(type, name)
            let fallback = type == "printer" ? Self.printers[0] : type == "print" ? Self.processes[3] : Self.filaments[0].0
            run(Cmd.presetsSelect, ["type": type, "name": fallback, "slot": 0], done)
        case Cmd.presetsUserFiles: done(["files": userFiles()], nil)
        case _ where cmd.hasPrefix("cloud."):
            do { done(try cloud.handle(cmd, a), nil) } catch { done(nil, error) }
        case Cmd.projectThumbnail:
            let png = ThreeMFThumbnail.png(at: URL(fileURLWithPath: JSON.string(a, "path")))
            done(png.map { ["image": "data:image/png;base64," + $0.base64EncodedString()] } ?? [:], nil)

        case Cmd.projectNew:
            scene.objects.removeAll(); scene.selection.removeAll(); scene.undoStack.removeAll(); scene.redoStack.removeAll()
            scene.changed(); projectChanged(); done(projectState(), nil)
        case Cmd.projectState: done(projectState(), nil)
        case Cmd.projectLoad:
            // A project the mock saved: restore its scene (the mock's "3MF" is a placeholder file).
            if let path = (a["paths"] as? [String])?.first, path.hasSuffix(".3mf"),
               let snap = projects[(path as NSString).lastPathComponent] {
                scene.objects = snap
                scene.selection = []
                invalidateSlice()
                scene.changed()
                emit(EventKind.project, projectState())
                return done(projectState(), nil)
            }
            load(a, done)
        case Cmd.projectSave:
            let path = JSON.string(a, "path")
            projects[JSON.string(a, "name", (path as NSString).lastPathComponent)] = scene.objects   // the document's name
            do {
                // Shaped like a desktop 3MF (not loadable by OrcaSlicer): a plate thumbnail for Home.
                let c = scene.filamentColor
                let png = MockZip.plateThumbnail(bed: SIMD2(scene.bed.x, scene.bed.y),
                                                 footprints: scene.objects.map { (SIMD2($0.worldMin.x, $0.worldMin.y), SIMD2($0.worldMax.x, $0.worldMax.y)) },
                                                 color: UIColor(red: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1))
                try MockZip.write([("[Content_Types].xml", Data("<Types/>".utf8)),
                                   ("3D/3dmodel.model", Data("<!-- OrcaSlicer mock project, not a real 3MF -->".utf8)),
                                   ("Metadata/plate_1.png", png)], to: URL(fileURLWithPath: path))
                done(["path": path], nil)
            } catch { done(nil, Self.error(.IO, error.localizedDescription, command: cmd)) }
        case Cmd.projectMarkDirty: done(projectState(), nil)
        case Cmd.projectRestoreCheck: done(["available": false], nil)   // the mock keeps no backup
        case Cmd.projectRestore: done(projectState(), nil)
        case Cmd.viewOptions: done(viewOptions, nil)
        case Cmd.viewSet:
            viewOptions[JSON.string(a, "key")] = JSON.bool(a, "on")
            done(viewOptions, nil)
        case Cmd.sectionState, Cmd.sectionSet, Cmd.sectionToggle, Cmd.sectionAlign:   // the ratio only; the mock draws no cut
            if cmd == Cmd.sectionSet { let r = min(max(JSON.double(a, "ratio"), 0), 1); if r == 0 { sectionLast = sectionRatio }; sectionRatio = r }
            if cmd == Cmd.sectionToggle { if sectionRatio > 0 { sectionLast = sectionRatio; sectionRatio = 0 } else { sectionRatio = sectionLast > 0 ? sectionLast : 0.5 } }
            done(["ratio": sectionRatio, "active": sectionRatio > 0], nil)
        case Cmd.clipboardCopy, Cmd.clipboardCut:   // as the core's Clipboard.cpp: the selected objects
            clipboard = scene.objects.filter { scene.selection.contains($0.id) }
            if cmd == Cmd.clipboardCut { return run(Cmd.selectionDelete, [:], done) }
            done(projectState(), nil)
        case Cmd.clipboardPaste:
            guard !clipboard.isEmpty else { return done(projectState(), nil) }
            scene.snapshotForUndo()
            var pasted: Set<Int> = []
            for o in clipboard {
                let c = MockScene.Object(id: scene.nextId, name: o.name, mesh: o.mesh, offset: o.offset + SIMD3(o.mesh.size.x + 5, 0, 0))
                pasted.insert(c.id); scene.nextId += 1; scene.objects.append(c)
            }
            scene.selection = pasted
            scene.changed(); projectChanged(); done(projectState(), nil)
        case Cmd.clipboardCanPaste: done(["result": !clipboard.isEmpty], nil)
        case Cmd.exportSTL, Cmd.exportGeneric3mf:
            // Placeholders (never real meshes): one file, or one per object into `dir`; {result: [files]}.
            guard !scene.objects.isEmpty else { return done(nil, Self.error(.usage, "No objects to export.", command: cmd)) }
            let ext = cmd == Cmd.exportGeneric3mf ? "3mf" : JSON.string(a, "format", "stl")
            var files: [String] = []
            if let dir = a["dir"] as? String {
                try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
                files = scene.objects.map { "\(dir)/\(($0.name as NSString).deletingPathExtension).\(ext)" }
            } else { files = [JSON.string(a, "path")] }
            for f in files { try? Data("solid mock\nendsolid mock\n".utf8).write(to: URL(fileURLWithPath: f)) }
            done(["result": files], nil)
        case Cmd.projectExportSliced:
            // As the core: the plate's G-code in a 3MF (a placeholder here, never printable).
            guard scene.isSliced else { return done(nil, Self.error(.usage, "The plate is not sliced", command: cmd)) }
            do {
                try MockZip.write([("[Content_Types].xml", Data("<Types/>".utf8)),
                                   ("Metadata/plate_1.gcode", Data("; MOCK G-code, not printable\n".utf8))], to: URL(fileURLWithPath: JSON.string(a, "path")))
                done(["result": true], nil)
            } catch { done(nil, Self.error(.IO, error.localizedDescription, command: cmd)) }
        case Cmd.arrange:
            job("Arranging", steps: 6) { [self] in
                scene.snapshotForUndo(); scene.arrange(); projectChanged(); done(projectState(), nil)
            }
        case Cmd.arrangeOptions, "arrange.options.get", Cmd.arrangeOptionsSet, Cmd.arrangeOptionsReset:
            // T30's popup state, kept here only (the mock arrange ignores it).
            if cmd == Cmd.arrangeOptionsReset { arrangeOptions = [:] }
            if cmd == Cmd.arrangeOptionsSet { for (k, v) in a { arrangeOptions[k] = k == "distance" ? max(0, JSON.double(a, k)) : v } }
            let rot = JSON.bool(arrangeOptions, "enable_rotation")
            done(["title": "Arrange options", "mode": "fff", "distance": JSON.double(arrangeOptions, "distance"),
                  "distance_slider": ["min": 0, "max": 100, "format": "%5.2f", "step": 0.05],
                  "enable_rotation": rot,
                  "allow_multi_materials_on_same_plate": JSON.bool(arrangeOptions, "allow_multi_materials_on_same_plate", true),
                  "avoid_extrusion_cali_region": false, "show_avoid_extrusion_cali_region": false,
                  "align_to_y_axis": !rot && JSON.bool(arrangeOptions, "align_to_y_axis"), "align_to_y_axis_enabled": !rot,
                  "labels": [String: String]()], nil)
        case Cmd.orient:
            emit(EventKind.toast, ["text": "Auto orient: the mock engine keeps the current orientation."])
            done(projectState(), nil)
        case Cmd.projectUndo, Cmd.projectRedo:
            let undo = cmd == Cmd.projectUndo
            if let snap = undo ? scene.undoStack.popLast() : scene.redoStack.popLast() {
                if undo { scene.redoStack.append(scene.objects) } else { scene.undoStack.append(scene.objects) }
                scene.objects = snap
                scene.selection = scene.selection.filter { id in snap.contains { $0.id == id } }
                scene.changed(); projectChanged()
            }
            done(projectState(), nil)

        case Cmd.selectionSet:
            let items = JSON.array(a, "items").map { JSON.int($0, "obj", -1) }
            let ids = items.compactMap { $0 >= 0 && $0 < scene.objects.count ? scene.objects[$0].id : nil }
            if JSON.bool(a, "add") { scene.selection.formUnion(ids) } else { scene.selection = Set(ids) }
            projectChanged(selectionOnly: true); done(projectState(), nil)
        case Cmd.selectionAll:   // one plate in the mock: {all_plates} selects the same objects
            scene.selection = Set(scene.objects.map(\.id)); projectChanged(selectionOnly: true); done(projectState(), nil)
        case Cmd.selectionDelete, Cmd.objectsDeleteAll:
            guard !scene.objects.isEmpty else { return done(projectState(), nil) }
            scene.snapshotForUndo()
            if cmd == Cmd.objectsDeleteAll { scene.objects.removeAll() } else { scene.objects.removeAll { scene.selection.contains($0.id) } }
            scene.selection.removeAll(); scene.changed(); projectChanged(); done(projectState(), nil)
        case Cmd.selectionTranslate:   // the drag's commit (Project.cpp translate_selection)
            guard let d = a["delta"] as? [Any], d.count >= 2 else { return done(nil, Self.error(.usage, "key 'delta' not found", command: cmd)) }
            if JSON.bool(a, "snapshot", true) { scene.snapshotForUndo() }
            let v = SIMD3<Float>(Float((d[0] as? NSNumber)?.doubleValue ?? 0), Float((d[1] as? NSNumber)?.doubleValue ?? 0), 0)
            for i in scene.objects.indices where scene.selection.contains(scene.objects[i].id) { scene.objects[i].offset += v }
            scene.changed(); projectChanged(); done(projectState(), nil)
        case Cmd.projectSetBedType:   // round 5 core item B
            let name = JSON.string(a, "bed_type")
            guard Self.bedTypes.contains(name) else { return done(nil, Self.error(.usage, "unsupported bed type \(name)", command: cmd)) }
            bedType = name
            emit(EventKind.presets, presetsState())
            done(presetsState(), nil)
        case "menu.run" where JSON.string(a, "id") == "clone":   // CloneDialog's spec, then objects.clone (T14)
            guard a["value"] != nil else {
                return done(["ui": "clone", "title": "Clone", "label": "Number of copies:", "value": 1, "min": 1, "max": 1000,
                             "arrange_label": "Auto arrange plate after cloning:", "arrange": false,
                             "first": ["label": "Fill bed with instances", "id": "fill_bed"], "id": "clone"], nil)
            }
            run(Cmd.objectsClone, ["copies": JSON.int(a, "value", 1)], done)
        case Cmd.objectsClone:
            scene.snapshotForUndo()
            var copies: Set<Int> = []
            for o in scene.objects where scene.selection.contains(o.id) {
                for k in 1...max(1, JSON.int(a, "copies", 1)) {
                    let c = MockScene.Object(id: scene.nextId, name: o.name, mesh: o.mesh, offset: o.offset + SIMD3(Float(k) * (o.mesh.size.x + 5), 0, 0))
                    copies.insert(c.id); scene.nextId += 1; scene.objects.append(c)
                }
            }
            scene.selection = copies   // as the core: the copies are selected
            scene.changed(); projectChanged(); done(projectState(), nil)
        case Cmd.objectsInstances:
            guard !scene.selection.isEmpty else { return done(projectState(), nil) }
            scene.snapshotForUndo()
            let delta = JSON.int(a, "delta", 1)
            for i in scene.objects.indices where scene.selection.contains(scene.objects[i].id) {
                if delta > 0 {
                    for _ in 0..<delta {
                        let last = scene.objects[i].instances.last ?? scene.objects[i].offset
                        scene.objects[i].instances.append(last + SIMD3(scene.objects[i].mesh.size.x + 1, 0, 0))
                    }
                } else {
                    scene.objects[i].instances.removeLast(min(-delta, scene.objects[i].instances.count))
                }
            }
            scene.changed(); projectChanged(); done(projectState(), nil)
        case Cmd.selectionKeyMove:
            // As the core (GizmoCommands key_move): {dir: [x, y]} is required; 10 mm, 1 mm when slow.
            guard let dir = a["dir"] as? [Any], dir.count >= 2 else {
                return done(nil, Self.error(.usage, "[json.exception.out_of_range.403] key 'dir' not found", command: cmd, cxx: "nlohmann::json::out_of_range"))
            }
            guard !scene.selection.isEmpty else { return done(nil, Self.error(.usage, "nothing selected", command: cmd, cxx: "orca::CommandError")) }
            if JSON.bool(a, "snapshot", true) { scene.snapshotForUndo() }   // a held key's repeats: one undo step
            let step: Float = JSON.bool(a, "slow") ? 1 : 10
            let d = SIMD3<Float>(Float((dir[0] as? NSNumber)?.doubleValue ?? 0), Float((dir[1] as? NSNumber)?.doubleValue ?? 0), 0) * step
            for i in scene.objects.indices where scene.selection.contains(scene.objects[i].id) { scene.objects[i].offset += d }
            scene.changed(); projectChanged(); done(projectState(), nil)

        case Cmd.sliceStart: done(startSlice(), nil)
        case Cmd.sliceCancel:
            cancelSlice()
            done(["result": true], nil)
        case Cmd.sliceGcodeName:
            let base = scene.objects.first.map { ($0.name as NSString).deletingPathExtension } ?? "plate_1"
            let type = Self.filaments.first { $0.0 == filamentSlots[0] }?.2 ?? "PLA"
            done(["result": "\(base)_\(type)_\(Self.formatTime(JSON.double(sliceStats, "time"), compact: true)).gcode"], nil)
        case Cmd.sliceExportGcode: exportGcode(a, done)
        case Cmd.previewInfo: done(previewState(), nil)

        case Cmd.debugRaise:
            done(nil, Self.error(.slicing, "Mock slicing error: an object is placed outside the plate boundary (scripted test).",
                                 command: cmd, cxx: "Slic3r::SlicingError"))
        default:
            done(nil, Self.error(.usage, "Unknown command: \(cmd)", command: cmd, cxx: "orca::CommandError"))
        }
    }

    // MARK: Jobs

    private func job(_ title: String, steps: Int, interval: TimeInterval = 0.05, _ finish: @escaping () -> Void) {
        for i in 0...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + interval * Double(i)) { [self] in
                if i < steps {
                    emit(EventKind.progress, ["text": "\(title)…", "percent": i * 100 / steps])
                } else {
                    emit(EventKind.progress, ["text": "", "percent": 100])
                    finish()
                }
            }
        }
    }

    private func load(_ a: [String: Any], _ done: @escaping ([String: Any]?, Error?) -> Void) {
        let paths = (a["paths"] as? [String]) ?? []
        let names = paths.map { ($0 as NSString).lastPathComponent }
        guard !paths.isEmpty else { return done(nil, Self.error(.usage, "project.load needs paths", command: Cmd.projectLoad)) }
        if let step = paths.first(where: { ["step", "stp"].contains(($0 as NSString).pathExtension.lowercased()) }) {
            // As the core: the STEP mesh question first; {ok: true} loads the model (a placeholder
            // block here), anything else loads nothing and reports nothing.
            return ask(["kind": "step_mesh", "linear": 0.003, "angle": 0.5, "split": false]) { [self] answer in
                guard JSON.bool(answer, "ok") else { return done(projectState(), nil) }
                scene.snapshotForUndo()
                scene.objects.append(MockScene.Object(id: scene.nextId, name: (step as NSString).lastPathComponent, mesh: .cube(20), offset: .zero))
                scene.nextId += 1
                scene.arrange()
                projectChanged()
                done(projectState(), nil)
            }
        }
        emit(EventKind.progress, ["text": "Loading \(names.first ?? "")…", "percent": 10])
        DispatchQueue.global(qos: .userInitiated).async {
            var meshes: [(String, MockMesh)] = []
            var failure: Error?
            for (i, p) in paths.enumerated() {
                do { meshes.append((i < names.count ? names[i] : p, try STLReader.read(URL(fileURLWithPath: p)))) }
                catch { failure = error; break }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [self] in
                emit(EventKind.progress, ["text": "", "percent": 100])
                if let failure {
                    // As the core: the error is a message dialog (Host::ask, answered by default), and the
                    // command returns the unchanged project.
                    return ask(["kind": "message", "caption": "Error", "icon": "error",
                                "message": "Loading of a model file failed. \(failure.localizedDescription)",
                                "buttons": [["id": 5100, "label": "OK"]], "dsa": false, "dsa_label": ""]) { _ in done(self.projectState(), nil) }
                }
                scene.snapshotForUndo()
                if JSON.bool(a, "new_project") { scene.objects.removeAll(); scene.selection.removeAll() }
                for (name, mesh) in meshes {
                    scene.objects.append(MockScene.Object(id: scene.nextId, name: name, mesh: mesh, offset: .zero))
                    scene.nextId += 1
                }
                scene.arrange()
                scene.selection = Set(scene.objects.suffix(meshes.count).map(\.id))
                projectChanged()
                done(projectState(), nil)
            }
        }
    }

    private func startSlice() -> [String: Any] {
        guard sliceJob == 0 else { return ["result": false] }
        if scene.isSliced {   // still valid: the desktop reports the old result again
            emit(EventKind.sliceStarted, ["plate": 0])
            emit(EventKind.slice, ev(["state": "done", "percent": 100, "warnings": []]).merging(sliceStats) { a, _ in a })
            emit(EventKind.sliceFinished, ["canceled": false])
            return ["result": true]
        }
        emit(EventKind.sliceStarted, ["plate": 0])
        if scene.objects.isEmpty {
            emit(EventKind.slice, ev(["state": "empty",
                                   "text": "Nothing to be sliced, either the print is empty or no object is fully inside the print volume."]))
            emit(EventKind.sliceFinished, ["canceled": false])
            return ["result": true]
        }
        if let bad = scene.objects.first(where: scene.isOutside) {
            emit(EventKind.slice, ev(["state": "error",
                                   "text": "\(bad.name) is placed outside the plate boundary or exceeds the height limit."]))
            emit(EventKind.sliceFinished, ["canceled": false])
            return ["result": true]
        }
        let id = Int.random(in: 1...Int.max)
        sliceJob = id
        let stages = ["Slicing mesh", "Generating perimeters", "Preparing infill", "Generating support material", "Generating skirt & brim", "Exporting G-code"]
        let steps = 30
        for i in 0...steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.06 * Double(i)) { [self] in
                guard sliceJob == id else { return }
                if i < steps {
                    let stage = stages[min(stages.count - 1, i * stages.count / steps)]
                    emit(EventKind.slice, ev(["state": "progress", "percent": i * 100 / steps, "text": stage]))
                    return
                }
                sliceJob = 0
                scene.slicedRevision = scene.revision
                let layers = scene.layerCount
                scene.layerRange = (0, max(0, layers - 1))
                let volume = scene.objects.reduce(Float(0)) { $0 + $1.mesh.size.x * $1.mesh.size.y * $1.mesh.size.z } * 0.25
                let grams = Double(volume) * 1.24 / 1000
                sliceStats = ["time": Double(layers) * 11 + Double(volume) / 40, "weight": grams,
                              "filament_m": grams / 2.98, "cost": grams * 0.02, "conflict": ""]
                emit(EventKind.slice, ev(["state": "done", "percent": 100, "warnings": []]).merging(sliceStats) { a, _ in a })
                emit(EventKind.preview, previewState())
                emit(EventKind.sliceFinished, ["canceled": false])
                emit(EventKind.redraw, [:])
                projectChanged()
            }
        }
        return ["result": true]
    }

    private func exportGcode(_ a: [String: Any], _ done: @escaping ([String: Any]?, Error?) -> Void) {
        guard scene.isSliced else {
            return done(nil, Self.error(.usage, "The plate is not sliced yet.", command: Cmd.sliceExportGcode))
        }
        let path = JSON.string(a, "path")
        guard !path.isEmpty else { return done(nil, Self.error(.usage, "slice.export_gcode needs a path", command: Cmd.sliceExportGcode)) }
        job("Exporting G-code", steps: 4) { [self] in
            // Comments only: a mock file must never be printable.
            var text = "; MOCK G-code written by OrcaSlicer's MockEngine (round 2). Not printable.\n"
            text += "; printer_settings_id = \(printer)\n; print_settings_id = \(process)\n; filament_settings_id = \(filamentSlots.joined(separator: ";"))\n"
            text += "; curr_bed_type = \(bedType)\n; total layers count = \(scene.layerCount)\n"
            text += "; estimated printing time (normal mode) = \(Self.formatTime(JSON.double(sliceStats, "time")))\n"
            for o in scene.objects { text += "; object \(o.name): \(o.mesh.triangleCount) facets\n" }
            for l in 0..<scene.layerCount { text += ";LAYER_CHANGE\n;Z:\(String(format: "%.2f", Float(l + 1) * scene.layerHeight))\n" }
            do {
                try text.write(toFile: path, atomically: true, encoding: .utf8)
                done(["result": path], nil)
            } catch {
                done(nil, Self.error(.IO, error.localizedDescription, command: Cmd.sliceExportGcode, cxx: "Slic3r::FileIOError"))
            }
        }
    }

    // MARK: State payloads (Android core shapes)

    private func presetJSON(_ name: String, selected: Bool = true) -> [String: Any] {
        let user = settings.userPresets.values.contains { $0.contains(name) }
        let type = Self.printers.contains(name) || settings.userPresets["printer"]?.contains(name) == true ? "printer"
            : Self.processes.contains(name) || settings.userPresets["print"]?.contains(name) == true ? "print" : "filament"
        return ["name": name, "label": name, "selected": selected, "compatible": true, "visible": true,
                "dirty": selected && settings.isDirty(type), "system": !user, "user": user]
    }

    private func presetList(_ type: String) -> [[String: Any]] {
        switch type {
        case "printer": return (Self.printers + hosts.appliedPrinters + (settings.userPresets["printer"] ?? [])).map { presetJSON($0, selected: $0 == printer) }
        case "print": return (Self.processes + (settings.userPresets["print"] ?? [])).map { presetJSON($0, selected: $0 == process) }
        case "filament":
            return Self.filaments.map { f in
                presetJSON(f.0, selected: f.0 == filamentSlots[0]).merging(["color": f.1, "filament_type": f.2]) { a, _ in a }
            } + (settings.userPresets["filament"] ?? []).map { presetJSON($0, selected: $0 == filamentSlots[0]) }
        case "bed_type": return Self.bedTypes.map { ["name": $0, "label": $0, "selected": $0 == bedType] }
        default: return []
        }
    }

    private func presetsState() -> [String: Any] {
        let slots: [[String: Any]] = filamentSlots.map { name in
            let f = Self.filaments.first { $0.0 == name }
            return ["name": name, "label": name, "color": f?.1 ?? "#FFFFFF", "type": f?.2 ?? "", "compatible": true, "mixed": false]
        }
        var p = presetJSON(printer)
        p["model"] = "Qidi X-Plus 4"; p["nozzle_diameter"] = printer.contains("0.6") ? 0.6 : 0.4
        // Round 5 core item B: the project's plate type and the printer's choices.
        p["bed_type"] = bedType
        p["bed_types"] = Self.bedTypes.map { ["name": $0, "label": $0, "selected": $0 == bedType] }
        p["bed_type_enabled"] = true
        return ["printer": p, "print": presetJSON(process), "filament": presetJSON(filamentSlots[0]),
                "filaments": slots, "technology": "FFF", "extruders": 1, "bbl": false]
    }

    private func projectState() -> [String: Any] {
        let objs: [[String: Any]] = scene.objects.map { o in
            ["name": o.name, "printable": true, "facets": o.mesh.triangleCount,
             "size": [o.mesh.size.x, o.mesh.size.y, o.mesh.size.z].map(Double.init),
             "instances": ([o.offset] + o.instances).map { off in
                 ["plate": 0, "outside": scene.isOutside(o), "printable": true, "offset": [off.x, off.y, off.z].map(Double.init)] as [String: Any] },
             "volumes": [["name": o.name, "type": "model_part"]]]
        }
        let sel: [[String: Any]] = scene.objects.enumerated().compactMap { i, o in
            scene.selection.contains(o.id) ? ["obj": i, "inst": 0, "vol": -1] : nil
        }
        return ["objects": objs,
                "plates": [["name": "", "locked": false, "count": scene.objects.count,
                            "outside": scene.objects.contains(where: scene.isOutside), "sliced": scene.isSliced]],
                "current_plate": 0, "selection": sel,
                "can_undo": !scene.undoStack.isEmpty, "can_redo": !scene.redoStack.isEmpty,
                "undo_name": scene.undoStack.isEmpty ? "" : "Edit", "redo_name": scene.redoStack.isEmpty ? "" : "Edit",
                "project": "Untitled", "dirty": !scene.objects.isEmpty]
    }

    private func previewState() -> [String: Any] {
        guard scene.isSliced else { return ["loaded": false] }
        let n = scene.layerCount
        let zs = (0..<n).map { Double(Float($0 + 1) * scene.layerHeight) }
        return ["loaded": true, "plate": 0, "layers": zs, "layer_range": [scene.layerRange.0, scene.layerRange.1],
                "full_range": [0, max(0, n - 1)], "view_type": 0, "time": JSON.double(sliceStats, "time"),
                "weight": JSON.double(sliceStats, "weight"), "filament_m": JSON.double(sliceStats, "filament_m"),
                "view_range": [0, max(0, n - 1)], "options": [] as [Any], "range": NSNull(), "tool_colors": [] as [Any],
                "roles": Self.previewRoles.map { ["role": $0.0, "visible": true, "color": $0.1, "time": 0.0] as [String: Any] }]
    }

    // MARK: Helpers

    private func invalidateSlice() {
        if scene.slicedRevision >= 0 { scene.slicedRevision = -1; projectChanged() }
    }

    /// Called after any edit (also from MockViewport drags): the sidebar and every canvas update.
    private func projectChanged(selectionOnly: Bool = false) {
        if !selectionOnly { cancelSlice() }   // an edit invalidates a running slice, as on the desktop
        emit(EventKind.project, projectState())
        emit(EventKind.redraw, [:])
    }

    private func emit(_ kind: String, _ data: [String: Any]) { onEvent?(kind, data) }

    // MARK: User preset files (the real core's user/<id>/{machine,process,filament}/)

    private static let presetDirs = ["printer": "machine", "print": "process", "filament": "filament"]
    /// Its own folder, so the cleanup in userFiles() never touches the real core's user/<id>/.
    private var userDir: URL? { dataDir?.appendingPathComponent("MockUserPresets", isDirectory: true) }

    /// A user preset in the desktop's format, with the `.info` sync file beside it as the core
    /// writes one (the presets backup must never copy it).
    private func writeUserFile(_ type: String, _ name: String, values: [String: Any]) {
        guard let dir = userDir?.appendingPathComponent(Self.presetDirs[type] ?? "process", isDirectory: true) else { return }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var j: [String: Any] = ["name": name, "from": "User", "version": "2.5.0.0", "inherits": ""]
        for (k, v) in values where j[k] == nil { j[k] = v }
        if let data = try? JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent(name + ".json"), options: .atomic)
        }
        try? Data("sync_info = \nuser_id = mock-user\nsetting_id = \nbase_id = \nupdated_time = 0\n".utf8)
            .write(to: dir.appendingPathComponent(name + ".info"))
    }

    private func removeUserFile(_ type: String, _ name: String) {
        guard let dir = userDir?.appendingPathComponent(Self.presetDirs[type] ?? "process", isDirectory: true) else { return }
        for ext in ["json", "info"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(name).\(ext)")) }
    }

    /// presets.user_files: every user preset's file (written when missing, e.g. a connection saved
    /// through printhost.ok); files of presets that no longer exist are removed, as the core would
    /// not have them.
    private func userFiles() -> [[String: Any]] {
        guard let root = userDir else { return [] }
        let fm = FileManager.default
        var out: [[String: Any]] = []
        for type in ["printer", "print", "filament"] {
            let dir = root.appendingPathComponent(Self.presetDirs[type]!, isDirectory: true)
            let names = settings.userPresets[type] ?? []
            for name in names {
                let f = dir.appendingPathComponent(name + ".json")
                if !fm.fileExists(atPath: f.path) { writeUserFile(type, name, values: [:]) }
                out.append(["type": type, "name": name, "path": f.path])
            }
            for f in (try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
            where !names.contains(f.deletingPathExtension().lastPathComponent) {
                try? fm.removeItem(at: f)
            }
        }
        return out
    }

    static func error(_ code: OCError.Code, _ message: String, command: String, cxx: String = "std::runtime_error") -> NSError {
        NSError(domain: OCErrorDomain, code: code.rawValue,
                userInfo: [NSLocalizedDescriptionKey: message, OCErrorCommandKey: command, OCErrorCxxTypeKey: cxx])
    }

    static func color(hex: String) -> SIMD4<Float> {
        var v: UInt64 = 0
        Scanner(string: hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))).scanHexInt64(&v)
        return SIMD4(Float((v >> 16) & 0xFF) / 255, Float((v >> 8) & 0xFF) / 255, Float(v & 0xFF) / 255, 1)
    }

    static func formatTime(_ s: Double, compact: Bool = false) -> String {
        let t = Int(s), h = t / 3600, m = (t % 3600) / 60
        if compact { return h > 0 ? "\(h)h\(m)m" : "\(m)m\(t % 60)s" }
        return h > 0 ? "\(h)h \(m)m \(t % 60)s" : "\(m)m \(t % 60)s"
    }
}

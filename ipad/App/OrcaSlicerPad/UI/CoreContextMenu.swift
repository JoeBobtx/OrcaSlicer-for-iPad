import SwiftUI
import UIKit

// Round 5b (Done 6): the canvas's context menus come from the core (menu.get, menu.run) for an
// object, a part, several objects and the empty canvas. Translated from the Android client
// (LucasCoraca/orcaslicer-android, AGPL-3.0): prepare/ContextMenu.kt (OrcaContextMenu, MenuItems,
// runMenu, handleMenuResult, MenuDialogs).
extension MainViewController {
    /// Items that open a tool this build does not have yet: greyed out, with "Not built yet".
    static func menuItemNotBuilt(_ id: String) -> Bool {
        let ids: Set<String> = []
        return ids.contains(id)
    }

    /// The menu for a long press or right click at a canvas point: first the desktop's selection
    /// change (a press on an unselected object selects it, on the empty canvas clears it), then
    /// menu.get's items for that selection, loaded when the menu opens.
    /// Started as soon as the long press is recognised (configurationForMenuAtLocation): the
    /// selection change and menu.get then run during UIKit's lift animation (~0.6 s), so the menu
    /// opens filled instead of empty for another ~0.35 s.
    /// `resolve`: the press's pick was answered "busy" (the engine busy with a scene copy older than the model), so the
    /// object is not known yet: it picks again after each frame, as a busy tap does, and gives the object (or the plate
    /// whose empty bed it is) once the core answers; nil (a grabber, a tool open off the object, still busy after 2 s,
    /// or called off) leaves the menu empty and the selection alone.
    /// `keepSelection`: a press off the objects leaves the selection alone (a right press that moved).
    func prefetchCoreMenu(object: CoreMenuFetch.Press?, plate: Int? = nil, keepSelection: Bool = false,
                          resolve: CoreMenuFetch.Resolve? = nil) -> CoreMenuFetch {
        let fetch = CoreMenuFetch()
        fetch.object = object
        fetch.plate = plate
        fetch.keepSelection = keepSelection
        fetch.resolve = resolve
        fetch.task = Task { @MainActor [weak self] in
            // UIKit asks for the configuration near touch-down, before it knows the press is not a
            // drag. Wait a little and give way to a drag: the core's dragStart answers NO (a camera
            // turn) while another call holds the engine lock, so this must not run as a drag starts.
            try? await Task.sleep(for: .milliseconds(300))
            guard let self, !Task.isCancelled else { return [] }
            var object = object, plate = plate
            if let resolve {
                guard let r = await resolve(), !Task.isCancelled else {
                    if !Task.isCancelled { fetch.items = [] }
                    return []
                }
                object = r.object; plate = r.plate
                fetch.object = object
                fetch.resolve = nil
            }
            fetch.started = true
            // A moved right press the core first answered "busy" for, on empty space after all: nothing changes.
            if keepSelection, object == nil, plate == nil, self.app.hasSelection { fetch.items = []; return [] }
            if let o = object {
                if let item = self.app.pressSelection(obj: o.obj, inst: o.inst, vol: o.vol) {
                    _ = await self.app.run(Cmd.selectionSet, ["items": [["obj": item[0], "inst": item[1], "vol": item[2]]]])
                    MenuTiming.mark("selected")
                }
            } else if self.app.hasSelection, !keepSelection {
                _ = await self.app.run(Cmd.selectionSet, ["items": [Any]()])
                MenuTiming.mark("deselected")
            }
            // No object under the press but a plate's bed: PartPlate's menu (menu.get {plate}).
            let items = await self.app.menuItems(plate: object == nil ? plate : nil)
            MenuTiming.mark("menu.get")
            fetch.items = items
            return items
        }
        return fetch
    }

    func coreContextMenu(_ fetch: CoreMenuFetch) -> UIMenu {
        UIMenu(children: [UIDeferredMenuElement.uncached { [weak self] completion in
            guard let self else { return completion([]) }
            MenuTiming.mark("asked")
            let fill = { (items: [[String: Any]]) in
                completion(self.coreMenuElements(items, at: fetch.point))
                MenuTiming.mark("filled")
                MenuTiming.finish()
            }
            // Already fetched (the usual case): fill now. A Task would wait for the main thread,
            // which is busy with the menu's opening animation (~0.12 s of an empty menu).
            if let items = fetch.items { return fill(items) }
            Task { @MainActor in
                let items = await fetch.task?.value ?? []
                // Called off by a drag that UIKit did not see as one: fetch now after all.
                if !fetch.started { return fill(await self.prefetchCoreMenu(object: fetch.object, plate: fetch.plate, keepSelection: fetch.keepSelection,
                                                                                         resolve: fetch.resolve).task?.value ?? []) }
                fill(items)
            }
        }])
    }

    /// MenuItems: separators split the menu into inline sections, `children` become submenus,
    /// `checked` a check mark, `enabled: false` a greyed item (a greyed submenu greys everything in it).
    /// 2.5.1's disabled `header:*` items ("Mirror:", "Split:" in Transform / Modify) are section labels: each heads
    /// an inline section titled with its label, holding the items after it up to the next separator.
    /// `point`: where the canvas menu was asked for (points), passed on to items that place something there.
    /// `extra`: sent with every item's menu.run (T36: a height range's `obj` and `range` for its Add Settings items).
    func menuElements(_ items: [[String: Any]], at point: CGPoint? = nil, disabled: Bool = false, extra: [String: Any] = [:]) -> [UIMenuElement] {
        var sections: [(title: String, items: [UIMenuElement])] = [("", [])]
        for n in items {
            if JSON.bool(n, "separator") { sections.append(("", [])); continue }
            let label = JSON.string(n, "label"), id = JSON.string(n, "id")
            if id.hasPrefix("header:") { sections.append((label, [])); continue }
            let icon = Self.menuIcon(n)
            let off = disabled || !JSON.bool(n, "enabled", true)
            if n["children"] != nil, JSON.array(n, "children").isEmpty {
                // 2.5.1 shows an empty submenu greyed ("Merge with" with no other filament to merge into).
                let a = UIAction(title: label, image: icon, attributes: .disabled) { _ in }
                a.accessibilityIdentifier = "menu-sub-\(label)"
                sections[sections.count - 1].items.append(a)
                continue
            }
            if n["children"] != nil {
                let sub = UIMenu(title: label, image: icon, children: menuElements(JSON.array(n, "children"), at: point, disabled: off, extra: extra))
                sections[sections.count - 1].items.append(sub)
                continue
            }
            let notBuilt = Self.menuItemNotBuilt(id)
            let a = UIAction(title: label, image: icon) { [weak self] _ in self?.runMenu(id, extra, at: point) }
            if n["checked"] != nil { a.state = JSON.bool(n, "checked") ? .on : .off }
            if off || notBuilt { a.attributes.insert(.disabled) }
            if notBuilt { a.subtitle = "Not built yet" }
            if id == "delete" { a.attributes.insert(.destructive) }
            let shortcut = JSON.string(n, "shortcut")
            if !shortcut.isEmpty && !notBuilt { a.subtitle = macShortcut(shortcut) }
            a.accessibilityIdentifier = "menu-\(id)"
            sections[sections.count - 1].items.append(a)
        }
        return sections.filter { !$0.items.isEmpty }.map { UIMenu(title: $0.title, options: .displayInline, children: $0.items) }
    }

    /// A menu's elements, or one greyed "No actions" when the core has none.
    func coreMenuElements(_ items: [[String: Any]], at point: CGPoint? = nil, extra: [String: Any] = [:]) -> [UIMenuElement] {
        items.isEmpty ? [UIAction(title: "No actions", attributes: .disabled) { _ in }] : menuElements(items, at: point, extra: extra)
    }

    /// The item's Orca icon, or a filament colour swatch.
    static func menuIcon(_ n: [String: Any]) -> UIImage? {
        let color = JSON.string(n, "color")
        if !color.isEmpty, let c = UIColor(hex: color) {
            return UIGraphicsImageRenderer(size: CGSize(width: 16, height: 16)).image { ctx in
                c.setFill(); UIColor.separator.setStroke()
                let p = UIBezierPath(roundedRect: CGRect(x: 1, y: 1, width: 14, height: 14), cornerRadius: 2)
                p.fill(); p.stroke()
            }.withRenderingMode(.alwaysOriginal)
        }
        let icon = JSON.string(n, "icon")
        return icon.isEmpty ? nil : UIImage(named: icon)
    }

    /// The app's plate menus (the chip, the object list's plate rows): the core's plate menu ids act on the
    /// current plate, so that plate is made current first, as menu.get {plate} does for the canvas menu.
    func runPlateMenu(_ plate: Int, _ id: String) {
        Task { @MainActor in
            if app.currentPlate != plate { _ = await app.run("plate.select", ["plate": plate]) }
            runMenu(id)
        }
    }

    /// runMenu: menu.run {id, …extra}, then handleMenuResult.
    /// `point`: the canvas menu's position (GLCanvas3D::get_popup_menu_position), for Add text's placement.
    func runMenu(_ id: String, _ extra: [String: Any] = [:], at point: CGPoint? = nil) {
        Task { @MainActor in
            var extra = extra
            // T29: Add Shape / Add part ▸ a shape asks its size first (PrimitiveSizeDialog); Cancel adds nothing.
            let parts = id.split(separator: ":")
            if parts.count == 3, parts[0] == "add", extra["size"] == nil {
                guard let more = await app.shapeSizeArgs(String(parts[2])) else { return }
                extra.merge(more) { a, _ in a }
            }
            guard let r = await app.menuRun(id, extra) else { return }
            // ObjectList::load_generic_subobject ends with switch_to_object, so the new part shows in the list.
            if parts.count == 3, parts[0] == "add", JSON.string(r, "ui").isEmpty { win.processObjectsMode = true }
            handleMenuResult(r, id, at: point)
        }
    }

    /// handleMenuResult: project.state is already applied by AppModel.run; the rest is the app's
    /// side (dialogs, pickers, gizmos). A tool this build lacks says "not built yet".
    func handleMenuResult(_ r: [String: Any], _ id: String, at point: CGPoint? = nil) {
        let notice = JSON.string(r, "notice")
        if !notice.isEmpty { app.toast(notice) }
        let tip = JSON.dict(r, "tip")
        if !tip.isEmpty { app.alert = AlertInfo(title: JSON.string(tip, "title"), message: JSON.string(tip, "text")) }
        switch JSON.string(r, "ui") {
        case "": break
        case "rename": askRename()
        case "number": askNumber(r)
        case "clone": presentCloneDialog(r)   // CloneDialog (also Edit ▸ Clone Selected)
        case "settings_choice": presentSettingsChoice(r)   // Add Settings ▸ <category>: wxMultiChoiceDialog "Select settings"
        case "confirm":
            let a = UIAlertController(title: nil, message: JSON.string(r, "text"), preferredStyle: .alert)
            a.addAction(UIAlertAction(title: "Yes", style: .default) { [weak self] _ in self?.runMenu(JSON.string(r, "id", id), ["confirmed": true]) })
            a.addAction(UIAlertAction(title: "No", style: .cancel))
            presentWhenFree(a)
        case "import": presentImportPicker()
        case "layers":   // Height Range Modifier (ObjectList::layers_editing): the Layers row selected, its ranges panel shown
            let labels = JSON.dict(JSON.dict(r, "layers"), "labels").compactMapValues { $0 as? String }
            if !labels.isEmpty && labels != app.layerLabels { app.layerLabels = labels }
            let obj = JSON.int(r, "obj", -1)
            win.processObjectsMode = true   // GUI_Factories.cpp: layers_editing, then switch_to_object
            if obj >= 0 { Task { _ = await app.listSelect(.layerRoot(obj), order: [.layerRoot(obj)], mods: []) } }
        case "load_part": presentLoadPartPicker(type: JSON.string(r, "type", "part"))   // Add Part / Modifier / … ▸ Load…
        case "export":   // More ▸ Export as one STL / as STLs / one DRC / as DRCs: the selection only
            let what = JSON.string(r, "what")
            Task { await app.exportModels(Cmd.exportSTL, format: what.hasPrefix("drc") ? "drc" : nil, multi: what.hasSuffix("s"), selectionOnly: true) }
        case "reload": Task { await reloadFromDisk() }
        case "plate_rename": renamePlatePrompt(JSON.int(r, "plate", app.currentPlate))   // PartPlate menu ▸ Rename
        case "reload_all": Task { await reloadFromDisk(all: true) }   // PartPlate menu ▸ Reload All
        case "replace": presentReplacePicker(all: false)        // Replace with 3D file...
        case "replace_all": presentReplacePicker(all: true)     // Replace all with 3D files...
        case "object_table": actions.openObjectTable()   // Edit in Parameter Table (ObjectTableDialog)
        case "objects_mode":   // Edit Process Settings: the selected object's own settings
            if let id = app.selection.sorted().first, let o = app.objects.first(where: { $0.id == id }) {
                // a part's menu: the part's own settings (GUI_ObjectSettings' tab for itVolume)
                let part = app.selectionItems.count == 1 ? app.selectionItems[0][2] : -1
                if let p = o.parts.first(where: { $0.id == part }) {
                    actions.editObjectSettings(SettingsTarget(obj: o.id, vol: p.id, title: "\(o.name) ▸ \(p.name)"))
                } else {
                    actions.editObjectSettings(SettingsTarget(obj: o.id, vol: nil, title: o.name))
                }
            }
        case "labels": app.redraw.send()
        // T38: the filament menu's Edit / the slot's edit button (filaments.edit bound the slot): its Filament settings.
        case "filament_settings": showSettings(.filament)
        // The combos' last rows: the filament set (filaments.set.*), the printer selection (vendors.*).
        case "filament_set": win.filamentSet = true
        case "printer_wizard": win.printerSelection = true
        // T19: Create Filament (Plater::priv::on_create_filament) and a custom filament's Edit Filament (modify_filament).
        case "create_filament": actions.openCreateFilament()
        case "modify_filament": actions.openEditFilament(JSON.string(r, "filament_id"))
        // The printer combo's "Create printer" row (Sidebar::create_printer_preset): the create_printer.* sheet.
        case "create_printer": actions.openCreatePrinter()
        case "gizmo":
            let g = JSON.string(r, "gizmo")
            // Any tool whose panel this build has (the toolbar's built gizmo tools). Add text / SVG name the volume
            // type, and the new volume goes where the canvas menu was asked for (add_volume_with_gizmo).
            guard CanvasTool.all.contains(where: { $0.gizmo == g && $0.built }) else { app.toast("\(g): not built yet"); break }
            var args: [String: Any] = [:]
            let type = JSON.string(r, "type")
            if !type.isEmpty {
                args["type"] = type
                if let p = point { args["x"] = p.x * canvas.contentScaleFactor; args["y"] = p.y * canvas.contentScaleFactor }
            }
            // Add ▸ SVG: the file first (GLGizmoSVG::create_volume); Edit SVG opens the selected one.
            if g == SvgPanelView.gizmo && !type.isEmpty { addSVG(args) } else { openGizmo(g, args) }
        default:
            app.toast("Not built yet")
        }
    }

    /// Reload from disk (Plater::reload_from_disk; Reload All: reload_all_from_disk): the working copies brought up to date
    /// with their documents, then the core's reload. A file it does not find is asked for, as on the desktop.
    func reloadFromDisk(all: Bool = false) async {
        let refreshed = await app.drive.refreshWorkingCopies()
        let cmd = all ? "object.reload_all" : Cmd.objectReload
        var located: [String: String] = [:]
        guard var r = await app.run(cmd, [:]) else { return }
        // First the copies the app can bring back itself; the core then names what is still missing.
        for m in JSON.array(r, "missing") {
            let source = JSON.string(m, "source")
            if let file = await app.drive.restoreImport(source, objectFile: JSON.string(m, "object_file")) { located[source] = file.path }
        }
        let question = JSON.string(r, "replace_question")
        var missing = JSON.array(r, "missing").filter { located[JSON.string($0, "source")] == nil }
        while let m = missing.popLast() {
            let source = JSON.string(m, "source"), name = JSON.string(m, "name")
            guard await ask("Please select a file (\(name)):", title: "Reload from disk", yes: "Select…", no: "Cancel"),
                  let picked = await ReloadFilePicker.pick(from: topPresenter, folder: app.drive.folder(.models)) else { return }
            guard DriveFolder.canImport(picked) else {
                app.report(EngineError(kind: "Open", message: "OrcaSlicer can't open \(picked.lastPathComponent)."))
                return
            }
            let same = picked.lastPathComponent.caseInsensitiveCompare(name) == .orderedSame
            if !same {
                guard await ask(question, title: "Message", yes: "Yes", no: "No") else { located[source] = ""; continue }
            }
            do { located[source] = try await app.drive.importToWorkingCopy(picked).path } catch { app.report(error); return }
            guard same else { continue }
            for other in missing {   // the other missing files, when they are next to the picked one
                if let file = await app.drive.importSibling(of: picked, name: JSON.string(other, "name")) { located[JSON.string(other, "source")] = file.path }
            }
            missing.removeAll { located[JSON.string($0, "source")] != nil }
        }
        if !located.isEmpty {
            guard let again = await app.run(cmd, ["located": located]) else { return }
            r = again
        }
        let notice = JSON.string(r, "notice")
        log("reload\(all ? " all" : ""): \(refreshed) working cop\(refreshed == 1 ? "y" : "ies") refreshed, \(located.count) located\(notice.isEmpty ? "" : ", " + notice)")
        if notice.isEmpty { app.toast("Reloaded from disk") } else { app.alert = AlertInfo(title: "Error during reload", message: notice) }
    }

    /// A two-button question; `yes` is the default.
    private func ask(_ message: String, title: String, yes: String, no: String) async -> Bool {
        await withCheckedContinuation { c in
            let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
            a.addAction(UIAlertAction(title: no, style: .cancel) { _ in c.resume(returning: false) })
            let ok = UIAlertAction(title: yes, style: .default) { _ in c.resume(returning: true) }
            a.addAction(ok)
            a.preferredAction = ok
            #if DEBUG
            ReloadFilePicker.pressForTest = { [weak a] yes in
                ReloadFilePicker.pressForTest = nil
                a?.dismiss(animated: false) { c.resume(returning: yes) }
            }
            #endif
            topPresenter.present(a, animated: true)
        }
    }

    /// The "rename" dialog (Renaming: Enter new name), for the selected object or part.
    private func askRename() {
        // T37: a selected part is renamed as a part (object.rename {obj, vol}).
        let ps = app.partSelection
        let part = ps.count == 2 ? app.objects.first(where: { $0.id == ps[0] })?.parts.first(where: { $0.id == ps[1] }) : nil
        guard let obj = part != nil ? ps[0] : app.selection.sorted().first, let o = app.objects.first(where: { $0.id == obj }) else { return }
        let vol = part?.id ?? -1
        let a = UIAlertController(title: "Renaming", message: "Enter new name:", preferredStyle: .alert)
        a.addTextField { $0.text = part?.name ?? o.name; $0.clearButtonMode = .whileEditing }
        a.addAction(UIAlertAction(title: "OK", style: .default) { [weak self, weak a] _ in
            let name = a?.textFields?.first?.text?.trimmingCharacters(in: .whitespaces) ?? ""
            if !name.isEmpty { self?.app.renameObject(obj: obj, vol: vol, name: name) }
        })
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        presentWhenFree(a)
    }

    /// "number" (Set number of instances: GetNumberFromUser).
    private func askNumber(_ r: [String: Any]) {
        let a = UIAlertController(title: JSON.string(r, "title"), message: JSON.string(r, "label"), preferredStyle: .alert)
        a.addTextField { $0.text = String(JSON.int(r, "value")); $0.keyboardType = .numberPad }
        a.addAction(UIAlertAction(title: "OK", style: .default) { [weak self, weak a] _ in
            guard let v = Int(a?.textFields?.first?.text ?? "") else { return }
            self?.runMenu(JSON.string(r, "id"), ["value": v])
        })
        a.addAction(UIAlertAction(title: "Cancel", style: .cancel))
        presentWhenFree(a)
    }

    /// 2.5.1's CloneDialog from the core's spec (menu.run {id: "clone"}): OK runs menu.run {id, value, arrange},
    /// Fill the spec's `first` id (fill_bed), Cancel nothing.
    func presentCloneDialog(_ spec: [String: Any]) {
        let model = CloneDialogModel(spec: spec)
        weak var host: UIViewController?
        let view = CloneDialogView(model: model) { [weak self] answer in
            host?.dismiss(animated: true)
            CloneDialogModel.shown = nil
            switch answer {
            case .ok(let n, let arrange): self?.runMenu(model.id, ["value": n, "arrange": arrange])
            case .fill: self?.runMenu(model.firstID)
            case .cancel: break
            }
        }
        let h = UIHostingController(rootView: view)
        host = h
        h.modalPresentationStyle = .formSheet
        h.preferredContentSize = CGSize(width: 440, height: 230)
        h.view.accessibilityIdentifier = "cloneCount"
        CloneDialogModel.shown = model
        presentWhenFree(h)
    }

    /// T36: Add Settings ▸ <category> (get_settings_choice: a wxMultiChoiceDialog with the item's own keys ticked). OK sends
    /// menu.run {id, obj, vol / range, value: ticked keys}: the core adds the new keys and removes the unticked ones in
    /// one undo step, "Add Settings".
    func presentSettingsChoice(_ spec: [String: Any]) {
        let model = SettingsChoiceModel(spec: spec)
        weak var host: UIViewController?
        let view = SettingsChoiceView(model: model) { [weak self] ok in
            host?.dismiss(animated: true)
            SettingsChoiceModel.shown = nil
            if ok { self?.runMenu(model.id, model.answer) }
        }
        let h = UIHostingController(rootView: view)
        host = h
        h.modalPresentationStyle = .formSheet
        h.preferredContentSize = CGSize(width: 420, height: min(560, 150 + CGFloat(model.keys.count) * 40))
        SettingsChoiceModel.shown = model
        presentWhenFree(h)
    }
}

extension WindowActions {
    func prefetchCoreMenu(object: CoreMenuFetch.Press?, plate: Int? = nil, keepSelection: Bool = false,
                          resolve: CoreMenuFetch.Resolve? = nil) -> CoreMenuFetch? {
        vc?.prefetchCoreMenu(object: object, plate: plate, keepSelection: keepSelection, resolve: resolve)
    }
    func coreContextMenu(_ fetch: CoreMenuFetch) -> UIMenu? { vc?.coreContextMenu(fetch) }
    func coreMenuElements(_ items: [[String: Any]], extra: [String: Any] = [:]) -> [UIMenuElement] { vc?.coreMenuElements(items, extra: extra) ?? [] }
    func runMenu(_ id: String, _ extra: [String: Any] = [:]) { vc?.runMenu(id, extra) }
}

extension UIColor {
    /// "#RRGGBB" (the core's filament colours).
    /// "#RRGGBB" (the desktop's colour fields store this form).
    var hexRGB: String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        getRed(&r, green: &g, blue: &b, alpha: &a)
        let c = { (v: CGFloat) in Int((max(0, min(1, v)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", c(r), c(g), c(b))
    }

    /// The same with the opacity: "#RRGGBBAA", "#RRGGBB" when opaque.
    var hexRGBA: String {
        var a: CGFloat = 1
        getRed(nil, green: nil, blue: nil, alpha: &a)
        return (hexRGB + String(format: "%02X", Int((max(0, min(1, a)) * 255).rounded()))).canonicalHex
    }

    convenience init?(hex: String) {
        let h = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        guard h.count >= 6, let v = UInt32(h.prefix(6), radix: 16) else { return nil }
        let a = h.count == 8 ? UInt32(h.suffix(2), radix: 16) ?? 255 : 255
        self.init(red: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: CGFloat(a) / 255)
    }
}

/// The long-press menu's timing, one log line per menu: from the press being recognised
/// (configurationForMenuAtLocation) to the pick, the menu on screen, the core's items.
enum MenuTiming {
    static var start: CFTimeInterval = 0
    private static var marks: [String] = []

    static func mark(_ what: String) {
        guard start > 0 else { return }
        marks.append("\(what) +\(Int((CACurrentMediaTime() - start) * 1000)) ms")
    }

    static func finish() {
        guard start > 0 else { return }
        log("menu timing: " + marks.joined(separator: ", "))
        marks = []
        start = 0
    }
}

/// One long press's menu: the fetch (selection change, then menu.get) and its items once in.
@MainActor final class CoreMenuFetch {
    /// What the press found: the object, its copy and its part.
    typealias Press = (obj: Int, inst: Int, vol: Int)
    typealias Resolve = @MainActor () async -> (object: Press?, plate: Int?)?
    var task: Task<[[String: Any]], Never>?
    /// A press the core answered "busy" for, until its object is known (prefetchCoreMenu's `resolve`).
    var resolve: Resolve?
    var items: [[String: Any]]?
    /// The press's object (nil: the empty canvas), and whether the fetch got past its wait.
    var object: Press?
    var started = false
    /// The canvas point the menu was asked for (points).
    var point: CGPoint?
    /// Opened by a click (a right click, the Pencil's squeeze), or a newer press went down: no drag comes from that press.
    var noDrag = false
    /// The plate whose empty bed was pressed, and `prefetchCoreMenu`'s `keepSelection`: for a second fetch.
    var plate: Int?
    var keepSelection = false
    /// A drag began on this press: no selection change, no menu.get (they would hold the engine).
    func cancel() { if !started { task?.cancel() } }
}

/// The core's shortcut text as the Mac and iPad show it: "⌘+K" and "Ctrl+K" → "⌘K", "Shift+Ctrl+G" → "⇧⌘G"
/// (a menu item's text names Ctrl, 2.5.1's macOS prefixes are "⌘+" and "⌥+").
func macShortcut(_ s: String) -> String {
    let parts = s.split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
    guard parts.count > 1 else { return s }
    let symbols = ["ctrl": "⌘", "cmd": "⌘", "shift": "⇧", "alt": "⌥", "option": "⌥",
                   "⌘": "⌘", "⇧": "⇧", "⌥": "⌥", "⌃": "⌃", "rawctrl": "⌃"]
    // Ctrl and Cmd are both ⌘ on the Mac: a binding with both (2.5.1's user bindings) shows one ⌘, not "⌘⌘K"
    var seen = Set<String>()
    var mods = parts.dropLast().map { symbols[$0.lowercased()] ?? ($0 + "+") }.filter { seen.insert($0).inserted }
    let order = ["⌃", "⌥", "⇧", "⌘"]   // the Mac's modifier order
    mods.sort { (order.firstIndex(of: $0) ?? 9) < (order.firstIndex(of: $1) ?? 9) }
    return mods.joined() + parts.last!
}

/// The desktop's "Please select a file" dialog of Reload from disk: one model, read where it is (no copy by the system).
@MainActor final class ReloadFilePicker: NSObject, UIDocumentPickerDelegate {
    private(set) static var current: ReloadFilePicker?
    #if DEBUG
    /// Presses the shown question's Yes (true) or No.
    static var pressForTest: ((Bool) -> Void)?
    #endif
    private var done: CheckedContinuation<URL?, Never>?

    static func pick(from presenter: UIViewController, folder: URL?) async -> URL? {
        let c = DriveFolder.modelPicker()
        let p = ReloadFilePicker()
        current = p
        c.directoryURL = folder
        c.delegate = p
        let url = await withCheckedContinuation { k in
            p.done = k
            presenter.present(c, animated: true)
        }
        if !c.isBeingDismissed { c.dismiss(animated: true) }
        for _ in 0..<40 where c.presentingViewController != nil { try? await Task.sleep(for: .milliseconds(50)) }   // the next question needs the screen
        return url
    }
    private func answer(_ url: URL?) {
        done?.resume(returning: url)
        done = nil
        if Self.current === self { Self.current = nil }
    }
    func documentPicker(_ c: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { answer(urls.first) }
    func documentPickerWasCancelled(_ c: UIDocumentPickerViewController) { answer(nil) }
}

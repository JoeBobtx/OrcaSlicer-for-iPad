import Combine
import SwiftUI
import UIKit

/// The core's questions (round 5, core item F): each `ask` with `wait: true` blocks the core's
/// thread until it is answered, so one window shows them one at a time, oldest first, as the
/// Android app's Host.asks list does. The answer keys follow Docs/contracts/events.md "Question kinds".
///
/// Round 5b (Done 10, "no freeze"): every kind is shown. A question must never stay unanswered:
/// - the key window shows it; with no key window (focus in another app beside this one), the
///   first window that is on screen does;
/// - a one-second check re-presents a question whose alert UIKit dropped or whose window closed
///   (the alert is gone, so the core would wait for ever).
extension MainViewController {
    /// The question on screen (one per process: every window shares the core).
    private static var shownQuestion: Int?
    /// Its alert (weak: it goes away with its window) and when it was handed to UIKit.
    private static weak var shownAlert: UIViewController?
    private static var shownAt = Date.distantPast
    /// Its answers by button title, and the default (`{}`) for a dismissal.
    private static var shownAnswers: [String: [String: Any]] = [:]
    /// T40: a message's "Remember my choice." / "Don't show again" box (events.md `dsa`, `dsa_label`), ticked for that
    /// question. An alert holds no check box: the box is an action that ticks it and shows the same alert again.
    private static var dsaTicked: (question: Int, on: Bool) = (-1, false)

    func observeQuestions() {
        app.$questions.receive(on: DispatchQueue.main).sink { [weak self] _ in self?.showNextQuestion() }.store(in: &cloudBag)
        NotificationCenter.default.publisher(for: UIWindow.didBecomeKeyNotification).receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.showNextQuestion() }.store(in: &cloudBag)
        Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in if self?.app.questions.isEmpty == false { self?.showNextQuestion() } }.store(in: &cloudBag)
    }

    /// The window that shows questions: the key one, else the first one on screen.
    private var showsQuestions: Bool {
        guard let w = view.window else { return false }
        if w.isKeyWindow { return true }
        let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .filter { $0.activationState != .background }.flatMap(\.windows)
        return !windows.contains(where: \.isKeyWindow) && windows.first === w
    }

    private func showNextQuestion() {
        guard showsQuestions, let q = app.questions.first else { return }
        if let shown = Self.shownQuestion, app.questions.contains(where: { JSON.int($0, "id", -1) == shown }) {
            // Still up, or still waiting its turn in presentWhenFree (up to 3 s): leave it.
            if Self.shownAlert?.viewIfLoaded?.window != nil || Self.shownAlert?.isBeingPresented == true { return }
            if Self.shownAlert != nil && Date().timeIntervalSince(Self.shownAt) < 4 { return }
            log("question \(shown) lost its alert (window closed or presentation dropped): shown again")
        }
        let id = JSON.int(q, "id")
        Self.shownQuestion = id
        if ["unsaved_changes", "unsaved_presets"].contains(JSON.string(q, "kind")) { return showUnsaved(id, q) }
        if JSON.string(q, "kind") == "mixed_filament" { return showMixed(id, q) }
        if JSON.string(q, "kind") == "copy_parameters" { return showCopyParameters(id, q) }
        if JSON.string(q, "kind") == "plugin_picker" { return showPluginPicker(id, q) }
        if JSON.string(q, "kind") == "project_drop" { return showProjectDrop(id, q) }
        if showBuiltDialog(id, q) { return }
        let a = Self.alert(for: q)
        Self.shownAnswers = [:]
        for (title, style, answer) in a.buttons {
            Self.shownAnswers[title] = answer
            a.controller.addAction(UIAlertAction(title: title, style: style) { [weak self, weak c = a.controller] _ in
                if answer["toggle_dsa"] != nil { self?.toggleShownDSA(); return }
                self?.answer(id, answer.merging(Self.fieldAnswers(c)) { $1 })
            })
        }
        a.controller.view.accessibilityIdentifier = "coreQuestion"
        Self.shownAlert = a.controller
        Self.shownAt = Date()
        // answered or withdrawn while it waited for its turn: not shown any more
        presentWhenFree(a.controller, still: { [weak c = a.controller] in c != nil && Self.shownAlert === c })
    }

    /// T23: UnsavedChangesDialog (desktop 2.5.1) as a sheet for `unsaved_changes` (one preset, before a switch) and
    /// `unsaved_presets` (several presets: a new project, Open Project, a filament set change): every row with its
    /// type / category / group headers, Old and New values and tick boxes (UnsavedChangesView). The scripted flow answers
    /// it by button title (every row ticked, the core's suggested names), as it does the alerts, or drives the sheet.
    private func showUnsaved(_ id: Int, _ q: [String: Any]) {
        let model = UnsavedDialogModel(question: q)
        Self.shownAnswers = Dictionary(uniqueKeysWithValues: ["transfer", "discard", "save", "cancel"].map { ($0.capitalized, model.answer($0)) })
        weak var host: UIViewController?
        let sheet = UnsavedChangesView(model: model) { [weak self] reply in
            host?.dismiss(animated: true)
            self?.answer(id, reply)
        }
        let h = UIHostingController(rootView: sheet.environmentObject(DensityModel.shared))
        host = h
        h.modalPresentationStyle = .formSheet
        h.isModalInPresentation = true   // an answer is required: the core waits for it
        h.view.accessibilityIdentifier = "coreQuestion"
        Self.shownAlert = h
        Self.shownAt = Date()
        presentWhenFree(h)
    }

    /// T38: MixedFilamentDialog as a sheet (MixedFilamentView); the flow answers it by "OK" (the dialog's current
    /// choice) or "Cancel", or drives `shownMixed`.
    private func showMixed(_ id: Int, _ q: [String: Any]) {
        let core = app.engine.core
        let model = MixedFilamentModel(question: q) { cmd, args in
            (try? core.pure(cmd, args: args)).map { $0["result"] ?? $0 }      // an object comes as it is, any other value under "result"
        }
        Self.shownMixed = model
        Self.shownAnswers = ["Cancel": [:]]
        weak var host: UIViewController?
        let sheet = MixedFilamentView(model: model) { [weak self] reply in
            Self.dismissSheet(host)
            self?.answer(id, reply)
        }
        let h = UIHostingController(rootView: sheet.environmentObject(DensityModel.shared))
        host = h
        h.modalPresentationStyle = .formSheet
        h.isModalInPresentation = true   // an answer is required: the core waits for it
        h.view.accessibilityIdentifier = "coreQuestion"
        Self.shownAlert = h
        Self.shownAt = Date()
        presentWhenFree(h, still: { [weak h] in h != nil && Self.shownAlert === h })
    }

    /// T39: the copy button's question as 2.5.1's UnsavedChangesDialog in sync mode (CopyParametersView); the flow
    /// answers it by "Yes" (the boxes as ticked) or "No", or through `CopyParametersModel.open`.
    private func showCopyParameters(_ id: Int, _ q: [String: Any]) {
        let model = CopyParametersModel(question: q)
        Self.shownAnswers = ["Yes": model.answer("yes"), "No": model.answer("no")]
        weak var host: UIViewController?
        let sheet = CopyParametersView(model: model) { [weak self] reply in
            Self.dismissSheet(host)
            self?.answer(id, reply)
        }
        let h = UIHostingController(rootView: sheet.environmentObject(DensityModel.shared))
        host = h
        h.modalPresentationStyle = .formSheet
        h.isModalInPresentation = true   // an answer is required: the core waits for it
        h.view.accessibilityIdentifier = "coreQuestion"
        Self.shownAlert = h
        Self.shownAt = Date()
        presentWhenFree(h, still: { [weak h] in h != nil && Self.shownAlert === h })
    }

    /// T29 (c): ProjectDropDialog as a sheet (ProjectDropView); the flow answers it by "OK" (the preselected row), a row's
    /// label (that action), "Cancel", or drives the sheet's rows and buttons.
    private func showProjectDrop(_ id: Int, _ q: [String: Any]) {
        let model = ProjectDropModel(question: q)
        Self.shownAnswers = [model.ok: model.answer, model.cancel: [:]]
        for o in model.options { Self.shownAnswers[o.label] = ["action": o.action] }
        weak var host: UIViewController?
        let sheet = ProjectDropView(model: model) { [weak self] reply in
            Self.dismissSheet(host)
            self?.answer(id, reply)
        }
        let h = UIHostingController(rootView: sheet.environmentObject(DensityModel.shared))
        host = h
        h.modalPresentationStyle = .formSheet
        h.preferredContentSize = CGSize(width: 420, height: 260)
        h.isModalInPresentation = true   // an answer is required: the core waits for it
        h.view.accessibilityIdentifier = "coreQuestion"
        Self.shownAlert = h
        Self.shownAt = Date()
        presentWhenFree(h, still: { [weak h] in h != nil && Self.shownAlert === h })
    }

    /// The Mixed Filament sheet on screen (the scripted flow edits it, then answers "OK").
    static weak var shownMixed: MixedFilamentModel?

    /// Dismisses a question sheet even when it is answered while still sliding in (UIKit drops a dismiss that comes
    /// during the presentation transition, which left the sheet on screen for the next one to find).
    static func dismissSheet(_ h: UIViewController?, animated: Bool = true, tries: Int = 40) {
        guard let h, h.presentingViewController != nil, !h.isBeingDismissed else { return }
        if (h.isBeingPresented || h.transitionCoordinator != nil) && tries > 0 {
            closingSheets.add(h)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { dismissSheet(h, animated: animated, tries: tries - 1) }
            return
        }
        closingSheets.remove(h)
        h.dismiss(animated: animated)
    }
    /// Sheets about to close. Nothing is presented on them: closing them would then close only what lies on top.
    static let closingSheets = NSHashTable<UIViewController>.weakObjects()

    // MARK: T64 dialogs

    /// A dialog the core asks again after every change (`LoopingQuestion`): its sheet stays up between two questions.
    private struct KeptSheet {
        weak var host: UIViewController?
        let model: LoopingQuestion
        var question: Int
    }
    private static var keptSheets: [String: KeptSheet] = [:]

    /// color_decompose, texture_import, cloud_auth, 3dprinteros_upload and open_file.
    private func showBuiltDialog(_ id: Int, _ q: [String: Any]) -> Bool {
        let kind = JSON.string(q, "kind")
        switch kind {
        case "color_decompose", "texture_import":
            if var kept = Self.keptSheets[kind], let host = kept.host, host.viewIfLoaded?.window != nil || host.isBeingPresented {
                kept.question = id
                Self.keptSheets[kind] = kept
                Self.shownAnswers = [:]
                Self.shownAlert = host
                Self.shownAt = Date()
                kept.model.update(q)
                return true
            }
            if kind == "color_decompose" {
                let m = ColorDecomposeModel(question: q)
                showKept(kind, id, m, ColorDecomposeView(model: m), CGSize(width: 520, height: 460))
            } else {
                let m = TextureImportModel(question: q)
                m.pickColor = { [weak self] done in
                    let p = FilamentColorPicker(solid: "#000000", done: done)
                    FilamentColorPicker.shown = p
                    self?.presentWhenFree(p.nav, dropped: { if FilamentColorPicker.shown === p { FilamentColorPicker.shown = nil } })
                }
                showKept(kind, id, m, TextureImportView(model: m), CGSize(width: 960, height: 640))
            }
        case "3dprinteros_upload":
            let m = PrinterOSUploadModel(question: q)
            showOnce(id, CGSize(width: 420, height: 380)) { PrinterOSUploadView(model: m, done: $0) }
            Self.shownAnswers = m.canConfirm ? ["OK": m.answer] : [:]
        case "open_file":
            #if DEBUG
            if let u = QuestionFilePicker.testPick {   // the scripted flow's file: a flow cannot drive the system's picker
                QuestionFilePicker.testPick = nil
                answer(id, ["path": u.path])
                return true
            }
            #endif
            let p = QuestionFilePicker(question: q) { [weak self] in Self.filePicker = nil; self?.answer(id, $0) }
            Self.filePicker = p   // the system's controller holds its delegate weakly
            Self.shownAnswers = [:]
            Self.shownAlert = p.controller
            Self.shownAt = Date()
            presentWhenFree(p.controller, still: { [weak c = p.controller] in c != nil && Self.shownAlert === c })
        case "cloud_auth":
            guard let url = URL(string: JSON.string(q, "url")), url.scheme != nil else {
                app.toast("The login page has no address", error: true)
                answer(id, [:])
                return true
            }
            weak var host: UIViewController?
            let c = HostLoginController(url: url, title: JSON.string(q, "title", "Login")) { [weak self] reply in
                Self.dismissSheet(host)
                self?.answer(id, reply)
            }
            let nav = UINavigationController(rootViewController: c)
            host = nav
            show(nav, CGSize(width: 650, height: 840))
        default: return false
        }
        return true
    }
    private static var filePicker: QuestionFilePicker?

    /// Presents a question's sheet; it stays until it is answered (the core waits for it).
    private func show(_ h: UIViewController, _ size: CGSize) {
        h.modalPresentationStyle = .formSheet
        h.preferredContentSize = size
        h.isModalInPresentation = true
        h.view.accessibilityIdentifier = "coreQuestion"
        Self.shownAnswers = [:]
        Self.shownAlert = h
        Self.shownAt = Date()
        presentWhenFree(h, still: { [weak h] in h != nil && Self.shownAlert === h })
    }

    private func showOnce<V: View>(_ id: Int, _ size: CGSize, _ view: (@escaping ([String: Any]) -> Void) -> V) {
        weak var host: UIViewController?
        let v = view { [weak self] reply in
            Self.dismissSheet(host)
            self?.answer(id, reply)
        }
        let h = UIHostingController(rootView: v.environmentObject(DensityModel.shared))
        host = h
        show(h, size)
    }

    private func showKept<V: View>(_ kind: String, _ id: Int, _ model: LoopingQuestion, _ view: V, _ size: CGSize) {
        let h = UIHostingController(rootView: view.environmentObject(DensityModel.shared).environmentObject(app))
        Self.keptSheets[kind] = KeptSheet(host: h, model: model, question: id)
        model.send = { [weak self] reply, last in
            guard let self, let kept = Self.keptSheets[kind] else { return }
            if last {
                Self.keptSheets[kind] = nil
                Self.dismissSheet(kept.host)
                self.answer(kept.question, reply)
            } else {
                Self.shownQuestion = nil
                Self.shownAlert = nil
                self.app.answerQuestion(kept.question, reply)   // the sheet waits for the next question
                self.watchKept(kind, kept.question)
            }
        }
        show(h, size)
    }

    /// A kept sheet whose dialog ended in the core without asking again (a failed computation) closes.
    private func watchKept(_ kind: String, _ answered: Int, idle: Int = 0) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
            guard let self, let kept = Self.keptSheets[kind], kept.question == answered else { return }
            let quiet = self.app.questions.isEmpty && !self.app.busy && self.app.textureProgress == nil
            if quiet && idle >= 2 {
                log("\(kind): the core ended the dialog")
                Self.keptSheets[kind] = nil
                Self.dismissSheet(kept.host)
            } else {
                self.watchKept(kind, answered, idle: quiet ? idle + 1 : 0)
            }
        }
    }

    /// T78 PluginPickerDialog: the plugins of one kind for a setting -> {ok, index}.
    private func showPluginPicker(_ id: Int, _ q: [String: Any]) {
        let items = JSON.array(q, "items").map { (label: JSON.string($0, "label"), text: JSON.string($0, "description")) }
        Self.shownAnswers = ["OK": ["ok": true, "index": 0], "Cancel": ["ok": false, "index": -1]]
        weak var host: UIViewController?
        let sheet = PluginPickerView(title: JSON.string(q, "title"), items: items, ok: JSON.string(q, "ok", "OK"),
                                     cancel: JSON.string(q, "cancel", "Cancel")) { [weak self] i in
            Self.dismissSheet(host)
            self?.answer(id, ["ok": i != nil, "index": i ?? -1])
        }
        let h = UIHostingController(rootView: sheet.environmentObject(DensityModel.shared))
        host = h
        h.modalPresentationStyle = .formSheet
        h.isModalInPresentation = true
        h.view.accessibilityIdentifier = "coreQuestion"
        Self.shownAlert = h
        Self.shownAt = Date()
        presentWhenFree(h, still: { [weak h] in h != nil && Self.shownAlert === h })
    }

    private func answer(_ id: Int, _ answer: [String: Any]) {
        Self.shownQuestion = nil
        log("answer to question \(id), \(String(format: "%.1f", Date().timeIntervalSince(Self.shownAt))) s after it was shown")
        // A sheet (not an alert, which closes itself) still up a moment after its answer is a leftover: close it.
        if let old = Self.shownAlert, !(old is UIAlertController) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak old] in Self.dismissSheet(old) }
        }
        Self.shownAlert = nil
        app.answerQuestion(id, answer)   // the queue changes: the next question shows
    }

    /// T40: the shown message's remember box: nil when it has none, else whether it is ticked.
    var shownDSA: Bool? {
        guard let id = Self.shownQuestion, let q = app.questions.first(where: { JSON.int($0, "id", -1) == id }),
              JSON.string(q, "kind") == "message", JSON.bool(q, "dsa") else { return nil }
        return Self.dsaTicked.question == id && Self.dsaTicked.on
    }

    /// T40: ticks or unticks the shown message's remember box; the alert comes back with the box's new state, and its
    /// buttons then answer `dsa` with it (2.5.1 MessageDialog::get_checkbox_state).
    func toggleShownDSA() {
        guard let id = Self.shownQuestion else { return }
        Self.dsaTicked = (id, !(Self.dsaTicked.question == id && Self.dsaTicked.on))
        Self.dismissSheet(Self.shownAlert, animated: false)   // a tapped action has closed it already
        Self.shownAlert = nil
        Self.shownAt = .distantPast
        DispatchQueue.main.async { [weak self] in self?.showNextQuestion() }
    }

    /// The scripted flow's tap on a button of the question on screen (nil: the default, `{}`).
    func answerShownQuestion(_ title: String?) {
        guard let id = Self.shownQuestion else { return }
        if let t = title, Self.shownAnswers[t]?["toggle_dsa"] != nil { return toggleShownDSA() }
        if topPresenter.view.accessibilityIdentifier == "coreQuestion" { Self.dismissSheet(topPresenter, animated: false) }
        if let a = Self.shownAlert as? UIAlertController { Self.dismissSheet(a, animated: false) }   // as a tapped action would
        if title == "OK", let m = Self.shownMixed { Self.shownMixed = nil; return answer(id, m.canConfirm ? m.answer : [:]) }
        Self.shownMixed = nil
        answer(id, title.flatMap { Self.shownAnswers[$0] } ?? [:])
    }

    var shownQuestionKind: String? {
        guard let id = Self.shownQuestion else { return nil }
        return app.questions.first { JSON.int($0, "id", -1) == id }.map { JSON.string($0, "kind") }
    }

    /// Values typed into an alert's fields (the STEP dialog), by the field's identifier.
    private static func fieldAnswers(_ c: UIAlertController?) -> [String: Any] {
        var out: [String: Any] = [:]
        for f in c?.textFields ?? [] {
            guard let k = f.accessibilityIdentifier, let v = Double((f.text ?? "").replacingOccurrences(of: ",", with: ".")) else { continue }
            out[k] = v
        }
        return out
    }

    private static func alert(for q: [String: Any]) -> (controller: UIAlertController, buttons: [(String, UIAlertAction.Style, [String: Any])]) {
        switch JSON.string(q, "kind") {
        case "step_mesh":
            // StepMeshDialog: linear and angle deflection and splitting, editable, then Import.
            let linear = JSON.double(q, "linear", 0.003), angle = JSON.double(q, "angle", 0.5), split = JSON.bool(q, "split")
            let c = UIAlertController(title: "Import STEP", message: "Linear deflection (mm) and angle deflection (°).", preferredStyle: .alert)
            c.addTextField { $0.text = String(format: "%g", linear); $0.keyboardType = .decimalPad; $0.accessibilityIdentifier = "linear" }
            c.addTextField { $0.text = String(format: "%g", angle); $0.keyboardType = .decimalPad; $0.accessibilityIdentifier = "angle" }
            return (c, [("Import", .default, ["ok": true, "linear": linear, "angle": angle, "split": split]),
                        (split ? "Import, keep solids together" : "Import, split into parts", .default,
                         ["ok": true, "linear": linear, "angle": angle, "split": !split]),
                        ("Cancel", .cancel, [:])])
        case "message":
            // A message box: the core's buttons and ids (wxID_OK 5100, CANCEL 5101, YES 5103, NO 5104).
            let icon = JSON.string(q, "icon"), caption = JSON.string(q, "caption")
            let c = UIAlertController(title: caption.isEmpty ? (icon == "error" ? "Error" : icon == "warning" ? "Warning" : "OrcaSlicer") : caption,
                                      message: JSON.string(q, "message"), preferredStyle: .alert)
            let buttons = JSON.array(q, "buttons")
            let ids = buttons.map { JSON.int($0, "id") }
            let cancelID = ids.contains(5101) ? 5101 : ids.contains(5104) ? 5104 : (ids.count == 1 ? ids[0] : -1)
            let qid = JSON.int(q, "id", -2), ticked = dsaTicked.question == qid && dsaTicked.on
            var b = buttons.map { (JSON.string($0, "label", "OK"), JSON.int($0, "id") == cancelID ? UIAlertAction.Style.cancel : .default,
                                   ["id": JSON.int($0, "id"), "dsa": ticked] as [String: Any]) }
            if b.isEmpty { b = [("OK", .cancel, [:])] }
            if JSON.bool(q, "dsa") {   // T40: 2.5.1's check box under the message
                let label = JSON.string(q, "dsa_label")
                b.append(((ticked ? "☑ " : "☐ ") + (label.isEmpty ? "Don't show again" : label), .default, ["toggle_dsa": true]))
            }
            return (c, b)
        default:
            // A kind this app does not know (a newer core): said, then its default answer.
            let kind = JSON.string(q, "kind")
            let c = UIAlertController(title: JSON.string(q, "title", kind.replacingOccurrences(of: "_", with: " ").capitalized),
                                      message: "This version of the app cannot show this step, so it is canceled.", preferredStyle: .alert)
            return (c, [("OK", .cancel, [:])])
        }
    }
}

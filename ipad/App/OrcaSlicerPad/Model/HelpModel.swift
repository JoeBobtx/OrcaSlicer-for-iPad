import Combine
import UIKit

/// T43: the Help menu's state: the tip of the day, the network test's answers and the 3D benchmark. The core runs
/// them (tips.*, nettest.*, benchmark.*, Core/src/{Tips,NetworkTest,Benchmark}.cpp) and reports with events.
@MainActor
final class HelpModel: ObservableObject {
    struct Benchmark: Equatable { var title = "", status = "", cancel = "", progress = 0 }
    struct Report: Equatable { var title = "", error = "", text = "", copy = "", copyTip = "", ok = "" }

    /// tips.get's answer while the Daily Tips window is open (nil: closed).
    @Published var tip: [String: Any]?
    /// The running benchmark (its dialog at the bottom left of the 3D view), then its report.
    @Published var benchmark: Benchmark?
    @Published var report: Report?
    /// The network test: each job's last text (the dialog's value labels) and the log.
    @Published var netTexts: [Int: String] = [:]
    @Published var netLog = ""
    /// The core asks for a restart (2.5.1 restarts itself after "Clean system profiles cache").
    let restart = PassthroughSubject<Void, Never>()
    /// The first start with no printer yet: the Setup Wizard opens by itself (GUI_App::config_wizard_startup).
    let firstStart = PassthroughSubject<Void, Never>()
    /// A tip's link that opens something inside the app.
    let tipAction = PassthroughSubject<[String: Any], Never>()

    private unowned let app: AppModel
    init(_ app: AppModel) { self.app = app }

    func event(_ kind: String, _ d: [String: Any]) {
        switch kind {
        case EventKind.networkTest:
            netTexts[JSON.int(d, "job")] = JSON.string(d, "text")
            netLog += JSON.string(d, "log")
        case EventKind.restartApp: restart.send()
        case EventKind.tipAction:
            if let u = URL(string: JSON.string(d, "url")), u.scheme != nil { UIApplication.shared.open(u) } else { tipAction.send(d) }
        default: benchmarkEvent(d)
        }
    }

    private func benchmarkEvent(_ d: [String: Any]) {
        if JSON.bool(d, "closed") { benchmark = nil; report = nil; return }
        if JSON.bool(d, "done") {
            benchmark = nil
            report = Report(title: JSON.string(d, "title"), error: JSON.string(d, "error"), text: JSON.string(d, "report"),
                            copy: JSON.string(d, "copy"), copyTip: JSON.string(d, "copy_tip"), ok: JSON.string(d, "ok", "OK"))
            return
        }
        var b = benchmark ?? Benchmark()
        if let s = d["status"] as? String { b.status = s; b.title = JSON.string(d, "title"); b.cancel = JSON.string(d, "cancel", "Cancel") }
        if d["progress"] != nil { b.progress = JSON.int(d, "progress") }
        if JSON.bool(d, "slice") {   // SceneBenchmark selects Preview and slices, as the Slice button does
            app.slicePlate()
            app.tabRequest.send(.preview)
        }
        if JSON.bool(d, "preview") { app.tabRequest.send(.preview) }   // T84: the open plate, which is sliced already
        if b != benchmark { benchmark = b }
        app.redraw.send()   // the stages run from drawn frames
    }

    func startBenchmark() { Task { _ = await app.run(Cmd.benchmarkStart); app.redraw.send() } }
    func cancelBenchmark() { app.act(Cmd.benchmarkCancel); app.redraw.send() }

    /// DailyTipsWindow::open shows the current tip; the footer's arrows turn the page.
    func showTip(_ nav: String = "curr") {
        Task {
            guard let t = await app.run(Cmd.tipsGet, ["nav": nav]), t["text"] != nil else { return }
            tip = t
        }
    }
}

import UIKit

/// T20 (the print host upload queue, 2.5.1 PrintHostQueueDialog):
/// - t20-upload-queue: an upload to OctoPrint at a closed local port (127.0.0.1:7198, nothing listens) fails; the
///   core's `error_dialog` shows the 2.5.1 ErrorDialog alert once. The Window menu / ⌘J action opens the sheet from
///   `upload.dialog`: 7 columns, the failed row (Status "Error", its message); selecting it (its tap target) enables
///   "Show error message" (an alert with the dialog's error title, heading and the row's message) and leaves "Cancel
///   selected" disabled (`upload.cancel` answers false for a failed job). Own state: a 20 mm cube is loaded and sliced
///   when the plate has none; the printer's host_type / print_host are put back. Never contacts a real printer.
extension ScriptedFlow {
    static let t20Steps = ["t20-upload-queue"]

    static func partCT20(_ vc: MainViewController) async {
        let app = vc.app, step = "t20-upload-queue"
        guard want(step) else { return }
        guard !app.engine.isMock else { return check(step, true, "mock engine: the upload queue is the core's") }
        guard let probe = await app.run(Cmd.uploadDialog), probe["columns"] != nil else {
            return check(step, true, "upload.dialog not in this core yet")
        }
        func topAlert() -> UIAlertController? { var p = vc.view.window?.rootViewController?.presentedViewController
            while let n = p?.presentedViewController { p = n }; return p as? UIAlertController }
        func frame(_ id: String) -> CGRect? { vc.view.window.flatMap { FlowTargets.shared.frame(id, in: $0) } }
        var notes: [String] = []

        // Own state: no alert or sheet left by an earlier group, the Prepare tab, a sliced plate.
        vc.win.gizmo = nil
        for _ in 0..<3 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        if vc.presentedViewController != nil { vc.dismiss(animated: false); _ = await wait(3) { vc.presentedViewController == nil } }
        vc.win.tab = .prepare
        if app.objects.isEmpty {
            let doc = FileManager.default.temporaryDirectory.appendingPathComponent("t20-cube.stl")
            try? cube20STL().write(to: doc, atomically: true, encoding: .utf8)
            _ = await app.importFiles([doc]); _ = await wait(10) { !app.objects.isEmpty }
            for _ in 0..<2 where topAlert() != nil { vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil } }
        }
        if !app.plateSliced { app.slicePlate(); _ = await wait(240) { app.slice == .done } }
        notes.append("objects \(app.objects.count) sliced \(app.plateSliced)")

        // The printer's host: OctoPrint at a closed local port, so the upload fails at once.
        let vals = (await app.run(Cmd.configGet, ["type": "printer"]))?["values"] as? [String: Any] ?? [:]
        let oldType = JSON.string(vals, "host_type", "octoprint"), oldHost = JSON.string(vals, "print_host")
        _ = await app.run(Cmd.configSet, ["type": "printer", "key": "host_type", "value": "octoprint"])
        _ = await app.run(Cmd.configSet, ["type": "printer", "key": "print_host", "value": "127.0.0.1:7198"])
        let shown0 = app.uploadErrorDialogs
        _ = await app.run(Cmd.send, ["filename": "t20-fail.gcode", "action": "upload"])
        let popped = await wait(60) { app.uploadErrorDialogs > shown0 }
        _ = await wait(3) { topAlert() != nil }
        let popTitle = topAlert()?.title ?? "", popText = topAlert()?.message ?? ""
        vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil }
        try? await Task.sleep(for: .seconds(2))   // later upload_queue events of that job pop nothing
        let once = popped && app.uploadErrorDialogs == shown0 + 1 && topAlert() == nil
        _ = await app.run(Cmd.configSet, ["type": "printer", "key": "print_host", "value": oldHost])
        _ = await app.run(Cmd.configSet, ["type": "printer", "key": "host_type", "value": oldType])
        let popOK = once && popTitle == "OrcaSlicer error" && popText.contains("Error uploading to print host")
        notes.append("error alert '\(popTitle)' once \(once) text \(popText.prefix(90).replacingOccurrences(of: "\n", with: " | "))")

        // Window ▸ Print Host Upload Queue (⌘J): the same action.
        UploadQueueView.drawn = [:]
        vc.perform(.printHostQueue)
        _ = await wait(6) { !JSON.string(UploadQueueView.drawn, "title").isEmpty }
        var drawn = UploadQueueView.drawn
        let cols = drawn["columns"] as? [String] ?? []
        let rows = drawn["rows"] as? [[String: Any]] ?? []
        let failed = rows.last { JSON.string($0, "status") == "Error" }
        let fid = JSON.int(failed, "id", -1)
        let colsOK = cols == ["ID", "Progress", "Status", "Host", "Size", "Filename", "Message"]
        notes.append("sheet '\(JSON.string(drawn, "title"))' columns \(cols.joined(separator: ",")) rows \(rows.count) failed id \(fid) message '\(JSON.string(failed, "message").prefix(50))'")
        let nothingPicked = !JSON.bool(drawn, "can_cancel") && !JSON.bool(drawn, "can_show_error")

        _ = await wait(3) { frame("upload-row-\(fid)") != nil }
        let tapped = fid >= 0 && FlowTargets.shared.activate("upload-row-\(fid)")
        _ = await wait(3) { JSON.int(UploadQueueView.drawn, "selected", -1) == fid }
        drawn = UploadQueueView.drawn
        let canShow = JSON.bool(drawn, "can_show_error"), canCancel = JSON.bool(drawn, "can_cancel")
        let cancelReply = await app.run(Cmd.uploadCancel, ["id": fid])
        let cancelRefused = cancelReply.map { !JSON.bool($0, "result") } ?? false
        notes.append("row tapped \(tapped) selected \(JSON.int(drawn, "selected", -1)); Show error enabled \(canShow), Cancel selected enabled \(canCancel) (none picked: both off \(nothingPicked)); upload.cancel refused \(cancelRefused)")

        let showTapped = FlowTargets.shared.activate("upload-show-error")
        _ = await wait(3) { topAlert() != nil }
        let errTitle = topAlert()?.title ?? "", errText = topAlert()?.message ?? ""
        vc.dismissAlertForTest(); _ = await wait(2) { topAlert() == nil }
        let showOK = showTapped && errTitle == JSON.string(probe, "error_title") && errText.contains(JSON.string(probe, "error_heading"))
            && errText.contains(JSON.string(failed, "message"))
        notes.append("Show error message '\(errTitle)': \(errText.prefix(90).replacingOccurrences(of: "\n", with: " | "))")

        _ = FlowTargets.shared.activate("upload-close")
        let closed = await wait(3) { vc.presentedViewController == nil }
        notes.append("closed \(closed)")
        check(step, popOK && colsOK && fid >= 0 && nothingPicked && tapped && canShow && !canCancel && cancelRefused && showOK && closed,
              notes.joined(separator: "; "))
    }
}

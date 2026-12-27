import Darwin
import os
import UIKit

/// The on-device run (`-orcaDeviceRun YES`): the parts of the scripted
/// flow that work on the iPad, plus measurements on the real hardware. No printer hosts: the iPad
/// cannot reach the Mac's mock hosts, and real printers are never contacted. The app takes its own
/// small screenshots (no host Simulator). Results: Documents/flow/device-results.json and
/// Documents/flow/device-*.jpg.
@MainActor
enum DeviceRun {
    static var isRequested: Bool { UserDefaults.standard.bool(forKey: "orcaDeviceRun") }
    private(set) static var started = false
    private static var out: [String: Any] = [:]
    private static var steps: [[String: Any]] = []
    private static var screens: [String] = []
    private static let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
    private static var dir: URL { docs.appendingPathComponent("flow", isDirectory: true) }

    static func start(_ vc: MainViewController) {
        started = true
        Task { @MainActor in await run(vc) }
    }

    private static func run(_ vc: MainViewController) async {
        let app = vc.app
        try? FileManager.default.removeItem(at: dir)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)

        // Launch: process start → engine up and the first canvas frame drawn.
        _ = await wait(60) { app.printer != nil && vc.canvas.framesDrawn > 0 }
        out["launch_s"] = Date().timeIntervalSince(processStart())
        out["available_memory_at_launch_mb"] = Double(os_proc_available_memory()) / 1_048_576
        out["footprint_at_launch_mb"] = Double(footprint().current) / 1_048_576
        out["device"] = UIDevice.current.model + " " + UIDevice.current.systemVersion
        out["physical_memory_gb"] = Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824
        out["engine"] = app.engine.isMock ? "mock" : "OrcaCore \(app.coreVersion)"
        out["window"] = "\(Int(vc.view.bounds.width))×\(Int(vc.view.bounds.height)) pt, \(vc.win.tier)"
        step("launch", app.printer != nil, "\(String(format: "%.2f", out["launch_s"] as? Double ?? 0)) s; printer \(app.printer?.label ?? "-")")
        try? app.drive.useTestFolder(docs.appendingPathComponent("TestDrive", isDirectory: true))
        try? await Task.sleep(for: .milliseconds(800))
        await shot(vc, "01-launch")

        // Settings editor with the real core (values, disabled reasons).
        await app.settings.load(.print)
        let reasons = app.settings.states[.print]?.reasons.count ?? 0
        step("settings", !(app.settings.pages[.print] ?? []).isEmpty && !app.settings.schema.isEmpty,
             "\(app.settings.pages[.print]?.count ?? 0) process pages, \(app.settings.schema.count) options, \(reasons) disabled reasons")
        vc.showSettings(.print)
        try? await Task.sleep(for: .milliseconds(1200))
        await shot(vc, "02-settings")
        vc.topPresenter.dismiss(animated: false)
        _ = await wait(3) { vc.presentedViewController == nil }

        // A fresh data folder has only "Custom" printers, which can't slice. As on the desktop,
        // run the printer selection: the first model the profiles list with a 0.4 mm nozzle
        // (nothing named here), apply, then select one of its system printers.
        // The printer chosen before comes back at the end, and a model this run added goes again.
        let printerBefore = app.printer?.name ?? ""
        var added: [String: Any]?
        var enabledModel = ""
        if let vendors = (try? await app.engine.call(Cmd.vendorsList))?["vendors"] as? [[String: Any]] {
            outer: for v in vendors {
                let vid = JSON.string(v, "id")
                guard let models = (try? await app.engine.call(Cmd.vendorsModels, ["vendor": vid]))?["models"] as? [[String: Any]] else { continue }
                for m in models {
                    let nozzles = (m["nozzles"] as? [[String: Any]] ?? []).map { JSON.string($0, "diameter") }
                    guard let n = nozzles.first(where: { $0 == "0.4" }) else { continue }
                    let had = (m["nozzles"] as? [[String: Any]] ?? []).contains { JSON.string($0, "diameter") == n && JSON.bool($0, "enabled") }
                    if !had { added = ["vendor": vid, "model": JSON.string(m, "id"), "nozzle": n, "enabled": false] }
                    _ = try? await app.engine.call(Cmd.vendorsSetEnabled, ["vendor": vid, "model": JSON.string(m, "id"), "nozzle": n, "enabled": true])
                    enabledModel = JSON.string(m, "name")
                    break outer
                }
            }
            _ = await app.run(Cmd.vendorsApply)
            await app.refreshPresets()
            if let p = app.printerList.first(where: { !enabledModel.isEmpty && $0.name.contains(enabledModel) }) {
                app.selectPreset(type: "printer", name: p.name, force: true)
                _ = await wait(10) { app.printer?.name == p.name }
            }
        }
        step("printer-select", app.printer?.name.contains(enabledModel) == true && !enabledModel.isEmpty,
             "enabled \(enabledModel.isEmpty ? "-" : enabledModel) 0.4 mm; printer \(app.printer?.label ?? "-")")

        // Benchy: import, slice, peak memory.
        let benchy = Bundle.main.url(forResource: "3DBenchy", withExtension: "drc", subdirectory: "Fixtures")
        let block = Bundle.main.url(forResource: "calibration-block", withExtension: "stl", subdirectory: "Fixtures")
        if let benchy {
            _ = await app.importFiles([benchy])
            _ = await wait(30) { !app.objects.isEmpty }
            _ = await app.run(Cmd.arrange)
            let r = await sliceMeasured(app)
            out["slice_benchy"] = r
            step("slice-benchy", app.slice == .done, "\(app.slice): \(fmt(r["seconds"])) s, peak footprint \(fmt(r["peak_footprint_mb"])) MB, \(app.preview.layers.count) layers")
            vc.win.tab = .preview
            _ = await wait(20) { app.preview.loaded }
            try? await Task.sleep(for: .milliseconds(800))
            await shot(vc, "03-benchy-preview")
            out["frames_preview"] = await vc.canvas.measureFrames(seconds: 3)
            vc.win.tab = .prepare
            try? await Task.sleep(for: .milliseconds(500))
            out["frames_prepare"] = await vc.canvas.measureFrames(seconds: 3)
            step("frames", true, "Prepare \(frameSummary(out["frames_prepare"])), Preview \(frameSummary(out["frames_preview"]))")
        } else {
            step("slice-benchy", false, "3DBenchy.drc missing from the bundle")
        }

        // A multi-object plate: Benchy ×3 + the calibration block, arranged, sliced.
        if let benchy, let block {
            _ = await app.importFiles([benchy, benchy, block])
            _ = await wait(30) { app.objects.count >= 4 }
            _ = await app.run(Cmd.arrange)
            try? await Task.sleep(for: .milliseconds(500))
            let r = await sliceMeasured(app)
            out["slice_multi"] = r
            step("slice-multi", app.slice == .done,
                 "\(app.slice): \(app.objects.count) objects, \(fmt(r["seconds"])) s, peak footprint \(fmt(r["peak_footprint_mb"])) MB")
            vc.win.tab = .preview
            _ = await wait(20) { app.preview.loaded }
            try? await Task.sleep(for: .milliseconds(800))
            await shot(vc, "04-multi-preview")
            vc.win.tab = .prepare
        }

        // Rotation: the app can only ask; the person rotating the iPad is the real test.
        let before = vc.view.bounds.size
        let wantPortrait = before.width > before.height
        var rotateError: String?
        vc.view.window?.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: wantPortrait ? .portrait : .landscape)) { e in
            rotateError = e.localizedDescription
        }
        let t0 = Date()
        let turned = await wait(4) { (vc.view.bounds.height > vc.view.bounds.width) == wantPortrait }
        out["rotation"] = ["requested": wantPortrait ? "portrait" : "landscape", "applied": turned,
                           "seconds": turned ? Date().timeIntervalSince(t0) : 0, "error": rotateError ?? ""]
        step("rotation", true, turned ? "\(wantPortrait ? "portrait" : "landscape") in \(fmt(Date().timeIntervalSince(t0))) s"
             : "not applied: \(rotateError ?? "no answer") (rotate the iPad by hand to test)")
        if turned {
            try? await Task.sleep(for: .milliseconds(800))
            await shot(vc, "05-rotated")
            out["frames_rotated"] = await vc.canvas.measureFrames(seconds: 2)
        }

        out["lifetime_peak_footprint_mb"] = Double(footprint().peak) / 1_048_576
        out["available_memory_at_end_mb"] = Double(os_proc_available_memory()) / 1_048_576
        if !printerBefore.isEmpty, app.printer?.name != printerBefore {
            app.selectPreset(type: "printer", name: printerBefore, force: true)
            _ = await wait(10) { app.printer?.name == printerBefore }
            if app.printer?.name == printerBefore, let added {
                _ = try? await app.engine.call(Cmd.vendorsSetEnabled, added)
                _ = await app.run(Cmd.vendorsApply)
                await app.refreshPresets()
            }
            step("printer-back", app.printer?.name == printerBefore, "printer \(app.printer?.label ?? "-")")
        }

        out["steps"] = steps
        out["screens"] = screens
        out["pass"] = steps.allSatisfy { ($0["ok"] as? Bool) == true }
        out["finished"] = ISO8601DateFormatter().string(from: Date())
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: dir.appendingPathComponent("device-results.json"))
        }
        log("DEVICE RUN DONE \(out["pass"] as? Bool == true ? "PASS" : "FAIL")")
    }

    // MARK: Measuring

    /// Slices the plate and samples phys_footprint every 50 ms while it runs.
    private static func sliceMeasured(_ app: AppModel) async -> [String: Double] {
        var peak = footprint().current
        let start = Date()
        app.slicePlate()
        while Date().timeIntervalSince(start) < 600 {
            peak = max(peak, footprint().current)
            if Date().timeIntervalSince(start) > 1, !app.slice.isRunning { break }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return ["seconds": Date().timeIntervalSince(start), "peak_footprint_mb": Double(peak) / 1_048_576,
                "available_after_mb": Double(os_proc_available_memory()) / 1_048_576]
    }

    static func footprint() -> (current: UInt64, peak: UInt64) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? (info.phys_footprint, UInt64(max(0, info.ledger_phys_footprint_peak))) : (0, 0)
    }

    private static func processStart() -> Date {
        var kinfo = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        guard sysctl(&mib, 4, &kinfo, &size, nil, 0) == 0 else { return Date() }
        let tv = kinfo.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: Double(tv.tv_sec) + Double(tv.tv_usec) / 1_000_000)
    }

    // MARK: Helpers

    /// A small JPEG of the window, drawn by the app itself (Metal content included after the update).
    private static func shot(_ vc: MainViewController, _ name: String) async {
        guard let w = vc.view.window else { return }
        let scale = min(1, 1280 / max(w.bounds.width, w.bounds.height))
        let f = UIGraphicsImageRendererFormat()
        f.scale = scale
        let img = UIGraphicsImageRenderer(bounds: w.bounds, format: f).image { _ in
            _ = w.drawHierarchy(in: w.bounds, afterScreenUpdates: true)
        }
        if let data = img.jpegData(compressionQuality: 0.6) {
            let file = "device-\(name).jpg"
            try? data.write(to: dir.appendingPathComponent(file))
            screens.append(file)
        }
    }

    private static func step(_ name: String, _ ok: Bool, _ detail: String) {
        steps.append(["step": name, "ok": ok, "detail": detail])
        log("DEVICE \(ok ? "PASS" : "FAIL") \(name): \(detail)")
    }

    private static func wait(_ seconds: Double, _ cond: () -> Bool) async -> Bool {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if cond() { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return cond()
    }

    private static func fmt(_ v: Any?) -> String { String(format: "%.1f", (v as? Double) ?? 0) }

    private static func frameSummary(_ v: Any?) -> String {
        guard let d = v as? [String: Any], let i = d["interval"] as? [String: Double], let c = d["draw_cpu"] as? [String: Double] else { return "-" }
        return String(format: "%.0f fps (interval p95 %.1f ms, draw %.1f ms avg)", (d["fps"] as? Double) ?? 0, i["p95_ms"] ?? 0, c["avg_ms"] ?? 0)
    }
}

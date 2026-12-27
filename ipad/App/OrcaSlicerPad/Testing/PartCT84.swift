import Combine
import UIKit

/// T84: a large print in Preview moved by hand, plain and with fuzzy skin: frames, the main thread's load, the display
/// link's stops and the app-wide view updates while a finger turns the plate and drags the layer slider. FLOW_ONLY=t84.
extension ScriptedFlow {
    static let t84Steps = ["t84-plain", "t84-fuzzy"]

    static func partCT84(_ vc: MainViewController) async {
        guard t84Steps.contains(where: { want($0) }) else { return }
        #if DEBUG
        let app = vc.app
        let canvas = vc.canvas
        guard !app.engine.isMock else {
            for s in t84Steps where want(s) { check(s, true, "mock engine: nothing to draw") }
            return
        }
        _ = await wait(6) { vc.presentedViewController == nil }
        _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
        _ = await app.run("menu.run", ["id": "handy:orcasliced_combo"])
        _ = await wait(60) { !app.objects.isEmpty }
        // the filaments an earlier group left can need a prime tower too large for this bed (the desktop refuses it
        // as well): the test draws the print without one
        let tower = JSON.dict(await app.run("config.get", ["type": "print"]), "values")["enable_prime_tower"].map { "\($0)" } ?? "1"
        _ = await app.run(Cmd.configSet, ["type": "print", "key": "enable_prime_tower", "value": "0"])

        for step in t84Steps where want(step) {
            let skin = step == "t84-fuzzy" ? "allwalls" : "none"
            _ = await app.run(Cmd.configSet, ["type": "print", "key": "fuzzy_skin", "value": skin])
            vc.win.tab = .prepare
            app.slicePlate()
            _ = await wait(4) { app.slice.isRunning }
            _ = await wait(400) { !app.slice.isRunning }
            vc.win.tab = .preview
            guard await wait(30, { app.preview.loaded && app.preview.layers.count > 1 }) else {
                check(step, false, "no preview"); continue
            }
            canvas.setView("iso"); canvas.zoom(to: "plate")
            try? await Task.sleep(for: .seconds(2))
            await screen(step)

            let top = app.preview.layers.count - 1
            let c = CGPoint(x: canvas.bounds.width * 0.28, y: canvas.bounds.height * 0.4)   // left of the legend
            func at(_ i: Int) -> CGPoint { CGPoint(x: c.x + 150 * sin(Double(i) / 25), y: c.y + 40 * sin(Double(i) / 40)) }

            let steady = await HandProbe.run(canvas, app) { _ in } around: { await canvas.measureFrames(seconds: 2)["fps"] as? Double ?? 0 }
            let touch = SyntheticTouch(canvas)
            touch.down(0, at: c); await SyntheticTouch.pause(40)
            NSLog("T84 stage turn \(skin)")
            let turn = await HandProbe.run(canvas, app) { touch.move([0: at($0)]) }
            touch.up(0); await SyntheticTouch.pause(300)
            canvas.setView("iso"); canvas.zoom(to: "plate"); canvas.zoomStep(3)
            touch.down(0, at: c); await SyntheticTouch.pause(40)
            NSLog("T84 stage close \(skin)")
            let close = await HandProbe.run(canvas, app) { touch.move([0: at($0)]) }
            touch.up(0); await SyntheticTouch.pause(300)
            canvas.setView("iso"); canvas.zoom(to: "plate")
            NSLog("T84 stage layers \(skin)")
            let layers = await HandProbe.run(canvas, app) { vc.setLayerRange(0, max(1, Int(Double(top) * (0.5 + 0.5 * cos(Double($0) / 40))))) }
            try? await Task.sleep(for: .milliseconds(600))
            let last = app.preview.range.upperBound
            vc.setLayerRange(0, top)
            let settled = await wait(5) { app.preview.range.upperBound == top && app.preview.moves?.count ?? 0 > 0 }
            let moves = app.preview.moves?.count ?? 1
            NSLog("T84 stage moveSteps \(skin)")
            let moveSteps = await HandProbe.run(canvas, app) { vc.setMoves(max(0, Int(Double(moves) * (0.5 + 0.5 * cos(Double($0) / 40))))) }
            vc.setLayerRange(0, top, movesToEnd: true)
            try? await Task.sleep(for: .milliseconds(1500))
            let idle = canvas.framesDrawn
            try? await Task.sleep(for: .milliseconds(500))
            let rests = canvas.framesDrawn == idle

            let all = [("steady", steady), ("turn", turn), ("close", close), ("layers", layers), ("moves", moveSteps)]
            // before T84 a slider step redrew the whole interface: 109 app updates and 14 frames per second on the plain print
            let calm = layers.updates <= 3 && moveSteps.updates <= 3 && all.allSatisfy { $0.1.stops == 0 }
            let quick = layers.fps >= (skin == "none" ? 35 : 25) && moveSteps.fps >= (skin == "none" ? 35 : 25)
            check(step, settled && rests && last <= top && calm && quick, "calm \(calm), quick \(quick), layers \(top + 1), rests \(rests); " + all.map { "\($0): \($1)" }.joined(separator: "; "))
        }
        _ = await app.run(Cmd.configSet, ["type": "print", "key": "fuzzy_skin", "value": "none"])
        _ = await app.run(Cmd.configSet, ["type": "print", "key": "enable_prime_tower", "value": tower])
        _ = await app.run(Cmd.projectNew, ["skip_confirm": true])
        vc.win.tab = .prepare
        #endif
    }
}

#if DEBUG
/// What the app does while a hand moves the picture: `step` runs every 8.3 ms (a 120 Hz finger) for two seconds.
struct HandProbe: CustomStringConvertible {
    var frames = 0, stops = 0, updates = 0, inputs = 0
    var seconds = 0.0, busy = 0.0, draw = 0.0, gpu = 0.0, longest = 0.0

    var fps: Double { Double(frames) / max(0.001, seconds) }

    var description: String {
        String(format: "%.0f fps, main thread %.0f%% busy, draw %.1f ms, longest gap %.0f ms, %d inputs, %d link stops, %d app updates",
               Double(frames) / seconds, busy / seconds * 100, draw / Double(max(1, frames)) * 1000, longest * 1000, inputs, stops, updates)
    }

    @MainActor static func run(_ canvas: CanvasView, _ app: AppModel, step: @escaping (Int) -> Void,
                               around work: (() async -> Double)? = nil) async -> HandProbe {
        var p = HandProbe()
        var subs = Set<AnyCancellable>()
        app.objectWillChange.sink { p.updates += 1 }.store(in: &subs)
        var woke = CACurrentMediaTime()
        let ob = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity([.beforeWaiting, .afterWaiting]).rawValue, true, 0) { _, a in
            let now = CACurrentMediaTime()
            if a == .beforeWaiting { p.busy += now - woke } else { woke = now }
        }
        CFRunLoopAddObserver(CFRunLoopGetMain(), ob, .commonModes)
        canvas.frameLog = CanvasView.FrameLog()
        let t0 = CACurrentMediaTime()
        if let work { _ = await work() } else {
            let timer = DispatchSource.makeTimerSource(queue: .main)
            timer.schedule(deadline: .now(), repeating: 1.0 / 120, leeway: .microseconds(200))
            timer.setEventHandler { step(p.inputs); p.inputs += 1 }
            timer.resume()
            try? await Task.sleep(for: .seconds(2))
            timer.cancel()
        }
        p.seconds = CACurrentMediaTime() - t0
        CFRunLoopRemoveObserver(CFRunLoopGetMain(), ob, .commonModes)
        if let log = canvas.frameLog {
            p.frames = log.times.count; p.stops = log.stops; p.draw = log.draw
            p.longest = zip(log.times.dropFirst(), log.times).map { $0 - $1 }.max() ?? 0
        }
        canvas.frameLog = nil
        return p
    }
}
#endif

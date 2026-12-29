import Metal
import QuartzCore
import UIKit

/// The 3D view: a CAMetalLayer the app owns (contracts README, "Metal surface"). The viewport
/// (MockViewport or the core's) encodes the frames; this view owns the MTLDevice and a
/// CADisplayLink of the window's own screen (so an external monitor gets its own rate, up to
/// 120 Hz), paused while drawFrame returns NO and resumed by input or a "redraw" event.
final class CanvasView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    var metalLayer: CAMetalLayer { layer as! CAMetalLayer }

    let device: MTLDevice = MTLCreateSystemDefaultDevice()!
    private(set) var viewport: (any OCViewport)!
    private(set) var router: InputRouter!
    private var link: CADisplayLink?
    private var drawnSize = CGSize.zero
    private var drawnScale: CGFloat = 0
    private(set) var framesDrawn = 0
    var isIdle: Bool { link?.isPaused ?? true }
    /// Stage Manager live resize: keep the current drawable (the layer scales it) and reallocate
    /// once, when the resize ends (UI-ADAPTATION.md "A smooth Metal view while resizing").
    var isLiveResizing = false {
        didSet {
            guard isLiveResizing != oldValue else { return }
            // The core's viewport (-setLiveResize:, CHANGES.md 2026-11-03) keeps its drawable
            // itself and wants every size; the mock's is skipped until the drag ends.
            if coreHandlesLiveResize { (viewport as? NSObject)?.setValue(isLiveResizing, forKey: "liveResize") }
            if !isLiveResizing { setNeedsLayout(); setNeedsRedraw() }
        }
    }
    private var coreHandlesLiveResize: Bool {
        (viewport as? NSObject)?.responds(to: NSSelectorFromString("setLiveResize:")) ?? false
    }
    private var isKey = true

    func attach(viewport: any OCViewport, app: AppModel, actions: WindowActions) {
        self.viewport = viewport
        isOpaque = true
        backgroundColor = UIColor(Theme.canvasBackground)
        viewport.attach(to: metalLayer, device: device)
        router = InputRouter(canvas: self, app: app, actions: actions)
        // The scale comes from the trait collection: it changes when the window moves to an
        // external display (never from UIScreen.main).
        registerForTraitChanges([UITraitDisplayScale.self]) { (v: CanvasView, _: UITraitCollection) in
            v.applyDisplayScale()
        }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: CanvasView, _: UITraitCollection) in
            v.applyAppearance()
        }
    }

    /// Light or dark, for the 3D view and the core's own pages. In the background iPadOS switches the appearance to and
    /// fro for the app switcher's pictures: those are left out, and the scene sends the real one when it is active again.
    func applyAppearance() {
        guard let scene = window?.windowScene, scene.activationState != .background else { return }
        AppModel.shared?.setAppearance(dark: traitCollection.userInterfaceStyle == .dark)
    }

    /// The pixels per point the 3D view is drawn with: the panel's own, where those are fewer than the interface's. With
    /// "More Space" (Settings > Display & Brightness > Display Zoom) iPadOS lays out at 2x and shows it on 1.72 pixels per
    /// point, so a 2x picture costs a third more pixels than the panel has and is then scaled down.
    static func drawingScale(display: CGFloat, native: CGFloat) -> CGFloat {
        native >= 1 && native < display ? native : display
    }

    #if DEBUG
    /// A test's stand-in for the panel's pixels per point: the Simulator has no "More Space". OC_NATIVE_SCALE sets it for
    /// a whole flow run (SIMCTL_CHILD_OC_NATIVE_SCALE=1.71875 Scripts/app-run-flow.sh ...).
    var nativeScaleForTests: CGFloat? = ProcessInfo.processInfo.environment["OC_NATIVE_SCALE"].flatMap(Double.init).map { CGFloat($0) } { didSet { applyDisplayScale() } }
    #endif

    private func applyDisplayScale() {
        var native = window?.windowScene?.screen.nativeScale ?? 0
        #if DEBUG
        native = nativeScaleForTests ?? native
        #endif
        let scale = Self.drawingScale(display: traitCollection.displayScale, native: native)
        if scale > 0, scale != contentScaleFactor {
            contentScaleFactor = scale
            setNeedsLayout()
            setNeedsRedraw()
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        link?.invalidate()
        link = nil
        guard let screen = window?.windowScene?.screen else { return }
        applyDisplayScale()
        applyAppearance()
        guard let l = screen.displayLink(withTarget: DisplayLinkProxy(self), selector: #selector(DisplayLinkProxy.tick(_:))) else { return }
        l.preferredFrameRateRange = frameRange
        l.add(to: .main, forMode: .common)
        link = l
        setNeedsLayout()
        setNeedsRedraw()
    }

    /// Up to 120 Hz in the key window; a window in the background of Stage Manager draws only on
    /// change, at a low rate.
    private var frameRange: CAFrameRateRange {
        var r = isKey ? CAFrameRateRange(minimum: 30, maximum: 120, preferred: 120) : CAFrameRateRange(minimum: 10, maximum: 30, preferred: 30)
        // Preferences > Graphics "FPS cap" (GLCanvas3D::_get_effective_fps_cap: 0 = no cap, at most 240).
        if fpsCap > 0, Float(fpsCap) < r.maximum {
            let cap = Float(fpsCap)
            r = CAFrameRateRange(minimum: min(r.minimum, cap), maximum: cap, preferred: cap)
        }
        return r
    }
    /// The display link's range now (the flow checks the cap).
    var currentFrameRange: CAFrameRateRange { frameRange }

    // MARK: Preferences > Graphics (view.options "graphics", T29)

    private(set) var fpsCap = 0
    private var showFPS = false
    private var showTimings = false
    private var frameTimes: [CFTimeInterval] = []
    private var statsLabel: UILabel?
    /// The overlay's text (the flow checks it); nil while both rows are off.
    var statsText: String? { statsLabel?.isHidden == false ? statsLabel?.text : nil }

    /// GLCanvas3D::_render_fps_overlay: "FPS: n" in the corner and, with "Show render timings", the last frame's times.
    func applyGraphics(_ g: [String: Any]) {
        let cap = JSON.int(g, "fps_cap")
        showFPS = JSON.bool(g, "fps_overlay")
        showTimings = JSON.bool(g, "render_timings")
        if cap != fpsCap {
            fpsCap = cap
            link?.preferredFrameRateRange = frameRange
        }
        if showFPS || showTimings {
            if statsLabel == nil {
                let l = UILabel()
                l.numberOfLines = 0
                l.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
                l.textColor = .white
                l.backgroundColor = UIColor.black.withAlphaComponent(0.55)
                l.layer.cornerRadius = 6
                l.layer.masksToBounds = true
                l.accessibilityIdentifier = "fpsOverlay"
                addSubview(l)
                statsLabel = l
            }
            statsLabel?.isHidden = false
            updateStats(CACurrentMediaTime())
        } else {
            statsLabel?.isHidden = true
            frameTimes = []
        }
        setNeedsRedraw()
    }

    private func updateStats(_ now: CFTimeInterval) {
        guard let l = statsLabel, !l.isHidden else { return }
        frameTimes.append(now)
        frameTimes.removeAll { now - $0 > 1 }
        var lines: [String] = []
        // FPS: frames presented per second; 3D: frames that redrew the scene (every Metal frame redraws it)
        if showFPS { lines.append("FPS: \(frameTimes.count)"); lines.append("3D: \(frameTimes.count)") }
        if showTimings, let stats = viewport?.frameStats?() {
            let cpu = (stats["cpu_ms"] as? NSNumber)?.doubleValue ?? 0
            let gpu = (stats["gpu_ms"] as? NSNumber)?.doubleValue ?? 0
            lines.append(String(format: "CPU: %.2f ms", cpu))
            lines.append(String(format: "GPU: %.2f ms", gpu))
            lines.append(String(format: "total: %.2f ms", cpu + gpu))
        } else if showTimings {
            lines.append("render timings: n/a")
        }
        l.text = lines.map { " \($0) " }.joined(separator: "\n")
        let size = l.sizeThatFits(CGSize(width: 240, height: 200))
        l.frame = CGRect(x: bounds.width - safeAreaInsets.right - 12 - size.width - 8, y: safeAreaInsets.top + 12,
                         width: size.width + 8, height: size.height + 8)   // the top-right corner, as on the desktop
    }

    func setKeyWindow(_ key: Bool) {
        isKey = key
        if key { viewport?.becomeActive?() }   // D52: commands that name no window use this one's camera and tab
        link?.preferredFrameRateRange = frameRange
    }

    /// Rotation: the new drawable size is presented inside the rotation's transaction, so the 3D
    /// view turns with the window and no stretched frame shows.
    func animateResize(alongside coordinator: any UIViewControllerTransitionCoordinator) {
        metalLayer.presentsWithTransaction = true
        coordinator.animate(alongsideTransition: { [weak self] _ in
            guard let self else { return }
            self.superview?.layoutIfNeeded()
            self.layoutIfNeeded()
            if let viewport = self.viewport, self.bounds.width > 0 { _ = viewport.drawFrame() }
        }, completion: { [weak self] _ in
            self?.metalLayer.presentsWithTransaction = false
            self?.setNeedsRedraw()
        })
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        guard let viewport, bounds.width > 0, bounds.height > 0, !isLiveResizing || coreHandlesLiveResize else { return }
        if bounds.size != drawnSize || contentScaleFactor != drawnScale {
            drawnSize = bounds.size
            drawnScale = contentScaleFactor
            // The core's UI scale in pixels per point (Android passes displayMetrics.density to vpUiScale): its
            // ImGui panels, labels, the navigator, grabbers and touch zones are sized in points by it. Never
            // set before round 6 Part C, so the core drew them at 1 px per unit, half size on a 2x iPad.
            viewport.setUIScale(contentScaleFactor)
            viewport.resize(toWidth: bounds.width, height: bounds.height, scale: contentScaleFactor)
            setNeedsRedraw()
        }
        // The edges the app's bars cover (the core lays its navigator, Assembly panels and Return inside them):
        // the toolbar and the column's edges are the safe area; the plate bar adds its height at the bottom.
        let covered = UIEdgeInsets(top: safeAreaInsets.top, left: safeAreaInsets.left,
                                   bottom: safeAreaInsets.bottom + Self.plateBarAllowance, right: safeAreaInsets.right)
        if covered != sentInsets {
            sentInsets = covered
            viewport.setSafeInsetsTop(covered.top, left: covered.left, bottom: covered.bottom, right: covered.right)
            setNeedsRedraw()
        }
    }

    /// The plate bar's height above the safe area's bottom (14 pt margin and its chips, CanvasController).
    static let plateBarAllowance: CGFloat = 62
    private var sentInsets: UIEdgeInsets?

    override func safeAreaInsetsDidChange() {
        super.safeAreaInsetsDidChange()
        setNeedsLayout()
    }

    /// Draws at least one more frame.
    func setNeedsRedraw() {
        needsFrame = true
        link?.isPaused = false
    }
    private var needsFrame = true
    private var lastDraw: CFTimeInterval = 0
    /// T84: the link runs on this long after the last frame, drawing nothing. A finger's moves ask for one frame each;
    /// stopping the link in between made every one of them start it again, and the display never settled at 120 Hz.
    private static let linkRest: CFTimeInterval = 0.4

    /// Work to do once the next frame has drawn (a tap the core answered "busy" for, retried on a fresh scene copy).
    private var frameWaiters: [() -> Void] = []
    func afterNextFrame(_ f: @escaping () -> Void) {
        frameWaiters.append(f)
        setNeedsRedraw()
    }

    fileprivate func tick(_ link: CADisplayLink) {
        guard let viewport, window != nil, !isHidden, bounds.width > 0,
              window?.windowScene?.activationState != .background else {
            link.isPaused = true
            return
        }
        if let m = measure { m.step(viewport) }
        let t0 = CACurrentMediaTime()
        guard needsFrame || measure != nil else {
            if t0 - lastDraw > Self.linkRest {
                link.isPaused = true
                #if DEBUG
                frameLog?.stops += 1
                #endif
            }
            return
        }
        needsFrame = false
        let more = viewport.drawFrame()
        framesDrawn += 1
        #if DEBUG
        frameLog?.times.append(t0)
        frameLog?.draw += CACurrentMediaTime() - t0
        #endif
        if !frameWaiters.isEmpty {
            let waiters = frameWaiters
            frameWaiters = []
            waiters.forEach { $0() }   // a waiter that asks again keeps the link running (setNeedsRedraw)
        }
        let labelsPending = updateMeasureLabels()
        updateStats(link.timestamp)
        if let m = measure {
            m.cpu.append(CACurrentMediaTime() - t0)
            if let last = m.lastTimestamp { m.intervals.append(link.timestamp - last) }
            m.lastTimestamp = link.timestamp
            return   // keep drawing while measuring
        }
        if more || labelsPending || !frameWaiters.isEmpty { needsFrame = true }
        lastDraw = CACurrentMediaTime()
    }

    #if DEBUG
    /// The scripted flow (t84): when frames drew, their time on the main thread and the display link's stops.
    struct FrameLog { var times: [CFTimeInterval] = []; var draw = 0.0; var stops = 0 }
    var frameLog: FrameLog?
    #endif

    /// Measure's value labels (MeasureOverlay, GLGizmoMeasure::render_dimensioning): read after each frame while the
    /// tool is open, so they follow the camera. True while the core was busy (overlay() only tries its lock): the
    /// next frame reads them again, up to 30 frames.
    private func updateMeasureLabels() -> Bool {
        guard MeasureOverlay.on else {
            if let v = measureLabels, !v.texts.isEmpty { v.update([], scale: contentScaleFactor) }
            return false
        }
        let v = measureLabels ?? {
            let v = MeasureLabelsView(frame: bounds)
            v.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            v.onEdit = { [weak self] in self?.router?.editMeasuredDistance($0) }
            addSubview(v)
            measureLabels = v
            return v
        }()
        let o = viewport.overlay()
        if o["result"] is NSNull {
            labelRetries += 1
            return labelRetries < 30
        }
        labelRetries = 0
        v.update((o["measure"] as? [[String: Any]]) ?? [], scale: contentScaleFactor, canEdit: router?.canEditDistance ?? false)
        return false
    }
    private var measureLabels: MeasureLabelsView?
    private var labelRetries = 0
    /// The labels on screen (the flow checks them).
    var measureLabelTexts: [String] { measureLabels?.texts ?? [] }
    /// The distance label's pencil while it shows.
    var measureEditButton: UIButton? { measureLabels.flatMap { $0.edit.isHidden ? nil : $0.edit } }

    /// Frame-time probe for the device run: orbits the camera a little every frame and records
    /// the display-link intervals and the time drawFrame takes on the CPU (encode + present).
    final class FrameMeasure {
        var intervals: [Double] = []
        var cpu: [Double] = []
        var lastTimestamp: CFTimeInterval?
        func step(_ vp: any OCViewport) { vp.orbit(byDX: 3, dy: 0) }
    }
    private var measure: FrameMeasure?

    func measureFrames(seconds: Double) async -> [String: Any] {
        let m = FrameMeasure()
        measure = m
        setNeedsRedraw()
        try? await Task.sleep(for: .seconds(seconds))
        measure = nil
        func stats(_ v: [Double]) -> [String: Double] {
            guard !v.isEmpty else { return [:] }
            let s = v.sorted()
            return ["avg_ms": s.reduce(0, +) / Double(s.count) * 1000, "p95_ms": s[min(s.count - 1, Int(Double(s.count) * 0.95))] * 1000,
                    "max_ms": (s.last ?? 0) * 1000]
        }
        return ["frames": m.cpu.count, "fps": Double(m.cpu.count) / seconds, "interval": stats(m.intervals), "draw_cpu": stats(m.cpu)]
    }

    // Commands from the menus and toolbar.
    func setView(_ name: String) { viewport.setView(name); viewCommandObserver?("view:\(name)"); setNeedsRedraw(); router?.cameraMayHaveChanged() }
    func zoom(to what: String) { viewport.zoom(to: what); viewCommandObserver?("zoom:\(what)"); setNeedsRedraw() }
    /// The scripted flow: sees the camera commands a menu action sends (the viewport keeps no readable camera).
    var viewCommandObserver: ((String) -> Void)?
    func zoomStep(_ factor: CGFloat) { viewport.zoom(by: factor, atX: bounds.midX, y: bounds.midY); setNeedsRedraw() }
}

/// CADisplayLink retains its target; the proxy keeps the canvas weak.
private final class DisplayLinkProxy: NSObject {
    weak var canvas: CanvasView?
    init(_ canvas: CanvasView) { self.canvas = canvas }
    @objc func tick(_ link: CADisplayLink) {
        if let canvas { canvas.tick(link) } else { link.invalidate() }
    }
}

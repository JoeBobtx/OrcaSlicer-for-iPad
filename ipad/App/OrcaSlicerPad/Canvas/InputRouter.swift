import UIKit

/// Every input that reaches the 3D view, mapped onto OCViewport in one place (the table in
/// Docs/contracts/README.md, from the Android port's GLView.kt plus the desktop's mouse):
///
/// | Input                                                   | Viewport                                  |
/// |---------------------------------------------------------|-------------------------------------------|
/// | tap (finger, Pencil) or left click                      | pickAt, then selection.set                |
/// | 1-finger drag or left drag                              | dragStartAt; if NO: orbit                 |
/// | 2-finger drag, right/middle drag, ⌥ + trackpad scroll   | pan (section plane while the view is cut) |
/// | pinch (touch, trackpad), wheel, 2-finger trackpad scroll| zoom at the point                         |
/// | long press (touch), right click (its release, no drag)  | pickAt, then a native context menu        |
/// | pointer or Pencil hover                                 | hoverAt (NAN, NAN on exit)                |
/// | trackpad rotate                                         | orbit around Z (iPad addition)            |
/// | Shift on a hardware keyboard                            | setShift (from MainViewController)        |
/// | ⇧ + one-finger or left-button drag (⌘ at release adds)  | selection rectangle (selection.rect)      |
/// | ⇧⌥ + the same drag (⌥ held at its start)                | the same, of parts (selection.rect part)  |
/// | Control or Command on a hardware keyboard               | setControl (from MainViewController)      |
@MainActor
final class InputRouter: NSObject, UIGestureRecognizerDelegate, UIContextMenuInteractionDelegate {
    private unowned let canvas: CanvasView
    private unowned let app: AppModel
    private weak var actions: WindowActions?
    private var vp: any OCViewport { canvas.viewport }

    private enum DragMode { case none, orbit, move, navigator, pending, rect, pan, design }
    private var mode = DragMode.none
    /// The desktop's six mouse preferences (view.options `mouse`, core bb4c0dd; Preferences > Control). Drag actions:
    /// 0 none, 1 pan, 2 rotate (defaults left 2, middle 1, right 1); touchpad = camera_navigation_style 1.
    struct MousePrefs { var left = 2, middle = 1, right = 1; var touchpad = false, reverse = false, zoomToMouse = false }
    var mouse: MousePrefs {
        let m = app.viewOptions["mouse"] as? [String: Any] ?? [:]
        return MousePrefs(left: JSON.int(m, "left_mouse_drag_action", 2), middle: JSON.int(m, "middle_mouse_drag_action", 1),
                          right: JSON.int(m, "right_mouse_drag_action", 1), touchpad: JSON.int(m, "camera_navigation_style", 0) == 1,
                          reverse: JSON.bool(m, "reverse_mouse_wheel_zoom"), zoomToMouse: JSON.bool(m, "zoom_to_mouse"))
    }
    /// The primary drag came from a mouse or trackpad button (shouldReceive), not a finger or the Pencil.
    private var pointerDrag = false
    /// The last touch that went down was a finger (not the Pencil, not a pointer).
    private var fingerTouch = false
    /// The Pencil's touch: while it is down a finger or the palm starts nothing.
    private weak var pencilTouch: UITouch?
    private var pencilPoint: CGPoint?
    /// The button of a squeeze's or right click's menu (canvasMenu at that point), on the canvas while its menu is up.
    private(set) weak var menuButton: CanvasMenuButton?
    /// The pointer's touch that went down with the right (secondary) button.
    private weak var rightTouch: UITouch?
    private var rightPressed: Bool { rightTouch.map { $0.phase != .ended && $0.phase != .cancelled } ?? false }
    /// The other-button drag's button: middle (button 3) or right (secondary).
    private var otherIsMiddle = false
    private var lastHover: CGPoint?
    /// The touches that closed a canvas menu (Arrange options) as they went down: no gesture sees them.
    private let closingTouches = NSHashTable<UITouch>.weakObjects()
    /// What the last one-finger drag did ("orbit", "move", "navigator"): the scripted flow reads it.
    private(set) var lastDragKind = ""
    func forgetDrag() { lastDragKind = "" }
    /// What the drag under way does, for the flow.
    var dragging: String { "\(mode)" }
    /// Where the last one-finger drag started and what the pick there found ("object 1", "plate -1"): the flow reads it.
    private(set) var lastDragStart = CGPoint.zero
    private(set) var lastDragPick = ""
    /// The press's context-menu fetch (asked for near touch-down): a drag calls it off. The flow reads it.
    private(set) var pendingMenu: CoreMenuFetch?
    /// The one-finger drag's touch-down point (shouldReceive event), used by .began, with its touch: only while that
    /// touch is still down. A touch that ended without a drag (a tap, a long press's menu) left its point here, and the
    /// next drag that began near it without a touch-down of its own (the flow's router.drag) picked there: object 1
    /// tapped in t36, then drag-unselected's drag on object 0 moved object 1.
    private var touchDown: TouchDown?
    private struct TouchDown {
        let at: CGPoint
        weak var touch: UITouch?
        /// The touch is still on the screen (the drag beginning now is that touch's).
        var live: Bool { touch.map { $0.phase != .ended && $0.phase != .cancelled } ?? false }
    }
    /// What the press found under the finger (the context menu's pick, taken near touch-down), and a
    /// drag that waits for the core to take its grab (DragMode.pending).
    private var pressPick: (at: CGPoint, obj: CoreMenuFetch.Press?, time: CFTimeInterval)?
    /// The scripted flow: the core refuses the next grab once, as it does while the long-press menu's
    /// prefetch holds the engine lock (a timing a script cannot hit on purpose).
    var refuseNextDragStart = false
    /// The scripted flow: the next picks of a tap answer "busy", as the core does while its engine is busy past
    /// 100 ms with a scene copy older than the model (a timing a script cannot hit on purpose).
    var fakeBusyPicks = 0
    /// Taps (and double taps) the core answered "busy" for and that were tried again after a frame.
    private(set) var busyTapRetries = 0
    /// Long presses the core answered "busy" for, and each pick tried again after a frame (counted together).
    private(set) var busyMenuRetries = 0
    /// A new tap (or double tap) calls off the retry of an earlier one.
    private var tapGeneration = 0
    /// A press on a Move / Rotate / Scale grabber (pick kind "gizmo"): the drag grabs it there.
    private var pressGizmo: (at: CGPoint, time: CFTimeInterval)?
    private var pendingStart = CGPoint.zero
    private var pendingSince: CFTimeInterval = 0
    private var last = CGPoint.zero
    private var lastPan = CGPoint.zero
    /// A ⇧ + left drag's start (DragMode.rect), and the Shift / Control / Option keys a hardware keyboard holds.
    private var rectStart = CGPoint.zero
    /// T37: ⌥ was held when the rectangle started (2.5.1 m_volume_selection_mode = Volume at the mouse-down).
    private var rectPart = false
    private var shiftDown = false, controlDown = false, altDown = false
    private var lastScroll = CGPoint.zero
    /// T12: scroll points of ⌘ / Ctrl + wheel over the brim ears not yet a whole notch, and the end of that change.
    private var radiusScroll = 0.0
    private var radiusEnd: Task<Void, Never>?
    private var lastScale: CGFloat = 1
    private var lastRotation: CGFloat = 0
    private var menuAnchor: UIView?
    private var primaryDrag: UIPanGestureRecognizer?
    private var otherButtonDrag: UIPanGestureRecognizer?
    private var twoFingerPan: UIPanGestureRecognizer?
    /// Fingers on the canvas (FingerCounter), and Android's `multi` (GLView:125-158): set when a second finger
    /// lands, cleared when every finger is up. While it is set the one-finger drag, tap, double tap and long
    /// press do nothing, so a finger left over after a two-finger gesture stays inert until it lifts.
    private(set) var fingers = 0
    private(set) var multi = false
    /// Drags a second finger ended (committed), for the scripted flow.
    private(set) var dragsCommittedBySecondFinger = 0
    private var lastPanTouches = 0

    // Tuning (later rounds adjust these here).
    static let wheelZoomPerPoint: CGFloat = 0.006
    /// ⌥ + scroll on a cut view: a ratio step per point, so one ~10 pt wheel notch is the desktop's 0.01.
    static let sectionRatioPerPoint: Double = 0.001
    /// A wheel notch in scroll points (the section plane's 0.01 a notch at 0.001 a point).
    static let pointsPerNotch: Double = 10
    static let rotateOrbitPerRadian: CGFloat = 125

    init(canvas: CanvasView, app: AppModel, actions: WindowActions) {
        self.canvas = canvas
        self.app = app
        self.actions = actions
        super.init()
        let direct = NSNumber(value: UITouch.TouchType.direct.rawValue)
        let pencil = NSNumber(value: UITouch.TouchType.pencil.rawValue)
        let pointer = NSNumber(value: UITouch.TouchType.indirectPointer.rawValue)

        let tap = UITapGestureRecognizer(target: self, action: #selector(onTap(_:)))
        tap.allowedTouchTypes = [direct, pencil, pointer]
        tap.buttonMaskRequired = .primary

        // A double click (GLCanvas3D LeftDClick). The single tap still fires on each tap, as the desktop's
        // LeftDown selects before the double click arrives, so it never waits for the double tap to fail.
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(onDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.allowedTouchTypes = [direct, pencil, pointer]
        doubleTap.buttonMaskRequired = .primary
        doubleTap.delaysTouchesEnded = false   // the canvas's own touch tracking is not held back

        let drag = UIPanGestureRecognizer(target: self, action: #selector(onDrag(_:)))
        drag.maximumNumberOfTouches = 1
        drag.allowedTouchTypes = [direct, pencil, pointer]
        drag.allowedScrollTypesMask = []

        let twoFinger = UIPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
        twoFinger.minimumNumberOfTouches = 2
        twoFinger.maximumNumberOfTouches = 2   // three fingers are iPadOS's undo and redo (T76)
        twoFinger.allowedTouchTypes = [direct]
        twoFinger.allowedScrollTypesMask = []
        twoFingerPan = twoFinger

        let counter = FingerCounter()
        counter.allowedTouchTypes = [direct]
        counter.changed = { [weak self] before, after in self?.fingersChanged(from: before, to: after) }

        let otherButtons = UIPanGestureRecognizer(target: self, action: #selector(onPan(_:)))
        otherButtons.allowedTouchTypes = [pointer]
        otherButtons.allowedScrollTypesMask = []
        primaryDrag = drag
        otherButtonDrag = otherButtons

        let scroll = UIPanGestureRecognizer(target: self, action: #selector(onScroll(_:)))
        scroll.allowedTouchTypes = []
        scroll.allowedScrollTypesMask = .all

        let pinch = UIPinchGestureRecognizer(target: self, action: #selector(onPinch(_:)))
        let rotate = UIRotationGestureRecognizer(target: self, action: #selector(onRotate(_:)))
        rotate.allowedTouchTypes = [pointer]   // trackpad rotate only; touch rotation stays a pinch/pan
        let hover = UIHoverGestureRecognizer(target: self, action: #selector(onHover(_:)))

        // T63: a finger, the Pencil or a mouse button held on the Variable layer height bar. It begins at the touch
        // itself (gestureRecognizerShouldBegin asks the core whether the bar takes the point) and keeps the camera,
        // the selection and the long-press menu out of that touch.
        let layers = UILongPressGestureRecognizer(target: self, action: #selector(onLayersPress(_:)))
        layers.minimumPressDuration = 0
        layers.allowableMovement = .greatestFiniteMagnitude
        layers.allowedTouchTypes = [direct, pencil, pointer]
        layersPress = layers

        let rightClick = RightClick(target: self, action: #selector(onRightClick(_:)))
        rightClick.allowedTouchTypes = [pointer]

        for g in [counter, layers, tap, doubleTap, drag, twoFinger, otherButtons, rightClick, scroll, pinch, rotate, hover] as [UIGestureRecognizer] {
            g.delegate = self
            canvas.addGestureRecognizer(g)
        }
        canvas.addInteraction(UIContextMenuInteraction(delegate: self))
        canvas.addInteraction(UIPencilInteraction(delegate: self))   // T11, T75: double tap and squeeze
    }

    /// A view key or menu item turned the camera (CanvasView.setView): see AppModel.cameraMayHaveChanged.
    func cameraMayHaveChanged() { app.cameraMayHaveChanged() }

    func setShift(_ down: Bool) {
        // GLGizmoMeasure::gizmo_event ShiftDown / ShiftUp: point selection while Shift is held
        if down != shiftDown, ["Measure", "Assemble"].contains(actions?.vc?.win.gizmo ?? "") { MeasurePanelView.command(app, ["what": "point_selection", "on": down]) }
        shiftDown = down
        vp.setShift(down)
        canvas.setNeedsRedraw()
    }

    /// Control or Command held (wxMOD_CONTROL, Command on the desktop's Mac build): a Scale drag that
    /// starts with it scales one side only (GLGizmoScale3D's single-sided scaling).
    func setControl(_ down: Bool) {
        controlDown = down
        vp.setControl(down)
        canvas.setNeedsRedraw()
    }

    /// T37: Option held on a hardware keyboard (a ⇧⌥ drag draws the rectangle of parts; the gesture's own
    /// modifierFlags carry it for a pointer).
    func setAlt(_ down: Bool) { altDown = down }

    private var preview: Bool { actions?.vc?.win.tab == .preview }

    // MARK: The Design tab (T72)

    private var design: Bool { actions?.vc?.win.tab == .design }

    /// One touch for the Design view (sketching, handles, picks); true: the tool has the gesture.
    @discardableResult private func touch(_ kind: OCDesignTouch, _ p: CGPoint, _ flags: UIKeyModifierFlags = []) -> Bool {
        var m = 0
        if flags.contains(.alternate) || altDown { m |= 1 }
        if flags.contains(.control) || flags.contains(.command) || controlDown { m |= 2 }
        if flags.contains(.shift) || shiftDown { m |= 4 }
        return vp.designTouch(kind, atX: p.x, y: p.y, modifiers: m)
    }

    /// The long press's (right click's) menu: the verbs that fit what is under the finger (DesignPanel's context menu).
    private func designMenu(at p: CGPoint) -> () -> UIMenu? {
        let d = app.design, before = d.context.count
        touch(.cancel, p)
        touch(.longPress, p)
        canvas.setNeedsRedraw()
        return {
            UIMenu(children: [UIDeferredMenuElement.uncached { done in
                Task { @MainActor in
                    for _ in 0..<20 where d.context.count == before { try? await Task.sleep(nanoseconds: 50_000_000) }
                    let offer = d.context.count == before ? d.offer : d.context.offer
                    let fits = d.verbs.filter { $0.sketch == d.sketching && Self.fits($0, d, offer) }
                    done(fits.map { v in UIAction(title: v.name, image: UIImage(named: v.icon)) { _ in d.run(v) } })
                }
            }])
        }
    }

    private static func fits(_ v: DesignModel.Verb, _ d: DesignModel, _ offer: Int) -> Bool { d.applies(v, offer: offer) }

    // MARK: Variable layer height (T63)

    private weak var layersPress: UIGestureRecognizer?
    /// The bar is held: the core keeps changing the layers every 100 ms until layersRelease.
    private(set) var layersHeld = false
    var layersOpen: Bool { !preview && actions?.vc?.win.gizmo == LayersPanelView.gizmo }

    /// The bar's action for a press: a mouse button with Shift as on the desktop (left add detail, right remove detail,
    /// Shift + left reset to base, Shift + right smoothing); -1 for a finger or the Pencil: the panel's touch action.
    static func layersAction(buttons: UIEvent.ButtonMask, shift: Bool) -> Int {
        buttons.isEmpty ? -1 : (buttons.contains(.secondary) ? 1 : 0) + (shift ? 2 : 0)
    }

    /// A touch on the bar goes down (false: not on the bar), moves and lifts. The scripted flow calls these too.
    func layersDown(at p: CGPoint, action: Int) -> Bool {
        // the action the panel shows, also when its command is still on the way to the core
        let act = action < 0 ? JSON.int(ToolState.layers.s, "touch_action", -1) : action
        guard layersOpen, !multi, vp.layersPressAt(x: p.x, y: p.y, action: act) else { return false }
        layersHeld = true
        canvas.becomeFirstResponder()
        canvas.setNeedsRedraw()
        return true
    }

    func layersMove(to p: CGPoint) {
        guard layersHeld else { return }
        vp.layersMoveTo(x: p.x, y: p.y)
        canvas.setNeedsRedraw()
    }

    func layersUp() {
        guard layersHeld else { return }
        layersHeld = false
        vp.layersRelease()   // one undo step; the project event that follows makes the panel read its state again
        canvas.setNeedsRedraw()
    }

    /// Whether a canvas point is on the bar (vlh.state's rectangle, in fractions of the view).
    func onLayersBar(_ p: CGPoint) -> Bool {
        let b = (ToolState.layers.s["bar"] as? [NSNumber])?.map(\.doubleValue) ?? []
        guard layersOpen, b.count == 4, canvas.bounds.width > 0, canvas.bounds.height > 0 else { return false }
        let x = p.x / canvas.bounds.width, y = p.y / canvas.bounds.height
        return x >= b[0] && x <= b[2] && y >= b[1] && y <= b[3]
    }

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        // A button whose drag leaves the camera alone (none, or the touchpad style) still clicks, as the desktop's
        // ignore_right_up, which only a camera move sets.
        if g === otherButtonDrag { return !mouse.touchpad && (otherIsMiddle ? mouse.middle : mouse.right) != 0 }
        guard g === layersPress else { return true }
        return layersDown(at: g.location(in: canvas),
                          action: Self.layersAction(buttons: g.buttonMask, shift: g.modifierFlags.contains(.shift) || shiftDown))
    }

    @objc private func onLayersPress(_ g: UILongPressGestureRecognizer) {
        switch g.state {
        case .changed: layersMove(to: g.location(in: canvas))
        case .ended, .cancelled, .failed: layersUp()
        default: break
        }
    }

    // MARK: Gestures

    /// TOUCH_UX_SPEC §2, as Android (GLView:124-167): a second finger landing ends the one-finger drag (a move
    /// or a grabber's drag is committed, one undo step) and sets `multi`; the fingers then pan and zoom; when
    /// every finger is up, `multi` clears.
    private func fingersChanged(from before: Int, to after: Int) {
        fingers = after
        if before < 2 && after >= 2 {
            if mode != .none {
                log("second finger: the \(mode) drag ends here")
                if mode == .move { dragsCommittedBySecondFinger += 1 }
                endDrag(at: last)
            }
            pendingMenu?.cancel(); pendingMenu = nil
            layersUp()
            multi = true
        }
        if after == 0 { multi = false }
    }

    @objc private func onTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended else { return }
        guard !multi else { log("tap ignored: a second finger is still counted (\(fingers))"); return }
        click(at: g.location(in: canvas), flags: g.modifierFlags)
    }

    /// A click with the keyboard's modifiers, as GLCanvas3D::on_mouse reads them: ⌘ (or ⇧) toggles the object in the
    /// selection (the core's selection.set with add toggles) and keeps the selection on the empty bed; ⌥ picks the
    /// part. The scripted flow calls this with the flags a pointer click carries.
    func click(at p: CGPoint, flags: UIKeyModifierFlags) {
        tap(at: p, add: flags.contains(.shift) || flags.contains(.command), part: flags.contains(.alternate))
    }

    /// What a tap does at a canvas point: the navigator, painting, an object's selection, or another
    /// plate made current. The scripted flow calls this with real canvas points, as it does `drag`.
    /// `part`: ⌥ held, the desktop's volume selection mode (GLCanvas3D: Alt picks the part, not the object).
    /// `busySince`: a retry of a tap the core answered "busy" for, first tried then.
    func tap(at p: CGPoint, add: Bool, part: Bool = false, busySince: CFTimeInterval? = nil) {
        if busySince == nil { tapGeneration &+= 1 }
        canvas.becomeFirstResponder()
        actions?.canvasTookKeys()
        defer { canvas.setNeedsRedraw() }
        if vp.navigatorTouchAt(x: p.x, y: p.y, action: 0) {
            _ = vp.navigatorTouchAt(x: p.x, y: p.y, action: 2)
            app.cameraMayHaveChanged()
            if app.assembleView { app.refreshAssemble() }   // the core's Return and explosion slider take this path
            return
        }
        if fingerNavigates {
            if !PencilModel.shared.hinted {
                PencilModel.shared.hinted = true
                app.toast("A finger moves the view here. To draw with it, turn off Draw with Apple Pencil only.", error: false)
            }
            return
        }
        if design {
            let flags: UIKeyModifierFlags = add ? .shift : part ? .alternate : []
            touch(.press, p, flags)
            touch(.release, p, flags)
            return
        }
        if vp.paintTapAt(x: p.x, y: p.y) || vp.centerOfMassTapAt(x: p.x, y: p.y) { return }
        guard !preview else { return }
        // GLGizmoCut3D: while connectors are edited a tap adds one on the cut section or selects one;
        // otherwise a tap keeps the object selected, and with it the Cut panel.
        if actions?.vc?.win.gizmo == "Cut" {
            if app.cutEditing { cutTap("cut_connector_tap", at: p); return }
            // A click on the cut plane that is not a drag flips it (GLGizmoCut3D's on_mouse, flip_cut_plane).
            if JSON.string(vp.pickAt(x: p.x, y: p.y), "kind") == "cut_plane" {
                Task { _ = await app.cut("cut_set", ["flip": true]); app.gizmoRevision &+= 1 }
            }
            return
        }
        // GLGizmoMeshBoolean::gizmo_event LeftDown: the part under the finger becomes Part 1, then Part 2.
        if actions?.vc?.win.gizmo == "Mesh boolean" { toolTap("boolean.tap", ToolState.boolean, at: p); return }
        // GLGizmoBrimEars::gizmo_event LeftDown: a tap on an ear selects it, on the object adds one on the bed under it.
        if actions?.vc?.win.gizmo == "Brim ears" { toolTap("brim_ears.tap", ToolState.brimEars, at: p); return }
        // GLGizmoMeasure::on_mouse LeftDown: the hovered point, edge, circle or plane becomes feature 1, then feature 2.
        // GLGizmoAssembly (the same core tool): a face (or point / circle) becomes Face 1 (Fixed), then Face 2 (Moving).
        if ["Measure", "Assemble"].contains(actions?.vc?.win.gizmo ?? "") { toolTap("measure.tap", ToolState.measure, at: p); return }
        let pick = tapPick(at: p)
        // Viewport's busy pick (commands.md "Viewport"): the engine was busy past 100 ms with a scene copy older than
        // the model, so the core names nothing. The tap changes nothing (no deselect, no plate or empty-bed action)
        // and is tried again once the next frame has drawn.
        if JSON.string(pick, "kind") == "busy" {
            retryBusy(since: busySince, "tap at \(Int(p.x)),\(Int(p.y))") { [weak self] since in self?.tap(at: p, add: add, part: part, busySince: since) }
            return
        }
        // GLGizmoEmboss::on_mouse_change_selection (and GLGizmoSVG's data_changed): a tap on a text (SVG) part edits
        // it (the panel follows the selection); a tap anywhere else selects as usual, and the panel closes.
        if let g = actions?.vc?.win.gizmo, g == TextPanelView.gizmo || g == SvgPanelView.gizmo, JSON.string(pick, "kind") == "object" {
            let obj = JSON.int(pick, "obj"), vol = JSON.int(pick, "vol", -1)
            if let part = app.objects.first(where: { $0.id == obj })?.parts.first(where: { $0.id == vol }),
               g == TextPanelView.gizmo ? part.text : part.svg {
                app.selectPart(obj: obj, vol: vol)
                return
            }
        }
        if let plane = pick["flatten"] as? [String: Any] { app.layOnFace(plane); return }   // Lay on Face: a face
        if let icon = pick["plate_icon"] as? String, let plate = (pick["plate"] as? NSNumber)?.intValue {
            actions?.plateIcon(icon, plate: plate)   // the plate's own icons (PartPlate)
            return
        }
        if JSON.string(pick, "kind") == "object" {
            if part, JSON.int(pick, "vol", -1) >= 0 { app.selectPart(obj: JSON.int(pick, "obj"), vol: JSON.int(pick, "vol")); return }
            // the copy under the finger, not all of the object's (Selection::add in the Instance mode)
            let obj = JSON.int(pick, "obj")
            app.select(object: obj, instance: app.copies(of: obj) > 1 ? JSON.int(pick, "inst", -1) : -1, add: add)
        } else {
            // A tap on another plate's empty bed makes it current, as a click does on the desktop
            // (PartPlate picking); the core names the plate under the tap (bed_plate).
            // T63: while the layer heights are edited a click beside the object keeps it and the plate
            // (GLCanvas3D::on_mouse: !is_layers_editing_enabled()).
            if layersOpen { return }
            if !add, let plate = (pick["bed_plate"] as? NSNumber)?.intValue, plate != app.currentPlate { app.selectPlate(plate) }
            if !add && app.hasSelection { app.deselectAll(); closeMoveTools() }
        }
    }

    @objc private func onDoubleTap(_ g: UITapGestureRecognizer) {
        guard g.state == .ended, !multi, !fingerNavigates else { return }
        doubleTap(at: g.location(in: canvas))
    }

    /// GLCanvas3D::on_mouse LeftDClick: on a text or SVG part (with no tool or Move, Rotate, Scale, Text or
    /// SVG open) that part is selected and its tool opens; otherwise the Process panel switches to the
    /// object's settings, or to Global on the background (EVT_GLCANVAS_SWITCH_TO_OBJECT / _TO_GLOBAL).
    func doubleTap(at p: CGPoint, busySince: CFTimeInterval? = nil) {
        if design { touch(.doubleTap, p); canvas.setNeedsRedraw(); return }
        guard !preview, let vc = actions?.vc else { return }
        if busySince == nil { tapGeneration &+= 1 }
        let pick = tapPick(at: p)
        if JSON.string(pick, "kind") == "busy" {   // as a tap: nothing now, again after the next frame
            retryBusy(since: busySince, "double tap at \(Int(p.x)),\(Int(p.y))") { [weak self] since in self?.doubleTap(at: p, busySince: since) }
            return
        }
        let onObject = JSON.string(pick, "kind") == "object"
        if onObject, [nil, "Move", "Rotate", "Scale", TextPanelView.gizmo, SvgPanelView.gizmo].contains(vc.win.gizmo) {
            let obj = JSON.int(pick, "obj"), vol = JSON.int(pick, "vol", -1)
            if let part = app.objects.first(where: { $0.id == obj })?.parts.first(where: { $0.id == vol }), part.text || part.svg {
                app.selectPart(obj: obj, vol: vol)
                vc.openTool(part.text ? TextPanelView.gizmo : SvgPanelView.gizmo)
                return
            }
        }
        if vc.win.gizmo == nil || !onObject { vc.win.processObjectsMode = onObject }
        if onObject && !vc.win.sidebarShown { vc.perform(.collapseSidebar) }   // the panel it switched to, in view
    }

    /// A tap's or a long press's pick (the flow can make it answer "busy").
    private func tapPick(at p: CGPoint) -> [String: Any] {
        if fakeBusyPicks > 0 { fakeBusyPicks -= 1; return ["kind": "busy", "hit": false] }
        return vp.pickAt(x: p.x, y: p.y)
    }

    /// A long press the core answered "busy" for: picked again after each frame until the core answers (2 s at most,
    /// as a tap; a drag calling the menu off stops it). What it found, as configurationForMenuAtLocation reads a pick:
    /// the object, or no object and the plate whose empty bed it is; nil for a grabber or, with a tool open, off the
    /// object (no menu there).
    private func settledMenuPick(at p: CGPoint) async -> (object: CoreMenuFetch.Press?, plate: Int?)? {
        let first = CACurrentMediaTime()
        while !Task.isCancelled {
            let pick = tapPick(at: p)
            let kind = JSON.string(pick, "kind")
            if kind != "busy" {
                if kind == "gizmo" { return nil }
                let object = pressOf(pick)
                if object == nil, actions?.vc?.win.gizmo != nil { return nil }
                pressPick = (p, object, CACurrentMediaTime())
                log("long press at \(Int(p.x)),\(Int(p.y)) after busy: \(kind) \(object?.obj ?? -1)")
                return (object, object == nil ? (pick["bed_plate"] as? NSNumber)?.intValue : nil)
            }
            guard CACurrentMediaTime() - first < 2 else { log("long press at \(Int(p.x)),\(Int(p.y)): the core stayed busy for 2 s, no menu"); return nil }
            busyMenuRetries += 1
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in canvas.afterNextFrame { c.resume() } }
        }
        return nil
    }

    /// A tap the core answered "busy" for, tried again once the next frame has drawn (each try may wait 100 ms in the
    /// core); a newer tap calls it off, and after 2 s of busy answers it is dropped.
    private func retryBusy(since: CFTimeInterval?, _ what: String, _ again: @escaping (CFTimeInterval) -> Void) {
        let first = since ?? CACurrentMediaTime(), gen = tapGeneration
        guard CACurrentMediaTime() - first < 2 else { log("\(what): the core stayed busy for 2 s, the tap is dropped"); return }
        busyTapRetries += 1
        if since == nil { log("\(what): the core answered busy, tried again after the next frame") }
        canvas.afterNextFrame { [weak self] in
            guard let self, self.tapGeneration == gen else { return }
            again(first)
        }
    }

    /// A Cut tap at a canvas point (a connector added, selected or removed; a part moved to the other
    /// side). The command takes the core camera's pixels: the bridge scales the other calls itself.
    func cutTap(_ cmd: String, at p: CGPoint, delete: Bool = false) {
        let s = canvas.contentScaleFactor
        var args: [String: Any] = ["x": p.x * s, "y": p.y * s]
        if delete { args["delete"] = true }
        Task {
            await app.cut(cmd, args)
            app.gizmoRevision &+= 1
            canvas.setNeedsRedraw()
        }
    }

    /// A T12 tool's tap (Mesh boolean, Measure, Brim ears): the core camera's pixels, as for Cut; the reply is
    /// the tool's new state.
    func toolTap(_ cmd: String, _ tool: ToolState, at p: CGPoint, remove: Bool = false) {
        let s = canvas.contentScaleFactor
        var args: [String: Any] = ["x": p.x * s, "y": p.y * s]
        if remove { args["remove"] = true }
        Task {
            if let r = await app.run(cmd, args) { tool.s = r }
            canvas.setNeedsRedraw()
        }
    }

    /// GLGizmoBrimEars RightDown: the ear under the point is removed (the long press / right click menu's Remove).
    func removeBrimEar(at p: CGPoint) { toolTap("brim_ears.tap", ToolState.brimEars, at: p, remove: true) }

    @objc private func onDrag(_ g: UIPanGestureRecognizer) {
        guard !multi else {   // after a second finger landed: inert until every finger is up
            if g.state == .began { log("drag ignored: a second finger is still counted (\(fingers))") }
            return
        }
        drag(g.state, at: g.location(in: canvas), translation: g.translation(in: canvas),
             flags: g.modifierFlags.union(TouchModifiers.override ?? []), pointer: pointerDrag)   // T37: the flow's ⇧ / ⌘
    }

    /// What a left button drag off any object does (GLCanvas3D is_camera_rotate/pan with left_mouse_drag_action):
    /// rotate, pan or nothing; the touchpad camera style moves the camera only with a plain move, never a button drag.
    /// Fingers and the Pencil keep the touch rules (TOUCH_UX_SPEC: one finger orbits).
    private func cameraMode(pointer: Bool) -> DragMode {
        guard pointer else { return .orbit }
        let m = mouse
        if m.touchpad { return .none }
        return m.left == 2 ? .orbit : m.left == 1 ? .pan : .none
    }

    private func cameraStep(_ d: CGPoint) {
        if mode == .orbit { vp.orbit(byDX: d.x, dy: d.y) } else if mode == .pan { vp.panBy(dx: d.x, dy: d.y) }
    }

    /// What the one-finger drag does with the recogniser's state and points: the navigator cube, an
    /// object move (the core's drag_start decides, and picks an unselected object itself), or an orbit.
    /// The scripted flow calls this with real canvas points: the same path as a finger, minus UIKit.
    /// `flags`: the keyboard's modifiers (⇧ at the start draws a selection rectangle, ⌘ at the release adds to it).
    /// `pointer`: a mouse/trackpad button drag (the left_mouse_drag_action mapping applies off objects).
    func drag(_ state: UIGestureRecognizer.State, at p: CGPoint, translation: CGPoint, flags: UIKeyModifierFlags = [], pointer: Bool = false) {
        switch state {
        case .began:
            canvas.becomeFirstResponder()
            // The long-press menu's prefetch (selection.set, menu.get) may hold the engine lock right now:
            // then the core answers "no" to the grab and "nothing" to a pick, whatever is under the finger.
            let menuBusy = pendingMenu.map { $0.started && $0.items == nil } ?? false
            let held = pendingMenu
            pendingMenu?.cancel(); pendingMenu = nil
            var start = CGPoint(x: p.x - translation.x, y: p.y - translation.y)
            if let d = touchDown, d.live, hypot(d.at.x - start.x, d.at.y - start.y) < 80 { start = d.at }
            touchDown = nil
            // This press's own menu was asked for on an object. A press answered "busy" and not picked again yet may be on
            // one too. A menu from an earlier press or a click says nothing about this drag.
            let menuObject = held.map { m in
                !m.noDrag && (m.object != nil || m.resolve != nil) && m.point.map { hypot($0.x - start.x, $0.y - start.y) < 40 } ?? false
            } ?? false
            if fingerNavigates {   // only the Pencil draws: the finger moves the view
                pressGizmo = nil; pressPick = nil
                if vp.navigatorTouchAt(x: start.x, y: start.y, action: 0) { mode = .navigator } else {
                    mode = cameraMode(pointer: false)
                    cameraStep(CGPoint(x: p.x - start.x, y: p.y - start.y))
                }
                lastDragKind = "\(mode)"; lastDragStart = start; last = p
                canvas.setNeedsRedraw()
                return
            }
            if design {
                pressGizmo = nil; pressPick = nil
                if vp.navigatorTouchAt(x: start.x, y: start.y, action: 0) { mode = .navigator }
                else if touch(.press, start, flags) { mode = .design; touch(.drag, p, flags) }
                else {
                    touch(.cancel, start)   // the finger moves the camera
                    mode = cameraMode(pointer: pointer)
                    cameraStep(CGPoint(x: p.x - start.x, y: p.y - start.y))
                }
                lastDragKind = "\(mode)"; lastDragStart = start; last = p
                canvas.setNeedsRedraw()
                return
            }
            // On a grabber (the core's pick, or the press that rested there): the gizmo's drag, retried
            // while the engine lock is busy, never the camera or the object under it.
            let gizmoPress = pressGizmo.flatMap { CACurrentMediaTime() - $0.time < 2 && hypot($0.at.x - start.x, $0.at.y - start.y) < 40 ? $0.at : nil }
            pressGizmo = nil
            // Picked before anything turns the camera. The volumes' pick needs no engine lock, so it still finds the
            // object when drag_start refuses an unselected one because the lock is busy (Viewport::drag_start).
            let pick = vp.pickAt(x: start.x, y: start.y)
            let onGrabber = !preview && (gizmoPress != nil || JSON.string(pick, "kind") == "gizmo")
            // TOUCH_UX_SPEC §1 "Drag": a drag on an unselected object selects and moves it wherever the core would
            // (no tool open, or one whose drags fall through to the object), so a busy "no" is retried, not an orbit.
            let fallsThrough = [nil, "Move", "Rotate", "Scale", TextPanelView.gizmo, SvgPanelView.gizmo, LayersPanelView.gizmo].contains(actions?.vc?.win.gizmo)
            let objectHere = !preview && JSON.string(pick, "kind") == "object" && fallsThrough
            if onGrabber, let g = gizmoPress { start = g }
            if vp.navigatorTouchAt(x: start.x, y: start.y, action: 0) {
                mode = .navigator
            } else if !preview, !onGrabber, fallsThrough, flags.contains(.shift) || shiftDown {
                // GLCanvas3D::on_mouse: ⇧ + left down starts the selection rectangle, on an object too; only the
                // gizmo's grabbers and the navigator come first. Paint tools and Cut never start it.
                mode = .rect
                rectStart = start
                rectPart = flags.contains(.alternate) || altDown
                rectPreview(to: p)
            } else if !preview && grab(at: start) {
                mode = .move
                vp.dragMoveTo(x: p.x, y: p.y)
            } else if onGrabber {
                mode = .pending
                pendingStart = start
                pendingSince = CACurrentMediaTime()
            } else if !preview, menuBusy || menuObject || objectHere || pressedObject(near: start) != nil
                        || (fallsThrough && JSON.string(pick, "kind") == "busy") {
                // An object is under the finger (the pick, or the press's own pick), or the menu's prefetch was
                // running, and the core said no: its engine lock was busy (drag_start never waits for it on an
                // unselected object). Orbiting then turned the camera under a finger meant to move the object.
                // A pick answered "busy" (the engine busy with an old scene copy) may be on an object too.
                // Try the grab again on the next moves.
                mode = .pending
                // Retry where the press found the object: the pan's own start can lie past its slop.
                if let h = pressPick, h.obj != nil, CACurrentMediaTime() - h.time < 2, hypot(h.at.x - start.x, h.at.y - start.y) < 40 {
                    pendingStart = h.at
                } else { pendingStart = start }
                pendingSince = CACurrentMediaTime()
            } else {
                mode = cameraMode(pointer: pointer)
                cameraStep(CGPoint(x: p.x - start.x, y: p.y - start.y))
            }
            pressPick = nil
            lastDragKind = "\(mode)"
            lastDragStart = start
            lastDragPick = "\(JSON.string(pick, "kind")) \(JSON.int(pick, "obj", -1))"
            log("drag from \(Int(start.x)),\(Int(start.y)) on \(JSON.string(pick, "kind")) \(JSON.int(pick, "obj", -1)): \(mode)")
            last = p
        case .changed:
            switch mode {
            case .orbit, .pan: cameraStep(CGPoint(x: p.x - last.x, y: p.y - last.y))
            case .move: vp.dragMoveTo(x: p.x, y: p.y)
            case .pending:
                if grab(at: pendingStart) {
                    mode = .move
                    vp.dragMoveTo(x: p.x, y: p.y)
                    log("drag: the grab took after \(Int((CACurrentMediaTime() - pendingSince) * 1000)) ms")
                } else if CACurrentMediaTime() - pendingSince > 0.5 {
                    mode = .orbit   // still no object: the camera turns, as on the empty bed
                    log("drag: no grab after 500 ms, orbit")
                }
                lastDragKind = "\(mode)"
            case .navigator: _ = vp.navigatorTouchAt(x: p.x, y: p.y, action: 1)
            case .rect: rectPreview(to: p)
            case .design: touch(.drag, p, flags)
            case .none: break
            }
            last = p
        default:
            endDrag(at: p, flags: state == .ended ? flags : nil)
        }
        canvas.setNeedsRedraw()
    }

    /// The drag's end: the move the core returns is committed (one undo step), the navigator released.
    /// `flags`: the modifiers at a real release; nil when the drag was cancelled (a selection rectangle then selects nothing).
    private func endDrag(at p: CGPoint, flags: UIKeyModifierFlags? = nil) {
        if mode == .move { app.commitDrag(vp.dragEnd()) }
        if mode == .design { touch(flags == nil ? .cancel : .release, p, flags ?? []) }
        if mode == .rect { finishRect(at: p, add: flags.map { $0.contains(.command) || $0.contains(.control) || controlDown }) }
        if mode == .navigator { _ = vp.navigatorTouchAt(x: p.x, y: p.y, action: 2) }
        if mode == .orbit || mode == .navigator || mode == .pan { app.cameraMayHaveChanged() }
        mode = .none
        canvas.setNeedsRedraw()
    }

    /// The selection rectangle from the drag's start to `p`, in points: the core draws it dashed (GLSelectionRectangle).
    private func rectPreview(to p: CGPoint) {
        let r = ["x": rectStart.x, "y": rectStart.y, "w": p.x - rectStart.x, "h": p.y - rectStart.y]
        Task { _ = try? await app.engine.call(Cmd.selectionRectPreview, r) }
    }

    /// GLCanvas3D::deselect_all's m_gizmos.reset_all_states(), for the tools that let a click beside the object through
    /// (the others handle that click themselves).
    private func closeMoveTools() {
        guard let win = actions?.vc?.win, let g = win.gizmo, ["Move", "Rotate", "Scale", "Lay on face"].contains(g) else { return }
        win.gizmo = nil
    }

    /// The rectangle's release (GLSelectionRectangle::stop_dragging): the outline goes, and the objects with pixels
    /// inside it become the selection, or join it with ⌘ held (`add`). `add` nil: cancelled, nothing selected.
    /// T37: ⌥ at the start sends `part` (the core then joins hit solid parts while the selection is already parts;
    /// ⌥ never removes: 2.5.1 has no deselect rectangle).
    private func finishRect(at p: CGPoint, add: Bool?) {
        var r: [String: Any] = ["x": rectStart.x, "y": rectStart.y, "w": p.x - rectStart.x, "h": p.y - rectStart.y]
        if add == true { r["add"] = true }
        if rectPart { r["part"] = true }
        Task {
            _ = try? await app.engine.call(Cmd.selectionRectPreview, [:])
            if add != nil { _ = await app.run(Cmd.selectionRect, r) }
            if add == false, !app.hasSelection { closeMoveTools() }   // 2.5.4: an empty rectangle is deselect_all too
            canvas.setNeedsRedraw()
        }
    }

    /// The core's drag_start at a canvas point (the flow can make it refuse once, as when busy).
    /// The object, copy and part a pick found, nil off the objects.
    private func pressOf(_ pick: [String: Any]) -> CoreMenuFetch.Press? {
        guard JSON.string(pick, "kind") == "object" else { return nil }
        return (JSON.int(pick, "obj"), JSON.int(pick, "inst", -1), JSON.int(pick, "vol", -1))
    }

    private func grab(at p: CGPoint) -> Bool {
        if refuseNextDragStart { refuseNextDragStart = false; return false }
        return vp.dragStartAt(x: p.x, y: p.y)
    }

    /// The object a recent press found at about this point (the long press's own pick).
    private func pressedObject(near p: CGPoint) -> CoreMenuFetch.Press? {
        // 40 pt: the pan's start can lie its slop away from where the finger rested.
        guard let h = pressPick, let o = h.obj, CACurrentMediaTime() - h.time < 2, hypot(h.at.x - p.x, h.at.y - p.y) < 40 else { return nil }
        return o
    }

    @objc private func onPan(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: canvas)
        if g.state == .began { lastPan = .zero; lastPanTouches = g.numberOfTouches }
        if g === twoFingerPan, g.state == .changed, g.numberOfTouches != lastPanTouches {
            // A finger lifted or landed: the centroid jumps, so start from here (Android pans on the other
            // fingers after POINTER_UP; a lone finger left over pans nothing).
            lastPan = t; lastPanTouches = g.numberOfTouches
        }
        if g === twoFingerPan, g.numberOfTouches < 2 || fingers > 2 { return }
        if g.state == .began || g.state == .changed {
            let d = CGPoint(x: t.x - lastPan.x, y: t.y - lastPan.y)
            lastPan = t
            if g === otherButtonDrag { buttonDrag(by: d, middle: otherIsMiddle) } else { vp.panBy(dx: d.x, dy: d.y); canvas.setNeedsRedraw() }
        }
        if g === otherButtonDrag, g.state == .ended { app.cameraMayHaveChanged() }
    }

    /// A right or middle button drag step: that button's mapping (right/middle_mouse_drag_action 1 pan, 2 rotate,
    /// 0 none; over objects too, as the desktop). The touchpad camera style moves the camera with no button only.
    func buttonDrag(by d: CGPoint, middle: Bool) {
        let m = mouse
        guard !m.touchpad else { return }
        switch middle ? m.middle : m.right {
        case 1: pointerPan(by: d)
        case 2: vp.orbit(byDX: d.x, dy: d.y); canvas.setNeedsRedraw()
        default: break
        }
    }

    /// A right or middle button drag step of `d` points. The desktop's defaults (right_mouse_drag_action and
    /// middle_mouse_drag_action 1) pan the view with the pointer. The scripted flow calls this, as it does `scroll(by:)`.
    func pointerPan(by d: CGPoint) {
        vp.panBy(dx: d.x, dy: d.y)
        canvas.setNeedsRedraw()
    }

    @objc private func onScroll(_ g: UIPanGestureRecognizer) {
        let t = g.translation(in: canvas)
        if g.state == .began { lastScroll = .zero; DensityModel.shared.pointerUsed() }   // scroll events come from a pointer device
        guard g.state == .began || g.state == .changed else { return }
        let d = CGPoint(x: t.x - lastScroll.x, y: t.y - lastScroll.y)
        lastScroll = t
        scroll(by: d, at: g.location(in: canvas), alt: g.modifierFlags.contains(.alternate),
               control: !g.modifierFlags.isDisjoint(with: [.control, .command]))
    }

    /// GLGizmoBrimEars::gizmo_event MouseWheelUp / Down with Ctrl (⌘ on the Mac): 0.1 mm a notch, 0.1 to 100 mm. The
    /// selected ear follows; the change is one undo step, taken at the next wheel without Ctrl (upstream), by any other
    /// touch on the ears (the core) or half a second after the last notch.
    private func brimRadiusScroll(_ dy: Double) {
        radiusScroll += dy / Self.pointsPerNotch
        let n = radiusScroll.rounded(.towardZero)
        guard n != 0 else { return }
        radiusScroll -= n
        let tool = ToolState.brimEars
        let r = min(max(((JSON.double(tool.s, "radius") + 0.1 * n) * 100).rounded() / 100, 0.1), 100)
        tool.set(app, "brim_ears.set", ["radius": r])
        canvas.setNeedsRedraw()
        radiusEnd?.cancel()
        radiusEnd = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            if !Task.isCancelled { self?.endRadiusScroll() }
        }
    }

    /// GLGizmoBrimEars::apply_radius_change.
    private func endRadiusScroll() {
        guard radiusEnd != nil else { return }
        radiusEnd?.cancel(); radiusEnd = nil
        radiusScroll = 0
        guard actions?.vc?.win.gizmo == "Brim ears" else { return }   // closing the tool ended it in the core
        let tool = ToolState.brimEars
        tool.set(app, "brim_ears.set", ["radius": JSON.double(tool.s, "radius"), "final": true])
    }

    /// GLGizmoMeasure::render_dimensioning: "Edit to scale" is in the 3D view only (not the Assembly view).
    var canEditDistance: Bool { !app.assembleView && actions?.vc?.win.gizmo == "Measure" }
    func editMeasuredDistance(_ value: Double) { actions?.editMeasuredDistance(value) }

    /// A wheel or two-finger scroll step of `d` points. As the desktop's defaults (GLCanvas3D::on_mouse_wheel with
    /// zoom_to_mouse and reverse_mouse_wheel_zoom off): scrolling up zooms in about the view's centre; ⌥ moves
    /// the section plane while the view is cut, else pans. `at` is kept for zoom_to_mouse once the core shows it.
    /// `control`: ⌘ or Ctrl held, which changes the brim ears' radius while that tool is open.
    func scroll(by d: CGPoint, at p: CGPoint, alt: Bool, control: Bool = false) {
        if actions?.vc?.win.gizmo == "Brim ears", !alt {
            if control || controlDown { brimRadiusScroll(Double(d.y)); return }
            endRadiusScroll()
        }
        if onLayersBar(p) {
            // GLCanvas3D::on_mouse_wheel over the layer height bar: the edited band's width, a tenth a notch (T63)
            let w = JSON.double(ToolState.layers.s, "band_width", 2)
            let to = min(max(w * (1 + 0.1 * Double(d.y) / Self.pointsPerNotch), 1.5), 10)
            if to != w { ToolState.layers.set(app, "vlh.command", ["what": "set", "band_width": to]) }
            return
        }
        if alt, app.sectionActive {
            // The desktop's Alt + wheel moves the section plane (0.01 a notch); while the view isn't cut,
            // ⌥ + scroll stays the iPad's pan.
            app.setSectionRatio(app.sectionRatio + Double(d.y) * Self.sectionRatioPerPoint)
        } else if alt {
            vp.panBy(dx: d.x, dy: d.y)
        } else {
            // on_mouse_wheel: reverse_mouse_wheel_zoom flips the direction; zoom_to_mouse zooms about the pointer.
            let m = mouse
            let c = m.zoomToMouse ? p : CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY)
            vp.zoom(by: exp((m.reverse ? -d.y : d.y) * Self.wheelZoomPerPoint), atX: c.x, y: c.y)
        }
        canvas.setNeedsRedraw()
    }

    @objc private func onPinch(_ g: UIPinchGestureRecognizer) {
        if g.state == .began { lastScale = 1 }
        guard g.state == .began || g.state == .changed, g.scale > 0 else { return }
        if g.numberOfTouches == 1 || fingers > 2 { lastScale = g.scale; return }   // one finger left: no zoom until it lifts
        let p = g.location(in: canvas)
        vp.zoom(by: g.scale / lastScale, atX: p.x, y: p.y)
        lastScale = g.scale
        canvas.setNeedsRedraw()
    }

    @objc private func onRotate(_ g: UIRotationGestureRecognizer) {
        if g.state == .began { lastRotation = 0 }
        guard g.state == .began || g.state == .changed else { return }
        if fingers > 2 { lastRotation = g.rotation; return }
        vp.orbit(byDX: -(g.rotation - lastRotation) * Self.rotateOrbitPerRadian, dy: 0)
        lastRotation = g.rotation
        canvas.setNeedsRedraw()
    }

    /// Trackpad, mouse and Apple Pencil hover (UIHoverGestureRecognizer reports all three): the point while the
    /// pointer is over the canvas, NAN, NAN once it leaves (IP.4: hoverAtX:y: hovers objects, ImGui windows and the
    /// plate icons).
    @objc private func onHover(_ g: UIHoverGestureRecognizer) {
        switch g.state {
        case .began, .changed: hover(at: g.location(in: canvas), flags: g.modifierFlags)
        default: hover(at: nil)
        }
    }

    /// The hover point in canvas points; nil: the pointer left. With the touchpad camera style a plain move with ⌥
    /// held rotates and with ⇧ held pans (GLCanvas3D is_camera_rotate/pan, m_is_touchpad_navigation).
    func hover(at p: CGPoint?, flags: UIKeyModifierFlags = []) {
        if let p, let l = lastHover, mouse.touchpad {
            let alt = flags.contains(.alternate), shift = flags.contains(.shift)
            if alt != shift {
                let d = CGPoint(x: p.x - l.x, y: p.y - l.y)
                if alt { vp.orbit(byDX: d.x, dy: d.y) } else { vp.panBy(dx: d.x, dy: d.y) }
            }
        }
        lastHover = p
        hoverPoint = p
        if design, let p { touch(.hover, p, flags) }
        vp.hoverAt(x: p?.x ?? .nan, y: p?.y ?? .nan)
        canvas.setNeedsRedraw()
    }
    /// The last point sent with hoverAt (nil after NAN, NAN).
    private(set) var hoverPoint: CGPoint?

    /// A finger went down where only the Pencil draws (PencilModel): an open painter, or a sketch tool in the Design tab.
    private var fingerNavigates: Bool { fingerTouch && PencilModel.shared.fingersNavigate && drawing }
    private var drawing: Bool {
        if design { return app.design.sketching && app.design.mode != "select" }
        return !preview && painting
    }
    private var painting: Bool { PaintPanelView.gizmos.union(["Texture displacement"]).contains(actions?.vc?.win.gizmo ?? "") }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        if touch.type == .pencil {
            pencilTouch = touch
            pencilPoint = touch.location(in: canvas)
            PencilModel.shared.used()
        } else if touch.type == .direct, let p = pencilTouch, p.phase != .ended, p.phase != .cancelled {
            return false   // the palm, or a finger beside the drawing Pencil
        }
        fingerTouch = touch.type == .direct
        return true
    }

    /// Mouse buttons: left drag orbits/moves, right or middle drag pans (pan recognizers have no
    /// required-button setting, so the event's button mask decides).
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldReceive event: UIEvent) -> Bool {
        // GLCanvas3D::on_mouse: a finger or button going down first closes the Arrange options window and does nothing
        // else (_deactivate_arrange_menu); the rest of that touch stays out of every recogniser.
        if event.type == .touches, let touches = event.allTouches {
            if let t = touches.first(where: { $0.phase == .began }) { rightTouch = event.buttonMask.contains(.secondary) ? t : nil }
            if touches.contains(where: { closingTouches.contains($0) }) { return false }
            // A right or middle press closes it too, but goes on: its drag pans and the right one's release opens the menu.
            // It never edits the layer heights (the desktop returns before _perform_layer_editing_action).
            if touches.contains(where: { $0.phase == .began }), actions?.canvasDownClosesMenu() == true {
                if event.buttonMask.isDisjoint(with: [.secondary, .button(3)]) {
                    touches.forEach { closingTouches.add($0) }
                    return false
                }
                if g === layersPress { return false }
            }
        }
        let buttons = event.buttonMask
        // Only mice and trackpads report buttons: switch to Mac density (Auto mode).
        if !buttons.isEmpty { DensityModel.shared.pointerUsed() }
        if g === otherButtonDrag {
            let ok = buttons.contains(.secondary) || buttons.contains(.button(3))
            if ok { otherIsMiddle = !buttons.contains(.secondary) }
            return ok
        }
        if g === primaryDrag {
            pointerDrag = !buttons.isEmpty
            // Where the finger or button went down: the drag picks there, as the desktop's mouse-down.
            // The pan is recognised only after some movement, and its .began translation can be zero.
            if let t = event.allTouches?.first(where: { $0.phase == .began }) {
                touchDown = TouchDown(at: t.location(in: canvas), touch: t)
                pendingMenu?.noDrag = true   // an earlier press's menu: this press asks for its own later
            }
            if !buttons.isEmpty { return buttons == .primary }
        }
        return true
    }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
        if g is FingerCounter || other is FingerCounter { return true }
        // Pinch + two-finger pan + trackpad rotate work together, as in Maps.
        let pair: [UIGestureRecognizer.Type] = [UIPinchGestureRecognizer.self, UIRotationGestureRecognizer.self]
        if pair.contains(where: { g.isKind(of: $0) }) || pair.contains(where: { other.isKind(of: $0) }) { return true }
        if g is UIHoverGestureRecognizer || other is UIHoverGestureRecognizer { return true }
        // The single tap and the double tap both fire (the first tap selects, the second switches the panel).
        if let a = g as? UITapGestureRecognizer, let b = other as? UITapGestureRecognizer, a.view === canvas, b.view === canvas,
           a.numberOfTapsRequired != b.numberOfTapsRequired { return true }
        // The one-finger drag alongside the context-menu interaction's own recognisers (UIKit's, not
        // ours): a finger that rests a moment before moving was claimed by the menu's long press,
        // which then failed on the movement, and the drag never began (no move, no camera turn).
        // Now the drag begins on the movement and the menu, not yet shown, gives way.
        if g === primaryDrag, other.view === canvas, (other.delegate as AnyObject?) !== self { return true }
        return false
    }

    // MARK: Context menu (long press, right click)

    /// The desktop opens the menu when the right button comes up, and only if the camera did not move (GLCanvas3D::on_mouse,
    /// RightUp and ignore_right_up). UIKit asks here as the button goes down, and a menu then takes the drag that pans.
    /// So a right press gets none here: RightClick opens it on the release.
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
        guard !rightPressed, let menu = canvasMenu(at: location) else { return nil }
        return UIContextMenuConfiguration(identifier: nil, previewProvider: nil) { _ in menu() }
    }

    /// The Design tab has its own rule (DesignCanvas::on_mouse): a press that moved is no click, and it counts where it went down.
    @objc private func onRightClick(_ g: RightClick) {
        guard g.state == .ended else { return }
        if design { if !g.travelled { openMenu(at: g.pressed) }; return }
        // A drag that moves no camera counts where it went down too (_picking_pass rests while m_mouse.dragging) and clears no
        // selection: on empty space nothing happens, on a plate's bed that plate's menu opens.
        let dragged = g.travelled && (mouse.touchpad || mouse.right == 0)
        let p = dragged ? g.pressed : g.location(in: canvas)
        if dragged, app.hasSelection, actions?.vc?.win.gizmo == nil {
            let pick = tapPick(at: p)
            if JSON.string(pick, "kind") != "busy", pressOf(pick) == nil, pick["bed_plate"] == nil { return }
        }
        openMenu(at: p, shownAt: g.location(in: canvas), keepSelection: dragged)
    }

    /// The menu for a point of the 3D view, nil where there is none: the long press, the right click and the Pencil's squeeze.
    func canvasMenu(at location: CGPoint, keepSelection: Bool = false) -> (() -> UIMenu?)? {
        if design { return multi ? nil : designMenu(at: location) }
        // A painter is open: a resting finger or Pencil paints, so no menu (the desktop paints with the right button too).
        guard !preview, !multi, !painting else { return nil }
        // T63: no menu while the layer heights are edited (GLCanvas3D::on_mouse's RightUp).
        guard !layersOpen else { return nil }
        // Cut: the desktop's right click (a part changes sides; a connector is removed) as a one-item
        // menu, so a finger that rests and then drags the plane or a connector changes nothing.
        // Brim ears: the desktop's right button removes the ear under the pointer; as a one-item menu, so a finger
        // that rests on an ear and then drags it only moves it.
        if actions?.vc?.win.gizmo == "Brim ears" {
            return { [weak self] in
                UIMenu(children: [UIAction(title: "Remove brim ear", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in
                    self?.removeBrimEar(at: location)
                }])
            }
        }
        if actions?.vc?.win.gizmo == "Cut" {
            let editing = app.cutEditing
            return { [weak self] in
                UIMenu(children: [UIAction(title: editing ? "Remove connector" : "Move part to the other side",
                                           image: UIImage(systemName: editing ? "trash" : "arrow.up.arrow.down")) { _ in
                    self?.cutTap(editing ? "cut_connector_tap" : "cut_part_toggle", at: location, delete: editing)
                }])
            }
        }
        MenuTiming.start = CACurrentMediaTime()
        let pick = tapPick(at: location)
        var object = pressOf(pick)
        // UIKit may ask again while the first press's prefetch holds the engine lock, and then the pick
        // finds nothing: keep the object the press found a moment ago at the same spot.
        if object == nil, let earlier = pressedObject(near: location) { object = earlier }
        log("long press at \(Int(location.x)),\(Int(location.y)) on \(JSON.string(pick, "kind")) \(object?.obj ?? -1)")
        // Viewport's busy pick: the core names nothing while its engine is busy with an old scene copy, which says
        // nothing about what is under the finger. As a busy tap: no selection change now; the fetch picks again after
        // each frame and then selects and asks for the menu of what it found.
        if object == nil, JSON.string(pick, "kind") == "busy" {
            busyMenuRetries += 1
            log("long press at \(Int(location.x)),\(Int(location.y)): the core answered busy, picked again after the next frame")
            guard let items = actions?.prefetchCoreMenu(object: nil, keepSelection: keepSelection, resolve: { [weak self] in await self?.settledMenuPick(at: location) }) else { return nil }
            items.point = location
            pendingMenu = items
            return { [weak self] in
                self?.actions?.coreContextMenu(items)
            }
        }
        // With Move / Rotate / Scale open, a press off the object is on (or near) a grabber: no menu, and
        // the selection stays (the menu's prefetch would clear it and take the gizmo away mid-drag).
        if JSON.string(pick, "kind") == "gizmo" {
            pressGizmo = (location, CACurrentMediaTime())   // the drag that follows takes the grabber
            return nil
        }
        if object == nil, actions?.vc?.win.gizmo != nil { return nil }
        pressPick = (location, object, CACurrentMediaTime())
        MenuTiming.mark("picked")
        // Round 5b: the core's menu for this selection (menu.get / menu.run, CoreContextMenu.swift),
        // fetched now, while UIKit runs the press's lift animation.
        let plate = object == nil ? (pick["bed_plate"] as? NSNumber)?.intValue : nil   // a plate's empty bed: its menu
        guard let items = actions?.prefetchCoreMenu(object: object, plate: plate, keepSelection: keepSelection) else { return nil }
        items.point = location
        pendingMenu = items
        return { [weak self] in
            self?.actions?.coreContextMenu(items)
        }
    }

    /// Without this UIKit would lift the whole canvas as the menu's preview.
    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configuration: UIContextMenuConfiguration,
                                highlightPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        anchorPreview(at: interaction.location(in: canvas))
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                configuration: UIContextMenuConfiguration,
                                dismissalPreviewForItemWithIdentifier identifier: any NSCopying) -> UITargetedPreview? {
        anchorPreview(at: menuAnchor?.center ?? .zero)
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                animator: (any UIContextMenuInteractionAnimating)?) {
        MenuTiming.mark("shown")
    }

    func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                animator: (any UIContextMenuInteractionAnimating)?) {
        animator?.addCompletion { [weak self] in self?.menuAnchor?.removeFromSuperview(); self?.menuAnchor = nil }
    }

    private func anchorPreview(at p: CGPoint) -> UITargetedPreview {
        let dot = menuAnchor ?? UIView(frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        dot.center = p
        dot.backgroundColor = .clear
        if dot.superview == nil { canvas.addSubview(dot) }
        menuAnchor = dot
        let params = UIPreviewParameters()
        params.backgroundColor = .clear
        return UITargetedPreview(view: dot, parameters: params)
    }
}

/// A click of the right (secondary) button, recognised as the button comes up however long it was held. A drag of that
/// button (otherButtonDrag) begins first and so ends it.
private final class RightClick: UIGestureRecognizer {
    private(set) var pressed = CGPoint.zero
    private(set) var travelled = false

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard event.buttonMask.contains(.secondary), let t = touches.first else { state = .failed; return }
        pressed = t.location(in: view); travelled = false
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let p = touches.first?.location(in: view) else { return }
        travelled = travelled || max(abs(p.x - pressed.x), abs(p.y - pressed.y)) > 3   // kCadRightClickDriftPx
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { state = .ended }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .cancelled }
}

/// Counts the direct touches on the canvas without taking part in recognition: it never recognises, cancels
/// or delays a touch, and fails once every finger is up so that UIKit resets it.
private final class FingerCounter: UIGestureRecognizer {
    var changed: ((Int, Int) -> Void)?
    private var down = Set<ObjectIdentifier>()

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false; delaysTouchesBegan = false; delaysTouchesEnded = false
    }
    convenience init() { self.init(target: nil, action: nil) }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { update(add: touches) }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { update(remove: touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { update(remove: touches) }
    override func reset() {
        if !down.isEmpty { let n = down.count; down.removeAll(); changed?(n, 0) }
    }

    private func update(add: Set<UITouch> = [], remove: Set<UITouch> = []) {
        let before = down.count
        for t in add { down.insert(ObjectIdentifier(t)) }
        for t in remove { down.remove(ObjectIdentifier(t)) }
        if down.count != before { changed?(before, down.count) }
        if down.isEmpty && state == .possible { state = .failed }
    }
}

private extension OCViewport {
    func panBy(dx: CGFloat, dy: CGFloat) { pan(byDX: dx, dy: dy) }
}

// MARK: Apple Pencil (T11, T75)

extension InputRouter: UIPencilInteractionDelegate {
    /// Double tap on the Pencil: its preferred action (Settings > Apple Pencil).
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveTap tap: UIPencilInteraction.Tap) {
        pencil(UIPencilInteraction.preferredTapAction, at: tap.hoverPose?.location)
    }

    /// Squeeze (Apple Pencil Pro): acts once the squeeze ends, as Apple's guidance for a toggle.
    func pencilInteraction(_ interaction: UIPencilInteraction, didReceiveSqueeze squeeze: UIPencilInteraction.Squeeze) {
        guard squeeze.phase == .ended else { return }
        pencil(UIPencilInteraction.preferredSqueezeAction, at: squeeze.hoverPose?.location)
    }

    /// While a painter is open both act on its brush (PaintModel.pencil). Elsewhere "switch" goes back to the tool used
    /// before (none counts as one; a sketch switches between Select and its last tool) and a palette is the menu of what
    /// is under the Pencil's tip.
    func pencil(_ action: UIPencilPreferredAction, at p: CGPoint?) {
        PencilModel.shared.used()
        guard let vc = actions?.vc, vc.presentedViewController == nil, action != .ignore, action != .runSystemShortcut else { return }
        if !design, painting { PaintModel.shared.pencil(app, action: action); return }
        switch action {
        case .switchEraser, .switchPrevious:
            if design { app.design.switchTool() } else if !preview { vc.switchGizmo() }
        default:
            openMenu(at: p ?? hoverPoint ?? pencilPoint ?? CGPoint(x: canvas.bounds.midX, y: canvas.bounds.midY))
        }
        canvas.setNeedsRedraw()
    }

    /// A long press's menu without the press (the Pencil's squeeze, a right click) for what is at `p`: a button opens it there,
    /// or at `shownAt` (the desktop shows a moved right press's menu where the button went up).
    private func openMenu(at p: CGPoint, shownAt: CGPoint? = nil, keepSelection: Bool = false) {
        defer { pressGizmo = nil; pressPick = nil }   // no drag follows
        guard canvas.bounds.contains(p), let menu = canvasMenu(at: p, keepSelection: keepSelection)?() else { return }
        let at = shownAt.flatMap { canvas.bounds.contains($0) ? $0 : nil } ?? p
        pendingMenu?.noDrag = true
        pendingMenu?.point = at   // Add text goes where the menu is (set_popup_menu_position)
        menuButton?.removeFromSuperview()
        let b = CanvasMenuButton(frame: CGRect(x: at.x - 1, y: at.y - 1, width: 2, height: 2))
        b.menu = menu
        b.showsMenuAsPrimaryAction = true
        canvas.addSubview(b)
        menuButton = b
        b.performPrimaryAction()
    }
}

/// Leaves the canvas with its menu.
final class CanvasMenuButton: UIButton {
    private(set) var shown = false
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        shown = true
    }
    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction, willEndFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        guard let animator else { removeFromSuperview(); return }
        animator.addCompletion { [weak self] in self?.removeFromSuperview() }
    }
}

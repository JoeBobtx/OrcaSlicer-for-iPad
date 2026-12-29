import UIKit
import Darwin

/// Synthetic fingers for the scripted flow (KIF's technique: private UIKit and IOKit calls, test harness only).
/// Each event carries real UITouch objects with an IOHIDEvent and goes through UIApplication.sendEvent, so the
/// canvas's own gesture recognisers (tap, double tap, drag, two-finger pan, pinch) see real fingers, which the
/// Simulator tool can't make (no double tap, no second finger). Points are in the given view's coordinates.
@MainActor
final class SyntheticTouch {
    private let view: UIView
    private var slots: [Int: UITouch] = [:]
    /// The view hit testing found under each finger as it landed: UIKit can clear the touch's own `view` while the press is delivered.
    private var landed: [Int: UIView] = [:]
    private(set) var problem = ""

    /// The touches come from an Apple Pencil (UITouch.type).
    var pencil = false
    /// The mouse buttons held down (empty = none): the touches then come from a pointer, as a mouse's do.
    var buttons: UIEvent.ButtonMask = []
    init(_ view: UIView) { self.view = view }

    /// IOKit's digitizer event constructors, looked up once (private API; nil when not found).
    private struct HID {
        typealias Hand = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, UInt32, UInt32, UInt32,
                                         Double, Double, Double, Double, Double, UInt8, UInt8, UInt32) -> UnsafeMutableRawPointer?
        typealias Finger = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, UInt32, Double, Double, Double, Double, Double,
                                           Double, Double, Double, Double, Double, UInt8, UInt8, UInt32) -> UnsafeMutableRawPointer?
        typealias SetInt = @convention(c) (UnsafeMutableRawPointer, UInt32, Int) -> Void
        typealias Append = @convention(c) (UnsafeMutableRawPointer, UnsafeMutableRawPointer, UInt32) -> Void
        let hand: Hand, finger: Finger, setInt: SetInt, append: Append

        static let shared: HID? = {
            let h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW)
            func sym<T>(_ name: String, _: T.Type) -> T? { dlsym(h, name).map { unsafeBitCast($0, to: T.self) } }
            guard let a = sym("IOHIDEventCreateDigitizerEvent", Hand.self),
                  let b = sym("IOHIDEventCreateDigitizerFingerEventWithQuality", Finger.self),
                  let c = sym("IOHIDEventSetIntegerValue", SetInt.self),
                  let d = sym("IOHIDEventAppendEvent", Append.self) else { return nil }
            return HID(hand: a, finger: b, setInt: c, append: d)
        }()

        static let displayIntegrated: UInt32 = (11 << 16) | 25   // kIOHIDEventFieldDigitizerIsDisplayIntegrated

        /// A hand event with one finger per touch (index and identity by slot), as the digitizer sends.
        func event(_ touches: [(slot: Int, touch: UITouch)]) -> UnsafeMutableRawPointer? {
            let now = mach_absolute_time()
            guard let hand = hand(kCFAllocatorDefault, now, 3, 0, 0, 1 << 1, 0, 0, 0, 0, 0, 0, 0, 1, 0) else { return nil }
            setInt(hand, Self.displayIntegrated, 1)
            for (slot, t) in touches {
                let mask: UInt32 = t.phase == .moved ? 1 << 2 : (t.phase == .stationary ? 0 : (1 << 0) | (1 << 1))
                let on: UInt8 = (t.phase == .ended || t.phase == .cancelled) ? 0 : 1
                let p = t.location(in: t.window)
                if let f = finger(kCFAllocatorDefault, now, UInt32(slot + 1), UInt32(slot + 2), mask, Double(p.x), Double(p.y),
                                  0, 0, 0, 5, 5, 0, 0, 0, on, on, 0) {
                    setInt(f, Self.displayIntegrated, 1)
                    append(hand, f, 0)
                    Unmanaged<AnyObject>.fromOpaque(f).release()
                }
            }
            return hand
        }
    }

    // MARK: Private setters through the runtime

    private func send(_ o: NSObject, _ name: String, _ arg: AnyObject?) {
        let s = NSSelectorFromString(name)
        guard o.responds(to: s) else { problem += " no \(name);"; return }
        _ = o.perform(s, with: arg)
    }
    private func send(_ o: NSObject, _ name: String, int v: Int) {
        let s = NSSelectorFromString(name)
        guard o.responds(to: s) else { problem += " no \(name);"; return }
        typealias F = @convention(c) (NSObject, Selector, Int) -> Void
        unsafeBitCast(o.method(for: s), to: F.self)(o, s, v)
    }
    private func send(_ o: NSObject, _ name: String, bool v: Bool) {
        let s = NSSelectorFromString(name)
        guard o.responds(to: s) else { problem += " no \(name);"; return }
        typealias F = @convention(c) (NSObject, Selector, Bool) -> Void
        unsafeBitCast(o.method(for: s), to: F.self)(o, s, v)
    }
    private func send(_ o: NSObject, _ name: String, double v: Double) {
        let s = NSSelectorFromString(name)
        guard o.responds(to: s) else { problem += " no \(name);"; return }
        typealias F = @convention(c) (NSObject, Selector, Double) -> Void
        unsafeBitCast(o.method(for: s), to: F.self)(o, s, v)
    }
    private func send(_ o: NSObject, _ name: String, pointer v: UnsafeMutableRawPointer) {
        let s = NSSelectorFromString(name)
        guard o.responds(to: s) else { problem += " no \(name);"; return }
        typealias F = @convention(c) (NSObject, Selector, UnsafeMutableRawPointer) -> Void
        unsafeBitCast(o.method(for: s), to: F.self)(o, s, v)
    }
    private func setLocation(_ t: UITouch, _ p: CGPoint, reset: Bool) {
        let s = NSSelectorFromString("_setLocationInWindow:resetPrevious:")
        guard t.responds(to: s) else { problem += " no _setLocationInWindow;"; return }
        typealias F = @convention(c) (NSObject, Selector, CGPoint, Bool) -> Void
        unsafeBitCast(t.method(for: s), to: F.self)(t, s, p, reset)
    }
    private func setPhase(_ t: UITouch, _ phase: UITouch.Phase) {
        send(t, "setTimestamp:", double: ProcessInfo.processInfo.systemUptime)
        send(t, "setPhase:", int: phase.rawValue)
    }

    /// The buttons of the event being sent: UIKit reads them from the HID event, which has none here.
    private static var sentButtons: Int?
    /// UIEvent.buttonMask (and UIKit's own reading of it) answers `sentButtons` while a pointer's event is built and sent.
    private static let buttonOverride: Void = {
        for name in ["buttonMask", "_buttonMask"] {
            let s = NSSelectorFromString(name)
            guard let touches = UIApplication.shared.perform(NSSelectorFromString("_touchesEvent"))?.takeUnretainedValue() as? UIEvent,
                  let m = class_getInstanceMethod(object_getClass(touches), s) else { continue }
            typealias F = @convention(c) (NSObject, Selector) -> Int
            let real = unsafeBitCast(method_getImplementation(m), to: F.self)
            let fake: @convention(block) (NSObject) -> Int = { e in MainActor.assumeIsolated { sentButtons } ?? real(e, s) }
            method_setImplementation(m, imp_implementationWithBlock(fake))
        }
    }()

    /// One event with every finger still down: the changed ones in their new phase, the rest stationary.
    private func dispatch() {
        guard view.window != nil, let hid = HID.shared else { problem += " no window or IOKit;"; return }
        let all = slots.sorted { $0.key < $1.key }.map { (slot: $0.key, touch: $0.value) }
        guard let hidEvent = hid.event(all) else { problem += " no HID event;"; return }
        defer { Unmanaged<AnyObject>.fromOpaque(hidEvent).release() }
        for (_, t) in all { send(t, "_setHidEvent:", pointer: hidEvent) }
        let app = UIApplication.shared
        guard let event = app.perform(NSSelectorFromString("_touchesEvent"))?.takeUnretainedValue() as? UIEvent else {
            problem += " no _touchesEvent;"; return
        }
        // Before the touches join the event: UIKit asks the recognisers' delegates (shouldReceive event) as they do.
        if !buttons.isEmpty { _ = Self.buttonOverride; Self.sentButtons = buttons.rawValue }
        defer { Self.sentButtons = nil }
        send(event, "_clearTouches", nil)
        send(event, "_setTimestamp:", double: ProcessInfo.processInfo.systemUptime)
        send(event, "_setHIDEvent:", pointer: hidEvent)
        let add = NSSelectorFromString("_addTouch:forDelayedDelivery:")
        typealias Add = @convention(c) (NSObject, Selector, UITouch, Bool) -> Void
        if event.responds(to: add) {
            let f = unsafeBitCast(event.method(for: add), to: Add.self)
            for (_, t) in all { f(event, add, t, false) }
        } else { problem += " no _addTouch;" }
        app.sendEvent(event)
    }

    // MARK: Fingers

    /// A finger lands at `p` (view coordinates) in `slot`; the others stay where they are.
    func down(_ slot: Int, at p: CGPoint, tapCount: Int = 1) {
        guard let window = view.window else { problem += " no window;"; return }
        let wp = view.convert(p, to: window)
        let t = UITouch()
        let target = window.hitTest(wp, with: nil) ?? view
        send(t, "setWindow:", window)
        send(t, "setView:", target)
        send(t, "setTapCount:", int: tapCount)
        if pencil { send(t, "_setType:", int: UITouch.TouchType.pencil.rawValue) }
        if !buttons.isEmpty { send(t, "_setType:", int: UITouch.TouchType.indirectPointer.rawValue) }
        setLocation(t, wp, reset: true)
        send(t, "_setIsFirstTouchForView:", bool: true)
        if t.responds(to: NSSelectorFromString("setGestureView:")) { send(t, "setGestureView:", target) }
        if t.responds(to: NSSelectorFromString("_setPathIndex:")) { send(t, "_setPathIndex:", int: slot + 1) }
        if t.responds(to: NSSelectorFromString("_setPathIdentity:")) { send(t, "_setPathIdentity:", int: slot + 2) }
        for (_, o) in slots { setPhase(o, .stationary) }
        setPhase(t, .began)
        slots[slot] = t; landed[slot] = target
        dispatch()
    }

    /// Fingers move to new points (view coordinates); the others stay.
    func move(_ to: [Int: CGPoint]) {
        guard let window = view.window else { return }
        for (s, t) in slots {
            if let p = to[s] { setLocation(t, view.convert(p, to: window), reset: false); setPhase(t, .moved) } else { setPhase(t, .stationary) }
        }
        dispatch()
    }

    /// A finger lifts; the others stay.
    func up(_ slot: Int) {
        guard let t = slots[slot] else { return }
        for (s, o) in slots where s != slot { setPhase(o, .stationary) }
        setPhase(t, .ended)
        dispatch()
        slots[slot] = nil; landed[slot] = nil
    }

    /// The view the first finger landed on (hit testing), to tell an overlay that took the touch.
    func hitView(_ slot: Int) -> UIView? { landed[slot] }

    // MARK: Gestures, with the run loop turning between events

    static func pause(_ ms: Int) async { try? await Task.sleep(for: .milliseconds(ms)) }

    /// A tap (or double tap: `count` 2) at `p`.
    func tap(at p: CGPoint, count: Int = 1) async {
        for i in 1...count {
            down(0, at: p, tapCount: i); await Self.pause(40)
            up(0); await Self.pause(i < count ? 90 : 60)
        }
    }

    /// A one-finger drag from `a` to `b` in `steps` moves, finger `slot`, left down at the end.
    func drag(_ slot: Int, from a: CGPoint, to b: CGPoint, steps: Int = 10, lift: Bool = true) async {
        down(slot, at: a); await Self.pause(30)
        for i in 1...steps {
            let f = CGFloat(i) / CGFloat(steps)
            move([slot: CGPoint(x: a.x + (b.x - a.x) * f, y: a.y + (b.y - a.y) * f)]); await Self.pause(20)
        }
        if lift { up(slot); await Self.pause(60) }
    }
}

import UIKit
import Darwin

/// A hardware keyboard's keys for the scripted flow (Hammer's technique: private IOKit and UIKit calls, test harness only):
/// real HID key events queued on the app, so key commands, SwiftUI's keyboard shortcuts, `onKeyPress` and text fields all
/// see them as they see a keyboard. The Simulator offers no other way to press Esc or an arrow from inside the app.
@MainActor
enum SyntheticKey {
    /// HID usages on the keyboard page.
    enum Key: UInt32 { case a = 0x04, enter = 0x28, esc = 0x29, tab = 0x2B, right = 0x4F, left = 0x50, down = 0x51, up = 0x52
        case shift = 0xE1, command = 0xE3 }

    private typealias Create = @convention(c) (CFAllocator?, UInt64, UInt32, UInt32, Bool, UInt32) -> UnsafeMutableRawPointer?
    private typealias SetWindow = @convention(c) (UnsafeMutableRawPointer, UInt32, Bool, Bool, CFString?, Double, Float) -> Void
    private static let create: Create? = sym("/System/Library/Frameworks/IOKit.framework/IOKit", "IOHIDEventCreateKeyboardEvent")
    private static let setWindow: SetWindow? =
        sym("/System/Library/PrivateFrameworks/BackBoardServices.framework/BackBoardServices", "BKSHIDEventSetDigitizerInfo")
    private static func sym<T>(_ lib: String, _ name: String) -> T? { dlsym(dlopen(lib, RTLD_NOW), name).map { unsafeBitCast($0, to: T.self) } }

    /// One press of a key in the window, held keys around it. "" when it was sent, else what is missing.
    @discardableResult
    static func press(_ key: Key, with held: [Key] = [], in window: UIWindow?) async -> String {
        guard let window else { return "no window" }
        for k in held { if let e = send(k, true, window) { return e } }
        if let e = send(key, true, window) { return e }
        try? await Task.sleep(for: .milliseconds(40))
        _ = send(key, false, window)
        for k in held.reversed() { _ = send(k, false, window) }
        try? await Task.sleep(for: .milliseconds(60))
        return ""
    }

    private static func send(_ key: Key, _ down: Bool, _ window: UIWindow) -> String? {
        let queue = NSSelectorFromString("_enqueueHIDEvent:"), id = NSSelectorFromString("_contextId")
        guard let create, let setWindow else { return "no HID functions" }
        guard UIApplication.shared.responds(to: queue), window.responds(to: id) else { return "no HID queue" }
        typealias ID = @convention(c) (NSObject, Selector) -> UInt32
        guard let e = create(kCFAllocatorDefault, mach_absolute_time(), 7, key.rawValue, down, 0) else { return "no key event" }
        setWindow(e, unsafeBitCast(window.method(for: id), to: ID.self)(window, id), false, false, nil, 0, 0)
        typealias Queue = @convention(c) (NSObject, Selector, UnsafeMutableRawPointer) -> Void
        unsafeBitCast(UIApplication.shared.method(for: queue), to: Queue.self)(UIApplication.shared, queue, e)
        Unmanaged<AnyObject>.fromOpaque(e).release()
        return nil
    }
}

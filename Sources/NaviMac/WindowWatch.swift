import AppKit
import ApplicationServices

/// Watches the window an answer is about: moved, resized, closed or minimised, the
/// engine hears of it (`windowChanged`) and puts away marks that no longer sit on it.
/// One window at a time, the front app's focused window when a question is asked or a
/// lesson looks again.
final class WindowWatch {
    static let shared = WindowWatch()
    var onChange: ((Tutor.Engine.WindowChange) -> Void)?

    private var observer: AXObserver?
    private var window: AXUIElement?
    private var pid: pid_t = 0

    static let notifications: [(String, Tutor.Engine.WindowChange)] = [
        (kAXMovedNotification, .moved), (kAXResizedNotification, .resized),
        (kAXUIElementDestroyedNotification, .closed), (kAXWindowMiniaturizedNotification, .minimised),
    ]

    /// Follows `pid`'s focused window from now on. Call on the main thread.
    func follow(pid: pid_t) {
        guard AX.trusted, pid != getpid() else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let focused: AXUIElement = AX.attr(app, kAXFocusedWindowAttribute) else { stop(); return }
        if let window, pid == self.pid, CFEqual(window, focused) { return }   // already on it
        stop()
        var made: AXObserver?
        let callback: AXObserverCallback = { _, _, name, _ in
            let change = WindowWatch.notifications.first { $0.0 == name as String }?.1
            DispatchQueue.main.async { if let change { WindowWatch.shared.onChange?(change) } }
        }
        guard AXObserverCreate(pid, callback, &made) == .success, let made else { return }
        for (name, _) in Self.notifications { AXObserverAddNotification(made, focused, name as CFString, nil) }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(made), .defaultMode)
        observer = made
        window = focused
        self.pid = pid
    }

    func stop() {
        if let observer, let window {
            for (name, _) in Self.notifications { AXObserverRemoveNotification(observer, window, name as CFString) }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
        }
        observer = nil
        window = nil
        pid = 0
    }
}

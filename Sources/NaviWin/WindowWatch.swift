import Foundation
import WinSDK
import NaviCore

/// Watches the window an answer is about, the Windows twin of the Mac's WindowWatch:
/// moved, resized, closed or minimised, the engine hears of it (`windowChanged`) and puts
/// away marks that no longer sit on it. One window at a time, the front app's window when
/// a question is asked or a lesson looks again. WinEvents, out of context, on the main thread.
final class WindowWatch {
    static let shared = WindowWatch()
    var onChange: ((Tutor.Engine.WindowChange) -> Void)?

    private var hooks: [HWINEVENTHOOK] = []
    private var window: HWND?
    private var rect = RECT()

    /// Follows `pid`'s front window from now on. Main thread.
    func follow(pid: Int32) {
        guard DWORD(pid) != GetCurrentProcessId(), let w = Self.frontWindow(of: pid) else { return stop() }
        if w == window { return }   // already on it
        stop()
        window = w
        GetWindowRect(w, &rect)
        let events: [Int32] = [EVENT_OBJECT_LOCATIONCHANGE, EVENT_OBJECT_DESTROY, EVENT_SYSTEM_MINIMIZESTART]
        for e in events {
            if let h = SetWinEventHook(DWORD(e), DWORD(e), nil, { _, event, hwnd, object, child, _, _ in
                WindowWatch.shared.event(event, hwnd, object, child)
            }, DWORD(pid), 0, DWORD(WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS)) {
                hooks.append(h)
            }
        }
    }

    func stop() {
        for h in hooks { UnhookWinEvent(h) }
        hooks = []
        window = nil
    }

    /// The foreground window when it's `pid`'s, else that process's main window.
    static func frontWindow(of pid: Int32) -> HWND? {
        if let f = GetForegroundWindow() {
            var owner: DWORD = 0
            GetWindowThreadProcessId(f, &owner)
            if Int32(owner) == pid { return GetAncestor(f, UINT(GA_ROOT)) ?? f }
        }
        return WinUIReader.mainWindow(of: pid)
    }

    private func event(_ event: DWORD, _ hwnd: HWND?, _ object: LONG, _ child: LONG) {
        guard let hwnd, hwnd == window, object == OBJID_WINDOW, child == CHILDID_SELF else { return }
        switch Int32(event) {
        case EVENT_OBJECT_DESTROY:
            stop()
            onChange?(.closed)
        case EVENT_SYSTEM_MINIMIZESTART:
            onChange?(.minimised)
        case EVENT_OBJECT_LOCATIONCHANGE:
            var now = RECT()
            guard GetWindowRect(hwnd, &now) else { return }
            let moved = now.left != rect.left || now.top != rect.top
            let resized = now.right - now.left != rect.right - rect.left || now.bottom - now.top != rect.bottom - rect.top
            rect = now
            if IsIconic(hwnd) { return }   // minimising reports itself
            if resized { onChange?(.resized) } else if moved { onChange?(.moved) }
        default:
            break
        }
    }
}

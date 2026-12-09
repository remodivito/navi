import Foundation
import WinSDK

/// The thread Navi's low-level keyboard and mouse hooks live on.
///
/// Windows calls a low-level hook on the thread that installed it, and waits for
/// it: a hook that doesn't answer in time (about a second, `LowLevelHooksTimeout`)
/// is skipped, and since Windows 7 it's silently removed, so Navi would stop seeing
/// keys and clicks until it restarted. On the main thread, anything that keeps it
/// busy for a moment risks that. Here the hooks have a thread that does nothing but
/// pump messages: each hook decides only what it must on the spot (whether to keep a
/// key from the app underneath) and hands the rest to the main thread.
final class HookThread {
    static let shared = HookThread()

    private var threadID: DWORD = 0
    private let lock = NSLock()
    private var work: [() -> Void] = []
    private static let run = UINT(WM_APP + 7)

    private init() {
        let started = DispatchSemaphore(value: 0)
        let thread = Thread { [unowned self] in
            self.threadID = GetCurrentThreadId()
            // Above normal, so a busy PC still answers its hooks in time.
            _ = SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_HIGHEST)
            var msg = MSG()
            // Make the thread's message queue before anyone posts to it.
            _ = PeekMessageW(&msg, nil, 0, 0, UINT(PM_NOREMOVE))
            started.signal()
            while GetMessageW(&msg, nil, 0, 0) {
                if msg.message == Self.run { self.drain(); continue }
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }
        }
        thread.name = "Navi hooks"
        thread.start()
        started.wait()
    }

    var isCurrent: Bool { GetCurrentThreadId() == threadID }

    private func drain() {
        lock.lock()
        let jobs = work
        work = []
        lock.unlock()
        jobs.forEach { $0() }
    }

    /// Runs `body` on the hook thread and waits for it (installing and removing hooks).
    @discardableResult
    func sync<T>(_ body: @escaping () -> T) -> T {
        if isCurrent { return body() }
        var result: T?
        let done = DispatchSemaphore(value: 0)
        lock.lock()
        work.append { result = body(); done.signal() }
        lock.unlock()
        PostThreadMessageW(threadID, Self.run, 0, 0)
        done.wait()
        return result!
    }

    /// Installs a low-level hook (`WH_KEYBOARD_LL` or `WH_MOUSE_LL`) on the hook thread.
    func install(_ kind: Int32, _ proc: HOOKPROC) -> HHOOK? {
        sync { SetWindowsHookExW(kind, proc, GetModuleHandleW(nil), 0) }
    }

    func remove(_ hook: HHOOK?) {
        guard let hook else { return }
        sync { _ = UnhookWindowsHookEx(hook) }
    }
}

/// A value shared between the main thread and the hook thread.
final class Shared<T> {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    var get: T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ v: T) { lock.lock(); value = v; lock.unlock() }
    func change(_ body: (inout T) -> Void) { lock.lock(); body(&value); lock.unlock() }
}

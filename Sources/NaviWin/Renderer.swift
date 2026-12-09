import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Draws Navi's marks and light on every monitor, on its own thread.
///
/// - The **windows** (one transparent, click-through, topmost, capture-excluded
///   window per monitor) belong to the main thread, which handles their messages.
/// - The **render thread** owns the graphics devices and the swap chains, and
///   paces itself to the compositor's clock, so marks and the light move
///   smoothly even while the main thread is busy.
/// - The **scene** is shared under a lock: the main thread changes it through
///   the shell protocols, and the render thread draws it each frame.
final class Renderer {
    static let shared = Renderer()
    init() {}

    let scene = Scene()
    private let lock = NSLock()
    private var thread: Thread?
    private var running = false

    /// The overlay windows, per display, as the main thread last built them.
    private var windows: [(display: Display, hwnd: HWND)] = []
    private var generation = 0
    /// What the render thread has made surfaces for.
    private var surfaces: [ScreenID: (surface: OpaquePointer, display: Display, drew: Bool)] = [:]
    private var builtGeneration = -1

    /// Ordinary windows drawn in Navi's ink (setup, history), and their surfaces.
    private var appWindows: [InkWindow] = []
    private var windowSurfaces: [ObjectIdentifier: (surface: OpaquePointer, w: Int32, h: Int32)] = [:]

    func addWindow(_ w: InkWindow) {
        lock.lock()
        appWindows.append(w)
        lock.unlock()
    }

    func removeWindow(_ w: InkWindow) {
        lock.lock()
        appWindows.removeAll { $0 === w }
        lock.unlock()
        // Wait for the render thread to let go of its surface before the window goes.
        let id = ObjectIdentifier(w)
        for _ in 0..<200 {
            lock.lock()
            let held = windowSurfaces[id] != nil
            lock.unlock()
            if !held || !running { break }
            Thread.sleep(forTimeInterval: 0.005)
        }
    }

    /// Frame timing, for checks and the demo.
    private(set) var stats = FrameStats(refresh: 0)
    var keepStats = false
    private(set) var startError: Int32 = 0
    private let ready = DispatchSemaphore(value: 0)

    private static let className: [WCHAR] = Array("NaviOverlay".utf16) + [0]
    private static var registered = false
    /// Set by the window procedure when displays or their scale change.
    fileprivate static var displaysChanged = false

    /// Builds the windows and starts the render thread. Main thread; false if graphics failed.
    @discardableResult
    func start() -> Bool {
        guard !running else { return true }
        _ = SetProcessDpiAwarenessContext(perMonitorAwareV2)
        registerClass()
        rebuildWindows()
        running = true
        let t = Thread { [unowned self] in self.loop() }
        t.name = "navi.render"
        t.qualityOfService = .userInteractive
        thread = t
        t.start()
        ready.wait()
        return startError == 0
    }

    func stop() {
        lock.lock()
        running = false
        lock.unlock()
        while thread?.isFinished == false { Thread.sleep(forTimeInterval: 0.005) }
        thread = nil
        windows.forEach { DestroyWindow($0.hwnd) }
        windows = []
    }

    /// Whether Navi shows in screenshots and screen shares (off by default).
    func setCapturable(_ on: Bool) {
        capturable = on
        if running { rebuildWindows() }
    }

    /// Displays that went away, moved or resized (a resolution change, a display unplugged or
    /// rearranged); marks are kept as they were, in global points (decision 14).
    var onDisplaysChanged: ((Set<ScreenID>) -> Void)?

    /// The overlay's windows now (checks).
    var windowHandles: [HWND] {
        lock.lock()
        defer { lock.unlock() }
        return windows.map(\.hwnd)
    }

    /// Which displays changed between two layouts: gone, or not where they were.
    static func changed(from old: [Display], to new: [Display]) -> Set<ScreenID> {
        var changed = Set<ScreenID>()
        for d in old {
            guard let now = new.first(where: { $0.id == d.id }) else { changed.insert(d.id); continue }
            let a = d.pixels, b = now.pixels
            if a.left != b.left || a.top != b.top || a.right != b.right || a.bottom != b.bottom || d.scale != now.scale { changed.insert(d.id) }
        }
        return changed
    }

    /// Call from the main thread's message loop: rebuilds the windows if displays changed.
    func checkDisplays() {
        if Self.displaysChanged {
            Self.displaysChanged = false
            rebuildWindows()
        }
    }

    var displays: [Display] {
        if let fixed = testDisplays { return fixed }
        lock.lock()
        defer { lock.unlock() }
        return windows.map(\.display)
    }

    /// Checks: displays to use without opening windows.
    var testDisplays: [Display]? {
        didSet { scene.displays = testDisplays ?? [] }
    }
    /// Demos: leave the windows in screenshots, to look at them.
    var capturable = false

    private func registerClass() {
        guard !Self.registered else { return }
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.hInstance = GetModuleHandleW(nil)
        wc.lpfnWndProc = { hwnd, msg, wParam, lParam in
            switch msg {
            case UINT(WM_DISPLAYCHANGE), UINT(WM_DPICHANGED):
                // Rebuilt from the main thread once the change has settled (the app has no other loop that checks).
                if !Renderer.displaysChanged {
                    Renderer.displaysChanged = true
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { Renderer.shared.checkDisplays() }
                }
                return 0
            case UINT(WM_NCHITTEST):
                return LRESULT(HTTRANSPARENT)
            default:
                return DefWindowProcW(hwnd, msg, wParam, lParam)
            }
        }
        Self.className.withUnsafeBufferPointer { name in
            wc.lpszClassName = name.baseAddress
            _ = RegisterClassExW(&wc)
        }
        Self.registered = true
    }

    private func rebuildWindows() {
        let old = windows
        let before = old.map(\.display)
        var made: [(Display, HWND)] = []
        for d in Displays.current() {
            let r = d.pixels
            let ex = wsExTopmost | wsExTransparent | wsExToolWindow | wsExLayered | wsExNoActivate | wsExNoRedirectionBitmap
            guard let hwnd = CreateWindowExW(ex, Self.className, Self.className, wsPopup, r.left, r.top,
                                             r.right - r.left, r.bottom - r.top, nil, nil, GetModuleHandleW(nil), nil) else { continue }
            SetLayeredWindowAttributes(hwnd, 0, 255, DWORD(LWA_ALPHA))
            if !capturable { _ = SetWindowDisplayAffinity(hwnd, wdaExcludeFromCapture) }
            ShowWindow(hwnd, SW_SHOWNOACTIVATE)
            made.append((d, hwnd))
        }
        lock.lock()
        windows = made
        generation += 1
        lock.unlock()
        scene.displays = made.map(\.0)
        if !before.isEmpty {
            let changed = Self.changed(from: before, to: made.map(\.0))
            if !changed.isEmpty { trace("Displays changed: \(changed.count) of \(before.count).") ; onDisplaysChanged?(changed) }
        }
        // The render thread drops its surfaces for the old windows on its next frame; then they go.
        if !old.isEmpty {
            let g = generation
            while running && builtGeneration < g { Thread.sleep(forTimeInterval: 0.002) }
            old.forEach { DestroyWindow($0.hwnd) }
        }
    }

    // MARK: The render thread

    private func loop() {
        startError = nw_init()
        if startError == 0 { Fonts.load() }
        ready.signal()
        guard startError == 0 else { return }
        stats = FrameStats(refresh: nw_refresh_period())
        var last = nw_now()
        while true {
            lock.lock()
            let keepGoing = running
            let current = windows, g = generation
            lock.unlock()
            guard keepGoing else { break }
            if g != builtGeneration { rebuildSurfaces(current, generation: g) }

            let now = nw_now()
            let started = now
            scene.lock.lock()
            scene.advance(to: now)
            for (id, entry) in surfaces {
                let shows = scene.shows(on: entry.display, at: now)
                guard shows || entry.drew else { continue }
                nw_begin(entry.surface)
                if shows { scene.draw(on: entry.display, surface: entry.surface, at: now) }
                _ = nw_end(entry.surface)
                surfaces[id]?.drew = shows
            }
            drawWindows()
            scene.lock.unlock()
            if keepStats {
                stats.intervals.append(now - last)
                stats.work.append(nw_now() - started)
            }
            last = now
            _ = nw_wait_frame()
        }
        surfaces.values.forEach { nw_surface_destroy($0.surface) }
        surfaces = [:]
    }

    /// The setup and history windows: a surface each, redrawn only when they change.
    private func drawWindows() {
        lock.lock()
        let list = appWindows
        let live = Set(list.map(ObjectIdentifier.init))
        for (id, s) in windowSurfaces where !live.contains(id) {
            nw_surface_destroy(s.surface)
            windowSurfaces.removeValue(forKey: id)
        }
        lock.unlock()
        for w in list {
            guard let hwnd = w.hwnd else { continue }
            let id = ObjectIdentifier(w)
            let size = w.pixelSize
            if windowSurfaces[id] == nil, let s = nw_surface_create(UnsafeMutableRawPointer(hwnd), size.w, size.h) {
                lock.lock()
                windowSurfaces[id] = (s, size.w, size.h)
                lock.unlock()
                w.dirty = true
            }
            guard var entry = windowSurfaces[id] else { continue }
            if entry.w != size.w || entry.h != size.h {
                _ = nw_surface_resize(entry.surface, size.w, size.h)
                entry.w = size.w
                entry.h = size.h
                lock.lock()
                windowSurfaces[id] = entry
                lock.unlock()
                w.dirty = true
            }
            guard w.dirty else { continue }
            w.dirty = false
            let d = Displays.layout([Display(id: 0, monitor: nil, pixels: RECT(left: 0, top: 0, right: size.w, bottom: size.h), scale: w.scale)])[0]
            nw_begin(entry.surface)
            w.page.draw(with: Pen(display: d, surface: entry.surface))
            _ = nw_end(entry.surface)
        }
    }

    private func rebuildSurfaces(_ list: [(display: Display, hwnd: HWND)], generation g: Int) {
        surfaces.values.forEach { nw_surface_destroy($0.surface) }
        surfaces = [:]
        for (d, hwnd) in list {
            let r = d.pixels
            if let s = nw_surface_create(UnsafeMutableRawPointer(hwnd), r.right - r.left, r.bottom - r.top) {
                surfaces[d.id] = (s, d, true)
            }
        }
        builtGeneration = g
    }

    func resetStats() {
        scene.lock.lock()
        stats.reset()
        scene.lock.unlock()
    }
}

/// Navi's bundled fonts, loaded privately into DirectWrite.
enum Fonts {
    static let interface: [WCHAR] = Array("Figtree".utf16) + [0]
    static let hand: [WCHAR] = Array("Patrick Hand".utf16) + [0]
    private(set) static var loaded = false

    /// Resources/Fonts beside the executable's bundle copy, or in the source tree.
    static var folder: URL? {
        let candidates = [
            URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("Fonts"),
            URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .deletingLastPathComponent().appendingPathComponent("Resources/Fonts"),
        ]
        return candidates.first { FileManager.default.fileExists(atPath: $0.path) }
    }

    static func load() {
        guard let folder, let files = try? FileManager.default.contentsOfDirectory(atPath: folder.path) else {
            trace("Fonts: Resources/Fonts not found; using system fonts")
            return
        }
        let paths = files.filter { $0.lowercased().hasSuffix(".ttf") || $0.lowercased().hasSuffix(".otf") }
            .map { Array(folder.appendingPathComponent($0).withUnsafeFileSystemRepresentation { String(cString: $0!) }.utf16) + [0] }
        var pointers = paths.map { p -> UnsafePointer<UInt16>? in
            let buffer = UnsafeMutablePointer<UInt16>.allocate(capacity: p.count)
            buffer.initialize(from: p, count: p.count)
            return UnsafePointer(buffer)
        }
        defer { pointers.forEach { UnsafeMutablePointer(mutating: $0)?.deallocate() } }
        loaded = pointers.withUnsafeMutableBufferPointer { nw_fonts_load($0.baseAddress, Int32($0.count)) } == 0
    }
}

import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Ordinary windows in Navi's ink: the setup screen and the history. They take
/// focus and have a title bar, unlike the overlay, but draw the same way: on the
/// render thread, each window its own small "display" in points (y up, origin at
/// its bottom-left). A page is laid out on the main thread as regions of simple
/// elements (text, fills, dots, buttons); a region can scroll.
final class InkPage {
    struct Region {
        var rect: CGRect                    // window points, y up
        var scroll = 0.0                    // points scrolled down
        var contentHeight = 0.0
        var elements: [Element] = []
    }
    /// Elements are placed top-down from their region's top-left (x right, y down).
    enum Element {
        case text(String, x: Double, y: Double, size: Double, weight: Int32, colour: Colour, alpha: Double, wrap: Double)
        case fill(CGRect, radius: Double, colour: Colour, alpha: Double)
        case dot(x: Double, y: Double, radius: Double, colour: Colour)
        case button(id: Int, CGRect, title: String, primary: Bool, enabled: Bool)
        case sparkle(x: Double, y: Double, size: Double)
        /// A card or a chip: a rounded box with an optional fill and edge.
        case box(CGRect, radius: Double, fill: Colour?, fillAlpha: Double, stroke: Colour?, strokeAlpha: Double, width: Double)
        /// An on/off switch, clicked like a button.
        case toggle(id: Int, CGRect, on: Bool)
        /// A line through points (top-down), such as an ink tick.
        case stroke([CGPoint], width: Double, colour: Colour, alpha: Double)
        /// The owl, its top-left at x, y, `pixel` points a sprite pixel; `rows` limits it to the head.
        case owl(x: Double, y: Double, pixel: Double, rows: Int)
    }
    var size = CGSize(width: 560, height: 600)
    var regions: [Region] = []
    var selected: Int?                      // a highlighted list row (history)

    /// The region under a window point, and the point in its own top-down coordinates.
    func locate(_ p: CGPoint) -> (Int, x: Double, y: Double)? {
        for (i, r) in regions.enumerated().reversed() where r.rect.contains(p) {
            return (i, Double(p.x - r.rect.minX), Double(r.rect.maxY - p.y) + r.scroll)
        }
        return nil
    }

    func draw(with pen: Pen) {
        Ink.box(CGRect(origin: .zero, size: pen.display.points.size), radius: 0, fill: Tokens.shared.pane.fill, fillAlpha: 1 / max(0.01, Tokens.shared.pane.fill.components.a),
                stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
        let k = Float(pen.k)
        for r in regions {
            let (x, y) = pen.px(CGPoint(x: r.rect.minX, y: r.rect.maxY))
            nw_clip_push(pen.surface, x, y, Float(r.rect.width) * k, Float(r.rect.height) * k)
            func at(_ ex: Double, _ ey: Double) -> CGPoint { CGPoint(x: Double(r.rect.minX) + ex, y: Double(r.rect.maxY) - ey + r.scroll) }
            for e in r.elements {
                switch e {
                case let .text(s, ex, ey, size, weight, colour, alpha, wrap):
                    Ink.text(s, at: at(ex, ey), size: size, weight: weight, colour: colour, alpha: alpha, wrap: wrap, pen: pen)
                case let .fill(rect, radius, colour, alpha):
                    let o = at(Double(rect.minX), Double(rect.maxY))
                    Ink.box(CGRect(x: o.x, y: o.y, width: rect.width, height: rect.height), radius: radius, fill: colour, fillAlpha: alpha,
                            stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
                case let .dot(ex, ey, radius, colour):
                    let (dx, dy) = pen.px(at(ex, ey))
                    nw_disc(pen.surface, dx, dy, Float(radius) * k, Pen.nw(colour, 1))
                case let .button(_, rect, title, primary, enabled):
                    let o = at(Double(rect.minX), Double(rect.maxY))
                    Ink.button(title, in: CGRect(x: o.x, y: o.y, width: rect.width, height: rect.height), primary: primary, alpha: enabled ? 1 : 0.4, pen: pen)
                case let .box(rect, radius, fill, fillAlpha, stroke, strokeAlpha, width):
                    let o = at(Double(rect.minX), Double(rect.maxY))
                    Ink.box(CGRect(x: o.x, y: o.y, width: rect.width, height: rect.height), radius: radius, fill: fill, fillAlpha: fillAlpha,
                            stroke: stroke, strokeAlpha: strokeAlpha, width: width, pen: pen)
                case let .toggle(_, rect, on):
                    // The pill, ink when on; the knob, warm white, slid to its side.
                    let o = at(Double(rect.minX), Double(rect.maxY))
                    let r = CGRect(x: o.x, y: o.y, width: rect.width, height: rect.height)
                    Ink.box(r, radius: r.height / 2, fill: on ? Tokens.shared.colours.ink : Ink.white, fillAlpha: on ? 1 : 0.14,
                            stroke: on ? nil : Ink.white, strokeAlpha: on ? 0 : 0.12, width: 1, pen: pen)
                    let knob = Double(r.height) - 6
                    let (kx, ky) = pen.px(CGPoint(x: on ? Double(r.maxX) - 3 - knob / 2 : Double(r.minX) + 3 + knob / 2, y: Double(r.midY)))
                    nw_disc(pen.surface, kx, ky, Float(knob / 2) * k, Pen.nw(Ink.warmWhite, 1))
                case let .stroke(points, width, colour, alpha):
                    pen.polyline(points.map { at(Double($0.x), Double($0.y)) }, width: width, Pen.nw(colour, alpha))
                case let .owl(ex, ey, pixel, rows):
                    Ink.owl(Owl.frame(Owl.shared.mood, at: Date().timeIntervalSinceReferenceDate), at: at(ex, ey), pixel: pixel, alpha: 1, rows: rows, pen: pen)
                case let .sparkle(ex, ey, size):
                    // Navi's spark: four rays, in ink.
                    let c = at(ex, ey)
                    let pts = LightModel.bloom(1).map { CGPoint(x: c.x + $0.x * size / 7.6, y: c.y + $0.y * size / 7.6) }
                    let xy = pen.xy(pts)
                    nw_fill_polygon(pen.surface, xy, Int32(xy.count / 2), Pen.nw(Tokens.shared.colours.ink, 1))
                }
            }
            nw_clip_pop(pen.surface)
        }
    }
}

/// A top-level window showing an InkPage. Main thread; the renderer draws it.
final class InkWindow {
    let page = InkPage()
    private(set) var hwnd: HWND?
    /// Window pixels and DIP scale, for the renderer.
    private(set) var pixelSize = (w: Int32(0), h: Int32(0))
    private(set) var scale = 1.0
    var dirty = true
    var onButton: ((Int) -> Void)?
    var onRow: ((Int, Double) -> Void)?    // a click in a region without a button: region, y within it
    var onClose: (() -> Void)?
    var onEnter: (() -> Void)?
    /// Files dropped on the window, and where (window points, y up).
    var onDrop: (([String], CGPoint) -> Void)? {
        didSet { if let hwnd { DragAcceptFiles(hwnd, onDrop != nil) } }
    }
    var minSize = CGSize(width: 400, height: 300)
    private static var windows: [UnsafeMutableRawPointer: InkWindow] = [:]
    private static let className: [WCHAR] = Array("NaviInkWindow".utf16) + [0]
    private static var registered = false
    private let renderer: Renderer

    init(title: String, size: CGSize, resizable: Bool, renderer: Renderer = .shared) {
        self.renderer = renderer
        page.size = size
        Self.register()
        let pointer = WinScreens().pointerLocation()
        let d = Displays.display(at: pointer, in: Displays.current())
        scale = d?.scale ?? 1
        var style = DWORD(WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX)
        if resizable { style |= DWORD(WS_THICKFRAME | WS_MAXIMIZEBOX) }
        var r = RECT(left: 0, top: 0, right: Int32(size.width * scale), bottom: Int32(size.height * scale))
        _ = AdjustWindowRectExForDpi(&r, style, false, wsExNoRedirectionBitmap, UINT(scale * 96))
        let w = r.right - r.left, h = r.bottom - r.top
        let work = d?.work ?? d?.pixels ?? RECT(left: 0, top: 0, right: w, bottom: h)
        let x = (work.left + work.right - w) / 2, y = max(work.top, (work.top + work.bottom - h) / 2)
        guard let hwnd = CreateWindowExW(wsExNoRedirectionBitmap, Self.className, Array(title.utf16) + [0], style, x, y, w, h,
                                         nil, nil, GetModuleHandleW(nil), nil) else { return }
        self.hwnd = hwnd
        Self.windows[UnsafeMutableRawPointer(hwnd)] = self
        // A dark title bar in the pane's colour.
        var dark: WindowsBool = true
        _ = DwmSetWindowAttribute(hwnd, DWORD(DWMWA_USE_IMMERSIVE_DARK_MODE.rawValue), &dark, DWORD(MemoryLayout<WindowsBool>.size))
        var caption: COLORREF = 0x0016_1212   // #121216 as 0x00BBGGRR
        _ = DwmSetWindowAttribute(hwnd, DWORD(DWMWA_CAPTION_COLOR.rawValue), &caption, DWORD(MemoryLayout<COLORREF>.size))
        updateSize()
        renderer.addWindow(self)
    }

    func show() {
        guard let hwnd else { return }
        ShowWindow(hwnd, SW_SHOWNORMAL)
        // Windows only lets the app in front hand over the foreground (Navi is, after a tray
        // click); otherwise a tap of Alt counts as Navi's input, as WinUIReader.activate does.
        if !SetForegroundWindow(hwnd) {
            var inputs = [INPUT(), INPUT()]
            for i in 0..<2 {
                inputs[i].type = DWORD(INPUT_KEYBOARD)
                inputs[i].ki = KEYBDINPUT(wVk: WORD(VK_MENU), wScan: 0, dwFlags: DWORD(i == 1 ? KEYEVENTF_KEYUP : 0), time: 0, dwExtraInfo: 0)
            }
            _ = SendInput(2, &inputs, Int32(MemoryLayout<INPUT>.size))
            _ = SetForegroundWindow(hwnd)
        }
    }

    func close() {
        guard let hwnd else { return }
        renderer.removeWindow(self)
        Self.windows.removeValue(forKey: UnsafeMutableRawPointer(hwnd))
        DestroyWindow(hwnd)
        self.hwnd = nil
        onClose?()
    }

    var isOpen: Bool { hwnd != nil }

    /// Resizes the client area to `size` points, keeping the window's top-left where it is.
    func resize(to size: CGSize) {
        guard let hwnd else { return }
        var now = RECT()
        GetWindowRect(hwnd, &now)
        let style = DWORD(truncatingIfNeeded: GetWindowLongPtrW(hwnd, GWL_STYLE))
        var r = RECT(left: 0, top: 0, right: Int32(size.width * scale), bottom: Int32(size.height * scale))
        _ = AdjustWindowRectExForDpi(&r, style, false, wsExNoRedirectionBitmap, UINT(scale * 96))
        SetWindowPos(hwnd, nil, now.left, now.top, r.right - r.left, r.bottom - r.top, UINT(SWP_NOZORDER | SWP_NOACTIVATE))
    }

    /// Changes the page under the renderer's lock, then redraws.
    func change(_ body: (InkPage) -> Void) {
        renderer.scene.lock.lock()
        body(page)
        dirty = true
        renderer.scene.lock.unlock()
    }

    private func updateSize() {
        guard let hwnd else { return }
        var r = RECT()
        GetClientRect(hwnd, &r)
        scale = Double(GetDpiForWindow(hwnd)) / 96
        renderer.scene.lock.lock()
        pixelSize = (max(1, r.right - r.left), max(1, r.bottom - r.top))
        page.size = CGSize(width: Double(pixelSize.w) / scale, height: Double(pixelSize.h) / scale)
        dirty = true
        renderer.scene.lock.unlock()
    }

    /// Window points (y up) for a mouse message's client pixels.
    private func point(_ lParam: LPARAM) -> CGPoint {
        let x = Double(Int16(truncatingIfNeeded: lParam & 0xFFFF)), y = Double(Int16(truncatingIfNeeded: (lParam >> 16) & 0xFFFF))
        return CGPoint(x: x / scale, y: Double(pixelSize.h) / scale - y / scale)
    }

    private func click(_ p: CGPoint) {
        renderer.scene.lock.lock()
        let hit = page.locate(p)
        var button: Int?
        if let (i, x, y) = hit {
            for e in page.regions[i].elements {
                switch e {
                case let .button(id, rect, _, _, enabled) where enabled && rect.contains(CGPoint(x: x, y: y)): button = id
                case let .toggle(id, rect, _) where rect.insetBy(dx: -4, dy: -4).contains(CGPoint(x: x, y: y)): button = id
                default: break
                }
            }
        }
        renderer.scene.lock.unlock()
        if let button { onButton?(button) } else if let (i, _, y) = hit { onRow?(i, y) }
    }

    private func wheel(_ delta: Double, at p: CGPoint) {
        change { page in
            guard let (i, _, _) = page.locate(p) else { return }
            var r = page.regions[i]
            r.scroll = max(0, min(max(0, r.contentHeight - Double(r.rect.height)), r.scroll - delta / 120 * 60))
            page.regions[i] = r
        }
    }

    private static func register() {
        guard !registered else { return }
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.hInstance = GetModuleHandleW(nil)
        wc.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32512))   // IDC_ARROW
        wc.hIcon = Tray.owlIcon()
        wc.lpfnWndProc = { hwnd, msg, wParam, lParam in
            guard let hwnd, let w = InkWindow.windows[UnsafeMutableRawPointer(hwnd)] else { return DefWindowProcW(hwnd, msg, wParam, lParam) }
            switch msg {
            case UINT(WM_LBUTTONUP):
                w.click(w.point(lParam))
                return 0
            case UINT(WM_MOUSEWHEEL):
                var pt = POINT(x: Int32(Int16(truncatingIfNeeded: lParam & 0xFFFF)), y: Int32(Int16(truncatingIfNeeded: (lParam >> 16) & 0xFFFF)))
                ScreenToClient(hwnd, &pt)
                let p = CGPoint(x: Double(pt.x) / w.scale, y: Double(w.pixelSize.h - pt.y) / w.scale)
                w.wheel(Double(Int16(truncatingIfNeeded: (wParam >> 16) & 0xFFFF)), at: p)
                return 0
            case UINT(WM_SIZE), UINT(WM_DPICHANGED):
                if msg == UINT(WM_DPICHANGED), let r = UnsafePointer<RECT>(bitPattern: Int(lParam)) {
                    SetWindowPos(hwnd, nil, r.pointee.left, r.pointee.top, r.pointee.right - r.pointee.left, r.pointee.bottom - r.pointee.top,
                                 UINT(SWP_NOZORDER | SWP_NOACTIVATE))
                }
                w.updateSize()
                w.onResize?()
                return 0
            case UINT(WM_GETMINMAXINFO):
                if let info = UnsafeMutablePointer<MINMAXINFO>(bitPattern: Int(lParam)) {
                    info.pointee.ptMinTrackSize = POINT(x: Int32(w.minSize.width * w.scale), y: Int32(w.minSize.height * w.scale))
                }
                return 0
            case UINT(WM_KEYDOWN):
                if wParam == WPARAM(VK_ESCAPE) { w.close(); return 0 }
                if wParam == WPARAM(VK_RETURN) { w.onEnter?(); return 0 }
                return DefWindowProcW(hwnd, msg, wParam, lParam)
            case UINT(WM_CLOSE):
                w.close()
                return 0
            case UINT(WM_DROPFILES):
                let drop = HDROP(OpaquePointer(bitPattern: UInt(wParam))!)
                var at = POINT()
                _ = DragQueryPoint(drop, &at)
                let p = CGPoint(x: Double(at.x) / w.scale, y: Double(w.pixelSize.h - at.y) / w.scale)
                w.onDrop?(Files.dropped(drop), p)
                return 0
            default:
                return DefWindowProcW(hwnd, msg, wParam, lParam)
            }
        }
        className.withUnsafeBufferPointer { name in
            wc.lpszClassName = name.baseAddress
            _ = RegisterClassExW(&wc)
        }
        registered = true
    }

    /// Lays the page out again after a resize.
    var onResize: (() -> Void)?
}

/// Top-down layout helper for a region: words wrap, rows stack.
struct Column {
    var y = 0.0
    var elements: [InkPage.Element] = []
    let width: Double
    let left: Double

    init(left: Double, width: Double, top: Double = 0) { (self.left, self.width, self.y) = (left, width, top) }

    mutating func text(_ s: String, size: Double, weight: Int32 = 400, colour: Colour = Ink.warmWhite, alpha: Double = 1, indent: Double = 0,
                       wrap: Double? = nil, after: Double = 0) {
        let w = wrap ?? (width - indent)
        let h = Double(Ink.measure(s, size: size, weight: weight, wrap: w).height)
        elements.append(.text(s, x: left + indent, y: y, size: size, weight: weight, colour: colour, alpha: alpha, wrap: w))
        y += h + after
    }

    mutating func space(_ h: Double) { y += h }

    /// Words in runs of their own colour and weight, wrapped word by word at the column.
    mutating func rich(_ runs: [(String, Colour, Int32)], size: Double, lineHeight: Double, after: Double = 0) {
        let space = Double(Ink.measure("a a", size: size).width - 2 * Ink.measure("a", size: size).width)
        var x = 0.0
        for (text, colour, weight) in runs {
            for (i, word) in text.split(separator: " ", omittingEmptySubsequences: false).enumerated() {
                if i > 0 { x += space }
                guard !word.isEmpty else { continue }
                let w = Double(Ink.measure(String(word), size: size, weight: weight).width)
                if x > 0 && x + w > width { x = 0; y += lineHeight }
                elements.append(.text(String(word), x: left + x, y: y, size: size, weight: weight, colour: colour, alpha: 1, wrap: 0))
                x += w
            }
        }
        y += lineHeight + after
    }
}

extension InkWindow {
    /// A native menu of choices at the pointer, the current one ticked; `chose` gets the index.
    func choose(_ options: [String], selected: Int?, _ chose: @escaping (Int) -> Void) {
        guard let hwnd, let menu = CreatePopupMenu() else { return }
        defer { DestroyMenu(menu) }
        for (i, o) in options.enumerated() {
            _ = AppendMenuW(menu, UINT(MF_STRING) | (i == selected ? UINT(MF_CHECKED) : 0), UINT_PTR(i + 1), Array(o.utf16) + [0])
        }
        var p = POINT()
        GetCursorPos(&p)
        let picked = Self.trackMenu(menu, owner: hwnd, at: p)
        if picked > 0 { DispatchQueue.main.async { chose(Int(picked) - 1) } }
    }

    /// Shows `menu` and waits for a choice: the chosen item's id, or 0 for none. With
    /// TPM_RETURNCMD, TrackPopupMenu returns that id in its BOOL, but Swift imports the BOOL as a
    /// one-byte Bool, and bit-casting that to Int32 trapped: every Settings drop-down closed Navi
    /// (2026-12-09). So it's called through its address, typed to return the Int32 it really does.
    static func trackMenu(_ menu: HMENU, owner: HWND, at p: POINT) -> Int32 {
        guard let track = trackPopupMenu else { return 0 }
        return track(UnsafeMutableRawPointer(menu), UInt32(TPM_RETURNCMD | TPM_RIGHTBUTTON), p.x, p.y, 0, UnsafeMutableRawPointer(owner), nil)
    }

    typealias TrackPopupMenuCall = @convention(c) (UnsafeMutableRawPointer?, UInt32, Int32, Int32, Int32, UnsafeMutableRawPointer?, UnsafeRawPointer?) -> Int32
    /// user32's TrackPopupMenu, as it really is.
    static let trackPopupMenu: TrackPopupMenuCall? = {
        guard let user32 = GetModuleHandleW(Array("user32.dll".utf16) + [0]), let f = GetProcAddress(user32, "TrackPopupMenu") else { return nil }
        return unsafeBitCast(f, to: TrackPopupMenuCall.self)
    }()
}

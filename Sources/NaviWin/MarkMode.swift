import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Mark mode, the Windows twin of the Mac's: the screen becomes a page you can
/// draw on. While it's on, an input window over every display takes the mouse,
/// so drawing never presses anything underneath; the cursor is a crosshair, the
/// screen dims a touch, and a hint says what to do. Each stroke is tidied into a
/// clean, numbered mark in the user's lavender (NaviCore's Mark.tidy). The bar's
/// Done stops drawing: the marks stay up, no longer taking the mouse, until the
/// answer. Esc puts the marks and the bar away together.
final class WinMarkMode {
    private let renderer: Renderer
    let view = MarkModeView()
    private(set) var marks: [Mark] = []
    private(set) var isDrawing = false
    var onChange: (([Mark]) -> Void)?
    var onDone: (() -> Void)?
    /// Drawing began (true) or stopped (false): the bar's Mark button reads Done meanwhile.
    var onDrawing: ((Bool) -> Void)?
    /// Called once the input windows are up, so clickable panels can go back on top.
    var onLayers: (() -> Void)?
    private var layers: [HWND] = []
    private var stroke: [CGPoint] = []
    private static weak var current: WinMarkMode?
    private static let className: [WCHAR] = Array("NaviMarkLayer".utf16) + [0]
    private static var registered = false

    init(renderer: Renderer = .shared) {
        self.renderer = renderer
        Self.current = self
        renderer.scene.lock.lock()
        renderer.scene.panels.append(view)
        renderer.scene.lock.unlock()
    }

    private func change(_ body: (MarkModeView) -> Void) {
        renderer.scene.lock.lock()
        body(view)
        renderer.scene.userMarks = marks.map(\.rect)
        renderer.scene.lock.unlock()
    }

    /// Starts drawing (or carries on adding marks).
    func begin() {
        guard !isDrawing else { return }
        isDrawing = true
        buildLayers()
        let displays = renderer.displays
        let pointer = WinScreens().pointerLocation()
        let hint = "Circle, underline, draw an arrow or tap  ·  Ctrl+Z undo  ·  ↩ to ask  ·  Esc to cancel"
        let size = Ink.measure(hint, size: 12.5)
        let d = Displays.display(at: pointer, in: displays)?.workPoints ?? .zero
        let frame = CGRect(x: (d.midX - (Double(size.width) + 32) / 2).rounded(), y: (d.maxY - 14 - 30).rounded(),
                           width: ceil(Double(size.width)) + 32, height: 30)
        change { v in
            v.drawing = true
            v.dim.go(1, over: Tokens.shared.motion.base, now: nw_now())
            v.hint = hint
            v.hintFrame = frame
        }
        onDrawing?(true)
        onLayers?()
        trace("Mark mode on.")
    }

    /// Done drawing: the marks stay visible but no longer take the mouse.
    func finish() {
        guard isDrawing else { return }
        isDrawing = false
        layers.forEach { DestroyWindow($0) }
        layers = []
        change { v in
            v.drawing = false
            v.dim.go(0, over: Tokens.shared.motion.base, now: nw_now())
        }
        trace("Mark mode off: \(marks.count) mark(s).")
        onDrawing?(false)
        onDone?()
    }

    /// Everything gone (asked and answered, or cancelled).
    func clear() {
        if isDrawing { finish() }
        marks = []
        change { $0.clear(at: nw_now()) }
        onChange?(marks)
    }

    func undo() {
        guard !marks.isEmpty else { return }
        marks.removeLast()
        change { $0.removeLast(at: nw_now()) }
        trace("Undid a mark: \(marks.count) left.")
        onChange?(marks)
    }

    /// A stroke as if drawn with the mouse (tests and demos).
    func draw(_ stroke: [CGPoint]) {
        change { $0.live = stroke; $0.liveFade = nil }
        finishStroke(stroke)
    }

    private func finishStroke(_ s: [CGPoint]) {
        let now = nw_now()
        change { $0.liveFade = now }
        guard let m = Mark.tidy(s) else { return }
        marks.append(m)
        change { $0.add(m, number: marks.count, at: now) }
        trace("Marked \(marks.count): \(m.verb).")
        onChange?(marks)
    }

    // MARK: The input layers

    private func point() -> CGPoint { WinScreens().pointerLocation() }

    private func buildLayers() {
        Self.register()
        for d in renderer.displays {
            let r = d.pixels
            let ex = wsExTopmost | wsExToolWindow | wsExLayered | wsExNoActivate
            guard let hwnd = CreateWindowExW(ex, Self.className, Self.className, wsPopup, r.left, r.top, r.right - r.left, r.bottom - r.top,
                                             nil, nil, GetModuleHandleW(nil), nil) else { continue }
            SetLayeredWindowAttributes(hwnd, 0, 1, DWORD(LWA_ALPHA))   // invisible, but it takes the mouse
            if !Settings.shared.showInRecordings { _ = SetWindowDisplayAffinity(hwnd, wdaExcludeFromCapture) }
            ShowWindow(hwnd, SW_SHOWNOACTIVATE)
            layers.append(hwnd)
        }
    }

    private static func register() {
        guard !registered else { return }
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.hInstance = GetModuleHandleW(nil)
        wc.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32515))   // IDC_CROSS
        wc.lpfnWndProc = { hwnd, msg, wParam, lParam in
            guard let mode = WinMarkMode.current else { return DefWindowProcW(hwnd, msg, wParam, lParam) }
            switch msg {
            case UINT(WM_MOUSEACTIVATE):
                return LRESULT(MA_NOACTIVATE)
            case UINT(WM_LBUTTONDOWN):
                SetCapture(hwnd)
                mode.stroke = [mode.point()]
                mode.change { $0.live = mode.stroke; $0.liveFade = nil }
                return 0
            case UINT(WM_MOUSEMOVE):
                guard GetCapture() == hwnd, let last = mode.stroke.last else { return 0 }
                let p = mode.point()
                if hypot(p.x - last.x, p.y - last.y) < 1.5 { return 0 }
                mode.stroke.append(p)
                mode.change { $0.live = mode.stroke }
                return 0
            case UINT(WM_LBUTTONUP):
                ReleaseCapture()
                let s = mode.stroke
                mode.stroke = []
                if !s.isEmpty { mode.finishStroke(s) }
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
}

/// Mark mode as the render thread draws it: the dim, the live stroke, the
/// marks drawing themselves in with their badges, and the hint.
final class MarkModeView: PanelView {
    var drawing = false
    var dim = Eased(0)
    var live: [CGPoint] = []
    var liveFade: Double?
    var hint = "", hintFrame = CGRect.zero
    struct Shown { var mark: Mark; var number: Int; var born: Double; var gone: Double? }
    private(set) var shown: [Shown] = []

    func add(_ m: Mark, number: Int, at now: Double) { shown.append(.init(mark: m, number: number, born: now, gone: nil)) }

    func removeLast(at now: Double) {
        if let i = shown.lastIndex(where: { $0.gone == nil }) { shown[i].gone = now }
    }

    func clear(at now: Double) {
        for i in shown.indices where shown[i].gone == nil { shown[i].gone = now }
        live = []
    }

    func advance(to now: Double, scene: Scene) {
        shown.removeAll { $0.gone.map { now - $0 > 0.3 } ?? false }
        if let f = liveFade, now - f > 0.3 { live = []; liveFade = nil }
    }

    func shows(on d: Display, at now: Double) -> Bool {
        dim.value(now) > 0.001 || !live.isEmpty || !shown.isEmpty
    }

    /// Lavender on screen (screenshots still get them burned in magenta, `userMark`).
    private static var ink: Colour { Tokens.shared.colours.userInk }

    /// The clean shape, as points.
    static func outline(_ m: Mark) -> [[CGPoint]] {
        switch m.kind {
        case .ring:
            let c = CGPoint(x: m.rect.midX, y: m.rect.midY)
            return [(0...64).map { i in
                let a = Double(i) / 64 * 2 * .pi
                return CGPoint(x: Double(c.x) + Double(m.rect.width) / 2 * cos(a), y: Double(c.y) + Double(m.rect.height) / 2 * sin(a))
            }]
        case .scribble:
            return [WinOverlay.roundedRect(m.rect, radius: 8)]
        case .underline:
            return [[m.from, m.to]]
        case .arrow:
            let a = atan2(Double(m.to.y - m.from.y), Double(m.to.x - m.from.x)), len = 14.0
            let b = m.to
            return [[m.from, m.to], [CGPoint(x: Double(b.x) - len * cos(a - 0.5), y: Double(b.y) - len * sin(a - 0.5)), b,
                                     CGPoint(x: Double(b.x) - len * cos(a + 0.5), y: Double(b.y) - len * sin(a + 0.5))]]
        case .point:
            return []
        }
    }

    /// A smooth curve through the mouse's points (midpoint quadratics).
    static func smooth(_ pts: [CGPoint]) -> [CGPoint] {
        guard pts.count > 2 else { return pts }
        var out = [pts[0]]
        var from = pts[0]
        for i in 1..<(pts.count - 1) {
            let to = CGPoint(x: (pts[i].x + pts[i + 1].x) / 2, y: (pts[i].y + pts[i + 1].y) / 2)
            for s in 1...4 {
                let t = Double(s) / 4, u = 1 - t
                out.append(CGPoint(x: u * u * Double(from.x) + 2 * u * t * Double(pts[i].x) + t * t * Double(to.x),
                                   y: u * u * Double(from.y) + 2 * u * t * Double(pts[i].y) + t * t * Double(to.y)))
            }
            from = to
        }
        out.append(pts[pts.count - 1])
        return out
    }

    /// The 2.5 pt line with its soft glow.
    private func glowLine(_ pts: [CGPoint], alpha: Double, pen: Pen) {
        guard pts.count > 1 else { return }
        pen.polyline(pts, width: 2.5 + 8, Pen.nw(Self.ink, 0.1 * alpha))
        pen.polyline(pts, width: 2.5 + 3, Pen.nw(Self.ink, 0.22 * alpha))
        pen.polyline(pts, width: 2.5, Pen.nw(Self.ink, alpha))
    }

    func draw(with pen: Pen, at now: Double) {
        let d = dim.value(now)
        if d > 0.001 { Ink.box(pen.display.points, radius: 0, fill: Pen.black, fillAlpha: 0.06 * d, stroke: nil, strokeAlpha: 0, width: 0, pen: pen) }
        for s in shown {
            let t = now - s.born
            let out = s.gone.map { max(0, 1 - (now - $0) / 0.3) } ?? 1
            let calm = Motion.reduce
            if s.mark.kind == .ring || s.mark.kind == .scribble, let shape = Self.outline(s.mark).first {
                // A light fill, like a highlighter, so the area reads as chosen.
                let f = calm ? 1 : max(0, min(1, (t - 0.15) / 0.3))
                let xy = pen.xy(shape)
                nw_fill_polygon(pen.surface, xy, Int32(xy.count / 2), Pen.nw(Self.ink, 0.10 * f * out))
            }
            if s.mark.kind == .point {
                // A tap is a small ring with a bright centre, not a filled blot.
                let (x, y) = pen.px(s.mark.from)
                nw_disc(pen.surface, x, y, Float(6 * pen.k), Pen.nw(Self.ink, 0.18 * out))
                glowLine(Pen.circle(s.mark.from, 6, steps: 32), alpha: out, pen: pen)
            } else {
                let drawn = calm ? 1 : Bezier.settle(min(1, t / 0.32))
                for part in Self.outline(s.mark) { glowLine(Pen.prefix(part, drawn), alpha: out, pen: pen) }
            }
            // The number: a disc in the ink with a white hairline, popping in once drawn.
            let pop = calm ? 1 : Bezier.settle(max(0, min(1, (t - 0.25) / 0.35)))
            guard pop > 0.01 else { continue }
            let r = 10 * (0.2 + 0.8 * pop)
            let (bx, by) = pen.px(s.mark.badge)
            nw_disc(pen.surface, bx, by, Float((r + 4) * pen.k), Pen.nw(Self.ink, 0.25 * out))
            nw_disc(pen.surface, bx, by, Float(r * pen.k), Pen.nw(Ink.white, 0.9 * out))
            nw_disc(pen.surface, bx, by, Float((r - 1.5) * pen.k), Pen.nw(Self.ink, out))
            if pop > 0.6 {
                let n = "\(s.number)", size = Ink.measure(n, size: 11.5, weight: 600)
                Ink.text(n, at: CGPoint(x: Double(s.mark.badge.x) - Double(size.width) / 2, y: Double(s.mark.badge.y) + Double(size.height) / 2),
                         size: 11.5, weight: 600, colour: Ink.white, alpha: out, pen: pen)
            }
        }
        if !live.isEmpty {
            let fade = liveFade.map { max(0, 1 - (now - $0) / (Motion.reduce ? 0.01 : 0.3)) } ?? 1
            glowLine(Self.smooth(live), alpha: fade, pen: pen)
        }
        if drawing, pen.display.points.intersects(hintFrame) {
            Ink.pane(hintFrame, radius: 15, opacity: d, glow: nil, pen: pen)
            let s = Ink.measure(hint, size: 12.5)
            Ink.text(hint, at: CGPoint(x: Double(hintFrame.minX) + 16, y: Double(hintFrame.midY) + Double(s.height) / 2), size: 12.5,
                     colour: Ink.warmWhite, alpha: d, pen: pen)
        }
    }
}

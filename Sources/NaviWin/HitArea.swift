import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// A place on screen that takes clicks: a chip under the caption, the topic
/// pill, Hint and Show me. Panels are drawn on the click-through overlay like
/// the marks; over each button sits one of these, an invisible window (a layered
/// window at alpha 1/255 still gets clicks) that never activates, so the app
/// being learned keeps the focus. Main thread.
final class HitArea {
    private(set) var hwnd: HWND?
    var onClick: (() -> Void)?
    /// Files dropped on it (Explorer's drag and drop); set before it's placed.
    var onDrop: (([String]) -> Void)?
    /// Files dragged over it (true) and away again (false); set with `onDrop`, before it's placed.
    var onDragging: ((Bool) -> Void)?
    private var oleTarget = false
    /// Global points.
    private(set) var frame = CGRect.zero

    private static let className: [WCHAR] = Array("NaviHitArea".utf16) + [0]
    private static var registered = false
    private static var areas: [UnsafeMutableRawPointer: HitArea] = [:]

    init() {
        Self.register()
    }

    deinit { remove() }

    /// Shows the area over `rect` (global points) on its display.
    func place(_ rect: CGRect, displays: [Display]) {
        guard let d = Displays.display(at: CGPoint(x: rect.midX, y: rect.midY), in: displays) else { return }
        let tl = Displays.pixel(CGPoint(x: rect.minX, y: rect.maxY), on: d)
        let x = Int32(tl.x.rounded()), y = Int32(tl.y.rounded())
        let w = Int32((rect.width * d.scale).rounded()), h = Int32((rect.height * d.scale).rounded())
        frame = rect
        if let hwnd {
            SetWindowPos(hwnd, HWND(bitPattern: -1), x, y, w, h, UINT(SWP_NOACTIVATE | SWP_SHOWWINDOW))
            return
        }
        let ex = wsExTopmost | wsExToolWindow | wsExLayered | wsExNoActivate
        guard let made = CreateWindowExW(ex, Self.className, Self.className, wsPopup, x, y, w, h, nil, nil, GetModuleHandleW(nil), nil) else { return }
        SetLayeredWindowAttributes(made, 0, 1, DWORD(LWA_ALPHA))
        _ = SetWindowDisplayAffinity(made, wdaExcludeFromCapture)
        ShowWindow(made, SW_SHOWNOACTIVATE)
        // OLE drag and drop says when files come over; WM_DROPFILES, the fallback, only when they land.
        if onDrop != nil {
            if onDragging != nil {
                let hr = nw_drop_register(UnsafeMutableRawPointer(made), HitArea.dropEvent, Unmanaged.passUnretained(self).toOpaque())
                oleTarget = hr == 0
                if !oleTarget { trace(String(format: "Drop target: OLE refused (0x%08X); drops still work, without the hint.", UInt32(bitPattern: hr))) }
            }
            if !oleTarget { DragAcceptFiles(made, true) }
        }
        hwnd = made
        Self.areas[UnsafeMutableRawPointer(made)] = self
    }

    func remove() {
        guard let hwnd else { return }
        Self.areas.removeValue(forKey: UnsafeMutableRawPointer(hwnd))
        if oleTarget { nw_drop_revoke(UnsafeMutableRawPointer(hwnd)); oleTarget = false }
        DestroyWindow(hwnd)
        self.hwnd = nil
    }

    /// From the drop target, on the main thread: 0 over, 1 away, 2 dropped (paths one per line).
    private static let dropEvent: NWDropCallback = { context, event, paths in
        guard let context else { return }
        let area = Unmanaged<HitArea>.fromOpaque(context).takeUnretainedValue()
        switch event {
        case 0: area.onDragging?(true)
        case 1: area.onDragging?(false)
        default:
            area.onDragging?(false)
            let list = paths.map { String(decodingCString: $0, as: UTF16.self) } ?? ""
            let given = list.split(separator: "\n").map(String.init)
            if !given.isEmpty { area.onDrop?(given) }
        }
    }

    private static func register() {
        guard !registered else { return }
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.hInstance = GetModuleHandleW(nil)
        wc.hCursor = LoadCursorW(nil, UnsafePointer<WCHAR>(bitPattern: 32649))   // IDC_HAND
        wc.lpfnWndProc = { hwnd, msg, wParam, lParam in
            switch msg {
            case UINT(WM_MOUSEACTIVATE):
                return LRESULT(MA_NOACTIVATE)
            case UINT(WM_LBUTTONUP):
                if let hwnd, let area = HitArea.areas[UnsafeMutableRawPointer(hwnd)] { area.onClick?() }
                return 0
            case UINT(WM_DROPFILES):
                let paths = Files.dropped(HDROP(OpaquePointer(bitPattern: UInt(wParam))!))
                if let hwnd, let area = HitArea.areas[UnsafeMutableRawPointer(hwnd)] { area.onDrop?(paths) }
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

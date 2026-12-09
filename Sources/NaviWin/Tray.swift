import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Navi's tray icon and menu, the Windows twin of the Mac's menu bar item.
/// The icon is the owl, drawn from its sprite. Main thread.
final class Tray {
    private weak var app: NaviApp?
    private var hwnd: HWND?
    private var icon: HICON?
    private var actions: [UINT: () -> Void] = [:]
    private var nextID: UINT = 100
    private static let callback = UINT(WM_APP + 1)
    private static weak var current: Tray?
    /// Explorer restarting forgets every tray icon; this message says to add it again.
    private static let taskbarCreated = RegisterWindowMessageW(Array("TaskbarCreated".utf16) + [0])

    init(app: NaviApp) {
        self.app = app
        Self.current = self
        let cls: [WCHAR] = Array("NaviTray".utf16) + [0]
        var wc = WNDCLASSEXW()
        wc.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        wc.hInstance = GetModuleHandleW(nil)
        wc.lpfnWndProc = { hwnd, msg, wParam, lParam in
            guard let tray = Tray.current else { return DefWindowProcW(hwnd, msg, wParam, lParam) }
            if msg == Tray.callback {
                let event = UINT(lParam & 0xFFFF)
                if event == UINT(WM_RBUTTONUP) || event == UINT(WM_LBUTTONUP) || event == UINT(WM_CONTEXTMENU) { tray.showMenu() }
                return 0
            }
            if msg == Tray.taskbarCreated { tray.add(); return 0 }
            if msg == UINT(WM_COMMAND) {
                if let run = tray.actions[UINT(wParam & 0xFFFF)] { DispatchQueue.main.async { run() } }
                return 0
            }
            return DefWindowProcW(hwnd, msg, wParam, lParam)
        }
        cls.withUnsafeBufferPointer { name in
            wc.lpszClassName = name.baseAddress
            _ = RegisterClassExW(&wc)
        }
        hwnd = CreateWindowExW(0, cls, cls, 0, 0, 0, 0, 0, HWND(bitPattern: -3), nil, GetModuleHandleW(nil), nil)   // message-only
        icon = Self.owlIcon()
        if hwnd == nil { trace("Tray: couldn't make its window (error \(GetLastError()))") }
        add()
    }

    deinit { remove() }

    private func data() -> NOTIFYICONDATAW {
        var d = NOTIFYICONDATAW()
        d.cbSize = DWORD(MemoryLayout<NOTIFYICONDATAW>.size)
        d.hWnd = hwnd
        d.uID = 1
        d.uFlags = UINT(NIF_ICON | NIF_MESSAGE | NIF_TIP | NIF_SHOWTIP)
        d.uCallbackMessage = Self.callback
        d.hIcon = icon
        let tip = Array(TapTrigger.tip(app?.hotkey.mode ?? TapTrigger.saved).utf16)
        withUnsafeMutableBytes(of: &d.szTip) { raw in
            let p = raw.bindMemory(to: WCHAR.self)
            for (i, c) in tip.prefix(p.count - 1).enumerated() { p[i] = c }
        }
        return d
    }

    func add() {
        var d = data()
        if !Shell_NotifyIconW(DWORD(NIM_ADD), &d) { trace("Tray: the icon wasn't added (error \(GetLastError()))") }
        d.uVersion = UINT(NOTIFYICON_VERSION_4)
        _ = Shell_NotifyIconW(DWORD(NIM_SETVERSION), &d)
    }

    func remove() {
        var d = data()
        _ = Shell_NotifyIconW(DWORD(NIM_DELETE), &d)
    }

    /// The tip names the typing key, so it follows a change of key.
    func refreshTip() {
        var d = data()
        _ = Shell_NotifyIconW(DWORD(NIM_MODIFY), &d)
    }

    // MARK: The menu

    private func item(_ menu: HMENU, _ title: String, checked: Bool = false, enabled: Bool = true, _ run: (() -> Void)? = nil) {
        var flags = UINT(MF_STRING)
        if checked { flags |= UINT(MF_CHECKED) }
        if !enabled || run == nil { flags |= UINT(MF_GRAYED) }
        let id = nextID
        nextID += 1
        if let run { actions[id] = run }
        _ = AppendMenuW(menu, flags, UINT_PTR(id), Array(title.utf16) + [0])
        titles.append(title)
    }
    /// The last menu's items, in order (separators left out), for checks.
    private(set) var titles: [String] = []

    private func separator(_ menu: HMENU) { _ = AppendMenuW(menu, UINT(MF_SEPARATOR), 0, nil) }

    func showMenu(buildOnly: Bool = false) {
        guard let app, let hwnd, let menu = CreatePopupMenu() else { return }
        defer { DestroyMenu(menu) }
        actions = [:]
        nextID = 100
        titles = []
        let key = app.hotkey.mode
        let title = TapTrigger.title(key)
        item(menu, key == .off ? "Ask Navi…" : "Ask Navi…   (\(title.prefix(1).lowercased() + title.dropFirst()))") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { app.openTyping(fromCard: false) }   // once the menu has closed
        }
        item(menu, "New conversation") { app.newConversation() }
        item(menu, "History…") { app.historyScreen.show() }
        // Lessons put down partway, to pick up where they stopped.
        let kept = Bookmarks.shared.all
        if !kept.isEmpty {
            separator(menu)
            item(menu, "Carrying on", enabled: false)
            for b in kept.prefix(4) {
                item(menu, "    \(b.title) · \(b.progress) · \(Self.when(b.lastUsed))") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { app.resumeLesson(b.id) }   // once the menu has closed
                }
            }
            separator(menu)
        }
        item(menu, "Add files…") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { app.addFiles() }
        }
        separator(menu)

        // One line on how things stand; "Fix…" when something needs the user.
        let status = app.connectionLine()
        if status.ok {
            item(menu, "● " + status.text, enabled: false)
        } else {
            item(menu, "○ " + status.text + " · Fix…") { app.setup.show() }
        }
        separator(menu)
        // Only what's used every day; everything else is in Settings.
        item(menu, "Report a problem…") { ReportProblem.open() }
        item(menu, "Settings…") { app.settingsScreen.show() }
        item(menu, "Quit Navi") { app.quit() }

        guard !buildOnly else { return }
        var p = POINT()
        GetCursorPos(&p)
        // The menu only closes on a click elsewhere if its owner is in front (a tray quirk).
        SetForegroundWindow(hwnd)
        // The choice comes back as WM_COMMAND (Swift reads TrackPopupMenu's result as a Bool).
        _ = TrackPopupMenu(menu, UINT(TPM_RIGHTBUTTON), p.x, p.y, 0, hwnd, nil)
        PostMessageW(hwnd, UINT(WM_NULL), 0, 0)
    }

    /// "Add practical3.pdf to…": each kept lesson, then this conversation; by the pointer.
    func chooseWhere(_ paths: [String], kept: [Bookmark]) {
        guard let app, let hwnd, let menu = CreatePopupMenu() else { return }
        defer { DestroyMenu(menu) }
        actions = [:]
        nextID = 100
        titles = []
        item(menu, "Add \(Tutor.filesInWords(paths)) to…", enabled: false)
        for b in kept.prefix(6) { item(menu, "    \(b.title) · \(b.progress)") { app.attach(paths, to: .kept(b.id)) } }
        separator(menu)
        item(menu, "This conversation") { app.attach(paths, to: .current) }
        var p = POINT()
        GetCursorPos(&p)
        SetForegroundWindow(hwnd)
        _ = TrackPopupMenu(menu, UINT(TPM_RIGHTBUTTON), p.x, p.y, 0, hwnd, nil)
        PostMessageW(hwnd, UINT(WM_NULL), 0, 0)
    }

    /// "today", "yesterday", "Tuesday" or "3 Nov", for the Carrying on items.
    static func when(_ d: Date, now: Date = Date()) -> String {
        let cal = Calendar.current
        if cal.isDate(d, inSameDayAs: now) { return "today" }
        if let y = cal.date(byAdding: .day, value: -1, to: now), cal.isDate(d, inSameDayAs: y) { return "yesterday" }
        let f = DateFormatter()
        f.dateFormat = now.timeIntervalSince(d) < 6 * 86_400 ? "EEEE" : "d MMM"
        return f.string(from: d)
    }

    // MARK: The owl as an icon

    /// The owl's sprite at 2 px a pixel, centred on a 32 × 32 icon.
    static func owlIcon() -> HICON? {
        let size: Int32 = 32
        var header = BITMAPV5HEADER()
        header.bV5Size = DWORD(MemoryLayout<BITMAPV5HEADER>.size)
        header.bV5Width = size
        header.bV5Height = -size   // top-down
        header.bV5Planes = 1
        header.bV5BitCount = 32
        header.bV5Compression = DWORD(BI_BITFIELDS)
        header.bV5RedMask = 0x00FF_0000
        header.bV5GreenMask = 0x0000_FF00
        header.bV5BlueMask = 0x0000_00FF
        header.bV5AlphaMask = 0xFF00_0000
        var bits: UnsafeMutableRawPointer?
        let dc = GetDC(nil)
        defer { ReleaseDC(nil, dc) }
        let colour = withUnsafePointer(to: &header) {
            $0.withMemoryRebound(to: BITMAPINFO.self, capacity: 1) { CreateDIBSection(dc, $0, UINT(DIB_RGB_COLORS), &bits, nil, 0) }
        }
        guard let colour, let bits else { return nil }
        let px = bits.bindMemory(to: UInt32.self, capacity: Int(size * size))
        for i in 0..<Int(size * size) { px[i] = 0 }
        let frame = Owl.frame(.idle, at: 0, still: true)
        let ox = (Int(size) - 12 * 2) / 2, oy = (Int(size) - 11 * 2) / 2
        for (r, line) in frame.grid.enumerated() {
            for (c, ch) in line.enumerated() where ch != "." {
                guard let col = Owl.colours[ch]?.components else { continue }
                let v = UInt32(255) << 24 | UInt32(col.r * 255) << 16 | UInt32(col.g * 255) << 8 | UInt32(col.b * 255)
                for dy in 0..<2 { for dx in 0..<2 { px[(oy + r * 2 + dy) * Int(size) + ox + c * 2 + dx] = v } }
            }
        }
        let mask = CreateBitmap(size, size, 1, 1, nil)
        defer { DeleteObject(colour); DeleteObject(mask) }
        var info = ICONINFO(fIcon: true, xHotspot: 0, yHotspot: 0, hbmMask: mask, hbmColor: colour)
        return CreateIconIndirect(&info)
    }
}

/// Opening at login: the package's startup task when Navi is installed as an MSIX,
/// otherwise the user's Run key. It's switched on once setup has finished, and only
/// for the installed app (a build anywhere else would point at a path that goes away);
/// after that it's the user's choice, in Settings or in Windows Settings › Apps › Startup.
enum LoginItem {
    private static let key: [WCHAR] = Array(#"Software\Microsoft\Windows\CurrentVersion\Run"#.utf16) + [0]
    private static let name: [WCHAR] = Array("Navi".utf16) + [0]
    private static let task: [UInt16] = Array("NaviStartup".utf16) + [0]
    static var isPackaged: Bool { nw_is_packaged() == 1 }

    static var isOn: Bool {
        if isPackaged { return [2, 4].contains(nw_startup_state(task)) }
        var size: DWORD = 0
        return RegGetValueW(HKEY_CURRENT_USER, key, name, DWORD(RRF_RT_REG_SZ), nil, nil, &size) == ERROR_SUCCESS
    }

    /// Why Windows won't let Navi switch it on, if it won't: the user turned it off in
    /// Startup settings (only they can turn it back on there), or a policy did.
    static var blocked: String? {
        guard isPackaged else { return nil }
        switch nw_startup_state(task) {
        case 1: return "Turned off in Windows Settings › Apps › Startup: switch it on there"
        case 3: return "Turned off by your organisation"
        default: return nil
        }
    }

    /// Switches it on or off; true only if it now is what was asked.
    @discardableResult
    static func set(_ on: Bool) -> Bool {
        if isPackaged {
            let state = nw_startup_set(task, on ? 1 : 0)
            if on && [1, 3].contains(state) { trace("Open at login: \(blocked ?? "Windows didn't allow it").") }
        } else if on {
            let command = Array("\"\(CommandLine.arguments[0])\"".utf16) + [0]
            _ = command.withUnsafeBytes { raw in
                RegSetKeyValueW(HKEY_CURRENT_USER, key, name, DWORD(REG_SZ), raw.baseAddress, DWORD(raw.count))
            }
        } else {
            _ = RegDeleteKeyValueW(HKEY_CURRENT_USER, key, name)
        }
        trace("Open at login: \(isOn ? "on" : "off")")
        return isOn == on
    }

    /// At launch: catches a setup that finished before (it never switches on by itself).
    static func setUpOnce() {
        guard UserDefaults.standard.bool(forKey: "setupGuideFinished") else { return }
        switchOnOnce()
    }

    /// Setup reached its last step: open at login comes on, once, and Send to › Navi is added.
    static func setupFinished() {
        UserDefaults.standard.set(true, forKey: "setupGuideFinished")
        switchOnOnce()
        Files.keepSendTo()
    }

    /// Only the installed app registers: a build from .build or a copied exe never does.
    private static func switchOnOnce() {
        let d = UserDefaults.standard
        guard isPackaged, !d.bool(forKey: "loginItemSetUp") else { return }
        d.set(true, forKey: "loginItemSetUp")
        set(true)
    }
}

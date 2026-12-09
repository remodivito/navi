import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// The app in front, through UI Automation (Shell.UIReader), the twin of the
/// Mac's MacUIReader. An app's "bundle id" here is its exe's file name
/// ("chrome.exe"), and its name the exe's description ("Google Chrome").
final class WinUIReader: Shell.UIReader {
    private let queue = DispatchQueue(label: "navi.uia", attributes: .concurrent)

    // MARK: Apps

    func frontApp() -> Shell.AppInfo? { frontmostPID().map(Self.info) }

    func frontmostPID() -> Int32? {
        guard let w = GetForegroundWindow() else { return nil }
        var pid: DWORD = 0
        GetWindowThreadProcessId(w, &pid)
        return pid == 0 || pid == GetCurrentProcessId() ? nil : Int32(pid)
    }

    func bundleID(of pid: Int32) -> String? { Self.exePath(pid).map { ($0 as NSString).lastPathComponent.lowercased() } }

    static func info(_ pid: Int32) -> Shell.AppInfo {
        let path = exePath(pid)
        let exe = path.map { ($0 as NSString).lastPathComponent }
        return Shell.AppInfo(bundleID: exe?.lowercased(), name: path.flatMap(description) ?? exe.map { ($0 as NSString).deletingPathExtension }, pid: pid)
    }

    static func exePath(_ pid: Int32) -> String? {
        guard let h = OpenProcess(DWORD(PROCESS_QUERY_LIMITED_INFORMATION), false, DWORD(pid)) else { return nil }
        defer { CloseHandle(h) }
        var buffer = [WCHAR](repeating: 0, count: 1024)
        var size = DWORD(buffer.count)
        guard QueryFullProcessImageNameW(h, 0, &buffer, &size) else { return nil }
        return String(decoding: buffer[0..<Int(size)], as: UTF16.self)
    }

    /// The exe's FileDescription ("Google Chrome"), from its version resource.
    static func description(_ path: String) -> String? { versionString(path, "FileDescription") }

    /// The app's version ("16.0.18129"), for tagging what Navi learns in it: the exe's ProductVersion.
    func version(of app: Shell.AppInfo?) -> String? {
        guard let pid = app?.pid, let path = Self.exePath(pid) else { return nil }
        return Self.versionString(path, "ProductVersion")
    }

    /// One string from the exe's version resource, in its first language.
    static func versionString(_ path: String, _ name: String) -> String? {
        let wide = Array(path.utf16) + [0]
        var handle: DWORD = 0
        let size = GetFileVersionInfoSizeW(wide, &handle)
        guard size > 0 else { return nil }
        var data = [UInt8](repeating: 0, count: Int(size))
        guard GetFileVersionInfoW(wide, 0, size, &data) else { return nil }
        // The first language and code page, then the string.
        var ptr: UnsafeMutableRawPointer?
        var len: UINT = 0
        let translation = Array(#"\VarFileInfo\Translation"#.utf16) + [0]
        guard VerQueryValueW(data, translation, &ptr, &len), let ptr, len >= 4 else { return nil }
        let lang = ptr.load(as: UInt16.self), page = ptr.load(fromByteOffset: 2, as: UInt16.self)
        let key = String(format: #"\StringFileInfo\%04x%04x\"#, lang, page) + name
        var value: UnsafeMutableRawPointer?
        guard VerQueryValueW(data, Array(key.utf16) + [0], &value, &len), let value, len > 1 else { return nil }
        let text = String(decodingCString: value.assumingMemoryBound(to: WCHAR.self), as: UTF16.self)
        return text.trimmingCharacters(in: .whitespaces).isEmpty ? nil : text
    }

    static let browsers = ["chrome.exe", "msedge.exe", "firefox.exe", "brave.exe", "opera.exe", "vivaldi.exe", "arc.exe", "comet.exe"]

    func isBrowser(_ app: Shell.AppInfo?) -> Bool { Self.browsers.contains(app?.bundleID ?? "") }

    /// Windows gives no portable "loading" flag; the engine's settle wait covers it.
    func pageLoading(pid: Int32) async -> Bool { false }

    /// Whether `words` are on that display now, read with Windows' on-device text recognition
    /// (as the Mac's Vision): case and punctuation don't count, and nil if it can't tell.
    func screenShows(_ words: String, on screen: ScreenID) async -> Bool? {
        let wanted = Self.normalised(words)
        guard !wanted.isEmpty, let text = await screenText(on: screen) else { return nil }
        return text.split(separator: "\n").contains { Self.normalised(String($0)).contains(wanted) }
    }

    /// The words on that display now, a line per recognised line; nil if it can't tell.
    func screenText(on screen: ScreenID) async -> String? {
        guard let monitor = Displays.current().first(where: { $0.id == screen })?.monitor else { return nil }
        return await withCheckedContinuation { done in
            queue.async {
                guard var image = Capture.pixels(monitor) else { return done.resume(returning: nil) }
                defer { nw_image_free(&image) }
                var out = [UInt16](repeating: 0, count: 32_768)
                guard nw_ocr(&image, &out, Int32(out.count)) == 0 else { return done.resume(returning: nil) }
                done.resume(returning: String(decodingCString: out, as: UTF16.self))
            }
        }
    }

    static func normalised(_ s: String) -> String {
        s.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }.joined(separator: " ")
    }

    func activate(pid: Int32) {
        guard let w = Self.mainWindow(of: pid) else { return }
        if IsIconic(w) { ShowWindow(w, SW_RESTORE) }
        // Windows only lets the app in front hand over the foreground; a tap of Alt
        // (no key Navi otherwise sends) counts as our input, as other tools do.
        if !SetForegroundWindow(w) {
            var inputs = [INPUT(), INPUT()]
            for i in 0..<2 {
                inputs[i].type = DWORD(INPUT_KEYBOARD)
                inputs[i].ki = KEYBDINPUT(wVk: WORD(VK_MENU), wScan: 0, dwFlags: DWORD(i == 1 ? KEYEVENTF_KEYUP : 0), time: 0, dwExtraInfo: 0)
            }
            _ = SendInput(2, &inputs, Int32(MemoryLayout<INPUT>.size))
            _ = SetForegroundWindow(w)
        }
    }

    static func mainWindow(of pid: Int32) -> HWND? {
        var found: (pid: Int32, hwnd: HWND?) = (pid, nil)
        withUnsafeMutablePointer(to: &found) { box in
            _ = EnumWindows({ hwnd, data in
                let box = UnsafeMutablePointer<(pid: Int32, hwnd: HWND?)>(bitPattern: UInt(data))!
                var owner: DWORD = 0
                GetWindowThreadProcessId(hwnd, &owner)
                if Int32(owner) == box.pointee.pid, IsWindowVisible(hwnd), GetWindow(hwnd, UINT(GW_OWNER)) == nil {
                    box.pointee.hwnd = hwnd
                    return false
                }
                return true
            }, LPARAM(Int(bitPattern: box)))
        }
        return found.hwnd
    }

    // MARK: Windows under the pointer

    func windowOwner(at p: CGPoint) -> Int32? {
        guard let d = Displays.display(at: p, in: Displays.current()) else { return nil }
        let px = Displays.pixel(p, on: d)
        guard let hit = WindowFromPoint(POINT(x: Int32(px.x), y: Int32(px.y))), let root = GetAncestor(hit, UINT(GA_ROOT)) else { return nil }
        var pid: DWORD = 0
        GetWindowThreadProcessId(root, &pid)
        return pid == 0 || pid == GetCurrentProcessId() ? nil : Int32(pid)
    }

    // MARK: Context

    func context(for app: Shell.AppInfo?) async -> (text: String?, host: String?) {
        guard let app, !passwordFieldFocused else { return (nil, nil) }
        warm()   // ready for marks once Claude replies
        let pid = app.pid
        DispatchQueue.main.async { WindowWatch.shared.follow(pid: pid) }
        let browser = isBrowser(app)
        return await withCheckedContinuation { done in
            queue.async {
                var lines = ["Frontmost app: \(app.name ?? "unknown")"]
                var host: String?
                if let w = GetForegroundWindow() {
                    var title = [WCHAR](repeating: 0, count: 512)
                    let n = GetWindowTextW(w, &title, Int32(title.count))
                    if n > 0 { lines.append("Window title: \(String(decoding: title[0..<Int(n)], as: UTF16.self))") }
                    if browser {
                        var address = [UInt16](repeating: 0, count: 2048)
                        if nw_uia_address(UnsafeMutableRawPointer(w), &address, Int32(address.count)) == 1 {
                            let url = String(decodingCString: address, as: UTF16.self)
                            if !url.isEmpty {
                                lines.append("Page URL: \(url)")
                                host = URL(string: url.contains("://") ? url : "https://" + url)?.host
                            }
                        }
                    }
                }
                var password: Int32 = 0
                var selected = [UInt16](repeating: 0, count: 2048)
                if nw_uia_focused(&password, &selected, Int32(selected.count)) == 1, password == 0 {
                    let s = String(decodingCString: selected, as: UTF16.self)
                    if !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { lines.append("Selected text:\n\"\"\"\n\(s.prefix(2000))\n\"\"\"") }
                }
                done.resume(returning: (lines.joined(separator: "\n"), host))
            }
        }
    }

    // MARK: Snapping

    /// UI Automation control types as the Mac's AX roles, so the shared SnapRule decides.
    static let roles: [Int32: String] = [
        50000: "AXButton", 50002: "AXCheckBox", 50013: "AXRadioButton", 50031: "AXPopUpButton", 50011: "AXMenuItem",
        50010: "AXMenuBar", 50009: "AXMenu", 50004: "AXTextField", 50003: "AXComboBox", 50015: "AXSlider", 50005: "AXLink",
        50006: "AXImage", 50029: "AXCell", 50019: "AXTab", 50018: "AXTabGroup", 50016: "AXIncrementor", 50020: "AXStaticText",
        50007: "AXRow", 50024: "AXRow", 50001: "AXStaticText", 50021: "AXToolbar", 50026: "AXGroup", 50033: "AXGroup",
        50037: "AXGroup", 50035: "AXButton", 50034: "AXGroup", 50014: "AXScrollBar", 50017: "AXGroup", 50012: "AXProgressIndicator",
        // Containers, which end a climb and are never the thing itself.
        50032: "AXWindow", 50030: "AXWebArea", 50008: "AXList", 50036: "AXTable", 50028: "AXTable", 50023: "AXOutline",
    ]

    static func role(_ e: NWElement) -> String { roles[e.controlType] ?? "AXUnknown" }

    static func named(_ e: NWElement) -> Bool {
        var e = e
        let name = withUnsafeBytes(of: &e.name) { String(decodingCString: $0.bindMemory(to: UInt16.self).baseAddress!, as: UTF16.self) }
        return SnapRule.hasName([name])
    }

    static func frame(_ e: NWElement, on d: Display) -> CGRect {
        let tl = Displays.point(Double(e.left), Double(e.top), on: d), br = Displays.point(Double(e.right), Double(e.bottom), on: d)
        return CGRect(x: tl.x, y: br.y, width: br.x - tl.x, height: tl.y - br.y)
    }

    /// The control under `p` to outline, as the Mac's `AX.snap`: up from what's hit to the
    /// first named control (or anything pressable that isn't a container); if something
    /// invisible lies on top, the control under it, by a search down from the window.
    func snap(_ p: CGPoint, on screen: ScreenID, app: Shell.AppInfo?) async -> CGRect? {
        guard let d = Displays.current().first(where: { $0.id == screen }) else { return nil }
        let px = Displays.pixel(p, on: d)
        let area = d.points.width * d.points.height
        return await withCheckedContinuation { done in
            queue.async {
                var chain = [NWElement](repeating: NWElement(), count: SnapRule.maxClimb)
                let n = Int(nw_uia_chain(Int32(px.x), Int32(px.y), &chain, Int32(chain.count)))
                guard n > 0 else { return done.resume(returning: nil) }
                for (i, e) in chain.prefix(n).enumerated() {
                    let role = Self.role(e)
                    guard SnapRule.climbsPast(role) else { break }
                    let frame = Self.frame(e, on: d)
                    if SnapRule.isSnappable(role: role, pressable: e.pressable != 0, frame: frame, screenArea: area) {
                        // An empty field has no name and is still a field (QGIS's empty Value box).
                        if Self.named(e) || SnapRule.mayBeEmpty(role) {
                            // The edit field inside a combo box is the combo box, arrow and all.
                            if role == "AXTextField", i + 1 < n, Self.role(chain[i + 1]) == "AXComboBox" {
                                return done.resume(returning: Self.frame(chain[i + 1], on: d))
                            }
                            return done.resume(returning: frame)
                        }
                        break   // something invisible on top: look under it
                    }
                }
                var seen = [NWElement](repeating: NWElement(), count: SnapRule.searchLimit)
                let m = Int(nw_uia_under(Int32(px.x), Int32(px.y), &seen, Int32(seen.count), Int32(SnapRule.searchBudget * 1000)))
                let found = seen.prefix(m).map { e in
                    SnapRule.Seen(role: Self.role(e), frame: Self.frame(e, on: d), named: Self.named(e), pressable: e.pressable != 0)
                }
                done.resume(returning: SnapRule.underneath(found, at: p, screenArea: area))
            }
        }
    }

    // MARK: Menus

    /// The menus last read from each app, so a question never waits on a slow one.
    private static let menuLock = NSLock()
    nonisolated(unsafe) private static var menuCache: [Int32: [MenuKeys.Item]] = [:]

    func menus(for app: Shell.AppInfo?) async -> [MenuKeys.Item]? {
        guard let pid = app?.pid else { return nil }
        return await withCheckedContinuation { done in queue.async { done.resume(returning: Self.menus(pid: pid)) } }
    }

    /// Reads the app's menus in the background when it comes forward, so a question only re-reads.
    func warmMenus(pid: Int32) { queue.async { _ = Self.menus(pid: pid) } }

    /// The app's menu items with their real shortcuts, falling back to the last full read.
    /// Classic Win32 menus only (`GetMenu`): ribbons and apps that draw their own menus
    /// (Qt, WinUI) give nothing, and their replies go unchecked, as on a Mac app with no menus.
    static func menus(pid: Int32) -> [MenuKeys.Item]? {
        let t0 = Date()
        let read = readMenus(pid: pid)
        menuLock.lock(); defer { menuLock.unlock() }
        if let read, !read.partial, !read.items.isEmpty { menuCache[pid] = read.items }
        let out = (read?.partial == false && read?.items.isEmpty == false ? read?.items : nil) ?? menuCache[pid] ?? read?.items
        trace(String(format: "Menus: %d items in %.0f ms%@", out?.count ?? 0, Date().timeIntervalSince(t0) * 1000,
                     read == nil ? " (no menu bar)" : read!.partial ? " (partial)" : ""))
        return out
    }

    /// Submenus that hold the user's documents or windows, not the app's commands.
    static let privateMenus: Set<String> = ["Open Recent", "Recent Files", "Recent Projects", "Recent", "Window", "Windows"]

    /// The menu bar's items, within limits so a huge or hung app can't stall: 3000 items, 0.4 s, 7 levels.
    private static func readMenus(pid: Int32) -> (items: [MenuKeys.Item], partial: Bool)? {
        guard let w = WindowWatch.frontWindow(of: pid), let bar = GetMenu(w), GetMenuItemCount(bar) > 0 else { return nil }
        let deadline = Date().addingTimeInterval(0.4)
        var items: [MenuKeys.Item] = []
        var seen = 0, partial = false
        func walk(_ menu: HMENU, _ path: [String], _ depth: Int) {
            let n = GetMenuItemCount(menu)
            guard n > 0, depth < 7 else { return }
            for i in 0..<n {
                guard !partial else { return }
                seen += 1
                if seen > 3000 || Date() > deadline { partial = true; return }
                var buf = [WCHAR](repeating: 0, count: 256)
                let len = GetMenuStringW(menu, UINT(i), &buf, Int32(buf.count), UINT(MF_BYPOSITION))
                guard len > 0 else { continue }   // a separator, or an item the app draws itself
                let parts = String(decoding: buf[0..<Int(len)], as: UTF16.self).split(separator: "\t", maxSplits: 1).map(String.init)
                let title = menuTitle(parts[0])
                // Recent files ("1 C:\…\Report.docx") and window lists are the user's, not the app's.
                if title.isEmpty || privateMenus.contains(MenuKeys.clean(title)) || title.contains(":\\") { continue }
                let here = path + [title]
                if let sub = GetSubMenu(menu, i) {
                    walk(sub, here, depth + 1)
                } else {
                    items.append(MenuKeys.Item(path: here, chord: parts.count > 1 ? chord(parts[1]) : nil))
                }
            }
        }
        walk(bar, [], 0)
        return (items, partial)
    }

    /// A menu title without its access-key marks: "&Save As…" is "Save As…", "Tom && Jerry" is "Tom & Jerry".
    static func menuTitle(_ raw: String) -> String {
        raw.replacingOccurrences(of: "&&", with: "\u{1}").replacingOccurrences(of: "&", with: "")
            .replacingOccurrences(of: "\u{1}", with: "&").trimmingCharacters(in: .whitespaces)
    }

    /// A shortcut as Windows menus write it ("Ctrl+Shift+S", "Alt+F4", "F7"), never with ⌘.
    static func chord(_ text: String) -> MenuKeys.Chord? {
        let parts = text.trimmingCharacters(in: .whitespaces).split(separator: "+").map { $0.trimmingCharacters(in: .whitespaces) }
        guard let key = parts.last, !key.isEmpty else { return nil }
        var mods: MenuKeys.Chord.Mods = []
        for m in parts.dropLast() {
            switch m.lowercased() {
            case "ctrl", "control", "strg": mods.insert(.control)
            case "alt": mods.insert(.option)
            case "shift", "umschalt": mods.insert(.shift)
            default: return nil
            }
        }
        let named = ["del": "Delete", "ins": "Insert", "pgup": "PageUp", "pgdn": "PageDown", "plus": "+", "minus": "-"]
        return MenuKeys.Chord(mods, named[key.lowercased()] ?? key)
    }

    /// Where `path[depth]` is now: the menu-bar item for depth 0, then an item of an open
    /// menu; nil while its menu is closed. UI Automation, so it works for any app's menus.
    func menuItem(_ path: [String], depth: Int, app: Shell.AppInfo?) async -> Shell.MenuSpot? {
        guard let pid = app?.pid, depth < path.count, let w = WindowWatch.frontWindow(of: pid) else { return nil }
        let name = Array(MenuKeys.clean(Self.menuTitle(path[depth])).utf16) + [0]
        let raw = UnsafeMutableRawPointer(w)
        let found: CGRect? = await withCheckedContinuation { done in
            queue.async {
                var e = NWElement()
                guard nw_uia_menu_item(raw, name, depth == 0 ? 1 : 0, &e) == 1 else { return done.resume(returning: nil) }
                let displays = Displays.current()
                guard let d = displays.first(where: { e.left >= $0.pixels.left && e.left < $0.pixels.right && e.top >= $0.pixels.top && e.top < $0.pixels.bottom })
                else { return done.resume(returning: nil) }
                done.resume(returning: Self.frame(e, on: d))
            }
        }
        guard let found, found.width > 1, found.height > 1 else { return nil }
        // A full-screen window hides no menu bar on Windows: the bar is part of the window.
        return Shell.MenuSpot(frame: found, barHidden: false)
    }

    // MARK: Lists and lines

    /// Where `item` of an open list is now (global points), `control` being the drop-down that
    /// opens it; nil while the list is closed. UI Automation first: rows within reach of the
    /// control (its width at least 200 pt either side, 800 pt above and below), short, and not
    /// the control itself showing its choice (`SnapRule.overControl`), named exactly, else by the
    /// start of one word (`SnapRule.sameWord`). Then the words read off the screen, for a list
    /// the app doesn't expose; the row they sit in runs the list's width, which is the control's.
    func listItem(_ item: String, near control: CGRect, on screen: ScreenID, app: Shell.AppInfo?) async -> Shell.MenuSpot? {
        guard let pid = app?.pid, let d = Displays.current().first(where: { $0.id == screen }) else { return nil }
        let want = MenuKeys.clean(Self.menuTitle(item)).lowercased()
        let reach = control.insetBy(dx: -max(control.width, 200), dy: -800)
        let tl = Displays.pixel(CGPoint(x: reach.minX, y: reach.maxY), on: d), br = Displays.pixel(CGPoint(x: reach.maxX, y: reach.minY), on: d)
        let rows: [(name: String, frame: CGRect)] = await withCheckedContinuation { done in
            queue.async {
                var found = [NWElement](repeating: NWElement(), count: 600)
                let n = Int(nw_uia_list_rows(pid, Int32(tl.x), Int32(tl.y), Int32(br.x), Int32(br.y), &found, Int32(found.count), 200))
                done.resume(returning: found.prefix(n).map { e in
                    var e = e
                    let name = withUnsafeBytes(of: &e.name) { String(decodingCString: $0.bindMemory(to: UInt16.self).baseAddress!, as: UTF16.self) }
                    return (name, Self.frame(e, on: d))
                })
            }
        }
        let fits = rows.filter { $0.frame.height <= 60 && !SnapRule.overControl($0.frame, control) }
        let cleaned = fits.map { (MenuKeys.clean(Self.menuTitle($0.name)).lowercased(), $0.frame) }
        if let hit = cleaned.first(where: { $0.0 == want }) ?? cleaned.first(where: { SnapRule.sameWord($0.0, want) }) {
            return Shell.MenuSpot(frame: hit.1)
        }
        guard let word = await Capture.find(item, on: screen, near: control) else { return nil }
        let x = min(word.minX, control.minX) - 4, height = max(word.height + 10, 20)
        return Shell.MenuSpot(frame: CGRect(x: x, y: word.midY - height / 2, width: max(word.maxX, control.maxX) + 4 - x, height: height))
    }

    /// Where `words` are written on `screen` on a line level with `box` (global points), read
    /// off the screen: a target the app doesn't report (QGIS's layer rows).
    func textLine(_ words: String, near box: CGRect, on screen: ScreenID) async -> CGRect? {
        await Capture.line(words, on: screen, level: box)
    }

    /// Every line of text on `screen` that crosses `box` (global points), read off the screen:
    /// a line drawn under words settles under their line.
    func textLines(across box: CGRect, on screen: ScreenID) async -> [CGRect] {
        await Capture.lines(across: box, on: screen)
    }

    /// Whether a window of `pid` can be seen on that display (two apps side by side: a step
    /// waits while its app is in sight). The shared rule over the windows on screen.
    func showing(_ pid: Int32, on screen: ScreenID) -> Bool? {
        guard let d = Displays.current().first(where: { $0.id == screen }) else { return nil }
        return Self.showing(pid, on: d, windows: NaviApp.onScreenWindows(), own: Int32(GetCurrentProcessId()))
    }

    /// `windows` are topmost first, in physical pixels, as the display's `pixels` are. Navi's
    /// own panels are left out: they sit over every app and hide none of them.
    static func showing(_ pid: Int32, on d: Display, windows: [Tutor.ScreenWindow], own: Int32) -> Bool {
        let area = CGRect(x: Double(d.pixels.left), y: Double(d.pixels.top),
                          width: Double(d.pixels.right - d.pixels.left), height: Double(d.pixels.bottom - d.pixels.top))
        return Tutor.isShowing(pid, within: area, in: windows.filter { $0.pid != own })
    }

    /// The topmost window over `p` (global points) that could be a dialog over a step: not
    /// Navi's, at least 80×40 (`Tutor.windowOver`), from the visible windows in z-order.
    func windowOver(_ p: CGPoint) -> Tutor.ScreenWindow? {
        guard let d = Displays.display(at: p, in: Displays.current()) else { return nil }
        let px = Displays.pixel(p, on: d)
        return Tutor.windowOver(CGPoint(x: px.x, y: px.y), in: NaviApp.onScreenWindows(), ownPID: Int32(GetCurrentProcessId()))
    }

    /// Opens the line to the front app while Claude is thinking (the Mac's `AX.warm`).
    func warm() {
        guard let w = GetForegroundWindow() else { return }
        let raw = UnsafeMutableRawPointer(w)
        queue.async { nw_uia_warm(raw) }
    }

    // MARK: Typing and passwords

    /// Types into the focused field (after a click at `p`, if given) as Unicode key
    /// presses; nil on success, else why not.
    func insert(_ text: String, at p: CGPoint?, app: Shell.AppInfo?) -> String? {
        if passwordFieldFocused { return "Navi doesn't type into password fields." }
        if let pid = app?.pid { activate(pid: pid) }
        var inputs: [INPUT] = []
        for unit in text.utf16 {
            for up in [false, true] {
                var i = INPUT()
                i.type = DWORD(INPUT_KEYBOARD)
                i.ki = KEYBDINPUT(wVk: 0, wScan: unit, dwFlags: DWORD(KEYEVENTF_UNICODE) | (up ? DWORD(KEYEVENTF_KEYUP) : 0), time: 0, dwExtraInfo: 0)
                inputs.append(i)
            }
        }
        let sent = SendInput(UINT(inputs.count), &inputs, Int32(MemoryLayout<INPUT>.size))
        return sent == UINT(inputs.count) ? nil : "Windows didn't let Navi type there."
    }

    var passwordFieldFocused: Bool {
        var password: Int32 = 0
        _ = nw_uia_focused(&password, nil, 0)
        return password == 1
    }
}

import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// The Windows shell's own checks (`NaviWin --check`), after the core's:
/// the tap trigger on injected keys, a Credential Manager round trip with a
/// throwaway value, and finding Claude Code. Nothing is drawn.
enum Checks {
    static func run() -> Int32 {
        _ = SetProcessDpiAwarenessContext(perMonitorAwareV2)
        var passed = 0, failed = 0
        func check(_ name: String, _ ok: Bool) {
            print("\(ok ? "PASS" : "FAIL") \(name)")
            if ok { passed += 1 } else { failed += 1 }
        }
        CoreSelfTest.run(check)
        tapChecks(check)
        keyChoiceChecks(check)
        savedChecks(check)
        inputChecks(check)
        errandChecks(check)
        keptChecks(check)
        restChecks(check)
        readingChecks(check)
        sideChecks(check)
        signInChecks(check)
        menuChecks(check)
        fadeChecks(check)
        calmChecks(check)
        escChecks(check)
        displayChecks(check)
        let some = try? Capture.gather([{ 1 }, { throw CaptureError.noScreens }, { 3 }])
        var none: Error?
        do { _ = try Capture.gather([{ () throws -> Int in throw CaptureError.failed(-5) }]) } catch { none = error }
        check("one display failing doesn't fail the capture; all failing does (M45)", some == [1, 3] && none != nil)
        // Connect Claude's sign-in runner: a token printed in the pseudo-console comes back whole.
        let fake = "sk-ant-oat01-" + String(repeating: "Ab3_", count: 24)
        var got: Result<String, SignIn.Failure>?
        // As setup-token prints it: the token, then "Store this token securely" a line or two on.
        SignInRun.capture("cmd.exe /c echo Visit the browser to sign in. && echo " + fake + " && echo Store this token securely. && ping -n 2 127.0.0.1 >nul",
                          environment: nil, timeout: 10) { got = $0 }
        let until = Date().addingTimeInterval(12)
        while got == nil, Date() < until { pump(0.05) }
        if case .success(let t)? = got { check("Connect Claude's sign-in reads the token from a pseudo-console, whole, with nothing glued on (\(t.count) of \(fake.count))", t == fake) }
        else { check("Connect Claude's sign-in reads the token from a pseudo-console, whole (\(String(describing: got)))", false) }
        var got2: Result<String, SignIn.Failure>?
        SignInRun.capture("cmd.exe /c echo " + fake + " && echo. && echo Store this token securely.", environment: nil, timeout: 10) { got2 = $0 }
        let until2 = Date().addingTimeInterval(12)
        while got2 == nil, Date() < until2 { pump(0.05) }
        if case .success(let t)? = got2 { check("…and with a blank line before Store this (\(t.count) of \(fake.count))", t == fake) }
        else { check("…and with a blank line before Store this (\(String(describing: got2)))", false) }
        check("a sign-in Claude refuses isn't kept; one it answers with, or no answer for another reason, is",
              !ConnectClaude.accepted(exit: 1, output: "API Error: 401 {\"type\":\"error\",\"error\":{\"type\":\"authentication_error\",\"message\":\"OAuth access token is invalid\"}}")
                && !ConnectClaude.accepted(exit: 1, output: "Invalid API key · Please run /login")
                && ConnectClaude.accepted(exit: 0, output: "ok") && ConnectClaude.accepted(exit: 1, output: "getaddrinfo ENOTFOUND api.anthropic.com"))
        check("only Anthropic's installer is run: https from claude.ai, the script that fetches from its release server",
              ConnectClaude.isInstaller(Data("x https://downloads.claude.ai/claude-code-releases Get-FileHash".utf8), from: URL(string: "https://downloads.claude.ai/install.ps1"))
              && !ConnectClaude.isInstaller(Data("x https://downloads.claude.ai/claude-code-releases Get-FileHash".utf8), from: URL(string: "https://evil.example/install.ps1"))
              && !ConnectClaude.isInstaller(Data("Write-Output hi".utf8), from: URL(string: "https://claude.ai/install.ps1"))
              && !ConnectClaude.isInstaller(Data("x https://downloads.claude.ai/claude-code-releases Get-FileHash".utf8), from: URL(string: "http://claude.ai/install.ps1")))
        check("a keep that failed says so, naming what to change (M43)",
              WinErrands.couldNotKeep(.remind, WinErrands.notificationsOff).hasPrefix("COULDN'T SET THE REMINDER · TURN ON NAVI'S NOTIFICATIONS")
              && WinErrands.couldNotKeep(.note, "x") == "COULDN'T SAVE THE NOTE · X")
        check("screens grabbed when typing began are used for 90 s, then fresh ones are taken (M38)",
              NaviApp.stillFresh(Date().addingTimeInterval(-30)) && !NaviApp.stillFresh(Date().addingTimeInterval(-120)))
        secretChecks(check)
        claudeChecks(check)
        captureChecks(check)
        MarkChecks.run(check)
        print("\(passed) PASS, \(failed) FAIL")
        return failed == 0 ? 0 : 1
    }

    // MARK: Capture

    private static func captureChecks(_ check: (String, Bool) -> Void) {
        check("Claude gets 1568 DIPs on the long edge at most", Capture.outputSize(width: 2560, height: 1600, scale: 1.5) == (1568, 980))
        check("a small screen isn't scaled up", Capture.outputSize(width: 1280, height: 800, scale: 1) == (1280, 800))
        layoutChecks(check)
        guard nw_init() == 0 else { return check("graphics devices for capture", false) }
        check("Windows Graphics Capture is available", nw_capture_supported() == 1)
        let screens = WinScreens()
        let started = nw_now()
        let shots: [any Shell.Screenshot] = wait { (try? await screens.captureAll()) ?? [] } ?? []
        let ms = Int((nw_now() - started) * 1000)
        let jpegs = !shots.isEmpty && shots.allSatisfy { ($0.jpeg() ?? Data()).starts(with: [0xFF, 0xD8]) && ($0.jpeg()?.count ?? 0) > 1000 }
        check("every screen captures to a JPEG, off the main thread (\(shots.count) in \(ms) ms: "
              + shots.map { "\(Int($0.pixelSize.width))×\(Int($0.pixelSize.height)), \(($0.jpeg()?.count ?? 0) / 1024) KB" }.joined(separator: "; ") + ")", jpegs)
        check("exactly one screen has the cursor, and it's the one under the pointer",
              shots.filter(\.hasCursor).count == 1 && shots.first(where: \.hasCursor)?.screenID == screens.screenUnderPointer())
        if let s = shots.first, let frame = screens.frame(of: s.screenID) {
            let mid = CGPoint(x: s.pixelSize.width / 2, y: s.pixelSize.height / 2)
            let g = s.global(mid), back = s.pixel(g)
            check("a screenshot pixel maps to a global point on its screen and back",
                  frame.contains(g) && abs(back.x - mid.x) < 0.01 && abs(back.y - mid.y) < 0.01)
            check("the top-left pixel is the screen's top-left point (y up)",
                  abs(s.global(.zero).x - frame.minX) < 0.01 && abs(s.global(.zero).y - frame.maxY) < 0.01)
            let l = s.lightness(near: mid)
            check("lightness reads between 0 and 1 (\(String(format: "%.2f", l)) at the centre)", l >= 0 && l <= 1)
        }
        check("no frame for a display that isn't there", screens.frame(of: 0xDEAD) == nil)
        let settleStarted = nw_now()
        let settled = wait { await screens.waitForSettle(screens.screenUnderPointer(), timeout: 3) } ?? false
        let settleMs = Int((nw_now() - settleStarted) * 1000)
        var sampleMs = (capture: 0, grey: 0)
        if let m = Displays.current().first?.monitor {
            let t0 = nw_now()
            if var image = Capture.pixels(m) {
                let t1 = nw_now()
                _ = Capture.grey(image, longEdge: 200)
                sampleMs = (Int((t1 - t0) * 1000), Int((nw_now() - t1) * 1000))
                nw_image_free(&image)
            }
        }
        check("the screen settles (\(settleMs) ms; a sample is \(sampleMs.capture) ms to capture, \(sampleMs.grey) ms to shrink)", settled)
        let reader = WinUIReader()
        let ocrStarted = nw_now()
        let nonsense = wait { await reader.screenShows("Qzxv Wlpk Jrrq", on: screens.screenUnderPointer()) } ?? nil
        check("on-device text recognition reads the screen (\(Int((nw_now() - ocrStarted) * 1000)) ms), and nonsense isn't on it", nonsense == false)
        // Words surely on screen: a plain window showing them for a moment, centred on the pointer's monitor.
        var cursor = POINT()
        GetCursorPos(&cursor)
        var info = MONITORINFO()
        info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
        GetMonitorInfoW(MonitorFromPoint(cursor, DWORD(MONITOR_DEFAULTTONEAREST)), &info)
        let c = POINT(x: (info.rcWork.left + info.rcWork.right) / 2, y: (info.rcWork.top + info.rcWork.bottom) / 2)
        if let shown = CreateWindowExW(DWORD(WS_EX_TOPMOST) | DWORD(WS_EX_TOOLWINDOW), Array("STATIC".utf16) + [0], Array("Rendering settings".utf16) + [0],
                                       DWORD(WS_POPUP) | DWORD(WS_VISIBLE) | DWORD(SS_CENTER), c.x - 300, c.y - 60, 600, 120, nil, nil, GetModuleHandleW(nil), nil) {
            let font = CreateFontW(64, 0, 0, 0, FW_SEMIBOLD, 0, 0, 0, DWORD(DEFAULT_CHARSET), 0, 0, DWORD(CLEARTYPE_QUALITY), 0, Array("Segoe UI".utf16) + [0])
            SendMessageW(shown, UINT(WM_SETFONT), WPARAM(UInt(bitPattern: Int(bitPattern: font))), 1)
            UpdateWindow(shown)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
            let found = wait { await reader.screenShows("rendering SETTINGS", on: screens.screenUnderPointer()) } ?? nil
            DestroyWindow(shown)
            DeleteObject(font)
            check("words on screen are found", found == true)
        }
        check("text matches ignore case and punctuation", WinUIReader.normalised("Hot-Corners…") == WinUIReader.normalised("hot corners"))
        let hotkey: any Shell.Hotkey = TapTrigger()
        check("the tap trigger is the shell's Hotkey", hotkey.onTap == nil)
    }

    /// Runs async work to the end from synchronous checks.
    private static func wait<T>(_ work: @escaping () async -> T) -> T? {
        let done = DispatchSemaphore(value: 0)
        var result: T?
        Task.detached {
            result = await work()
            done.signal()
        }
        done.wait()
        return result
    }

    /// The point layout on made-up monitors: mixed scales sit edge to edge.
    private static func layoutChecks(_ check: (String, Bool) -> Void) {
        func d(_ id: ScreenID, _ l: Int32, _ t: Int32, _ w: Int32, _ h: Int32, _ s: Double) -> Display {
            Display(id: id, monitor: nil, pixels: RECT(left: l, top: t, right: l + w, bottom: t + h), scale: s)
        }
        let laptop = d(1, 0, 0, 2560, 1600, 1.5)
        let right = Displays.layout([d(2, 2560, 0, 1920, 1080, 1), laptop])
        check("the primary is first, at the origin, in DIPs", right[0].id == 1 && right[0].points == CGRect(x: 0, y: 0, width: 2560 / 1.5, height: 1600 / 1.5))
        check("a 100% monitor to the right of a 150% laptop starts at its edge, tops aligned",
              right[1].points == CGRect(x: 2560 / 1.5, y: 1600 / 1.5 - 1080, width: 1920, height: 1080))
        let hiDPI = Displays.layout([laptop, d(2, 2560, 0, 3840, 2160, 2)])
        // Edges compared directly: Foundation on Windows counts touching rects as intersecting.
        check("a 200% monitor there doesn't overlap the laptop (\(hiDPI[0].points) | \(hiDPI[1].points))",
              hiDPI[1].points.minX == hiDPI[0].points.maxX && hiDPI[1].points.width == 1920)
        let left = Displays.layout([laptop, d(2, -1920, 200, 1920, 1080, 1)])
        check("a monitor to the left ends at the laptop's edge, offset in the laptop's scale",
              left[1].points.maxX == 0 && abs(left[1].points.maxY - (1600 / 1.5 - 200 / 1.5)) < 0.001)
        let above = Displays.layout([laptop, d(2, 0, -1080, 1920, 1080, 1)])
        check("a monitor above sits on top (y up)", above[1].points.minY == above[0].points.maxY)
        let p = Displays.point(2560 + 960, 540, on: right[1])
        let back = Displays.pixel(p, on: right[1])
        check("a pixel maps to a point and back on any monitor", abs(back.x - 3520) < 0.001 && abs(back.y - 540) < 0.001)
        check("a point finds its monitor", Displays.display(at: p, in: right)?.id == 2 && Displays.display(at: CGPoint(x: 10, y: 10), in: right)?.id == 1)
    }

    /// `NaviWin --check-capture`: shows a test disc for under a second, first
    /// capturable, then excluded, and looks for it in Windows Graphics Capture.
    static func captureExclusion() -> Int32 {
        guard SetProcessDpiAwarenessContext(perMonitorAwareV2), nw_init() == 0 else { print("FAIL setup"); return 1 }
        var windowClass = WNDCLASSEXW()
        let name: [WCHAR] = Array("NaviCaptureCheck".utf16) + [0]
        windowClass.cbSize = UINT(MemoryLayout<WNDCLASSEXW>.size)
        windowClass.hInstance = GetModuleHandleW(nil)
        windowClass.lpfnWndProc = { DefWindowProcW($0, $1, $2, $3) }
        name.withUnsafeBufferPointer { windowClass.lpszClassName = $0.baseAddress; _ = RegisterClassExW(&windowClass) }
        guard let primary = Displays.current().first, let monitor = primary.monitor else { print("FAIL no monitor"); return 1 }
        let frame = primary.pixels
        let cx = Double(frame.right - frame.left) / 2, cy = Double(frame.bottom - frame.top) / 2

        func inkAtCentre(capturable: Bool) -> (Int, Bool)? {
            guard let s = Screen(monitor: monitor, frame: frame, windowClass: name, capturable: capturable) else { return nil }
            nw_begin(s.surface)
            nw_disc(s.surface, Float(cx), Float(cy), 60, NWColor(r: 1, g: 0, b: 0.85, a: 1))
            _ = nw_end(s.surface)
            pump(0.25)
            guard var image = Capture.pixels(monitor) else { return nil }
            defer { nw_image_free(&image) }
            var n = 0
            for y in Int(cy) - 40..<Int(cy) + 40 {
                for x in Int(cx) - 40..<Int(cx) + 40 {
                    let p = image.pixels + y * Int(image.stride) + x * 4   // BGRA
                    if p[2] > 230 && p[1] < 40 && p[0] > 190 { n += 1 }
                }
            }
            return (n, s.excluded)
        }
        guard let shown = inkAtCentre(capturable: true), let hidden = inkAtCentre(capturable: false) else {
            print("FAIL couldn't show or capture the test disc")
            return 1
        }
        print("\(shown.0 > 3000 ? "PASS" : "FAIL") a capturable disc appears in Windows Graphics Capture (\(shown.0) of 6400 pixels)")
        print("\(hidden.1 && hidden.0 == 0 ? "PASS" : "FAIL") an excluded disc doesn't (\(hidden.0) of 6400 pixels)")
        return shown.0 > 3000 && hidden.1 && hidden.0 == 0 ? 0 : 1
    }

    // MARK: The tap trigger

    /// Lets the hooks see what was injected: they run while this thread pumps messages.
    private static func pump(_ seconds: Double) {
        let end = Date().addingTimeInterval(seconds)
        var msg = MSG()
        repeat {
            while PeekMessageW(&msg, nil, 0, 0, UINT(PM_REMOVE)) {
                TranslateMessage(&msg)
                DispatchMessageW(&msg)
            }
            // The hooks report through the main queue.
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.002))
        } while Date() < end
    }

    private static func send(_ vk: Int32, up: Bool) {
        var input = INPUT()
        input.type = DWORD(INPUT_KEYBOARD)
        var flags = DWORD(up ? KEYEVENTF_KEYUP : 0)
        if vk == VK_RCONTROL || vk == VK_RMENU { flags |= DWORD(KEYEVENTF_EXTENDEDKEY) }
        input.ki = KEYBDINPUT(wVk: WORD(vk), wScan: 0, dwFlags: flags, time: 0, dwExtraInfo: 0)
        _ = SendInput(1, &input, Int32(MemoryLayout<INPUT>.size))
        pump(0.03)
    }

    /// Decision 14: a display change keeps the marks, and touches the step only if its display changed.
    private static func displayChecks(_ check: (String, Bool) -> Void) {
        let a = Display(id: 1, monitor: nil, pixels: RECT(left: 0, top: 0, right: 2560, bottom: 1600), scale: 1.5)
        let b = Display(id: 2, monitor: nil, pixels: RECT(left: 2560, top: 0, right: 4480, bottom: 1080), scale: 1)
        let bResized = Display(id: 2, monitor: nil, pixels: RECT(left: 2560, top: 0, right: 5120, bottom: 1440), scale: 1)
        check("decision 14: only displays that went away or changed count as changed",
              Renderer.changed(from: [a, b], to: [a, b]).isEmpty && Renderer.changed(from: [a, b], to: [a]) == [2]
              && Renderer.changed(from: [a, b], to: [a, bResized]) == [2])
        check("decision 14: the step looks again if its display changed, waits if it's gone, else nothing",
              NaviApp.reaction(stepDisplay: 2, changed: [2], present: [1, 2]) == .look
              && NaviApp.reaction(stepDisplay: 2, changed: [2], present: [1]) == .pause
              && NaviApp.reaction(stepDisplay: 1, changed: [2], present: [1]) == .none
              && NaviApp.reaction(stepDisplay: nil, changed: [2], present: [1]) == .none)
    }

    /// Decision 9, widened 2026-11-05: Esc in the user's app is always theirs; and an empty bar goes
    /// when the keys leave it, one with something in it stays (2026-11-18).
    private static func escChecks(_ check: (String, Bool) -> Void) {
        check("decision 9: Navi never takes Esc from the app in front while it can see keys",
              !NaviApp.grabsEscape(wanted: true, seesKeys: true) && NaviApp.grabsEscape(wanted: true, seesKeys: false)
              && !NaviApp.grabsEscape(wanted: false, seesKeys: false))
        check("an empty bar closes when the keys leave it; one with words or marks, or while drawing, stays",
              NaviApp.barClosesOnLeaving(empty: true, drawing: false) && !NaviApp.barClosesOnLeaving(empty: false, drawing: false)
              && !NaviApp.barClosesOnLeaving(empty: true, drawing: true))
        check("the answer's × shows only on a finished answer with nothing under it taking clicks",
              WinCaption.closes(showing: true, finished: true, holding: false) && !WinCaption.closes(showing: true, finished: false, holding: false)
              && !WinCaption.closes(showing: true, finished: true, holding: true) && !WinCaption.closes(showing: false, finished: true, holding: false))
    }

    /// Words read off the screen (Windows.Media.Ocr), for what an app doesn't report: a list's
    /// rows, a line level with a box, the lines an underline settles under. Made-up words here;
    /// the reading itself needs a screen.
    private static func readingChecks(_ check: (String, Bool) -> Void) {
        func word(_ line: Int, _ text: String, _ x: Double, _ y: Double, _ w: Double) -> Capture.ReadWord {
            Capture.ReadWord(line: line, text: text, rect: CGRect(x: x, y: y, width: w, height: 16))
        }
        // QGIS's Method drop-down showing "Size", its list open flush under it: Size, Size from, Colour.
        let control = CGRect(x: 400, y: 500, width: 220, height: 24)
        let read = [word(0, "Method", 330, 504, 50), word(1, "Size", 408, 504, 30),
                    word(2, "Size", 408, 480, 30), word(3, "Size", 408, 456, 30), word(3, "from", 442, 456, 34), word(4, "Colour", 408, 432, 46),
                    word(5, "UK", 60, 300, 20), word(5, "cities", 84, 300, 40), word(6, "OpenStreetMap", 60, 276, 110)]
        check("words read off the screen are found as whole words in a row on one line",
              Capture.runs(of: "Size from", in: read) == [CGRect(x: 408, y: 456, width: 68, height: 16)] && Capture.runs(of: "Size", in: read).count == 3
                && Capture.runs(of: "cities UK", in: read).isEmpty)
        check("a list's item is the row under the drop-down, not the drop-down showing its choice, even flush under it",
              Capture.find("Size", in: read, near: control) == CGRect(x: 408, y: 480, width: 30, height: 16)
                && SnapRule.overControl(CGRect(x: 408, y: 504, width: 30, height: 16), control)
                && !SnapRule.overControl(CGRect(x: 408, y: 480, width: 30, height: 16), control))
        check("words level with a box are found across it, within a line's height; a line further off is not",
              Capture.line("UK cities", in: read, level: CGRect(x: 50, y: 290, width: 200, height: 14)) == CGRect(x: 60, y: 300, width: 64, height: 16)
                && Capture.line("UK cities", in: read, level: CGRect(x: 50, y: 250, width: 200, height: 14)) == nil
                && Capture.line("UK cities", in: read, level: CGRect(x: 300, y: 300, width: 100, height: 14)) == nil)
        let lines = Capture.lines(in: read, across: CGRect(x: 60, y: 270, width: 100, height: 60))
        check("the lines of text crossing a band are each line's own box, top first (\(lines.count))",
              lines == [CGRect(x: 60, y: 300, width: 64, height: 16), CGRect(x: 60, y: 276, width: 110, height: 16)])
        check("an empty text field, combo box, search field or text area needs no name to be ringed; a button does",
              SnapRule.mayBeEmpty("AXTextField") && SnapRule.mayBeEmpty("AXComboBox") && SnapRule.mayBeEmpty("AXSearchField")
                && SnapRule.mayBeEmpty("AXTextArea") && !SnapRule.mayBeEmpty("AXButton")
                && WinUIReader.roles[50004] == "AXTextField" && WinUIReader.roles[50003] == "AXComboBox")
    }

    /// Nothing Navi shows may depend on a fade having run (2026-11-24): on Windows every opacity
    /// is worked out from the clock, so a surface is where it was asked to be once its time is up.
    private static func fadeChecks(_ check: (String, Bool) -> Void) {
        var e = Eased(0)
        e.go(1, over: 0.2, now: 10)
        check("a fade is its target exactly once its time has passed, with no frame drawn meanwhile",
              e.value(10.2) == 1 && e.value(4_000) == 1 && e.value(10) == 0 && e.value(10.1) > 0 && e.value(10.1) < 1)
        e.go(0, over: 0.2, now: 10.1)   // turned round half way: it goes on from where it was
        check("a fade turned round goes on from where it was, and still ends on its target",
              e.value(10.1) > 0 && e.value(10.1) < 1 && e.value(10.3) == 0 && e.value(1e9) == 0)
        let caption = WinCaption(light: nil)
        caption.read("Here it is.", named: [], at: CGPoint(x: 500, y: 500), near: nil, wordsPerSecond: 40, colours: [:], practice: false, stay: true, pauses: [])
        let shown = caption.view.opacity
        caption.hide()
        let hidden = caption.view.opacity
        Renderer.shared.scene.lock.lock()
        Renderer.shared.scene.panels.removeAll { $0 === caption.view }
        Renderer.shared.scene.lock.unlock()
        check("the answer pane is fully there a moment after it's shown, and gone a moment after it's hidden, by the clock alone",
              shown.to == 1 && shown.value(shown.at + shown.over) == 1 && hidden.to == 0 && hidden.value(hidden.at + hidden.over) == 0)
    }

    /// The calm pane (2026-11-19): the words settle on empty space, and keep one place and one
    /// width for the whole answer (the Mac's InkMap, Caption.calm, staysPut, steps, oneLine).
    /// Settings' drop-downs: the same call `InkWindow.choose` makes, opened and put away.
    private static func menuChecks(_ check: (String, Bool) -> Void) {
        check("a drop-down's menu call is found in user32", InkWindow.trackPopupMenu != nil)
        guard let owner = CreateWindowExW(DWORD(WS_EX_TOOLWINDOW), Array("STATIC".utf16) + [0], Array("".utf16) + [0], DWORD(WS_POPUP),
                                          0, 0, 1, 1, nil, nil, GetModuleHandleW(nil), nil),
              let menu = CreatePopupMenu() else { return check("a drop-down opens and is put away", false) }
        defer { DestroyMenu(menu); DestroyWindow(owner) }
        for (i, o) in ["Low", "Medium", "High"].enumerated() {
            _ = AppendMenuW(menu, UINT(MF_STRING) | (i == 1 ? UINT(MF_CHECKED) : 0), UINT_PTR(i + 1), Array(o.utf16) + [0])
        }
        // Put away during its own loop, as a click elsewhere would.
        let timer = SetTimer(nil, 0, 200, { _, _, _, _ in _ = EndMenu() })
        var p = POINT()
        GetCursorPos(&p)
        let started = Date()
        let picked = InkWindow.trackMenu(menu, owner: owner, at: p)
        KillTimer(nil, timer)
        check("a drop-down opens and, put away, picks nothing (\(picked), \(Int(Date().timeIntervalSince(started) * 1000)) ms), and Navi carries on",
              picked == 0)
    }

    /// A refused own sign-in: remembered by fingerprint, forgotten once it works or another is saved.
    private static func signInChecks(_ check: (String, Bool) -> Void) {
        let refused = ClaudeCLIError.failed("Failed to authenticate. API Error: 401 OAuth access token is invalid.")
        let mine = ClaudeAccess.fingerprint("sk-ant-oat01-mine"), other = ClaudeAccess.fingerprint("sk-ant-oat01-other")
        // `ConnectionProblem(error:)` asks whether Navi passed its own sign-in: one is, for these checks.
        final class Saved: Shell.Secrets { var claudeToken: String? = "sk-ant-oat01-mine"; var apiKey: String? = nil }
        let old = ClaudeAccess.secrets
        ClaudeAccess.secrets = Saved()
        defer { ClaudeAccess.secrets = old }
        check("Claude refusing Navi's own sign-in is remembered by its fingerprint, and the caption says whose sign-in it was",
              NaviApp.refusedSignIn(after: .failure(refused), fingerprint: mine, was: "") == mine
                && refused.localizedDescription.contains("Navi's own sign-in") && !refused.localizedDescription.contains("Claude Code needs you"))
        check("a working ask forgets it; a plan limit or another sign-in's refusal doesn't touch it",
              NaviApp.refusedSignIn(after: .success(()), fingerprint: mine, was: mine) == ""
                && NaviApp.refusedSignIn(after: .failure(ClaudeCLIError.failed("You've hit your limit")), fingerprint: mine, was: mine) == mine
                && NaviApp.refusedSignIn(after: .success(()), fingerprint: other, was: mine) == mine
                && mine != other)
        check("a refusal from a process started with an earlier sign-in never marks the new one refused, nor clears a refusal",
              NaviApp.refusedSignIn(after: .failure(refused), ranWith: other, fingerprint: mine, was: "") == ""
                && NaviApp.refusedSignIn(after: .failure(refused), ranWith: "", fingerprint: mine, was: "") == ""
                && NaviApp.refusedSignIn(after: .success(()), ranWith: other, fingerprint: mine, was: mine) == mine
                && NaviApp.refusedSignIn(after: .failure(refused), ranWith: mine, fingerprint: mine, was: "") == mine)
        // The warm `claude` (and its spare) never outlive a change of sign-in: started with one,
        // a new one saved, the next reset replaces it even though it's fresh.
        let oldLocator = ClaudeAccess.locator
        if ClaudeAccess.locator == nil { ClaudeAccess.locator = WinClaudeLocator() }
        defer { ClaudeAccess.locator = oldLocator }
        if ClaudeAccess.executable() != nil {
            final class Changing: Shell.Secrets { var claudeToken: String? = "sk-ant-oat01-mine"; var apiKey: String? = nil }
            let saved = Changing()
            ClaudeAccess.secrets = saved
            let cli = CLIBackend()
            cli.prewarm()
            let warm = cli.startedWithCurrentSignIn
            saved.claudeToken = "sk-ant-oat01-other"
            let stale = !cli.startedWithCurrentSignIn
            cli.reset()
            let replaced = cli.startedWithCurrentSignIn
            saved.claudeToken = nil      // signed out: Claude Code's own sign-in
            let staleAgain = !cli.startedWithCurrentSignIn
            cli.reset()
            let replacedAgain = cli.startedWithCurrentSignIn
            cli.shutdown()
            check("a warm claude started with one sign-in is replaced on reset once another is saved, or it's signed out (\(warm) \(stale) \(replaced) \(staleAgain) \(replacedAgain))",
                  warm && stale && replaced && staleAgain && replacedAgain)
        } else {
            check("a warm claude is replaced on a change of sign-in (Claude Code isn't installed here, so not run)", true)
        }
        ClaudeAccess.secrets = nil
        check("without Navi's own sign-in, a refused sign-in is still Claude Code's to fix",
              ConnectionProblem(error: refused) == .signInExpired)

        // The one Claude row: its words and its one button, in each state.
        func row(_ installed: Bool, _ signedIn: Bool, _ own: Bool, _ refused: Bool) -> NaviApp.ClaudeRow {
            NaviApp.claudeRow(installed: installed, signedIn: signedIn, plan: "Max plan", ownSignIn: own, refused: refused)
        }
        let rows = [row(false, false, false, false), row(true, false, false, false), row(true, true, true, false),
                    row(true, true, false, false), row(true, true, true, true)]
        check("Claude's row: not installed, Connect Claude; signed out, Sign in; Navi signed in, Connected and Sign out (\(rows.map { $0.button ?? "-" }))",
              rows[0] == NaviApp.ClaudeRow(detail: "Claude Code isn't on this PC yet", connected: false, button: "Connect Claude", action: .signIn)
                && rows[1] == NaviApp.ClaudeRow(detail: "Not signed in", connected: false, button: "Sign in", action: .signIn)
                && rows[2] == NaviApp.ClaudeRow(detail: "Connected · Max plan", connected: true, button: "Sign out", action: .signOut))
        check("Claude's row: signed in by Claude Code alone, Connected with nothing to press; refused, Sign in again",
              rows[3] == NaviApp.ClaudeRow(detail: "Connected · Max plan", connected: true, button: nil, action: .none)
                && rows[4] == NaviApp.ClaudeRow(detail: "Claude didn't accept Navi's sign-in", connected: false, button: "Sign in again", action: .signIn)
                && rows.allSatisfy { !$0.detail.contains("token") && $0.button?.contains("Remove") != true })

        // Sign in again: the new sign-in is saved over the refused one, and the refusal forgotten,
        // with no Remove step (the save is the only call made).
        let kept = Settings.shared.refusedSignIn
        Settings.shared.refusedSignIn = ClaudeAccess.fingerprint("sk-ant-oat01-old")
        var store = ["sk-ant-oat01-old"]
        let replaced = NaviApp.keepSignIn("sk-ant-oat01-new") { store = [$0]; return true }
        let cleared = Settings.shared.refusedSignIn.isEmpty
        Settings.shared.refusedSignIn = ClaudeAccess.fingerprint("sk-ant-oat01-old")
        let unsaved = NaviApp.keepSignIn("sk-ant-oat01-new") { _ in false }
        let keptRefusal = Settings.shared.refusedSignIn == ClaudeAccess.fingerprint("sk-ant-oat01-old")
        Settings.shared.refusedSignIn = kept
        check("Sign in again replaces a refused sign-in in one go, with no Remove first; one Windows won't save leaves things as they were",
              replaced && store == ["sk-ant-oat01-new"] && cleared && !unsaved && keptRefusal)
        check("a failed answer offers the one click under its words: Sign in again for a refused or expired sign-in, Sign in for none",
              NaviApp.signInLink(for: .ownSignInRejected) == "Sign in again" && NaviApp.signInLink(for: .signInExpired) == "Sign in again"
                && NaviApp.signInLink(for: .notSignedIn) == "Sign in" && NaviApp.signInLink(for: .busy) == nil && NaviApp.signInLink(for: nil) == nil)
    }

    /// Two apps side by side: whether the lesson's app can still be seen, and which app switches are reported.
    private static func sideChecks(_ check: (String, Bool) -> Void) {
        let d = Display(id: 1, monitor: nil, pixels: RECT(left: 0, top: 0, right: 2560, bottom: 1600), scale: 1.5)
        func win(_ pid: Int32, _ x: Double, _ y: Double, _ w: Double, _ h: Double) -> Tutor.ScreenWindow {
            Tutor.ScreenWindow(id: UInt32(pid), pid: pid, layer: 0, bounds: CGRect(x: x, y: y, width: w, height: h), name: "a window")
        }
        let left = win(42, 0, 0, 1280, 1560), right = win(9, 1280, 0, 1280, 1560), desk = win(1, 0, 0, 2560, 1600)
        // Navi's own caption and bar lie over both apps; they hide neither.
        let navi = win(7, 0, 0, 2560, 1600)
        check("two apps side by side are both showing, whichever is in front; Navi's own panels hide neither",
              WinUIReader.showing(42, on: d, windows: [navi, right, left, desk], own: 7)
                && WinUIReader.showing(9, on: d, windows: [navi, right, left, desk], own: 7)
                && WinUIReader.showing(42, on: d, windows: [navi, left, right, desk], own: 7))
        check("an app whose window is covered by another, or is on another display, isn't showing",
              !WinUIReader.showing(42, on: d, windows: [win(9, -8, -8, 2576, 1616), left, desk], own: 7)
                && !WinUIReader.showing(42, on: d, windows: [right, win(42, 2560, 0, 1920, 1080), desk], own: 7)
                && !WinUIReader.showing(42, on: d, windows: [right, desk], own: 7))
        check("an app half covered is still showing: the step waits while any of it can be seen",
              WinUIReader.showing(42, on: d, windows: [win(9, 640, 0, 1920, 1560), left, desk], own: 7))
        let mujoco = Shell.AppInfo(bundleID: "simulate.exe", name: "MuJoCo", pid: 42), term = Shell.AppInfo(bundleID: "windowsterminal.exe", name: "Terminal", pid: 9)
        check("a question is about the app in front as it's sent, not the one the bar was opened over; the one remembered only behind Navi's own window",
              NaviApp.askedAbout(now: mujoco, remembered: term)?.pid == 42 && NaviApp.askedAbout(now: nil, remembered: term)?.pid == 9
                && NaviApp.askedAbout(now: nil, remembered: nil) == nil)
        check("an app switch is told to the lesson 0.3 s on, and only if that app is still in front then",
              NaviApp.switchSettles == 0.3 && NaviApp.reportsSwitch(to: 9, front: 9)
                && !NaviApp.reportsSwitch(to: 9, front: 42) && !NaviApp.reportsSwitch(to: 9, front: nil))
    }

    private static func calmChecks(_ check: (String, Bool) -> Void) {
        // A dark window, 800 by 600 points, with a block of light text top left, as an editor has:
        // twelve lines of eight words, each a tall stroke and a long one.
        let n = InkMap.samples, cols = 100, rows = 75, w = cols * n
        var grey = [UInt8](repeating: 20, count: w * rows * n)
        func fill(_ x: Int, _ y: Int, _ wd: Int, _ ht: Int) {   // points from the top-left
            for sy in (y / 2)..<((y + ht + 1) / 2) { for sx in (x / 2)..<((x + wd + 1) / 2) where sy < rows * n && sx < w { grey[sy * w + sx] = 230 } }
        }
        for line in 0..<12 { for word in 0..<8 { fill(10 + word * 44, 12 + line * 16, 3, 9); fill(18 + word * 44, 18 + line * 16, 20, 2) } }
        let screen = CGRect(x: 0, y: 0, width: 800, height: 600)
        guard let map = InkMap(grey: grey, cols: cols, rows: rows, frame: screen),
              let placed = InkMap(grey: grey, cols: cols, rows: rows, frame: CGRect(x: 0, y: 400, width: 800, height: 600))
        else { return check("an ink map for the check", false) }
        let text = CGRect(x: 0, y: 400, width: 360, height: 200), empty = CGRect(x: 420, y: 100, width: 300, height: 200)
        check("ink map: a block of text reads as busy, bare screen as empty, and off the screen counts as empty (\(String(format: "%.2f", map.busy(in: text))))",
              map.busy(in: text) > 0.25 && map.busy(in: empty) == 0 && map.busy(in: CGRect(x: 900, y: 0, width: 100, height: 100)) == 0)
        // The same from pixels, at 150%: 1200 by 900, one stroke of light text on dark.
        var bgra = [UInt8](repeating: 20, count: 1200 * 900 * 4)
        for y in 30..<45 { for x in 30..<300 where (x / 6) % 2 == 0 { for c in 0..<3 { bgra[(y * 1200 + x) * 4 + c] = 235 } } }
        let fromPixels: InkMap? = bgra.withUnsafeMutableBufferPointer { b in
            InkMap(image: NWImage(pixels: b.baseAddress, width: 1200, height: 900, stride: 1200 * 4), frame: screen)
        }
        check("ink map: read from a screenshot's pixels at any scale, row 0 the top of the screen",
              (fromPixels?.busy(in: CGRect(x: 16, y: 568, width: 184, height: 16)) ?? 0) > 0.5
                && fromPixels?.busy(in: CGRect(x: 16, y: 16, width: 184, height: 16)) == 0 && fromPixels?.cols == 100 && fromPixels?.rows == 75)
        check("calm pane: it stays put for something shown within reach, and moves for something far off",
              CaptionView.staysPut(pane: CGRect(x: 100, y: 100, width: 320, height: 90), next: CGPoint(x: 600, y: 300))
                && CaptionView.staysPut(pane: CGRect(x: 100, y: 100, width: 320, height: 90), next: nil)
                && !CaptionView.staysPut(pane: CGRect(x: 100, y: 100, width: 320, height: 90), next: CGPoint(x: 1300, y: 800)))
        func wide(_ s: String) -> Double { Double(Ink.measure(s, size: 13, weight: 400).width) }
        let cut = WinCaption.oneLine("The server sends back errors, warnings and completions, and Neovim shows them inline.", width: 200, measure: wide)
        check("calm pane: the sentence before is cut at a word to one line; a short one is left whole (\(cut))",
              cut.hasSuffix("…") && cut.count < 60 && "The server sends back errors, warnings".hasPrefix(String(cut.dropLast()).trimmingCharacters(in: .whitespaces))
                && wide(cut) <= 200 && WinCaption.oneLine("Run it.", width: 200, measure: wide) == "Run it.")
        check("calm pane: it may step sideways or up and down on its own, nearest first",
              CaptionView.steps.count == 35 && CaptionView.steps[0] == .zero && CaptionView.steps.contains(CGSize(width: 0, height: 230))
                && CaptionView.steps.contains(CGSize(width: 560, height: 0)))

        // Asked from the middle of the block of text: that window in the top left of a 1600 by 1000 screen.
        let renderer = Renderer()
        renderer.testDisplays = Displays.layout([Display(id: 1, monitor: nil, pixels: RECT(left: 0, top: 0, right: 1600, bottom: 1000), scale: 1)])
        let caption = WinCaption(renderer: renderer, light: nil)
        caption.view.inkMaps = { [placed] }
        let whole = CGRect(x: 0, y: 0, width: 1600, height: 1000)
        var clock = nw_now()   // the check's own frames, a sixtieth of a second each
        func settle() -> CGRect {
            renderer.scene.lock.lock()
            defer { renderer.scene.lock.unlock() }
            for _ in 0..<240 { clock += 1.0 / 60; caption.view.advance(to: clock, scene: renderer.scene) }
            return caption.view.frame
        }
        let at = CGPoint(x: 120, y: 900)
        caption.read("Each run is saved under its own name, so the second doesn't overwrite the first.", named: [], at: at, near: at,
                     wordsPerSecond: 40, colours: [:], practice: false, stay: false, pauses: [])
        let first = settle()
        check("calm pane: asked from the middle of a block of text, the words settle off it (\(first.integral), \(String(format: "%.3f", placed.busy(in: first))) busy)",
              first.width > 100 && placed.busy(in: first) < 0.02 && whole.contains(first))
        caption.read("Run it.", named: [], at: at, near: CGPoint(x: at.x + 60, y: at.y - 30), wordsPerSecond: 40, colours: [:], practice: false, stay: false, pauses: [])
        let second = settle()
        check("calm pane: a short sentence after a long one keeps the pane's width and its place",
              abs(second.width - first.width) < 1 && abs(second.minX - first.minX) < 1 && abs(second.maxY - first.maxY) < 1)
        check("calm pane: the long sentence before shows as one faint line (\(caption.view.prior ?? "nothing"))",
              caption.view.prior?.hasSuffix("…") == true && caption.view.prior?.contains("\n") == false)
        caption.read("Now look over here.", named: [], at: at, near: CGPoint(x: 1400, y: 300), wordsPerSecond: 40, colours: [:], practice: false, stay: false, pauses: [])
        let third = settle()
        check("calm pane: it moves for something shown far from the words, and still keeps its width (\(third.integral))",
              abs(third.midX - first.midX) + abs(third.midY - first.midY) > 100 && abs(third.width - first.width) < 1)
        // One spring for size and place: the corner nearest Navi holds still while the pane grows.
        caption.hide()
        _ = settle()
        let low = CGPoint(x: 1000, y: 40)   // near the bottom: the pane sits above the light, growing upwards
        caption.read("Run it.", named: [], at: low, near: low, wordsPerSecond: 40, colours: [:], practice: false, stay: false, pauses: [])
        let small = settle()
        caption.read("Each run is saved under its own name, so the second doesn't overwrite the first, and you can compare them.", named: [], at: low, near: low,
                     wordsPerSecond: 40, colours: [:], practice: false, stay: false, pauses: [])
        var wobble = 0.0
        renderer.scene.lock.lock()
        for _ in 0..<120 { clock += 1.0 / 60; caption.view.advance(to: clock, scene: renderer.scene); wobble = max(wobble, abs(Double(caption.view.frame.minY - small.minY))) }
        let grown = caption.view.frame
        renderer.scene.lock.unlock()
        check("calm pane: as it grows the edge nearest Navi holds still (moved \(String(format: "%.2f", wobble)) pt while growing \(Int(grown.height - small.height)) pt)",
              grown.height > small.height + 20 && wobble < 0.6)
        caption.hide()
        renderer.scene.lock.lock()
        renderer.scene.panels.removeAll { $0 === caption.view }
        renderer.scene.lock.unlock()
    }

    /// Under the words: how to reply once an answer ends, and a waiting lesson's choices as chips
    /// (the Mac's AnswerRow at rest; the pause card at the top of the screen is gone).
    private static func restChecks(_ check: (String, Bool) -> Void) {
        check("the reply hint names the key in use; with no key it points at the tray menu",
              TapTrigger.replyHint(.rightControl) == "Tap right Ctrl to reply" && TapTrigger.replyHint(.doubleOption) == "Double-tap Alt to reply"
              && TapTrigger.replyHint(.off).contains("tray menu"))
        check("the hint rests only when asked for, with no line open over it and an answer's words up",
              WinCaption.rests(resting: true, answering: false, showing: true) && !WinCaption.rests(resting: true, answering: true, showing: true)
              && !WinCaption.rests(resting: true, answering: false, showing: false) && !WinCaption.rests(resting: false, answering: false, showing: true))
        let caption = WinCaption(light: nil)
        defer {
            caption.hide()
            Renderer.shared.scene.lock.lock()
            Renderer.shared.scene.panels.removeAll { $0 === caption.view }
            Renderer.shared.scene.lock.unlock()
        }
        caption.typingKey = { .rightOption }
        func say(_ s: String) {
            caption.read(s, named: [], at: CGPoint(x: 500, y: 500), near: nil, wordsPerSecond: 40, colours: [:], practice: false, stay: true, pauses: [])
        }
        caption.restLine()
        check("with no answer up there is nothing to rest under", caption.restShown == nil)
        say("The export button is at the top right.")
        let plain = Double(caption.view.size.height)
        caption.answerDone(holdUntilStep: false)
        caption.restLine()
        check("a finished answer rests on how to reply: one quiet line, 26 pt, and the × stays",
              caption.restShown == "Tap right Alt to reply" && Double(caption.view.size.height) == plain + 26 && caption.canClose && !caption.answering)
        _ = caption.takeReply()
        check("the reply line opening takes the hint's place", caption.restShown == nil && caption.answering)
        // The row as the Mac's: the rule, the field and its underline, then the chips under it.
        let paneHeight = Double(caption.view.size.height)
        let stopTop = caption.view.chips.first.map { paneHeight - Double($0.frame.minY) } ?? 0
        let fieldBottom = Double(caption.view.answerFieldFrame.minY - caption.view.frame.minY)
        check("the line's Stop chip sits under its field, not over it",
              caption.view.chips.map(\.title) == ["Stop"] && stopTop == 32 && fieldBottom == 36 && stopTop <= fieldBottom
                && Double(caption.view.answerFieldFrame.maxY - caption.view.frame.minY) == 64)
        caption.endAnswer()
        caption.restLine()
        check("putting the line away rests it again", caption.restShown != nil && Double(caption.view.size.height) == plain + 26)
        _ = caption.awaitNext()
        check("the hint goes while Navi looks again", caption.restShown == nil && Double(caption.view.size.height) == plain + 19)

        // A reply being typed is never taken away (2026-11-19).
        check("an answer whose time is up stays while a reply is typed under it or the line has the keys; an empty line they've left goes with it",
              NaviApp.clearsWhenTimeIsUp(lineOpen: false, typed: false, hasKeys: false) && !NaviApp.clearsWhenTimeIsUp(lineOpen: true, typed: true, hasKeys: false)
              && !NaviApp.clearsWhenTimeIsUp(lineOpen: true, typed: false, hasKeys: true) && NaviApp.clearsWhenTimeIsUp(lineOpen: true, typed: false, hasKeys: false))
        check("the line put away without a reply gives the answer what was left of its time, eight seconds at least",
              NaviApp.holdAfterLine(left: 2) == 8 && NaviApp.holdAfterLine(left: 0) == 8 && NaviApp.holdAfterLine(left: 20) == 20)
        caption.hide()
        say("Projections flatten the globe onto a map.")
        caption.answerDone(holdUntilStep: false)
        _ = caption.takeReply()
        caption.lineText = "why does"
        check("words on the open line count as typed, and the line has the keys", caption.lineTyped && caption.lineHasKeys && caption.view.answer == "why does")
        caption.leaveLine()
        check("a click in their app gives it the keys back; the line stays up with its words",
              caption.answering && !caption.lineHasKeys && caption.lineTyped && caption.lineText == "why does" && caption.view.answerLeft)
        _ = caption.takeReply()
        check("the Navi key again keeps the words typed and gives the line the keys",
              caption.lineHasKeys && caption.lineText == "why does" && !caption.view.answerLeft && caption.view.answerPlaceholder == "Reply…")
        caption.endAnswer()
        check("the line put away, the finished answer has its × again", !caption.answering && caption.canClose)

        // A lesson waiting on them.
        let screen = Displays.current().first?.id ?? 0
        var chosen: Shell.PauseChoice?
        caption.onChoice = { chosen = $0 }
        caption.hide()
        say("Click Export to save the map.")
        let words = Double(caption.view.size.height)
        caption.wait(kicker: "When you're ready", text: "Click Export to save the map.", away: false, on: screen)
        check("a waiting lesson's four choices are chips under the words already up, with the hint above them (\(caption.choicesShown))",
              caption.waiting && caption.choicesShown == ["I did it", "Show me again", "I'm stuck", "Stop"] && caption.restShown != nil
              && Double(caption.view.size.height) == words + 19 + 26 + 28 && caption.kicker == "WHEN YOU'RE READY" && !caption.isDocked && !caption.canClose)
        if caption.choiceAreas.count == 4 { caption.choiceAreas[1].onClick?() }
        check("a chip does what the card's button did", chosen == .showAgain)
        _ = caption.takeReply()
        let hidden = caption.choicesShown.isEmpty
        caption.endAnswer()
        check("the reply line covers the chips while it's open, and they come back when it's put away",
              hidden && caption.choicesShown.count == 4 && caption.waiting)
        caption.endWait()
        check("carrying on takes the chips away and leaves the words",
              !caption.waiting && caption.choicesShown.isEmpty && caption.restShown == nil && caption.isShowing && caption.choiceAreas.isEmpty)
        caption.wait(kicker: "Paused · QGIS", text: "Come back to QGIS and I'll carry on.", away: true, on: screen)
        check("after they leave the lesson's app it waits at the top of the lesson's screen",
              caption.waiting && caption.waitAway && caption.isDocked && caption.view.dockOn == screen && caption.choicesShown.count == 4)
        caption.floatIfCovering()
        check("and stays docked there whatever is drawn under it", caption.isDocked)
        caption.endWait()
        check("there, the words go with the chips", !caption.isShowing && !caption.waiting && caption.choiceAreas.isEmpty && caption.view.dockOn == nil)
        caption.wait(kicker: "When you're ready", text: "Open the Layers panel.", away: false, on: screen)
        check("with no words up, the waiting sentence is shown with its chips",
              caption.isShowing && caption.view.words.map(\.text).joined(separator: " ") == "Open the Layers panel." && caption.choicesShown.count == 4)
    }

    /// Files given to Navi: what's refused; the caption's link; Send to's handoff between copies.
    private static func keptChecks(_ check: (String, Bool) -> Void) {
        let home = ProcessInfo.processInfo.environment["USERPROFILE"] ?? #"C:\Users\x"#
        let refused = [home + #"\.ssh\id_ed25519"#, home + #"\AppData\Roaming\Microsoft\Credentials\ABCD"#,
                       home + #"\AppData\Local\Google\Chrome\User Data\Default\Cookies"#,
                       home + #"\AppData\Local\Microsoft\Edge\User Data\Default\Login Data"#,
                       #"C:\work\.env"#, #"C:\work\.env.local"#, #"C:\work\server.pem"#, #"C:\work\deploy.key"#, home + #"\NTUSER.DAT"#]
        let fine = [home + #"\Documents\GIS\Practical 3.pdf"#, #"C:\work\notes.md"#, home + #"\Downloads\model.xml"#]
        check("files in private places are refused, others aren't (\(refused.filter { !Files.isPrivate($0) }))",
              refused.allSatisfy(Files.isPrivate) && !fine.contains(where: Files.isPrivate))

        let caption = WinCaption(light: nil)
        caption.read("We stopped at step 5 of 6.", named: [], at: CGPoint(x: 500, y: 500), near: nil, wordsPerSecond: 40,
                     colours: [:], practice: false, stay: true, pauses: [])
        let before = caption.view.size.height
        var followed = false
        caption.link("Don't keep this") { followed = true }
        check("a link shows under the words, and the caption grows a line for it",
              caption.linkShown == "Don't keep this" && caption.view.link == "Don't keep this" && caption.view.size.height > before)
        caption.endLink()
        check("endLink takes it away", caption.linkShown == nil && caption.view.link == nil && !followed)
        caption.link("Start fresh instead") { followed = true }
        caption.hide()
        check("the link goes with the caption", caption.linkShown == nil)
        Renderer.shared.scene.lock.lock()
        Renderer.shared.scene.panels.removeAll { $0 === caption.view }
        Renderer.shared.scene.lock.unlock()

        // Send to: a second copy hands its paths to the running one over the pipe.
        var got: [String] = []
        Handoff.serve { got = $0 }
        Sleep(100)
        let sent = DispatchSemaphore(value: 0)
        var delivered = false
        DispatchQueue.global().async { delivered = Handoff.send([#"C:\a\Practical 3.pdf"#, #"C:\b\notes.md"#]); sent.signal() }
        while sent.wait(timeout: .now()) == .timedOut { pump(0.01) }
        pump(0.3)
        check("a second copy hands its files to the running one (\(got.count) arrived)",
              delivered && got == [#"C:\a\Practical 3.pdf"#, #"C:\b\notes.md"#])
        // Opened again with nothing to give: the running copy is asked to show itself.
        check("a second copy with no files asks the running one to show itself; with files it hands them over",
              Handoff.read(Handoff.lines(for: [])) == .show
                && Handoff.read(Handoff.lines(for: [#"C:\a\x.pdf"#])) == .files([#"C:\a\x.pdf"#]) && Handoff.read([]) == nil)
        check("only a plain launch asks: a scripted run with a switch still just says Navi is running",
              Handoff.asksToShow([#"C:\Navi\NaviWin.exe"#]) && !Handoff.asksToShow([#"C:\Navi\NaviWin.exe"#, "--settings"])
                && !Handoff.asksToShow(["NaviWin.exe", "--demo-steps"]))
        check("opened again, Navi shows Settings, or setup until that is finished",
              !NaviApp.reopenShowsSetup(onboarded: true) && NaviApp.reopenShowsSetup(onboarded: false))
        got = []
        delivered = false
        DispatchQueue.global().async { delivered = Handoff.send(Handoff.lines(for: [])); sent.signal() }
        while sent.wait(timeout: .now()) == .timedOut { pump(0.01) }
        pump(0.3)
        check("the word arrives over the pipe as the ask to show", delivered && Handoff.read(got) == .show)
        // The API key's check: its answer is the list the Model menu reads (families, never versions).
        let served = Data(#"{"data":[{"id":"claude-opus-6","display_name":"Claude Opus 6","line":"opus","lifecycle":"active"},{"id":"claude-sonnet-5-5","display_name":"Claude Sonnet 5.5","lifecycle":"active"}]}"#.utf8)
        let listed = KeyCheck.models(status: 200, body: served) ?? []
        check("the key check keeps Anthropic's list of models", listed.map(\.id) == ["claude-opus-6", "claude-sonnet-5-5"])
        check("a refused key, or a reply with no models, keeps the list there was",
              KeyCheck.models(status: 401, body: served) == nil && KeyCheck.models(status: 200, body: Data("{}".utf8)) == nil)
        let onKey = ClaudeModels.menu(backend: .api, choice: "", listed: listed, answered: [:])
        check("on a key the Model menu reads its names from that list (\(onKey.titles.joined(separator: ", ")))",
              onKey.titles == ["Default", "Opus 6", "Sonnet 5.5"] && onKey.detail == "Default is Opus 6")
        let onPlan = ClaudeModels.menu(backend: .cli, choice: "opus", listed: listed, answered: [:])
        let answered = ClaudeModels.menu(backend: .cli, choice: "opus", listed: [], answered: [ClaudeModels.key(.cli, "opus"): "claude-opus-5-5"])
        check("on a plan a family is bare until its first answer, then has its number",
              onPlan.titles == ["Default", "Opus", "Sonnet", "Haiku"] && answered.titles == ["Default", "Opus 5.5", "Sonnet", "Haiku"] && answered.selected == 1)
    }

    /// The errands' rules, without opening, revealing or downloading anything.
    private static func errandChecks(_ check: (String, Bool) -> Void) {
        let e = WinErrands(caption: WinCaption(light: nil))
        check("other kinds of link are refused", e.open("javascript:alert(1)", with: nil) != nil && e.open("file:///C:/Windows/notepad.exe", with: nil) != nil
              && e.open(#"\\server\share\x.txt"#, with: nil) != nil)
        check("a file that isn't there is said so", e.open(#"C:\Nope\missing-file.txt"#, with: nil)?.hasPrefix("there's no file") == true)
        let pf = (ProcessInfo.processInfo.environment["ProgramFiles"] ?? #"C:\Program Files"#) + #"\App\app.exe"#
        check("installers, scripts and outside programs are only shown; installed programs and documents may open",
              [#"C:\Users\x\Downloads\setup.exe"#, #"C:\x\a.msi"#, #"C:\x\a.MSIX"#, #"C:\x\run.bat"#, #"C:\x\s.ps1"#, #"C:\x\a.vbs"#,
               #"C:\x\a.js"#, #"C:\x\a.jar"#, #"C:\x\a.scr"#, #"C:\x\a.lnk"#, (pf as NSString).deletingLastPathComponent + #"\run.cmd"#]
                .allSatisfy(WinErrands.mustNotOpen)
              && !WinErrands.mustNotOpen(pf) && !WinErrands.mustNotOpen(#"C:\x\report.pdf"#) && !WinErrands.mustNotOpen(#"C:\x\model.xml"#))
        check("paths are read from what Claude writes", WinErrands.path("~/Documents/a.txt")?.hasSuffix(#"\Documents\a.txt"#) == true
              && WinErrands.path(#"%USERPROFILE%\a.txt"#)?.contains("%") == false && WinErrands.path("Calculator") == nil)
        let apps = WinErrands.apps()
        check("the Start menu's apps are listed, Store apps included (\(apps.count))", apps.count > 10)
        let fake = [WinErrands.App(name: "Notepad++", parsing: #"{6D809377-6AF0-444B-8957-A3773F02200E}\Notepad++\notepad++.exe"#),
                    WinErrands.App(name: "Calculator", parsing: "Microsoft.WindowsCalculator_8wekyb3d8bbwe!App"),
                    WinErrands.App(name: "Uninstall Duck", parsing: #"C:\x\unins.exe"#), WinErrands.App(name: "Open Duck Mini", parsing: #"C:\x\duck.exe"#)]
        check("apps are found by name, by program, or by the one name containing it (never an uninstaller)",
              WinErrands.pick("calculator", from: fake)?.name == "Calculator" && WinErrands.pick("notepad++.exe", from: fake)?.name == "Notepad++"
              && WinErrands.pick("Duck", from: fake)?.name == "Open Duck Mini" && WinErrands.pick("Paint", from: fake) == nil)
        check("a known folder in an app's name resolves to its program", fake[0].exe?.hasSuffix(#"\Notepad++\notepad++.exe"#) == true
              && fake[0].exe?.hasPrefix("{") == false && fake[1].exe == nil)
        check("terminals and script hosts never get a file", WinErrands.runsScripts(WinErrands.App(name: "Windows PowerShell", parsing: #"C:\W\powershell.exe"#))
              && !WinErrands.runsScripts(fake[0]))
        var refused: String?
        e.offerDownload("http://example.com/file.zip") { _, problem in refused = problem }
        check("only https links are downloaded (\(refused ?? "no answer"))", refused == "only secure (https) links are downloaded")
        check("a GitHub blob page downloads the raw file",
              WinErrands.direct(URL(string: "https://github.com/a/b/blob/main/m/x.xml")!).absoluteString == "https://raw.githubusercontent.com/a/b/main/m/x.xml")
        check("a download's name has no folders or characters Windows refuses",
              WinErrands.fileName(for: URL(string: "https://x.com/a/b%3Ac.xml")!, response: nil) == "b-c.xml")
        check("downloads and Documents are known folders", WinErrands.downloadsFolder() != nil && WinErrands.documentsFolder() != nil)
        // Mark of the Web, and names that don't overwrite, on a scratch file.
        let dir = NSTemporaryDirectory() + "navi-errand-check"
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        let file = dir + #"\model.xml"#
        FileManager.default.createFile(atPath: file, contents: Data("<x/>".utf8))
        let marked = WinErrands.markOfTheWeb(file, from: URL(string: "https://raw.githubusercontent.com/a/b/main/model.xml")!)
        let zone = (try? String(contentsOfFile: file + ":Zone.Identifier", encoding: .utf8)) ?? ""
        check("a download is marked as from the internet (zone 3, with where from)", marked && zone.contains("ZoneId=3")
              && zone.contains("HostUrl=https://raw.githubusercontent.com/a/b/main/model.xml") && zone.contains("ReferrerUrl=https://raw.githubusercontent.com/"))
        check("a second download with the same name doesn't overwrite", WinErrands.unused(file) == dir + #"\model (2).xml"#)
        try? FileManager.default.removeItem(atPath: dir)
        check("reminder times are read, a bare day meaning 9 in the morning",
              WinErrands.date("2026-10-30 14:30") != nil && Calendar.current.component(.hour, from: WinErrands.date("2026-10-30")!) == 9)
        // A note in Documents\Navi (deleted again), and a reminder, which needs the installed app.
        var said: (String?, String?) = (nil, nil)
        e.keep(Keep(kind: .note, detail: "Navi check: note", text: "Line one\nLine two")) { said = ($0, $1) }
        let notePath = (WinErrands.documentsFolder() ?? "") + "\\Navi\\Navi check- note.md"
        let note = (try? String(contentsOfFile: notePath, encoding: .utf8)) ?? ""
        check("a note is saved as Markdown in Documents\\Navi (\(said.0 ?? said.1 ?? "nothing said"))",
              said.0 != nil && note.hasPrefix("# Navi check: note\n\nLine one"))
        try? FileManager.default.removeItem(atPath: notePath)
        let folder = (WinErrands.documentsFolder() ?? "") + "\\Navi"
        if (try? FileManager.default.contentsOfDirectory(atPath: folder))?.isEmpty == true { try? FileManager.default.removeItem(atPath: folder) }
        if nw_is_packaged() == 0 {
            e.keep(Keep(kind: .remind, detail: "2099-01-01 09:00", text: "check")) { said = ($0, $1) }
            check("a reminder in a development build says it needs the installed Navi", said.1?.contains("installed Navi") == true)
        }
        // The clipboard, put back as it was.
        let before = KeyInput.clipboard()
        let copied = WinErrands.copy("Navi clipboard check")
        let read = KeyInput.clipboard()
        if let before { _ = WinErrands.copy(before) }
        check("copying puts the text on the clipboard", copied && read == "Navi clipboard check")
    }

    /// Clicks counted as Windows counts a double-click, and typing reported without the key.
    private static func inputChecks(_ check: (String, Bool) -> Void) {
        let w = InputWatch()
        func down(_ ms: DWORD, _ x: Int32) -> MSLLHOOKSTRUCT { MSLLHOOKSTRUCT(pt: POINT(x: x, y: 100), mouseData: 0, flags: 0, time: ms, dwExtraInfo: 0) }
        let gap = GetDoubleClickTime()
        let counts = [w.count(down(1000, 100)), w.count(down(1000 + gap / 2, 101)), w.count(down(1000 + gap * 3, 101)),
                      w.count(down(1000 + gap * 3 + 50, 400))]
        check("a second click in time and place is a double-click; late or far is a new one (\(counts))", counts == [1, 2, 1, 1])
        var typed: [Bool] = [], seen = 0
        w.onTyped = { typed.append($0) }
        w.onKeySeen = { seen += 1 }
        w.start()
        // F24: a real key that no app acts on (Return would act on whatever is in front).
        var inputs = [INPUT](repeating: INPUT(), count: 2)
        for i in 0..<2 {
            inputs[i].type = DWORD(INPUT_KEYBOARD)
            inputs[i].ki.wVk = WORD(VK_F24)
            inputs[i].ki.dwFlags = i == 1 ? DWORD(KEYEVENTF_KEYUP) : 0
        }
        _ = SendInput(2, &inputs, Int32(MemoryLayout<INPUT>.size))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        check("a typed key reaches the typing step as 'not Return', and nothing else (\(typed))", typed == [false])
        check("a key press is told once, for marks its scrolling may have left behind (\(seen))", seen == 1)
        check("Windows' terminals host other programs' keys, as the Mac's do; an editor doesn't",
              ["windowsterminal.exe", "conhost.exe", "cmd.exe", "powershell.exe", "pwsh.exe", "wezterm-gui.exe", "alacritty.exe"]
                .allSatisfy { Tutor.isTerminal(bundleID: $0) }
                && Tutor.isTerminal(bundleID: "WindowsTerminal.exe") && Tutor.isTerminal(bundleID: "com.mitchellh.ghostty")
                && !Tutor.isTerminal(bundleID: "notepad.exe") && !Tutor.isTerminal(bundleID: "code.exe") && !Tutor.isTerminal(bundleID: nil))

        // The main thread busy for 2 s while keys arrive: the hooks, on their own thread,
        // answer Windows in time, so none is lost and the hook is still there afterwards.
        typed = []
        let f24 = inputs
        DispatchQueue.global().async {
            for _ in 0..<3 {
                Sleep(300)
                var keys = f24
                _ = SendInput(2, &keys, Int32(MemoryLayout<INPUT>.size))
            }
        }
        Sleep(2000)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        let duringBusy = typed.count
        var after = inputs
        _ = SendInput(2, &after, Int32(MemoryLayout<INPUT>.size))
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        w.stop()
        check("keys pressed while the main thread is busy for 2 s all arrive, and the hook stays (\(duringBusy) of 3, then \(typed.count - duringBusy) of 1)",
              duringBusy == 3 && typed.count == 4)
    }

    private static func tapChecks(_ check: (String, Bool) -> Void) {
        let trigger = TapTrigger()
        trigger.mode = TapTrigger.defaultMode
        trigger.injectedOnly = true
        var taps = 0
        trigger.onTrigger = { taps += 1 }
        trigger.start()
        check("the tap trigger's hooks install without admin rights", trigger.running)
        defer {
            if taps != 2 { print("  the hook saw: " + trigger.seen.joined(separator: ", ")) }
            trigger.stop()
        }
        pump(0.05)
        let f24: Int32 = 0x87   // a key nothing uses, so nothing is typed

        send(VK_RCONTROL, up: false); send(VK_RCONTROL, up: true)
        check("a tap of right Ctrl triggers", taps == 1)

        send(VK_RCONTROL, up: false); send(f24, up: false); send(f24, up: true); send(VK_RCONTROL, up: true)
        check("right Ctrl with another key between doesn't", taps == 1)

        send(VK_RCONTROL, up: false); pump(0.45); send(VK_RCONTROL, up: true)
        check("right Ctrl held too long doesn't", taps == 1)

        send(VK_LCONTROL, up: false); send(VK_LCONTROL, up: true)
        check("left Ctrl doesn't", taps == 1)

        send(VK_RCONTROL, up: false); send(VK_RCONTROL, up: false); send(VK_RCONTROL, up: false); send(VK_RCONTROL, up: true)
        check("auto-repeat while held is still one tap", taps == 2)

        send(VK_RSHIFT, up: false); send(VK_RCONTROL, up: false); send(VK_RCONTROL, up: true); send(VK_RSHIFT, up: true)
        check("right Ctrl with Shift held doesn't", taps == 2)
    }

    /// The typing key is a choice, offered as setup's first step (2026-12-07): not every keyboard
    /// has a right Ctrl. The rules: what's offered, what each step says for the key chosen, what
    /// is listened for at the next launch, and right Alt on an AltGr keyboard.
    private static func keyChoiceChecks(_ check: (String, Bool) -> Void) {
        typealias Step = SetupScreen.Step
        check("setup offers the typing keys first and tries the chosen one last",
              Step.allCases.first == .pick && Step.allCases.last == .key && Step.allCases.count == 4)
        check("the keys offered are the five in Settings, the default among them, each with its own title and a hint",
              TapTrigger.choices == [.rightControl, .rightOption, .doubleOption, .doubleCommand, .off]
              && TapTrigger.choices.contains(TapTrigger.defaultMode)
              && Set(TapTrigger.choices.map { TapTrigger.title($0) }).count == TapTrigger.choices.count
              && TapTrigger.choices.allSatisfy { TapTrigger.hint($0) != nil })
        check("setup's try-it step names whichever key was chosen",
              Step.key.ask(mode: .rightControl).1 == "tap right Ctrl" && Step.key.ask(mode: .rightOption).1 == "tap right Alt"
              && Step.key.ask(mode: .doubleCommand).1 == "double-tap Windows key")
        check("the first step's button and done line name the key; Off says where to ask instead",
              Step.keep(.rightOption) == "Use right Alt" && Step.pick.done(mode: .rightOption) == "Right Alt it is."
              && Step.keep(.rightControl) == "Use right Ctrl" && Step.pick.done(mode: .doubleOption) == "Alt twice it is."
              && Step.keep(.off) == "Carry on without a key" && Step.pick.done(mode: .off).contains("menu"))
        check("a key never chosen is right Ctrl; a chosen right Alt is still right Alt at the next launch",
              TapTrigger.mode(stored: "rightOption", chosen: false) == .rightControl
              && TapTrigger.mode(stored: "rightOption", chosen: true) == .rightOption
              && TapTrigger.mode(stored: "doubleCommand", chosen: false) == .doubleCommand
              && TapTrigger.mode(stored: "off", chosen: true) == .off)
        check("a stored key that Windows doesn't offer falls back to the default",
              TapTrigger.mode(stored: "fn", chosen: true) == TapTrigger.defaultMode && TapTrigger.mode(stored: "", chosen: true) == TapTrigger.defaultMode)
        check("the tray tip and History's empty line name the key in use",
              TapTrigger.tip(.rightControl) == "Navi: tap right Ctrl to ask" && TapTrigger.tip(.rightOption) == "Navi: tap right Alt to ask"
              && !TapTrigger.tip(.off).contains("tap") && TapTrigger.nothingYet(.doubleOption) == "Nothing yet. Double-tap Alt to ask something."
              && TapTrigger.nothingYet(.off).contains("tray menu"))
        // AltGr: Windows sends a left Ctrl of its own (scan code 0x21D) ahead of right Alt.
        let t = TapTrigger()
        t.mode = .rightOption
        var taps = 0
        t.onTrigger = { taps += 1 }
        let now = Date()
        t.key(VK_LCONTROL, scan: 0x21D, down: true, at: now); t.key(VK_RMENU, scan: 0x138, down: true, at: now)
        t.key(VK_LCONTROL, scan: 0x21D, down: false, at: now + 0.1); t.key(VK_RMENU, scan: 0x138, down: false, at: now + 0.1)
        check("a tap of right Alt counts on an AltGr keyboard: the left Ctrl Windows makes up is left out", taps == 1)
        t.key(VK_LCONTROL, scan: 0x1D, down: true, at: now + 1); t.key(VK_RMENU, scan: 0x138, down: true, at: now + 1)
        t.key(VK_RMENU, scan: 0x138, down: false, at: now + 1.1); t.key(VK_LCONTROL, scan: 0x1D, down: false, at: now + 1.1)
        check("a real left Ctrl held with right Alt is still a chord, not a tap", taps == 1)
        t.key(VK_RMENU, scan: 0x138, down: true, at: now + 2); t.key(VK_RMENU, scan: 0x138, down: false, at: now + 2.1)
        check("a tap of right Alt counts on a keyboard without AltGr too", taps == 2)
    }

    /// Foundation on Windows writes settings to disk only when asked; `SavedSettings` asks.
    /// Tried on a domain of its own, so the user's settings aren't touched.
    private static func savedChecks(_ check: (String, Bool) -> Void) {
        let name = "NaviCheck-\(GetCurrentProcessId())"
        guard let d = UserDefaults(suiteName: name), let file = SavedSettings.file(name) else { return check("a settings domain for the check", false) }
        d.set("kept", forKey: "probe")
        SavedSettings.flush(d)
        let onDisk = (NSDictionary(contentsOfFile: file) as? [String: Any])?["probe"] as? String
        check("a setting is on disk once SavedSettings has flushed it, without Navi quitting (\(onDisk ?? "nothing there"))", onDisk == "kept")
        d.removePersistentDomain(forName: name)
        SavedSettings.flush(d)
        try? FileManager.default.removeItem(atPath: file)
        check("the app's own settings file is named after the exe, in the local app data folder",
              SavedSettings.file()?.hasSuffix(".exe.plist") == true && SavedSettings.file()?.contains("\\") == true)
    }

    // MARK: Secrets

    private static func secretChecks(_ check: (String, Bool) -> Void) {
        let account = "selftest"
        let value = UUID().uuidString   // a throwaway, not a real secret
        check("Credential Manager takes a secret", Secrets.write(value, account: account))
        Secrets.clearCache()
        check("and gives it back", Secrets.read(account) == value)
        Secrets.forget(account)
        Secrets.clearCache()
        check("and forgets it", Secrets.read(account) == nil)
    }

    // MARK: Claude Code

    private static func claudeChecks(_ check: (String, Bool) -> Void) {
        let locator = WinClaudeLocator()
        ClaudeAccess.locator = locator
        ClaudeAccess.secrets = WinSecrets()
        check("an .exe runs as itself", locator.launch(#"C:\claude.exe"#, ["-p"]) == (#"C:\claude.exe"#, ["-p"]))
        check("empty values survive Windows' argument quoting (--tools \"\" becomes --tools=)",
              locator.launch(#"C:\claude.exe"#, ["-p", "--tools", "", "--model", "sonnet", "--setting-sources", ""]).arguments
                == ["-p", "--tools=", "--model", "sonnet", "--setting-sources="])
        // A made-up npm install: the shim, its script and a node.exe beside it.
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("navi-npm-\(UUID().uuidString.prefix(8))").path
        let script = dir + #"\node_modules\@anthropic-ai\claude-code\cli.js"#
        try? FileManager.default.createDirectory(atPath: (script as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: script, contents: Data())
        FileManager.default.createFile(atPath: dir + #"\node.exe"#, contents: Data())
        let shim = dir + #"\claude.cmd"#
        let shimText = #"""
            @ECHO off
            IF EXIST "%dp0%\node.exe" (
              SET "_prog=%dp0%\node.exe"
            )
            endLocal & goto #_undefined_# 2>NUL || title %COMSPEC% & "%_prog%"  "%dp0%\node_modules\@anthropic-ai\claude-code\cli.js" %*

            """#
        FileManager.default.createFile(atPath: shim, contents: Data(shimText.utf8))
        let long = String(repeating: "a %PATH% ^ & \" ", count: 1200)   // longer than cmd.exe allows, full of its specials
        let run = locator.launch(shim, ["-p", "--system-prompt", long])
        check("an npm claude.cmd runs its script with node, the arguments untouched",
              run.executable == dir + #"\node.exe"# && run.arguments == [script, "-p", "--system-prompt", long])
        try? FileManager.default.removeItem(atPath: dir)
        let env = ClaudeAccess.environment(for: #"C:\tools\claude.exe"#)
        check("claude never sees an API key", !env.keys.contains { $0.uppercased() == "ANTHROPIC_API_KEY" })
        check("its PATH starts with claude's folder, under one key",
              env.keys.filter { $0.uppercased() == "PATH" }.count == 1 && env.first { $0.key.uppercased() == "PATH" }?.value.hasPrefix(#"C:\tools;"#) == true)
        switch locator.probe() {
        case .notInstalled:
            check("Claude Code is found", false)
        case .unresponsive(let path):
            check("Claude Code answers (\(path))", false)
        case .found(let s):
            check("Claude Code is found and answers: \(s.version) at \(s.path), "
                  + (s.loggedIn ? "signed in (\(s.authMethod)\(s.subscription.map { ", " + $0 } ?? ""))" : "signed out"), true)
        }
    }
}

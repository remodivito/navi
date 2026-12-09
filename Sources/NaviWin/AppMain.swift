import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Starting Navi: the app on the main run loop, or one question end to end.
enum AppMain {
    static func run(_ args: [String]) -> Int32 {
        Renderer.shared.capturable = args.contains("--capturable") || Settings.shared.showInRecordings
        if let i = args.firstIndex(of: "--install-claude-into"), i + 1 < args.count {
            // The check for Connect Claude's install: Anthropic's installer into a throwaway profile.
            var problem: String?? = .none
            ConnectClaude.install(home: args[i + 1]) { problem = .some($0) }
            while problem == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
            let exe = args[i + 1] + #"\.local\bin\claude.exe"#
            let ok = problem! == nil && FileManager.default.fileExists(atPath: exe)
            print("\(ok ? "PASS" : "FAIL") Connect Claude installs Claude Code with no window (\(problem! ?? exe))")
            return ok ? 0 : 1
        }
        if args.contains("--sketch-check") { return sketchCheck(args) }
        let oneShot = args.contains("--ask") || args.contains("--demo-typing")
        // Files from Explorer's Send to › Navi come as plain paths.
        let given = args.dropFirst().filter { !$0.hasPrefix("--") && FileManager.default.fileExists(atPath: $0) }
        if args.contains("--install-sendto") { return Files.installSendTo(target: CommandLine.arguments[0]) ? 0 : 1 }
        if args.contains("--remove-sendto") { Files.removeSendTo(); return 0 }
        // One Navi at a time, decided before anything starts. A second copy hands its files over and goes.
        if !oneShot {
            let mutex = CreateMutexW(nil, true, Array("Local\\NaviForWindows".utf16) + [0])
            if mutex == nil || GetLastError() == DWORD(ERROR_ALREADY_EXISTS) {
                if !given.isEmpty { return Handoff.send(Array(given)) ? 0 : 1 }
                // Started again by hand: the running Navi shows its Settings (or setup, until it's
                // finished). This copy was the one the person opened, so it lets that window come forward.
                if Handoff.asksToShow(args) {
                    _ = AllowSetForegroundWindow(DWORD(bitPattern: -1))   // ASFW_ANY
                    if Handoff.send(Handoff.lines(for: [])) { return 0 }
                }
                print("Navi is already running.")
                return 0
            }
        }
        let app = NaviApp()
        // Each --ask is one question; later ones follow on in the same conversation.
        let questions = args.indices.filter { args[$0] == "--ask" && $0 + 1 < args.count }.map { args[$0 + 1] }
        if !questions.isEmpty {
            var failed: Int32 = 0
            for (n, q) in questions.enumerated() {
                failed |= askOnce(app, q, clickSteps: args.contains("--demo-click-steps"), declineOffers: args.contains("--decline-offers"),
                                 last: n == questions.count - 1)
            }
            return failed
        }
        if args.contains("--demo-marking") { return markOnce(app) }
        if args.contains("--demo-interrupt") { return interruptOnce(app) }
        if args.contains("--demo-offer") { return offerOnce(app) }
        if args.contains("--demo-calm") { return calmOnce(app) }
        if let i = args.firstIndex(of: "--demo-rest") { return restOnce(app, shots: i + 1 < args.count && !args[i + 1].hasPrefix("--") ? args[i + 1] : nil) }
        if args.contains("--demo-showing") { return showingOnce(app) }
        if args.contains("--demo-steps") { return stepsOnce(app) }
        if args.contains("--check-newconversation") {
            // M41: New conversation mid-answer stops it, ends the lesson and clears the topic;
            // the reply still on its way doesn't bring them back.
            func pump(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
            var ok = true
            func check(_ name: String, _ pass: Bool) { print("\(pass ? "PASS" : "FAIL") \(name)"); ok = ok && pass }
            var calls = 0
            app.engine.send = { _, _, onText in
                calls += 1
                if calls == 2 { try? await Task.sleep(nanoseconds: 1_500_000_000) }   // a slow second answer
                let reply = "[TOPIC:Pivot tables] [TARGET:600,400,60:Insert] Click Insert to start."
                onText(reply)
                return reply
            }
            pump(0.5)
            app.frontAppForTests()
            app.ask("teach me pivot tables")
            let end = Date().addingTimeInterval(8)
            while app.engine.lesson?.armed == nil, Date() < end { pump(0.05) }
            check("a lesson with a topic is under way", app.engine.lesson != nil && app.engine.pillText != nil)
            app.ask("and then?")   // its answer is slow
            pump(0.3)
            app.newConversation()
            pump(2.5)   // past when the slow answer would have landed
            check("New conversation ends the lesson and clears the topic, and the slow answer doesn't bring them back (\(app.engine.pillText ?? "no topic"))",
                  app.engine.lesson == nil && app.engine.pillText == nil && !app.caption.isShowing)
            return ok ? 0 : 1
        }
        if args.contains("--check-displaychange") {
            // Windows' "display changed" message to the overlay: it rebuilds its windows by itself,
            // and what's drawn stays (decision 14).
            func pump(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
            pump(0.5)
            let p = app.screens.pointerLocation()
            app.overlay.drawTarget(p, radius: 30, label: "Save", snapped: nil, hover: false, on: app.screens.screenUnderPointer(), delay: 0)
            pump(0.3)
            let before = app.renderer.windowHandles
            guard let first = before.first else { print("FAIL no overlay windows"); return 1 }
            SendMessageW(first, UINT(WM_DISPLAYCHANGE), 32, 0)
            pump(1)
            let after = app.renderer.windowHandles
            let ok = !after.isEmpty && Set(after.map { UInt(bitPattern: $0) }) != Set(before.map { UInt(bitPattern: $0) }) && app.overlay.hasDrawings
            print("\(ok ? "PASS" : "FAIL") a display change rebuilds the overlay by itself, and the mark stays (\(before.count) windows, then \(after.count))")
            return ok ? 0 : 1
        }
        if args.contains("--demo-askbar") {
            // The ask bar with a conversation's chip and the paperclip for 4 s, then as files
            // are dragged over it for 4 s: to look at (run with --capturable for a screenshot).
            func pump(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
            if args.contains("--real-drag") {
                // For a real drag from another program: 12 s with the bar up, then what came of it.
                app.typeBar.open(topic: nil, app: nil, at: CGPoint(x: 100, y: 100))
                var hinted = false
                for _ in 0..<240 { pump(0.05); hinted = hinted || app.typeBar.view.dropHint }
                print("\(hinted ? "PASS" : "FAIL") the bar said what dropping does while files were over it")
                let chip = app.engine.pillText ?? ""
                print("\(chip.contains("1 file") ? "PASS" : "FAIL") the dropped file joined the conversation (chip: \(chip))")
                app.typeBar.close()
                return hinted && chip.contains("1 file") ? 0 : 1
            }
            app.typeBar.open(topic: "GIS coursework · 2 files", app: nil, at: app.screens.pointerLocation())
            pump(4)
            app.typeBar.view.dropHint = true
            pump(4)
            app.typeBar.close()
            pump(0.3)
            return 0
        }
        if args.contains("--check-typebar") {
            // Decision 11, with the "Navi step test" window as the other app: a click there lets
            // the keys go to it and the bar stays up; a tap of the typing key takes them back.
            func pump(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
            func send(_ inputs: [INPUT]) {
                let done = DispatchSemaphore(value: 0)
                DispatchQueue.global().async {
                    for var e in inputs { _ = SendInput(1, &e, Int32(MemoryLayout<INPUT>.size)); Sleep(30) }
                    done.signal()
                }
                while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
                pump(0.2)
            }
            func key(_ vk: Int32, extended: Bool = false) -> [INPUT] {
                [false, true].map { up in
                    var k = INPUT()
                    k.type = DWORD(INPUT_KEYBOARD)
                    k.ki = KEYBDINPUT(wVk: WORD(vk), wScan: 0, dwFlags: DWORD((up ? KEYEVENTF_KEYUP : 0) | (extended ? KEYEVENTF_EXTENDEDKEY : 0)),
                                      time: 0, dwExtraInfo: 0)
                    return k
                }
            }
            guard let win = FindWindowW(nil, Array("Navi step test".utf16) + [0]) else { print("FAIL no test window"); return 1 }
            var r = RECT()
            GetWindowRect(win, &r)
            let inside = POINT(x: (r.left + r.right) / 2, y: (r.top + r.bottom) / 2)
            var ok = true
            func check(_ name: String, _ pass: Bool) { print("\(pass ? "PASS" : "FAIL") \(name)"); ok = ok && pass }
            pump(1)
            app.frontAppForTests()
            app.openTyping(fromCard: false)
            // Nothing shown depends on a fade having run: the bar is fully there before any frame.
            check("the bar is at full opacity the moment it opens", app.typeBar.isOpen && app.typeBar.view.opacity.value(nw_now()) == 1)
            pump(0.6)
            send(key(0x41) + key(0x42))   // a b
            check("typing goes to the bar (\(app.typeBar.view.text))", app.typeBar.view.text == "ab")
            // A click in the other window (only there: anything else under the point, and it stops).
            var owner: DWORD = 0, test: DWORD = 0
            GetWindowThreadProcessId(GetAncestor(WindowFromPoint(inside), UINT(GA_ROOT)), &owner)
            GetWindowThreadProcessId(win, &test)
            guard owner == test else { print("FAIL stopped: the test window isn't under the point"); return 1 }
            let vx = GetSystemMetrics(SM_XVIRTUALSCREEN), vy = GetSystemMetrics(SM_YVIRTUALSCREEN)
            let vw = GetSystemMetrics(SM_CXVIRTUALSCREEN), vh = GetSystemMetrics(SM_CYVIRTUALSCREEN)
            let clicks: [INPUT] = [MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP].map { f in
                var i = INPUT()
                i.type = DWORD(INPUT_MOUSE)
                i.mi = MOUSEINPUT(dx: LONG((Double(inside.x - vx) + 0.5) * 65535 / Double(vw - 1)), dy: LONG((Double(inside.y - vy) + 0.5) * 65535 / Double(vh - 1)),
                                  mouseData: 0, dwFlags: DWORD(f | MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK), time: 0, dwExtraInfo: 0)
                return i
            }
            send(clicks)
            pump(0.4)
            check("a click in another app: the bar stays up, not taking keys", app.typeBar.isOpen && app.typeBar.paused)
            send(key(0x58))   // x, for the other app
            check("keys then go to that app, not the bar (\(app.typeBar.view.text))", app.typeBar.view.text == "ab")
            app.hotkey.mode = TapTrigger.defaultMode   // the check taps right Ctrl, whatever key is saved (not saved)
            send(key(VK_RCONTROL, extended: true))   // the typing key
            pump(0.4)
            check("a tap of the typing key brings the bar back to the keys", app.typeBar.isOpen && !app.typeBar.paused)
            send(key(0x43))   // c
            check("and typing carries on where it was (\(app.typeBar.view.text))", app.typeBar.view.text == "abc")
            send(key(VK_ESCAPE))
            pump(0.4)
            check("Esc on the bar puts it away", !app.typeBar.isOpen)
            // An empty bar has nothing to come back to: a click away closes it (2026-11-18).
            app.openTyping(fromCard: false)
            pump(0.6)
            send(clicks)
            pump(0.4)
            check("an empty bar closes when a click leaves it", !app.typeBar.isOpen)
            // The bar's own ×: what Esc does, by mouse, and the keys stay with the app in front (2026-11-18).
            app.openTyping(fromCard: false)
            pump(0.6)
            send(key(0x41))   // a: a bar with something in it stays when a click leaves it
            send(clicks)
            pump(0.4)
            let front = GetForegroundWindow()
            let bar = app.typeBar.view.frame, x = WinTypeBar.closeButton
            let centre = CGPoint(x: Double(bar.minX) + Double(x.midX), y: Double(bar.maxY) - Double(x.midY))
            guard app.typeBar.isOpen, let d = Displays.display(at: centre, in: Displays.current()) else { print("FAIL the bar with a word in it went"); return 1 }
            let px = Displays.pixel(centre, on: d)
            let onClose: [INPUT] = [MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP].map { f in
                var i = INPUT()
                i.type = DWORD(INPUT_MOUSE)
                i.mi = MOUSEINPUT(dx: LONG((px.x - Double(vx) + 0.5) * 65535 / Double(vw - 1)), dy: LONG((px.y - Double(vy) + 0.5) * 65535 / Double(vh - 1)),
                                  mouseData: 0, dwFlags: DWORD(f | MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK), time: 0, dwExtraInfo: 0)
                return i
            }
            send(onClose)
            pump(0.5)
            check("a click on the bar's × puts it away", !app.typeBar.isOpen)
            check("and the app in front keeps the keys", GetForegroundWindow() == front && front == win)
            return ok ? 0 : 1
        }
        if args.contains("--demo-sketch") { return sketchOnce(app, args) }
        if args.contains("--moved-on-check") {
            // The screenshot a question would send, then after 2 s (or at once, with --now), whether the
            // screen has moved on since, three times, and how long each look took. Nothing is drawn or sent.
            var shots: [any Shell.Screenshot]?? = .none
            Task { shots = .some(try? await app.screens.captureAll()) }
            while shots == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            guard let shot = shots??.first(where: \.hasCursor) ?? shots??.first else { print("FAIL no screenshot"); return 1 }
            RunLoop.main.run(until: Date().addingTimeInterval(args.contains("--now") ? 0 : 2))
            guard let before = shot.look(longEdge: Tutor.Watch.lookEdge) else { print("FAIL no look at the screenshot"); return 1 }
            for _ in 0..<3 {
                var now: Shell.Look?? = .none
                let t0 = Date()
                Task { now = .some(await app.screens.look(at: shot.screenID, longEdge: Tutor.Watch.lookEdge)) }
                while now == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.005)) }
                let ms = Date().timeIntervalSince(t0) * 1000
                guard let look = now!, look.width == before.width else { print("Moved on: can't tell"); continue }
                let d = WinScreens.difference(WinScreens.boxed(before.grey, before.width, before.height), WinScreens.boxed(look.grey, look.width, look.height))
                print(String(format: "Moved on: %@ (%.1f) in %.0f ms", d > 6 ? "yes" : "no", d, ms))
            }
            return 0
        }
        if let i = args.firstIndex(of: "--window-check"), i + 1 < args.count, let pid = Int32(args[i + 1]) {
            // Follows that app's window for 6 s and prints each change it reports.
            WindowWatch.shared.onChange = { print("Window: \($0.rawValue)") }
            WindowWatch.shared.follow(pid: pid)
            print("Following \(pid)")
            RunLoop.main.run(until: Date().addingTimeInterval(6))
            WindowWatch.shared.stop()
            return 0
        }
        if let i = args.firstIndex(of: "--menu-check"), i + 3 < args.count, let pid = Int32(args[i + 1]) {
            // `--menu-check <pid> "<question>" "<reply>"`: that app's real menus read twice (the warm
            // read, then the quick one), the turn's note, the checked reply, and where a menu walk's
            // items are now. Nothing is drawn or sent.
            let info = WinUIReader.info(pid)
            _ = WinUIReader.menus(pid: pid)
            let t0 = Date()
            let items = WinUIReader.menus(pid: pid) ?? []
            print(String(format: "Quick read: %d items in %.0f ms", items.count, Date().timeIntervalSince(t0) * 1000))
            for item in items.prefix(12) { print("  \(item.pathText)\(item.chord.map { "  \($0)" } ?? "")") }
            let index = MenuKeys.Index(app: info.name ?? "the app", items: items)
            print(MenuKeys.note(index, about: args[i + 2]) ?? "(no note: too few shortcuts)")
            let checked = MenuKeys.fix(args[i + 3], with: index)
            print("\nReply: \(args[i + 3])\nShown: \(checked.text)")
            checked.fixes.forEach { print("Fix: \($0)") }
            if let item = MenuKeys.path(namedIn: checked.text, in: index) {
                print("\nWalk: \(item.pathText)")
                for d in item.path.indices {
                    var spot: Shell.MenuSpot?? = .none
                    Task { spot = .some(await app.ui.menuItem(item.path, depth: d, app: info)) }
                    while spot == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
                    print("  \(item.path[d]): \(spot!.map { "\($0.frame.integral)" } ?? "not showing")")
                }
            }
            return 0
        }
        if let i = args.firstIndex(of: "--check-snap"), i + 2 < args.count, let x = Double(args[i + 1]), let y = Double(args[i + 2]) {
            // What a target at a screen pixel outlines, how long it took, and what lies under any cover there.
            let displays = Displays.current()
            guard let d = displays.first(where: { $0.pixels.left <= Int32(x) && Int32(x) < $0.pixels.right && $0.pixels.top <= Int32(y) && Int32(y) < $0.pixels.bottom })
            else { print("FAIL no display at \(x), \(y)"); return 1 }
            let p = Displays.point(x, y, on: d)
            let ui = WinUIReader()
            var result: CGRect?? = .none
            let start = Date()
            Task { result = .some(await ui.snap(p, on: d.id, app: nil)) }
            while result == nil { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
            let took = Int(Date().timeIntervalSince(start) * 1000)
            var seen = [NWElement](repeating: NWElement(), count: SnapRule.searchLimit)
            let m = Int(nw_uia_under(Int32(x), Int32(y), &seen, Int32(seen.count), Int32(SnapRule.searchBudget * 1000)))
            for e in seen.prefix(m) {
                var e = e
                let name = withUnsafeBytes(of: &e.name) { String(decodingCString: $0.bindMemory(to: UInt16.self).baseAddress!, as: UTF16.self) }
                print("  under: \(WinUIReader.role(e)) \"\(name)\" pressable \(e.pressable) \(WinUIReader.frame(e, on: d).integral)")
            }
            print("snap at \(p) took \(took) ms: \(result!.map { "\($0.integral)" } ?? "nothing")")
            return 0
        }
        if let i = args.firstIndex(of: "--check-paste"), i + 1 < args.count {
            // Files copied in Explorer (on the clipboard already), pasted into the typing box with Ctrl+V.
            func pump(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
            func key(_ vk: Int32, up: Bool) {
                var k = INPUT()
                k.type = DWORD(INPUT_KEYBOARD)
                k.ki = KEYBDINPUT(wVk: WORD(vk), wScan: 0, dwFlags: DWORD(up ? KEYEVENTF_KEYUP : 0), time: 0, dwExtraInfo: 0)
                _ = SendInput(1, &k, Int32(MemoryLayout<INPUT>.size))
                pump(0.05)
            }
            pump(1)
            app.openTyping(fromCard: false)
            pump(0.6)
            key(VK_CONTROL, up: false); key(0x56, up: false); key(0x56, up: true); key(VK_CONTROL, up: true)
            pump(1)
            let ok = app.engine.pendingFiles == [args[i + 1]] && app.typeBar.view.text.isEmpty
            print("\(ok ? "PASS" : "FAIL") files pasted into the typing box go with the question, not into the text (\(app.engine.pendingFiles))")
            return ok ? 0 : 1
        }
        if args.contains("--check-settings") {
            // Settings' cards and rows, and the tray menu's items, as the checklist has them.
            var ok = true
            func check(_ name: String, _ pass: Bool) { print("\(pass ? "PASS" : "FAIL") \(name)"); ok = ok && pass }
            let outline = app.settingsScreen.outline
            let kickers = outline.filter { $0 == $0.uppercased() && $0.count > 3 }
            check("Settings' cards have no headings, Claude's row first and as much room above a card's first row as below its last (\(kickers))",
                  kickers.isEmpty && ["Claude", "Anthropic API key"].contains(outline.first ?? "")
                    && SettingsScreen.cardTop == SettingsScreen.cardBottom)
            check("Advanced is folded until asked for", outline.contains("Fine-tuning") && !outline.contains("Hand-drawn strokes"))
            app.settingsScreen.unfoldAdvanced(true)
            let unfolded = app.settingsScreen.outline
            check("unfolded, it has the four fine-tuning switches",
                  ["Hand-drawn strokes", "Snap to buttons and fields", "Keep Navi beside the pointer", "Show Navi in screen recordings"]
                    .allSatisfy(unfolded.contains))
            app.settingsScreen.unfoldAdvanced(false)
            check("open at login waits for setup to finish (development builds never register)",
                  !LoginItem.isPackaged || UserDefaults.standard.bool(forKey: "setupGuideFinished") || !LoginItem.isOn)
            check("it has \"Let Claude look at your PC\" under Privacy", outline.contains("Let Claude look at your PC"))
            let voice = outline.filter { t in ["voice", "speak", "talk", "microphone", "read aloud", "hold to"].contains { t.lowercased().contains($0) } }
            check("no voice switches anywhere (\(voice))", voice.isEmpty)
            let menu = app.trayMenuTitles()
            check("the tray menu is Ask, New conversation, History, Add files…, a status line, Settings, Quit (\(menu))",
                  menu.count == 7 && menu[0].hasPrefix("Ask Navi") && menu[1] == "New conversation" && menu[2] == "History…"
                  && menu[3] == "Add files…" && (menu[4].hasPrefix("● ") || menu[4].hasSuffix("· Fix…")) && menu[5] == "Settings…" && menu[6] == "Quit Navi")

            // Kept lessons (in the throwaway store the checks use): Carrying on, up to four.
            for i in 1...5 {
                Bookmarks.shared.keep(Bookmark(title: "Lesson \(i)", goal: "g", outline: ["a", "b", "c"], done: ["a"],
                                               lastUsed: Date().addingTimeInterval(Double(-i) * 60)))
            }
            let withKept = app.trayMenuTitles()
            let carrying = withKept.filter { $0.hasPrefix("    Lesson") }
            check("Carrying on lists up to four kept lessons after History, each with its step and when (\(carrying.first ?? "none"))",
                  withKept.contains("Carrying on") && carrying.count == 4 && carrying[0].contains("step 2 of 3") && carrying[0].hasSuffix("today"))

            // Where given files go: with nothing kept, the next question.
            Bookmarks.shared.removeAll()
            let file = NSTemporaryDirectory() + "navi-attach-check.txt"
            FileManager.default.createFile(atPath: file, contents: Data("x".utf8))
            defer { try? FileManager.default.removeItem(atPath: file) }
            app.takeFiles([file])
            check("with no lesson and nothing kept, files go with the next question", app.engine.pendingFiles == [file])
            let ssh = (ProcessInfo.processInfo.environment["USERPROFILE"] ?? "") + #"\.ssh\known_hosts"#
            if FileManager.default.fileExists(atPath: ssh) {
                app.takeFiles([ssh])
                check("a file in a private place is refused (nothing attached)", app.engine.pendingFiles == [file])
            }
            return ok ? 0 : 1
        }
        if let i = args.firstIndex(of: "--demo-open") {
            // Each target after the flag, opened as Claude's [OPEN:…] would be; prints what happened.
            let errands = WinErrands(caption: app.caption)
            for t in args[(i + 1)...] where !t.hasPrefix("--") {
                print("open \(t): \(errands.open(t, with: nil) ?? "opened")")
                RunLoop.main.run(until: Date().addingTimeInterval(1.5))
            }
            return 0
        }
        if let i = args.firstIndex(of: "--demo-download"), i + 1 < args.count { return downloadOnce(app, args[i + 1]) }
        if let i = args.firstIndex(of: "--demo-typing"), i + 1 < args.count {
            return typeOnce(app, args[i + 1])
        }
        if args.contains("--pretend-no-claude") { app.pretendNoClaude = true; app.probeClaude() }
        // The conversation is kept between launches (text only), so a restart loses nothing.
        // Only the real app: checks and demos above never touch it.
        app.conversation.store = NaviFiles.support.appendingPathComponent("conversation.json")
        // Settings reach disk while the app runs: Foundation on Windows writes them only when asked.
        SavedSettings.keep()
        app.startTray()
        Handoff.serve { [weak app] lines in
            switch Handoff.read(lines) {
            case .show: app?.openedAgain()
            case .files(let paths): app?.takeFiles(paths)
            case nil: break
            }
        }
        // An API key's list of models, read again at each launch (the Model menu's names).
        app.checkKey()
        // Send to › Navi, once setup has finished: the installed app's alias, or this folder's exe.
        if UserDefaults.standard.bool(forKey: "setupGuideFinished") { Files.keepSendTo() }
        trace("Navi for Windows \(AppVersion.label).")
        // A public build keeps no screenshots: the app, started as the app (installed or the portable
        // folder, with no test switches), clears any a development build left. Never a development build
        // or a scripted run, so tools and checks can't empty the user's History.
        if AppVersion.kind != .development, !args.dropFirst().contains(where: { $0.hasPrefix("--") }) {
            let gone = History.shared.clearLeftoverScreenshots()
            if gone > 0 { trace("History: \(gone) screenshot\(gone == 1 ? "" : "s") left by a development build removed.") }
        }
        if !given.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 1) { app.takeFiles(Array(given)) } }
        // Open at login comes on once setup has finished (LoginItem.setupFinished); this
        // catches a finish from an earlier run.
        LoginItem.setUpOnce()
        // The first time: how Navi reaches Claude, and how to ask.
        // `--setup` opens setup wherever it has got to; `--setup-key` opens it at its first step,
        // the typing key's choices (for a look at it on a PC that has been through setup).
        if !Settings.shared.onboarded || args.contains("--setup") || args.contains("--setup-key") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { app.setup.show(atKey: args.contains("--setup-key")) }
        }
        #if DEBUG || NAVI_LEARNER
        // `--demo-learner [seconds]`: Navi clicks what it rings, as a learner would (test builds only).
        if let i = args.firstIndex(of: "--demo-learner") {
            let delay = i + 1 < args.count ? Double(args[i + 1]) ?? 2.5 : 2.5
            app.startLearner(after: delay)
        }
        // `--demo-ask "question"`: asks once, two seconds after launch, without the typing key.
        if let i = args.firstIndex(of: "--demo-ask"), i + 1 < args.count {
            let q = args[i + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { app.ask(q) }
        }
        #endif
        if args.contains("--kept-sample") {
            // Made-up kept lessons, in a throwaway store, for looking at Carrying on and History.
            let docs = WinErrands.documentsFolder() ?? #"C:\Users\Public\Documents"#
            Bookmarks.shared.keep(Bookmark(
                title: "QGIS practical 3", goal: "Buffer the roads layer by 500 m and find the schools inside it",
                outline: ["Add the roads layer", "Open Vector › Geoprocessing", "Choose Buffer", "Set the distance to 500 m",
                          "Run it", "Select schools by location"],
                done: ["Added roads.shp from the practical folder", "Opened the Vector menu", "Chose Geoprocessing Tools › Buffer",
                       "Typed 500 in Distance"],
                next: "Click Run to make the buffer layer.", stuckOn: ["Choosing the distance units"],
                app: "QGIS", files: [docs + #"\GIS\Practical 3.pdf"#], lastUsed: Date().addingTimeInterval(-26 * 3600)))
            Bookmarks.shared.keep(Bookmark(
                title: "Pivot tables in Excel", goal: "Summarise sales by region with a pivot table",
                outline: ["Select the data", "Insert › PivotTable", "Drag Region to Rows", "Drag Sales to Values"],
                done: ["Selected A1:F200"], next: "Open the Insert tab.", app: "Excel", lastUsed: Date().addingTimeInterval(-3 * 3600)))
        }
        if args.contains("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { app.settingsScreen.show() }
            if args.contains("--scroll-to-end") {
                // Pictures of the end of the page: folded, then Advanced unfolded.
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { app.settingsScreen.scrollToEnd() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { app.settingsScreen.unfoldAdvanced(true) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 4.5) { app.settingsScreen.scrollToEnd() }
            }
        }
        if args.contains("--history") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { app.historyScreen.show() }
        }
        if args.contains("--demo-tray-menu") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { app.showTrayMenu() }
        }
        if args.contains("--demo-link") {
            // A kept lesson's note with its link, the pointer resting on the link (pictures).
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                let p = app.screens.pointerLocation()
                app.light.summon()
                app.caption.read("We stopped at step 5 of 6. Ask about it any time and we'll carry on.", named: [], at: p, near: nil,
                                 wordsPerSecond: 40, colours: [:], practice: false, stay: true, pauses: [])
                app.caption.setKicker("KEPT · QGIS PRACTICAL 3")
                app.caption.answerDone(holdUntilStep: false)
                app.caption.link("Don't keep this") { trace("Test: the link was followed.") }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
                guard let r = app.caption.view.linkFrame, let d = Displays.display(at: CGPoint(x: r.midX, y: r.midY), in: Displays.current()) else { return }
                let px = Displays.pixel(CGPoint(x: r.midX, y: r.midY), on: d)
                SetCursorPos(Int32(px.x), Int32(px.y))
            }
        }
        if args.contains("--demo-lesson-hold") {
            // A lesson with a step armed, Claude scripted, held until Navi quits: files given now join it.
            app.engine.send = { _, _, onText in
                let reply = "[TOPIC:QGIS practical 3] [OUTLINE:Add the roads layer | Buffer it by 500 m | Select the schools] "
                    + "[TARGET:600,400,60:the map] We'll work on the map here. Click the map to start."
                onText(reply)
                return reply
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
                app.frontAppForTests()
                app.ask("teach me QGIS practical 3")
            }
        }
        print("\(TapTrigger.tip(app.hotkey.mode)). Its tray menu quits.")
        RunLoop.main.run()
        return 0
    }

    /// `--demo-sketch [--target x,y,w,h] [--capturable]`: the note beside the front app with a photo and a
    /// molecule looked up, a ring and a label on the screen round `target` (global points, say a real
    /// button), then the note's contract: a `pause()` let go by "go on" and by a new question, and a note
    /// asked to sit beside a window off every screen. PASS or FAIL for each; the note stays up 6 s to look at.
    static func sketchOnce(_ app: NaviApp, _ args: [String]) -> Int32 {
        func pump(_ t: Double) { RunLoop.main.run(until: Date().addingTimeInterval(t)) }
        var ok = true
        func check(_ name: String, _ pass: Bool) { print("\(pass ? "PASS" : "FAIL") \(name)"); ok = ok && pass }
        let card = app.noteCard
        let display = Displays.current().first { $0.points.contains(app.screens.pointerLocation()) } ?? Displays.current()[0]
        // Screen marks in the screenshot's pixels: here a screenshot of this display at one pixel a point.
        card.setScreens([Shell.SketchScreen(index: 1, screen: display.id, scale: 1)])
        var program = """
        say("A heat pump moves warmth instead of making it.")
        photo(10, 10, 340, 190, "heat pump", {caption: "a heat pump"})
        say("And this is caffeine.")
        molecule(60, 220, "caffeine", {view: "3d", width: 240, height: 180})
        """
        if let i = args.firstIndex(of: "--target"), i + 1 < args.count {
            let n = args[i + 1].split(separator: ",").compactMap { Double($0) }
            if n.count == 4 {
                // Screen pixels to points from the display's top-left: a one-point-a-pixel screenshot.
                let tl = Displays.point(n[0], n[1], on: display), br = Displays.point(n[0] + n[2], n[1] + n[3], on: display)
                let x = tl.x - display.points.minX, y = display.points.maxY - tl.y, w = br.x - tl.x, h = tl.y - br.y
                program += "\nscreen.ring(\(Int(x)), \(Int(y)), \(Int(w)), \(Int(h)))\nscreen.label(\(Int(x + w + 12)), \(Int(y + h / 2)), \"this one\")"
            }
        }
        card.show(title: "Heat pumps", program: program, append: false, reading: 4, on: display.id)
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !card.state().contains(where: { $0.lowercased().contains("caffeine") }) { pump(0.2) }
        pump(4)
        print("Note state: \(card.state())")
        check("the note is up beside the app, on a screen", card.isShown && Displays.current().contains { $0.points.intersects(card.frame) })
        check("the photo is in the note's parts", card.state().contains { $0.lowercased().contains("photo") || $0.lowercased().contains("heat pump") })
        check("the molecule is in the note's parts", card.state().contains { $0.lowercased().contains("caffeine") })
        pump(6)
        // pause(): "go on" lets it go, and so does moving on (a new question finishes the note).
        var released = false
        Task { await card.waitForUser(); released = true }
        pump(1.5)
        check("a pause waits for \"go on\"", !released)
        card.finishNow()
        pump(0.3)
        check("a new question lets the pause go", released)
        released = false
        Task { await card.waitForUser(); released = true }
        pump(1)
        card.clickGoOn()
        pump(1)
        check("clicking \"go on\" lets the pause go", released)
        // Beside a window off every screen, the note still opens on one.
        card.hide()
        card.windowFrame = { CGRect(x: -9000, y: -9000, width: 800, height: 600) }
        card.show(title: "Off screen", program: "say(\"hi\")\nbox(20, 20, \"here\")", append: false, reading: 1, on: display.id)
        pump(2)
        let f = card.frame
        check("a note for a window off every screen opens on a screen (\(Int(f.minX)),\(Int(f.minY)))",
              Displays.current().contains { $0.points.insetBy(dx: -1, dy: -1).contains(f) })
        card.hide()
        return ok ? 0 : 1
    }

    /// `--sketch-check [--corpus <folder>] [--record]`: the sketch engine's own checks (layout,
    /// pacing, the sandbox) in a page the user never sees, each as PASS or FAIL; then a corpus of
    /// real programs Claude wrote, each laid out (`Sketch.layoutOf`) and compared with its golden
    /// `.json`. `--record` writes the goldens again, once a layout change has been looked at.
    static func sketchCheck(_ args: [String]) -> Int32 {
        SetProcessDpiAwarenessContext(perMonitorAwareV2)
        _ = OleInitialize(nil)
        let web = WinWeb(layer: false)
        var result: Int32?
        var failedBefore = 0
        let corpusDir = args.firstIndex(of: "--corpus").flatMap { $0 + 1 < args.count ? URL(fileURLWithPath: args[$0 + 1]) : nil }
        let record = args.contains("--record")
        let names = corpusDir.map { ((try? FileManager.default.contentsOfDirectory(atPath: $0.path)) ?? []).filter { $0.hasSuffix(".js") }.sorted() } ?? []
        var same = 0, changed = 0
        func layOut(_ i: Int) {
            guard let dir = corpusDir, i < names.count else {
                if corpusDir != nil { print("\(same) same, \(changed) \(record ? "recorded" : "changed") of \(names.count) (sketch corpus)") }
                result = failedBefore == 0 && (record || changed == 0) ? 0 : 1
                return
            }
            guard let program = try? String(contentsOf: dir.appendingPathComponent(names[i]), encoding: .utf8) else { return layOut(i + 1) }
            web.run("(async () => { try { chrome.webview.postMessage({ corpus: \(i), out: await Sketch.layoutOf(\(WinNoteCard.json(program))) }); } "
                    + "catch (e) { chrome.webview.postMessage({ corpus: \(i), failed: String(e) }); } })()")
        }
        web.onMessage = { m in
            if let list = m["selfTest"] as? [[String: Any]] {
                for t in list {
                    let ok = t["ok"] as? Bool ?? false
                    if !ok { failedBefore += 1 }
                    print("\(ok ? "PASS" : "FAIL") sketch engine: \(t["name"] ?? "?")\(ok ? "" : "  — \(t["detail"] ?? "")")")
                }
                print("\(list.count - failedBefore) PASS, \(failedBefore) FAIL (sketch engine)")
                layOut(0)
            } else if let e = m["selfTestError"] as? String {
                print("FAIL sketch engine: self-tests didn't run (\(e))")
                result = 1
            } else if let i = m["corpus"] as? Int, i < names.count, let dir = corpusDir {
                let golden = dir.appendingPathComponent(names[i]).deletingPathExtension().appendingPathExtension("json")
                guard let now = m["out"] as? String else {
                    print("FAIL sketch corpus: \(names[i]) didn't lay out (\(m["failed"] ?? "?"))")
                    changed += 1
                    return layOut(i + 1)
                }
                let was = (try? String(contentsOf: golden, encoding: .utf8))?.replacingOccurrences(of: "\r\n", with: "\n")
                if was == now { same += 1 }
                else if record { try? now.write(to: golden, atomically: true, encoding: .utf8); changed += 1; print("RECORDED sketch corpus: \(names[i])") }
                else {
                    changed += 1
                    print("CHANGED sketch corpus: \(names[i])")
                    let a = (was ?? "").split(separator: "\n").map(String.init), b = now.split(separator: "\n").map(String.init)
                    for l in a where !b.contains(l) { print("   - \(l)") }
                    for l in b where !a.contains(l) { print("   + \(l)") }
                }
                layOut(i + 1)
            }
        }
        web.onTrouble = { print("FAIL sketch engine: \($0)"); result = 1 }
        web.onLoad = {
            web.run("(async () => { try { chrome.webview.postMessage({ selfTest: await navi.selfTest() }); } "
                    + "catch (e) { chrome.webview.postMessage({ selfTestError: String(e) }); } })()")
        }
        // Shown far off every screen, so the page runs as a visible one would (timers aren't throttled).
        nw_web_place(web.handle, -32000, -32000, 400, 400, 1)
        web.load(WinNoteCard.page())
        let deadline = Date().addingTimeInterval(180)
        while result == nil && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        if result == nil { print("FAIL sketch engine: no answer in 180 s") }
        return result ?? 1
    }

    /// One question through the whole engine and Claude, then quit: what was said,
    /// when the first words came, what was drawn, and the frame timing meanwhile.
    static func askOnce(_ app: NaviApp, _ question: String, clickSteps: Bool, declineOffers: Bool = false, last: Bool = true) -> Int32 {
        let started = Date()
        app.caption.forgetFirstLit()
        app.renderer.keepStats = true
        app.renderer.resetStats()
        if clickSteps { app.demoClickSteps = true }
        // Tests answer a download offer "Not now" after 3 s: nothing downloads without the user's click.
        if declineOffers {
            app.caption.offerShown = { [weak app] in
                DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
                    guard let app, app.caption.offer?.phase == .asking else { return }
                    trace("Test: answering the offer Not now.")
                    app.caption.onOfferChoice?(false)
                }
            }
        }
        app.frontAppForTests()
        app.ask(question)
        // Until a turn has finished after the last start of work, no step is armed, and 2 s pass.
        let deadline = Date().addingTimeInterval(240)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            Renderer.shared.checkDisplays()
            if app.lastFinished > app.lastWorking, app.engine.lesson?.armed == nil, !app.engine.waitingForReply,
               Date().timeIntervalSince(app.lastFinished) > 2 { break }
        }
        let firstWord = app.caption.firstLit.map { $0.timeIntervalSince(started) }
        var sentences: [String] = []
        sentences.append(app.engine.lastSentence)
        let total = Date().timeIntervalSince(started)
        print("question: \(question)")
        print("first words after: \(firstWord.map { String(format: "%.2f s", $0) } ?? "none")")
        print("finished after: \(String(format: "%.1f s", total))")
        print("marks on screen at the end: \(app.overlay.markAreas.count); last sentence: \(app.engine.lastSentence)")
        print(app.renderer.stats.summary("frames during the turn"))
        app.renderer.keepStats = false
        if last { app.renderer.stop() }
        return firstWord == nil ? 1 : 0
    }
}

extension AppMain {
    /// The real way in, with injected keys: a tap of right Ctrl, the question typed
    /// key by key in the keyboard's own layout, then Enter; then as `askOnce`.
    static func typeOnce(_ app: NaviApp, _ question: String) -> Int32 {
        func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func key(_ vk: Int32, up: Bool) {
            var i = INPUT()
            i.type = DWORD(INPUT_KEYBOARD)
            var flags = DWORD(up ? KEYEVENTF_KEYUP : 0)
            if vk == VK_RCONTROL { flags |= DWORD(KEYEVENTF_EXTENDEDKEY) }
            i.ki = KEYBDINPUT(wVk: WORD(vk), wScan: 0, dwFlags: flags, time: 0, dwExtraInfo: 0)
            _ = SendInput(1, &i, Int32(MemoryLayout<INPUT>.size))
            pump(0.02)
        }
        pump(1)
        app.hotkey.mode = TapTrigger.defaultMode   // this run taps right Ctrl, whatever key is saved (not saved)
        key(VK_RCONTROL, up: false); key(VK_RCONTROL, up: true)
        pump(0.6)
        guard app.typeBar.isOpen else { print("FAIL the type bar didn't open on a tap of right Ctrl"); return 1 }
        print("PASS a tap of right Ctrl opens the type bar")
        let layout = GetKeyboardLayout(GetWindowThreadProcessId(GetForegroundWindow(), nil))
        for unit in question.utf16 {
            let scan = VkKeyScanExW(WCHAR(unit), layout)
            guard scan != -1 else { continue }
            let vk = Int32(scan & 0xFF), shift = (scan >> 8) & 1 != 0
            if shift { key(VK_LSHIFT, up: false) }
            key(vk, up: false); key(vk, up: true)
            if shift { key(VK_LSHIFT, up: true) }
        }
        pump(0.3)
        let typed = app.typeBar.view.text
        print(typed == question ? "PASS typed into the type bar: \(typed)" : "FAIL the type bar holds \"\(typed)\", not \"\(question)\"")
        if let shot = ProcessInfo.processInfo.environment["NAVI_SHOT"] { _ = shot }
        pump(1.2)   // time for a picture of the bar
        let started = Date()
        app.renderer.keepStats = true
        key(VK_RETURN, up: false); key(VK_RETURN, up: true)
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            if app.lastFinished > app.lastWorking, app.engine.lesson?.armed == nil, Date().timeIntervalSince(app.lastFinished) > 2 { break }
        }
        let firstWord = app.caption.firstLit.map { $0.timeIntervalSince(started) }
        print("first words after Enter: \(firstWord.map { String(format: "%.2f s", $0) } ?? "none")")
        print(app.renderer.stats.summary("frames"))
        app.renderer.stop()
        return typed == question && firstWord != nil ? 0 : 1
    }
}

extension AppMain {
    /// Mark mode with real (injected) mouse strokes: a ring, an arrow taken back with
    /// Ctrl+Z, an underline; then an empty Enter, which asks about the marks.
    /// Every mouse press is first checked to land on Navi's own drawing layer.
    static func markOnce(_ app: NaviApp) -> Int32 {
        func pump(_ s: Double) { RunLoop.main.run(until: Date().addingTimeInterval(s)) }
        func key(_ vk: Int32, up: Bool) {
            var i = INPUT()
            i.type = DWORD(INPUT_KEYBOARD)
            i.ki = KEYBDINPUT(wVk: WORD(vk), wScan: 0, dwFlags: DWORD(up ? KEYEVENTF_KEYUP : 0), time: 0, dwExtraInfo: 0)
            _ = SendInput(1, &i, Int32(MemoryLayout<INPUT>.size))
            pump(0.03)
        }
        let vx = GetSystemMetrics(SM_XVIRTUALSCREEN), vy = GetSystemMetrics(SM_YVIRTUALSCREEN)
        let vw = GetSystemMetrics(SM_CXVIRTUALSCREEN), vh = GetSystemMetrics(SM_CYVIRTUALSCREEN)
        func mouse(_ p: POINT, _ flags: Int32) {
            var i = INPUT()
            i.type = DWORD(INPUT_MOUSE)
            i.mi = MOUSEINPUT(dx: LONG((Double(p.x - vx) + 0.5) * 65535 / Double(vw - 1)), dy: LONG((Double(p.y - vy) + 0.5) * 65535 / Double(vh - 1)),
                              mouseData: 0, dwFlags: DWORD(flags | MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK), time: 0, dwExtraInfo: 0)
            _ = SendInput(1, &i, Int32(MemoryLayout<INPUT>.size))
            pump(0.012)
        }
        func ours(_ p: POINT) -> Bool {
            guard let hit = WindowFromPoint(p) else { return false }
            var pid: DWORD = 0
            GetWindowThreadProcessId(hit, &pid)
            return pid == GetCurrentProcessId()
        }
        /// One stroke through `points` (physical pixels); false if a press wouldn't land on Navi.
        func stroke(_ points: [POINT]) -> Bool {
            guard let first = points.first, ours(first) else { return false }
            mouse(first, 0)
            mouse(first, MOUSEEVENTF_LEFTDOWN)
            for p in points.dropFirst() { mouse(p, 0) }
            mouse(points.last!, MOUSEEVENTF_LEFTUP)
            pump(0.5)
            return true
        }
        var saved = POINT()
        GetCursorPos(&saved)
        defer { SetCursorPos(saved.x, saved.y) }

        pump(1)
        app.startMarking()
        pump(0.6)
        guard app.markMode.isDrawing else { print("FAIL Mark mode didn't start"); return 1 }
        print("PASS Mark mode is on, with the type bar open")
        guard let d = Displays.current().first else { return 1 }
        let cx = (d.pixels.left + d.pixels.right) / 2, cy = (d.pixels.top + d.pixels.bottom) / 2
        let ring = (0...48).map { i -> POINT in
            let a = Double(i) / 44 * 2 * .pi   // a little past the start, as a hand does
            return POINT(x: cx + Int32(260 * cos(a)), y: cy - 120 + Int32(110 * sin(a)))
        }
        guard stroke(ring) else { print("FAIL a stroke wouldn't have landed on Navi's layer: nothing was pressed"); return 1 }
        let arrow = (0...20).map { i in POINT(x: cx - 500 + Int32(i * 12), y: cy + 260 - Int32(i * 8)) }
        _ = stroke(arrow)
        print(app.markMode.marks.map(\.kind) == [.ring, .arrow] ? "PASS a loop became a ring and a slanted stroke an arrow"
              : "FAIL marks are \(app.markMode.marks.map(\.kind))")
        key(VK_LCONTROL, up: false); key(0x5A, up: false); key(0x5A, up: true); key(VK_LCONTROL, up: true)
        pump(0.4)
        print(app.markMode.marks.count == 1 ? "PASS Ctrl+Z took back the arrow" : "FAIL after Ctrl+Z: \(app.markMode.marks.count) marks")
        let line = (0...24).map { i in POINT(x: cx - 300 + Int32(i * 25), y: cy + 160) }
        _ = stroke(line)
        print(app.markMode.marks.map(\.kind) == [.ring, .underline] ? "PASS a flat stroke became an underline"
              : "FAIL marks are \(app.markMode.marks.map(\.kind))")
        _ = stroke([POINT(x: cx + 380, y: cy + 160)])
        print(app.markMode.marks.last?.kind == .point ? "PASS a tap became a point" : "FAIL marks are \(app.markMode.marks.map(\.kind))")
        print(app.typeBar.view.markTitle == " 3 marks" ? "PASS the type bar says \"3 marks\"" : "FAIL the type bar says \"\(app.typeBar.view.markTitle)\"")
        pump(1.5)   // time for a picture
        // ↩ while drawing asks with the marks (Esc would put them and the bar away, 2026-11-18).
        let started = Date()
        app.renderer.keepStats = true
        key(VK_RETURN, up: false); key(VK_RETURN, up: true)
        let deadline = Date().addingTimeInterval(180)
        while Date() < deadline {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
            if app.lastFinished > app.lastWorking, app.engine.lesson?.armed == nil, Date().timeIntervalSince(app.lastFinished) > 2 { break }
        }
        let firstWord = app.caption.firstLit.map { $0.timeIntervalSince(started) }
        print("first words after Enter: \(firstWord.map { String(format: "%.2f s", $0) } ?? "none")")
        // As on the Mac, the marks stay up beside the answer and go when the screen clears.
        let stillUp = app.markMode.marks.count
        app.clearScreen()
        pump(0.5)
        print(stillUp == 3 && app.markMode.marks.isEmpty ? "PASS the marks stayed up with the answer and cleared with the screen"
              : "FAIL \(stillUp) marks with the answer, \(app.markMode.marks.count) after clearing")
        print(app.renderer.stats.summary("frames"))
        app.renderer.stop()
        return firstWord == nil ? 1 : 0
    }
}

extension AppMain {
    /// Stopping in the middle of an answer (the Navi key, then Stop on the reply line): everything stops, nothing stray turns up
    /// afterwards from the reply still streaming in, and the next question works.
    static func interruptOnce(_ app: NaviApp) -> Int32 {
        func pump(_ s: Double) {
            let end = Date().addingTimeInterval(s)
            while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.02)) }
        }
        func check(_ name: String, _ ok: Bool) -> Bool { print("\(ok ? "PASS" : "FAIL") \(name)"); return ok }
        var ok = true
        app.renderer.keepStats = true
        app.frontAppForTests()
        app.caption.forgetFirstLit()
        app.ask("explain the main parts of what is on my screen, pointing at each")
        let deadline = Date().addingTimeInterval(60)
        while app.caption.firstLit == nil && Date() < deadline { pump(0.05) }
        ok = check("the long answer started", app.caption.firstLit != nil) && ok
        pump(2.5)
        let drawing = app.overlay.hasDrawings
        // Esc in the app in front is the app's now (2026-11-05): the Navi key cuts in with the reply
        // line, and its Stop stops everything.
        ok = check("the Navi key mid-answer opens the reply line", app.engine.interject() && app.caption.replying) && ok
        app.caption.onStop?()
        pump(0.8)
        ok = check("Stop mid-answer clears the words and the marks (marks were up: \(drawing))",
                   !app.caption.isShowing && !app.overlay.hasDrawings) && ok
        ok = check("no lesson and no beats left playing (lesson: \(app.engine.lesson != nil), beats: \(app.engine.beatsPlaying))",
                   app.engine.lesson == nil && !app.engine.beatsPlaying) && ok
        pump(5)
        print("after 5 s: beats playing \(app.engine.beatsPlaying), waiting for a reply \(app.engine.waitingForReply)")
        ok = check("nothing stray appears in the next 5 s", !app.caption.isShowing && !app.overlay.hasDrawings) && ok
        app.caption.forgetFirstLit()
        let asked = Date()
        app.ask("where is the search box?")
        let again = Date().addingTimeInterval(60)
        while app.caption.firstLit == nil && Date() < again { pump(0.05) }
        ok = check("the next question answers after an interruption (first words \(app.caption.firstLit.map { String(format: "%.2f s", $0.timeIntervalSince(asked)) } ?? "never"))",
                   app.caption.firstLit != nil) && ok
        let finish = Date().addingTimeInterval(60)
        while !(app.lastFinished > app.lastWorking) && Date() < finish { pump(0.05) }
        print(app.renderer.stats.summary("frames"))
        app.renderer.stop()
        return ok ? 0 : 1
    }
}

extension NaviApp {
    /// Tests ask about whatever app is in front, as typing would.
    func frontAppForTests() { refreshFrontApp() }
}

extension AppMain {
    /// `--demo-offer`: the download card in the caption, floating and then docked,
    /// driven by hand (no network, nothing saved): a sentence appears whole, the file is
    /// offered, Download is taken, the lamp line runs, "Saved to Downloads", put away.
    /// `--demo-rest [folder] [--capturable]`: the reply hint under a finished answer, a reply being
    /// typed, a waiting lesson's chips (beside the work, then away from it), and the ask bar's ×
    /// and Done, each held a moment to look at. With a folder (and --capturable) it saves a
    /// picture of each: only the panel and a small margin round it.
    static func restOnce(_ app: NaviApp, shots: String?) -> Int32 {
        func pump(_ s: Double) {
            let end = Date().addingTimeInterval(s)
            while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)); app.renderer.checkDisplays() }
        }
        var ok = true
        func check(_ name: String, _ pass: Bool) { print("\(pass ? "PASS" : "FAIL") \(name)"); ok = ok && pass }
        let screens = WinScreens()
        let screen = screens.screenUnderPointer()
        guard let f = screens.frame(of: screen) else { return 1 }
        func shot(_ name: String, _ frame: CGRect) {
            guard let shots else { return }
            let r = frame.insetBy(dx: -20, dy: -20)
            let rect = CGRect(x: r.minX - f.minX, y: f.maxY - r.maxY, width: r.width, height: r.height)
            var data: Data?
            let done = DispatchSemaphore(value: 0)
            Task { data = await Capture.crop(screen, rect); done.signal() }
            while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
            let path = shots + "\\" + name + ".jpg"
            let saved = (try? data?.write(to: URL(fileURLWithPath: path))) != nil
            print("\(saved ? "saved" : "couldn't save") \(path)")
        }
        let p = CGPoint(x: f.midX - 200, y: f.midY + 60)
        app.light.summon()
        app.light.fly(to: p, clear: 10)
        pump(1)
        let cap = app.caption
        cap.read("Insert is on the ribbon, third from the left.", named: ["Insert"], at: p, near: p,
                 wordsPerSecond: 12, colours: [:], practice: false, stay: false, pauses: [])
        pump(1.5)
        cap.answerDone(holdUntilStep: false)
        cap.restLine()
        pump(1)
        check("a finished answer rests with the reply hint (\(cap.view.rest ?? "nil"))",
              cap.view.rest == TapTrigger.replyHint(app.hotkey.mode) && cap.view.choices.isEmpty)
        shot("1-reply-hint", cap.view.frame)
        cap.takeReply()
        cap.lineText = "and where is"
        pump(1)
        check("the reply line takes the hint's place", cap.answering && cap.view.rest == nil && cap.lineText == "and where is")
        shot("2-reply-line", cap.view.frame)
        cap.leaveLine()
        pump(0.6)
        check("a click elsewhere leaves the line up with its words", cap.answering && cap.lineLeft && cap.lineText == "and where is")
        shot("3-line-left", cap.view.frame)
        cap.endAnswer()
        cap.restLine()
        pump(0.4)
        cap.wait(kicker: "When you're ready", text: "", away: false, on: screen)
        pump(1)
        check("a waiting lesson's choices are chips under the words (\(cap.view.choices.map(\.title)))",
              cap.view.choices.count == 4 && cap.view.rest != nil && cap.choiceAreas.count == 4)
        shot("4-waiting-chips", cap.view.frame)
        cap.endWait()
        cap.hide()
        pump(0.6)
        cap.wait(kicker: "Paused · 2 of 5", text: "Choose Buffer from the Geoprocessing Tools menu.", away: true, on: screen)
        pump(1.2)
        check("away from the lesson's app, the sentence and chips dock on its screen", cap.isShowing && cap.waitAway && cap.view.choices.count == 4)
        shot("5-waiting-away", cap.view.frame)
        cap.endWait()
        pump(0.6)
        check("and go together when the wait ends", !cap.isShowing)
        // The ask bar: its ×, and Mark reading Done while they draw.
        app.typeBar.open(topic: "Pivot tables", app: nil, at: p)
        pump(1)
        shot("6-bar", app.typeBar.view.frame)
        app.markMode.begin()
        pump(1)
        check("while drawing, the bar's button reads Done (\(app.typeBar.view.markTitle))", app.typeBar.view.markTitle == " Done")
        shot("7-bar-drawing", app.typeBar.view.frame)
        app.markMode.finish()
        pump(0.6)
        check("and Mark again once drawing stops (\(app.typeBar.view.markTitle))", app.typeBar.view.markTitle == " Mark")
        app.markMode.clear()
        app.typeBar.close()
        app.light.comeBack()
        pump(0.6)
        return ok ? 0 : 1
    }

    /// `--demo-calm`: the calm pane on the screen as it is now. Looks at the screen (as a question
    /// does), asks from the middle of its busiest part, and says how much text the words cover where they settle,
    /// beside where they'd have gone before; then a short sentence, which should keep the place
    /// and width. Numbers only: no picture is kept.
    static func calmOnce(_ app: NaviApp) -> Int32 {
        func pump(_ s: Double) {
            let end = Date().addingTimeInterval(s)
            while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)); app.renderer.checkDisplays() }
        }
        var ok = true
        func check(_ name: String, _ pass: Bool) { print("\(pass ? "PASS" : "FAIL") \(name)"); ok = ok && pass }
        let screens = WinScreens()
        let screen = screens.screenUnderPointer()
        guard let f = screens.frame(of: screen), (try? Capture.takeAll()) != nil else { print("FAIL couldn't look at the screen"); return 1 }
        let maps = InkMap.latest
        func busy(_ r: CGRect) -> Double { InkMap.busy(in: r, on: maps) }
        print(String(format: "The screen: %.0f%% of it has text or controls; %d map(s).", busy(f) * 100, maps.count))
        // Asked from the middle of the busiest part of the screen: where an editor's code would be.
        var p = CGPoint(x: f.midX, y: f.midY), most = -1.0
        for y in stride(from: Double(f.minY) + 160, to: Double(f.maxY) - 160, by: 40) {
            for x in stride(from: Double(f.minX) + 240, to: Double(f.maxX) - 240, by: 40) {
                let b = busy(CGRect(x: x - 180, y: y - 100, width: 360, height: 200))
                if b > most { most = b; p = CGPoint(x: x, y: y) }
            }
        }
        print(String(format: "Asked from the busiest part: %.0f%% of the 360 by 200 round it has text.", most * 100))
        let long = "Each run is saved under its own name, so the second doesn't overwrite the first."
        func settled(calm: Bool, _ sentences: [(String, CGPoint)]) -> [CGRect] {
            CaptionView.calm = calm
            app.caption.hide()
            pump(0.5)
            return sentences.map { s, near in
                app.caption.read(s, named: [], at: p, near: near, wordsPerSecond: 40, colours: [:], practice: false, stay: false, pauses: [])
                pump(1.6)
                return app.caption.view.frame
            }
        }
        app.light.summon()
        app.light.fly(to: p, clear: 10)
        pump(1)
        let before = settled(calm: false, [(long, p)])
        let now = settled(calm: true, [(long, p), ("Run it.", CGPoint(x: p.x + 60, y: p.y - 30))])
        app.caption.hide()
        app.light.comeBack()
        pump(0.5)
        print(String(format: "As it was: %.1f%% of the pane over text. Calm: %.1f%%.", busy(before[0]) * 100, busy(now[0]) * 100))
        check("the words cover no more text than before, and little of it", busy(now[0]) <= busy(before[0]) + 0.005 && busy(now[0]) < max(0.05, busy(before[0]) / 2))
        check("the pane is on the screen it was asked on", f.insetBy(dx: -1, dy: -1).contains(now[0]))
        check("a short sentence after the long one keeps the place and the width",
              abs(now[1].width - now[0].width) < 1 && abs(now[1].minX - now[0].minX) < 1 && abs(now[1].maxY - now[0].maxY) < 1)
        return ok ? 0 : 1
    }

    static func offerOnce(_ app: NaviApp) -> Int32 {
        func pump(_ s: Double) {
            let end = Date().addingTimeInterval(s)
            while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)); app.renderer.checkDisplays() }
        }
        func check(_ name: String, _ ok: Bool) -> Bool { print("\(ok ? "PASS" : "FAIL") \(name)"); return ok }
        var ok = true
        let screens = WinScreens()
        guard let f = screens.frame(of: screens.screenUnderPointer()) else { return 1 }
        let p = CGPoint(x: f.midX - 200, y: f.midY + 60)
        app.light.summon()
        app.light.fly(to: p, clear: 10)
        pump(1)
        // While Claude uses a tool, the wait says so: a web search, or reading the PC.
        func shown() -> String { app.caption.view.words.map(\.text).joined(separator: " ") }
        NotificationCenter.default.post(name: .naviLookingUp, object: "WebSearch")
        pump(0.3)
        ok = check("a web search shows \"Looking it up…\" (\(shown()))", shown() == "Looking it up…") && ok
        NotificationCenter.default.post(name: .naviLookingUp, object: "Read")
        pump(0.3)
        ok = check("reading a file shows \"Checking your PC…\" (\(shown()))", shown() == "Checking your PC…") && ok
        app.caption.hide()
        pump(0.5)
        var choice: Bool?
        app.caption.onOfferChoice = { choice = $0 }
        for docked in [false, true] {
            app.caption.read("Here's the Open Duck Mini model file from the project's repository.", named: ["Open Duck Mini"], at: p, near: p,
                             wordsPerSecond: 6, colours: [:], practice: false, stay: false, pauses: [])
            if docked { _ = app.caption.dockIfClear() }
            pump(0.8)
            app.caption.offer(file: "open_duck_mini_v2.xml", size: 38_912, from: "github.com")
            pump(2)
            ok = check("the caption holds up while the card asks\(docked ? " (docked)" : "")", app.caption.isShowing && app.caption.offer?.phase == .asking) && ok
            choice = true   // as if Download were clicked
            for i in 0...10 { app.caption.setOffer(.downloading, progress: Double(i) / 10); pump(0.18) }
            app.caption.setOffer(.saved)
            pump(1.8)
            app.caption.endOffer()
            pump(0.6)
            ok = check("the card goes and the caption carries on\(docked ? " (docked)" : "")", app.caption.offer == nil && app.caption.isShowing) && ok
            app.caption.hide()
            pump(0.8)
        }
        app.caption.read("Shall I download it?", named: [], at: p, near: p, wordsPerSecond: 6, colours: [:], practice: false, stay: false, pauses: [])
        app.caption.offer(file: "setup.msi", size: nil, from: "example.com")
        pump(0.5)
        choice = nil
        app.caption.hide()
        ok = check("putting the caption away while it asks counts as Not now", choice == false) && ok
        _ = choice
        pump(0.5)
        app.renderer.stop()
        return ok ? 0 : 1
    }
}

extension AppMain {
    /// `--demo-download <link>`: the real download path for one small file, Download taken by
    /// the test (as a click would): the card, the lamp line, Downloads, Mark of the Web. The
    /// file is deleted afterwards.
    static func downloadOnce(_ app: NaviApp, _ link: String) -> Int32 {
        func pump(_ s: Double) {
            let end = Date().addingTimeInterval(s)
            while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)); app.renderer.checkDisplays() }
        }
        func check(_ name: String, _ ok: Bool) -> Bool { print("\(ok ? "PASS" : "FAIL") \(name)"); return ok }
        let screens = WinScreens()
        let p = screens.pointerLocation()
        let errands = WinErrands(caption: app.caption)
        app.caption.read("Here's that file.", named: [], at: p, near: p, wordsPerSecond: 6, colours: [:], practice: false, stay: false, pauses: [])
        pump(0.6)
        var result: (path: String?, problem: String?)?
        errands.offerDownload(link) { path, problem in result = (path, problem) }
        let asked = Date()
        while app.caption.offer == nil, Date().timeIntervalSince(asked) < 6 { pump(0.05) }
        var ok = check("the card asks first (\(app.caption.offer?.detail ?? "no card"))", app.caption.offer?.phase == .asking)
        pump(1.5)
        app.caption.onOfferChoice?(true)
        let started = Date()
        while result == nil, Date().timeIntervalSince(started) < 60 { pump(0.05) }
        guard let path = result?.path else { _ = check("it downloaded: \(result?.problem ?? "timed out")", false); return 1 }
        let zone = (try? String(contentsOfFile: path + ":Zone.Identifier", encoding: .utf8)) ?? ""
        let downloads = WinErrands.downloadsFolder() ?? "?"
        ok = check("it was saved to Downloads (\((path as NSString).lastPathComponent))", path.hasPrefix(downloads)) && ok
        ok = check("marked as from the internet, the mark moved with it into Downloads", zone.contains("ZoneId=3") && zone.contains("HostUrl=")) && ok
        ok = check("the card is put away after", app.caption.offer == nil) && ok
        try? FileManager.default.removeItem(atPath: path)
        print("(deleted the test file again)")

        // Decision 13: Esc while the card asks puts it away, and the engine hears "cancelled".
        app.caption.read("Here's that file again.", named: [], at: p, near: p, wordsPerSecond: 6, colours: [:], practice: false, stay: false, pauses: [])
        pump(0.4)
        result = nil
        errands.offerDownload(link) { path, problem in result = (path, problem) }
        let again = Date()
        while app.caption.offer == nil, Date().timeIntervalSince(again) < 6 { pump(0.05) }
        errands.cancel()
        pump(0.3)
        ok = check("Esc while the card asks puts it away and nothing carries on (\(result?.problem ?? "no answer"))",
                   app.caption.offer == nil && result?.path == nil && result?.problem == "cancelled") && ok
        app.caption.hide()
        pump(0.5)
        app.renderer.stop()
        return ok ? 0 : 1
    }
}

extension AppMain {
    /// `--demo-showing`: which apps can be seen on each display right now, as a lesson would be
    /// told (`WinUIReader.showing`). Words only: app names and counts, no window titles; nothing is drawn.
    private static func showingOnce(_ app: NaviApp) -> Int32 {
        let own = Int32(GetCurrentProcessId()), windows = NaviApp.onScreenWindows(), displays = Displays.current()
        let front = app.ui.frontmostPID()
        var seen: [Int32] = []
        for w in windows where w.pid != own && !seen.contains(w.pid) { seen.append(w.pid) }
        print("\(windows.count) windows of \(seen.count) apps on \(displays.count) display\(displays.count == 1 ? "" : "s")")
        var showingFront = false
        for pid in seen {
            let name = WinUIReader.info(pid).name ?? "an app"
            let count = windows.filter { $0.pid == pid }.count
            let on = displays.enumerated().filter { app.ui.showing(pid, on: $0.element.id) == true }.map { "\($0.offset + 1)" }
            if pid == front, !on.isEmpty { showingFront = true }
            print("  \(name)\(pid == front ? " (in front)" : ""): \(count) window\(count == 1 ? "" : "s"), "
                  + (on.isEmpty ? "not showing" : "showing on display \(on.joined(separator: ", "))"))
        }
        print(showingFront ? "PASS the app in front is showing" : "FAIL the app in front is not showing (something invisible lies over it?)")
        return showingFront ? 0 : 1
    }

    /// `--demo-steps`: a lesson's double-click, typing and scroll steps, end to end through the
    /// real hooks, screen reading and engine, with Claude's replies scripted (no Claude). It
    /// drives a window titled "Navi step test" in another process (a text box with "hello" on
    /// its first line and "Rendering settings" far below) with real input, as a person would.
    static func stepsOnce(_ app: NaviApp) -> Int32 {
        func pump(_ s: Double) {
            let end = Date().addingTimeInterval(s)
            while Date() < end { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01)); app.renderer.checkDisplays() }
        }
        func wait(_ s: Double, until done: () -> Bool) -> Bool {
            let end = Date().addingTimeInterval(s)
            while Date() < end { if done() { return true }; pump(0.05) }
            return done()
        }
        var ok = true
        func check(_ name: String, _ pass: Bool) { print("\(pass ? "PASS" : "FAIL") \(name)"); ok = ok && pass }
        guard let win = FindWindowW(nil, Array("Navi step test".utf16) + [0]) else { print("FAIL no \"Navi step test\" window"); return 1 }
        var r = RECT()
        GetWindowRect(win, &r)
        guard let d = Displays.current().first else { return 1 }
        let pw = Int(d.pixels.right - d.pixels.left), ph = Int(d.pixels.bottom - d.pixels.top)
        let out = Capture.outputSize(width: pw, height: ph, scale: d.scale)
        let k = Double(out.0) / Double(pw)
        // The first line of the text box, in physical pixels and in screenshot pixels.
        let word = POINT(x: r.left + 70, y: r.top + 95)
        let sx = Int(Double(word.x - d.pixels.left) * k), sy = Int(Double(word.y - d.pixels.top) * k)
        let middle = POINT(x: (r.left + r.right) / 2, y: (r.top + r.bottom) / 2)

        let vx = GetSystemMetrics(SM_XVIRTUALSCREEN), vy = GetSystemMetrics(SM_YVIRTUALSCREEN)
        let vw = GetSystemMetrics(SM_CXVIRTUALSCREEN), vh = GetSystemMetrics(SM_CYVIRTUALSCREEN)
        func mouse(_ p: POINT, _ flags: Int32, wheel: Int32 = 0) {
            var i = INPUT()
            i.type = DWORD(INPUT_MOUSE)
            i.mi = MOUSEINPUT(dx: LONG((Double(p.x - vx) + 0.5) * 65535 / Double(vw - 1)), dy: LONG((Double(p.y - vy) + 0.5) * 65535 / Double(vh - 1)),
                              mouseData: DWORD(bitPattern: wheel), dwFlags: DWORD(flags | MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK),
                              time: 0, dwExtraInfo: 0)
            send(i)
        }
        // Sent from another thread, as a person's input arrives, while this one keeps running.
        func send(_ input: INPUT) {
            let sent = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                var i = input
                _ = SendInput(1, &i, Int32(MemoryLayout<INPUT>.size))
                sent.signal()
            }
            while sent.wait(timeout: .now()) == .timedOut { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
        }
        func click(_ p: POINT) { mouse(p, MOUSEEVENTF_LEFTDOWN); pump(0.03); mouse(p, MOUSEEVENTF_LEFTUP); pump(0.03) }
        /// Two clicks 80 ms apart, timed off the main thread, as a mouse sends them.
        func doubleClick(_ p: POINT) {
            func event(_ flags: Int32) -> INPUT {
                var i = INPUT()
                i.type = DWORD(INPUT_MOUSE)
                i.mi = MOUSEINPUT(dx: LONG((Double(p.x - vx) + 0.5) * 65535 / Double(vw - 1)), dy: LONG((Double(p.y - vy) + 0.5) * 65535 / Double(vh - 1)),
                                  mouseData: 0, dwFlags: DWORD(flags | MOUSEEVENTF_MOVE | MOUSEEVENTF_ABSOLUTE | MOUSEEVENTF_VIRTUALDESK),
                                  time: 0, dwExtraInfo: 0)
                return i
            }
            let events = [event(MOUSEEVENTF_LEFTDOWN), event(MOUSEEVENTF_LEFTUP), event(MOUSEEVENTF_LEFTDOWN), event(MOUSEEVENTF_LEFTUP)]
            let done = DispatchSemaphore(value: 0)
            DispatchQueue.global().async {
                for var e in events { _ = SendInput(1, &e, Int32(MemoryLayout<INPUT>.size)); Sleep(40) }
                done.signal()
            }
            while done.wait(timeout: .now()) == .timedOut { RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
        }
        func key(_ vk: Int32) {
            for up in [false, true] {
                var i = INPUT()
                i.type = DWORD(INPUT_KEYBOARD)
                i.ki = KEYBDINPUT(wVk: WORD(vk), wScan: 0, dwFlags: DWORD(up ? KEYEVENTF_KEYUP : 0), time: 0, dwExtraInfo: 0)
                send(i)
                pump(0.04)
            }
        }
        // Input only ever goes to the test window: anything else under the point, or in
        // front, and the test stops before sending it.
        var testPID: DWORD = 0
        GetWindowThreadProcessId(win, &testPID)
        func owner(_ h: HWND?) -> DWORD {
            guard let h, let root = GetAncestor(h, UINT(GA_ROOT)) else { return 0 }
            var pid: DWORD = 0
            GetWindowThreadProcessId(root, &pid)
            return pid
        }
        func safe(_ p: POINT?) -> Bool {
            let under = p.map { owner(WindowFromPoint($0)) } ?? testPID
            let front = owner(GetForegroundWindow())
            if under != testPID || (p == nil && front != testPID) {
                print("FAIL stopped: the test window isn't the one under the pointer or in front, so no input was sent")
                return false
            }
            return true
        }
        guard IsWindowVisible(win), safe(POINT(x: (r.left + r.right) / 2, y: r.top + 15)), safe(word), safe(middle) else { return 1 }
        var saved = POINT()
        GetCursorPos(&saved)
        defer { SetCursorPos(saved.x, saved.y) }

        // Claude, scripted: the double-click step, then typing, then scrolling, then done.
        var replies = [
            "[TARGET:\(sx),\(sy),60:hello] Double-click the word hello to select it.",
            "Good. Now type export into the box.",
            "Now scroll down to Rendering in the box.",
            "[TARGET:\(sx),\(sy),60:hello] That's the Rendering section. Last one: click hello again.",
        ]
        var asked = 0
        app.engine.send = { _, _, onText in
            asked += 1
            let reply = replies.isEmpty ? "Done." : replies.removeFirst()
            try? await Task.sleep(nanoseconds: 300_000_000)
            onText(reply)
            return reply
        }
        // The test window in front, as the app being taught.
        click(POINT(x: (r.left + r.right) / 2, y: r.top + 15))
        pump(0.5)
        app.frontAppForTests()
        app.ask("teach me to use this editor")
        check("the double-click step is armed on the word", wait(15) { app.engine.lesson?.armed != nil })
        pump(2.5)

        guard safe(word) else { return 1 }
        click(word)
        pump(Double(GetDoubleClickTime()) / 1000 + 0.6)
        check("a single click doesn't take a double-click step", app.engine.lesson?.armed != nil && app.engine.lesson?.stepsTaken == 0)

        // Decision 9, widened 2026-11-05: Esc while the step waits is the app's; the lesson carries on.
        guard safe(nil) else { return 1 }
        key(VK_ESCAPE); pump(0.15); key(VK_ESCAPE)
        pump(0.6)
        check("Esc, even twice, while a step waits leaves the lesson running", app.engine.lesson?.armed != nil)

        guard safe(word) else { return 1 }
        doubleClick(word)
        check("the double-click takes it", wait(6) { app.engine.lesson?.stepsTaken == 1 })
        check("Claude is asked again, and the typing step is armed", wait(20) { app.engine.typeStep != nil } && asked == 2)
        // Decision 10: the step's sentence stays up past the usual hold until it's taken.
        pump(Tutor.answerHold(words: 6) + 2)
        check("the typing step's sentence stays up until it's taken", app.caption.isShowing && app.engine.typeStep != nil)

        guard safe(nil) else { return 1 }
        for vk in [0x45, 0x58, 0x50, 0x4F, 0x52, 0x54] { key(Int32(vk)) }   // e x p o r t
        let typedAt = Date()
        check("typing in the app takes the typing step", wait(8) { app.engine.typeStep == nil && asked >= 3 })
        print("(it moved on \(String(format: "%.1f", Date().timeIntervalSince(typedAt))) s after the typing)")
        check("the scroll step is armed, looking for Rendering", wait(15) { app.engine.scrollStep != nil })
        pump(1.5)

        // A first scroll that doesn't reach it: it waits quietly.
        guard safe(middle) else { return 1 }
        for _ in 0..<3 { mouse(middle, MOUSEEVENTF_WHEEL, wheel: -120); pump(0.12) }
        pump(2.5)
        check("a scroll that doesn't reach Rendering keeps waiting", app.engine.scrollStep != nil && asked == 3)
        // Then on down until it's on screen.
        var notches = 3
        let done = wait(40) {
            if app.engine.scrollStep == nil { return true }
            guard safe(middle) else { return true }
            for _ in 0..<4 { mouse(middle, MOUSEEVENTF_WHEEL, wheel: -120); pump(0.1) }
            notches += 4
            pump(1.6)
            return app.engine.scrollStep == nil
        }
        check("scrolling until Rendering is on screen takes the scroll step (\(notches) notches)", done && wait(10) { asked >= 4 })

        // The Navi key, then Stop on the reply line, ends the lesson.
        _ = wait(10) { app.engine.lesson?.armed != nil }
        pump(1.5)
        guard safe(nil) else { return 1 }
        _ = app.engine.interject()
        app.caption.onStop?()
        pump(0.6)
        check("the Navi key, then Stop, ends the lesson", app.engine.lesson == nil)
        pump(1)
        return ok ? 0 : 1
    }
}

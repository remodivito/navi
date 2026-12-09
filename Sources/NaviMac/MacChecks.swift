import AppKit

/// Self-tests for the Mac's side of the core split: the look comes from the
/// shared tokens, and the thin wrappers hand the core what it expects.
enum MacChecks {
    static func run(_ check: (String, Bool) -> Void) {
        let t = Tokens.shared
        // Labels drawn by the overlay itself keep off their marks (QGIS's EPSG button and a CRS row).
        let overlay = OverlayView(frame: NSRect(x: 0, y: 0, width: 1280, height: 828))
        overlay.drawTarget(CGPoint(x: 1260, y: 20), radius: 16, label: "EPSG button", snapped: nil, delay: 0)
        let ring = CGRect(x: 1260 - 16, y: 20 - 16, width: 32, height: 32)
        check("a target's label by the bottom-right corner keeps off the ring",
              overlay.labelRects.count == 1 && overlay.labelRects.allSatisfy { !$0.intersects(ring.insetBy(dx: -8, dy: -8)) && overlay.bounds.contains($0) })
        let crsRow = CGRect(x: 267, y: 722, width: 309, height: 22)
        overlay.drawHighlight(crsRow, label: "filter", sketchy: false, delay: 0)
        check("a thin highlight's label sits outside the box, clear of the other label",
              overlay.labelRects.count == 2 && !overlay.labelRects[1].intersects(crsRow.insetBy(dx: -6, dy: -6))
              && !overlay.labelRects[1].intersects(overlay.labelRects[0]))
        overlay.clear()
        // Menu shortcuts as Accessibility gives them (QGIS's Refresh is F5 with no ⌘, Hide Others ⌥⌘H).
        check("menu keys: a menu item's shortcut is read as the Mac shows it",
              AX.chord(char: "", virtualKey: 96, modifiers: 8)?.description == "F5"
              && AX.chord(char: "H", virtualKey: nil, modifiers: 2)?.description == "⌥⌘H"
              && AX.chord(char: "\t", virtualKey: 48, modifiers: 1)?.description == "⇧⌘Tab"
              && AX.chord(char: "\u{F706}", virtualKey: 99, modifiers: 8)?.description == "F3"
              && AX.chord(char: nil, virtualKey: nil, modifiers: 0) == nil)
        check("errands: installers, scripts and downloaded apps are only shown, never opened",
              MacErrands.mustNotOpen(URL(fileURLWithPath: "/Users/x/Downloads/Setup.pkg"))
              && MacErrands.mustNotOpen(URL(fileURLWithPath: "/Users/x/Downloads/Tool.app"))
              && MacErrands.mustNotOpen(URL(fileURLWithPath: "/Users/x/Downloads/run.command"))
              && !MacErrands.mustNotOpen(URL(fileURLWithPath: "/Applications/Safari.app"))
              && !MacErrands.mustNotOpen(URL(fileURLWithPath: "/Users/x/Downloads/model.xml")))
        // A stalled capture gives up at its deadline; a quick one answers as before.
        let done = DispatchSemaphore(value: 0)
        var quick = false, gaveUp = false
        Task.detached {
            quick = (try? await Capture.bounded(1, "a check") { 7 }) == 7
            gaveUp = (try? await Capture.bounded(0.2, "a check") { try await Task.sleep(nanoseconds: 3_000_000_000); return 7 }) == nil
            done.signal()
        }
        check("capture: a stalled screen capture gives up at its deadline", done.wait(timeout: .now() + 2) == .success && quick && gaveUp)
        if let report = CrashReports.reports().first {
            check("crash reports: a report sums up as what crashed, then Navi's frames", CrashReports.summary(of: report).hasPrefix("Navi "))
        }
        check("review fixes: links to elsewhere, executables and '..' tricks are only shown",
              MacErrands.mustNotOpen(URL(fileURLWithPath: "/Users/x/Downloads/a.webloc"))
              && MacErrands.mustNotOpen(URL(fileURLWithPath: "/Applications/../Users/x/Downloads/Evil.app"))
              && MacErrands.mustNotOpen(URL(fileURLWithPath: "/bin/ls"))
              && MacErrands.runsScripts(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")))
        check("review fixes: secret files are off limits anywhere on disk",
              CLIBackend.offLimits.contains("Read(//**/.env)") && CLIBackend.offLimits.contains("Read(~/.claude.json*)"))
        check("audit: a download name can't leave Downloads", MacErrands.safeName("..%2FLibrary%2FLaunchAgents%2Fx.plist") == "x.plist"
              && MacErrands.safeName("..") == "download" && MacErrands.safeName(".hidden") == "hidden")
        check("audit: the RFC 5987 file name wins", MacErrands.fileName(for: URL(string: "https://a.com/dl")!,
              response: HTTPURLResponse(url: URL(string: "https://a.com/dl")!, statusCode: 200, httpVersion: nil,
                                        headerFields: ["Content-Disposition": "attachment; filename=\"x\"; filename*=UTF-8''model%20v2.xml"])) == "model v2.xml")
        let home = FileManager.default.homeDirectoryForCurrentUser
        check("audit: secret files aren't opened", MacErrands.isSecret(home.appendingPathComponent(".ssh/id_ed25519"))
              && MacErrands.isSecret(URL(fileURLWithPath: "/tmp/project/.env")) && !MacErrands.isSecret(home.appendingPathComponent("Downloads/model.xml")))
        check("audit: plain http isn't downloaded", { var said: String?
            MacErrands(caption: Caption()).offerDownload("http://a.com/x.zip") { _, p in said = p }
            return said?.contains("https") == true }())
        check("keeps: reminder times are read", MacErrands.date("2026-10-30 09:00") != nil && MacErrands.date("2026-10-30") != nil
              && MacErrands.date("next Friday") == nil)
        check("errands: Settings panes open, other schemes don't",
              MacErrands(caption: Caption()).open("tel:123", with: nil) != nil && MacErrands(caption: Caption()).open("ftp://x.com/a", with: nil) != nil)
        check("errands: a GitHub file page downloads as the raw file",
              MacErrands.direct(URL(string: "https://github.com/apirrone/Open_Duck_Mini/blob/v2/mini_bdx/robots/open_duck_mini_v2.xml")!).absoluteString
              == "https://raw.githubusercontent.com/apirrone/Open_Duck_Mini/v2/mini_bdx/robots/open_duck_mini_v2.xml")
        check("errands: only web links are opened, and apps are found by name",
              MacErrands(caption: Caption()).open("file:///etc/passwd", with: nil) != nil && MacErrands.application("Safari") != nil
              && MacErrands.application("No Such App Here") == nil)
        do {
            // Decision 3: document excerpts are redacted, and secret-looking files give none.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("navi-check-\(getpid())")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let plain = dir.appendingPathComponent("notes.md"), secret = dir.appendingPathComponent("secrets.json")
            try? "api_key = sk-ant-abc123XYZ\nhello".write(to: plain, atomically: true, encoding: .utf8)
            try? "{}".write(to: secret, atomically: true, encoding: .utf8)
            let ex = AX.excerpt(plain) ?? ""
            check("audit: document excerpts are redacted, secret-looking files give none",
                  ex.contains("hello") && !ex.contains("abc123XYZ") && AX.excerpt(secret) == nil)
            try? FileManager.default.removeItem(at: dir)
        }
        check("audit: a secure field is known by its role or its subrole", AX.isSecure(role: "AXSecureTextField", subrole: nil)
              && AX.isSecure(role: "AXTextField", subrole: "AXSecureTextField") && !AX.isSecure(role: "AXTextField", subrole: nil))
        do {
            // M33: raw errors become plain sentences.
            let sck = NSError(domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain", code: -3801)
            let (s1, setup1) = AppController.sentence(for: sck, screenRecording: true)
            let (s2, _) = AppController.sentence(for: ClaudeCLIError.exited("Error: ENOENT something /usr/lib/x"), screenRecording: true)
            let (s3, _) = AppController.sentence(for: ClaudeCLIError.failed("a turn is already running"), screenRecording: true)
            let (s4, setup4) = AppController.sentence(for: NSError(domain: "com.apple.ScreenCaptureKit.SCStreamErrorDomain", code: -3802), screenRecording: true)
            check("audit: capture and Claude Code errors are said in plain words",
                  s1.contains("Screen Recording") && setup1 && !s2.contains("ENOENT") && s3.contains("finishing")
                  && !s4.contains("SCStream") && !setup4)
        }
        check("audit: Esc cancels an offer or download, and the engine hears it once", {
            var heard: [String?] = []
            let e = MacErrands(caption: Caption())
            e.offerDownload("https://127.0.0.1:9/x.zip") { _, p in heard.append(p) }
            e.cancel(); e.cancel()
            return heard == ["cancelled"]
        }())
        check("audit: a keep that failed says so, naming the setting to change",
              MacErrands.couldNotKeep(.note, MacErrands.notesDenied).hasPrefix("COULDN'T SAVE TO NOTES · ALLOW NAVI")
              && MacErrands.couldNotKeep(.remind, "x") == "COULDN'T SET THE REMINDER · X")
        check("decision 11: the type bar stays up when they switch apps", !PromptPanel().hidesOnDeactivate)
        check("decision 9: Esc in the user's app is always theirs, in a lesson or not (Neovim, 2026-11-05)",
              !AppController.grabsEscape(wanted: true, trusted: true) && AppController.grabsEscape(wanted: true, trusted: false)
              && !AppController.grabsEscape(wanted: false, trusted: false))
        check("Look's lines and motion come from the tokens", Look.Line.mark == CGFloat(t.line.mark) && Look.Line.targetDash == [10, 7]
              && Look.Motion.base == t.motion.base && Look.fillAlpha == CGFloat(t.line.fillAlpha))
        func same(_ a: NSColor, _ r: Double, _ g: Double, _ b: Double, _ al: Double) -> Bool {
            guard let c = a.usingColorSpace(.genericRGB) else { return false }
            return abs(c.redComponent - r) < 0.002 && abs(c.greenComponent - g) < 0.002 && abs(c.blueComponent - b) < 0.002 && abs(c.alphaComponent - al) < 0.002
        }
        check("the pen and the pane keep their colours", same(OverlayView.ink, 0.24, 0.52, 1, 1) && same(Look.Pane.fill, 18 / 255, 18 / 255, 22 / 255, 0.95)
              && same(Look.warmWhite, 245 / 255, 243 / 255, 238 / 255, 1) && same(Buddy.lamp, 1, 247 / 255, 234 / 255, 1))
        check("the caption's sizes come from the tokens", Caption.maxWidth == 292 && Caption.pad == CGSize(width: 15, height: 12)
              && Caption.font.pointSize == 15 && Caption.tourPause == 1.7)
        check("the settle curve is the token's", { var c: [Float] = [0, 0]; Look.Motion.settle.getControlPoint(at: 1, values: &c); return c == [0.2, 0.8] }())
        check("the owl's Mac palette covers every letter", Owl.colours.keys.allSatisfy { Owl.palette[$0] != nil }
              && same(Owl.palette["B"]!, 0x93 / 255.0, 0x5C / 255.0, 0x40 / 255.0, 1))
        check("the right ⌥ flag reaches the core as option", TapTrigger.mods([.option, .capsLock]) == .option
              && TapTrigger.mods([.command, .function, .numericPad]) == [.command, .function])
        if let screen = NSScreen.screens.first {
            let step = Walkthrough.Step(center: .zero, radius: 30, label: "x", hover: false, screen: screen, sentence: "", armedAt: Date())
            check("a step finds its screen again by display id", step.isOn(screen) && step.screen == screen)
        }
        // Your turn: the answer line sends what's typed (not an empty line), and Esc cancels.
        let row = AnswerRow(frame: NSRect(x: 0, y: 0, width: 240, height: AnswerRow.height))
        var sent: [String] = [], cancelled = false
        row.onSubmit = { sent.append($0) }
        row.onCancel = { cancelled = true }
        let tv = NSTextView()
        _ = row.control(row.field, textView: tv, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        row.field.stringValue = " 13 "
        _ = row.control(row.field, textView: tv, doCommandBy: #selector(NSResponder.insertNewline(_:)))
        _ = row.control(row.field, textView: tv, doCommandBy: #selector(NSResponder.cancelOperation(_:)))
        check("the answer line sends a typed answer, skips an empty one, and Esc cancels", sent == ["13"] && cancelled)
        let p = AnswerPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        p.ignoresMouseEvents = true
        let before = p.canBecomeKey
        p.ignoresMouseEvents = false
        check("the caption only takes the keys while an answer is being typed", !before && p.canBecomeKey)
        // Mark mode: every start draws on fresh layers that take the mouse; finished ones let it through.
        let marking = MarkMode()
        marking.begin()
        let firstLayers = marking.layers
        let took = !firstLayers.isEmpty && firstLayers.allSatisfy { !$0.ignoresMouseEvents }
        marking.finish()
        let letThrough = firstLayers.allSatisfy { $0.ignoresMouseEvents }
        marking.begin()
        check("mark mode: each start gets fresh layers that take the mouse",
              took && letThrough && marking.layers.count == firstLayers.count
              && zip(firstLayers, marking.layers).allSatisfy { $0 !== $1 && !$1.ignoresMouseEvents }
              && firstLayers.allSatisfy { !$0.isVisible })
        marking.clear()
        // The Esc rule (2026-11-18): Esc puts away what they opened, drawing included; Done keeps the marks.
        var doneCalls = 0, drew: [Bool] = []
        marking.onDone = { doneCalls += 1 }
        marking.onDrawing = { drew.append($0) }
        marking.begin(); marking.finish()
        let keptAndAsked = doneCalls == 1 && drew == [true, false]
        marking.begin(); marking.cancel()
        check("Esc rule: Done drawing goes back to the question; Esc while drawing ends it without one",
              keptAndAsked && doneCalls == 1 && !marking.isDrawing && marking.marks.isEmpty && drew == [true, false, true, false]
              && marking.layers.allSatisfy { !$0.isVisible })
        var handed = 0
        marking.onCancel = { handed += 1 }
        marking.begin(); marking.cancel()
        check("Esc rule: Esc while drawing is handed to whoever opened the bar, to close that too", handed == 1 && marking.isDrawing)
        marking.clear()
        let bar = PromptPanel()
        var barCancels = 0, keysLeft = 0
        bar.onCancel = { barCancels += 1 }
        bar.onLostKeys = { keysLeft += 1 }
        bar.closeButton.performClick(nil)
        bar.windowDidResignKey(Notification(name: NSWindow.didResignKeyNotification))
        check("Esc rule: the bar's × closes it as Esc does, and the bar says when the keys leave it",
              barCancels == 1 && !bar.isVisible && keysLeft == 1)
        bar.setDrawing(true)
        let whileDrawing = bar.markButton.attributedTitle.string
        bar.setDrawing(false)
        check("Esc rule: the Mark button reads Done while they draw", whileDrawing == " Done" && bar.markButton.attributedTitle.string == " Mark")
        bar.field.stringValue = "  "
        let blank = bar.isEmpty
        bar.field.stringValue = "why"
        check("Esc rule: an empty bar goes when the keys leave it; a question, marks or drawing keep it (decision 11)",
              blank && !bar.isEmpty
              && AppController.barClosesOnLeaving(empty: true, drawing: false, naviHasKeys: false)
              && !AppController.barClosesOnLeaving(empty: false, drawing: false, naviHasKeys: false)
              && !AppController.barClosesOnLeaving(empty: true, drawing: true, naviHasKeys: false)
              && !AppController.barClosesOnLeaving(empty: true, drawing: false, naviHasKeys: true))
        // The calm pane (2026-11-19): it settles on empty space, keeps one width and one place.
        do {
            // A dark screen with a block of light text top left, as an editor has.
            let screen = NSRect(x: 0, y: 0, width: 800, height: 600)
            let ctx = CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            ctx.setFillColor(NSColor(white: 0.08, alpha: 1).cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
            ctx.setFillColor(NSColor(white: 0.9, alpha: 1).cgColor)
            for line in 0..<12 { for word in 0..<8 { ctx.fill(CGRect(x: 10 + word * 44, y: 580 - line * 16, width: 3, height: 9)); ctx.fill(CGRect(x: 18 + word * 44, y: 580 - line * 16, width: 20, height: 2)) } }
            let text = NSRect(x: 0, y: 400, width: 360, height: 200), empty = NSRect(x: 420, y: 100, width: 300, height: 200)
            let map = ctx.makeImage().flatMap { InkMap(image: $0, frame: screen) }
            check("Ink map: a block of text reads as busy, bare screen as empty, and off the screen counts as empty",
                  (map?.busy(in: text) ?? 0) > 0.25 && map?.busy(in: empty) == 0 && map?.busy(in: NSRect(x: 900, y: 0, width: 100, height: 100)) == 0)
            check("Calm pane: it stays put for something shown within reach, and moves for something far off",
                  Caption.staysPut(pane: NSRect(x: 100, y: 100, width: 320, height: 90), next: NSPoint(x: 600, y: 300))
                  && Caption.staysPut(pane: NSRect(x: 100, y: 100, width: 320, height: 90), next: nil)
                  && !Caption.staysPut(pane: NSRect(x: 100, y: 100, width: 320, height: 90), next: NSPoint(x: 1300, y: 800)))
            let cut = Caption.oneLine("The server sends back errors, warnings and completions, and Neovim shows them inline.", width: 200, font: Caption.priorFont)
            check("Calm pane: the sentence before is cut at a word to one line; a short one is left whole",
                  cut.hasSuffix("…") && cut.count < 60 && ("The server sends back errors, warnings" as String).hasPrefix(String(cut.dropLast()).trimmingCharacters(in: .whitespaces))
                  && Caption.oneLine("Run it.", width: 200, font: Caption.priorFont) == "Run it.")
            if let main = NSScreen.main, let map {
                // The same block of text, wherever the main screen is: asked from the middle of it.
                let f = main.visibleFrame, block = NSRect(x: f.minX + 40, y: f.midY - 60, width: 360, height: 200)
                let wasUnseen = Caption.unseen
                Caption.unseen = true
                let calm = Caption()
                calm.ink = { r in map.busy(in: r.offsetBy(dx: -block.minX, dy: -block.maxY + 600)) }
                let at = NSPoint(x: block.minX + 120, y: block.midY)
                calm.read("Each run is saved under its own name, so the second doesn't overwrite the first.", named: [], at: at, near: at, wordsPerSecond: 40)
                RunLoop.main.run(until: Date().addingTimeInterval(0.5))
                let first = calm.paneFrame ?? .zero
                calm.read("Run it.", named: [], at: at, near: NSPoint(x: at.x + 60, y: at.y - 30), wordsPerSecond: 40)
                RunLoop.main.run(until: Date().addingTimeInterval(0.7))
                let second = calm.paneFrame ?? .zero
                calm.hide()
                Caption.unseen = wasUnseen
                check("Calm pane: asked from the middle of a block of text, the words settle off it",
                      first.width > 100 && map.busy(in: first.offsetBy(dx: -block.minX, dy: -block.maxY + 600)) < 0.02)
                check("Calm pane: a short sentence after a long one keeps the pane's width and its place",
                      abs(second.width - first.width) < 1 && abs(second.minX - first.minX) < 1 && abs(second.maxY - first.maxY) < 1)
            }
        }
        // An answer's reading time never takes it away while they're typing under it (2026-11-19).
        check("Reply line: an answer whose time is up stays while words are typed under it or the line has the keys",
              !AppController.clearsWhenTimeIsUp(lineOpen: true, typed: true, hasKeys: true)
              && !AppController.clearsWhenTimeIsUp(lineOpen: true, typed: true, hasKeys: false)
              && !AppController.clearsWhenTimeIsUp(lineOpen: true, typed: false, hasKeys: true))
        check("Reply line: with no line open, or an empty one they've left, the answer goes when its time is up",
              AppController.clearsWhenTimeIsUp(lineOpen: false, typed: false, hasKeys: false)
              && AppController.clearsWhenTimeIsUp(lineOpen: true, typed: false, hasKeys: false))
        check("Reply line: put away without a reply, the answer keeps what was left of its time, eight seconds at least",
              AppController.holdAfterLine(left: 0) == 8 && AppController.holdAfterLine(left: 2) == 8 && AppController.holdAfterLine(left: 15) == 15)
        let line = Caption()
        line.read("Press Escape first, then type :w and press Enter.", named: [], at: NSPoint(x: 400, y: 400), wordsPerSecond: 40)
        line.answerDone()
        let emptyAtFirst = line.takeReply() && !line.lineTyped
        line.lineText = "what does :w"
        let typedNow = line.lineTyped
        let keptOnSecondTap = line.takeReply() && line.lineText == "what does :w"
        line.endAnswer()
        let freshNextTime = line.takeReply() && line.lineText.isEmpty && !line.lineTyped
        line.hide()
        check("Reply line: the Navi key tapped again mid-reply keeps the words typed; a line opened afresh starts empty",
              emptyAtFirst && typedNow && keptOnSecondTap && freshNextTime)
        // A finished answer has a × (2026-11-18): it and its marks go now, the conversation stays.
        let answer = Caption()
        var closedAnswers = 0
        answer.onClose = { closedAnswers += 1 }
        answer.read("The Layers panel lists what is on the map.", named: [], at: NSPoint(x: 400, y: 400), wordsPerSecond: 40)
        let whileArriving = answer.closeShowing
        answer.answerDone(holdUntilStep: true)
        let onHeldStep = answer.closeShowing
        answer.answerDone()
        let pane = answer.paneFrame ?? .zero, cross = answer.closeFrame
        check("Answer ×: a finished answer gets one; words still arriving and a lesson step held for its click don't",
              !whileArriving && !onHeldStep && answer.closeShowing && answer.canClose)
        check("Answer ×: it sits inside the pane's top right corner", pane.contains(cross) && cross.maxX > pane.maxX - 26 && cross.maxY > pane.maxY - 26)
        func press(_ type: NSEvent.EventType, _ at: NSPoint) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: at, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        answer.closeButton.mouseDown(with: press(.leftMouseDown, NSPoint(x: 11, y: 11)))
        answer.closeButton.mouseUp(with: press(.leftMouseUp, NSPoint(x: 80, y: 80)))
        let draggedOff = closedAnswers
        answer.closeButton.mouseDown(with: press(.leftMouseDown, NSPoint(x: 11, y: 11)))
        answer.closeButton.mouseUp(with: press(.leftMouseUp, NSPoint(x: 12, y: 10)))
        check("Answer ×: a click on it asks for the answer to be closed; a press dragged off it doesn't", draggedOff == 0 && closedAnswers == 1)
        answer.takeReply()
        let whileReplying = answer.closeShowing
        answer.closeButton.mouseDown(with: press(.leftMouseDown, NSPoint(x: 11, y: 11)))
        answer.closeButton.mouseUp(with: press(.leftMouseUp, NSPoint(x: 11, y: 11)))
        answer.endAnswer()
        let backAfterReply = answer.closeShowing
        answer.hide()
        check("Answer ×: it goes while a reply is typed under the words and comes back after; it goes with the answer",
              !whileReplying && closedAnswers == 1 && backAfterReply && !answer.closeShowing && !answer.canClose)
        let dockedCross = Caption.closeFrame(card: NSRect(x: 0, y: 0, width: 490, height: 120), docked: true, topInset: 46)
        check("Answer ×: only a finished answer with nothing under it taking clicks; in the notch it sits under the menu bar",
              Caption.closes(showing: true, finished: true, holding: false) && !Caption.closes(showing: true, finished: true, holding: true)
              && !Caption.closes(showing: true, finished: false, holding: false) && !Caption.closes(showing: false, finished: true, holding: false)
              && dockedCross.maxY < 120 - 46 + 4 && dockedCross.maxX <= 490 && dockedCross.minX > 490 - 26)
        // The Mac's classes are the shell protocols' Mac side (ShellMac.swift).
        let macShell: [Any.Type] = [MacScreens.self as any Shell.ScreenSource.Type, OverlayManager.self as any Shell.Overlay.Type,
                                    Buddy.self as any Shell.Companion.Type, Caption.self as any Shell.Caption.Type,
                                    TopicPill.self as any Shell.TopicPill.Type,
                                    MacUIReader.self as any Shell.UIReader.Type, TapTrigger.self as any Shell.Hotkey.Type]
        check("the Mac provides every shell protocol", macShell.count == 7)
        if let main = NSScreen.screens.first {
            check("a display id finds its screen again", Capture.screen(Capture.displayID(main)) == main)
        }
        let closed = Caption.notchPath(width: 200, height: 32, open: 0).boundingBox
        let opened = Caption.notchPath(width: 200, height: 120, open: 1).boundingBox
        let snapped = Caption.pixelSnapped(NSRect(x: 10.3, y: 20.8, width: 100.4, height: 40.1), scale: 2)
        check("the caption sits on whole device pixels", snapped == NSRect(x: 10.5, y: 21, width: 100, height: 40))
        check("the notch panel starts with the notch's small shoulders and grows into its own",
              closed.width == 208 && opened.width == 220)
        _ = NSApplication.shared
        MainMenu.install()
        let edit = NSApp.mainMenu?.items.first { $0.submenu?.title == "Edit" }?.submenu
        check("audit M25: the main menu gives Navi's windows ⌘V, ⌘C, ⌘A and ⌘Z",
              ["v", "c", "a", "z"].allSatisfy { k in edit?.items.contains { $0.keyEquivalent == k } == true }
              && edit?.items.contains { $0.action == #selector(NSText.paste(_:)) } == true)
        check("decision 7: Navi on the disk image or translocated moves first; installed or the debug binary doesn't",
              Relocation.needsMove(path: "/Volumes/Navi/Navi.app", translocated: false)
              && Relocation.needsMove(path: "/private/var/folders/x/T/AppTranslocation/1234-AB/d/Navi.app", translocated: false)
              && Relocation.needsMove(path: "/Users/x/Downloads/Navi.app", translocated: true)
              && !Relocation.needsMove(path: "/Applications/Navi.app", translocated: false)
              && !Relocation.needsMove(path: "/Volumes/Code/navi/.build/debug", translocated: false)
              && !Relocation.isTranslocated(Bundle.main.bundleURL))
        check("decision 7: the image to eject is the volume the app was on",
              Relocation.volume(of: "/Volumes/Navi 1.0/Navi.app") == "/Volumes/Navi 1.0" && Relocation.volume(of: "/Applications/Navi.app") == nil)
        let suite = "navi-selftest-shortcut-\(getpid())"
        if let fresh = UserDefaults(suiteName: suite) {
            Settings.registerShortcutDefault(fresh)
            let newDefault = fresh.integer(forKey: "hotkeyCode") == 45 && fresh.integer(forKey: "hotkeyMods") == 4096 | 2048
                && fresh.string(forKey: "hotkeyLabel") == "⌃⌥N"
            fresh.set(49, forKey: "hotkeyCode")
            fresh.set("⌃⌥Space", forKey: "hotkeyLabel")
            Settings.registerShortcutDefault(fresh)
            check("decision 8: ⌃⌥N is the default, and a shortcut someone chose is kept",
                  newDefault && fresh.integer(forKey: "hotkeyCode") == 49 && fresh.string(forKey: "hotkeyLabel") == "⌃⌥Space")
            fresh.removePersistentDomain(forName: suite)
        }
        // Two registrations of one key in one app: the second is refused, and that's remembered.
        let first = Hotkey(keyCode: 0x2F, modifiers: 4096 | 2048 | 512) { _ in }   // ⌃⌥⇧. (nothing uses it)
        var heard: Bool?
        let saved = Hotkey.onRegistered
        Hotkey.onRegistered = { _, ok in heard = ok }
        let second = Hotkey(keyCode: 0x2F, modifiers: 4096 | 2048 | 512) { _ in }
        Hotkey.onRegistered = saved
        check("audit M47: a key that can't be registered is known, and said",
              first.isRegistered && (!second.isRegistered && heard == false && Hotkey.isTaken(keyCode: 0x2F, modifiers: 4096 | 2048 | 512)))
        withExtendedLifetime((first, second)) {}
        // The public export's allow-list (from the source tree): the product only.
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if let list = try? String(contentsOf: repo.appendingPathComponent("PUBLIC-INCLUDE.txt"), encoding: .utf8) {   // public-ok
            let entries = list.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty && !$0.hasPrefix("#") }
            let privateOnes = ["docs/", "research/", "eval/", "marketing/", "design/", "ROADMAP", "GOLDENS", "AUDIT", "DESIGN-PRINCIPLES",   // public-ok
                               "VISUAL-SPEC", "WINDOWS-PLAN", "PUBLIC-", "export-public"]   // public-ok
            check("decision 23: the public export is an allow-list of the product, with no docs, research or planning",
                  ["Sources/", "Resources/", "Package.swift", "README.md", "LICENSE"].allSatisfy(entries.contains)
                  && !entries.contains { e in privateOnes.contains { e.hasPrefix($0) || e.contains("/" + $0) } }
                  && entries.filter { $0.hasSuffix(".md") }.allSatisfy { ["README.md", "THIRD_PARTY_NOTICES.md"].contains($0) }
                  && !FileManager.default.fileExists(atPath: repo.appendingPathComponent("PUBLIC-EXCLUDE.txt").path))
        }
        signInChecks(check)
        check("decision 6: open at login only from /Applications",
              Relocation.inApplications("/Applications/Navi.app") && !Relocation.inApplications("/Volumes/Navi/Navi.app")
              && !Relocation.inApplications("/Users/x/source/navi/Navi.app") && !Relocation.inApplications("/Applications/../tmp/Navi.app"))
    }

    /// A sign-in of Navi's own that Claude refused (seen on Windows 2026-12-09, "401 OAuth access token is
    /// invalid" while setup said connected): `claude auth status` still counts the saved token as signed in,
    /// so the probe that follows a failed ask must not clear the refusal.
    private static func signInChecks(_ check: (String, Bool) -> Void) {
        final class Saved: Shell.Secrets { var claudeToken: String? = "sk-ant-oat01-mine"; var apiKey: String? = nil }
        let old = ClaudeAccess.secrets
        ClaudeAccess.secrets = Saved()   // `ConnectionProblem(error:)` asks whether Navi passed its own sign-in
        defer { ClaudeAccess.secrets = old }
        let refused = ClaudeCLIError.failed("Failed to authenticate. API Error: 401 OAuth access token is invalid.")
        let mine = ClaudeAccess.fingerprint("sk-ant-oat01-mine"), other = ClaudeAccess.fingerprint("sk-ant-oat01-other")
        let remembered = Connection.refusedSignIn(after: .failure(refused), fingerprint: mine, was: "")
        let status = ClaudeCodeStatus(path: "/usr/local/bin/claude", version: "2.1.0", loggedIn: true, authMethod: "oauth_token", subscription: "max")
        check("refused own sign-in stays refused after the probe: auth status saying signed in doesn't make it connected",
              remembered == mine
                && Connection.state(.found(status), refused: remembered == mine) == .problem(.ownSignInRejected, status)
                && Connection.state(.found(status), refused: false) == .ready(status)
                && refused.localizedDescription.contains("Navi's own sign-in"))
        check("a working ask forgets the refusal; a plan limit, or another sign-in working, doesn't",
              Connection.refusedSignIn(after: .success(()), fingerprint: mine, was: mine) == ""
                && Connection.refusedSignIn(after: .failure(ClaudeCLIError.failed("You've hit your limit")), fingerprint: mine, was: mine) == mine
                && Connection.refusedSignIn(after: .success(()), fingerprint: other, was: mine) == mine)
        ClaudeAccess.secrets = nil
        check("without Navi's own sign-in, a refused sign-in is Claude Code's to fix, and isn't remembered",
              ConnectionProblem(error: refused) == .signInExpired
                && Connection.refusedSignIn(after: .failure(refused), fingerprint: mine, was: "") == "")
    }
}

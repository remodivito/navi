import AppKit
import Carbon.HIToolbox

/// Ties it together. Tap the shortcut (or right ⌥) and type a question; hold the
/// shortcut to mark things with the pointer first. The reply plays as beats, each
/// one a drawing plus its sentence in the caption, with the companion cursor
/// flying to it. "How do I…" questions become lessons: one TARGET at a time,
/// advancing when you click it.
/// Everything here runs on the main thread.
final class AppController: NSObject, NSApplicationDelegate {
    private let settings = Settings.shared
    private var overlays: OverlayManager!
    private var menuBar: MenuBar!
    private let panel = PromptPanel()
    private let recorder = ShortcutRecorder()
    private let gesture = GestureTracker()
    private var buddy: Buddy!
    private var onboarding: OnboardingWindow?
    private var setupGuide: SetupGuide?

    private let cli = CLIBackend()
    private let api = APIBackend()
    private let antigravity = AntigravityBackend()
    /// What each turn carries: fresh for a new topic, a recap and the newest screen otherwise.
    private let conversation = Conversation()
    /// Set by the test harness to play a canned reply instead of calling Claude.
    var fake: ChatBackend?
    private var backend: ChatBackend {
        if let fake { return fake }
        switch settings.backend {
        case .cli: return cli
        case .api: return api
        case .antigravity: return antigravity
        }
    }

    private var hotkey: Hotkey?
    private var escKey: Hotkey?

    // The current press.
    private var pressedAt: Date?
    private var shotsTask: Task<[ScreenShot], Error>?
    private var contextTask: Task<AX.FrontContext, Never>?
    /// When `shotsTask` was started: a pre-capture is only "the screen now" for a little while.
    private var shotsAt = Date.distantPast
    private var frontApp: NSRunningApplication?
    private var pendingGesture: [NSPoint]?

    // The current answer. Bumping `generation` drops callbacks from an older turn.
    private var turn: Task<Void, Never>? { get { engine.turn } set { engine.turn = newValue } }
    private var generation: Int { engine.currentGeneration }
    private var clearTimer: Timer?
    /// Navi's words, riding beside it.
    private let caption = Caption()

    // Teaching.
    private var lesson: Walkthrough? { get { engine.lesson } set { engine.lesson = newValue } }
    // A lesson that waits when they step away, and looks again when they're back.
    private let noteCard = NoteCard()
    /// Opening, keeping and downloading for the engine; Esc cancels a download (decision 13).
    private lazy var errands = MacErrands(caption: caption)

    // MARK: A sign-in of Navi's own

    /// Navi gets its own long-lived Claude Code token (`claude setup-token`, about a
    /// year, on the user's plan), kept in Navi's Keychain entry. Then it never shares
    /// the sign-in the Claude app and other sessions refresh, which kept getting lost.
    func keepSignedIn() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Keep Navi signed in"
        alert.informativeText = "Your browser will open so you can approve a sign-in just for Navi. It uses your Claude plan, "
            + "lasts about a year, stays in your Keychain, and other Claude apps can't log it out."
        alert.addButton(withTitle: "Continue")
        alert.addButton(withTitle: "Paste a token instead…")
        alert.addButton(withTitle: "Cancel")
        switch alert.runModal() {
        case .alertFirstButtonReturn: break
        case .alertSecondButtonReturn: return pasteToken()
        default: return
        }
        let at = NSEvent.mouseLocation
        Owl.shared.set(.thinking)
        showBubble("Approve Navi's sign-in in your browser…", at: at, style: .status)
        SignIn.run { [weak self] result in
            guard let self else { return }
            Owl.shared.set(.idle)
            switch result {
            case .success(let token):
                // Only "signed in" once the Keychain really has it (an unsigned build, a locked or refused Keychain).
                guard Keychain.setClaudeToken(token) else {
                    trace("Sign-in: the Keychain wouldn't save the token.")
                    Owl.shared.react(.sorry, for: 3)
                    self.showBubble(Self.keychainRefused, at: at, style: .status)
                    self.scheduleClear(after: 8)
                    return
                }
                trace("Sign-in: saved Navi's own token.")
                self.cli.reset()
                MainActor.assumeIsolated { Connection.shared.refresh() }
                Owl.shared.react(.happy, for: 2)
                self.showBubble("Navi has its own sign-in now, good for about a year.", at: at, style: .status)
                self.scheduleClear(after: 5)
            case .failure(let f):
                trace("Sign-in: no token (\(Redact.secrets(in: String(describing: f)))).")
                self.hideBubble()
                self.pasteToken(note: "Navi couldn't pick the token up by itself. Run claude setup-token in Terminal and paste what it prints.")
            }
        }
    }

    /// The fallback: run `claude setup-token` yourself and paste the token.
    private func pasteToken(note: String? = nil) {
        NSApp.activate(ignoringOtherApps: true)
        let field = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 320, height: 24))
        field.placeholderString = "Paste the token here"
        while true {
            let alert = NSAlert()
            alert.messageText = "Keep Navi signed in"
            alert.informativeText = (note.map { $0 + "\n\n" } ?? "")
                + "1. In Terminal, run:  claude setup-token\n2. Approve it in your browser.\n3. Paste the token it prints below."
            alert.accessoryView = field
            alert.addButton(withTitle: "Save")
            alert.addButton(withTitle: "Copy the command")
            alert.addButton(withTitle: "Cancel")
            alert.window.initialFirstResponder = field
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                let token = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !token.isEmpty else { continue }
                guard Keychain.setClaudeToken(token) else {
                    trace("Sign-in: the Keychain wouldn't save the pasted token.")
                    let failed = NSAlert()
                    failed.messageText = "Navi couldn't keep the token"
                    failed.informativeText = Self.keychainRefused
                    failed.runModal()
                    return
                }
                trace("Saved Navi's own Claude Code token.")
                cli.reset()
                MainActor.assumeIsolated { Connection.shared.refresh() }
                return
            case .alertSecondButtonReturn:
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("claude setup-token", forType: .string)
                continue
            default:
                return
            }
        }
    }

    static let keychainRefused = "macOS wouldn't save the token in your Keychain, so Navi isn't signed in with it. "
        + "If a Keychain prompt appeared, choose Allow and try again."

    func removeOwnSignIn() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Remove Navi's own sign-in?"
        alert.informativeText = "Navi will go back to using the Claude Code sign-in it shares with other Claude apps."
        alert.addButton(withTitle: "Remove")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        Keychain.removeClaudeToken()
        trace("Removed Navi's own Claude Code token.")
        cli.reset()
        MainActor.assumeIsolated {
            Connection.shared.forgetRefusal()
            Connection.shared.refresh()
        }
    }

    // MARK: Topic
    /// The topic lives in the engine; the pill is the Mac's.
    private let topicPill = TopicPill()
    /// The pill's words: the topic, and the step for a lesson.
    var topicPillText: String? { engine.pillText }

    // MARK: Mark mode

    let markMode = MarkMode()
    private var panelOpenedAt = Date.distantPast

    /// Draw on the screen to show what you mean; the type bar waits for the question.
    func startMarking() {
        if !panel.isVisible { typeNow() }
        // No bar (a password field is focused, say): nothing to draw for.
        guard panel.isVisible else { return }
        topicPill.hide()
        markMode.begin()
        // Navi holds the keys while they draw: Esc and ⌘Z are Navi's, not the app's underneath,
        // and the question can be typed with the marks still going on.
        refocusBar()
    }

    /// Navi is working on the next thing. If an answer is showing it stays up,
    /// dimmed, with the owl thinking; otherwise a status says what's happening.
    // The wait's status line (Tutor.WaitLine): what's up, a line waiting its turn, and "Still thinking…".
    private var waitLine = Tutor.WaitLine()
    private var waitWork: DispatchWorkItem?
    private var stillWork: DispatchWorkItem?

    /// Puts a line of the wait up now, or once the current one has had its time.
    private func wantWaitLine(_ line: String) {
        guard !engine.beatsPlaying, engine.waitingForReply else { return }
        switch waitLine.want(line, at: Date()) {
        case .show:
            showWorking(line, at: NSEvent.mouseLocation)
        case .later(let delay):
            waitWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, let next = self.waitLine.waiting else { return }
                self.wantWaitLine(next)
            }
            waitWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
        case .ignore:
            break
        }
    }

    private func endWait() {
        waitLine.end()
        waitWork?.cancel()
        stillWork?.cancel()
    }

    func showWorking(_ status: String, at anchor: NSPoint) {
        waitLine.shown(status, at: Date())
        clearTimer?.invalidate()
        clearDue = false
        Owl.shared.set(.thinking)
        refreshEscape()   // a new turn: any scroll or typing step from before is gone
        if caption.awaitNext() { return }
        showBubble(status, at: anchor, style: .status)
    }




    /// The pill shows once the answer has cleared, while nothing else is at the top of the screen.
    private func showTopicPill() {
        guard let text = topicPillText, !caption.isShowing, !panel.isVisible else { return }
        topicPill.show(text, on: Capture.screenUnderMouse())
    }
    // The lesson's state lives in the engine (NaviCore).
    private var lessonApp: pid_t? { engine.lessonApp }
    private var stepLabel: String? { engine.stepLabel }
    private var lessonPaused: Bool { engine.lessonPaused }
    private var lookPending: Bool { engine.lookPending }
    /// While an answer's sentences are still appearing, and the latest one.
    private var beatsPlaying: Bool { get { engine.beatsPlaying } set { engine.beatsPlaying = newValue } }
    private var lastSentence: String { get { engine.lastSentence } set { engine.lastSentence = newValue } }
    private var stepMonitor: Any?
    private var stepTimer: Timer?
    private var graceUntil: Date? { get { engine.graceUntil } set { engine.graceUntil = newValue } }
    private var actWatch: Any?

    // Screen changes under the drawing.
    private var gestureBegan = Date.distantPast
    private var answerStarted = Date.distantPast

    // MARK: Launch

    func applicationDidFinishLaunching(_ note: Notification) {
        HistoryWindow.onResume = { [weak self] id in self?.resumeLesson(id) }
        // The conversation is kept between launches (text only), so a restart loses nothing.
        conversation.store = NaviFiles.support.appendingPathComponent("conversation.json")
        ConnectClaude.onConnected = { [weak self] in self?.cli.reset() }
        HistoryWindow.onAttach = { [weak self] urls, id in self?.attach(urls, to: .kept(id), announce: false) }
        // One companion at a time. The installed app wins: a second copy of it quits,
        // and test copies (the bare debug binary) give way to it.
        let isApp = Bundle.main.bundlePath.hasSuffix(".app")
        let others = NSWorkspace.shared.runningApplications.filter {
            $0.processIdentifier != getpid()
                && ([Bundle.main.bundleIdentifier, CarryOver.oldIdentifier].contains($0.bundleIdentifier)
                    || ["ScreenPointer", "Navi"].contains($0.executableURL?.lastPathComponent ?? ""))
        }
        let otherApps = others.filter { $0.bundleURL?.pathExtension == "app" }
        // Scripted test runs (--demo-…, --fake-reply) may run next to the real app during development.
        let scriptedTest = CommandLine.arguments.contains { $0.hasPrefix("--demo-") || $0 == "--fake-reply" || $0 == "--stress" || $0 == "--gallery" || $0 == "--history-sample" }
        if !isApp && !scriptedTest && !others.isEmpty || isApp && !otherApps.isEmpty {
            trace("Another Navi is already running, so this copy is quitting.")
            NSApp.terminate(nil)
            return
        }


        overlays = OverlayManager()
        overlays.onDisplaysChanged = { [weak self] changed in self?.displaysChanged(changed) }
        buddy = Buddy()
        menuBar = MenuBar(app: self)
        registerHotkey()
        tapTrigger.mode = TapTrigger.Mode(rawValue: settings.typeTrigger) ?? .rightOption
        tapTrigger.onTrigger = { [weak self] in self?.typeNow() }
        tapTrigger.start()
        panel.onSubmit = { [weak self] q in
            guard let self else { return }
            let marks = self.markMode.marks
            self.markMode.finish()
            self.ask(q.isEmpty && !marks.isEmpty ? "Explain what I marked." : q, marks: marks)
        }
        // The Mark button reads Done while they draw: the marks stay, the question is still to come.
        panel.onMark = { [weak self] in
            guard let self else { return }
            if self.markMode.isDrawing { self.markMode.finish() } else { self.startMarking() }
        }
        panel.onLostKeys = { [weak self] in self?.barLostKeys() }
        markMode.onChange = { [weak self] marks in self?.panel.setMarks(marks) }
        markMode.onDrawing = { [weak self] on in self?.panel.setDrawing(on) }
        // Esc while drawing is Esc on the bar: the marks and the question go (2026-11-18).
        markMode.onCancel = { [weak self] in self?.escape() }
        markMode.onDone = { [weak self] in
            guard let self, self.panel.isVisible else { return }
            self.refocusBar()
        }
        panel.onCancel = { [weak self] in
            guard let self else { return }
            self.escape()
        }
        // A waiting lesson's chips: I did it · Show me again · I'm stuck · Stop.
        caption.onChoice = { [weak self] c in self?.engine.pauseChoice(c) }
        // Typed on the line under Navi's words (a practice answer, or a reply after the Navi
        // key): it goes back as a reply to what was showing, and a lesson carries on.
        caption.onAnswer = { [weak self] text in
            self?.caption.endAnswer()
            self?.ask(text, inLine: true)
        }
        caption.onHelp = { [weak self] help in
            self?.caption.endAnswer()
            switch help {
            case .hint: self?.ask("Give me a hint for this one, but don't tell me the answer yet.")
            case .showMe: self?.ask("Show me the answer and how to get there.")
            }
        }
        // Esc on the line puts it away; everything on screen stays. Stop is the way to stop.
        caption.onAnswerCancel = { [weak self] in
            self?.caption.endAnswer()
            self?.caption.restLine()
            self?.lineClosed()
        }
        caption.onStop = { [weak self] in self?.escape() }
        caption.onClose = { [weak self] in self?.closeAnswer() }
        topicPill.onClear = { [weak self] in self?.engine.clearTopic() }
        topicPill.onOpen = { [weak self] in self?.typeNow() }
        panel.onClearTopic = { [weak self] in self?.engine.clearTopic() }
        panel.onAttach = { [weak self] in self?.chooseFiles() }
        panel.onDropFiles = { [weak self] urls in
            guard let self else { return }
            self.attach(urls, to: .current, announce: false, openTyping: false)
            self.panel.showTopic(self.topicPillText)
            // Files for a question: the bar takes the keys back, so it's typed next (and an
            // empty bar doesn't close under the files).
            self.refocusBar()
        }
        overlays.keepClear = { [weak self] in self?.caption.paneFrame.map { [$0] } ?? [] }
        caption.keepClear = { [weak self] in (self?.overlays.occupied() ?? []) + (self?.markMode.marks.map { $0.rect.insetBy(dx: -14, dy: -14) } ?? []) }
        caption.bloom = { [weak self] in
            guard let buddy = self?.buddy, let p = buddy.tip else { return nil }
            return (p, buddy.tintColor)
        }
        buddy.onMove = { [weak self] p, moving in
            self?.caption.nudge()
            guard let self, !Buddy.reduceMotion else { return }
            for v in self.overlays.views { v.trail(at: .zero, on: false) }
            if moving, let (view, local) = self.overlays.locate(p) { view.trail(at: local, on: true) }
        }
        watchScreenChanges()
        buddy.setEnabled(settings.buddy)
        if settings.buddy && !settings.naviAlways { buddy.rest() }   // present when needed
        // Test runs (gallery, stress, demos) never start `claude`: extra processes starting
        // together can race to refresh the shared Claude Code sign-in and lose it.
        let scripted = CommandLine.arguments.contains { $0.hasPrefix("--demo-") || ["--gallery", "--stress", "--fake-reply"].contains($0) }
        if settings.backend == .cli, fake == nil, !scripted { cli.prewarm() }
        if settings.backend == .antigravity, fake == nil, !scripted { antigravity.prewarm() }
        Connection.shared.onChange.append { [weak self] in self?.menuBar.updateIcon(); SettingsWindow.connectionChanged() }
        MainActor.assumeIsolated { Connection.shared.refresh() }
        trace("Launch \(Bundle.main.bundlePath) pid \(getpid())")
        // A public build keeps no screenshots: the app, started as the app, clears any a dev build left.
        // Never a test run or an unbundled binary, so tools and checks can't empty the user's History.
        if !scripted, Bundle.main.bundlePath.hasSuffix(".app") {
            let gone = History.shared.clearLeftoverScreenshots()
            if gone > 0 { trace("History: \(gone) screenshot\(gone == 1 ? "" : "s") left by a development build removed.") }
        }
        if !scripted { CrashReports.start(); Updates.start() }
        LoginItem.setUpOnce()
        trace("Permissions: " + OnboardingWindow.permissions.map { "\($0.name)=\($0.granted() ? "yes" : "no")" }.joined(separator: ", "))
        if !scripted, !settings.onboarded || !AX.trusted || !CGPreflightScreenCaptureAccess() { showSetup() }
        trace("Navi running. Tap \(settings.hotkeyLabel) to type a question. Esc in Navi's bar stops; Esc in other apps is theirs.")
    }

    func applicationWillTerminate(_ notification: Notification) {
        cli.shutdown()
        antigravity.shutdown()
    }

    private let tapTrigger = TapTrigger()

    func setTypeTrigger(_ mode: TapTrigger.Mode) {
        settings.typeTrigger = mode.rawValue
        tapTrigger.mode = mode
        trace("Type to Navi with: \(mode.title)")
    }

    /// Straight to typing (a tap of Fn): the type bar opens at once and takes
    /// the keys, with the screen grabbed before it appears.
    func typeNow() {
        // A second tap straight after the first: draw on the screen instead.
        if panel.isVisible, Date().timeIntervalSince(panelOpenedAt) < 0.5 { return startMarking() }
        // The bar is still up (they went to another app): bring it back to the keys.
        if panel.isVisible, !markMode.isDrawing { return refocusBar() }
        guard pressedAt == nil, !panel.isVisible else { return }
        // A conversation on screen: reply under Navi's words, keeping everything up.
        if engine.interject() { return }
        panelOpenedAt = Date()
        Owl.shared.appear()
        buddy.summon()
        reset()
        if AX.passwordFieldFocused {
            showBubble("A password field is focused, so I won't look at your screen.", at: NSEvent.mouseLocation, style: .status)
            scheduleClear(after: 3)
            return
        }
        frontApp = currentFrontApp()
        shotsTask = Task { try await Capture.takeAll() }
        shotsAt = Date()
        let app = frontApp, wantContext = settings.context
        contextTask = Task.detached { wantContext ? AX.frontContext(for: app) : AX.FrontContext() }
        if let pid = app?.processIdentifier { WindowWatch.shared.follow(pid: pid) }
        setEscape(true)
        topicPill.hide()
        panel.show(on: Capture.screenUnderMouse(), markedSomething: false, topic: topicPillText, app: frontApp?.localizedName)
    }

    /// The type bar takes the keys again.
    private func refocusBar() {
        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panel.field)
    }

    /// Whether the type bar goes when the keys leave it. A bar with a question or marks in it
    /// waits for them to come back (decision 11); an empty one has nothing to come back to, and
    /// left up it sat over their work with no key to close it (2026-11-18).
    static func barClosesOnLeaving(empty: Bool, drawing: Bool, naviHasKeys: Bool) -> Bool {
        empty && !drawing && !naviHasKeys
    }

    /// The bar lost the keys: they clicked away or switched apps.
    private func barLostKeys() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self, self.panel.isVisible else { return }
            // Mid-drag (files on their way to the bar, perhaps): look again once the mouse is up.
            if NSEvent.pressedMouseButtons & 1 != 0 { return self.barLostKeys() }
            // Navi's own windows (the file chooser, Settings) taking the keys isn't leaving.
            let empty = self.panel.isEmpty && self.pendingGesture == nil
            guard Self.barClosesOnLeaving(empty: empty, drawing: self.markMode.isDrawing,
                                          naviHasKeys: self.panel.isKeyWindow || NSApp.keyWindow != nil) else { return }
            self.closeEmptyBar()
        }
    }

    /// The empty bar goes, quietly. Not an Esc: errands and a lesson carry on, and the app
    /// they went to keeps the keys.
    private func closeEmptyBar() {
        shotsTask?.cancel(); shotsTask = nil
        contextTask?.cancel(); contextTask = nil
        panel.orderOut(nil)
        if lessonWaiting || lessonPaused { refreshEscape() } else { setEscape(false); Owl.shared.settle() }
        restNaviSoon()
        showTopicPill()
        trace("Type bar closed: left empty.")
    }

    private func registerHotkey() {
        hotkey = nil
        hotkey = Hotkey(keyCode: settings.hotkeyCode, modifiers: settings.hotkeyMods) { [weak self] down in
            down ? self?.hotkeyDown() : self?.hotkeyUp()
        }
        if hotkey?.isRegistered != true { trace("Couldn't register \(settings.hotkeyLabel); another app may own it.") }
    }

    /// Esc is only grabbed while something of ours is live, so it doesn't
    /// steal the key from other apps the rest of the time.
    func setEscape(_ on: Bool) {
        escWanted = on
        refreshEscape()
    }
    /// Whether Esc should stop Navi now (what the engine and the controller asked for).
    private var escWanted = false

    /// Esc in the user's app is always theirs (decision 9, widened 2026-11-05): in Neovim it's
    /// constant, and taking it, in a lesson or not, both stopped Navi and kept the key from
    /// the app. Navi's own ask bar and reply line take Esc themselves while they have the keys,
    /// so stopping is the Navi key, then Esc. Without Accessibility Navi keeps Esc as before.
    private func refreshEscape() {
        let grab = Self.grabsEscape(wanted: escWanted, trusted: AX.trusted)
        if grab, escKey == nil {
            escKey = Hotkey(keyCode: kVK_Escape, modifiers: 0) { [weak self] down in if down { self?.escape() } }
        } else if !grab {
            escKey = nil
        }
    }

    /// Whether Navi takes Esc from whatever app is in front: never, unless it can't see keys at all.
    static func grabsEscape(wanted: Bool, trusted: Bool) -> Bool { wanted && !trusted }

    // MARK: Press and release

    private func hotkeyDown() {
        buddy.summon()
        guard pressedAt == nil else { return }
        if !panel.isVisible, engine.interject() { return }   // a reply, as with the Navi key
        reset()
        if AX.passwordFieldFocused {
            showBubble("A password field is focused, so I won't look at your screen.", at: NSEvent.mouseLocation, style: .status)
            scheduleClear(after: 3)
            return
        }
        pressedAt = Date()
        frontApp = currentFrontApp()
        // Grab the screen now, before the bubble or panel appear.
        shotsTask = Task { try await Capture.takeAll() }
        shotsAt = Date()
        let app = frontApp, wantContext = settings.context
        contextTask = Task.detached { wantContext ? AX.frontContext(for: app) : AX.FrontContext() }
        if let pid = app?.processIdentifier { WindowWatch.shared.follow(pid: pid) }
        setEscape(true)

        gesture.onUpdate = { [weak self] pts in self?.drawGestureTrail(pts) }
        gesture.start()
    }

    private func hotkeyUp() {
        guard let pressedAt else { return }
        self.pressedAt = nil
        let held = Date().timeIntervalSince(pressedAt)
        let pts = gesture.stop()
        let marked = GestureTracker.isMeaningful(pts) ? pts : nil
        if marked == nil { overlays.clearAll() }

        // A quick tap types: open the bar now, before anything else, so no keys are lost.
        if held < 0.35 && marked == nil {
            hideBubble()
            Owl.shared.appear()
            topicPill.hide()
            panel.show(on: Capture.screenUnderMouse(), markedSomething: false, topic: topicPillText, app: frontApp?.localizedName)
            return
        }
        // A hold (perhaps a gesture): type, with what was marked.
        hideBubble()
        pendingGesture = marked
        panel.show(on: Capture.screenUnderMouse(), markedSomething: marked != nil, topic: topicPillText, app: frontApp?.localizedName)
    }

    private func drawGestureTrail(_ pts: [NSPoint]) {
        for screen in NSScreen.screens {
            let local = pts.filter { NSMouseInRect($0, screen.frame, false) }
                .map { CGPoint(x: $0.x - screen.frame.minX, y: $0.y - screen.frame.minY) }
            if local.count > 1 { overlays.view(for: screen)?.showGesture(local) }
        }
    }

    private func currentFrontApp() -> NSRunningApplication? {
        NSWorkspace.shared.frontmostApplication.flatMap { $0.processIdentifier == getpid() ? nil : $0 }
    }

    // MARK: Asking

    /// While they're trying it themselves, every turn says so.
    private var tryFirst: Bool { get { engine.tryFirst } set { engine.tryFirst = newValue } }

    /// The screenshot a tag's screen number means; 0 is the one with the cursor.
    static func shot(_ n: Int, in shots: [ScreenShot]) -> ScreenShot {
        Tutor.shot(n, in: shots, index: \.index, hasCursor: \.hasCursor)
    }


    /// A typed question, with a pointer gesture or Mark-mode marks.
    /// The engine decides what it means; the Mac supplies the screens, the app's context
    /// (both often grabbed when typing began) and the marks drawn into the screenshots.
    func ask(_ question: String, gesture marked: [NSPoint]? = nil, marks: [Mark] = [], inLine: Bool = false) {
        let marked = marked ?? pendingGesture
        pendingGesture = nil
        // The app they're in now. Only Navi's own bar takes the focus, and then it's the app
        // remembered when the bar opened, which gets the focus back. A reply under the words
        // or a chip never moves the focus, so the remembered app may be one they left a while
        // ago: sending it "back" switched windows (and Spaces) under them, and the turn read
        // the wrong app (2026-11-20, MuJoCo in front, Ghostty brought forward).
        if let now = currentFrontApp() {
            frontApp = now
        } else {
            frontApp?.activate(options: [])   // give focus back after the panel
        }
        let anchor = NSEvent.mouseLocation
        // The screens grabbed when typing began, unless that was long ago.
        let fresh = Date().timeIntervalSince(shotsAt) < 90
        let shotsTask = fresh ? self.shotsTask : nil, contextTask = fresh ? self.contextTask : nil
        if !fresh { self.shotsTask?.cancel() }
        self.shotsTask = nil
        self.contextTask = nil
        let app = frontApp, wantContext = settings.context
        let annotate: (([any Shell.Screenshot]) async -> Tutor.Engine.Marked)? = marked == nil && marks.isEmpty ? nil : { shots in
            await Self.annotate(shots.compactMap { $0 as? ScreenShot }, gesture: marked, marks: marks, app: app)
        }
        engine.ask(Tutor.Engine.Asking(question: question, fromCard: false, inLine: inLine, anchor: anchor, screenshots: {
            var shots: [ScreenShot]
            if let shotsTask { shots = try await shotsTask.value } else { shots = try await Capture.takeAll() }
            #if DEBUG
            // Test harness: SP_DEMO_IMAGE=<file> stands in for the cursor screen's capture.
            if let path = ProcessInfo.processInfo.environment["SP_DEMO_IMAGE"], let img = Self.demoImage(path, like: shots[0].image) {
                shots[0].image = img
            }
            #endif
            return shots
        }, context: {
            let ctx: AX.FrontContext
            if let contextTask { ctx = await contextTask.value }
            else { ctx = wantContext ? await Task.detached { AX.frontContext(for: app) }.value : AX.FrontContext() }
            return (ctx.text, ctx.host)
        }, marks: annotate))
    }

    /// The user's pointer gesture, or Mark mode's marks, drawn into the screenshots and
    /// described, with the controls under each and a close-up of each mark.
    static func annotate(_ input: [ScreenShot], gesture marked: [NSPoint]?, marks: [Mark],
                         app: NSRunningApplication?) async -> Tutor.Engine.Marked {
        var shots = input
        var gestureText: String?
        var extras: [String] = []
        if let marked, let shot = GestureTracker.shot(for: marked, in: shots),
           let i = shots.firstIndex(where: { $0.index == shot.index }) {
            shots[i].image = Capture.burn(gesture: marked, into: shot)
            gestureText = GestureTracker.describe(marked, on: shot)
            let box = Self.bounds(marked)
            let pid = app?.processIdentifier
            let found = await Task.detached { AX.elements(in: box, frontPID: pid) }.value
            if let note = Tutor.elementsNote(found) { extras.append(note) }
        }
        // Marks from Mark mode: drawn into the screenshots, numbered, described in
        // words with the controls inside each, plus a close-up of each one.
        var closeUps: [[String: Any]] = []
        if !marks.isEmpty {
            var lines: [String] = []
            let pid = app?.processIdentifier
            for (i, s) in shots.enumerated() {
                let here = marks.enumerated().filter { NSMouseInRect(NSPoint(x: $0.element.rect.midX, y: $0.element.rect.midY), s.screen.frame, false) }
                guard !here.isEmpty else { continue }
                shots[i].image = Mark.burn(here.map(\.element), into: s)
                for (n, m) in here {
                    let rect = m.rect
                    let found = await Task.detached { AX.elements(in: rect, frontPID: pid) }.value
                    lines.append(m.describe(n + 1, on: shots[i], elements: found))
                    if let crop = m.closeUp(from: shots[i]), let jpeg = Capture.jpeg(crop) {
                        closeUps.append(Prompt.text("Close-up of mark \(n + 1) (from screen \(s.index)):"))
                        closeUps.append(Prompt.image(jpeg))
                    }
                }
            }
            gestureText = Tutor.marksNote(lines)
            trace("Asked with \(marks.count) mark(s).")
        }
        return Tutor.Engine.Marked(shots: shots, note: gestureText, extras: extras, closeUps: closeUps)
    }

    #if DEBUG
    static func demoImage(_ path: String, like shot: CGImage) -> CGImage? {
        guard let src = NSImage(contentsOfFile: path)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: shot.width, height: shot.height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(src, in: CGRect(x: 0, y: 0, width: shot.width, height: shot.height))
        return ctx.makeImage()
    }
    #endif

    private static func bounds(_ pts: [NSPoint]) -> NSRect {
        let xs = pts.map(\.x), ys = pts.map(\.y)
        return NSRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
    }



    // MARK: Beats

    /// The teaching engine (NaviCore): plays replies as beats through the shell protocols.
    private lazy var engine: Tutor.Engine = {
        let e = Tutor.Engine(overlay: overlays, light: buddy, caption: caption, ui: MacUIReader(), screens: MacScreens(),
                             settings: settings)
        e.send = { [unowned self] content, kind, onText in
            try await self.conversation.send(content, kind: kind, via: self.backend, onText: onText)
        }
        e.host = self
        e.lessonWatch = self
        e.noteCard = noteCard
        // The note sits beside the lesson app's front window (the front app's, before a lesson).
        noteCard.windowFrame = { [weak self] in
            guard let self else { return nil }
            // The app the question was asked over (never Navi itself, which is in front while they type).
            let own = ProcessInfo.processInfo.processIdentifier
            guard let pid = self.engine.lessonApp ?? self.frontApp?.processIdentifier, pid != own else { return nil }
            let top = NSScreen.screens.first?.frame.maxY ?? 0   // window bounds use top-left coordinates
            // Its biggest window that is actually on a screen: a window parked off the edge doesn't count.
            return Self.onScreenWindows().filter { $0.pid == pid && $0.layer == 0 }
                .map { NSRect(x: $0.bounds.minX, y: top - $0.bounds.maxY, width: $0.bounds.width, height: $0.bounds.height) }
                .filter { r in NSScreen.screens.contains { $0.visibleFrame.intersects(r) } }
                .max { $0.width * $0.height < $1.width * $1.height }
        }
        e.actions = errands
        // A web lookup can take ten seconds: say that's what the wait is.
        NotificationCenter.default.addObserver(forName: .naviLookingUp, object: nil, queue: .main) { [weak self] note in
            guard let self, !self.engine.beatsPlaying else { return }
            let web = (note.object as? String)?.lowercased().hasPrefix("web") ?? true
            self.showWorking(web ? "Looking it up…" : "Checking your Mac…", at: NSEvent.mouseLocation)
        }
        // Before the first words, the status says what Claude is really doing (Tutor.WaitLine).
        NotificationCenter.default.addObserver(forName: .naviWaiting, object: nil, queue: .main) { [weak self] note in
            guard let self, let w = note.object as? Shell.Waiting else { return }
            if w == .sent {
                self.stillWork?.cancel()
                let still = DispatchWorkItem { [weak self] in self?.wantWaitLine(Tutor.WaitLine.still) }
                self.stillWork = still
                DispatchQueue.main.asyncAfter(deadline: .now() + Tutor.WaitLine.stillAfter, execute: still)
            }
            guard self.waitLine.showing != Tutor.WaitLine.still else { return }
            self.wantWaitLine(Tutor.WaitLine.line(for: w))
        }
        e.topicPill = topicPill
        e.conversation = conversation
        e.frontApp = { [unowned self] in
            self.frontApp.map { Shell.AppInfo(bundleID: $0.bundleIdentifier, name: $0.localizedName, pid: $0.processIdentifier) }
        }
        e.onBeatStart = { [unowned self] in self.endWait() }   // the answer is here
        return e
    }()

    static func ringLooksLikeSize(_ pts: [CGPoint], _ shot: ScreenShot) -> Bool { Tutor.ringLooksLikeSize(pts, in: shot.pixelSize) }

    /// Every coordinate is clamped into the screenshot before mapping.
    static func clamp(_ p: CGPoint, _ shot: ScreenShot) -> CGPoint { Tutor.clamp(p, in: shot.pixelSize) }

    // MARK: Bubble

    private func showBubble(_ text: String, at global: NSPoint, style: Caption.Style) {
        caption.show(text, style: style, at: global)
    }

    private func hideBubble() { caption.hide() }

    // MARK: Typing

    private func type(_ t: TypeRequest, shots: [ScreenShot], reply: String, anchor: NSPoint) {
        let shot = Self.shot(t.screen, in: shots)
        let point = t.at.map { shot.globalPoint($0) }
        frontApp?.activate(options: [])
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
            guard let self else { return }
            let outcome = AX.insert(t.text, at: point, frontPID: self.frontApp?.processIdentifier)
            self.showBubble(reply.isEmpty ? outcome.message : "\(reply) \(outcome.message)", at: anchor, style: .answer)
        }
    }


    // MARK: Lessons





    func stopActWatch() {
        if let actWatch { NSEvent.removeMonitor(actWatch) }
        actWatch = nil
    }


    // MARK: Windows on screen

    /// On-screen windows, for the window under a step (`Tutor.Watch`): NaviCore's `Tutor`.
    typealias ScreenWindow = Tutor.ScreenWindow

    static func onScreenWindows() -> [ScreenWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard let id = w[kCGWindowNumber as String] as? CGWindowID, let pid = w[kCGWindowOwnerPID as String] as? pid_t,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  (w[kCGWindowAlpha as String] as? CGFloat ?? 1) > 0 else { return nil }
            let title = w[kCGWindowName as String] as? String ?? ""
            return ScreenWindow(id: id, pid: pid, layer: w[kCGWindowLayer as String] as? Int ?? 0,
                                bounds: CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0),
                                name: title.isEmpty ? (w[kCGWindowOwnerName as String] as? String ?? "a window") : title)
        }
    }




    // MARK: Screen changes

    /// When the screen moves under the drawing (a scroll, another
    /// app, another Space), the marks are wrong, so clear them and let the words
    /// carry on. A lesson step is re-placed after a scroll and paused after a switch.
    private func watchScreenChanges() {
        // Typing steps in lessons: only when a key is pressed and in which app, never which key.
        NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return }
            let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            self.engine.keySeen(pid: pid)   // keys scroll too: marks left over what moved go
            guard self.engine.lesson != nil, !e.modifierFlags.contains(.command) else { return }
            self.engine.keyPressed(returnKey: e.keyCode == 36 || e.keyCode == 76, pid: pid)
        }
        NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] e in
            guard let self else { return }
            // Trackpad gestures report when they begin; a plain wheel has no phase, so each tick counts.
            if e.phase == .began || (e.phase.isEmpty && e.momentumPhase.isEmpty) { self.gestureBegan = Date() }
            // A scroll that started before this answer appeared is the user finishing what they were
            // doing, not moving the screen under the drawing.
            guard self.gestureBegan >= self.answerStarted else { return }
            // A mouse wheel reports lines, a trackpad points: about ten points to a line.
            let lines = abs(e.scrollingDeltaY) + abs(e.scrollingDeltaX)
            self.engine.scrolled(e.hasPreciseScrollingDeltas ? lines : lines * 10)
        }
        let ws = NSWorkspace.shared.notificationCenter
        ws.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] n in
            guard let self, let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                  app.processIdentifier != getpid() else { return }
            let name = app.localizedName ?? "another app"
            // The full menu read happens now, while they look, so a question only re-reads (`MenuKeys`).
            let pid = app.processIdentifier
            Task.detached(priority: .utility) { _ = AX.menus(pid: pid) }
            // Told once its window has come up (activation is reported a moment before the
            // windows are reordered), so whether it covers the step can be read off the screen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid else { return }
                let there = Self.screen(ofFrontWindowOf: pid).map(Capture.displayID)
                self.engine.appCameForward(pid: pid, name: name, display: there)
            }
        }
        ws.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.engine.spaceChanged()
        }
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front != getpid() {
            Task.detached(priority: .utility) { _ = AX.menus(pid: front) }
        }
        // The window an answer is about moving or closing puts its marks away.
        WindowWatch.shared.onChange = { [weak self] change in self?.engine.windowChanged(change) }
    }


    /// Displays changed under a lesson (decision 14): marks stay where they were, and Navi
    /// looks again only if the armed step's own display moved or resized. If that display
    /// is gone, the lesson waits on the card ("I did it" looks again).
    private func displaysChanged(_ changed: Set<CGDirectDisplayID>) {
        guard let step = lesson?.armed, changed.contains(step.display) else { return }
        if Capture.screen(step.display) == nil {
            trace("The step's display went away: pausing the lesson.")
            engine.pauseLesson(why: "the step's display went away")
        } else {
            trace("The step's display changed: looking again.")
            _ = engine.lookAgain(Tutor.spaceEvent(step.label), why: "its display changed")
        }
    }

    /// The display holding an app's frontmost window, if it has one on screen.
    static func screen(ofFrontWindowOf pid: pid_t) -> NSScreen? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]],
              let w = list.first(where: { ($0[kCGWindowOwnerPID as String] as? pid_t) == pid && ($0[kCGWindowLayer as String] as? Int) == 0 }),
              let b = w[kCGWindowBounds as String] as? [String: CGFloat],
              let x = b["X"], let y = b["Y"], let width = b["Width"], let height = b["Height"] else { return nil }
        let top = NSScreen.screens.first?.frame.maxY ?? 0   // window bounds use top-left coordinates
        let centre = NSPoint(x: x + width / 2, y: top - (y + height / 2))
        return NSScreen.screens.first { NSMouseInRect(centre, $0.frame, false) }
    }


    // MARK: Keys during a step

    /// A ⌘ shortcut or Return in the lesson's app may have done the step without a click:
    /// a wake-up for the watch, which looks again if the screen changed (`engine.woke`).
    private func keyPressedDuringStep(_ e: NSEvent) {
        guard lesson?.armed != nil, let home = lessonApp, NSWorkspace.shared.frontmostApplication?.processIdentifier == home,
              e.modifierFlags.contains(.command) || e.keyCode == 36 else { return }
        engine.woke(.key)
    }
    private var keyMonitor: Any?

    /// The process that owns the topmost window under a point (AppKit global coordinates).
    static func windowOwner(at p: NSPoint) -> pid_t? {
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        let q = CGPoint(x: p.x, y: top - p.y)   // window bounds use top-left coordinates
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list where (w[kCGWindowLayer as String] as? Int) == 0 {
            guard let b = w[kCGWindowBounds as String] as? [String: CGFloat],
                  CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0).contains(q) else { continue }
            return w[kCGWindowOwnerPID as String] as? pid_t
        }
        return nil
    }



    // MARK: Away and back

    /// A fresh screenshot and the lesson's next move: the step again, or the next one.
    /// A request to Claude is in flight: a fresh look would only collide with it
    /// (and its answer already sees the new screen).
    private var waitingForReply: Bool { engine.waitingForReply }







    #if DEBUG
    func demoScroll() { engine.scrolled(60, anyWindow: true) }
    #endif

    // MARK: Clearing and cancelling

    func fail(_ error: Error, at anchor: NSPoint) {
        trace("Failed: \(Swift.type(of: error))")
        // The detail can carry Claude Code's stderr, which can echo the question.
        trace("Failed: \(Redact.secrets(in: String(describing: error).prefix(400).description))", content: true)
        stopActWatch()   // a later click mustn't start a surprise "they acted again" turn
        buddy.set(.idle)
        Owl.shared.set(.idle)
        Owl.shared.react(.sorry, for: 3)
        buddy.comeBack()
        let (sentence, setup) = Self.sentence(for: error, screenRecording: CGPreflightScreenCaptureAccess())
        showBubble(sentence, at: anchor, style: .status)
        scheduleClear(after: 8)
        if setup { showSetup() }
    }

    /// A plain sentence for what went wrong, never Apple's or Claude Code's raw text (that's
    /// traced), and whether the setup guide should open to fix it.
    static func sentence(for error: Error, screenRecording: Bool) -> (String, setup: Bool) {
        let ns = error as NSError
        // ScreenCaptureKit: no permission yet (-3801), or granted but not yet relaunched.
        if ns.domain.contains("SCStreamError") || ns.domain == "Capture" {
            if !screenRecording || ns.code == -3801 {
                return ("Navi can't see your screen yet. Turn on Screen Recording for Navi in System Settings, then quit and reopen Navi.", true)
            }
            return ("Navi couldn't see your screen just then. Try again in a moment.", false)
        }
        if let known = ConnectionProblem(error: error) { return (known.spoken, false) }
        switch error {
        case ClaudeCLIError.failed(let m) where m.contains("already running"):
            return ("Navi is still finishing the last answer. Try again in a moment.", false)
        case ClaudeCLIError.failed, ClaudeCLIError.exited:
            return ("Claude Code stopped before it answered. Try again; if it keeps happening, check the connection in Navi's Settings.", false)
        case ClaudeError.http(let code, _):
            return ("Claude's service answered with an error (\(code)). Try again in a moment.", false)
        case ClaudeError.stream:
            return ("The answer was cut off. Try asking again.", false)
        default: break
        }
        if error is LocalizedError { return (error.localizedDescription, false) }
        if ns.domain == NSURLErrorDomain { return ("Navi couldn't reach Claude. Check your internet connection.", false) }
        return ("Something went wrong on the way. Try again.", false)
    }

    private func scheduleClear(after seconds: TimeInterval) {
        clearDue = false
        armClear(after: seconds)
    }

    private func armClear(after seconds: TimeInterval) {
        clearTimer?.invalidate()
        clearTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in self?.readingTimeUp() }
    }

    /// The answer's reading time ran out while they were typing under it.
    private var clearDue = false

    /// Whether an answer whose reading time is up goes now. Not while they're typing under it:
    /// the timer took the reply line, and the words typed in it, away mid-sentence (2026-11-19).
    /// A line with words in it waits for them like the type bar does (decision 11); an empty
    /// one they've left has nothing to come back to.
    static func clearsWhenTimeIsUp(lineOpen: Bool, typed: Bool, hasKeys: Bool) -> Bool {
        !lineOpen || (!typed && !hasKeys)
    }

    /// How long an answer stays once the line under it is put away without a reply: what was
    /// left of its time, and never less than a moment to look at it again.
    static func holdAfterLine(left: TimeInterval) -> TimeInterval { max(left, 8) }

    private func readingTimeUp() {
        guard Self.clearsWhenTimeIsUp(lineOpen: caption.answering, typed: caption.lineTyped, hasKeys: caption.lineHasKeys) else {
            if !clearDue { trace("Answer kept past its time: they're typing under it.") }
            clearDue = true
            armClear(after: 3)   // looks again: an empty line they've left goes with the answer
            return
        }
        if clearDue { trace("Answer cleared: the line under it was left empty.") }
        clearScreen()
    }

    /// The line under the words was put away without a reply: the answer's time starts again.
    /// (A reply that's sent starts a turn, which stops the timer itself.)
    private func lineClosed() {
        engine.replyPutAway()   // after a cut-in, this is what gives the answer its way out
        guard let t = clearTimer, t.isValid else { return }
        scheduleClear(after: Self.holdAfterLine(left: clearDue ? 0 : t.fireDate.timeIntervalSinceNow))
    }

    /// Clears drawings and the bubble, but keeps an armed lesson step.
    func clearScreen() {
        clearTimer?.invalidate()
        clearDue = false
        if !markMode.isDrawing { markMode.clear() }
        noteCard.hide()
        // A step still waiting on the user (a click, a scroll, typing, or the pause card): its
        // sentence stays up until it's taken (decision 10), and Esc stays Navi's.
        let waiting = lessonWaiting || lessonPaused
        if !waiting { Owl.shared.settle() }
        if !(waiting && caption.style == .answer) { caption.clear() }
        if lesson?.armed == nil { buddy.comeBack(); buddy.tint(.ink) }
        if lesson?.armed != nil {
            overlays.views.forEach { $0.fadeDrawings() }
        } else {
            overlays.clearAll()
        }
        if !waiting { setEscape(false) } else { refreshEscape() }
        restNaviSoon()
        showTopicPill()
    }

    /// Setup was opened once this session for a lesson that needs Accessibility.
    private var accessibilityNagged = false

    /// A lesson step is armed and waiting for the user: a click, a scroll or typing.
    private var lessonWaiting: Bool { lesson?.armed != nil || engine.scrollStep != nil || engine.typeStep != nil }

    /// Stops the current answer before a new press.
    private func reset() {
        // Screens grabbed for a question that never came aren't sent with a later one.
        shotsTask?.cancel(); shotsTask = nil
        contextTask?.cancel(); contextTask = nil
        turn?.cancel()
        turn = nil
        engine.bump()
        // Scroll and typing steps too: a scroll while the new question is prepared mustn't take one.
        engine.disarmAll()
        clearTimer?.invalidate()
        clearDue = false
        overlays.clearAll()
        caption.hide()
        panel.orderOut(nil)
        pendingGesture = nil
        buddy.comeBack()
        buddy.set(.idle)
    }

    /// The × on a finished answer: what its timer would do, now, and an answer in the notch
    /// goes too. The conversation stays, so the next question follows on; a lesson and a
    /// download carry on (Stop and Esc are what end those).
    func closeAnswer() {
        clearScreen()
        if !(lessonWaiting || lessonPaused) { caption.hide() }
        trace("Answer closed: ×.")
    }

    /// One gesture cancels everything: the model, the drawings and a lesson.
    func escape() {
        // Drawing too: Esc puts away everything they opened, marks and question (2026-11-18).
        markMode.clear()
        let panelWasOpen = panel.isVisible
        gesture.stop()
        pressedAt = nil
        reset()
        errands.cancel()
        engine.endLesson(clear: true)
        setEscape(false)
        // Back to the app they asked from; closed from another app (the bar's ×), that app keeps the keys.
        if panelWasOpen, NSApp.isActive { frontApp?.activate(options: []) }
        restNaviSoon(1)
        trace("Escape: stopped everything.")
    }

    // MARK: Menu actions

    /// Whether a lesson is going now (dropped files go straight into it).
    var inLesson: Bool { engine.lesson != nil }

    /// Files dropped on Navi or added in History. Secrets are refused (beeped, never kept);
    /// with nothing left to attach, false.
    @discardableResult
    func attach(_ urls: [URL], to target: Tutor.Engine.AttachTarget, announce: Bool = true, openTyping: Bool = true) -> Bool {
        let fine = urls.filter { !MacErrands.isSecret($0) }
        if fine.count < urls.count {
            NSSound.beep()
            trace("Not attached: \(urls.count - fine.count) file(s) in a private place (keys, keychains, mail…).")
        }
        guard !fine.isEmpty else { return false }
        engine.attach(fine.map(\.path), to: target, announce: announce)
        // Outside a lesson, they'll want to ask about it: the ask bar opens, showing the files.
        if openTyping, target == .current, !inLesson { DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.typeNow() } }
        return true
    }

    /// The ask bar's paperclip: files or folders for this conversation, then back to typing.
    func chooseFiles() {
        let open = NSOpenPanel()
        open.canChooseFiles = true
        open.canChooseDirectories = true
        open.allowsMultipleSelection = true
        open.prompt = "Add"
        open.message = "Lecture slides, a practical, notes or a whole folder: Navi uses them for the rest of this conversation."
        NSApp.activate(ignoringOtherApps: true)
        let chosen = open.runModal() == .OK ? open.urls : []
        if !chosen.isEmpty { attach(chosen, to: .current, announce: false, openTyping: false) }
        panel.showTopic(topicPillText)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(panel.field)
    }

    /// Picks a kept lesson up again (the menu's Carrying on, or History).
    func resumeLesson(_ id: String) {
        reset()
        engine.resume(id)
    }

    func newConversation() {
        // The answer in flight stops too, whichever backend: otherwise its reply re-creates
        // the lesson and re-arms a step in the "fresh" conversation.
        reset()
        // Only the connection in use: resetting another would start its process for nothing.
        if settings.backend == .antigravity { antigravity.reset() } else { cli.reset() }
        api.reset()
        conversation.reset()
        engine.endLesson(clear: true)
        engine.clearTopic()
        setEscape(false)
        restNaviSoon(1)
    }

    func setBackend(_ b: Backend) {
        MainActor.assumeIsolated { Connection.shared.choose(b) }
        if b == .cli { cli.prewarm() }
        // Antigravity's processes run only while it is the connection: nothing of it lingers after a switch.
        if b == .antigravity { antigravity.prewarm() } else { antigravity.shutdown() }
    }

    /// The Antigravity model ("" for its own default).
    func setAntigravityModel(_ slug: String) {
        settings.antigravityModel = slug
        newConversation()
        SettingsWindow.refresh()
    }

    /// Coming back from Terminal after `claude auth login`, for instance.
    func applicationDidBecomeActive(_ note: Notification) {
        MainActor.assumeIsolated { Connection.shared.refresh() }
    }

    /// Navi opened while it is already running (Spotlight, Finder, Launchpad): show Settings, or
    /// the setup guide while setup isn't finished. On a full menu bar Navi's icon can sit wholly
    /// behind the screen's notch (seen 2026-12-01), and this is then the only way in.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        let setup = !settings.onboarded || !AX.trusted || !CGPreflightScreenCaptureAccess()
        trace("Opened again while running: showing \(setup ? "the setup guide" : "Settings").")
        if setup { showSetup() } else { SettingsWindow.show(app: self) }
        return false
    }

    func setModel(_ m: String) {
        settings.model = m
        newConversation()
    }

    func setEffort(_ e: String) {
        settings.effort = e
        newConversation()
    }

    func setBuddy(_ on: Bool) {
        settings.buddy = on
        buddy.setEnabled(on)
        if on && !settings.naviAlways && !busy { buddy.rest() }
    }

    func setNaviAlways(_ on: Bool) {
        settings.naviAlways = on
        on ? buddy.summon() : buddy.rest(after: 1)
    }

    /// Something is on screen or under way: Navi shouldn't fade.
    private var busy: Bool { turn != nil || lesson != nil }

    /// Navi present when needed: after a quiet spell it fades, unless it should always show.
    private func restNaviSoon(_ delay: TimeInterval = 3) {
        guard !settings.naviAlways, lesson?.armed == nil else { return }
        buddy.rest(after: delay)
    }

    func applySharing() {
        overlays.applySharing()
        buddy.applySharing()
        caption.applySharing()
    }

    func openSkillsFolder() {
        Skills.migrate()
        try? FileManager.default.createDirectory(at: Skills.folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(Skills.folder)
    }

    /// Setup: the guide pane beside System Settings, which teaches each step with
    /// Navi's light and pen. The full window (`showConnection`) holds the connection choices.
    func showSetup() {
        let g = setupGuide ?? SetupGuide()
        setupGuide = g
        g.onConnect = { [weak self] in self?.showConnection() }
        g.onDone = { [weak self] in self?.overlays.clearAll(); self?.buddy.comeBack() }
        g.light = { [weak self] p in
            guard let self else { return }
            if let p { self.buddy.fly(to: p, clear: 14) } else { self.buddy.comeBack() }
        }
        g.marks = { [weak self] ring, arrow, note in
            guard let self else { return }
            self.overlays.clearAll()
            if let ring, let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: ring.midX, y: ring.midY)) }) {
                let id = Capture.displayID(screen)
                self.overlays.drawTarget(CGPoint(x: ring.midX, y: ring.midY), radius: hypot(ring.width, ring.height) / 2 + 4,
                                         label: "my switch", snapped: ring, hover: false, on: id, delay: 0)
            }
            if let (from, to) = arrow, let screen = NSScreen.screens.first(where: { $0.frame.contains(to) }) {
                let id = Capture.displayID(screen)
                let wait = self.buddy.trace([from, to])
                self.overlays.setStrokeTime(self.buddy.traceTime([from, to]), on: id)
                self.overlays.drawShape(.arrow, [from, to], label: nil, on: id, delay: wait)
                if let note {
                    let at = CGPoint(x: to.x - 40, y: to.y - 36)
                    self.overlays.write(note, colours: [], at: self.overlays.writeSpot(note, at: at, on: id), anchor: at, on: id, delay: wait + 0.4)
                }
            }
        }
        g.present()
    }

    func showConnection() {
        let w = onboarding ?? OnboardingWindow(hotkeyLabel: settings.hotkeyLabel)
        w.onDone = { [weak self] in self?.settings.onboarded = true }
        w.connection.onChoose = { [weak self] in self?.setBackend($0) }
        onboarding = w
        w.present()
    }

    func recordShortcut() {
        hotkey = nil   // so pressing the current combo gets recorded, not triggered
        recorder.onDone = { [weak self] code, mods, label in
            guard let self else { return }
            self.settings.hotkeyCode = code
            self.settings.hotkeyMods = mods
            self.settings.hotkeyLabel = label
            self.registerHotkey()
        }
        recorder.onCancel = { [weak self] in self?.registerHotkey() }
        recorder.begin()
    }
}

#if DEBUG
/// Read-only handles for the GUI stress test (`--stress`).
extension AppController {
    var testCaption: Caption { caption }
    var testBuddy: Buddy { buddy }
    var testOverlays: OverlayManager { overlays }
    /// The answer clearing on its own (reading time over).
    func testClear() { clearScreen() }
    /// The type bar's ↩, as if pressed with `text` in it.
    func testSubmit(_ text: String) { panel.orderOut(nil); panel.onSubmit?(text) }
    static var tryFirstNoteForTests: String { Tutor.tryFirstNote }
    func testPause() { engine.pauseLesson(why: "gallery") }
    /// A click on the armed step, as if the user made it (practice questions in the gallery).
    func testClick(at p: NSPoint) { graceUntil = nil; engine.stepClicked(at: p) }
    var testArmed: Bool { lesson?.armed != nil }
    /// Opens a surface for a look: PROMPT, RECORDER (demo scripts).
    func demoShow(_ what: String) {
        switch what {
        case "PROMPT": panel.show(on: Capture.screenUnderMouse(), markedSomething: false, topic: topicPillText, app: frontApp?.localizedName)
        case "RECORDER": recorder.begin()
        default: break
        }
    }
}
#endif

// MARK: - The engine's host and lesson watch

extension AppController: Shell.Host, Shell.LessonWatch {
    func restSoon(after delay: TimeInterval) { restNaviSoon(delay) }
    func refreshFrontApp() { frontApp = currentFrontApp() }
    func lessonStarted() {
        DispatchQueue.main.async { [weak self] in self?.refreshEscape() }   // a single Esc is the app's now
    }
    func lessonEnded() {
        DispatchQueue.main.async { [weak self] in self?.refreshEscape() }   // a single Esc is Navi's again
    }

    /// An answer is about to play: scrolls from now on move the screen under it.
    func prepareTurn() {
        answerStarted = Date()
    }


    func answerShown(_ played: Tutor.Engine.Played, shots: [any Shell.Screenshot], anchor: CGPoint) {
        let parsed = TagParser.parse(played.reply)
        if played.shown.isEmpty && parsed.typing == nil { hideBubble() }
        if let typing = parsed.typing { type(typing, shots: shots.compactMap { $0 as? ScreenShot }, reply: played.shown, anchor: anchor) }
    }

    func answerLeft(words: Int) {
        scheduleClear(after: Tutor.answerHold(words: words))
        showTopicPill()
    }

    func turnFinished(_ played: Tutor.Engine.Played, answerWanted: Bool, gen: Int) {
        // The answer and its drawings stay up long enough to read.
        let words = played.shown.split(separator: " ").count
        if !answerWanted { scheduleClear(after: Tutor.answerHold(words: words)) }
        // Clicks reach Navi without Accessibility, keys don't: a typing step would wait forever.
        if engine.typeStep != nil, !AX.trusted {
            trace("Accessibility is off: the typing step can't see keys.")
            caption.setKicker("ACCESSIBILITY IS OFF · NAVI CAN'T SEE YOUR TYPING")
            if !accessibilityNagged { accessibilityNagged = true; showSetup() }
        }
    }

    /// Watches a step: clicks and keys, and the pointer resting on a HOVER, reported to the
    /// engine as wake-ups. Whether the screen moved on is the engine's to tell (`Tutor.Watch`).
    func watch(_ step: Walkthrough.Step) {
        keyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.keyPressedDuringStep(e) }
        stepMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] e in
            self?.engine.stepClicked(at: NSEvent.mouseLocation, clicks: e.clickCount)
        }
        if step.hover {
            stepTimer = Timer.scheduledTimer(withTimeInterval: Walkthrough.HoverRest.interval, repeats: true) { [weak self] _ in
                self?.engine.hoverSample(at: NSEvent.mouseLocation)
            }
        }
        #if DEBUG
        if CommandLine.arguments.contains("--demo-click-steps") {
            // Test harness: take the step 3 s after it is armed, as a click on its centre.
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, let s = self.lesson?.armed, s.armedAt == step.armedAt else { return }
                self.engine.stepClicked(at: s.center)
            }
        }
        #endif
        refreshEscape()   // a single Esc is the app's again while the step waits (decision 9)
    }

    #if DEBUG || NAVI_LEARNER
    /// Test builds only (`NAVI_LEARNER=1 ./make-app.sh`, launched with `--demo-learner`): Navi
    /// plays the learner, clicking the middle of whatever it has armed (a step, or the item a
    /// walk has ringed) a moment after arming it, with a real click the app under it gets. A
    /// ring off its control makes this learner miss, as it would a person, so a lesson can be
    /// run end to end with nobody at the Mac, and scored from its log.
    func startLearner(after delay: TimeInterval, typing scripted: [String] = [], answers: [String] = [], stopAt: [String] = []) {
        var clicked: Date?
        var typedFor: Date?, typingSeen: Date?, scripts = scripted, toAnswer = answers, answered = false
        var reading = (sentence: "", since: Date())
        // A typing step: the keys its words ask for (or the next of --demo-type), typed into the app
        // once the sentence showing has had time to be read (typed sooner, the 4 Nov Neovim take's
        // keys went in while the words asking for them were still half read). The answer line: the
        // next of --demo-answers.
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self else { return }
            if self.engine.lastSentence != reading.sentence { reading = (self.engine.lastSentence, Date()) }
            if let t = self.engine.typeStep, typedFor != t.until {
                if typingSeen == nil { typingSeen = Date() }
                let read = Tutor.readingTime(words: reading.sentence.split(separator: " ").count)
                guard let seen = typingSeen, Date().timeIntervalSince(seen) > delay + 2,
                      Date().timeIntervalSince(reading.since) > read else { return }
                typedFor = t.until
                typingSeen = nil
                let keys: [LearnerKeys.Key] = scripts.isEmpty ? LearnerKeys.keys(in: self.engine.lastSentence) : Self.learnerScript(scripts.removeFirst())
                trace("Learner: types \(keys) for \"\(self.engine.lastSentence.prefix(80))\"")
                Self.learnerType(keys)
            }
            if self.engine.practiceOpen, !answered, !toAnswer.isEmpty {
                answered = true
                let a = toAnswer.removeFirst()
                trace("Learner: answers \"\(a)\"")
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { Self.learnerType([.text(a), .enter]) }
            } else if !self.engine.practiceOpen { answered = false }
        }
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, let s = self.lesson?.armed, !s.quiz, s.armedAt != clicked,
                  Date().timeIntervalSince(s.armedAt) > delay else { return }
            clicked = s.armedAt
            // --demo-stop-at: a step the take ends before (a save dialog's Save writes a file).
            if stopAt.contains(where: { s.label.localizedCaseInsensitiveContains($0) }) {
                trace("Learner: stops at \"\(s.label)\"")
                return
            }
            let p = CGPoint(x: s.ring.midX, y: s.ring.midY)
            let top = NSScreen.screens.first?.frame.maxY ?? 0   // CG events use top-left coordinates
            let cg = CGPoint(x: p.x, y: top - p.y)
            let clicks = s.hover ? 0 : s.kind == .double ? 2 : 1
            trace("Learner: \(s.hover ? "rests on" : clicks == 2 ? "double-clicks" : "clicks") \"\(s.label)\" at \(Int(p.x)),\(Int(p.y))")
            // Paced as a hand's are (all at once, Qt took a double-click as two clicks).
            DispatchQueue.global().async {
                let src = CGEventSource(stateID: .hidSystemState)
                CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: cg, mouseButton: .left)?.post(tap: .cghidEventTap)
                usleep(120_000)
                for n in stride(from: 1, through: clicks, by: 1) {
                    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
                        let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: cg, mouseButton: .left)
                        e?.setIntegerValueField(.mouseEventClickState, value: Int64(n))
                        e?.post(tap: .cghidEventTap)
                        usleep(40_000)
                    }
                    usleep(70_000)
                }
            }
        }
    }
    #endif

    #if DEBUG || NAVI_LEARNER
    /// A --demo-type entry: text, with <esc>, <enter> and <tab> for those keys ("<esc>7k").
    static func learnerScript(_ s: String) -> [LearnerKeys.Key] {
        var keys: [LearnerKeys.Key] = [], rest = s
        while !rest.isEmpty {
            if let r = rest.range(of: #"<(esc|enter|tab)>"#, options: [.regularExpression, .caseInsensitive]) {
                if r.lowerBound > rest.startIndex { keys.append(.text(String(rest[..<r.lowerBound]))) }
                switch rest[r].lowercased() { case "<esc>": keys.append(.escape); case "<tab>": keys.append(.tab); default: keys.append(.enter) }
                rest = String(rest[r.upperBound...])
            } else { keys.append(.text(rest)); rest = "" }
        }
        return keys
    }

    /// Real key presses, paced like a hand's: each character as its own press.
    static func learnerType(_ keys: [LearnerKeys.Key]) {
        DispatchQueue.global().async {
            let src = CGEventSource(stateID: .hidSystemState)
            func press(_ code: CGKeyCode, _ text: String? = nil) {
                for down in [true, false] {
                    let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
                    if let text { var u = Array(text.utf16); e?.keyboardSetUnicodeString(stringLength: u.count, unicodeString: &u) }
                    e?.post(tap: .cghidEventTap)
                    usleep(30_000)
                }
                usleep(110_000)
            }
            for k in keys {
                switch k {
                case .escape: press(53)
                case .enter: press(36)
                case .tab: press(48)
                case .space: press(49, " ")
                case .backspace: press(51)
                case .text(let t): for ch in t { press(0, String(ch)) }
                }
                usleep(250_000)
            }
        }
    }
    #endif

    func stopWatching() {
        // After the engine has cleared the armed step (it calls this first).
        DispatchQueue.main.async { [weak self] in self?.refreshEscape() }
        if let stepMonitor { NSEvent.removeMonitor(stepMonitor) }
        stepMonitor = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        stepTimer?.invalidate()
        stepTimer = nil
    }

    func watchForActing(_ acted: @escaping () -> Void) {
        stopActWatch()
        actWatch = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown]) { _ in acted() }
    }
}

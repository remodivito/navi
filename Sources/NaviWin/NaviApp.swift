import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Navi on Windows: the shell parts, the shared teaching engine, and the
/// platform's own business around it (Shell.Host, Shell.LessonWatch), the
/// twin of the Mac's AppController. Main thread; runs on RunLoop.main, which
/// on Windows also dispatches the hooks' and windows' messages.
final class NaviApp: Shell.Host, Shell.LessonWatch {
    let renderer = Renderer.shared
    let screens = WinScreens()
    let ui = WinUIReader()
    let light: WinLight
    let overlay: WinOverlay
    let caption: WinCaption
    let typeBar: WinTypeBar
    /// The paper note beside the app that a reply sketches on.
    let noteCard = WinNoteCard()
    let topicPill: WinTopicPill
    let markMode: WinMarkMode
    let hotkey = TapTrigger()
    let input = InputWatch()
    let conversation = Conversation()
    let locator = WinClaudeLocator()
    private(set) var engine: Tutor.Engine!
    private let cli = CLIBackend()
    private let api = APIBackend()
    private var backend: ChatBackend { Settings.shared.backend == .api ? api : cli }
    private var tray: Tray?
    /// Claude Code as last probed: nil when it isn't installed.
    private(set) var claude: ClaudeCodeStatus?
    /// Claude Code's plan, as last probed ("Max plan"), or nil when it isn't there.
    var claudeStatus: String? { claude.map { $0.loggedIn ? $0.planName : "signed out" } }
    private var claudeSignedIn: Bool { claude?.loggedIn ?? false }
    private(set) lazy var setup = SetupScreen(app: self)
    private(set) lazy var historyScreen: HistoryScreen = {
        let h = HistoryScreen()
        h.onResume = { [unowned self] id in self.resumeLesson(id) }
        h.onAttach = { [unowned self] paths, id in self.attach(paths, to: .kept(id), announce: false) }
        return h
    }()
    private(set) lazy var settingsScreen = SettingsScreen(app: self)
    /// Opening, keeping and downloading for the engine; Esc cancels a download (decision 13).
    private(set) lazy var errands = WinErrands(caption: caption)
    /// Setup listens for the typing key, to notice it's been found.
    var onTypingKey: (() -> Void)?
    private var frontApp: Shell.AppInfo?
    private var clearTimer: Timer?
    /// The answer's reading time ran out while they were typing under it.
    private var clearDue = false
    private var answerStarted = Date.distantPast
    private var prefetched: Task<[any Shell.Screenshot], Error>?
    /// When `prefetched` was started: a pre-capture is only "the screen now" for a little while.
    private var prefetchedAt = Date.distantPast

    /// Whether screens grabbed when typing began still count as the screen now.
    static func stillFresh(_ grabbed: Date, now: Date = Date()) -> Bool { now.timeIntervalSince(grabbed) < 90 }
    private var typingFromCard = false
    /// Test harness: take each step 3 s after it's armed, as a click on its centre (the Mac's --demo-click-steps).
    var demoClickSteps = false
    /// For tests: when Navi last started working, and last finished a turn.
    private(set) var lastWorking = Date.distantPast, lastFinished = Date.distantPast

    init() {
        guard renderer.start() else { fatalError("graphics: \(renderer.startError)") }
        ClaudeAccess.locator = locator
        ClaudeAccess.secrets = WinSecrets()
        light = WinLight()
        // Each real ask says whether it worked: a refused own sign-in stops counting as connected.
        ClaudeAccess.report = { result, backend in
            let signIn = backend == .cli ? ClaudeAccess.answeredWith : ClaudeAccess.signInStamp
            DispatchQueue.main.async { NaviApp.current?.askAnswered(result, via: backend, signIn: signIn) }
        }
        overlay = WinOverlay(light: light)
        caption = WinCaption(light: light)
        // Mark labels keep clear of the caption's pane.
        overlay.keepClear = { [weak caption] in caption.map { $0.isShowing ? [$0.view.frame] : [] } ?? [] }
        typeBar = WinTypeBar()
        topicPill = WinTopicPill()
        markMode = WinMarkMode()
        // Claude Code when it's here, else the API with a saved key.
        if !Settings.shared.backendChosen, locator.executable() == nil, ClaudeAccess.apiKey != nil { Settings.shared.backend = .api }
        let e = Tutor.Engine(overlay: overlay, light: light, caption: caption, ui: ui, screens: screens)
        e.send = { [unowned self] content, kind, onText in
            try await self.conversation.send(content, kind: kind, via: self.backend, onText: onText)
        }
        e.host = self
        e.lessonWatch = self
        // The window an answer is about moving or closing puts its marks away.
        WindowWatch.shared.onChange = { [weak e] change in e?.windowChanged(change) }
        e.noteCard = noteCard
        // The note sits beside the window of the app the question was asked over (the lesson's, in a lesson).
        noteCard.windowFrame = { [weak self] in
            guard let self else { return nil }
            let own = Int32(GetCurrentProcessId())
            guard let pid = self.engine.lessonApp ?? self.frontApp?.pid ?? self.ui.frontmostPID(), pid != own else { return nil }
            // Its biggest window that is really on a screen: one parked off the edge doesn't count.
            let displays = Displays.current()
            let wins = Self.onScreenWindows().filter { w in
                w.pid == pid && displays.contains { d in
                    CGRect(x: Double(d.pixels.left), y: Double(d.pixels.top), width: Double(d.pixels.right - d.pixels.left),
                           height: Double(d.pixels.bottom - d.pixels.top)).intersects(w.bounds) }
            }
            guard let w = wins.max(by: { $0.bounds.width * $0.bounds.height < $1.bounds.width * $1.bounds.height }),
                  let d = displays.first(where: { Int32(w.bounds.midX) >= $0.pixels.left && Int32(w.bounds.midX) < $0.pixels.right
                                                    && Int32(w.bounds.midY) >= $0.pixels.top && Int32(w.bounds.midY) < $0.pixels.bottom }) else { return nil }
            let tl = Displays.point(Double(w.bounds.minX), Double(w.bounds.minY), on: d), br = Displays.point(Double(w.bounds.maxX), Double(w.bounds.maxY), on: d)
            return CGRect(x: tl.x, y: br.y, width: br.x - tl.x, height: tl.y - br.y)
        }
        e.actions = errands
        // A web lookup can take ten seconds: say that's what the wait is.
        NotificationCenter.default.addObserver(forName: .naviLookingUp, object: nil, queue: .main) { [weak self] note in
            guard let self, !self.engine.beatsPlaying else { return }
            let web = (note.object as? String)?.lowercased().hasPrefix("web") ?? true
            self.showWorking(web ? "Looking it up…" : "Checking your PC…", at: self.screens.pointerLocation())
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
        e.frontApp = { [unowned self] in self.frontApp }
        e.onBeatStart = { [unowned self] in   // the answer is here; clicks from now on are the lesson's
            self.stopActWatch()
            self.endWait()
        }
        engine = e

        hotkey.mode = TapTrigger.mode(stored: Settings.shared.typeTrigger, chosen: TapTrigger.chosen)
        hotkey.onTap = { [weak self] in
            guard let self else { return }
            self.onTypingKey?()
            // A conversation on screen: reply under Navi's words, keeping everything up.
            if !self.typeBar.isOpen, self.engine.interject() { return }
            self.openTyping(fromCard: false)
        }
        hotkey.start()
        typeBar.onSubmit = { [weak self] q in self?.ask(q) }
        // Esc on the bar stops everything, as on the Mac: it's the way to stop now that Esc in the
        // user's app is theirs (the Navi key, then Esc). An empty Enter only puts the bar away.
        typeBar.onCancel = { [weak self] in self?.escape() }
        typeBar.onDismiss = { [weak self] in self?.typingCancelled() }
        typeBar.onClearTopic = { [weak self] in self?.engine.clearTopic() }
        // Mark starts drawing; while they draw it reads Done, and stops drawing with the marks kept.
        typeBar.onMark = { [weak self] in
            guard let self else { return }
            if self.markMode.isDrawing { self.markMode.finish() } else { self.startMarking() }
        }
        markMode.onDrawing = { [weak self] on in self?.typeBar.setDrawing(on) }
        // Files into the typing box join this conversation (and the lesson going now); the chip counts them.
        typeBar.onFiles = { [weak self] paths in
            guard let self else { return }
            self.attach(paths, to: .current, announce: false, openTyping: false)
            self.typeBar.setTopic(self.engine.pillText)
        }
        typeBar.onAttach = { [weak self] in self?.chooseFiles() }
        markMode.onChange = { [weak self] marks in self?.typeBar.setMarks(marks) }
        markMode.onLayers = { [weak self] in self?.typeBar.placeAreas(blockingBar: true) }
        markMode.onDone = { [weak self] in self?.typeBar.placeAreas() }
        // While drawing, Esc finishes and Ctrl+Z takes back the last mark; the bar keeps its typing.
        typeBar.intercept = { [weak self] vk, ctrl in
            guard let self, self.markMode.isDrawing else { return false }
            // Esc puts away what they opened: the marks and the bar together (2026-11-18). ↩ asks with them.
            if vk == VK_ESCAPE { self.escape(); return true }
            if ctrl && vk == 0x5A { self.markMode.undo(); return true }
            return false
        }
        // A lesson waiting on them: the caption's chips. The reply hint names the key in use.
        caption.onChoice = { [weak self] c in self?.engine.pauseChoice(c) }
        caption.typingKey = { [weak self] in self?.hotkey.mode ?? TapTrigger.saved }
        topicPill.onOpenTyping = { [weak self] in self?.openTyping(fromCard: false) }
        topicPill.onClear = { [weak self] in self?.engine.clearTopic() }
        // Typed on the line under Navi's words (a practice answer, or a reply after the Navi key).
        caption.onAnswer = { [weak self] a in self?.ask(a, inLine: true) }
        caption.onHelp = { [weak self] h in
            self?.ask(h == .hint ? "Give me a hint for this one, but don't tell me the answer yet." : "Show me the answer and how to get there.")
        }
        // Esc on the line puts it away; everything on screen stays. Stop is the way to stop.
        caption.onAnswerCancel = { [weak self] in
            guard let self else { return }
            self.caption.endAnswer()
            self.caption.restLine()
            self.lineClosed()
        }
        caption.onStop = { [weak self] in self?.escape() }
        caption.onClose = { [weak self] in self?.closeAnswer() }

        input.onEscape = { [weak self] in self?.escape() }
        renderer.onDisplaysChanged = { [weak self] changed in self?.displaysChanged(changed) }
        input.onScroll = { [weak self] amount, began in self?.scrolled(amount, began: began) }
        input.onForeground = { [weak self] pid, hwnd in self?.appCameForward(pid, window: hwnd) }
        // A click outside Navi while typing: the keys are that app's again. A bar with a question or
        // marks in it stays up (decision 11); an empty one goes, quietly (2026-11-18).
        input.onPress = { [weak self] in
            guard let self else { return }
            // The line under Navi's words gives the keys back too, and waits with what's typed.
            if self.caption.answering { self.caption.leaveLine() }
            guard self.typeBar.isOpen, !self.markMode.isDrawing else { return }
            let empty = self.typeBar.view.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && self.markMode.marks.isEmpty
            if NaviApp.barClosesOnLeaving(empty: empty, drawing: self.markMode.isDrawing) { self.closeEmptyBar() } else { self.typeBar.pauseKeys() }
        }
        // A lesson's typing: only that a key was pressed, whether it was Return, and in which app.
        // The core counts it for a typing step and marks a reply on its way as describing old text.
        input.onTyped = { [weak self] isReturn in
            guard let self, self.engine.lesson != nil else { return }
            self.engine.keyPressed(returnKey: isReturn, pid: self.ui.frontmostPID())
        }
        // Keys scroll too (Ctrl+D, j and k, Page Down) and send no scroll: with marks up, the core
        // looks a moment later at whether what they're on has moved. When and which app, never which key.
        input.onKeySeen = { [weak self] in
            guard let self else { return }
            self.engine.keySeen(pid: self.ui.frontmostPID())
        }
        NaviApp.current = self
        input.start()
        if Settings.shared.backend == .cli { cli.prewarm() }
        // Text only, kept for a week: older conversations go at launch.
        History.shared.prune()
        trace("Navi for Windows started: \(Settings.shared.backend == .cli ? "Claude Code" : "the API")")
        probeClaude()
    }

    // MARK: Asking

    /// The typing key: the type bar opens, and the screens are grabbed now (quicker).
    func openTyping(fromCard: Bool) {
        // The bar is still up (they went to another app): it takes the keys again.
        if typeBar.isOpen { typeBar.resumeKeys(); return }
        topicPill.hide()
        light.summon()
        frontApp = ui.frontApp()
        typingFromCard = fromCard
        prefetched = Task { try await screens.captureAll() }
        prefetchedAt = Date()
        typeBar.open(topic: engine.pillText, app: frontApp?.name, at: screens.pointerLocation())
        setEscape(true)
    }

    /// Whether the type bar goes when the keys leave it. A bar with a question or marks in it
    /// waits for them to come back (decision 11); an empty one has nothing to come back to, and
    /// left up it sat over their work with no key to close it (2026-11-18).
    static func barClosesOnLeaving(empty: Bool, drawing: Bool) -> Bool { empty && !drawing }

    /// The empty bar goes, quietly. Not an Esc: errands and a lesson carry on, and the app
    /// they clicked keeps the keys.
    private func closeEmptyBar() {
        typeBar.close()
        markMode.clear()
        prefetched?.cancel()
        prefetched = nil
        if lessonWaiting || engine.lessonPaused { refreshEscape() } else if !caption.isShowing { setEscape(false); restSoon(after: 1) }
        showTopicPill()
        trace("Type bar: closed, empty, as the keys left it.")
    }

    private func typingCancelled() {
        markMode.clear()
        prefetched?.cancel()
        prefetched = nil
        if engine.lesson?.armed == nil && !caption.isShowing { setEscape(false); restSoon(after: 1) }
        if typingFromCard, let step = engine.lesson { _ = step }   // Escape there keeps the lesson
        showTopicPill()
    }

    /// Draw on the screen to show what you mean; the type bar waits for the question.
    func startMarking() {
        if !typeBar.isOpen { openTyping(fromCard: false) }
        topicPill.hide()
        markMode.begin()
    }

    func ask(_ question: String, inLine: Bool = false) {
        if caption.answering { caption.endAnswer() }
        let marks = markMode.marks
        markMode.finish()
        let question = question.isEmpty && !marks.isEmpty ? "Explain what I marked." : question
        // The screens grabbed when typing began, unless that was long ago (the bar left up meanwhile).
        let fresh = Self.stillFresh(prefetchedAt)
        if !fresh, let old = prefetched { old.cancel(); trace("Screens grabbed over 90 s ago: taking fresh ones.") }
        let shots = fresh ? prefetched : nil
        prefetched = nil
        let app = Self.askedAbout(now: ui.frontApp(), remembered: frontApp)
        frontApp = app
        answerStarted = Date()
        clearTimer?.invalidate()
        engine.ask(.init(question: question, fromCard: typingFromCard, inLine: inLine, anchor: screens.pointerLocation(),
                         screenshots: { [screens] in
                             if let shots, let got = try? await shots.value { return got }
                             return try await screens.captureAll()
                         },
                         context: { [ui] in Settings.shared.context ? await ui.context(for: app) : (nil, nil) },
                         marks: marks.isEmpty ? nil : { shots in Self.annotate(shots, marks: marks) }))
        typingFromCard = false
    }

    // MARK: The tray's settings

    func startTray() { tray = Tray(app: self) }

    /// For tests: opens the tray menu as a click on the icon would.
    func showTrayMenu() { tray?.showMenu() }
    /// The tray menu's items, built but not shown (checks).
    func trayMenuTitles() -> [String] {
        if tray == nil { startTray() }
        tray?.showMenu(buildOnly: true)
        return tray?.titles ?? []
    }

    /// Claude Code's version and sign-in, off the main thread.
    /// Debug (`--pretend-no-claude`): acts as if Claude Code weren't installed, for pictures of Connect Claude.
    var pretendNoClaude = false

    func probeClaude(then done: (() -> Void)? = nil) {
        if pretendNoClaude { claude = nil; done?(); return }
        let locator = self.locator
        DispatchQueue.global().async {
            let probe = locator.probe()
            DispatchQueue.main.async {
                switch probe {
                case .found(let s): self.claude = s
                case .unresponsive(let path): self.claude = ClaudeCodeStatus(path: path, version: "not answering", loggedIn: false, authMethod: "none", subscription: nil)
                case .notInstalled: self.claude = nil
                }
                done?()
            }
        }
    }

    // MARK: Connect Claude

    /// Connect Claude's button and the sentence under it, while it runs or after it failed.
    struct ConnectState: Equatable {
        var title: String          // "Installing…", "Waiting for your browser…"
        var note: String?          // the sentence under the button
        var failed = false
        /// What else to offer once the one click has failed: PowerShell when installing failed
        /// (or the Store's Navi left it to them), signing in in a window when the sign-in did, and
        /// the copied code once that window is open. Nothing to copy by hand before that.
        var fallback: Fallback = .powershell
    }
    enum Fallback: Equatable { case powershell, window, paste }
    private(set) var connect: ConnectState?

    /// Whether the Claude step should be the one button: Claude Code not installed or not
    /// signed in, Navi without its own sign-in, and no API key in use.
    var needsConnect: Bool {
        guard !(Settings.shared.backend == .api && ClaudeAccess.apiKey != nil) else { return false }
        return claudeRow.action == .signIn
    }

    /// The button's word: install and sign in, or only sign in.
    var connectTitle: String { connect?.title ?? claudeRow.button ?? "Sign in" }

    /// Settings' one Claude row (and setup's Claude step): what it says, and its one button.
    /// Whether the sign-in is Navi's own or Claude Code's is never theirs to tell apart.
    struct ClaudeRow: Equatable {
        enum Action: Equatable { case signIn, signOut, none }
        var detail: String
        var connected: Bool
        var button: String?
        var action: Action
    }

    var claudeRow: ClaudeRow {
        Self.claudeRow(installed: claude != nil, signedIn: claudeSignedIn, plan: claude?.planName,
                       ownSignIn: Secrets.claudeToken != nil, refused: ownSignInRefused)
    }

    /// `signedIn`: Claude Code says so (it does whenever Navi's own sign-in is saved). `ownSignIn`:
    /// Navi's own is saved, which Sign out takes away. `refused`: Claude refused that one.
    static func claudeRow(installed: Bool, signedIn: Bool, plan: String?, ownSignIn: Bool, refused: Bool) -> ClaudeRow {
        if !installed { return ClaudeRow(detail: "Claude Code isn't on this PC yet", connected: false, button: "Connect Claude", action: .signIn) }
        if ownSignIn && refused { return ClaudeRow(detail: "Claude didn't accept Navi's sign-in", connected: false, button: "Sign in again", action: .signIn) }
        let connected = "Connected · " + (plan ?? "Claude plan")
        if ownSignIn { return ClaudeRow(detail: connected, connected: true, button: "Sign out", action: .signOut) }
        if signedIn { return ClaudeRow(detail: connected, connected: true, button: nil, action: .none) }
        return ClaudeRow(detail: "Not signed in", connected: false, button: "Sign in", action: .signIn)
    }

    /// The sign-in's buttons while it runs or after it failed, alternatives first, the one to try
    /// last (setup and Settings): nothing to copy until the one click has failed.
    func signInButtons() -> [(title: String, primary: Bool, run: () -> Void)] {
        guard let c = connect else { return [(connectTitle, true, { [weak self] in self?.connectClaude() })] }
        guard c.failed else { return [(c.title, false, {})] }   // running: nothing to click
        switch c.fallback {
        case .powershell:
            return [("Use PowerShell instead", false, { [weak self] in self?.connectByHand() }), (c.title, true, { [weak self] in self?.connectClaude() })]
        case .window:
            return [("Sign in in a window", false, { [weak self] in self?.signInInWindow() }), (c.title, true, { [weak self] in self?.connectClaude() })]
        case .paste:
            return [("Try again", false, { [weak self] in self?.connectClaude() }), ("Use the copied code", true, { [weak self] in self?.useCopiedToken() })]
        }
    }

    /// Keeps a new sign-in: saved over whatever was there (a refused one too, with no Remove
    /// first), and a refusal remembered for the old one forgotten.
    @discardableResult
    static func keepSignIn(_ token: String, save: (String) -> Bool = Secrets.setClaudeToken) -> Bool {
        guard save(token) else { return false }
        Settings.shared.refusedSignIn = ""
        return true
    }

    /// One click: Claude Code installed if need be (Anthropic's installer, no window), then
    /// Navi's own sign-in in the browser, the token into Credential Manager.
    func connectClaude() {
        guard !ConnectClaude.running else { return }
        func show(_ s: ConnectState?) {
            connect = s
            setup.refresh()
            settingsScreen.refresh()
        }
        // The Store's Navi doesn't install other programs: Anthropic's page, the command copied, then back here.
        if ClaudeAccess.executable() == nil, !ConnectClaude.installsForYou {
            _ = WinErrands.copy(ConnectClaude.terminalCommand)
            let page = ConnectClaude.installPage.absoluteString
            _ = ShellExecuteW(nil, Array("open".utf16) + [0], Array(page.utf16) + [0], nil, nil, SW_SHOWNORMAL)
            trace("Connect: opened Anthropic's install page (the Store's Navi doesn't install it).")
            return show(ConnectState(title: "I've installed it",
                                     note: "Anthropic's page for Claude Code is open, and its install command is copied: paste it into PowerShell and press Enter. Then click here.",
                                     failed: true))
        }
        ConnectClaude.run(stage: { stage in
            switch stage {
            case .installing: show(ConnectState(title: "Installing…", note: "Getting Claude Code from Anthropic. This takes a minute."))
            case .signingIn: show(ConnectState(title: "Waiting for your browser…", note: "Approve Navi in the browser window that opened."))
            case .checking: show(ConnectState(title: "Checking…", note: "Making sure Claude accepts the sign-in."))
            }
        }, done: { [weak self] problem in
            guard let self else { return }
            if let problem {
                // Claude Code is here, so it was the sign-in that failed: a window is the other way.
                let signingIn = ClaudeAccess.executable() != nil
                show(ConnectState(title: "Try again", note: problem + (signingIn ? " Or sign in in a window instead." : ""),
                                  failed: true, fallback: signingIn ? .window : .powershell))
                return
            }
            self.signedIn()
        })
    }

    /// "Use PowerShell instead": the command the button replaces, copied, with where to paste it.
    func connectByHand() {
        _ = WinErrands.copy(ConnectClaude.terminalCommand)
        connect = ConnectState(title: "Try again", note: "Copied. Paste it into PowerShell and press Enter: \(ConnectClaude.terminalCommand)", failed: true)
        setup.refresh()
        settingsScreen.refresh()
    }

    /// Saves an Anthropic API key the person copied: never shown or logged.
    @discardableResult
    func saveCopiedKey() -> Bool {
        guard let key = KeyInput.clipboard()?.trimmingCharacters(in: .whitespacesAndNewlines), key.hasPrefix("sk-ant-"), key.count > 30 else {
            caption.show(status: "Copy your Anthropic API key first, then choose Use copied key.", at: screens.pointerLocation())
            scheduleClear(after: 6)
            return false
        }
        Secrets.write(key, account: Secrets.apiKeyAccount)
        return true
    }

    func connectionLine() -> (text: String, ok: Bool) {
        if Settings.shared.backend == .api {
            return ClaudeAccess.apiKey == nil ? ("No API key saved", false) : ("Anthropic API key", true)
        }
        let row = claudeRow
        return (row.detail, row.connected)
    }

    /// The running app, for the core's reports (`ClaudeAccess.report`), which come from anywhere.
    static weak var current: NaviApp?

    /// Navi's own sign-in is saved and Claude refused it on a real ask (remembered by its
    /// fingerprint, so a restart doesn't show it connected again, and a new one starts clean).
    /// `claude auth status` can't tell: it counts any saved token as signed in.
    var ownSignInRefused: Bool {
        guard let token = Secrets.claudeToken else { return false }
        return Settings.shared.refusedSignIn == ClaudeAccess.fingerprint(token)
    }

    /// A real ask through Claude Code worked or failed.
    /// `signIn`: the sign-in the answering process was started with. A process from before the
    /// last sign-in says nothing about the one saved now.
    func askAnswered(_ result: Result<Void, Error>, via b: Backend, signIn: String) {
        guard b == .cli, let token = Secrets.claudeToken else { return }
        let fingerprint = ClaudeAccess.fingerprint(token)
        if signIn != fingerprint { trace("Connection: an answer from a process started with an earlier sign-in; not held against this one.") }
        let was = Settings.shared.refusedSignIn
        let now = Self.refusedSignIn(after: result, ranWith: signIn, fingerprint: fingerprint, was: was)
        guard now != was else { return }
        Settings.shared.refusedSignIn = now
        trace(now.isEmpty ? "Connection: Navi's own sign-in works again." : "Connection: Claude refused Navi's own sign-in.")
        setup.refresh()
        settingsScreen.refresh()
    }

    /// What to remember after an ask: this sign-in's fingerprint when Claude refused it, nothing once
    /// it worked, else as it was (a plan limit or a busy Claude says nothing about the sign-in).
    /// `ranWith`: the sign-in the answering process was started with; an answer from one started
    /// with another sign-in changes nothing.
    static func refusedSignIn(after result: Result<Void, Error>, ranWith: String? = nil, fingerprint: String, was: String) -> String {
        if let ranWith, ranWith != fingerprint { return was }
        switch result {
        case .success: return was == fingerprint ? "" : was
        case .failure(let e): return ConnectionProblem(error: e) == .ownSignInRejected ? fingerprint : was
        }
    }

    func setBackend(_ b: Backend) {
        if b == .api, ClaudeAccess.apiKey == nil, !saveCopiedKey() { return }
        Settings.shared.backend = b
        Settings.shared.backendChosen = true
        newConversation()
        if b == .cli { cli.prewarm() } else { checkKey() }
        setup.refresh()
        settingsScreen.refresh()
    }

    func setModel(_ m: String) { Settings.shared.model = m; newConversation() }

    /// Asks Anthropic which models the saved API key can use (`KeyCheck`): the Model menu's names
    /// and each family's newest model. Only with the key as the connection; a plan has no list.
    func checkKey() {
        guard Settings.shared.backend == .api, let key = ClaudeAccess.apiKey else { return }
        KeyCheck.run(key: key) { [weak self] changed in if changed { self?.settingsScreen.refresh() } }
    }

    /// Whether Navi opened again shows setup rather than Settings: until setup has been finished.
    static func reopenShowsSetup(onboarded: Bool) -> Bool { !onboarded }

    /// Navi started again while it is running (the Start menu, a double-click): Settings, or setup
    /// while that isn't finished. The tray's overflow can hide the icon, as the Mac's notch can.
    func openedAgain() {
        let setUp = Self.reopenShowsSetup(onboarded: Settings.shared.onboarded)
        trace("Opened again while running: showing \(setUp ? "setup" : "Settings").")
        if setUp { setup.show() } else { checkKey(); settingsScreen.show() }
    }
    func setEffort(_ e: String) { Settings.shared.effort = e; newConversation() }

    func setNaviAlways(_ on: Bool) {
        Settings.shared.naviAlways = on
        on ? light.summon() : light.rest(after: 1)
    }

    /// The person's own choice of typing key (setup's first step, or Settings). It's marked as
    /// chosen so a stored right Alt isn't taken for the core's unset default at the next launch.
    func setTypeTrigger(_ m: TapDecider.Mode) {
        Settings.shared.typeTrigger = m.rawValue
        TapTrigger.chosen = true
        hotkey.mode = m
        tray?.refreshTip()
        setup.refresh()
        settingsScreen.refresh()
    }

    func setShowInRecordings(_ on: Bool) {
        Settings.shared.showInRecordings = on
        renderer.setCapturable(on)
    }

    // MARK: Displays

    /// What a display change means for an armed step (decision 14): nothing, unless its own
    /// display changed; then look again, or wait on the card if that display is gone.
    enum DisplayReaction: Equatable { case none, look, pause }
    static func reaction(stepDisplay: ScreenID?, changed: Set<ScreenID>, present: Set<ScreenID>) -> DisplayReaction {
        guard let d = stepDisplay, changed.contains(d) else { return .none }
        return present.contains(d) ? .look : .pause
    }

    /// Displays changed under a lesson: marks stay where they were, and Navi looks again only if
    /// the armed step's own display moved or resized; if it's gone, the lesson waits on the card.
    func displaysChanged(_ changed: Set<ScreenID>) {
        guard let step = engine.lesson?.armed else { return }
        let present = Set(Displays.current().map(\.id))
        switch Self.reaction(stepDisplay: step.display, changed: changed, present: present) {
        case .none: break
        case .pause:
            trace("The step's display went away: pausing the lesson.")
            engine.pauseLesson(why: "the step's display went away")
        case .look:
            trace("The step's display changed: looking again.")
            _ = engine.lookAgain(Tutor.spaceEvent(step.label), why: "its display changed")
        }
    }

    // MARK: Kept lessons and files

    /// Whether a lesson is going now (files given go straight into it).
    var inLesson: Bool { engine.lesson != nil }

    /// Files given to Navi. Private ones are refused (a beep, nothing kept); with nothing
    /// left to attach, false. Outside a lesson they'll want to ask about it: typing opens.
    @discardableResult
    func attach(_ paths: [String], to target: Tutor.Engine.AttachTarget, announce: Bool = true, openTyping: Bool = true) -> Bool {
        let fine = Files.allowed(paths)
        guard !fine.isEmpty else { return false }
        engine.attach(fine, to: target, announce: announce)
        if openTyping, target == .current, !inLesson, !typeBar.isOpen {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.openTyping(fromCard: false) }
        }
        historyScreen.refresh()
        return true
    }

    /// Files from Send to or the tray's Add files…: into the lesson going now; with nothing
    /// kept, this conversation; otherwise the user picks, from a small menu by the pointer.
    func takeFiles(_ paths: [String]) {
        let fine = Files.allowed(paths)
        guard !fine.isEmpty else { return }
        if inLesson { attach(fine, to: .current); return }
        let kept = Bookmarks.shared.all
        guard !kept.isEmpty else { attach(fine, to: .current); return }
        tray?.chooseWhere(fine, kept: kept)
    }

    /// The type bar's paperclip, and a MATERIAL offer's link (Shell.Host): files for this
    /// conversation, then back to typing. The bar lets the keys go while the picker's up.
    func chooseFiles() {
        typeBar.pauseKeys()
        let chosen = Files.pick(owner: nil)
        if !chosen.isEmpty { attach(chosen, to: .current, announce: false, openTyping: false) }
        if typeBar.isOpen {
            typeBar.setTopic(engine.pillText)
            typeBar.resumeKeys()
        } else {
            openTyping(fromCard: false)
        }
    }

    /// The tray's Add files…: the picker, then the same choice.
    func addFiles() {
        let paths = Files.pick(owner: nil)
        if !paths.isEmpty { takeFiles(paths) }
    }

    /// Picks a kept lesson up again (Carrying on, or History).
    func resumeLesson(_ id: String) {
        clearScreen()
        engine.resume(id)
    }

    func newConversation() {
        // The answer in flight stops too, whichever backend: otherwise its reply re-creates the
        // lesson and re-arms a step in the "fresh" conversation (M41).
        engine.stopPlayback("New conversation")
        engine.turn = nil
        prefetched?.cancel()
        prefetched = nil
        stopActWatch()
        errands.cancel()
        caption.hide()
        overlay.clearAll()
        cli.reset()
        api.reset()
        conversation.reset()
        engine.endLesson(clear: true)
        engine.clearTopic()
        setEscape(false)
        restSoon(after: 1)
    }

    /// The fallback once the one-click sign-in has failed: the same `claude setup-token`, in a
    /// console window of its own, whose code they copy back (it runs only on a click).
    func signInInWindow() {
        guard let exe = locator.executable() else { return connectClaude() }
        let launch = locator.launch(exe, ["setup-token"])
        let line = "\"\(launch.executable)\" " + launch.arguments.map { "\"\($0)\"" }.joined(separator: " ")
        let note = "echo. & echo Copy the long code above (it starts with sk-ant-), then click Use the copied code in Navi."
        var command = Array("cmd.exe /k \"\(line) & \(note)\"".utf16) + [0]
        var startup = STARTUPINFOW()
        startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
        var info = PROCESS_INFORMATION()
        if CreateProcessW(nil, &command, nil, nil, false, DWORD(CREATE_NEW_CONSOLE), nil, nil, &startup, &info) {
            CloseHandle(info.hProcess)
            CloseHandle(info.hThread)
        }
        connect = ConnectState(title: "Use the copied code",
                               note: "Approve Navi in your browser, then copy the long code the window shows (it starts with sk-ant-) and click Use the copied code.",
                               failed: true, fallback: .paste)
        setup.refresh()
        settingsScreen.refresh()
    }

    func useCopiedToken() {
        guard let text = KeyInput.clipboard(), let token = SignIn.token(in: text) else {
            connect = ConnectState(title: "Use the copied code",
                                   note: "There's no sign-in code on the clipboard yet. Copy the long code the window shows (it starts with sk-ant-), then click again.",
                                   failed: true, fallback: .paste)
            setup.refresh()
            settingsScreen.refresh()
            return
        }
        guard Self.keepSignIn(token) else {
            connect = ConnectState(title: "Try again", note: "Windows wouldn't save the sign-in in Credential Manager. Try again.", failed: true, fallback: .window)
            setup.refresh()
            settingsScreen.refresh()
            return
        }
        signedIn()
    }

    /// A new sign-in is kept: Claude is ready, and they're told so.
    func signedIn() {
        connect = nil
        Settings.shared.backend = .cli
        Settings.shared.backendChosen = true
        newConversation()
        cli.prewarm()
        probeClaude { [weak self] in self?.setup.refresh(); self?.settingsScreen.refresh() }
        setup.refresh()
        settingsScreen.refresh()
        caption.show(status: "Claude is connected.", at: screens.pointerLocation())
        scheduleClear(after: 4)
    }

    /// Sign out: Navi's own sign-in goes (Claude Code's own, if it has one, is left as it is).
    func signOut() {
        Secrets.removeClaudeToken()
        Settings.shared.refusedSignIn = ""
        connect = nil
        newConversation()
        cli.prewarm()
        probeClaude { [weak self] in self?.setup.refresh(); self?.settingsScreen.refresh() }
        setup.refresh()
        settingsScreen.refresh()
    }

    func quit() {
        SavedSettings.flush()
        cli.shutdown()
        tray?.remove()
        renderer.stop()
        exit(0)
    }

    /// Mark mode's marks drawn into the screenshots, numbered, described in words,
    /// with a close-up of each (the Mac's AppController.annotate).
    static func annotate(_ input: [any Shell.Screenshot], marks: [Mark]) -> Tutor.Engine.Marked {
        var shots = input
        var lines: [String] = []
        var closeUps: [[String: Any]] = []
        for (i, s) in input.enumerated() {
            guard let shot = s as? WinShot else { continue }
            let here = marks.enumerated().filter { shot.display.points.contains(CGPoint(x: $0.element.rect.midX, y: $0.element.rect.midY)) }
                .map { (number: $0.offset + 1, mark: $0.element) }
            guard !here.isEmpty else { continue }
            let burned = shot.burned(with: here)
            shots[i] = burned
            for (n, m) in here {
                lines.append(m.describe(n, pixel: burned.pixel, elements: []))
                if let jpeg = burned.closeUp(of: m) {
                    closeUps.append(Prompt.text("Close-up of mark \(n) (from screen \(shot.index)):"))
                    closeUps.append(Prompt.image(jpeg))
                }
            }
        }
        trace("Asked with \(marks.count) mark(s).")
        return Tutor.Engine.Marked(shots: shots, note: lines.isEmpty ? nil : Tutor.marksNote(lines), closeUps: closeUps)
    }

    // MARK: Shell.Host

    // The wait's status line (Tutor.WaitLine): what's up, a line waiting its turn, and "Still thinking…".
    private var waitLine = Tutor.WaitLine()
    private var waitWork: DispatchWorkItem?
    private var stillWork: DispatchWorkItem?

    /// Puts a line of the wait up now, or once the current one has had its time.
    private func wantWaitLine(_ line: String) {
        guard !engine.beatsPlaying, engine.waitingForReply else { return }
        switch waitLine.want(line, at: Date()) {
        case .show:
            trace("Wait: \(line)")
            showWorking(line, at: screens.pointerLocation())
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

    func showWorking(_ status: String, at p: CGPoint) {
        waitLine.shown(status, at: Date())
        lastWorking = Date()
        clearTimer?.invalidate()
        Owl.shared.set(.thinking)
        refreshEscape()   // a new turn: any scroll or typing step from before is gone
        if caption.awaitNext() { return }
        caption.show(status: status, at: p)
    }

    func fail(_ error: Error, at p: CGPoint) {
        light.set(.idle)
        Owl.shared.set(.idle)
        Owl.shared.react(.sorry, for: 3)
        light.comeBack()
        caption.show(status: error.localizedDescription, at: p)
        // A sign-in Claude refused (or none at all): the one click, under the words.
        if Settings.shared.backend == .cli, let action = Self.signInLink(for: ConnectionProblem(error: error)) {
            caption.link(action) { [weak self] in self?.connectClaude() }
        }
        scheduleClear(after: 8)
        trace("Turn failed: \(error)")
    }

    /// The link under a failed answer, when signing in would fix it.
    static func signInLink(for problem: ConnectionProblem?) -> String? {
        switch problem {
        case .ownSignInRejected?, .signInExpired?: return "Sign in again"
        case .notSignedIn?: return "Sign in"
        default: return nil
        }
    }

    /// What the engine and the app ask of Esc. Since 2026-11-05 Navi never takes it from the app in
    /// front (`grabsEscape`), so this only records the wish.
    func setEscape(_ on: Bool) {
        escWanted = on
        refreshEscape()
    }
    /// Whether Esc should stop Navi now (what the engine and the app asked for).
    private var escWanted = false

    /// Esc in the user's app is always theirs, in a lesson or not (decision 9, widened 2026-11-05):
    /// Esc while Navi answered in Neovim used to stop Navi and never reach Neovim. Navi's own ask
    /// bar and reply line take Esc themselves while they have the keys (`KeyInput`), so stopping is
    /// the Navi key, then Esc, or Stop. There's no double Esc to end a lesson.
    func refreshEscape() {
        input.escapeOn = Self.grabsEscape(wanted: escWanted, seesKeys: true)
    }

    /// Whether Navi takes Esc from whatever app is in front: never while it can see keys, which the
    /// low-level hook always can on Windows (the Mac's `grabsEscape`, with Accessibility on).
    static func grabsEscape(wanted: Bool, seesKeys: Bool) -> Bool { wanted && !seesKeys }

    /// A lesson step is armed and waiting for the user: a click, a scroll or typing.
    var lessonWaiting: Bool { engine.lesson?.armed != nil || engine.scrollStep != nil || engine.typeStep != nil }

    func clearScreen() {
        clearTimer?.invalidate()
        clearDue = false
        if !markMode.isDrawing { markMode.clear() }
        noteCard.hide()
        // A step still waiting on the user (a click, a scroll, typing, or the caption's chips): its
        // sentence stays up until it's taken (decision 10), and Esc stays as the step has it.
        let waiting = lessonWaiting || engine.lessonPaused
        if !waiting { Owl.shared.settle() }
        if !(waiting && caption.view.style == .answer) { caption.clear() }
        if engine.lesson?.armed == nil { light.comeBack(); light.tint(.ink) }
        if engine.lesson?.armed != nil { overlay.fadeDrawings() } else { overlay.clearAll() }
        if !waiting { setEscape(false) } else { refreshEscape() }
        restSoon(after: 3)
        showTopicPill()
    }

    /// The × on a finished answer: what its timer would do, now. The conversation stays, so the
    /// next question follows on; a lesson and a download carry on (Stop and Esc end those).
    func closeAnswer() {
        clearScreen()
        if !(lessonWaiting || engine.lessonPaused) { caption.hide() }
        trace("Answer closed: ×.")
    }

    func restSoon(after delay: TimeInterval) {
        guard !Settings.shared.naviAlways, engine.lesson?.armed == nil else { return }
        light.rest(after: delay)
    }

    func refreshFrontApp() { frontApp = ui.frontApp() }

    /// An answer is about to play.
    func prepareTurn() {
        answerStarted = Date()
    }

    /// A reply line was put away after a cut-in and the answer ends there: it gets its reading time.
    func answerLeft(words: Int) {
        scheduleClear(after: Tutor.answerHold(words: words))
        showTopicPill()
    }

    func answerShown(_ played: Tutor.Engine.Played, shots: [any Shell.Screenshot], anchor: CGPoint) {
        let parsed = TagParser.parse(played.reply)
        if played.shown.isEmpty && parsed.typing == nil { caption.hide() }
        if let typing = parsed.typing {
            let shot = shots.first { $0.index == typing.screen } ?? shots.first
            let point = typing.at.flatMap { p in shot.map { $0.global(p) } }
            let app = frontApp
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                let problem = self.ui.insert(typing.text, at: point, app: app)
                if let problem { self.caption.show(status: played.shown.isEmpty ? problem : "\(played.shown) \(problem)", at: anchor) }
            }
        }
    }

    func turnFinished(_ played: Tutor.Engine.Played, answerWanted: Bool, gen: Int) {
        lastFinished = Date()
        trace("Turn finished: \(played.drawings) drawing(s), \(played.step == nil ? "no step" : "a step to take")")
        let words = played.shown.split(separator: " ").count
        if !answerWanted { scheduleClear(after: Tutor.answerHold(words: words)) }
    }

    func lessonEnded() {
        DispatchQueue.main.async { [weak self] in self?.refreshEscape() }   // a single Esc is Navi's again
    }

    private func scheduleClear(after seconds: TimeInterval) {
        clearDue = false
        armClear(after: seconds)
    }

    private func armClear(after seconds: TimeInterval) {
        clearTimer?.invalidate()
        clearTimer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: false) { [weak self] _ in self?.readingTimeUp() }
    }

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

    /// The pill shows once the answer has cleared, while nothing else is at the top.
    private func showTopicPill() {
        guard let text = engine.pillText, !caption.isShowing, !typeBar.isOpen else { return }
        topicPill.show(text, on: screens.screenUnderPointer())
    }

    /// One key stops everything: typing, the request, the drawings, a lesson.
    func escape() {
        // Drawing too: Esc puts away everything they opened, marks and question (2026-11-18).
        markMode.clear()
        typeBar.close()
        prefetched?.cancel()
        prefetched = nil
        stopActWatch()
        // Cancels the turn and starts a new generation, and says the beats have stopped:
        // a cancelled turn returns before it can clear that itself.
        engine.stopPlayback("Escape")
        engine.turn = nil
        engine.disarmStep()
        clearTimer?.invalidate()
        overlay.clearAll()
        if caption.answering { caption.endAnswer() }
        caption.hide()
        light.comeBack()
        light.set(.idle)
        errands.cancel()
        engine.endLesson(clear: true)
        setEscape(false)
        restSoon(after: 1)
        trace("Escape: stopped everything.")
    }

    // MARK: Screen changes

    private func scrolled(_ amount: Double, began: Date) {
        // A scroll that started before this answer is the user finishing what they were doing.
        guard began >= answerStarted else { return }
        engine.scrolled(CGFloat(amount))
    }

    private func appCameForward(_ pid: Int32, window: HWND) {
        guard pid != Int32(GetCurrentProcessId()) else { return }
        // Another app forward while typing: the bar stays up and lets the keys go there.
        if typeBar.isOpen, pid != frontApp?.pid { typeBar.pauseKeys() }
        // The full menu read happens now, while they look, so a question only re-reads (`MenuKeys`).
        ui.warmMenus(pid: pid)
        // Told once the window order has settled, and only if that app is still in front: whether
        // it covers the step is read off the windows on screen (`WinUIReader.showing`), and a
        // window passed through on the way (Alt+Tab's switcher) is never reported.
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.switchSettles) { [weak self] in
            guard let self, Self.reportsSwitch(to: pid, front: self.ui.frontmostPID()) else { return }
            var display: ScreenID?
            if let w = GetForegroundWindow(), let m = MonitorFromWindow(w, DWORD(MONITOR_DEFAULTTONULL)) { display = Displays.id(m) }
            self.engine.appCameForward(pid: pid, name: WinUIReader.info(pid).name ?? "another app", display: display)
        }
    }

    /// The app a question is about: the one in front as it is sent. A reply under the words or a
    /// chip may be sent long after the bar was opened over another app, and a turn about that
    /// one would read the wrong window (the Mac's rule of 2026-11-20). Only with one of Navi's
    /// own windows in front is it the app remembered. Navi brings neither forward.
    static func askedAbout(now: Shell.AppInfo?, remembered: Shell.AppInfo?) -> Shell.AppInfo? { now ?? remembered }

    /// How long after an app comes forward the engine is told (the Mac's 0.3 s).
    static let switchSettles: TimeInterval = 0.3
    /// An app switch is reported only if that app is still the one in front when the wait is over.
    static func reportsSwitch(to pid: Int32, front: Int32?) -> Bool { front == pid }

    #if DEBUG || NAVI_LEARNER
    /// Test builds only (`--demo-learner [seconds]`): Navi plays the learner, clicking the middle
    /// of whatever it has armed (a step, or the item a walk has ringed) that many seconds after
    /// arming it, with real input the app gets. A ring off its control makes this learner miss,
    /// as it would a person, so a lesson can run end to end with nobody at the PC, and be
    /// scored from its log. Hover steps rest; quiz steps are skipped.
    func startLearner(after delay: TimeInterval) {
        var clicked: Date?
        trace("Learner: on, \(delay) s after each step is armed.")
        Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            guard let self, let s = self.engine.lesson?.armed, !s.quiz, s.armedAt != clicked,
                  Date().timeIntervalSince(s.armedAt) > delay,
                  let d = Displays.display(at: CGPoint(x: s.ring.midX, y: s.ring.midY), in: Displays.current()) else { return }
            clicked = s.armedAt
            let p = CGPoint(x: s.ring.midX, y: s.ring.midY)
            let px = Displays.pixel(p, on: d)
            let clicks = s.hover ? 0 : s.kind == .double ? 2 : 1
            trace("Learner: \(s.hover ? "rests on" : clicks == 2 ? "double-clicks" : "clicks") \"\(s.label)\" at \(Int(p.x)),\(Int(p.y))")
            // Paced as a hand's are: all at once, Qt takes a double-click as two clicks.
            let x = Int32(px.x.rounded()), y = Int32(px.y.rounded())
            DispatchQueue.global().async {
                SetCursorPos(x, y)
                Sleep(120)
                for _ in 0..<clicks {
                    for flag in [MOUSEEVENTF_LEFTDOWN, MOUSEEVENTF_LEFTUP] {
                        var i = INPUT()
                        i.type = DWORD(INPUT_MOUSE)
                        i.mi = MOUSEINPUT(dx: 0, dy: 0, mouseData: 0, dwFlags: DWORD(flag), time: 0, dwExtraInfo: 0)
                        _ = SendInput(1, &i, Int32(MemoryLayout<INPUT>.size))
                        Sleep(40)
                    }
                    Sleep(70)
                }
            }
        }
    }
    #endif

    // MARK: Shell.LessonWatch

    private var hoverTimer: Timer?

    /// Watches a step: clicks, keys and the pointer resting on a HOVER, reported to the engine
    /// as wake-ups. Whether the screen moved on is the engine's to tell (`Tutor.Watch`).
    func watch(_ step: Walkthrough.Step) {
        defer { refreshEscape() }   // a single Esc is the app's again while the step waits (decision 9)
        input.onClick = { [weak self] clicks in
            guard let self else { return }
            self.engine.stepClicked(at: self.screens.pointerLocation(), clicks: clicks)
        }
        input.onKey = { [weak self] vk, ctrl in self?.keyDuringStep(vk, ctrl: ctrl) }
        if step.hover {
            hoverTimer = Timer.scheduledTimer(withTimeInterval: Walkthrough.HoverRest.interval, repeats: true) { [weak self] _ in
                guard let self else { return }
                self.engine.hoverSample(at: self.screens.pointerLocation())
            }
        }
        if demoClickSteps {
            DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                guard let self, let s = self.engine.lesson?.armed, s.armedAt == step.armedAt else { return }
                trace("Test: taking the step \"\(s.label)\".")
                self.engine.stepClicked(at: s.center)
            }
        }
    }

    func stopWatching() {
        // After the engine has cleared the armed step (it calls this first).
        DispatchQueue.main.async { [weak self] in self?.refreshEscape() }
        input.onClick = nil
        input.onKey = nil
        hoverTimer?.invalidate()
        hoverTimer = nil
    }

    func watchForActing(_ acted: @escaping () -> Void) {
        input.onActing = acted
    }

    func stopActWatch() { input.onActing = nil }

    /// A Ctrl shortcut or Enter in the lesson's app may take the step without a click: a
    /// wake-up for the watch, which looks again if the screen changed (`engine.woke`).
    private func keyDuringStep(_ vk: Int32, ctrl: Bool) {
        guard let home = engine.lessonApp, ui.frontmostPID() == home, ctrl || vk == VK_RETURN else { return }
        engine.woke(.key)
    }

    /// Visible top-level windows, topmost first, in physical pixels: for the window over a step (`Tutor.Watch`).
    static func onScreenWindows() -> [Tutor.ScreenWindow] {
        var list: [Tutor.ScreenWindow] = []
        withUnsafeMutablePointer(to: &list) { box in
            _ = EnumWindows({ hwnd, data in
                let box = UnsafeMutablePointer<[Tutor.ScreenWindow]>(bitPattern: UInt(data))!
                guard let hwnd, IsWindowVisible(hwnd), !IsIconic(hwnd) else { return true }
                // Click-through layers (other apps' overlays) are never a dialog over anything.
                guard GetWindowLongW(hwnd, GWL_EXSTYLE) & LONG(WS_EX_TRANSPARENT) == 0 else { return true }
                var r = RECT()
                GetWindowRect(hwnd, &r)
                guard r.right - r.left > 40, r.bottom - r.top > 40 else { return true }
                var cloaked: DWORD = 0
                _ = DwmGetWindowAttribute(hwnd, DWORD(DWMWA_CLOAKED.rawValue), &cloaked, DWORD(MemoryLayout<DWORD>.size))
                guard cloaked == 0 else { return true }
                var pid: DWORD = 0
                GetWindowThreadProcessId(hwnd, &pid)
                var title = [WCHAR](repeating: 0, count: 256)
                let n = GetWindowTextW(hwnd, &title, 256)
                let name = n > 0 ? String(decoding: title[0..<Int(n)], as: UTF16.self) : "a window"
                box.pointee.append(Tutor.ScreenWindow(id: UInt32(truncatingIfNeeded: UInt(bitPattern: Int(bitPattern: hwnd))), pid: Int32(pid), layer: 0,
                                                      bounds: CGRect(x: Double(r.left), y: Double(r.top), width: Double(r.right - r.left), height: Double(r.bottom - r.top)),
                                                      name: name))
                return true
            }, LPARAM(Int(bitPattern: box)))
        }
        return list
    }
}

/// Clicks, scrolls, keys and app switches, from low-level hooks and a WinEvent
/// hook. Nothing is swallowed except Escape while Navi is using it. The low-level
/// hooks live on the hook thread (HookThread) and hand what they see to the main
/// thread, where the callbacks run; the app-switch hook stays on the main thread.
final class InputWatch {
    var escapeOn: Bool { get { escape.get } set { escape.set(newValue) } }
    private let escape = Shared(false)
    var onEscape: (() -> Void)?
    /// Any press outside Navi's own windows, lesson or not.
    var onPress: (() -> Void)?
    /// A plain Esc press that wasn't taken (the user's app has it).
    var onEscSeen: (() -> Void)?
    /// The hook thread's own: whether Esc is down, so a held key's repeats aren't new presses.
    private var escDown = false
    /// A click, with how many in a row (2 for a double-click).
    var onClick: ((Int) -> Void)?
    var onActing: (() -> Void)?
    var onKey: ((Int32, Bool) -> Void)?
    /// A key typed (no Ctrl, Alt or Win held): only whether it was Return, never which key.
    var onTyped: ((Bool) -> Void)?
    /// Any key pressed, chords included (modifiers alone are not): that one was, never which.
    var onKeySeen: (() -> Void)?
    var onScroll: ((Double, Date) -> Void)?
    var onForeground: ((Int32, HWND) -> Void)?
    private var keyHook: HHOOK?, mouseHook: HHOOK?, foreground: HWINEVENTHOOK?
    // The hook thread's own: when the wheel last turned, and the last press, for counting clicks.
    private var lastWheel = Date.distantPast, gestureBegan = Date.distantPast
    private var lastDown: (time: DWORD, at: POINT, count: Int)?
    private static weak var current: InputWatch?

    func start() {
        Self.current = self
        keyHook = HookThread.shared.install(WH_KEYBOARD_LL) { code, wParam, lParam in
            if code == HC_ACTION, let info = UnsafePointer<KBDLLHOOKSTRUCT>(bitPattern: Int(lParam)), let w = InputWatch.current,
               Int32(info.pointee.vkCode) == VK_ESCAPE, wParam == WPARAM(WM_KEYUP) || wParam == WPARAM(WM_SYSKEYUP) {
                w.escDown = false
            }
            if code == HC_ACTION, let info = UnsafePointer<KBDLLHOOKSTRUCT>(bitPattern: Int(lParam)), let w = InputWatch.current,
               wParam == WPARAM(WM_KEYDOWN) || wParam == WPARAM(WM_SYSKEYDOWN) {
                let vk = Int32(info.pointee.vkCode)
                if vk == VK_ESCAPE && w.escape.get {
                    DispatchQueue.main.async { w.onEscape?() }
                    return 1
                }
                if vk == VK_ESCAPE {
                    let repeated = w.escDown
                    w.escDown = true
                    let plain = GetAsyncKeyState(VK_CONTROL) >= 0 && GetAsyncKeyState(VK_MENU) >= 0 && GetAsyncKeyState(VK_SHIFT) >= 0
                        && GetAsyncKeyState(VK_LWIN) >= 0 && GetAsyncKeyState(VK_RWIN) >= 0
                    if !repeated && plain { DispatchQueue.main.async { w.onEscSeen?() } }
                }
                if !KeyInput.modifiers.contains(vk) {
                    let ctrl = GetAsyncKeyState(VK_CONTROL) < 0
                    let chord = ctrl || GetAsyncKeyState(VK_MENU) < 0 || GetAsyncKeyState(VK_LWIN) < 0 || GetAsyncKeyState(VK_RWIN) < 0
                    let isReturn = vk == VK_RETURN
                    DispatchQueue.main.async {
                        w.onKey?(vk, ctrl)
                        w.onKeySeen?()
                        if !chord { w.onTyped?(isReturn) }
                    }
                }
            }
            return CallNextHookEx(nil, code, wParam, lParam)
        }
        mouseHook = HookThread.shared.install(WH_MOUSE_LL) { code, wParam, lParam in
            if code == HC_ACTION, let w = InputWatch.current {
                switch wParam {
                case WPARAM(WM_LBUTTONDOWN), WPARAM(WM_RBUTTONDOWN):
                    guard let info = UnsafePointer<MSLLHOOKSTRUCT>(bitPattern: Int(lParam)) else { break }
                    // Clicks on Navi's own buttons are Navi's, not the lesson's.
                    if let hit = WindowFromPoint(info.pointee.pt), w.isOwn(hit) { break }
                    let left = wParam == WPARAM(WM_LBUTTONDOWN)
                    let clicks = left ? w.count(info.pointee) : 1
                    DispatchQueue.main.async {
                        w.onPress?()
                        w.onClick?(clicks)
                        if left { w.onActing?() }
                    }
                case WPARAM(WM_MOUSEWHEEL), WPARAM(WM_MOUSEHWHEEL):
                    if let info = UnsafePointer<MSLLHOOKSTRUCT>(bitPattern: Int(lParam)) {
                        let delta = Double(Int16(truncatingIfNeeded: Int32(bitPattern: info.pointee.mouseData) >> 16))
                        let now = Date()
                        // A pause of half a second starts a new scroll gesture.
                        if now.timeIntervalSince(w.lastWheel) > 0.5 { w.gestureBegan = now }
                        w.lastWheel = now
                        let began = w.gestureBegan
                        // 120 per notch is 3 lines, about 30 points as the Mac counts a wheel.
                        DispatchQueue.main.async { w.onScroll?(abs(delta) / 4, began) }
                    }
                default: break
                }
            }
            return CallNextHookEx(nil, code, wParam, lParam)
        }
        if keyHook == nil || mouseHook == nil { trace("Input: couldn't install the hooks (error \(GetLastError()))") }
        foreground = SetWinEventHook(DWORD(EVENT_SYSTEM_FOREGROUND), DWORD(EVENT_SYSTEM_FOREGROUND), nil, { _, _, hwnd, _, _, _, _ in
            // Only real windows coming forward: not a hidden console host or a cloaked window.
            guard let hwnd, let w = InputWatch.current, IsWindowVisible(hwnd) else { return }
            var r = RECT()
            GetWindowRect(hwnd, &r)
            guard r.right - r.left > 1, r.bottom - r.top > 1 else { return }
            var cloaked: DWORD = 0
            _ = DwmGetWindowAttribute(hwnd, DWORD(DWMWA_CLOAKED.rawValue), &cloaked, DWORD(MemoryLayout<DWORD>.size))
            guard cloaked == 0 else { return }
            var pid: DWORD = 0
            GetWindowThreadProcessId(hwnd, &pid)
            w.onForeground?(Int32(pid), hwnd)
        }, 0, 0, DWORD(WINEVENT_OUTOFCONTEXT | WINEVENT_SKIPOWNPROCESS))
    }

    func stop() {
        HookThread.shared.remove(keyHook)
        HookThread.shared.remove(mouseHook)
        if let foreground { UnhookWinEvent(foreground) }
        keyHook = nil; mouseHook = nil; foreground = nil
    }

    /// Clicks in a row, as Windows counts a double-click: within the double-click time and box.
    func count(_ m: MSLLHOOKSTRUCT) -> Int {
        var n = 1
        if let last = lastDown, m.time &- last.time <= GetDoubleClickTime(),
           abs(m.pt.x - last.at.x) <= GetSystemMetrics(SM_CXDOUBLECLK) / 2,
           abs(m.pt.y - last.at.y) <= GetSystemMetrics(SM_CYDOUBLECLK) / 2 { n = last.count + 1 }
        lastDown = (m.time, m.pt, n)
        return n
    }

    func isOwn(_ hwnd: HWND) -> Bool {
        var pid: DWORD = 0
        GetWindowThreadProcessId(hwnd, &pid)
        return pid == GetCurrentProcessId()
    }
}

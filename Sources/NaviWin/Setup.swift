import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Setup, taught the way Navi teaches anything (the Mac's SetupGuide, in style): a small
/// caption-style pane, one sentence at a time with the thing to do lit in step green, and
/// an ink tick as each step lands. Windows asks no permissions for Navi, so the steps are
/// picking the typing key (not every keyboard has a right Ctrl, so the choices come first),
/// seeing the screen (a check), connecting Claude, and trying the key that was picked. It
/// notices each by itself and moves on. Reopened from Settings (Connection details, or Fix…).
final class SetupScreen {
    enum Step: Int, CaseIterable {
        case pick, screen, claude, key
        var title: String {
            switch self {
            case .pick: return "Your typing key"
            case .screen: return "Seeing your screen"
            case .claude: return "Claude"
            case .key: return "Trying it"
            }
        }
        /// The step's sentence: (before the lit words, lit, after). `mode` is the typing key chosen.
        func ask(mode: TapTrigger.Mode) -> (String, String, String) {
            switch self {
            case .pick: return ("First, pick the ", "key you'll tap", " to ask me, from any app.")
            case .screen: return ("Next, a check that I can ", "see your screen", ". Windows asks no permission for it.")
            case .claude: return ("Let's connect ", "Claude", ": your Claude Code sign-in, or an API key.")
            case .key: return ("Now ", Self.lowered(TapTrigger.title(mode)), ": that's how you ask me, from any app.")
            }
        }
        /// A quieter line under the sentence. The Claude step says plainly what Navi is: a front
        /// end for the person's own Claude, with nothing of its own in between (the Store's consent, too).
        var note: String? {
            switch self {
            case .pick: return "Not every keyboard has a right Ctrl. You can change this in Settings whenever you like."
            case .claude: return "I'm a front end for your own Claude: what you ask, and a picture of your screen, go straight from this PC to Claude under your account. I have no servers of my own."
            default: return nil
            }
        }
        func done(mode: TapTrigger.Mode) -> String {
            switch self {
            case .pick:
                let name = TapTrigger.keyName(mode)
                return mode == .off ? "No typing key: you'll ask from my menu by the clock." : name.prefix(1).uppercased() + name.dropFirst() + " it is."
            case .screen: return "I can see your screen."
            case .claude: return "Claude is connected."
            case .key: return "That's the one."
            }
        }
        /// The primary button of the first step, naming what it will keep.
        static func keep(_ mode: TapTrigger.Mode) -> String {
            mode == .off ? "Carry on without a key" : "Use " + TapTrigger.keyName(mode)
        }
        static func lowered(_ s: String) -> String { s.prefix(1).lowercased() + s.dropFirst() }
    }

    private weak var app: NaviApp?
    private var window: InkWindow?
    private var timer: Timer?
    private var actions: [Int: () -> Void] = [:]
    /// The first step's choices, top and bottom in the pane (a click on one picks it).
    private var rows: [(mode: TapTrigger.Mode, top: Double, bottom: Double)] = []
    /// Back at the first step from "Change key…", until a key is kept again.
    private var choosing = false
    private static let width = 340.0
    static let stepGreen = Colour(rgb: [51 / 255, 184 / 255, 158 / 255])

    init(app: NaviApp) { self.app = app }

    /// Whether the typing key has been found (tapped once since setup began).
    private var tapped: Bool {
        get { UserDefaults.standard.bool(forKey: "setupTapped") }
        set { UserDefaults.standard.set(newValue, forKey: "setupTapped") }
    }

    /// Whether the first step's key was kept (its button pressed). Someone who had already
    /// found their key before this step existed has, in effect.
    private var picked: Bool {
        get { UserDefaults.standard.bool(forKey: "setupKeyPicked") }
        set { UserDefaults.standard.set(newValue, forKey: "setupKeyPicked") }
    }

    /// `atKey` opens it at the first step, the key's choices, whatever has been done before.
    func show(atKey: Bool = false) {
        if atKey { choosing = true }
        if let window, window.isOpen { layOut(); window.show(); return }
        let w = InkWindow(title: "Set up Navi", size: CGSize(width: Self.width, height: 330), resizable: false)
        w.onButton = { [weak self] id in
            self?.actions[id]?()
            DispatchQueue.main.async { self?.layOut() }
        }
        // A click on one of the first step's choices picks it; the key is live straight away.
        w.onRow = { [weak self] _, y in
            guard let self, self.current == .pick, let row = self.rows.first(where: { y >= $0.top && y < $0.bottom }) else { return }
            self.pick(row.mode)
        }
        w.onEnter = { [weak self] in
            guard let self else { return }
            if self.current == .pick { self.keep(); self.layOut() } else { self.finishIfDone() }
        }
        w.onClose = { [weak self] in
            Settings.shared.onboarded = true
            self?.timer?.invalidate()
            self?.app?.onTypingKey = nil
            self?.choosing = false
        }
        window = w
        // It notices by itself: Claude signing in, the key being tapped.
        app?.onTypingKey = { [weak self] in
            guard let self, self.current == .key else { return }
            self.tapped = true
            self.layOut()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { [weak self] _ in
            guard let self, self.current == .claude else { return }
            self.app?.probeClaude { [weak self] in self?.layOut() }
        }
        layOut()
        w.show()
        app?.probeClaude { [weak self] in self?.layOut() }
    }

    func refresh() { if window?.isOpen == true { layOut() } }

    func isDone(_ step: Step) -> Bool {
        guard let app else { return false }
        switch step {
        case .pick: return !choosing && (picked || tapped)
        case .screen: return nw_capture_supported() == 1
        case .claude: return app.connectionLine().ok
        case .key: return tapped || app.hotkey.mode == .off
        }
    }

    /// The first step not done yet; nil once all are.
    var current: Step? { Step.allCases.first { !isDone($0) } }

    /// One of the first step's choices, clicked: it's the typing key from now, and a
    /// different key hasn't been tried yet.
    func pick(_ mode: TapTrigger.Mode) {
        guard let app else { return }
        if mode != app.hotkey.mode { tapped = false }
        app.setTypeTrigger(mode)   // refreshes this pane
    }

    /// The first step's button: the key showing is the one to keep.
    func keep() {
        guard let app else { return }
        app.setTypeTrigger(app.hotkey.mode)
        picked = true
        choosing = false
    }

    private func finishIfDone() {
        guard current == nil else { return }
        Settings.shared.onboarded = true
        window?.close()
    }

    private func layOut() {
        guard let window, let app else { return }
        actions = [:]
        rows = []
        let step = current
        let all = Step.allCases
        let mode = app.hotkey.mode
        // All set: open at login comes on, once (only for the installed app).
        if step == nil { LoginItem.setupFinished() }
        var c = Column(left: 18, width: Self.width - 36, top: 16)
        // The owl leads the kicker, as it leads a status in the caption.
        c.elements.append(.owl(x: 18, y: 14, pixel: 1.4, rows: 11))
        let kicker = step.map { "SETUP · \($0.rawValue + 1) OF \(all.count)" } ?? "SETUP · DONE"
        c.elements.append(.text(kicker, x: 18 + 26, y: 18, size: 10.5, weight: 600, colour: Ink.warmWhite, alpha: 0.38, wrap: 0))
        c.y = 16 + 26
        // The last step's done line, faint, then the current sentence with its lit words.
        let previous = step.map { s in all.last { $0.rawValue < s.rawValue } } ?? all.last
        if let previous { c.text(previous.done(mode: mode), size: 13, alpha: 0.45, after: 3) }
        if let step {
            let (before, lit, after) = step.ask(mode: mode)
            // On the Claude step: how the sign-in is going (or why it failed), else a sign-in Claude
            // refused, which isn't connected, said over the Sign in again button.
            let note = step != .claude ? step.note
                : app.connect?.note ?? (app.ownSignInRefused ? "Claude didn't accept Navi's sign-in, so it isn't connected. Sign in again." : step.note)
            c.rich([(before, Ink.warmWhite, 500), (lit, Self.stepGreen, 600), (after, Ink.warmWhite, 500)], size: 15.5, lineHeight: 21,
                   after: note == nil ? 12 : 6)
            if let note { c.text(note, size: 12, alpha: 0.55, after: 12) }
        } else {
            // With no typing key, the way in is the menu by the clock.
            let how = mode == .off ? "Choose Ask Navi… from my menu by the clock" : TapTrigger.title(mode)
            c.rich([("You're set. ", Ink.warmWhite, 500), (how, Self.stepGreen, 600),
                    (", ask where something is, and press Enter. Drop slides or notes on the ask bar and I'll use them too.", Ink.warmWhite, 500)],
                   size: 15.5, lineHeight: 21, after: 12)
        }
        // The first step's choices: the keys to pick from, the one in use marked. A click picks.
        if step == .pick {
            for m in TapTrigger.choices {
                let top = c.y, on = m == mode
                let hint = TapTrigger.hint(m)
                let hintHeight = hint.map { Double(Ink.measure($0, size: 11.5, weight: 400, wrap: c.width - 30).height) } ?? 0
                let height = 8 + 17 + (hint == nil ? 0 : 2 + hintHeight) + 8
                if on {
                    c.elements.append(.box(CGRect(x: c.left - 6, y: top, width: c.width + 12, height: height), radius: 9,
                                           fill: Ink.white, fillAlpha: 0.07, stroke: Self.stepGreen, strokeAlpha: 0.5, width: 1))
                }
                let ring = (0...24).map { i -> CGPoint in
                    let a = Double(i) / 24 * 2 * .pi
                    return CGPoint(x: 26 + 5.5 * cos(a), y: top + 17 + 5.5 * sin(a))
                }
                c.elements.append(.stroke(ring, width: 1.5, colour: on ? Self.stepGreen : Ink.white, alpha: on ? 1 : 0.3))
                if on { c.elements.append(.dot(x: 26, y: top + 17, radius: 2.8, colour: Self.stepGreen)) }
                c.elements.append(.text(TapTrigger.title(m), x: 42, y: top + 8, size: 13, weight: on ? 600 : 400, colour: Ink.warmWhite,
                                        alpha: on ? 1 : 0.85, wrap: 0))
                if let hint {
                    c.elements.append(.text(hint, x: 42, y: top + 8 + 17 + 2, size: 11.5, weight: 400, colour: Ink.warmWhite, alpha: 0.5, wrap: c.width - 30))
                }
                rows.append((m, top, top + height))
                c.y = top + height + 2
            }
            c.space(10)
        }
        // Connect Claude's progress or what went wrong, under the sentence.
        if step == .claude, let note = app.connect?.note {
            c.text(note, size: 12.5, colour: app.connect?.failed == true ? Colour(hex: "#F0AC5F") : Ink.warmWhite, alpha: 0.85, after: 12)
        }
        c.elements.append(.fill(CGRect(x: c.left, y: c.y, width: c.width, height: 1), radius: 0, colour: Ink.white, alpha: 0.07))
        c.space(12)
        // The steps: an ink tick for each done, a ring for the rest (green for the current one).
        for s in all {
            let top = c.y, done = isDone(s)
            if done {
                c.elements.append(.stroke([CGPoint(x: 21, y: top + 9), CGPoint(x: 25, y: top + 13), CGPoint(x: 32, y: top + 4)],
                                          width: 2, colour: Self.stepGreen, alpha: 1))
            } else {
                let ring = (0...24).map { i -> CGPoint in
                    let a = Double(i) / 24 * 2 * .pi
                    return CGPoint(x: 26 + 5.5 * cos(a), y: top + 9 + 5.5 * sin(a))
                }
                c.elements.append(.stroke(ring, width: 1.5, colour: s == step ? Self.stepGreen : Ink.white, alpha: s == step ? 1 : 0.3))
            }
            c.elements.append(.text(s.title, x: 42, y: top, size: 13, weight: s == step ? 600 : 400, colour: Ink.warmWhite,
                                    alpha: done || s == step ? 0.9 : 0.5, wrap: 0))
            c.y = top + 24
        }
        c.space(8)
        // The buttons: Later, and the step's own action (or Done).
        var buttons: [(String, Bool, () -> Void)] = [("Later", false, { [weak self] in self?.window?.close() })]
        switch step {
        case .pick: buttons.append((Step.keep(mode), true, { [weak self] in self?.keep() }))
        case .screen: buttons = [("Later", false, { [weak self] in self?.window?.close() })]
        case .claude:
            if app.needsConnect || app.connect != nil {
                // One button: install if need be, then sign in. Only once that has failed, another way.
                buttons += app.signInButtons().map { ($0.title, $0.primary, $0.run) }
            } else if app.claude == nil && ClaudeAccess.apiKey == nil {
                buttons.append(("Use copied key", true, { app.setBackend(.api) }))
            } else {
                buttons.append(("Use Claude Code", true, { app.setBackend(.cli) }))
            }
        // No such key on this keyboard: back to the choices, here rather than off in Settings.
        case .key: buttons.append(("Change key…", false, { [weak self] in self?.choosing = true }))
        case nil: buttons = [("Done", true, { [weak self] in self?.finishIfDone() })]
        }
        var x = c.left + c.width
        for (i, b) in buttons.enumerated().reversed() {
            let w = Double(Ink.buttonSize(b.0).width)
            x -= w
            actions[i + 1] = b.2
            c.elements.append(.button(id: i + 1, CGRect(x: x, y: c.y, width: w, height: 30), title: b.0, primary: b.1, enabled: true))
            x -= 8
        }
        c.y += 30 + 16
        let height = c.y
        window.change { page in
            page.regions = [InkPage.Region(rect: CGRect(x: 0, y: 0, width: Self.width, height: height), contentHeight: height, elements: c.elements)]
        }
        // The pane is as tall as its words, as the caption is.
        if abs(Double(window.page.size.height) - height) > 0.5 { window.resize(to: CGSize(width: Self.width, height: height)) }
    }
}

/// Tray → History…: conversations on the left, the chosen one's turns on the
/// right (what was asked, the answer as text, timing and tokens). Text only,
/// kept for 7 days, the Windows twin of the Mac's HistoryWindow.
final class HistoryScreen {
    private var window: InkWindow?
    private var threads: [History.Thread] = []
    private var kept: [Bookmark] = []
    /// What's open on the right: a conversation, or a kept lesson ("kept:<id>").
    private var selected: String?
    /// Each list row's top and bottom in the list's own coordinates.
    private var rows: [(id: String, top: Double, bottom: Double)] = []
    private enum Button: Int { case explorer = 1, clear }
    /// The detail's buttons, by id (from 100).
    private var actions: [Int: () -> Void] = [:]
    /// Where the kept lesson's Files box is, in window points (drops land there).
    private var dropBox: CGRect?
    private let history: History
    /// Carry on (History closes first) and attaching files to a kept lesson: the app's.
    var onResume: ((String) -> Void)?
    var onAttach: ((_ paths: [String], _ to: String) -> Void)?

    init(history: History = .shared) {
        self.history = history
        NotificationCenter.default.addObserver(forName: Bookmarks.changed, object: nil, queue: .main) { [weak self] _ in self?.refresh() }
    }

    func show() {
        if let window, window.isOpen { window.show(); load(); return }
        let w = InkWindow(title: "Navi History", size: CGSize(width: 1100, height: 720), resizable: true)
        w.minSize = CGSize(width: 820, height: 520)
        w.onButton = { [weak self] id in
            guard let self else { return }
            if let action = self.actions[id] { action() } else { self.pressed(id) }
        }
        w.onRow = { [weak self] region, y in
            guard let self, region == 0, let row = self.rows.first(where: { y >= $0.top && y < $0.bottom }) else { return }
            self.selected = row.id
            self.layOut(resetDetail: true)
        }
        w.onResize = { [weak self] in self?.layOut() }
        // Files dropped on a kept lesson's Files box (or anywhere on its page) go into it.
        w.onDrop = { [weak self] paths, _ in
            guard let self, let id = self.keptID else { return }
            self.onAttach?(paths, id)
        }
        window = w
        load()
        w.show()
    }

    /// Reloads if open (a lesson kept, files added).
    func refresh() { if window?.isOpen == true { load() } }

    private var keptID: String? { selected.flatMap { $0.hasPrefix("kept:") ? String($0.dropFirst(5)) : nil } }

    private func load() {
        threads = history.threads()
        kept = Bookmarks.shared.all
        let ids = kept.map { "kept:" + $0.id } + threads.map(\.id)
        if selected == nil || !ids.contains(selected!) { selected = ids.first }
        layOut(resetDetail: true)
    }

    private func pressed(_ id: Int) {
        switch Button(rawValue: id) {
        case .explorer:
            var command = Array("explorer.exe \"\(history.folder.withUnsafeFileSystemRepresentation { String(cString: $0!) })\"".utf16) + [0]
            var startup = STARTUPINFOW()
            startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
            var info = PROCESS_INFORMATION()
            if CreateProcessW(nil, &command, nil, nil, false, 0, nil, nil, &startup, &info) {
                CloseHandle(info.hProcess)
                CloseHandle(info.hThread)
            }
        case .clear:
            let answer = MessageBoxW(window?.hwnd, Array("Delete all saved conversations?".utf16) + [0], Array("Navi History".utf16) + [0],
                                     UINT(MB_OKCANCEL | MB_ICONWARNING | MB_DEFBUTTON2))
            if answer == IDOK {
                history.clear()
                threads = []
                selected = nil
                load()
            }
        case nil: break
        }
    }

    private static func short(_ d: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "d MMM, HH:mm"
        return f.string(from: d)
    }

    private func layOut(resetDetail: Bool = false) {
        guard let window else { return }
        let size = window.page.size
        let listWidth = 300.0, footer = 76.0
        let height = Double(size.height), width = Double(size.width)
        actions = [:]
        dropBox = nil

        // The list: kept lessons first, then the conversations.
        var list = Column(left: 16, width: listWidth - 32, top: 14)
        rows = []
        func highlight(_ id: String, from top: Double) {
            if id == selected { list.elements.insert(.fill(CGRect(x: 6, y: top, width: listWidth - 12, height: list.y - top), radius: 8, colour: Ink.white, alpha: 0.07), at: 0) }
            rows.append((id, top, list.y))
        }
        if !kept.isEmpty {
            list.text("KEPT LESSONS", size: 10.5, weight: 600, alpha: 0.38, after: 4)
            for b in kept {
                let top = list.y
                list.y += 8
                list.text(b.title, size: 13, weight: 500, wrap: listWidth - 32, after: 2)
                list.text("\(b.progress) · \(Tray.when(b.lastUsed))" + (b.files.isEmpty ? "" : " · \(b.files.count) file\(b.files.count == 1 ? "" : "s")"),
                          size: 11, alpha: 0.62)
                list.y += 8
                highlight("kept:" + b.id, from: top)
            }
            list.space(10)
            list.text("CONVERSATIONS", size: 10.5, weight: 600, alpha: 0.38, after: 4)
        }
        for t in threads {
            let top = list.y
            list.y += 8
            list.text(t.title, size: 13, weight: 500, wrap: listWidth - 32, after: 2)
            list.text("\(Self.short(t.updated)) · \(t.turns) turn\(t.turns == 1 ? "" : "s") · \(t.tokens / 1000)k tokens", size: 11, alpha: 0.62, after: 2)
            if !t.preview.isEmpty { list.text(String(t.preview.prefix(48)) + (t.preview.count > 48 ? "…" : ""), size: 11, alpha: 0.45) }
            list.y += 8
            highlight(t.id, from: top)
        }
        if threads.isEmpty && kept.isEmpty { list.text(TapTrigger.nothingYet(TapTrigger.saved), size: 12, alpha: 0.62) }

        // The footer under the list.
        var foot = Column(left: 16, width: listWidth - 32, top: 10)
        foot.text(History.keepsScreenshots ? "Dev build: screenshots are kept for 7 days." : "Text only, kept for 7 days.", size: 11, alpha: 0.62, after: 10)
        let a = Ink.buttonSize("Show in Explorer"), b = Ink.buttonSize("Clear History…")
        foot.elements.append(.button(id: Button.explorer.rawValue, CGRect(x: 16, y: foot.y, width: a.width, height: 30), title: "Show in Explorer", primary: false, enabled: true))
        foot.elements.append(.button(id: Button.clear.rawValue, CGRect(x: 16 + Double(a.width) + 8, y: foot.y, width: b.width, height: 30),
                                     title: "Clear History…", primary: false, enabled: !threads.isEmpty))
        foot.elements.insert(.fill(CGRect(x: 0, y: 0, width: listWidth, height: 1), radius: 0, colour: Ink.white, alpha: 0.08), at: 0)

        // The chosen conversation, or kept lesson.
        let detailWidth = width - listWidth - 72
        var detail = Column(left: 36, width: detailWidth, top: 28)
        if let id = keptID, let k = kept.first(where: { $0.id == id }) {
            keptDetail(k, into: &detail, listWidth: listWidth, height: height)
        } else if let id = selected, let t = history.transcript(id) {
            for turn in t.turns {
                var header = Self.short(turn.at) + " · \(turn.kind) · \(turn.action)"
                if let i = turn.tokensIn, let o = turn.tokensOut { header += " · \(i) in, \(o) out" }
                if let f = turn.firstText { header += String(format: " · first words %.1f s", f) }
                detail.text(header, size: 11, alpha: 0.5, after: 6)
                detail.text(turn.sent.last ?? "", size: 17, weight: 500, after: 10)
                let said = TagParser.parse(turn.reply).text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !said.isEmpty { detail.text(said, size: 13, alpha: 0.85, after: 4) }
                if let error = turn.error { detail.text(error, size: 12, colour: Colour(hex: "#FC6255"), after: 4) }
                detail.space(30)
            }
        } else {
            detail.text(threads.isEmpty ? "Nothing yet. Ask something with the typing key." : "Pick a conversation.", size: 13, alpha: 0.62)
        }

        window.change { page in
            let oldList = page.regions.first?.scroll ?? 0, oldDetail = page.regions.count > 2 ? page.regions[2].scroll : 0
            page.regions = [
                InkPage.Region(rect: CGRect(x: 0, y: footer, width: listWidth, height: height - footer), scroll: oldList, contentHeight: list.y + 14, elements: list.elements),
                InkPage.Region(rect: CGRect(x: 0, y: 0, width: listWidth, height: footer), contentHeight: footer, elements: foot.elements),
                InkPage.Region(rect: CGRect(x: listWidth, y: 0, width: width - listWidth, height: height), scroll: resetDetail ? 0 : oldDetail,
                               contentHeight: detail.y + 28,
                               elements: [.fill(CGRect(x: 0, y: 0, width: 1, height: max(height, detail.y + 28)), radius: 0, colour: Ink.white, alpha: 0.08)] + detail.elements),
            ]
        }
    }

    private func button(_ title: String, at x: Double, _ y: Double, primary: Bool = false, into c: inout Column, _ action: @escaping () -> Void) -> Double {
        let id = 100 + actions.count
        actions[id] = action
        let w = Double(Ink.buttonSize(title).width)
        c.elements.append(.button(id: id, CGRect(x: x, y: y, width: w, height: 30), title: title, primary: primary, enabled: true))
        return w
    }

    /// A kept lesson: the plan (done steps ticked, the current one marked), where it stopped,
    /// what they needed help with, its files, and Carry on / Delete.
    private func keptDetail(_ k: Bookmark, into d: inout Column, listWidth: Double, height: Double) {
        let green = SetupScreen.stepGreen
        d.text("KEPT LESSON", size: 10.5, weight: 600, alpha: 0.38, after: 6)
        d.text(k.title, size: 22, weight: 600, after: 4)
        var meta = "\(k.progress.prefix(1).uppercased() + k.progress.dropFirst()) · last used \(Tray.when(k.lastUsed))"
        if let app = k.app { meta += " · in \(app)" }
        d.text(meta, size: 12, alpha: 0.55, after: 4)
        d.text(k.goal, size: 13, alpha: 0.8, after: 22)

        if !k.outline.isEmpty {
            d.text("THE PLAN", size: 10.5, weight: 600, alpha: 0.38, after: 8)
            for (i, step) in k.outline.enumerated() {
                let top = d.y, done = i < k.done.count, current = i == k.done.count
                if done {
                    d.elements.append(.stroke([CGPoint(x: d.left + 1, y: top + 9), CGPoint(x: d.left + 5, y: top + 13), CGPoint(x: d.left + 12, y: top + 4)],
                                              width: 2, colour: green, alpha: 1))
                } else if current {
                    d.elements.append(.dot(x: d.left + 6, y: top + 9, radius: 4, colour: Tokens.shared.colours.lamp))
                } else {
                    let ring = (0...20).map { j -> CGPoint in
                        let a = Double(j) / 20 * 2 * .pi
                        return CGPoint(x: d.left + 6 + 4 * cos(a), y: top + 9 + 4 * sin(a))
                    }
                    d.elements.append(.stroke(ring, width: 1.2, colour: Ink.white, alpha: 0.3))
                }
                d.text(step, size: 13, weight: current ? 600 : 400, alpha: done ? 0.55 : current ? 1 : 0.75, indent: 22, after: 6)
            }
            d.space(14)
        }
        if let next = k.next {
            d.text("STOPPED AT", size: 10.5, weight: 600, alpha: 0.38, after: 6)
            d.text(next, size: 13, after: 18)
        }
        if !k.stuckOn.isEmpty {
            d.text("NEEDED HELP WITH", size: 10.5, weight: 600, alpha: 0.38, after: 6)
            for s in k.stuckOn { d.text("· " + s, size: 13, alpha: 0.85, after: 4) }
            d.space(14)
        }

        // Files: each shown in Explorer, each with a remove ×; a drop box; Add files… / Add folder….
        d.text("FILES", size: 10.5, weight: 600, alpha: 0.38, after: 8)
        let boxTop = d.y
        var inner = Column(left: d.left + 14, width: d.width - 28, top: boxTop + 12)
        if k.files.isEmpty {
            inner.text("Drop files here, or add them, and Claude reads them as you carry on.", size: 12, alpha: 0.55, after: 10)
        }
        for f in k.files {
            let top = inner.y
            let name = (f as NSString).lastPathComponent
            let w = button(name, at: inner.left, top, into: &inner) { _ = WinErrands.reveal(f) }
            _ = button("×", at: inner.left + w + 6, top, into: &inner) {
                guard var b = Bookmarks.shared.get(k.id) else { return }
                b.files.removeAll { $0 == f }
                Bookmarks.shared.keep(b)
            }
            inner.y = top + 36
        }
        let add = button("Add files…", at: inner.left, inner.y, into: &inner) { [weak self] in
            let paths = Files.pick(owner: self?.window?.hwnd)
            if !paths.isEmpty { self?.onAttach?(paths, k.id) }
        }
        _ = button("Add folder…", at: inner.left + add + 8, inner.y, into: &inner) { [weak self] in
            let paths = Files.pick(owner: self?.window?.hwnd, folders: true)
            if !paths.isEmpty { self?.onAttach?(paths, k.id) }
        }
        inner.y += 30 + 12
        let box = CGRect(x: d.left, y: boxTop, width: d.width, height: inner.y - boxTop)
        d.elements.append(.box(box, radius: 12, fill: Ink.white, fillAlpha: 0.03, stroke: Ink.white, strokeAlpha: 0.14, width: 1))
        d.elements += inner.elements
        d.y = inner.y + 26
        dropBox = box

        let carry = button("Carry on", at: d.left, d.y, primary: true, into: &d) { [weak self] in
            self?.window?.close()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { self?.onResume?(k.id) }
        }
        _ = button("Delete…", at: d.left + carry + 8, d.y, into: &d) { [weak self] in
            let answer = MessageBoxW(self?.window?.hwnd, Array("Delete the kept lesson \u{201C}\(k.title)\u{201D}? Its plan and notes go; your files stay where they are.".utf16) + [0],
                                     Array("Navi History".utf16) + [0], UINT(MB_OKCANCEL | MB_ICONWARNING | MB_DEFBUTTON2))
            if answer == IDOK { Bookmarks.shared.remove(k.id) }
        }
        d.y += 30
    }
}

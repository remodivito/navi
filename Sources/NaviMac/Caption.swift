import AppKit
import QuartzCore

/// Navi's words: a small pane of Liquid Glass (a dark visual-effect pane
/// before macOS 26) that travels beside the light,
/// lit on the corner nearest it and joined to it by a fine thread of its
/// colour. Each word lights up arriving in Navi's colour and cooling to white.
/// The words that name the thing on screen keep a little of that colour,
/// matching the mark. It rides with the companion, but it is never a balloon
/// with a tail: the words come from the light.
final class Caption {
    enum Style { case answer, status }

    /// Where Navi is and what colour its light is, or nil when it's hidden.
    var bloom: (() -> (point: NSPoint, tint: NSColor)?)?
    /// What's drawn on screen (global points), so the words don't cover it.
    var keepClear: (() -> [NSRect])?
    /// How much of a rect (global points) has something to read in it, 0 to 1: the words
    /// settle on empty space rather than over the code or page being worked on.
    var ink: ((NSRect) -> CGFloat)? = { InkMap.busy(in: $0) }
    /// The calm pane (2026-11-19): one width per answer, one place per answer unless it would
    /// cover something, size and place moving as one. Off, it's the pane as it was, for the
    /// film to measure against (`--caption-film`).
    static var calm = true
    /// Windows that are never seen (the film runs while the Mac is in use).
    static var unseen = false
    /// The widest this answer's words have been: the pane doesn't narrow between sentences.
    private var widthFloor: CGFloat = 0

    private let panel: AnswerPanel
    private let root = NSView()
    private var glass: NSView!                // casts the pane's shadow
    private var topSheen: CAGradientLayer!
    private let sheen = NSView()              // in (or over) the glass: light and words
    private let glow = CAGradientLayer()      // Navi's light falling on the glass
    private let words = CALayer()
    private let shimmer = CAGradientLayer()   // sweeps "Looking…" while it works
    private let thread = CAShapeLayer()

    private struct Word { let text: String; let key: String; let layer: CATextLayer; var lit: Bool; let named: Bool; var colour: NSColor? = nil }
    /// This sentence's words that name a declared thing, by index, in its colour.
    private var wordColours: [Int: NSColor] = [:]
    private var items: [Word] = []
    private(set) var style = Style.answer
    private var revealTimer: Timer?

    // Placement, in global AppKit points.
    private var origin = NSPoint.zero         // the glass's bottom-left, on a soft spring
    private var velocity = CGVector.zero
    private var size = CGSize.zero            // eased towards `target`
    private var targetSize = CGSize.zero
    private var anchor = NSPoint.zero         // where to sit when Navi is hidden
    private var corner = 0                    // which side of Navi it hangs on; see `target`
    private var placed = false
    /// Whether the caption is on screen (floating or in the notch).
    var isShowing: Bool { placed }
    /// The pane on screen now (global points), or nil when it's hidden.
    var paneFrame: NSRect? { placed && panel.isVisible ? NSRect(origin: origin, size: isDocked ? dockedSize : size) : nil }
    private var tick: Timer?
    private var still = 0
    private var lastNavi = NSPoint.zero
    private var doneAt: NSPoint?              // where the mouse was when the answer ended
    private var doneTime = Date.distantPast
    private let prior = CATextLayer()         // what was said before, faded above
    private var history: [String] = []        // this answer's earlier sentences
    private var carryWords = true             // false: the words showing don't go faded above the next ones
    private var hold: NSPoint?                // where it sits while there's text to read
    private var pinned: NSRect?               // a lesson step's ring: the words sit beside it (`pin`)
    private var pinSide: Int?                 // which side of the ring, chosen once per ring
    private var dockScreen: NSScreen?         // set once a long answer moves into the notch
    private var dockTimer: Timer?
    private var priorHeight: CGFloat = 0
    private let notchShape = CAShapeLayer()   // the docked panel, shaped like the notch it grows from
    private let pip = CALayer()               // Navi's light, beside the line being said (now the owl's place)
    /// Navi's face: in front for a status ("Looking…"), in the back seat beside an answer.
    private let owl = OwlView(pixel: 1.5, compact: true)
    private var sizeVelocity = CGVector.zero
    private var collapsing = false
    /// The second half of a docked collapse; something shown meanwhile cancels it.
    private var collapseWork: DispatchWorkItem?
    private var shownPrior = ""
    // The thread is a small soft rope (global points), so it trails, sways and settles.
    private var rope: [NSPoint] = []
    private var ropePrev: [NSPoint] = []
    private var ropeAttach: NSPoint?
    private var ropeEnergy: CGFloat = 0
    private let threadFade = CAGradientLayer()   // bright at the light, softer at the pane
    private var mouseWatch: [Any] = []
    private var shownGen = 0
    /// The × on a finished answer. It has a small window of its own over the pane's corner:
    /// the pane lets clicks through to their app, and this mustn't.
    private let closePanel: NSPanel
    let closeButton = CloseButton()

    // Sizes from the design tokens (Look.caption).
    static let maxWidth = CGFloat(Look.caption.maxWidth)
    static let pad = CGSize(width: Look.caption.padX, height: Look.caption.padY)
    static let radius = CGFloat(Look.caption.radius)
    static let gap = CGFloat(Look.caption.gap)              // between Navi and the glass
    static let font = Look.ui(CGFloat(Look.caption.fontSize), .medium)
    static let bold = Look.ui(CGFloat(Look.caption.fontSize), .semibold)
    static let lineHeight = CGFloat(Look.caption.lineHeight)
    static let dockWidth = CGFloat(Look.caption.dockWidth)
    static let priorFont = Look.ui(CGFloat(Look.caption.priorFontSize))

    init() {
        panel = AnswerPanel(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10), styleMask: [.borderless, .nonactivatingPanel],
                        backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.becomesKeyOnlyIfNeeded = true   // a chip click mustn't take the keys from their app
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.contentView = root
        root.wantsLayer = true
        root.alphaValue = 0
        if Self.unseen { panel.alphaValue = 0 }
        closePanel = NSPanel(contentRect: NSRect(origin: .zero, size: Self.closeSize), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: true)
        closePanel.isOpaque = false
        closePanel.backgroundColor = .clear
        closePanel.hasShadow = false
        closePanel.ignoresMouseEvents = false   // said outright: its clear corners take the click too
        closePanel.becomesKeyOnlyIfNeeded = true
        closePanel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)   // over the pane
        closePanel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        closePanel.contentView = closeButton
        // A fresh look at the screen: if what they've typed since now lies under the words, move.
        NotificationCenter.default.addObserver(forName: InkMap.changed, object: nil, queue: .main) { [weak self] _ in self?.nudge() }
        closeButton.onClick = { [weak self] in
            guard let self, self.canClose else { return }
            self.onClose?()
        }

        sheen.wantsLayer = true
        let s = sheen.layer!
        // Navi's own ink pane, the same on every platform (no system glass).
        glass = NSView()
        glass.wantsLayer = true
        Look.Pane.shadow(glass.layer!)
        root.addSubview(glass)
        topSheen = Look.Pane.style(s, radius: Self.radius)
        glow.type = .radial
        glow.startPoint = CGPoint(x: 0.5, y: 0.5)
        glow.endPoint = CGPoint(x: 1, y: 1)
        glow.locations = [0, 0.45, 1]
        s.addSublayer(glow)
        notchShape.fillColor = NSColor.black.cgColor
        notchShape.opacity = 0
        s.insertSublayer(notchShape, at: 0)
        pip.bounds = CGRect(x: 0, y: 0, width: 7, height: 7)
        pip.cornerRadius = 3.5
        pip.shadowOffset = .zero
        pip.shadowRadius = 5
        pip.shadowOpacity = 0.9
        pip.opacity = 0
        prior.isWrapped = true
        prior.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
        s.addSublayer(prior)
        s.addSublayer(words)
        s.addSublayer(pip)
        pip.isHidden = true
        sheen.addSubview(owl)
        root.addSubview(sheen)

        shimmer.startPoint = CGPoint(x: 0, y: 0.5)
        shimmer.endPoint = CGPoint(x: 1, y: 0.5)
        shimmer.colors = [NSColor(white: 1, alpha: 0.4).cgColor, NSColor.white.cgColor, NSColor(white: 1, alpha: 0.4).cgColor]

        thread.lineWidth = 0
        thread.shadowOffset = .zero
        thread.shadowRadius = 3
        thread.shadowOpacity = 0.8
        threadFade.colors = [NSColor.black.cgColor, NSColor.black.withAlphaComponent(0.35).cgColor]
        thread.mask = threadFade
        root.layer?.addSublayer(thread)
        answerRow.isHidden = true
        root.addSubview(answerRow)
        answerRow.onSubmit = { [weak self] text in self?.onAnswer?(text) }
        answerRow.onHelp = { [weak self] help in self?.onHelp?(help) }
        answerRow.onCancel = { [weak self] in self?.onAnswerCancel?() }
        answerRow.onStop = { [weak self] in self?.onStop?() }
        answerRow.onChoice = { [weak self] c in self?.onChoice?(c) }
        offerRow.isHidden = true
        root.addSubview(offerRow)
        linkButton.isHidden = true
        linkButton.target = self
        linkButton.action = #selector(followLink)
        root.addSubview(linkButton)
        applySharing()
    }

    // MARK: Answering a practice question

    /// A practice question's answer line, under the question: type, ↩, or ask for help.
    private let answerRow = AnswerRow()
    /// Whether the answer line is open (the caption stays up while it is).
    private(set) var answering = false
    /// The line is resting under the words: how to reply, not taking the keys.
    private var resting = false
    /// The line's height under the words, open or resting.
    private var rowHeight: CGFloat { answering ? AnswerRow.height : resting ? answerRow.preferredHeight : 0 }
    /// A file offered for download is showing under the words (its buttons take clicks).
    private(set) var offering = false
    let offerRow = OfferRow()
    /// Anything under the words that takes clicks keeps the caption up and solid.
    private var holding: Bool { answering || offering || waiting }
    var onAnswer: ((String) -> Void)?
    var onHelp: ((AnswerRow.Help) -> Void)?
    var onAnswerCancel: (() -> Void)?
    /// Stop, on the reply line: everything stops, as Esc used to.
    var onStop: (() -> Void)?

    // MARK: Closing a finished answer

    /// × on a finished answer: it and its marks go now instead of on the timer. The
    /// conversation stays; Stop and Esc are what end a lesson.
    var onClose: (() -> Void)?
    /// The answer showing has finished (and isn't a lesson step held until it's taken).
    private var finished = false
    /// Whether the × shows. A lesson step, the chips, an answer line and a download offer
    /// have their own ways out; words still arriving have Esc.
    var canClose: Bool {
        Self.closes(showing: placed && !collapsing && style == .answer && !items.isEmpty, finished: finished, holding: holding)
    }
    static func closes(showing: Bool, finished: Bool, holding: Bool) -> Bool { showing && finished && !holding }
    /// Whether the × is up now.
    var closeShowing: Bool { closePanel.isVisible }
    var closeFrame: NSRect { closePanel.frame }
    static let closeSize = NSSize(width: 22, height: 22)

    /// Where the × sits on the pane (`card`, in screen points): in the top right corner's
    /// padding, or docked, at the end of the first line under the menu bar.
    static func closeFrame(card: NSRect, docked: Bool, topInset: CGFloat) -> NSRect {
        let c = NSPoint(x: card.maxX - (docked ? 14 : 12), y: card.maxY - (docked ? topInset + 9 : 12))
        return NSRect(x: c.x - closeSize.width / 2, y: c.y - closeSize.height / 2, width: closeSize.width, height: closeSize.height)
    }

    #if DEBUG
    /// Draws the pane as it stands into `ctx` (the screen `screen`, bottom-left origin, in
    /// points), words fully lit: for the film (`CaptionFilm`), whose windows are never seen.
    func filmDraw(in ctx: CGContext, screen: NSRect) {
        guard placed else { return }
        for w in items { w.layer.removeAllAnimations(); w.layer.opacity = 1 }
        let card = NSRect(origin: origin, size: isDocked ? dockedSize : size).offsetBy(dx: -screen.minX, dy: -screen.minY)
        let r = min(Self.radius, card.width / 2, card.height / 2)
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: card, cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.setFillColor(Look.Pane.fill.cgColor)
        ctx.fillPath()
        ctx.addPath(CGPath(roundedRect: card, cornerWidth: r, cornerHeight: r, transform: nil))
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.25).cgColor)
        ctx.strokePath()
        ctx.clip(to: card)
        for layer in [prior, words] where !layer.isHidden {
            ctx.saveGState()
            ctx.translateBy(x: card.minX + layer.frame.minX, y: card.minY + layer.frame.minY)
            layer.render(in: ctx)
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }
    #endif

    /// Puts the × on the pane's corner, or takes it away.
    private func syncClose() {
        guard canClose else {
            if closePanel.isVisible { closePanel.orderOut(nil) }
            return
        }
        let card = Self.pixelSnapped(NSRect(origin: origin, size: isDocked ? dockedSize : size), scale: panel.backingScaleFactor)
        let f = Self.closeFrame(card: card, docked: isDocked, topInset: topInset)
        if closePanel.frame != f { closePanel.setFrame(f, display: false) }
        guard !closePanel.isVisible, !Self.unseen else { return }
        closeButton.backed = fadedTo < 0.99
        closePanel.alphaValue = 0
        closePanel.orderFrontRegardless()
        Fade.window(closePanel, to: 1, over: Buddy.reduceMotion ? 0 : Look.Motion.base, name: "The answer's ×")
    }

    /// Opens the answer line under the question showing now and takes the keys,
    /// without bringing Navi's app forward.
    func takeAnswer() { openLine(.practice) }

    /// The same line for a reply at any point (the Navi key): Stop in place of Hint and Show me.
    @discardableResult
    func takeReply() -> Bool { openLine(.reply) }

    /// Under the words, how to reply, without taking the keys.
    func restLine() {
        guard placed, style == .answer || waiting, !items.isEmpty, !answering, !offering else { return }
        resting = true
        answerRow.mode = .rest(Self.replyHint)
        answerRow.isHidden = false
        layout()
    }

    /// "Tap right ⌥ to reply", for the key they've set.
    private static var replyHint: String {
        let mode = TapTrigger.Mode(rawValue: Settings.shared.typeTrigger) ?? .rightOption
        return "\(mode == .off ? Settings.shared.hotkeyLabel : mode.title) to reply"
    }

    // MARK: A lesson waiting on them

    /// A lesson waiting on them: chips under the words (and the reply hint above them).
    private(set) var waiting = false
    /// Waiting because they left the lesson's app: it sits in the notch, and goes with the chips.
    private var waitAway = false
    var onChoice: ((Shell.PauseChoice) -> Void)?

    /// The lesson waits with I did it · Show me again · I'm stuck · Stop under the words.
    /// Beside the work, the words already up stay; `away`, the sentence moves to the top of `screen`.
    func wait(kicker: String, text: String, away: Bool, on screen: NSScreen) {
        waiting = true
        waitAway = away
        if away {
            pin(to: nil)
            hold = NSPoint(x: screen.frame.midX, y: screen.frame.maxY - 120)
            show(text, style: .answer, at: hold!)
        } else if !placed || items.isEmpty {
            show(text, style: .answer, at: hold ?? bloomPoint)
        }
        setKicker(kicker)
        answerRow.choices = Shell.PauseChoice.allCases
        if !answering {
            resting = true
            answerRow.mode = .rest(Self.replyHint)
            answerRow.isHidden = false
        }
        stopWatching()
        dockTimer?.invalidate()
        panel.ignoresMouseEvents = false
        layout()
        if away { dock() }
    }

    /// The lesson carries on (or ends): the chips go. Waiting at the top, the words go too.
    func endWait() {
        guard waiting else { return }
        waiting = false
        answerRow.choices = []
        if waitAway {
            waitAway = false
            hide()
            return
        }
        if resting, !answering {
            resting = false
            answerRow.isHidden = true
        }
        if !holding && !linking { panel.ignoresMouseEvents = true }
        if placed { layout() }
    }

    @discardableResult
    private func openLine(_ mode: AnswerRow.Mode) -> Bool {
        guard placed, style == .answer, !items.isEmpty else { return false }
        // Open already (the Navi key tapped again mid-sentence): the words typed stay (2026-11-19).
        let wasOpen = answering
        resting = false
        if answerRow.mode != mode { answerRow.mode = mode }
        answering = true
        stopWatching()
        dockTimer?.invalidate()
        if !wasOpen { answerRow.reset() }
        answerRow.isHidden = false
        panel.ignoresMouseEvents = false
        layout()
        panel.makeKey()
        if !(wasOpen && answerRow.field.currentEditor() != nil) {
            panel.makeFirstResponder(answerRow.field)
            // Taking the keys selects what's there, and the next key would replace it.
            answerRow.field.currentEditor()?.selectedRange = NSRange(location: (answerRow.field.stringValue as NSString).length, length: 0)
        }
        return true
    }

    /// What's typed on the line under the words (set by the checks, which have no keys to type with).
    var lineText: String {
        get { answerRow.field.stringValue }
        set { answerRow.field.stringValue = newValue }
    }
    /// Something is typed on the open line under the words.
    var lineTyped: Bool { answering && !lineText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// The open line under the words has the keys.
    var lineHasKeys: Bool { answering && panel.isKeyWindow }

    /// Shows a file offered for download under the sentence offering it. The caption
    /// stays up (and solid under the pointer) until it's answered or put away.
    /// Returns false if there's no caption up to hold it.
    @discardableResult
    func offer(file: String, size: Int64?, from host: String) -> Bool {
        guard placed else { return false }
        offering = true
        stopWatching()
        dockTimer?.invalidate()
        offerRow.show(file: file, size: size, from: host)
        offerRow.isHidden = false
        panel.ignoresMouseEvents = false
        layout()
        return true
    }

    // MARK: A link under the words

    /// "Don't keep this", "Start fresh instead": small, under the words, for a few seconds.
    private let linkButton = LinkButton()
    private var linkAction: (() -> Void)?
    private var linkTimer: Timer?
    private var linking: Bool { linkAction != nil }
    static let linkHeight: CGFloat = 24

    func link(_ title: String, action: @escaping () -> Void) {
        guard placed else { return }
        linkAction = action
        linkButton.set(title)
        linkButton.isHidden = false
        panel.ignoresMouseEvents = false
        linkTimer?.invalidate()
        linkTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in self?.endLink() }
        layout()
    }

    func endLink() {
        guard linking else { return }
        linkAction = nil
        linkTimer?.invalidate()
        linkButton.isHidden = true
        if !holding { panel.ignoresMouseEvents = true }
        if placed { layout() }
    }

    @objc private func followLink() {
        let action = linkAction
        endLink()
        action?()
    }

    /// Puts the offer away (answered, done, or the caption going away).
    func endOffer() {
        guard offering else { return }
        offering = false
        offerRow.isHidden = true
        if !holding && !linking { panel.ignoresMouseEvents = true }
        if placed { layout() }
    }

    /// Closes the answer line (sent, cancelled, or the caption going away).
    func endAnswer() {
        if resting, !answering {
            if waiting { return }   // the chips stay until the lesson carries on
            resting = false
            answerRow.isHidden = true
            if placed { layout() }
            return
        }
        guard answering else { return }
        answering = false
        answerRow.isHidden = true
        if !holding && !linking { panel.ignoresMouseEvents = true }
        panel.resignKey()
        if placed { layout() }
    }

    func applySharing() {
        panel.sharingType = Settings.shared.showInRecordings ? .readOnly : .none
        closePanel.sharingType = panel.sharingType
    }

    // MARK: Showing

    /// Shows text at once (a status) or, for a
    /// typed answer, lights it word by word at reading pace. Words already
    /// shown that still match are kept, so streamed text only adds.
    func show(_ text: String, style: Style, at anchor: NSPoint) {
        practice = false
        status = nil
        wordColours = [:]
        set(Self.split(text), style: style, keys: [], anchor: anchor)
        if style == .answer { startReading() } else { light(upTo: items.count - 1) }
    }

    /// A typed answer's sentence: lit word by word at `wordsPerSecond`, the
    /// pace the reply is arriving at, so it reads as live rather than replayed.
    func read(_ sentence: String, named: [String], at anchor: NSPoint, near: NSPoint? = nil, wordsPerSecond: Double, colours: [Int: NSColor] = [:],
              practice: Bool = false, stay: Bool = false, pauses: Set<Int> = []) {
        settle(near, stay: stay)
        self.practice = practice
        status = nil
        wordColours = colours
        set(Self.split(sentence), style: .answer, keys: named.map(Self.key).filter { $0.count > 2 }, anchor: anchor, fresh: true)
        light(upTo: -1)
        // The words already exist: show the sentence whole, in one quick sweep. Only a
        // tour reveals word by word, so each word lights as the light reaches its thing.
        if pauses.isEmpty {
            light(upTo: items.count - 1, stagger: 0.012)
            return
        }
        let step = 1 / min(max(wordsPerSecond, 5.5), 7)
        func next(after delay: TimeInterval) {
            revealTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
                guard let self, let i = self.items.firstIndex(where: { !$0.lit }) else { return }
                self.light(upTo: i)
                next(after: step + (pauses.contains(i) ? Self.tourPause : 0))
            }
        }
        next(after: step)
    }

    /// How long the words wait at a tour stop: the light's glide plus a beat to look.
    static let tourPause: TimeInterval = Look.caption.tourPause

    /// While there's text to read the pane holds still beside what's being
    /// shown (`near`, a mark), instead of riding the light as it draws;
    /// the thread stretches to keep them joined. It glides once per sentence.
    /// `stay`: keep the pane where it is (a practice question has no mark to sit beside).
    private func settle(_ near: NSPoint?, stay: Bool = false) {
        if stay, hold != nil { return }
        // One place per answer: the pane already up stays where it is while the next thing
        // shown is within easy reach of the eye. (It still steps aside if a mark lands under it.)
        if Self.calm, placed, style == .answer, hold != nil, pinned == nil, !isDocked,
           Self.staysPut(pane: NSRect(origin: origin, size: size), next: near ?? bloom?()?.point) { return }
        hold = near.map { NSPoint(x: $0.x + 20, y: $0.y - 20) } ?? bloom?()?.point ?? hold
    }

    /// Whether a pane already up stays where it is for the next sentence, which is about
    /// `next` (nil: nothing on screen). It moves only when that is far from the words.
    static func staysPut(pane: NSRect, next: NSPoint?) -> Bool {
        guard let next else { return true }
        let dx = max(pane.minX - next.x, 0, next.x - pane.maxX), dy = max(pane.minY - next.y, 0, next.y - pane.maxY)
        return hypot(dx, dy) <= reach
    }
    /// How far from the words a thing can be shown before they move over to it.
    static let reach: CGFloat = 520

    /// A longer answer moves into the notch: the pane glides up to the top of
    /// its screen and becomes a black panel growing down from the notch, with
    /// the whole answer so far.
    /// Where the notch panel would sit on `s`: generous, up to five lines deep.
    private func dockArea(on s: NSScreen) -> NSRect {
        let h = max(s.safeAreaInsets.top, 24) + 150, w = Self.dockWidth + 90
        return NSRect(x: s.frame.midX - w / 2, y: s.frame.maxY - h, width: w, height: h)
    }

    private var dockTarget: NSScreen? {
        let b = hold ?? bloomPoint
        return NSScreen.screens.first { NSMouseInRect(b, $0.frame, false) } ?? NSScreen.main
    }

    /// Moves into the notch, unless the panel would cover something being shown
    /// (a toolbar button in a full-screen app, say). Returns whether it docked.
    @discardableResult
    func dockIfClear() -> Bool {
        guard dockScreen == nil, placed, pinned == nil, let s = dockTarget else { return false }
        let area = dockArea(on: s)
        if keepClear?().contains(where: { $0.intersects(area) }) == true {
            trace("Not moving into the notch: it would cover what's being shown.")
            return false
        }
        dock()
        return true
    }

    /// In the notch, but a new mark landed under it: float again beside the work.
    func floatIfCovering() {
        guard let s = dockScreen, !collapsing, keepClear?().contains(where: { $0.intersects(dockArea(on: s)) }) == true else { return }
        trace("A mark landed under the notch panel: floating instead.")
        undock()
        layout()
        startTick()
    }

    func dock() {
        guard dockScreen == nil, placed else { return }
        let b = hold ?? bloomPoint
        let screen = NSScreen.screens.first { NSMouseInRect(b, $0.frame, false) } ?? NSScreen.main
        // The floating pane fades; the panel opens out of the notch in its place.
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = 0.12
            root.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.placed, self.dockScreen == nil else { return }
            self.dockScreen = screen
            self.glass.alphaValue = 0
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            let l = self.sheen.layer!
            l.backgroundColor = NSColor.clear.cgColor
            l.cornerRadius = 0
            l.masksToBounds = false
            l.borderWidth = 0
            self.topSheen.isHidden = true
            // With a notch it's pure black, melting into it; without one it's a
            // free-floating ink pane with its hairline and shadow.
            let notched = self.hasNotch
            self.notchShape.fillColor = (notched ? NSColor.black : Look.Pane.fill).cgColor
            self.notchShape.strokeColor = notched ? nil : Look.Pane.hairline.cgColor
            self.notchShape.lineWidth = notched ? 0 : 1
            if notched { self.notchShape.shadowOpacity = 0 } else { Look.Pane.shadow(self.notchShape) }
            self.glow.opacity = 0
            self.thread.opacity = 0
            self.notchShape.opacity = 1
            self.pip.opacity = 0
            self.words.opacity = 0
            self.prior.opacity = 0
            CATransaction.commit()
            self.layout()
            self.size = self.notchSize
            self.sizeVelocity = .zero
            self.frame()
            self.root.alphaValue = 1
            // Content arrives once the panel has mostly opened.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                CATransaction.begin()
                CATransaction.setAnimationDuration(Look.Motion.base)
                CATransaction.setAnimationTimingFunction(Look.Motion.settle)
                self.words.opacity = 1
                self.prior.opacity = 1
                self.pip.opacity = 1
                CATransaction.commit()
            }
            self.startTick()
        })
    }

    /// The notch's size on the docking screen, or a small pill where there's none.
    private var notchSize: CGSize {
        guard let s = dockScreen, hasNotch else { return CGSize(width: 44, height: 8) }   // the pill it closes into
        let l = s.auxiliaryTopLeftArea?.width ?? 0, r = s.auxiliaryTopRightArea?.width ?? 0
        return CGSize(width: s.frame.width - l - r, height: max(s.safeAreaInsets.top, 24))
    }

    /// Whether the docking screen has a camera notch to grow from.
    private var hasNotch: Bool {
        guard let s = dockScreen else { return false }
        return (s.auxiliaryTopLeftArea?.width ?? 0) > 0 && (s.auxiliaryTopRightArea?.width ?? 0) > 0 && s.safeAreaInsets.top > 0
    }

    /// Without a notch the panel floats this far below the top edge.
    private static let floatGap: CGFloat = 8

    /// Black, flush with the top of the screen (and a little beyond, so no
    /// gap can open), flaring into it with small concave shoulders like the
    /// notch's own, and rounded generously at the bottom.
    /// `open`: 0 at the notch's own size, 1 once it's grown. Closed, the corners and
    /// shoulders are the notch's own, so it starts and ends without bulging past it.
    static func notchPath(width w: CGFloat, height h: CGFloat, open: CGFloat = 1) -> CGPath {
        let o = min(max(open, 0), 1)
        let ear = 4 + 6 * o, r = min(8 + 16 * o, h / 2), top = h + 60
        let p = CGMutablePath()
        p.move(to: CGPoint(x: -ear, y: top))
        p.addLine(to: CGPoint(x: w + ear, y: top))
        p.addLine(to: CGPoint(x: w + ear, y: h))
        p.addQuadCurve(to: CGPoint(x: w, y: h - ear), control: CGPoint(x: w, y: h))
        p.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: 0, y: 0), radius: r)
        p.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: 0, y: h), radius: r)
        p.addLine(to: CGPoint(x: 0, y: h - ear))
        p.addQuadCurve(to: CGPoint(x: -ear, y: h), control: CGPoint(x: 0, y: h))
        p.closeSubpath()
        return p
    }

    var isDocked: Bool { dockScreen != nil }

    /// `r` on the device-pixel grid (half points on a Retina screen).
    static func pixelSnapped(_ r: NSRect, scale: CGFloat) -> NSRect {
        func s(_ v: CGFloat) -> CGFloat { (v * scale).rounded() / scale }
        let x = s(r.minX), y = s(r.minY)
        return NSRect(x: x, y: y, width: s(r.maxX) - x, height: s(r.maxY) - y)
    }

    /// The docked panel's size in whole points, its width even so it centres
    /// exactly on the notch: it never shifts by a point as it grows.
    private var dockedSize: CGSize {
        CGSize(width: (size.width / 2).rounded() * 2, height: size.height.rounded())
    }

    /// The answer's display time is up: a floating pane goes, a docked one
    /// stays to be read until its own timer, the next question or Esc.
    func clear() {
        if isDocked { return }
        hide()
    }

    /// The answer is over. From here, moving the mouse well away dismisses it,
    /// even while Navi stays parked by a mark.
    /// Called as each word lights (by index in the sentence): tours move the light with the words.
    var onWordLit: ((Int) -> Void)?

    /// Between answers: the last words stay up, a little dimmer, while the owl
    /// thinks about what's next, instead of switching to "Looking…". False when
    /// there's no answer showing to keep.
    func awaitNext() -> Bool {
        // Closing into the notch: say "Looking…" afresh rather than dim what's going.
        guard placed, !collapsing, style == .answer, !items.isEmpty else { return false }
        finished = false
        syncClose()
        endAnswer()
        stopWatching()
        dockTimer?.invalidate()
        CATransaction.begin()
        CATransaction.setAnimationDuration(Look.Motion.base)
        words.opacity = 0.55
        prior.opacity = 0.85   // keeps "Looking…" readable; the earlier lines are faint already
        CATransaction.commit()
        dimmed = true
        setKicker("LOOKING…")
        owl.alphaValue = 1
        return true
    }
    private var dimmed = false

    /// A lesson step is over: its instruction gives way to the step ticked ("✓ UK cities"),
    /// which the next step's words keep faded above them; or, when Navi only looks again,
    /// it stays up until they come but isn't kept. Earlier lines go either way.
    func stepOver(done label: String?) {
        history = []
        guard placed, style == .answer, !items.isEmpty else { return }
        guard let label else { carryWords = false; return }
        set(Self.split("✓ " + (label == "the target" ? "Done" : label)), style: .answer, keys: [], anchor: anchor, fresh: false)
        light(upTo: items.count - 1, stagger: 0)
        layout()
    }

    /// `holdUntilStep`: a lesson step's instruction, kept until the step is taken.
    func answerDone(holdUntilStep: Bool = false) {
        doneTime = Date()
        finished = !holdUntilStep
        syncClose()
        if holdUntilStep { return }
        if isDocked {
            dockTimer?.invalidate()
            dockTimer = Timer.scheduledTimer(withTimeInterval: 40, repeats: false) { [weak self] _ in
                guard self?.holding == false else { return }
                self?.hide()
            }
            return
        }
        doneAt = NSEvent.mouseLocation
        guard mouseWatch.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        if let g = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] _ in self?.mouseMoved() }) { mouseWatch.append(g) }
        if let l = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] e in self?.mouseMoved(); return e }) { mouseWatch.append(l) }
    }

    private func mouseMoved() {
        guard let at = doneAt, !holding else { return stopWatching() }
        let m = NSEvent.mouseLocation
        // Moving away puts it away, but only once there's been time to read it.
        let readFor = min(8, Double(items.count) / 3 + 1.5)
        guard Date().timeIntervalSince(doneTime) > readFor else { return }
        if hypot(m.x - at.x, m.y - at.y) > 280 { hide() }
    }

    private func stopWatching() {
        mouseWatch.forEach { NSEvent.removeMonitor($0) }
        mouseWatch = []
    }

    private func undock() {
        history = []
        hold = nil
        dockTimer?.invalidate()
        collapsing = false
        collapseWork?.cancel()   // gone already: a late second half mustn't hide what comes next
        collapseWork = nil
        guard dockScreen != nil else { return }
        dockScreen = nil
        glass.alphaValue = 1
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let l = sheen.layer!
        l.backgroundColor = Look.Pane.fill.cgColor
        l.cornerRadius = Self.radius
        l.masksToBounds = true
        l.borderWidth = 1
        topSheen.isHidden = false
        glow.opacity = 1
        notchShape.opacity = 0
        pip.opacity = 0
        words.opacity = 1
        prior.opacity = 1
        shownPrior = ""
        CATransaction.commit()
    }

    func hide() {
        finished = false
        syncClose()
        widthFloor = 0
        waiting = false
        waitAway = false
        answerRow.choices = []
        endAnswer()
        endOffer()
        endLink()
        if isDocked, placed, !collapsing {
            // Close back into the notch, then go.
            collapsing = true
            revealTimer?.invalidate()
            dockTimer?.invalidate()
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.15)
            words.opacity = 0
            prior.opacity = 0
            pip.opacity = 0
            CATransaction.commit()
            targetSize = notchSize
            startTick()
            let work = DispatchWorkItem { [weak self] in self?.hide() }
            collapseWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.34, execute: work)
            return
        }
        revealTimer?.invalidate()
        revealTimer = nil
        doneAt = nil
        stopWatching()
        if dockScreen != nil { root.alphaValue = 0 }   // already closed into the notch
        undock()
        guard placed else { return }
        placed = false
        shownGen += 1
        let gen = shownGen
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = Look.Motion.base
            root.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            guard let self, self.shownGen == gen else { return }
            self.panel.orderOut(nil)
            self.items.forEach { $0.layer.removeFromSuperlayer() }
            self.items = []
            self.stopTick()
            self.stopWatchingTheWay()
        })
    }

    /// Navi moved: follow it.
    func nudge() {
        guard placed else { return }
        startTick()
    }

    // MARK: Words

    private static func split(_ text: String) -> [String] { text.split(separator: " ", omittingEmptySubsequences: true).map(String.init) }
    private static func key(_ w: String) -> String { String(w.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }

    private func set(_ texts: [String], style: Style, keys: [String], anchor: NSPoint, fresh: Bool = false) {
        finished = false
        syncClose()
        if dimmed {
            dimmed = false
            words.opacity = 1
            prior.opacity = 1
        }
        revealTimer?.invalidate()
        revealTimer = nil
        doneAt = nil
        if collapsing {
            // New words while the docked panel was closing: it opens again and stays.
            collapseWork?.cancel()
            collapseWork = nil
            collapsing = false
            CATransaction.begin()
            CATransaction.setAnimationDuration(Look.Motion.base)
            words.opacity = 1
            prior.opacity = 1
            pip.opacity = 1
            CATransaction.commit()
        }
        self.anchor = anchor
        if style == .answer && fresh && self.style == .answer && !items.isEmpty && carryWords {
            history.append(items.map(\.text).joined(separator: " "))
        } else if style != .answer {
            history = []
            hold = nil
        }
        if fresh { carryWords = true }
        let keep = fresh || style != self.style ? 0 : zip(items, texts).prefix { $0.text == $1 }.count
        for w in items[keep...] { w.layer.removeFromSuperlayer() }
        items.removeLast(items.count - keep)
        self.style = style
        for (i, t) in texts.enumerated().dropFirst(keep) {
            let l = CATextLayer()
            let k = Self.key(t)
            let colour = wordColours[i]
            let named = colour != nil || keys.contains { k == $0 || (k.count > 3 && $0.hasPrefix(k)) }
            l.string = t
            l.font = named ? Self.bold : Self.font
            l.fontSize = Self.font.pointSize
            l.contentsScale = NSScreen.main?.backingScaleFactor ?? 2
            l.opacity = 0
            items.append(Word(text: t, key: k, layer: l, lit: false, named: named, colour: colour))
            words.addSublayer(l)
        }
        layout()
        updateShimmer()
        appear()
    }

    /// Wraps the words into lines; earlier sentences sit faded above them
    /// (just the last one while floating, all of them in the notch).
    /// This sentence is a practice question: it's their turn to think.
    private var practice = false
    /// What Navi is waiting for, shown above the words ("YOUR MOVE · CLICK EXPORT"); nil for none.
    private var status: String?
    /// The kicker showing now, if any.
    var kicker: String? { status }

    /// Shows what Navi is waiting for above the current words, or clears it.
    func setKicker(_ text: String?) {
        guard status != text else { return }
        status = text
        if placed { layout() }
    }
    /// How they answer it, after "Your turn" ("click it on screen"); nil says nothing more.
    var practiceHow: String?
    private static let kicker: [NSAttributedString.Key: Any] = [
        .font: Look.ui(10.5, .semibold), .kern: 1.1,
        .foregroundColor: NSColor(calibratedRed: 0.94, green: 0.67, blue: 0.37, alpha: 0.95),
        .paragraphStyle: { let p = NSMutableParagraphStyle(); p.paragraphSpacingBefore = 9; return p }(),
    ]

    private func layout() {
        let width = isDocked ? Self.dockWidth : Self.maxWidth
        let space = (" " as NSString).size(withAttributes: [.font: Self.font]).width
        var x: CGFloat = 0, line = 0, widest: CGFloat = 0
        var frames: [CGRect] = []
        for w in items {
            let wd = ceil((w.text as NSString).size(withAttributes: [.font: w.named ? Self.bold : Self.font]).width) + 1
            if x > 0 && x + wd > width { x = 0; line += 1 }
            frames.append(CGRect(x: x, y: CGFloat(line), width: wd, height: Self.lineHeight))
            widest = max(widest, x + wd)
            x += wd + space
        }
        let height = CGFloat(line + 1) * Self.lineHeight
        // Floating, the sentence before shows as one faint line (cut short if it's long), so the
        // pane's height follows only the words being read; in the notch the last three show whole.
        let earlier = isDocked ? history.suffix(3).joined(separator: "\n")
            : Self.calm ? Self.oneLine(history.last ?? "", width: max(width, widthFloor), font: Self.priorFont) : (history.last ?? "")
        let para = NSMutableParagraphStyle()
        para.paragraphSpacing = 4
        let priorText = NSMutableAttributedString(string: earlier, attributes: [.font: Self.priorFont, .paragraphStyle: para,
                                                                              .foregroundColor: NSColor.white.withAlphaComponent(0.45)])
        // A small lamp-coloured line above the words says what Navi is waiting for:
        // "Your turn" on a practice question, "Your move" on a lesson step, "Looking…" while it works.
        let kickerLine = practice ? "YOUR TURN" + (practiceHow.map { " · " + $0.uppercased() } ?? "") : status
        if let kickerLine {
            priorText.append(NSAttributedString(string: (earlier.isEmpty ? "" : "\n") + kickerLine, attributes: Self.kicker))
        }
        let hasPrior = !earlier.isEmpty || kickerLine != nil
        let priorSize = !hasPrior ? .zero : priorText.boundingRect(with: CGSize(width: width, height: 2000), options: [.usesLineFragmentOrigin]).size
        priorHeight = !hasPrior ? 0 : ceil(priorSize.height) + 6
        if isDocked { widest = width } else { widest = max(widest, min(width, ceil(priorSize.width))) }
        if Self.calm, !isDocked, style == .answer {
            // A sentence that wraps takes the full measure (its longest line is anyone's guess),
            // and the pane never narrows between one sentence and the next.
            if line > 0 { widest = width }
            widest = max(widest, widthFloor)
            widthFloor = widest
        } else if style != .answer {
            widthFloor = 0
        }
        if isDocked && earlier != shownPrior && !shownPrior.isEmpty && !Buddy.reduceMotion {
            // Earlier lines settle in with a soft crossfade as a new sentence takes the bright line.
            let t = CATransition()
            t.type = .fade
            t.duration = Look.Motion.base
            t.timingFunction = Look.Motion.settle
            prior.add(t, forKey: "slide")
        }
        shownPrior = earlier
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        prior.string = priorText
        prior.isHidden = !hasPrior
        words.frame.size = CGSize(width: widest, height: height)
        for (w, f) in zip(items, frames) {
            w.layer.frame = CGRect(x: f.minX, y: height - (f.minY + 1) * Self.lineHeight, width: f.width, height: f.height)
            w.layer.foregroundColor = colour(for: w).cgColor
        }
        CATransaction.commit()
        if answering { widest = max(widest, AnswerRow.minWidth) }
        if waiting && resting { widest = max(widest, answerRow.chipsWidth) }
        if offering { widest = max(widest, OfferRow.minWidth) }
        if linking { widest = max(widest, linkButton.intrinsicContentSize.width) }
        targetSize = CGSize(width: max(widest, 24) + textX + padX,
                            height: topInset + priorHeight + height + bottomPad + rowHeight
                                + (offering ? OfferRow.height : 0) + (linking ? Self.linkHeight : 0))
        if !placed { size = targetSize }
        startTick()
        syncClose()   // a line or chips opening under the words takes the × away at once
    }

    /// `text` cut at a word to fit one line of `width`, with an ellipsis if anything was cut.
    static func oneLine(_ text: String, width: CGFloat, font: NSFont) -> String {
        func fits(_ t: String) -> Bool { ceil((t as NSString).size(withAttributes: [.font: font]).width) <= width }
        if fits(text) { return text }
        var words = text.split(separator: " ")
        while words.count > 1 {
            words.removeLast()
            let t = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ",;:")) + "…"
            if fits(t) { return t }
        }
        return text
    }

    /// Room at the top: the usual padding, or below the notch when docked.
    private var topInset: CGFloat {
        guard let s = dockScreen else { return Self.pad.height }
        return hasNotch ? s.safeAreaInsets.top + 14 : 16
    }
    /// Where text starts: docked, it leaves room for Navi's light on the left.
    /// The rope from Navi's light to the caption. Off: the caption holds still
    /// on its own while the light moves about (roaming a highlight, say).
    static let showsThread = false

    private var textX: CGFloat { isDocked ? 44 : Self.pad.width + (owlFront ? 24 : 0) }
    /// With nothing to read but a status, the owl leads the line; with an answer it steps back.
    private var owlFront: Bool { style != .answer }
    private var padX: CGFloat { isDocked ? 26 : Self.pad.width }
    private var bottomPad: CGFloat { isDocked ? 20 : Self.pad.height - 2 }

    private func colour(for w: Word) -> NSColor {
        switch style {
        case .status: return NSColor.white.withAlphaComponent(0.82)
        case .answer: return w.named ? (w.colour ?? tint).blended(withFraction: 0.35, of: Look.warmWhite) ?? tint : Look.warmWhite
        }
    }

    private var tint: NSColor { bloom?()?.tint ?? OverlayView.ink }

    private func startReading() {
        light(upTo: -1)
        revealTimer = Timer.scheduledTimer(withTimeInterval: 0.045, repeats: true) { [weak self] t in
            guard let self, let next = self.items.firstIndex(where: { !$0.lit }) else { t.invalidate(); return }
            self.light(upTo: next)
        }
    }

    /// Lights every unlit word up to `last`: each rises a touch and arrives in
    /// Navi's colour, cooling to its own over a moment.
    private func light(upTo last: Int, stagger: Double = 0.035) {
        guard last >= 0 else { return }
        let calm = Buddy.reduceMotion
        let warm = (tint.blended(withFraction: 0.35, of: .white) ?? tint).cgColor
        var n = 0
        for i in 0...min(last, items.count - 1) where !items[i].lit {
            items[i].lit = true
            onWordLit?(i)
            let l = items[i].layer
            let begin = CACurrentMediaTime() + Double(n) * stagger
            n += 1
            // The lit value and its fade-in go in one transaction: committed apart,
            // the word flashes fully lit for a frame before the fade starts.
            CATransaction.begin()
            defer { CATransaction.commit() }
            CATransaction.setDisableActions(true)
            l.opacity = 1
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0
            fade.toValue = 1
            fade.duration = calm ? 0.1 : 0.22
            fade.beginTime = begin
            fade.fillMode = .backwards
            l.add(fade, forKey: "in")
            guard !calm, style == .answer else { continue }
            let rise = CABasicAnimation(keyPath: "transform.translation.y")
            rise.fromValue = -3
            rise.toValue = 0
            rise.duration = Look.Motion.base
            rise.beginTime = begin
            rise.fillMode = .backwards
            rise.timingFunction = Look.Motion.settle
            l.add(rise, forKey: "rise")
            let cool = CABasicAnimation(keyPath: "foregroundColor")
            cool.fromValue = warm
            cool.toValue = colour(for: items[i]).cgColor
            cool.duration = Look.Motion.gentle
            cool.beginTime = begin
            cool.fillMode = .backwards
            l.add(cool, forKey: "cool")
        }
        if isDocked && n > 0 && !calm {
            let pulse = CABasicAnimation(keyPath: "transform.scale")
            pulse.fromValue = 1.55
            pulse.toValue = 1
            pulse.duration = 0.32
            pulse.timingFunction = Look.Motion.settle
            pip.add(pulse, forKey: "word")
        }
    }

    private func updateShimmer() {
        let working = style == .status && items.last?.text.hasSuffix("…") == true && !Buddy.reduceMotion
        guard working else { words.mask = nil; shimmer.removeAllAnimations(); return }
        shimmer.frame = words.bounds.insetBy(dx: -20, dy: 0)
        words.mask = shimmer
        guard shimmer.animation(forKey: "sweep") == nil else { return }
        let a = CABasicAnimation(keyPath: "locations")
        a.fromValue = [-0.6, -0.3, 0]
        a.toValue = [1, 1.3, 1.6]
        a.duration = 1.5
        a.repeatCount = .infinity
        shimmer.add(a, forKey: "sweep")
    }

    // MARK: Placement

    private func appear() {
        guard !placed else { return }
        placed = true
        shownGen += 1
        size = targetSize
        sizeVelocity = .zero
        origin = target(for: hold ?? bloomPoint)
        // Arrive from the light: start a few points towards it and settle.
        let b = bloomPoint
        let c = NSPoint(x: origin.x + size.width / 2, y: origin.y + size.height / 2)
        let d = max(1, hypot(c.x - b.x, c.y - b.y))
        origin.x -= (c.x - b.x) / d * 8
        origin.y -= (c.y - b.y) / d * 8
        velocity = .zero
        frame()
        panel.orderFrontRegardless()
        let gen = shownGen
        Fade.view(root, over: Look.Motion.base, timing: Look.Motion.settle, name: "The answer pane") { [weak self] in
            guard let self else { return false }
            return self.placed && self.shownGen == gen && self.dockScreen == nil
        }
        startTick()
        watchTheWay()
    }

    // MARK: Out of the way

    /// While the words are up, they step aside for what the user is doing: almost
    /// gone while a menu is open (a menu-bar step drops its menu right where they
    /// sit), and see-through when the pointer comes near. Clicks pass through anyway;
    /// this keeps what's underneath visible.
    private var wayTimer: Timer?
    private var fadedTo: CGFloat = 1
    private var followingMenus = false
    /// The words first appear right beside where the question was asked: the pointer
    /// only makes them fade once it has been away from them and comes back.
    private var pointerWasAway = false

    private func watchTheWay() {
        pointerWasAway = false
        guard wayTimer == nil else { return }
        let t = Timer(timeInterval: 0.2, repeats: true) { [weak self] _ in self?.checkTheWay() }
        RunLoop.main.add(t, forMode: .common)
        wayTimer = t
    }

    private func stopWatchingTheWay() {
        wayTimer?.invalidate()
        wayTimer = nil
        fade(to: 1)
    }

    private func checkTheWay() {
        // The answer line takes clicks (Hint, Show me): it never fades from under the pointer.
        guard placed, !holding, !linking, !collapsing else { return fade(to: 1) }
        let card = NSRect(origin: origin, size: isDocked ? dockedSize : size)
        let menus = Self.openMenus()
        if !menus.isEmpty {
            // Walking them through a menu, or beside a step's ring while its drop-down is open
            // (a Qt list is a pop-up menu to the window server), the words stay: see-through
            // only where the menu lies under them. Elsewhere an open menu is theirs to read.
            guard followingMenus || pinned != nil else { return fade(to: 0.06) }
            return fade(to: menus.contains { $0.intersects(card) } ? 0.18 : 1)
        }
        // Beside a step's ring the words hold still, and only thin out with the pointer right
        // on them: they stay readable. Elsewhere they make way as the pointer comes near.
        let near = card.insetBy(dx: pinned == nil ? -36 : -4, dy: pinned == nil ? -36 : -4).contains(NSEvent.mouseLocation)
        if !near { pointerWasAway = true }
        fade(to: near && pointerWasAway ? (pinned == nil ? 0.18 : 0.55) : 1)
    }

    private func fade(to alpha: CGFloat) {
        guard abs(fadedTo - alpha) > 0.01, !Self.unseen else { return }
        fadedTo = alpha
        closeButton.backed = alpha < 0.99   // the pane thins out under the pointer; the × stays readable
        // Back to full is checked: a pane left thinned out under a pointer that has gone is as good as gone.
        Fade.window(panel, to: alpha, over: Buddy.reduceMotion ? 0 : (alpha < 1 ? 0.14 : Look.Motion.base), name: "The answer pane")
    }

    /// Whether another app has a menu open (a menu bar, context or pop-up menu).
    static func menuOpen() -> Bool { !openMenus().isEmpty }

    /// Other apps' open menus, in AppKit points.
    static func openMenus() -> [NSRect] {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let menuLevel = Int(CGWindowLevelForKey(.popUpMenuWindow)), me = getpid()
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return list.compactMap { w in
            guard (w[kCGWindowLayer as String] as? Int) == menuLevel, (w[kCGWindowOwnerPID as String] as? pid_t) != me,
                  let b = w[kCGWindowBounds as String] as? [String: CGFloat] else { return nil }
            let (x, y, wd, h) = (b["X"] ?? 0, b["Y"] ?? 0, b["Width"] ?? 0, b["Height"] ?? 0)
            return NSRect(x: x, y: top - y - h, width: wd, height: h)
        }
    }

    /// While Navi walks them through a menu (`MenuWalk`), an open menu doesn't fade the words away.
    func followMenus(_ on: Bool) { followingMenus = on }

    private var bloomPoint: NSPoint { bloom?()?.point ?? NSPoint(x: anchor.x + 22, y: anchor.y - 26) }

    /// Beside Navi, on whichever side keeps it on screen and off the marks
    /// and their labels: hanging down to the right by preference, then above
    /// right, below left, above left. When marks crowd round the light it
    /// steps further out, still tied to it by the thread. It only moves for a
    /// clearly better place, so it doesn't flicker between them.
    private func target(for b: NSPoint) -> NSPoint {
        if let d = dockScreen {
            // Hanging from the top centre, under the notch where there is one.
            return NSPoint(x: d.frame.midX - targetSize.width / 2, y: d.frame.maxY - targetSize.height - (hasNotch ? 0 : Self.floatGap))
        }
        if let pinned { return beside(pinned) }
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(b, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first
        else { return origin }   // no display for a moment (one being unplugged): stay put
        let f = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        let w = targetSize.width, h = targetSize.height
        let marks = keepClear?() ?? []
        let calm = Self.calm
        func place(_ i: Int) -> NSPoint {
            // How far beyond the usual gap: straight out along the diagonal as it was, or
            // (calm) sideways and up or down on their own, to reach empty space past a block of text.
            let side = i % 4, out = calm ? Self.steps[i / 4] : CGSize(width: CGFloat(i / 4) * 45, height: CGFloat(i / 4) * 45)
            let right = side == 0 || side == 1, below = side == 0 || side == 2
            let x = right ? b.x + Self.gap + out.width : b.x - Self.gap - w - out.width
            let y = below ? b.y - 10 - h - out.height : b.y + 14 + out.height
            return NSPoint(x: min(max(x, f.minX), f.maxX - w), y: min(max(y, f.minY), f.maxY - h))
        }
        func cost(_ i: Int) -> CGFloat {
            let p = place(i)
            let r = NSRect(origin: p, size: targetSize)
            let covered = marks.reduce(0) { $0 + { $0.isNull ? 0 : $0.width * $0.height }(r.intersection($1.insetBy(dx: -10, dy: -10))) }
            // Clamping onto the screen can drag it over Navi itself; that's as bad as a mark.
            let overNavi: CGFloat = r.insetBy(dx: -6, dy: -6).contains(b) ? w * h : 0
            guard calm else { return covered + overNavi + CGFloat(i % 4) * 30 + CGFloat(i / 4) * 260 }
            // Text and controls under the words cost as much as a mark does; a little room round
            // the pane counts too, so it doesn't sit hard against a line of code.
            // Text close by counts a little as well: hard under a block of code is where the next
            // line of it will be typed.
            let halo = r.insetBy(dx: -Self.berth, dy: -Self.berth)
            let over = (ink?(r.insetBy(dx: -6, dy: -6)) ?? 0) * (w + 12) * (h + 12) + (ink?(halo) ?? 0) * halo.width * halo.height * 0.3
            let s = Self.steps[i / 4]
            return covered + overNavi + over + CGFloat(i % 4) * 30 + hypot(s.width, s.height) * Self.farCost
        }
        let n = calm ? Self.steps.count * 4 : 36
        if corner >= n { corner = 0 }
        let best = (0..<n).min { cost($0) < cost($1) }!
        if best != corner && cost(best) + 400 < cost(corner) { corner = best }
        return place(corner)
    }

    /// How far out the pane may step from beside Navi, nearest first.
    static let steps: [CGSize] = {
        var all: [CGSize] = []
        for x in [0, 60, 120, 200, 300, 420, 560] as [CGFloat] { for y in [0, 45, 90, 150, 230] as [CGFloat] { all.append(CGSize(width: x, height: y)) } }
        return all.sorted { hypot($0.width, $0.height) < hypot($1.width, $1.height) }
    }()
    /// What a point of distance from Navi costs, in square points of covered text.
    static let farCost: CGFloat = 8
    /// The room the pane likes to keep between itself and text.
    static let berth: CGFloat = 44

    /// A lesson step's words sit beside its ring, as a tour's callout does: below it, or
    /// above, right or left, whichever has room and covers no mark, slid along that edge to
    /// stay on screen. The side is chosen once per ring, so the words hold still while
    /// they're read and while they reach for the step; only a new ring moves them.
    func pin(to ring: CGRect?) {
        guard ring != pinned else { return }
        pinned = ring
        pinSide = nil
        if ring != nil, isDocked { undock() }
        if placed { startTick() }
    }

    private func beside(_ r: NSRect) -> NSPoint {
        guard let screen = NSScreen.screens.first(where: { $0.frame.intersects(r) }) ?? NSScreen.main ?? NSScreen.screens.first
        else { return origin }
        let f = screen.visibleFrame.insetBy(dx: 8, dy: 8)
        // The ring's label and Navi's light sit beside it: the words keep clear of those too.
        let marks = (keepClear?() ?? []) + [NSRect(x: bloomPoint.x - 20, y: bloomPoint.y - 20, width: 40, height: 40)]
        var side = Callout.side(ring: r, size: targetSize, in: f, marks: marks, kept: pinSide)
        // Chosen afresh for this ring: if that side lies over text and another is clear of it
        // (and of the marks), the words go there instead.
        if Self.calm, pinSide == nil, let ink {
            func spot(_ i: Int) -> NSRect { NSRect(origin: Callout.spot(i, ring: r, size: targetSize, in: f).origin, size: targetSize) }
            func over(_ i: Int) -> CGFloat { ink(spot(i).insetBy(dx: -6, dy: -6)) }
            let free = [0, 1, 2, 3].filter { i in !marks.contains { $0.intersects(spot(i)) } && !spot(i).intersects(r) }
            if let clearest = free.min(by: { over($0) < over($1) }), over(side) > 0.1, over(clearest) + 0.08 < over(side) { side = clearest }
        }
        if side != pinSide { trace("Words beside the step's ring: \(Callout.sides[side])") }
        pinSide = side
        return Callout.spot(side, ring: r, size: targetSize, in: f).origin
    }

    private func startTick() {
        still = 0
        guard tick == nil else { return }
        let t = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(t, forMode: .common)
        tick = t
    }

    private func stopTick() {
        tick?.invalidate()
        tick = nil
    }

    private func step() {
        guard placed else { return stopTick() }
        let dt: CGFloat = 1.0 / 60
        let b = bloomPoint
        if let d = dockScreen {
            // Docked: the size springs (opening with a slight overshoot) and the
            // top stays pinned to the screen's edge, centred on the notch.
            let response: CGFloat = 0.5, damping: CGFloat = 0.74
            let k = (2 * .pi / response) * (2 * .pi / response), c = 4 * .pi * damping / response
            if Buddy.reduceMotion { size = targetSize } else {
                sizeVelocity.dx += (k * (targetSize.width - size.width) - c * sizeVelocity.dx) * dt
                sizeVelocity.dy += (k * (targetSize.height - size.height) - c * sizeVelocity.dy) * dt
                size.width += sizeVelocity.dx * dt
                size.height += sizeVelocity.dy * dt
            }
            let settled = abs(targetSize.width - size.width) < 0.3 && abs(targetSize.height - size.height) < 0.3
                && hypot(sizeVelocity.dx, sizeVelocity.dy) < 1
            // Settled means exactly the target: a leftover fraction would round
            // differently on the next resize and nudge the panel a point sideways.
            if settled { size = targetSize; sizeVelocity = .zero }
            let shown = dockedSize
            origin = NSPoint(x: (d.frame.midX - shown.width / 2).rounded(), y: d.frame.maxY - shown.height - (hasNotch ? 0 : Self.floatGap))
            velocity = .zero
            frame()
            still = settled ? still + 1 : 0
            if still > 30 { stopTick() }
            return
        }
        // Softer than Navi's own spring (0.25 s), so the words trail the light.
        let response: CGFloat = 0.42, damping: CGFloat = Self.calm ? 1 : 0.85
        let k = (2 * .pi / response) * (2 * .pi / response), c = 4 * .pi * damping / response
        if Self.calm, !Buddy.reduceMotion {
            // The size rides the same spring as the place. The place depends on the size (the
            // pane hangs from the corner nearest Navi), so on one spring that corner holds
            // still while the far edges grow; eased apart, it wobbled with every new sentence.
            sizeVelocity.dx += (k * (targetSize.width - size.width) - c * sizeVelocity.dx) * dt
            sizeVelocity.dy += (k * (targetSize.height - size.height) - c * sizeVelocity.dy) * dt
            size.width += sizeVelocity.dx * dt
            size.height += sizeVelocity.dy * dt
            if abs(targetSize.width - size.width) < 0.3 && abs(targetSize.height - size.height) < 0.3 && hypot(sizeVelocity.dx, sizeVelocity.dy) < 1 {
                size = targetSize; sizeVelocity = .zero
            }
        } else {
            size.width += (targetSize.width - size.width) * 0.25
            size.height += (targetSize.height - size.height) * 0.25
            if abs(targetSize.width - size.width) < 0.5 && abs(targetSize.height - size.height) < 0.5 { size = targetSize }
        }
        let goal = target(for: hold ?? b)
        if Buddy.reduceMotion {
            origin = goal
            size = targetSize
        } else {
            velocity.dx += (k * (goal.x - origin.x) - c * velocity.dx) * dt
            velocity.dy += (k * (goal.y - origin.y) - c * velocity.dy) * dt
            origin.x += velocity.dx * dt
            origin.y += velocity.dy * dt
        }
        frame()
        let settled = hypot(goal.x - origin.x, goal.y - origin.y) < 0.3 && hypot(velocity.dx, velocity.dy) < 1
            && abs(targetSize.height - size.height) < 0.3 && abs(targetSize.width - size.width) < 0.3
            && hypot(b.x - lastNavi.x, b.y - lastNavi.y) < 0.1 && ropeEnergy < 0.03
        lastNavi = b
        still = settled ? still + 1 : 0
        if still > 30 { stopTick() }
    }

    /// Sizes the panel to hold the glass and the light, then lays out the
    /// glass, the light falling on it and the thread between them.
    private func frame() {
        let b = bloomPoint
        // Whole device pixels, so the words never shimmer between two of them.
        let card = Self.pixelSnapped(NSRect(origin: origin, size: isDocked ? dockedSize : size), scale: panel.backingScaleFactor)
        // The window holds just the pane (and Navi's light only when a thread joins them):
        // following the light's drift resized it every frame, and the words shivered.
        // While an offer or answer line takes clicks, the whole window does (transparent margins
        // too): docked, it then stops at the card's top and keeps only the notch's shoulders beside
        // it, so the menu bar around it still gets its clicks.
        let outer = isDocked && holding ? NSRect(x: card.minX - 10, y: card.minY - 24, width: card.width + 20, height: card.height + 24)
            : (isDocked ? card.union(card.offsetBy(dx: 0, dy: 40))
            : Self.showsThread ? card.union(NSRect(x: b.x - 4, y: b.y - 4, width: 8, height: 8)) : card).insetBy(dx: -24, dy: -24)
        if panel.frame != outer { panel.setFrame(outer, display: false) }
        let local = card.offsetBy(dx: -outer.minX, dy: -outer.minY)
        let lb = CGPoint(x: b.x - outer.minX, y: b.y - outer.minY)
        glass.frame = local
        // Never ask CoreGraphics for a corner larger than half the rect: it aborts.
        let cr = min(Self.radius, local.width / 2, local.height / 2)
        glass.layer?.shadowPath = isDocked ? nil : CGPath(roundedRect: CGRect(origin: .zero, size: local.size), cornerWidth: cr, cornerHeight: cr, transform: nil)
        sheen.frame = local
        let c = tint
        let hasNavi = bloom?() != nil

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // The light on the glass: strongest at the corner nearest Navi.
        let reach = Look.Pane.catchRadius * 2
        glow.frame = CGRect(x: lb.x - local.minX - reach / 2, y: lb.y - local.minY - reach / 2, width: reach, height: reach)
        glow.colors = [c.withAlphaComponent(hasNavi ? Look.Pane.catchAlpha : 0.08).cgColor, c.withAlphaComponent(0.05).cgColor, c.withAlphaComponent(0).cgColor]
        let depth = min(Look.Pane.sheenDepth, local.height * 0.6)
        topSheen.frame = CGRect(x: 0, y: local.height - depth, width: local.width, height: depth)
        let top = local.height - topInset + 1
        prior.frame = CGRect(x: textX, y: top - priorHeight, width: local.width - textX - padX, height: priorHeight)
        words.frame.origin = CGPoint(x: textX, y: top - priorHeight - words.frame.height)
        if answering || resting {
            answerRow.frame = NSRect(x: local.minX + textX, y: local.minY + bottomPad - 2,
                                     width: local.width - textX - padX, height: rowHeight)
        }
        if offering {
            offerRow.frame = NSRect(x: local.minX + textX, y: local.minY + bottomPad - 2 + rowHeight,
                                    width: local.width - textX - padX, height: OfferRow.height)
        }
        if linking {
            let w = linkButton.intrinsicContentSize.width
            linkButton.frame = NSRect(x: local.minX + textX - 2, y: local.minY + bottomPad - 4 + rowHeight
                                        + (offering ? OfferRow.height : 0), width: w, height: Self.linkHeight)
        }
        let os = owl.intrinsicContentSize
        owl.tucked = !owlFront
        if owlFront {
            owl.frame = NSRect(x: textX - 24, y: words.frame.maxY - Self.lineHeight / 2 - os.height / 2, width: os.width, height: os.height)
        } else if isDocked {
            owl.frame = NSRect(x: textX - 26, y: top - os.height - 3, width: os.width, height: os.height)
        } else {
            owl.frame = NSRect(x: 5, y: local.height - os.height - 4, width: os.width, height: os.height)
        }
        if isDocked {
            let opened = (local.height - notchSize.height) / 50
            notchShape.path = hasNotch ? Self.notchPath(width: local.width, height: local.height, open: opened)
                : { let r = min(18, local.width / 2, local.height / 2)
                    return CGPath(roundedRect: CGRect(origin: .zero, size: local.size), cornerWidth: r, cornerHeight: r, transform: nil) }()
            pip.position = CGPoint(x: textX - 15, y: words.frame.maxY - Self.lineHeight / 2)
            pip.backgroundColor = c.cgColor
            pip.shadowColor = c.cgColor
        }
        if words.mask != nil { shimmer.frame = words.bounds.insetBy(dx: -20, dy: 0) }

        // The thread: from the light to the nearest point on the pane. Its attach point
        // slides smoothly along the edge, and the rope between trails and settles.
        let r = Self.radius
        let end = CGPoint(x: min(max(lb.x, local.minX + r), local.maxX - r), y: min(max(lb.y, local.minY + r * 0.6), local.maxY - r * 0.6))
        let attachLocal = CGPoint(x: lb.x < local.minX ? local.minX + 1 : lb.x > local.maxX ? local.maxX - 1 : end.x,
                                  y: lb.y < local.minY ? local.minY + 1 : lb.y > local.maxY ? local.maxY - 1 : end.y)
        let attachGoal = NSPoint(x: attachLocal.x + outer.minX, y: attachLocal.y + outer.minY)
        let d = hypot(attachLocal.x - lb.x, attachLocal.y - lb.y)
        if Self.showsThread, hasNavi, d > 9, !isDocked {
            let attach: NSPoint
            if let a = ropeAttach, !rope.isEmpty {
                attach = NSPoint(x: a.x + (attachGoal.x - a.x) * 0.3, y: a.y + (attachGoal.y - a.y) * 0.3)
            } else { attach = attachGoal }
            ropeAttach = attach
            stepRope(from: b, to: attach)
            let pts = rope.map { CGPoint(x: $0.x - outer.minX, y: $0.y - outer.minY) }
            thread.frame = CGRect(origin: .zero, size: outer.size)
            thread.path = Self.ribbon(through: pts)
            thread.fillColor = c.withAlphaComponent(0.7).cgColor
            thread.shadowColor = c.cgColor
            thread.opacity = Float(min(1, (d - 9) / 18))
            threadFade.frame = thread.bounds
            let w = max(outer.width, 1), h = max(outer.height, 1)
            threadFade.startPoint = CGPoint(x: lb.x / w, y: lb.y / h)
            threadFade.endPoint = CGPoint(x: (attach.x - outer.minX) / w, y: (attach.y - outer.minY) / h)
        } else {
            thread.opacity = 0
            rope = []
            ropeAttach = nil
            ropeEnergy = 0
        }
        CATransaction.commit()
        syncClose()
    }

    /// One step of the rope: Verlet points with a little gravity and damping,
    /// pinned at the light and the pane. It's slightly longer than the gap, so
    /// it hangs in a soft curve, trails when the light moves, and settles.
    private func stepRope(from a: NSPoint, to b: NSPoint) {
        let n = 14
        if rope.count != n {
            rope = (0..<n).map { i in let t = CGFloat(i) / CGFloat(n - 1); return NSPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t) }
            ropePrev = rope
        }
        let d = hypot(b.x - a.x, b.y - a.y)
        let rest = (d + min(d * 0.04, 10)) / CGFloat(n - 1)
        let calm = Buddy.reduceMotion
        var energy: CGFloat = 0
        for i in 1..<(n - 1) {
            let vx = (rope[i].x - ropePrev[i].x) * 0.8, vy = (rope[i].y - ropePrev[i].y) * 0.8
            ropePrev[i] = rope[i]
            rope[i].x += calm ? 0 : vx
            rope[i].y += (calm ? 0 : vy) - 0.16          // a touch of gravity
            energy = max(energy, abs(vx) + abs(vy))
        }
        rope[0] = a
        rope[n - 1] = b
        for _ in 0..<10 {
            for i in 0..<(n - 1) {
                let dx = rope[i + 1].x - rope[i].x, dy = rope[i + 1].y - rope[i].y
                let len = hypot(dx, dy)
                guard len > rest, len > 0 else { continue }   // a rope only pulls; slack hangs
                let k = (len - rest) / len
                let firstFixed = i == 0, lastFixed = i + 1 == n - 1
                let share: CGFloat = firstFixed || lastFixed ? 1 : 0.5
                if !firstFixed { rope[i].x += dx * k * share; rope[i].y += dy * k * share }
                if !lastFixed { rope[i + 1].x -= dx * k * share; rope[i + 1].y -= dy * k * share }
            }
        }
        ropeEnergy = energy
    }

    /// A smooth ribbon through the rope's points (Catmull–Rom), tapering from
    /// the light (1.9 pt) to the pane (0.6 pt).
    private static func ribbon(through pts: [CGPoint]) -> CGPath {
        guard pts.count > 1 else { return CGMutablePath() }
        var smooth: [CGPoint] = []
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(i - 1, 0)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(i + 2, pts.count - 1)]
            for s in 0..<4 {
                let t = CGFloat(s) / 4, t2 = t * t, t3 = t2 * t
                func f(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
                }
                smooth.append(CGPoint(x: f(p0.x, p1.x, p2.x, p3.x), y: f(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        smooth.append(pts[pts.count - 1])
        var left: [CGPoint] = [], right: [CGPoint] = []
        for (i, p) in smooth.enumerated() {
            let a = smooth[max(i - 1, 0)], b = smooth[min(i + 1, smooth.count - 1)]
            let dx = b.x - a.x, dy = b.y - a.y, len = max(0.001, hypot(dx, dy))
            let t = CGFloat(i) / CGFloat(smooth.count - 1)
            let w = (1.9 - 1.3 * t) / 2
            left.append(CGPoint(x: p.x - dy / len * w, y: p.y + dx / len * w))
            right.append(CGPoint(x: p.x + dy / len * w, y: p.y - dx / len * w))
        }
        let path = CGMutablePath()
        path.addLines(between: left + right.reversed())
        path.closeSubpath()
        // A rounded end at the light, so it reads as tied to it.
        if let first = smooth.first { path.addEllipse(in: CGRect(x: first.x - 1.1, y: first.y - 1.1, width: 2.2, height: 2.2)) }
        return path
    }
}

#if DEBUG
/// What the stress test checks.
extension Caption {
    struct Snapshot {
        let shown: Bool, alpha: CGFloat, frame: NSRect, words: [String], lit: Int
        let bloom: NSPoint?, ticking: Bool, threadOpacity: Float, settled: Bool
    }
    var snapshot: Snapshot {
        Snapshot(shown: placed && panel.isVisible, alpha: root.alphaValue, frame: NSRect(origin: origin, size: size),
                 words: items.map(\.text), lit: items.filter(\.lit).count, bloom: bloom?()?.point, ticking: tick != nil,
                 threadOpacity: thread.opacity, settled: hypot(velocity.dx, velocity.dy) < 1)
    }
}
#endif

/// The × on a finished answer, as on the type bar: quiet until the pointer is on it.
final class CloseButton: NSView {
    var onClick: (() -> Void)?
    /// The pane behind has thinned out (the pointer is near): the × gets a disc of its own.
    var backed = false { didSet { if backed != oldValue { refresh() } } }
    private(set) var hovering = false { didSet { if hovering != oldValue { refresh() } } }
    private var pressed = false
    private let disc = CALayer()
    private let cross = CAShapeLayer()

    init() {
        super.init(frame: NSRect(origin: .zero, size: Caption.closeSize))
        wantsLayer = true
        disc.frame = bounds.insetBy(dx: 2, dy: 2)
        disc.cornerRadius = disc.bounds.width / 2
        disc.borderWidth = 1
        layer?.addSublayer(disc)
        let arm: CGFloat = 3.6, c = CGPoint(x: bounds.midX, y: bounds.midY)
        let path = CGMutablePath()
        path.move(to: CGPoint(x: c.x - arm, y: c.y - arm)); path.addLine(to: CGPoint(x: c.x + arm, y: c.y + arm))
        path.move(to: CGPoint(x: c.x - arm, y: c.y + arm)); path.addLine(to: CGPoint(x: c.x + arm, y: c.y - arm))
        cross.path = path
        cross.lineWidth = 1.6
        cross.lineCap = .round
        cross.fillColor = nil
        cross.frame = bounds
        layer?.addSublayer(cross)
        toolTip = "Close this answer"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Close this answer")
        refresh()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func refresh() {
        CATransaction.begin()
        CATransaction.setAnimationDuration(Buddy.reduceMotion ? 0 : 0.12)
        disc.backgroundColor = (backed ? Look.Pane.fill : hovering ? NSColor.white.withAlphaComponent(0.12) : .clear).cgColor
        disc.borderColor = (backed ? Look.warmWhite.withAlphaComponent(hovering ? 0.4 : 0.18) : .clear).cgColor
        cross.strokeColor = Look.warmWhite.withAlphaComponent(hovering ? 0.95 : backed ? 0.7 : 0.45).cgColor
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false; pressed = false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { pressed = true }
    override func mouseUp(with event: NSEvent) {
        defer { pressed = false }
        guard pressed, bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
        onClick?()
    }
    override func accessibilityPerformPress() -> Bool { onClick?(); return true }
}

/// The small link under the caption's words: soft text that lights to lamp colour under the pointer.
final class LinkButton: NSButton {
    private var hovering = false { didSet { refresh() } }

    init() {
        super.init(frame: .zero)
        isBordered = false
        setButtonType(.momentaryChange)
        focusRingType = .none
    }
    required init?(coder: NSCoder) { fatalError() }

    func set(_ text: String) {
        title = text
        refresh()
        setAccessibilityLabel(text)
    }

    private func refresh() {
        attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Look.ui(12, .medium),
            .foregroundColor: hovering ? Buddy.lamp : Look.softText,
            .underlineStyle: NSUnderlineStyle.single.rawValue,
            .underlineColor: (hovering ? Buddy.lamp : Look.softText).withAlphaComponent(0.5)])
    }

    override var intrinsicContentSize: NSSize {
        let s = attributedTitle.size()
        return NSSize(width: ceil(s.width) + 6, height: 20)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways], owner: self))
    }
    override func mouseEntered(with event: NSEvent) { hovering = true; NSCursor.pointingHand.set() }
    override func mouseExited(with event: NSEvent) { hovering = false; NSCursor.arrow.set() }
}

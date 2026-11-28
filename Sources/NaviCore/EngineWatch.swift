import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The lesson's stages, and the one rule for the screen moving on under it.
///
/// A lesson is in one of five stages (`Stage`); `enter` moves it on and is the only place
/// that sets the step's kicker (YOUR MOVE / ✓ / DONE) or shows the chips a waiting lesson offers. Everything
/// that used to decide for itself whether the screen had moved on (a scroll, a window
/// moving, a dialog, a shortcut, a timer) is a wake-up now (`woke`): it asks `Tutor.Watch`
/// and one rule says whether to look again. The look budget (`looksThisStep`,
/// `changeLookThisStep`) and the once-only retry after a stale reply (`lookingAfterStale`)
/// are kept here too.
extension Tutor.Engine {
    // MARK: Stages

    /// Where the lesson is.
    public enum Stage: Equatable {
        /// A request is on its way, or its reply is playing.
        case thinking
        /// Their move: a step's ring, a scroll or typing to do, or the card when Navi can't see the step.
        case showing(Move)
        /// They took the step: ticked (the label; nil for a practice answer) while Navi looks at what it did.
        case taken(String?)
        /// A fresh look, not after a step: the screen moved on, a click elsewhere, a card choice.
        case looking
        /// Nothing waits on them: the lesson is finished (`said` says DONE), ended, or there is none.
        case done(said: Bool)
    }

    /// What a `showing` stage waits for, and what its kicker says.
    public enum Move: Equatable {
        case click(String), double(String), hover(String)
        /// One of a double-click's two clicks has landed.
        case secondClick(String)
        case scroll(to: String?, keepGoing: Bool)
        case type
        /// A practice question: nothing is said about the move.
        case quiz
        /// A walk (a menu path, a list): its own kicker, item by item.
        case walk(kicker: String)
        /// Waiting on the chips: "When you're ready", "Paused · step".
        case card(kicker: String, text: String)

        public var kicker: String? {
            switch self {
            case .click(let l): return "YOUR MOVE · CLICK " + l.uppercased()
            case .double(let l): return "YOUR MOVE · DOUBLE-CLICK " + l.uppercased()
            case .hover(let l): return "YOUR MOVE · REST THE POINTER ON " + l.uppercased()
            case .secondClick(let l): return "YOUR MOVE · TWO QUICK CLICKS ON " + l.uppercased()
            case .scroll(let to, let keepGoing):
                if keepGoing, let to { return "KEEP SCROLLING · " + to.uppercased() }
                return "YOUR MOVE · SCROLL" + (to.map { " TO " + $0.uppercased() } ?? "")
            case .type: return "YOUR MOVE · TYPE IT IN"
            case .walk(let k): return k
            case .quiz, .card: return nil
            }
        }
    }

    /// The step's move as a `Move`.
    static func move(for step: Walkthrough.Step) -> Move {
        switch step.kind {
        case .hover: return .hover(step.label)
        case .double: return .double(step.label)
        case .click: return .click(step.label)
        }
    }

    /// Moves the lesson to `next`. The stage owns the kicker and the card: entering
    /// `showing` says the move, `taken` ticks the step, `done` says DONE when the reply did;
    /// the card shows only for `showing(.card)`. Leaving `thinking` stops the act watch, so a
    /// click after a turn has ended or failed never starts a surprise one (M36). `screen`
    /// is for the card.
    public func enter(_ next: Stage, on screen: ScreenID? = nil) {
        let was = stage
        stage = next
        if case .thinking = was, next != .thinking { lessonWatch?.stopActWatch(); acting = nil }
        switch next {
        case .thinking:
            break
        case .showing(let move):
            lessonPaused = false
            changeLookThisStep = false
            clickedThisStep = false
            if let k = move.kicker { caption.setKicker(k) }
            if case .card(let kicker, let text) = move {
                lessonPaused = true
                topicPill?.hide()
                caption.wait(kicker: kicker, text: text, away: waitAway, on: screen ?? screens.screenUnderPointer())
                pauseExpiry?.invalidate()
                pauseExpiry = Timer.scheduledTimer(withTimeInterval: Walkthrough.idleLimit, repeats: false) { [weak self] _ in
                    trace("Paused lesson forgotten after \(Int(Walkthrough.idleLimit / 60)) minutes.")
                    self?.endLesson(clear: true)
                }
            }
        case .taken(let label):
            // The step's ring acknowledges the click, and its instruction gives way to a tick
            // while Navi looks: otherwise it reads as the thing to do next until the next
            // step's words come. A practice answer isn't ticked, so it doesn't look marked right.
            overlay.stepTaken()
            caption.stepOver(done: label)
        case .looking:
            overlay.clearSteps()
            caption.stepOver(done: nil)
        case .done(let said):
            if said { caption.setKicker("DONE") }
        }
    }

    /// What a step taught, as a quiet note: never over YOUR MOVE, which the stage owns.
    func noteLearned(_ task: String) {
        if case .showing = stage { trace("Learned, but a step is showing: the kicker stays."); return }
        caption.setKicker("NAVI LEARNED · " + task.uppercased())
    }

    // MARK: Wake-ups

    /// What woke the engine to ask whether the screen has moved on.
    public enum Wake: Equatable {
        /// They scrolled the lesson's app, and the scrolling has stopped.
        case scroll
        /// The window the marks are on moved, was resized, closed or minimised, and has settled.
        case window(WindowChange)
        /// A shortcut or Return in the lesson's app.
        case key
        /// Nothing in particular: the slow tick while a step is armed (`Tutor.watchTick`).
        case timer
        /// A click while the step's follow-up is thought out: they're a step ahead.
        case acted

        var text: String {
            switch self {
            case .scroll: return "scrolled"
            case .window(let c): return "window \(c.rawValue)"
            case .key: return "a key"
            case .timer: return "timer"
            case .acted: return "acted again"
            }
        }
    }

    /// A wake-up. The one rule, for a lesson with a step armed: ask the watch, and look again
    /// when the step's spot or the window under it changed; a change elsewhere on the screen
    /// looks only after a key (a shortcut may have done the step somewhere else), never after
    /// a scroll (a map zooming under a toolbar) or the timer (a video beside the app). A
    /// click while Navi thinks after a step is its own evidence: it looks again, once.
    public func woke(_ why: Wake) {
        switch why {
        case .acted:
            guard let a = acting, Date() > (graceUntil ?? .distantPast), lesson != nil else { return }
            trace("They acted again while it was thinking: replacing the request with a fresh look.")
            acting = nil
            lessonWatch?.stopActWatch()
            turn?.cancel()
            advance(a.step, hovered: a.hovered, actedAgain: true, event: a.override)
        case .key:
            // Give the app a moment to show what the key did; only the last key of a run looks.
            keyWake += 1
            let id = keyWake
            wakeTask = Task { @MainActor in
                await self.wait(Tutor.keyWait)
                guard id == self.keyWake else { return }
                await self.lookIfChanged(why)
            }
        default:
            wakeTask = Task { @MainActor in await self.lookIfChanged(why) }
        }
    }

    @MainActor
    func lookIfChanged(_ why: Wake) async {
        guard let s = lesson?.armed, walk?.underway != true, !lessonPaused else { return }   // a menu or list opening is the walk going on
        let armedAt = s.armedAt
        if case .timer = why { wakeTicks += 1 }
        let change = await watch.changed(why: why.text, quiet: why == .timer, scrolled: why == .scroll)
        guard lesson != nil, lesson?.armed?.armedAt == armedAt, !lookPending else { return }   // taken, re-armed or gone meanwhile
        let wasScrolledAway = scrolledAway
        if case .scroll = why { scrolledAway = false }
        if case .timer = why, wakeTicks == 1, !clickedThisStep, change == .stepSpot || change == .window {
            trace("Ring drawn, then its patch changed within 2 s with no click: \"\(s.label)\" (\(change)).")
        }
        let looks: Bool
        switch (why, change) {
        case (_, .nothing): looks = false
        case (.timer, .window): looks = true
        case (.timer, _): looks = false
        case (.scroll, .screen): looks = false
        default: looks = true
        }
        guard looks else {
            switch (why, change) {
            case (.window, .nothing):
                trace("The window settled where it was: the ring for \"\(s.label)\" comes back.")
                redrawRing(s)
            case (.timer, _): break
            case (_, .nothing): trace("\(why.text.capitalized), but \"\(s.label)\" didn't move: keeping the step.")
            default: trace("\(why.text.capitalized): the screen changed elsewhere, not \"\(s.label)\": keeping the step.")
            }
            // They scrolled away and back again: the ring returns where it was.
            if case .scroll = why, wasScrolledAway { redrawRing(s) }
            return
        }
        // Scrolled away with no look left for this step: marks over the wrong lines are worse
        // than none, so the lesson waits on its card (Show me again places it afresh).
        if case .scroll = why, changeLookThisStep || looksThisStep >= Tutor.maxLooks {
            pauseLesson(why: "scrolled away from the step, no look left")
            return
        }
        let event: String
        switch (why, change) {
        case (.window(let c), _): event = Tutor.windowEvent(c.rawValue)
        case (.scroll, _): event = Tutor.scrolledEvent
        case (.key, _): event = Tutor.shortcutEvent(s.label)
        default: event = Tutor.dialogEvent(s.label, window: watch.windowNow?.name ?? "a window")
        }
        if case .timer = why { trace("A window appeared over \"\(s.label)\": \(watch.windowNow?.name ?? "?").", content: true) }
        lookForChange(event, why: why.text)
    }

    /// A look because the screen moved under the step: once per step armed, within the
    /// step's look budget (`Tutor.maxLooks` since it was taken).
    @discardableResult
    func lookForChange(_ event: String, why: String) -> Bool {
        guard !changeLookThisStep, looksThisStep < Tutor.maxLooks else {
            trace("Not looking again (\(why)): this step has had its look.")
            return false
        }
        guard lookAgain(event, why: why) else { return false }
        looksThisStep += 1
        changeLookThisStep = true
        return true
    }

    /// A click elsewhere while a step is armed: judge by the screen, not the click, since
    /// they may have done it another way. The click is the evidence, so no watch is asked:
    /// in the lesson's app it looks again (within the budget). In another app it waits: that
    /// app coming forward pauses the lesson only if it covers the step (`appCameForward`).
    func lookAfterMiss(_ s: Walkthrough.Step, owner: Int32?, at p: CGPoint) {
        let onLessonScreen = (screens.frame(of: s.display) ?? screens.frame(of: screens.screenUnderPointer()))?.contains(p) ?? false
        switch Tutor.reaction(to: .miss, inLessonApp: owner != nil && owner == lessonApp,
                              onLessonScreen: onLessonScreen, paused: lessonPaused, looks: looksThisStep) {
        case .look:
            if lookAgain(Tutor.missEvent(s.label), why: "clicked elsewhere in the app") { looksThisStep += 1; Owl.shared.react(.confused) }
        case .pause: pauseLesson(why: "clicked in another app")
        case .ignore where owner == nil || owner != lessonApp: trace("Clicked in another app: the step waits (switching to it is judged as it comes forward).")
        case .ignore: trace("Clicked elsewhere again: staying on the step (look limit or another display).")
        }
    }

    /// The ring again where it was (the window moved and settled back).
    func redrawRing(_ s: Walkthrough.Step) {
        guard !s.quiz else { return }
        if s.kind == .double {
            overlay.drawTarget(s.center, radius: s.radius, label: s.label, snapped: s.area, verb: "Double-click", on: s.display, delay: 0)
        } else {
            overlay.drawTarget(s.center, radius: s.radius, label: s.label, snapped: s.area, hover: s.kind == .hover, on: s.display, delay: 0)
        }
    }

    /// The slow tick while a step is armed.
    func startWakeTimer() {
        wakeTimer?.invalidate()
        wakeTicks = 0
        wakeTimer = Timer.scheduledTimer(withTimeInterval: Tutor.watchTick, repeats: true) { [weak self] _ in self?.woke(.timer) }
    }

    func stopWakeTimer() {
        wakeTimer?.invalidate()
        wakeTimer = nil
    }

    // MARK: Before anything is drawn

    /// Whether the screen has moved on since the screenshot this reply saw, started as its
    /// first words arrive (so it's known before anything is drawn). Not on the look that
    /// follows a stale reply: that would silence every answer while a video plays.
    func startStaleCheck(_ t: Turn) {
        guard !lookingAfterStale else { return }
        t.staleCheck = Task { @MainActor in await self.watch.changed(why: "the reply's first words") != .nothing }
    }

    /// The reply named a step: before its ring is drawn, the step's own patch is compared too.
    /// A whole-screen check can't see a drop-down list closing under the step (bug B, 2026-10-30).
    /// The look grabbed at the first words serves if it's recent, so the ring waits on no grab.
    func spotCheck(for t: Turn) {
        guard !lookingAfterStale else { return }
        let whole = t.staleCheck
        t.staleCheck = Task { @MainActor in
            if await whole?.value == true { return true }
            return await self.watch.changed(why: "before the ring", reuse: true) != .nothing
        }
    }

    /// Runs the look that follows a stale reply with `lookingAfterStale` set, so the fresh
    /// reply isn't checked again.
    func retryingAfterStale<T>(_ body: () async throws -> T) async rethrows -> T {
        lookingAfterStale = true
        defer { lookingAfterStale = false }
        return try await body()
    }
}

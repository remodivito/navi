import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The screen moving under what's drawn. When the screen moves
/// (a scroll, another app, another Space) the marks are wrong, so clear them and
/// let the answer carry on. A lesson step is re-placed after a scroll and paused
/// after a switch. The shell reports the moves; the engine decides.
extension Tutor.Engine {
    /// Another app came forward. `display` is where its front window is, if known.
    public func appCameForward(pid: Int32, name: String, display: ScreenID?) {
        // A system dialog (a password or permission prompt) isn't them moving on.
        if let id = ui.bundleID(of: pid), Tutor.systemDialogs.contains(id) {
            trace("\(name) came up (a system dialog): carrying on.")
            return
        }
        // Navi opened it: that's the errand landing, not them moving on. The lesson
        // follows them there, and the look after the errand carries on from it.
        if let until = errandUntil, Date() < until {
            trace("\(name) came forward from an errand: carrying on there.")
            if lesson != nil, pid != ownPID { lessonApp = pid; lessonScreen = display ?? lessonScreen }
            return
        }
        // Two apps side by side: a step can point into the other one's window ("click inside
        // Neovim on the right"). That app coming forward is the step, not them leaving: the
        // lesson follows them there. Either the step's ring is on its window (they switched to
        // it), or the step was just taken with a click on its window.
        if lesson != nil, !lessonPaused, pid != ownPID, pid != lessonApp {
            let stepThere = waitingSpot.map { $0.owner == pid } ?? false
            let tookItThere = Date() < (graceUntil ?? .distantPast) && ui.windowOwner(at: screens.pointerLocation()) == pid
            if stepThere || tookItThere {
                trace("\(name) came forward \(stepThere ? "where the step is" : "from the step just taken"): the lesson follows.")
                lessonApp = pid
                lessonScreen = display ?? lessonScreen
                return
            }
        }
        // A lesson waits while they're elsewhere and looks again when they're back.
        // Focus moving to a window beside the step, with the step still in sight, isn't leaving
        // either: nothing moved, so the step waits. Only covering it pauses.
        if lesson != nil, let home = lessonApp {
            let onLessonScreen = display == nil || lessonScreen == nil || display == lessonScreen
            let showing = pid != home && !lessonPaused && onLessonScreen && stepStillShowing(after: pid)
            switch Tutor.reaction(to: .switched, inLessonApp: pid == home, onLessonScreen: onLessonScreen,
                                  paused: lessonPaused, looks: looksThisStep, stepShowing: showing) {
            case .look: lookAgain(pendingLookEvent ?? Tutor.backEvent(stepLabel ?? "the last step"), why: "back in \(name)")
            case .pause: pauseLesson(why: "switched to \(name)")
            case .ignore:
                if showing { trace("Switched to \(name) beside the lesson: the step can still be seen, so it waits.") }
                else if !onLessonScreen { trace("Switched to \(name) on another display: the lesson stays.") }
            }
            return
        }
        guard pid != frontApp()?.pid else { return }
        // An app brought forward where nothing is drawn (another display, or before anything
        // was drawn on this one) doesn't move what's drawn.
        if let display, !showsSomething(on: display) {
            trace("Switched to \(name): nothing drawn on its display, marks stay.")
            return
        }
        if beatsPlaying { stopPlayback("switched to \(name)") }
        screenMoved(reason: "switched to \(name)", pauseLesson: true)
    }

    /// The Space changed. During a lesson: give a full-screen switch a moment, then
    /// see where they are.
    public func spaceChanged() {
        if let until = errandUntil, Date() < until { return }   // the errand's page or app opened in its own Space
        if lesson != nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in
                guard let self, self.lesson != nil, !self.lookPending else { return }
                let front = self.ui.frontmostPID()
                switch Tutor.reaction(to: .space, inLessonApp: front != nil && front == self.lessonApp, onLessonScreen: true,
                                      paused: self.lessonPaused, looks: self.looksThisStep) {
                case .look: self.lookAgain(Tutor.spaceEvent(self.stepLabel ?? "the last step"), why: "Space changed")
                case .pause: self.pauseLesson(why: "Space changed")
                case .ignore: break
                }
            }
            return
        }
        if beatsPlaying { stopPlayback("Space changed") }
        screenMoved(reason: "Space changed", pauseLesson: true)
    }

    /// The user scrolled by `amount` points. `anyWindow`: it counts wherever the
    /// pointer is (otherwise only scrolling the app the answer is about moves the drawing).
    public func scrolled(_ amount: CGFloat, anyWindow: Bool = false) {
        if let step = scrollStep {
            guard Date() < step.until else {
                scrollStep = nil
                trace("Scroll step: no scroll in time; waiting for them to ask.")
                return
            }
            // Only scrolling the lesson's app counts, not a chat beside it.
            if !anyWindow, let pid = lessonApp, ui.windowOwner(at: screens.pointerLocation()) != pid { return }
            scrolledBy += abs(amount)
            guard scrolledBy >= Tutor.scrollCounts else { return }
            // Once the scrolling pauses, read the screen for what they're scrolling to.
            if scrollStarted == nil { scrollStarted = Date() }
            rePlaceWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.rePlaceWork = nil; self?.scrollPaused() }
            rePlaceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + Tutor.scrollPause, execute: work)
            return
        }
        guard overlay.hasDrawings || lesson?.armed != nil || rePlaceWork != nil else { return }
        scrolledBy += amount
        guard scrolledBy > 12 else { return }
        // Scrolling a chat or a page in another window beside the app doesn't move what was drawn.
        // (The app the answer is about, or the one in front now: they may have moved to the
        // app beside it since asking, and its marks are over what they're scrolling.)
        if !anyWindow, let pid = frontApp()?.pid {
            let under = ui.windowOwner(at: screens.pointerLocation())
            if under != pid, under == nil || under != ui.frontmostPID() {
                scrolledBy = 0
                return
            }
        }
        if lesson?.armed != nil {
            scrollPeek()
            // Once the scrolling stops, look: only if the step itself moved (a page, not a
            // map zooming under a toolbar) is it re-placed.
            rePlaceWork?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.checkStepAfterScroll() }
            rePlaceWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
            return
        } else if rePlaceWork == nil {
            screenMoved(reason: "scrolled", pauseLesson: false)
            scrolledBy = 0
            return
        }
        rePlaceWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rePlaceStep() }
        rePlaceWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: work)
    }

    /// They're scrolling with a step armed. As soon as what's under the step has moved, its
    /// ring and the marks go, rather than sit over the wrong lines until the scrolling stops
    /// (2026-11-20: highlights on lines of code staying put while the code scrolled). Looked
    /// at a few times a second until then; the look once the scrolling stops re-places the step.
    func scrollPeek() {
        guard !scrolledAway, let s = lesson?.armed, !lessonPaused, walk?.underway != true else { return }
        if let at = scrollPeekAt, Date().timeIntervalSince(at) < 0.2 { return }
        scrollPeekAt = Date()
        let armedAt = s.armedAt
        scrollPeekTask = Task { @MainActor in
            let change = await self.watch.changed(why: "scrolling", quiet: true, scrolled: true)
            guard change == .stepSpot, !self.scrolledAway, self.lesson?.armed?.armedAt == armedAt, !self.lookPending else { return }
            trace("Scrolling moved what's under \"\(s.label)\": its ring and the marks go until it stops.", content: true)
            self.scrolledAway = true
            self.overlay.clearSteps()
            self.overlay.fadeDrawings()
        }
    }

    /// A key was pressed in `pid` (only when and where, never which key). Keys scroll too
    /// (Ctrl-d, j and k, Page Down) and there's no scroll event to hear, so with marks up Navi
    /// looks a moment later at whether what they're on has moved (2026-11-20: highlights left
    /// over the wrong lines of code). One look at a time; keys meanwhile ask for one more.
    public func keySeen(pid: Int32?) {
        guard let pid, pid != ownPID, !lessonPaused, overlay.hasDrawings || lesson?.armed != nil else { return }
        marksKeyPid = pid
        guard marksLook == nil else { marksKeyAgain = true; return }
        startMarksLook(after: Tutor.marksLookDelay)
    }

    func startMarksLook(after delay: TimeInterval) {
        marksKeyAgain = false
        marksLook = Task { @MainActor in
            await self.wait(delay)
            let moved = await self.marksMovedByKeys()
            self.marksLook = nil
            if !moved, self.marksKeyAgain { self.startMarksLook(after: Tutor.marksLookGap) }
        }
    }

    /// Looks at the screen under the marks after a key; true if they had to go.
    @MainActor
    func marksMovedByKeys() async -> Bool {
        guard !lessonPaused, !lookPending, walk?.underway != true else { return false }
        var marks = overlay.markAreas
        if let s = lesson?.armed, !s.quiz { marks.append(s.ring) }
        // Only keys in the app the marks are on: typing in a chat beside it scrolls nothing here.
        guard !marks.isEmpty, let pid = marksKeyPid,
              marks.contains(where: { ui.windowOwner(at: CGPoint(x: $0.midX, y: $0.midY)) == pid }) else { return false }
        let armedAt = lesson?.armed?.armedAt
        guard let r = await watch.marksShift(marks), r.shift != .same else { return false }
        guard lesson?.armed?.armedAt == armedAt, !lookPending, !lessonPaused else { return false }
        let what: String
        if case .scrolled(let by) = r.shift { what = "scrolled \(Int(abs(by).rounded())) pt \(by > 0 ? "up" : "down")" } else { what = "changed" }
        trace(String(format: "Keys moved what the marks are on (%@; still %.1f, moved %.1f).", what, r.still, r.moved))
        guard lesson?.armed != nil else {
            // A plain answer, or a typing or scroll step: the marks go and the words carry on.
            screenMoved(reason: "keys \(what) the screen under the marks", pauseLesson: false)
            return true
        }
        // A click step: its ring and the marks go now, and it's placed afresh by a look; with
        // no look left for it, the lesson waits on its card rather than mark the wrong place.
        overlay.clearSteps()
        overlay.fadeDrawings()
        if changeLookThisStep || looksThisStep >= Tutor.maxLooks {
            pauseLesson(why: "keys scrolled away from the step, no look left")
        } else {
            lookForChange(Tutor.scrolledEvent, why: "keys scrolled the step away")
        }
        return true
    }

    /// The scrolling has stopped: only if the step itself moved is it re-placed (`woke`).
    func checkStepAfterScroll() {
        rePlaceWork = nil
        scrolledBy = 0
        guard lesson?.armed != nil else { return }
        woke(.scroll)
    }

    /// After a scroll during a lesson: a fresh look, and the same step at its new place.
    func rePlaceStep() {
        rePlaceWork = nil
        scrolledBy = 0
        lookAgain(Tutor.scrolledEvent, why: "scrolled")
    }

    /// How the marked window changed.
    public enum WindowChange: String { case moved, resized, closed, minimised }

    /// The window the marks are on moved, was resized, closed or minimised: the marks are
    /// in the wrong place. A lesson's ring goes at once and, once the window has settled,
    /// the watch says whether to look again (`woke`); otherwise the marks go and the words carry on.
    public func windowChanged(_ change: WindowChange) {
        guard overlay.hasDrawings || lesson?.armed != nil else { return }
        if lesson?.armed != nil, !lessonPaused {
            overlay.clearSteps()
            overlay.fadeDrawings()
            windowWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.lesson != nil else { return }
                self.windowWork = nil
                self.woke(.window(change))
            }
            windowWork = work
            // A drag sends a stream of moves: look once it has stopped.
            DispatchQueue.main.asyncAfter(deadline: .now() + (change == .moved || change == .resized ? 0.6 : 0.2), execute: work)
            return
        }
        screenMoved(reason: "window \(change.rawValue)", pauseLesson: false)
    }

    /// The screen moved under the drawing: put the marks away (the words carry on).
    func screenMoved(reason: String, pauseLesson: Bool) {
        guard overlay.hasDrawings || lesson?.armed != nil else { return }
        trace("Clearing marks, the words carry on (\(reason)).")
        if pauseLesson, lesson?.armed != nil {
            disarmStep()   // the lesson waits for "continue"
            overlay.clearSteps()
        }
        overlay.fadeDrawings()
        light.comeBack()
    }

    /// Whether marks or a lesson step are on `screen`.
    /// The step's spot while a step waits on them: a click step's ring, or a typing or scroll
    /// step's highlight.
    var waitingSpot: (at: CGPoint, owner: Int32?)? {
        lesson?.armed != nil || typeStep != nil || scrollStep != nil ? stepSpot : nil
    }

    /// `pid` has come forward on the lesson's display: can the step still be seen? Its spot
    /// is still on the window it was given on (or, with no owner known there, not under the
    /// app that came forward); with no spot, the lesson's app still shows a window.
    func stepStillShowing(after pid: Int32) -> Bool {
        if let spot = waitingSpot {
            let now = ui.windowOwner(at: spot.at)
            return spot.owner.map { now == $0 } ?? (now != pid)
        }
        guard let home = lessonApp else { return false }
        return ui.showing(home, on: lessonScreen ?? screens.screenUnderPointer()) ?? false
    }

    func showsSomething(on screen: ScreenID) -> Bool {
        lesson?.armed?.display == screen || overlay.hasDrawings(on: screen)
    }
}

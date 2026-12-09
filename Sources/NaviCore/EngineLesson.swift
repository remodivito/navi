import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

extension Prompt {
    /// One turn's content from any shell's screenshots.
    public static func turn(shots: [any Shell.Screenshot], context: String?, gesture: String?, message: String,
                            extras: [String] = []) -> [[String: Any]] {
        let screens = shots.compactMap { shot in
            shot.jpeg().map { Screen(index: shot.index, hasCursor: shot.hasCursor, width: Int(shot.pixelSize.width),
                                     height: Int(shot.pixelSize.height), jpeg: $0) }
        }
        return turn(screens: screens, displays: shots.count, context: context, gesture: gesture, message: message, extras: extras)
    }
}

/// The engine's half of a turn and of a lesson: running a turn end to end, arming
/// steps, judging clicks, looking again, pausing and ending. The shell watches
/// (clicks, keys, windows, scrolls) and reports here; the engine decides.
extension Tutor.Engine {
    var ownPID: Int32 { ProcessInfo.processInfo.processIdentifier }

    /// Starts a new generation: anything still running for an older one goes quiet.
    @discardableResult
    public func bump() -> Int {
        currentGeneration += 1
        return currentGeneration
    }

    // MARK: A whole turn

    /// Sends one turn and plays the reply as beats while it streams in, then takes the
    /// lesson's next move: arm the step, pause for work the app can't see, or finish.
    @MainActor
    public func runTurn(_ content: [[String: Any]], shots: [any Shell.Screenshot], goal: String, anchor: CGPoint, gen: Int,
                        explain: Bool = false, kind: Conversation.Kind = .lessonStep, asked: String? = nil,
                        learns: Bool = false, site: String? = nil) async throws {
        askedInFlight = asked
        quietForReply = false
        earlyTarget = nil
        stopWalk()   // a new turn ends any walk; this reply may start its own as its step is named
        // A new question puts away an offer still waiting (its answer will never come);
        // a lesson's own follow-up turns leave it be.
        if case .question = kind { actions?.cancelOffer() }
        actExpiry?.cancel()
        opened = []
        // A new question starts afresh: an offer left unanswered no longer holds the next one back.
        // The note card stays while it's answered, so a follow-up can change the sketch on it
        // (its parts went with the question); it goes once the answer draws nothing on it. What a
        // sketch drew on the screen goes now: the screen has moved on.
        if case .question = kind { downloadPending = false }
        noteCard?.clearScreen()
        // A pause still waiting for "go on" is let go: that reply has been moved on from.
        if waitingOnNote {
            waitingOnNote = false
            noteCard?.finishNow()
        }
        scrollStep = nil
        scrollSeeking = nil
        scrollStarted = nil
        typeStep = nil
        typedWork?.cancel()
        typeWantsReturn = false
        stepSpot = nil
        enter(.thinking)
        overlay.clearAll()
        host?.showWorking("Looking…", at: anchor)
        Owl.shared.set(.thinking)
        light.set(.thinking)
        host?.prepareTurn()

        stepReply = ""
        // A question may pick up a kept lesson: as soon as the reply says so, it's that lesson again.
        if case .question = kind, lesson == nil { onPartial = { [weak self] in self?.adoptBookmark(from: $0) } } else { onPartial = nil }
        onEarlyStep = { [weak self] partial in self?.stepReply = partial; self?.armEarly(partial, shots: shots, goal: goal) }
        onReply = { [weak self] reply in
            guard let self else { return }
            self.stepReply = reply
            if case .question = kind { self.adoptBookmark(from: reply) }
            self.armEarly(reply, shots: shots, goal: goal)
            self.settleKind(reply)
            // Things to keep (a command to copy, a note, a reminder) are kept as the reply lands,
            // only on a turn the user asked, and a note or reminder only when they asked for one.
            for k in TagParser.parse(reply).keeps {
                guard Tutor.mayKeep(k, asked: asked) else {
                    trace("Not kept (\(k.kind.rawValue)): \(asked == nil ? "Navi's own follow-up turn" : "the user didn't ask for one")")
                    continue
                }
                self.actions?.keep(k) { [weak self] said, problem in
                    if let said {
                        trace("Kept (\(k.kind.rawValue)): \(said)", content: true)
                        if k.kind == .copy { self?.caption.setKicker(k.copiedKicker) }
                    } else { trace("Couldn't keep (\(k.kind.rawValue)): \(problem ?? "?")") }
                }
            }
            var inLesson = self.lesson != nil
            if case .lessonStep = kind { inLesson = true }
            // A declared typing or scroll step is a lesson's step, as a click step is, also in a
            // question's first reply ("press Esc, then type 7k" in Neovim wasn't armed, so Esc
            // stayed Navi's and stopped everything).
            if TagParser.act(reply) != nil { inLesson = true }
            self.armActEarly(reply, inLesson: inLesson, goal: goal, shots: shots)
            self.practiceMoves.note(reply)
            if case .question(let q) = kind {
                self.keepTopic(reply, question: true)
                self.noteRepeat(q)
            } else {
                self.keepTopic(reply, question: false)
            }
            if let tone = TagParser.mood(reply) { Owl.shared.tone(tone) }
            if learns { self.learn(from: reply, host: site) }
        }
        guard let played = try await playTurn(content, shots: shots, anchor: anchor, gen: gen, explain: explain,
                                              kind: kind) else { return }
        let shown = played.shown
        var step = played.step
        // In a lesson, "click …" marked with a POINT is a step all the same: arm it, so the
        // click moves things on instead of waiting on the card.
        if step == nil, lesson != nil, Tutor.asksToClick(shown),
           case .point(let p, let label, let n)? = TagParser.parse(played.reply).annotations.last(where: { if case .point = $0 { return true }; return false }) {
            let shot = Self.shot(n, in: shots)
            let asked = shot.global(Tutor.clamp(p, in: shot.pixelSize))
            let place = await drawTargetQuickly(asked, radius: Walkthrough.Step.radius(image: 74, scale: shot.scale), label: label, kind: .click, on: shot.screenID)
            trace("A click marked with POINT: armed as a step.")
            step = Walkthrough.Step(center: place.center, radius: place.radius, label: label ?? "the target", hover: false,
                                    display: shot.screenID, sentence: shown, armedAt: Date())
        }

        // A menu path with nothing drawn ("Open the View menu and choose Toggle Panel Visibility"):
        // Navi walks it, ringing each item as its menu opens.
        if step == nil, let menus, let item = MenuKeys.path(namedIn: shown, in: menus) {
            step = await startMenuWalk(item, sentence: shown)
        }

        light.set(.idle)
        let parsed = TagParser.parse(played.reply)
        // A question answered without the note: the sketch from before has done its work.
        if case .question = kind, !parsed.annotations.contains(where: \.isSketch) { noteCard?.hide() }
        var inLesson = lesson != nil
        if case .lessonStep = kind { inLesson = true }
        if TagParser.act(played.reply) != nil { inLesson = true }   // a declared typing or scroll step (see armActEarly)
        let next = Tutor.afterAnswer(hasStep: step != nil, stepsLeft: lesson?.stepsLeft ?? Walkthrough.maxSteps,
                                     drew: parsed.annotations.contains { !$0.isAction }, said: shown, inLesson: inLesson,
                                     done: TagParser.done(played.reply), act: TagParser.act(played.reply))
        // A step's instruction stays until it's taken: they'll move towards it.
        caption.answerDone(holdUntilStep: next == .armStep || next == .waitForScroll || next == .waitForTyping)
        beatsPlaying = false
        host?.answerShown(played, shots: shots, anchor: anchor)
        // It ended on a practice question to answer in words: the answer line opens for it,
        // and the question stays up while they think and type. A hint doesn't end the
        // question, so the line opens again after it, TRY tag or not.
        let hintOnOpen = practiceOpen && asked.map(Tutor.asksForHint) == true
        // A last line asking them something without its [TRY] tag ("Why would that make them
        // collide?", 2026-11-05) still gets somewhere to answer.
        let last = TagParser.beats(played.reply).last
        let answerWanted = step == nil && (last?.practice == true || hintOnOpen || last.map { Tutor.endsOnQuestion($0.text) } == true)
        practiceOpen = answerWanted
        if answerWanted { caption.takeAnswer(); trace("Practice: the answer line is open.") } else { caption.restLine() }

        // The lesson: arm the step, keep a paused lesson for "continue", or finish.
        switch next {
        case .armStep:
            guard let step else { break }
            if lesson == nil { lesson = Walkthrough(goal: goal) }
            // Usually armed already, the moment the reply named it: now it has its sentence
            // and its snapped place, so it's refined, not armed twice. A list walk already past
            // its control (the list is open, its item ringed) keeps the item armed: only the
            // control it goes back to is updated (re-arming it put the ring back on the closed
            // drop-down while they chose, in the 4 Nov take).
            if let w = walk, w.depth > 0, case .list(let control, let item) = w.route, control.label == step.label {
                var s = step
                s.armedAt = control.armedAt
                walk?.route = .list(control: s, item: item)
            } else if let early = lesson?.armed, !step.quiz, early.label == step.label { refine(step) } else { arm(step) }
            // A drop-down to open and the item to pick from it ("Open the Renderer list and
            // choose Graduated"): the walk goes on from the control's ring, with no look between.
            if walk == nil, let armed = lesson?.armed, let item = TagParser.pick(played.reply) ?? Tutor.listPick(in: shown) {
                startListWalk(from: armed, item: item)
            }
            if !step.quiz, let armed = lesson?.armed { light.fly(to: armed.center, clear: armed.radius) }   // waits beside the step until it's taken
            // Say plainly that it's their move, and what it is.
            if walk != nil {
                enter(.showing(.walk(kicker: walkKicker)))
                followWalk()
            } else {
                enter(.showing(step.quiz ? .quiz : Self.move(for: step)))
            }
        case .waitForContinue:
            // A manual-work step: pause the lesson until they say "continue".
            if lesson == nil { lesson = Walkthrough(goal: goal) }
            lesson?.record("Was shown a manual step: \(shown.prefix(120))")
            trace("Lesson paused for \"continue\".")
            // Instead of having to say "continue": the card offers "I did it".
            if let pid = frontApp()?.pid, pid != ownPID { lessonApp = pid }
            showPause(kicker: "When you're ready", text: shown, on: screens.screenUnderPointer())
        case .waitForScroll:
            // Their move is a scroll: it moves on when they scroll the app, so no "continue".
            // Only for a while: reading-scrolls later don't count.
            if lesson == nil { lesson = Walkthrough(goal: goal) }
            if let pid = frontApp()?.pid, pid != ownPID { lessonApp = pid }
            let display = scrollStep?.display ?? screens.screenUnderPointer()
            lessonScreen = display
            // Usually armed already, when the reply arrived; the window runs from now.
            scrollStep = (Date().addingTimeInterval(Tutor.scrollWindow), display)
            if scrollSeeking == nil { scrollSeeking = Tutor.scrollTarget(shown) }
            expireAct(after: Tutor.scrollWindow, text: shown, display: display)
            host?.setEscape(true)
            enter(.showing(.scroll(to: scrollSeeking, keepGoing: false)))
            trace("Scroll step: waiting up to \(Int(Tutor.scrollWindow))s for a scroll.")
        case .waitForTyping:
            // Their move is typing: once they've typed in the lesson's app and paused, look again.
            if lesson == nil { lesson = Walkthrough(goal: goal) }
            if let pid = frontApp()?.pid, pid != ownPID { lessonApp = pid }
            let display = typeStep?.display ?? screens.screenUnderPointer()
            lessonScreen = display
            // Not armed as the reply arrived: what Navi has seen of this step starts here.
            if typeStep == nil { (typeKeys, typeReturns, typeEndedOnReturn, typeAsked) = (0, 0, false, nil) }
            if typeAsked == nil {
                var place: String?
                if case .type(let p)? = TagParser.act(played.reply) { place = p }
                typeAsked = (place, Tutor.typingAsk(shown))
            }
            typeStep = (Date().addingTimeInterval(Tutor.scrollWindow * 2), display)
            typeWantsReturn = typeWantsReturn || Tutor.asksForReturn(shown)
            expireAct(after: Tutor.scrollWindow * 2, text: shown, display: display)
            host?.setEscape(true)
            enter(.showing(.type))
            trace("Typing step: waiting for them to type.")
        case .finish where !opened.isEmpty && errandLooks < Tutor.errandChain:
            break   // it opened something to carry on from: the look below continues the lesson
        case .finish:
            if let l = lesson {
                trace("Lesson finished.")
                if Tutor.celebrates(stepsTaken: l.stepsTaken) { Owl.shared.react(.celebrate, for: 2.2) }
            }
            // Finished with [DONE]: say so, and let what it marked to show the change go after
            // a moment rather than staying up like a new step.
            let said = TagParser.done(played.reply)
            endLesson(clear: false, finished: true, said: said)
            if said {
                let g = currentGeneration
                Task { @MainActor in
                    await self.wait(Tutor.doneMarksLast)
                    guard self.currentGeneration == g, self.lesson == nil else { return }
                    trace("Done: the finishing marks go.")
                    self.overlay.clearAll()
                }
            }
        case .carryOn:
            // Past the step limit a reply that still gives a step can't be armed: the lesson
            // ends here rather than hanging on a ring nothing answers; its marks stay as an answer.
            if step != nil, lesson != nil {
                trace("A step past the limit: ending the lesson.")
                endLesson(clear: false)
            } else {
                enter(.done(said: false))
            }
        }
        // The lesson's plan and name, for the pill and for keeping it if it's put down.
        if let l = lesson {
            if let o = TagParser.outline(played.reply) { l.outline = o }
            if let topic { l.title = topic }
        }
        host?.turnFinished(played, answerWanted: answerWanted, gen: gen)
        // It opened a page or file and stopped there: look at what opened and carry on.
        if !opened.isEmpty, step == nil, next != .waitForScroll, next != .waitForTyping, next != .waitForContinue {
            let things = opened
            opened = []
            carryOn(Tutor.openedEvent(things))
        }
    }

    /// A step can be clicked as soon as the reply arrives, not only once the
    /// sentences before it have been read: someone who knows where it is
    /// shouldn't have to wait (a quick click used to go unnoticed).
    func armEarly(_ reply: String, shots: [any Shell.Screenshot], goal: String) {
        guard (lesson?.stepsLeft ?? Walkthrough.maxSteps) > 0, lesson?.armed == nil else { return }
        for a in TagParser.parse(reply).annotations {
            let p: CGPoint, r: CGFloat, label: String?, hover: Bool, size: CGSize?
            switch a {
            case .target(let pp, let rr, let l, _, let s, _): (p, r, label, hover, size) = (pp, rr, l, false, s)
            case .hover(let pp, let rr, let l, _, let s): (p, r, label, hover, size) = (pp, rr, l, true, s)
            default: continue
            }
            let kind = Tutor.stepKind(a, hover: hover, reply: reply)   // decided once, here
            let shot = Self.shot(a.screen, in: shots)
            let box = Self.box(p, size, in: shot)
            var step = Walkthrough.Step(center: shot.global(Tutor.clamp(p, in: shot.pixelSize)), radius: Walkthrough.Step.radius(image: r, scale: shot.scale),
                                        label: label ?? "the next step", hover: hover, display: shot.screenID, sentence: "", armedAt: Date(), kind: kind)
            // Claude's box counts until the app names a control there.
            if let box { step.area = Tutor.boxReach(box) }
            if lesson == nil { lesson = Walkthrough(goal: goal) }
            arm(step)
            trace("Armed early: \"\(step.label)\" can be clicked before its sentence is read.")
            // Their move is said now, not once the sentence has been read (a quick click is
            // theirs to make, and "LOOKING…" mustn't outlive the step it looked for). A
            // drop-down with its item named starts its walk here, for the same reason.
            if let item = TagParser.pick(reply) { startListWalk(from: step, item: item) }
            enter(.showing(walk != nil ? .walk(kicker: walkKicker) : step.quiz ? .quiz : Self.move(for: step)))
            if walk != nil { followWalk() }
            // Before its ring goes up: has the step's own spot changed since the screenshot?
            let turn = turnInFlight
            if let turn { spotCheck(for: turn) }
            // And drawn at once, not when its sentence comes round: the ring is up as soon
            // as the reply names it (the light still goes there at its beat).
            earlyTarget = step.center
            earlyDraw = Task { @MainActor in
                if await turn?.isStale() == true { return }   // they've moved on: the fresh look draws its own
                guard self.lesson?.armed?.center == step.center, self.earlyTarget == step.center else { return }
                self.overlay.setInk(nil, letters: [:], on: step.display)
                let place = await self.drawTargetQuickly(step.center, radius: step.radius, label: label, kind: step.kind, on: step.display, box: box)
                // The app named a control that fits: clicks are judged by it, not the box.
                if let box, let outline = place.outline, self.lesson?.armed?.center == step.center {
                    self.settleArea(Tutor.boxReach(outline, exact: outline != box))
                }
            }
            return
        }
    }

    /// The armed step's click area, now that its ring has found the control: the step's, and
    /// a list walk's copy of it while the list is still to open (the walk took it from Claude's
    /// box, half a field low in the 4 Nov takes, and so took Size, flush under the real
    /// drop-down, for the drop-down itself).
    func settleArea(_ area: CGRect) {
        lesson?.armed?.area = area
        if let w = walk, w.depth == 0, case .list(var control, let item) = w.route, control.label == lesson?.armed?.label {
            control.area = area
            walk?.route = .list(control: control, item: item)
        }
    }

    /// The whole reply is in, after its step was armed from the tag alone: a click its words
    /// tell them to double-click becomes one, ring and kicker too (they arrive just after the
    /// tag, and a learner clicking at once got a single click that opened nothing).
    func settleKind(_ reply: String) {
        guard var s = lesson?.armed, s.kind == .click, walk == nil, !s.quiz else { return }
        let a = TagParser.parse(reply).annotations.first {
            if case .target(_, _, let label, _, _, _) = $0 { return label == s.label }
            return false
        }
        guard let a, Tutor.stepKind(a, hover: false, reply: reply) == .double else { return }
        s.kind = .double
        lesson?.armed = s
        overlay.clearSteps()
        redrawRing(s)
        enter(.showing(Self.move(for: s)))
        trace("The words say double-click: \"\(s.label)\" is a double-click.")
    }

    // MARK: Steps

    public func arm(_ step: Walkthrough.Step) {
        Owl.shared.set(.pointing)
        disarmStep()
        // A click step replaces any scroll or typing step from the same reply.
        scrollStep = nil
        typeStep = nil
        actExpiry?.cancel()
        lesson?.armed = step
        scrolledAway = false
        host?.setEscape(true)
        hoverRest = Walkthrough.HoverRest()
        expiry = Timer.scheduledTimer(withTimeInterval: Walkthrough.idleLimit, repeats: false) { [weak self] _ in self?.endLesson(clear: true) }
        if let app = frontApp(), app.pid != ownPID { lessonApp = app.pid; lesson?.app = app }
        lessonScreen = step.display
        stepSpot = (step.center, ui.windowOwner(at: step.center))
        stepLabel = step.label
        lessonWatch?.watch(step)
        watch.follow(step)
        startWakeTimer()
        // The words sit beside the ring. Not for a practice question (that would point at the
        // answer) or a menu walk (the ring moves with every menu that opens).
        caption.pin(to: step.quiz || walk != nil ? nil : step.ring)
        trace("Armed \(step.quiz ? "QUIZ" : step.hover ? "HOVER" : "TARGET") \"\(step.label)\" r=\(Int(step.radius))pt (step \((lesson?.stepsTaken ?? 0) + 1))", content: true)
    }

    /// The step armed early, now with its sentence and the place the app snapped it to:
    /// updated in place rather than armed again, so the words beside it aren't placed twice
    /// and its clock keeps running. Only a ring that has really moved re-places the words.
    func refine(_ step: Walkthrough.Step) {
        guard let early = lesson?.armed else { return arm(step) }
        var s = step
        s.armedAt = early.armedAt
        lesson?.armed = s
        stepLabel = s.label
        stepSpot = (s.center, ui.windowOwner(at: s.center))
        // A list walk from this step goes on from the refined control.
        if case .list(_, let item)? = walk?.route, walk?.depth == 0 { walk?.route = .list(control: s, item: item) }
        lessonWatch?.watch(s)
        watch.follow(s)
        let moved = hypot(s.ring.midX - early.ring.midX, s.ring.midY - early.ring.midY)
        if moved > 24 || abs(s.ring.width - early.ring.width) > max(24, early.ring.width / 2) {
            caption.pin(to: s.quiz || walk != nil ? nil : s.ring)
        }
        trace("Refined \(s.kind.rawValue) step \"\(s.label)\" r=\(Int(s.radius))pt (moved \(Int(moved))pt)", content: true)
    }

    /// A click anywhere while a step is armed.
    public func stepClicked(at p: CGPoint, clicks: Int = 1) {
        guard let s = lesson?.armed else { return }
        clickedThisStep = true
        // Walking a menu or a list: opening each one on the way is theirs to do, and what's
        // open is followed as they go (`followWalk`). Only the last item takes the step, and
        // a click elsewhere while something is open is them closing it.
        if let w = walk {
            let hit = s.judge(click: p, graceUntil: nil) == .hit
            if hit, w.depth == w.last {
                trace("\(w.name): chose \"\(s.label)\".")
                stopWalk()
                advance(s, hovered: false)
                return
            }
            if hit, w.isList, w.depth == 0 { listOpened() }
            if hit || w.depth > 0 { return }
        }
        // A double-click step: the first click only selects, so wait for the double-click.
        if clicks < 2, s.kind == .double, s.judge(click: p, graceUntil: nil) == .hit {
            trace("A single click on a double-click step: waiting for the double-click.")
            enter(.showing(.secondClick(s.label)))
            return
        }
        let owner = ui.windowOwner(at: p)
        trace("Click at \(Int(p.x)),\(Int(p.y)) on pid \(owner.map { String($0) } ?? "none") (lesson app \(lessonApp.map { String($0) } ?? "none")) with \"\(s.label)\" armed", content: true)
        switch s.judge(click: p, graceUntil: graceUntil) {
        case .hit where s.quiz: advance(s, hovered: false, quiz: true)
        case .miss where s.quiz: advance(s, hovered: false, quiz: false)
        case .hit:
            // The step was in another app's window (a question asked from one app about the
            // one beside it): the lesson is there now, so its Space or window changing is the
            // lesson moving on, not them leaving.
            if let owner, owner != ownPID, owner != lessonApp, ui.frontmostPID() == owner {
                trace("The step was taken in another app's window: the lesson follows there.")
                lessonApp = owner
            }
            advance(s, hovered: false)
        case .ignore: break
        case .miss: lookAfterMiss(s, owner: owner, at: p)
        case .expired:
            trace("Step expired: ending the lesson.")
            endLesson(clear: true)
        }
    }

    /// Where the pointer is, sampled while a HOVER step is armed.
    public func hoverSample(at p: CGPoint) {
        guard let s = lesson?.armed, s.hover else { return }
        if hoverRest.sample(p, on: s) { advance(s, hovered: true) }
    }

    /// `quiz`: the answer to a practice question ([QUIZ]), right (true) or not (false).
    public func advance(_ s: Walkthrough.Step, hovered: Bool, actedAgain: Bool = false, quiz: Bool? = nil, event override: String? = nil,
                        log: String? = nil) {
        guard let lesson else { return }
        if !actedAgain {
            errandLooks = 0   // a step taken: errands may chain again
            trace("Step taken: \(hovered ? "hovered" : "clicked") \"\(s.label)\"\(quiz.map { $0 ? " (right answer)" : " (not the answer)" } ?? "")", content: true)
            disarmStep()
            stopWalk()   // taken, or handed over to this look: the walk is done with
            noteCard?.finishNow()   // they've moved on: what the sketch still had to draw, drawn now
            noteCard?.stepTaken(s.label)   // a before_after's "after" looks again
            looksThisStep = 0
            errandLooks = 0   // they've taken a step by hand: errands may chain again from here
            Owl.shared.react(quiz == false ? .confused : .happy)
            graceUntil = Date().addingTimeInterval(1.4)
            // A typing step brings its own line: what was asked and what Navi saw, not a click on a placeholder.
            lesson.record(log ?? Tutor.stepLog(s.label, hovered: hovered, quiz: quiz))
        }
        // Taken: the ring acknowledges it and the instruction is ticked; acting again is a fresh look.
        enter(actedAgain ? .looking : .taken(quiz != nil ? nil : s.label))
        let anchor = screens.pointerLocation()
        host?.showWorking("Got it…", at: anchor)
        light.set(.thinking)
        let gen = bump()
        let bundle = lessonApp.flatMap { ui.bundleID(of: $0) }
        turn?.cancel()   // whatever was still being worked out is superseded by this
        enter(.thinking)
        // While the follow-up is worked out, a further click means the screen has moved
        // on: the request in flight is replaced with a fresh look (once per step).
        if !actedAgain {
            acting = (s, hovered, override)
            lessonWatch?.watchForActing { [weak self] in self?.woke(.acted) }
        }
        turn = Task { @MainActor in
            do {
                // Wait for the screen to settle and, in a browser, for the page to finish loading.
                // A slow app gets longer: up to 10 s, starting longer if it was slow last time.
                var t0 = Date()
                // A double-click opens something (a file, a disk image) that can take a moment to appear.
                if s.kind == .double { try await Task.sleep(nanoseconds: 800_000_000) }
                let first = Tutor.settleTimeout(remembered: bundle.flatMap { self.slowSettles[$0] })
                if !(await self.screens.waitForSettle(s.display, timeout: first)), !Task.isCancelled, first < Tutor.settleMost {
                    trace(String(format: "Still changing after %.0fs: waiting up to %.0fs.", first, Tutor.settleMost))
                    Owl.shared.set(.thinking)
                    _ = await self.screens.waitForSettle(s.display, timeout: Tutor.settleMost - Date().timeIntervalSince(t0))
                }
                let settled = Date().timeIntervalSince(t0)
                if let bundle, !Task.isCancelled { self.slowSettles[bundle] = Tutor.rememberedSettle(took: settled) }
                self.host?.refreshFrontApp()
                t0 = Date()
                if let app = self.frontApp(), self.ui.isBrowser(app) {
                    let deadline = Date().addingTimeInterval(10)
                    var loaded = false
                    while Date() < deadline, await self.ui.pageLoading(pid: app.pid) {
                        loaded = true
                        try await Task.sleep(nanoseconds: 300_000_000)
                    }
                    if loaded { _ = await self.screens.waitForSettle(s.display, timeout: 2) }
                }
                let loading = Date().timeIntervalSince(t0)
                guard gen == self.generation() else { return }
                t0 = Date()
                let shots = try await self.captureScreens()
                let captured = Date().timeIntervalSince(t0)
                t0 = Date()
                let (context, host) = await self.readContext()
                trace(String(format: "Step prep: settle %.2fs, page load %.2fs, capture %.2fs, context %.2fs",
                             settled, loading, captured, Date().timeIntervalSince(t0)))
                var event = override ?? quiz.map { Tutor.quizEvent(s.label, right: $0) } ?? Tutor.stepEvent(s.label, hovered: hovered, step: lesson.stepsTaken)
                if actedAgain { event += Tutor.actedAgainNote }
                // A target they clicked or rested on: this look can see whether it worked, so it may teach a skill.
                let learns = override == nil && quiz == nil
                let content = Prompt.turn(shots: shots, context: context, gesture: nil, message: lesson.message(event: event, learn: learns),
                                          extras: self.extras(host: host))
                try await self.runTurn(content, shots: shots, goal: lesson.goal, anchor: anchor, gen: gen, learns: learns, site: host)
            } catch is CancellationError {
            } catch {
                if gen == self.generation() { self.turnFailed(error, at: anchor) }
            }
        }
    }

    /// A lesson's look went wrong: say so. A look refused for a password field leaves the
    /// lesson on its card, so "I did it" carries it on once the field is done with.
    func turnFailed(_ error: Error, at anchor: CGPoint) {
        enter(.done(said: false))   // the turn is over: a later click mustn't start a surprise one (M36)
        host?.fail(error, at: anchor)
        if error is PasswordFieldFocused, lesson != nil, !lessonPaused {
            showPause(kicker: stepLabel.map { "Paused · \($0)" } ?? "Paused", text: lastSentence, on: screens.screenUnderPointer())
        }
    }

    /// The app's description for the prompt (if context is on), with secrets redacted, and its web host.
    @MainActor
    func readContext() async -> (text: String?, host: String?) {
        // The menus too, for checking the shortcuts the step names (`MenuKeys`).
        let menusRead = Task { @MainActor in await self.readMenus(about: self.lesson?.goal ?? "") }
        let ctx = settings.context ? await ui.context(for: frontApp()) : (text: nil, host: nil)
        menusNote = await menusRead.value
        guard settings.context else { return (nil, nil) }
        return (ctx.text.map { Redact.secrets(in: $0) }, ctx.host)   // selected text, a document's start (decision 3)
    }

    /// The skills, recent practice moves and "trying it themselves" for a lesson turn.
    func extras(host: String?) -> [String] {
        let app = frontApp()
        var out = Tutor.extras(notes: Skills.context(bundleID: app?.bundleID, appName: app?.name, host: host, version: ui.version(of: app)),
                               recentMoves: practiceMoves, tryFirst: tryFirst)
        if let files = conversation?.files, !files.isEmpty { out.append(Tutor.givenFilesNote(files)) }
        if let menusNote { out.append(menusNote) }
        return out
    }

    /// What a step taught, kept as a skill for the app (or the site, in a browser). Only on the
    /// look after a step they took, which shows whether it worked; a quiet kicker says so.
    func learn(from reply: String, host: String?) {
        let facts = TagParser.skills(reply)
        guard !facts.isEmpty, let app = frontApp(), app.pid != ownPID, host != nil || !ui.isBrowser(app) else { return }
        let kept = Skills.learn(facts, appName: app.name, bundleID: app.bundleID, version: ui.version(of: app), host: host)
        for f in kept { trace("Learned (\(host ?? app.name ?? "?")): \(f.task): \(f.how)", content: true) }
        if kept.count < facts.count { trace("Skills: \(facts.count - kept.count) not kept (failed the check).") }
        if let f = kept.first { noteLearned(f.task) }
    }

    public func disarmStep() {
        lessonWatch?.stopWatching()
        stopWakeTimer()
        watch.forget()
        expiry?.invalidate()
        expiry = nil
        lesson?.armed = nil
    }

    /// Disarms everything waiting on the user: the click step, a scroll or typing step and
    /// their timers, and the "they acted again" watch. For a new question, and for a shell
    /// stopping the current answer before a new press: a scroll in the lesson's app while the
    /// next question is being typed mustn't take a stale step and replace the question (M35).
    public func disarmAll() {
        stopWalk()
        disarmStep()
        scrollStep = nil
        scrollSeeking = nil
        scrollStarted = nil
        typeStep = nil
        typedWork?.cancel()
        typedWork = nil
        actExpiry?.cancel()
        enter(.done(said: false))   // and the "they acted again" watch, with the thinking it belonged to
    }

    /// After an errand (a page or file opened, a download saved): wait for it to appear,
    /// then a fresh look so Claude carries on from the new screen. At most
    /// `Tutor.errandChain` in a row before it waits for the user again.
    public func carryOn(_ event: String) {
        guard errandLooks < Tutor.errandChain else { trace("Errand chain at its limit: waiting for them."); return }
        errandLooks += 1
        let anchor = screens.pointerLocation()
        host?.showWorking("Looking…", at: anchor)
        light.set(.thinking)
        let gen = bump()
        let display = screens.screenUnderPointer()
        turn?.cancel()   // whatever was still being worked out is superseded by this
        turn = Task { @MainActor in
            do {
                try await Task.sleep(nanoseconds: 400_000_000)   // the page or app takes a moment to come forward
                _ = await self.screens.waitForSettle(display, timeout: 4)
                self.host?.refreshFrontApp()
                if let app = self.frontApp(), self.ui.isBrowser(app) {
                    let deadline = Date().addingTimeInterval(8)
                    while Date() < deadline, await self.ui.pageLoading(pid: app.pid) { try await Task.sleep(nanoseconds: 300_000_000) }
                    _ = await self.screens.waitForSettle(display, timeout: 2)
                }
                guard gen == self.generation() else { return }
                let shots = try await self.captureScreens()
                let (context, host) = await self.readContext()
                let message = self.lesson?.message(event: event) ?? "Just now: " + event
                let content = Prompt.turn(shots: shots, context: context, gesture: nil, message: message, extras: self.extras(host: host))
                trace("Carrying on after an errand (\(self.errandLooks) of \(Tutor.errandChain)).")
                // Outside a lesson the look is still part of the answer, not a lesson step: it
                // mustn't leave a "When you're ready" card or start a lesson whose goal is this note.
                try await self.runTurn(content, shots: shots, goal: self.lesson?.goal ?? event, anchor: anchor, gen: gen,
                                       kind: self.lesson == nil ? .question(event) : .lessonStep)
            } catch is CancellationError {
            } catch {
                if gen == self.generation() { self.turnFailed(error, at: anchor) }
            }
        }
    }

    /// A scroll or typing step is watched from the moment its reply arrives, not once
    /// its sentences have been read: they often act while Navi is still talking.
    func armActEarly(_ reply: String, inLesson: Bool, goal: String, shots: [any Shell.Screenshot] = []) {
        guard inLesson, scrollStep == nil, typeStep == nil, (lesson?.stepsLeft ?? Walkthrough.maxSteps) > 0 else { return }
        let parsed = TagParser.parse(reply)
        guard !parsed.annotations.contains(where: \.isStep) else { return }
        // Declared ([STEP:scroll:…], [STEP:type:…]), or failing that read from the words.
        let act = TagParser.act(reply)
        let scroll: Bool, type: Bool
        switch act {
        case .scroll?: (scroll, type) = (true, false)
        case .type?: (scroll, type) = (false, true)
        case nil: scroll = Tutor.asksToScroll(parsed.text); type = !scroll && Tutor.asksToType(parsed.text)
        }
        guard scroll || type else { return }
        if lesson == nil { lesson = Walkthrough(goal: goal) }
        if let pid = frontApp()?.pid, pid != ownPID { lessonApp = pid }
        let display = screens.screenUnderPointer()
        lessonScreen = display
        // Where it's to be done, if the reply marks it ("press i in Neovim" with Neovim's cursor
        // highlighted): the app whose window that is, for two apps side by side.
        stepSpot = shots.isEmpty ? nil : parsed.annotations.lazy.compactMap { a -> CGPoint? in
            switch a {
            case .highlight(let r, _, let n): return Self.shot(n, in: shots).global(CGPoint(x: r.midX, y: r.midY))
            case .point(let p, _, let n): return Self.shot(n, in: shots).global(p)
            default: return nil
            }
        }.first.map { ($0, ui.windowOwner(at: $0)) }
        // Long enough to cover the reading as well as the doing.
        let until = Date().addingTimeInterval(Tutor.scrollWindow * 2)
        expireAct(after: until.timeIntervalSinceNow, text: parsed.text, display: display)
        if scroll {
            scrollStep = (until, display)
            scrolledBy = 0
            if case .scroll(let what)? = act, let what { scrollSeeking = what } else { scrollSeeking = Tutor.scrollTarget(parsed.text) }
            scrollStarted = nil
        } else {
            typeStep = (until, display)
            typeWantsReturn = Tutor.asksForReturn(parsed.text)
            // What this step asked, and a fresh count of what Navi sees them do for it.
            var place: String?
            if case .type(let p)? = act { place = p }
            typeAsked = (place, Tutor.typingAsk(parsed.text))
            (typeKeys, typeReturns, typeEndedOnReturn) = (0, 0, false)
        }
        trace("\(scroll ? "Scroll" : "Typing") step armed as the reply arrived.")
    }

    /// A scroll or typing step that runs out of time doesn't leave them stuck: it waits on
    /// the card ("I did it", "Show me again") like any step Navi can't see.
    func expireAct(after seconds: TimeInterval, text: String, display: ScreenID) {
        actExpiry?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.scrollStep != nil || self.typeStep != nil, self.lesson != nil else { return }
            trace("Scroll or typing step timed out: waiting on the card.")
            self.scrollStep = nil
            self.typeStep = nil
            self.showPause(kicker: "When you're ready", text: text, on: display)
        }
        actExpiry = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(1, seconds), execute: work)
    }

    /// They scrolled during a scroll step: once the scrolling stops, move on as for a step.
    /// The scrolling paused. If Navi knows what they're scrolling to, it reads the screen:
    /// there → move on; not yet → wait quietly (no asking Claude mid-search), unless they've
    /// gone a long way or a long time without finding it.
    func scrollPaused() {
        guard let step = scrollStep else { return }
        guard let seeking = scrollSeeking else { return scrollStepTaken(found: nil) }
        let started = scrollStarted ?? Date()
        Task { @MainActor in
            let found = await self.ui.screenShows(seeking, on: step.display)
            // Taken, ended or re-armed meanwhile: a reading of the old screen doesn't take a newer step.
            guard let now = self.scrollStep, now.until == step.until, now.display == step.display else { return }
            if found == false, self.scrolledBy < Tutor.scrollGiveUp, Date().timeIntervalSince(started) < Tutor.scrollPatience {
                trace("Scrolled, but \"\(seeking)\" isn't in view yet: waiting quietly.", content: true)
                self.enter(.showing(.scroll(to: seeking, keepGoing: true)))
                return
            }
            trace(found == true ? "\"\(seeking)\" is in view: moving on." : "Scroll step: asking again (\(found == nil ? "can't read the screen" : "not found after a long scroll")).", content: true)
            self.scrollStepTaken(found: found == true ? seeking : nil)
        }
    }

    func scrollStepTaken(found: String? = nil) {
        guard let (_, display) = scrollStep else { return }
        scrollStep = nil
        scrollSeeking = nil
        scrollStarted = nil
        scrolledBy = 0
        trace("Scroll step taken: moving on once it settles.")
        let s = Walkthrough.Step(center: screens.pointerLocation(), radius: 0, label: "the scroll", hover: false,
                                 display: display, sentence: "", armedAt: Date())
        advance(s, hovered: false, event: found.map(Tutor.scrolledToEvent) ?? Tutor.scrollStepEvent)
    }

    /// The Navi key while a conversation is on screen: Navi stops talking (its marks, the note
    /// and the lesson stay up) and the reply line opens under its words. Whatever they type goes
    /// back as a reply to what was showing (`Asking.inLine`). False when there's nothing up to
    /// reply to: the shell opens its ask bar as before.
    @discardableResult
    public func interject() -> Bool {
        guard caption.isShowing else { return false }
        let talking = beatsPlaying || waitingForReply
        guard caption.takeReply() else { return false }   // "Looking…" has no words to reply under
        if talking {
            cutIn = lastSentence
            quietForReply = true
            bump()   // the beats still to come go quiet; what's drawn stays
            turn?.cancel()
            beatsPlaying = false
            light.set(.idle)
            caption.setKicker("Paused")
        }
        trace(talking ? "Cut in after: \(lastSentence)" : "Reply line open.", content: true)
        return true
    }

    /// The reply line was put away with nothing sent (Esc on it, or a click elsewhere while
    /// it's empty). After a cut-in Navi had stopped for a reply that now isn't coming, and
    /// the rest of what it was saying is gone, so "Paused" can't stay: nothing would ever
    /// take it down (2026-11-20: no reading time, no ×, no chips, and Esc isn't Navi's). A
    /// step that's still theirs says so again; a lesson with nothing for them to do waits on
    /// its card (I did it · Show me again · Stop); a plain answer counts as finished, so it
    /// has its × and its reading time.
    public func replyPutAway() {
        guard quietForReply, !beatsPlaying, !waitingForReply else { return }
        quietForReply = false
        guard lesson != nil else {
            trace("Reply line put away after a cut-in: the answer ends here.")
            caption.setKicker(nil)
            caption.answerDone(holdUntilStep: false)
            enter(.done(said: false))
            host?.answerLeft(words: lastSentence.split(separator: " ").count)
            return
        }
        if lessonPaused { return }   // already on its card
        if let armed = lesson?.armed {
            trace("Reply line put away after a cut-in: the step is still theirs.")
            enter(.showing(walk != nil ? .walk(kicker: walkKicker) : armed.quiz ? .quiz : Self.move(for: armed)))
        } else if typeStep != nil {
            trace("Reply line put away after a cut-in: the typing is still theirs.")
            enter(.showing(.type))
        } else if scrollStep != nil {
            trace("Reply line put away after a cut-in: the scroll is still theirs.")
            enter(.showing(.scroll(to: scrollSeeking, keepGoing: false)))
        } else {
            trace("Reply line put away after a cut-in: the lesson waits on its card.")
            showPause(kicker: stepLabel.map { "Paused · \($0)" } ?? "Paused", text: lastSentence, on: lessonScreen ?? screens.screenUnderPointer())
        }
    }

    /// A key was pressed in `pid` (only the timing is used, never the key). In the lesson's
    /// app it marks a reply still on its way as describing old text, and during a typing
    /// step it's the step (`typed`).
    public func keyPressed(returnKey: Bool, pid: Int32?) {
        guard lesson != nil, let pid, pid != ownPID, lessonApp == nil || pid == lessonApp else { return }
        lessonKeyAt = Date()
        if let t = turnInFlight, !t.done, !lookingAfterStale { t.typedSince = true }
        typed(returnKey: returnKey, pid: pid)
    }

    /// Waits (a while at most) until no key has been pressed in the lesson's app for a typing
    /// pause, so a look doesn't catch them mid-word.
    func typingStops() async {
        for _ in 0..<40 {
            guard let at = lessonKeyAt, Date().timeIntervalSince(at) < Tutor.typingPause else { return }
            await wait(0.25)
        }
    }

    /// During a typing step in the lesson's app, a key moves it on once the typing pauses,
    /// soon after Return, or, when the step says to press Return, only after a long stop.
    public func typed(returnKey: Bool, pid: Int32?) {
        guard let step = typeStep else { return }
        guard Date() < step.until else { typeStep = nil; return }
        // Typing into Navi itself never counts; with no lesson app known yet (Navi's own
        // window was in front when the reply arrived), typing in the app in front does.
        guard let pid, pid != ownPID, lessonApp == nil || pid == lessonApp else { return }
        // Only whether it was Return, and how many keys: enough to tell Claude what was done.
        typeKeys += 1
        if returnKey { typeReturns += 1 }
        typeEndedOnReturn = returnKey
        typedWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, let (_, display) = self.typeStep else { return }
            let end = Tutor.typedEnd(keys: self.typeKeys, returns: self.typeReturns, endedOnReturn: self.typeEndedOnReturn)
            let log = Tutor.typedLog(asked: self.typeAsked, end: end)
            self.typeStep = nil
            self.typedWork = nil
            self.typeWantsReturn = false
            self.typeAsked = nil
            (self.typeKeys, self.typeReturns, self.typeEndedOnReturn) = (0, 0, false)
            trace("Typing step taken (\(end)): moving on once it settles.")
            let s = Walkthrough.Step(center: self.screens.pointerLocation(), radius: 0, label: "the typing", hover: false,
                                     display: display, sentence: "", armedAt: Date())
            self.advance(s, hovered: false, event: Tutor.typedEvent(end), log: log)
        }
        typedWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Tutor.typingWait(returnKey: returnKey, wantsReturn: typeWantsReturn), execute: work)
    }

    /// Ends the lesson. One put down partway is kept as a bookmark (returned); a finished
    /// one closes the bookmark it came from. `said`: the reply said [DONE], so the kicker does.
    @discardableResult
    public func endLesson(clear: Bool, finished: Bool = false, said: Bool = false) -> Bookmark? {
        stopWalk()
        noteCard?.hide()
        caption.pin(to: nil)
        let kept = lesson.flatMap { settleBookmark($0, finished: finished) }
        typeStep = nil
        typedWork?.cancel()
        typeWantsReturn = false
        scrollStep = nil
        disarmStep()
        lesson = nil
        hidePause()
        lessonApp = nil
        lessonScreen = nil
        stepSpot = nil
        stepLabel = nil
        looksThisStep = 0
        pendingLookEvent = nil
        host?.lessonEnded()
        if clear { host?.clearScreen() }
        enter(.done(said: said))   // no lesson to carry on: a later click starts nothing (M36)
        return kept
    }

    // MARK: Away and back

    /// A fresh screenshot and the lesson's next move: the step again, or the next one.
    /// Not while a request to Claude is in flight: a fresh look would only collide
    /// with it (and its answer already sees the new screen).
    @discardableResult
    public func lookAgain(_ event: String, why: String, status: String = "Looking again…") -> Bool {
        guard let lesson, !lookPending else { return false }
        if waitingForReply {
            trace("Not looking again (\(why)): a request is already on its way.")
            return false
        }
        trace("Looking again (\(why)).")
        lookPending = true
        pendingLookEvent = nil
        hidePause()
        let screen = lesson.armed?.display ?? lessonScreen ?? screens.screenUnderPointer()
        stopWalk()   // the look's reply gives a step of its own: nothing left to walk
        disarmStep()
        enter(.looking)
        let anchor = screens.pointerLocation()
        light.summon()
        light.set(.thinking)
        host?.showWorking(status, at: anchor)
        host?.setEscape(true)
        let gen = bump()
        turn?.cancel()   // whatever was still being worked out is superseded by this
        turn = Task { @MainActor in
            defer { self.lookPending = false }
            do {
                _ = await self.screens.waitForSettle(screen, timeout: 3)
                guard gen == self.generation() else { return }
                self.host?.refreshFrontApp()
                let shots = try await self.captureScreens()
                let (context, host) = await self.readContext()
                let content = Prompt.turn(shots: shots, context: context, gesture: nil, message: lesson.message(event: event),
                                          extras: self.extras(host: host))
                try await self.runTurn(content, shots: shots, goal: lesson.goal, anchor: anchor, gen: gen)
            } catch is CancellationError {
            } catch {
                if gen == self.generation() { self.turnFailed(error, at: anchor) }
            }
        }
        return true
    }

    /// They've stepped away: stop the rest of the answer, put the marks away, and
    /// leave the step on a card they can click to carry on.
    public func pauseLesson(why: String) {
        guard let lesson, !lessonPaused else { return }
        // Their own question is on its way: stepping to another app mustn't throw it away. (2026-11-19:
        // they asked, another app came forward, the pause cancelled the turn, and the look that
        // followed answered the step instead, so they had to ask again.)
        if waitingForReply, askedInFlight != nil {
            trace("Not pausing (\(why)): their question is on its way.")
            return
        }
        let label = lesson.armed?.label ?? stepLabel
        var sentence = lesson.armed?.sentence ?? lastSentence
        // A step armed as its tag arrived has no sentence yet: the card shows the reply's words so far.
        if sentence.isEmpty { sentence = TagParser.parse(stepReply).text }
        if sentence.isEmpty { sentence = lastSentence }
        let screen = lesson.armed?.display ?? lessonScreen ?? screens.screenUnderPointer()
        trace("Lesson paused (\(why)).")
        disarmStep()
        turn?.cancel()
        bump()
        beatsPlaying = false
        overlay.clearSteps()
        overlay.fadeDrawings()
        caption.pin(to: nil)
        light.set(.idle)
        light.comeBack()
        showPause(kicker: label.map { "Paused · \($0)" } ?? "Paused", text: sentence, on: screen, away: true)
    }

    /// The lesson waits on the chips under the words: a step Navi can't see, or them stepping
    /// away (`away`: it waits at the top of the screen, not beside the work).
    public func showPause(kicker: String, text: String, on screen: ScreenID, away: Bool = false) {
        waitAway = away
        enter(.showing(.card(kicker: kicker, text: text)), on: screen)
    }

    public func hidePause() {
        lessonPaused = false
        waitAway = false
        pauseExpiry?.invalidate()
        pauseExpiry = nil
        caption.endWait()
    }

    public func pauseChoice(_ c: Shell.PauseChoice) {
        trace("Chip: \(c.title).")
        let label = stepLabel ?? "the last step"
        let event: String
        switch c {
        case .stop:
            if let kept = endLesson(clear: true) {
                announceKept(kept)
                host?.restSoon(after: 8)
            } else {
                host?.restSoon(after: 1)
            }
            return
        case .didIt: event = Tutor.didItEvent(label)
        case .showAgain: event = Tutor.showAgainEvent(label); lesson?.stuck(on: label)
        case .stuck: event = Tutor.stuckEvent(label); lesson?.stuck(on: label)
        }
        // Navi looks where they are and never moves a window to do it. It used to bring the
        // lesson's app forward first; with them in a full-screen app that switched Space under
        // them, going back paused the lesson again, and "I did it" went round in a circle
        // (2026-11-20). They chose the chip here, so here is where the lesson is now.
        if let front = ui.frontmostPID(), front != ownPID, front != lessonApp {
            trace("Chip chosen in another app: the lesson follows them there, nothing is brought forward.")
            lessonApp = front
        }
        lookAgain(event, why: c.title)
    }

    /// No lesson, but they've moved on mid-answer: stop the rest rather than keep going.
    public func stopPlayback(_ why: String) {
        trace("Stopped the rest of the answer (\(why)).")
        turn?.cancel()
        bump()
        beatsPlaying = false
        caption.hide()
        light.set(.idle)
    }

    // MARK: Kept lessons

    /// Keeps a lesson put down partway (or updates its bookmark); closes the bookmark of one
    /// that's finished. Returns what was kept.
    func settleBookmark(_ l: Walkthrough, finished: Bool) -> Bookmark? {
        if finished {
            if let id = l.bookmarkID {
                bookmarks.remove(id)
                trace("Kept lesson finished: its bookmark is closed.")
            }
            return nil
        }
        guard l.worthKeeping else { return nil }
        if l.title == nil { l.title = topic }
        var next = l.armed?.sentence ?? ""
        if next.isEmpty { next = TagParser.parse(stepReply).text }
        if next.isEmpty, let stepLabel { next = stepLabel }
        let b = l.bookmark(next: next.isEmpty ? nil : String(next.prefix(200)), existing: l.bookmarkID.flatMap(bookmarks.get))
        l.bookmarkID = b.id
        bookmarks.keep(b)
        trace("Lesson kept to pick up later: \(b.title), \(b.progress).", content: true)
        return b
    }

    /// A reply that starts [RESUME:id] picks that kept lesson up: it's the lesson from here,
    /// and the caption says so, with a way out.
    func adoptBookmark(from reply: String) {
        guard let id = TagParser.resume(reply), lesson?.bookmarkID != id, let b = bookmarks.get(id) else { return }
        // Only over a lesson that's just begun (a step armed from this same reply), never one under way.
        if let l = lesson, l.stepsTaken > 0 || l.bookmarkID != nil { return }
        let l = Walkthrough(resuming: b)
        l.armed = lesson?.armed
        lesson = l
        topic = b.title
        var used = b
        used.sessions += 1
        used.lastUsed = Date()
        bookmarks.keep(used)
        trace("Picked up a kept lesson: \(b.title), \(b.progress).", content: true)
        caption.setKicker("PICKING UP · " + b.title.uppercased())
        caption.link("Start fresh instead") { [weak self] in self?.startFreshInstead() }
    }

    /// "Start fresh instead": the lesson stays kept, and the question is asked again without it.
    func startFreshInstead() {
        trace("Start fresh instead: asking again without the kept lesson.")
        caption.endLink()
        endLesson(clear: true)
        clearTopic()
        guard let a = lastAsking else { return }
        skipBookmarks = true
        ask(a)
    }

    /// Picks a kept lesson up from the menu or History: its app forward, then a fresh look.
    public func resume(_ id: String) {
        guard let b = bookmarks.get(id) else { return }
        trace("Picking up \(b.title) from the menu.", content: true)
        endLesson(clear: true)
        let l = Walkthrough(resuming: b)
        lesson = l
        topic = b.title
        var used = b
        used.sessions += 1
        used.lastUsed = Date()
        bookmarks.keep(used)
        let look = { [weak self] in _ = self?.lookAgain(Tutor.resumeEvent, why: "picking up \(b.title)", status: "Picking up \(b.title)…") }
        // Its app first, if it isn't in front: opened like an errand, so it coming forward doesn't count as moving on.
        let front = frontApp()
        let inFront = (b.bundleID != nil && front?.bundleID == b.bundleID) || (b.app != nil && front?.name == b.app)
        if let name = b.app, !inFront, actions?.open(name, with: nil) == nil {
            errandUntil = Date().addingTimeInterval(Tutor.errandSettle)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2, execute: look)
        } else {
            look()
        }
    }

    /// A short note in the caption by the pointer, outside any answer.
    func note(kicker: String, _ text: String) {
        light.summon()
        caption.read(text, named: [], at: screens.pointerLocation(), near: nil,
                     wordsPerSecond: 40, colours: [:], practice: false, stay: true, pauses: [])
        // After the words: reading a sentence clears the kicker.
        caption.setKicker(kicker)
        caption.answerDone(holdUntilStep: false)
    }

    /// After "Stop" on the paused card: says the lesson's kept, with "Don't keep this".
    func announceKept(_ b: Bookmark) {
        note(kicker: "KEPT · " + b.title.uppercased(), "We stopped at \(b.progress). Ask about it any time and we'll carry on.")
        caption.link("Don't keep this") { [weak self] in
            self?.bookmarks.remove(b.id)
            trace("Kept lesson dropped: \(b.title).", content: true)
            self?.caption.hide()
        }
    }

    // MARK: Attaching files

    /// Where given files go: this conversation (and the lesson going now, if any), or a kept lesson.
    public enum AttachTarget: Equatable { case current, kept(String) }

    /// Adds files (or folders) to the conversation, so every question lists them for Claude
    /// to read, and to the lesson going now so its bookmark keeps them. The shell has
    /// already refused secrets. `announce`: say so in the caption.
    public func attach(_ paths: [String], to target: AttachTarget, announce: Bool = true) {
        guard !paths.isEmpty else { return }
        let what = Tutor.filesInWords(paths)
        var kicker: String, text: String
        switch target {
        case .current:
            if let c = conversation { c.addFiles(paths) } else { for p in paths where !pendingFiles.contains(p) { pendingFiles.append(p) } }
            if let l = lesson {
                for p in paths where !l.files.contains(p) { l.files.append(p) }
                if l.bookmarkID != nil { _ = settleBookmark(l, finished: false) }   // the bookmark has them too
            }
            kicker = "ADDED TO · " + (lesson?.title ?? topic ?? "this conversation").uppercased()
            text = lesson != nil ? "Added \(what). I'll use it as we go." : "Added \(what) to this conversation. Ask me about it."
        case .kept(let id):
            guard var b = bookmarks.get(id) else { return }
            for p in paths where !b.files.contains(p) { b.files.append(p) }
            b.lastUsed = Date()
            bookmarks.keep(b)
            kicker = "ADDED TO · " + b.title.uppercased()
            text = "Added \(what). It'll be there when we carry on."
        }
        trace("Attached \(paths.count) file(s) to \(target).", content: true)
        if !settings.readFiles { text += " Turn on Let Claude look at your \(Platform.current.computer) in Settings so I can read it." }
        if announce { note(kicker: kicker, text) }
    }
}

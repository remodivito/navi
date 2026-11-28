import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

extension Tutor {
    /// Explanation colours, 3Blue1Brown-style: each thing the reply names ([NAMES:…])
    /// keeps one colour for the whole answer (and, in a lesson, across its steps).
    /// `nil` means the shell's ordinary ink.
    public struct Quantities {
        /// Blue, gold, red, then green for a fourth thing: design-tokens.json, explanation.
        public static var palette: [(dark: Colour, light: Colour)] { Tokens.shared.explanation.map { ($0.dark, $0.light) } }
        private var binding: ColourBinding
        public var on: Bool { binding.on }

        /// Each declared name's colour index, carried into a lesson's next step.
        public var assigned: [String: Int] { binding.byName }

        /// Ink throughout.
        public init() { binding = ColourBinding(count: Self.palette.count) }
        /// Colours for the things a reply declared; `carried` keeps a lesson's earlier ones.
        public init(names: [String], carried: [String: Int] = [:]) {
            binding = ColourBinding(names: names, carried: carried, count: Self.palette.count)
        }

        /// The colour to draw `a` in; `lightPage` picks the deeper version.
        public func colour(for a: Annotation, lightPage: Bool = false) -> Colour? {
            guard let i = binding.index(for: a) else { return nil }
            return lightPage ? Self.palette[i].light : Self.palette[i].dark
        }

        /// Letter colours for a formula on a light or dark page.
        public func letters(lightPage: Bool) -> [Character: Colour] {
            binding.letterIndex.mapValues { lightPage ? Self.palette[$0].light : Self.palette[$0].dark }
        }

        /// The colour of the thing `label` names: dark for the (always dark) caption, or for a page.
        public func colour(named label: String?, lightPage: Bool = false) -> Colour? {
            binding.index(named: label).map { lightPage ? Self.palette[$0].light : Self.palette[$0].dark }
        }
    }

    /// The teaching engine: plays Claude's reply as beats on any shell.
    ///
    /// Each beat is drawn (the light traces the mark, the ink follows), its words
    /// are read in the caption, and the next beat waits until they've been read.
    /// It reaches the screen only through the `Shell` protocols. More of the flow
    /// (asking, lesson steps, pauses) lives here too.
    public final class Engine {
        let overlay: any Shell.Overlay
        let light: any Shell.Companion
        let caption: any Shell.Caption
        let ui: any Shell.UIReader
        let screens: any Shell.ScreenSource
        let settings: Settings

        /// The current generation: a newer one (a step taken early, a new question)
        /// makes everything still running for an older one stale. `bump()` starts one.
        public internal(set) var currentGeneration = 0
        /// How the engine reads the generation (tests can stand in their own).
        public lazy var generation: () -> Int = { [unowned self] in self.currentGeneration }
        /// The request or look in flight; cancelled when something newer starts.
        public var turn: Task<Void, Never>?

        // The app around the engine and the shell's wake-up signals for a lesson (the shell owns them).
        public weak var host: (any Shell.Host)?
        public weak var lessonWatch: (any Shell.LessonWatch)?
        public var topicPill: (any Shell.TopicPill)?
        /// The paper note beside the app that a reply's sketches go on.
        public var noteCard: (any Shell.NoteCard)?
        /// Whether the screen has moved on from what a reply saw (`EngineWatch`).
        public let watch: Tutor.Watch

        // The lesson.
        public var lesson: Walkthrough? {
            // The shell hears when one starts, wherever that happens (a typing step in a question's
            // first reply starts one mid-reply): Esc is the user's app's from then (decision 9).
            didSet { if oldValue == nil, lesson != nil { host?.lessonStarted() } }
        }
        /// Where the lesson is; `enter` moves it on and owns the kicker and the card (`EngineWatch`).
        public internal(set) var stage: Stage = .done(said: false)
        /// The app the lesson is in, and the display its steps are on.
        public var lessonApp: Int32?
        public var lessonScreen: ScreenID?
        /// The last step given, for the paused card and for "look again".
        public var stepLabel: String?
        public internal(set) var lessonPaused = false
        /// Fresh looks after clicks elsewhere in the app, per step, so it can't loop.
        public var looksThisStep = 0
        /// One look for the screen moving under the step, per step armed (`woke`).
        var changeLookThisStep = false
        /// Whether a click has been judged for the armed step (the orphan-ring count).
        var clickedThisStep = false
        /// The slow timer that asks the watch while a step is armed, and its ticks for this step.
        var wakeTimer: Timer?
        var wakeTicks = 0
        /// The latest key wake-up, so only the last of a run of keys looks.
        var keyWake = 0
        /// The wake-up being decided, so a check can wait for it.
        public internal(set) var wakeTask: Task<Void, Never>?
        /// The step just taken, for a click while its follow-up is thought out (`woke(.acted)`).
        var acting: (step: Walkthrough.Step, hovered: Bool, override: String?)?
        /// The turn whose reply is streaming, so a step armed early can join its stale check.
        var turnInFlight: Turn?
        /// The early ring going up (after its spot is checked); the reply's playback waits for it.
        var earlyDraw: Task<Void, Never>?
        /// A sketch's `pause()` is waiting for "go on": a new turn lets it go.
        var waitingOnNote = false
        public internal(set) var lookPending = false
        /// What to say when the lesson app comes forward after a card choice.
        public var pendingLookEvent: String?
        /// Clicks just after a step is taken belong to it, not to the next.
        public var graceUntil: Date?
        /// Where the step is (its ring, or a typing or scroll step's highlight) and which app's
        /// window was there when it was given: two apps side by side, focus moving between
        /// them pauses only once the step can't be seen (`stepStillShowing`).
        public var stepSpot: (at: CGPoint, owner: Int32?)?
        var hoverRest = Walkthrough.HoverRest()
        var expiry: Timer?
        var pauseExpiry: Timer?
        /// The lesson waiting on them is waiting because they left its app (it waits at the top of the screen).
        var waitAway = false
        /// How long a step's result took to settle, for apps that needed more than
        /// `settleFirst` last time. In memory only.
        var slowSettles: [String: TimeInterval] = [:]
        /// Errands: opening pages, apps and files, and downloads after asking.
        public var actions: (any Shell.Actions)?
        /// What this turn opened, so the next look can carry on from it; and how many
        /// looks in a row have followed an errand (a chain stops at three).
        var opened: [String] = []
        var errandLooks = 0
        /// Until when an app coming forward is Navi's own errand (the page it opened),
        /// not the user moving on: the answer keeps going and the look follows them.
        var errandUntil: Date?
        /// Ends a scroll or typing step that's waited too long (onto the card).
        var actExpiry: DispatchWorkItem?
        /// How many errands one reply may run: more than this is a page talking, not teaching.
        public static let opensPerReply = 2, downloadsPerReply = 1
        var errandsThisReply = (opens: 0, downloads: 0)
        /// A download offered and not yet answered: no other is offered until it is.
        var downloadPending = false
        /// Counts the user's questions, so a download that lands after a new one stays quiet.
        var questionsAsked = 0
        /// The reply that gave the step now armed, for how it's to be done ("double-click").
        var stepReply = ""
        /// The target this turn's reply named, drawn as soon as it arrived (where it was asked for).
        var earlyTarget: CGPoint?
        /// The front app's menus as this turn began: the reply's keys and paths are checked against them.
        var menus: MenuKeys.Index?
        /// What a lesson turn tells Claude about those menus.
        var menusNote: String?
        /// A menu path or a list Navi is walking them through, item by item (`EngineWalk`).
        var walk: Walk?
        /// The walk whose follow loop is running, so it's never followed twice over.
        var walkLoop: UUID?
        /// This turn is already the look again after the screen moved on: it isn't checked
        /// twice (a playing video would otherwise silence every answer). Set in `EngineWatch`.
        var lookingAfterStale = false
        /// Moves of the marked window settle before anything happens (`windowChanged`).
        var windowWork: DispatchWorkItem?
        /// While they're trying it themselves, every turn says so.
        public var tryFirst = false
        /// A practice question waiting for a typed answer. A hint leaves it open; anything else closes it.
        public internal(set) var practiceOpen = false
        /// The sentence they cut in on with the Navi key, while Navi was still talking (`interject`).
        public internal(set) var cutIn: String?
        /// Navi went quiet for a reply (`interject` while it talked) and none has been sent.
        public internal(set) var quietForReply = false
        /// Where the open note's parts sit on its own sheet, as the turn was told them: a screen
        /// mark with exactly one of those boxes was meant for the note, not the screen.
        var notePlaces: [CGRect] = []
        /// Scrolling moved what's under the armed step, so its ring and the marks were put away.
        var scrolledAway = false
        var scrollPeekAt: Date?
        var scrollPeekTask: Task<Void, Never>?
        /// The look for marks scrolled away by keys: waiting to run or running, and whether
        /// another key came meanwhile (`keySeen`).
        var marksLook: Task<Void, Never>?
        var marksKeyAgain = false
        var marksKeyPid: Int32?
        /// The last few practice moves, so Navi varies them rather than repeating one.
        public var practiceMoves = Tutor.PracticeMoves()

        // The topic.
        /// What Navi is talking about, named by Claude ([TOPIC:…]). While it's set,
        /// a question carries on from the last; the pill shows it once the answer clears.
        public internal(set) var topic: String?
        var topicTimer: Timer?
        var repeats = Tutor.RepeatWatch()
        // The screen moving under the drawing.
        var scrolledBy: CGFloat = 0
        var rePlaceWork: DispatchWorkItem?
        /// A scroll step: until when it waits for the scroll, and on which display.
        public var scrollStep: (until: Date, display: ScreenID)?
        /// What a scroll step is scrolling to ("Rendering"), read off the screen to know
        /// they're there; and when the scrolling began.
        public var scrollSeeking: String?
        var scrollStarted: Date?
        /// A typing step, the same way; `typedWork` fires once the typing pauses.
        public var typeStep: (until: Date, display: ScreenID)?
        var typedWork: DispatchWorkItem?
        /// The typing step says to press Return, so a pause in the typing isn't the end of it.
        public var typeWantsReturn = false
        /// What the armed typing step asked for: the place it names, and Claude's own sentence.
        public var typeAsked: (place: String?, said: String)?
        /// What Navi has seen in the lesson's app since that step was armed: how many keys, and
        /// whether Return was among them and was the last. Never which other keys.
        public var typeKeys = 0, typeReturns = 0, typeEndedOnReturn = false
        /// The last key pressed in the lesson's app (when, never which).
        public var lessonKeyAt: Date?

        // Kept lessons.
        /// Where lessons put down partway are kept (tests stand in their own).
        public var bookmarks = Bookmarks.shared
        /// The last question asked, so "Start fresh instead" can ask it again without picking anything up.
        var lastAsking: Asking?
        /// The next question doesn't offer Claude the kept lessons.
        var skipBookmarks = false
        /// Files dropped on Navi with no lesson to add them to: they go with the next question.
        public internal(set) var pendingFiles: [String] = []
        /// What the last answer said it needed of theirs ([MATERIAL:…]), to offer adding it.
        var material: String?
        /// Each piece of the reply as it streams in (picking up a kept lesson as soon as it says so).
        public var onPartial: ((_ partial: String) -> Void)?

        /// The conversation, so clearing the topic starts the next turn fresh.
        public weak var conversation: Conversation?
        /// The app being taught, for snapping marks to its controls.
        public var frontApp: () -> Shell.AppInfo? = { nil }
        /// Called as each beat starts (the answer is here: clicks from now on are the lesson's).
        public var onBeatStart: (() -> Void)?
        /// How the engine waits (for reading time, or the pen to touch down). Tests shorten it.
        public var wait: (TimeInterval) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }

        /// Whether an answer's beats are playing, and the last sentence said.
        public var beatsPlaying = false
        public var lastSentence = ""
        /// This answer's colours (on only when it declares two or more things).
        public var quantities = Quantities()
        /// Each name's colour so far in this lesson: a thing keeps its colour across steps.
        public var lessonColours: [String: Int] = [:]

        /// Whether the light traced the last mark itself (so it needn't fly to it).
        public private(set) var drewWithTrace = false
        private var traceEnds = Date.distantPast
        private var strokeStarts = Date.distantPast

        public init(overlay: any Shell.Overlay, light: any Shell.Companion, caption: any Shell.Caption,
                    ui: any Shell.UIReader, screens: any Shell.ScreenSource, settings: Settings = .shared) {
            (self.overlay, self.light, self.caption, self.ui, self.screens, self.settings) =
                (overlay, light, caption, ui, screens, settings)
            watch = Tutor.Watch(screens: screens, ui: ui)
        }

        /// What one turn's beat player has done so far.
        public final class Turn {
            /// The generation this answer belongs to; a newer one makes its beats stale.
            public var gen = 0
            public var queued = 0
            public var done = false
            /// The reply broke off: what's still queued stays unsaid.
            public var failed = false
            public var chain: Task<Void, Never>?
            public var shown = ""
            public var step: Walkthrough.Step?
            public var drawings = 0
            public var sentences = 0
            /// How fast the reply arrived, so typed answers reveal at that pace.
            public var streamStart: Date?
            public var streamChars = 0
            public var wordsPerSecond: Double { Tutor.revealRate(chars: streamChars, since: streamStart) }
            /// The first beat's drawing, started as soon as its tag is complete
            /// (before its sentence has finished streaming).
            public var early: Task<(CGPoint, Walkthrough.Step?)?, Never>?
            /// Whether the screen has moved on from the screenshot this reply is based on,
            /// checked as its first words arrive and again, at the step's own patch, before
            /// its ring is drawn (`EngineWatch`): nothing is drawn where they've moved on from.
            var staleCheck: Task<Bool, Never>?
            /// They typed in the lesson's app while this reply was on its way: a few characters
            /// barely move the screen, but the reply describes text they've since changed.
            public var typedSince = false
            func isStale() async -> Bool { if typedSince { return true }; return await staleCheck?.value ?? false }
            public init() {}
        }

        /// The screenshot a tag's screen number means; 0 is the one with the cursor.
        /// A target's box (centre and size in screenshot pixels) on the screen, in points.
        public static func box(_ c: CGPoint, _ size: CGSize?, in shot: any Shell.Screenshot) -> CGRect? {
            guard let size else { return nil }
            let a = shot.global(Tutor.clamp(CGPoint(x: c.x - size.width / 2, y: c.y - size.height / 2), in: shot.pixelSize))
            let b = shot.global(Tutor.clamp(CGPoint(x: c.x + size.width / 2, y: c.y + size.height / 2), in: shot.pixelSize))
            return CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        }

        public static func shot(_ n: Int, in shots: [any Shell.Screenshot]) -> any Shell.Screenshot {
            Tutor.shot(n, in: shots, index: { $0.index }, hasCursor: { $0.hasCursor })
        }

        // MARK: A turn

        /// Sends a turn to Claude: `content`, as `kind`, streaming the reply's text to `onText`.
        /// The shell supplies it (its conversation and backend).
        public var send: (_ content: [[String: Any]], _ kind: Conversation.Kind,
                          _ onText: @escaping (String) -> Void) async throws -> String = { _, _, _ in "" }
        /// Whether a reply is still on its way (a look again mustn't start another).
        public private(set) var waitingForReply = false
        /// What they asked, while the turn in flight is their own question (nil for Navi's own looks).
        var askedInFlight: String?
        /// The first beat is a lesson step: arm it as soon as its tag arrives.
        public var onEarlyStep: ((_ partial: String) -> Void)?
        /// The whole reply has arrived (its beats may still be playing).
        public var onReply: ((_ reply: String) -> Void)?

        /// What a turn's playback came to.
        public struct Played {
            public let reply: String
            public let shown: String
            public let step: Walkthrough.Step?
            public let drawings: Int
        }

        /// Sends one turn and plays the reply as beats while it streams in: each beat
        /// is drawn, the light flies to it, and its sentence is read before the next
        /// beat starts. A thin explanation is redrawn once. Returns nil if a newer
        /// generation took over; what happens next (arming a step, pausing, clearing)
        /// is still the shell's for now.
        @MainActor
        public func playTurn(_ content: [[String: Any]], shots: [any Shell.Screenshot], anchor: CGPoint, gen: Int,
                             explain: Bool, kind: Conversation.Kind) async throws -> Played? {
            // Colour comes from the reply: none until it declares its things ([NAMES:…]).
            if lesson == nil { lessonColours = [:] }
            quantities = Quantities()
            errandsThisReply = (0, 0)
            let t = Turn()
            t.gen = gen
            turnInFlight = t
            watch.reference(shots)   // what this reply sees: everything that moves on is measured from it
            let carried = lessonColours
            var declared = false
            /// Whether the reply has named its step (`onEarlyStep`), so its spot joins the stale check.
            var namedStep = false
            /// Takes the reply's [NAMES:…], only while nothing has been played (nothing is recoloured).
            func declare(_ text: String) {
                guard !declared, t.queued == 0, t.early == nil, let names = TagParser.names(text) else { return }
                declared = true
                quantities = Quantities(names: names, carried: carried)
                lessonColours.merge(quantities.assigned) { $1 }
                trace("Names: \(names.joined(separator: ", "))\(quantities.on ? "" : " (ink)")")
            }
            let enqueue: (Beat) -> Void = { [weak self] beat in
                let previous = t.chain
                t.chain = Task { @MainActor in
                    await previous?.value
                    guard let self, gen == self.generation(), !t.failed else { return }
                    if await t.isStale() { return }
                    await self.earlyDraw?.value   // the ring named early is up before any words: one order, every time
                    let early = t.early
                    t.early = nil
                    if let s = await self.play(beat, shots: shots, anchor: anchor, turn: t, drawn: early) { t.step = s }
                }
            }

            waitingForReply = true
            defer { waitingForReply = false }
            var reply: String
            do {
                reply = try await send(content, kind) { partial in
                    DispatchQueue.main.async {
                        guard gen == self.generation(), !t.done else { return }
                        if t.streamStart == nil {
                            t.streamStart = Date()
                            self.startStaleCheck(t)   // has the screen moved on since the screenshot? Known before anything is drawn.
                        }
                        self.onPartial?(partial)
                        t.streamChars = partial.count
                        declare(partial)
                        let beats = TagParser.beats(self.checkedKeys(partial))
                        if t.queued == 0, t.early == nil, let first = beats.first, let a = first.annotation, !a.isSketch {
                            let shot = Self.shot(a.screen, in: shots)
                            t.early = Task { @MainActor in
                                if await t.isStale() { return nil }
                                self.drewWithTrace = false   // the last answer's stroke doesn't keep the light from flying here
                                let r = await self.draw(a, shot: shot, sentence: "")
                                if let r, !self.drewWithTrace { self.light.fly(to: r.0, clear: r.1?.radius ?? 16) }
                                return r
                            }
                            trace("First pointer drawn early.")
                            if case .target = a { namedStep = true; self.onEarlyStep?(partial) }
                            if case .hover = a { namedStep = true; self.onEarlyStep?(partial) }
                        }
                        while t.queued < beats.count - 1 { enqueue(beats[t.queued]); t.queued += 1 }
                    }
                }
            } catch {
                // The reply broke off: the error is shown, so the beats already queued don't
                // carry on being read underneath it.
                t.done = true
                t.failed = true
                throw error
            }
            guard gen == generation() else { return nil }
            waitingForReply = false
            t.done = true
            // A reply that came all at once hasn't been checked yet, and hasn't named its step:
            // it does now, so the step's own spot is checked before anything is drawn.
            if t.staleCheck == nil { startStaleCheck(t) }
            if !namedStep { namedStep = true; onEarlyStep?(reply) }
            if await t.isStale(), gen == generation() {
                // They moved on while it was thinking: look at the screen as it is now, once.
                t.failed = true
                trace("Claude:\n\(reply)\n", content: true)
                trace(t.typedSince ? "They typed while Claude was answering: looking again once the typing stops."
                      : "The screen changed while Claude was answering: looking again before drawing.")
                return try await retryingAfterStale {
                    // A step armed from the stale reply has no ring and no place: the fresh look arms its own.
                    if lesson?.armed != nil { disarmStep(); overlay.clearSteps() }
                    earlyTarget = nil
                    host?.showWorking("Looking again…", at: anchor)
                    if t.typedSince { await typingStops() }
                    let fresh = try await captureScreens()
                    let (context, site) = await readContext()
                    let message = lesson?.message(event: Tutor.movedOnEvent) ?? "Just now: " + Tutor.movedOnEvent
                    let again = Prompt.turn(shots: fresh, context: context, gesture: nil, message: message, extras: extras(host: site))
                    guard gen == generation() else { return nil }
                    return try await playTurn(again, shots: fresh, anchor: anchor, gen: gen, explain: explain, kind: .retry)
                }
            }
            await earlyDraw?.value   // the ring named early is up before the reply's bookkeeping (its kicker, its skills): one order
            declare(reply)
            trace("Claude:\n\(reply)\n", content: true)
            if let menus {
                let checked = MenuKeys.fix(reply, with: menus)
                for f in checked.fixes { trace("Shortcut check (\(menus.app)): \(f)", content: true) }
                reply = checked.text
            }
            let beats = TagParser.beats(reply)
            while t.queued < beats.count { enqueue(beats[t.queued]); t.queued += 1 }
            onReply?(reply)
            await t.chain?.value
            await earlyDraw?.value   // the ring named early is up (or skipped) before the step is armed for good
            guard gen == generation() else { return nil }
            if explain, let gap = Tutor.explanationGap(reply) {
                // Check the structure in code and redo it once with a precise note. Playback isn't held for this, so good answers lose no time.
                trace("Explanation too thin (\(gap)); redrawing.")
                let note = Tutor.redrawNote(gap)
                if let raw = try? await send([Prompt.text(note)], .retry, { _ in }), gen == generation(),
                   case let retry = checkedKeys(raw),
                   TagParser.parse(retry).annotations.count > TagParser.parse(reply).annotations.count {
                    reply = retry
                    overlay.fadeDrawings()
                    let more = TagParser.beats(retry)
                    t.queued = 0
                    for b in more { enqueue(b) }
                    trace("Claude (redrawn):\n\(retry)\n", content: true)
                    await t.chain?.value
                }
                guard gen == generation() else { return nil }
            }
            return Played(reply: reply, shown: t.shown, step: t.step, drawings: t.drawings)
        }

        // MARK: Beats

        /// Draws one beat, flies the light to it and shows its words, then waits
        /// for them to be read. Returns the step if the beat was a TARGET, HOVER or QUIZ.
        @MainActor
        public func play(_ beat: Beat, shots: [any Shell.Screenshot], anchor: CGPoint, turn t: Turn,
                         drawn: Task<(CGPoint, Walkthrough.Step?)?, Never>? = nil) async -> Walkthrough.Step? {
            lessonWatch?.stopActWatch()   // the answer is here: clicks from now on are the lesson's, not "acting again"
            onBeatStart?()
            if case .write? = beat.annotation { Owl.shared.set(.writing) } else { Owl.shared.set(.idle) }
            var step: Walkthrough.Step?
            var near: CGPoint?
            if let drawn {
                // Already on screen; the step just needs this beat's sentence.
                if let (point, _) = await drawn.value { near = point }
                if let (_, s) = await drawn.value, let s {
                    step = Walkthrough.Step(center: s.center, radius: s.radius, label: s.label, hover: s.hover,
                                            display: s.display, sentence: beat.text, armedAt: Date(),
                                            kind: Tutor.stepKind(beat.annotation, hover: s.hover, reply: stepReply))
                    step?.quiz = s.quiz
                    step?.area = s.area
                }
            } else if let a = beat.annotation {
                let shot = Self.shot(a.screen, in: shots)
                drewWithTrace = false
                // A sketch may point at the screen too (screen.ring…), in these screenshots' pixels.
                if a.isSketch { noteCard?.setScreens(shots.map { Shell.SketchScreen(index: $0.index, screen: $0.screenID, scale: $0.scale) }) }
                if let (point, s) = await draw(a, shot: shot, sentence: beat.text) {
                    if !drewWithTrace { light.fly(to: point, clear: s?.radius ?? 16) }   // a traced mark already has the nib on it
                    step = s
                    near = point
                }
                // The mark leads its words: they start just after the pen touches down.
                let lead = min(0.9, strokeStarts.timeIntervalSinceNow + 0.12)
                if drewWithTrace, lead > 0 { await wait(lead) }
            }
            // Taken early (or superseded), or the reply broke off: this answer's remaining words are stale.
            guard t.gen == generation(), !t.failed else { return nil }
            if beat.annotation != nil { caption.floatIfCovering() }
            if !beat.text.isEmpty {
                t.shown += (t.shown.isEmpty ? "" : " ") + beat.text
                beatsPlaying = true
                lastSentence = beat.text
                t.sentences += 1
                // Like subtitles: the pane shows what is being said now, the previous sentence
                // faded above it. From the third sentence the answer moves into the notch,
                // if that wouldn't cover the work.
                if t.sentences >= 3, !caption.isDocked { caption.dockIfClear() }
                // With colours on, only the words the reply marked ([=name]) take a thing's colour;
                // in ink, the words of the mark's label stand out in the light's tint.
                let named = quantities.on ? [] : beat.annotation?.label.map { $0.split(separator: " ").map(String.init) } ?? []
                var colours: [Int: Colour] = [:]
                for (i, c) in Tutor.refWords(beat) { if let colour = quantities.colour(named: c) { colours[i] = colour } }
                // A tour: the light glides to each anchored control as its word lights.
                if beat.stops.isEmpty {
                    caption.onWordLit = nil
                } else {
                    let shot = Self.shot(beat.annotation?.screen ?? TagParser.cursorScreen, in: shots), stops = beat.stops
                    caption.onWordLit = { [weak self] i in
                        guard let self, let s = stops.first(where: { $0.word == i }) else { return }
                        trace("Tour: word \(i), light to \(Int(s.point.x)),\(Int(s.point.y))")
                        self.light.glide(to: shot.global(Tutor.clamp(s.point, in: shot.pixelSize)))
                    }
                }
                // A practice question with nothing drawn keeps the pane where it was.
                let stay = step?.quiz == true || (beat.practice && beat.annotation == nil)
                // Say how to answer: a click on screen, or (the answer line opens once the reply ends) typed.
                caption.practiceHow = step?.quiz == true ? "click it on screen" : nil
                let practice = beat.practice || step?.quiz == true
                caption.read(beat.text, named: named, at: anchor, near: near, wordsPerSecond: t.wordsPerSecond, colours: colours,
                             practice: practice, stay: stay, pauses: Set(beat.stops.map(\.word)))
                // Time to read it (and for the pen to finish) before the next beat.
                let words = beat.text.split(separator: " ").count
                let readUntil = Date().addingTimeInterval(Tutor.readingTime(words: words)
                    + Double(beat.stops.count) * Tokens.shared.caption.tourPause)
                let left = max(readUntil, traceEnds).timeIntervalSinceNow
                if left > 0 { await wait(left) }
                trace("Beat: \(beat.annotation.map { "\($0)" } ?? "(no drawing)") → \"\(beat.text)\"", content: true)
            }
            // pause() in this piece: the note says "go on", and the next sentence waits for the click.
            if case .sketch(_, let program, _)? = beat.annotation, Tutor.sketchPauses(program), t.gen == generation(), !t.failed {
                trace("Sketch: waiting for go on")
                waitingOnNote = true
                await noteCard?.waitForUser()
                if t.gen == generation() { waitingOnNote = false }   // else the new turn has let it go already
            }
            if beat.annotation != nil { t.drawings += 1 }
            return step
        }

        // MARK: Drawing

        /// Where a target's ring goes and how far round it a click counts: moved onto the
        /// control if snapping is on, else left where asked with the ring hugging the
        /// control under it (clicks anywhere on that control count).
        @MainActor
        func targetPlace(_ asked: CGPoint, radius: CGFloat, on screen: ScreenID, box: CGRect? = nil, label: String? = nil) async -> (center: CGPoint, radius: CGFloat, outline: CGRect?) {
            var found = await ui.snap(asked, on: screen, app: frontApp())
            // Claude gave the control's box: a control the app reports wins only if it fits it.
            // The box is often a few points off, its centre just past the control's edge, so the
            // app is asked round it too (`Tutor.probes`).
            if let box {
                var round = [found].compactMap { $0 }
                for p in Tutor.probes(round: box) {
                    if let r = await ui.snap(p, on: screen, app: frontApp()) { round.append(r) }
                }
                found = Tutor.bestFit(round, for: box)
                // Claude sometimes writes the box's centre where its top-left corner goes (the
                // renderer list as 720,97 for 404,86): read that way, does a control fit it?
                if found == nil {
                    let centred = Tutor.asCentred(box)
                    var alt: [CGRect] = []
                    for p in [CGPoint(x: centred.midX, y: centred.midY)] + Tutor.probes(round: centred) {
                        if let r = await ui.snap(p, on: screen, app: frontApp()) { alt.append(r) }
                    }
                    if let r = Tutor.bestFit(alt, for: centred) { return (asked, Tutor.clickReach(radius: radius, outline: r, from: asked), r) }
                }
                // Far smaller than the control it sits in: the box stays, moved onto its row.
                if found == nil, let moved = Tutor.ontoRow(box, of: round), moved != box { return (asked, radius, moved) }
                // Nothing the app reports (QGIS's layer rows): the line its words are written on.
                let words = label.map(Tutor.screenWords) ?? ""
                if found == nil, !words.isEmpty, let line = await ui.textLine(words, near: box, on: screen) {
                    // The control its words are written on, when the app reports one: a button's
                    // label sits in its middle (Claude's OK box was 35 px to the right of OK).
                    if let r = await ui.snap(CGPoint(x: line.midX, y: line.midY), on: screen, app: frontApp()), Tutor.holdsWords(r, line: line, box: box) {
                        return (asked, radius, r)
                    }
                    let moved = Tutor.ontoLine(box, line: line)
                    if abs(moved.midY - box.midY) >= 2 || abs(moved.minX - box.minX) >= 2 { return (asked, radius, moved) }
                }
            }
            if settings.snap, let rect = found {
                return (CGPoint(x: rect.midX, y: rect.midY), max(radius, hypot(rect.width, rect.height) / 2 + 6), rect)
            }
            if found == nil, let box { return (asked, radius, box) }   // the app names nothing there: Claude's box
            // A control that fits the box is the one meant, even when the box's centre is off it.
            if box != nil, let rect = found { return (asked, Tutor.clickReach(radius: radius, outline: rect, from: asked), rect) }
            guard let rect = Tutor.outline(found, around: asked, radius: radius) else {
                // A point the app names nothing at: the row its words are written on, if they're
                // near (a circle 80 pt round QGIS's UK cities row covered the row below too).
                let words = label.map(Tutor.screenWords) ?? ""
                let near = CGRect(x: asked.x - radius, y: asked.y - 12, width: radius * 2, height: 24)
                if box == nil, !words.isEmpty, let line = await ui.textLine(words, near: near, on: screen), line.minX - 30 < asked.x, asked.x < line.maxX + 30 {
                    let row = CGRect(x: line.minX - 8, y: line.midY - max(10, line.height / 2 + 4), width: line.width + 16, height: max(20, line.height + 8))
                    return (asked, Tutor.clickReach(radius: radius, outline: row, from: asked), row)
                }
                return (asked, radius, nil)
            }
            return (asked, Tutor.clickReach(radius: radius, outline: rect, from: asked), rect)
        }

        /// Draws a target's ring without waiting on a slow app: it hugs the control at once
        /// when the search for it is quick, else it goes up as a circle and tightens onto the
        /// control when the search comes back (and the armed step's reach grows to match).
        @MainActor
        func drawTargetQuickly(_ asked: CGPoint, radius: CGFloat, label: String?, kind: Walkthrough.Step.Kind, on screen: ScreenID,
                               box: CGRect? = nil) async -> (center: CGPoint, radius: CGFloat, outline: CGRect?) {
            let search = Task { @MainActor in await self.targetPlace(asked, radius: radius, on: screen, box: box, label: label) }
            // Snapping moves the ring, which can't happen once it's up: that waits.
            let quick = settings.snap ? await search.value : await Self.first(search, within: Tutor.outlineWait)
            let place = quick ?? (asked, radius, box)
            if let quick {
                // How far Claude's box was from the control it meant, for reading a take: +x is
                // to its right, +y below it.
                let off = box.flatMap { b in quick.outline.map { o in o == b ? "" : String(format: " (Claude's box %+.0f,%+.0f pt off)", b.midX - o.midX, o.midY - b.midY) } } ?? ""
                let fit = quick.outline.map { $0 == box ? "fits Claude's \(Int($0.width))×\(Int($0.height)) box" : "hugs a \(Int($0.width))×\(Int($0.height)) control" + off }
                trace("Ring at \(Int(asked.x)),\(Int(asked.y)): " + (fit ?? "no control under it"))
            }
            if kind == .double {
                overlay.drawTarget(place.center, radius: place.radius, label: label, snapped: place.outline, verb: "Double-click", on: screen, delay: 0)
            } else {
                overlay.drawTarget(place.center, radius: place.radius, label: label, snapped: place.outline, hover: kind == .hover, on: screen, delay: 0)
            }
            if quick == nil {
                trace("Ring drawn before the control under it was found.")
                Task { @MainActor in
                    let late = await search.value
                    trace("Ring at \(Int(asked.x)),\(Int(asked.y)), late: " + (late.outline.map { "tightens onto a \(Int($0.width))×\(Int($0.height)) control" } ?? "no control under it"))
                    guard let outline = late.outline, outline != box, self.lesson?.armed?.center == asked else { return }
                    self.overlay.tightenTarget(to: outline, on: screen)
                    self.lesson?.armed?.radius = late.radius
                    if box != nil { self.settleArea(Tutor.boxReach(outline, exact: true)) }
                }
            }
            return place
        }

        /// A reply's keys and menu paths, as the front app really has them (`MenuKeys.fix`).
        func checkedKeys(_ text: String) -> String {
            guard let menus else { return text }
            let fixed = MenuKeys.fix(text, with: menus).text
            // A menu path is walked, and the walk takes the step: no "tell me when it's open".
            return MenuKeys.path(namedIn: fixed, in: menus) == nil ? fixed : MenuKeys.withoutReportBack(fixed)
        }

        /// Reads the front app's menus for this turn, keeps them for checking the reply, and
        /// returns what to tell Claude about them (the shortcuts, and the items `words` name).
        /// Never holds the turn up for long: a slow app's menus are the last ones read, or none.
        @MainActor
        func readMenus(about words: String) async -> String? {
            menus = nil
            guard let app = frontApp(), app.pid != ownPID else { return nil }
            let read = Task { @MainActor in await self.ui.menus(for: app) }
            guard let items = await Self.first(read, within: 0.4) ?? nil, !items.isEmpty else { return nil }
            let index = MenuKeys.Index(app: app.name ?? "the app", items: items,
                                       hosts: Tutor.isTerminal(bundleID: app.bundleID) || ui.isBrowser(app))
            menus = index
            return settings.context ? MenuKeys.note(index, about: words) : nil
        }

        /// A task's value if it comes within `seconds`, else nil (the task carries on).
        @MainActor
        static func first<T>(_ task: Task<T, Never>, within seconds: TimeInterval) async -> T? {
            let gate = Gate()
            return await withCheckedContinuation { c in
                Task { @MainActor in let v = await task.value; if gate.pass() { c.resume(returning: v) } }
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
                    if gate.pass() { c.resume(returning: nil) }
                }
            }
        }

        @MainActor final class Gate {
            private var used = false
            func pass() -> Bool { defer { used = true }; return !used }
        }

        /// Draws an annotation; returns the global point the light should go to,
        /// and the lesson step if it is a TARGET, HOVER or QUIZ.
        @MainActor
        public func draw(_ a: Annotation, shot: any Shell.Screenshot, sentence: String) async -> (CGPoint, Walkthrough.Step?)? {
            guard screens.frame(of: shot.screenID) != nil else { return nil }
            let screen = shot.screenID
            // One meaning, one colour: in an explanation each named thing keeps its colour
            // across its mark, its label, the light, the caption word and formula letters.
            let lightPage = shot.lightness(near: Tutor.spot(of: a)) > 0.55
            let colour = quantities.colour(for: a, lightPage: lightPage)
            overlay.setInk(colour, letters: quantities.letters(lightPage: lightPage), on: screen)
            if quantities.on, let colour { light.glow(quantities.colour(named: a.label) ?? colour) }
            // Snapping (off by default: the eval found it loses more hits than it saves).
            let snapOn = settings.snap, app = frontApp()
            func snapped(_ g: CGPoint) async -> CGRect? {
                snapOn ? await ui.snap(g, on: screen, app: app) : nil
            }
            func global(_ p: CGPoint) -> CGPoint { shot.global(Tutor.clamp(p, in: shot.pixelSize)) }

            // The place of a part of Navi's note, used as screen pixels (2026-11-21: a box over
            // a terminal, meant for the note's "Purge / Cold pull" table): nothing is drawn.
            if let box = Tutor.box(of: a), notePlaces.contains(box) {
                trace("Not drawn\(a.label.map { " (\($0))" } ?? ""): that box is a part of the note, not a place on screen.", content: true)
                return nil
            }

            switch a {
            case .sketch(let title, let program, let append):
                // A piece of a sketch on the note card beside the app: its statements draw across
                // the time its sentence takes to read, so the drawing follows the words.
                let reading = Tutor.readingTime(words: sentence.split(separator: " ").count)
                noteCard?.show(title: title, program: program, append: append, reading: reading, on: screen)
                trace("Sketch\(append ? " (more)" : title.map { " \"\($0)\"" } ?? ""): \(program.split(separator: "\n").count) lines over \(String(format: "%.1f", reading)) s", content: true)
                return nil
            case .open(let target, let app):
                guard errandsThisReply.opens < Self.opensPerReply else {
                    trace("Not opening \(target): this reply has opened enough.", content: true)
                    return nil
                }
                errandsThisReply.opens += 1
                if let problem = actions?.open(target, with: app) {
                    trace("Couldn't open \(target): \(problem)", content: true)
                } else {
                    trace("Opened \(target)\(app.map { " in \($0)" } ?? "")", content: true)
                    opened.append(target + (app.map { " in \($0)" } ?? ""))
                    // A file opened in a lesson belongs to it, and goes with its bookmark.
                    if let l = lesson, target.hasPrefix("/") || target.hasPrefix("~"), !l.files.contains(target) { l.files.append(target) }
                    errandUntil = Date().addingTimeInterval(Tutor.errandSettle)
                }
                return nil
            case .demo(let pts, let label, _):
                let g = pts.map(global)
                overlay.drawDemo(g, label: label, on: screen, delay: 0)
                return (g.last ?? .zero, nil)
            case .download(let url):
                // One offer at a time: the shell has one offer row, and a second would replace
                // the first with its answer never coming.
                guard errandsThisReply.downloads < Self.downloadsPerReply, !downloadPending else {
                    trace("Not offering \(url): \(downloadPending ? "an offer is still waiting for an answer" : "this reply has offered one already").", content: true)
                    return nil
                }
                errandsThisReply.downloads += 1
                downloadPending = true
                let asked = questionsAsked
                actions?.offerDownload(url) { [weak self] path, problem in
                    guard let self else { return }
                    self.downloadPending = false
                    // A download that lands after they've asked something new doesn't cut into it;
                    // the lesson's own follow-up turns still carry on from it.
                    guard asked == self.questionsAsked else { trace("Download finished after a new question: not carrying on."); return }
                    if let path { self.carryOn(Tutor.downloadedEvent(path)) }
                    else if let problem { trace("Download of \(url) didn't happen: \(problem)", content: true) }
                }
                return nil
            case .quiz(let p, let r, let label, _):
                // A practice question: nothing drawn and Navi doesn't move towards it, so
                // the answer isn't given away. The click is graded when it comes.
                let g = global(p)
                light.tint(.step)
                var step = Walkthrough.Step(center: g, radius: Walkthrough.Step.radius(image: r, scale: shot.scale), label: label ?? "the answer",
                                            hover: false, display: screen, sentence: sentence, armedAt: Date())
                step.quiz = true
                drewWithTrace = true   // so the caller doesn't fly Navi to it
                return (screens.pointerLocation(), step)

            case .point(let p, let label, _):
                var g = global(p)
                let rect = await snapped(g)
                if let rect { g = CGPoint(x: rect.midX, y: rect.midY) }
                overlay.drawPoint(g, label: label, snapped: rect, on: screen, delay: 0)
                return (g, nil)

            case .target(let p, let r, let label, _, let size, _), .hover(let p, let r, let label, _, let size):
                let hover: Bool
                if case .hover = a { hover = true } else { hover = false }
                let kind = Tutor.stepKind(a, hover: hover, reply: stepReply)
                let asked = global(p)
                let radius = Walkthrough.Step.radius(image: r, scale: shot.scale)
                let box = Self.box(p, size, in: shot)
                // Drawn already, the moment the reply named it (`armEarly`).
                let place = earlyTarget == asked ? await targetPlace(asked, radius: radius, on: screen, box: box, label: label)
                    : await drawTargetQuickly(asked, radius: radius, label: label, kind: kind, on: screen, box: box)
                light.tint(.step)
                var step = Walkthrough.Step(center: place.center, radius: place.radius, label: label ?? "the target", hover: hover,
                                            display: screen, sentence: sentence, armedAt: Date(), kind: kind)
                // A box target is judged by a box: the app's control if it fits, else Claude's.
                if let box { step.area = place.outline.map { Tutor.boxReach($0, exact: $0 != box) } ?? Tutor.boxReach(box) }
                return (place.center, step)

            case .highlight(let r, let label, _):
                let a = global(CGPoint(x: r.minX, y: r.minY))
                let b = global(CGPoint(x: r.maxX, y: r.maxY))
                let rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: max(1, abs(b.x - a.x)), height: max(1, abs(b.y - a.y)))
                // The light draws the outline itself, then the area fills in.
                let e = rect.insetBy(dx: -5, dy: -5)
                // Same corner order as the overlay draws it, so ink and light move together.
                // A line of text: the light runs along it as the highlighter sweeps behind.
                let wait = Tutor.highlightIsLine(rect)
                    ? traceStroke([CGPoint(x: e.minX, y: rect.midY), CGPoint(x: e.maxX, y: rect.midY)], on: screen)
                    : traceStroke([CGPoint(x: e.minX, y: e.minY), CGPoint(x: e.maxX, y: e.minY), CGPoint(x: e.maxX, y: e.maxY),
                                   CGPoint(x: e.minX, y: e.maxY), CGPoint(x: e.minX, y: e.minY)], on: screen)
                overlay.drawHighlight(rect, label: label, on: screen, delay: wait)
                light.roam(in: rect)
                return (CGPoint(x: rect.midX, y: rect.midY), nil)

            case .write(let p, let marked, _):
                let asked = global(p)
                // Parts of the working that belong to a named thing ("{demand: 120 − 3P}") take its colour.
                let (text, parts) = Formula.parts(marked)
                let colours = parts.compactMap { part in
                    quantities.colour(named: part.name, lightPage: lightPage).map { Shell.InkSpan(location: part.location, length: part.length, colour: $0) }
                }
                // The next step of working written where the last one is transforms it in
                // place; the pen hovers just above while the terms move.
                if let line = overlay.transformWrite(at: asked, to: text, colours: colours, on: screen) {
                    drewWithTrace = false
                    return (CGPoint(x: line.midX - 16, y: line.maxY + 26), nil)
                }
                let g = overlay.writeSpot(text, at: asked, on: screen)
                // The words come from the light's tip as it writes along the line.
                let width = overlay.writingWidth(text)
                let wait = traceStroke([CGPoint(x: g.x, y: g.y - 20), CGPoint(x: g.x + width, y: g.y - 20)], on: screen)
                overlay.write(text, colours: colours, at: g, anchor: asked, on: screen, delay: wait)
                return (CGPoint(x: g.x + width, y: g.y - 20), nil)

            case .shape(.circle, let pts, let label, let n) where Tutor.ringRadiusEdge(pts, in: shot.pixelSize) != nil:
                let edge = Tutor.ringRadiusEdge(pts, in: shot.pixelSize)!
                trace("Ring's edge read as a radius of \(Int(hypot(edge.x - pts[0].x, edge.y - pts[0].y)))")
                return await draw(.shape(.circle, [pts[0], edge], label: label, screen: n), shot: shot, sentence: sentence)

            case .shape(.circle, let pts, let label, let n) where Tutor.ringLooksLikeSize(pts, in: shot.pixelSize):
                // A ring wider than a third of the screen almost always means the model
                // wrote a width and height where the edge point goes: draw that box instead.
                let c = pts[0], size = pts[1]
                let box = CGRect(x: c.x - size.x / 2, y: c.y - size.y / 2, width: size.x, height: size.y)
                trace("Ring read as a \(Int(size.x))×\(Int(size.y)) box")
                return await draw(.highlight(box, label: label, screen: n), shot: shot, sentence: sentence)

            case .shape(.circle, let pts, let label, _) where pts.count >= 3:
                // A ring round the thing's box. The control the app reports there, when one
                // fits, is what the ring hugs (Claude's boxes are often a few points off); a
                // slow app isn't waited for, and the ring goes round Claude's box.
                let corners = [pts[0], pts[1], pts[2]].map(global)
                var box = Sketch.ringBox(corners) ?? .zero
                let centre = CGPoint(x: box.midX, y: box.midY), asked = box
                let search = Task { @MainActor in
                    await self.targetPlace(centre, radius: max(asked.width, asked.height) / 2, on: screen, box: asked, label: label)
                }
                if let found = await Self.first(search, within: Tutor.ringWait)?.outline, found != box {
                    trace(String(format: "Ring hugs a %.0f×%.0f control (Claude's box %+.0f,%+.0f pt off)", found.width, found.height,
                                 box.midX - found.midX, found.midY - box.midY))
                    box = found
                }
                // A thing at the screen's edge: the ring is kept whole, on the screen.
                let a = shot.global(.zero), b = shot.global(CGPoint(x: shot.pixelSize.width, y: shot.pixelSize.height))
                let frame = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
                if frame.width > 0, frame.height > 0 { box = Sketch.ringBox(box, keptOn: frame) }
                let ring = Sketch.ring(box)
                let wait = traceStroke(Sketch.polyline(.circle, ring, sketchy: false), on: screen)
                overlay.drawShape(.circle, ring, label: label, on: screen, delay: wait)
                return (CGPoint(x: box.midX, y: box.midY), nil)

            case .shape(let kind, let pts, let label, _):
                var points = pts.map(global)
                if kind == .line, points.count == 2 {
                    let a = points[0], b = points[1]
                    let band = CGRect(x: min(a.x, b.x), y: min(a.y, b.y) - 24, width: abs(b.x - a.x), height: abs(b.y - a.y) + 48)
                    if let (p, q) = Tutor.underline(a, b, lines: await ui.textLines(across: band, on: screen)) {
                        trace("Line under the words: moved \(Int(a.y - p.y)) pt down")
                        points = [p, q]
                    }
                }
                let wait = traceStroke(Sketch.polyline(kind, points, sketchy: false), on: screen)
                overlay.drawShape(kind, points, label: label, on: screen, delay: wait)
                // The eye goes to a circle's centre and an arrow's tip.
                let focus = kind == .circle ? points[0] : kind == .arrow ? points[points.count - 1]
                    : CGPoint(x: points.map(\.x).reduce(0, +) / CGFloat(points.count), y: points.map(\.y).reduce(0, +) / CGFloat(points.count))
                return (focus, nil)
            }
        }

        /// The light glides to the start of a stroke and travels along it; the ink is
        /// timed to follow right behind. Returns the delay before the ink starts.
        private func traceStroke(_ pts: [CGPoint], on screen: ScreenID) -> TimeInterval {
            drewWithTrace = settings.buddy && pts.count > 1
            guard drewWithTrace else { overlay.setStrokeTime(0.5, on: screen); return 0 }
            let stroke = light.traceTime(pts)
            overlay.setStrokeTime(stroke, on: screen)
            let wait = light.trace(pts)
            traceEnds = Date().addingTimeInterval(wait + stroke)
            strokeStarts = Date().addingTimeInterval(wait)
            return wait
        }
    }
}

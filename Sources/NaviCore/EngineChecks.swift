import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Whole answers played through the engine on the fake shell, with scripted
/// replies from "Claude": what's drawn, said and armed, in order. No screen, no
/// waiting, on any platform (`navi-core-check` runs them).
public enum EngineChecks {
    @MainActor
    public static func run(_ check: (String, Bool) -> Void) async {
        /// A fresh engine on a fake shell, answering every turn with `reply`
        /// (streamed in two halves, as a real reply arrives in pieces).
        func setUp(_ reply: String) -> (Tutor.Engine, FakeShell) {
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.wait = { _ in }
            e.send = { _, _, onText in
                // Streamed: the shell hears each piece before the reply is complete.
                onText(String(reply.prefix(reply.count / 2)))
                try? await Task.sleep(nanoseconds: 5_000_000)
                onText(reply)
                try? await Task.sleep(nanoseconds: 5_000_000)
                return reply
            }
            return (e, fake)
        }
        func play(_ e: Tutor.Engine, _ fake: FakeShell, explain: Bool = false) async -> Tutor.Engine.Played? {
            let shots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
            return try? await e.playTurn([], shots: shots, anchor: CGPoint(x: 700, y: 450), gen: 0, explain: explain,
                                         kind: .lessonStep)
        }
        func said(_ fake: FakeShell) -> [String] { fake.log.filter { $0.hasPrefix("say ") } }

        // A lesson step: the target is drawn, its sentence read, and the step comes back to be armed.
        do {
            let (e, fake) = setUp("[TARGET:200,100,30:Export] Click Export, since that saves the map.")
            var early = false
            e.onEarlyStep = { _ in early = true }
            let played = await play(e, fake)
            check("engine: a lesson step is drawn and its sentence read",
                  fake.log.contains { $0.hasPrefix("target 100,850 r28 Export") } && said(fake) == ["say Click Export, since that saves the map."])
            check("engine: the step comes back to be armed, on the right display", played?.step?.label == "Export" && played?.step?.display == 1)
            check("engine: a step is armed as soon as its tag arrives", early)
        }

        // A ring is given the thing's box and hugs it (2026-11-21, Bambu Studio: a circle round a
        // 600 pt line of text was 620 pt tall, over the whole dialog).
        do {
            let (e, fake) = setUp("[RING:160,180,80,40:save] The save button is up here.")
            _ = await play(e, fake)
            check("ring: a ring goes round the box it was given, not a circle as wide as the box is long",
                  fake.log.contains("shape circle 100,800;120,800;100,810 save on 1"))
        }
        // A thing at the screen's very edge (a terminal's first column, 2026-11-23): the ring is
        // pulled in so its loop stays whole on the screen.
        do {
            let (e, fake) = setUp("[RING:0,800,102,32:prompt] The prompt is down here.")
            _ = await play(e, fake)
            check("ring: at the screen's edge it is pulled in, not cut off",
                  fake.log.contains("shape circle 28,492;51,492;28,500 prompt on 1"))
        }
        do {
            let (e, fake) = setUp("[RING:160,180,80,40:save] The save button is up here.")
            fake.ui.controls = [CGRect(x: 78, y: 788, width: 48, height: 22)]
            _ = await play(e, fake)
            check("ring: it hugs the control the app reports there, when one fits the box",
                  fake.log.contains("shape circle 102,799;126,799;102,810 save on 1"))
        }
        do {
            let (e, fake) = setUp("[RING:160,180,80,40:save] The save button is up here.")
            fake.ui.controls = [CGRect(x: 78, y: 788, width: 48, height: 22)]
            fake.ui.snapDelay = 0.6
            _ = await play(e, fake)
            check("ring: a slow app isn't waited for, and the ring goes round Claude's box",
                  fake.log.contains("shape circle 100,800;120,800;100,810 save on 1"))
        }
        // The open note's parts are told to Claude with their places on the note's own sheet. A
        // screen mark with exactly one of those boxes was meant for the note (2026-11-21: a box
        // over a terminal for the note's "Purge / Cold pull" table): it isn't drawn.
        do {
            let (e, fake) = setUp("""
            [HIGHLIGHT:20,250,332,107:purge vs cold pull] A cold pull goes further.
            [HIGHLIGHT:40,60,200,100:the panel] The panel shows the size.
            [RING:20,250,332,107:purge vs cold pull] Still the table.
            """)
            e.notePlaces = Tutor.notePlaces(["p6 arrow at 160,150 70×0", "p7 compare \"Purge\" at 20,250 332×107, mint", "no place here"])
            _ = await play(e, fake)
            check("note: a note part's place reads as a box", e.notePlaces == [CGRect(x: 20, y: 250, width: 332, height: 107)])
            check("note: a mark with a note part's box isn't drawn on the screen, and its words are still said",
                  fake.log.filter { $0.hasPrefix("highlight ") }.count == 1 && !fake.log.contains { $0.hasPrefix("shape circle") }
                  && said(fake).count == 3)
        }

        // An explanation: several beats in order, docking from the third sentence.
        do {
            let (e, fake) = setUp("""
            [NAMES:a | b]
            [SHAPE:line:100,800;500,800:leg a] This side is a.
            [SHAPE:line:500,800;500,400:leg b] This side is b.
            [WRITE:600,300:a² + b² = c²] So a squared plus b squared is c squared.
            """)
            let played = await play(e, fake, explain: true)
            check("engine: an explanation's beats play in order", said(fake) == ["say This side is a.", "say This side is b.",
                                                                               "say So a squared plus b squared is c squared."])
            check("engine: marks come before their words", (fake.log.firstIndex { $0.hasPrefix("shape line") } ?? 99) < (fake.log.firstIndex { $0.hasPrefix("say ") } ?? 0))
            check("engine: the answer docks from the third sentence", fake.caption.isDocked && played?.drawings == 3)
            check("engine: explanation marks get their own colours", fake.log.contains { $0.hasPrefix("ink #") })
        }

        // Matching colours: a declared thing is one colour in its mark and its marked caption words.
        do {
            let (e, fake) = setUp("""
            [NAMES:a | b | c]
            [SHAPE:line:100,800;500,800:a] Side [=a]a is a leg.
            [SHAPE:line:500,800;500,400:side b] Side [=b]b is the other.
            [SHAPE:line:100,800;500,400:c] And [=c]c is the hypotenuse.
            """)
            _ = await play(e, fake)
            let blue = Tutor.Quantities.palette[0].dark, gold = Tutor.Quantities.palette[1].dark, red = Tutor.Quantities.palette[2].dark
            check("engine: declared things get colours in order", fake.log.filter { $0.hasPrefix("ink #") }.count == 3)
            check("engine: marked caption words take their thing's colour, the article stays ink",
                  fake.caption.colours == [[1: blue], [1: gold], [1: red]])
        }

        // Working with named parts: each part in its thing's colour, the markup never shown.
        do {
            let (e, fake) = setUp("""
            [NAMES:demand | supply]
            [SHAPE:line:100,100;500,500:demand] The [=demand]demand line slopes down.
            [WRITE:600,300:{demand: 120 − 3P} = {supply: 20 + 2P}] Set [=demand]demand equal to [=supply]supply.
            """)
            _ = await play(e, fake)
            let blue = Tutor.Quantities.palette[0].light, gold = Tutor.Quantities.palette[1].light   // the fake's pages are light
            check("engine: a named part of the working takes its thing's colour",
                  fake.overlay.written.first?.text == "120 − 3P = 20 + 2P"
                  && fake.overlay.written.first?.colours == [Shell.InkSpan(location: 0, length: 8, colour: blue),
                                                             Shell.InkSpan(location: 11, length: 7, colour: gold)])
        }

        // One thing pointed at: ink, whatever its label.
        do {
            let (e, fake) = setUp("[NAMES:save]\n[POINT:200,100:Save] The [=save]Save button is here.")
            _ = await play(e, fake)
            check("engine: one ring stays ink", fake.log.contains("ink default") && !fake.log.contains { $0.hasPrefix("ink #") }
                  && fake.caption.colours == [[:]])
        }

        // A NAMES that comes after a drawing is ignored: nothing is recoloured mid-answer.
        do {
            let (e, fake) = setUp("[POINT:200,100:a] This is a. [NAMES:a | b]\n[POINT:300,100:b] This is b.")
            _ = await play(e, fake)
            check("engine: a late NAMES stays ink", !fake.log.contains { $0.hasPrefix("ink #") })
        }

        // A lesson: a thing keeps its colour across steps; new things take a free colour.
        do {
            var reply = "[NAMES:field | save]\n[POINT:200,100:field] Type in the [=field]field, [TARGET:300,100,20:save] then click [=save]Save."
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.wait = { _ in }
            e.send = { _, _, onText in onText(reply); return reply }
            e.lesson = Walkthrough(goal: "export")
            _ = await play(e, fake)
            let save = e.quantities.colour(named: "save")
            reply = "[TARGET:300,200,20:OK] Click OK."
            _ = await play(e, fake)
            let okInk = e.quantities.colour(named: "ok") == nil
            reply = "[NAMES:layer | save]\n[POINT:100,100:layer] Pick the [=layer]layer, [TARGET:300,100,20:save] then [=save]Save."
            _ = await play(e, fake)
            check("engine: a lesson keeps a thing's colour across steps", save != nil && e.quantities.colour(named: "save") == save && okInk
                  && e.quantities.colour(named: "layer") == Tutor.Quantities.palette[2].dark)
            e.lesson = nil
            reply = "[NAMES:layer | save]\n[POINT:100,100:layer] Here."
            _ = await play(e, fake)
            check("engine: a new question starts its colours afresh", e.quantities.colour(named: "layer") == Tutor.Quantities.palette[0].dark)
        }

        // A tour: the light visits each anchor as its word lights.
        do {
            let (e, fake) = setUp("[HIGHLIGHT:100,100,600,200:mixer] Each strip has [@200,150]gain and a [@400,150]fader.")
            _ = await play(e, fake)
            check("engine: a tour glides to each stop", fake.log.filter { $0.hasPrefix("glide") }.count == 2)
        }

        // Your turn: the practice question is flagged, and no step is armed.
        do {
            let (e, fake) = setUp("""
            [WRITE:200,200:a² + b² = c²] Square the legs, add them, then take the root.
            [TRY:your turn] [WRITE:200,300:5² + 12² = c²] Your turn: with legs of 5 and 12, what's c?
            """)
            let played = await play(e, fake)
            check("engine: Your turn is flagged as practice", said(fake).last?.hasPrefix("say (your turn)") == true && played?.step == nil)
        }

        // A click-the-answer question: nothing drawn where the answer is.
        do {
            let (e, fake) = setUp("[TRY:point] [QUIZ:300,300,40:hypotenuse] Which side is the hypotenuse? Click it.")
            let played = await play(e, fake)
            check("engine: a quiz arms a step without drawing the answer",
                  played?.step?.quiz == true && !fake.log.contains { $0.hasPrefix("target") || $0.hasPrefix("point") }
                  && fake.caption.practiceHow == "click it on screen")
        }

        // Superseded: a newer generation makes the rest of the answer stale.
        do {
            let (e, fake) = setUp("[POINT:100,100:a] First. [POINT:200,200:b] Second.")
            var gen = 0
            e.generation = { gen }
            e.onReply = { _ in gen = 1 }
            let played = await play(e, fake)
            check("engine: a newer turn stops the old one's words", played == nil && said(fake).count <= 1)
        }

        // MARK: Lessons

        /// An engine on a fake shell for a lesson: its host, watch and pill
        /// are the fake's, and "Claude" answers each turn with the next of `replies`.
        func lessonSetUp(_ replies: [String]) -> (Tutor.Engine, FakeShell) {
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.wait = { _ in }
            e.host = fake.host
            e.lessonWatch = fake.watch
            e.topicPill = fake.pill
            e.frontApp = { fake.ui.app }
            e.actions = fake.errands
            var queue = replies
            e.send = { _, _, onText in
                let r = queue.isEmpty ? "" : queue.removeFirst()
                onText(r)
                try? await Task.sleep(nanoseconds: 2_000_000)
                return r
            }
            return (e, fake)
        }
        let lessonShots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
        func start(_ e: Tutor.Engine) async {
            try? await e.runTurn([], shots: lessonShots, goal: "save the map", anchor: .zero, gen: e.bump())
        }

        // A lesson: each step is armed and watched; a click on it takes the next; no step ends it.
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:Export] Click Export, since that saves the map.",
                                          "[TARGET:400,300,30:PNG] Now choose PNG.",
                                          "That's it: your map is saved."])
            await start(e)
            check("lesson: the caption says it's their move, and what", fake.caption.kicker == "YOUR MOVE · CLICK EXPORT")
            check("prompt: asking for help with a task gets a lesson", Prompt.system.contains("\"help me…\""))
            check("prompt: Navi teaches it rather than handing over to the app's own tutorial (2026-11-05, :Tutor)",
                  Prompt.system.contains("You are the tutorial") && Prompt.system.contains("don't read it back to them"))
            check("lesson: the step is armed and watched", e.lesson?.armed?.label == "Export" && fake.watch.watching?.label == "Export"
                  && e.lessonApp == 42 && e.lessonScreen == 1)
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await e.turn?.value
            check("lesson: a click on the step takes the next one", e.lesson?.armed?.label == "PNG" && e.lesson?.stepsTaken == 1)
            check("lesson: a taken step is ticked while Navi looks, before the next words",
                  fake.log.firstIndex(of: "step over: ✓ Export").map { i in fake.log[i...].contains { $0.contains("Now choose PNG") } } == true)
            e.graceUntil = nil
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await e.turn?.value
            check("lesson: a reply with no step finishes the lesson", e.lesson == nil && fake.log.contains("lesson ended"))
        }

        // A click marked with a POINT in a lesson is armed as a step, not left waiting on the card.
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:folder] Open the folder.", "[POINT:300,200:model file] Click the model file.", "Done."])
            await start(e)
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await e.turn?.value
            check("lesson: a POINT that says click is armed as a step", e.lesson?.armed?.label == "model file" && !fake.caption.waiting)
        }
        check("lesson: what counts as asking to click", Tutor.asksToClick("Click Save.") && Tutor.asksToClick("Double-click it.")
              && !Tutor.asksToClick("No need to click anything.") && !Tutor.asksToClick("The clicked file is open."))

        // A box target: the ring fits Claude's box when the app names no control there, and a
        // click anywhere on the box counts, but not one just outside it.
        do {
            let (e, fake) = lessonSetUp(["Open the drop-down. [TARGET:400,200,600,40:Renderer]", "Still closed: open the drop-down. [TARGET:400,200,600,40:Renderer]",
                                          "[TARGET:100,100,30:Graduated] Choose Graduated."])
            await start(e)
            check("box target: the ring fits Claude's box", fake.log.contains { $0.hasPrefix("target ") && $0.contains("Renderer") && $0.contains("hugging 300x20") })
            e.graceUntil = nil
            if let s = e.lesson?.armed { e.stepClicked(at: CGPoint(x: s.center.x, y: s.center.y + 50)) }
            check("box target: a click just above the box isn't the step", e.lesson?.stepsTaken == 0)
            await e.turn?.value
            e.graceUntil = nil
            if let s = e.lesson?.armed, s.label == "Renderer" { e.stepClicked(at: CGPoint(x: s.center.x - 140, y: s.center.y)) }
            await e.turn?.value
            check("box target: a click at the far end of the box is", e.lesson?.stepsTaken == 1 && e.lesson?.armed?.label == "Graduated")
        }
        do {
            let (e, fake) = lessonSetUp(["Open the drop-down. [TARGET:400,200,600,40:Renderer]"])
            fake.ui.control = CGRect(x: 205, y: 778, width: 290, height: 24)
            await start(e)
            check("box target: the app's control wins when it fits the box", fake.log.contains { $0.contains("Renderer") && $0.contains("hugging 290x24") })
        }
        do {
            let (e, fake) = lessonSetUp(["Open the drop-down. [TARGET:400,200,600,40:Renderer]"])
            fake.ui.control = CGRect(x: 230, y: 782, width: 60, height: 16)
            await start(e)
            check("box target: a small control inside the box doesn't", fake.log.contains { $0.contains("Renderer") && $0.contains("hugging 300x20") })
        }

        // The 4 Nov QGIS take, in its screenshot's pixels: Claude's boxes and the controls
        // really under them, measured from the screenshots.
        check("box fit: a box half a field low is still that field (Value, Method)",
              Tutor.fits(CGRect(x: 490, y: 114, width: 520, height: 20), box: CGRect(x: 490, y: 124, width: 520, height: 22))
                && Tutor.fits(CGRect(x: 490, y: 236, width: 547, height: 20), box: CGRect(x: 490, y: 246, width: 547, height: 22))
                && Tutor.fits(CGRect(x: 403, y: 86, width: 634, height: 22), box: CGRect(x: 403, y: 86, width: 634, height: 22)))
        check("box fit: but not a wide field round a small box, a narrower row, or the button below",
              !Tutor.fits(CGRect(x: 490, y: 114, width: 520, height: 20), box: CGRect(x: 999, y: 124, width: 16, height: 22))
                && !Tutor.fits(CGRect(x: 0, y: 149, width: 268, height: 15), box: CGRect(x: 60, y: 157, width: 418, height: 16))
                && !Tutor.fits(CGRect(x: 490, y: 140, width: 80, height: 60), box: CGRect(x: 490, y: 124, width: 520, height: 22)))
        // QGIS's Method list, measured: the current item lies over the drop-down, Size flush under it.
        let methodArea = CGRect(x: 527, y: 823, width: 614, height: 30)   // the drop-down and its click slack
        check("list rows: the row flush under a drop-down is the list's, the one over it is the drop-down's",
              !SnapRule.overControl(CGRect(x: 535, y: 802, width: 663, height: 24), methodArea)
                && SnapRule.overControl(CGRect(x: 535, y: 826, width: 663, height: 24), methodArea))
        check("box onto a line: words outside Claude's box bring it across to them, words inside leave it",
              Tutor.ontoLine(CGRect(x: 750, y: 146, width: 520, height: 22), line: CGRect(x: 500, y: 140, width: 30, height: 14))
                == CGRect(x: 492, y: 136, width: 520, height: 22)
                && Tutor.ontoLine(CGRect(x: 490, y: 146, width: 520, height: 22), line: CGRect(x: 500, y: 140, width: 30, height: 14)).minX == 490
                && Tutor.ontoLine(CGRect(x: 94, y: 170, width: 199, height: 16), line: CGRect(x: 0, y: 165, width: 170, height: 14)).minX == 94)
        do {
            // Self-driven take B: Claude's OK box was 35 px right of QGIS's OK button, the ring
            // was Claude's box moved onto the line, and a click in its middle hit the button's edge.
            let (e, fake) = lessonSetUp(["Click OK to close the dialog. [STEP:click:1000,771,72,22:OK]"])
            let ok = CGRect(x: 482.5, y: 509.5, width: 36, height: 10)   // pixels 965,761,72,20
            fake.ui.controls = [ok]
            fake.ui.lines["OK"] = CGRect(x: 495, y: 512, width: 11, height: 5)
            await start(e)
            check("box target: the control under the step's words is the one meant",
                  fake.log.contains { $0.contains(" OK ") && $0.contains("hugging 36x10") } && e.lesson?.armed?.ring.contains(CGPoint(x: ok.midX, y: ok.midY)) == true)
        }
        do {
            // A point target the app names nothing at: the ring hugs the row its words are on.
            let (e, fake) = lessonSetUp(["Double-click the UK cities layer. [STEP:double:172,314:UK cities layer]"])
            fake.ui.lines["UK cities"] = CGRect(x: 80, y: 745, width: 60, height: 12)
            await start(e)
            check("point target: a row the app doesn't report is ringed by its words, not a big circle",
                  fake.log.contains { $0.contains("UK cities layer") && $0.contains("hugging 76x20") })
        }
        do {
            // Fresh batch take 1: the renderer list as 720,97 (its centre) for 404,86 (its corner).
            let (e, fake) = lessonSetUp(["Open the renderer list. [STEP:click:720,97,633,20:the renderer list]"])
            let list = CGRect(x: 202, y: 846, width: 317, height: 11)   // pixels 404,86,634,22
            fake.ui.controls = [list]
            await start(e)
            check("box target: a box written by its centre finds the control it means",
                  fake.log.contains { $0.contains("renderer list") && $0.contains("hugging 317x11") })
        }
        check("list rows: a row named by the start of the word is the item, one word only",
              SnapRule.sameWord("pop", "population") && SnapRule.sameWord("population", "pop")
                && !SnapRule.sameWord("po", "population") && !SnapRule.sameWord("size from", "size") && !SnapRule.sameWord("color", "size"))
        check("probes: round the box, higher by a small button's height, and to either side",
              Tutor.probes(round: CGRect(x: 0, y: 0, width: 40, height: 20)).contains(CGPoint(x: 20, y: 22))
                && Tutor.probes(round: CGRect(x: 0, y: 0, width: 40, height: 20)).contains(CGPoint(x: 10, y: 10)))
        check("screen words: a label is written without its article or the kind of control",
              Tutor.screenWords("the UK cities layer") == "UK cities" && Tutor.screenWords("Classify") == "Classify"
                && Tutor.screenWords("the Value drop-down") == "Value" && Tutor.screenWords("Cancel button") == "Cancel")
        do {
            // The first self-driven take: Claude's box for the UK cities row sat on the line
            // between it and OpenStreetMap, and QGIS reports no rows. The words are read off the screen.
            let (e, fake) = lessonSetUp(["Double-click the UK cities layer. [STEP:double:172,314,366,32:UK cities layer]"])
            fake.ui.lines["UK cities"] = CGRect(x: 100, y: 747, width: 60, height: 12)   // the row above the box's middle (745)
            await start(e)
            check("box onto a line: a row the app doesn't report is found by its words",
                  fake.log.contains { $0.contains("UK cities layer") && $0.contains("hugging 183x16") }
                    && abs((e.lesson?.armed?.ring.midY ?? 0) - 753) < 1)
        }
        check("box onto a row: the Value arrow's box, half a field low, moves onto the field's row; a box on no control doesn't",
              Tutor.ontoRow(CGRect(x: 999, y: 124, width: 16, height: 22), of: [CGRect(x: 490, y: 114, width: 520, height: 20)])
                == CGRect(x: 999, y: 114, width: 16, height: 20)
                && Tutor.ontoRow(CGRect(x: 999, y: 124, width: 16, height: 22), of: [CGRect(x: 490, y: 300, width: 520, height: 20)]) == nil
                && Tutor.ontoRow(CGRect(x: 1200, y: 124, width: 16, height: 22), of: [CGRect(x: 490, y: 114, width: 520, height: 20)]) == nil)
        check("box fit: of two rows the box straddles, the one it covers more",
              Tutor.bestFit([CGRect(x: 490, y: 137, width: 516, height: 20), CGRect(x: 490, y: 117, width: 516, height: 20)],
                            for: CGRect(x: 490, y: 132, width: 516, height: 20)) == CGRect(x: 490, y: 137, width: 516, height: 20))
        do {
            // Claude's Value box from the take (half a field low): its centre misses the field, a
            // probe above it finds it, and the ring hugs the field.
            let (e, fake) = lessonSetUp(["Click the Value field. [TARGET:490,124,520,22:Value field]",
                                          "Still closed: click the Value field. [TARGET:490,124,520,22:Value field]", "Now pick pop. [TARGET:490,140,520,20:pop]"])
            let field = CGRect(x: 245, y: 833, width: 260, height: 10)   // pixels 490,114,520,20
            fake.ui.controls = [field]
            await start(e)
            check("box target: a box half a field low rings the field", fake.log.contains { $0.contains("Value field") && $0.contains("hugging 260x10") })
            e.graceUntil = nil
            e.stepClicked(at: CGPoint(x: field.midX, y: field.maxY + 5))
            check("box target: a click just past the app's control isn't the step", e.lesson?.stepsTaken == 0)
            await e.turn?.value
            e.graceUntil = nil
            e.stepClicked(at: CGPoint(x: field.midX, y: field.maxY - 2))
            await e.turn?.value
            check("box target: a click on it is", e.lesson?.stepsTaken == 1)
        }

        // [DONE]: the lesson ends with no card, says so, and its finishing marks go.
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:Apply] Click Apply to see the bigger dots.",
                                          "[DONE] [HIGHLIGHT:100,100,400,300:bigger cities] That worked: the big cities have big dots now."])
            await start(e)
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await e.turn?.value
            for _ in 0..<5 { await Task.yield() }
            check("[DONE]: the lesson ends with no pause card, says DONE, and the marks go",
                  e.lesson == nil && !fake.caption.waiting && fake.caption.kicker == "DONE" && fake.log.last == "clear all")
        }

        // A double-click step: one click selects, so only the double-click takes it.
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:mujoco dmg] Double-click the disk image to open it.", "[TARGET:400,300,30:MuJoCo] Now drag MuJoCo."])
            await start(e)
            check("double-click step: the ring and the kicker say double-click",
                  fake.log.contains("target verb Double-click: mujoco dmg") && fake.caption.kicker == "YOUR MOVE · DOUBLE-CLICK MUJOCO DMG")
            if let s = e.lesson?.armed { e.stepClicked(at: s.center, clicks: 1) }
            check("double-click step: a single click doesn't take it, and says how",
                  e.lesson?.armed?.label == "mujoco dmg" && e.lesson?.stepsTaken == 0
                  && fake.caption.kicker == "YOUR MOVE · TWO QUICK CLICKS ON MUJOCO DMG")
            if let s = e.lesson?.armed { e.stepClicked(at: s.center, clicks: 2) }
            await e.turn?.value
            check("double-click step: the double-click does", e.lesson?.stepsTaken == 1)
        }

        // A miss in the lesson's app: judge by the screen, so look again (once).
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:Export] Click Export.", "[TARGET:200,100,30:Export] It's still here: click Export."])
            await start(e)
            e.stepClicked(at: CGPoint(x: 1300, y: 100))
            await e.turn?.value
            check("lesson: a miss in the app looks again", e.looksThisStep == 1 && fake.log.contains("working Looking again…")
                  && e.lesson?.armed?.label == "Export")
        }

        // A click in another app: the step waits. That app coming forward over the step pauses
        // the lesson on its card; Stop ends it.
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:Export] Click Export."])
            await start(e)
            fake.ui.owner = 99
            e.stepClicked(at: CGPoint(x: 1300, y: 100))
            check("lesson: a click in another app leaves the step waiting", !e.lessonPaused && e.lesson?.armed?.label == "Export")
            e.appCameForward(pid: 99, name: "Notes", display: 1)
            check("lesson: that app coming forward over the step pauses it on the card", e.lessonPaused && fake.caption.waiting && e.lesson?.armed == nil)
            e.pauseChoice(.stop)
            check("lesson: Stop on the card ends it", e.lesson == nil && !fake.caption.waiting && fake.log.contains("clear screen"))
        }

        // Work the app can't see: the lesson waits on the card for "I did it".
        do {
            let (e, fake) = lessonSetUp(["[HIGHLIGHT:100,100,400,200:slider] Drag the slider until it looks right, then say continue."])
            await start(e)
            check("lesson: a manual step waits on the card", e.lessonPaused && fake.log.contains("waiting: When you're ready"))
        }

        // A step that's a scroll: it waits for a scroll in the lesson's app, then moves on.
        do {
            let (e, fake) = lessonSetUp(["[POINT:300,500:Export] Scroll down to Export, near the bottom of the panel.",
                                          "[TARGET:300,200,30:Export] There it is: click Export."])
            await start(e)
            check("scroll step: a scroll instruction waits for a scroll, not for continue",
                  e.scrollStep != nil && !e.lessonPaused && fake.caption.kicker == "YOUR MOVE · SCROLL TO EXPORT")
            fake.ui.owner = 99
            e.scrolled(80)
            check("scroll step: scrolling another app doesn't count", e.scrollStep != nil && e.rePlaceWork == nil)
            fake.ui.owner = 42
            e.scrolled(15)
            check("scroll step: a nudge of the wheel doesn't count", e.rePlaceWork == nil)
            fake.ui.shows = false
            e.scrolled(60)
            e.scrollPaused()
            try? await Task.sleep(nanoseconds: 30_000_000)
            check("scroll step: while what they're scrolling to isn't in view, it waits quietly",
                  e.scrollStep != nil && fake.caption.kicker == "KEEP SCROLLING · EXPORT" && e.lesson?.stepsTaken == 0)
            fake.ui.shows = true
            e.scrolled(60)
            e.scrollPaused()
            try? await Task.sleep(nanoseconds: 30_000_000)
            await e.turn?.value
            check("scroll step: scrolling the app moves on to the next step", e.scrollStep == nil && e.lesson?.armed?.label == "Export"
                  && e.lesson?.stepsTaken == 1)
        }
        // A scroll while Navi is still reading the instruction counts: it's armed when the reply arrives.
        do {
            let (e, _) = lessonSetUp(["[POINT:300,500:Export] Scroll down to Export.", "[TARGET:300,200,30:Export] Click Export."])
            e.armActEarly("[POINT:300,500:Export] Scroll down to Export.", inLesson: true, goal: "export")
            check("scroll step: armed as the reply arrives, before it's read", e.scrollStep != nil)
        }
        // A typing step: typing in the lesson's app, then a pause, moves on; and nothing waits silently.
        do {
            let (e, fake) = lessonSetUp(["[POINT:642,286:search] Type export in the search field.",
                                          "[TARGET:300,200,30:Export Vocabulary] Click Export Vocabulary."])
            await start(e)
            check("typing step: a typing instruction waits for typing, and says so",
                  e.typeStep != nil && fake.caption.kicker == "YOUR MOVE · TYPE IT IN")
            e.typed(returnKey: false, pid: 99)
            check("typing step: typing in another app doesn't count", e.typedWork == nil)
            e.typed(returnKey: true, pid: 42)
            e.typedWork?.perform()
            await e.turn?.value
            check("typing step: typing in the app moves on", e.typeStep == nil && e.lesson?.armed?.label == "Export Vocabulary")
        }
        // What Navi saw is what Claude is told (2026-11-23: Return was pressed, Neovim left ":e" on its
        // bottom line, and Claude asked for Return again). The record says what was asked and what was
        // seen, never what was typed.
        do {
            let (e, _) = lessonSetUp(["[STEP:type:the Neovim command line] Neovim never checked the file's type. Press Escape, then type :e and press Return to reopen the file.",
                                      "[STEP:type:the Neovim command line] Now press Return to run it.",
                                      "[STEP:type:the Neovim command line] Type :syntax on to switch colours on.",
                                      "[STEP:type:the Neovim command line] Type :set ft=python and press Return.",
                                      "All set."])
            var sent: [String] = []
            let reply = e.send
            e.send = { content, kind, onText in
                sent.append(content.compactMap { $0["text"] as? String }.joined(separator: "\n"))
                return try await reply(content, kind, onText)
            }
            await start(e)
            check("typing step: it keeps what the step asked", e.typeAsked?.place == "the Neovim command line"
                  && e.typeAsked?.said == "Press Escape, then type :e and press Return to reopen the file.")
            for returnKey in [false, false, false, true] { e.typed(returnKey: returnKey, pid: 42) }
            e.typedWork?.perform()
            await e.turn?.value
            let first = sent.last ?? ""
            check("typing step: a Return Navi saw is told to Claude, and never asked for again",
                  first.contains("Just now: the user typed and pressed Return in the app: Navi saw the key")
                  && first.contains("Never ask them to press Return for it again"))
            check("typing step: the record says what was asked and what was seen, not a click on a placeholder",
                  first.contains("1. Asked: \"Press Escape, then type :e and press Return to reopen the file.\" They typed in the Neovim command line and pressed Return.")
                  && !first.contains("the typing"))
            // The next step is only Return.
            e.typed(returnKey: true, pid: 42)
            e.typedWork?.perform()
            await e.turn?.value
            let second = sent.last ?? ""
            check("typing step: Return on its own is told as Return on its own",
                  second.contains("Just now: the user pressed Return in the app")
                  && second.contains("2. Asked: \"Now press Return to run it.\" They pressed Return in the Neovim command line."))
            // Typing that stops with no Return: Claude is told Return wasn't seen.
            for _ in 0..<3 { e.typed(returnKey: false, pid: 42) }
            e.typedWork?.perform()
            await e.turn?.value
            let third = sent.last ?? ""
            check("typing step: no Return seen is said too",
                  third.contains("Navi hasn't seen Return pressed since you gave the step")
                  && third.contains("3. Asked: \"Type :syntax on to switch colours on.\" They typed in the Neovim command line; Return not seen."))
            // Return, then more typing: the last text isn't entered yet.
            for returnKey in [false, true, false, false] { e.typed(returnKey: returnKey, pid: 42) }
            e.typedWork?.perform()
            await e.turn?.value
            check("typing step: typing on after a Return isn't called entered",
                  (sent.last ?? "").contains("typed more, and Navi hasn't seen Return since")
                  && (sent.last ?? "").contains("pressed Return, and typed more without Return since."))
            // Keys in another app never count towards what was seen.
            check("typing step: the counts start again with each step", e.typeKeys == 0 && e.typeReturns == 0 && !e.typeEndedOnReturn)
        }
        // The caption is the conversation (2026-11-05): the Navi key replies under Navi's words,
        // keeping what's drawn and the lesson, and what's typed goes back as a reply to it.
        do {
            let (e, fake) = lessonSetUp([])
            var queue = ["[TARGET:200,100,30:Export] Click Export, since that saves the map.",
                         "[TARGET:400,300,30:PNG] Now choose PNG.",
                         "[TARGET:400,300,30:PNG] PNG keeps the map sharp. Choose PNG."]
            var sent: [String] = []
            var sends = 0
            e.send = { content, _, onText in
                sends += 1
                sent.append("\(content)")
                if sends == 2 { await MainActor.run { _ = e.interject() } }   // the Navi key while it answers
                let r = queue.isEmpty ? "" : queue.removeFirst()
                onText(r)
                try? await Task.sleep(nanoseconds: 2_000_000)
                return r
            }
            check("reply line: nothing on screen to reply to, so the Navi key opens the ask bar as before", !e.interject())
            await start(e)
            check("reply line: after an answer with no question, the line rests under the words", fake.caption.resting)
            fake.clearLog()
            check("reply line: the Navi key opens it, taking nothing down",
                  e.interject() && fake.caption.replying && !fake.log.contains("clear all") && e.lesson?.armed?.label == "Export")
            fake.caption.endAnswer()
            // A look on its way (the step taken), cut in on: the look goes quiet, what was said is kept.
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await e.turn?.value
            check("reply line: cutting in while Navi works says Paused and keeps the sentence",
                  fake.caption.replying && fake.caption.kicker == "Paused" && e.cutIn != nil && e.lesson != nil)
            e.ask(Tutor.Engine.Asking(question: "wait, why PNG?", fromCard: false, inLine: true, anchor: .zero,
                                      screenshots: { lessonShots }, context: { (nil, nil) }))
            await e.turn?.value
            check("reply line: the reply carries the lesson and tells Claude what it cut in on",
                  e.lesson?.armed?.label == "PNG" && sent.last?.contains("on the reply line under your words, cutting in while you were saying") == true
                  && sent.last?.contains("waiting") == false && e.cutIn == nil)
        }
        // Cut in, then no reply (2026-11-20): the line put away left "Paused" up for good, with
        // no reading time, no × and no chips. A plain answer ends there; a lesson waits on its card.
        do {
            let (e, fake) = lessonSetUp([])
            e.send = { _, _, onText in
                let r = "The ci command changes what's inside the quotes. Then it looks outward for the nearest pair."
                onText(r)
                await MainActor.run { _ = e.interject() }   // the Navi key while it answers
                try? await Task.sleep(nanoseconds: 2_000_000)
                return r
            }
            fake.caption.show(status: "An earlier answer.", at: .zero)
            e.ask(Tutor.Engine.Asking(question: "how does ci work?", fromCard: false, inLine: false, anchor: .zero,
                                      screenshots: { lessonShots }, context: { (nil, nil) }))
            await e.turn?.value
            check("cut in, no reply: cutting in on a plain answer says Paused, with no lesson",
                  fake.caption.kicker == "Paused" && e.quietForReply && e.lesson == nil && !e.beatsPlaying)
            fake.clearLog()
            fake.caption.endAnswer()
            e.replyPutAway()
            check("cut in, no reply: the line put away ends the answer, so it has its × and its reading time",
                  fake.caption.kicker == nil && fake.log.contains("done") && fake.log.contains("answer left") && !e.quietForReply)
            check("cut in, no reply: what they cut in on is still told to Claude if they reply later", e.cutIn != nil)
            fake.clearLog()
            e.replyPutAway()
            check("cut in, no reply: putting a later line away does nothing more", !fake.log.contains("answer left"))
        }
        do {
            let (e, fake) = lessonSetUp([])
            var queue = ["[TARGET:200,100,30:Export] Click Export, since that saves the map.",
                         "[TARGET:400,300,30:PNG] Now choose PNG."]
            var sends = 0
            e.send = { _, _, onText in
                sends += 1
                if sends == 2 { await MainActor.run { _ = e.interject() } }   // the Navi key while it looks
                let r = queue.isEmpty ? "" : queue.removeFirst()
                onText(r)
                try? await Task.sleep(nanoseconds: 2_000_000)
                return r
            }
            await start(e)
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await e.turn?.value
            check("cut in, no reply: a lesson cut in on mid-look has no step and says Paused",
                  fake.caption.kicker == "Paused" && e.lesson != nil && e.lesson?.armed == nil && !e.lessonPaused)
            fake.caption.endAnswer()
            e.replyPutAway()
            check("cut in, no reply: the lesson waits on its card, with the chips as the way on",
                  e.lessonPaused && fake.caption.waiting && fake.caption.kicker?.hasPrefix("Paused") == true)
        }
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:Export] Click Export, since that saves the map."])
            await start(e)
            _ = e.interject()   // nothing playing: the reply line opens, nothing is cut in on
            fake.caption.endAnswer()
            fake.clearLog()
            e.replyPutAway()
            check("cut in, no reply: a line opened with nothing playing changes nothing when put away",
                  fake.caption.kicker == "YOUR MOVE · CLICK EXPORT" && e.lesson?.armed?.label == "Export" && !fake.log.contains("answer left"))
        }
        // ":Tu", a pause, "tor", Return (2026-11-05): a step that says press Enter waits for it, and
        // typing while the next reply is on its way means it saw old text, so Navi looks again.
        check("typing step: a step that says press Enter waits for Enter, not a pause",
              Tutor.asksForReturn("Type :Tutor and press Enter in the nvim window.") && Tutor.asksForReturn("then hit Return")
              && !Tutor.asksForReturn("Type export in the search field.") && !Tutor.asksForReturn("Enter your name in the box.")
              && Tutor.typingWait(returnKey: false, wantsReturn: true) > 5 && Tutor.typingWait(returnKey: false, wantsReturn: false) >= 2
              && Tutor.typingWait(returnKey: true, wantsReturn: true) < 1)
        do {
            let (e, fake) = lessonSetUp([])
            var queue = ["[POINT:211,792:command line] Type :Tutor and press Enter.",
                         "[STEP:type:the command line] Keep typing the rest of :Tutor.",
                         "[TARGET:300,200,30:Lesson 1] Click Lesson 1."]
            var sends = 0
            e.send = { _, _, onText in
                sends += 1
                if sends == 2 { await MainActor.run { e.keyPressed(returnKey: false, pid: 42) } }   // still typing as it answers
                let r = queue.isEmpty ? "" : queue.removeFirst()
                onText(r)
                try? await Task.sleep(nanoseconds: 2_000_000)
                return r
            }
            await start(e)
            check("typing step: armed knowing it wants Enter", e.typeWantsReturn)
            check("lesson: a typing step in the first reply tells the shell a lesson started, so Esc is the app's (Neovim, 2026-11-05)",
                  fake.log.contains("lesson started"))
            e.typed(returnKey: true, pid: 42)
            e.typedWork?.perform()
            await e.turn?.value
            check("typing step: typing while the reply was on its way looks again rather than saying \"keep typing\"",
                  sends == 3 && e.lesson?.armed?.label == "Lesson 1" && !e.typeWantsReturn)
        }
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:General] Click General.",
                                          "[HIGHLIGHT:760,425,420,300:list] Have a look through these rows."])
            await start(e)
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await e.turn?.value
            check("lesson: a step Navi can't see waits on the chips, never silently", e.lessonPaused && fake.caption.waiting)
            check("chips: a step Navi can't see waits beside the work, with its words still up",
                  !fake.caption.waitedAway && fake.caption.isShowing && fake.caption.kicker == "When you're ready")
            e.hidePause()
            check("chips: carrying on puts the chips away but leaves the words", !fake.caption.waiting && fake.caption.isShowing)
        }
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:Layers] Click Layers."])
            await start(e)
            e.pauseLesson(why: "switched away")
            check("chips: stepping away keeps the words up at the top with the chips, not a separate card",
                  e.lessonPaused && fake.caption.waiting && fake.caption.waitedAway && fake.caption.isShowing
                  && fake.caption.kicker == "Paused · Layers" && fake.caption.pinned == nil)
            e.pauseChoice(.stop)
            check("chips: Stop ends the lesson and the chips with it", e.lesson == nil && !fake.caption.waiting)
        }
        // Errands: an open runs straight away, then Navi looks again and carries on from it.
        do {
            let (e, fake) = lessonSetUp(["[OPEN:https://github.com/apirrone/Open_Duck_Mini] I'll open the repo so we can find the model.",
                                          "[TARGET:300,200,30:model file] There it is: open_duck_mini_v2.xml."])
            await start(e)
            await e.turn?.value
            check("errands: an open runs at once", fake.log.contains("open https://github.com/apirrone/Open_Duck_Mini"))
            check("errands: then it looks again and carries on from the page", e.lesson?.armed?.label == "model file" && e.errandLooks == 1)
            e.errandUntil = Date().addingTimeInterval(5)
            e.appCameForward(pid: 7, name: "Safari", display: 1)
            check("errands: the browser coming forward is the errand, not them leaving", !e.lessonPaused && e.lessonApp == 7)
        }
        do {
            let (e, fake) = lessonSetUp(["[DOWNLOAD:https://raw.githubusercontent.com/a/b/main/model.xml] Shall I grab the model?",
                                          "[OPEN:~/Downloads/model.xml|MuJoCo] Opening it in MuJoCo.", "It's open."])
            await start(e)
            await e.turn?.value
            await e.turn?.value
            check("errands: a download is offered, and once saved Navi carries on",
                  fake.log.contains("offer download https://raw.githubusercontent.com/a/b/main/model.xml")
                  && fake.log.contains("open ~/Downloads/model.xml in MuJoCo"))
            check("errands: a chain of errands stops after three looks", e.errandLooks <= Tutor.errandChain)
        }
        check("errands: the tags parse whole links and an app", TagParser.parse("[OPEN:https://a.com/x?y=1:2|Safari] [OPEN:MuJoCo] [DOWNLOAD:ftp://x] [DOWNLOAD:https://a.com/f.xml]").annotations
              == [.open("https://a.com/x?y=1:2", app: "Safari"), .open("MuJoCo", app: nil), .download("https://a.com/f.xml")])
        check("errands: a lookup's sources, links and code ticks aren't shown",
              TagParser.beats("The file is in the [Open Duck repo](https://github.com/a/b). Run `walk.py`.\n\nSources:\n- [A](https://a.com)\n- [B](https://b.com)\n")
                .map(\.text) == ["The file is in the Open Duck repo. Run walk.py."])
        do {
            let parsed = TagParser.parse("I've copied it.\n[COPY]<<<python walk.py --onnx ~/Downloads/a.onnx>>>\n[NOTE:Open Duck]<<<Weights go in Downloads.>>>\n[REMIND:2026-10-30 09:00]<<<Practise MuJoCo>>>")
            check("keeps: copy, note and reminder blocks are read, and kept out of the words",
                  parsed.keeps == [Keep(kind: .copy, detail: nil, text: "python walk.py --onnx ~/Downloads/a.onnx"),
                                   Keep(kind: .note, detail: "Open Duck", text: "Weights go in Downloads."),
                                   Keep(kind: .remind, detail: "2026-10-30 09:00", text: "Practise MuJoCo")]
                  && parsed.text == "I've copied it.")
            check("show me: a ghost drag parses with its points", TagParser.parse("[SHOWME:100,200;600,400:drag to Applications]").annotations
                  == [.demo([CGPoint(x: 100, y: 200), CGPoint(x: 600, y: 400)], label: "drag to Applications", screen: 0)])
        }
        check("errands: the words around an errand are kept, the tag isn't",
              TagParser.beats("[OPEN:https://a.com] I'll open the page.").first?.text == "I'll open the page.")
        check("review fixes: an apostrophe isn't a quote", Tutor.scrollTarget("Scroll down to Export, it's near the bottom; you'll see it") == "Export")
        check("review fixes: typing means an instruction to type, not the word",
              Tutor.asksToType("Type export in the search field.") && Tutor.asksToType("Then enter your name.")
              && !Tutor.asksToType("Pick the file type you want.") && !Tutor.asksToType("Open the Type menu.")
              && !Tutor.asksToType("Press Enter to confirm."))
        do {
            let (e, _) = lessonSetUp(["[TARGET:200,100,30:Export] Click Export."])
            await start(e)
            e.scrollStep = (Date().addingTimeInterval(60), 1)
            e.errandLooks = 3
            if let s = e.lesson?.armed { e.arm(s) }
            check("review fixes: arming a click step clears a scroll step", e.scrollStep == nil)
        }
        check("scroll step: what it's scrolling to is read from the instruction",
              Tutor.scrollTarget("Scroll down to Rendering, where the Camera dropdown lives.") == "Rendering"
              && Tutor.scrollTarget("Scroll up in the left panel until you see the Group enable section.") == "Group enable"
              && Tutor.scrollTarget("Scroll down until you see \"Hot Corners\".") == "Hot Corners"
              && Tutor.scrollTarget("Scroll down a bit more.") == nil)
        check("secrets are off limits to Claude's read tools on both platforms",
              ["~/.ssh/**", "~/Library/Keychains/**", "~/AppData/Roaming/Microsoft/Credentials/**", "~/AppData/Local/Google/Chrome/User Data/**",
               "//**/.env"].allSatisfy { p in ["Read", "Grep", "Glob"].allSatisfy { CLIBackend.offLimits.contains("\($0)(\(p))") } })
        check("system dialogs on both platforms aren't switching away",
              Tutor.isSystemDialog("com.apple.SecurityAgent") && Tutor.isSystemDialog("consent.exe")
              && Tutor.isSystemDialog("CredentialUIBroker.exe") && !Tutor.isSystemDialog("chrome.exe"))
        check("scroll step: only an instruction to scroll counts",
              Tutor.asksToScroll("Scroll down to Export.") && Tutor.asksToScroll("Keep scrolling until you see Layers.")
              && !Tutor.asksToScroll("No need to scroll: it's right here.") && !Tutor.asksToScroll("Click the scrollbar's arrow."))
        check("scroll step: not outside a lesson",
              Tutor.afterAnswer(hasStep: false, stepsLeft: 5, drew: true, said: "Scroll down to see the rest.") == .carryOn
              && Tutor.afterAnswer(hasStep: false, stepsLeft: 5, drew: true, said: "Scroll down to Export.", inLesson: true) == .waitForScroll)

        // MARK: Asking and the topic

        /// Asks `q` and waits for the whole turn; returns what was sent to Claude.
        func ask(_ e: Tutor.Engine, _ q: String, marks: Tutor.Engine.Marked? = nil, fromCard: Bool = false) async -> [[String: Any]] {
            var sent: [[String: Any]] = []
            let reply = e.send
            // The question's own turn (an explanation may be followed by a redraw request).
            e.send = { content, kind, onText in if sent.isEmpty { sent = content }; return try await reply(content, kind, onText) }
            e.ask(Tutor.Engine.Asking(question: q, fromCard: fromCard, anchor: .zero, screenshots: { lessonShots },
                                      context: { ("Frontmost app: QGIS", nil) }, marks: marks.map { m in { _ in m } }))
            await e.turn?.value
            e.send = reply
            return sent
        }
        func texts(_ content: [[String: Any]]) -> [String] { content.compactMap { $0["text"] as? String } }

        // A topic is named, carries into the next question, and "new question" clears it.
        do {
            let (e, _) = lessonSetUp(["[TOPIC:Pythagoras] [WRITE:200,200:a² + b² = c²] The long side squared is the sum of the others squared.",
                                       "[TOPIC:Pythagoras] The 3-4-5 triangle is the classic example.", "Sure, what would you like to know?"])
            let conversation = Conversation()
            e.conversation = conversation
            _ = await ask(e, "why is the long side special?")
            check("ask: Claude's topic is kept", e.topic == "Pythagoras" && e.pillText == "Pythagoras")
            let second = await ask(e, "and an example?")
            check("ask: a follow-up carries the topic to Claude", texts(second).contains { $0.contains("Pythagoras") }
                  && texts(second).last == "and an example?")
            _ = await ask(e, "new question: something else")
            check("ask: \"new question\" clears the topic and starts fresh", e.topic == nil && conversation.startFresh)
        }

        // "Let me try" carries a lesson on with the user doing the steps; an unrelated question ends it.
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:Export] Click Export.", "[TARGET:400,300,30:PNG] Your turn: pick the format.",
                                          "Coffee is brewed from roasted beans."])
            _ = await ask(e, "how do I save the map")
            _ = await ask(e, "let me try")
            check("ask: \"let me try\" carries the lesson on, the user trying", e.tryFirst && e.lesson != nil && e.lesson?.armed?.label == "PNG")
            _ = await ask(e, "what's coffee made of?")
            check("ask: an unrelated question ends the lesson", e.lesson == nil && fake.log.contains("lesson ended"))
        }

        // A hint never ends practice: the answer line opens again after it, TRY tag or not;
        // "show me" answers the question, so the line stays closed after it.
        let practiceReply = "[TRY:your turn] [WRITE:122,780:Qd = 90 − 2P, Qs = 10 + 3P] Try these new curves: what are P* and Q*?"
        let hintReply = "[HIGHLIGHT:100,700,500,820:the curves] [WRITE:122,840:90 − 2P = 10 + 3P] Set them equal. Give it a go and tell me your P* and Q*."
        for (hint, name) in [("Give me a hint for this one, but don't tell me the answer yet.", "the Hint button"), ("hint please", "a typed \"hint please\"")] {
            let (e, fake) = lessonSetUp([practiceReply, hintReply, "Here's how: P* = 16 and Q* = 58.", hintReply])
            _ = await ask(e, "how do i find the equilibrium?")
            let opened = fake.caption.answering && e.practiceOpen
            fake.caption.endAnswer()   // as pressing Hint does
            _ = await ask(e, hint)
            check("ask: practice → \(name) → reply without TRY → the answer line is open again", opened && fake.caption.answering && e.practiceOpen)
            fake.caption.endAnswer()
            _ = await ask(e, "Show me the answer and how to get there.")
            check("ask: after \(name), \"show me\" answers it and the line stays closed", !fake.caption.answering && !e.practiceOpen)
            _ = await ask(e, hint)
            check("ask: a hint with no question open opens no answer line (\(name))", !fake.caption.answering)
        }
        // A bare answer on the answer line says it answers the practice question; a hint, or a question with none open, doesn't.
        do {
            let (e, _) = lessonSetUp([practiceReply, hintReply, "Yes, P* is 16.", "Coffee is brewed from roasted beans."])
            var said: [[String]] = []
            let reply = e.send
            e.send = { content, kind, onText in
                said.append(content.compactMap { $0["text"] as? String })
                return try await reply(content, kind, onText)
            }
            for q in ["how do i find the equilibrium?", "hint please", "16", "what's coffee made of?"] { _ = await ask(e, q) }
            let noted = said.map { $0.contains(Tutor.practiceAnswerNote) }
            check("practice: a typed \"16\" is sent as the answer to the practice question; a hint and a new question aren't",
                  noted == [false, false, true, false])
        }
        check("hint: a hint keeps \"let me try\" and a lesson going", Tutor.tryFirst(after: "hint please", was: true)
              && Tutor.carriesOnLesson("can I have a hint?", stale: false, fromCard: false) && !Tutor.asksForHint("Show me the answer and how to get there."))

        // Mark mode: the marks are described and their close-ups go just before the question.
        do {
            let (e, _) = lessonSetUp(["That's the layer's symbol."])
            let marked = Tutor.Engine.Marked(shots: lessonShots, note: "The user marked: 1: circled the area (10, 10)–(50, 50)",
                                             closeUps: [Prompt.text("Close-up of mark 1 (from screen 1):")])
            let sent = await ask(e, "what's this?", marks: marked)
            let t = texts(sent)
            check("ask: marks are described, close-ups just before the question",
                  t.contains { $0.hasPrefix("The user marked") } && t.suffix(2).first?.hasPrefix("Close-up of mark 1") == true && t.last == "what's this?")
        }

        // MARK: The screen moving

        // Scrolling the app under an answer's marks puts them away; scrolling another window doesn't.
        do {
            let (e, fake) = lessonSetUp(["[POINT:200,100:Export] Export is here."])
            _ = await ask(e, "where is export?")
            fake.ui.owner = 99
            e.scrolled(40)
            check("screen: scrolling another window leaves the marks", !fake.log.contains("fade"))
            fake.ui.owner = 42
            e.scrolled(40)
            check("screen: scrolling the app puts the marks away", fake.log.contains("fade"))
        }

        // During a lesson: a scroll that didn't move the step keeps it; one that did re-places it.
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:Export] Click Export.", "[TARGET:200,400,30:Export] Export moved down: click it."])
            await start(e)
            fake.screens.scene = .same   // a map zooming under a toolbar: the step's patch is as it was
            e.scrolled(40)
            try? await Task.sleep(nanoseconds: 900_000_000)
            await e.wakeTask?.value
            check("screen: a scroll that didn't move the step keeps it", e.lesson?.armed?.label == "Export" && e.lookPending == false
                  && !fake.log.contains("working Looking again…"))
            fake.screens.scene = .moved(at: e.lesson!.armed!.center)
            e.scrolled(40)
            try? await Task.sleep(nanoseconds: 900_000_000)
            await e.wakeTask?.value
            await e.turn?.value
            check("screen: a scroll that moved the step looks again and re-places it", fake.log.contains("working Looking again…")
                  && e.lesson?.armed?.center.y == 700)
        }

        // Another app comes forward mid-answer (no lesson): the rest stops and the marks go.
        do {
            let (e, fake) = lessonSetUp(["[POINT:200,100:Export] Export is here."])
            _ = await ask(e, "where is export?")
            e.beatsPlaying = true
            e.appCameForward(pid: 7, name: "Safari", display: 1)
            check("screen: switching app mid-answer stops it and puts the marks away", !e.beatsPlaying && fake.log.contains("fade"))
        }

        // MARK: The control under a target

        // QGIS's toolbar, as macOS reports it: the window's title, as text it never draws,
        // lies over four buttons.
        do {
            let area: CGFloat = 1440 * 932
            let cover = SnapRule.Seen(role: "AXStaticText", frame: CGRect(x: 82, y: 37, width: 113, height: 16), named: true, pressable: false)
            let buttons = [("Save", 79.0), ("New Print Layout", 112), ("Layout Manager", 145), ("Style Manager", 178)].map {
                SnapRule.Seen(role: "AXButton", frame: CGRect(x: $0.1, y: 33, width: 32, height: 31), named: true, pressable: false)
            }
            let window = SnapRule.Seen(role: "AXWindow", frame: CGRect(x: 0, y: 29, width: 1440, height: 903), named: true, pressable: true)
            let found = SnapRule.underneath([window, cover] + buttons, at: CGPoint(x: 193, y: 48), screenArea: area)
            check("snap: under QGIS's title text, the button at the point is found", found == CGRect(x: 178, y: 33, width: 32, height: 31))
            check("snap: text that can't be pressed isn't a control", SnapRule.underneath([cover], at: CGPoint(x: 100, y: 45), screenArea: area) == nil)
            check("snap: anything that can be pressed is, unless it's a container",
                  SnapRule.isSnappable(role: "AXImage", pressable: true, frame: CGRect(x: 0, y: 0, width: 30, height: 30), screenArea: area)
                  && !SnapRule.isSnappable(role: "AXImage", pressable: false, frame: CGRect(x: 0, y: 0, width: 30, height: 30), screenArea: area)
                  && !SnapRule.isSnappable(role: "AXList", pressable: true, frame: CGRect(x: 0, y: 0, width: 30, height: 30), screenArea: area))
            let hidden = SnapRule.Seen(role: "AXButton", frame: CGRect(x: 178, y: 33, width: 32, height: 31), named: false, pressable: false)
            check("snap: an unnamed control is never the answer", SnapRule.underneath([hidden], at: CGPoint(x: 193, y: 48), screenArea: area) == nil)
            check("snap: a title, description, value or help is a name; blanks aren't",
                  SnapRule.hasName([nil, "Style Manager"]) && !SnapRule.hasName([nil, "", "  \n"]))
            check("snap: a control far bigger than the target isn't outlined, a toolbar icon under a default ring is",
                  Tutor.outline(CGRect(x: 0, y: 0, width: 600, height: 400), around: CGPoint(x: 300, y: 200), radius: 68) == nil
                  && Tutor.outline(CGRect(x: 178, y: 33, width: 32, height: 31), around: CGPoint(x: 194, y: 48), radius: 68) != nil)
            let reach = Tutor.clickReach(radius: 68, outline: CGRect(x: 82, y: 37, width: 300, height: 16), from: CGPoint(x: 193, y: 48))
            check("snap: a wide outline can't stretch a click's reach past half again the target", reach == 102)
            check("snap: a click anywhere on a small control still counts",
                  Tutor.clickReach(radius: 20, outline: CGRect(x: 0, y: 0, width: 40, height: 30), from: CGPoint(x: 10, y: 10)) > 20)
        }

        // The ring hugs the control at once when it's found quickly...
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:Export] Click Export, since that saves the map."])
            fake.ui.control = CGRect(x: 84, y: 834, width: 32, height: 31)
            await start(e)
            check("snap: a control found quickly is hugged as the ring is drawn",
                  fake.log.contains { $0.hasPrefix("target 100,850") && $0.hasSuffix("hugging 32x31") } && !fake.log.contains { $0.hasPrefix("tighten") })
        }

        // ...and when the app is slow, the ring goes up as a circle and closes in after.
        do {
            let (e, fake) = lessonSetUp(["[TARGET:200,100,30:Export] Click Export, since that saves the map."])
            fake.ui.control = CGRect(x: 84, y: 834, width: 32, height: 31)
            fake.ui.snapDelay = 0.15
            await start(e)
            let drewCircle = fake.log.contains { $0.hasPrefix("target 100,850") && !$0.contains("hugging") }
            try? await Task.sleep(nanoseconds: 300_000_000)
            check("snap: a slow search doesn't hold the ring back", drewCircle)
            check("snap: the ring closes in on the control when it's found", fake.log.contains("tighten to 32x31 on 1"))
        }
    }
}

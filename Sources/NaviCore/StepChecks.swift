import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The step tag: Claude names the move ([STEP:double:…]) and the step carries it, so
/// nothing reads the reply's words again to find out. And a step is armed once: named
/// early, refined at its sentence, never placed twice.
public enum StepChecks {
    @MainActor
    public static func run(_ check: (String, Bool) -> Void) async {
        // MARK: The tag

        do {
            let p = TagParser.parse("Click Export. [STEP:click:100,200,80,20:Export]")
            var ok = false
            if case .target(let c, _, let l, _, let box, let double)? = p.annotations.first {
                ok = c == CGPoint(x: 140, y: 210) && l == "Export" && box == CGSize(width: 80, height: 20) && double == false
            }
            check("STEP:click is a box target that says click", ok && p.text == "Click Export." && p.annotations.first?.stepKind == .click)
            // Self-driven take: a colon for the box's last comma, then "Wait, correcting the box:" and a second tag.
            let slip = "Open its drop-down.\n\n[STEP:click:490,113,522:22:the Value drop-down]\n\nWait, correcting the box: [STEP:click:490,113,522,22:the Value drop-down] Open the Value list."
            let mended = TagParser.parse(slip)
            var box: CGSize?
            if case .target(_, _, _, _, let b, _)? = mended.annotations.first { box = b }
            check("a slipped box is mended, and a step corrected by a second tag keeps the last and drops the words between",
                  mended.annotations.count == 1 && box == CGSize(width: 522, height: 22) && mended.text == "Open its drop-down. Open the Value list."
                    && TagParser.parse("Open it. [STEP:scroll:Export] [STEP:click:1,2,3,4:Save] Save.").annotations.count >= 1)
            check("learner keys: what a typing step's words ask for, in order",
                  LearnerKeys.keys(in: "Make sure you're in normal mode (press Esc), then type 7k to jump seven lines up onto the \"chese\" line.") == [.escape, .text("7k")]
                    && LearnerKeys.keys(in: "Press the letter i to switch to Insert mode, then type any words.") == [.text("i"), .text("hello there")]
                    && LearnerKeys.keys(in: "Type :wq and press Enter to save and quit.") == [.text(":wq"), .enter]
                    && LearnerKeys.keys(in: "Press dd to delete the line.") == [.text("dd")]
                    && LearnerKeys.keys(in: "Type \"pop\" in the Value field.") == [.text("pop")]
                    && LearnerKeys.keys(in: "Type a title for the layout, like UK cities, then click OK.") == [.text("UK cities")]
                    && LearnerKeys.keys(in: "Click the Layer menu.").isEmpty
                    && LearnerKeys.keys(in: "First move up two lines: press k twice, since k moves up.") == [.text("k"), .text("k")]
                    && LearnerKeys.keys(in: "Press j five times to reach the DELETE ME line, then press i to start typing.") == Array(repeating: .text("j"), count: 5) + [.text("i")]
                    && LearnerKeys.keys(in: "It's paused at a More prompt, so press Space to see the options.") == [.space]
                    && LearnerKeys.keys(in: "First move down to it by pressing j seven times.") == Array(repeating: .text("j"), count: 7)
                    && LearnerKeys.keys(in: "Press i to enter insert mode, where you can type new text.") == [.text("i")]
                    && LearnerKeys.keys(in: "Press the Backspace key about 3 times.") == [.backspace, .backspace, .backspace]
                    && LearnerKeys.keys(in: "Type a few words, like \"# hello vim\", and they'll appear at the cursor.") == [.text("# hello vim")])
            check("STEP:double says double", TagParser.parse("[STEP:double:100,200,80,20:UK cities] Open it.").annotations.first?.stepKind == .double)
            // The 4 Nov self-driven take: STEP:click under words that say double-click.
            let clickTag = "Let's open its properties. [STEP:click:2,149,267,16:UK cities layer] Double-click the UK cities layer in the Layers panel."
            check("STEP:click under \"Double-click the …\" is a double-click",
                  Tutor.stepKind(TagParser.parse(clickTag).annotations.first, hover: false, reply: clickTag) == .double)
            let remark = "Double-clicking isn't opening the window, so try the toolbar. [STEP:click:165,36,25,25:Layer Styling button] Click the Layer Styling button."
            check("but not under a remark about double-clicking",
                  Tutor.stepKind(TagParser.parse(remark).annotations.first, hover: false, reply: remark) == .click
                    && Tutor.saysDoubleClick("Now double-click it.") && Tutor.saysDoubleClick("Double-click on the file.")
                    && !Tutor.saysDoubleClick("The double-click didn't register.") && !Tutor.saysDoubleClick("No double-click needed: click Save."))
            check("STEP:hover is a hover", TagParser.parse("[STEP:hover:100,200,30:Panels] Rest on Panels.").annotations.first?.stepKind == .hover)
            check("the older TARGET form names no move (the sentence decides)",
                  TagParser.parse("[TARGET:100,200,30:Export] Click Export.").annotations.first?.stepKind == nil)
            check("STEP:click with a centre and radius works too",
                  TagParser.parse("[STEP:click:100,200,30:Export]").annotations.first?.stepKind == .click)
            let scroll = TagParser.parse("Find Export further down. [STEP:scroll:Export]")
            check("STEP:scroll draws nothing and leaves the text", scroll.annotations.isEmpty && scroll.text == "Find Export further down.")
            check("STEP:scroll says what to reach", TagParser.act("Find it. [STEP:scroll:Export]") == .scroll("Export")
                  && TagParser.act("Keep going. [STEP:scroll]") == .scroll(nil))
            check("STEP:type says the field", TagParser.act("Type export there. [STEP:type:the search field]") == .type("the search field"))
            check("a reply with no act has none", TagParser.act("Click Export. [STEP:click:1,2,3,4:Export]") == nil)
            let odd = TagParser.parse("[STEP:dance:100,200,30:Export] Click Export.")
            check("an unknown move is no step, and the tag still goes", odd.annotations.isEmpty && odd.text == "Click Export.")
            check("STEP:double needs a label segment like TARGET", TagParser.parse("[STEP:double:100,200]").annotations.isEmpty)
        }

        // MARK: The engine reads the step's kind

        func setUp(_ replies: [String]) -> (Tutor.Engine, FakeShell) {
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
        let shots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
        func start(_ e: Tutor.Engine) async {
            try? await e.runTurn([], shots: shots, goal: "size the dots", anchor: .zero, gen: e.bump())
        }

        do {
            let (e, fake) = setUp(["[STEP:double:0,157,294,18:UK cities layer] Open the layer's properties.", "Done."])
            await start(e)
            check("STEP:double: the ring and the kicker say double-click, from the tag",
                  e.lesson?.armed?.kind == .double && fake.caption.kicker == "YOUR MOVE · DOUBLE-CLICK UK CITIES LAYER"
                    && fake.log.contains("target verb Double-click: UK cities layer"))
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            check("STEP:double: one click waits for the second", e.lesson?.stepsTaken == 0 && fake.caption.kicker?.contains("TWO QUICK CLICKS") == true)
            _ = e.endLesson(clear: true)
        }
        do {
            // The bug of 2026-10-30: the reply's hidden SKILL tag said "Double-click", and the
            // step read it. The step's own sentence says click, so it's a click.
            let (e, fake) = setUp(["[SKILL:Open layer Symbology | Double-click layer > Symbology tab]\nOpen the renderer list at the top. [TARGET:440,95,694,20:Renderer list]", "Done."])
            await start(e)
            check("TARGET: a double-click in a hidden tag doesn't make the step one",
                  e.lesson?.armed?.kind == .click && fake.caption.kicker == "YOUR MOVE · CLICK RENDERER LIST"
                    && !fake.log.contains { $0.hasPrefix("target verb Double-click") })
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await e.turn?.value
            check("TARGET: and one click takes it", e.lesson == nil || e.lesson?.stepsTaken == 1)
        }
        do {
            let (e, fake) = setUp(["Double-click the UK cities layer. [TARGET:0,157,294,18:UK cities layer]", "Done."])
            await start(e)
            check("TARGET: its own sentence saying double-click still makes it one",
                  e.lesson?.armed?.kind == .double && fake.caption.kicker == "YOUR MOVE · DOUBLE-CLICK UK CITIES LAYER")
            _ = e.endLesson(clear: true)
        }
        do {
            // As Claude writes it: the sentence, then the tag on a line of its own.
            let (e, fake) = setUp(["[SKILL:Show Layers panel | View > Panels > Layers]\nThe Layers panel is open. Double-click the UK cities layer to reach its Symbology settings.\n[TARGET:0,157,294,18:UK cities layer]", "Done."])
            await start(e)
            check("TARGET: a tag on its own line after the sentence still takes the sentence's double-click",
                  e.lesson?.armed?.kind == .double && fake.caption.kicker == "YOUR MOVE · DOUBLE-CLICK UK CITIES LAYER")
            _ = e.endLesson(clear: true)
        }
        do {
            // The Neovim take: a question's first reply is a typing step ("press Esc, then type 7k").
            // It must be a lesson step, waiting for their typing, so Esc goes to the editor.
            let (e, _) = setUp(["[TOPIC:Neovim basics] [OUTLINE:Move with j and k | Insert mode with i] Vim starts in normal mode. [STEP:type:the editor]Make sure you're in normal mode (press Esc), then type 7k."])
            try? await e.runTurn([], shots: shots, goal: "help me with the basics of editing in neovim", anchor: .zero, gen: e.bump(), kind: .question("help me with the basics of editing in neovim"))
            check("STEP:type in a question's first reply starts the lesson and waits for their typing",
                  e.lesson != nil && e.typeStep != nil)
            _ = e.endLesson(clear: true)
        }
        do {
            // Armed from the tag before its words arrived: the words settle it.
            let (e, fake) = setUp(["[STEP:click:0,157,294,18:UK cities layer] Click the layer.", "Done."])
            await start(e)
            e.settleKind("[STEP:click:0,157,294,18:UK cities layer] Double-click the UK cities layer to open its properties.")
            check("STEP:click: words that land after it saying double-click make it one, kicker too",
                  e.lesson?.armed?.kind == .double && fake.caption.kicker == "YOUR MOVE · DOUBLE-CLICK UK CITIES LAYER")
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake) = setUp(["[STEP:click:0,157,294,18:UK cities layer] Double-click the layer, or just click it.", "Done."])
            await start(e)
            check("STEP:click: the tag wins over the words", e.lesson?.armed?.kind == .click && fake.caption.kicker == "YOUR MOVE · CLICK UK CITIES LAYER")
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake) = setUp(["Find Export further down. [STEP:scroll:Export]", "Done."])
            await start(e)
            check("STEP:scroll: a scroll step without the word scroll, seeking what the tag names",
                  e.scrollStep != nil && e.scrollSeeking == "Export" && fake.caption.kicker == "YOUR MOVE · SCROLL TO EXPORT")
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake) = setUp(["Put your city's name in the field. [STEP:type:the name field]", "Done."])
            await start(e)
            check("STEP:type: a typing step without the word type", e.typeStep != nil && fake.caption.kicker == "YOUR MOVE · TYPE IT IN")
            _ = e.endLesson(clear: true)
        }

        // MARK: Armed once

        do {
            // The ring is up when the reply names the step; its sentence and snapped place
            // come after. The words are placed beside it once, not again at the sentence.
            let (e, fake) = setUp(["[STEP:click:400,200,600,40:Renderer] Open the drop-down and pick Graduated.", "Done."])
            fake.ui.control = CGRect(x: 205, y: 778, width: 290, height: 24)   // the app's control, a little off Claude's box
            await start(e)
            let pins = fake.log.filter { $0.hasPrefix("pin ") }
            check("armed once: the words are pinned beside the ring once", pins.count == 1 && fake.log.filter { $0.hasPrefix("watch ") }.count == 2)
            check("armed once: the step keeps its clock and takes the snapped place",
                  e.lesson?.armed?.label == "Renderer" && e.lesson?.armed?.area?.width ?? 0 > 290)
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake) = setUp(["[STEP:click:400,200,600,40:Renderer] Open the drop-down.", "Done."])
            await start(e)
            let before = fake.log.count
            var moved = e.lesson!.armed!
            moved = Walkthrough.Step(center: CGPoint(x: moved.center.x + 200, y: moved.center.y), radius: moved.radius, label: moved.label,
                                     hover: false, display: moved.display, sentence: moved.sentence, armedAt: Date(), kind: .click)
            e.refine(moved)
            check("refined: a ring that really moved re-places the words", fake.log[before...].contains { $0.hasPrefix("pin ") })
            _ = e.endLesson(clear: true)
        }
    }
}

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics   // CGPoint and CGRect; on Windows and Linux they come with Foundation
#endif

/// Checks for what the core split added: the shared files, the tutor's rules
/// pulled out of AppController, and the tap decision on neutral modifiers.
enum NewCoreChecks {
    static func run(_ check: (String, Bool) -> Void) {
        // The API route keeps a reply without its thinking: a kept thinking block is refused
        // once the turns before it change, and they change on every later request.
        let reply: [[String: Any]] = [
            ["type": "thinking", "thinking": "", "signature": "sig"],
            ["type": "server_tool_use", "id": "t1", "name": "web_search", "input": ["query": "q"]],
            ["type": "web_search_tool_result", "tool_use_id": "t1", "content": [[String: Any]]()],
            ["type": "redacted_thinking", "data": "x"],
            ["type": "text", "text": "[RING:1,2,3,4:a] Here."],
        ]
        let keptReply = APIBackend.kept(reply).compactMap { $0["type"] as? String }
        check("api: a kept reply has no thinking", keptReply == ["server_tool_use", "web_search_tool_result", "text"])
        let resent = APIBackend.pruned([["role": "user", "content": [Prompt.text("q")]],
                                        ["role": "assistant", "content": APIBackend.kept(reply)]])
        let resentTypes = resent.flatMap { ($0["content"] as? [[String: Any]]) ?? [] }.compactMap { $0["type"] as? String }
        check("api: a follow-up resends no thinking", !resentTypes.contains("thinking") && !resentTypes.contains("redacted_thinking"))

        // Shared files
        check("the shared folder is found", SharedFiles.folder != nil)
        let tokenData = SharedFiles.data("design-tokens.json")
        let decoded = tokenData.flatMap { try? JSONDecoder().decode(Tokens.self, from: $0) }
        check("design-tokens.json reads", decoded != nil)
        check("design-tokens.json matches the built-in values", decoded == Tokens.fallback && Tokens.shared == Tokens.fallback)
        // Split in two: one expression here takes the Linux compiler too long to type-check.
        let hexColour: (Double, Double, Double, Double) = Colour(hex: "#F5F3EE", alpha: 0.62).components
        let hexWanted: (Double, Double, Double, Double) = (245 / 255, 243 / 255, 238 / 255, 0.62)
        let rgbColour: (Double, Double, Double, Double) = Colour(rgb: [0.24, 0.52, 1.0]).components
        let rgbWanted: (Double, Double, Double, Double) = (0.24, 0.52, 1.0, 1)
        check("token colours read hex and fractions", hexColour == hexWanted && rgbColour == rgbWanted)
        let owlData = SharedFiles.data("owl.json")
        let owl = owlData.flatMap { try? JSONDecoder().decode(Owl.Sprite.self, from: $0) }
        check("owl.json reads as a 12×11 grid", owl?.isValid == true)
        check("owl.json matches the built-in owl", owl == Owl.builtIn && Owl.sprite == Owl.builtIn)
        check("every owl letter has a colour", Owl.body.joined().allSatisfy { $0 == "." || Owl.colours[$0] != nil }
              && ["Y", "q", "z", "c", "r"].allSatisfy { Owl.colours[Character($0)] != nil })
        check("a misshapen owl is refused", !Owl.Sprite(grid: ["B"], palette: [:], origin: [0, 0], canvas: [1, 1]).isValid)
        let grammar = SharedFiles.data("tags.md").map { String(decoding: $0, as: UTF8.self) } ?? ""
        check("tags.md describes every tag", ["POINT", "SHAPE", "STEP", "TARGET", "HOVER", "HIGHLIGHT", "WRITE", "QUIZ", "TYPE", "TRY", "TOPIC", "MOOD", "OUTLINE", "RESUME", "NAMES", "DONE", "[@", "[="]
              .allSatisfy { grammar.contains($0) })

        // The wait's status line
        do {
            typealias W = Tutor.WaitLine
            let t0 = Date()
            var w = W()
            w.shown("Looking…", at: t0)
            check("wait: the lines are true stages", W.line(for: .sent) == "Reading your screen…"
                  && W.line(for: .thinking(tokens: 50)) == "Thinking…" && W.line(for: .thinking(tokens: 900)) == "Thinking it through…")
            let first = w.want("Reading your screen…", at: t0.addingTimeInterval(0.2))
            if case .later(let d) = first { check("wait: a new line waits until the last has been up long enough", abs(d - (W.hold - 0.2)) < 0.001) }
            else { check("wait: a new line waits until the last has been up long enough", false) }
            check("wait: a later stage replaces one still waiting, without a second timer",
                  w.want("Thinking…", at: t0.addingTimeInterval(0.4)) == .ignore && w.waiting == "Thinking…")
            check("wait: once the hold is over it shows", w.want("Thinking…", at: t0.addingTimeInterval(0.8)) == .show)
            w.shown("Thinking…", at: t0.addingTimeInterval(0.8))
            check("wait: the same line again changes nothing", w.want("Thinking…", at: t0.addingTimeInterval(3)) == .ignore)
            w.end()
            check("wait: after the answer, nothing is held", w.showing == nil && w.want("Thinking…", at: t0.addingTimeInterval(3)) == .show)
            check("wait: still thinking says only that", W.still == "Still thinking…")
        }

        // The tutor's rules
        check("try first: on when asked, kept while carrying on, off for a new question",
              Tutor.tryFirst(after: "let me try", was: false) && Tutor.tryFirst(after: "next", was: true)
              && !Tutor.tryFirst(after: "next", was: false) && !Tutor.tryFirst(after: "how do I export", was: true))
        check("a lesson carries on for continue, try or the card, not a new question or when stale",
              Tutor.carriesOnLesson("continue", stale: false, fromCard: false) && Tutor.carriesOnLesson("where is it", stale: false, fromCard: true)
              && !Tutor.carriesOnLesson("how do I export", stale: false, fromCard: false) && !Tutor.carriesOnLesson("continue", stale: true, fromCard: false))
        check("a correction slows the pen; others restore it", Tutor.confidence(after: "no, the other one", was: 1) == 0.75
              && abs(Tutor.confidence(after: "where is export", was: 0.75) - 0.85) < 1e-9 && Tutor.confidence(after: "ok", was: 0.95) == 1)
        check("after an answer: a step is armed while steps remain",
              Tutor.afterAnswer(hasStep: true, stepsLeft: 3, drew: true, said: "Click Save.") == .armStep
              && Tutor.afterAnswer(hasStep: true, stepsLeft: 0, drew: true, said: "Done.") == .carryOn)
        check("after an answer: manual work waits for continue; nothing drawn finishes",
              Tutor.afterAnswer(hasStep: false, stepsLeft: 5, drew: true, said: "Drag it, then say Continue.") == .waitForContinue
              && Tutor.afterAnswer(hasStep: false, stepsLeft: 5, drew: false, said: "All done.") == .finish)
        check("[DONE] ends a lesson even with a drawing, and isn't shown",
              Tutor.afterAnswer(hasStep: false, stepsLeft: 5, drew: true, said: "That worked.", inLesson: true, done: true) == .finish
              && Tutor.afterAnswer(hasStep: false, stepsLeft: 5, drew: true, said: "That worked.", inLesson: true) == .waitForContinue
              && TagParser.done("[TOPIC:Cities] [DONE] [HIGHLIGHT:1,2,3,4:bigger] That worked.")
              && !TagParser.done("That worked.")
              && TagParser.beats("[DONE] [HIGHLIGHT:1,2,3,4:bigger] That worked.").first?.text == "That worked."
              && !TagParser.parse("[DONE] That worked.").text.contains("DONE"))
        check("a manual step asking for \"I did it\" waits",
              Tutor.afterAnswer(hasStep: false, stepsLeft: 5, drew: true, said: "Drag it, then press I did it.") == .waitForContinue)
        check("three steps or more is a celebration", Tutor.celebrates(stepsTaken: 3) && !Tutor.celebrates(stepsTaken: 2))
        check("answers hold long enough to read", Tutor.answerHold(words: 10) == 10 && Tutor.answerHold(words: 40) == 23)
        let began = Date()
        check("typed answers reveal at the reply's pace", Tutor.revealRate(chars: 10, since: began) == 6
              && abs(Tutor.revealRate(chars: 110, since: began, now: began.addingTimeInterval(2)) - 10) < 1e-9)
        var moves = Tutor.PracticeMoves()
        for r in ["[TRY:predict] a", "[TRY:gap] b", "[TRY:point] c", "[TRY:predict] d", "[TRY:mistake] e", "[TRY:say it] f", "no move"] { moves.note(r) }
        check("practice moves keep the last four, newest last", moves.recent == ["point", "predict", "mistake", "say it"]
              && moves.note?.hasSuffix("point, predict, mistake, say it.") == true && Tutor.PracticeMoves().note == nil)
        check("turn notes come in order", Tutor.extras(notes: "N", recentMoves: moves, tryFirst: true, topic: "T").count == 4
              && Tutor.extras(notes: nil, recentMoves: Tutor.PracticeMoves(), tryFirst: false).isEmpty
              && Tutor.extras(notes: nil, recentMoves: Tutor.PracticeMoves(), tryFirst: true, topic: "Maps") == [Tutor.tryFirstNote, "Current topic: Maps. The earlier turns are about it."])
        check("a question takes the reply's topic; a step keeps the old one",
              Tutor.topic(after: "Here.", question: true, current: "Old") == nil
              && Tutor.topic(after: "Next.", question: false, current: "Old") == "Old"
              && Tutor.topic(after: "[TOPIC:New] Next.", question: false, current: "Old") == "New")
        check("the pill names the topic and the next step", Tutor.pillText(topic: "QGIS", stepsTaken: 2) == "QGIS · step 3"
              && Tutor.pillText(topic: "QGIS", stepsTaken: 0) == "QGIS" && Tutor.pillText(topic: nil, stepsTaken: 4) == nil)
        var repeats = Tutor.RepeatWatch()
        check("the same question three times is noticed, once", !repeats.note("Where is it?") && !repeats.note("where is it")
              && repeats.note("WHERE is it!") && !repeats.note("where is it"))
        check("coordinates clamp into the screenshot", Tutor.clamp(CGPoint(x: -4, y: 900), in: CGSize(width: 100, height: 800)) == CGPoint(x: 0, y: 800))
        check("a ring as wide as the screen is a box", Tutor.ringLooksLikeSize([CGPoint(x: 400, y: 300), CGPoint(x: 700, y: 500)], in: CGSize(width: 1200, height: 800))
              && !Tutor.ringLooksLikeSize([CGPoint(x: 400, y: 300), CGPoint(x: 440, y: 300)], in: CGSize(width: 1200, height: 800)))
        check("a ring whose edge is written as a radius (\"560,623;70,0\") is that size, not 800 px across",
              Tutor.ringRadiusEdge([CGPoint(x: 560, y: 623), CGPoint(x: 70, y: 0)], in: CGSize(width: 1440, height: 932)) == CGPoint(x: 630, y: 623)
              && Tutor.ringRadiusEdge([CGPoint(x: 560, y: 623), CGPoint(x: 615, y: 650)], in: CGSize(width: 1440, height: 932)) == nil
              && Tutor.ringRadiusEdge([CGPoint(x: 100, y: 100), CGPoint(x: 150, y: 100)], in: CGSize(width: 1440, height: 932)) == nil)
        check("a last line that asks them something wants an answer",
              Tutor.endsOnQuestion("Setting both to 1 would fix it. Why would that make them collide?")
              && Tutor.endsOnQuestion("Which one is it?\" ") && !Tutor.endsOnQuestion("Why? Because the bits overlap."))
        check("a remote desktop client is known by bundle ID or name, and an ordinary app isn't",
              Tutor.isRemoteDesktop(bundleID: "com.moonlight-stream.Moonlight", name: nil)
              && Tutor.isRemoteDesktop(bundleID: nil, name: "Screen Sharing")
              && !Tutor.isRemoteDesktop(bundleID: "com.apple.Safari", name: "Safari")
              && !Tutor.isRemoteDesktop(bundleID: nil, name: nil)
              && Tutor.remoteDesktopNote(appName: "Moonlight").contains("Moonlight"))
        let shots = [(1, false), (2, true)]
        check("screen 0 is the cursor's, others by number", Tutor.shot(0, in: shots, index: \.0, hasCursor: \.1).0 == 2
              && Tutor.shot(1, in: shots, index: \.0, hasCursor: \.1).0 == 1 && Tutor.shot(7, in: shots, index: \.0, hasCursor: \.1).0 == 2)
        check("lesson events name the step", Tutor.stepEvent("Save", hovered: false, step: 2) == "the user clicked \"Save\" (step 2)."
              && Tutor.stepLog("Save", hovered: true, quiz: nil) == "Hovered over \"Save\"" && Tutor.quizEvent("c", right: true).contains("found it themselves"))
        // Matching colours: the reply declares its things; two or more colour, in declared order.
        let binding = Tutor.ColourBinding(names: ["a", "b", "c"], count: 4)
        check("explanation colours follow the declared order", binding.index(for: .point(.zero, label: "b", screen: 0)) == 1
              && binding.index(for: .point(.zero, label: "C", screen: 0)) == 2 && binding.index(for: .point(.zero, label: "a", screen: 0)) == 0
              && binding.index(for: .write(.zero, text: "a + b", screen: 0)) == nil && binding.letterIndex == ["a": 0, "b": 1, "c": 2])
        check("one named thing, or none, is ink", Tutor.ColourBinding(names: ["save"], count: 4).index(for: .point(.zero, label: "save", screen: 0)) == nil
              && Tutor.ColourBinding(count: 4).index(for: .point(.zero, label: "a", screen: 0)) == nil)
        check("an undeclared label is ink", binding.index(for: .point(.zero, label: "export", screen: 0)) == nil
              && binding.index(for: .shape(.arrow, [.zero, CGPoint(x: 1, y: 1)], label: nil, screen: 0)) == nil)
        check("\"side a\" is a; \"hypotenuse\" isn't c", binding.index(named: "side a") == 0 && binding.index(named: "Leg B") == 1
              && binding.index(named: "hypotenuse") == nil && binding.index(named: "a b") == 1)
        let five = Tutor.ColourBinding(names: ["p", "q", "r", "s", "t"], count: 4)
        check("a fifth thing never reuses blue", five.index(named: "t") == nil && five.index(named: "s") == 3)
        let step3 = Tutor.ColourBinding(names: ["layer", "buffer"], carried: ["buffer": 1, "field": 0], count: 4)
        check("in a lesson a name keeps its colour; new ones take a free one", step3.index(named: "buffer") == 1 && step3.index(named: "layer") == 2)
        check("in a lesson one name carried from before keeps its colour",
              Tutor.ColourBinding(names: ["buffer"], carried: ["buffer": 1], count: 4).index(named: "buffer") == 1)

        // The prompt's turn, from encoded screens
        let jpeg = Data([0xFF, 0xD8])
        let turn = Prompt.turn(screens: [Prompt.Screen(index: 1, hasCursor: false, width: 10, height: 20, jpeg: jpeg),
                                         Prompt.Screen(index: 2, hasCursor: true, width: 30, height: 40, jpeg: jpeg)],
                               context: "QGIS", gesture: nil, message: "where?", extras: ["note"])
        check("a turn labels each screen, then context, extras and the question",
              (turn[0]["text"] as? String) == "Screen 1 of 2 (no cursor): 10×20 px"
              && (turn[2]["text"] as? String) == "Screen 2 of 2 (the cursor is here): 30×40 px"
              && (turn[4]["text"] as? String) == "Context from the user's \(Platform.current.computer):\nQGIS" && (turn.last?["text"] as? String) == "where?" && turn.count == 8
              && ((turn[6]["text"] as? String)?.hasPrefix("Now: ") ?? false))
        check("one screen is the user's screen", Prompt.label(index: 1, hasCursor: true, of: 1) == "Screen 1 (the cursor is here)")

        // The tap decision on neutral modifiers
        let decider = TapDecider()
        var taps = 0
        decider.onTrigger = { taps += 1 }
        let t0 = Date()
        decider.flags(keyCode: 61, mods: .option, at: t0); decider.flags(keyCode: 61, mods: [], at: t0.addingTimeInterval(0.1))
        decider.flags(keyCode: 61, mods: [.option, .shift], at: t0.addingTimeInterval(1)); decider.flags(keyCode: 61, mods: [], at: t0.addingTimeInterval(1.1))
        check("the core's tap decision: right ⌥ alone taps, with ⇧ it doesn't", taps == 1)
        decider.mode = .rightControl
        decider.flags(keyCode: 62, mods: .control, at: t0.addingTimeInterval(2)); decider.flags(keyCode: 62, mods: [], at: t0.addingTimeInterval(2.1))
        decider.flags(keyCode: 62, mods: .control, at: t0.addingTimeInterval(3)); decider.otherKey(); decider.flags(keyCode: 62, mods: [], at: t0.addingTimeInterval(3.1))
        decider.flags(keyCode: 62, mods: .control, at: t0.addingTimeInterval(4)); decider.flags(keyCode: 62, mods: [], at: t0.addingTimeInterval(4.5))
        check("right ⌃ alone taps; with a key between, or held too long, it doesn't", taps == 2)

        // Claude's connection: Navi's token goes to `claude`, an API key never does.
        final class TestSecrets: Shell.Secrets { var claudeToken: String? = "sk-ant-oat01-test"; var apiKey: String? = nil }
        final class TestLocator: Shell.ClaudeLocator {
            func executable() -> String? { "/opt/claude/bin/claude" }
            func path(for exe: String, inherited: String?) -> String { "/opt/claude/bin:" + (inherited ?? "") }
        }
        let (oldSecrets, oldLocator) = (ClaudeAccess.secrets, ClaudeAccess.locator)
        ClaudeAccess.secrets = TestSecrets()
        ClaudeAccess.locator = TestLocator()
        #if !os(Windows)   // setenv is POSIX; Windows checks the token and PATH only
        setenv("ANTHROPIC_API_KEY", "sk-ant-api-should-not-pass", 1)
        #endif
        let env = ClaudeAccess.environment(for: "/opt/claude/bin/claude")
        #if !os(Windows)
        unsetenv("ANTHROPIC_API_KEY")
        #endif
        check("claude gets Navi's own token and its PATH, never an API key",
              env["CLAUDE_CODE_OAUTH_TOKEN"] == "sk-ant-oat01-test" && env["ANTHROPIC_API_KEY"] == nil
              && env.first(where: { $0.key.uppercased() == "PATH" })?.value.hasPrefix("/opt/claude/bin:") == true   // Windows spells it "Path"
              && ClaudeAccess.executable() == "/opt/claude/bin/claude")
        (ClaudeAccess.secrets, ClaudeAccess.locator) = (oldSecrets, oldLocator)

        // A mark dropped mid-sentence keeps the sentence whole.
        let split = TagParser.beats("Almost. This key won't be shown again, so [TARGET:889,752,45:copy key] click Copy key first and paste it somewhere safe. Then press Done.")
        check("a mark mid-sentence doesn't split the sentence",
              split.count == 2 && split[0].text == "Almost. This key won't be shown again, so click Copy key first and paste it somewhere safe."
              && split[1].text == "Then press Done." && split[1].annotation == nil)
        let ended = TagParser.beats("Open the menu. [POINT:10,10:menu] It's here.")
        check("a mark after a full sentence still starts its own beat", ended.count == 2 && ended[0].text == "Open the menu.")

        // The shell protocols: a shell with no screen at all can play every part.
        let fake = FakeShell(screens: 2)
        let overlay: any Shell.Overlay = fake.overlay
        overlay.drawTarget(CGPoint(x: 1600, y: 300), radius: 30, label: "Export", snapped: nil, hover: false, on: 2, delay: 0)
        check("an overlay through the protocol draws a step on the right display",
              fake.log.last == "target 1600,300 r30 Export on 2" && overlay.hasDrawings && overlay.markAreas.count == 1)
        let caption: any Shell.Caption = fake.caption
        var lit = 0
        caption.onWordLit = { _ in lit += 1 }
        caption.read("Click Export to save it.", named: ["Export"], at: .zero, near: nil, wordsPerSecond: 6,
                     colours: [:], practice: false, stay: false, pauses: [])
        check("a caption through the protocol reads a sentence and reports each word", lit == 5 && caption.isShowing)
        var answer: String?, help: Shell.AnswerHelp?
        caption.onAnswer = { answer = $0 }
        caption.onHelp = { help = $0 }
        caption.takeAnswer()
        fake.caption.type("13")
        fake.caption.ask(.hint)
        check("Your turn's answer line reports the answer and a request for a hint",
              caption.answering && answer == "13" && help == .hint)
        let shot: any Shell.Screenshot = FakeShell.Shot(screenID: 2, index: 2, hasCursor: false, origin: CGPoint(x: 1440, y: 0))
        let spot = CGPoint(x: 100, y: 200)
        check("a screenshot maps pixels to global points and back", shot.pixel(shot.global(spot)) == spot
              && shot.global(spot) == CGPoint(x: 1490, y: 800))
        let screens: any Shell.ScreenSource = fake.screens
        check("screens report their frames, and none for a display that's gone",
              screens.frame(of: 2) == CGRect(x: 1440, y: 0, width: 1440, height: 900) && screens.frame(of: 3) == nil)

        // Mark labels sit beside their mark, never on it (QGIS, 1280 × 828 points, bottom-left origin)
        let qgis = CGRect(x: 0, y: 0, width: 1280, height: 828), pill = CGSize(width: 130, height: 25)
        let corner = CGRect(x: 1260 - 16, y: 20 - 16, width: 32, height: 32).insetBy(dx: -8, dy: -8)
        let cornerSides = LabelPlace.targetSides(pill, beside: corner, in: qgis)
        let cornerLabel = LabelPlace.place(pill, beside: corner, in: qgis, prefer: cornerSides)
        check("a target 20 points from the bottom-right corner gets its label above it or towards the middle, not on it",
              cornerSides.first == .above && cornerSides.contains(.left)
              && cornerLabel.map { !$0.intersects(corner) && qgis.contains($0) && ($0.minY >= corner.maxY || $0.maxX <= corner.minX) } == true)
        let row = CGRect(x: 267, y: 828 - 95 - 11, width: 309, height: 22), rowMark = row.insetBy(dx: -8, dy: -8)
        let rowLabel = LabelPlace.place(pill, beside: rowMark, in: qgis, prefer: [.above, .below])
        check("a 22-point-tall highlight's label sits outside its box, not on the edge",
              rowLabel.map { !$0.intersects(rowMark) && !$0.intersects(row) && ($0.minY >= rowMark.maxY || $0.maxY <= rowMark.minY) } == true)
        let pane = CGRect(x: 200, y: rowMark.maxY, width: 500, height: 200)
        check("a label goes the other way round the caption",
              LabelPlace.place(pill, beside: rowMark, in: qgis, avoid: [pane], prefer: [.above, .below])
                  .map { !$0.intersects(rowMark) && !$0.intersects(pane.insetBy(dx: -3, dy: -3)) } == true)
        check("no side fits: no label, rather than one over the mark",
              LabelPlace.place(pill, beside: qgis.insetBy(dx: 20, dy: 20), in: qgis, prefer: [.right]) == nil)
        // A whole drop-down (the QGIS renderer list, 694 wide): the label goes along its top
        // edge, at its left end, not 60 points past its right end on the map (2026-10-31 take).
        let list = CGRect(x: 440, y: 828 - 118, width: 694, height: 26).insetBy(dx: -8, dy: -8)
        let listSides = LabelPlace.targetSides(pill, beside: list, in: qgis)
        let listLabel = LabelPlace.place(pill, beside: list, in: qgis, prefer: listSides)
        check("a wide control's label sits along its top edge, at its left end, not beside its far end",
              listSides == [.above, .below] && listLabel.map { $0.minX == list.minX && $0.minY >= list.maxY && !$0.intersects(list) } == true)

        // A kept conversation comes back next launch within the day; by the next day it's gone
        // (its topic over the ask bar read as a lesson still loaded, 2026-11-03).
        do {
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("navi-conv-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let iso = ISO8601DateFormatter()
            func store(_ name: String, at: Date) -> URL {
                let url = dir.appendingPathComponent(name)
                let json = "{\"turns\":[{\"asked\":\"q\",\"said\":\"q\",\"reply\":\"[TOPIC:Size dots by value] r\",\"at\":\"\(iso.string(from: at))\"}],\"files\":[],\"offered\":[],\"topic\":\"Size dots by value\",\"started\":\"\(iso.string(from: at))\"}"
                try? json.write(to: url, atomically: true, encoding: .utf8)
                return url
            }
            let recent = Conversation(), stale = Conversation()
            recent.store = store("recent.json", at: Date().addingTimeInterval(-3 * 3600))
            stale.store = store("stale.json", at: Date().addingTimeInterval(-2 * 24 * 3600))
            check("a conversation from earlier today comes back, with its topic", !recent.isEmpty && recent.topic == "Size dots by value")
            check("a conversation from two days ago starts fresh, topic and file gone",
                  stale.isEmpty && stale.topic == nil && !FileManager.default.fileExists(atPath: dir.appendingPathComponent("stale.json").path))
            try? FileManager.default.removeItem(at: dir)
        }
    }
}

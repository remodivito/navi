import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The sketch on the note card: a reply's [SKETCH:title]<<<program>>>
/// block is cut at its `say` statements into beats, each saying its words while its statements
/// draw across their reading time. The block spans lines and holds brackets and quotes, so the
/// parser folds it first. The engine itself (layout, pen, pacing) is JavaScript, checked by
/// `Navi --sketch-check` on the Mac.
public enum SketchChecks {
    static let block = """
    [SKETCH:How a model answers]<<<
    say("Every word you type becomes a token.")
    const a = box(20, 20, "The sky is")
    const b = box(200, 20, "blue", {accent: true})
    arrow(a.right, b.left)
    say("It has learned which word tends to come next.")
    label(b.below, "learned weights", {muted: true})
    >>>
    """

    @MainActor
    public static func run(_ check: (String, Bool) -> Void) async {
        // MARK: Parsing

        do {
            let p = TagParser.parse(block)
            var first = false, second = false
            if case .sketch(let title, let program, let append)? = p.annotations.first {
                first = title == "How a model answers" && !append && program.hasPrefix("say(\"Every word")
                    && program.contains("const a = box(20, 20, \"The sky is\")") && program.contains("arrow(a.right, b.left)") && !program.contains("label(")
            }
            if p.annotations.count == 2, case .sketch(let title, let program, let append) = p.annotations[1] {
                second = title == nil && append && program.contains("label(b.below") && !program.contains("box(")
            }
            check("sketch: a block is cut at its says into pieces, the first titled, the rest appending", first && second)
            check("sketch: the says' words are the text, and the program isn't",
                  p.text == "Every word you type becomes a token. It has learned which word tends to come next.")
            let beats = TagParser.beats(block)
            check("sketch: each say is a beat with its words and its piece",
                  beats.count == 2 && beats[0].text == "Every word you type becomes a token." && beats[1].text == "It has learned which word tends to come next."
                    && beats.allSatisfy { if case .sketch? = $0.annotation { return true } else { return false } })
            let noSay = TagParser.beats("[SKETCH:Flow]<<<box(10, 10, \"A\")>>> The words after it.")
            check("sketch: a block with no say is one piece taking the sentence after it",
                  noSay.count == 1 && noSay[0].text == "The words after it." && { if case .sketch(_, let prog, let app)? = noSay[0].annotation { return prog.contains("box(10") && !app } else { return false } }())
            let streaming = TagParser.parse("The words first. [SKETCH:Flow]<<<\nsay(\"Half a sen")
            check("sketch: an unclosed block, still streaming, is no sketch and isn't spoken",
                  streaming.annotations.isEmpty && streaming.text == "The words first." && TagParser.beats("Words. [SKETCH:Flow]<<<\nsay(\"Half").map(\.text) == ["Words."])
            let quoted = TagParser.beats("[SKETCH:Q]<<<\nsay('It\\'s \"blue\", she said.')\nbox(1, 1, \"x\")\n>>>")
            check("sketch: a say's words keep their quotes", quoted.first?.text == "It's \"blue\", she said.")
            check("sketch: statements before the first say belong to it",
                  { let b = TagParser.beats("[SKETCH:T]<<<\nconst w = 300\nsay(\"One.\")\nbox(10, 10, \"a\")\nsay(\"Two.\")\nbox(10, 60, \"b\")\n>>>")
                    guard b.count == 2, case .sketch(_, let p1, _)? = b[0].annotation else { return false }
                    return p1.contains("const w = 300") && p1.contains("box(10, 10") && !p1.contains("box(10, 60") }())
            check("sketch: the kept NOTE is still a keep, not a sketch",
                  TagParser.parse("[NOTE:Buffers]<<<Vector › Buffer>>> Saved.").annotations.isEmpty && TagParser.parse("[NOTE:Buffers]<<<Vector › Buffer>>> Saved.").keeps.count == 1)
            check("sketch: a [SKETCH:+] block appends from its first piece",
                  { if case .sketch(let t, _, let a)? = TagParser.parse("[SKETCH:+]<<<\nsay(\"More.\")\nbox(1, 1, \"c\")\n>>>").annotations.first { return t == nil && a } else { return false } }())
        }

        // MARK: The engine hands each piece to the note card, paced to its words

        func setUp(_ replies: [String]) -> (Tutor.Engine, FakeShell) {
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.wait = { _ in }
            e.host = fake.host
            e.lessonWatch = fake.watch
            e.topicPill = fake.pill
            e.noteCard = fake.note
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

        do {
            let (e, fake) = setUp([block, "[DONE] That's the whole idea."])
            try? await e.runTurn([], shots: shots, goal: "how an LLM works", anchor: .zero, gen: e.bump(), kind: .question("how does an LLM work?"))
            check("sketch: the note opens with the first piece and grows with the second, each given its words' reading time",
                  fake.note.isShown && fake.note.title == "How a model answers" && fake.note.pieces.count == 2
                    && fake.note.pieces[0].program.contains("const a") && fake.note.pieces[1].program.contains("label(")
                    && fake.note.pieces[0].reading == Tutor.readingTime(words: 7) && fake.note.pieces[1].reading == Tutor.readingTime(words: 9))
            check("sketch: the says are read, and nothing is drawn on the screen for them",
                  fake.log.contains("say Every word you type becomes a token.") && fake.log.contains("say It has learned which word tends to come next.")
                    && !fake.log.contains { $0.hasPrefix("target ") || $0.hasPrefix("highlight ") })
            try? await e.runTurn([], shots: shots, goal: "how an LLM works", anchor: .zero, gen: e.bump(), kind: .question("and then?"))
            check("sketch: a new question puts the note away", !fake.note.isShown)
        }

        do {
            let (e, fake) = setUp(["[SKETCH:Export]<<<\nsay(\"Export writes the map to a file.\")\nbox(10, 10, \"Map\")\n>>>\n[STEP:click:100,200,80,20:Export] Click Export.",
                                   "[DONE] Exported."])
            try? await e.runTurn([], shots: shots, goal: "export", anchor: .zero, gen: e.bump())
            check("sketch: a sketch and a step in one reply: the step is armed and the note is up",
                  fake.note.isShown && e.lesson?.armed?.label == "Export")
            if let s = e.lesson?.armed { e.graceUntil = nil; e.stepClicked(at: s.center) }
            await e.turn?.value
            check("sketch: taking the step draws what the note still had to draw, then the lesson's end puts it away",
                  fake.note.finished == 1 && !fake.note.isShown)
            check("sketch: a step taken is told to the note, for a before_after's \"after\"", fake.note.stepsTaken == ["Export"])
        }

        // MARK: A lesson's plan ([OUTLINE:…]) stays off the note: the pill counts against it

        do {
            let (e, fake) = setUp(["[TOPIC:Saving a copy] [OUTLINE:Open File | Pick Duplicate | Save it | Name it] [STEP:click:100,200,80,20:File] Click File.",
                                   "[STEP:click:200,200,80,20:Duplicate] Now Duplicate."])
            try? await e.runTurn([], shots: shots, goal: "save a copy", anchor: .zero, gen: e.bump())
            if let s = e.lesson?.armed { e.graceUntil = nil; e.stepClicked(at: s.center) }
            await e.turn?.value
            check("outline: a lesson's plan brings no note, before or after a step", !fake.note.isShown && fake.note.pieces.isEmpty
                    && e.lesson?.outline.count == 4 && e.lesson?.stepsTaken == 1)
        }

        // MARK: Follow-ups change the drawing; pause waits; the screen is cleared each turn

        do {
            let (e, fake) = setUp([])
            var sent: [String] = []
            var queue = [block,
                         "[SKETCH:+]<<<\nsay(\"Now the answer is in red.\")\nrecolor(b, \"red\")\n>>>",
                         "It's sunny where the data comes from."]
            e.send = { content, _, onText in
                sent.append(String(describing: content))
                let r = queue.isEmpty ? "" : queue.removeFirst()
                onText(r)
                try? await Task.sleep(nanoseconds: 2_000_000)
                return r
            }
            func ask(_ q: String) async {
                e.ask(Tutor.Engine.Asking(question: q, fromCard: false, anchor: .zero, screenshots: { shots }, context: { (nil, nil) }))
                for _ in 0..<6 { await e.turn?.value; try? await Task.sleep(nanoseconds: 10_000_000) }
            }
            await ask("how does an llm work?")
            let cleared = fake.note.screenCleared
            await ask("make the answer red")
            check("sketch: a follow-up is told the note's parts, and its [SKETCH:+] draws on the same note",
                  sent.count == 2 && sent[1].contains("note is still open beside the app") && sent[1].contains("p1 piece of")
                    && !sent[0].contains("note is still open beside the app")
                    && fake.note.isShown && fake.note.pieces.count == 3 && fake.note.pieces[2].program.contains("recolor(b"))
            check("sketch: each turn takes what the sketch drew on the screen away", fake.note.screenCleared == cleared + 1)
            await ask("what's the weather like?")
            check("sketch: a question answered without a sketch puts the note away", !fake.note.isShown && sent.count == 3)
        }

        do {
            let (e, fake) = setUp(["[SKETCH:Steps]<<<\nsay(\"First, the pot.\")\nbox(20, 90, \"pot\")\npause()\nsay(\"Then the lid.\")\nbox(20, 160, \"lid\")\n>>>", "[DONE] Done."])
            try? await e.runTurn([], shots: shots, goal: "steps", anchor: .zero, gen: e.bump(), kind: .question("show me the steps"))
            check("sketch: pause() holds the next sentence for \"go on\", once", fake.note.waited == 1 && fake.note.pieces.count == 2)
            check("sketch: a sketch is told which screenshots it may draw on", fake.note.screens == [Shell.SketchScreen(index: 1, screen: 1, scale: 0.5)])
            check("sketch: pause() is found as a call, not in words",
                  Tutor.sketchPauses("box(1, 1, \"a\")\npause()") && Tutor.sketchPauses("pause(\"take a look\")") && !Tutor.sketchPauses("say(\"don't pause(\")"))
            // Still waiting for "go on" when a new question comes: the wait is let go, and only then.
            let finished = fake.note.finished
            e.waitingOnNote = true
            try? await e.runTurn([], shots: shots, goal: "steps", anchor: .zero, gen: e.bump(), kind: .question("what's the lid for?"))
            check("sketch: a new turn lets a pause still waiting for \"go on\" go", fake.note.finished == finished + 1 && fake.note.released == 1 && !e.waitingOnNote)
        }

        // MARK: Looking up photos and molecules (no network: canned replies)

        do {
            let wiki = #"{"query":{"pages":[{"pageid":2,"title":"Air source heat pump","index":2,"thumbnail":{"source":"https://upload.wikimedia.org/b.jpg"},"pageimage":"B.jpg"},{"pageid":1,"title":"Heat pump","index":1,"thumbnail":{"source":"https://upload.wikimedia.org/a.jpg","width":640,"height":480},"pageimage":"Heat_pump.jpg"}]}}"#
            let info = #"{"query":{"pages":[{"title":"File:Heat_pump.jpg","imageinfo":[{"extmetadata":{"Artist":{"value":"<a href=\"//commons.wikimedia.org/wiki/User:Ann\">Ann &amp; Bo</a>"},"LicenseShortName":{"value":"CC BY-SA 4.0"}}}]}]}}"#
            let commons = #"{"query":{"pages":[{"index":1,"imageinfo":[{"mime":"image/svg+xml","thumburl":"https://x/a.png"}]},{"index":2,"imageinfo":[{"mime":"image/jpeg","thumburl":"https://x/b.jpg","extmetadata":{"LicenseShortName":{"value":"CC0"}}}]}]}}"#
            check("lookup: the best-ranked article's lead image is the photo", SketchLookup.pageImage(Data(wiki.utf8))?.file == "Heat_pump.jpg")
            check("lookup: the credit reads its author and licence as plain words",
                  SketchLookup.credit(Data(info.utf8)) == "Photo: Ann & Bo, CC BY-SA 4.0, Wikimedia Commons")
            check("lookup: a Commons search takes the first photo, not a drawing", SketchLookup.commonsHit(Data(commons.utf8))?.thumb.absoluteString == "https://x/b.jpg"
                  && SketchLookup.commonsHit(Data(commons.utf8))?.credit == "Photo: CC0, Wikimedia Commons")
            var asked: [String] = []
            let photo = await SketchLookup.photo("heat pump") { url in
                asked.append(url.host ?? "")
                if url.host == "en.wikipedia.org", url.query?.contains("generator=search") == true { return (Data(wiki.utf8), "application/json") }
                if url.host == "commons.wikimedia.org" { return (Data(info.utf8), "application/json") }
                return (Data([0xFF, 0xD8, 0xFF]), "image/jpeg")
            }
            check("lookup: a photo is the article's image as a data URL with its credit, in three requests",
                  photo?.dataURL == "data:image/jpeg;base64,/9j/" && photo?.credit == "Photo: Ann & Bo, CC BY-SA 4.0, Wikimedia Commons" && asked.count == 3)
            check("lookup: the search words go out as words, nothing else",
                  SketchLookup.wikipediaSearch("heat pump").absoluteString.contains("gsrsearch=heat%20pump") && SketchLookup.wikipediaSearch("x").host == "en.wikipedia.org")
            let none = await SketchLookup.photo("   ") { _ in asked.append("!"); return (Data(), nil) }
            check("lookup: empty words look nothing up", none == nil && !asked.contains("!"))

            let pubchem = #"{"PC_Compounds":[{"atoms":{"aid":[1,2,3],"element":[8,1,1]},"bonds":{"aid1":[1,1],"aid2":[2,3],"order":[1,1]},"coords":[{"type":[1,5,255],"aid":[1,2,3],"conformers":[{"x":[2.5369,3.0739,2],"y":[-0.155,0.155,0.155]}]}]}]}"#
            let json = SketchLookup.moleculeJSON(Data(pubchem.utf8)) ?? ""
            check("lookup: PubChem's record becomes atoms and bonds for the engine",
                  json.contains("[\"O\",2.537,-0.155,0]") && json.contains("[0,1,1]") && json.contains("[0,2,1]"))
            var records: [String] = []
            let mol = await SketchLookup.molecule("caffeine", threeD: true) { url in
                records.append(url.query ?? "")
                if url.query?.contains("3d") == true { throw URLError(.fileDoesNotExist) }
                return (Data(pubchem.utf8), "application/json")
            }
            check("lookup: a 3D molecule with no conformer falls back to the flat drawing",
                  mol != nil && records == ["record_type=3d", "record_type=2d"] && SketchLookup.pubchem("vitamin c", record: "2d").absoluteString.contains("/name/vitamin%20c/JSON"))
            check("lookup: element numbers are symbols", SketchLookup.symbol(6) == "C" && SketchLookup.symbol(17) == "Cl" && SketchLookup.symbol(26) == "Fe")
        }
    }
}

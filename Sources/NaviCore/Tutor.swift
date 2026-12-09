import Foundation
#if canImport(CoreGraphics)
import CoreGraphics   // CGPoint and CGRect; on Windows and Linux they come with Foundation
#endif

/// The teaching decisions, apart from any platform: what the user's words
/// mean, how long things hold, what a lesson does when something changes, and
/// the notes that go to Claude. AppController (the Mac shell) asks these; a
/// Windows shell asks the same ones.
public enum Tutor {
    // MARK: What their words mean

    /// "New question", "start over": the words that drop the topic.
    public static func wantsFresh(_ q: String) -> Bool {
        let s = q.lowercased()
        return ["new question", "start over", "start fresh", "something else", "different question", "forget that",
                "new topic", "change of topic"].contains { s.contains($0) }
    }

    /// "No, the other one" and the like: the last answer missed.
    public static func isCorrection(_ q: String) -> Bool {
        let s = q.lowercased()
        return ["no,", "no ", "not that", "wrong", "other one", "that's not", "thats not", "nope", "try again"]
            .contains { s.hasPrefix($0) || s.contains(" " + $0) }
    }

    /// "Let me try": they want to do it themselves, with Navi checking. There's no
    /// switch for it in the interface, just these words.
    public static func wantsToTry(_ q: String) -> Bool {
        let s = q.lowercased()
        return ["let me try", "let me do it", "let me have a go", "i'll try", "i will try", "i want to try",
                "can i try", "i'll have a go", "let me give it a go", "let me give it a try"].contains { s.contains($0) }
    }

    /// "Save that as a note", "remind me tomorrow": the user's own words asking Navi to
    /// keep something. A NOTE or REMIND is only kept when they did (decision 2, 2026-10-26).
    public static func asksToKeep(_ q: String, _ kind: Keep.Kind) -> Bool {
        let s = " " + q.lowercased().replacingOccurrences(of: "’", with: "'") + " "
        func word(_ w: String) -> Bool { s.range(of: "[^a-z]" + w + "[^a-z]", options: .regularExpression) != nil }
        switch kind {
        case .copy: return true
        case .remind: return word("remind") || word("reminder") || word("reminders")
        case .note:
            return word("note") || word("notes") || word("jot")
                || ["write it down", "write that down", "write this down", "save it", "save that", "save this",
                    "keep it", "keep that", "keep this", "make a note", "for later"].contains { s.contains($0) }
        }
    }

    /// Whether the user asked to keep anything at all (a note or a reminder).
    public static func asksToKeep(_ q: String) -> Bool { asksToKeep(q, .note) || asksToKeep(q, .remind) }

    /// Whether a keep in a reply may run. `asked` is the user's own words for this turn,
    /// or nil for Navi's own follow-up turns (an errand's look, a look again, a step's
    /// next turn), which are steered by what's on screen, not by the user: nothing is
    /// kept there, not even a COPY. A NOTE or REMIND needs the user to have asked for one.
    public static func mayKeep(_ k: Keep, asked: String?) -> Bool {
        guard let asked else { return false }
        return asksToKeep(asked, k.kind)
    }

    /// Words that carry on a paused lesson rather than start a new question.
    public static func isContinuation(_ q: String) -> Bool {
        let s = q.lowercased().trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        let starts = ["continue", "next", "done", "ok", "okay", "go on", "keep going", "carry on", "what now",
                      "what next", "and then", "then what", "i did it", "finished", "ready"]
        return starts.contains { s == $0 || s.hasPrefix($0 + " ") } || s.contains("next step")
    }

    /// Asking for a hint on the question in front of them ("hint please", the Hint button):
    /// help with it, not a new question, so the question stays open.
    public static func asksForHint(_ q: String) -> Bool {
        let s = q.lowercased()
        return ["hint", "clue", "nudge"].contains { s.contains($0) }
    }

    /// "Explain this"-type questions, which should get a drawn explanation.
    public static func wantsExplanation(_ q: String) -> Bool {
        let s = q.lowercased()
        let cues = ["explain", "what is this", "what's this", "what am i looking at", "what are these", "what are those",
                    "how does this work", "how does it work", "how do these", "what does this", "what do these",
                    "walk me through", "tell me about", "overview", "break down", "break it down", "what's going on",
                    "what is going on", "how is this", "what's on my screen", "what is on my screen"]
        return cues.contains { s.contains($0) }
    }

    /// Whether "let me try" is on after this question: they said it, or it carries on
    /// while they keep going or ask for a hint; any other question turns it off.
    public static func tryFirst(after q: String, was: Bool) -> Bool {
        if wantsToTry(q) { return true }
        return isContinuation(q) || asksForHint(q) ? was : false
    }

    /// Whether a lesson in progress carries on with this question, rather than ending
    /// for a new one. `fromCard`: a reply typed on the caption's line, so it's about what was showing.
    public static func carriesOnLesson(_ q: String, stale: Bool, fromCard: Bool) -> Bool {
        !stale && (isContinuation(q) || wantsToTry(q) || asksForHint(q) || fromCard)
    }

    /// How carefully the pen moves after this question: more care after a correction,
    /// growing back towards 1 with each question that isn't one.
    public static func confidence(after q: String, was c: Double) -> Double {
        isCorrection(q) ? 0.75 : min(1, c + 0.1)
    }

    // MARK: Reading and pacing

    /// How long a sentence holds before the next one: reading at a calm pace,
    /// about two and a half words a second (while also looking at the drawing),
    /// plus a moment to take in the mark, up to 12 s.
    public static func readingTime(words: Int) -> TimeInterval {
        min(10, Double(words) / 4 + 0.8)   // about 240 words a minute, plus a moment to look
    }

    /// A piece of a sketch that calls `pause()`: the next sentence waits for "go on" on the note.
    public static func sketchPauses(_ program: String) -> Bool {
        program.range(of: #"(^|[\n;{])\s*pause\s*\("#, options: .regularExpression) != nil
    }

    /// How long an answer stays up once it's done: long enough to read.
    /// After a key in the app the marks are on, how soon Navi looks at whether they scrolled
    /// with it, and how soon again while they keep pressing keys.
    public static let marksLookDelay: TimeInterval = 0.3
    public static let marksLookGap: TimeInterval = 0.6

    /// Terminals: what runs inside has its own keys, which the terminal's menus never list
    /// (`MenuKeys.Index.hosts`). Browsers are asked of the shell (`isBrowser`).
    public static let terminals: Set<String> = [
        "com.apple.terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "net.kovidgoyal.kitty",
        "org.alacritty", "io.alacritty", "com.github.wez.wezterm", "dev.warp.warp-stable", "dev.warp.warp",
        "co.zeit.hyper", "org.tabby", "com.raphaelamorim.rio", "dev.commandline.waveterm",
        // Windows, where an app is known by its program's name.
        "windowsterminal.exe", "conhost.exe", "openconsole.exe", "cmd.exe", "powershell.exe", "pwsh.exe", "wsl.exe",
        "wezterm-gui.exe", "alacritty.exe", "mintty.exe", "hyper.exe", "tabby.exe", "warp.exe", "rio.exe", "putty.exe",
    ]
    public static func isTerminal(bundleID: String?) -> Bool {
        bundleID.map { terminals.contains($0.lowercased()) } ?? false
    }

    public static func answerHold(words: Int) -> TimeInterval {
        max(10, Double(words) * 0.45 + 5)
    }

    /// How fast a typed answer reveals: as fast as the reply arrived (about 5.5
    /// characters a word), or 6 words a second until there's enough to tell.
    public static func revealRate(chars: Int, since start: Date?, now: Date = Date()) -> Double {
        guard let start, chars > 40 else { return 6 }
        return Double(chars) / 5.5 / max(0.2, now.timeIntervalSince(start))
    }

    // MARK: Explanations

    /// Roughly where an annotation sits, in screenshot pixels.
    public static func spot(of a: Annotation) -> CGPoint {
        switch a {
        case .point(let p, _, _), .target(let p, _, _, _, _, _), .hover(let p, _, _, _, _), .write(let p, _, _), .quiz(let p, _, _, _): return p
        case .highlight(let r, _, _): return CGPoint(x: r.midX, y: r.midY)
        case .shape(_, let pts, _, _): return pts.first ?? .zero
        case .demo(let pts, _, _): return pts.first ?? .zero
        case .open, .download, .sketch: return .zero
        }
    }

    /// The box a mark is drawn round, in its own coordinates: a highlight's, or a hugging
    /// ring's. nil for marks that have none.
    public static func box(of a: Annotation) -> CGRect? {
        switch a {
        case .highlight(let r, _, _): return r
        case .shape(.circle, let pts, _, _): return Sketch.ringBox(pts)
        default: return nil
        }
    }

    /// Where the open note's parts sit on its sheet, read from the lines the turn is told
    /// ("p7 compare "Purge" at 20,250 332×107, mint"): the boxes after "at".
    public static func notePlaces(_ parts: [String]) -> [CGRect] {
        parts.compactMap { line -> CGRect? in
            guard let at = line.range(of: " at ", options: .backwards) else { return nil }
            let place = line[at.upperBound...].components(separatedBy: ", ")[0]   // "20,250 332×107"
            let n = place.split { !($0.isNumber || $0 == "-") }.compactMap { Double($0) }
            guard n.count >= 4, n[2] > 0, n[3] > 0 else { return nil }
            return CGRect(x: n[0], y: n[1], width: n[2], height: n[3])
        }
    }

    /// How long a ring in an answer waits for the app to say what control is under it (a
    /// step's ring goes up at once and tightens later; an answer's ring is drawn once).
    public static let ringWait: TimeInterval = 0.25

    /// Whether a reply is a real drawn explanation: at least three drawings, and
    /// something constructed rather than only marks on what's there. Returns what's
    /// missing otherwise.
    public static func explanationGap(_ reply: String) -> String? {
        let marks = TagParser.parse(reply).annotations.filter { !$0.isAction }
        // A sketch on the note card is a drawn explanation in itself (2026-11-05: one was
        // redrawn as "nothing was drawn", and the question it ended on waited 20 s for it).
        if marks.contains(where: { if case .sketch = $0 { return true }; return false }) { return nil }
        // It ends by asking them something: that's their turn, not a reply to redo.
        if let last = TagParser.beats(reply).last, last.practice || endsOnQuestion(last.text) { return nil }
        var missing: [String] = []
        if marks.count < 3 { missing.append("it had \(marks.count) drawing\(marks.count == 1 ? "" : "s"), it needs 3 to 7 beats") }
        // Drawing the idea needs something constructed, not only marks on what's already there.
        let constructed = marks.contains {
            switch $0 {
            case .write: return true
            case .shape(let k, _, _, _): return k != .circle
            default: return false
            }
        }
        if !constructed { missing.append("nothing was drawn to teach the idea, only things on screen were marked: add constructions, arrows or written working") }
        return missing.isEmpty ? nil : missing.joined(separator: "; ")
    }

    /// What to send when an explanation came back too thin (see `explanationGap`).
    public static func redrawNote(_ gap: String) -> String {
        "That reply didn't work as an explanation: \(gap). Redo it for the same screen as a drawn explanation in "
            + "3 to 7 beats that builds the idea: constructions, arrows for what leads to what, and the key working written with WRITE."
    }

    // MARK: Geometry on the screenshot

    /// Every coordinate is clamped into the screenshot before mapping.
    public static func clamp(_ p: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: min(max(p.x, 0), size.width), y: min(max(p.y, 0), size.height))
    }

    /// A ring wider than a third of the screen almost always means the model wrote a
    /// width and height where the edge point goes: draw that box instead.
    public static func ringLooksLikeSize(_ pts: [CGPoint], in size: CGSize) -> Bool {
        guard pts.count == 2 else { return false }
        let r = hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
        return r > min(size.width, size.height) / 3 && pts[1].x > 0 && pts[1].y > 0
    }

    /// Whether the last words put a question to them: they end on a question mark.
    public static func endsOnQuestion(_ said: String) -> Bool {
        said.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "\"”')")).hasSuffix("?")
    }

    /// A ring wider than a third of the screen whose edge point is a radius ("560,623;70,0",
    /// 2026-11-05 in MuJoCo: a ring 800 px across round two small feet): the edge it meant,
    /// that far from the centre. nil when the ring isn't like that.
    public static func ringRadiusEdge(_ pts: [CGPoint], in size: CGSize) -> CGPoint? {
        guard pts.count == 2 else { return nil }
        let c = pts[0], e = pts[1], third = min(size.width, size.height) / 3
        let reach = hypot(e.x, e.y)
        guard hypot(e.x - c.x, e.y - c.y) > third, reach >= 8, reach < third, e.x == 0 || e.y == 0 else { return nil }
        return CGPoint(x: c.x + e.x, y: c.y + e.y)
    }

    /// A highlight about one line of text tall (points) gets a highlighter swept along
    /// it, and the light runs along the line; anything bigger is an area.
    public static func highlightIsLine(_ r: CGRect) -> Bool {
        r.height <= 44 && r.width >= r.height * 3
    }

    /// Where a target's ring is drawn when snapping is off: round the control under the
    /// point, if there is one about the target's size, so the ring hugs it. Clicks are
    /// judged as before (the eval found moving the target loses more than it saves).
    /// A control more than 8 times the target's own square is something bigger than what
    /// was meant (a toolbar, a panel). No lower bound: Claude often leaves the radius at
    /// its default, far bigger than a toolbar icon.
    public static func outline(_ rect: CGRect?, around p: CGPoint, radius: CGFloat) -> CGRect? {
        guard let rect, rect.insetBy(dx: -4, dy: -4).contains(p), rect.width >= 12, rect.height >= 12,
              hypot(rect.width, rect.height) / 2 <= radius * 2.5,
              rect.width * rect.height <= 8 * (2 * radius) * (2 * radius) else { return nil }
        return rect
    }

    /// Whether a control the app reports fits the box Claude gave a target: they overlap by
    /// at least a third (intersection over union). A label inside a wide drop-down doesn't.
    public static func agrees(_ rect: CGRect, with box: CGRect) -> Bool {
        let i = rect.intersection(box)
        guard !i.isNull else { return false }
        let inter = i.width * i.height, union = rect.width * rect.height + box.width * box.height - inter
        return union > 0 && inter / union >= 0.3
    }

    /// Whether a control the app reports is the one Claude's box means: it `agrees`, or it's
    /// the same control a few points off (Claude's boxes in the 4 Nov QGIS take sat half a
    /// field low): about as wide and as tall, and its middle within three quarters of a
    /// height of the box's.
    public static func fits(_ rect: CGRect, box: CGRect) -> Bool {
        if agrees(rect, with: box) { return true }
        let overlapX = min(rect.maxX, box.maxX) - max(rect.minX, box.minX)
        return overlapX >= 0.7 * max(rect.width, box.width)
            && rect.height <= box.height * 2 && box.height <= rect.height * 2
            && abs(rect.midY - box.midY) <= 0.75 * max(rect.height, box.height)
    }

    /// Where else to ask the app for the control Claude's box means (AppKit points, y up), after
    /// its centre: a quarter of its height either way, higher by a small button's height (its
    /// boxes ran 10–14 pt low in the 4 Nov QGIS takes, a whole close button low), and a quarter
    /// of its width to either side.
    public static func probes(round box: CGRect) -> [CGPoint] {
        let c = CGPoint(x: box.midX, y: box.midY), up = max(12, box.height * 0.6)
        return [CGPoint(x: c.x, y: c.y - box.height / 4), CGPoint(x: c.x, y: c.y + box.height / 4), CGPoint(x: c.x, y: c.y + up),
                CGPoint(x: c.x - box.width / 4, y: c.y), CGPoint(x: c.x + box.width / 4, y: c.y)]
    }

    /// Claude's box read as if its x,y were the centre rather than the top-left corner
    /// (AppKit points, y up: the corner is half a width left and half a height up).
    public static func asCentred(_ box: CGRect) -> CGRect {
        box.offsetBy(dx: -box.width / 2, dy: box.height / 2)
    }

    /// Whether a control the app reports under a step's words is the one meant: it holds the
    /// words' middle and is about the size Claude gave (not the dialog or panel round them).
    public static func holdsWords(_ rect: CGRect, line: CGRect, box: CGRect) -> Bool {
        rect.contains(CGPoint(x: line.midX, y: line.midY)) && rect.height <= max(60, box.height * 2.5)
            && rect.width <= max(box.width * 3, line.width + 40)
    }

    /// The words a step's label would be written as on screen: "the UK cities layer" is
    /// written "UK cities". Articles and the names of kinds of control go.
    public static func screenWords(_ label: String) -> String {
        let generic: Set<String> = ["the", "a", "an", "layer", "button", "field", "list", "drop-down", "dropdown", "box",
                                    "tab", "menu", "icon", "arrow", "row", "item", "option", "link", "checkbox", "entry"]
        return label.split(separator: " ").filter { !generic.contains($0.lowercased()) }.joined(separator: " ")
    }

    /// Claude's box moved level with the line its words are on, kept where Claude put it across
    /// unless it misses them altogether: then it starts at them (Claude once gave the pop row's
    /// middle as its left edge, and a click in the moved box's middle ran off the list). A line
    /// read off the screen can hold more than the words (a layer row's checkbox and icon), so
    /// overlapping it is enough.
    /// A flat line Claude drew through or over a line of text, moved to just under it: it meant
    /// an underline (4 Nov slide take: lines through "Qd = 120 − 3P" read as crossed out). Global
    /// points, y up. Nil when it isn't flat, or crosses no text.
    public static func underline(_ a: CGPoint, _ b: CGPoint, lines: [CGRect]) -> (CGPoint, CGPoint)? {
        let span = abs(b.x - a.x)
        guard span >= 16, abs(b.y - a.y) <= max(6, span * 0.05) else { return nil }
        let y = (a.y + b.y) / 2, lo = min(a.x, b.x), hi = max(a.x, b.x)
        func overlap(_ r: CGRect) -> CGFloat { max(0, min(hi, r.maxX) - max(lo, r.minX)) }
        guard let text = lines.filter({ y >= $0.minY - 2 && y <= $0.maxY + 2 && overlap($0) >= span * 0.5 })
                .max(by: { overlap($0) < overlap($1) }) else { return nil }
        let under = text.minY - 3
        return (CGPoint(x: a.x, y: under), CGPoint(x: b.x, y: under))
    }

    public static func ontoLine(_ box: CGRect, line: CGRect) -> CGRect {
        let x = line.maxX > box.minX && line.minX < box.maxX ? box.minX : line.minX - 8
        return CGRect(x: x, y: line.midY - box.height / 2, width: max(box.width, line.width + 16), height: box.height)
    }

    /// Claude's box moved onto the row of a control it sits in but is far smaller than (an
    /// arrow at a field's end, an icon in a toolbar strip): kept where Claude put it across,
    /// given the control's top and height. Nil unless the box's middle is within the control
    /// across and within a box's height of it up and down (the arrow box in the 4 Nov takes
    /// was half a field low, and a click in its middle missed the arrow).
    public static func ontoRow(_ box: CGRect, of rects: [CGRect]) -> CGRect? {
        rects.filter { $0.minX <= box.midX && box.midX <= $0.maxX && $0.width > box.width * 1.5
            && $0.height <= max(box.height * 2, 44) && abs($0.midY - box.midY) <= max(box.height, $0.height) }
            .min { abs($0.midY - box.midY) < abs($1.midY - box.midY) }
            .map { CGRect(x: box.minX, y: $0.minY, width: box.width, height: $0.height) }
    }

    /// The control that best fits Claude's box among those the app reported round it (the
    /// most overlap; the first, at the box's centre, on a tie), or nil if none fits.
    public static func bestFit(_ found: [CGRect], for box: CGRect) -> CGRect? {
        func overlap(_ r: CGRect) -> CGFloat { let i = r.intersection(box); return i.isNull ? 0 : i.width * i.height / (r.width * r.height + box.width * box.height - i.width * i.height) }
        var best: CGRect?
        for r in found where fits(r, box: box) { if best == nil || overlap(r) > overlap(best!) { best = r } }
        return best
    }

    /// Where a click counts on a target ringed by a box: the box with a few points of slack,
    /// and never less than a small square round its centre. `exact`: the box is a control the
    /// app reported, so for a wide one (a field, a row) only a sliver past its top and bottom
    /// counts: just past them is the row beside it, as a click above the pop row in the
    /// 4 Nov take was. A small one (an icon) keeps the square.
    public static func boxReach(_ box: CGRect, exact: Bool = false) -> CGRect {
        let least = Walkthrough.Step.minReach
        if exact, box.width >= least { return box.insetBy(dx: -8, dy: -3) }
        return box.insetBy(dx: -8, dy: exact ? -3 : -8).union(CGRect(x: box.midX - least / 2, y: box.midY - least / 2, width: least, height: least))
    }

    /// How far round a target a click counts once its ring hugs a control: out to the
    /// control's far corner, but no more than half again the target's own size, so an
    /// outline that's wrong can't make the controls beside it count.
    public static func clickReach(radius: CGFloat, outline rect: CGRect, from p: CGPoint) -> CGFloat {
        let far = [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                   CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
            .map { hypot($0.x - p.x, $0.y - p.y) }.max() ?? 0
        return max(radius, min(far + 2, radius * 1.5))
    }

    /// How long a target's ring waits for the control under it before it's drawn as a
    /// circle (it hugs the control when the search comes back). The search is a few
    /// milliseconds once the app's been read, so this is almost never reached.
    public static let outlineWait: TimeInterval = 0.06

    /// The screenshot a tag's screen number means; 0 is the one with the cursor.
    public static func shot<S>(_ n: Int, in shots: [S], index: (S) -> Int, hasCursor: (S) -> Bool) -> S {
        shots.first { n == TagParser.cursorScreen ? hasCursor($0) : index($0) == n } ?? shots.first(where: hasCursor) ?? shots[0]
    }

    // MARK: Notes that go with a turn

    /// While they're trying it themselves, every turn says so.
    public static let tryFirstNote = "TRY FIRST: the user asked to try it themselves. In a task, say only the goal of the next step in "
        + "words and mark it with QUIZ instead of TARGET or HOVER: nothing drawn on it, nothing said about where it is. If they miss, "
        + "the app tells you: first a hint in words, then a light HIGHLIGHT on the area where it lives, and only after that show "
        + "it with a TARGET. For an idea, give them a problem to work out instead of explaining further, but still mark and "
        + "name the things they'll work with (NAMES, every form of each), so the working they finish is in the same colours."

    /// The notes that go with every turn after the app's own context: the teaching
    /// notes, recent practice moves, "try first", and the topic (questions only).
    public static func extras(notes: String?, recentMoves: PracticeMoves, tryFirst: Bool, topic: String? = nil) -> [String] {
        var out: [String] = []
        if let notes { out.append(notes) }
        if let recent = recentMoves.note { out.append(recent) }
        if tryFirst { out.append(tryFirstNote) }
        if let topic { out.append("Current topic: \(topic). The earlier turns are about it.") }
        return out
    }

    /// The accessibility names found inside a region the user marked with the gesture.
    public static func elementsNote(_ found: [String]) -> String? {
        found.isEmpty ? nil : "Accessibility data inside the highlighted region (use these exact strings when relevant, "
            + "don't re-read them from the image): " + found.joined(separator: "; ") + "."
    }

    /// How marks from Mark mode are described: one line per mark (`Mark.describe`).
    public static func marksNote(_ lines: [String]) -> String {
        "The user marked things on screen in magenta, numbered in the order they drew them. "
            + "Treat them as exactly what they mean; they're the user's marks, not part of the interface. "
            + "Refer to them by number (\"your 1\").\n" + lines.joined(separator: "\n")
    }

    /// Sent with a message typed on the answer line under a practice question. A bare "20"
    /// read as a stray message: Claude gave a hint, then credited it a turn late (4 Nov take).
    /// A message typed on the reply line under Navi's words, rather than a fresh question.
    public static func replyLineNote(cutInAfter sentence: String?, step: String?) -> String {
        var s = "They wrote the message below on the reply line under your words"
        if let sentence, !sentence.isEmpty { s += ", cutting in while you were saying: \"\(sentence)\"" }
        if let step, !step.isEmpty { s += ", with the step \"\(step)\" waiting" }
        return s + ". It may be a question about what you said, a correction, or a change of subject: answer that. "
            + "Keep the lesson going unless they've moved on; if they've changed the subject, say so in a few words and start fresh."
    }

    /// Remote desktop and streaming clients: the window shows another computer's screen, so nothing in it
    /// can be read through accessibility here. Bundle IDs first, names as a fallback.
    static let remoteDesktopIDs: Set<String> = [
        "com.moonlight-stream.Moonlight", "com.apple.ScreenSharing", "com.microsoft.rdc.macos", "tv.parsec.www",
        "com.realvnc.vncviewer", "com.p5sys.jump.mac.viewer", "com.p5sys.jump.mac.viewer.web",
        "com.teamviewer.TeamViewer", "com.philandro.anydesk", "com.carriez.rustdesk",
    ]
    static let remoteDesktopNames = ["moonlight", "screen sharing", "remote desktop", "windows app", "parsec",
                                     "vnc viewer", "jump desktop", "teamviewer", "anydesk", "rustdesk"]

    public static func isRemoteDesktop(bundleID: String?, name: String?) -> Bool {
        if let bundleID, remoteDesktopIDs.contains(bundleID) { return true }
        guard let n = name?.lowercased() else { return false }
        return remoteDesktopNames.contains(n)
    }

    /// Told to Claude when the app in front is a remote desktop client. Kept short on purpose.
    public static func remoteDesktopNote(appName: String?) -> String {
        "The app in front (\(appName ?? "a remote desktop client")) shows another computer's screen streamed into a window. "
            + "Its controls can't be read from this Mac, so place marks from what you see, and check the next screenshot "
            + "before treating a step as done. That computer may not be a Mac: go by the system on screen. "
            + "If small text is too blurred by the stream to read, say so rather than guess."
    }

    public static let practiceAnswerNote = "The message below came while your last practice question was open, so it's most likely their answer to it: if it is, say first whether it's right."

    /// The last few practice moves, so Navi varies them rather than repeating one.
    public struct PracticeMoves: Equatable {
        public private(set) var recent: [String] = []
        public init() {}

        /// Notes the move a reply used ([TRY:…]), keeping the last four, newest last.
        public mutating func note(_ reply: String) {
            guard let move = TagParser.practiceMove(reply) else { return }
            recent = Array((recent.filter { $0 != move } + [move]).suffix(4))
        }

        public var note: String? {
            recent.isEmpty ? nil : "Practice moves used recently (if you add practice, choose a different one): " + recent.joined(separator: ", ") + "."
        }
    }

    // MARK: Topics

    /// The topic after an answer: a question takes the reply's [TOPIC] (or none); a
    /// lesson step keeps the current one unless the reply names a new one.
    public static func topic(after reply: String, question: Bool, current: String?) -> String? {
        question ? TagParser.topic(reply) : (TagParser.topic(reply) ?? current)
    }

    /// The pill's words: the topic, and the step for a lesson.
    public static func pillText(topic: String?, stepsTaken: Int?, of total: Int? = nil, files: Int = 0) -> String? {
        let attached = files == 1 ? "1 file" : files > 1 ? "\(files) files" : nil
        guard let topic else { return attached.map { "This conversation · \($0)" } }
        var text = topic
        if let n = stepsTaken, n > 0 {
            text += total.map { $0 > n ? " · step \(n + 1) of \($0)" : " · step \(n + 1)" } ?? " · step \(n + 1)"
        }
        return text + (attached.map { " · " + $0 } ?? "")
    }

    /// The document open in the app in front, from the context Navi reads ("Open document: …"),
    /// when it's the kind of thing worth keeping for a conversation: slides, PDFs, documents, notes.
    /// The link offering to add what an answer needed: "Add your lecture slides…".
    public static func materialLink(_ what: String) -> String {
        var w = what.trimmingCharacters(in: .whitespaces)
        // "Lecture slides" reads as a sentence; "GIS notes" keeps its capitals.
        let first = w.prefix { $0 != " " }
        if first.count > 1, first.dropFirst().allSatisfy({ !$0.isUppercase }) { w = w.prefix(1).lowercased() + w.dropFirst() }
        if !w.lowercased().hasPrefix("your ") && !w.lowercased().hasPrefix("the ") { w = "your " + w }
        return "Add \(w) to this conversation…"
    }

    public static func openDocument(in context: String?) -> String? {
        guard let line = context?.split(separator: "\n").first(where: { $0.hasPrefix("Open document: ") }) else { return nil }
        let path = String(line.dropFirst("Open document: ".count)).trimmingCharacters(in: .whitespaces)
        let kinds: Set<String> = ["pdf", "key", "pptx", "ppt", "docx", "doc", "pages", "md", "txt", "rtf", "odt", "odp", "epub", "csv", "xlsx", "numbers", "ipynb"]
        guard path.hasPrefix("/"), kinds.contains((path as NSString).pathExtension.lowercased()) else { return nil }
        return path
    }

    /// Files they gave Navi for this conversation.
    public static func givenFilesNote(_ paths: [String]) -> String {
        "They've given you these for this conversation (read them when a question needs them; a folder, look inside): "
            + paths.joined(separator: ", ")
    }

    /// Dropped files in a few words: "practical3.pdf", "a.pdf and b.pdf", "the GIS folder", "4 files".
    public static func filesInWords(_ paths: [String]) -> String {
        func name(_ p: String) -> String {
            var dir: ObjCBool = false
            let n = (p as NSString).lastPathComponent
            return FileManager.default.fileExists(atPath: (p as NSString).expandingTildeInPath, isDirectory: &dir) && dir.boolValue
                ? "the \(n) folder" : n
        }
        switch paths.count {
        case 0: return "nothing"
        case 1: return name(paths[0])
        case 2: return "\(name(paths[0])) and \(name(paths[1]))"
        default: return "\(paths.count) files"
        }
    }

    // MARK: The wait

    /// The status line while Claude works on an answer: true stages only, from what
    /// Claude has said so far (it shares that it's thinking and roughly how much, never
    /// what). Each line stays up long enough to read; a stage that's already over by
    /// then is skipped, so a quick answer doesn't flash three lines past.
    public struct WaitLine {
        /// A line stays at least this long before the next replaces it.
        public static let hold: TimeInterval = 0.7
        /// After this long without the answer: "Still thinking…".
        public static let stillAfter: TimeInterval = 15
        public static let still = "Still thinking…"

        public enum Decision: Equatable { case show, later(TimeInterval), ignore }

        public private(set) var showing: String?
        private var shownAt = Date.distantPast
        public private(set) var waiting: String?

        public init() {}

        /// The line for a stage of the wait.
        public static func line(for w: Shell.Waiting) -> String {
            switch w {
            case .sent: return "Reading your screen…"
            case .thinking(let n): return n < 600 ? "Thinking…" : "Thinking it through…"
            }
        }

        /// A line was put up (by this, or by the app's own "Looking…").
        public mutating func shown(_ line: String, at now: Date) {
            showing = line
            shownAt = now
            waiting = nil
        }

        /// The wait wants `line` up: now, after the current one has had its time (the latest
        /// wanted wins), or not at all if it's already there or on its way.
        public mutating func want(_ line: String, at now: Date) -> Decision {
            guard line != showing else { waiting = nil; return .ignore }
            let left = Self.hold - now.timeIntervalSince(shownAt)
            if left <= 0 { return .show }
            let first = waiting == nil
            waiting = line
            return first ? .later(left) : .ignore
        }

        /// The answer is here, or the wait is over: nothing more to show.
        public mutating func end() { showing = nil; waiting = nil; shownAt = .distantPast }
    }

    /// What Claude hears when a kept lesson is picked up from the menu or History.
    public static let resumeEvent = "They've come back to this lesson after a break: it was kept from an earlier sitting. "
        + "The screen may look quite different now. In a few words say where they'd got to, then give the next step from what's on screen."

    /// The same question three times running: a rare grumpy look, as a wink.
    public struct RepeatWatch {
        private var recent: [String] = []
        public init() {}

        /// True on the third time running (and then it starts counting again). Digits and
        /// operators count as words: "what is 7 × 8" and "what is 7 + 8" are different questions.
        public mutating func note(_ q: String) -> Bool {
            let key = q.lowercased().filter { $0.isLetter || $0.isNumber || $0.isSymbol || $0 == " " }.trimmingCharacters(in: .whitespaces)
            recent = Array((recent + [key]).suffix(3))
            guard recent.count == 3, Set(recent).count == 1 else { return false }
            recent = []
            return true
        }
    }

    // MARK: After an answer

    /// What a finished answer means for the lesson.
    public enum AfterAnswer: Equatable {
        /// It gave a step: arm it and wait for the user.
        case armStep
        /// It showed work the app can't see finish: wait for "continue" (or "I did it").
        case waitForContinue
        /// A step that's a scroll ("scroll down to Export"): moving on when they scroll.
        case waitForScroll
        /// A step that's typing ("type export in the search field"): moving on once they've typed.
        case waitForTyping
        /// Nothing drawn: the lesson, if any, is over.
        case finish
        /// Drawings but no step: leave things as they are.
        case carryOn
    }

    /// How long marks on a finished task's last reply ([DONE]) stay up.
    public static let doneMarksLast: TimeInterval = 4

    /// `act`: a scroll or typing step Claude declared ([STEP:scroll:…], [STEP:type:…]); without
    /// one, the words decide.
    public static func afterAnswer(hasStep: Bool, stepsLeft: Int, drew: Bool, said: String, inLesson: Bool = false,
                                   done: Bool = false, act: TagParser.Act? = nil) -> AfterAnswer {
        if hasStep && stepsLeft > 0 { return .armStep }
        // Claude says the task is finished: whatever it drew is showing what changed, not a step.
        if done { return .finish }
        if inLesson, stepsLeft > 0 {
            if case .scroll? = act { return .waitForScroll }
            if case .type? = act { return .waitForTyping }
            if asksToScroll(said) { return .waitForScroll }
            if asksToType(said) { return .waitForTyping }
            // Anything else they're to do in a lesson waits visibly on the card, never silently.
            if drew { return .waitForContinue }
        }
        if drew, ["continue", "i did it"].contains(where: said.lowercased().contains) { return .waitForContinue }
        return drew ? .carryOn : .finish
    }

    /// Whether a lesson's last words ask them to scroll ("Scroll down to Export"),
    /// rather than mention it ("no need to scroll").
    public static func asksToScroll(_ said: String) -> Bool {
        let s = said.lowercased()
        guard let r = s.range(of: #"\bscroll(ing)?\b"#, options: .regularExpression) else { return false }
        let before = s[s.startIndex..<r.lowerBound].suffix(14)
        return !["don't ", "no need to ", "without ", "not ", "no "].contains { before.hasSuffix($0) }
    }

    /// Whether a sentence tells them to click something (not "don't click").
    public static func asksToClick(_ said: String) -> Bool {
        let s = said.lowercased()
        guard let r = s.range(of: #"\b(double[- ]?|right[- ]?)?click\b"#, options: .regularExpression) else { return false }
        let before = s[s.startIndex..<r.lowerBound].suffix(14)
        return !["don't ", "no need to ", "not "].contains { before.hasSuffix($0) }
    }

    /// Whether the step's words ask for a double-click (opening a file, a disk image).
    public static func asksToDoubleClick(_ said: String) -> Bool {
        said.lowercased().range(of: #"double[- ]?click"#, options: .regularExpression) != nil
    }

    /// Whether the words tell them to double-click, as an instruction ("Double-click the
    /// layer", "Now double-click it"), not a remark ("Double-clicking isn't opening it") or
    /// one choice of two ("Double-click the layer, or just click it").
    public static func saysDoubleClick(_ said: String) -> Bool {
        let s = said.lowercased()
        return s.range(of: #"(^|[.!?:]\s+)(now |then |so )?double[- ]?click (the |it|on |that |this |its |your |\w)"#, options: .regularExpression) != nil
            && s.range(of: #"\bor (just |simply )?(single[- ]?)?click"#, options: .regularExpression) == nil
    }

    /// The move a step asks for, decided once as the step is made: what its tag named, or
    /// for the older TARGET form what the reply's visible words say (never its hidden tags,
    /// where a learned skill may mention a double-click). A click whose words tell them to
    /// double-click is a double-click: the words are what they follow (in the 4 Nov
    /// self-driven take Claude tagged STEP:click under "Double-click the UK cities layer",
    /// the pill said Click, and it took Claude three turns and a "Correction:" to recover).
    public static func stepKind(_ a: Annotation?, hover: Bool, reply: String) -> Walkthrough.Step.Kind {
        if hover { return .hover }
        let said = TagParser.parse(reply).text
        guard let kind = a?.stepKind else { return asksToDoubleClick(said) ? .double : .click }
        return kind == .click && saysDoubleClick(said) ? .double : kind
    }

    /// Whether a lesson's last words ask them to type something ("type export in the search
    /// field"), rather than name a type ("choose the file type") or tell them not to.
    public static func asksToType(_ said: String) -> Bool {
        // Pressing Enter on its own isn't typing; "type :Tutor and press Enter" still is.
        let s = said.lowercased().replacingOccurrences(of: #"\b(?:(?:press|hit|tap)(?:ing)?\s+(?:the\s+)?(?:enter|return)(?:\s+key)?|enter key)\b"#,
                                                        with: " ", options: .regularExpression)
        // Carrying on with typing, or a key the step is about ("press Escape" in Neovim).
        if s.range(of: #"\b(?:keep|start|finish|carry on) typing\b|\b(?:press|hit|tap)(?:ing)?\s+(?:the\s+)?(?:escape|esc)\b"#, options: .regularExpression) != nil {
            return true
        }
        var from = s.startIndex
        while let r = s.range(of: #"\b(type|enter|search for|fill in)\b"#, options: .regularExpression, range: from..<s.endIndex) {
            from = r.upperBound
            let before = s[s.startIndex..<r.lowerBound].suffix(14)
            if ["don't ", "no need to ", "not ", "never "].contains(where: { before.hasSuffix($0) }) { continue }
            // "The file type", "a type of chart": the noun, which asks for nothing.
            if s[r] == "type", s[r.upperBound...].hasPrefix(" of ")
                || ["the ", "a ", "this ", "that ", "each ", "any ", "of ", "file ", "data ", "font ", "layer ", "field ", "column ", "chart "]
                    .contains(where: { before.hasSuffix($0) }) { continue }
            return true
        }
        return false
    }

    /// How long a scroll step waits for the scroll before it stops watching (they can
    /// still say continue): long enough to read the sentence and find the page.
    public static let scrollWindow: TimeInterval = 45
    /// How far they must scroll (points) for it to count, so a nudge of the wheel doesn't.
    public static let scrollCounts: CGFloat = 40

    /// A lesson worth celebrating when it ends.
    public static func celebrates(stepsTaken: Int) -> Bool { stepsTaken >= 3 }

    // MARK: Lesson events (what Claude is told happened)

    public static func stepEvent(_ label: String, hovered: Bool, step: Int) -> String {
        "the user \(hovered ? "rested the pointer on" : "clicked") \"\(label)\" (step \(step))."
    }
    /// A practice question ([QUIZ]) answered: right, or not yet.
    public static func quizEvent(_ label: String, right: Bool) -> String {
        right ? "the user found it themselves: they clicked \(label). Confirm it briefly and warmly, then move on."
            : "the user clicked somewhere that isn't \(label). Don't reveal it yet: give one hint that narrows it down (in words or a light mark), and ask again with the same QUIZ. If this is their second miss, show it."
    }
    /// For when they carry on while it's thinking: the screen has moved past the step.
    public static let actedAgainNote = " They kept going while you were working this out, so go by this screenshot, not the last: "
        + "they may be a step or two ahead. Skip anything that already looks done and give the next step still to do, "
        + "or finish if it's all done."
    /// The lesson log's line for a step taken.
    public static func stepLog(_ label: String, hovered: Bool, quiz: Bool?) -> String {
        quiz.map { $0 ? "Answered the practice question correctly (\(label))" : "Clicked somewhere other than \(label) in a practice question" }
            ?? "\(hovered ? "Hovered over" : "Clicked") \"\(label)\""
    }
    public static func saidEvent(_ q: String) -> String { "the user said: \"\(q)\"" }

    public static func backEvent(_ label: String) -> String {
        "the user switched away and has now come back. If the step you last gave (\(label)) looks done on this screenshot, "
            + "give the next step; otherwise give it again in a few words."
    }
    public static func spaceEvent(_ label: String) -> String {
        "the window changed Space or went full screen, so everything moved. If the step you last gave (\(label)) looks done, "
            + "give the next step; otherwise give it again at its new position in a few words."
    }
    public static func missEvent(_ label: String) -> String {
        "the user clicked somewhere else in the app, not on \(label). They may have done it another way (a menu, a shortcut) "
            + "or be exploring. If the new screen shows it done, give the next step. If not, point at it again in one short "
            + "sentence, without repeating your earlier explanation."
    }
    public static func dialogEvent(_ label: String, window: String) -> String {
        "a dialog or new window (\(window)) appeared over the step (\(label)). If it needs dealing with first, say so in one "
            + "sentence and point at the button; otherwise give the step again in a few words."
    }
    public static func didItEvent(_ label: String) -> String {
        "the user says they did it (\(label)). Check the screenshot: if it's done, give the next step; if not, say kindly "
            + "what still looks different and point at it."
    }
    public static func showAgainEvent(_ label: String) -> String {
        "the user asked to see the step again (\(label)). Give it again with a TARGET, in a few words."
    }
    public static func stuckEvent(_ label: String) -> String {
        "the user says they're stuck on \(label). Show exactly where with a TARGET and one sentence of why."
    }
    /// After an errand: what was opened or saved, so Claude carries on from the new screen.
    public static func openedEvent(_ things: [String]) -> String {
        "you opened \(things.joined(separator: " and ")); it's in front now. Carry on from this screen: point at what they "
            + "need on it, or finish. Don't open it again."
    }
    public static func downloadedEvent(_ path: String) -> String {
        "the download finished: it's saved at \(path). Carry on: open it in the app it's for if that's the next step, "
            + "or say where it is and what to do with it."
    }
    /// System dialogs that come forward over whatever you're doing (password and
    /// keychain prompts, permission alerts): not a switch to another app.
    public static let systemDialogs: Set<String> = [
        "com.apple.SecurityAgent", "com.apple.coreservices.uiagent", "com.apple.UserNotificationCenter",
        "com.apple.LocalAuthentication.UIAgent", "com.apple.accessibility.universalAccessAuthWarn",
        "com.apple.CoreLocationAgent", "com.apple.tccd",
    ]
    /// The same on Windows, where an app's id is its executable's name: UAC, the credential
    /// prompt, the lock screen, and the shell's toasts and flyouts.
    public static let systemDialogExes: Set<String> = [
        "consent.exe", "credentialuibroker.exe", "lockapp.exe", "shellexperiencehost.exe",
    ]
    /// Whether the app with this id (a Mac bundle id or a Windows executable) is a system dialog.
    public static func isSystemDialog(_ id: String) -> Bool {
        systemDialogs.contains(id) || systemDialogExes.contains(id.lowercased())
    }

    /// How long after an errand an app coming forward counts as the errand's doing.
    public static let errandSettle: TimeInterval = 6
    /// How many looks in a row may follow errands before Navi stops and waits.
    public static let errandChain = 3

    /// The item to pick from the list a step opens, when the words name it: "Open the Renderer
    /// list and choose Graduated" → "Graduated". The item has to be named as the list writes it
    /// (a capital, a number, or quoted): "choose the field that holds city size" names none.
    /// A menu is the menu bar's (`MenuKeys.path`), not a list. `TagParser.pick` is the surer
    /// way; this reads the older replies.
    public static func listPick(in said: String) -> String? {
        let opens = #"(?i)\b(?:open|click|use|expand|drop)\b[^.;]{0,60}?\b(?:list|drop-?down|pop-?up|picker|selector|combo box)\b[^.;]{0,40}?"#
            + #"\b(?:choose|pick|select|click|set it to|switch(?: it)? to)\s+"#
        guard let r = said.range(of: opens, options: .regularExpression) else { return nil }
        var rest = String(said[r.upperBound...])
        if let q = rest.range(of: #"^["“']([^"”']{1,40})["”']"#, options: .regularExpression) {
            return String(rest[q]).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”' "))
        }
        for stop in [",", ".", ";", ":", "(", " from ", " in ", " so ", " which ", " to ", " and ", " then ", " at ", " for ", " near ",
                     " under ", " just ", " it's ", " it ", " that ", " there", " when ", " once ", " where "] {
            if let s = rest.range(of: stop, options: .caseInsensitive) { rest = String(rest[..<s.lowerBound]) }
        }
        let words = rest.trimmingCharacters(in: .whitespaces)
        guard let first = words.first, first.isUppercase || first.isNumber, words.count >= 2, words.count <= 40,
              words.split(separator: " ").count <= 4 else { return nil }
        return words
    }

    /// What a scroll instruction is scrolling to: "Scroll down to Rendering" → "Rendering",
    /// "Scroll up until you see the Camera dropdown" → "Camera". A quoted name wins.
    public static func scrollTarget(_ said: String) -> String? {
        // A quote stands on its own: the apostrophes in "the Camera's settings, where it's set" aren't one.
        if let q = said.range(of: #"(?<![\p{L}\d])["“']([^"”']{2,40})["”'](?![\p{L}\d])"#, options: .regularExpression) {
            return String(said[q]).trimmingCharacters(in: CharacterSet(charactersIn: "\"“”' "))
        }
        guard let r = said.range(of: #"(?i)scroll(?:ing)?\b[^.;]*?\b(?:to|until you (?:see|reach|find|get to)|until)\s+(?:the\s+)?"#,
                                 options: .regularExpression) else { return nil }
        var rest = String(said[r.upperBound...])
        for stop in [",", ".", ";", " and ", " section", " heading", " folder", " setting", " option", " row", " panel", " tab", " button",
                     " dropdown", " menu", " which", " where", " so ", " near", " just", " in the", " at the", " below", " above"] {
            if let s = rest.range(of: stop, options: .caseInsensitive) { rest = String(rest[..<s.lowerBound]) }
        }
        var words = rest.trimmingCharacters(in: .whitespaces)
        if words.hasSuffix("'s") || words.hasSuffix("’s") { words = String(words.dropLast(2)) }   // "the Camera's settings" → Camera
        guard words.count >= 2, words.split(separator: " ").count <= 4, !["it", "them", "the bottom", "the top", "the end"].contains(words.lowercased())
        else { return nil }
        return words
    }

    /// While a scroll step's target isn't in view, how far (points) and how long the scrolling
    /// may go before Navi asks Claude again (they may be going the wrong way).
    public static let scrollGiveUp: CGFloat = 4000
    public static let scrollPatience: TimeInterval = 20
    /// How long scrolling must pause before Navi reads the screen.
    public static let scrollPause: TimeInterval = 1.0

    public static func scrolledToEvent(_ target: String) -> String {
        "the user scrolled and \(target) is now in view. Give the next step on it."
    }

    public static let scrollStepEvent = "the user scrolled as you asked. If the screen now shows what they were scrolling to, "
        + "give the next step; if it isn't in view yet, tell them to keep scrolling, in a few words."
    /// How a typing step ended, from the keys Navi saw in the lesson's app (Return or not, never which others).
    public enum TypedEnd: Equatable {
        /// Return was the last key. `only`: it was the only key (the step was just "press Return").
        case returned(only: Bool)
        /// Return was pressed, and more was typed after it with no Return since.
        case typedOn
        /// No Return seen since the step was given.
        case noReturn
    }
    public static func typedEnd(keys: Int, returns: Int, endedOnReturn: Bool) -> TypedEnd {
        endedOnReturn ? .returned(only: keys <= 1) : returns > 0 ? .typedOn : .noReturn
    }
    /// What Claude is told when a typing step is taken. Navi saw whether Return was pressed, so it
    /// says so: a screenshot often can't (Neovim leaves ":e" on its bottom line after it has run,
    /// and on 2026-11-23 Claude asked for Return again, twice, after it had been pressed).
    public static func typedEvent(_ end: TypedEnd) -> String {
        switch end {
        case .returned(let only):
            return "the user \(only ? "pressed Return" : "typed and pressed Return") in the app: Navi saw the key, and it was the last one pressed. "
                + "Count what was typed as entered and run, even if the screen looks the same as before: many commands leave no trace "
                + "(Vim and Neovim keep the command on the bottom line after it has run). Never ask them to press Return for it again. "
                + "If the screen shows it worked, give the next step. If you can't see any effect, say plainly that it ran but nothing "
                + "visible changed, and give the next thing to try or check."
        case .typedOn:
            return "the user typed, pressed Return, then typed more, and Navi hasn't seen Return since. If the screen shows text typed "
                + "but not entered, ask for Return in a few words; if it shows the step worked, give the next step."
        case .noReturn:
            return "the user typed as you asked, and Navi hasn't seen Return pressed since you gave the step. If the step needs Return "
                + "and the screen shows the text typed but not entered, ask for Return in a few words; if the screen shows it worked "
                + "(results, the text in place), give the next step; if not, say what to do in a few words."
        }
    }
    /// The sentence of a reply that asks for the typing: the last one that says to type or to press
    /// Return, or failing that the last sentence. Kept short, for the lesson's record.
    public static func typingAsk(_ text: String) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
        let parts = flat.replacingOccurrences(of: #"(?<=[.!?])\s+(?=[A-Z"“(])"#, with: "\u{1}", options: .regularExpression)
            .components(separatedBy: "\u{1}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let ask = parts.last { asksToType($0) || asksForReturn($0) } ?? parts.last ?? ""
        return ask.count > 160 ? String(ask.prefix(157)) + "…" : ask
    }
    /// The lesson's record of a typing step: what was asked, in Claude's words, and what Navi saw
    /// them do. It never claims what was typed, since Navi doesn't read the keys.
    public static func typedLog(asked: (place: String?, said: String)?, end: TypedEnd) -> String {
        let place = asked?.place.map { " in \($0)" } ?? ""
        let did: String
        switch end {
        case .returned(only: true): did = "They pressed Return\(place)."
        case .returned(only: false): did = "They typed\(place) and pressed Return."
        case .typedOn: did = "They typed\(place), pressed Return, and typed more without Return since."
        case .noReturn: did = "They typed\(place); Return not seen."
        }
        guard let said = asked?.said, !said.isEmpty else { return did }
        return "Asked: \"\(said)\" \(did)"
    }
    /// After the last key, how long typing must pause before it counts as done. Long enough
    /// to hunt for a key (":Tu", a pause, "tor") without Navi looking mid-word (2026-11-05).
    public static let typingPause: TimeInterval = 2.5
    /// With Return still to press, how long typing must stop before Navi looks anyway.
    public static let typingPauseBeforeReturn: TimeInterval = 8

    /// The step says to finish with Return ("Type :Tutor and press Enter"): a pause isn't the end of it then.
    public static func asksForReturn(_ said: String) -> Bool {
        said.range(of: #"\b(?:press|hit|tap)(?:ing)?\s+(?:the\s+)?(?:return|enter)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// How long after a key a typing step counts as done: soon after Return, otherwise once
    /// the typing pauses, and only after a long stop when the step still wants Return.
    public static func typingWait(returnKey: Bool, wantsReturn: Bool) -> TimeInterval {
        returnKey ? 0.3 : wantsReturn ? typingPauseBeforeReturn : typingPause
    }
    public static let movedOnEvent = "the screen changed while you were answering, so the user has probably already moved on. "
        + "This is the screen now: answer for it. If what you were about to point at is done, give the next thing; "
        + "if it's gone, say where it is now."
    public static func windowEvent(_ what: String) -> String {
        "the user \(what) the window, so it isn't where it was. If the step you last gave is still the next thing to do, "
            + "give it again at its new position; if the screen shows it's done, give the next step."
    }
    public static let scrolledEvent = "the user scrolled, so the page moved. If the step you last gave is still the next thing to do, "
        + "give it again at its new position; if the screen shows it's done, give the next step."
    public static func shortcutEvent(_ label: String) -> String {
        "the user pressed a keyboard shortcut and the screen changed. They may have done the step (\(label)) "
            + "with the keyboard. If it looks done, give the next step; if not, point at it again in a few words."
    }

    // MARK: Away and back

    /// What a change means for a lesson in progress.
    public enum Change { case switched, space, miss }
    public enum Reaction: Equatable { case look, pause, ignore }
    /// Fresh looks after clicks elsewhere in the app, per step, so it can't loop.
    public static let maxLooks = 3

    /// `stepShowing`: the step can still be seen after the change (two apps side by side,
    /// focus moved to the one beside it): nothing moved, so the step waits rather than pausing.
    public static func reaction(to change: Change, inLessonApp: Bool, onLessonScreen: Bool, paused: Bool, looks: Int,
                                stepShowing: Bool = false) -> Reaction {
        switch change {
        case .switched:
            if inLessonApp { return paused ? .look : .ignore }
            return onLessonScreen && !paused && !stepShowing ? .pause : .ignore
        case .space:
            if inLessonApp { return .look }
            return paused ? .ignore : .pause
        case .miss:
            // A click in another app leaves the step waiting: the app it brings forward is
            // judged as a switch (`.switched`), once its window is up.
            if inLessonApp { return looks < maxLooks ? .look : .ignore }
            return .ignore
        }
    }

    // MARK: Slow apps

    public static let settleFirst: TimeInterval = 4
    public static let settleMost: TimeInterval = 10

    /// The first settle wait for an app: the usual 4 s, or a little over what it needed last time.
    public static func settleTimeout(remembered: TimeInterval?) -> TimeInterval {
        guard let r = remembered, r > settleFirst else { return settleFirst }
        return min(settleMost, r + 1)
    }

    /// What to remember after a settle: the time, if the app was slow; otherwise forget it.
    public static func rememberedSettle(took: TimeInterval) -> TimeInterval? { took > settleFirst ? took : nil }

    // MARK: Dialogs over a step

    /// An on-screen window (top-left coordinates). On the Mac, `id` is a
    /// CGWindowID and `pid` a pid_t; another shell uses its own handles.
    public struct ScreenWindow: Equatable {
        public let id: UInt32
        public let pid: Int32
        public let layer: Int
        public let bounds: CGRect
        public let name: String

        public init(id: UInt32, pid: Int32, layer: Int, bounds: CGRect, name: String) {
            (self.id, self.pid, self.layer, self.bounds, self.name) = (id, pid, layer, bounds, name)
        }
    }

    /// How often `Tutor.Watch` is asked, unprompted, while a step is armed: it catches a
    /// dialog over the step (the old 0.5 s poll with its 0.8 s debounce), and its first tick
    /// counts a ring whose patch changed with no click.
    public static let watchTick: TimeInterval = 1.5
    /// After a shortcut or Return in the lesson's app, how long the app gets before the look.
    public static let keyWait: TimeInterval = 1.0
    /// After they click a list's control, how long its item gets to show before the walk hands
    /// over to a look at the list (an app whose lists Navi can't read).
    public static let listShowWait: TimeInterval = 2.0

    // MARK: Explanation colours

    /// The words of `beat` its references name, by index: the marked word, and the words
    /// after it that spell out the rest of a longer name ("[=right angle]right angle").
    public static func refWords(_ beat: Beat) -> [Int: String] {
        func key(_ w: Substring) -> String { String(w.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }) }
        let words = beat.text.split(separator: " ").map(key)
        var out: [Int: String] = [:]
        for r in beat.refs where r.word < words.count {
            out[r.word] = r.name
            for (k, part) in r.name.split(separator: " ").map(key).enumerated().dropFirst() {
                guard r.word + k < words.count, words[r.word + k] == part else { break }
                out[r.word + k] = r.name
            }
        }
        return out
    }

    /// Which explanation colour each named thing gets, 3Blue1Brown-style. The reply
    /// declares the things it will refer to ([NAMES:a | b | c]); with two or more, each
    /// takes the next free colour in declared order and keeps it in every mark, caption
    /// word and formula letter. One thing, or none, is ink. Indices into
    /// `Tokens.explanation`; nil means the pen's ink. The shell turns them into colours.
    public struct ColourBinding {
        public let on: Bool
        public let count: Int
        /// Each declared name's colour index (lowercased).
        public private(set) var byName: [String: Int] = [:]
        /// Single letters that name a coloured thing: "a", "side b".
        public private(set) var letterIndex: [Character: Int] = [:]

        /// Ink throughout.
        public init(count: Int = Tokens.shared.explanation.count) { (on, self.count) = (false, max(1, count)) }

        /// Colours for `names`. `carried`: names from earlier in a lesson keep their colour;
        /// new ones take the lowest free index. Past the palette a name stays ink (never a
        /// colour another thing already has). One new name colours only if it was carried.
        public init(names: [String], carried: [String: Int] = [:], count: Int = Tokens.shared.explanation.count) {
            self.count = max(1, count)
            let names = names.map { $0.lowercased().trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            on = names.count >= 2 || names.contains { carried[$0] != nil }
            guard on else { return }
            var taken = Set(carried.values)
            for n in names {
                if let i = carried[n], i < self.count {
                    byName[n] = i
                } else if let i = (0..<self.count).first(where: { !taken.contains($0) }) {
                    byName[n] = i
                    taken.insert(i)
                }
            }
            for (n, i) in byName { if let ch = Self.letter(n) { letterIndex[ch] = i } }
        }

        /// The last word of `s`, if it's one letter ("side a" → a).
        static func letter(_ s: String) -> Character? {
            guard let last = s.split(separator: " ").last, last.count == 1, let ch = last.first, ch.isLetter else { return nil }
            return ch
        }

        /// The colour index to draw `a` in, or nil for ink.
        public func index(for a: Annotation) -> Int? {
            if case .write = a { return nil }   // formulas are ink, with their letters bound
            return index(named: a.label)
        }

        /// The colour index of the declared thing `label` names: the name itself, or a label
        /// ending in a one-letter name ("side a" is a). Anything else is ink.
        public func index(named label: String?) -> Int? {
            guard on, let l = label?.lowercased().trimmingCharacters(in: .whitespaces), !l.isEmpty else { return nil }
            if let i = byName[l] { return i }
            if let ch = Self.letter(l), let i = byName[String(ch)] { return i }
            return nil
        }
    }
}

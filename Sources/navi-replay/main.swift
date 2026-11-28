// Plays saved lessons through the core on the fake shell, so a change to the
// teaching logic can be checked against real sessions, not just the checks.
//
// Each transcript in Navi's History folder holds Claude's replies and what the
// user did between them ("Just now: the user clicked "Layers" (step 1)"). The
// replay feeds those replies back as "Claude" and does what the user did, then
// writes everything the fake shell was asked to do (rings, words, kickers,
// looks) as a trace. Record traces before a change, check after it: every
// line that differs is either the point of the change or a regression.
//
//   swift run navi-replay            record traces to <History>/replay/
//   swift run navi-replay --check    compare with the recorded traces
//   swift run navi-replay <dir> …    another History folder
//
// The screenshots aren't looked at: the Mac shell's part (where controls are,
// whether the screen changed) is faked, as in the checks. The trace is the
// core's decisions.
import Foundation
import NaviCore

struct Turn: Decodable {
    var id: Int
    var kind: String
    var reply: String
    var sent: [String]
}
struct Transcript: Decodable {
    var id: String
    var turns: [Turn]
}

var args = Array(CommandLine.arguments.dropFirst())
let checking = args.contains("--check")
args.removeAll { $0 == "--check" }
let history = args.first.map { URL(fileURLWithPath: $0) }
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Navi/History")
let traces = history.appendingPathComponent("replay")

Bookmarks.useScratch()   // a replayed lesson must not touch their kept lessons
Skills.useScratch()      // or write the replies' [SKILL]s into their skills

@MainActor
func replay(_ t: Transcript) async -> [String] {
    let fake = FakeShell(screens: 1)
    let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                         screens: fake.screens)
    e.wait = { _ in }
    e.host = fake.host
    e.lessonWatch = fake.watch
    e.topicPill = fake.pill
    e.frontApp = { fake.ui.app }
    e.actions = fake.errands
    var queue: [String] = []
    e.send = { _, _, onText in
        let r = queue.isEmpty ? "" : queue.removeFirst()
        onText(r)
        try? await Task.sleep(nanoseconds: 2_000_000)
        return r
    }
    let shots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
    func ask(_ q: String) {
        e.ask(Tutor.Engine.Asking(question: q, fromCard: false, anchor: .zero, screenshots: { shots }, context: { (nil, nil) }))
    }
    func settle() async {
        // A step's follow-up may start a moment after the event, not within it (a list walk
        // hands over to the look after its wait): give it that moment, then wait for the turn.
        try? await Task.sleep(nanoseconds: 30_000_000)
        await e.turn?.value
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    var out = ["# \(t.id)"]
    for turn in t.turns {
        queue.append(turn.reply)
        let last = turn.sent.last ?? ""
        let before = fake.log.count
        var driver: String
        e.graceUntil = nil
        if let r = last.range(of: #"Just now: (.*)"#, options: .regularExpression) {
            let event = String(last[r]).dropFirst("Just now: ".count).split(separator: "\n").first.map(String.init) ?? ""
            if let q = event.firstMatch(of: #"^the user said: "(.*)"$"#) {
                driver = "asked: \(q)"
                ask(q)
            } else if let label = event.firstMatch(of: #"^the user clicked "([^"]*)""#) {
                if let s = e.lesson?.armed, s.label == label {
                    driver = "clicked the step: \(label)"
                    e.stepClicked(at: s.center, clicks: 1)
                    if e.lesson?.armed?.label == label, fake.caption.kicker?.contains("TWO QUICK CLICKS") == true {
                        driver += " (then double-clicked)"
                        e.stepClicked(at: s.center, clicks: 2)
                    }
                } else {
                    driver = "DIVERGED: they clicked \(label), armed is \(e.lesson?.armed?.label ?? "nothing"); carrying on"
                    e.carryOn(event)
                }
            } else if event.hasPrefix("the user clicked somewhere else") {
                driver = "clicked elsewhere"
                e.stepClicked(at: CGPoint(x: 10, y: 10), clicks: 1)
            } else {
                driver = "event: \(event.prefix(60))"
                e.carryOn(event)
            }
        } else {
            driver = "asked: \(last.split(separator: "\n").last ?? "")"
            ask(last)
        }
        await settle()
        out.append("")
        out.append("## turn \(turn.id) (\(turn.kind)) — \(driver)")
        out += fake.log[before...]
        if let l = e.lesson {
            out.append("state: armed=\(l.armed?.label ?? "none") taken=\(l.stepsTaken) kicker=\(fake.caption.kicker ?? "-") "
                       + "pinned=\(fake.caption.pinned.map { "\(Int($0.width))x\(Int($0.height))" } ?? "no") pause=\(fake.caption.waiting)")
        } else {
            out.append("state: no lesson; kicker=\(fake.caption.kicker ?? "-")")
        }
    }
    e.turn?.cancel()
    return out
}

extension String {
    /// The first capture group of `pattern`, if it matches.
    func firstMatch(of pattern: String) -> String? {
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: self, range: NSRange(startIndex..., in: self)),
              let r = Range(m.range(at: 1), in: self) else { return nil }
        return String(self[r])
    }
}

func diff(_ old: [String], _ new: [String]) -> [String] {
    // Lines whose count differs, in order: enough to see what moved, including a line
    // that now comes once where it came twice (the words pinned once, not twice).
    func counts(_ lines: [String]) -> [String: Int] { lines.reduce(into: [:]) { $0[$1, default: 0] += 1 } }
    let o = counts(old), n = counts(new)
    var seen = Set<String>(), out: [String] = []
    for l in old + new where !seen.contains(l) {
        seen.insert(l)
        let a = o[l] ?? 0, b = n[l] ?? 0
        guard a != b else { continue }
        if a > 0, b > 0 { out.append("± \(l)   (×\(a) → ×\(b))") }
        else { out.append((a > 0 ? "- " : "+ ") + l) }
    }
    return out
}

Task { @MainActor in
    let files = ((try? FileManager.default.contentsOfDirectory(atPath: history.path)) ?? [])
        .filter { $0.hasPrefix("transcript-") && $0.hasSuffix(".json") }.sorted()
    try? FileManager.default.createDirectory(at: traces, withIntermediateDirectories: true)
    var same = 0, changed = 0, fresh = 0, recorded = 0, divergences = 0
    var diverging: [String] = []
    for f in files {
        guard let data = FileManager.default.contents(atPath: history.appendingPathComponent(f).path),
              let t = try? JSONDecoder().decode(Transcript.self, from: data) else { print("skip \(f): can't read"); continue }
        let trace = await replay(t)
        let diverged = trace.filter { $0.contains("DIVERGED") }.count
        divergences += diverged
        if diverged > 0 { diverging.append("\(t.id) (\(diverged))") }
        let file = traces.appendingPathComponent(t.id + ".trace")
        let text = trace.joined(separator: "\n") + "\n"
        if checking {
            var old = (try? String(contentsOf: file, encoding: .utf8))?.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            if old?.last == "" { old?.removeLast() }   // the file's final newline
            if let old, old == trace {
                same += 1
                print("same \(t.id)")
            } else if old == nil {
                // A session with no golden yet isn't a change: nothing to compare it with. It is
                // recorded (--record) only once someone has looked at it.
                fresh += 1
                print("NEW \(t.id): no golden yet")
                try? text.write(to: traces.appendingPathComponent(t.id + ".new"), atomically: true, encoding: .utf8)
            } else {
                changed += 1
                print("CHANGED \(t.id)")
                for l in diff(old ?? [], trace).prefix(40) { print("   " + l) }
                try? text.write(to: traces.appendingPathComponent(t.id + ".new"), atomically: true, encoding: .utf8)
            }
        } else {
            try? text.write(to: file, atomically: true, encoding: .utf8)
            recorded += 1
            print("recorded \(t.id): \(t.turns.count) turns, \(trace.count) lines")
        }
    }
    if checking {
        print("\(same) same, \(changed) changed, \(fresh) new with no golden, of \(files.count) transcripts (\(divergences) divergences in the replays themselves\(diverging.isEmpty ? "" : ": " + diverging.joined(separator: ", ")))")
        exit(changed == 0 ? 0 : 1)
    } else {
        print("\(recorded) traces in \(traces.path) (\(divergences) divergences: turns where the replay and the real session disagree)")
        exit(0)
    }
}
RunLoop.main.run()

import AppKit
import WebKit

// The app itself is AppController; this file is the entry point.

/// Plays a canned reply as if Claude were streaming it, for testing the UI
/// without a model: `--fake-reply <file>`.
/// Several replies separated by a line of `===` are played one per turn.
final class FakeBackend: ChatBackend {
    private var replies: [String]
    init(reply: String) {
        replies = reply.components(separatedBy: "\n===\n").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }
    func reset() {}
    func send(_ content: [[String: Any]], onText: @escaping (String) -> Void) async throws -> String {
        let said = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        trace("Sent \(content.filter { $0["type"] as? String == "image" }.count) screenshot(s) and: \(said.last ?? "")", content: true)
        let reply = replies.count > 1 ? replies.removeFirst() : (replies.first ?? "")
        var sent = ""
        for ch in reply {
            sent.append(ch)
            if sent.count % 6 == 0 {
                onText(sent)
                try await Task.sleep(nanoseconds: 15_000_000)
            }
        }
        onText(sent)
        return reply
    }
}

// MARK: - Entry

// Claude's connection (in NaviCore) reaches the Keychain and Claude Code through these,
// for every mode below (the app, galleries).
// A pipe to claude that closed mid-write is an error to handle, not a reason to die.
signal(SIGPIPE, SIG_IGN)
ClaudeAccess.useMac()
// The first launch under Navi's own identifier brings the prototype's settings and sign-in across.
CarryOver.run()

#if DEBUG
if let i = CommandLine.arguments.firstIndex(of: "--cli-timing"), CommandLine.arguments.count > i + 1 {
    // Debug: time the warm `claude -p` path without the hotkey.
    // `--cli-timing <screenshot.jpg> [runs]`; a reset between runs checks
    // that the replacement process is warm by the next ask.
    let path = CommandLine.arguments[i + 1]
    let runs = CommandLine.arguments.count > i + 2 ? Int(CommandLine.arguments[i + 2]) ?? 5 : 5
    let cli = CLIBackend()
    Task { @MainActor in
        guard let jpeg = FileManager.default.contents(atPath: path) else { print("can't read \(path)"); exit(1) }
        let content = [Prompt.text("Screen 1 (cursor is here)"), Prompt.image(jpeg),
                       Prompt.text("Where is the Apple menu? Point at it.")]
        cli.prewarm()
        for run in 1...runs {
            try? await Task.sleep(nanoseconds: 3_000_000_000)   // the user pressing and typing
            print("run \(run)")
            do { print(try await cli.send(content) { _ in }.prefix(80)) } catch { print("error: \(error)") }
            cli.reset()
        }
        cli.shutdown()
        exit(0)
    }
    RunLoop.main.run()
}
if let i = CommandLine.arguments.firstIndex(of: "--context-bench"), CommandLine.arguments.count > i + 1 {
    // Debug: `--context-bench <screenshot.jpg> [compact keep legacy]`, see ContextBench.
    let modes = CommandLine.arguments.dropFirst(i + 2).compactMap(Conversation.Mode.init(rawValue:))
    Task { @MainActor in
        await ContextBench.run(jpegPath: CommandLine.arguments[i + 1], modes: modes.isEmpty ? [.legacy, .keep, .compact] : modes)
        exit(0)
    }
    RunLoop.main.run()
}
if let i = CommandLine.arguments.firstIndex(of: "--marks-render"), CommandLine.arguments.count > i + 3 {
    // Debug: `--marks-render <screenshot.jpg> <reply.txt> <out.png>`, see MarksRender.
    exit(MarksRender.run(jpegPath: CommandLine.arguments[i + 1], replyPath: CommandLine.arguments[i + 2], outPath: CommandLine.arguments[i + 3]) ? 0 : 1)
}
if let i = CommandLine.arguments.firstIndex(of: "--colour-check"), CommandLine.arguments.count > i + 2 {
    // Debug: `--colour-check <screenshot.jpg> "<question>" [--lesson]`, see ColourCheck.
    Task { @MainActor in
        await ColourCheck.run(jpegPath: CommandLine.arguments[i + 1], question: CommandLine.arguments[i + 2],
                              lesson: CommandLine.arguments.contains("--lesson"))
        exit(0)
    }
    RunLoop.main.run()
}
if let i = CommandLine.arguments.firstIndex(of: "--antigravity-try"), CommandLine.arguments.count > i + 2 {
    // Debug: `--antigravity-try <picture|-> "<question>" [<picture|-> "<question>" …]`. Each pair is one
    // turn of one conversation through the real Antigravity backend (it uses the Google AI plan);
    // "-" sends no picture. Prints each reply, its tokens and timing, then what is left in agy's folder.
    Task { @MainActor in
        let backend = AntigravityBackend()
        var rest = Array(CommandLine.arguments[(i + 1)...])
        // `--model <slug>` first, for this run only.
        let saved = Settings.shared.antigravityModel
        if rest.first == "--model", rest.count >= 2 { Settings.shared.antigravityModel = rest[1]; rest.removeFirst(2) }
        defer { Settings.shared.antigravityModel = saved }
        while rest.count >= 2 {
            let (path, question) = (rest[0], rest[1])
            rest.removeFirst(2)
            var content: [[String: Any]] = []
            if path != "-" {
                guard let data = FileManager.default.contents(atPath: path) else { print("No picture at \(path)"); exit(1) }
                let kind = path.lowercased().hasSuffix(".png") ? "image/png" : "image/jpeg"
                // The label a real turn carries: which screen, and its size in pixels.
                let size = NSBitmapImageRep(data: data).map { "\($0.pixelsWide)×\($0.pixelsHigh) px" } ?? "size unknown"
                content.append(Prompt.text(Prompt.label(index: 1, hasCursor: true, of: 1) + ": " + size))
                content.append(["type": "image", "source": ["type": "base64", "media_type": kind, "data": data.base64EncodedString()]])
            }
            content.append(Prompt.text(question))
            let t0 = Date()
            do {
                let reply = try await backend.send(content) { _ in }
                print("Q: \(question)\nA: \(reply.trimmingCharacters(in: .whitespacesAndNewlines))")
                print(String(format: "   %.1f s; ", Date().timeIntervalSince(t0)) + (backend.lastStats?.summary ?? "no stats"))
            } catch {
                print("Q: \(question)\nFAILED: \(error.localizedDescription) [\(error)]")
            }
        }
        let left = ((try? FileManager.default.contentsOfDirectory(atPath: AntigravityBackend.folder.path)) ?? []).filter { $0.hasPrefix("screen-") }
        print("Screenshots left in agy's folder: \(left.count)")
        Settings.shared.antigravityModel = saved
        let started = Settings.shared.antigravityConversations.count
        backend.shutdown()
        // The processes take a moment to go; then agy is asked to delete what they left in its history.
        try? await Task.sleep(nanoseconds: 6_000_000_000)
        AntigravityBackend.sweep()
        try? await Task.sleep(nanoseconds: 300_000_000)
        print("Conversations Navi started: \(started); still in agy's history after clearing: \(Settings.shared.antigravityConversations.count)")
        exit(0)
    }
    RunLoop.main.run()
}
if CommandLine.arguments.contains("--moved-on-check") {
    // Debug: takes the screenshot a question would send, waits 2 s (or not, with --now), and says
    // whether the screen has moved on since, and how long that look took. Nothing is drawn or sent.
    Task { @MainActor in
        guard let shots = try? await Capture.takeAll() else { print("No screenshot"); exit(1) }
        let watch = Tutor.Watch(screens: MacScreens(), ui: MacUIReader())
        watch.reference(shots)
        let at = CommandLine.arguments.contains("--now") ? 0 : 2_000_000_000
        try? await Task.sleep(nanoseconds: UInt64(at))
        for _ in 0..<3 {
            let t0 = Date()
            let change = await watch.changed(why: "moved-on-check")
            print(String(format: "Moved on: %@ in %.0f ms", "\(change)", Date().timeIntervalSince(t0) * 1000))
        }
        exit(0)
    }
    RunLoop.main.run()
}
#if DEBUG
if let i = CommandLine.arguments.firstIndex(of: "--scroll-probe"), CommandLine.arguments.count > i + 3 {
    // Debug: `--scroll-probe <before.jpg> <after.jpg|+lines> <x,y,w,h>` reads how the part of the
    // screen in the rect (points, top-left origin as in a screenshot) changed between two
    // screenshots (`Watch.shift`). `+3` in place of the second file scrolls the first one's
    // part by 3 text lines of 17 pt, to see what a scroll of that content measures.
    let a = CommandLine.arguments
    func image(_ path: String) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }
    let n = a[i + 3].split(separator: ",").compactMap { Double($0) }
    guard let first = image(a[i + 1]), n.count == 4 else { print("Usage: --scroll-probe before.jpg after.jpg|+lines x,y,w,h"); exit(1) }
    let frame = CGRect(x: 0, y: 0, width: 1440, height: 1440.0 * Double(first.height) / Double(first.width))
    let rect = CGRect(x: n[0], y: frame.height - n[1] - n[3], width: n[2], height: n[3])
    // A scroll is made at the screenshot's full size, then looked at small, as a real one would be.
    var second: CGImage?
    if a[i + 2].hasPrefix("+") || a[i + 2].hasPrefix("-"), let lines = Double(a[i + 2]) {
        let px = CGFloat(first.width) / 1440
        let ctx = CGContext(data: nil, width: first.width, height: first.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let whole = CGRect(x: 0, y: 0, width: first.width, height: first.height)
        ctx.draw(first, in: whole)
        let part = CGRect(x: rect.minX * px, y: rect.minY * px, width: rect.width * px, height: rect.height * px)
        ctx.clip(to: part)
        ctx.draw(first, in: whole.offsetBy(dx: 0, dy: CGFloat(lines) * 17 * px))
        second = ctx.makeImage()
    } else {
        second = image(a[i + 2])
    }
    guard let second else { print("Can't read \(a[i + 2])"); exit(1) }
    for edge in [400, 800, 1440] {
        guard let before = Capture.look(of: first, longEdge: edge, frame: frame),
              let after = Capture.look(of: second, longEdge: edge, frame: frame) else { continue }
        let t0 = Date()
        let r = Tutor.Watch.shift(from: before, to: after, in: rect)
        print(String(format: "edge %4d: %@  still %.2f  moved %.2f  rows %d  (%.1f ms)", edge, "\(r.shift)", r.still, r.moved, r.rows,
                     Date().timeIntervalSince(t0) * 1000))
    }
    exit(0)
}
#endif
if let i = CommandLine.arguments.firstIndex(of: "--menu-check"), CommandLine.arguments.count > i + 3 {
    // Debug: `--menu-check <bundle id> "<question>" "<reply>"` reads that app's real menus twice
    // (the warm read, then the quick one), and prints the turn's note and the checked reply.
    // Nothing is drawn and nothing is sent.
    let a = CommandLine.arguments
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: a[i + 1]).first else { print("Not running: \(a[i + 1])"); exit(1) }
    for _ in 0..<2 { _ = AX.menus(pid: app.processIdentifier) }
    let t0 = Date()
    let items = AX.menus(pid: app.processIdentifier) ?? []
    print(String(format: "Quick read: %d items in %.0f ms", items.count, Date().timeIntervalSince(t0) * 1000))
    let index = MenuKeys.Index(app: app.localizedName ?? "the app", items: items,
                               hosts: Tutor.isTerminal(bundleID: app.bundleIdentifier) || AX.isBrowser(app))
    print(MenuKeys.note(index, about: a[i + 2]) ?? "(no note: too few shortcuts)")
    let checked = MenuKeys.fix(a[i + 3], with: index)
    print("\nReply: \(a[i + 3])\nShown: \(checked.text)")
    checked.fixes.forEach { print("Fix: \($0)") }
    if let item = MenuKeys.path(namedIn: checked.text, in: index) {
        print("\nWalk: \(item.pathText)")
        for d in item.path.indices {
            print("  \(item.path[d]): \(AX.menuItem(item.path, depth: d, pid: app.processIdentifier).map { "\($0.frame)\($0.barHidden ? " (bar hidden)" : "")" } ?? "not showing")")
        }
    }
    exit(0)
}
if CommandLine.arguments.contains("--demo-sketch") {
    // Debug: the app runs as usual (a --demo- flag may run beside the installed Navi) and
    // shows the note card with a sample sketch in two pieces, as a reply would draw it,
    // for 14 s, then quits. Nothing is sent. The card sits beside the front app's window.
    let card = NoteCard()
    card.windowFrame = {
        guard let pid = NSWorkspace.shared.frontmostApplication?.processIdentifier,
              let w = AppController.onScreenWindows().first(where: { $0.pid == pid && $0.layer == 0 }) else { return nil }
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        return NSRect(x: w.bounds.minX, y: top - w.bounds.maxY, width: w.bounds.width, height: w.bounds.height)
    }
    let pieces = SketchSamples.model.components(separatedBy: "\nsay(")
    let first = pieces[0] + "\nsay(" + pieces[1], more = "say(" + pieces[2...].joined(separator: "\nsay(")
    let screen = Capture.displayID(Capture.screenUnderMouse())
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { card.show(title: "How a model answers", program: first, append: false, reading: 4.5, on: screen) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 6.5) { card.show(title: nil, program: more, append: true, reading: 6, on: screen) }
    DispatchQueue.main.asyncAfter(deadline: .now() + 17.5) { exit(0) }
}
/// Composed sample programs in the sketch language, for the demo, the renders and (the best of
/// them) the prompt's examples.
enum SketchSamples {
    static let model = """
    heading("How a model answers", "one small task, enormous practice")
    grid("dots")
    say("Every word you type becomes a token, read in a row.")
    const words = row(14, 76, ["The", "sky", "is"], {arrows: true})
    const next = box(words.right[0] + 36, 76, "?", {accent: true})
    arrow(words.right, next.left)
    say("It has learned, from a great deal of text, which word tends to come next.")
    const learned = box(110, 150, "learned weights", {fill: true})
    arrow(next.bottom, learned.top)
    const blue = box(146, 224, "blue", {accent: true})
    arrow(learned.bottom, blue.top)
    legend(14, 292, [["accent", "the answer"], ["ink", "your words"]])
    """
    static let jet = """
    heading("How the F-35B hovers", "push air down, lift up")
    say("A fan behind the cockpit blows air straight down.")
    const jet = path("M30 150 L120 120 L200 112 L300 118 L340 130 L300 150 L200 158 L120 160 Z")
    const fan = box(90, 74, "lift fan", {accent: true})
    arrow(fan.bottom, [150, 118])
    arrow([150, 164], [150, 206], {accent: true})
    say("At the back, the engine nozzle swivels to point down too.")
    const nozzle = box(196, 74, "swivel nozzle")
    arrow(nozzle.bottom, [300, 116])
    arrow([306, 154], [306, 206], {accent: true})
    say("Together they balance the plane on two columns of air.")
    label([120, 212], "air down", {accent: true})
    label([276, 212], "air down", {accent: true})
    sticky(14, 244, "Push air down, and the plane goes up.")
    """
    static let before = """
    heading("Before you start", "styling by population")
    say("Make sure the layer has a number column to size by.")
    const layer = box(14, 70, "UK cities layer")
    const col = box(200, 70, "pop column", {accent: true})
    arrow(layer.right, col.left)
    callout(col, "a number, not text")
    say("Then Symbology does the rest in three steps.")
    column(14, 136, ["Graduated", "Value: pop", "Method: Size"], {arrows: true})
    pill([200, 146], "Classify")
    note(200, 184, "Classify builds the five size steps from the values.", {width: 146})
    """
    static let all = [model, jet, before]
}
if CommandLine.arguments.contains("--print-prompt") {
    // Debug: prints the system prompt Navi sends through the Claude CLI (no file reading), so a
    // bench can ask Claude for sketches exactly as the app does.
    print(Prompt.system(for: .current, tools: Prompt.tools(cli: true, readFiles: false)))
    exit(0)
}
if let i = CommandLine.arguments.firstIndex(of: "--sketch-lookup"), CommandLine.arguments.count > i + 1 {
    // Debug: `--sketch-lookup "heat pump" [molecule]`: what a sketch's photo (or molecule) would
    // find, fetched as the app does, printed as its credit and size; nothing is saved.
    let words = CommandLine.arguments[i + 1], molecule = CommandLine.arguments.dropFirst(i + 2).first == "molecule"
    let session = URLSession(configuration: .ephemeral)
    let fetch: SketchLookup.Fetch = { url in
        var req = URLRequest(url: url, timeoutInterval: 10)
        req.setValue("Navi/dev (https://github.com/remodivito/navi; sketch pictures)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await session.data(for: req)
        print("  GET \(url.host ?? "") \((response as? HTTPURLResponse)?.statusCode ?? 0) \(data.count) bytes")
        return (data, response.mimeType)
    }
    Task {
        if molecule {
            for threeD in [false, true] {
                let m = await SketchLookup.molecule(words, threeD: threeD, fetch: fetch)
                print(threeD ? "3d:" : "2d:", m.map { String($0.prefix(160)) + "… (\($0.components(separatedBy: "],[").count) entries)" } ?? "nothing")
            }
        } else if let p = await SketchLookup.photo(words, fetch: fetch) {
            print("photo: \(p.dataURL.prefix(30))… \(p.dataURL.count) chars; \(p.credit)")
        } else { print("photo: nothing") }
        exit(0)
    }
    RunLoop.main.run()
}
if CommandLine.arguments.contains("--sketch-check") {
    // Debug: runs the sketch engine's own checks (layout, pacing, the sandbox) in a hidden web
    // view, prints each as PASS or FAIL, and quits with 1 if any failed. Nothing is drawn on screen.
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 400, height: 400))
    web.loadHTMLString(NoteCard.page(), baseURL: nil)
    func poll(_ tries: Int) {
        web.evaluateJavaScript("typeof navi !== 'undefined' && typeof Sketch !== 'undefined'") { ready, _ in
            guard (ready as? Bool) == true else { if tries > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { poll(tries - 1) } } else { print("FAIL sketch engine: the page never became ready"); exit(1) }; return }
            web.callAsyncJavaScript("return await navi.selfTest();", arguments: [:], in: nil, in: .page) { result in
                guard case .success(let value) = result, let list = value as? [[String: Any]] else { print("FAIL sketch engine: self-tests didn't run (\(result))"); exit(1) }
                var failed = 0
                for t in list {
                    let ok = t["ok"] as? Bool ?? false
                    if !ok { failed += 1 }
                    print("\(ok ? "PASS" : "FAIL") sketch engine: \(t["name"] ?? "?")\(ok ? "" : "  — \(t["detail"] ?? "")")")
                }
                print("\(list.count - failed) PASS, \(failed) FAIL (sketch engine)")
                corpus(failed)
            }
        }
    }
    // Then a corpus, if one is given (`--corpus <folder>`): real programs Claude wrote, each laid
    // out and compared with its golden (its parts and what the layout had to do). `--record`
    // writes the goldens again, once a change to the layout has been looked at and accepted.
    func corpus(_ failedBefore: Int) {
        let args = CommandLine.arguments
        guard let at = args.firstIndex(of: "--corpus"), at + 1 < args.count else { exit(failedBefore == 0 ? 0 : 1) }
        let dir = URL(fileURLWithPath: args[at + 1])
        let record = CommandLine.arguments.contains("--record")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix(".js") }.sorted()
        var same = 0, changed = 0
        func next(_ i: Int) {
            guard i < names.count else {
                print("\(same) same, \(changed) \(record ? "recorded" : "changed") of \(names.count) (sketch corpus)")
                exit(failedBefore == 0 && (record || changed == 0) ? 0 : 1)
            }
            let js = dir.appendingPathComponent(names[i]), golden = js.deletingPathExtension().appendingPathExtension("json")
            guard let program = try? String(contentsOf: js, encoding: .utf8) else { next(i + 1); return }
            web.callAsyncJavaScript("return await Sketch.layoutOf(program);", arguments: ["program": program], in: nil, in: .page) { result in
                guard case .success(let value) = result, let now = value as? String else { print("FAIL sketch corpus: \(names[i]) didn't lay out (\(result))"); changed += 1; next(i + 1); return }
                let was = try? String(contentsOf: golden, encoding: .utf8)
                if was == now { same += 1 }
                else if record { try? now.write(to: golden, atomically: true, encoding: .utf8); changed += 1; print("RECORDED sketch corpus: \(names[i])") }
                else {
                    changed += 1
                    print("CHANGED sketch corpus: \(names[i])")
                    let a = (was ?? "").split(separator: "\n").map(String.init), b = now.split(separator: "\n").map(String.init)
                    for l in a where !b.contains(l) { print("   - \(l)") }
                    for l in b where !a.contains(l) { print("   + \(l)") }
                }
                next(i + 1)
            }
        }
        next(0)
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { poll(25) }
    RunLoop.main.run()
}
if let i = CommandLine.arguments.firstIndex(of: "--sketch-render"), CommandLine.arguments.count > i + 1 {
    // Debug: draws the demo sketch in an offscreen web view, quickly, and writes it as a PNG
    // to the path given, so the drawing can be looked at without the note on screen (Navi's
    // panels stay out of screen captures when "show in recordings" is off).
    // `--sketch-render out.png [n | program.js]`: the n-th sample (0 the model, 1 the jet, 2 before you
    // start), or a program read from a file (one Claude wrote, taken from a transcript).
    let out = CommandLine.arguments[i + 1]
    let which = CommandLine.arguments.count > i + 2 ? Int(CommandLine.arguments[i + 2]) ?? 0 : 0
    let fromFile = CommandLine.arguments.count > i + 2 ? (try? String(contentsOfFile: CommandLine.arguments[i + 2], encoding: .utf8)) : nil
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 360, height: 420))
    let host = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    host.contentView = web
    host.orderBack(nil)
    host.alphaValue = 0
    web.loadHTMLString(NoteCard.page(), baseURL: nil)
    let program = fromFile ?? SketchSamples.all[min(max(0, which), SketchSamples.all.count - 1)]
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        web.evaluateJavaScript("navi.reset('How a model answers'); navi.piece(\(NoteCard.json(program)), 0.3); navi.finishNow(); undefined") { _, e in if let e { print("render: \(e)") } }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.5) {
        // What the sheet holds, for a look at why something didn't draw.
        web.evaluateJavaScript("[...document.querySelectorAll('#s > *')].map(n => n.tagName + ' op=' + getComputedStyle(n).opacity + '/' + n.style.opacity + ' ' + (n.textContent || '').slice(0, 20)).join(' | ')") { v, _ in print("sheet: \(v ?? "?")") }
    }
    DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
        let config = WKSnapshotConfiguration()
        config.rect = NSRect(x: 0, y: 0, width: 360, height: 420)
        web.takeSnapshot(with: config) { image, error in
            guard let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) else {
                print("render failed: \(error?.localizedDescription ?? "no image")"); exit(1)
            }
            try? png.write(to: URL(fileURLWithPath: out))
            print("rendered \(out)")
            exit(0)
        }
    }
    RunLoop.main.run()
}
if let i = CommandLine.arguments.firstIndex(of: "--list-check"), CommandLine.arguments.count > i + 2 {
    // Debug: `--list-check <bundle id> "<item>" [x,y]`, with that app's drop-down open: prints
    // where the item is by accessibility and by reading the screen, and how long each took, so
    // a list walk can be checked in an app before a take. The drop-down is taken to be at x,y
    // (AppKit points, origin bottom left) or, without them, under the pointer.
    let a = CommandLine.arguments
    guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: a[i + 1]).first else { print("Not running: \(a[i + 1])"); exit(1) }
    var pointer = NSEvent.mouseLocation
    if CommandLine.arguments.count > i + 3 {
        let n = a[i + 3].split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        if n.count == 2 { pointer = CGPoint(x: n[0], y: n[1]) }
    }
    let control = CGRect(x: pointer.x - 100, y: pointer.y - 10, width: 200, height: 20)
    print("Taking the drop-down to be at \(Int(pointer.x)),\(Int(pointer.y)); accessibility \(AX.trusted ? "trusted" : "NOT trusted for this binary").")
    let t0 = Date()
    let byAX = AX.listItem(a[i + 2], near: control, pid: app.processIdentifier)
    print(String(format: "Accessibility: %@ in %.0f ms", byAX.map { "\($0)" } ?? "not found", Date().timeIntervalSince(t0) * 1000))
    Task { @MainActor in
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? NSScreen.main else { print("No screen"); exit(1) }
        let t1 = Date()
        let read = await Capture.find(a[i + 2], on: screen, near: control)
        print(String(format: "Screen text: %@ in %.0f ms", read.map { "\($0)" } ?? "not found", Date().timeIntervalSince(t1) * 1000))
        // What the screen reads as, around the item: every line with its words in it.
        let f = screen.frame
        let lines = await Capture.read(screen) ?? []
        let wanted = a[i + 2].lowercased()
        print("\(lines.count) lines read on the screen; those with \"\(a[i + 2])\" in them:")
        for l in lines where l.text.lowercased().contains(wanted) {
            let r = CGRect(x: f.minX + l.box.minX * f.width, y: f.minY + l.box.minY * f.height, width: l.box.width * f.width, height: l.box.height * f.height)
            print("  \(Int(r.minX)),\(Int(r.minY)) \(Int(r.width))x\(Int(r.height))  \(l.text.prefix(80))")
        }
        exit(0)
    }
    RunLoop.main.run()
}
#endif

#if DEBUG
// Films the answer pane, unseen, over a screenshot: how much it moves, resizes and covers.
if let i = CommandLine.arguments.firstIndex(of: "--caption-film"), CommandLine.arguments.count > i + 2 {
    _ = NSApplication.shared
    CaptionFilm.run(screenshot: CommandLine.arguments[i + 1], out: CommandLine.arguments[i + 2])
    exit(0)
}
#endif
#if DEBUG
// A picture of the setup guide on one step (0 Accessibility, 1 Screen Recording, 2 Claude), drawn unseen.
if let i = CommandLine.arguments.firstIndex(of: "--setup-render"), CommandLine.arguments.count > i + 2 {
    _ = NSApplication.shared
    let step = SetupGuide.Step(rawValue: Int(CommandLine.arguments[i + 1]) ?? 2) ?? .claude
    let png = SetupGuide().picture(of: step)?.representation(using: .png, properties: [:])
    try? png?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 2]))
    print(png == nil ? "No picture." : "Wrote \(CommandLine.arguments[i + 2])")
    exit(png == nil ? 1 : 0)
}
#endif
if CommandLine.arguments.contains("--selftest") {
    SelfTest.run()
    exit(0)
}

// Opened from the disk image, or from the copy macOS translocates a download to:
// before anything else, Navi moves itself into Applications and reopens from there
// (permissions and open at login are tied to where it lives). Nothing else starts.
if Relocation.needed {
    let mover = NSApplication.shared
    let relocation = RelocationDelegate()
    mover.delegate = relocation
    mover.setActivationPolicy(.accessory)
    MainMenu.install()
    mover.run()
    exit(0)
}

let app = NSApplication.shared
let controller = AppController()
#if DEBUG
// Test harness: `--fake-reply <file>` swaps Claude for a canned reply, and
// `--demo-ask "<question>"` asks once, two seconds after launch, without the hotkey.
if let i = CommandLine.arguments.firstIndex(of: "--fake-reply"), CommandLine.arguments.count > i + 1,
   let text = try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8) {
    controller.fake = FakeBackend(reply: text)
}
#endif
#if DEBUG || NAVI_LEARNER
// `--demo-learner [seconds]`: Navi clicks what it rings, as a learner would (test builds only).
if let i = CommandLine.arguments.firstIndex(of: "--demo-learner") {
    let a = CommandLine.arguments
    let delay = a.count > i + 1 ? Double(a[i + 1]) ?? 2.5 : 2.5
    // --demo-type "<esc>7k|i" (typing steps, in order) and --demo-answers "20|60" (the answer line).
    func list(_ flag: String) -> [String] {
        guard let j = a.firstIndex(of: flag), a.count > j + 1 else { return [] }
        return a[j + 1].split(separator: "|").map(String.init)
    }
    controller.startLearner(after: delay, typing: list("--demo-type"), answers: list("--demo-answers"), stopAt: list("--demo-stop-at"))
}
if let i = CommandLine.arguments.firstIndex(of: "--demo-ask"), CommandLine.arguments.count > i + 1 {
    let q = CommandLine.arguments[i + 1]
    DispatchQueue.main.asyncAfter(deadline: .now() + 2) { controller.ask(q) }
}
#endif
#if DEBUG
// `--install-claude-into <folder>`: Connect Claude's install step, into a throwaway
// home folder, to check it works without a terminal. Prints the outcome and quits.
if let i = CommandLine.arguments.firstIndex(of: "--install-claude-into"), CommandLine.arguments.count > i + 1 {
    ConnectClaude.install(home: CommandLine.arguments[i + 1]) { problem in
        print(problem.map { "FAILED: \($0)" } ?? "INSTALLED")
        exit(problem == nil ? 0 : 1)
    }
    RunLoop.main.run()
}
// `--render-askbar <png>`: the ask bar with a conversation chip and the paperclip, drawn
// off screen to a picture (nothing appears), to check its layout.
if let i = CommandLine.arguments.firstIndex(of: "--render-askbar"), CommandLine.arguments.count > i + 1 {
    let bar = PromptPanel()
    bar.showTopic("GIS coursework · 2 files")
    bar.field.placeholderString = "Ask about anything on screen"
    if CommandLine.arguments.contains("--dragging") { bar.setDropHint(true) }
    if let v = bar.contentView, let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: CommandLine.arguments[i + 1]))
    }
    exit(0)
}
// `--history-sample`: the History window on made-up conversations and a kept lesson,
// to look at its design without touching the real ones.
if CommandLine.arguments.contains("--history-sample") {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1) { HistorySample.show() }
}
// `--gallery <out-dir>`: the polish reel (see Gallery.swift).
if let i = CommandLine.arguments.firstIndex(of: "--gallery"), CommandLine.arguments.count > i + 1 {
    let dir = CommandLine.arguments[i + 1]
    Task { @MainActor in
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        await Gallery(app: controller, out: dir).run()
    }
}
#if DEBUG
// `--practice-check <out-dir>`: each practice move from real Claude (see Gallery.swift).
if let i = CommandLine.arguments.firstIndex(of: "--practice-check"), CommandLine.arguments.count > i + 1 {
    Task { @MainActor in
        await PracticeCheck.run(out: CommandLine.arguments[i + 1])
        exit(0)
    }
    RunLoop.main.run()
}
#endif
// `--stress <out-dir>`: the GUI stress test (see StressTest.swift).
if let i = CommandLine.arguments.firstIndex(of: "--stress"), CommandLine.arguments.count > i + 1 {
    let dir = CommandLine.arguments[i + 1]
    Task { @MainActor in
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        await StressTest(app: controller, out: dir).run()
    }
}
// `--demo-script <file>`: lines of "<seconds after launch> <question>", or "<seconds> ESC".
if let i = CommandLine.arguments.firstIndex(of: "--demo-script"), CommandLine.arguments.count > i + 1,
   let script = try? String(contentsOfFile: CommandLine.arguments[i + 1], encoding: .utf8) {
    for line in script.split(separator: "\n") {
        let parts = line.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, let t = Double(parts[0]) else { continue }
        DispatchQueue.main.asyncAfter(deadline: .now() + t) {
            switch parts[1] {
            case "ESC": controller.escape()
            case "SCROLL": controller.demoScroll()
            case "HISTORY": HistoryWindow.show()
            case "SETUP": controller.showSetup()
            case "PROMPT", "RECORDER": controller.demoShow(parts[1])
            default: controller.ask(parts[1])
            }
        }
    }
}
#endif
app.delegate = controller
app.setActivationPolicy(.accessory)
// The standard editing keys (⌘V in the type bar and the key field), ⌘, and ⌘Q.
MainMenu.install()
// A shortcut another app owns is said on screen, with the way to change it.
ShortcutNotice.watch()
app.run()

import AppKit

#if DEBUG
/// `Navi --colour-check <screenshot.jpg> "<question>" [--lesson]`: asks the real `claude -p`
/// backend about a screenshot, plays the reply on the fake shell and prints its colours:
/// the names declared, each mark's ink, the caption words coloured and the formula letters.
/// No screen is taken over. `--lesson` sends the question as a lesson's first step.
enum ColourCheck {
    @MainActor
    static func run(jpegPath: String, question: String, lesson: Bool) async {
        guard let jpeg = FileManager.default.contents(atPath: jpegPath),
              let img = NSImage(data: jpeg)?.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            print("can't read \(jpegPath)"); return
        }
        let cli = CLIBackend()
        let conv = Conversation()
        let fake = FakeShell(screens: 1)
        let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                             screens: fake.screens)
        e.wait = { _ in }
        if lesson { e.lesson = Walkthrough(goal: question) }
        e.send = { content, kind, onText in try await conv.send(content, kind: kind, via: cli, onText: onText) }
        var content = [Prompt.text("Screen 1 (the cursor is here): \(img.width)×\(img.height) px"), Prompt.image(jpeg)]
        if Tutor.wantsToTry(question) { content.append(Prompt.text(Tutor.tryFirstNote)) }   // as the app sends it
        content.append(Prompt.text(question))
        let shots: [any Shell.Screenshot] = [Shot(pixelSize: CGSize(width: img.width, height: img.height))]
        do {
            let played = try await e.playTurn(content, shots: shots, anchor: .zero, gen: 0, explain: false,
                                              kind: lesson ? .lessonStep : .question(question))
            let reply = played?.reply ?? ""
            print("REPLY:\n\(reply)\n")
            print("NAMES: \(TagParser.names(reply)?.joined(separator: " | ") ?? "(none)") → colours \(e.quantities.on ? "on" : "off")")
            for a in TagParser.parse(reply).annotations {
                print("MARK \(a.label ?? "(no label)"): \(e.quantities.colour(for: a)?.hex ?? "ink")")
            }
            let letters = e.quantities.letters(lightPage: false).map { "\($0.key)=\($0.value.hex ?? "?")" }.sorted()
            print("LETTERS: \(letters.isEmpty ? "(none)" : letters.joined(separator: " "))")
            for w in fake.overlay.written {
                let ns = w.text as NSString
                var out = "", last = 0
                for c in w.colours {
                    out += ns.substring(with: NSRange(location: last, length: c.location - last))
                    out += "⟦\(ns.substring(with: NSRange(location: c.location, length: c.length))) \(c.colour.hex ?? "")⟧"
                    last = c.location + c.length
                }
                print("WRITE: \(out + ns.substring(from: last))")
            }
            for (line, colours) in zip(fake.caption.lines, fake.caption.colours) {
                let words = line.split(separator: " ")
                let marked = words.indices.map { i in colours[i].map { "⟦\(words[i]) \($0.hex ?? "")⟧" } ?? String(words[i]) }
                print("CAPTION: \(marked.joined(separator: " "))")
            }
        } catch {
            print("error: \(error)")
        }
        cli.shutdown()
    }

    /// The screenshot, at its own size, on the fake shell's one screen.
    struct Shot: Shell.Screenshot {
        let pixelSize: CGSize
        var screenID: ScreenID { 1 }
        var index: Int { 1 }
        var hasCursor: Bool { true }
        var scale: CGFloat { 1 }
        func global(_ pixel: CGPoint) -> CGPoint { pixel }
        func pixel(_ global: CGPoint) -> CGPoint { global }
        func lightness(near pixel: CGPoint) -> Double { 0.9 }
        func jpeg() -> Data? { nil }
    }
}
#endif

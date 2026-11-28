import AppKit
import Foundation

/// `swift run Navi --selftest` checks the pure logic without XCTest.
enum SelfTest {
    static func run() {
        var failures = 0
        func check(_ name: String, _ ok: Bool) {
            print((ok ? "PASS " : "FAIL ") + name)
            if !ok { failures += 1 }
        }

        // NaviCore's logic first (tags, lessons, the owl, the tutor's rules…), then the Mac's.
        Bookmarks.useScratch()   // no check touches the user's kept lessons
        Skills.useScratch()      // or their skills
        CoreSelfTest.run(check)

        // CLI result lines
        let ok: [String: Any] = ["type": "result", "is_error": false, "result": "[POINT:1,2:x] Hi."]
        if case .success(let s)? = CLIBackend.result(from: ok) { check("cli result parsed", s == "[POINT:1,2:x] Hi.") }
        else { check("cli result parsed", false) }
        let authFail: [String: Any] = ["type": "result", "is_error": true, "result": "Failed to authenticate"]
        if case .failure? = CLIBackend.result(from: authFail) { check("cli error surfaced", true) } else { check("cli error surfaced", false) }
        check("non-result lines ignored", CLIBackend.result(from: ["type": "system"]) == nil)

        // A look at a screenshot keeps its rows top down, so the watch's patch lands where the step is.
        let split = CGImage.gray(32, 32) { _, y in y < 16 ? 200 : 40 }
        let look = Capture.look(of: split, longEdge: 16, frame: CGRect(x: 0, y: 0, width: 320, height: 320))
        check("a look reads top down and scales to the long edge",
              look?.width == 16 && look?.height == 16 && look.map { $0.grey[0] > 150 && $0.grey[255] < 90 } == true)
        let top = Tutor.Watch.thumb(look!, in: CGRect(x: 0, y: 160, width: 320, height: 160))!
        check("a patch's rows map from global points (origin bottom-left)", top.allSatisfy { $0 > 150 })

        let img = Prompt.image(Data([0xFF, 0xD8]))
        var history: [[String: Any]] = []
        for i in 0..<6 {
            history.append(["role": "user", "content": [Prompt.text("Screen 1"), img, Prompt.text("q\(i)")]])
            history.append(["role": "assistant", "content": [Prompt.text("a\(i)")]])
        }
        let pruned = APIBackend.pruned(history)
        let prunedImages = pruned.flatMap { ($0["content"] as? [[String: Any]]) ?? [] }.filter { $0["type"] as? String == "image" }
        check("API history keeps the last exchanges", pruned.count == APIBackend.keepExchanges * 2 && pruned.first?["role"] as? String == "user")
        check("API history drops old screenshots", prunedImages.isEmpty)
        check("API history keeps old text", ((pruned.last?["content"] as? [[String: Any]])?.first?["text"] as? String) == "a5")

        // Tap to type: one key alone, or a double tap
        do {
            let t0 = Date()
            func tap(_ k: TapTrigger, _ code: UInt16, _ flag: NSEvent.ModifierFlags, at s: TimeInterval, hold: TimeInterval = 0.1) {
                k.flags(keyCode: code, mods: flag, at: t0.addingTimeInterval(s))
                k.flags(keyCode: code, mods: [], at: t0.addingTimeInterval(s + hold))
            }
            let k = TapTrigger()
            var n = 0
            k.onTrigger = { n += 1 }
            k.mode = .rightOption
            tap(k, 61, .option, at: 0)
            check("a tap of right ⌥ opens typing", n == 1)
            tap(k, 58, .option, at: 1)
            check("left ⌥ doesn't", n == 1)
            tap(k, 61, .option, at: 2, hold: 0.6)
            check("holding right ⌥ doesn't", n == 1)
            k.flags(keyCode: 61, mods: .option, at: t0.addingTimeInterval(3)); k.otherKey(); k.flags(keyCode: 61, mods: [], at: t0.addingTimeInterval(3.1))
            check("⌥ with a key (a shortcut or an accent) doesn't", n == 1)
            k.flags(keyCode: 61, mods: [.option, .command], at: t0.addingTimeInterval(4)); k.flags(keyCode: 61, mods: [], at: t0.addingTimeInterval(4.1))
            check("⌥ with ⌘ held doesn't", n == 1)
            k.mode = .doubleCommand
            tap(k, 55, .command, at: 5)
            check("one ⌘ tap isn't a double", n == 1)
            tap(k, 54, .command, at: 5.25)
            check("two ⌘ taps within 0.4 s are", n == 2)
            tap(k, 55, .command, at: 7); tap(k, 55, .command, at: 7.8)
            check("two ⌘ taps far apart aren't", n == 2)
            k.mode = .off
            tap(k, 61, .option, at: 9)
            check("off is off", n == 2)
        }

        // Formulas transforming in place (measured in a Mac font)
        let font = NSFont.systemFont(ofSize: 20)
        check("terms split with their powers", Formula.tokens("a² + b² = c²", font: font).map(\.text) == ["a²", "+", "b²", "=", "c²"])

        // Colour binding (explanations)
        let q = Tutor.Quantities(names: ["a", "b"])
        let ca = q.colour(for: .shape(.line, [.zero, CGPoint(x: 1, y: 1)], label: "leg a", screen: 0))
        let cb = q.colour(for: .shape(.line, [.zero, CGPoint(x: 1, y: 1)], label: "b", screen: 0))
        check("each declared thing gets the next colour", ca == Tutor.Quantities.palette[0].dark && cb == Tutor.Quantities.palette[1].dark)
        check("light pages get the deeper version", q.colour(for: .point(.zero, label: "b", screen: 0), lightPage: true) == Tutor.Quantities.palette[1].light)
        check("a name keeps its colour", q.colour(for: .point(.zero, label: "Leg a", screen: 0)) == ca)
        check("single letters are bound", q.letters(lightPage: false)["a"] == ca && q.letters(lightPage: true)["b"] == Tutor.Quantities.palette[1].light)
        check("pointing answers stay ink", Tutor.Quantities().colour(for: .point(.zero, label: "a", screen: 0)) == nil
              && Tutor.Quantities(names: ["save"]).colour(for: .point(.zero, label: "save", screen: 0)) == nil)
        let f = OverlayView.bound("a² + ab = c", font: .systemFont(ofSize: 12), base: OverlayView.ink, letters: q.letters(lightPage: false).mapValues(Look.colour))
        check("formula letters take their colour, words don't",
              f.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor == ca.map(Look.colour)
              && f.attribute(.foregroundColor, at: 5, effectiveRange: nil) as? NSColor == OverlayView.ink)

        let span = OverlayView.Span(Shell.InkSpan(location: 0, length: 8, colour: Tutor.Quantities.palette[0].dark))
        let parted = OverlayView.bound("120 − 3P = 20", font: .systemFont(ofSize: 12), base: OverlayView.ink, letters: [:], spans: [span])
        let term = OverlayView.bound("3P", font: .systemFont(ofSize: 12), base: OverlayView.ink, letters: [:], spans: [span], at: 6)
        check("a named part of the working takes its colour, the rest stays ink",
              parted.attribute(.foregroundColor, at: 6, effectiveRange: nil) as? NSColor == span.colour
              && parted.attribute(.foregroundColor, at: 11, effectiveRange: nil) as? NSColor == OverlayView.ink
              && term.attribute(.foregroundColor, at: 1, effectiveRange: nil) as? NSColor == span.colour)
        check("a masked key keeps only its ends", Keychain.masked("sk-ant-api03-abcdefghijklmnop1234") == "sk-ant-…1234")

        // The Mac's look reads the shared design tokens
        MacChecks.run(check)

        print(failures == 0 ? "\nAll passed." : "\n\(failures) failed.")
        if failures > 0 { exit(1) }
    }
}

extension CGImage {
    /// A small grayscale test image.
    static func gray(_ w: Int, _ h: Int, _ v: (Int, Int) -> UInt8) -> CGImage {
        var px = [UInt8](repeating: 0, count: w * h)
        for y in 0..<h { for x in 0..<w { px[y * w + x] = v(x, y) } }
        let ctx = CGContext(data: &px, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!
        return ctx.makeImage()!
    }
}

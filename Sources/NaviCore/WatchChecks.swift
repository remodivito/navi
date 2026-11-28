import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// `Tutor.Watch`, the one answer to "has the screen moved on?", and the engine's one rule
/// for it: each of the old triggers (a scroll, a window moving, a dialog, a shortcut) still
/// leads to a look; nothing is drawn where the step's own spot has changed (bug B); and the
/// lesson's stages own the kicker and the card.
public enum WatchChecks {
    final class Sent {
        var kinds: [Conversation.Kind] = []
        var texts: [String] = []
    }

    @MainActor
    public static func run(_ check: (String, Bool) -> Void) async {
        func setUp(_ replies: [String]) -> (Tutor.Engine, FakeShell, Sent) {
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.wait = { _ in }
            e.host = fake.host
            e.lessonWatch = fake.watch
            e.topicPill = fake.pill
            e.frontApp = { fake.ui.app }
            e.actions = fake.errands
            let sent = Sent()
            e.send = { content, kind, onText in
                let i = sent.kinds.count
                sent.kinds.append(kind)
                sent.texts.append(content.compactMap { $0["text"] as? String }.joined(separator: "\n"))
                try await Task.sleep(nanoseconds: 2_000_000)
                let r = i < replies.count ? replies[i] : ""
                onText(r)
                return r
            }
            return (e, fake, sent)
        }
        let shots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
        func start(_ e: Tutor.Engine) async {
            try? await e.runTurn([], shots: shots, goal: "size the dots", anchor: .zero, gen: e.bump())
        }
        /// The wake-up decided and any look it started finished.
        func settle(_ e: Tutor.Engine) async {
            await e.wakeTask?.value
            await e.turn?.value
        }
        func said(_ fake: FakeShell) -> [String] { fake.log.filter { $0.hasPrefix("say ") } }
        let step1 = "[TARGET:200,100,30:Layers] Click Layers."           // the ring at 100,850
        let step2 = "[TARGET:400,300,30:Symbology] Now click Symbology."  // the ring at 200,750
        let layers = CGPoint(x: 100, y: 850)

        // MARK: Comparing looks

        do {
            let frame = CGRect(x: 0, y: 0, width: 1440, height: 900)
            let still = FakeShell.Screens.flat(longEdge: 400, frame: frame)
            let lit = FakeShell.Screens.flat(longEdge: 400, frame: frame, grey: 255)
            let a = Tutor.Watch.thumb(still)!, b = Tutor.Watch.thumb(lit)!
            check("watch: a look thumbs to 16×16 and a still screen differs by nothing",
                  a.count == 256 && Tutor.Watch.difference(a, a) == 0 && Tutor.Watch.difference(a, b) == 127)
            let patch = CGRect(x: 40, y: 790, width: 120, height: 120)
            let p = Tutor.Watch.thumb(still, in: patch)!, q = Tutor.Watch.thumb(lit, in: patch)!
            check("watch: a patch thumbs the same way", p.count == 256 && Tutor.Watch.difference(p, q) == 127)
            check("watch: a patch off the display can't be compared",
                  Tutor.Watch.thumb(still, in: CGRect(x: 2000, y: 2000, width: 120, height: 120)) == nil
                    && Tutor.Watch.difference([], a) == 255)
            check("watch: the thresholds start at today's most sensitive (patch 12, screen 6)",
                  Tutor.Watch.stepThreshold == 12 && Tutor.Watch.screenThreshold == 6)
        }

        // The watch alone: a reference, a step's spot, and what a fresh look finds.
        do {
            let fake = FakeShell(screens: 1)
            let w = Tutor.Watch(screens: fake.screens, ui: fake.ui)
            check("watch: with no reference it finds nothing", await w.changed(why: "test") == .nothing)
            w.reference(shots)
            check("watch: a still screen is nothing", await w.changed(why: "test") == .nothing)
            fake.screens.scene = .changed
            check("watch: the whole screen changed is screen", await w.changed(why: "test") == .screen)
            let step = Walkthrough.Step(center: layers, radius: 28, label: "Layers", hover: false, display: 1, sentence: "", armedAt: Date())
            w.follow(step)
            fake.screens.scene = .moved(at: layers)
            check("watch: only the step's patch changed is stepSpot (the whole screen barely moved)", await w.changed(why: "test") == .stepSpot)
            fake.screens.scene = .changed
            check("watch: with a step, the whole screen changing is the step's spot too", await w.changed(why: "test") == .stepSpot)
            fake.screens.scene = .same
            fake.ui.windowOverStep = Tutor.ScreenWindow(id: 5, pid: 42, layer: 0, bounds: CGRect(x: 0, y: 0, width: 300, height: 200), name: "Save")
            check("watch: a window now under the step that wasn't is window, before any grab",
                  await w.changed(why: "test") == .window && fake.screens.looks == 4 && w.windowNow?.name == "Save")
            w.follow(step)   // armed with the window there: that's the baseline
            check("watch: the same window is nothing", await w.changed(why: "test") == .nothing)
            fake.ui.windowOverStep = Tutor.ScreenWindow(id: 5, pid: 42, layer: 0, bounds: CGRect(x: 40, y: 0, width: 300, height: 200), name: "Save")
            check("watch: that window moved is window", await w.changed(why: "test") == .window)
            fake.ui.windowOverStep = nil
            check("watch: that window gone is window", await w.changed(why: "test") == .window)
            w.forget()
            check("watch: with the step forgotten, the window isn't asked", await w.changed(why: "test") == .nothing)
            let grabs = fake.screens.looks
            fake.screens.scene = .changed
            check("watch: a check asked to reuse takes the last look if it's recent", await w.changed(why: "test", reuse: true) == .nothing
                  && fake.screens.looks == grabs)
            check("watch: and grabs afresh when not asked to", await w.changed(why: "test") == .screen && fake.screens.looks == grabs + 1)
            check("watch: the patch is 120 pt round the step, or its ring if that's bigger", {
                var big = step
                big.area = CGRect(x: 0, y: 800, width: 300, height: 24)
                return Tutor.Watch.patchRect(for: step) == CGRect(x: 40, y: 790, width: 120, height: 120)
                    && Tutor.Watch.patchRect(for: big).width == 300
            }())
        }

        // MARK: Bug B: nothing is drawn where the step's spot has changed

        do {
            // The screenshot showed a list open; they closed it while Claude thought. The whole
            // screen barely differs (a small list), but the step's own patch does.
            let (e, fake, sent) = setUp([step1, step2])
            fake.screens.scene = .moved(at: layers)
            await start(e)
            check("bug B: the ring isn't drawn on the step's changed spot", !fake.log.contains { $0.hasPrefix("target 100,850") }
                  && !said(fake).contains("say Click Layers."))
            check("bug B: one fresh look instead, and its step is drawn and armed",
                  sent.kinds.count == 2 && { if case .retry? = sent.kinds.last { return true }; return false }() && fake.log.contains { $0.hasPrefix("target 200,750") }
                    && e.lesson?.armed?.label == "Symbology" && said(fake) == ["say Now click Symbology."])
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, sent) = setUp([step1])
            fake.screens.scene = .same
            await start(e)
            check("bug B: with the spot as it was, the ring is drawn as before",
                  sent.kinds.count == 1 && fake.log.contains { $0.hasPrefix("target 100,850") } && e.lesson?.armed?.label == "Layers")
            check("watch: the ring's check reuses the first words' look: one grab, no wait before the ring", fake.screens.looks == 1)
            _ = e.endLesson(clear: true)
        }

        // MARK: Each of today's triggers still leads to a look

        // A scroll that moved the step: EngineChecks ("a scroll that moved the step looks again and re-places it").
        // A window that moved: MovedOnChecks ("once it stops, one look again"). A dialog: PinnedChecks ("a window over the step looks again").
        do {
            let (e, fake, sent) = setUp([step1, step2])
            await start(e)
            fake.screens.scene = .moved(at: layers)
            e.woke(.key)
            await settle(e)
            check("key: a shortcut that changed the step's spot looks again, saying so",
                  sent.kinds.count == 2 && sent.texts.last?.contains("pressed a keyboard shortcut and the screen changed") == true
                    && e.lesson?.armed?.label == "Symbology")
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, sent) = setUp([step1, step2])
            await start(e)
            fake.screens.scenes = [.changedExcept(at: layers)]   // then the look's own screenshot matches the screen
            e.woke(.key)
            await settle(e)
            check("key: a shortcut that changed the screen elsewhere looks too (it may have done the step)",
                  sent.kinds.count == 2 && e.lesson?.armed?.label == "Symbology")
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, sent) = setUp([step1, step2])
            await start(e)
            fake.screens.scene = .same
            e.woke(.key)
            await settle(e)
            check("key: a key that changed nothing doesn't", sent.kinds.count == 1 && e.lesson?.armed?.label == "Layers")
            fake.screens.scene = .changedExcept(at: layers)
            e.woke(.scroll)
            await settle(e)
            check("scroll: the screen changing elsewhere keeps the step (a map zooming under a toolbar)",
                  sent.kinds.count == 1 && e.lesson?.armed?.label == "Layers")
            fake.screens.scene = .moved(at: layers)
            e.woke(.timer)
            await settle(e)
            check("timer: the step's spot changing on its own doesn't look (a tooltip, a hover)",
                  sent.kinds.count == 1 && e.lesson?.armed?.label == "Layers")
            fake.screens.scene = .changed
            e.woke(.timer)
            await settle(e)
            check("timer: nor the whole screen (a video beside the app)", sent.kinds.count == 1)
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, sent) = setUp([step1, step2, step1, step2])
            await start(e)
            fake.screens.scene = .moved(at: layers)
            e.woke(.scroll)
            await settle(e)
            check("budget: a look for the screen moving counts against the step's looks", sent.kinds.count == 2 && e.looksThisStep == 1)
            e.looksThisStep = Tutor.maxLooks
            fake.screens.scene = .moved(at: e.lesson!.armed!.center)
            e.woke(.scroll)
            await settle(e)
            check("budget: past the step's looks, the screen moving doesn't look", sent.kinds.count == 2)
            _ = e.endLesson(clear: true)
        }
        // Lines of code scrolled under a highlight (Neovim in Ghostty, 2026-11-20): the patch
        // measured 5.9, under the step's threshold, so every mark stayed over the wrong lines.
        do {
            let (e, fake, sent) = setUp([step1, step2])
            await start(e)
            fake.screens.scene = .nudged(at: layers)
            e.woke(.timer)
            await settle(e)
            e.woke(.key)
            await settle(e)
            check("scroll: a faint change at the step isn't a move for the timer or a key", sent.kinds.count == 1)
            fake.clearLog()
            e.scrolled(40)
            await e.scrollPeekTask?.value
            e.rePlaceWork?.cancel(); e.rePlaceWork = nil   // the check wakes it itself
            check("scroll: while they scroll, a step whose lines moved loses its ring and marks at once",
                  e.scrolledAway && fake.log.contains("clear steps") && sent.kinds.count == 1)
            e.woke(.scroll)
            await settle(e)
            check("scroll: once it stops, Navi looks again and places the step afresh",
                  sent.kinds.count == 2 && e.lesson?.armed?.label == "Symbology" && !e.scrolledAway)
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, sent) = setUp([step1, step2])
            await start(e)
            fake.screens.scene = .nudged(at: layers)
            e.scrolled(40)
            await e.scrollPeekTask?.value
            e.rePlaceWork?.cancel(); e.rePlaceWork = nil   // the check wakes it itself
            fake.screens.scene = .same
            fake.clearLog()
            e.woke(.scroll)
            await settle(e)
            check("scroll: scrolled away and back, the ring returns without a look",
                  sent.kinds.count == 1 && fake.log.contains { $0.hasPrefix("target") } && !e.scrolledAway)
            e.looksThisStep = Tutor.maxLooks
            fake.screens.scene = .nudged(at: layers)
            e.woke(.scroll)
            await settle(e)
            check("scroll: scrolled away with no look left, the lesson waits on its card rather than mark the wrong lines",
                  sent.kinds.count == 1 && e.lessonPaused)
            _ = e.endLesson(clear: true)
        }
        // Keys scroll too (Ctrl-d, j and k), with no scroll event (2026-11-20). The measure, on
        // made-up lines of text: each row its own pattern across the width, on a dark page.
        do {
            let frame = CGRect(x: 0, y: 0, width: 800, height: 600)
            func page(_ line: (Int) -> Int, edit: Set<Int> = []) -> Shell.Look {
                // 400×300 px, a "line of text" every 6 rows (4 inked, 2 blank), 21.6 pt apart.
                var grey = [UInt8](repeating: 30, count: 400 * 300)
                for y in 0..<300 where y % 6 < 4 {
                    let n = line(y / 6)
                    var seed = UInt32(truncatingIfNeeded: n &* 2654435761 &+ 12345)
                    for x in 0..<400 {
                        if x % 8 == 0 { seed = seed &* 1664525 &+ 1013904223 }
                        let ink = (seed >> 16) % 3 != 0
                        grey[y * 400 + x] = edit.contains(y / 6) ? 200 : ink ? 150 : 30
                    }
                }
                return Shell.Look(width: 400, height: 300, grey: grey, frame: frame)
            }
            let W = Tutor.Watch.self
            let before = page { $0 }
            let part = CGRect(x: 100, y: 100, width: 400, height: 400)
            check("key scroll: the same screen reads as the same", W.shift(from: before, to: page { $0 }, in: part).shift == .same)
            check("key scroll: a line typed on, or a cursor line, is still the same",
                  W.shift(from: before, to: page({ $0 }, edit: [20]), in: part).shift == .same)
            let down = W.shift(from: before, to: page { $0 + 3 }, in: part)
            let up = W.shift(from: before, to: page { $0 - 5 }, in: part)
            var by: (CGFloat, CGFloat) = (0, 0)
            if case .scrolled(let a) = down.shift { by.0 = a }
            if case .scrolled(let b) = up.shift { by.1 = b }
            check("key scroll: three lines down reads as the content moved up by three lines", abs(by.0 - 36) < 1)
            check("key scroll: five lines up reads as it moved down by five", abs(by.1 + 60) < 1)
            check("key scroll: another page altogether reads as changed", W.shift(from: before, to: page { $0 * 7 + 100 }, in: part).shift == .changed)
            check("key scroll: looks that can't be compared, or a part too small, read as the same",
                  W.shift(from: before, to: Shell.Look(width: 200, height: 150, grey: [UInt8](repeating: 0, count: 30_000), frame: frame), in: part).shift == .same
                    && W.shift(from: before, to: page { $0 + 3 }, in: CGRect(x: 100, y: 100, width: 20, height: 20)).shift == .same)
            let region = W.shiftRegion(for: CGRect(x: 130, y: 318, width: 60, height: 17))
            check("key scroll: a mark is compared with the lines round it", region.width == 240 && region.height == 257 && region.midX == 160)
        }
        do {
            let line = "[HIGHLIGHT:200,100,300,20:this line] This line sets the value."
            let (e, fake, sent) = setUp([line])
            try? await e.runTurn([], shots: shots, goal: "", anchor: .zero, gen: e.bump(), kind: .question("what does this line do?"))
            check("key scroll: a plain answer's highlight is up, with no lesson", fake.overlay.hasDrawings && e.lesson == nil)
            fake.clearLog()
            fake.screens.scene = .same
            e.keySeen(pid: 42)
            await e.marksLook?.value
            check("key scroll: a key that moved nothing leaves the marks", !fake.log.contains("fade"))
            fake.screens.scenes = [.changed]
            e.keySeen(pid: 7)
            await e.marksLook?.value
            check("key scroll: a key in another app than the marks' leaves them", !fake.log.contains("fade"))
            e.keySeen(pid: 42)
            await e.marksLook?.value
            check("key scroll: a key that moved what the marks are on takes them away, and the words carry on",
                  fake.log.contains("fade") && sent.kinds.count == 1)
        }
        do {
            let (e, fake, sent) = setUp([step1, step2])
            await start(e)
            fake.clearLog()
            fake.screens.scenes = [.changed]   // what the key did; the look that follows sees the screen as it then is
            e.keySeen(pid: 42)
            await e.marksLook?.value
            await settle(e)
            check("key scroll: with a click step armed, its ring goes and Navi looks again to place it",
                  fake.log.contains("clear steps") && sent.kinds.count == 2 && e.lesson?.armed?.label == "Symbology")
            e.looksThisStep = Tutor.maxLooks
            fake.screens.scenes = [.changed]
            e.keySeen(pid: 42)
            await e.marksLook?.value
            await settle(e)
            check("key scroll: with no look left for the step, the lesson waits on its card", sent.kinds.count == 2 && e.lessonPaused)
            fake.clearLog()
            e.keySeen(pid: 42)
            check("key scroll: paused, keys start no look", e.marksLook == nil)
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, sent) = setUp([step1, step2])
            await start(e)
            fake.screens.scene = .moved(at: layers)
            e.pauseLesson(why: "test")
            e.woke(.scroll)
            await settle(e)
            check("paused: nothing is armed, so a wake-up does nothing", sent.kinds.count == 1 && e.lessonPaused)
            _ = e.endLesson(clear: true)
        }

        // MARK: Stages

        do {
            let (e, fake, _) = setUp([step1, step2, "[DONE] That's it: the dots are sized."])
            check("stage: nothing in progress to begin with", e.stage == .done(said: false))
            await start(e)
            check("stage: a step armed is showing it, and the stage says the move", e.stage == .showing(.click("Layers")) && fake.caption.kicker == "YOUR MOVE · CLICK LAYERS")
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await e.turn?.value
            check("stage: a click takes the step, and the next is showing", e.stage == .showing(.click("Symbology"))
                  && fake.log.contains("step over: ✓ Layers") && fake.log.contains("step taken"))
            e.pauseLesson(why: "test")
            var paused = false
            if case .showing(.card(let k, _)) = e.stage, k == "Paused · Symbology" { paused = true }
            check("stage: paused is showing the card, and the card is the stage's", paused && e.lessonPaused && fake.caption.waiting)
            e.pauseChoice(.didIt)
            await e.turn?.value
            check("stage: a reply saying [DONE] ends in done, said", e.stage == .done(said: true) && fake.caption.kicker == "DONE" && e.lesson == nil)
        }
        do {
            let (e, fake, _) = setUp(["[TARGET:200,100,30:Layers] [SKILL:Size the dots | Layer > Symbology] Click Layers."])
            await start(e)
            e.noteLearned("Size the dots")
            check("stage: NAVI LEARNED is a note that never replaces YOUR MOVE", fake.caption.kicker == "YOUR MOVE · CLICK LAYERS")
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, _) = setUp(["Scroll down to Export."])
            await start(e)
            check("stage: a scroll step is showing the scroll", e.stage == .showing(.scroll(to: "Export", keepGoing: false))
                  && fake.caption.kicker == "YOUR MOVE · SCROLL TO EXPORT")
            _ = e.endLesson(clear: true)
        }
    }
}

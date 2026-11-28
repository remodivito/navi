import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Where a lesson step's words sit beside its ring (`Callout`, `Caption.pin`).
public enum CalloutChecks {
    @MainActor
    public static func run(_ check: (String, Bool) -> Void) async {
        // QGIS full screen on a 1440×933 display, as in the 2026-10-29 take: the Renderer drop-down's box.
        let screen = CGRect(x: 8, y: 8, width: 1424, height: 917)
        let renderer = CGRect(x: 444, y: 819, width: 687, height: 18)
        let words = CGSize(width: 300, height: 100)
        let side = Callout.side(ring: renderer, size: words, in: screen, marks: [])
        let at = CGRect(origin: Callout.spot(side, ring: renderer, size: words, in: screen).origin, size: words)
        check("callout: under a ring near the top, the words go below it, centred, clear of it",
              side == 0 && at.maxY <= renderer.minY - Callout.gap + 0.5 && abs(at.midX - renderer.midX) < 1)

        let low = CGRect(x: 600, y: 40, width: 120, height: 24)
        check("callout: near the bottom they go above", Callout.side(ring: low, size: words, in: screen, marks: []) == 1)

        let label = CGRect(x: 560, y: 690, width: 300, height: 30)   // the ring's label, under it
        let moved = Callout.side(ring: renderer, size: words, in: screen, marks: [label])
        check("callout: they keep off the ring's label", moved != 0)

        let corner = CGRect(x: 1300, y: 800, width: 120, height: 120)
        let c = Callout.side(ring: corner, size: words, in: screen, marks: [])
        let cAt = CGRect(origin: Callout.spot(c, ring: corner, size: words, in: screen).origin, size: words)
        check("callout: in a corner they stay on screen and off the ring",
              screen.contains(cAt) && cAt.intersection(corner).isNull)

        check("callout: the side kept for a ring stays when another is only a little better",
              Callout.side(ring: CGRect(x: 600, y: 400, width: 120, height: 24), size: words, in: screen, marks: [], kept: 1) == 1)
        check("callout: but not once it runs off the screen",
              Callout.side(ring: low, size: words, in: screen, marks: [], kept: 0) == 1)

        // The engine pins the words to a step's ring, never to a practice question's, and lets go at the end.
        do {
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.host = fake.host
            e.lesson = Walkthrough(goal: "test")
            var step = Walkthrough.Step(center: CGPoint(x: 300, y: 400), radius: 20, label: "Export", hover: false,
                                        display: 1, sentence: "", armedAt: Date())
            step.area = CGRect(x: 200, y: 390, width: 200, height: 20)
            e.arm(step)
            check("callout: arming a step pins the words to its ring", fake.caption.pinned == step.area)
            var quiz = step
            quiz.quiz = true
            e.arm(quiz)
            check("callout: a practice question's isn't pinned (it would point at the answer)", fake.caption.pinned == nil)
            e.arm(step)
            e.endLesson(clear: false)
            check("callout: the lesson ending lets go", fake.caption.pinned == nil)
        }
    }
}

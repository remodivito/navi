import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The screen moving on while Claude answers, and the marked window moving or closing:
/// nothing is drawn where the screen has changed under it.
public enum MovedOnChecks {
    @MainActor
    public static func run(_ check: (String, Bool) -> Void) async {
        func setUp(_ replies: [String]) -> (Tutor.Engine, FakeShell, () -> [Conversation.Kind]) {
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.wait = { _ in }
            e.frontApp = { Shell.AppInfo(bundleID: "org.qgis.qgis3", name: "QGIS", pid: 99) }
            var kinds: [Conversation.Kind] = []
            e.send = { _, kind, onText in
                let r = replies[min(kinds.count, replies.count - 1)]
                kinds.append(kind)
                onText(r)
                return r
            }
            return (e, fake, { kinds })
        }
        let shots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
        func said(_ fake: FakeShell) -> [String] { fake.log.filter { $0.hasPrefix("say ") } }

        do {
            let (e, fake, kinds) = setUp(["[TARGET:200,100,30:Layers] Click Layers.", "[TARGET:300,100,30:Layers] Click Layers, now here."])
            fake.screens.changes = [true]
            let played = try? await e.playTurn([], shots: shots, anchor: CGPoint(x: 700, y: 450), gen: 0, explain: false,
                                               kind: .question("show the layers"))
            check("moved on: a reply to a screen that has changed isn't drawn or said",
                  !fake.log.contains { $0.hasPrefix("target 100,850") } && !said(fake).contains("say Click Layers."))
            var replaces = false
            if case .retry? = kinds().last { replaces = true }
            check("moved on: it looks again once, replacing the reply", kinds().count == 2 && replaces && fake.screens.looks == 1)
            check("moved on: the fresh look is drawn and said",
                  fake.log.contains { $0.hasPrefix("target 150,850") } && said(fake) == ["say Click Layers, now here."]
                    && played?.reply.contains("now here") == true)
        }
        do {
            let (e, fake, kinds) = setUp(["[TARGET:200,100,30:Layers] Click Layers."])
            fake.screens.changes = [false]
            _ = try? await e.playTurn([], shots: shots, anchor: CGPoint(x: 700, y: 450), gen: 0, explain: false,
                                      kind: .question("show the layers"))
            check("moved on: an unchanged screen is answered as it came", kinds().count == 1 && said(fake) == ["say Click Layers."])
        }
        do {
            let (e, fake, kinds) = setUp(["[TARGET:200,100,30:Layers] Click Layers."])
            fake.screens.changes = [true, true]
            _ = try? await e.playTurn([], shots: shots, anchor: CGPoint(x: 700, y: 450), gen: 0, explain: false,
                                      kind: .question("show the layers"))
            check("moved on: the second look is drawn even if the screen keeps changing (a video plays)",
                  kinds().count == 2 && fake.screens.looks == 1 && said(fake) == ["say Click Layers."])
        }

        // The marked window moves.
        do {
            let (e, fake, _) = setUp(["[HIGHLIGHT:100,100,300,200:the layer list] This is the layer list."])
            _ = try? await e.playTurn([], shots: shots, anchor: CGPoint(x: 700, y: 450), gen: 0, explain: false,
                                      kind: .question("what's this"))
            let before = fake.log.count
            e.windowChanged(.moved)
            check("window: moving it puts an answer's marks away", fake.log.dropFirst(before).contains("fade"))
        }
        do {
            let (e, fake, kinds) = setUp(["[TARGET:200,100,30:Layers] Click Layers.", "[TARGET:300,100,30:Layers] Click Layers again here."])
            try? await e.runTurn([], shots: shots, goal: "show the layers", anchor: CGPoint(x: 700, y: 450), gen: 0)
            check("window: a lesson step is armed", e.lesson?.armed?.label == "Layers")
            fake.screens.scenes = [.moved(at: e.lesson!.armed!.center)]   // the window moved: the step isn't where it was (then the look's own screenshot matches)
            for _ in 0..<5 { e.windowChanged(.moved) }
            check("window: while it's dragged, the step's ring goes at once", fake.log.contains("clear steps") && kinds().count == 1)
            try? await Task.sleep(nanoseconds: 900_000_000)
            await e.wakeTask?.value
            await e.turn?.value
            check("window: once it stops, one look again", kinds().count == 2)
            e.endLesson(clear: true)
        }
        do {
            let (e, fake, kinds) = setUp(["[TARGET:200,100,30:Layers] Click Layers."])
            try? await e.runTurn([], shots: shots, goal: "show the layers", anchor: CGPoint(x: 700, y: 450), gen: 0)
            let before = fake.log.count
            e.windowChanged(.moved)
            try? await Task.sleep(nanoseconds: 900_000_000)
            await e.wakeTask?.value
            check("window: moved and settled back where it was, the ring comes back with no look",
                  kinds().count == 1 && fake.log[before...].contains("clear steps")
                    && fake.log[before...].contains { $0.hasPrefix("target 100,850") } && e.lesson?.armed?.label == "Layers")
            e.endLesson(clear: true)
        }
        do {
            let (e, fake, _) = setUp(["Projections flatten the Earth."])
            let before = fake.log.count
            e.windowChanged(.closed)
            check("window: with nothing drawn, nothing happens", fake.log.count == before)
        }
    }
}

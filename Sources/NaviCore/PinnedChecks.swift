import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Today's lesson behaviour, pinned before the teaching logic is simplified: the engine
/// paths a heuristic audit found no check for. Each says
/// what happens now, so a change that alters it has to say why.
public enum PinnedChecks {
    /// What each turn was sent, and as what.
    final class Sent {
        var kinds: [Conversation.Kind] = []
        var texts: [String] = []
    }

    @MainActor
    public static func run(_ check: (String, Bool) -> Void) async {
        /// An engine on the fake shell: "Claude" answers with `replies` in turn, and the
        /// replies in `slow` take 300 ms to arrive, so something can happen meanwhile.
        func setUp(_ replies: [String], slow: Set<Int> = []) -> (Tutor.Engine, FakeShell, Sent) {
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
                try await Task.sleep(nanoseconds: slow.contains(i) ? 300_000_000 : 2_000_000)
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
        func pause(_ s: TimeInterval) async { try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
        let qgis = Shell.AppInfo(bundleID: "org.qgis.qgis", name: "QGIS", pid: 42)
        let safari = Shell.AppInfo(bundleID: "com.apple.Safari", name: "Safari", pid: 7)
        let step1 = "[TARGET:200,100,30:Layers] Click Layers."
        let step2 = "[TARGET:400,300,30:Symbology] Now click Symbology."

        // MARK: Away and back (appCameForward in a lesson)

        do {
            let (e, fake, sent) = setUp([step1, step2])
            await start(e)
            fake.ui.owner = 7   // Safari's window comes up over the step
            e.appCameForward(pid: 7, name: "Safari", display: 1)
            check("away: leaving the lesson's app pauses it on the card", e.lessonPaused && fake.caption.waiting && e.lesson != nil)
            fake.ui.owner = 42
            e.appCameForward(pid: 42, name: "QGIS", display: 1)
            await e.turn?.value
            check("back: returning to the app looks again and arms the next step",
                  sent.kinds.count == 2 && sent.texts.last?.contains("switched away and has now come back") == true
                    && e.lesson?.armed?.label == "Symbology" && !e.lessonPaused)
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, sent) = setUp([step1])
            await start(e)
            e.appCameForward(pid: 7, name: "Safari", display: 2)
            check("away: an app brought forward on another display leaves the lesson alone",
                  !e.lessonPaused && !fake.caption.waiting && e.lesson?.armed?.label == "Layers" && sent.kinds.count == 1)
            fake.ui.app = Shell.AppInfo(bundleID: "com.apple.SecurityAgent", name: "SecurityAgent", pid: 500)
            e.appCameForward(pid: 500, name: "SecurityAgent", display: 1)
            check("away: a system dialog (a password prompt) isn't them leaving", !e.lessonPaused && e.lesson?.armed?.label == "Layers")
            fake.ui.app = qgis
            e.errandUntil = Date().addingTimeInterval(6)
            e.appCameForward(pid: 7, name: "Safari", display: 1)
            check("away: the app an errand opened becomes the lesson's app", !e.lessonPaused && e.lessonApp == 7)
            _ = e.endLesson(clear: true)
        }

        // MARK: Two apps side by side (5 Nov: MuJoCo left, Neovim in Ghostty right)

        let ghostty = Shell.AppInfo(bundleID: "com.mitchellh.ghostty", name: "Ghostty", pid: 9)
        let sideBySide: [(frame: CGRect, pid: Int32)] = [(CGRect(x: 0, y: 0, width: 720, height: 900), 42),
                                                          (CGRect(x: 720, y: 0, width: 720, height: 900), 9)]
        // Screenshot pixels are 2× points: x 2000 is 1000 pt, in Ghostty's window.
        let intoNeovim = "[TARGET:2000,600,40:Neovim window] Click inside the Neovim window on the right."
        let inNeovim = "[TARGET:1520,200,20:cursor] That block is your cursor: click it."
        do {
            let (e, fake, sent) = setUp([intoNeovim, inNeovim])
            fake.ui.windows = sideBySide
            await start(e)
            check("two apps: the step into the other app's window starts in the app in front", e.lessonApp == 42)
            let into = e.lesson?.armed?.center ?? .zero
            fake.screens.pointer = into
            e.stepClicked(at: into)
            fake.ui.app = ghostty
            e.appCameForward(pid: 9, name: "Ghostty", display: 1)
            check("two apps: the app the step's click brought forward is the lesson's app now, not them leaving",
                  !e.lessonPaused && !fake.caption.waiting && e.lessonApp == 9)
            await e.turn?.value
            check("two apps: the lesson carries on there", e.lesson?.armed?.label == "cursor" && sent.kinds.count == 2)
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, _) = setUp([intoNeovim])
            fake.ui.windows = sideBySide
            await start(e)
            fake.ui.app = ghostty
            e.appCameForward(pid: 9, name: "Ghostty", display: 1)
            check("two apps: switching (not clicking) to the app the step points into follows it too",
                  !e.lessonPaused && e.lessonApp == 9 && e.lesson?.armed?.label == "Neovim window")
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, sent) = setUp([step1, step2])
            fake.ui.windows = sideBySide
            await start(e)
            fake.ui.app = ghostty
            e.appCameForward(pid: 9, name: "Ghostty", display: 1)
            check("two apps: switching to the app beside, with the step still in sight, leaves it waiting",
                  !e.lessonPaused && !fake.caption.waiting && e.lessonApp == 42 && e.lesson?.armed?.label == "Layers" && sent.kinds.count == 1)
            e.stepClicked(at: CGPoint(x: 1000, y: 300))
            check("two apps: a click in the app beside leaves it waiting too", !e.lessonPaused && e.lesson?.armed?.label == "Layers")
            fake.ui.app = qgis
            e.appCameForward(pid: 42, name: "QGIS", display: 1)
            check("two apps: back in the lesson's app, nothing to look at again", sent.kinds.count == 1 && e.lesson?.armed?.label == "Layers")
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await e.turn?.value
            check("two apps: the step is still taken in the usual way", e.lesson?.armed?.label == "Symbology")
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, _) = setUp([step1])
            fake.ui.windows = sideBySide
            await start(e)
            fake.ui.app = ghostty
            fake.ui.windows = [(CGRect(x: 0, y: 0, width: 1440, height: 900), 9)]   // Ghostty made big, over the step
            e.appCameForward(pid: 9, name: "Ghostty", display: 1)
            check("two apps: the app beside coming up over the step pauses", e.lessonPaused && fake.caption.waiting && e.lessonApp == 42)
            check("two apps: it waits at the top, as they've gone to the other app", fake.caption.waitedAway)
            _ = e.endLesson(clear: true)
        }
        // A step with no ring (type in the app beside): its highlight says which app it's in.
        do {
            let typeInNeovim = "[HIGHLIGHT:1480,120,80,40:cursor] Press i in Neovim to start typing.\n[STEP:type:press i in Neovim]"
            let (e, fake, _) = setUp([typeInNeovim])
            fake.ui.windows = sideBySide
            await start(e)
            check("two apps: a typing step's highlight on the app beside is its spot", e.typeStep != nil && e.stepSpot?.owner == 9)
            e.typed(returnKey: false, pid: 9)
            check("two apps: typing there doesn't count before that app is the lesson's", e.typedWork == nil)
            fake.ui.app = ghostty
            e.appCameForward(pid: 9, name: "Ghostty", display: 1)
            e.typed(returnKey: false, pid: 9)
            check("two apps: going to it, the lesson follows and the typing counts", !e.lessonPaused && e.lessonApp == 9 && e.typedWork != nil)
            _ = e.endLesson(clear: true)
        }
        // A step with no spot at all: the lesson's app still showing beside is enough.
        do {
            let (e, fake, _) = setUp(["Type a name for the layer.\n[STEP:type:the layer name]"])
            await start(e)
            fake.ui.app = ghostty
            fake.ui.showingApps = [42, 9]
            e.appCameForward(pid: 9, name: "Ghostty", display: 1)
            check("two apps: with no spot, the lesson's app still showing leaves the step waiting", !e.lessonPaused)
            fake.ui.showingApps = [9]
            e.lessonApp = 42
            e.appCameForward(pid: 7, name: "Safari", display: 1)
            check("two apps: with no spot, the lesson's app hidden pauses", e.lessonPaused)
            _ = e.endLesson(clear: true)
        }
        // "I did it" with the lesson's app showing beside: it isn't pulled forward.
        do {
            let (e, fake, sent) = setUp(["Save the file, then come back.\n[STEP:type:the file name]", step1])
            await start(e)
            e.pauseLesson(why: "check")
            fake.ui.app = ghostty
            fake.ui.showingApps = [42, 9]
            e.pauseChoice(.didIt)
            await e.turn?.value
            check("two apps: I did it with the lesson's app beside looks at once, without bringing it forward",
                  !fake.log.contains("activate 42") && sent.kinds.count == 2)
            _ = e.endLesson(clear: true)
        }

        // MARK: The Space changed

        do {
            let (e, _, sent) = setUp([step1, step2])
            await start(e)
            e.spaceChanged()
            check("Space: nothing happens at once (a full-screen switch gets a moment)", sent.kinds.count == 1)
            await pause(1.3)
            await e.turn?.value
            check("Space: a second later, still in the lesson's app, it looks again for the step's new place",
                  sent.kinds.count == 2 && sent.texts.last?.contains("changed Space or went full screen") == true
                    && e.lesson?.armed?.label == "Symbology")
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, _) = setUp([step1])
            await start(e)
            fake.ui.app = safari
            e.spaceChanged()
            await pause(1.3)
            check("Space: landing in another app pauses the lesson", e.lessonPaused && fake.caption.waiting)
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, _, sent) = setUp([step1])
            await start(e)
            e.errandUntil = Date().addingTimeInterval(6)
            e.spaceChanged()
            await pause(1.3)
            check("Space: a change while an errand's page opens is ignored", sent.kinds.count == 1 && e.lesson?.armed?.label == "Layers")
            _ = e.endLesson(clear: true)
        }

        // MARK: A window over the step

        do {
            let (e, fake, sent) = setUp([step1, step2, step1])
            await start(e)
            let saveAs = Tutor.ScreenWindow(id: 9, pid: 42, layer: 0, bounds: CGRect(x: 50, y: 20, width: 400, height: 300), name: "Save As")
            fake.ui.windowOverStep = saveAs
            e.woke(.timer)
            await e.wakeTask?.value
            await e.turn?.value
            check("dialog: a window over the step looks again, naming it",
                  sent.kinds.count == 2 && sent.texts.last?.contains("a dialog or new window (Save As) appeared over the step (Layers)") == true
                    && e.looksThisStep == 1)
            e.looksThisStep = Tutor.maxLooks
            fake.ui.windowOverStep = Tutor.ScreenWindow(id: 10, pid: 42, layer: 0, bounds: saveAs.bounds, name: "Another")
            e.woke(.timer)
            await e.wakeTask?.value
            await e.turn?.value
            check("dialog: past the look limit it doesn't", sent.kinds.count == 2)
            e.looksThisStep = 0
            e.pauseLesson(why: "test")
            fake.ui.windowOverStep = Tutor.ScreenWindow(id: 11, pid: 42, layer: 0, bounds: saveAs.bounds, name: "Another")
            e.woke(.timer)
            await e.wakeTask?.value
            await e.turn?.value
            check("dialog: nor while the lesson is paused", sent.kinds.count == 2)
            _ = e.endLesson(clear: true)
        }

        // MARK: The pause card's choices

        do {
            let (e, fake, sent) = setUp([step1, step2, step1, step2])
            await start(e)
            e.pauseLesson(why: "test")
            e.pauseChoice(.didIt)
            await e.turn?.value
            check("card: \"I did it\" looks again, asking Claude to check",
                  sent.kinds.count == 2 && sent.texts.last?.contains("the user says they did it (Layers)") == true && !fake.caption.waiting)
            e.pauseLesson(why: "test")
            e.pauseChoice(.showAgain)
            await e.turn?.value
            check("card: \"Show me again\" asks for the step again and notes they needed help",
                  sent.kinds.count == 3 && sent.texts.last?.contains("asked to see the step again") == true && e.lesson?.stuckOn.isEmpty == false)
            e.pauseLesson(why: "test")
            e.pauseChoice(.stuck)
            await e.turn?.value
            check("card: \"I'm stuck\" asks for exactly where, and Claude is told where help was needed",
                  sent.kinds.count == 4 && sent.texts.last?.contains("they're stuck on") == true
                    && sent.texts.last?.contains("They needed help with") == true)
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, fake, sent) = setUp([step1, step2])
            await start(e)
            e.pauseLesson(why: "test")
            fake.ui.app = safari
            let before = fake.log.count
            e.pauseChoice(.didIt)
            await e.turn?.value
            // 2026-11-20: bringing the lesson's app forward switched Space under them, going back
            // paused it again, and "I did it" went round in a circle. Navi looks where they are.
            check("card from another app: nothing is brought forward, and the look goes at once",
                  !fake.log[before...].contains { $0.hasPrefix("activate") } && sent.kinds.count == 2
                    && sent.texts.last?.contains("says they did it") == true)
            check("card from another app: the lesson is where they chose the chip", e.lessonApp == safari.pid && !e.lessonPaused)
            let switches = fake.log.count
            e.appCameForward(pid: safari.pid ?? 0, name: "Safari", display: 1)
            check("card from another app: staying there doesn't pause it again", !e.lessonPaused && !fake.log[switches...].contains { $0.hasPrefix("activate") })
            _ = e.endLesson(clear: true)
        }

        // The step was in the app beside the one the lesson started from (2026-11-20: asked with
        // Ghostty remembered, the ring on MuJoCo's green button; MuJoCo going full screen then
        // counted as leaving). A step taken in another app's window moves the lesson there.
        do {
            let (e, fake, _) = setUp([step1, step2])
            await start(e)
            fake.ui.owner = 7
            fake.ui.app = safari
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            check("step in another app: the lesson follows the click there", e.lessonApp == 7)
            await e.turn?.value
            await pause(1.2)
            e.spaceChanged()
            await pause(1.2)
            check("step in another app: that app going full screen doesn't pause the lesson", !e.lessonPaused)
            await e.turn?.value
            _ = e.endLesson(clear: true)
        }

        // MARK: Acting again while Navi thinks

        do {
            let (e, fake, sent) = setUp([step1, step2, "[TARGET:500,300,30:Graduated] Choose Graduated."], slow: [1])
            await start(e)
            if let s = e.lesson?.armed {
                e.stepClicked(at: s.center)
                check("acted again: after a step Navi watches for a further click while it thinks", fake.watch.acted != nil)
                await pause(0.05)
                e.graceUntil = nil
                let before = fake.log.count
                fake.watch.acted?()
                await e.turn?.value
                check("acted again: a further click replaces the request with a fresh look that says they've moved on",
                      fake.log[before...].contains("clear steps") && !fake.log[before...].contains("step taken")
                        && sent.kinds.count == 3 && sent.texts.last?.contains("They kept going while you were working this out") == true
                        && e.lesson?.stepsTaken == 1 && e.lesson?.armed?.label == "Graduated")
            } else {
                check("acted again: a step is armed", false)
            }
            _ = e.endLesson(clear: true)
        }

        // MARK: Looking again: when it's refused

        do {
            let (e, _, _) = setUp([step1, step2], slow: [1])
            check("look again: refused with no lesson", !e.lookAgain("x", why: "test"))
            await start(e)
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await pause(0.05)
            check("look again: refused while a request is already on its way", e.waitingForReply && !e.lookAgain("x", why: "test"))
            await e.turn?.value
            _ = e.endLesson(clear: true)
        }

        // MARK: Their question outranks a pause

        do {
            let (e, _, sent) = setUp([step1, "Put it in source/RL with :e source/RL/lander.py. " + step2], slow: [1])
            await start(e)
            let asking = Task { @MainActor in
                try? await e.runTurn([], shots: shots, goal: "size the dots", anchor: .zero, gen: e.bump(), asked: "I want it in a new folder")
            }
            await pause(0.05)
            let inFlight = e.waitingForReply
            e.pauseLesson(why: "switched to Finder")
            check("their question: another app coming forward doesn't pause the lesson while it's on its way",
                  inFlight && !e.lessonPaused && e.waitingForReply)
            await asking.value
            check("their question: its answer still arrives, and the lesson carries on from it",
                  sent.kinds.count == 2 && e.lesson?.armed?.label == "Symbology")
            e.pauseLesson(why: "switched to Finder")
            check("their question: once it's answered, switching away pauses as before", e.lessonPaused)
            _ = e.endLesson(clear: true)
        }

        // MARK: After a double-click, a moment for what opens

        do {
            let (e, _, _) = setUp(["Double-click the layer to open it. [TARGET:200,100,30:UK cities]", step2])
            await start(e)
            let t0 = Date()
            if let s = e.lesson?.armed { e.stepClicked(at: s.center, clicks: 2) }
            await e.turn?.value
            check("double-click: Navi waits 0.8 s for what opens before it looks",
                  Date().timeIntervalSince(t0) >= 0.75 && e.lesson?.armed?.label == "Symbology")
            _ = e.endLesson(clear: true)
        }
        do {
            let (e, _, _) = setUp([step1, step2])
            await start(e)
            let t0 = Date()
            if let s = e.lesson?.armed { e.stepClicked(at: s.center) }
            await e.turn?.value
            check("single click: no such wait", Date().timeIntervalSince(t0) < 0.5 && e.lesson?.armed?.label == "Symbology")
            _ = e.endLesson(clear: true)
        }

        // MARK: A scroll step that runs out

        do {
            let (e, fake, _) = setUp(["Scroll down to Export.", step2])
            await start(e)
            check("scroll step: armed from the words alone", e.scrollStep != nil)
            e.expireAct(after: 0, text: "Scroll down to Export.", display: 1)
            await pause(1.2)
            check("scroll step: when it runs out, the card waits for them rather than nothing",
                  e.scrollStep == nil && fake.caption.waiting && fake.log.contains("waiting: When you're ready"))
            _ = e.endLesson(clear: true)
        }

        // MARK: A file added during a lesson

        do {
            let (e, fake, _) = setUp([step1])
            await start(e)
            e.attach(["/Users/me/Desktop/cities.csv"], to: .current)
            check("attach: a file added during a lesson says so under the lesson's title",
                  fake.caption.kicker?.hasPrefix("ADDED TO · ") == true && e.lesson?.files.contains("/Users/me/Desktop/cities.csv") == true)
            _ = e.endLesson(clear: true)
        }
    }
}

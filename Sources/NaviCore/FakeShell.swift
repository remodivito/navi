import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A shell with no screen: it records what the engine asks of it, in order.
/// It's the reference for what the protocols need (it compiles with Foundation
/// alone, so on every platform), and the engine's flow is tested against it.
public final class FakeShell {
    /// One request, as text: "draw point 10,20 label Add on 1".
    public private(set) var log: [String] = []
    public func clearLog() { log = [] }
    fileprivate func note(_ s: String) { log.append(s) }

    public let screens: Screens
    public let overlay: Overlay
    public let light: Light
    public let caption: Caption
    public let pill: Pill
    public let note: Note
    public let ui: UI
    public let host: Host
    public let watch: Watch
    public let errands: Errands

    public init(screens count: Int = 1) {
        screens = Screens(count: count)
        overlay = Overlay()
        light = Light()
        caption = Caption()
        pill = Pill()
        note = Note()
        ui = UI()
        host = Host()
        watch = Watch()
        errands = Errands()
        [screens as Part, overlay, light, caption, pill, note, ui, host, watch, errands].forEach { $0.shell = self }
    }

    /// Each fake part writes into its shell's log.
    public class Part {
        fileprivate weak var shell: FakeShell?
        func note(_ s: String) { shell?.note(s) }
    }

    private static func p(_ p: CGPoint) -> String { "\(Int(p.x)),\(Int(p.y))" }

    /// 1440×900 points per display, side by side, screenshots at 2×.
    public struct Shot: Shell.Screenshot {
        public var screenID: ScreenID
        public var index: Int
        public var hasCursor: Bool
        public var origin: CGPoint
        public init(screenID: ScreenID, index: Int, hasCursor: Bool, origin: CGPoint) {
            (self.screenID, self.index, self.hasCursor, self.origin) = (screenID, index, hasCursor, origin)
        }
        public var pixelSize: CGSize { CGSize(width: 2880, height: 1800) }
        public var scale: CGFloat { 0.5 }
        public func global(_ pixel: CGPoint) -> CGPoint { CGPoint(x: origin.x + pixel.x * scale, y: origin.y + 900 - pixel.y * scale) }
        public func pixel(_ global: CGPoint) -> CGPoint { CGPoint(x: (global.x - origin.x) / scale, y: (origin.y + 900 - global.y) / scale) }
        public func lightness(near pixel: CGPoint) -> Double { 0.9 }
        public func jpeg() -> Data? { Data([0xFF, 0xD8]) }
        public var frame: CGRect { CGRect(origin: origin, size: CGSize(width: 1440, height: 900)) }
        /// A flat mid-grey: what the screen "looked like" when the reply was asked.
        public func look(longEdge: Int) -> Shell.Look? { Screens.flat(longEdge: longEdge, frame: frame) }
    }

    public final class Screens: Part, Shell.ScreenSource {
        let count: Int
        public var pointerScreen: ScreenID = 1
        init(count: Int) { self.count = count }
        /// What a fresh look finds, against the screenshot: the same scene, the whole screen
        /// changed, or only the patch round a point (a step that moved, a list that closed).
        public enum Scene: Equatable { case same, changed, moved(at: CGPoint), changedExcept(at: CGPoint), nudged(at: CGPoint) }
        public var scene: Scene = .same
        /// Scenes for the next looks, in turn, before `scene` applies (what a shortcut did, then the screen the look sees).
        public var scenes: [Scene] = []
        /// Older checks: whole-screen answers for the next looks, in turn, before `scene` applies.
        public var changes: [Bool] = []
        public private(set) var looks = 0
        static func flat(longEdge: Int, frame: CGRect, grey: UInt8 = 128) -> Shell.Look {
            let w = longEdge, h = Int((CGFloat(longEdge) * frame.height / frame.width).rounded())
            return Shell.Look(width: w, height: h, grey: [UInt8](repeating: grey, count: w * h), frame: frame)
        }
        public func look(at screen: ScreenID, longEdge: Int) async -> Shell.Look? {
            guard let frame = frame(of: screen) else { return nil }
            looks += 1
            var scene = scene
            if !scenes.isEmpty { scene = scenes.removeFirst() }
            if !changes.isEmpty { scene = changes.removeFirst() ? .changed : .same }
            switch scene {
            case .same: return Self.flat(longEdge: longEdge, frame: frame)
            case .changed: return Self.flat(longEdge: longEdge, frame: frame, grey: 255)
            case .moved(let p):
                // A 120 pt square round the point, turned white.
                return Self.square(around: p, half: 60, longEdge: longEdge, frame: frame, inside: 255, outside: 128)
            case .nudged(let p):
                // The same square, only a little different: lines of text scrolled on a dark page.
                return Self.square(around: p, half: 60, longEdge: longEdge, frame: frame, inside: 134, outside: 128)
            case .changedExcept(let p):
                // Everything turned white but a square round the point.
                return Self.square(around: p, half: 80, longEdge: longEdge, frame: frame, inside: 128, outside: 255)
            }
        }
        static func square(around p: CGPoint, half: CGFloat, longEdge: Int, frame: CGRect, inside: UInt8, outside: UInt8) -> Shell.Look {
            var l = Self.flat(longEdge: longEdge, frame: frame, grey: outside)
            let s = CGFloat(longEdge) / frame.width
            let x0 = Int((p.x - half - frame.minX) * s), x1 = Int((p.x + half - frame.minX) * s)
            let y0 = Int((frame.maxY - (p.y + half)) * s), y1 = Int((frame.maxY - (p.y - half)) * s)
            for y in max(0, y0)..<min(l.height, y1) { for x in max(0, x0)..<min(l.width, x1) { l.grey[y * l.width + x] = inside } }
            return l
        }
        public func captureAll() async throws -> [any Shell.Screenshot] {
            note("capture")
            return (1...count).map { Shot(screenID: ScreenID($0), index: $0, hasCursor: ScreenID($0) == pointerScreen, origin: CGPoint(x: CGFloat($0 - 1) * 1440, y: 0)) }
        }
        public func screenUnderPointer() -> ScreenID { pointerScreen }
        public func frame(of screen: ScreenID) -> CGRect? {
            screen >= 1 && Int(screen) <= count ? CGRect(x: CGFloat(screen - 1) * 1440, y: 0, width: 1440, height: 900) : nil
        }
        public func waitForSettle(_ screen: ScreenID, timeout: TimeInterval) async -> Bool { true }
        public var pointer = CGPoint(x: 700, y: 450)
        public func pointerLocation() -> CGPoint { pointer }
    }

    public final class Overlay: Part, Shell.Overlay {
        public private(set) var marks: [CGRect] = []
        public func drawPoint(_ pt: CGPoint, label: String?, snapped: CGRect?, on screen: ScreenID, delay: TimeInterval) {
            marks.append(CGRect(x: pt.x - 10, y: pt.y - 10, width: 20, height: 20))
            note("point \(FakeShell.p(pt)) \(label ?? "-") on \(screen)")
        }
        public func drawTarget(_ pt: CGPoint, radius: CGFloat, label: String?, snapped: CGRect?, hover: Bool, on screen: ScreenID, delay: TimeInterval) {
            marks.append(CGRect(x: pt.x - radius, y: pt.y - radius, width: radius * 2, height: radius * 2))
            note("\(hover ? "hover" : "target") \(FakeShell.p(pt)) r\(Int(radius)) \(label ?? "-") on \(screen)"
                 + (snapped.map { " hugging \(Int($0.width))x\(Int($0.height))" } ?? ""))
        }
        public func drawTarget(_ pt: CGPoint, radius: CGFloat, label: String?, snapped: CGRect?, verb: String, on screen: ScreenID, delay: TimeInterval) {
            drawTarget(pt, radius: radius, label: label, snapped: snapped, hover: false, on: screen, delay: delay)
            note("target verb \(verb): \(label ?? "-")")
        }
        public func tightenTarget(to outline: CGRect, on screen: ScreenID) {
            note("tighten to \(Int(outline.width))x\(Int(outline.height)) on \(screen)")
        }
        public func drawHighlight(_ r: CGRect, label: String?, on screen: ScreenID, delay: TimeInterval) {
            marks.append(r); note("highlight \(FakeShell.p(r.origin)) \(label ?? "-") on \(screen)")
        }
        public func drawShape(_ kind: ShapeKind, _ points: [CGPoint], label: String?, on screen: ScreenID, delay: TimeInterval) {
            if kind == .circle, let box = Sketch.ringBox(points) { marks.append(box) }
            note("shape \(kind.rawValue) \(points.map(FakeShell.p).joined(separator: ";")) \(label ?? "-") on \(screen)")
        }
        /// Each line written, with its coloured parts.
        public private(set) var written: [(text: String, colours: [Shell.InkSpan])] = []
        public func write(_ text: String, colours: [Shell.InkSpan], at pt: CGPoint, anchor: CGPoint?, on screen: ScreenID, delay: TimeInterval) {
            written.append((text, colours))
            note("write \"\(text)\" at \(FakeShell.p(pt)) on \(screen)")
        }
        public func transformWrite(at pt: CGPoint, to text: String, colours: [Shell.InkSpan], on screen: ScreenID) -> CGRect? { nil }
        public func writingWidth(_ text: String) -> CGFloat { CGFloat(text.count) * 12 }
        public func setStrokeTime(_ seconds: TimeInterval, on screen: ScreenID) {}
        public func writeSpot(_ text: String, at pt: CGPoint, on screen: ScreenID) -> CGPoint { pt }
        public func setInk(_ ink: Colour?, letters: [Character: Colour], on screen: ScreenID) { note("ink \(ink.map { "#" + ($0.hex ?? "rgb").replacingOccurrences(of: "#", with: "") } ?? "default")") }
        public func clearSteps() { note("clear steps") }
        public func stepTaken() { note("step taken") }
        public func fadeDrawings() { note("fade") }
        public func clearAll() { marks = []; note("clear all") }
        public var hasDrawings: Bool { !marks.isEmpty }
        public func hasDrawings(on screen: ScreenID) -> Bool { !marks.isEmpty }
        public var markAreas: [CGRect] { marks }
    }

    public final class Light: Part, Shell.Companion {
        public var confidence: CGFloat = 1
        public private(set) var state = Shell.LightState.idle
        public func set(_ state: Shell.LightState) { self.state = state; note("light \(state)") }
        public func fly(to pt: CGPoint, clear: CGFloat) { note("fly \(FakeShell.p(pt))") }
        public func trace(_ points: [CGPoint]) -> TimeInterval { note("trace \(points.count) points"); return 0 }
        public func traceTime(_ points: [CGPoint]) -> TimeInterval { 0 }
        public func glide(to pt: CGPoint) { note("glide \(FakeShell.p(pt))") }
        public func roam(in r: CGRect) { note("roam") }
        public func tint(_ tint: Shell.LightTint) { note("tint \(tint)") }
        public func glow(_ colour: Colour) { note("glow") }
        public func summon() { note("summon") }
        public func comeBack() { note("come back") }
        public func rest(after delay: TimeInterval) { note("rest") }
    }

    public final class Caption: Part, Shell.Caption {
        public private(set) var lines: [String] = []
        public private(set) var isShowing = false
        public private(set) var isDocked = false
        public private(set) var answering = false
        public var onWordLit: ((Int) -> Void)?
        public var practiceHow: String?
        public private(set) var kicker: String?
        public func setKicker(_ text: String?) { kicker = text; if let text { note("kicker \(text)") } }
        public private(set) var followingMenus = false
        public func followMenus(_ on: Bool) { followingMenus = on }
        public private(set) var pinned: CGRect?
        public func pin(to ring: CGRect?) { pinned = ring; note(ring.map { "pin \(Int($0.width))x\(Int($0.height))" } ?? "unpin") }
        public func stepOver(done: String?) { note(done.map { "step over: ✓ \($0)" } ?? "step over") }
        public var onAnswer: ((String) -> Void)?
        public var onHelp: ((Shell.AnswerHelp) -> Void)?
        public var onAnswerCancel: (() -> Void)?
        public func show(status: String, at pt: CGPoint) { isShowing = true; note("status \(status)") }
        /// Each sentence's coloured words, by word index.
        public private(set) var colours: [[Int: Colour]] = []
        public func read(_ sentence: String, named: [String], at pt: CGPoint, near: CGPoint?, wordsPerSecond: Double,
                         colours: [Int: Colour], practice: Bool, stay: Bool, pauses: Set<Int>) {
            isShowing = true
            lines.append(sentence)
            self.colours.append(colours)
            note("say \(practice ? "(your turn) " : "")\(sentence)")
            for i in sentence.split(separator: " ").indices { onWordLit?(i) }
        }
        public func answerDone(holdUntilStep: Bool) { note(holdUntilStep ? "done, holding" : "done") }
        public func awaitNext() -> Bool { isShowing }
        public func dockIfClear() -> Bool { isDocked = true; return true }
        public func floatIfCovering() {}
        public func hide() {
            isShowing = false; isDocked = false; answering = false; replying = false; resting = false
            waiting = false; waitedAway = false
            note("hide")
        }
        /// A lesson waiting on the chips: what it shows, and whether it waits at the top (they left).
        public private(set) var waiting = false
        public private(set) var waitedAway = false
        public private(set) var waitText: String?
        public var onChoice: ((Shell.PauseChoice) -> Void)?
        public func wait(kicker: String, text: String, away: Bool, on screen: ScreenID) {
            (waiting, waitedAway, waitText, self.kicker, isShowing) = (true, away, text, kicker, true)
            note("waiting: \(kicker)\(away ? " (away)" : "")")
        }
        /// Like the Mac caption: waiting at the top, it goes with the chips.
        public func endWait() {
            guard waiting else { return }
            let away = waitedAway
            (waiting, waitedAway) = (false, false)
            if away { hide() }
        }
        public func takeAnswer() { answering = true; note("answer line") }
        @discardableResult public func takeReply() -> Bool {
            guard isShowing else { return false }
            answering = true; replying = true; note("reply line")
            return true
        }
        /// The reply line shows how to reply without taking keys (not logged: every answer ends this way).
        public func restLine() { resting = true }
        public private(set) var replying = false
        public private(set) var resting = false
        public func endAnswer() { answering = false; replying = false }
        /// What the user would do: type an answer, ask for help, or press Esc.
        public func type(_ answer: String) { onAnswer?(answer) }
        public func ask(_ help: Shell.AnswerHelp) { onHelp?(help) }
        public func escape() { onAnswerCancel?() }
        /// The link offered under the words, and what the user would do: click it.
        public private(set) var link: String?
        private var linkAction: (() -> Void)?
        public func link(_ title: String, action: @escaping () -> Void) { link = title; linkAction = action; note("link \(title)") }
        public func endLink() { link = nil; linkAction = nil }
        public func clickLink() { let a = linkAction; endLink(); a?() }
    }

    /// The note card: what's sketched on it, piece by piece, and the reading time each was given.
    public final class Note: Part, Shell.NoteCard {
        public private(set) var isShown = false
        public private(set) var title: String?
        public private(set) var pieces: [(program: String, reading: TimeInterval)] = []
        public private(set) var finished = 0
        public func show(title: String?, program: String, append: Bool, reading: TimeInterval, on screen: ScreenID) {
            if !append || !isShown { self.title = title; pieces = [] }
            isShown = true
            pieces.append((program, reading))
            note("sketch \(append ? "+" : (title ?? "-")) \(program.split(separator: "\n").count) lines over \(String(format: "%.1f", reading))s")
        }
        public func hide() {
            guard isShown else { return }
            isShown = false
            note("sketch hidden")
        }
        public func finishNow() { guard isShown else { return }; finished += 1; released = waited; note("sketch finish now") }
        public func state() -> [String] { isShown ? pieces.enumerated().map { "p\($0.offset + 1) piece of \($0.element.program.split(separator: "\n").count) lines" } : [] }
        public private(set) var screens: [Shell.SketchScreen] = []
        public private(set) var screenCleared = 0
        public private(set) var waited = 0
        /// The steps the Watch said were taken while the note was up.
        public private(set) var stepsTaken: [String] = []
        public func stepTaken(_ label: String) { if isShown { stepsTaken.append(label) } }
        /// How many of the waits had been let go by `finishNow` when it was last called.
        public private(set) var released = 0
        public func setScreens(_ screens: [Shell.SketchScreen]) { self.screens = screens }
        public func clearScreen() { screenCleared += 1 }
        public func waitForUser() async { guard isShown else { return }; waited += 1; note("sketch waits for go on") }
    }

    public final class Pill: Part, Shell.TopicPill {
        public private(set) var isShown = false
        public func show(_ topic: String, on screen: ScreenID) { isShown = true; note("pill \(topic)") }
        public func hide() { isShown = false }
    }

    public final class UI: Part, Shell.UIReader {
        public var app: Shell.AppInfo? = Shell.AppInfo(bundleID: "org.qgis.qgis", name: "QGIS", pid: 42)
        public var passwordFieldFocused = false
        public func frontApp() -> Shell.AppInfo? { app }
        public func context(for app: Shell.AppInfo?) async -> (text: String?, host: String?) { ("Frontmost app: \(app?.name ?? "unknown")", nil) }
        /// The control under every point, and how long finding it takes (none by default).
        public var control: CGRect?
        /// Controls by place: the first one holding the point, before `control`.
        public var controls: [CGRect] = []
        public var snapDelay: TimeInterval = 0
        public func snap(_ pt: CGPoint, on screen: ScreenID, app: Shell.AppInfo?) async -> CGRect? {
            if snapDelay > 0 { try? await Task.sleep(nanoseconds: UInt64(snapDelay * 1_000_000_000)) }
            return controls.first { $0.contains(pt) } ?? control
        }
        public func insert(_ text: String, at pt: CGPoint?, app: Shell.AppInfo?) -> String? { note("type \"\(text)\""); return nil }
        /// Which app owns the window under the pointer (the lesson's app unless a test says otherwise).
        public var owner: Int32? = 42
        /// Windows by place (apps side by side): the first one holding the point, before `owner`.
        public var windows: [(frame: CGRect, pid: Int32)] = []
        public func windowOwner(at pt: CGPoint) -> Int32? { windows.first { $0.frame.contains(pt) }?.pid ?? owner }
        public func frontmostPID() -> Int32? { app?.pid }
        public func bundleID(of pid: Int32) -> String? { pid == app?.pid ? app?.bundleID : nil }
        /// What reading the screen finds (nil: can't tell).
        public var shows: Bool? = nil
        public func screenShows(_ words: String, on screen: ScreenID) async -> Bool? { note("read screen for \(words)"); return shows }
        public func isBrowser(_ app: Shell.AppInfo?) -> Bool { false }
        public func pageLoading(pid: Int32) async -> Bool { false }
        public func activate(pid: Int32) { note("activate \(pid)") }
        public var appVersion: String? = "3.34.2"
        public func version(of app: Shell.AppInfo?) -> String? { appVersion }
        public var menuItems: [MenuKeys.Item]?
        public func menus(for app: Shell.AppInfo?) async -> [MenuKeys.Item]? { menuItems }
        /// Menu items on screen by their path: the menu-bar items always, an open menu's while it's open.
        public var menuFrames: [[String]: CGRect] = [:]
        public var menuBarHidden = false
        public func menuItem(_ path: [String], depth: Int, app: Shell.AppInfo?) async -> Shell.MenuSpot? {
            menuFrames[Array(path.prefix(depth + 1))].map { Shell.MenuSpot(frame: $0, barHidden: depth == 0 && menuBarHidden) }
        }
        /// Words on screen by what they say (`textLine`).
        public var lines: [String: CGRect] = [:]
        public func textLine(_ words: String, near box: CGRect, on screen: ScreenID) async -> CGRect? { lines[words] }
        public func textLines(across box: CGRect, on screen: ScreenID) async -> [CGRect] { lines.values.filter { $0.intersects(box) } }
        /// The items of an open list by name (a list walk): set while the list is open.
        public var listFrames: [String: CGRect] = [:]
        public func listItem(_ item: String, near control: CGRect, on screen: ScreenID, app: Shell.AppInfo?) async -> Shell.MenuSpot? {
            listFrames[item].map { Shell.MenuSpot(frame: $0) }
        }
        /// The window over every point (a dialog over the step, when a check puts one there).
        public var windowOverStep: Tutor.ScreenWindow?
        public func windowOver(_ p: CGPoint) -> Tutor.ScreenWindow? { windowOverStep }
        /// The apps with a window showing (nil: can't tell, as a shell without a window list).
        public var showingApps: Set<Int32>?
        public func showing(_ pid: Int32, on screen: ScreenID) -> Bool? { showingApps.map { $0.contains(pid) } }
    }

    public final class Host: Part, Shell.Host {
        public func showWorking(_ status: String, at pt: CGPoint) { note("working \(status)") }
        public func fail(_ error: Error, at pt: CGPoint) { note("fail") }
        public func setEscape(_ on: Bool) {}
        public func clearScreen() { note("clear screen") }
        public func restSoon(after delay: TimeInterval) {}
        public func refreshFrontApp() {}
        public func prepareTurn() {}
        public func answerShown(_ played: Tutor.Engine.Played, shots: [any Shell.Screenshot], anchor: CGPoint) {}
        public func turnFinished(_ played: Tutor.Engine.Played, answerWanted: Bool, gen: Int) { note("turn finished") }
        public func answerLeft(words: Int) { note("answer left") }
        public func lessonStarted() { note("lesson started") }
        public func lessonEnded() { note("lesson ended") }
        public func chooseFiles() { note("choose files") }
    }

    public final class Errands: Part, Shell.Actions {
        /// What the next download offer is answered with (a saved path, or nil for "Not now").
        public var downloadAnswer: String? = "/Users/me/Downloads/model.xml"
        public func open(_ target: String, with app: String?) -> String? {
            note("open \(target)\(app.map { " in \($0)" } ?? "")")
            return nil
        }
        public func keep(_ k: Keep, done: @escaping (String?, String?) -> Void) {
            note("keep \(k.kind.rawValue) \(k.detail ?? "") \(k.text)")
            done("kept", nil)
        }
        public func offerDownload(_ url: String, done: @escaping (String?, String?) -> Void) {
            note("offer download \(url)")
            done(downloadAnswer, downloadAnswer == nil ? "they said not now" : nil)
        }
    }

    public final class Watch: Part, Shell.LessonWatch {
        public private(set) var watching: Walkthrough.Step?
        public private(set) var acted: (() -> Void)?
        public func watch(_ step: Walkthrough.Step) { watching = step; note("watch \(step.label)") }
        public func stopWatching() { watching = nil }
        public func watchForActing(_ acted: @escaping () -> Void) { self.acted = acted }
        public func stopActWatch() { acted = nil }
    }
}

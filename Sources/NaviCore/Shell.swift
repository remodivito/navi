import Foundation

/// An opaque display id: `CGDirectDisplayID` on the Mac, an `HMONITOR`-derived id on Windows.
public typealias ScreenID = UInt32

/// What each platform's app (the shell) does for the shared teaching engine.
///
/// The engine (`Tutor.Engine`, moving out of the Mac's AppController next) decides
/// what to say and draw; it reaches the screen only through these protocols, so the
/// same flow runs on the Mac (AppKit) and on Windows (DirectComposition).
///
/// Rules for every protocol here:
/// - Coordinates are the shell's **global points**, origin bottom-left (AppKit's
///   convention; Windows flips at its edge). A `ScreenID` says which display.
/// - Every call is made on the main thread.
/// - Colours are the core's `Colour`; the shell turns them into its own.
/// - `delay` is how long to wait before a mark starts drawing (so it lands with its words).
///
public enum Shell {

    // MARK: Screens

    /// A captured display, as the engine needs it. The shell keeps the pixels.
    public protocol Screenshot {
        var screenID: ScreenID { get }
        /// Display order, 1-based, as the model is told.
        var index: Int { get }
        var hasCursor: Bool { get }
        var pixelSize: CGSize { get }
        /// Points per pixel.
        var scale: CGFloat { get }
        /// A screenshot pixel (origin top-left) as a global point.
        func global(_ pixel: CGPoint) -> CGPoint
        /// A global point as a screenshot pixel.
        func pixel(_ global: CGPoint) -> CGPoint
        /// 0 (dark) to 1 (light) around a pixel: light pages get darker ink.
        func lightness(near pixel: CGPoint) -> Double
        /// The image to send to Claude.
        func jpeg() -> Data?
        /// A small grey look at this screenshot, `longEdge` pixels along its long side, for
        /// noticing later that the screen has moved on (`Tutor.Watch`). nil if the shell can't.
        func look(longEdge: Int) -> Look?
    }

    /// A small grey picture of one display: row-major bytes, origin top-left, Navi's own
    /// windows left out. `frame` is the display's frame in global points, so a point on
    /// screen can be found in it. The core compares looks (`Tutor.Watch`); the shell only grabs.
    public struct Look: Equatable {
        public var width: Int
        public var height: Int
        public var grey: [UInt8]
        public var frame: CGRect
        public init(width: Int, height: Int, grey: [UInt8], frame: CGRect) {
            (self.width, self.height, self.grey, self.frame) = (width, height, grey, frame)
        }
    }

    public protocol ScreenSource: AnyObject {
        /// Every display, without Navi's own windows in them.
        func captureAll() async throws -> [any Screenshot]
        func screenUnderPointer() -> ScreenID
        /// The display's frame in global points; nil if it's gone.
        func frame(of screen: ScreenID) -> CGRect?
        /// Waits until the screen stops changing, up to `timeout`; true if it settled.
        func waitForSettle(_ screen: ScreenID, timeout: TimeInterval) async -> Bool
        /// Where the pointer is now.
        func pointerLocation() -> CGPoint
        /// A small grey look at `screen` as it is now, `longEdge` pixels along its long side,
        /// Navi's own windows left out: a quick grab (about 50 ms on the Mac), compared by
        /// `Tutor.Watch` with the screenshot a reply was based on. nil if it can't look.
        func look(at screen: ScreenID, longEdge: Int) async -> Look?
    }

    // MARK: Drawing

    /// The marks layer, one per display.
    public protocol Overlay: AnyObject {
        /// `snapped`: the control the point was snapped to, if snapping found one.
        func drawPoint(_ p: CGPoint, label: String?, snapped: CGRect?, on screen: ScreenID, delay: TimeInterval)
        /// A lesson step (TARGET), or something to rest the pointer on (HOVER).
        func drawTarget(_ p: CGPoint, radius: CGFloat, label: String?, snapped: CGRect?, hover: Bool, on screen: ScreenID, delay: TimeInterval)
        /// A target whose move isn't a plain click, named on its label ("Double-click", "Point at").
        func drawTarget(_ p: CGPoint, radius: CGFloat, label: String?, snapped: CGRect?, verb: String, on screen: ScreenID, delay: TimeInterval)
        /// The armed target's ring, drawn as a circle, closes in to hug the control found under it late.
        func tightenTarget(to outline: CGRect, on screen: ScreenID)
        func drawHighlight(_ r: CGRect, label: String?, on screen: ScreenID, delay: TimeInterval)
        func drawShape(_ kind: ShapeKind, _ points: [CGPoint], label: String?, on screen: ScreenID, delay: TimeInterval)
        /// "Show me": a ghost pointer presses at the first point, drags to the last and lets go, a few times.
        func drawDemo(_ points: [CGPoint], label: String?, on screen: ScreenID, delay: TimeInterval)
        /// Handwriting at `p` (where `writeSpot` put it); `anchor` is where it was asked for.
        /// `colours`: parts of it in a named thing's colour (UTF-16 ranges), over the letters' colours.
        func write(_ text: String, colours: [InkSpan], at p: CGPoint, anchor: CGPoint?, on screen: ScreenID, delay: TimeInterval)
        /// Where writing asked for at `p` will actually sit (moved off other marks).
        func writeSpot(_ text: String, at p: CGPoint, on screen: ScreenID) -> CGPoint
        /// When a line of working is already written at `p`, transforms it into `text` in
        /// place (the terms that carry over slide) and returns the line's frame; else nil.
        func transformWrite(at p: CGPoint, to text: String, colours: [InkSpan], on screen: ScreenID) -> CGRect?
        /// How wide `text` is in the handwriting.
        func writingWidth(_ text: String) -> CGFloat
        /// How long the next stroke on `screen` takes to draw, so the ink keeps pace with the light.
        func setStrokeTime(_ seconds: TimeInterval, on screen: ScreenID)
        /// The ink for the next marks, and the colours of letters in writing ("a" in gold).
        func setInk(_ ink: Colour?, letters: [Character: Colour], on screen: ScreenID)
        /// Clears lesson step marks only.
        func clearSteps()
        /// The armed step was just taken: acknowledged on the spot, then gone.
        func stepTaken()
        /// Lets explanation marks fade out.
        func fadeDrawings()
        func clearAll()
        var hasDrawings: Bool { get }
        /// Whether marks are showing on one display.
        func hasDrawings(on screen: ScreenID) -> Bool
        /// Where marks are now (global points), so words and panels avoid them.
        var markAreas: [CGRect] { get }
    }

    /// Errands: opening things, and downloading after asking. Opening is immediate;
    /// a download is offered in the caption first, and an installer or app is only
    /// ever shown in Finder, never opened.
    public protocol Actions: AnyObject {
        /// Opens a web page, an app (by name), or a file (in `app`, if given).
        /// Returns why it couldn't, or nil once it's open.
        func open(_ target: String, with app: String?) -> String?
        /// Offers the file in the caption; `done` gets the saved path, or nil if
        /// they said no or it failed (with why).
        func offerDownload(_ url: String, done: @escaping (_ path: String?, _ problem: String?) -> Void)
        /// Keeps something: copies it, saves it as a note, or sets a reminder. `done` gets
        /// a few words for the caption ("Copied", "Saved to Notes"), or why it couldn't.
        func keep(_ k: Keep, done: @escaping (_ said: String?, _ problem: String?) -> Void)
    }

    /// What Navi's light is doing.
    public enum LightState: Equatable { case idle, thinking }
    /// The light's colour: ink for drawing, step for a lesson step, idea for explaining.
    public enum LightTint: Equatable { case ink, step, idea }

    /// Navi's light (Buddy on the Mac).
    public protocol Companion: AnyObject {
        /// 0…1: how sure Navi is; a low value makes the light hesitate.
        var confidence: CGFloat { get set }
        func set(_ state: LightState)
        /// Flies to just beside `p`, keeping `clear` points away from it.
        func fly(to p: CGPoint, clear: CGFloat)
        /// Traces a stroke; returns how long until the pen reaches its start.
        @discardableResult func trace(_ points: [CGPoint]) -> TimeInterval
        /// How long a stroke takes at hand speed.
        func traceTime(_ points: [CGPoint]) -> TimeInterval
        /// A tour stop: a slow glide and one soft pulse, no ink.
        func glide(to p: CGPoint)
        /// Wanders inside a highlight while its sentence is read.
        func roam(in r: CGRect)
        func tint(_ tint: LightTint)
        /// Takes on the colour of the thing being explained.
        func glow(_ colour: Colour)
        func summon()
        func comeBack()
        func rest(after delay: TimeInterval)
    }

    // MARK: Words

    /// A stretch of written text in a colour: UTF-16 location and length, as NSString counts.
    public struct InkSpan: Equatable {
        public let location: Int
        public let length: Int
        public let colour: Colour

        public init(location: Int, length: Int, colour: Colour) { (self.location, self.length, self.colour) = (location, length, colour) }
    }

    /// Navi's words: the caption, floating beside the light or docked at the top.
    public protocol Caption: AnyObject {
        /// A status line ("Looking…") near `p`.
        func show(status: String, at p: CGPoint)
        /// One sentence of an answer, lit word by word. `named` are the words naming what's
        /// drawn (they stand out in the light's tint); `colours` are the words (by index,
        /// split on spaces) that name a declared thing, in its colour; `pauses` are word
        /// indices where a tour stop waits.
        func read(_ sentence: String, named: [String], at p: CGPoint, near: CGPoint?, wordsPerSecond: Double,
                  colours: [Int: Colour], practice: Bool, stay: Bool, pauses: Set<Int>)
        /// Called with each word's index as it lights (tour stops follow it).
        var onWordLit: ((Int) -> Void)? { get set }
        /// After "Your turn", how to answer ("click it on screen"); nil says nothing more.
        var practiceHow: String? { get set }
        /// What Navi is waiting for, shown above the words ("YOUR MOVE · CLICK EXPORT"); nil clears it.
        func setKicker(_ text: String?)
        /// While Navi walks them through a menu, the words stay readable when it opens
        /// instead of fading right out (`MenuWalk`).
        func followMenus(_ on: Bool)
        /// A lesson step is over while Navi looks at what's next: `done` is the step they
        /// took ("UK cities"), shown ticked in place of its instruction; nil when Navi only
        /// looks again. Either way the step's words don't sit faded above the next step's.
        func stepOver(done: String?)
        /// A lesson step's ring (in points): the words sit beside it, popover-style, and
        /// hold still there until the ring changes; nil lets them follow Navi again.
        func pin(to ring: CGRect?)
        /// The answer has finished; `holdUntilStep` keeps a step's words up until it's taken.
        func answerDone(holdUntilStep: Bool)
        /// Between answers: keeps the last words up, dimmed; false if nothing was showing.
        func awaitNext() -> Bool
        /// Moves into the top panel unless it would cover a mark; true if it moved.
        @discardableResult func dockIfClear() -> Bool
        /// Floats again if a new mark landed under the top panel.
        func floatIfCovering()
        func hide()
        var isShowing: Bool { get }
        var isDocked: Bool { get }

        /// Your turn: an answer line under the question, taking the keys without
        /// bringing Navi forward. The shell reports what happens through these.
        func takeAnswer()
        /// Their reply at any point in a conversation: the same line, opened by the Navi key,
        /// with Stop in place of Hint and Show me. Takes the keys like `takeAnswer`.
        @discardableResult func takeReply() -> Bool
        /// How to reply, shown under the words without taking the keys ("Tap right ⌥ to reply"):
        /// their typing stays with their app until they press the Navi key.
        func restLine()
        func endAnswer()
        var answering: Bool { get }
        var onAnswer: ((String) -> Void)? { get set }
        var onHelp: ((AnswerHelp) -> Void)? { get set }
        var onAnswerCancel: (() -> Void)? { get set }
        /// A small link under the words ("Don't keep this", "Start fresh instead"), offered for a
        /// few seconds; `endLink` takes it away early.
        func link(_ title: String, action: @escaping () -> Void)
        func endLink()

        /// A lesson waiting on them (a step Navi can't see, or they stepped away): `text` under
        /// `kicker`, with chips for each `PauseChoice` under the words. The chips take clicks but
        /// never the keys. `away`: they've left the lesson's app, so it waits at the top of `screen`
        /// instead of beside the work. Stays up until `endWait` (or `hide`).
        func wait(kicker: String, text: String, away: Bool, on screen: ScreenID)
        func endWait()
        var waiting: Bool { get }
        var onChoice: ((PauseChoice) -> Void)? { get set }
    }

    /// Asking for help under a practice question.
    public enum AnswerHelp: Equatable { case hint, showMe }

    /// A paper note beside the app on which a reply sketches ([SKETCH:title]<<<program>>>):
    /// the first piece opens it with its title, later pieces (`append`)
    /// draw more on the same note. Each piece is the statements of one `say`, run by the sketch
    /// engine and drawn across `reading`, the seconds its words take to read, so the drawing
    /// follows the words. Hidden when the lesson ends or a new question comes.
    public protocol NoteCard: AnyObject {
        func show(title: String?, program: String, append: Bool, reading: TimeInterval, on screen: ScreenID)
        func hide()
        var isShown: Bool { get }
        /// The Watch saw a step taken: a `before_after`'s "after" looks at the screen now.
        func stepTaken(_ label: String)
        /// They moved on (a click, a new question): whatever is still waiting draws quickly, and a
        /// `pause()` waiting for "go on" returns.
        func finishNow()
        /// The parts on the note, one short line each, for the next turn to refer to.
        func state() -> [String]
        /// The note's title, while it is up.
        var title: String? { get }
        /// The screens a sketch may draw on (`screen.ring(…)` and the rest, in screenshot pixels),
        /// set before each piece: which screenshot is which display, and its points per pixel.
        func setScreens(_ screens: [SketchScreen])
        /// Takes what a sketch drew on the screen away (the note stays): a new turn's screen has moved on.
        func clearScreen()
        /// A `pause()` in the sketch: shows "go on" on the note and returns when it's clicked, the
        /// note is put away, a new sketch starts or they move on (`finishNow`). Returns at once when the note isn't up.
        func waitForUser() async
    }

    /// One screenshot a sketch may draw on: its number as Claude knows it, its display, and how
    /// many points one of its pixels is.
    public struct SketchScreen: Equatable {
        public var index: Int
        public var screen: ScreenID
        public var scale: CGFloat
        public init(index: Int, screen: ScreenID, scale: CGFloat) { (self.index, self.screen, self.scale) = (index, screen, scale) }
    }

    /// The pill under the top edge naming the current topic; × clears it, a click opens typing.
    public protocol TopicPill: AnyObject {
        func show(_ topic: String, on screen: ScreenID)
        func hide()
        var isShown: Bool { get }
    }

    // MARK: The app in front

    /// The app being learned.
    public struct AppInfo: Equatable {
        public var bundleID: String?
        public var name: String?
        public var pid: Int32
        public init(bundleID: String?, name: String?, pid: Int32) { (self.bundleID, self.name, self.pid) = (bundleID, name, pid) }
    }

    /// Reading the app in front through the platform's accessibility API
    /// (AX on the Mac, UI Automation on Windows).
    public protocol UIReader: AnyObject {
        func frontApp() -> AppInfo?
        /// A short description of the app and document for the prompt, and the web host if it's a browser.
        func context(for app: AppInfo?) async -> (text: String?, host: String?)
        /// The control under `p`, if it can be found (for snapping marks).
        func snap(_ p: CGPoint, on screen: ScreenID, app: AppInfo?) async -> CGRect?
        /// Types into the focused field (or the one at `p`); nil on success, else why not.
        func insert(_ text: String, at p: CGPoint?, app: AppInfo?) -> String?
        /// A password field has focus: Navi doesn't look.
        var passwordFieldFocused: Bool { get }
        /// The process owning the topmost ordinary window under `p`.
        func windowOwner(at p: CGPoint) -> Int32?
        /// The process of the app in front.
        func frontmostPID() -> Int32?
        func bundleID(of pid: Int32) -> String?
        func isBrowser(_ app: AppInfo?) -> Bool
        /// Whether a browser's page is still loading.
        func pageLoading(pid: Int32) async -> Bool
        /// Brings an app forward.
        func activate(pid: Int32)
        /// Whether `words` can be read on `screen` now (on-device text recognition);
        /// nil if it can't tell. Lets a scroll step see it's arrived without asking Claude.
        func screenShows(_ words: String, on screen: ScreenID) async -> Bool?
        /// The app's version ("14.2"), for tagging what Navi learns in it; nil if unknown.
        func version(of app: AppInfo?) -> String?
        /// The app's menu items with their real shortcuts, for checking the keys and menu
        /// paths a reply names (`MenuKeys`); nil if they can't be read. Quick: read fully in
        /// the background when the app comes forward, so asking only re-reads.
        func menus(for app: AppInfo?) async -> [MenuKeys.Item]?
        /// Where `path[depth]` is on screen now, in global points: the menu-bar item for depth 0,
        /// an item of an open menu after that; nil while its menu is closed or it can't be found.
        func menuItem(_ path: [String], depth: Int, app: AppInfo?) async -> MenuSpot?
        /// Where `item` of an open list is now, in global points, `control` being the drop-down
        /// that opens it; nil while the list is closed or the item isn't showing. The app's
        /// accessibility first (a pop-up's menu, a combo box's list), then the words read off
        /// `screen` for a list the app doesn't expose. Slower than `menuItem`: asked every 0.3 s
        /// while a list walk is on, only once they've clicked the control.
        func listItem(_ item: String, near control: CGRect, on screen: ScreenID, app: AppInfo?) async -> MenuSpot?
        /// Where `words` are written on `screen` on a line level with `box` (global points),
        /// read off the screen: for a step's target the app doesn't report (QGIS's layer rows),
        /// so Claude's box can be moved onto the line it means. Nil if they aren't there.
        func textLine(_ words: String, near box: CGRect, on screen: ScreenID) async -> CGRect?
        /// Every line of text written across `box` (global points) on `screen`, read off the
        /// screen: so a line Claude meant as an underline can go under the words, not through them.
        func textLines(across box: CGRect, on screen: ScreenID) async -> [CGRect]
        /// The topmost window over `p` (global points) that could be a dialog over a step: not
        /// Navi's own, at a normal, floating or modal level, and big enough not to be a tooltip
        /// (`Tutor.windowOver`). nil when there's none, or the shell can't tell. Quick: it's
        /// asked on every wake-up of `Tutor.Watch`.
        func windowOver(_ p: CGPoint) -> Tutor.ScreenWindow?
        /// Whether a window of `pid` can be seen on `screen`, not covered by others
        /// (`Tutor.isShowing`). nil when the shell can't tell.
        func showing(_ pid: Int32, on screen: ScreenID) -> Bool?
    }

    /// A menu item on screen.
    public struct MenuSpot: Equatable {
        public var frame: CGRect
        /// The menu bar is hidden (the app is full screen): it slides in when the pointer
        /// reaches the top, with the item where `frame` says.
        public var barHidden: Bool
        public init(frame: CGRect, barHidden: Bool = false) { (self.frame, self.barHidden) = (frame, barHidden) }
    }

    // MARK: The app around the engine

    /// What the person chose on a waiting lesson's chips.
    public enum PauseChoice: Int, CaseIterable {
        case didIt, showAgain, stuck, stop
        public var title: String { ["I did it", "Show me again", "I'm stuck", "Stop"][rawValue] }
    }

    /// The app the engine runs in: its status line, errors, Escape, clearing up, and
    /// the parts of a turn that are the platform's own (typing, timers).
    public protocol Host: AnyObject {
        /// Navi is working ("Looking…"): keeps the last answer up, dimmed, if there is one.
        func showWorking(_ status: String, at p: CGPoint)
        func fail(_ error: Error, at p: CGPoint)
        /// Whether Escape stops Navi.
        func setEscape(_ on: Bool)
        func clearScreen()
        /// Puts Navi's light away after a moment.
        func restSoon(after delay: TimeInterval)
        /// The app in front may have changed: read it again.
        func refreshFrontApp()
        /// Before an answer plays.
        func prepareTurn()
        /// The answer has been shown: typing a [TYPE], hiding an empty caption.
        func answerShown(_ played: Tutor.Engine.Played, shots: [any Screenshot], anchor: CGPoint)
        /// After the answer and the lesson's next move: clearing later.
        func turnFinished(_ played: Tutor.Engine.Played, answerWanted: Bool, gen: Int)
        /// An answer they cut in on was left without a reply: it's finished as it stands
        /// (`words` showing), so it clears later like any other.
        func answerLeft(words: Int)
        /// A lesson has started.
        func lessonStarted()
        /// The lesson has ended.
        func lessonEnded()
        /// Lets them pick files or folders for this conversation (a MATERIAL offer).
        func chooseFiles()
    }

    /// The shell's cheap wake-up signals while a lesson step is armed: it reports clicks
    /// (`stepClicked`), the pointer resting on a HOVER (`hoverSample`) and keys
    /// (`woke(.key)`) to the engine. Whether the screen has really moved on is the
    /// engine's to tell (`Tutor.Watch`), from a look the shell grabs (`ScreenSource.look`).
    public protocol LessonWatch: AnyObject {
        func watch(_ step: Walkthrough.Step)
        func stopWatching()
        /// A click while the next step is being worked out means they've moved on.
        func watchForActing(_ acted: @escaping () -> Void)
        func stopActWatch()
    }

    // MARK: Keys

    /// The typing key (a tap of right ⌥ on the Mac by default). Escape stays the
    /// shell's own business: it reaches the engine as an event.
    public protocol Hotkey: AnyObject {
        var onTap: (() -> Void)? { get set }
        func start()
        func stop()
    }
}

public extension Shell.Overlay {
    /// A shell without its own acknowledgement just clears the step.
    func stepTaken() { clearSteps() }
    /// A shell that doesn't name the move on its labels draws it as a click target.
    func drawTarget(_ p: CGPoint, radius: CGFloat, label: String?, snapped: CGRect?, verb: String, on screen: ScreenID, delay: TimeInterval) {
        drawTarget(p, radius: radius, label: label, snapped: snapped, hover: false, on: screen, delay: delay)
    }
}

public extension Notification.Name {
    /// Claude started a tool (a web search, reading a file): the wait is a lookup, worth
    /// saying so. The object is the tool's name.
    static let naviLookingUp = Notification.Name("NaviLookingUp")
    /// Where the wait for an answer has got to: the object is a `Shell.Waiting`.
    /// Posted from whatever thread the backend reads on.
    static let naviWaiting = Notification.Name("NaviWaiting")
}

public extension Shell {
    /// What Claude has said, before its first words, about what it's doing. Claude
    /// doesn't share what it's thinking, only that it is and roughly how much.
    enum Waiting: Equatable {
        /// The question has gone; Claude is reading the screenshot and the prompt.
        case sent
        /// Claude is thinking: a running estimate of its thinking so far, in tokens.
        case thinking(tokens: Int)
    }
}

public extension Shell.UIReader {
    /// A shell that can't read the screen leaves it to Claude.
    func screenShows(_ words: String, on screen: ScreenID) async -> Bool? { nil }
}

public extension Shell.Caption {
    /// A shell without links just doesn't offer them.
    func link(_ title: String, action: @escaping () -> Void) {}
    func endLink() {}
}

public extension Shell.Actions {
    func keep(_ k: Keep, done: @escaping (String?, String?) -> Void) { done(nil, "not available here") }
    /// Puts away an offer still waiting for an answer (a new turn has started).
    func cancelOffer() {}
}

public extension Shell.Overlay {
    /// "Show me": a shell without a ghost pointer draws the motion as an arrow.
    func drawDemo(_ points: [CGPoint], label: String?, on screen: ScreenID, delay: TimeInterval) {
        drawShape(.arrow, points, label: label, on: screen, delay: delay)
    }
}

/// A shell that can't read menus yet checks nothing: replies are shown as Claude wrote them.
public extension Shell.UIReader {
    func menus(for app: Shell.AppInfo?) async -> [MenuKeys.Item]? { nil }
    func menuItem(_ path: [String], depth: Int, app: Shell.AppInfo?) async -> Shell.MenuSpot? { nil }
    func listItem(_ item: String, near control: CGRect, on screen: ScreenID, app: Shell.AppInfo?) async -> Shell.MenuSpot? { nil }
    func textLine(_ words: String, near box: CGRect, on screen: ScreenID) async -> CGRect? { nil }
    func textLines(across box: CGRect, on screen: ScreenID) async -> [CGRect] { [] }
}

/// A shell that can't grab a look never finds the screen moved on.
public extension Shell.ScreenSource {
    func look(at screen: ScreenID, longEdge: Int) async -> Shell.Look? { nil }
}
public extension Shell.Screenshot {
    func look(longEdge: Int) -> Shell.Look? { nil }
}
/// A shell that can't list windows never finds a dialog over the step.
public extension Shell.UIReader {
    func windowOver(_ p: CGPoint) -> Tutor.ScreenWindow? { nil }
    func showing(_ pid: Int32, on screen: ScreenID) -> Bool? { nil }
}

/// A caption that doesn't know about menu walks just carries on as it was.
public extension Shell.Caption {
    func followMenus(_ on: Bool) {}
    func stepOver(done: String?) {}
    func pin(to ring: CGRect?) {}
}

public extension Shell.Host {
    func lessonStarted() {}
}

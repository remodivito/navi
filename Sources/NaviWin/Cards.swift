import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// A panel at a fixed place: the type bar, the topic pill.
/// The main thread fills in what it shows; the render thread fades and draws it.
class FixedPanel: PanelView {
    var frame = CGRect.zero
    var opacity = Eased(0)
    var rise = Eased(0)                     // points below its place, as it opens
    var owl: Owl.Frame?

    func advance(to now: Double, scene: Scene) {}
    func shows(on d: Display, at now: Double) -> Bool { opacity.value(now) > 0.001 && d.points.intersects(frame) }
    func draw(with pen: Pen, at now: Double) {}
}

// MARK: The type bar

final class TypeBarView: FixedPanel {
    var text = "", cursor = 0
    var placeholder = ""
    var topic: String?
    var topicChip = CGRect.zero             // relative to the bar's top-left, y down
    var markTitle = " Mark"
    var marked = false
    var markButton = CGRect.zero            // relative to the bar's top-left, y down
    var clipButton = CGRect.zero            // the paperclip; relative, y down
    var closeButton = CGRect.zero           // the ×, at the right end; relative, y down
    var closeHover = false
    /// Drawing marks: the Mark button reads Done (it stops drawing and keeps the marks).
    var drawing = false
    /// Up, but not taking keys (they went to another app): no caret, a quieter pane.
    var paused = false
    /// Files are being dragged over it: it says what dropping does.
    var dropHint = false

    override func draw(with pen: Pen, at now: Double) {
        let o = opacity.value(now)
        guard o > 0.001 else { return }
        let f = frame.offsetBy(dx: 0, dy: -rise.value(now))
        Ink.pane(f, radius: 20, opacity: o, glow: nil, pen: pen)
        if dropHint {
            // Lamp amber, as the caption's kicker: it's Navi saying what will happen.
            let amber = Colour(rgb: [1, 0.84, 0.59])
            Ink.box(f.insetBy(dx: 4, dy: 4), radius: 16, fill: Colour(rgb: [0.08, 0.08, 0.08]), fillAlpha: 0.985 * o,
                    stroke: amber, strokeAlpha: 0.75 * o, width: 1.5, pen: pen)
            let words = "Drop to add to this conversation"
            let s = Ink.measure(words, size: 16, weight: 500)
            Ink.text(words, at: CGPoint(x: f.midX - Double(s.width) / 2, y: f.midY + Double(s.height) / 2), size: 16, weight: 500,
                     colour: amber, alpha: o, pen: pen)
            return
        }
        if let owl { Ink.owl(owl, at: CGPoint(x: f.minX + 12 + 4, y: f.midY + 11), pixel: 2, alpha: o, pen: pen) }
        let fieldX = f.minX + 52, fieldTop = f.midY + 12
        let right = f.minX + (topic == nil ? clipButton.minX : topicChip.minX) - 8
        let room = right - fieldX - 8
        if text.isEmpty {
            let shown = paused ? "Click here or tap the key to type" : placeholder
            Ink.text(shown, at: CGPoint(x: fieldX, y: fieldTop), size: 18, weight: 400, colour: Ink.warmWhite, alpha: 0.36 * o, pen: pen)
        } else {
            // One line that scrolls: keep the caret in view.
            let caretX = Double(Ink.measure(String(text.prefix(cursor)) + "|", size: 18, weight: 400).width - Ink.measure("|", size: 18, weight: 400).width)
            let shift = max(0, caretX - room)
            let (x, y) = pen.px(CGPoint(x: fieldX, y: fieldTop))
            let k = Float(pen.k)
            nw_clip_push(pen.surface, x, y - 4 * k, Float(room + 2) * k, 32 * k)
            Ink.text(text, at: CGPoint(x: fieldX - shift, y: fieldTop), size: 18, weight: 400, colour: Ink.warmWhite, alpha: o, pen: pen)
            nw_clip_pop(pen.surface)
        }
        if !paused, (now * 2).truncatingRemainder(dividingBy: 2) < 1.2 {
            let caretX = text.isEmpty ? 0 : min(room, Double(Ink.measure(String(text.prefix(cursor)) + "|", size: 18, weight: 400).width - Ink.measure("|", size: 18, weight: 400).width))
            Ink.box(CGRect(x: fieldX + caretX, y: fieldTop - 23, width: 1.5, height: 22), radius: 0, fill: Ink.warmWhite, fillAlpha: o,
                    stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
        }
        if let topic {
            let r = CGRect(x: f.minX + topicChip.minX, y: f.maxY - topicChip.maxY, width: topicChip.width, height: topicChip.height)
            Ink.box(r, radius: 13, fill: Ink.white, fillAlpha: 0.05 * o, stroke: Ink.white, strokeAlpha: 0.16 * o, width: 1, pen: pen)
            let label = topic + "  ×"
            let s = Ink.measure(label, size: 12.5)
            Ink.text(label, at: CGPoint(x: r.minX + 12, y: r.midY + s.height / 2), size: 12.5, colour: Ink.white, alpha: 0.72 * o,
                     wrap: Double(r.width) - 20, pen: pen)
        }
        // The paperclip: files for this conversation.
        let clip = CGRect(x: f.minX + clipButton.minX, y: f.maxY - clipButton.maxY, width: clipButton.width, height: clipButton.height)
        pen.polyline(Self.paperclip(at: CGPoint(x: clip.midX, y: clip.midY)), width: 1.5, Pen.nw(Ink.warmWhite, 0.6 * o))
        // The Mark button: a squiggle and its word; in the marks' lavender once there are marks.
        let b = CGRect(x: f.minX + markButton.minX, y: f.maxY - markButton.maxY, width: markButton.width, height: markButton.height)
        let lavender = Tokens.shared.colours.userInk
        let lit = marked || drawing
        Ink.box(b, radius: 13, fill: lit ? lavender : nil, fillAlpha: 0.16 * o, stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
        let words = Ink.measure(markTitle, size: 12.5)
        let left = b.midX - (Double(words.width) + 16) / 2
        // A squiggle beside "Mark"; a tick beside "Done" while they draw.
        let glyph: [CGPoint] = drawing
            ? [CGPoint(x: left + 1, y: Double(b.midY)), CGPoint(x: left + 4.5, y: Double(b.midY) - 3.5), CGPoint(x: left + 11, y: Double(b.midY) + 4)]
            : (0...12).map { i -> CGPoint in
                let t = Double(i) / 12
                return CGPoint(x: left + t * 12, y: Double(b.midY) + 3 * sin(t * 2 * .pi * 1.5))
            }
        pen.polyline(glyph, width: 1.6, Pen.nw(lit ? lavender : Ink.warmWhite, (lit ? 1 : 0.6) * o))
        Ink.text(markTitle, at: CGPoint(x: left + 14, y: b.midY + words.height / 2), size: 12.5,
                 colour: lit ? Colour(rgb: [0.97, 0.78, 0.89]) : Ink.warmWhite, alpha: (lit ? 1 : 0.6) * o, pen: pen)
        // ↩, then the ×: what Esc does, by mouse, without taking the keys from the app in front.
        let ret = Ink.measure("↩", size: 13)
        let x = CGRect(x: f.minX + closeButton.minX, y: f.maxY - closeButton.maxY, width: closeButton.width, height: closeButton.height)
        Ink.text("↩", at: CGPoint(x: x.minX - 6 - 10 - ret.width / 2, y: f.midY + ret.height / 2), size: 13, colour: Ink.white, alpha: 0.3 * o, pen: pen)
        if closeHover {
            Ink.box(x, radius: Double(x.width) / 2, fill: Ink.white, fillAlpha: 0.12 * o, stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
        }
        let arm = 3.8, c = CGPoint(x: x.midX, y: x.midY), a = (closeHover ? 0.95 : 0.45) * o
        pen.polyline([CGPoint(x: c.x - arm, y: c.y - arm), CGPoint(x: c.x + arm, y: c.y + arm)], width: 1.6, Pen.nw(Ink.warmWhite, a))
        pen.polyline([CGPoint(x: c.x - arm, y: c.y + arm), CGPoint(x: c.x + arm, y: c.y - arm)], width: 1.6, Pen.nw(Ink.warmWhite, a))
    }

    /// A paperclip about 16 tall, centred on `c` (y up): the inner loop, then the outer one.
    static func paperclip(at c: CGPoint) -> [CGPoint] {
        func arc(_ x: Double, _ y: Double, _ r: Double, from a: Double, to b: Double) -> [CGPoint] {
            (0...8).map { i in
                let t = a + (b - a) * Double(i) / 8
                return CGPoint(x: c.x + x + r * cos(t), y: c.y + y + r * sin(t))
            }
        }
        return [CGPoint(x: c.x + 1.5, y: c.y - 2)]
            + arc(0, 3, 1.5, from: 0, to: .pi)                 // up the inner side, over the top
            + arc(0.75, -4, 2.25, from: .pi, to: 2 * .pi)      // down, round the bottom
            + arc(0, 5, 3, from: 0, to: .pi)                   // up the outside, over the top
            + [CGPoint(x: c.x - 3, y: c.y + 1)]
    }
}

/// Typing to Navi: 640 × 60, centred on the pointer's display, 140 pt above its
/// bottom. It takes the keys without bringing Navi forward (KeyInput).
final class WinTypeBar {
    private let renderer: Renderer
    let view = TypeBarView()
    private let keys = KeyInput()
    private var tick: Timer?
    private let chipArea = HitArea()
    private let markArea = HitArea()
    private let clipArea = HitArea()
    private let closeArea = HitArea()
    /// Drawing marks now: the Mark button reads Done.
    private var drawing = false
    /// Over the whole bar while marking, so a stroke can't start on it.
    private let barArea = HitArea()
    private var topic: String?
    private var app: String?
    private var marks: [Mark] = []
    var onMark: (() -> Void)?
    /// The paperclip: pick files for this conversation.
    var onAttach: (() -> Void)?
    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    /// An empty Enter with nothing marked: the bar just goes (Esc is `onCancel`, which stops everything).
    var onDismiss: (() -> Void)?
    var onClearTopic: (() -> Void)?
    /// Files dropped on the bar or pasted into it.
    var onFiles: (([String]) -> Void)?
    private(set) var isOpen = false
    /// Up, but the keys are the user's app's (decision 11).
    private(set) var paused = false

    /// They went to another app: the bar stays up with what's typed, and stops taking keys.
    func pauseKeys() {
        guard isOpen, !paused else { return }
        paused = true
        keys.close()
        change { $0.paused = true }
        trace("Type bar: up, keys back with the app.")
    }

    /// A tap of the typing key, or a click on the bar: it takes the keys again, text kept.
    func resumeKeys() {
        guard isOpen, paused else { return }
        paused = false
        let text = keys.string
        keys.open(with: text)
        change { $0.paused = false; $0.text = text; $0.cursor = text.count }
        trace("Type bar: taking the keys again.")
    }

    init(renderer: Renderer = .shared) {
        self.renderer = renderer
        renderer.scene.lock.lock()
        renderer.scene.panels.append(view)
        renderer.scene.lock.unlock()
        keys.onEvent = { [weak self] e in self?.key(e) }
        keys.onPasteFiles = { [weak self] paths in self?.onFiles?(paths) }
        barArea.onDrop = { [weak self] paths in self?.onFiles?(paths) }
        barArea.onDragging = { [weak self] on in self?.change { $0.dropHint = on } }
        clipArea.onClick = { [weak self] in self?.onAttach?() }
        // ×: what Esc does, by mouse. The click is Navi's own, so the app in front keeps the keys.
        closeArea.onClick = { [weak self] in
            guard let self, self.isOpen else { return }
            self.close()
            self.onCancel?()
        }
        barArea.onClick = { [weak self] in self?.resumeKeys() }
        markArea.onClick = { [weak self] in self?.onMark?() }
        chipArea.onClick = { [weak self] in
            guard let self else { return }
            self.onClearTopic?()
            self.change { $0.topic = nil }
            self.chipArea.remove()
        }
    }

    private func change(_ body: (TypeBarView) -> Void) {
        renderer.scene.lock.lock()
        body(view)
        renderer.scene.lock.unlock()
    }

    /// Takes keys first while marking (Esc, Ctrl+Z).
    var intercept: ((Int32, Bool) -> Bool)? {
        get { keys.intercept }
        set { keys.intercept = newValue }
    }

    /// The Mark button's word: Done while they draw (it stops drawing and keeps the marks), else Mark or a count of them.
    static func markTitle(marks: [Mark], drawing: Bool) -> String {
        drawing ? " Done" : marks.isEmpty ? " Mark" : marks.count == 1 ? " 1 \(marks[0].verb)" : " \(marks.count) marks"
    }

    /// Where the × sits: 22 square, 16 in from the bar's right end (the Mac's `closeButton`).
    static let closeButton = CGRect(x: 640 - 16 - 22, y: 19, width: 22, height: 22)

    /// The Mark button's word, and where it, the paperclip and the topic chip sit (from the right: ×, ↩, Mark, clip, topic).
    func layout(topic: String?, marks: [Mark]) -> (title: String, button: CGRect, clip: CGRect, chip: CGRect, room: Double) {
        let title = Self.markTitle(marks: marks, drawing: drawing)
        let bw = max(70, ceil(Double(Ink.measure(title, size: 12.5).width)) + 34)
        let button = CGRect(x: Double(Self.closeButton.minX) - 6 - 30 - bw, y: 17, width: bw, height: 26)
        let clip = CGRect(x: button.minX - 6 - 26, y: 17, width: 26, height: 26)
        var chip = CGRect.zero
        if let topic {
            let w = min(220, ceil(Double(Ink.measure(topic + "  ×", size: 12.5).width)) + 24)
            chip = CGRect(x: clip.minX - 8 - w, y: 17, width: w, height: 26)
        }
        let room = Double(topic == nil ? clip.minX : chip.minX) - 52 - 8 - 8
        return (title, button, clip, chip, room)
    }

    /// The topic chip, after files were added ("GIS coursework · 2 files"); nil takes it away.
    func setTopic(_ topic: String?) {
        self.topic = topic
        guard isOpen else { return }
        if topic == nil { chipArea.remove() }
        change { $0.topic = topic }
        setMarks(marks)
    }

    /// While they draw, the Mark button is the way to stop drawing and keep the marks.
    func setDrawing(_ on: Bool) {
        guard drawing != on else { return }
        drawing = on
        change { $0.drawing = on }
        if isOpen { setMarks(marks) }
    }

    /// The marks drawn so far: the button counts them, and the placeholder invites a question about them.
    func setMarks(_ marks: [Mark]) {
        self.marks = marks
        guard isOpen else { return }
        let l = layout(topic: topic, marks: marks)
        let placeholder = Greeting.pick(app: app, topic: topic, marked: !marks.isEmpty) { Double(Ink.measure($0, size: 18, weight: 400).width) <= l.room }
        change { v in
            v.markTitle = l.title
            v.marked = !marks.isEmpty
            v.markButton = l.button
            v.clipButton = l.clip
            v.topicChip = l.chip
            if v.text.isEmpty { v.placeholder = placeholder }
        }
        placeAreas()
    }

    /// The bar's click targets, on top of everything (Mark mode's layers included).
    func placeAreas(blockingBar: Bool = false) {
        let displays = renderer.displays
        renderer.scene.lock.lock()
        let frame = view.frame, button = view.markButton, clip = view.clipButton, chip = view.topicChip, hasTopic = view.topic != nil
        let close = view.closeButton
        renderer.scene.lock.unlock()
        // Over the whole bar: it takes dropped files, and while marking a stroke can't start on it.
        barArea.place(frame, displays: displays)
        _ = blockingBar
        func global(_ r: CGRect) -> CGRect { CGRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height) }
        markArea.place(global(button), displays: displays)
        clipArea.place(global(clip), displays: displays)
        closeArea.place(global(close).insetBy(dx: -3, dy: -3), displays: displays)
        if hasTopic { chipArea.place(global(chip), displays: displays) }
    }

    func open(topic: String?, app: String?, at pointer: CGPoint) {
        let displays = renderer.displays
        guard let d = Displays.display(at: pointer, in: displays) else { return }
        self.topic = topic
        self.app = app
        let work = d.workPoints
        let frame = CGRect(x: (work.midX - 320).rounded(), y: (work.minY + 140).rounded(), width: 640, height: 60)
        let l = layout(topic: topic, marks: [])
        let chip = l.chip
        let placeholder = Greeting.pick(app: app, topic: topic) { Double(Ink.measure($0, size: 18, weight: 400).width) <= l.room }
        let now = nw_now()
        keys.open()
        isOpen = true
        paused = false
        drawing = false
        change { v in
            v.frame = frame
            v.text = ""
            v.cursor = 0
            v.placeholder = placeholder
            v.topic = topic
            v.topicChip = chip
            v.markTitle = l.title
            v.marked = false
            v.markButton = l.button
            v.clipButton = l.clip
            v.closeButton = Self.closeButton
            v.closeHover = false
            v.drawing = false
            v.dropHint = false
            v.owl = Owl.frame(Owl.shared.mood, at: Date().timeIntervalSinceReferenceDate)
            v.rise = Eased(8)
            v.rise.go(0, over: Tokens.shared.motion.quick, now: now)
            // Fully there the moment it opens (as the Mac's, 2026-11-24): a question typed into a bar
            // that hadn't faded in yet would go unseen. Only its small rise is animated.
            v.opacity = Eased(1)
        }
        trace("Bar open at \(Int(frame.minX)),\(Int(frame.minY)) on a \(Int(d.points.width))×\(Int(d.points.height)) screen.")
        marks = []
        placeAreas()
        tick = Timer.scheduledTimer(withTimeInterval: 1.0 / 20, repeats: true) { [weak self] _ in
            guard let self else { return }
            let p = WinScreens().pointerLocation()
            self.change { v in
                v.owl = Owl.frame(Owl.shared.mood, at: Date().timeIntervalSinceReferenceDate)
                let f = v.frame, c = v.closeButton
                v.closeHover = CGRect(x: f.minX + c.minX, y: f.maxY - c.maxY, width: c.width, height: c.height).insetBy(dx: -3, dy: -3).contains(p)
            }
        }
    }

    /// Closing is instant, as on the Mac.
    func close() {
        guard isOpen else { return }
        isOpen = false
        paused = false
        change { $0.paused = false }
        keys.close()
        tick?.invalidate()
        chipArea.remove()
        markArea.remove()
        clipArea.remove()
        closeArea.remove()
        barArea.remove()
        change { $0.dropHint = false }
        change { $0.opacity = Eased(0) }
    }

    private func key(_ e: KeyInput.Event) {
        switch e {
        case .submit:
            let text = keys.string.trimmingCharacters(in: .whitespacesAndNewlines)
            let marked = !marks.isEmpty
            close()
            // An empty Enter with marks waiting asks about the marks.
            if text.isEmpty && !marked { (onDismiss ?? onCancel)?() } else { onSubmit?(text) }
        case .cancel:
            close()
            onCancel?()
        default:
            change { v in v.text = keys.string; v.cursor = keys.cursor }
        }
    }
}

// MARK: The topic pill

final class TopicPillView: FixedPanel {
    var name = ""

    override func draw(with pen: Pen, at now: Double) {
        let o = opacity.value(now)
        guard o > 0.001 else { return }
        let f = frame
        Ink.pane(f, radius: 14, opacity: o, glow: nil, pen: pen)
        if let owl { Ink.owl(owl, at: CGPoint(x: f.minX + 9, y: f.maxY - 6), pixel: 1.5, alpha: o, pen: pen) }
        let s = Ink.measure(name, size: 12.5)
        Ink.text(name, at: CGPoint(x: f.minX + 32, y: f.midY + s.height / 2), size: 12.5, colour: Ink.white, alpha: 0.82 * o, pen: pen)
        let x = Ink.measure("×", size: 14)
        Ink.text("×", at: CGPoint(x: f.maxX - 8 - 10 - x.width / 2, y: f.midY + x.height / 2), size: 14, colour: Ink.white, alpha: 0.5 * o, pen: pen)
    }
}

/// The pill naming the current topic (Shell.TopicPill): 28 tall, centred 8 pt
/// under the top of the screen; clicking the name opens typing, × clears it.
final class WinTopicPill: Shell.TopicPill {
    private let renderer: Renderer
    let view = TopicPillView()
    private let nameArea = HitArea(), closeArea = HitArea()
    var onOpenTyping: (() -> Void)?
    var onClear: (() -> Void)?
    private(set) var isShown = false

    init(renderer: Renderer = .shared) {
        self.renderer = renderer
        renderer.scene.lock.lock()
        renderer.scene.panels.append(view)
        renderer.scene.lock.unlock()
        nameArea.onClick = { [weak self] in self?.onOpenTyping?() }
        closeArea.onClick = { [weak self] in self?.onClear?(); self?.hide() }
    }

    func show(_ topic: String, on screen: ScreenID) {
        let displays = renderer.displays
        guard let d = displays.first(where: { $0.id == screen }) ?? displays.first else { return }
        let w = 32 + min(280, ceil(Double(Ink.measure(topic, size: 12.5).width)) + 4) + 30
        let frame = CGRect(x: (d.workPoints.midX - w / 2).rounded(), y: (d.workPoints.maxY - 8 - 28).rounded(), width: w, height: 28)
        renderer.scene.lock.lock()
        view.frame = frame
        view.name = topic
        view.owl = Owl.frame(Owl.shared.mood, at: Date().timeIntervalSinceReferenceDate)
        view.opacity.go(1, over: Tokens.shared.motion.base, now: nw_now())
        renderer.scene.lock.unlock()
        isShown = true
        nameArea.place(CGRect(x: frame.minX, y: frame.minY, width: frame.width - 30, height: 28), displays: displays)
        closeArea.place(CGRect(x: frame.maxX - 30, y: frame.minY, width: 30, height: 28), displays: displays)
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        nameArea.remove()
        closeArea.remove()
        renderer.scene.lock.lock()
        view.opacity.go(0, over: Tokens.shared.motion.base, now: nw_now())
        renderer.scene.lock.unlock()
    }
}

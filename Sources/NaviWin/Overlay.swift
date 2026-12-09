import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// The marks layer (Shell.Overlay) on Windows: builds timed scene items that
/// match the Mac's OverlayView layer for layer (sizes, dashes, timings), and the
/// render thread draws them. Main thread only.
///
/// The engine sets each mark's stroke time (`setStrokeTime`) from the light's
/// pace; without one, the overlay asks the light itself.
final class WinOverlay: Shell.Overlay {
    private let renderer: Renderer
    private let light: WinLight?
    private var ink: [ScreenID: Colour] = [:]
    private var letters: [ScreenID: [Character: Colour]] = [:]
    /// Labels and written lines on screen, for placing new ones clear of them.
    private var labelRects: [CGRect] = []
    /// How long the next stroke takes, per display, as the engine sets it (the light's pace).
    private var strokeTimes: [ScreenID: TimeInterval] = [:]
    private var currentScreen: ScreenID = 0

    init(renderer: Renderer = .shared, light: WinLight?) {
        self.renderer = renderer
        self.light = light
    }

    private var scene: Scene { renderer.scene }
    private var sketchy: Bool { Settings.shared.sketch }
    private func inkFor(_ screen: ScreenID) -> Colour { ink[screen] ?? Tokens.shared.colours.ink }
    private func display(_ screen: ScreenID) -> Display? { renderer.displays.first { $0.id == screen } }

    private func strokeTime(_ pts: [CGPoint]) -> Double { strokeTimes[currentScreen] ?? light?.traceTime(pts) ?? 0.5 }

    func setStrokeTime(_ seconds: TimeInterval, on screen: ScreenID) { strokeTimes[screen] = seconds }

    private func add(_ group: Scene.Mark.Group, on screen: ScreenID, delay: TimeInterval, areas: [CGRect],
                     written: (CGPoint, String, CGRect)? = nil, _ items: [Scene.Item]) {
        var m = Scene.Mark(group: group, screen: screen, areas: areas, born: nw_now() + delay, items: items)
        if let written { m.written = (written.0, written.1, written.2) }
        scene.lock.lock()
        scene.add(m)
        scene.lock.unlock()
    }

    // MARK: Building blocks

    private func outline(_ r: CGRect, ink c: Colour) -> Scene.Item {
        .box(rect: r.insetBy(dx: -4, dy: -4), radius: 7, fill: c, fillAlpha: Tokens.shared.line.fillAlpha,
             stroke: c, strokeAlpha: 1, width: Tokens.shared.line.fine, at: 0, fade: 0.25)
    }

    /// A dot (Ø13, white rim) and a soft halo round it that breathes, like a click target's ring.
    private func pulse(_ p: CGPoint, ring r: Double, ink c: Colour) -> [Scene.Item] {
        let line = Tokens.shared.line, s = Motion.reduce ? 1 : line.breathScale
        return [.target(rect: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r), corner: r, colour: c, hover: false, filled: false,
                        sx: s, sy: s, period: line.breathPeriod, at: 0),
                .dot(centre: p, radius: 6.5, colour: c, rim: 2, at: 0, fade: 0.2)]
    }

    private func bounds(_ pts: [CGPoint], width: Double) -> CGRect {
        let xs = pts.map(\.x), ys = pts.map(\.y)
        guard let x0 = xs.min(), let x1 = xs.max(), let y0 = ys.min(), let y1 = ys.max() else { return .null }
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0).insetBy(dx: -width, dy: -width)
    }

    /// A label whose top-left is `p`, moved off other labels (below, above, twice below…).
    private func label(_ text: String, at p: CGPoint, on screen: ScreenID, ink c: Colour) -> (Scene.Item, CGRect)? {
        guard let d = display(screen) else { return nil }
        let size = Labels.size(text)
        func place(_ y: Double) -> CGRect {
            let f = d.points.insetBy(dx: 8, dy: 8)
            return CGRect(x: min(max(p.x, f.minX), f.maxX - size.width), y: min(max(y - size.height, f.minY), f.maxY - size.height),
                          width: size.width, height: size.height)
        }
        var frame = place(p.y)
        for i in 1...8 where labelRects.contains(where: { $0.insetBy(dx: -3, dy: -3).intersects(frame) }) {
            let dy = (size.height + 6) * Double((i + 1) / 2) * (i % 2 == 1 ? -1 : 1)
            frame = place(p.y + dy)
        }
        labelRects.append(frame)
        return (.label(text: text, frame: frame, ink: c, at: 0, fade: Tokens.shared.motion.base), frame)
    }

    /// What labels keep clear of besides each other (the caption's pane), in global points.
    var keepClear: (() -> [CGRect])?

    /// A label beside its mark, never on it (`LabelPlace`); none when no side has room.
    private func label(_ text: String, beside mark: CGRect, prefer: [LabelPlace.Side], on screen: ScreenID, ink c: Colour) -> (Scene.Item, CGRect)? {
        guard let d = display(screen),
              let frame = LabelPlace.place(Labels.size(text), beside: mark, in: d.points, avoid: labelRects + (keepClear?() ?? []), prefer: prefer)
        else { return nil }
        labelRects.append(frame)
        return (.label(text: text, frame: frame, ink: c, at: 0, fade: Tokens.shared.motion.base), frame)
    }

    // MARK: Shell.Overlay

    func drawPoint(_ p: CGPoint, label text: String?, snapped: CGRect?, on screen: ScreenID, delay: TimeInterval) {
        let c = inkFor(screen)
        var items: [Scene.Item] = []
        if let snapped { items.append(outline(snapped, ink: c)) }
        items += pulse(p, ring: 22, ink: c)
        var areas: [CGRect] = []
        if let text {
            var mark = CGRect(x: p.x - 22, y: p.y - 22, width: 44, height: 44).insetBy(dx: -6, dy: -6)
            if let snapped { mark = mark.union(snapped.insetBy(dx: -6, dy: -6)) }
            if let (l, f) = label(text, beside: mark, prefer: [.right, .below], on: screen, ink: c) { items.append(l); areas.append(f) }
        }
        add(.drawing, on: screen, delay: delay, areas: areas, items)
    }

    func drawTarget(_ p: CGPoint, radius r: CGFloat, label text: String?, snapped: CGRect?, hover: Bool, on screen: ScreenID, delay: TimeInterval) {
        drawTarget(p, radius: r, label: text, snapped: snapped, hover: hover, verb: nil, on: screen, delay: delay)
    }

    /// A target whose move isn't a plain click, named on its label ("Double-click: UK cities", "Point at: Panels").
    func drawTarget(_ p: CGPoint, radius r: CGFloat, label text: String?, snapped: CGRect?, verb: String, on screen: ScreenID, delay: TimeInterval) {
        drawTarget(p, radius: r, label: text, snapped: snapped, hover: false, verb: verb, on: screen, delay: delay)
    }

    private func drawTarget(_ p: CGPoint, radius r: CGFloat, label text: String?, snapped: CGRect?, hover: Bool, verb: String?,
                            on screen: ScreenID, delay: TimeInterval) {
        let c = inkFor(screen), line = Tokens.shared.line
        // The ring hugs the control when there is one, else a circle round the point.
        let shape = snapped.map { $0.insetBy(dx: -4, dy: -4) } ?? CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r)
        let corner = snapped == nil ? r : min(10, shape.height / 2)
        // A control grows 8 points each side as it breathes; a circle by the token's scale.
        let calm = Motion.reduce
        let sx = calm ? 1 : snapped == nil ? line.breathScale : 1 + 16 / shape.width
        let sy = calm ? 1 : snapped == nil ? line.breathScale : 1 + 16 / shape.height
        var items: [Scene.Item] = [.target(rect: shape, corner: corner, colour: c, hover: hover, sx: sx, sy: sy, period: line.breathPeriod, at: 0)]
        let grown = CGSize(width: shape.width * (sx - 1) / 2, height: shape.height * (sy - 1) / 2)
        var areas = [shape.insetBy(dx: -grown.width - line.fine, dy: -grown.height - line.fine)]
        // The label stays clear of the ring at its widest breath.
        let words = "\(verb ?? (hover ? "Hover" : "Click")): \(text ?? "here")"
        let mark = shape.insetBy(dx: -max(8, grown.width), dy: -max(8, grown.height))
        if let d = display(screen),
           let (l, f) = label(words, beside: mark, prefer: LabelPlace.targetSides(Labels.size(words), beside: mark, in: d.points), on: screen, ink: c) {
            items.append(l); areas.append(f)
        }
        add(.step, on: screen, delay: delay, areas: areas, items)
    }

    /// A ring drawn as a circle closes in on the control found under it after all, the
    /// same shape `drawTarget` gives a snapped ring; only when the control sits inside the
    /// circle, so the label already placed beside it stays clear.
    func tightenTarget(to outline: CGRect, on screen: ScreenID) {
        let shape = outline.insetBy(dx: -4, dy: -4)
        let corner = min(10, shape.height / 2)
        let calm = Motion.reduce
        let sx = calm ? 1 : min(1.6, 1 + 16 / max(1, shape.width)), sy = calm ? 1 : min(1.6, 1 + 16 / max(1, shape.height))
        let now = nw_now()
        scene.lock.lock()
        scene.update(where: { $0.group == .step && $0.screen == screen && $0.fadeAt == nil && $0.takenAt == nil }) { m in
            for i in m.items.indices {
                guard case let .target(rect, was, colour, hover, filled, _, _, period, at, .none) = m.items[i], rect.contains(shape) else { continue }
                m.items[i] = .target(rect: shape, corner: corner, colour: colour, hover: hover, filled: filled, sx: sx, sy: sy, period: period, at: at,
                                     morph: Scene.Morph(from: rect, corner: was, at: max(0, now - m.born)))
            }
        }
        scene.lock.unlock()
    }

    /// A line of text gets a highlighter band swept along it; anything bigger is lifted under a
    /// faint tint with an edge drawn in and a slowly breathing glow. The light roams inside.
    func drawHighlight(_ r: CGRect, label text: String?, on screen: ScreenID, delay: TimeInterval) {
        currentScreen = screen
        let c = inkFor(screen), line = Tokens.shared.line
        var items: [Scene.Item]
        var area: CGRect
        if Tutor.highlightIsLine(r) {
            area = r.insetBy(dx: -4, dy: -2)
            // Warm yellow, unless the thing highlighted has an explanation colour.
            let band = ink[screen] == nil ? Tokens.shared.colours.marker : Colour(rgb: [c.components.r, c.components.g, c.components.b], alpha: 0.32)
            items = [.band(rect: area, radius: 5, colour: band, alpha: 1, at: 0, draw: strokeTime([CGPoint(x: area.minX, y: area.midY), CGPoint(x: area.maxX, y: area.midY)]))]
        } else {
            area = r.insetBy(dx: -6, dy: -6)
            // Drawn from the bottom-left, round the way the light traces it (Overlay.corners).
            let ring = Array(Self.roundedRect(area, radius: min(12, area.height / 2)).dropLast())
            let edge = Array(ring[(ring.count - 1)...] + ring[..<(ring.count - 1)]) + [ring[ring.count - 1]]
            let time = strokeTime(Overlay.corners(r))
            items = [
                .box(rect: area, radius: min(12, area.height / 2), fill: c, fillAlpha: line.fillAlpha, stroke: nil, strokeAlpha: 0, width: 0,
                     at: 0.6 * time, fade: Tokens.shared.motion.base),
                .edge(points: edge, colour: c, at: 0, draw: time, period: Motion.reduce ? 0 : line.breathPeriod * 2),
            ]
        }
        var areas = [area.insetBy(dx: -2, dy: -2)]
        // Above the box, outside its glowing edge, never on it (a thin row's text is right there).
        if let text, let (l, f) = label(text, beside: r.insetBy(dx: -8, dy: -8), prefer: [.above, .below], on: screen, ink: c) { items.append(l); areas.append(f) }
        add(.highlight, on: screen, delay: delay, areas: areas, items)
    }

    /// "Show me": a ghost pointer presses at the first point, glides to the last and lets go,
    /// three times (once with animation effects off), over a dotted trail. Nothing is clicked.
    func drawDemo(_ points: [CGPoint], label text: String?, on screen: ScreenID, delay: TimeInterval) {
        guard points.count > 1 else { return }
        let c = inkFor(screen)
        let times = Motion.reduce ? 1 : 3
        var items: [Scene.Item] = [.ghost(points: points, colour: c, at: 0, times: times)]
        var areas = [bounds(points, width: 14)]
        if let text, let (l, f) = label(text, beside: bounds(points, width: 16), prefer: [.right, .above], on: screen, ink: c) { items.append(l); areas.append(f) }
        add(.drawing, on: screen, delay: delay, areas: areas, items)
    }

    func drawShape(_ kind: ShapeKind, _ points: [CGPoint], label text: String?, on screen: ScreenID, delay: TimeInterval) {
        currentScreen = screen
        guard !points.isEmpty, kind != .circle || points.count >= 2 else { return }
        let c = inkFor(screen), line = Tokens.shared.line
        // A ring round a thin thing (a row of text) is drawn steady, with no wobble or echo.
        let sketchy = self.sketchy && !Sketch.isThinRing(kind, points)
        let path = Sketch.polyline(kind, points, sketchy: sketchy)
        let seed = Sketch.seed(points)
        let time = strokeTime(path)
        var items: [Scene.Item] = []
        var drawn: [CGPoint]
        if sketchy {
            drawn = Sketch.jitter(path, seed: seed)
            items.append(.stroke(points: drawn, width: line.mark, colour: c, alpha: 1, at: 0, draw: time, eased: false, lift: true))
            items.append(.stroke(points: Sketch.jitter(path, seed: seed + 7, amount: 2.2), width: line.echo, colour: c,
                                 alpha: line.echoAlpha, at: 0.05, draw: time, eased: false, lift: true))
        } else {
            drawn = path
            items.append(.stroke(points: path, width: line.mark, colour: c, alpha: 1, at: 0, draw: time, eased: false, lift: true))
        }
        if kind == .arrow, points.count >= 2 {
            let a = points[points.count - 2], b = points[points.count - 1]
            let angle = atan2(b.y - a.y, b.x - a.x), len = 18.0, spread = Double.pi / 7
            let head = [CGPoint(x: b.x - len * cos(angle - spread), y: b.y - len * sin(angle - spread)), b,
                        CGPoint(x: b.x - len * cos(angle + spread), y: b.y - len * sin(angle + spread))]
            // As the Mac: it starts as the shaft ends, and takes a whole stroke time itself.
            items.append(.stroke(points: head, width: line.mark, colour: c, alpha: 1, at: 0.95 * time, draw: time, eased: false, lift: true))
            drawn += head
        }
        var areas = [bounds(drawn, width: line.mark)]
        if let text, let anchor = Self.labelAnchor(kind, points, rightEdge: display(screen)?.points.maxX ?? .greatestFiniteMagnitude),
           let (l, f) = label(text, at: anchor, on: screen, ink: c) { items.append(l); areas.append(f) }
        add(.drawing, on: screen, delay: delay, areas: areas, items)
    }

    /// Where a shape's label hangs: its top-left, in global points (the Mac's `labelAnchor`).
    /// A hugging ring's (three points) goes by the loop's own shape, not a radius: just below
    /// its right end; round a row of text, on the same row past the ring's end, where it covers
    /// no other line, when the screen (`rightEdge`) has room there.
    static func labelAnchor(_ kind: ShapeKind, _ p: [CGPoint], rightEdge: CGFloat) -> CGPoint? {
        if kind == .circle, let box = Sketch.ringBox(p) {
            let shape = Sketch.loopShape(halfWidth: box.width / 2, halfHeight: box.height / 2)
            if Sketch.isThinRing(kind, p), p[0].x + shape.a + 8 + 140 < rightEdge {
                return CGPoint(x: p[0].x + shape.a + 8, y: p[0].y + 10)
            }
            return CGPoint(x: p[0].x + shape.a * 0.6, y: p[0].y - shape.b - 10)
        }
        if kind == .circle, p.count >= 2 {
            let r = hypot(p[1].x - p[0].x, p[1].y - p[0].y)
            return CGPoint(x: p[0].x + r * 0.75, y: p[0].y - r * 0.75 - 8)
        }
        return p.last.map { CGPoint(x: $0.x + 12, y: $0.y - 12) }
    }

    func writeSpot(_ text: String, at p: CGPoint, on screen: ScreenID) -> CGPoint {
        let size = Handwriting.size(text)
        var top = p
        for _ in 0..<4 {
            let r = CGRect(x: top.x, y: top.y - size.height, width: size.width, height: size.height)
            guard let hit = labelRects.first(where: { $0.insetBy(dx: -4, dy: -4).intersects(r) }) else { break }
            top.y = hit.minY - 6
        }
        return top
    }

    /// Handwriting with its top-left at `p` (where `writeSpot` put it); `anchor` is
    /// where it was asked for, so the next step of the working can find it.
    /// `colours`: named parts of the line in their things' colours (UTF-16 ranges), over the letters'.
    func write(_ text: String, colours: [Shell.InkSpan], at p: CGPoint, anchor: CGPoint?, on screen: ScreenID, delay: TimeInterval) {
        currentScreen = screen
        guard let d = display(screen) else { return }
        let size = Handwriting.size(text)
        let f = d.points.insetBy(dx: 6, dy: 6)
        let origin = CGPoint(x: min(max(p.x, f.minX), f.maxX - size.width), y: min(max(p.y - size.height, f.minY), f.maxY - size.height))
        let frame = CGRect(origin: origin, size: CGSize(width: ceil(size.width) + 2, height: size.height))
        let time = strokeTime([CGPoint(x: p.x, y: p.y - 20), CGPoint(x: p.x + frame.width, y: p.y - 20)])
        labelRects.append(frame)
        add(.drawing, on: screen, delay: delay, areas: [frame], written: (anchor ?? p, text, frame),
            [.writing(text: text, frame: frame, colour: inkFor(screen), letters: letters[screen] ?? [:], spans: colours, at: 0, draw: time, fade: 0)])
    }

    /// The next step of a line of working already written within 24 pt of `p`, in place:
    /// terms that carry over slide to their new places, changed ones cross-fade,
    /// and terms that combine fold together (Formula.plan), over 0.85 s.
    func transformWrite(at p: CGPoint, to text: String, colours: [Shell.InkSpan], on screen: ScreenID) -> CGRect? {
        scene.lock.lock()
        let previous = scene.marks.last { $0.screen == screen && $0.fadeAt == nil && $0.written.map { hypot($0.anchor.x - p.x, $0.anchor.y - p.y) < 24 } == true }
        scene.lock.unlock()
        guard let old = previous?.written else { return nil }
        let size = Handwriting.size(text)
        let dur = Motion.reduce ? 0.15 : Tokens.shared.motion.formula.duration
        let frame = CGRect(x: old.frame.minX, y: old.frame.maxY - size.height, width: ceil(size.width) + 2, height: size.height)
        let pieces = Formula.pieces(from: old.text, to: text, letters: letters[screen] ?? [:], spans: colours, reduce: Motion.reduce)
        scene.lock.lock()
        // The old line goes at once: its terms are in the pieces now.
        scene.remove { $0.written?.frame == old.frame && $0.fadeAt == nil }
        scene.lock.unlock()
        labelRects.removeAll { $0 == old.frame }
        labelRects.append(frame)
        add(.drawing, on: screen, delay: 0, areas: [frame], written: (old.anchor, text, frame),
            [.formula(pieces: pieces, top: Double(frame.maxY), left: Double(frame.minX), colour: inkFor(screen), at: 0, duration: dur)])
        return frame
    }

    func writingWidth(_ text: String) -> CGFloat { ceil(Handwriting.size(text).width) + 2 }

    func setInk(_ c: Colour?, letters l: [Character: Colour], on screen: ScreenID) {
        ink[screen] = c
        letters[screen] = l
    }

    func clearSteps() {
        scene.lock.lock()
        scene.fade(where: { $0.group == .step }, at: nw_now())
        scene.lock.unlock()
    }

    /// The step was taken: its ring tightens as the tint flashes, then it's gone in under half
    /// a second. `clearAll` leaves it be, so a new turn starting at once doesn't cut it short.
    func stepTaken() {
        let now = nw_now()
        scene.lock.lock()
        scene.update(where: { $0.group == .step && $0.fadeAt == nil && $0.takenAt == nil }) { m in
            // A step drawn with a delay that hasn't appeared yet just goes.
            if m.born > now { m.fadeAt = now; m.fadeFor = 0.01 } else { m.takenAt = now }
        }
        scene.lock.unlock()
    }

    func fadeDrawings() {
        scene.lock.lock()
        scene.fade(where: { $0.group != .step }, at: nw_now())
        scene.lock.unlock()
        labelRects = []
    }

    func clearAll() {
        scene.lock.lock()
        scene.remove { $0.takenAt == nil }
        scene.lock.unlock()
        labelRects = []
    }

    func hasDrawings(on screen: ScreenID) -> Bool {
        scene.lock.lock()
        defer { scene.lock.unlock() }
        return scene.marks.contains { $0.screen == screen }
    }

    var hasDrawings: Bool {
        scene.lock.lock()
        defer { scene.lock.unlock() }
        return !scene.marks.isEmpty
    }

    /// As the Mac: labels, written lines, strokes, target rings and highlight
    /// edges, leaving out anything 80% of its display or more.
    var markAreas: [CGRect] {
        let displays = renderer.displays
        scene.lock.lock()
        let marks = scene.marks.filter { $0.fadeAt == nil }
        scene.lock.unlock()
        return marks.flatMap { m -> [CGRect] in
            guard let d = displays.first(where: { $0.id == m.screen }) else { return m.areas }
            return m.areas.filter { $0.width < d.points.width * 0.8 && $0.height < d.points.height * 0.8 }
        }
    }

    /// A rounded rectangle's outline, starting bottom-left, as points.
    static func roundedRect(_ r: CGRect, radius: Double) -> [CGPoint] {
        let rad = min(radius, r.width / 2, r.height / 2)
        var pts: [CGPoint] = []
        let corners = [(r.maxX - rad, r.minY + rad, -Double.pi / 2), (r.maxX - rad, r.maxY - rad, 0.0),
                       (r.minX + rad, r.maxY - rad, Double.pi / 2), (r.minX + rad, r.minY + rad, Double.pi)]
        for (cx, cy, start) in corners {
            for i in 0...8 {
                let a = start + Double(i) / 8 * .pi / 2
                pts.append(CGPoint(x: cx + rad * cos(a), y: cy + rad * sin(a)))
            }
        }
        pts.append(pts[0])
        return pts
    }
}

/// Windows' "Animation effects" setting, the twin of the Mac's Reduce Motion.
enum Motion {
    static var reduce: Bool {
        var on: WindowsBool = true
        _ = SystemParametersInfoW(UINT(SPI_GETCLIENTAREAANIMATION), 0, &on, 0)
        return !on.boolValue
    }
}

/// Mark labels: Figtree 12.5 semibold on an ink capsule.
enum Labels {
    static let fontSize = 12.5
    static let weight: Int32 = 600

    static func size(_ text: String) -> CGSize {
        let t = Array(text.utf16)
        var w: Float = 0, h: Float = 0
        _ = nw_text_measure(t, Int32(t.count), Fonts.interface, Float(fontSize), weight, 240, &w, &h)
        return CGSize(width: ceil(Double(w)) + 20, height: ceil(Double(h)) + 10)
    }

    static func draw(_ text: String, frame: CGRect, ink: Colour, alpha: Double, pen: Pen) {
        let v = ink.components
        let luma = 0.2126 * v.r + 0.7152 * v.g + 0.0722 * v.b
        let textColour = luma > 0.55 ? Tokens.shared.pane.fill : Pen.white
        // The capsule runs from ink lightened 18% at the top to ink at the bottom.
        let top = Colour(rgb: [v.r + (1 - v.r) * 0.18, v.g + (1 - v.g) * 0.18, v.b + (1 - v.b) * 0.18])
        let (x, y) = pen.px(CGPoint(x: frame.minX, y: frame.maxY))
        let k = Float(pen.k)
        let lift = Tokens.shared.lift
        nw_round_rect(pen.surface, x, y - Float(lift.offsetY) * k, Float(frame.width) * k, Float(frame.height) * k,
                      Float(min(frame.height / 2, 12)) * k, NWColor(r: 0, g: 0, b: 0, a: Float(lift.opacity * alpha * 0.6)), NWColor(), 0)
        nw_round_rect_gradient(pen.surface, x, y, Float(frame.width) * k, Float(frame.height) * k, Float(min(frame.height / 2, 12)) * k,
                               Pen.nw(top, alpha), Pen.nw(ink, alpha), NWColor(r: 1, g: 1, b: 1, a: Float(0.28 * alpha)), 0.5 * k)
        let t = Array(text.utf16)
        nw_text(pen.surface, t, Int32(t.count), Fonts.interface, Float(fontSize) * k, weight, x + 10 * k, y + 5 * k,
                240 * k, Pen.nw(textColour, alpha), NWColor(), 0)
    }
}

/// Handwriting: Patrick Hand 28 with a white halo, wiped on left to right.
enum Handwriting {
    static let fontSize = 28.0

    static func size(_ text: String) -> CGSize {
        let t = Array(text.utf16)
        var w: Float = 0, h: Float = 0
        _ = nw_text_measure(t, Int32(t.count), Fonts.hand, Float(fontSize), 400, 900, &w, &h)
        return CGSize(width: min(900, Double(w)), height: min(200, Double(h)))
    }

    /// Letters coloured only where they stand alone ("a" in "a + b", not in "cat").
    static func colouredLetters(_ text: String, _ letters: [Character: Colour]) -> [(offset: Int, colour: Colour)] {
        guard !letters.isEmpty else { return [] }
        let chars = Array(text)
        return chars.indices.compactMap { i in
            let ch = chars[i]
            guard ch.isLetter,
                  let colour = letters.first(where: { String($0.key).lowercased() == String(ch).lowercased() })?.value else { return nil }
            let before = i > 0 && chars[i - 1].isLetter, after = i + 1 < chars.count && chars[i + 1].isLetter
            return before || after ? nil : (i, colour)
        }
    }

    static func draw(_ text: String, frame: CGRect, colour: Colour, letters: [Character: Colour], spans: [Shell.InkSpan] = [],
                     reveal: Double, alpha: Double, pen: Pen) {
        let k = Float(pen.k)
        let (x, y) = pen.px(CGPoint(x: frame.minX, y: frame.maxY))
        if reveal < 1 { nw_clip_push(pen.surface, x - 4 * k, y - 4 * k, Float(frame.width * reveal) * k + 4 * k, Float(frame.height) * k + 8 * k) }
        // Drawn once with its halo and kept: a halo is the text drawn twelve times.
        let t = Array(text.utf16)
        nw_text_cached(pen.surface, t, Int32(t.count), Fonts.hand, Float(fontSize) * k, 400, x.rounded(), y.rounded(),
                       Pen.nw(colour, 1), NWColor(r: 1, g: 1, b: 1, a: 0.85), 1.5 * k, Float(alpha), 0)
        for (offset, c) in colouredLetters(text, letters) {
            let before = Array(String(Array(text)[..<offset]).utf16)
            var w: Float = 0, h: Float = 0
            _ = nw_text_measure(before, Int32(before.count), Fonts.hand, Float(fontSize), 400, 0, &w, &h)
            let letter = Array(String(Array(text)[offset]).utf16)
            nw_text(pen.surface, letter, Int32(letter.count), Fonts.hand, Float(fontSize) * k, 400, x + w * k, y, 0,
                    Pen.nw(c, alpha), NWColor(), 0)
        }
        // Named parts ("the base", "the height") in their things' colours, over the letters.
        let units = Array(text.utf16)
        for s in spans where s.location >= 0 && s.length > 0 && s.location + s.length <= units.count {
            let before = Array(units[..<s.location]), part = Array(units[s.location..<(s.location + s.length)])
            var w: Float = 0, h: Float = 0
            if !before.isEmpty { _ = nw_text_measure(before, Int32(before.count), Fonts.hand, Float(fontSize), 400, 0, &w, &h) }
            nw_text(pen.surface, part, Int32(part.count), Fonts.hand, Float(fontSize) * k, 400, x + w * k, y, 0,
                    Pen.nw(s.colour, alpha), NWColor(), 0)
        }
        if reveal < 1 { nw_clip_pop(pen.surface) }
    }

    /// One term of a transforming line, at `progress` (0…1) through it.
    static func draw(_ piece: Formula.Piece, progress p: Double, top: Double, left: Double, colour: Colour, alpha o: Double, pen: Pen) {
        let e = Bezier.curve(p, Tokens.shared.motion.formula.curve)
        let a = piece.alpha(at: p) * o
        guard a > 0.001 else { return }
        // A slide along an arc that peaks `rise` above the line.
        let x = piece.fromX + (piece.toX - piece.fromX) * e
        let lift = piece.rise * 4 * e * (1 - e)
        let scale = piece.scaleFrom + (1 - piece.scaleFrom) * e
        let k = Float(pen.k)
        let t = Array(piece.text.utf16)
        let c = piece.colour ?? colour
        if scale < 0.999 {
            // Growing from its bottom-left corner, as the Mac's layer with anchor (0, 0).
            let h = fontSize * 1.3
            let (px, py) = pen.px(CGPoint(x: left + x, y: top + lift - h * (1 - scale)))
            nw_text(pen.surface, t, Int32(t.count), Fonts.hand, Float(fontSize * scale) * k, 400, px, py, 0,
                    Pen.nw(c, a), NWColor(r: 1, g: 1, b: 1, a: Float(0.85 * a)), 1.5 * k * Float(scale))
        } else {
            let (px, py) = pen.px(CGPoint(x: left + x, y: top + lift))
            nw_text_cached(pen.surface, t, Int32(t.count), Fonts.hand, Float(fontSize) * k, 400, px.rounded(), py.rounded(),
                           Pen.nw(c, 1), NWColor(r: 1, g: 1, b: 1, a: 0.85), 1.5 * k, Float(a), 0)
        }
    }
}

extension Formula {
    /// A term on its way from the old line to the new: where it slides, how it fades.
    struct Piece {
        var text: String
        var fromX: Double, toX: Double
        var rise: Double
        var keys: [(t: Double, a: Double)]      // opacity keyframes, linear between
        var scaleFrom = 1.0
        var colour: Colour?

        func alpha(at p: Double) -> Double {
            guard let first = keys.first else { return 1 }
            if p <= first.t { return first.a }
            for (a, b) in zip(keys, keys.dropFirst()) where p <= b.t {
                return a.a + (b.a - a.a) * (p - a.t) / max(0.0001, b.t - a.t)
            }
            return keys.last!.a
        }
    }

    /// Terms: numbers and letters with their powers stay together ("a²", "16", "√25");
    /// operators stand alone. Each with its x and width in the handwriting.
    static func tokens(_ text: String) -> [Token] {
        let pattern = try! NSRegularExpression(pattern: #"[√]?[\p{L}\p{N}.²³⁴⁵⁶⁷⁸⁹⁰¹]+|\S"#)
        let ns = text as NSString
        func width(_ s: String) -> Double { Double(Ink.measure(s + "|", size: Handwriting.fontSize, weight: 400, family: Fonts.hand).width
                                                 - Ink.measure("|", size: Handwriting.fontSize, weight: 400, family: Fonts.hand).width) }
        return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            let prefix = ns.substring(to: m.range.location), piece = ns.substring(with: m.range)
            return Token(text: piece, x: width(prefix), width: width(piece), location: m.range.location)
        }
    }

    /// The Mac's transform, term by term: moves slide; changes cross-fade where they
    /// stand; folds slide into each other's centre, the new terms growing from 0.6.
    /// `spans` colour the new line's named parts: a term inside one takes its colour.
    static func pieces(from old: String, to new: String, letters: [Character: Colour], spans: [Shell.InkSpan] = [], reduce: Bool) -> [Piece] {
        let a = tokens(old), b = tokens(new)
        func colour(_ t: Token, new: Bool) -> Colour? {
            if new, let s = spans.first(where: { $0.location <= t.location && t.location < $0.location + $0.length }) { return s.colour }
            guard t.text.count == 1, let c = t.text.first, c.isLetter else { return nil }
            return letters.first { String($0.key).lowercased() == String(c).lowercased() }?.value
        }
        func rise(_ from: Double, _ to: Double) -> Double {
            let d = abs(to - from)
            return d > 30 && !reduce ? min(26, 0.3 * d) : 0
        }
        func piece(_ t: Token, new: Bool = true, from: Double, to: Double, keys: [(Double, Double)], scaleFrom: Double = 1) -> Piece {
            Piece(text: t.text, fromX: from, toX: to, rise: rise(from, to), keys: keys.map { (t: $0.0, a: $0.1) }, scaleFrom: scaleFrom,
                  colour: colour(t, new: new))
        }
        var out: [Piece] = []
        for step in plan(a.map(\.text), b.map(\.text)) {
            switch step {
            case let .move(i, j):
                out.append(piece(b[j], from: Double(a[i].x), to: Double(b[j].x), keys: [(0, 1), (1, 1)]))
            case let .change(i, j):
                out.append(piece(a[i], new: false, from: Double(a[i].x), to: Double(b[j].x), keys: [(0, 1), (0.55, 0), (1, 0)]))
                out.append(piece(b[j], from: Double(a[i].x), to: Double(b[j].x), keys: [(0, 0), (0.4, 0), (1, 1)]))
            case let .fold(from, into):
                let oldSpan = from.isEmpty ? nil : (Double(a[from.first!].x), Double(a[from.last!].x + a[from.last!].width))
                let newSpan = into.isEmpty ? nil : (Double(b[into.first!].x), Double(b[into.last!].x + b[into.last!].width))
                let oldCentre = oldSpan.map { ($0.0 + $0.1) / 2 } ?? newSpan.map { ($0.0 + $0.1) / 2 } ?? 0
                let newCentre = newSpan.map { ($0.0 + $0.1) / 2 } ?? oldCentre
                for i in from {
                    out.append(piece(a[i], new: false, from: Double(a[i].x), to: newCentre - Double(a[i].width) / 2, keys: [(0, 1), (0.4, 0.6), (0.75, 0), (1, 0)]))
                }
                for j in into {
                    out.append(piece(b[j], from: oldCentre - Double(b[j].width) / 2, to: Double(b[j].x), keys: [(0, 0), (0.35, 0), (1, 1)], scaleFrom: 0.6))
                }
            }
        }
        return out
    }
}

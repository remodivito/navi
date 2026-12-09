import Foundation
import NaviWinGfx
import NaviCore

/// What the render thread draws: marks (each a few timed items) and Navi's
/// light, in global points. Changed only under `lock`.
///
/// Every item has its own start (seconds after its mark's `born`), so a mark
/// draws itself in pieces the way the Mac's layers animate: the pen line, then
/// the fill, then the label. Times are `nw_now()` seconds.
final class Scene {
    let lock = NSLock()
    var displays: [Display] = []
    private(set) var marks: [Mark] = []
    var light: LightModel?
    /// The caption, type bar and topic pill, drawn above the marks.
    var panels: [PanelView] = []

    struct Mark {
        enum Group { case drawing, step, highlight }
        var group: Group
        var screen: ScreenID
        /// Where it sits, for words and panels to avoid (as the Mac's markAreas).
        var areas: [CGRect]
        var born: Double
        var items: [Item]
        /// A line of handwriting: where it was asked for, its text and frame (for transforms).
        var written: (anchor: CGPoint, text: String, frame: CGRect)? = nil
        var fadeAt: Double? = nil       // when it started fading out
        var fadeFor: Double = 0.3
        /// When its step was taken (`stepTaken`): it acknowledges, then goes, and nothing clears it sooner.
        var takenAt: Double? = nil
        static var takenFor: Double { Motion.reduce ? 0.2 : 0.45 }
        func opacity(at now: Double) -> Double {
            if let taken = takenAt {
                // Holds for the first 45% of the settle curve, then fades (the Mac's keyframes).
                let r = Bezier.settle(min(1, (now - taken) / Self.takenFor))
                return r < 0.45 ? 1 : max(0, 1 - (r - 0.45) / 0.55)
            }
            guard let f = fadeAt else { return 1 }
            return max(0, 1 - (now - f) / fadeFor)
        }
        func gone(at now: Double) -> Bool { opacity(at: now) <= 0 }
    }

    /// A timed piece of a mark. Points are global; sizes are points; `at` is
    /// seconds after the mark's birth; `fade` is a fade-in.
    enum Item {
        /// A line drawn on from `at` over `draw` seconds (linear, or ease-in-out).
        case stroke(points: [CGPoint], width: Double, colour: Colour, alpha: Double, at: Double, draw: Double, eased: Bool, lift: Bool)
        /// A dot with an optional rim.
        case dot(centre: CGPoint, radius: Double, colour: Colour, rim: Double, at: Double, fade: Double)
        /// A click target: a faint fill and a 2 pt glowing ring shaped like `rect` (corner `corner`). It arrives
        /// from 1.2× over 0.35 s, then breathes out to `sx`×`sy` and back, `period` each way, dimming as it grows.
        /// `morph`: it was a circle (`from`, `corner`) until `at` (mark time), and closes in on `rect` over 0.3 s.
        case target(rect: CGRect, corner: Double, colour: Colour, hover: Bool, filled: Bool = true, sx: Double, sy: Double, period: Double, at: Double,
                    morph: Morph? = nil)
        case box(rect: CGRect, radius: Double, fill: Colour?, fillAlpha: Double, stroke: Colour?, strokeAlpha: Double, width: Double, at: Double, fade: Double)
        /// A label capsule; `frame` in global points.
        case label(text: String, frame: CGRect, ink: Colour, at: Double, fade: Double)
        /// A highlighter band over a line of text, revealed left to right over `draw` on the settle curve.
        case band(rect: CGRect, radius: Double, colour: Colour, alpha: Double, at: Double, draw: Double)
        /// A lifted area's edge: 1.5 pt drawn in over `draw`, with a soft glow that breathes from 0.5 to 0.15
        /// and back, `period` each way, once it's drawn.
        case edge(points: [CGPoint], colour: Colour, at: Double, draw: Double, period: Double)
        /// "Show me": a ghost pointer that presses at the first point, glides along to the last over 1.2 s and
        /// lets go, `times` times, over a dotted trail. Nothing is clicked.
        case ghost(points: [CGPoint], colour: Colour, at: Double, times: Int)
        /// A line of working changing into the next, term by term (Formula.plan).
        case formula(pieces: [Formula.Piece], top: Double, left: Double, colour: Colour, at: Double, duration: Double)
        /// Handwriting in `frame`, wiped on left to right over `draw` seconds, or faded in over `fade`.
        case writing(text: String, frame: CGRect, colour: Colour, letters: [Character: Colour], spans: [Shell.InkSpan] = [], at: Double, draw: Double, fade: Double)
    }

    /// Where a target's ring was before it tightened onto a control, and when it started to.
    struct Morph { var from: CGRect; var corner: Double; var at: Double }

    func add(_ mark: Mark) { marks.append(mark) }

    /// The user's own marks (Mark mode), which words keep clear of too.
    var userMarks: [CGRect] = []

    /// Where marks sit now, for panels to keep clear of.
    var liveAreas: [CGRect] { marks.filter { $0.fadeAt == nil }.flatMap(\.areas) + userMarks.map { $0.insetBy(dx: -14, dy: -14) } }

    func fade(where match: (Mark) -> Bool, at now: Double, over: Double = 0.3) {
        for i in marks.indices where match(marks[i]) && marks[i].fadeAt == nil && marks[i].takenAt == nil {
            marks[i].fadeAt = now
            marks[i].fadeFor = over
        }
    }

    func remove(where match: (Mark) -> Bool) { marks.removeAll(where: match) }

    func update(where match: (Mark) -> Bool, _ change: (inout Mark) -> Void) {
        for i in marks.indices where match(marks[i]) { change(&marks[i]) }
    }

    /// Drops marks that have faded away, and moves the light.
    func advance(to now: Double) {
        marks.removeAll { $0.gone(at: now) }
        light?.advance(to: now, displays: displays)
        panels.forEach { $0.advance(to: now, scene: self) }
    }

    func shows(on d: Display, at now: Double) -> Bool {
        marks.contains { $0.screen == d.id } || (light?.shows(on: d) ?? false) || panels.contains { $0.shows(on: d, at: now) }
    }

    func draw(on d: Display, surface s: OpaquePointer, at now: Double) {
        let pen = Pen(display: d, surface: s)
        for m in marks where m.screen == d.id {
            let o = m.opacity(at: now)
            for item in m.items { pen.draw(item, t: now - m.born, opacity: o, taken: m.takenAt.map { now - $0 }) }
        }
        for p in panels where p.shows(on: d, at: now) { p.draw(with: pen, at: now) }
        light?.draw(with: pen, at: now)
    }
}

/// Draws scene items on one display: global points to its pixels.
struct Pen {
    let display: Display
    let surface: OpaquePointer
    var k: Double { display.scale }

    func px(_ p: CGPoint) -> (Float, Float) {
        (Float((p.x - display.points.minX) * k), Float((display.points.maxY - p.y) * k))
    }

    func xy(_ points: some Collection<CGPoint>) -> [Float] {
        var out: [Float] = []
        out.reserveCapacity(points.count * 2)
        for p in points {
            let (x, y) = px(p)
            out.append(x)
            out.append(y)
        }
        return out
    }

    static func nw(_ c: Colour, _ alpha: Double) -> NWColor {
        let v = c.components
        return NWColor(r: Float(v.r), g: Float(v.g), b: Float(v.b), a: Float(max(0, min(1, v.a * alpha))))
    }

    static let white = Colour(hex: "#FFFFFF")
    static let black = Colour(hex: "#000000")

    /// The first `fraction` of a polyline, by length.
    static func prefix(_ line: [CGPoint], _ fraction: Double) -> [CGPoint] {
        guard fraction > 0, line.count > 1 else { return [] }
        if fraction >= 1 { return line }
        let lengths = zip(line, line.dropFirst()).map { hypot($1.x - $0.x, $1.y - $0.y) }
        var left = lengths.reduce(0, +) * fraction
        var out = [line[0]]
        for (i, l) in lengths.enumerated() {
            if left >= l { out.append(line[i + 1]); left -= l; continue }
            let t = l > 0 ? left / l : 0
            out.append(CGPoint(x: line[i].x + (line[i + 1].x - line[i].x) * t, y: line[i].y + (line[i + 1].y - line[i].y) * t))
            break
        }
        return out
    }

    static func ramp(_ t: Double, _ at: Double, _ over: Double) -> Double {
        over <= 0 ? (t >= at ? 1 : 0) : max(0, min(1, (t - at) / over))
    }

    static func easeInOut(_ x: Double) -> Double { x < 0.5 ? 2 * x * x : 1 - pow(-2 * x + 2, 2) / 2 }

    static func circle(_ c: CGPoint, _ r: Double, steps: Int = 64) -> [CGPoint] {
        (0...steps).map { i in
            let a = Double(i) / Double(steps) * 2 * .pi
            return CGPoint(x: c.x + r * cos(a), y: c.y + r * sin(a))
        }
    }

    func polyline(_ pts: [CGPoint], width: Double, _ c: NWColor) {
        let line = xy(pts)
        nw_polyline(surface, line, Int32(line.count / 2), Float(width * k), c)
    }

    /// The Mac's lift (black, soft, 1 pt down), as two wide faint strokes beneath.
    func lift(_ pts: [CGPoint], width: Double, alpha: Double) {
        let l = Tokens.shared.lift
        let under = pts.map { CGPoint(x: $0.x, y: $0.y + l.offsetY) }
        polyline(under, width: width + l.radius, NWColor(r: 0, g: 0, b: 0, a: Float(l.opacity * alpha * 0.3)))
        polyline(under, width: width + l.radius / 2.5, NWColor(r: 0, g: 0, b: 0, a: Float(l.opacity * alpha * 0.5)))
    }

    func draw(_ item: Scene.Item, t: Double, opacity o: Double, taken: Double? = nil) {
        switch item {
        case let .stroke(points, width, colour, alpha, at, drawFor, eased, hasLift):
            let r = Self.ramp(t, at, drawFor)
            let part = Self.prefix(points, eased ? Self.easeInOut(r) : r)
            guard part.count > 1 else { return }
            if hasLift { lift(part, width: width, alpha: alpha * o) }
            polyline(part, width: width, Self.nw(colour, alpha * o))
        case let .dot(centre, radius, colour, rim, at, fade):
            let a = Self.easeInOut(Self.ramp(t, at, fade)) * o
            guard a > 0 else { return }
            let (x, y) = px(centre)
            if rim > 0 { nw_disc(surface, x, y, Float((radius + rim / 2) * k), Self.nw(Self.white, a)) }
            nw_disc(surface, x, y, Float((radius - rim / 2) * k), Self.nw(colour, a))
        case let .target(rect, corner, colour, hover, filled, sx, sy, period, at, morph):
            var shape = rect, round = corner
            if let m = morph {
                let r = Motion.reduce ? 1 : Bezier.settle(min(1, max(0, (t - m.at) / 0.3)))
                shape = CGRect(x: m.from.minX + (rect.minX - m.from.minX) * r, y: m.from.minY + (rect.minY - m.from.minY) * r,
                               width: m.from.width + (rect.width - m.from.width) * r, height: m.from.height + (rect.height - m.from.height) * r)
                round = m.corner + (corner - m.corner) * r
            }
            target(shape, corner: round, colour: colour, hover: hover, filled: filled, sx: sx, sy: sy, period: period, t: t - at, opacity: o, taken: taken)
        case let .band(rect, radius, colour, alpha, at, drawFor):
            let r = Motion.reduce ? (t >= at ? 1 : 0) : Bezier.settle(Self.ramp(t, at, drawFor))
            guard r > 0, o > 0 else { return }
            let (x, y) = px(CGPoint(x: rect.minX, y: rect.maxY))
            nw_clip_push(surface, x, y, Float(rect.width * r * k), Float(rect.height * k))
            nw_round_rect(surface, x, y, Float(rect.width * k), Float(rect.height * k), Float(radius * k), Self.nw(colour, alpha * o), NWColor(), 0)
            nw_clip_pop(surface)
        case let .edge(points, colour, at, drawFor, period):
            guard t >= at, o > 0 else { return }
            let part = Self.prefix(points, Self.easeInOut(Self.ramp(t, at, drawFor)))
            guard part.count > 1 else { return }
            // The glow: the Mac's shadow (radius 12) breathing between 0.5 and 0.15.
            let breath = period > 0 ? Self.breath(t - at - drawFor, period: period) : 0
            let glow = 0.5 - 0.35 * breath
            for (w, a) in [(18.0, 0.08), (10.0, 0.14), (4.0, 0.22)] { polyline(part, width: 1.5 + w, Self.nw(colour, glow * a * o)) }
            polyline(part, width: 1.5, Self.nw(colour, 0.85 * o))
        case let .ghost(points, colour, at, times):
            ghost(points, colour: colour, t: t - at, times: times, opacity: o)
        case let .box(rect, radius, fill, fillAlpha, stroke, strokeAlpha, width, at, fade):
            let a = Self.easeInOut(Self.ramp(t, at, fade)) * o
            guard a > 0 else { return }
            let (x, y) = px(CGPoint(x: rect.minX, y: rect.maxY))
            nw_round_rect(surface, x, y, Float(rect.width * k), Float(rect.height * k), Float(radius * k),
                          fill.map { Self.nw($0, fillAlpha * a) } ?? NWColor(), stroke.map { Self.nw($0, strokeAlpha * a) } ?? NWColor(),
                          Float(width * k))
        case let .formula(pieces, top, left, colour, at, duration):
            guard t >= at else { return }
            let p = min(1, (t - at) / duration)
            for piece in pieces { Handwriting.draw(piece, progress: p, top: top, left: left, colour: colour, alpha: o, pen: self) }
        case let .label(text, frame, ink, at, fade):
            let a = Self.easeInOut(Self.ramp(t, at, fade)) * o
            guard a > 0 else { return }
            Labels.draw(text, frame: frame, ink: ink, alpha: a, pen: self)
        case let .writing(text, frame, colour, letters, spans, at, drawFor, fade):
            let reveal = drawFor > 0 ? Self.ramp(t, at, drawFor) : (t >= at ? 1 : 0)
            let a = (fade > 0 ? Self.ramp(t, at, fade) : 1) * o
            guard reveal > 0, a > 0 else { return }
            Handwriting.draw(text, frame: frame, colour: colour, letters: letters, spans: spans, reveal: reveal, alpha: a, pen: self)
        }
    }

    /// How far into its breath a target is, 0 (resting) to 1 (grown): ease-in-out out and back.
    static func breath(_ t: Double, period: Double) -> Double {
        guard t > 0, period > 0 else { return 0 }
        let cycle = t / period, u = cycle.truncatingRemainder(dividingBy: 1)
        return Int(cycle) % 2 == 0 ? easeInOut(u) : 1 - easeInOut(u)
    }

    /// The target item (`t` from its start). Once taken, the breath stops where it was and the ring
    /// squeezes 1.04 → 0.95 → 1 while the fill flashes, as the mark's opacity holds and fades.
    private func target(_ rect: CGRect, corner: Double, colour: Colour, hover: Bool, filled: Bool, sx: Double, sy: Double,
                        period: Double, t: Double, opacity o: Double, taken: Double?) {
        guard t >= 0 else { return }
        let line = Tokens.shared.line, calm = sx == 1 && sy == 1
        let arrive = Bezier.settle(min(1, t / 0.35))
        var scaleX = calm ? 1 : 1.2 - 0.2 * arrive, scaleY = scaleX
        var ringAlpha = line.breathOpacity * arrive
        var fillAlpha = filled ? line.fillAlpha * arrive : 0
        if let taken {
            let v = Self.breath((t - taken) - 0.35, period: period)
            ringAlpha = line.breathOpacity * (1 - 0.6 * v)
            let r = Bezier.settle(min(1, taken / Scene.Mark.takenFor))
            let squeeze = r < 0.4 ? 1.04 - 0.09 * r / 0.4 : 0.95 + 0.05 * (r - 0.4) / 0.6
            scaleX = calm ? 1 : squeeze; scaleY = scaleX
            fillAlpha = !filled ? 0 : r < 0.4 ? 0.45 - 0.15 * r / 0.4 : 0.3 * (1 - (r - 0.4) / 0.6)
        } else if t > 0.35 {
            let v = Self.breath(t - 0.35, period: period)
            scaleX = 1 + (sx - 1) * v; scaleY = 1 + (sy - 1) * v
            ringAlpha = line.breathOpacity * (1 - 0.6 * v)
        }
        let still = WinOverlay.roundedRect(rect, radius: corner)
        if fillAlpha * o > 0 {
            // The fill keeps still while the ring breathes; only the taken squeeze moves it.
            let f = taken == nil ? still : Self.scaled(still, about: CGPoint(x: rect.midX, y: rect.midY), scaleX, scaleY)
            let poly = xy(f)
            nw_fill_polygon(surface, poly, Int32(poly.count / 2), Self.nw(colour, fillAlpha * o))
        }
        let ring = Self.scaled(still, about: CGPoint(x: rect.midX, y: rect.midY), scaleX, scaleY)
        let a = ringAlpha * o
        guard a > 0 else { return }
        // The glow: the ring's own ink, soft and wide beneath it (the Mac's shadow, radius `glow`).
        for (w, k) in [(line.glow * 2, 0.07), (line.glow, 0.12), (line.glow / 2, 0.2)] {
            polyline(ring, width: line.fine + w, Self.nw(colour, a * 0.9 * k))
        }
        if hover {
            var d = line.hoverDash.map { Float($0 * self.k) }
            for i in stride(from: 0, to: d.count, by: 2) where d[i] == 0 { d[i] = 0.01 }
            let pts = xy(ring)
            nw_polyline_dashed(surface, pts, Int32(pts.count / 2), Float(line.fine * self.k), Self.nw(colour, a), d, Int32(d.count), 0)
        } else {
            polyline(ring, width: line.fine, Self.nw(colour, a))
        }
    }

    static func scaled(_ pts: [CGPoint], about c: CGPoint, _ sx: Double, _ sy: Double) -> [CGPoint] {
        pts.map { CGPoint(x: c.x + ($0.x - c.x) * sx, y: c.y + ($0.y - c.y) * sy) }
    }

    /// The standard arrow pointer, tip at the origin, in points (y up).
    static let arrowCursor: [CGPoint] = [(0, 0), (0, -17), (4, -13), (7, -20), (9.5, -19), (6.5, -12.2), (12, -12.2), (0, 0)]
        .map { CGPoint(x: $0.0, y: $0.1) }

    /// The ghost drag at `t` seconds: per pass (2.6 s, then 0.7 s apart) it appears, the "held" ring
    /// shows, it glides from 0.7 s to 1.9 s (ease-in-out, even pace along the route), and it fades.
    private func ghost(_ pts: [CGPoint], colour: Colour, t: Double, times: Int, opacity o: Double) {
        guard pts.count > 1, t >= 0, o > 0 else { return }
        // The trail: fine ink dots at 55%, faded in.
        let trailAlpha = 0.55 * Self.easeInOut(min(1, t / Tokens.shared.motion.base)) * o
        var d = Tokens.shared.line.hoverDash.map { Float($0 * k) }
        for i in stride(from: 0, to: d.count, by: 2) where d[i] == 0 { d[i] = 0.01 }
        let line = xy(pts)
        nw_polyline_dashed(surface, line, Int32(line.count / 2), Float(Tokens.shared.line.fine * k), Self.nw(colour, trailAlpha), d, Int32(d.count), 0)

        let pass = 2.6, every = pass + 0.7
        let u0 = t - 0.3
        guard u0 >= 0, u0 < every * Double(times) else { return }
        let u = u0.truncatingRemainder(dividingBy: every)
        guard u < pass else { return }
        func keyed(_ values: [Double]) -> Double {
            let keys = [0, 0.12, 0.25, 0.8, 1.0].map { $0 * pass }
            for i in 1..<keys.count where u <= keys[i] {
                return values[i - 1] + (values[i] - values[i - 1]) * (u - keys[i - 1]) / (keys[i] - keys[i - 1])
            }
            return values.last!
        }
        let ghostAlpha = keyed([0, 0.85, 0.85, 0.85, 0]) * o, heldAlpha = keyed([0, 0, 0.9, 0.9, 0]) * o
        let p = Self.prefix(pts, Self.easeInOut(min(1, max(0, (u - 0.7) / 1.2)))).last ?? pts[0]
        if heldAlpha > 0 {
            let (x, y) = px(p)
            nw_disc(surface, x, y, Float(11 * k), Self.nw(colour, 0.18 * heldAlpha))
            polyline(Self.circle(p, 11, steps: 40), width: 1.5, Self.nw(colour, heldAlpha))
        }
        if ghostAlpha > 0 {
            let arrow = Self.arrowCursor.map { CGPoint(x: p.x + $0.x, y: p.y + $0.y) }
            let poly = xy(arrow)
            nw_fill_polygon(surface, poly, Int32(poly.count / 2), Self.nw(Self.white, ghostAlpha))
            polyline(arrow, width: 1.2, NWColor(r: 0, g: 0, b: 0, a: Float(ghostAlpha)))
        }
    }
}

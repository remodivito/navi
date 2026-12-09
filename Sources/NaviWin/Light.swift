import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Navi's light as the render thread moves and draws it: the Mac's Buddy,
/// number for number. The Mac steps it at 60 Hz with per-frame factors; here
/// they're turned into rates, so it moves the same at any refresh rate.
/// Changed only under the scene's lock.
final class LightModel {
    enum Mode { case following, moving, parked }
    struct Leg {
        var path: [CGPoint]
        var duration: Double
        var eased: Bool
        var start: Double? = nil
        var onArrive: (() -> Void)? = nil
    }

    var pos = CGPoint.zero
    var vel = Vec()
    var mode = Mode.following
    var legs: [Leg] = []
    /// After the legs: park where they end, or go back to following.
    var thenFollow = false
    /// comeBack: where the pointer was when called; moving it 60 pt drops the flight.
    var pointerAtReturn: CGPoint?

    var confidence: CGFloat = 1
    var state = Shell.LightState.idle
    var open = 0.0, lift = 0.0, stretch = 0.0, angle = LightModel.restAngle
    var haloColour = Tokens.shared.colours.ink
    var glowFrom: (colour: Colour, at: Double)?
    var haloOpacity = 0.35, haloScale = 0.55
    var gliding: Double?                    // when a glide's halo pulse began
    var alpha = (from: 0.0, to: 0.0, at: 0.0, over: 0.0)
    var driftScale = (from: 0.3, to: 0.3, at: 0.0, over: 0.0)
    var restAt: Double?
    var stateAt = 0.0
    var pointer = CGPoint.zero
    private var last: Double?
    /// Ink motes shed behind the nib while it moves fast (the Mac's emitter).
    struct Mote { var p: CGPoint; var v: Vec; var born: Double; var life: Double; var scale: Double }
    private(set) var motes: [Mote] = []
    private var moteDebt = 0.0

    static let restAngle = 0.62
    static let offset = Vec(dx: 22, dy: -26)
    let reduce = Motion.reduce

    // MARK: Timing (the Mac's formulas)

    func flightTime(_ d: Double, slow: Bool = false) -> Double {
        if reduce { return 0.15 }
        if d < 2 { return 0 }
        return min(1.2, max(0.5, d / 750)) / max(0.6, Double(confidence)) * (slow ? 1.5 : 1)
    }

    func traceTime(_ pts: [CGPoint]) -> Double {
        if reduce { return 0.2 }
        let length = zip(pts, pts.dropFirst()).reduce(0.0) { $0 + hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y) }
        return min(1.9, max(0.45, length / 480)) / max(0.6, Double(confidence))
    }

    /// Wind up a little, then a quadratic arc that bows upwards.
    func flight(to end: CGPoint, slow: Bool = false) -> Leg {
        let start = legs.last?.path.last ?? pos
        let d = hypot(end.x - start.x, end.y - start.y)
        guard d >= 2 else { return Leg(path: [start, end], duration: 0, eased: true) }
        let ux = (end.x - start.x) / d, uy = (end.y - start.y) / d
        let back = min(6, 0.05 * d)
        let wind = CGPoint(x: start.x - ux * back, y: start.y - uy * back)
        let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2 + min(0.12 * d, 50))
        var path = [start, wind]
        for i in 1...24 {
            let t = Double(i) / 24, u = 1 - t
            path.append(CGPoint(x: u * u * wind.x + 2 * u * t * mid.x + t * t * end.x, y: u * u * wind.y + 2 * u * t * mid.y + t * t * end.y))
        }
        return Leg(path: path, duration: flightTime(d, slow: slow), eased: true)
    }

    func followTarget(in displays: [Display]) -> CGPoint {
        let m = pointer
        var dx = Self.offset.dx, dy = Self.offset.dy
        if let d = Displays.display(at: m, in: displays) {
            if m.x + 52 > d.points.maxX { dx = -dx }
            if m.y - 56 < d.points.minY { dy = -dy }
        }
        return CGPoint(x: m.x + dx, y: m.y + dy)
    }

    // MARK: Each frame

    func advance(to now: Double, displays: [Display]) {
        let dt = min(0.05, now - (last ?? now))
        last = now
        var c = POINT()
        if GetCursorPos(&c), let d = displays.first(where: { c.x >= $0.pixels.left && c.x < $0.pixels.right && c.y >= $0.pixels.top && c.y < $0.pixels.bottom }) {
            pointer = Displays.point(Double(c.x), Double(c.y), on: d)
        }
        // Per-60 Hz-frame factors from the Mac, as rates.
        func toward(_ f: Double) -> Double { 1 - pow(1 - f, dt * 60) }
        func decay(_ f: Double) -> Double { pow(f, dt * 60) }

        if let back = pointerAtReturn, hypot(pointer.x - back.x, pointer.y - back.y) > 60 {
            legs = []
            pointerAtReturn = nil
            mode = .following
            vel = Vec()
        }

        let moving = !legs.isEmpty
        let base: Double = [.idle: 0, .thinking: 0.45][state] ?? 0
        open += ((moving ? 1 : min(1, base + lift)) - open) * toward(0.14)
        lift *= decay(0.9)

        if moving {
            mode = .moving
            if legs[0].start == nil { legs[0].start = now }
            let leg = legs[0]
            let r = leg.duration > 0 ? min(1, (now - leg.start!) / leg.duration) : 1
            let e = leg.eased ? r * r * (3 - 2 * r) : r
            let next = Pen.prefix(leg.path, e).last ?? leg.path.last!
            let step = hypot(next.x - pos.x, next.y - pos.y)
            let speed = dt > 0 ? step / dt : 0
            stretch += (min(0.15, speed / 7000) - stretch) * toward(0.35)
            if step > 0.5 / max(1, dt * 60) { turn(toward: atan2(next.y - pos.y, next.x - pos.x) - .pi / 2, by: toward(0.35)) }
            pos = next
            // 26 a second while the nib moves faster than 120 pt/s, drifting and falling.
            if !reduce, speed > 120 {
                moteDebt += dt * 26
                while moteDebt >= 1 {
                    moteDebt -= 1
                    let angle = Double.random(in: 0..<(2 * .pi)), sp = 6 + Double.random(in: -6...6)
                    motes.append(Mote(p: pos, v: Vec(dx: cos(angle) * sp, dy: sin(angle) * sp), born: now,
                                      life: 0.9 + Double.random(in: -0.3...0.3), scale: 0.22 + Double.random(in: -0.1...0.1)))
                }
            }
            if r >= 1 {
                legs.removeFirst()
                leg.onArrive?()
                if legs.isEmpty {
                    mode = thenFollow ? .following : .parked
                    thenFollow = false
                    pointerAtReturn = nil
                    vel = Vec()
                }
            }
        } else if mode == .following {
            let target = followTarget(in: displays)
            let k: Double = pow(2 * Double.pi / 0.25, 2), damp: Double = 4 * Double.pi * 0.7 / 0.25
            let n = max(1, Int(dt / 0.002))
            let h = dt / Double(n)
            let tx = Double(target.x), ty = Double(target.y)
            var px = Double(pos.x), py = Double(pos.y)
            for _ in 0..<n {
                let ax: Double = k * (tx - px) - damp * vel.dx
                let ay: Double = k * (ty - py) - damp * vel.dy
                vel.dx += ax * h
                vel.dy += ay * h
                px += vel.dx * h
                py += vel.dy * h
            }
            pos = CGPoint(x: px, y: py)
            let speed = hypot(vel.dx, vel.dy)
            stretch += (min(0.08, speed / 9000) - stretch) * toward(0.25)
            stretch *= decay(0.85)
            turn(toward: Self.restAngle, by: toward(0.15))
            // Settled: snap exactly to the target, so it never rests a fraction off.
            if hypot(target.x - pos.x, target.y - pos.y) < 0.3 && speed < 2 && stretch < 0.001 {
                pos = target
                vel = Vec()
            }
        } else {
            turn(toward: Self.restAngle, by: toward(0.15))
            stretch *= decay(0.85)
        }

        for i in motes.indices {
            motes[i].v.dy -= 14 * dt
            motes[i].p.x += motes[i].v.dx * dt
            motes[i].p.y += motes[i].v.dy * dt
        }
        motes.removeAll { now - $0.born > $0.life }

        // The halo eases to its state's opacity and scale (the Mac's implicit 0.35 s).
        let target: (Double, Double) = [.idle: (0.35, 0.55), .thinking: (0.7, 0.95)][state]!
        haloOpacity += (target.0 - haloOpacity) * (1 - exp(-dt / 0.1))
        haloScale += (target.1 - haloScale) * (1 - exp(-dt / 0.1))

        if let r = restAt, now >= r {
            restAt = nil
            alpha = (value(alpha, now), 0, now, reduce ? 0.1 : 0.6)
            driftScale = (value(driftScale, now), 0.5, now, reduce ? 0.1 : 0.6)
        }
    }

    private func turn(toward goal: Double, by f: Double) {
        var d = (goal - angle).truncatingRemainder(dividingBy: 2 * .pi)
        if d > .pi { d -= 2 * .pi } else if d < -.pi { d += 2 * .pi }
        angle += d * f
    }

    /// An animated value now, on the settle curve.
    func value(_ v: (from: Double, to: Double, at: Double, over: Double), _ now: Double) -> Double {
        guard v.over > 0 else { return v.to }
        let r = max(0, min(1, (now - v.at) / v.over))
        return v.from + (v.to - v.from) * Bezier.settle(r)
    }

    // MARK: Drawing

    func shows(on d: Display) -> Bool {
        d.points.insetBy(dx: -60, dy: -60).contains(pos) && (alpha.to > 0 || last.map { $0 - alpha.at < alpha.over } ?? true)
    }

    /// Four points joined by curves: a dot of radius 3.8 closed (0), a soft spark reaching 7.6 open (1).
    static func bloom(_ open: Double) -> [CGPoint] {
        let o = max(0, min(1, open))
        let ray = 3.8 + 3.8 * o, waist = ray * (1.41 - 1.2 * o)
        var pts: [CGPoint] = []
        for i in 0..<4 {
            let a = Double(i) * .pi / 2, b = a + .pi / 4, n = a + .pi / 2
            let p0 = CGPoint(x: cos(a) * ray, y: sin(a) * ray), c = CGPoint(x: cos(b) * waist, y: sin(b) * waist)
            let p1 = CGPoint(x: cos(n) * ray, y: sin(n) * ray)
            for s in 0..<10 {
                let t = Double(s) / 10, u = 1 - t
                pts.append(CGPoint(x: u * u * p0.x + 2 * u * t * c.x + t * t * p1.x, y: u * u * p0.y + 2 * u * t * c.y + t * t * p1.y))
            }
        }
        return pts
    }

    func draw(with pen: Pen, at now: Double) {
        let a = value(alpha, now)
        guard a > 0.001 else { return }
        let ds = value(driftScale, now)
        var centre = pos
        if !reduce {
            // A small, slow loop of about 1.5 pt: alive, not busy.
            let ph = now / 5.5 * 2 * .pi
            centre.x += 1.5 * cos(ph)
            centre.y += 1.0 * sin(ph)
        }
        // The halo: opacity breathes in idle and thinking; a glide pulses its size.
        var opacity = haloOpacity
        if !reduce && state == .idle { opacity = 0.35 + 0.07 * sin(now / 3.2 * .pi) }
        if !reduce && state == .thinking { opacity = 0.675 + 0.225 * sin(now / 0.9 * .pi) }
        var scale = haloScale
        if let g = gliding, !reduce {
            let p = (now - g) / 0.9
            if p < 1 { scale *= 1 + 0.9 * sin(p * .pi) } else { gliding = nil }
        }
        var colour = haloColour
        if let from = glowFrom {
            let r = min(1, (now - from.at) / 0.6)
            let x = from.colour.components, y = haloColour.components
            colour = Colour(rgb: [x.r + (y.r - x.r) * r, x.g + (y.g - x.g) * r, x.b + (y.b - x.b) * r])
            if r >= 1 { glowFrom = nil }
        }
        // The motes: small ink dots, shrinking and fading as they fall.
        let moteInk = Tokens.shared.colours.ink
        for m in motes {
            let age = now - m.born
            let r = 8 * max(0, m.scale - 0.15 * age), alpha = max(0, 1 - 1.1 * age) * 0.8 * a
            guard r > 0.1, alpha > 0.01 else { continue }
            let (mx, my) = pen.px(m.p)
            nw_disc(pen.surface, mx, my, Float(r * pen.k), Pen.nw(moteInk, alpha))
        }
        let (x, y) = pen.px(centre)
        let k = Float(pen.k)
        let stops: [Float] = [0, 0.35, 1]
        let halo = [Pen.nw(colour, 0.46 * opacity * a), Pen.nw(colour, 0.15 * opacity * a), Pen.nw(colour, 0)]
        nw_glow(pen.surface, x, y, Float(37.2 * scale * ds) * k, stops, halo, 3)

        // The nib: a lamp-white bloom with its warm glow, turned and stretched by its motion.
        let spin = (!reduce && state == .thinking) ? (now / 1.6).truncatingRemainder(dividingBy: 1) * .pi / 2 : 0
        let rot = angle + spin
        let sx = (1 - stretch) * ds, sy = (1 + 1.6 * stretch) * ds
        let shape = Self.bloom(open).map { p -> CGPoint in
            let px = p.x * sx, py = p.y * sy
            return CGPoint(x: centre.x + px * cos(rot) - py * sin(rot), y: centre.y + px * sin(rot) + py * cos(rot))
        }
        let ray = (3.8 + 3.8 * open) * ds
        let lamps = Tokens.shared.colours
        nw_glow(pen.surface, x, y, Float(ray + 5) * k, stops, [Pen.nw(lamps.lampGlow, 0.9 * a), Pen.nw(lamps.lampGlow, 0.45 * a), Pen.nw(lamps.lampGlow, 0)], 3)
        let xy = pen.xy(shape)
        nw_fill_polygon(pen.surface, xy, Int32(xy.count / 2), Pen.nw(lamps.lamp, a))
    }
}

/// A velocity or offset (Foundation has no CGVector off Apple platforms).
struct Vec {
    var dx = 0.0, dy = 0.0
}

/// The settle curve, cubic-bezier(0.2, 0.8, 0.2, 1), and friends.
enum Bezier {
    static func settle(_ x: Double) -> Double { curve(x, Tokens.shared.motion.settle) }

    /// y for x on a CSS-style cubic Bézier from (0,0) to (1,1).
    static func curve(_ x: Double, _ c: [Double]) -> Double {
        guard c.count == 4, x > 0, x < 1 else { return max(0, min(1, x)) }
        func b(_ t: Double, _ p1: Double, _ p2: Double) -> Double { 3 * (1 - t) * (1 - t) * t * p1 + 3 * (1 - t) * t * t * p2 + t * t * t }
        var lo = 0.0, hi = 1.0, t = x
        for _ in 0..<30 {
            t = (lo + hi) / 2
            if b(t, c[0], c[2]) < x { lo = t } else { hi = t }
        }
        return b(t, c[1], c[3])
    }
}

/// Navi's light for the engine (Shell.Companion). Main thread; each call
/// changes the model under the scene's lock, and the render thread moves it.
final class WinLight: Shell.Companion {
    private let scene: Scene
    let model = LightModel()

    init(renderer: Renderer = .shared) {
        scene = renderer.scene
        scene.lock.lock()
        scene.light = model
        scene.lock.unlock()
    }

    private func change<T>(_ body: (LightModel) -> T) -> T {
        scene.lock.lock()
        defer { scene.lock.unlock() }
        return body(model)
    }

    /// Where the light is now, if it is showing: the words hold beside it rather than ride it.
    var shownAt: CGPoint? { change { m in m.value(m.alpha, nw_now()) > 0.05 ? m.pos : nil } }

    /// The light's colour now, for named words in the caption.
    var tintColour: Colour { change { $0.haloColour } }

    var confidence: CGFloat {
        get { change { $0.confidence } }
        set { change { $0.confidence = newValue } }
    }

    func set(_ state: Shell.LightState) { change { $0.state = state; $0.stateAt = nw_now() } }

    func fly(to p: CGPoint, clear: CGFloat) {
        change { m in
            let off = 0.72 * clear + 8
            let target = CGPoint(x: p.x + off, y: p.y - off)
            let end = m.legs.last?.path.last ?? m.pos
            if hypot(end.x - target.x, end.y - target.y) < 2 && (m.mode == .parked || !m.legs.isEmpty) { return }
            m.legs = []
            m.thenFollow = false
            m.legs = [m.flight(to: target)]
        }
    }

    @discardableResult
    func trace(_ points: [CGPoint]) -> TimeInterval {
        guard let first = points.first else { return 0 }
        return change { m in
            m.legs = []
            m.thenFollow = false
            let flight = m.flight(to: first)
            m.legs = [flight, LightModel.Leg(path: points, duration: m.traceTime(points), eased: false)]
            return flight.duration
        }
    }

    func traceTime(_ points: [CGPoint]) -> TimeInterval { change { $0.traceTime(points) } }

    func glide(to p: CGPoint) {
        change { m in
            m.legs = []
            m.thenFollow = false
            var leg = m.flight(to: CGPoint(x: p.x + 7, y: p.y - 7), slow: true)
            leg.onArrive = { [unowned m] in m.gliding = nw_now() }
            m.legs = [leg]
        }
    }

    func roam(in r: CGRect) {
        change { m in
            guard !m.reduce, r.width > 40, r.height > 30 else { return }
            let fractions: [(Double, Double)] = [(0.5, 0.5), (0.25, 0.62), (0.45, 0.78), (0.74, 0.66), (0.7, 0.34), (0.38, 0.3), (0.5, 0.5)]
            let keys = [m.legs.last?.path.last ?? m.pos] + fractions.map { CGPoint(x: r.minX + $0.0 * r.width, y: r.minY + $0.1 * r.height) }
            let ends = [keys[0]] + keys + [keys[keys.count - 1]]
            var path: [CGPoint] = []
            for i in 1..<(ends.count - 2) {
                let p0 = ends[i - 1], p1 = ends[i], p2 = ends[i + 1], p3 = ends[i + 2]
                for s in 0..<12 {
                    let t = Double(s) / 12, t2 = t * t, t3 = t2 * t
                    func cr(_ a: Double, _ b: Double, _ c: Double, _ d: Double) -> Double {
                        0.5 * (2 * b + (-a + c) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (-a + 3 * b - 3 * c + d) * t3)
                    }
                    path.append(CGPoint(x: cr(p0.x, p1.x, p2.x, p3.x), y: cr(p0.y, p1.y, p2.y, p3.y)))
                }
            }
            path.append(keys[keys.count - 1])
            m.thenFollow = false
            m.legs.append(LightModel.Leg(path: path, duration: min(7, max(4.5, (r.width + r.height) / 180)), eased: true))
        }
    }

    func tint(_ t: Shell.LightTint) {
        let colour: Colour
        switch t {
        case .ink: colour = Tokens.shared.colours.ink
        case .step: colour = Colour(rgb: [0.2, 0.72, 0.62])
        case .idea: colour = Colour(rgb: [0.5, 0.42, 0.95])
        }
        glow(colour)
    }

    func glow(_ colour: Colour) {
        change { m in
            m.glowFrom = (m.haloColour, nw_now())
            m.haloColour = colour
        }
    }

    func summon() {
        change { m in
            let now = nw_now()
            m.restAt = nil
            m.legs = []
            m.mode = .following
            m.pos = m.followTarget(in: scene.displays)
            m.vel = Vec()
            m.alpha = (m.value(m.alpha, now), 1, now, m.reduce ? 0.1 : 0.3)
            m.driftScale = (0.3, 1, now, m.reduce ? 0.1 : 0.3)
        }
    }

    func comeBack() {
        change { m in
            m.legs = [m.flight(to: m.followTarget(in: scene.displays))]
            m.thenFollow = true
            m.pointerAtReturn = m.pointer
        }
    }

    func rest(after delay: TimeInterval) { change { $0.restAt = nw_now() + delay } }
}

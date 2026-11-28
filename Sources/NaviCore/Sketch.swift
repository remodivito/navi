import Foundation
#if canImport(CoreGraphics)
import CoreGraphics   // CGPoint and CGRect; on Windows and Linux they come with Foundation
#endif

/// Turns shapes into point lists, optionally with a hand-drawn wobble.
public enum Sketch {
    /// Points along the shape, roughly every `step` points.
    public static func polyline(_ kind: ShapeKind, _ p: [CGPoint], sketchy: Bool, step: CGFloat = 6) -> [CGPoint] {
        switch kind {
        case .circle where p.count >= 3:
            return loop(p, sketchy: sketchy, step: step)
        case .circle:
            let r = max(hypot(p[1].x - p[0].x, p[1].y - p[0].y), 12)
            // A sketched ring overshoots its start a little, like a pen loop.
            let sweep = sketchy ? 2 * CGFloat.pi + 0.45 : 2 * CGFloat.pi
            let start = sketchy ? CGFloat(seed(p) % 628) / 100 : 0
            let n = max(24, Int(sweep * r / step))
            return (0...n).map { i in
                let a = start + sweep * CGFloat(i) / CGFloat(n)
                let wobble: CGFloat = sketchy ? 1 + 0.035 * sin(3 * a + start) : 1
                return CGPoint(x: p[0].x + r * wobble * cos(a), y: p[0].y + r * 0.97 * wobble * sin(a))
            }
        case .line, .arrow:
            return resample(p, step: step)
        case .polygon:
            return resample(p + [p[0]], step: step)
        case .curve:
            return resample(curvePoints(p), step: step)
        }
    }

    /// A ring round a thing's box, as three points: the box's centre, the middle of its right
    /// edge and the middle of its bottom edge. A circle with two points is a true circle; with
    /// these three it is a loop that hugs the box (`loop`).
    public static func ring(_ box: CGRect) -> [CGPoint] {
        [CGPoint(x: box.midX, y: box.midY), CGPoint(x: box.maxX, y: box.midY), CGPoint(x: box.midX, y: box.maxY)]
    }

    /// The box a three-point ring goes round (whichever way up its coordinates run).
    public static func ringBox(_ p: [CGPoint]) -> CGRect? {
        guard p.count >= 3 else { return nil }
        let hw = abs(p[1].x - p[0].x), hh = abs(p[2].y - p[0].y)
        return CGRect(x: p[0].x - hw, y: p[0].y - hh, width: hw * 2, height: hh * 2)
    }

    /// How far a hugging ring stands off its box, and how round its corners are: a pill round a
    /// word or a button, a circle round a square icon, a soft-cornered box round a panel. The
    /// box's corners always stay inside the ring.
    public static func loopShape(halfWidth: CGFloat, halfHeight: CGFloat) -> (a: CGFloat, b: CGFloat, r: CGFloat) {
        let hw = max(halfWidth, 6), hh = max(halfHeight, 6)
        // Room between the thing and the ring. A thin thing (a row of text, a slim field) gets
        // 3 pt, so the ring sits in the gap between rows and doesn't strike through the lines
        // above and below (2026-11-23, a terminal's 17 pt rows); bigger things get more air.
        let pad = 3 + min(0.42 * max(0, min(hw, hh) - thinHalf + 3), 16)
        let a = hw + pad, b = hh + pad
        return (a, b, min(a, b, pad / 0.293))
    }

    /// Half the short side under which a ring's box counts as thin: under 24 pt across.
    static let thinHalf: CGFloat = 12
    /// A ring round a thin thing is drawn steady: no wobble, no overlap at the join, no breathing.
    /// A hand-drawn loop's few points of play are a third of a text row's height.
    public static func isThinRing(_ kind: ShapeKind, _ p: [CGPoint]) -> Bool {
        guard kind == .circle, let box = ringBox(p) else { return false }
        return min(box.width, box.height) / 2 < thinHalf
    }

    /// A ring's box pulled in from the screen's edge by as much as its loop would hang off it,
    /// so a thing at the very edge (a terminal's first column) is ringed whole, not cut off.
    public static func ringBox(_ box: CGRect, keptOn frame: CGRect, margin: CGFloat = 2) -> CGRect {
        let shape = loopShape(halfWidth: box.width / 2, halfHeight: box.height / 2)
        let padX = shape.a - box.width / 2, padY = shape.b - box.height / 2
        let area = frame.insetBy(dx: margin, dy: margin)
        let minX = max(box.minX, area.minX + padX), maxX = min(box.maxX, area.maxX - padX)
        let minY = max(box.minY, area.minY + padY), maxY = min(box.maxY, area.maxY - padY)
        guard maxX - minX >= 4, maxY - minY >= 4 else { return box }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// The loop a pen makes round a thing (2026-11-21, Bambu Studio: a circle round a 600 pt
    /// line of text was 620 pt tall and covered the whole dialog): a rounded outline that
    /// follows the box, walked once from the middle of its top edge, a little further when
    /// sketched so the ends overlap like a pen loop.
    static func loop(_ p: [CGPoint], sketchy: Bool, step: CGFloat) -> [CGPoint] {
        let c = p[0]
        let (a, b, r) = loopShape(halfWidth: abs(p[1].x - c.x), halfHeight: abs(p[2].y - c.y))
        let flat = a - r, tall = b - r, arc = CGFloat.pi * r / 2
        // The outline in pieces, clockwise on a screen whose y runs down: a straight run, or a
        // corner (its centre and the angle it starts from).
        enum Piece { case run(CGPoint, CGPoint), corner(CGPoint, CGFloat) }
        let pieces: [(Piece, CGFloat)] = [
            (.run(CGPoint(x: 0, y: -b), CGPoint(x: flat, y: -b)), flat),
            (.corner(CGPoint(x: flat, y: -tall), -.pi / 2), arc),
            (.run(CGPoint(x: a, y: -tall), CGPoint(x: a, y: tall)), 2 * tall),
            (.corner(CGPoint(x: flat, y: tall), 0), arc),
            (.run(CGPoint(x: flat, y: b), CGPoint(x: -flat, y: b)), 2 * flat),
            (.corner(CGPoint(x: -flat, y: tall), .pi / 2), arc),
            (.run(CGPoint(x: -a, y: tall), CGPoint(x: -a, y: -tall)), 2 * tall),
            (.corner(CGPoint(x: -flat, y: -tall), .pi), arc),
            (.run(CGPoint(x: -flat, y: -b), CGPoint(x: 0, y: -b)), flat),
        ]
        let around = pieces.reduce(0) { $0 + $1.1 }
        func at(_ distance: CGFloat) -> CGPoint {
            var d = distance.truncatingRemainder(dividingBy: around)
            for (piece, length) in pieces {
                if d > length { d -= length; continue }
                switch piece {
                case .run(let from, let to):
                    let t = length > 0 ? d / length : 0
                    return CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
                case .corner(let centre, let from):
                    let angle = from + d / r
                    return CGPoint(x: centre.x + r * cos(angle), y: centre.y + r * sin(angle))
                }
            }
            return CGPoint(x: 0, y: -b)
        }
        let sketchy = sketchy && !isThinRing(.circle, p)
        let start = sketchy ? CGFloat(seed(p) % 1000) / 1000 * around : 0
        let sweep = sketchy ? around + min(around * 0.07, 30) : around
        let n = max(24, Int(sweep / step))
        // A sketched loop breathes a little, by a few points at most however long it is.
        let breath = sketchy ? min(0.035, 3 / max(a, b)) : 0
        return (0...n).map { i in
            let q = at(start + sweep * CGFloat(i) / CGFloat(n))
            let wobble = 1 + breath * sin(3 * atan2(q.y, q.x) + start)
            return CGPoint(x: c.x + q.x * wobble, y: c.y + q.y * wobble)
        }
    }

    /// Smooth wobble across the line, so it looks drawn by hand rather than random.
    public static func jitter(_ pts: [CGPoint], seed s: Int, amount: CGFloat = 1.6) -> [CGPoint] {
        let phase = CGFloat(s % 1000) / 100
        return pts.enumerated().map { i, p in
            let t = CGFloat(i)
            return CGPoint(x: p.x + amount * (sin(t * 0.37 + phase) + 0.5 * sin(t * 0.91 + 2 * phase)),
                           y: p.y + amount * (cos(t * 0.41 + 2 * phase) + 0.5 * sin(t * 0.83 + phase)))
        }
    }

    public static func seed(_ pts: [CGPoint]) -> Int {
        abs(pts.reduce(17) { $0 &* 31 &+ Int($1.x) &* 7 &+ Int($1.y) })
    }

    /// Smooth curve through the points (quadratics using midpoints as anchors);
    /// two points get a gentle sideways bow so they still read as a curve.
    private static func curvePoints(_ p: [CGPoint]) -> [CGPoint] {
        func quad(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint) -> [CGPoint] {
            (1...16).map { i -> CGPoint in
                let t = CGFloat(i) / 16, u = 1 - t
                // Spelled out in steps: one expression is too slow for the Linux compiler.
                let uu = u * u, ut = 2 * u * t, tt = t * t
                let x = uu * a.x + ut * c.x + tt * b.x
                let y = uu * a.y + ut * c.y + tt * b.y
                return CGPoint(x: x, y: y)
            }
        }
        if p.count == 2 {
            let mid = CGPoint(x: (p[0].x + p[1].x) / 2, y: (p[0].y + p[1].y) / 2)
            let dx = p[1].x - p[0].x, dy = p[1].y - p[0].y
            return [p[0]] + quad(p[0], CGPoint(x: mid.x - dy * 0.25, y: mid.y + dx * 0.25), p[1])
        }
        var out = [p[0]]
        var from = p[0]
        for i in 1..<(p.count - 1) {
            let to = i == p.count - 2 ? p[i + 1] : CGPoint(x: (p[i].x + p[i + 1].x) / 2, y: (p[i].y + p[i + 1].y) / 2)
            out += quad(from, p[i], to)
            from = to
        }
        return out
    }

    private static func resample(_ p: [CGPoint], step: CGFloat) -> [CGPoint] {
        guard p.count > 1 else { return p }
        var out = [p[0]]
        for (a, b) in zip(p, p.dropFirst()) {
            let n = max(1, Int(hypot(b.x - a.x, b.y - a.y) / step))
            for i in 1...n {
                let t = CGFloat(i) / CGFloat(n)
                out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
            }
        }
        return out
    }
}

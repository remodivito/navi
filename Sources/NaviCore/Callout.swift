import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Where a lesson step's words go beside its ring, as a tour's callout does: below the
/// ring, or above, right or left, whichever side has room and covers no mark, slid along
/// that edge to stay on screen. Chosen once per ring (`side`), then kept (`origin`), so the
/// words hold still while they're read. Rects are in points with y up (AppKit), as on a Mac.
public enum Callout {
    public static let gap: CGFloat = 16
    public static let sides = ["below", "above", "right", "left"]

    /// Where the words go on `side`, and how far they'd hang off the screen across the
    /// ring's edge (more than zero: that side doesn't fit).
    public static func spot(_ side: Int, ring r: CGRect, size: CGSize, in f: CGRect) -> (origin: CGPoint, overflow: CGFloat) {
        let w = size.width, h = size.height
        var x: CGFloat, y: CGFloat
        switch side {
        case 0: x = r.midX - w / 2; y = r.minY - gap - h
        case 1: x = r.midX - w / 2; y = r.maxY + gap
        case 2: x = r.maxX + gap; y = r.midY - h / 2
        default: x = r.minX - gap - w; y = r.midY - h / 2
        }
        let overflow: CGFloat
        switch side {
        case 0: overflow = max(0, f.minY - y)
        case 1: overflow = max(0, y + h - f.maxY)
        case 2: overflow = max(0, x + w - f.maxX)
        default: overflow = max(0, f.minX - x)
        }
        x = min(max(x, f.minX), f.maxX - w)
        y = min(max(y, f.minY), f.maxY - h)
        return (CGPoint(x: x, y: y), overflow)
    }

    /// How bad `side` is: off the screen worst, then over the ring, then over other marks
    /// (the ring's label, Navi's light), then the order of preference.
    public static func cost(_ side: Int, ring r: CGRect, size: CGSize, in f: CGRect, marks: [CGRect]) -> CGFloat {
        let (p, overflow) = spot(side, ring: r, size: size, in: f)
        let box = CGRect(origin: p, size: size)
        func covered(_ m: CGRect) -> CGFloat { let i = box.intersection(m); return i.isNull ? 0 : i.width * i.height }
        return overflow * 1000 + covered(r.insetBy(dx: -6, dy: -6)) * 50 + marks.reduce(0) { $0 + covered($1) } + CGFloat(side) * 40
    }

    /// The side for a ring: the best, or `kept` unless it has become much worse (the words grew).
    public static func side(ring r: CGRect, size: CGSize, in f: CGRect, marks: [CGRect], kept: Int? = nil) -> Int {
        let costs = (0..<4).map { cost($0, ring: r, size: size, in: f, marks: marks) }
        let best = costs.indices.min { costs[$0] < costs[$1] }!
        if let kept, costs[kept] <= costs[best] + 2000 { return kept }
        return best
    }
}

import Foundation
#if canImport(CoreGraphics)
import CoreGraphics   // CGPoint and CGRect; on Windows and Linux they come with Foundation
#endif

/// Where a mark's label pill goes. The rule: a label never covers its mark (the
/// ring, the highlight box, the dot). It sits outside, on a side with room, inside
/// the screen and clear of the caption and other labels; if no side fits, there is
/// no label, since a pill over the button spoils the very thing it names.
/// Rects are bottom-left origin, as the overlay draws them.
public enum LabelPlace {
    public enum Side: CaseIterable { case right, above, left, below }

    /// Space between the mark and its label, and between a label and the screen's edge.
    public static let gap: CGFloat = 6, margin: CGFloat = 8
    /// A preferred side is kept only with at least this much to spare; otherwise the side with the most room wins.
    static let comfort: CGFloat = 40

    /// The label's frame, or nil when no side fits. `prefer`: sides to use first when they have room.
    public static func place(_ size: CGSize, beside mark: CGRect, in bounds: CGRect,
                             avoid: [CGRect] = [], prefer: [Side]) -> CGRect? {
        let area = bounds.insetBy(dx: margin, dy: margin)
        guard size.width <= area.width, size.height <= area.height else { return nil }
        let rooms = Dictionary(uniqueKeysWithValues: Side.allCases.map { ($0, room($0, size, mark, area)) })
        let comfy = prefer.filter { rooms[$0]! >= comfort }
        let rest = Side.allCases.filter { !comfy.contains($0) }.sorted { rooms[$0]! > rooms[$1]! }
        for side in comfy + rest where rooms[side]! >= 0 {
            if let r = spot(side, size, mark, area, avoid) { return r }
        }
        return nil
    }

    /// The sides a click target's label prefers: to its right in open space; near an
    /// edge, above it or towards the middle of the screen.
    public static func targetSides(_ size: CGSize, beside mark: CGRect, in bounds: CGRect) -> [Side] {
        // A wide control (a whole drop-down or field): beside its end the label would sit far
        // from the words it names, off the dialog; it goes along the control's top edge instead.
        if mark.width > size.width * 2.5 { return [.above, .below] }
        let nearX = mark.minX - bounds.minX < size.width + comfort || bounds.maxX - mark.maxX < size.width + comfort
        let nearY = mark.minY - bounds.minY < size.height * 2 || bounds.maxY - mark.maxY < size.height * 2
        guard nearX || nearY else { return [.right, .above] }
        return [.above, mark.midX > bounds.midX ? .left : .right]
    }

    /// Spare space on a side once the label is in it (negative: it doesn't fit).
    static func room(_ side: Side, _ size: CGSize, _ mark: CGRect, _ area: CGRect) -> CGFloat {
        switch side {
        case .right: return area.maxX - (mark.maxX + gap) - size.width
        case .left: return (mark.minX - gap) - area.minX - size.width
        case .above: return area.maxY - (mark.maxY + gap) - size.height
        case .below: return (mark.minY - gap) - area.minY - size.height
        }
    }

    /// The first spot on a side that's clear of everything to avoid: beside the mark,
    /// then slid along it, then a step further out.
    static func spot(_ side: Side, _ size: CGSize, _ mark: CGRect, _ area: CGRect, _ avoid: [CGRect]) -> CGRect? {
        let across = side == .left || side == .right
        let along = across ? size.height + gap : size.width / 2 + gap
        let out = across ? size.width + gap : size.height + gap
        for k in 0..<3 {
            for j in [0, 1, -1, 2, -2, 3, -3] {
                var r = CGRect(origin: .zero, size: size)
                switch side {
                case .right: r.origin = CGPoint(x: mark.maxX + gap + CGFloat(k) * out, y: mark.midY - size.height / 2)
                case .left: r.origin = CGPoint(x: mark.minX - gap - size.width - CGFloat(k) * out, y: mark.midY - size.height / 2)
                case .above: r.origin = CGPoint(x: mark.width >= size.width ? mark.minX : mark.midX - size.width / 2,
                                                y: mark.maxY + gap + CGFloat(k) * out)
                case .below: r.origin = CGPoint(x: mark.width >= size.width ? mark.minX : mark.midX - size.width / 2,
                                                y: mark.minY - gap - size.height - CGFloat(k) * out)
                }
                // Slide along the side, kept on screen; never further out than the screen.
                if across {
                    r.origin.y = min(max(r.origin.y + CGFloat(j) * along, area.minY), area.maxY - size.height)
                } else {
                    r.origin.x = min(max(r.origin.x + CGFloat(j) * along, area.minX), area.maxX - size.width)
                }
                guard area.contains(r), !r.intersects(mark),
                      !avoid.contains(where: { $0.insetBy(dx: -3, dy: -3).intersects(r) }) else { continue }
                return r
            }
        }
        return nil
    }
}

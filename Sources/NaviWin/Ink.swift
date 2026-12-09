import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Something the render thread draws above the marks: the caption, the type
/// bar, the topic pill. Its state changes under the scene's lock.
protocol PanelView: AnyObject {
    func advance(to now: Double, scene: Scene)
    func shows(on d: Display, at now: Double) -> Bool
    func draw(with pen: Pen, at now: Double)
}

/// Navi's look for panels (Look.swift on the Mac): the ink pane, Figtree words,
/// capsule buttons and the owl, in global points.
enum Ink {
    static var warmWhite: Colour { Tokens.shared.colours.warmWhite }
    static let kicker = Colour(rgb: [0.94, 0.67, 0.37])
    static let white = Colour(hex: "#FFFFFF")

    /// Text sizes in points, measured once per text and style. Any thread: the
    /// render thread measures carets as it draws.
    private static var sizes: [String: CGSize] = [:]
    private static let sizesLock = NSLock()
    static func measure(_ text: String, size: Double, weight: Int32 = 500, family: [WCHAR] = Fonts.interface, wrap: Double = 0) -> CGSize {
        let key = "\(text)|\(size)|\(weight)|\(wrap)|\(family.count)"
        sizesLock.lock()
        let known = sizes[key]
        sizesLock.unlock()
        if let known { return known }
        let t = Array(text.utf16)
        var w: Float = 0, h: Float = 0
        _ = nw_text_measure(t, Int32(t.count), family, Float(size), weight, Float(wrap), &w, &h)
        let s = CGSize(width: Double(w), height: Double(h))
        sizesLock.lock()
        if sizes.count > 4000 { sizes = [:] }
        sizes[key] = s
        sizesLock.unlock()
        return s
    }

    /// The ink pane over `r` (global points), with the light's catch if `glow` is given.
    static func pane(_ r: CGRect, radius: Double, opacity: Double, glow: (at: CGPoint, colour: Colour, alpha: Double)?, pen: Pen) {
        let t = Tokens.shared.pane, k = Float(pen.k)
        let (x, y) = pen.px(CGPoint(x: r.minX, y: r.maxY))
        var p = NWPane()
        p.x = x.rounded(); p.y = y.rounded()
        p.w = (Float(r.width) * k).rounded(); p.h = (Float(r.height) * k).rounded()   // whole device pixels
        p.radius = Float(radius) * k
        p.opacity = Float(opacity)
        p.fill = Pen.nw(t.fill, 1)
        p.hairline = Pen.nw(t.hairline, 1)
        p.sheenAlpha = Float(t.sheen.components.a)
        p.sheenDepth = Float(t.sheenDepth) * k
        p.shadowOpacity = Float(t.shadow.opacity)
        p.shadowBlur = Float(t.shadow.radius * 2) * k
        p.shadowOffset = Float(-t.shadow.offsetY) * k
        if let glow {
            let (gx, gy) = pen.px(glow.at)
            p.catchX = gx; p.catchY = gy
            p.catchRadius = Float(t.catchRadius) * k
            p.catchColour = Pen.nw(glow.colour, glow.alpha)
        }
        nw_pane(pen.surface, &p)
    }

    /// Text with its top-left at `p` (global points).
    static func text(_ s: String, at p: CGPoint, size: Double, weight: Int32 = 500, colour: Colour, alpha: Double,
                     family: [WCHAR] = Fonts.interface, wrap: Double = 0, pen: Pen) {
        guard alpha > 0.001, !s.isEmpty else { return }
        let (x, y) = pen.px(p)
        let t = Array(s.utf16), k = Float(pen.k)
        nw_text(pen.surface, t, Int32(t.count), family, Float(size) * k, weight, x.rounded(), y.rounded(), Float(wrap) * k,
                Pen.nw(colour, alpha), NWColor(), 0)
    }

    static func box(_ r: CGRect, radius: Double, fill: Colour?, fillAlpha: Double, stroke: Colour?, strokeAlpha: Double, width: Double, pen: Pen) {
        let (x, y) = pen.px(CGPoint(x: r.minX, y: r.maxY))
        let k = Float(pen.k)
        nw_round_rect(pen.surface, x, y, Float(r.width) * k, Float(r.height) * k, Float(radius) * k,
                      fill.map { Pen.nw($0, fillAlpha) } ?? NWColor(), stroke.map { Pen.nw($0, strokeAlpha) } ?? NWColor(), Float(width) * k)
    }

    /// An InkButton: Figtree 13 medium in a capsule 30 tall; quiet is warm white
    /// on white at 9% with a hairline, primary is white on ink.
    static func buttonSize(_ title: String) -> CGSize { CGSize(width: ceil(measure(title, size: 13).width) + 30, height: 30) }

    static func button(_ title: String, in r: CGRect, primary: Bool, alpha: Double, pen: Pen) {
        let t = Tokens.shared
        box(r, radius: r.height / 2, fill: primary ? t.colours.ink : white, fillAlpha: (primary ? 1 : 0.09) * alpha,
            stroke: primary ? nil : t.pane.hairline, strokeAlpha: primary ? 0 : t.pane.hairline.components.a * alpha, width: 1, pen: pen)
        let size = measure(title, size: 13)
        text(title, at: CGPoint(x: r.midX - size.width / 2, y: r.midY + size.height / 2), size: 13, colour: primary ? white : warmWhite,
             alpha: alpha, pen: pen)
    }

    /// The owl's sprite, `pixel` points a sprite pixel, its top-left at `p`; `rows` limits it to the head.
    static func owl(_ frame: Owl.Frame, at p: CGPoint, pixel: Double, alpha: Double, rows: Int = 11, pen: Pen) {
        guard alpha > 0.01 else { return }
        let k = Float(pen.k)
        let size = Float(pixel) * k
        func dot(_ col: Int, _ row: Int, _ c: Character) {
            guard let colour = Owl.colours[c] else { return }
            let (x, y) = pen.px(CGPoint(x: p.x + Double(col) * pixel, y: p.y - Double(row) * pixel))
            nw_round_rect(pen.surface, x.rounded(), y.rounded(), size.rounded(.up), size.rounded(.up), 0, Pen.nw(colour, alpha), NWColor(), 0)
        }
        for (r, line) in frame.grid.prefix(rows).enumerated() {
            for (c, ch) in line.enumerated() where ch != "." { dot(c + frame.dx, r + frame.dy, ch) }
        }
        if rows >= 11 {
            for e in frame.extras { dot(e.x - Owl.origin.x, e.y - Owl.origin.y, e.c) }
        }
    }
}

/// A value easing towards a target on the settle curve.
/// A value easing to a target. What it is at any moment is worked out from the clock alone
/// (`value(now)`), never stepped by a timer or a frame: once its time has passed it is the
/// target exactly, however few frames were drawn meanwhile. So nothing Navi shows on Windows
/// depends on a fade having run (the Mac needed `Fade.swift` for that).
struct Eased {
    var from: Double, to: Double, at: Double, over: Double
    init(_ v: Double) { (from, to, at, over) = (v, v, 0, 0) }
    func value(_ now: Double) -> Double {
        guard over > 0 else { return to }
        let r = max(0, min(1, (now - at) / over))
        return from + (to - from) * Bezier.settle(r)
    }
    mutating func go(_ target: Double, over seconds: Double, now: Double) {
        guard target != to else { return }
        from = value(now)
        to = target
        at = now
        over = Motion.reduce ? min(seconds, 0.1) : seconds
    }
}

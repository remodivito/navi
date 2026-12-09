import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// The caption as the render thread draws it: the Mac's Caption, number for
/// number. Laid out once per sentence on the main thread, so lighting words
/// never changes its size; placed and moved each frame here.
final class CaptionView: PanelView {
    enum Style { case status, answer, listening }
    struct Word {
        var text: String
        var x: Double, y: Double            // from the text origin, y down
        var weight: Int32
        var colour: Colour                  // final colour
        var from: Colour                    // colour as it lights (answer style)
        var litAt: Double?
    }

    var style = Style.status
    var words: [Word] = []
    var prior: String?                      // earlier sentences, already joined
    var priorHeight = 0.0
    var kicker: String?
    var size = CGSize.zero                  // the pane's target size
    var textX = 15.0, topInset = 12.0
    var column = 292.0
    var opacity = Eased(0)
    var dim = Eased(1)
    var docked = false
    var hold: CGPoint?                      // `near`: the pane holds beside it
    var anchor = CGPoint.zero               // where it was asked to appear (no light)
    var owl: Owl.Frame?
    var owlFront = false                    // status: the owl leads the line
    var shimmer = false
    var answering = false
    var answer = "", cursor = 0
    /// What the empty line says: "Your answer" for a practice question, "Reply…" for a reply.
    var answerPlaceholder = "Your answer"
    /// The line is up but the keys are their app's (they clicked away): no caret, and it says how to come back.
    var answerLeft = false
    var chips: [(title: String, frame: CGRect)] = []   // relative to the pane's top-left, y down
    /// A small link under the words ("Don't keep this"), and whether the pointer is on it.
    var link: String?
    var linkHover = false
    /// Holding something to click (a link, the download card): it stays where it is rather
    /// than following the light, which follows the pointer towards it.
    var pinned = false
    /// A lesson step's ring (global points): the words sit beside it, on `ringSide` once chosen.
    var ring: CGRect?
    var ringSide: Int?
    /// How see-through the words are made: an open menu under them, or the pointer on them beside a ring.
    var veil = Eased(1)
    static let linkHeight = 22.0
    /// A file offered for download, under the words (OfferCard.height tall, above the bottom padding).
    var offer: OfferCard?
    /// Resting under the words: how to reply ("Tap right Ctrl to reply"), keys left with their app.
    var rest: String?
    /// A waiting lesson's choices, under the resting line (relative to the pane's top-left, y down).
    var choices: [(title: String, frame: CGRect)] = []
    /// The Mac's AnswerRow: 26 for the resting line, 28 more for the chips under it.
    static let restHeight = 26.0, choiceRowHeight = 28.0
    static func restRoom(resting: Bool, choices: Bool) -> Double { resting ? restHeight + (choices ? choiceRowHeight : 0) : 0 }
    /// The room the resting row takes, above the bottom padding.
    var restRoom: Double { Self.restRoom(resting: rest != nil, choices: !choices.isEmpty) }
    /// Docked on this display whatever the light is doing (a lesson waiting after they left its app).
    var dockOn: ScreenID?

    /// The calm pane (2026-11-19; the Mac's `Caption.calm`): it settles on empty space, keeps one
    /// place and one width per answer, and its size and place ride one spring. Off: as it was.
    static var calm = true
    /// Where there is text or controls on screen, from the last look (checks give their own).
    var inkMaps: () -> [InkMap] = { InkMap.latest }

    // Moved here each frame.
    private(set) var origin = CGPoint.zero  // the pane's top-left, global points
    private(set) var current = CGSize.zero
    private var vel = Vec()
    private var sizeVel = Vec()
    private var spot = -1
    private var last: Double?
    var placedOnce = false

    var frame: CGRect { CGRect(x: origin.x, y: origin.y - current.height, width: current.width, height: current.height) }

    func shows(on d: Display, at now: Double) -> Bool {
        opacity.value(now) > 0.001 && d.points.intersects(frame.insetBy(dx: -30, dy: -30))
    }

    /// Where the pane would like to be, and the spring that takes it there.
    func advance(to now: Double, scene: Scene) {
        let dt = min(0.05, now - (last ?? now))
        last = now
        guard opacity.to > 0 || opacity.value(now) > 0 else { placedOnce = false; return }
        let light = scene.light.map { $0.value($0.alpha, now) > 0.05 ? $0.pos : nil } ?? nil
        if !placedOnce { spot = -1 }   // a pane coming up picks its place afresh
        let target = docked ? dockOrigin(scene: scene)
            : pinned && placedOnce ? origin
            : ring.map { beside($0, scene: scene, light: light) }
            ?? place(near: hold ?? light ?? CGPoint(x: anchor.x + 22, y: anchor.y - 26), scene: scene)
        if !placedOnce || Motion.reduce {
            origin = target
            current = size
            vel = Vec()
            sizeVel = Vec()
            placedOnce = true
            return
        }
        // Position: response 0.42 s; damping 0.85, or none to spare when calm.
        let calm = Self.calm
        let k = pow(2 * Double.pi / 0.42, 2), c = 4 * Double.pi * (calm ? 1 : 0.85) / 0.42
        let n = max(1, Int(dt / 0.002)), h = dt / Double(n)
        var x = Double(origin.x), y = Double(origin.y)
        var w = Double(current.width), hh = Double(current.height)
        let tw = Double(size.width), th = Double(size.height)
        for _ in 0..<n {
            vel.dx += (k * (Double(target.x) - x) - c * vel.dx) * h
            vel.dy += (k * (Double(target.y) - y) - c * vel.dy) * h
            x += vel.dx * h
            y += vel.dy * h
            // Calm: the size rides the same spring as the place. The place depends on the size (the
            // pane hangs from the corner nearest Navi), so on one spring that corner holds still
            // while the far edges grow; eased apart, it wobbled with every new sentence.
            if calm {
                sizeVel.dx += (k * (tw - w) - c * sizeVel.dx) * h
                sizeVel.dy += (k * (th - hh) - c * sizeVel.dy) * h
                w += sizeVel.dx * h
                hh += sizeVel.dy * h
            }
        }
        if hypot(Double(target.x) - x, Double(target.y) - y) < 0.3 && hypot(vel.dx, vel.dy) < 1 { x = Double(target.x); y = Double(target.y); vel = Vec() }
        origin = CGPoint(x: x, y: y)
        if calm {
            if abs(tw - w) < 0.3 && abs(th - hh) < 0.3 && hypot(sizeVel.dx, sizeVel.dy) < 1 { w = tw; hh = th; sizeVel = Vec() }
        } else {
            // Size: a quarter of the way per 60 Hz frame.
            let f = 1 - pow(0.75, dt * 60)
            w += (tw - w) * f
            hh += (th - hh) * f
            if abs(w - tw) < 0.5 { w = tw }
            if abs(hh - th) < 0.5 { hh = th }
        }
        current = CGSize(width: w, height: hh)
    }

    /// Whether a pane already up stays where it is for the next sentence, which is about `next`
    /// (nil: nothing on screen). It moves only when that is far from the words.
    static func staysPut(pane: CGRect, next: CGPoint?) -> Bool {
        guard let next else { return true }
        let dx = max(Double(pane.minX - next.x), 0, Double(next.x - pane.maxX)), dy = max(Double(pane.minY - next.y), 0, Double(next.y - pane.maxY))
        return hypot(dx, dy) <= reach
    }
    /// How far from the words a thing can be shown before they move over to it.
    static let reach = 520.0
    /// How far out the pane may step from beside Navi, nearest first: sideways and up or down
    /// on their own, to reach empty space past a block of text.
    static let steps: [CGSize] = {
        var all: [CGSize] = []
        for x in [0.0, 60, 120, 200, 300, 420, 560] { for y in [0.0, 45, 90, 150, 230] { all.append(CGSize(width: x, height: y)) } }
        return all.sorted { hypot($0.width, $0.height) < hypot($1.width, $1.height) }
    }()
    /// What a point of distance from Navi costs, in square points of covered text.
    static let farCost = 8.0
    /// The room the pane likes to keep between itself and text.
    static let berth = 44.0

    /// Spots around the light: below-right, above-right, below-left, above-left, each further
    /// out (calm: `steps`, sideways and up or down on their own; else the Mac's old 36 along the
    /// diagonal). The cheapest wins, with a 400 hysteresis. Calm, text and controls under the
    /// pane cost as a mark does, and text within a short berth of it costs a little.
    private func place(near l: CGPoint, scene: Scene) -> CGPoint {
        let w = Double(size.width), h = Double(size.height)
        let display = Displays.display(at: l, in: scene.displays)
        let work = (display?.workPoints ?? CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6)).insetBy(dx: 8, dy: 8)
        let marks = scene.liveAreas.map { $0.insetBy(dx: -10, dy: -10) }
        let calm = Self.calm
        let maps = calm ? inkMaps() : []
        func rect(_ i: Int) -> CGRect {
            let side = i % 4
            let out = calm ? Self.steps[i / 4] : CGSize(width: Double(i / 4) * 45, height: Double(i / 4) * 45)
            let right = side == 0 || side == 1, below = side == 0 || side == 2
            var x = right ? Double(l.x) + 16 + Double(out.width) : Double(l.x) - 16 - w - Double(out.width)
            var y = below ? Double(l.y) - 10 - h - Double(out.height) : Double(l.y) + 14 + Double(out.height)   // bottom edge
            x = min(max(x, Double(work.minX)), Double(work.maxX) - w)
            y = min(max(y, Double(work.minY)), Double(work.maxY) - h)
            return CGRect(x: x, y: y, width: w, height: h)
        }
        func cost(_ i: Int) -> Double {
            let r = rect(i)
            var c = marks.reduce(0.0) { sum, m in
                let o = r.intersection(m)
                return o.isNull || o.width <= 0 || o.height <= 0 ? sum : sum + Double(o.width * o.height)
            }
            if r.insetBy(dx: -6, dy: -6).contains(l) { c += w * h }
            guard calm else { return c + Double(i % 4) * 30 + Double(i / 4) * 260 }
            // Hard under a block of code is where the next line of it will be typed: text close by counts too.
            let halo = r.insetBy(dx: -Self.berth, dy: -Self.berth)
            let over = InkMap.busy(in: r.insetBy(dx: -6, dy: -6), on: maps) * (w + 12) * (h + 12)
                + InkMap.busy(in: halo, on: maps) * Double(halo.width * halo.height) * 0.3
            let s = Self.steps[i / 4]
            return c + over + Double(i % 4) * 30 + hypot(Double(s.width), Double(s.height)) * Self.farCost
        }
        let n = calm ? Self.steps.count * 4 : 36
        if spot >= n { spot = -1 }
        let costs = (0..<n).map(cost)
        let best = costs.indices.min { costs[$0] < costs[$1] }!
        if spot < 0 || costs[best] + 400 < costs[spot] { spot = best }
        let r = rect(spot)
        return CGPoint(x: r.minX, y: r.maxY)
    }

    /// Beside a lesson step's ring, as a tour's callout: below, above, right or left, whichever
    /// has room and covers no mark (the ring's label, Navi's light), chosen once per ring.
    private func beside(_ r: CGRect, scene: Scene, light: CGPoint?) -> CGPoint {
        guard let f = Displays.display(at: CGPoint(x: r.midX, y: r.midY), in: scene.displays)?.workPoints.insetBy(dx: 8, dy: 8)
        else { return origin }
        var marks = scene.liveAreas.filter { !r.insetBy(dx: -24, dy: -24).contains($0) }
        if let light { marks.append(CGRect(x: light.x - 20, y: light.y - 20, width: 40, height: 40)) }
        var side = Callout.side(ring: r, size: size, in: f, marks: marks, kept: ringSide)
        // Chosen afresh for this ring: if that side lies over text and another is clear of it
        // (and of the marks), the words go there instead.
        let maps = Self.calm && ringSide == nil ? inkMaps() : []
        if !maps.isEmpty {
            func spot(_ i: Int) -> CGRect { CGRect(origin: Callout.spot(i, ring: r, size: size, in: f).origin, size: size) }
            func over(_ i: Int) -> Double { InkMap.busy(in: spot(i).insetBy(dx: -6, dy: -6), on: maps) }
            let free = [0, 1, 2, 3].filter { i in !marks.contains { $0.intersects(spot(i)) } && !spot(i).intersects(r) }
            if let clearest = free.min(by: { over($0) < over($1) }), over(side) > 0.1, over(clearest) + 0.08 < over(side) { side = clearest }
        }
        ringSide = side
        let o = Callout.spot(side, ring: r, size: size, in: f).origin
        return CGPoint(x: o.x, y: o.y + size.height)
    }

    /// Docked: centred under the top edge of the light's (or pointer's) display, 8 pt down.
    private func dockOrigin(scene: Scene) -> CGPoint {
        let at = scene.light?.pos ?? anchor
        let d = scene.displays.first { $0.id == dockOn }?.points ?? Displays.display(at: at, in: scene.displays)?.points ?? .zero
        return CGPoint(x: d.midX - Double(size.width) / 2, y: d.maxY - 8)
    }

    func draw(with pen: Pen, at now: Double) {
        let o = opacity.value(now) * veil.value(now)
        guard o > 0.001 else { return }
        let f = frame
        let light = pen.display.points.contains(f.origin) ? nil as CGPoint? : nil
        _ = light
        Ink.pane(f, radius: docked ? 18 : Tokens.shared.caption.radius, opacity: o, glow: catchLight(), pen: pen)
        let d = dim.value(now)
        let top = Double(f.maxY) - topInset
        let left = Double(f.minX) + textX
        // The owl: leading a status, or tucked (head only) beside an answer.
        if let owl {
            if owlFront {
                Ink.owl(owl, at: CGPoint(x: Double(f.minX) + textX - 24, y: top - 2), pixel: 1.5, alpha: o, pen: pen)
            } else {
                Ink.owl(owl, at: CGPoint(x: Double(f.minX) + (docked ? 18 : 5), y: Double(f.maxY) - (docked ? 3 : 4)),
                        pixel: 1.5, alpha: 0.55 * o, rows: 5, pen: pen)
            }
        }
        var y = top
        if let prior {
            Ink.text(prior, at: CGPoint(x: left, y: y), size: Tokens.shared.caption.priorFontSize, weight: 400, colour: Ink.white,
                     alpha: 0.45 * o * (d < 1 ? 0.5 / 0.55 * d : 1), wrap: column, pen: pen)
            y -= priorHeight - (kicker == nil ? 0 : 0)
        }
        if let kicker {
            // The first line of the text column, as the Mac's, clear of the tucked owl above it.
            Ink.text(kicker, at: CGPoint(x: left, y: y), size: 10.5, weight: 600, colour: Ink.kicker, alpha: 0.95 * o, pen: pen)
            y -= 19
        }
        let fontSize = Tokens.shared.caption.fontSize
        for w in words {
            guard let lit = w.litAt, now >= lit else { continue }
            let t = now - lit
            var a = min(1, t / (Motion.reduce ? 0.1 : 0.22))
            var rise = 0.0
            var colour = w.colour
            if style == .answer {
                rise = 3 * (1 - Bezier.settle(min(1, t / 0.3)))
                colour = Self.mix(w.from, w.colour, Bezier.settle(min(1, t / 0.6)))
            }
            if shimmer {
                // A band of light sweeping across "Looking…" every 1.5 s.
                let phase = (now / 1.5).truncatingRemainder(dividingBy: 1) * 2.2 - 0.6
                let at = w.x / max(1, column)
                a *= 0.4 + 0.6 * max(0, 1 - abs(at - phase) / 0.3)
            }
            Ink.text(w.text, at: CGPoint(x: left + w.x, y: y - w.y - rise), size: fontSize, weight: w.weight, colour: colour,
                     alpha: a * o * d, pen: pen)
        }
        if answering { drawAnswerRow(in: f, alpha: o, pen: pen, now: now) } else if let rest { drawRestRow(rest, in: f, alpha: o, pen: pen) }
        if closeShown { drawClose(alpha: o, pen: pen, now: now) }
        let linkRoom = link == nil ? 0 : Self.linkHeight
        if let offer { offer.draw(in: CGRect(x: Double(f.minX) + textX, y: Double(f.minY) + bottomInset + linkRoom + restRoom, width: Double(f.width) - textX - rightInset,
                                             height: OfferCard.height), alpha: o, pen: pen, now: now) }
        if let link, let r = linkFrame {
            // Underlined soft text; lamp-coloured under the pointer.
            let colour = linkHover ? Tokens.shared.colours.lamp : Ink.warmWhite
            let a = (linkHover ? 1 : 0.55) * o
            Ink.text(link, at: CGPoint(x: r.minX, y: r.maxY - 2), size: 12, weight: 500, colour: colour, alpha: a, pen: pen)
            Ink.box(CGRect(x: r.minX, y: r.minY + 3, width: r.width, height: 1), radius: 0, fill: colour, fillAlpha: 0.5 * a,
                    stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
        }
    }
    var bottomInset = 10.0, rightInset = 15.0

    // MARK: The ×

    /// The × on a finished answer, and whether the pointer is on it.
    var closeShown = false
    var closeHover = false
    static let closeSize = 22.0
    /// Where the × sits, in global points (y up): the pane's top right corner, as the Mac's `closeFrame`.
    var closeFrame: CGRect {
        let f = frame
        let c = CGPoint(x: Double(f.maxX) - (docked ? 14 : 12), y: Double(f.maxY) - (docked ? topInset + 9 : 12))
        return CGRect(x: c.x - Self.closeSize / 2, y: c.y - Self.closeSize / 2, width: Self.closeSize, height: Self.closeSize)
    }

    /// A faint cross; brighter on a disc under the pointer, and on a disc of its own when the pane has
    /// thinned out (`veil`), so it stays readable.
    private func drawClose(alpha o: Double, pen: Pen, now: Double) {
        let r = closeFrame
        let backed = veil.value(now) < 0.99
        let shown = opacity.value(now)   // the × isn't veiled with the words
        if backed || closeHover {
            Ink.box(r.insetBy(dx: 2, dy: 2), radius: (Self.closeSize - 4) / 2, fill: backed ? Colour(hex: "#121216") : Ink.white,
                    fillAlpha: (backed ? 0.92 : 0.12) * shown, stroke: backed ? Ink.warmWhite : nil,
                    strokeAlpha: (closeHover ? 0.4 : 0.18) * shown, width: 1, pen: pen)
        }
        let arm = 3.6, c = CGPoint(x: r.midX, y: r.midY)
        let a = (closeHover ? 0.95 : backed ? 0.7 : 0.45) * shown
        pen.polyline([CGPoint(x: c.x - arm, y: c.y - arm), CGPoint(x: c.x + arm, y: c.y + arm)], width: 1.6, Pen.nw(Ink.warmWhite, a))
        pen.polyline([CGPoint(x: c.x - arm, y: c.y + arm), CGPoint(x: c.x + arm, y: c.y - arm)], width: 1.6, Pen.nw(Ink.warmWhite, a))
        _ = o
    }

    /// Where the link sits, in global points (y up): left under the words, on the bottom line.
    var linkFrame: CGRect? {
        guard let link else { return nil }
        let f = frame, w = Double(Ink.measure(link, size: 12, weight: 500).width) + 4
        return CGRect(x: Double(f.minX) + textX, y: Double(f.minY) + bottomInset + restRoom, width: w, height: 18)
    }

    /// The resting row: a hairline, then how to reply in quiet type, then a waiting lesson's chips.
    /// Placed from the pane's top by its settled size, as the chips' click targets are.
    private func drawRestRow(_ how: String, in f: CGRect, alpha o: Double, pen: Pen) {
        let rowTop = Double(f.maxY) - (Double(size.height) - (bottomInset - 2) - restRoom)
        let x = Double(f.minX) + textX, w = Double(f.width) - textX - rightInset
        Ink.box(CGRect(x: x, y: rowTop - 0.5, width: w, height: 0.5), radius: 0, fill: Ink.warmWhite, fillAlpha: 0.16 * o,
                stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
        Ink.text(how, at: CGPoint(x: x, y: rowTop - 5), size: 12, weight: 500, colour: Ink.warmWhite, alpha: 0.32 * o, pen: pen)
        drawChips(choices, in: f, alpha: o, pen: pen)
    }

    /// Chips under the words: 22 tall capsules with a hairline edge, as the Mac's.
    private func drawChips(_ chips: [(title: String, frame: CGRect)], in f: CGRect, alpha o: Double, pen: Pen) {
        for chip in chips {
            let r = CGRect(x: Double(f.minX) + chip.frame.minX, y: Double(f.maxY) - chip.frame.maxY, width: chip.frame.width, height: chip.frame.height)
            Ink.box(r, radius: 11, fill: nil, fillAlpha: 0, stroke: Ink.white, strokeAlpha: 0.3 * o, width: 0.5, pen: pen)
            let s = Ink.measure(chip.title, size: 11.5)
            Ink.text(chip.title, at: CGPoint(x: r.midX - s.width / 2, y: r.midY + s.height / 2), size: 11.5, colour: Ink.white, alpha: 0.78 * o, pen: pen)
        }
    }

    private func catchLight() -> (at: CGPoint, colour: Colour, alpha: Double)? {
        guard let light = catchAt else { return nil }
        return (light, catchColour, catchAlpha)
    }
    var catchAt: CGPoint?
    var catchColour = Tokens.shared.colours.ink
    var catchAlpha = 0.20

    /// Where the line's field is, in global points: a click there gives it the keys again.
    var answerFieldFrame: CGRect {
        let f = frame
        return CGRect(x: Double(f.minX) + textX, y: Double(f.minY) + Self.fieldBottom, width: Double(f.width) - textX - 15, height: 28)
    }

    /// The answer row, 64 tall, up from 8 above the pane's bottom (the Mac's `AnswerRow`): the
    /// rule, the field with its underline, then the chips under it.
    static let rowBottom = 8.0, rowHeight = 64.0
    /// The field's band, from the pane's bottom: above the chips (which end 24 up the row).
    static let fieldBottom = rowBottom + 28
    /// Where the chips sit, from the pane's bottom: 2 up the row, 22 tall.
    static let chipBottom = rowBottom + 2

    private func drawAnswerRow(in f: CGRect, alpha o: Double, pen: Pen, now: Double) {
        let rowTop = Double(f.minY) + Self.rowBottom + Self.rowHeight
        let x = Double(f.minX) + textX, w = Double(f.width) - textX - 15
        Ink.box(CGRect(x: x, y: rowTop - 0.5, width: w, height: 0.5), radius: 0, fill: Ink.warmWhite, fillAlpha: 0.16 * o,
                stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
        drawChips(chips, in: f, alpha: o, pen: pen)
        // The words' top, 10 under the rule: the field is the upper part of the row, the chips under it.
        let fieldTop = rowTop - 10
        if answer.isEmpty {
            Ink.text(answerLeft ? "Click here or tap the key to type" : answerPlaceholder, at: CGPoint(x: x, y: fieldTop), size: 14,
                     colour: Ink.warmWhite, alpha: 0.38 * o, pen: pen)
        } else {
            Ink.text(answer, at: CGPoint(x: x, y: fieldTop), size: 14, colour: Ink.warmWhite, alpha: (answerLeft ? 0.7 : 1) * o, pen: pen)
        }
        // The caret, blinking, while the line has the keys.
        if !answerLeft, (now * 2).truncatingRemainder(dividingBy: 2) < 1.2 {
            let before = Ink.measure(String(answer.prefix(cursor)) + "|", size: 14).width - Ink.measure("|", size: 14).width
            Ink.box(CGRect(x: x + before, y: fieldTop - 18, width: 1.2, height: 17), radius: 0, fill: Ink.warmWhite, fillAlpha: o,
                    stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
        }
        let ret = Ink.measure("↩", size: 12)
        Ink.text("↩", at: CGPoint(x: x + w - ret.width, y: fieldTop - 2), size: 12, colour: Ink.white, alpha: 0.4 * o, pen: pen)
        Ink.box(CGRect(x: x, y: fieldTop - 20 - 3 - 1.5, width: min(140, w), height: 1.5), radius: 0.75, fill: Ink.kicker,
                fillAlpha: 0.85 * o, stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
    }

    static func mix(_ a: Colour, _ b: Colour, _ t: Double) -> Colour {
        let x = a.components, y = b.components
        return Colour(rgb: [x.r + (y.r - x.r) * t, x.g + (y.g - x.g) * t, x.b + (y.b - x.b) * t], alpha: x.a + (y.a - x.a) * t)
    }
}

/// Navi's words for the engine (Shell.Caption). Main thread.
/// A file Navi offers to download, inside the caption under the sentence offering it
/// (the Mac's OfferRow): a file icon, the name, "size · host", then Not now / Download;
/// while it downloads a lamp-coloured progress line; then "Saved to Downloads".
struct OfferCard {
    static let height = 78.0, minWidth = 250.0
    enum Phase: Equatable { case asking, downloading, saved, failed(String) }
    var file: String
    var size: Int64?
    var host: String
    var phase = Phase.asking
    var progress = Eased(0.04)

    var detail: String {
        switch phase {
        case .asking: return [size.map(Self.bytes), host].compactMap { $0 }.joined(separator: " · ")
        case .downloading: return "Downloading from \(host)…"
        case .saved: return "Saved to Downloads"
        case let .failed(why): return why
        }
    }

    /// The buttons, right-aligned on the card's bottom line, in the card's width (x from its left).
    static func buttons(width: Double) -> [(title: String, primary: Bool, x: Double, width: Double)] {
        let yes = Double(Ink.measure("Download", size: 13).width) + 30, no = Double(Ink.measure("Not now", size: 13).width) + 30
        return [("Not now", false, width - yes - 8 - no, no), ("Download", true, width - yes, yes)]
    }

    /// "38 KB", as Windows Explorer counts (1 KB = 1024 bytes).
    static func bytes(_ n: Int64) -> String {
        let units = ["bytes", "KB", "MB", "GB"]
        var v = Double(n), i = 0
        while v >= 1024 && i < units.count - 1 { v /= 1024; i += 1 }
        return i == 0 ? "\(n) bytes" : v < 10 ? String(format: "%.1f %@", v, units[i]) : "\(Int(v.rounded())) \(units[i])"
    }

    /// `r` is the card's frame in global points (y up).
    func draw(in r: CGRect, alpha o: Double, pen: Pen, now: Double) {
        let top = Double(r.maxY), left = Double(r.minX), w = Double(r.width)
        // The file icon: a page with its corner folded and the extension on a band.
        let page = CGRect(x: left + 4, y: top - 40, width: 25, height: 32)
        let fold = 8.0
        let outline = [CGPoint(x: page.minX, y: page.minY), CGPoint(x: page.maxX, y: page.minY), CGPoint(x: page.maxX, y: page.maxY - fold),
                       CGPoint(x: page.maxX - fold, y: page.maxY), CGPoint(x: page.minX, y: page.maxY), CGPoint(x: page.minX, y: page.minY)]
        let xy = pen.xy(outline)
        nw_fill_polygon(pen.surface, xy, Int32(xy.count / 2), Pen.nw(Ink.warmWhite, 0.9 * o))
        let corner = pen.xy([CGPoint(x: page.maxX - fold, y: page.maxY), CGPoint(x: page.maxX - fold, y: page.maxY - fold),
                             CGPoint(x: page.maxX, y: page.maxY - fold), CGPoint(x: page.maxX - fold, y: page.maxY)])
        nw_fill_polygon(pen.surface, corner, Int32(corner.count / 2), Pen.nw(Ink.white, 0.55 * o))
        let ext = String((file as NSString).pathExtension.uppercased().prefix(4))
        if !ext.isEmpty {
            let band = CGRect(x: page.minX - 3, y: page.minY + 5, width: page.width + 6, height: 11)
            Ink.box(band, radius: 2, fill: Tokens.shared.colours.ink, fillAlpha: o, stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
            let s = Ink.measure(ext, size: 8, weight: 700)
            Ink.text(ext, at: CGPoint(x: band.midX - s.width / 2, y: band.midY + s.height / 2), size: 8, weight: 700, colour: Ink.white, alpha: o, pen: pen)
        }
        let textLeft = left + 40, room = w - 40
        Ink.text(Self.fit(file, room: room), at: CGPoint(x: textLeft, y: top - 7), size: 12.5, weight: 600, colour: Ink.warmWhite, alpha: o, pen: pen)
        Ink.text(Self.fit(detail, room: room, size: 11, weight: 500), at: CGPoint(x: textLeft, y: top - 24), size: 11, colour: Ink.white,
                 alpha: 0.55 * o, pen: pen)
        switch phase {
        case .asking:
            for b in Self.buttons(width: w) {
                Ink.button(b.title, in: CGRect(x: left + b.x, y: Double(r.minY), width: b.width, height: 26), primary: b.primary, alpha: o, pen: pen)
            }
        case .downloading:
            // The lamp line: a faint track and its warm fill, softly glowing.
            let track = CGRect(x: left, y: Double(r.minY) + 12, width: w, height: 3)
            Ink.box(track, radius: 1.5, fill: Ink.white, fillAlpha: 0.1 * o, stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
            let filled = CGRect(x: left, y: track.minY, width: w * max(0.04, min(1, progress.value(now))), height: 3)
            Ink.box(filled.insetBy(dx: -1.5, dy: -1.5), radius: 3, fill: Tokens.shared.colours.lampGlow, fillAlpha: 0.35 * o, stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
            Ink.box(filled, radius: 1.5, fill: Tokens.shared.colours.lamp, fillAlpha: o, stroke: nil, strokeAlpha: 0, width: 0, pen: pen)
        case .saved, .failed:
            break
        }
    }

    /// The text, shortened in the middle with "…" to fit `room` points.
    static func fit(_ text: String, room: Double, size: Double = 12.5, weight: Int32 = 600) -> String {
        guard Double(Ink.measure(text, size: size, weight: weight).width) > room, text.count > 4 else { return text }
        var keep = text.count - 1
        while keep > 2 {
            let head = text.prefix((keep + 1) / 2), tail = text.suffix(keep / 2)
            let t = head + "…" + tail
            if Double(Ink.measure(String(t), size: size, weight: weight).width) <= room { return String(t) }
            keep -= 1
        }
        return String(text.prefix(1)) + "…"
    }
}

final class WinCaption: Shell.Caption {
    private let renderer: Renderer
    private let light: WinLight?
    let view = CaptionView()
    private var scene: Scene { renderer.scene }

    var onWordLit: ((Int) -> Void)?
    /// For tests: when the first word of an answer lit.
    private(set) var firstLit: Date?
    func forgetFirstLit() { firstLit = nil }
    var practiceHow: String?
    var onAnswer: ((String) -> Void)?
    var onHelp: ((Shell.AnswerHelp) -> Void)?
    var onAnswerCancel: (() -> Void)?
    /// Stop on the reply line: everything stops, as Esc used to.
    var onStop: (() -> Void)?

    /// A lesson waiting on them: I did it · Show me again · I'm stuck · Stop as chips under the
    /// words, with the reply hint above them. The chips take clicks, never the keys.
    var onChoice: ((Shell.PauseChoice) -> Void)?
    private(set) var waiting = false
    /// Waiting because they left the lesson's app: the sentence sits at the top of the lesson's
    /// screen, and goes with the chips.
    private(set) var waitAway = false
    private(set) var choiceAreas: [HitArea] = []
    /// The typing key in use, for the reply hint ("Tap right Alt to reply").
    var typingKey: () -> TapTrigger.Mode = { TapTrigger.saved }
    /// The resting line's words now, if it is up (checks).
    var restShown: String? { view.rest }
    /// The chips showing under the words (checks).
    var choicesShown: [String] { view.choices.map(\.title) }
    /// × on a finished answer: it and its marks go now instead of on the timer. The
    /// conversation stays; Stop and Esc are what end a lesson.
    var onClose: (() -> Void)?
    /// The answer showing has finished (and isn't a lesson step held until it's taken).
    private var finished = false
    private var closeArea: HitArea?
    /// Anything under the words that takes clicks has its own way out.
    private var holding: Bool { answering || offer != nil || waiting }
    /// Whether the × shows. A lesson step, the chips, an answer line and a download offer
    /// have their own ways out; words still arriving have Esc.
    var canClose: Bool { Self.closes(showing: isShowing && view.style == .answer && !sentence.isEmpty, finished: finished, holding: holding) }
    static func closes(showing: Bool, finished: Bool, holding: Bool) -> Bool { showing && finished && !holding }
    /// Whether the × is up now (checks).
    var closeShowing: Bool { closeArea != nil }
    /// The answer line is open as a reply (Stop) rather than a practice answer (Hint, Show me).
    private(set) var replying = false
    /// The answer ended with the line resting under it, keys left with their app.
    private(set) var resting = false
    /// The open line gave the keys back to their app (a click outside Navi). It stays up with its
    /// words; the Navi key, or a click on it, gives it the keys again.
    private(set) var lineLeft = false
    private var lineArea: HitArea?
    /// What's typed on the open line (set by the checks, which have no keys to type with).
    var lineText: String {
        get { keys.string }
        set { keys.set(newValue); change { v in v.answer = keys.string; v.cursor = keys.cursor } }
    }
    /// Something is typed on the open line under the words.
    var lineTyped: Bool { answering && !keys.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    /// The open line under the words has the keys.
    var lineHasKeys: Bool { answering && !lineLeft }

    /// They clicked in another app: the keys are that app's again, and the line waits with its words.
    func leaveLine() {
        guard answering, !lineLeft else { return }
        lineLeft = true
        keys.close()
        change { $0.answerLeft = true }
        trace("Reply line: up, keys back with the app.")
    }

    /// The Navi key again, or a click on the line: it takes the keys back, the words typed kept.
    func resumeLine() {
        guard answering, lineLeft else { return }
        lineLeft = false
        let text = keys.string
        keys.open(with: text)
        change { v in v.answerLeft = false; v.answer = text; v.cursor = text.count }
        trace("Reply line: taking the keys again.")
    }

    private(set) var isShowing = false
    private(set) var isDocked = false
    private(set) var answering = false
    private var history: [String] = []
    /// False: the words showing don't go faded above the next ones (`stepOver(done: nil)`).
    private var carryWords = true
    /// A lesson step's ring: the words sit beside it (`pin`).
    private var pinnedRing: CGRect?
    /// While Navi walks them through a menu, an open menu only thins the words where it lies under them.
    private var followingMenus = false
    /// Beside a ring, the words thin under the pointer only once it has been away from them.
    private var pointerWasAway = false
    private var sentence = ""
    private var lastNamed: [String] = []
    private var lastColours: [Int: Colour] = [:]
    private var lastPractice = false
    /// What Navi is waiting for ("YOUR MOVE · CLICK EXPORT", "LOOKING…"), above the words.
    private var kickerStatus: String?
    /// The kicker showing now, if any.
    var kicker: String? { kickerStatus }
    private var generation = 0
    /// Words still to report lit: (time, index, generation).
    private var pendingLit: [(at: Double, index: Int, gen: Int)] = []
    private var doneWatch: (from: CGPoint, after: Double)?
    private var hideAt: Double?
    private var tick: Timer?
    private let keys = KeyInput()
    private var chipAreas: [HitArea] = []
    /// A file on offer (the download card), and its buttons' click areas.
    private(set) var offer: OfferCard?
    private var offerAreas: [HitArea] = []
    /// The link under the words: its title, what it does, and its click area.
    private var linkTitle: String?
    private var linkAction: (() -> Void)?
    private var linkArea: HitArea?
    private var linkTimer: Timer?
    private var leaveAfterLink = false
    /// Not now (false) or Download (true). Putting the caption away while it asks counts as Not now.
    var onOfferChoice: ((Bool) -> Void)?
    /// Tests only: told when a card starts asking.
    var offerShown: (() -> Void)?

    init(renderer: Renderer = .shared, light: WinLight?) {
        self.renderer = renderer
        self.light = light
        scene.lock.lock()
        scene.panels.append(view)
        scene.lock.unlock()
        keys.onEvent = { [weak self] e in self?.key(e) }
        // The main thread's side: words reported lit, the owl, chip positions, hiding after an answer.
        tick = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in self?.step() }
    }

    private func change(_ body: (CaptionView) -> Void) {
        scene.lock.lock()
        body(view)
        scene.lock.unlock()
    }

    // MARK: Showing

    func show(status: String, at p: CGPoint) {
        if !waiting { resting = false }
        kickerStatus = nil
        generation += 1
        history = []
        lay(status, style: status.isEmpty ? .listening : .status, named: [], colours: [:], practice: false, lit: .all, near: nil, anchor: p, stay: false)
    }

    func read(_ sentence: String, named: [String], at p: CGPoint, near: CGPoint?, wordsPerSecond: Double,
              colours: [Int: Colour], practice: Bool, stay: Bool, pauses: Set<Int>) {
        kickerStatus = nil
        generation += 1
        if !self.sentence.isEmpty && view.style == .answer && carryWords { history.append(self.sentence) }
        carryWords = true
        pointerWasAway = false
        self.sentence = sentence
        // The words already exist: the sentence appears whole, in one quick sweep. Only a tour
        // (beats with stops) reveals word by word, so each word lights as the light reaches its thing.
        lay(sentence, style: .answer, named: named, colours: colours, practice: practice,
            lit: pauses.isEmpty ? .sweep(0.012) : .paced(1 / min(7, max(5.5, wordsPerSecond)), pauses), near: near, anchor: p, stay: stay)
    }

    private enum Lighting { case all, sweep(Double), paced(Double, Set<Int>) }

    /// The widest the words have been in this answer: the pane never narrows between sentences.
    private var widthFloor = 0.0

    /// `text` cut at a word to fit one line of `width`, with an ellipsis if anything was cut.
    static func oneLine(_ text: String, width: Double, measure: (String) -> Double) -> String {
        if measure(text) <= width { return text }
        var words = text.split(separator: " ")
        while words.count > 1 {
            words.removeLast()
            let t = words.joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ",;:")) + "…"
            if measure(t) <= width { return t }
        }
        return text
    }

    private static func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

    private func lay(_ text: String, style: CaptionView.Style, named: [String], colours: [Int: Colour], practice: Bool, lit: Lighting,
                     near: CGPoint?, anchor: CGPoint, stay: Bool) {
        let now = nw_now()
        let caption = Tokens.shared.caption
        let docked = isDocked
        let column = docked ? caption.dockWidth : caption.maxWidth
        let owlLeads = style != .answer
        let textX = docked ? 44.0 : (owlLeads ? 39.0 : 15.0)
        let topInset = docked ? 16.0 : caption.padY
        let bottomPad = docked ? 20.0 : caption.padY - 2
        let rightPad = docked ? 26.0 : caption.padX
        lastNamed = named
        lastColours = colours
        lastPractice = practice

        // Earlier sentences: the last one floating, the last three docked; and Your turn's kicker.
        // Floating and calm, the sentence before shows as one faint line, cut at a word, so the pane's
        // height follows only the words being read.
        var earlier = style == .answer ? Array(history.suffix(docked ? 3 : 1)) : []
        if CaptionView.calm, !docked, let last = earlier.last {
            earlier = [Self.oneLine(last, width: column) { Double(Ink.measure($0, size: caption.priorFontSize, weight: 400).width) }]
        }
        let prior = earlier.isEmpty ? nil : earlier.joined(separator: "\n")
        var priorHeight = 0.0, priorWidth = 0.0
        if let prior {
            let s = Ink.measure(prior, size: caption.priorFontSize, weight: 400, wrap: column)
            priorHeight = Double(s.height) + 6
            priorWidth = Double(s.width)
        }
        let kicker = practice ? "YOUR TURN" + (practiceHow.map { " · " + $0.uppercased() } ?? "") : kickerStatus
        if let kicker { priorWidth = max(priorWidth, Double(Ink.measure(kicker, size: 10.5, weight: 600).width)); priorHeight += 19 }

        // Words, wrapped at the column; named ones semibold in the light's tint, and words naming a
        // declared thing (`colours`, by index) semibold in its colour.
        let namedKeys = named.map(Self.key).filter { $0.count > 2 }
        let tint = light?.tintColour ?? Tokens.shared.colours.ink
        let warm = Ink.warmWhite
        let space = Double(Ink.measure("a a", size: caption.fontSize).width - 2 * Ink.measure("a", size: caption.fontSize).width)
        var words: [CaptionView.Word] = []
        var x = 0.0, line = 0, widest = 0.0
        let base: Colour = style == .answer ? warm : Colour(hex: "#FFFFFF", alpha: style == .status ? 0.82 : 0.72)
        let shown = style == .listening && text.isEmpty ? "Listening…" : text
        for (i, raw) in shown.split(separator: " ").enumerated() {
            let w = String(raw), k = Self.key(w)
            let own = colours[i]
            let isNamed = own != nil || namedKeys.contains(k) || (k.count > 3 && namedKeys.contains { $0.hasPrefix(k) })
            let weight: Int32 = isNamed ? 600 : 500
            let width = ceil(Double(Ink.measure(w, size: caption.fontSize, weight: weight).width)) + 1
            if x > 0 && x + width > column { x = 0; line += 1 }
            let final = isNamed ? CaptionView.mix(own ?? tint, warm, 0.35) : base
            words.append(.init(text: w, x: x, y: Double(line) * caption.lineHeight, weight: weight, colour: final,
                               from: style == .answer ? CaptionView.mix(own ?? tint, warm, 0.35) : final, litAt: nil))
            widest = max(widest, x + width)
            x += width + space
        }
        let lines = Double(max(1, line + 1))
        if CaptionView.calm, !docked, style == .answer {
            // One width per answer: a sentence that wraps takes the full measure (its longest line
            // is anyone's guess), and the pane never narrows between one sentence and the next.
            widest = max(widest, min(column, priorWidth))
            if line > 0 { widest = column }
            widest = max(widest, widthFloor)
            widthFloor = widest
        } else if style != .answer {
            widthFloor = 0
        }
        var width = max(widest, 24, priorWidth) + textX + rightPad
        var height = topInset + priorHeight + lines * caption.lineHeight + bottomPad
        if answering { width = max(width, 220 + textX); height += 64 }
        if offer != nil { width = max(width, OfferCard.minWidth + textX + rightPad); height += OfferCard.height + 4 }
        if let linkTitle {
            width = max(width, Double(Ink.measure(linkTitle, size: 12, weight: 500).width) + textX + rightPad + 4)
            height += CaptionView.linkHeight
        }

        // When each word lights.
        var times: [Double] = []
        switch lit {
        case .all:
            times = Array(repeating: now, count: words.count)
        case let .sweep(stagger):
            times = words.indices.map { now + Double($0) * stagger }
        case let .paced(interval, pauses):
            var t = now + 0.05
            for i in words.indices {
                times.append(t)
                t += interval + (pauses.contains(i) ? caption.tourPause : 0)
            }
        }
        for i in words.indices { words[i].litAt = times[i] }
        let gen = generation
        pendingLit = style == .answer ? times.enumerated().map { ($0.element, $0.offset, gen) } : []

        let wasShowing = isShowing
        isShowing = true
        finished = false
        doneWatch = nil
        hideAt = nil
        // Where the pane holds: beside what this sentence shows (`near`). Calm, an answer already up
        // stays where it is while the next thing shown is within easy reach of the eye (it still
        // steps aside if a mark lands under it), and with nothing shown it holds beside where the
        // light is now rather than riding it. A status line follows the light.
        let lightAt = light?.shownAt
        change { v in
            if style != .answer || !CaptionView.calm {
                if !stay { v.hold = near.map { CGPoint(x: $0.x + 20, y: $0.y - 20) } }
            } else if !(stay && v.hold != nil) {
                let keeps = wasShowing && v.placedOnce && v.style == .answer && v.hold != nil && v.ring == nil && !docked
                    && CaptionView.staysPut(pane: v.frame, next: near ?? lightAt)
                if !keeps { v.hold = near.map { CGPoint(x: $0.x + 20, y: $0.y - 20) } ?? lightAt ?? v.hold }
            }
            v.style = style
            v.words = words
            v.prior = prior
            v.priorHeight = priorHeight - (kicker == nil ? 0 : 19)
            v.kicker = kicker
            v.size = CGSize(width: ceil(width), height: ceil(height))
            v.textX = textX
            v.topInset = topInset
            v.column = column
            v.docked = docked
            v.offer = offer.map { o in var o = o; o.progress = v.offer?.progress ?? o.progress; return o }
            v.rest = nil      // the resting row is added back, to this size, by syncRest
            v.choices = []
            v.bottomInset = bottomPad
            v.link = linkTitle
            v.rightInset = rightPad
            v.owlFront = owlLeads
            v.shimmer = style == .status && text.hasSuffix("…")
            v.anchor = anchor
            v.dim.go(1, over: Tokens.shared.motion.base, now: now)
            if !wasShowing || v.opacity.to == 0 {
                v.placedOnce = false
                v.opacity = Eased(0)
                v.opacity.go(1, over: Tokens.shared.motion.base, now: now)
            }
        }
        layoutChips()
        syncRest()
    }

    /// The resting row under the words (how to reply, and a waiting lesson's chips): put up, changed
    /// or taken away. Only the row and the pane's size change; the words keep their places and
    /// timing, and the answer's way out (its reading time, its ×) is left as it was.
    private func syncRest() {
        let want = Self.rests(resting: resting, answering: answering, showing: isShowing && view.style == .answer && !sentence.isEmpty)
        let hint = want ? TapTrigger.replyHint(typingKey()) : nil
        let titles = want && waiting ? Shell.PauseChoice.allCases.map(\.title) : []
        let widths = titles.map { ceil(Double(Ink.measure($0, size: 11.5).width)) + 18 }
        let hintWidth = hint.map { Double(Ink.measure($0, size: 12, weight: 500).width) } ?? 0
        change { v in
            let before = v.restRoom
            let after = CaptionView.restRoom(resting: hint != nil, choices: !titles.isEmpty)
            guard v.rest != hint || before != after else { return }
            v.rest = hint
            let inner = max(hintWidth, widths.reduce(0) { $0 + $1 + 6 })
            let w = hint == nil ? Double(v.size.width) : max(Double(v.size.width), ceil(inner + v.textX + v.rightInset))
            let h = Double(v.size.height) + after - before
            v.size = CGSize(width: w, height: h)
            var x = v.textX
            v.choices = zip(titles, widths).map { title, cw in
                defer { x += cw + 6 }
                return (title, CGRect(x: x, y: h - v.bottomInset - 22, width: cw, height: 22))
            }
        }
        if choiceAreas.count != titles.count {
            choiceAreas.forEach { $0.remove() }
            choiceAreas = titles.isEmpty ? [] : Shell.PauseChoice.allCases.map { choice in
                let area = HitArea()
                area.onClick = { [weak self] in
                    guard let self, self.waiting else { return }
                    self.onChoice?(choice)
                }
                return area
            }
        }
    }

    /// Whether the resting row shows: asked for, no line open over it, and an answer's words up.
    static func rests(resting: Bool, answering: Bool, showing: Bool) -> Bool { resting && !answering && showing }

    // MARK: After the answer

    func answerDone(holdUntilStep: Bool) {
        finished = !holdUntilStep
        // A link holds the caption up; it leaves as usual once the link goes.
        if linkTitle != nil, !holdUntilStep { leaveAfterLink = true; return }
        guard !holdUntilStep, offer == nil else { return }
        if isDocked {
            hideAt = nw_now() + 40
            return
        }
        let words = Double(sentence.split(separator: " ").count + history.joined(separator: " ").split(separator: " ").count)
        doneWatch = (WinScreens().pointerLocation(), nw_now() + min(8, words / 3 + 1.5))
    }

    /// A lesson step is over: its instruction gives way to the step ticked ("✓ UK cities"),
    /// which the next step's words keep faded above them; or, when Navi only looks again,
    /// it stays up until they come but isn't kept. Earlier lines go either way.
    func stepOver(done label: String?) {
        history = []
        guard isShowing, view.style == .answer, !sentence.isEmpty else { return }
        guard let label else { carryWords = false; return }
        sentence = "✓ " + (label == "the target" ? "Done" : label)
        lay(sentence, style: .answer, named: [], colours: [:], practice: false, lit: .all, near: nil, anchor: view.anchor, stay: true)
    }

    /// A lesson step's ring: the words sit beside it, popover-style, on a side chosen once
    /// per ring (`Callout`), and hold still there; nil lets them follow Navi again.
    func pin(to ring: CGRect?) {
        guard ring != pinnedRing else { return }
        pinnedRing = ring
        if ring != nil, isDocked {
            isDocked = false
            relayout()
        }
        change { v in
            v.ring = ring
            v.ringSide = nil
        }
    }

    /// While Navi walks them through a menu (`MenuWalk`), an open menu doesn't hide the words.
    func followMenus(_ on: Bool) { followingMenus = on }

    /// Other apps' open menus (classic menus, and pop-up and drop-down windows), in global points.
    static func openMenus() -> [CGRect] {
        var found: [RECT] = []
        withUnsafeMutablePointer(to: &found) { box in
            _ = EnumWindows({ hwnd, data in
                let list = UnsafeMutablePointer<[RECT]>(bitPattern: UInt(data))!
                guard let hwnd, IsWindowVisible(hwnd) else { return true }
                var pid: DWORD = 0
                GetWindowThreadProcessId(hwnd, &pid)
                guard pid != GetCurrentProcessId() else { return true }
                var name = [WCHAR](repeating: 0, count: 128)
                let n = GetClassNameW(hwnd, &name, Int32(name.count))
                let cls = String(decoding: name[0..<Int(max(0, n))], as: UTF16.self)
                if cls == "#32768" || cls.contains("Popup") || cls.contains("DropDown") {
                    var r = RECT()
                    if GetWindowRect(hwnd, &r), r.right > r.left, r.bottom > r.top { list.pointee.append(r) }
                }
                return true
            }, LPARAM(Int(bitPattern: box)))
        }
        let displays = Displays.current()
        return found.compactMap { r in
            guard let d = displays.first(where: { r.left >= $0.pixels.left && r.left < $0.pixels.right && r.top >= $0.pixels.top && r.top < $0.pixels.bottom })
            else { return nil }
            let tl = Displays.point(Double(r.left), Double(r.top), on: d), br = Displays.point(Double(r.right), Double(r.bottom), on: d)
            return CGRect(x: tl.x, y: br.y, width: br.x - tl.x, height: tl.y - br.y)
        }
    }

    func awaitNext() -> Bool {
        guard isShowing, view.style == .answer else { return false }
        // Navi is looking again: the hint to reply goes until the next answer ends (a waiting lesson's chips stay).
        if resting, !waiting { resting = false; syncRest() }
        // Not finished any more: no ×, and it doesn't leave while Navi looks.
        finished = false
        doneWatch = nil
        hideAt = nil
        change { $0.dim.go(0.55, over: Tokens.shared.motion.base, now: nw_now()) }
        setKicker("LOOKING…")
        return true
    }

    /// Shows what Navi is waiting for above the current words, or clears it. Only the
    /// kicker line and the pane's height change; the words keep their places and timing.
    func setKicker(_ text: String?) {
        guard kickerStatus != text else { return }
        kickerStatus = text
        guard isShowing, !lastPractice else { return }
        let width = text.map { Double(Ink.measure($0, size: 10.5, weight: 600).width) } ?? 0
        change { v in
            let had = v.kicker != nil
            v.kicker = text
            let grow = (text != nil ? 19.0 : 0) - (had ? 19 : 0)
            v.size = CGSize(width: max(Double(v.size.width), ceil(width + v.textX + Tokens.shared.caption.padX)), height: Double(v.size.height) + grow)
        }
    }

    /// The dock: 510 wide, centred, from the top edge down 174 pt.
    private func dockArea() -> CGRect? {
        scene.lock.lock()
        let at = scene.light?.pos ?? view.anchor
        let displays = scene.displays
        let on = view.dockOn
        scene.lock.unlock()
        guard let d = displays.first(where: { $0.id == on })?.points ?? Displays.display(at: at, in: displays)?.points else { return nil }
        return CGRect(x: d.midX - 255, y: d.maxY - 174, width: 510, height: 174)
    }

    @discardableResult
    func dockIfClear() -> Bool {
        guard !isDocked, isShowing, pinnedRing == nil, let area = dockArea() else { return isDocked }
        scene.lock.lock()
        let marks = scene.liveAreas
        scene.lock.unlock()
        guard !marks.contains(where: { $0.insetBy(dx: -14, dy: -14).intersects(area) }) else { return false }
        isDocked = true
        relayout()
        return true
    }

    func floatIfCovering() {
        guard isDocked, !waitAway, let area = dockArea() else { return }
        scene.lock.lock()
        let covered = scene.liveAreas.contains { $0.insetBy(dx: -14, dy: -14).intersects(area) }
        scene.lock.unlock()
        guard covered else { return }
        isDocked = false
        history = []
        change { $0.hold = nil }
        relayout()
    }

    /// Lays the current sentence out again (docking changes its column), already lit.
    private func relayout() {
        guard view.style == .answer else { return }
        // The same sentence, laid out again: it is as finished as it was (its × comes back with it).
        let lit = pendingLit, was = finished
        lay(sentence, style: .answer, named: lastNamed, colours: lastColours, practice: lastPractice, lit: .all, near: nil, anchor: view.anchor, stay: true)
        pendingLit = lit
        finished = was
    }

    // MARK: The link

    /// A small link under the words ("Start fresh instead", "Don't keep this"), for 12 s or until
    /// the caption goes. While it shows, the caption stays up and the link takes clicks.
    func link(_ title: String, action: @escaping () -> Void) {
        guard isShowing else { return }
        linkTitle = title
        linkAction = action
        // Already on its way out: it waits for the link instead.
        if hideAt != nil || doneWatch != nil { leaveAfterLink = true }
        doneWatch = nil
        hideAt = nil
        change { $0.pinned = true }
        if linkArea == nil {
            let area = HitArea()
            area.onClick = { [weak self] in self?.followLink() }
            linkArea = area
        }
        linkTimer?.invalidate()
        linkTimer = Timer.scheduledTimer(withTimeInterval: 12, repeats: false) { [weak self] _ in self?.endLink() }
        relayoutKeepingLight(linkChange: true)
    }

    func endLink() {
        guard linkTitle != nil else { return }
        linkTitle = nil
        linkAction = nil
        linkTimer?.invalidate()
        linkArea?.remove()
        linkArea = nil
        change { $0.link = nil; $0.linkHover = false; $0.pinned = self.offer != nil }
        if isShowing { relayoutKeepingLight(linkChange: true) }
        if leaveAfterLink { leaveAfterLink = false; if isShowing { answerDone(holdUntilStep: false) } }
    }

    private func followLink() {
        let action = linkAction
        endLink()
        action?()
    }

    /// The link's title now (checks).
    var linkShown: String? { linkTitle }

    func hide() {
        waiting = false
        waitAway = false
        choiceAreas.forEach { $0.remove() }
        choiceAreas = []
        resting = false
        finished = false
        leaveAfterLink = false
        endLink()
        if offer?.phase == .asking, let choice = onOfferChoice { endOffer(); choice(false) } else { endOffer() }
        isShowing = false
        isDocked = false
        widthFloor = 0
        history = []
        sentence = ""
        pendingLit = []
        doneWatch = nil
        hideAt = nil
        if answering { endAnswer() }
        change { v in
            v.opacity.go(0, over: Tokens.shared.motion.base, now: nw_now())
            v.docked = false
            v.dockOn = nil
            v.hold = nil
        }
    }

    /// Clearing the screen leaves a docked caption alone, as the Mac's.
    func clear() { if !isDocked && offer == nil { hide() } }

    // MARK: The download card

    /// Shows a file offered for download under the sentence offering it. The caption stays
    /// up, with its buttons clickable, until it's answered or put away. Docked or floating,
    /// the card sits in the same pane.
    func offer(file: String, size: Int64?, from host: String) {
        guard isShowing else { return }
        offer = OfferCard(file: file, size: size, host: host)
        change { $0.pinned = true }
        offerShown?()
        doneWatch = nil
        hideAt = nil
        relayoutKeepingLight()
        if offerAreas.isEmpty {
            offerAreas = [false, true].map { yes in
                let area = HitArea()
                area.onClick = { [weak self] in
                    guard let self, self.offer?.phase == .asking else { return }
                    self.onOfferChoice?(yes)
                }
                return area
            }
        }
    }

    /// Moves the card on: downloading (with how far, 0…1), saved, or failed with why.
    func setOffer(_ phase: OfferCard.Phase, progress: Double? = nil) {
        guard var o = offer else { return }
        let changed = o.phase != phase
        o.phase = phase
        offer = o
        if phase != .asking { offerAreas.forEach { $0.remove() }; offerAreas = [] }
        let now = nw_now()
        change { v in
            guard v.offer != nil else { return }
            v.offer?.phase = phase
            if let progress { v.offer?.progress.go(progress, over: 0.2, now: now) }
        }
        if changed && phase != .downloading { relayoutKeepingLight() }
    }

    /// Puts the card away (answered, done, or the caption going away).
    func endOffer() {
        guard offer != nil else { return }
        offer = nil
        offerAreas.forEach { $0.remove() }
        offerAreas = []
        change { $0.offer = nil; $0.pinned = self.linkTitle != nil }
        if isShowing { relayoutKeepingLight() }
    }

    private func relayoutKeepingLight(linkChange: Bool = false) {
        if view.style == .answer { relayout() } else {
            change { v in
                if linkChange {
                    let h = Double(v.size.height) + (linkTitle == nil ? -CaptionView.linkHeight : CaptionView.linkHeight)
                    v.size = CGSize(width: Double(v.size.width), height: h)
                    v.link = linkTitle
                    return
                }
                let h = Double(v.size.height) + (offer == nil ? -(OfferCard.height + 4) : OfferCard.height + 4)
                v.size = CGSize(width: max(Double(v.size.width), OfferCard.minWidth + v.textX + v.rightInset), height: h)
                v.offer = offer
            }
        }
    }

    // MARK: Your turn

    func takeAnswer() {
        // Open already: the words typed stay, and it has the keys.
        guard !answering else { resumeLine(); return }
        replying = false
        openLine()
    }

    /// Their reply at any point in a conversation (the Navi key): the same line, with Stop.
    @discardableResult
    func takeReply() -> Bool {
        guard isShowing, view.style == .answer, !sentence.isEmpty else { return false }
        // Open already (the Navi key tapped again mid-sentence): the words typed stay (2026-11-19).
        if answering { resumeLine(); return true }
        replying = true
        openLine()
        return true
    }

    /// Under the words, how to reply, without taking the keys: "Tap right Ctrl to reply", for
    /// the key they've set. The Navi key opens the reply line; this says so.
    func restLine() {
        guard isShowing, view.style == .answer || waiting, !sentence.isEmpty, !answering, offer == nil else { return }
        resting = true
        syncRest()
    }

    /// A lesson waiting on them: the chips under the words, the reply hint above them. Beside
    /// the work (a step Navi can't see) the words already up stay; `away` (they left the lesson's
    /// app) the sentence moves to the top of the lesson's screen, and goes with the chips.
    func wait(kicker: String, text: String, away: Bool, on screen: ScreenID) {
        waiting = true
        waitAway = away
        let kicker = kicker.uppercased()
        if away {
            pin(to: nil)
            generation += 1
            history = []
            sentence = text
            kickerStatus = kicker
            isDocked = true
            change { $0.dockOn = screen; $0.hold = nil; $0.pinned = false }
            lay(text, style: .answer, named: [], colours: [:], practice: false, lit: .all, near: nil, anchor: view.anchor, stay: true)
        } else if !isShowing || view.style != .answer || sentence.isEmpty {
            generation += 1
            history = []
            sentence = text
            kickerStatus = kicker
            lay(text, style: .answer, named: [], colours: [:], practice: false, lit: .all, near: nil,
                anchor: isShowing ? view.anchor : WinScreens().pointerLocation(), stay: isShowing)
        } else {
            setKicker(kicker)
        }
        // It stays until they choose (or the lesson carries on): no reading time, no ×.
        finished = false
        doneWatch = nil
        hideAt = nil
        if !answering { resting = true }
        syncRest()
    }

    /// The lesson carries on (or ends): the chips go. Waiting at the top, the words go too.
    func endWait() {
        guard waiting else { return }
        waiting = false
        if waitAway {
            hide()
            return
        }
        if resting, !answering { resting = false }
        syncRest()
    }

    private func openLine() {
        resting = false
        answering = true
        lineLeft = false
        keys.open()
        let placeholder = replying ? "Reply…" : "Your answer"
        change { v in v.answering = true; v.answer = ""; v.cursor = 0; v.answerLeft = false; v.answerPlaceholder = placeholder }
        relayout()
        layoutChips()
        if lineArea == nil {
            let area = HitArea()
            area.onClick = { [weak self] in self?.resumeLine() }
            lineArea = area
        }
    }

    func endAnswer() {
        // Nothing open: the resting hint goes (a waiting lesson's chips stay until it carries on).
        if resting, !answering {
            if waiting { return }
            resting = false
            syncRest()
            return
        }
        guard answering else { return }
        answering = false
        replying = false
        lineLeft = false
        keys.close()
        chipAreas.forEach { $0.remove() }
        chipAreas = []
        lineArea?.remove()
        lineArea = nil
        change { v in v.answering = false; v.chips = []; v.answerLeft = false }
        if waiting { resting = true }   // the chips come back once the line is put away
        if isShowing { relayout() }
        // A finished answer leaves as it would have: the line under it had held it up.
        if isShowing, finished, !waiting { answerDone(holdUntilStep: false) }
    }

    private func layoutChips() {
        guard answering else { return }
        var x = view.textX
        var chips: [(String, CGRect)] = []
        let height = Double(view.size.height)
        let titles = replying ? ["Stop"] : ["Hint", "Show me"]
        if chipAreas.count != titles.count { chipAreas.forEach { $0.remove() }; chipAreas = [] }
        for title in titles {
            let w = ceil(Double(Ink.measure(title, size: 11.5).width)) + 18
            chips.append((title, CGRect(x: x, y: height - CaptionView.chipBottom - 22, width: w, height: 22)))
            x += w + 6
        }
        change { $0.chips = chips }
        while chipAreas.count < chips.count {
            let area = HitArea()
            if replying {
                area.onClick = { [weak self] in self?.onStop?() }
            } else {
                let help: Shell.AnswerHelp = chipAreas.isEmpty ? .hint : .showMe
                area.onClick = { [weak self] in self?.onHelp?(help) }
            }
            chipAreas.append(area)
        }
    }

    private func key(_ e: KeyInput.Event) {
        switch e {
        case .submit:
            let text = keys.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { onAnswer?(text) }
        case .cancel:
            onAnswerCancel?()
        default:
            change { v in v.answer = keys.string; v.cursor = keys.cursor }
        }
    }

    // MARK: The main thread's tick

    private func step() {
        let now = nw_now()
        // Words just lit, reported in order.
        while let first = pendingLit.first, first.at <= now {
            pendingLit.removeFirst()
            if firstLit == nil { firstLit = Date() }
            if first.gen == generation { onWordLit?(first.index) }
        }
        scene.lock.lock()
        let showing = view.opacity.to > 0
        if showing {
            view.owl = Owl.frame(Owl.shared.mood, at: Date().timeIntervalSinceReferenceDate)
            if let l = scene.light, l.value(l.alpha, now) > 0.05 {
                view.catchAt = l.pos
                view.catchColour = l.haloColour
                view.catchAlpha = 0.20
            } else {
                view.catchAt = nil
            }
        }
        let frame = view.frame
        let chips = view.chips
        let choices = view.choices
        let field = view.answerFieldFrame
        let displays = scene.displays
        let card = view.offer.map { _ in (view.textX, view.bottomInset + view.restRoom, view.rightInset) }
        let linkAt = view.linkFrame
        scene.lock.unlock()
        if let (textX, bottom, right) = card, offerAreas.count == 2 {
            let width = Double(frame.width) - textX - right
            for (area, b) in zip(offerAreas, OfferCard.buttons(width: width)) {
                area.place(CGRect(x: Double(frame.minX) + textX + b.x, y: Double(frame.minY) + bottom, width: b.width, height: 26), displays: displays)
            }
        }
        // The chips' click areas follow the pane.
        for (area, chip) in zip(chipAreas, chips) {
            area.place(CGRect(x: frame.minX + chip.frame.minX, y: frame.maxY - chip.frame.maxY, width: chip.frame.width, height: chip.frame.height),
                       displays: displays)
        }
        // A click on the open line is Navi's: it gives the line the keys again.
        if answering, let lineArea { lineArea.place(field, displays: displays) }
        for (area, chip) in zip(choiceAreas, choices) {
            area.place(CGRect(x: frame.minX + chip.frame.minX, y: frame.maxY - chip.frame.maxY, width: chip.frame.width, height: chip.frame.height),
                       displays: displays)
        }
        if let linkAt, let area = linkArea {
            area.place(linkAt.insetBy(dx: -3, dy: -3), displays: displays)
            let p = WinScreens().pointerLocation()
            let over = linkAt.insetBy(dx: -3, dy: -3).contains(p)
            if over != view.linkHover { change { $0.linkHover = over } }
        }
        // Thinning: walking a menu, the words go see-through only where an open menu lies under
        // them; beside a step's ring, they thin to 55% with the pointer right on them.
        if showing {
            var want = 1.0
            let pointer = WinScreens().pointerLocation()
            if followingMenus, Self.openMenus().contains(where: { $0.intersects(frame) }) {
                want = 0.18
            } else if pinnedRing != nil {
                let near = frame.insetBy(dx: -4, dy: -4).contains(pointer)
                if !near { pointerWasAway = true }
                if near && pointerWasAway { want = 0.55 }
            }
            if abs(view.veil.to - want) > 0.01 { change { $0.veil.go(want, over: 0.2, now: now) } }
        }
        if let watch = doneWatch, now >= watch.after {
            let p = WinScreens().pointerLocation()
            if hypot(p.x - watch.from.x, p.y - watch.from.y) > 280 { hide() }
        }
        if let at = hideAt, now >= at { hide() }
        syncClose(displays: displays)
    }

    /// Puts the ×, and its click target, on the pane's corner, or takes them away.
    private func syncClose(displays: [Display]) {
        let want = canClose
        if want != view.closeShown { change { $0.closeShown = want; if !want { $0.closeHover = false } } }
        guard want else {
            closeArea?.remove()
            closeArea = nil
            return
        }
        if closeArea == nil {
            let area = HitArea()
            area.onClick = { [weak self] in
                guard let self, self.canClose else { return }
                self.onClose?()
            }
            closeArea = area
        }
        scene.lock.lock()
        let r = view.closeFrame
        scene.lock.unlock()
        closeArea?.place(r, displays: displays)
        let over = r.contains(WinScreens().pointerLocation())
        if over != view.closeHover { change { $0.closeHover = over } }
    }
}

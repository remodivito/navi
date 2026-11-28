import AppKit
import NaviCore

/// Debug: `--marks-render <screenshot.jpg> <reply.txt> <out.png>` paints a reply's marks on the
/// screenshot it answers, so where they land can be looked at without taking over the screen.
/// It shows the marks' geometry as the engine reads it (the parser, the hugging ring, the old
/// circle), not the overlay's ink, and nothing the app would look up (no controls, no text).
/// Labels go where the overlay puts them (`LabelPlace` beside a box, off a shape's end), so a
/// label over the thing it names here is one the app would draw there too.
enum MarksRender {
    static func run(jpegPath: String, replyPath: String, outPath: String) -> Bool {
        guard let data = FileManager.default.contents(atPath: jpegPath), let rep = NSBitmapImageRep(data: data), let image = rep.cgImage,
              let reply = try? String(contentsOfFile: replyPath, encoding: .utf8) else { print("can't read the screenshot or the reply"); return false }
        let w = image.width, h = image.height
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        // Screenshot pixels, origin top-left, as the tags give them.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        let ink = NSColor(calibratedRed: 1, green: 0.36, blue: 0.3, alpha: 1), step = NSColor(calibratedRed: 0.1, green: 0.75, blue: 0.4, alpha: 1)
        func stroke(_ pts: [CGPoint], _ colour: NSColor, width: CGFloat = 3) {
            guard let first = pts.first else { return }
            ctx.setStrokeColor(colour.cgColor); ctx.setLineWidth(width); ctx.setLineCap(.round); ctx.setLineJoin(.round)
            ctx.move(to: first); pts.dropFirst().forEach { ctx.addLine(to: $0) }; ctx.strokePath()
        }
        func text(_ text: String, _ colour: NSColor) -> NSAttributedString {
            NSAttributedString(string: " \(text) ", attributes: [.font: NSFont.boldSystemFont(ofSize: 12), .foregroundColor: NSColor.white, .backgroundColor: colour])
        }
        // Label frames so far, in the overlay's bottom-left coordinates, which `LabelPlace` works in.
        var labels: [CGRect] = []
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        func up(_ r: CGRect) -> CGRect { CGRect(x: r.minX, y: CGFloat(h) - r.maxY, width: r.width, height: r.height) }
        func put(_ s: NSAttributedString, in frame: CGRect) {
            labels.append(frame)
            s.draw(at: up(frame).origin)
        }
        /// A label beside a box mark, as `Overlay.addLabel(_:beside:prefer:)` places it; none when no side has room.
        func name(_ label: String?, beside mark: CGRect, prefer: [LabelPlace.Side]?, _ colour: NSColor) {
            guard let label, !label.isEmpty else { return }
            let s = text(label, colour), size = s.size(), m = up(mark)
            let sides = prefer ?? LabelPlace.targetSides(size, beside: m, in: bounds)
            if let frame = LabelPlace.place(size, beside: m, in: bounds, avoid: labels, prefer: sides) { put(s, in: frame) }
        }
        /// A label with its top-left near `p`, stepped clear of other labels, as `Overlay.addLabel(_:at:)` does.
        func name(_ label: String?, at p: CGPoint, _ colour: NSColor) {
            guard let label, !label.isEmpty else { return }
            let s = text(label, colour), size = s.size()
            let origin = CGPoint(x: min(max(p.x, 8), CGFloat(w) - size.width - 8), y: min(max(CGFloat(h) - p.y - size.height, 8), CGFloat(h) - size.height - 8))
            var frame = CGRect(origin: origin, size: size)
            for i in 1...8 where labels.contains(where: { $0.insetBy(dx: -3, dy: -3).intersects(frame) }) {
                let dy = (size.height + 6) * CGFloat((i + 1) / 2) * (i % 2 == 1 ? -1 : 1)
                frame.origin.y = min(max(origin.y + dy, 8), CGFloat(h) - size.height - 8)
            }
            put(s, in: frame)
        }
        func note(_ words: String, _ p: CGPoint) { text(words, NSColor.darkGray).draw(at: p) }
        var n = 0
        for a in TagParser.parse(reply).annotations {
            n += 1
            let label = a.label.map { "\(n) \($0)" }
            switch a {
            case .point(let p, _, _):
                ctx.setFillColor(ink.cgColor); ctx.fillEllipse(in: CGRect(x: p.x - 6, y: p.y - 6, width: 12, height: 12))
                name(label, beside: CGRect(x: p.x - 28, y: p.y - 28, width: 56, height: 56), prefer: [.right, .below], ink)
            case .highlight(let r, _, _):
                ctx.setFillColor(ink.withAlphaComponent(0.18).cgColor); ctx.fill(r)
                ctx.setStrokeColor(ink.cgColor); ctx.setLineWidth(2); ctx.stroke(r)
                name(label, beside: r.insetBy(dx: -8, dy: -8), prefer: [.above, .below], ink)
            case .target(let p, let r, _, _, let size, _), .hover(let p, let r, _, _, let size):
                let box = size.map { CGRect(x: p.x - $0.width / 2, y: p.y - $0.height / 2, width: $0.width, height: $0.height) }
                    ?? CGRect(x: p.x - r, y: p.y - r, width: r * 2, height: r * 2)
                stroke(Sketch.polyline(.circle, Sketch.ring(box), sketchy: false), step)
                name(label, beside: box.insetBy(dx: -10, dy: -10), prefer: nil, step)
            case .shape(let kind, let pts, _, _):
                guard pts.count >= (kind == .polygon ? 3 : 2) else { continue }
                // An old circle as the engine reads it: a radius, or a size, in place of the edge point.
                let size = CGSize(width: w, height: h)
                if kind == .circle, pts.count == 2, let edge = Tutor.ringRadiusEdge(pts, in: size) {
                    stroke(Sketch.polyline(.circle, [pts[0], edge], sketchy: true), ink)
                } else if kind == .circle, pts.count == 2, Tutor.ringLooksLikeSize(pts, in: size) {
                    ctx.setStrokeColor(ink.cgColor); ctx.setLineWidth(2)
                    ctx.stroke(CGRect(x: pts[0].x - pts[1].x / 2, y: pts[0].y - pts[1].y / 2, width: pts[1].x, height: pts[1].y))
                } else if kind == .circle, let box = Sketch.ringBox(pts) {
                    // As the engine draws it: kept whole on the screen at its edges.
                    stroke(Sketch.polyline(.circle, Sketch.ring(Sketch.ringBox(box, keptOn: bounds)), sketchy: true), ink)
                } else {
                    stroke(Sketch.polyline(kind, pts, sketchy: true), ink)
                }
                // The overlay's `labelAnchor`, in these top-left coordinates.
                let anchor: CGPoint
                if kind == .circle, let box = Sketch.ringBox(pts) {
                    let shape = Sketch.loopShape(halfWidth: box.width / 2, halfHeight: box.height / 2)
                    anchor = Sketch.isThinRing(kind, pts) && box.midX + shape.a + 8 + 140 < CGFloat(w)
                        ? CGPoint(x: box.midX + shape.a + 8, y: box.midY - 10)
                        : CGPoint(x: box.midX + shape.a * 0.6, y: box.midY + shape.b + 10)
                } else if kind == .circle {
                    let r = hypot(pts[1].x - pts[0].x, pts[1].y - pts[0].y)
                    anchor = CGPoint(x: pts[0].x + r * 0.75, y: pts[0].y + r * 0.75 + 8)
                } else {
                    anchor = CGPoint(x: pts[pts.count - 1].x + 12, y: pts[pts.count - 1].y + 12)
                }
                name(label, at: anchor, ink)
            case .write(let p, let text, _):
                note(text, p)
            default:
                n -= 1
            }
        }
        NSGraphicsContext.current = nil
        guard let out = ctx.makeImage(), let png = NSBitmapImageRep(cgImage: out).representation(using: .png, properties: [:]) else { return false }
        do { try png.write(to: URL(fileURLWithPath: outPath)) } catch { print("can't write \(outPath)"); return false }
        print("\(n) mark\(n == 1 ? "" : "s") drawn on \(w)×\(h) → \(outPath)")
        return true
    }
}

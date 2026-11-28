#if DEBUG
import AppKit

/// Films the answer pane without showing it: real answers from real sessions are played
/// through the real `Caption` over a screenshot of the app they were given in, with its
/// windows invisible, and the pane's frame is sampled sixty times a second. It prints how
/// much the pane moved, resized and covered, for the pane as it was and the calm one, and
/// writes a picture of each sentence settled. `Navi --caption-film <screenshot> <out prefix>`.
enum CaptionFilm {
    struct Beat {
        let text: String
        /// What it points at, in screenshot pixels from the top left (nil: nothing drawn).
        var mark: CGRect? = nil
    }
    struct Scene { let name: String; let pointer: CGPoint; let beats: [Beat] }

    /// Two answers from the Neovim session of 2026-11-19, as logged.
    static let scenes = [
        Scene(name: "linting", pointer: CGPoint(x: 462, y: 315), beats: [
            Beat(text: "Out of the box, yes: Neovim is a plain editor, and your Python line is just text to it.", mark: CGRect(x: 2, y: 78, width: 188, height: 8)),
            Beat(text: "Neovim's built-in LSP client sends your code to a separate helper program called a language server."),
            Beat(text: "The server sends back errors, warnings and completions, and Neovim shows them inline."),
            Beat(text: "You switch it on in your config, ~/.config/nvim/init.lua."),
            Beat(text: "Once a language server is set up, warnings show beside lines and in this status bar.", mark: CGRect(x: 2, y: 808, width: 203, height: 8)),
            Beat(text: "So that's why it looks bare right now: most people add this setup once, then Python feels like a full IDE. If you'd like, I can walk you through setting up kickstart.nvim next."),
        ]),
        Scene(name: "saving", pointer: CGPoint(x: 462, y: 315), beats: [
            Beat(text: "You're still in Insert mode, so press Escape first and this INSERT label disappears.", mark: CGRect(x: 40, y: 806, width: 75, height: 28)),
            Beat(text: "Then type :w and press Enter. This [+] goes away once it's saved.", mark: CGRect(x: 180, y: 790, width: 40, height: 24)),
        ]),
        // Asked from the middle of the code: where the pane first lands matters most here.
        Scene(name: "in the code", pointer: CGPoint(x: 240, y: 140), beats: [
            Beat(text: "That loop trains one model for each value of gamma.", mark: CGRect(x: 2, y: 96, width: 210, height: 18)),
            Beat(text: "Each run is saved under its own name, so the second doesn't overwrite the first.", mark: CGRect(x: 34, y: 148, width: 290, height: 18)),
            Beat(text: "Run it with python lander.py."),
        ]),
    ]

    struct Result { var travel: CGFloat = 0, resize: CGFloat = 0, glides = 0, sizes = 0, ink: CGFloat = 0, overMarks: CGFloat = 0, nearEdge: CGFloat = 0, samples = 0 }

    static func run(screenshot: String, out: String) {
        guard let img = NSImage(contentsOfFile: screenshot)?.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let screen = NSScreen.main else { print("No screenshot or no screen."); exit(1) }
        let frame = screen.frame
        guard let map = InkMap(image: img, frame: frame) else { print("No ink map."); exit(1) }
        InkMap.remember([map])
        Caption.unseen = true
        func global(_ r: CGRect) -> NSRect { NSRect(x: frame.minX + r.minX, y: frame.maxY - r.maxY, width: r.width, height: r.height) }
        print("Screen \(Int(frame.width))×\(Int(frame.height)); ink over the whole screen \(pct(map.busy(in: frame)))")
        print("scene          pane   travel  resize  glides  sizes  over text  over marks  near-edge drift")
        var totals: [Bool: Result] = [false: Result(), true: Result()]
        for scene in scenes {
            for calm in [false, true] {
                Caption.calm = calm
                let caption = Caption()
                var marks: [NSRect] = []
                caption.keepClear = { marks.map { $0.insetBy(dx: -14, dy: -14) } }
                let pointer = NSPoint(x: frame.minX + scene.pointer.x, y: frame.maxY - scene.pointer.y)
                var res = Result()
                var last: NSRect?, lastSettled: NSRect?, sizes = Set<String>()
                var pictures: [(CGImage, String)] = []
                func sample(for seconds: TimeInterval) {
                    let end = Date().addingTimeInterval(seconds)
                    while Date() < end {
                        RunLoop.main.run(until: Date().addingTimeInterval(1.0 / 60))
                        guard let f = caption.paneFrame else { continue }
                        if let l = last {
                            res.travel += hypot(f.midX - l.midX, f.midY - l.midY)
                            res.resize += abs(f.width - l.width) + abs(f.height - l.height)
                            // The corner that moved least this frame: a pane growing from a fixed corner scores 0.
                            res.nearEdge += min(hypot(f.minX - l.minX, f.maxY - l.maxY), hypot(f.maxX - l.maxX, f.maxY - l.maxY),
                                                hypot(f.minX - l.minX, f.minY - l.minY), hypot(f.maxX - l.maxX, f.minY - l.minY))
                        }
                        last = f
                        res.ink += map.busy(in: f)
                        res.overMarks += marks.reduce(0) { $0 + { $0.isNull ? 0 : $0.width * $0.height }(f.intersection($1)) } / (f.width * f.height)
                        res.samples += 1
                    }
                    if let f = caption.paneFrame {
                        if let s = lastSettled, hypot(f.midX - s.midX, f.midY - s.midY) > 20 { res.glides += 1 }
                        lastSettled = f
                        sizes.insert("\(Int(f.width))×\(Int(f.height))")
                    }
                }
                caption.show("Looking…", style: .status, at: pointer)
                sample(for: 0.5)
                for (i, beat) in scene.beats.enumerated() {
                    let mark = beat.mark.map(global)
                    if let mark { marks.append(mark) }
                    caption.read(beat.text, named: [], at: pointer, near: mark.map { NSPoint(x: $0.midX, y: $0.midY) }, wordsPerSecond: 40)
                    sample(for: 1.3)
                    if i == scene.beats.count - 1 {
                        caption.answerDone()
                        caption.restLine()
                        sample(for: 0.7)
                    }
                    pictures.append((picture(of: caption, over: img, frame: frame, marks: marks), "\(i + 1)"))
                }
                res.sizes = sizes.count
                let n = CGFloat(max(res.samples, 1))
                print(String(format: "%-14@ %-5@ %7.0f %7.0f %7d %6d %10@ %11@ %10.0f", scene.name as NSString, (calm ? "calm" : "was") as NSString,
                             res.travel, res.resize, res.glides, res.sizes, pct(res.ink / n) as NSString, pct(res.overMarks / n) as NSString, res.nearEdge))
                var t = totals[calm]!
                t.travel += res.travel; t.resize += res.resize; t.glides += res.glides; t.ink += res.ink; t.overMarks += res.overMarks
                t.nearEdge += res.nearEdge; t.samples += res.samples
                totals[calm] = t
                sheet(pictures, to: "\(out)-\(scene.name.replacingOccurrences(of: " ", with: "-"))-\(calm ? "calm" : "was").png")
                caption.hide()
                RunLoop.main.run(until: Date().addingTimeInterval(0.4))
            }
        }
        for calm in [false, true] {
            let t = totals[calm]!, n = CGFloat(max(t.samples, 1))
            print(String(format: "%-14@ %-5@ %7.0f %7.0f %7d %6@ %10@ %11@ %10.0f", "ALL" as NSString, (calm ? "calm" : "was") as NSString,
                         t.travel, t.resize, t.glides, "" as NSString, pct(t.ink / n) as NSString, pct(t.overMarks / n) as NSString, t.nearEdge))
        }
        Caption.calm = true
    }

    private static func pct(_ v: CGFloat) -> String { String(format: "%.1f%%", Double(v) * 100) }

    /// The screenshot with the marks so far and the pane as it stands, at half size.
    private static func picture(of caption: Caption, over img: CGImage, frame: NSRect, marks: [NSRect]) -> CGImage {
        let k: CGFloat = 0.5
        let ctx = CGContext(data: nil, width: Int(frame.width * k), height: Int(frame.height * k), bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.scaleBy(x: k, y: k)
        ctx.draw(img, in: CGRect(origin: .zero, size: frame.size))
        ctx.setStrokeColor(NSColor.systemPink.cgColor)
        ctx.setLineWidth(3)
        for m in marks { ctx.stroke(m.offsetBy(dx: -frame.minX, dy: -frame.minY).insetBy(dx: -3, dy: -3)) }
        caption.filmDraw(in: ctx, screen: frame)
        return ctx.makeImage()!
    }

    /// The pictures side by side, three to a row.
    private static func sheet(_ pictures: [(CGImage, String)], to path: String) {
        guard let first = pictures.first?.0 else { return }
        let w = first.width, h = first.height, perRow = 3, rows = (pictures.count + perRow - 1) / perRow
        let ctx = CGContext(data: nil, width: w * min(perRow, pictures.count), height: h * rows, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (i, p) in pictures.enumerated() {
            ctx.draw(p.0, in: CGRect(x: (i % perRow) * w, y: (rows - 1 - i / perRow) * h, width: w, height: h))
        }
        guard let image = ctx.makeImage() else { return }
        let rep = NSBitmapImageRep(cgImage: image)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }
}
#endif

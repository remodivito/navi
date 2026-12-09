import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// One captured monitor, as Claude sees it: scaled so the long edge is at most
/// `Capture.maxLongEdge` DIPs (the Mac's 1568 points), with the cursor drawn in.
struct WinShot: Shell.Screenshot {
    let display: Display
    let index: Int
    let hasCursor: Bool
    let width: Int, height: Int     // the JPEG's pixels
    let data: Data
    /// The scaled image itself (BGRA, `width` × `height`), for drawing marks into it.
    let raw: [UInt8]
    /// A small greyscale copy (`greyWidth` wide) for lightness.
    let grey: [UInt8]
    let greyWidth: Int, greyHeight: Int
    /// Where there is something to read on this display (the calm pane keeps off it).
    var ink: InkMap? = nil

    var screenID: ScreenID { display.id }
    var pixelSize: CGSize { CGSize(width: width, height: height) }
    var scale: CGFloat { display.widthPt / Double(width) }

    func global(_ p: CGPoint) -> CGPoint {
        let d = display
        return Displays.point(Double(d.pixels.left) + p.x * Double(d.pixels.right - d.pixels.left) / Double(width),
                              Double(d.pixels.top) + p.y * Double(d.pixels.bottom - d.pixels.top) / Double(height), on: d)
    }

    func pixel(_ p: CGPoint) -> CGPoint {
        let d = display, (x, y) = Displays.pixel(p, on: d)
        return CGPoint(x: (x - Double(d.pixels.left)) * Double(width) / Double(d.pixels.right - d.pixels.left),
                       y: (y - Double(d.pixels.top)) * Double(height) / Double(d.pixels.bottom - d.pixels.top))
    }

    /// The mean lightness of a patch about 40 screenshot pixels across.
    func lightness(near p: CGPoint) -> Double {
        guard greyWidth > 0, greyHeight > 0 else { return 0.5 }
        let k = Double(greyWidth) / Double(width)
        let cx = Int(p.x * k), cy = Int(p.y * k), r = max(1, Int(20 * k))
        var sum = 0, n = 0
        for y in max(0, cy - r)...min(greyHeight - 1, max(0, cy + r)) {
            for x in max(0, cx - r)...min(greyWidth - 1, max(0, cx + r)) {
                sum += Int(grey[y * greyWidth + x])
                n += 1
            }
        }
        return n == 0 ? 0.5 : Double(sum) / Double(n) / 255
    }

    func jpeg() -> Data? { data }

    /// The same grey look as `WinScreens.look`, from this screenshot (the cursor drawn in is a few pixels).
    func look(longEdge: Int) -> Shell.Look? {
        guard width > 0, height > 0, raw.count >= width * height * 4 else { return nil }
        var pixels = raw
        let g = pixels.withUnsafeMutableBufferPointer { buf in
            Capture.grey(NWImage(pixels: buf.baseAddress, width: Int32(width), height: Int32(height), stride: Int32(width * 4)), longEdge: longEdge)
        }
        return Shell.Look(width: g.width, height: g.height, grey: g.pixels, frame: display.points)
    }

    /// The same screenshot with the user's marks drawn in, numbered, in their magenta
    /// (the Mac's Mark.burn). `marks` are each mark with its number.
    func burned(with marks: [(number: Int, mark: Mark)]) -> WinShot {
        guard !marks.isEmpty else { return self }
        var pixels = raw
        let draws = marks.map { n, m -> NWMarkDraw in
            let tl = pixel(CGPoint(x: m.rect.minX, y: m.rect.maxY)), br = pixel(CGPoint(x: m.rect.maxX, y: m.rect.minY))
            let a = pixel(m.from), b = pixel(m.to), badge = pixel(m.badge)
            let kind: Int32 = [.ring: 0, .underline: 1, .arrow: 2, .point: 3, .scribble: 4][m.kind] ?? 0
            return NWMarkDraw(kind: kind, number: Int32(n), left: Float(tl.x), top: Float(tl.y), right: Float(br.x), bottom: Float(br.y),
                              x0: Float(a.x), y0: Float(a.y), x1: Float(b.x), y1: Float(b.y), badgeX: Float(badge.x), badgeY: Float(badge.y))
        }
        let ink = Pen.nw(Tokens.shared.colours.userMark, 0.95)
        let s = Double(scale)
        let encoded: Data? = pixels.withUnsafeMutableBufferPointer { buf -> Data? in
            var image = NWImage(pixels: buf.baseAddress, width: Int32(width), height: Int32(height), stride: Int32(width * 4))
            guard nw_burn(&image, draws, Int32(draws.count), Float(max(3, 3.5 / s)), Float(max(9, 9 / s)), ink) == 0 else { return nil }
            return Capture.encode(&image, width: width, height: height)
        }
        guard let encoded else { return self }
        return WinShot(display: display, index: index, hasCursor: hasCursor, width: width, height: height, data: encoded, raw: pixels,
                       grey: grey, greyWidth: greyWidth, greyHeight: greyHeight)
    }

    /// A close-up of a mark, so small text and icons are readable: 1.6 times its size
    /// (at least 80 × 60), at most 600 px, as the Mac's.
    func closeUp(of m: Mark) -> Data? {
        let lo = pixel(CGPoint(x: m.rect.minX, y: m.rect.maxY)), hi = pixel(CGPoint(x: m.rect.maxX, y: m.rect.minY))
        let w = min(600, max(Double(hi.x - lo.x), 80) * 1.6), h = min(600, max(Double(hi.y - lo.y), 60) * 1.6)
        let cx = Double(lo.x + hi.x) / 2, cy = Double(lo.y + hi.y) / 2
        let x0 = max(0, Int(cx - w / 2)), y0 = max(0, Int(cy - h / 2))
        let x1 = min(width, Int(cx + w / 2)), y1 = min(height, Int(cy + h / 2))
        guard x1 - x0 > 4, y1 - y0 > 4 else { return nil }
        var crop = [UInt8](repeating: 0, count: (x1 - x0) * (y1 - y0) * 4)
        for y in y0..<y1 {
            let from = (y * width + x0) * 4, to = (y - y0) * (x1 - x0) * 4
            crop[to..<(to + (x1 - x0) * 4)] = raw[from..<(from + (x1 - x0) * 4)]
        }
        return crop.withUnsafeMutableBufferPointer { buf in
            var image = NWImage(pixels: buf.baseAddress, width: Int32(x1 - x0), height: Int32(y1 - y0), stride: Int32((x1 - x0) * 4))
            return Capture.encode(&image, width: x1 - x0, height: y1 - y0)
        }
    }
}

enum CaptureError: Error, CustomStringConvertible {
    case unsupported, failed(HRESULT), encode(HRESULT), noScreens
    var description: String {
        switch self {
        case .unsupported: return "Windows Graphics Capture isn't available."
        case .failed(let hr): return "Capture failed (HRESULT 0x\(String(UInt32(bitPattern: hr), radix: 16)))."
        case .encode(let hr): return "JPEG encoding failed (HRESULT 0x\(String(UInt32(bitPattern: hr), radix: 16)))."
        case .noScreens: return "Couldn't capture any screen."
        }
    }
}

enum Capture {
    static let maxLongEdge = 1568.0
    static let quality: Float = 0.8

    /// The size Claude gets for a monitor of `w`×`h` pixels at `scale`.
    static func outputSize(width w: Int, height h: Int, scale: Double) -> (Int, Int) {
        let dw = Double(w) / scale, dh = Double(h) / scale
        let k = min(1, maxLongEdge / max(dw, dh))
        return (max(1, Int((dw * k).rounded())), max(1, Int((dh * k).rounded())))
    }

    /// Every display, numbered primary first and then left to right. Blocks: call off the main thread.
    static func takeAll() throws -> [WinShot] {
        guard nw_capture_supported() == 1 else { throw CaptureError.unsupported }
        var cursor = POINT()
        GetCursorPos(&cursor)
        let under = Displays.id(MonitorFromPoint(cursor, DWORD(MONITOR_DEFAULTTONEAREST)))
        let shots = try gather(Displays.current().enumerated().map { i, d in { try take(d, index: i + 1, hasCursor: d.id == under) } })
        InkMap.remember(shots.compactMap(\.ink))   // where there's something on screen, for the words to keep off
        return shots
    }

    /// Each display's shot, in order. One display asleep or going away doesn't cost the others
    /// (M45); only when none can be taken does the capture fail, with the first reason.
    static func gather<T>(_ takes: [() throws -> T]) throws -> [T] {
        var shots: [T] = []
        var firstError: Error?
        for (i, take) in takes.enumerated() {
            do { shots.append(try take()) } catch {
                trace("Capture: screen \(i + 1) skipped (\(error)).")
                firstError = firstError ?? error
            }
        }
        if shots.isEmpty { throw firstError ?? CaptureError.noScreens }
        return shots
    }

    static func take(_ d: Display, index: Int, hasCursor: Bool) throws -> WinShot {
        guard let monitor = d.monitor else { throw CaptureError.noScreens }
        var image = NWImage()
        let hr = nw_capture_monitor(UnsafeMutableRawPointer(monitor), 1, &image)
        guard hr == 0 else { throw CaptureError.failed(hr) }
        defer { nw_image_free(&image) }
        let (w, h) = outputSize(width: Int(image.width), height: Int(image.height), scale: d.scale)
        // Scaled once and kept (marks are drawn into it), then encoded.
        var scaled = NWImage()
        let shr = nw_scale(&image, Int32(w), Int32(h), &scaled)
        guard shr == 0, let px = scaled.pixels else { throw CaptureError.encode(shr) }
        defer { nw_image_free(&scaled) }
        let raw = Array(UnsafeBufferPointer(start: px, count: w * h * 4))
        guard let data = encode(&scaled, width: w, height: h) else { throw CaptureError.encode(-1) }
        let g = grey(image, longEdge: 200)
        return WinShot(display: d, index: index, hasCursor: hasCursor, width: w, height: h,
                       data: data, raw: raw, grey: g.pixels, greyWidth: g.width, greyHeight: g.height,
                       ink: InkMap(image: image, frame: d.points))
    }

    /// JPEG at Navi's quality, no scaling.
    static func encode(_ image: inout NWImage, width: Int, height: Int) -> Data? {
        var bytes: UnsafeMutablePointer<UInt8>?
        var length: Int32 = 0
        guard nw_jpeg(&image, Int32(width), Int32(height), quality, &bytes, &length) == 0, let bytes else { return nil }
        defer { nw_free(bytes) }
        return Data(bytes: bytes, count: Int(length))
    }

    /// A small greyscale copy, box-averaged, with the long edge at `longEdge`.
    static func grey(_ image: NWImage, longEdge: Int) -> (pixels: [UInt8], width: Int, height: Int) {
        let iw = Int(image.width), ih = Int(image.height)
        guard iw > 0, ih > 0, let src = image.pixels else { return ([], 0, 0) }
        let k = min(1, Double(longEdge) / Double(max(iw, ih)))
        let w = max(1, Int(Double(iw) * k)), h = max(1, Int(Double(ih) * k))
        var out = [UInt8](repeating: 0, count: w * h)
        let stride = Int(image.stride)
        for y in 0..<h {
            let y0 = y * ih / h, y1 = max(y0 + 1, (y + 1) * ih / h)
            for x in 0..<w {
                let x0 = x * iw / w, x1 = max(x0 + 1, (x + 1) * iw / w)
                var sum = 0, n = 0
                // Every fourth pixel each way is plenty for an average (a 4K block is about 19 wide).
                let step = x1 - x0 >= 8 ? 4 : 1
                for sy in Swift.stride(from: y0, to: y1, by: step) {
                    let row = src + sy * stride
                    for sx in Swift.stride(from: x0, to: x1, by: step) {
                        let p = row + sx * 4   // BGRA
                        sum += (Int(p[2]) * 299 + Int(p[1]) * 587 + Int(p[0]) * 114) / 1000
                        n += 1
                    }
                }
                out[y * w + x] = UInt8(sum / max(n, 1))
            }
        }
        return (out, w, h)
    }

    // MARK: Words on the screen

    /// One word read off a display: the recognised line it's on, its box in global points.
    struct ReadWord { let line: Int; let text: String; let rect: CGRect }

    /// The words on a display right now, by Windows' on-device text recognition (nothing leaves
    /// the PC), Navi's own windows left out. nil if the screen couldn't be read.
    static func read(_ screen: ScreenID) async -> [ReadWord]? {
        guard let d = Displays.current().first(where: { $0.id == screen }), let monitor = d.monitor else { return nil }
        return await withCheckedContinuation { done in
            DispatchQueue.global().async {
                guard var image = pixels(monitor) else { return done.resume(returning: nil) }
                defer { nw_image_free(&image) }
                var out = [UInt16](repeating: 0, count: 262_144)
                guard nw_ocr_words(&image, &out, Int32(out.count)) == 0 else { return done.resume(returning: nil) }
                let words = String(decodingCString: out, as: UTF16.self).split(separator: "\n").compactMap { row -> ReadWord? in
                    let parts = row.split(separator: " ", maxSplits: 5).map(String.init)
                    guard parts.count == 6, let line = Int(parts[0]), let x = Double(parts[1]), let y = Double(parts[2]),
                          let w = Double(parts[3]), let h = Double(parts[4]) else { return nil }
                    let left = Double(d.pixels.left), top = Double(d.pixels.top)
                    let tl = Displays.point(left + x, top + y, on: d), br = Displays.point(left + x + w, top + y + h, on: d)
                    return ReadWord(line: line, text: parts[5], rect: CGRect(x: tl.x, y: br.y, width: br.x - tl.x, height: tl.y - br.y))
                }
                done.resume(returning: words)
            }
        }
    }

    /// Where `words` are said, as whole words in a row on one recognised line: the box of each run.
    static func runs(of words: String, in read: [ReadWord]) -> [CGRect] {
        let wanted = WinUIReader.normalised(words).split(separator: " ").map(String.init)
        guard !wanted.isEmpty else { return [] }
        var found: [CGRect] = []
        for (_, line) in Dictionary(grouping: read, by: \.line) {
            // Each word's tokens, each carrying its word's box ("UK-cities" is two).
            let tokens = line.sorted { $0.rect.minX < $1.rect.minX }.flatMap { w in
                WinUIReader.normalised(w.text).split(separator: " ").map { (String($0), w.rect) }
            }
            guard tokens.count >= wanted.count else { continue }
            for i in 0...(tokens.count - wanted.count) where tokens[i..<(i + wanted.count)].map(\.0) == wanted {
                found.append(tokens[i..<(i + wanted.count)].map(\.1).reduce(tokens[i].1) { $0.union($1) })
            }
        }
        return found
    }

    /// Where `words` are on the screen right now (global points): said nearest `control` without
    /// being on it, so a list's item is found and not the drop-down showing its current choice.
    static func find(_ words: String, on screen: ScreenID, near control: CGRect) async -> CGRect? {
        guard WinUIReader.normalised(words).count > 0, let read = await read(screen) else { return nil }
        return find(words, in: read, near: control)
    }

    /// The same, in words already read.
    static func find(_ words: String, in read: [ReadWord], near control: CGRect) -> CGRect? {
        var best: (distance: CGFloat, rect: CGRect)?
        for r in runs(of: words, in: read) where !SnapRule.overControl(r, control) {
            let d = abs(r.midY - control.midY) + abs(r.midX - control.midX) / 4
            if best.map({ d < $0.distance }) ?? true { best = (d, r) }
        }
        return best?.rect
    }

    /// The words said level with `box` (global points): across it, and their middle within a
    /// line's height of the box's (the larger of the box's height, the words' and 16). The nearest if several.
    static func line(_ words: String, on screen: ScreenID, level box: CGRect) async -> CGRect? {
        guard WinUIReader.normalised(words).count > 1, let read = await read(screen) else { return nil }
        return line(words, in: read, level: box)
    }

    /// Every line of text on the screen that crosses `box` (global points): each recognised
    /// line's own box. An underline settles under the line it was drawn across (`Tutor.underline`).
    static func lines(across box: CGRect, on screen: ScreenID) async -> [CGRect] {
        guard let read = await read(screen) else { return [] }
        return lines(in: read, across: box)
    }

    /// The same, in words already read.
    static func lines(in read: [ReadWord], across box: CGRect) -> [CGRect] {
        Dictionary(grouping: read, by: \.line).values
            .compactMap { words in words.dropFirst().reduce(words.first?.rect) { $0?.union($1.rect) } }
            .filter { $0.intersects(box) }
            .sorted { $0.maxY > $1.maxY }
    }

    /// The same, in words already read.
    static func line(_ words: String, in read: [ReadWord], level box: CGRect) -> CGRect? {
        var best: (distance: CGFloat, rect: CGRect)?
        for r in runs(of: words, in: read) {
            let d = abs(r.midY - box.midY)
            guard r.maxX > box.minX, r.minX < box.maxX, d <= max(box.height, r.height, 16) else { continue }
            if best.map({ d < $0.distance }) ?? true { best = (d, r) }
        }
        return best?.rect
    }

    /// Part of a display as it is now, Navi's own windows left out, as a JPEG: `rect` in points
    /// from the display's top-left (a sketch's `before_after` crop). Nil if it can't look.
    static func crop(_ screen: ScreenID, _ rect: CGRect) async -> Data? {
        guard let d = Displays.current().first(where: { $0.id == screen }), let monitor = d.monitor else { return nil }
        return await withCheckedContinuation { done in
            DispatchQueue.global().async {
                guard var image = pixels(monitor), let base = image.pixels else { return done.resume(returning: nil) }
                defer { nw_image_free(&image) }
                let w = Int(image.width), h = Int(image.height)
                let x0 = max(0, min(w - 1, Int(rect.minX * d.scale))), y0 = max(0, min(h - 1, Int(rect.minY * d.scale)))
                let cw = max(1, min(w - x0, Int(rect.width * d.scale))), ch = max(1, min(h - y0, Int(rect.height * d.scale)))
                var part = NWImage(pixels: base + y0 * Int(image.stride) + x0 * 4, width: Int32(cw), height: Int32(ch), stride: image.stride)
                done.resume(returning: encode(&part, width: cw, height: ch))
            }
        }
    }

    /// Raw pixels of one monitor, for checks that look at what was captured.
    static func pixels(_ monitor: HMONITOR) -> NWImage? {
        var image = NWImage()
        return nw_capture_monitor(UnsafeMutableRawPointer(monitor), 0, &image) == 0 ? image : nil
    }
}

/// The screens, for the engine.
final class WinScreens: Shell.ScreenSource {
    private let queue = DispatchQueue(label: "navi.capture")

    func captureAll() async throws -> [any Shell.Screenshot] {
        try await withCheckedThrowingContinuation { done in
            queue.async {
                do { done.resume(returning: try Capture.takeAll()) } catch { done.resume(throwing: error) }
            }
        }
    }

    /// A small grey look at the display as it is now, for `Tutor.Watch` to compare with the
    /// screenshot a reply saw: Navi's own windows are left out of captures. Nil if it can't look.
    func look(at screen: ScreenID, longEdge: Int) async -> Shell.Look? {
        guard let d = Displays.current().first(where: { $0.id == screen }), let monitor = d.monitor else { return nil }
        return await withCheckedContinuation { done in
            queue.async {
                let t0 = Date()
                guard var image = Capture.pixels(monitor) else {
                    trace("Look at the screen: couldn't")
                    return done.resume(returning: nil)
                }
                let g = Capture.grey(image, longEdge: longEdge)
                nw_image_free(&image)
                trace(String(format: "Look at the screen: grabbed (%.0f ms)", Date().timeIntervalSince(t0) * 1000))
                done.resume(returning: Shell.Look(width: g.width, height: g.height, grey: g.pixels, frame: d.points))
            }
        }
    }

    /// A grey image box-averaged down to 16×16.
    static func boxed(_ g: [UInt8], _ w: Int, _ h: Int, side: Int = 16) -> [UInt8] {
        guard w > 0, h > 0, g.count >= w * h else { return [] }
        return (0..<(side * side)).map { i in
            let bx = i % side, by = i / side
            let x0 = bx * w / side, x1 = max(x0 + 1, (bx + 1) * w / side), y0 = by * h / side, y1 = max(y0 + 1, (by + 1) * h / side)
            var sum = 0
            for y in y0..<y1 { for x in x0..<x1 { sum += Int(g[y * w + x]) } }
            return UInt8(sum / ((x1 - x0) * (y1 - y0)))
        }
    }

    /// The mean difference of two same-sized grey images, 0–255 (255 when they can't be compared).
    static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 255 }
        return Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
    }

    func screenUnderPointer() -> ScreenID {
        var cursor = POINT()
        GetCursorPos(&cursor)
        return Displays.id(MonitorFromPoint(cursor, DWORD(MONITOR_DEFAULTTONEAREST)))
    }

    func pointerLocation() -> CGPoint {
        var c = POINT()
        GetCursorPos(&c)
        let displays = Displays.current()
        guard let d = displays.first(where: { c.x >= $0.pixels.left && c.x < $0.pixels.right && c.y >= $0.pixels.top && c.y < $0.pixels.bottom })
                ?? displays.first else { return .zero }
        return Displays.point(Double(c.x), Double(c.y), on: d)
    }

    func frame(of screen: ScreenID) -> CGRect? {
        Displays.current().first { $0.id == screen }?.points
    }

    /// As the Mac: after 150 ms, a 200 px greyscale sample every 90 ms; settled
    /// after five still comparisons (mean difference under 0.8), about half a second.
    func waitForSettle(_ screen: ScreenID, timeout: TimeInterval) async -> Bool {
        guard let monitor = Displays.current().first(where: { $0.id == screen })?.monitor else { return true }
        let deadline = Date().addingTimeInterval(timeout)
        var previous: [UInt8]?
        var steady = 0
        try? await Task.sleep(nanoseconds: 150_000_000)
        while Date() < deadline, !Task.isCancelled {
            let began = Date()
            let sample: [UInt8]? = await withCheckedContinuation { done in
                queue.async {
                    guard var image = Capture.pixels(monitor) else { return done.resume(returning: nil) }
                    defer { nw_image_free(&image) }
                    done.resume(returning: Capture.grey(image, longEdge: 200).pixels)
                }
            }
            guard let sample else { return true }
            if let previous, previous.count == sample.count {
                let diff = zip(previous, sample).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
                steady = Double(diff) / Double(sample.count) < 0.8 ? steady + 1 : 0
                if steady >= 5 { return true }
            }
            previous = sample
            // 90 ms apart, counted from the start of the sample, so a slow capture doesn't stretch it.
            let rest = 0.09 - Date().timeIntervalSince(began)
            if rest > 0 { try? await Task.sleep(nanoseconds: UInt64(rest * 1e9)) }
        }
        return Task.isCancelled
    }
}

extension TapTrigger: Shell.Hotkey {
    var onTap: (() -> Void)? { get { onTrigger } set { onTrigger = newValue } }
}

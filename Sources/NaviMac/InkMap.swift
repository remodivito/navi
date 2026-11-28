import AppKit

/// Where there's something to read on a screen: a coarse grid over a screenshot, each cell
/// marked when it has contrast in it (text, icons, edges). Navi's words use it to settle on
/// empty space rather than over the code or page being worked on. Built from the screenshots
/// Navi takes anyway (its own panes are never in them), so it's as fresh as the last look.
struct InkMap {
    /// A cell's side, in screen points.
    static let cell: CGFloat = 8
    private static let samples = 4                // per cell side: one every 2 points
    private static let contrast: UInt8 = 26       // of 255, between a cell's darkest and lightest sample

    /// The screen it covers, in global AppKit points.
    let frame: NSRect
    let cols: Int, rows: Int
    /// Busy cells above and left of each cell (row 0 is the top of the screen).
    private let sums: [Int32]

    init?(image: CGImage, frame: NSRect) {
        let cols = Int((frame.width / Self.cell).rounded(.up)), rows = Int((frame.height / Self.cell).rounded(.up))
        guard cols > 0, rows > 0, image.width > 0, image.height > 0 else { return nil }
        let n = Self.samples, w = cols * n, h = rows * n
        var grey = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = grey.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .low   // averaging would wash thin text into its background
            ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))   // memory row 0 is the top of the screen
            return true
        }
        guard drawn else { return nil }
        var sums = [Int32](repeating: 0, count: (cols + 1) * (rows + 1))
        for r in 0..<rows {
            var rowSum: Int32 = 0
            for c in 0..<cols {
                var lo = UInt8.max, hi = UInt8.min
                for y in 0..<n {
                    let base = (r * n + y) * w + c * n
                    for x in 0..<n { let v = grey[base + x]; lo = min(lo, v); hi = max(hi, v) }
                }
                if hi - lo > Self.contrast { rowSum += 1 }
                sums[(r + 1) * (cols + 1) + c + 1] = sums[r * (cols + 1) + c + 1] + rowSum
            }
        }
        (self.frame, self.cols, self.rows, self.sums) = (frame, cols, rows, sums)
    }

    /// How much of `r` (global points) has something in it, 0 to 1. The part of `r` off this
    /// screen counts as empty.
    func busy(in r: NSRect) -> CGFloat {
        let x = r.intersection(frame)
        guard !x.isNull, r.width > 0, r.height > 0 else { return 0 }
        let c0 = max(0, Int(((x.minX - frame.minX) / Self.cell).rounded(.down))), c1 = min(cols, Int(((x.maxX - frame.minX) / Self.cell).rounded(.up)))
        let r0 = max(0, Int(((frame.maxY - x.maxY) / Self.cell).rounded(.down))), r1 = min(rows, Int(((frame.maxY - x.minY) / Self.cell).rounded(.up)))
        guard c1 > c0, r1 > r0 else { return 0 }
        let s = sums[r1 * (cols + 1) + c1] - sums[r0 * (cols + 1) + c1] - sums[r1 * (cols + 1) + c0] + sums[r0 * (cols + 1) + c0]
        return CGFloat(s) * Self.cell * Self.cell / (r.width * r.height)
    }

    // MARK: The last look

    private static let lock = NSLock()
    private static var latest: [InkMap] = []

    /// Keeps maps of the screens just looked at.
    static func remember(_ shots: [ScreenShot]) {
        remember(shots.compactMap { InkMap(image: $0.image, frame: $0.screen.frame) })
    }

    static func remember(_ maps: [InkMap]) {
        lock.lock(); latest = maps; lock.unlock()
        DispatchQueue.main.async { NotificationCenter.default.post(name: changed, object: nil) }
    }

    /// Posted (on the main thread) when there's a newer look.
    static let changed = Notification.Name("InkMap.changed")

    /// How much of `r` had something in it at the last look; 0 before any look.
    static func busy(in r: NSRect) -> CGFloat {
        lock.lock(); let maps = latest; lock.unlock()
        return min(1, maps.reduce(0) { $0 + $1.busy(in: r) })
    }
}

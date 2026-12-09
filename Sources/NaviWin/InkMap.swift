import Foundation
import NaviWinGfx

/// Where there's something to read on a screen: a coarse grid over a screenshot, each cell
/// marked when it has contrast in it (text, icons, edges). Navi's words use it to settle on
/// empty space rather than over the code or page being worked on (the calm pane, 2026-11-19;
/// the Mac's `InkMap`). Built from the screenshots Navi takes anyway (its own panes are never
/// in them), so it's as fresh as the last look.
struct InkMap {
    /// A cell's side, in screen points.
    static let cell = 8.0
    /// Samples per cell side: one every 2 points.
    static let samples = 4
    /// Of 255, between a cell's darkest and lightest sample.
    static let contrast = 26

    /// The screen it covers, in global points (y up).
    let frame: CGRect
    let cols: Int, rows: Int
    /// Busy cells above and left of each cell (row 0 is the top of the screen).
    private let sums: [Int32]

    /// From grey samples, `samples` to a cell side, row 0 the top of the screen.
    init?(grey: [UInt8], cols: Int, rows: Int, frame: CGRect) {
        let n = Self.samples, w = cols * n
        guard cols > 0, rows > 0, grey.count >= w * rows * n else { return nil }
        var sums = [Int32](repeating: 0, count: (cols + 1) * (rows + 1))
        for r in 0..<rows {
            var rowSum: Int32 = 0
            for c in 0..<cols {
                var lo = UInt8.max, hi = UInt8.min
                for y in 0..<n {
                    let base = (r * n + y) * w + c * n
                    for x in 0..<n { let v = grey[base + x]; lo = min(lo, v); hi = max(hi, v) }
                }
                if Int(hi) - Int(lo) > Self.contrast { rowSum += 1 }
                sums[(r + 1) * (cols + 1) + c + 1] = sums[r * (cols + 1) + c + 1] + rowSum
            }
        }
        (self.frame, self.cols, self.rows, self.sums) = (frame, cols, rows, sums)
    }

    /// From a captured display (BGRA, any size): each sample is the nearest pixel, never an
    /// average, which would wash thin text into its background.
    init?(image: NWImage, frame: CGRect) {
        let cols = Int((Double(frame.width) / Self.cell).rounded(.up)), rows = Int((Double(frame.height) / Self.cell).rounded(.up))
        let iw = Int(image.width), ih = Int(image.height), stride = Int(image.stride)
        guard cols > 0, rows > 0, iw > 0, ih > 0, let src = image.pixels else { return nil }
        let n = Self.samples, w = cols * n, h = rows * n
        let kx = Double(iw) / Double(frame.width), ky = Double(ih) / Double(frame.height)   // pixels to a point
        let every = Self.cell / Double(n)
        var grey = [UInt8](repeating: 0, count: w * h)
        for sy in 0..<h {
            let row = src + min(ih - 1, Int((Double(sy) + 0.5) * every * ky)) * stride
            for sx in 0..<w {
                let p = row + min(iw - 1, Int((Double(sx) + 0.5) * every * kx)) * 4
                grey[sy * w + sx] = UInt8((Int(p[0]) * 29 + Int(p[1]) * 150 + Int(p[2]) * 77) >> 8)
            }
        }
        self.init(grey: grey, cols: cols, rows: rows, frame: frame)
    }

    /// How much of `r` (global points) has something in it, 0 to 1. The part of `r` off this
    /// screen counts as empty.
    func busy(in r: CGRect) -> Double {
        let x = r.intersection(frame)
        guard !x.isNull, r.width > 0, r.height > 0 else { return 0 }
        let c0 = max(0, Int((Double(x.minX - frame.minX) / Self.cell).rounded(.down))), c1 = min(cols, Int((Double(x.maxX - frame.minX) / Self.cell).rounded(.up)))
        let r0 = max(0, Int((Double(frame.maxY - x.maxY) / Self.cell).rounded(.down))), r1 = min(rows, Int((Double(frame.maxY - x.minY) / Self.cell).rounded(.up)))
        guard c1 > c0, r1 > r0 else { return 0 }
        let s = sums[r1 * (cols + 1) + c1] - sums[r0 * (cols + 1) + c1] - sums[r1 * (cols + 1) + c0] + sums[r0 * (cols + 1) + c0]
        return Double(s) * Self.cell * Self.cell / Double(r.width * r.height)
    }

    /// How much of `r` has something in it on any of `maps`, 0 to 1.
    static func busy(in r: CGRect, on maps: [InkMap]) -> Double { min(1, maps.reduce(0) { $0 + $1.busy(in: r) }) }

    // MARK: The last look

    private static let lock = NSLock()
    private static var kept: [InkMap] = []

    /// Keeps maps of the screens just looked at. The words re-check their place against them
    /// on their next frame.
    static func remember(_ maps: [InkMap]) {
        lock.lock(); kept = maps; lock.unlock()
    }

    /// The maps from the last look; none before any look.
    static var latest: [InkMap] {
        lock.lock(); defer { lock.unlock() }
        return kept
    }
}

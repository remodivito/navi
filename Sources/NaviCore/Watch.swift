import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

extension Tutor {
    /// The topmost window over `centre` that could be a dialog over a step: not Navi's own,
    /// at a normal, floating or modal-panel level (0…8), and big enough not to be a tooltip.
    /// `centre` and the windows' bounds are in the same coordinates (top-left on the Mac).
    public static func windowOver(_ centre: CGPoint, in windows: [ScreenWindow], ownPID: Int32) -> ScreenWindow? {
        windows.first { $0.pid != ownPID && (0...8).contains($0.layer)
            && $0.bounds.width >= 80 && $0.bounds.height >= 40 && $0.bounds.contains(centre) }
    }

    /// Whether some normal window of `pid` can be seen within `area`: a few points across
    /// each of its windows there, at least one with no other normal window over it.
    /// `windows` are front to back, in the same coordinates as `area` (top-left on the Mac).
    public static func isShowing(_ pid: Int32, within area: CGRect, in windows: [ScreenWindow]) -> Bool {
        let normal = windows.filter { $0.layer == 0 && $0.bounds.width >= 80 && $0.bounds.height >= 40 }
        for w in normal where w.pid == pid {
            let r = w.bounds.intersection(area)
            guard !r.isNull, r.width >= 40, r.height >= 40 else { continue }
            for i in 1...4 { for j in 1...4 {
                let p = CGPoint(x: r.minX + r.width * CGFloat(i) / 5, y: r.minY + r.height * CGFloat(j) / 5)
                if normal.first(where: { $0.bounds.contains(p) })?.pid == pid { return true }
            } }
        }
        return false
    }

    /// The topmost window over a step's centre, if it appeared after the step was armed.
    public static func newWindowOver(_ centre: CGPoint, in windows: [ScreenWindow], baseline: Set<UInt32>, ownPID: Int32) -> ScreenWindow? {
        guard let top = windowOver(centre, in: windows, ownPID: ownPID) else { return nil }
        return baseline.contains(top.id) ? nil : top
    }

    /// One answer to "has the screen moved on?", for everything that used to ask it its own
    /// way (the stale check before drawing, the step's patch after a scroll, the dialog poll,
    /// the window watch, the shortcut look).
    ///
    /// Keys scroll too (Ctrl-d, j and k, Page Down), with no scroll event to hear: after a
    /// key, `marksShift` compares the part of the screen round each mark with the reply's
    /// screenshot and says whether it's the same, the same content moved, or something else.
    ///
    /// It holds a reference: the screenshots a reply is based on, and once a step is armed
    /// the 120 pt patch round its ring and the window under it. `changed()` grabs a small
    /// look at the screen now and compares, at 16×16 grey, the patch (threshold
    /// `stepThreshold`) and the whole display (`screenThreshold`); the window under the step
    /// is compared by identity and bounds. The events that used to decide on their own are
    /// wake-ups now: the engine asks `changed()` and applies one rule (`Engine.woke`).
    ///
    /// Thresholds are mean differences in grey levels (0–255). They start at the most
    /// sensitive of the mechanisms they replace: a still screen measures about 1; the
    /// drop-down list that closed under a ring on 2026-10-30 (bug B) measured 1.7 over the
    /// whole screen, far more over the step's patch.
    public final class Watch {
        public enum Change: Equatable { case nothing, stepSpot, window, screen }

        /// The step's patch: 16×16 grey mean difference over this means the step moved.
        public static var stepThreshold: Double = 12
        /// The step's patch after they scrolled: lines of text moving on a dark page average
        /// out at 16×16, so a scroll that plainly moved the code measured 5.9 (Neovim in
        /// Ghostty, 2026-11-20) and the marks stayed where the old lines had been. A still
        /// screen measures about 1 and a toolbar over a zooming map 0, so after a scroll the
        /// step counts as moved from here.
        public static var scrollThreshold: Double = 3
        /// The whole display, the same way.
        public static var screenThreshold: Double = 6
        /// The patch round a step's ring, at least this many points square.
        public static let patch: CGFloat = 120
        /// The looks' long edge in pixels: small enough to grab in tens of milliseconds, big
        /// enough that a patch is still a few dozen pixels across on an ordinary display.
        public static let lookEdge = 400
        public static let thumbSide = 16
        /// A look this recent is used again rather than grabbed afresh (the ring's check
        /// reuses the one taken at the reply's first words, so the ring waits on no grab).
        public static let lookReuse: TimeInterval = 1.0

        let screens: any Shell.ScreenSource
        let ui: any Shell.UIReader

        public init(screens: any Shell.ScreenSource, ui: any Shell.UIReader) {
            (self.screens, self.ui) = (screens, ui)
        }

        /// The reference: the screenshots the reply is based on, by display, and their looks (made as needed).
        private var shots: [ScreenID: any Shell.Screenshot] = [:]
        private var looks: [ScreenID: Shell.Look] = [:]
        private var cursorScreen: ScreenID?

        /// The armed step's place in the reference.
        public struct Spot {
            public var center: CGPoint
            public var rect: CGRect
            public var display: ScreenID
            /// The patch at 16×16 grey, from the reference screenshot; nil if the shell gave no look.
            public var patch: [UInt8]?
            /// The window under the step when it was armed, if the shell can tell.
            public var window: ScreenWindow?
        }
        public private(set) var spot: Spot?
        /// The window under the step at the last `changed()`, for naming it.
        public private(set) var windowNow: ScreenWindow?
        /// How many looks have been grabbed (checks count them).
        public private(set) var grabs = 0
        /// The last look grabbed, for a check that follows close on another.
        private var latest: (look: Shell.Look, display: ScreenID, at: Date)?

        /// A new reply is based on `shots`: they're the reference from here, with no step yet.
        public func reference(_ shots: [any Shell.Screenshot]) {
            self.shots = Dictionary(shots.map { ($0.screenID, $0) }) { a, _ in a }
            looks = [:]
            cursorScreen = (shots.first(where: \.hasCursor) ?? shots.first)?.screenID
            spot = nil
            latest = nil
        }

        /// A step is armed: remember its patch in the reference, and the window under it now.
        public func follow(_ step: Walkthrough.Step) {
            let rect = Self.patchRect(for: step)
            let patch = look(of: step.display).flatMap { Self.thumb($0, in: rect) }
            spot = Spot(center: step.center, rect: rect, display: step.display, patch: patch, window: ui.windowOver(step.center))
        }

        /// The step is gone: back to watching the whole display.
        public func forget() { spot = nil }

        /// The patch to compare: `patch` points square round the step's centre, or its ring if that's bigger.
        public static func patchRect(for step: Walkthrough.Step) -> CGRect {
            let side = max(patch, step.ring.width, step.ring.height)
            return CGRect(x: step.center.x - side / 2, y: step.center.y - side / 2, width: side, height: side)
        }

        private func look(of display: ScreenID) -> Shell.Look? {
            if let l = looks[display] { return l }
            guard let l = shots[display]?.look(longEdge: Self.lookEdge) else { return nil }
            looks[display] = l
            return l
        }

        /// Whether the screen has moved on from the reference: the window under the step
        /// first (gone, moved or covered), then the step's patch, then the whole display.
        /// `.nothing` when it can't tell. `quiet` keeps a "nothing" out of the trace (the timer).
        /// `reuse`: a look grabbed within `lookReuse` serves instead of a fresh one.
        /// `scrolled`: they scrolled, so the patch counts as moved from `scrollThreshold`.
        @MainActor
        public func changed(why: String, quiet: Bool = false, reuse: Bool = false, scrolled: Bool = false) async -> Change {
            guard let display = spot?.display ?? cursorScreen, shots[display] != nil else {
                trace("Watch (\(why)): no reference screenshot.")
                return .nothing
            }
            var window = "none"
            if let s = spot {
                let now = ui.windowOver(s.center)
                windowNow = now
                switch (s.window, now) {
                case (nil, nil): window = "none"
                case (nil, _?): window = "new: \(now?.name ?? "?")"
                case (_?, nil): window = "gone"
                case (let a?, let b?): window = a.id == b.id && a.bounds == b.bounds ? "same" : a.id == b.id ? "moved" : "another: \(b.name)"
                }
                if window != "none", window != "same" {
                    trace("Watch (\(why)): the window under the step is \(window) → window")
                    return .window
                }
            }
            var now: Shell.Look?
            var reused = ""
            if reuse, let l = latest, l.display == display, Date().timeIntervalSince(l.at) < Self.lookReuse {
                now = l.look
                reused = String(format: " (the look from %.1f s ago)", Date().timeIntervalSince(l.at))
            } else {
                grabs += 1
                now = await screens.look(at: display, longEdge: Self.lookEdge)
                if let now { latest = (now, display, Date()) }
            }
            guard let now, let ref = look(of: display) else {
                if !quiet { trace("Watch (\(why)): can't look → nothing") }
                return .nothing
            }
            var spotDiff: Double?
            if let s = spot, let before = s.patch, let after = Self.thumb(now, in: s.rect) { spotDiff = Self.difference(before, after) }
            let screenDiff = Self.difference(Self.thumb(ref) ?? [], Self.thumb(now) ?? [])
            let moved = scrolled ? Self.scrollThreshold : Self.stepThreshold
            let result: Change = (spotDiff ?? 0) > moved ? .stepSpot : screenDiff > Self.screenThreshold ? .screen : .nothing
            if !quiet || result != .nothing {
                trace(String(format: "Watch (%@%@): step spot %@, screen %.1f, window %@ → %@", why, reused,
                             spotDiff.map { String(format: "%.1f", $0) } ?? "-", screenDiff, window, "\(result)"))
            }
            return result
        }

        // MARK: Pure comparison

        /// `rect` (global points) of `look`, or all of it, as a 16×16 grey thumbnail by box
        /// averaging; nil if the rect misses the display.
        public static func thumb(_ look: Shell.Look, in rect: CGRect? = nil) -> [UInt8]? {
            let n = thumbSide
            var x0 = 0, y0 = 0, x1 = look.width, y1 = look.height
            if let rect {
                let f = look.frame
                guard f.width > 0, f.height > 0 else { return nil }
                let sx = CGFloat(look.width) / f.width, sy = CGFloat(look.height) / f.height
                x0 = max(0, Int(((rect.minX - f.minX) * sx).rounded(.down)))
                x1 = min(look.width, Int(((rect.maxX - f.minX) * sx).rounded(.up)))
                y0 = max(0, Int(((f.maxY - rect.maxY) * sy).rounded(.down)))   // the look's rows run top down
                y1 = min(look.height, Int(((f.maxY - rect.minY) * sy).rounded(.up)))
            }
            let w = x1 - x0, h = y1 - y0
            guard w > 0, h > 0, look.grey.count == look.width * look.height else { return nil }
            var out = [UInt8](repeating: 0, count: n * n)
            let width = look.width
            look.grey.withUnsafeBufferPointer { grey in
                for j in 0..<n {
                    let ya = y0 + j * h / n, yb = min(y1, max(ya + 1, y0 + (j + 1) * h / n))
                    for i in 0..<n {
                        let xa = x0 + i * w / n, xb = min(x1, max(xa + 1, x0 + (i + 1) * w / n))
                        var sum = 0
                        for y in ya..<yb {
                            var p = grey.baseAddress! + y * width + xa
                            for _ in xa..<xb { sum += Int(p.pointee); p += 1 }
                        }
                        let count = (yb - ya) * (xb - xa)
                        out[j * n + i] = count > 0 ? UInt8(sum / count) : 0
                    }
                }
            }
            return out
        }

        // MARK: Scrolled under the marks

        /// What became of the part of the screen the marks are on.
        public enum Shift: Equatable {
            /// As it was, give or take a line being typed or a cursor moving.
            case same
            /// The same content, moved: `by` points, up the screen when positive (they scrolled down).
            case scrolled(by: CGFloat)
            /// Something else is there now (another file, a page, a panel).
            case changed
        }

        /// A reading of `shift(from:to:in:)`, for the trace: how different the part is where
        /// it stands (`still`), and at the best other alignment (`moved`), in grey levels.
        public struct ShiftReading: Equatable {
            public var shift: Shift
            public var still: Double
            public var moved: Double
            public var rows: Int
        }

        /// Under this, the part hasn't changed (a still screen re-grabbed measures well under 1).
        public static var shiftStill: Double = 2
        /// A scroll explains the change when the content lines up again, moved, at this
        /// fraction of how different it is unmoved (and at no more than `shiftFit` in itself).
        public static var shiftRatio: Double = 0.4
        public static var shiftFit: Double = 4
        /// Rows left out of each comparison, the worst-fitting ones: a title bar and a status
        /// line that stay put while the text between them scrolls, a cursor, a line being typed.
        public static var shiftTrim: Double = 0.25

        /// Whether the content in `rect` (global points) moved between two looks, and by how
        /// much. Each row of the part is summed into a few bands across its width; the two
        /// looks are compared row by row as they stand and at every vertical offset up to
        /// half the part's height, leaving out the worst-fitting rows. Looks of different
        /// sizes, or a part too small to tell, read as `same`.
        public static func shift(from before: Shell.Look, to after: Shell.Look, in rect: CGRect) -> ShiftReading {
            let none = ShiftReading(shift: .same, still: 0, moved: 0, rows: 0)
            guard before.width == after.width, before.height == after.height, before.frame == after.frame,
                  before.grey.count == before.width * before.height, after.grey.count == before.grey.count,
                  before.frame.width > 0, before.frame.height > 0 else { return none }
            let f = before.frame
            let sx = CGFloat(before.width) / f.width, sy = CGFloat(before.height) / f.height
            let x0 = max(0, Int(((rect.minX - f.minX) * sx).rounded())), x1 = min(before.width, Int(((rect.maxX - f.minX) * sx).rounded()))
            let y0 = max(0, Int(((f.maxY - rect.maxY) * sy).rounded())), y1 = min(before.height, Int(((f.maxY - rect.minY) * sy).rounded()))
            let bands = 12, w = x1 - x0, rows = y1 - y0
            guard w >= bands * 2, rows >= 24 else { return none }
            func signature(_ look: Shell.Look) -> [Int32] {
                var out = [Int32](repeating: 0, count: rows * bands)
                look.grey.withUnsafeBufferPointer { g in
                    for r in 0..<rows {
                        let base = (y0 + r) * look.width
                        for b in 0..<bands {
                            let xa = x0 + b * w / bands, xb = x0 + (b + 1) * w / bands
                            var sum: Int32 = 0
                            for x in xa..<xb { sum += Int32(g[base + x]) }
                            out[r * bands + b] = sum / Int32(max(1, xb - xa))
                        }
                    }
                }
                return out
            }
            let a = signature(before), b = signature(after)
            var rowCost = [Int32](repeating: 0, count: rows)
            // after[r] against before[r + k]: k > 0 when the content moved up the screen.
            func cost(_ k: Int) -> Double {
                let lo = max(0, -k), hi = min(rows, rows - k)
                let n = hi - lo
                guard n > 0 else { return .infinity }
                for r in lo..<hi {
                    var c: Int32 = 0
                    let ia = (r + k) * bands, ib = r * bands
                    for j in 0..<bands { c += abs(a[ia + j] - b[ib + j]) }
                    rowCost[r - lo] = c
                }
                rowCost[0..<n].sort()
                let kept = max(1, Int(Double(n) * (1 - shiftTrim)))
                var total = 0
                for i in 0..<kept { total += Int(rowCost[i]) }
                return Double(total) / Double(kept * bands)
            }
            let still = cost(0)
            guard still >= shiftStill else { return ShiftReading(shift: .same, still: still, moved: still, rows: rows) }
            var best = Double.infinity, bestK = 0
            for k in -(rows / 2)...(rows / 2) where k != 0 {
                let c = cost(k)
                if c < best { (best, bestK) = (c, k) }
            }
            if best <= still * shiftRatio, best <= shiftFit {
                return ShiftReading(shift: .scrolled(by: CGFloat(bestK) / sy), still: still, moved: best, rows: rows)
            }
            return ShiftReading(shift: .changed, still: still, moved: best, rows: rows)
        }

        /// The part of the screen compared for one mark: the mark and the lines round it, so
        /// a line being typed on it is a small share of the rows (left out), and a scroll of
        /// a few lines still lines up inside it.
        public static func shiftRegion(for mark: CGRect) -> CGRect {
            let wide = max(0, (240 - mark.width) / 2)
            return mark.insetBy(dx: -max(40, wide), dy: -120)
        }

        /// What became of the screen under the marks since the reply's screenshot: the first
        /// mark whose part scrolled or changed, or the stillest reading if none did. Nil when
        /// there's no reference to compare with or no mark on a display it has.
        @MainActor
        public func marksShift(_ marks: [CGRect]) async -> ShiftReading? {
            var calm: ShiftReading?
            for display in shots.keys.sorted() {
                guard let ref = look(of: display) else { continue }
                let here = marks.filter { ref.frame.contains(CGPoint(x: $0.midX, y: $0.midY)) }
                guard !here.isEmpty else { continue }
                grabs += 1
                guard let now = await screens.look(at: display, longEdge: Self.lookEdge) else { continue }
                latest = (now, display, Date())
                for mark in here {
                    let r = Self.shift(from: ref, to: now, in: Self.shiftRegion(for: mark))
                    if r.shift != .same { return r }
                    if r.rows > 0, r.still >= (calm?.still ?? -1) { calm = r }
                }
            }
            return calm
        }

        /// The mean difference between two thumbnails, 0–255; 255 if they can't be compared.
        public static func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
            guard a.count == b.count, !a.isEmpty else { return 255 }
            return Double(zip(a, b).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(a.count)
        }
    }
}

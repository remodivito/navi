import Foundation
import WinSDK
import NaviCore

/// Windows' monitors in the engine's terms: global **points**, origin at the
/// primary's bottom-left, y up (Shell.swift's contract).
///
/// Windows has no shared point space across monitors at different scales, only
/// physical pixels plus a scale per monitor. So each monitor's point frame is
/// its size in DIPs, laid edge to edge the way the monitors touch physically,
/// starting from the primary, as macOS lays out its displays. Within a monitor
/// a point is exactly a DIP, so a 30 pt ring is the same size on every screen.
struct Display: Equatable {
    let id: ScreenID
    let monitor: HMONITOR?          // nil in checks
    let pixels: RECT                // physical, virtual-screen coordinates, y down
    let scale: Double               // physical pixels per DIP
    var points = CGRect.zero        // filled in by `Displays.layout`
    /// The part not under the taskbar, in physical pixels (nil: the whole display).
    var work: RECT? = nil

    /// The work area in global points.
    var workPoints: CGRect {
        guard let w = work else { return points }
        let tl = Displays.point(Double(w.left), Double(w.top), on: self), br = Displays.point(Double(w.right), Double(w.bottom), on: self)
        return CGRect(x: tl.x, y: br.y, width: br.x - tl.x, height: tl.y - br.y)
    }

    var isPrimary: Bool { pixels.left == 0 && pixels.top == 0 }
    var widthPt: Double { Double(pixels.right - pixels.left) / scale }
    var heightPt: Double { Double(pixels.bottom - pixels.top) / scale }

    static func == (a: Display, b: Display) -> Bool { a.id == b.id && a.points == b.points }
}

enum Displays {
    static func id(_ monitor: HMONITOR) -> ScreenID { ScreenID(truncatingIfNeeded: UInt(bitPattern: Int(bitPattern: monitor))) }

    /// The monitors now, primary first, then left to right, laid out in points.
    static func current() -> [Display] {
        layout(Screen.monitors().map { monitor, rect in
            var dpiX: UINT = 96, dpiY: UINT = 96
            _ = GetDpiForMonitor(monitor, MDT_EFFECTIVE_DPI, &dpiX, &dpiY)
            var info = MONITORINFO()
            info.cbSize = DWORD(MemoryLayout<MONITORINFO>.size)
            var d = Display(id: id(monitor), monitor: monitor, pixels: rect, scale: Double(dpiX) / 96)
            if GetMonitorInfoW(monitor, &info) { d.work = info.rcWork }
            return d
        })
    }

    /// Lays monitors out in points: the primary at the origin, then each one beside
    /// a placed neighbour it touches, offset along the shared edge in the neighbour's
    /// scale. One that touches nothing falls back to its pixels over its own scale.
    static func layout(_ list: [Display]) -> [Display] {
        var all = list.sorted { a, b in
            if a.isPrimary != b.isPrimary { return a.isPrimary }
            return (a.pixels.left, a.pixels.top) < (b.pixels.left, b.pixels.top)
        }
        guard !all.isEmpty else { return [] }
        // Top-down point frames first (x, yDown, w, h); flipped at the end.
        var down: [Int: CGRect] = [0: CGRect(x: 0, y: 0, width: all[0].widthPt, height: all[0].heightPt)]
        var progress = true
        while down.count < all.count && progress {
            progress = false
            for i in all.indices where down[i] == nil {
                let m = all[i].pixels
                for (j, placed) in down {
                    let p = all[j].pixels, ps = all[j].scale
                    let overlapsV = m.top < p.bottom && m.bottom > p.top
                    let overlapsH = m.left < p.right && m.right > p.left
                    var origin: CGPoint?
                    if overlapsV && m.left == p.right {
                        origin = CGPoint(x: placed.maxX, y: placed.minY + Double(m.top - p.top) / ps)
                    } else if overlapsV && m.right == p.left {
                        origin = CGPoint(x: placed.minX - all[i].widthPt, y: placed.minY + Double(m.top - p.top) / ps)
                    } else if overlapsH && m.top == p.bottom {
                        origin = CGPoint(x: placed.minX + Double(m.left - p.left) / ps, y: placed.maxY)
                    } else if overlapsH && m.bottom == p.top {
                        origin = CGPoint(x: placed.minX + Double(m.left - p.left) / ps, y: placed.minY - all[i].heightPt)
                    }
                    if let origin {
                        down[i] = CGRect(origin: origin, size: CGSize(width: all[i].widthPt, height: all[i].heightPt))
                        progress = true
                        break
                    }
                }
            }
        }
        for i in all.indices where down[i] == nil {
            down[i] = CGRect(x: Double(all[i].pixels.left) / all[i].scale, y: Double(all[i].pixels.top) / all[i].scale,
                             width: all[i].widthPt, height: all[i].heightPt)
        }
        let primaryHeight = down[0]!.height
        for i in all.indices {
            let d = down[i]!
            all[i].points = CGRect(x: d.minX, y: primaryHeight - d.maxY, width: d.width, height: d.height)
        }
        return all
    }

    /// A physical pixel on `d` as a global point.
    static func point(_ x: Double, _ y: Double, on d: Display) -> CGPoint {
        CGPoint(x: d.points.minX + (x - Double(d.pixels.left)) / d.scale,
                y: d.points.maxY - (y - Double(d.pixels.top)) / d.scale)
    }

    /// A global point as a physical pixel on `d`.
    static func pixel(_ p: CGPoint, on d: Display) -> (x: Double, y: Double) {
        (Double(d.pixels.left) + (p.x - d.points.minX) * d.scale, Double(d.pixels.top) + (d.points.maxY - p.y) * d.scale)
    }

    /// The display a global point is on, or the nearest one.
    static func display(at p: CGPoint, in list: [Display]) -> Display? {
        list.first { $0.points.contains(p) } ?? list.min { distance(p, $0.points) < distance(p, $1.points) }
    }

    private static func distance(_ p: CGPoint, _ r: CGRect) -> Double {
        let dx = max(r.minX - p.x, 0, p.x - r.maxX), dy = max(r.minY - p.y, 0, p.y - r.maxY)
        return hypot(dx, dy)
    }
}

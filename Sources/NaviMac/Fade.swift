import AppKit
import NaviCore

/// Fades that end where they were meant to. A window's `animator()` fade is stepped by Navi's own
/// timers, so one that doesn't run leaves the window wherever it started: on 2026-11-24 the
/// question bar started at nothing, was never faded in, and took a whole question unseen. Every
/// fade made here is followed by a look, just after it should have finished, that sets the value
/// outright if it isn't there, and logs that it had to and how late the look itself ran.
enum Fade {
    /// The opacity each window was last asked to reach, so an older fade's look never undoes a newer one.
    private static var wanted: [ObjectIdentifier: CGFloat] = [:]
    /// Past the fade's own time before the look.
    private static let grace: TimeInterval = 0.25

    /// Fades `window` to `alpha`. `done` runs once, when the fade finishes or, failing that, at the look.
    static func window(_ window: NSWindow, to alpha: CGFloat, over duration: TimeInterval, timing: CAMediaTimingFunction? = nil,
                       name: String, then done: (() -> Void)? = nil) {
        let id = ObjectIdentifier(window)
        wanted[id] = alpha
        var finished = false
        let finish = { if !finished { finished = true; done?() } }
        NSAnimationContext.runAnimationGroup({ c in
            c.duration = duration
            if let timing { c.timingFunction = timing }
            window.animator().alphaValue = alpha
        }, completionHandler: finish)
        let asked = Date(), wait = duration + grace
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak window] in
            guard let window, wanted[id] == alpha else { return }
            if abs(window.alphaValue - alpha) > 0.02 {
                trace(String(format: "%@ was at opacity %.2f, not %.2f, after its fade (the look ran %.1f s late): set outright.",
                             name, window.alphaValue, alpha, Date().timeIntervalSince(asked) - wait))
                window.alphaValue = alpha
            }
            finish()
        }
    }

    /// The same for a view fading in to full: `still` says the view is still meant to be showing.
    static func view(_ view: NSView, over duration: TimeInterval, timing: CAMediaTimingFunction? = nil, name: String,
                     still: @escaping () -> Bool) {
        NSAnimationContext.runAnimationGroup { c in
            c.duration = duration
            if let timing { c.timingFunction = timing }
            view.animator().alphaValue = 1
        }
        let asked = Date(), wait = duration + grace
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak view] in
            guard let view, still(), view.alphaValue < 0.98 else { return }
            trace(String(format: "%@ was at opacity %.2f after its fade in (the look ran %.1f s late): set outright.",
                         name, view.alphaValue, Date().timeIntervalSince(asked) - wait))
            view.alphaValue = 1
        }
    }
}

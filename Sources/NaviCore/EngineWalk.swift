import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// A way Navi walks them along, item by item, with every click theirs: a menu path
/// ("Choose View › Panels › Layers", often because a full-screen app hides its menu bar)
/// or a drop-down list ("Open the Renderer list and choose Graduated"). The first item is
/// on screen from the start; each next one shows only once they've opened the one before
/// it. Navi rings whichever item along the way is showing and deepest, choosing the last
/// one is the step taken, and closing everything without choosing brings the ring back to
/// the start. Navi only shows the way: it never asks Claude between the items.
struct Walk {
    enum Route {
        /// A path from the menu bar, into submenus.
        case menu([String])
        /// A drop-down: the step on its control (ringed and armed already), then the item
        /// to pick once the list opens.
        case list(control: Walkthrough.Step, item: String)
    }
    /// A list's control is the step as first armed; refined (snapped to the real control) later.
    var route: Route
    let app: Shell.AppInfo
    let display: ScreenID
    /// Which item along the way is ringed now (0 is on screen from the start).
    var depth = 0
    /// The pointer was on the last item as it was last seen: if everything closes now,
    /// that's the item chosen, even if the click never reached us.
    var onLast = false
    let sentence: String
    /// The app is full screen: the menu bar only shows with the pointer at the top.
    let barHidden: Bool
    /// A list: when they clicked its control. The item is looked for from then on, and a
    /// list that never shows it hands over to a look (`Tutor.listShowWait`).
    var openedAt: Date?
    /// A list's item has been looked for once before its control was clicked: the list may
    /// be open already (they opened it from its arrow, and the reply still names the control).
    var lookedFirst = false
    let token = UUID()

    /// The items' names along the way.
    var titles: [String] {
        switch route {
        case .menu(let path): return path.map(MenuKeys.clean)
        case .list(let control, let item): return [control.label, item]
        }
    }
    var last: Int { titles.count - 1 }
    var isList: Bool { if case .list = route { return true } else { return false } }
    var name: String { isList ? "List walk" : "Menu walk" }
    /// The walk has them past its first item: what the screen does now is the walk going
    /// on, not something for `Tutor.Watch` to look at.
    var underway: Bool { depth > 0 || openedAt != nil || !isList }
}

extension Tutor.Engine {
    /// How often the open menus are looked at while walking a menu; an open list less
    /// often, since finding its item may mean reading the screen.
    static let menuWalkInterval: TimeInterval = 0.15
    static let listWalkInterval: TimeInterval = 0.3

    /// Starts walking `item`'s path, if its menu-bar item can be found: rings it, and
    /// returns the step to arm. Nil leaves the reply as it was (a "tell me when" step).
    @MainActor
    func startMenuWalk(_ item: MenuKeys.Item, sentence: String) async -> Walkthrough.Step? {
        guard let app = frontApp(), app.pid != ownPID,
              let spot = await ui.menuItem(item.path, depth: 0, app: app) else { return nil }
        trace("Menu walk: \(item.pathText)\(spot.barHidden ? " (menu bar hidden)" : "")", content: true)
        walk = Walk(route: .menu(item.path), app: app, display: screens.screenUnderPointer(), sentence: sentence, barHidden: spot.barHidden)
        caption.followMenus(true)
        return ringWalkItem(spot, depth: 0)
    }

    /// Starts walking a list from `control`, the step on its drop-down (ringed, armed and
    /// pinned already, so it stays as it is): once the list opens, the ring moves onto `item`.
    func startListWalk(from control: Walkthrough.Step, item: String) {
        guard let app = frontApp(), app.pid != ownPID, !control.quiz, control.kind == .click else { return }
        trace("List walk: \(control.label) › \(item)", content: true)
        walk = Walk(route: .list(control: control, item: item), app: app, display: control.display, sentence: control.sentence, barHidden: false)
    }

    /// Where the item at `depth` is now; nil while whatever holds it is closed.
    @MainActor
    func walkSpot(_ w: Walk, depth: Int) async -> Shell.MenuSpot? {
        switch w.route {
        case .menu(let path): return await ui.menuItem(path, depth: depth, app: w.app)
        case .list(let control, let item):
            if depth == 0 { return Shell.MenuSpot(frame: control.ring) }
            return await ui.listItem(item, near: control.ring, on: w.display, app: w.app)
        }
    }

    /// The ring and the step for one item along the way.
    @MainActor
    func ringWalkItem(_ spot: Shell.MenuSpot, depth: Int) -> Walkthrough.Step? {
        guard let w = walk else { return nil }
        let title = w.titles[depth]
        let f = spot.frame
        let center = CGPoint(x: f.midX, y: f.midY)
        overlay.clearSteps()
        // On the way down a submenu opens as the pointer rests on its item; the last item is clicked.
        if depth > 0, depth < w.last {
            overlay.drawTarget(center, radius: max(f.width, f.height) / 2, label: title, snapped: f, verb: "Point at", on: w.display, delay: 0)
        } else {
            overlay.drawTarget(center, radius: max(f.width, f.height) / 2, label: title, snapped: f, hover: false, on: w.display, delay: 0)
        }
        var step = Walkthrough.Step(center: center, radius: max(f.width, f.height) / 2, label: title, hover: false,
                                    display: w.display, sentence: w.sentence, armedAt: Date())
        step.area = f
        walk?.depth = depth
        return step
    }

    /// What the caption's kicker says for the ringed item.
    var walkKicker: String {
        guard let w = walk else { return "" }
        let title = w.titles[w.depth].uppercased()
        if w.depth == 0, w.barHidden { return "YOUR MOVE · MOVE TO THE TOP, THEN CLICK \(title)" }
        if w.depth < w.last, w.depth > 0 { return "YOUR MOVE · POINT AT \(title)" }
        return "YOUR MOVE · CLICK \(title)"
    }

    /// They clicked a list's control: the item is looked for from now on. If the list never
    /// shows it (an app whose lists Navi can't read), the click is the step as it always
    /// was, and a look at the open list follows.
    func listOpened() {
        guard let w = walk, w.isList, w.depth == 0, w.openedAt == nil else { return }
        walk?.openedAt = Date()
        let token = w.token
        Task { @MainActor in
            await self.wait(Tutor.listShowWait)
            guard let w = self.walk, w.token == token, w.depth == 0, let s = self.lesson?.armed else { return }
            trace("List walk: \(w.titles[w.last]) hasn't shown in \(Int(Tutor.listShowWait)) s: looking at the list instead.")
            self.stopWalk()
            self.advance(s, hovered: false)
        }
    }

    /// Follows the way while the walk lasts: the ring goes onto the deepest item that's
    /// showing, back to the start if they close everything, and the step is taken when it
    /// all closes from the last item.
    func followWalk() {
        guard let token = walk?.token, walkLoop != token else { return }   // once per walk
        walkLoop = token
        Task { @MainActor in
            defer { if self.walkLoop == token { self.walkLoop = nil } }
            while let w = self.walk, w.token == token, self.lesson?.armed != nil {
                try? await Task.sleep(nanoseconds: UInt64((w.isList ? Self.listWalkInterval : Self.menuWalkInterval) * 1_000_000_000))
                guard let w = self.walk, w.token == token, self.lesson?.armed != nil else { return }
                // The deepest item along the way that's showing now. A list's item is looked
                // for only once they've clicked its control (reading the screen isn't free), and
                // once at the start, in case its list is open already: clicking the control
                // then would close it (QGIS's Value list, opened from its arrow, in a 4 Nov take).
                var deepest = 0
                var spot: Shell.MenuSpot?
                let first = w.isList && !w.lookedFirst
                if first { self.walk?.lookedFirst = true }
                if w.underway || first {
                    for d in stride(from: w.last, through: 1, by: -1) {
                        if let s = await self.walkSpot(w, depth: d) { deepest = d; spot = s; break }
                    }
                }
                guard let current = self.walk, current.token == token else { return }
                if deepest == w.last, let spot {
                    self.walk?.onLast = spot.frame.insetBy(dx: -4, dy: -2).contains(self.screens.pointerLocation())
                }
                if deepest == 0, current.depth == w.last, current.onLast, let s = self.lesson?.armed {
                    trace("\(w.name): closed from \"\(s.label)\": taken.")
                    self.stopWalk()
                    self.advance(s, hovered: false)
                    return
                }
                guard deepest != current.depth else { continue }
                if deepest == 0 { spot = await self.walkSpot(w, depth: 0) }
                guard let spot, self.walk?.token == token else { continue }
                trace("\(w.name): ring \"\(w.titles[deepest])\"", content: true)
                if deepest == 0, case .list(let control, _) = w.route {
                    // The list closed without a choice: the control again, as it was.
                    self.overlay.clearSteps()
                    self.redrawRing(control)
                    self.lesson?.armed = control
                    self.stepLabel = control.label
                    self.walk?.depth = 0
                    self.walk?.openedAt = nil
                    self.enter(.showing(.walk(kicker: self.walkKicker)))
                    self.caption.pin(to: control.ring)
                } else if let step = self.ringWalkItem(spot, depth: deepest) {
                    self.lesson?.armed = step
                    self.stepLabel = step.label
                    self.enter(.showing(.walk(kicker: self.walkKicker)))
                    // The words go beside the item (a menu's ring moves too often for that).
                    if w.isList { self.caption.pin(to: step.ring) }
                }
                // Moving onto the last item keeps what was just seen of the pointer on it.
                if deepest != w.last { self.walk?.onLast = false }
            }
        }
    }

    func stopWalk() {
        guard let w = walk else { return }
        walk = nil
        if !w.isList { caption.followMenus(false) }
    }
}

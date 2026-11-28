import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// The list walk: "Open the Renderer list and choose Graduated" is one step, not two trips.
/// The drop-down is ringed; the moment the list opens, the ring moves onto the item; choosing
/// it is the step taken, with no look between. A list that never shows its item hands over to
/// a look, as it always did. (The menu walk's own checks are in `MenuKeysChecks`.)
public enum WalkChecks {
    @MainActor
    public static func run(_ check: (String, Bool) -> Void) async {
        // MARK: The item to pick

        do {
            check("list pick: the tag names the item", TagParser.pick("Open it. [STEP:pick:400,90,694,20:Renderer list:Graduated]") == "Graduated")
            let p = TagParser.parse("Open the Renderer list and choose Graduated. [STEP:pick:400,90,694,20:Renderer list:Graduated]")
            var ok = false
            if case .target(let c, _, let l, _, let box, let double)? = p.annotations.first {
                ok = c == CGPoint(x: 747, y: 100) && l == "Renderer list" && box == CGSize(width: 694, height: 20) && double == false
            }
            check("list pick: the tag's step is a click on the drop-down, named after it", ok && p.text == "Open the Renderer list and choose Graduated.")
            check("list pick: a screen suffix isn't the item",
                  TagParser.pick("[STEP:pick:400,90,694,20:Renderer list:Graduated:screen2]") == "Graduated"
                    && TagParser.parse("[STEP:pick:400,90,694,20:Renderer list:Graduated:screen2]").annotations.first?.screen == 2
                    && TagParser.pick("[STEP:pick:400,90,694,20:Renderer list:screen2]") == nil)
            check("list pick: a pick with no item is a plain click step",
                  TagParser.pick("[STEP:pick:400,90,694,20:Renderer list]") == nil
                    && TagParser.parse("[STEP:pick:400,90,694,20:Renderer list]").annotations.first?.stepKind == .click)
            check("list pick: the words name the item (the older replies)",
                  Tutor.listPick(in: "Open the renderer list at the top and choose Graduated, which sizes dots by a value.") == "Graduated"
                    && Tutor.listPick(in: "Open the Method list and choose Size, so each class gets its own dot size.") == "Size"
                    && Tutor.listPick(in: "Open that drop-down again and pick Graduated from the list.") == "Graduated"
                    && Tutor.listPick(in: "Click the Value drop-down and choose \"pop\" there.") == "pop")
            check("list pick: a description of the item isn't its name",
                  Tutor.listPick(in: "Open its drop-down list and choose the field that holds city size, such as population.") == nil
                    && Tutor.listPick(in: "Open this drop-down to switch to a renderer that sizes dots by value.") == nil
                    && Tutor.listPick(in: "Click Apply to put those sizes on the map.") == nil)
        }

        // MARK: The walk

        func walker(_ reply: String, realWait: Bool = true) async -> (Tutor.Engine, FakeShell, () -> Int) {
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            // The wait for a list to show its item: real here, so the walk gets its chance.
            e.wait = realWait ? { s in try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) } : { _ in }
            e.host = fake.host
            e.lessonWatch = fake.watch
            e.topicPill = fake.pill
            e.frontApp = { Shell.AppInfo(bundleID: "org.qgis.qgis3", name: "QGIS", pid: 99) }
            e.actions = fake.errands
            var sends = 0
            // The look after the step sees the choice made.
            e.send = { _, _, onText in
                sends += 1
                let r = sends == 1 ? reply : "Graduated is set. [DONE]"
                onText(r)
                try? await Task.sleep(nanoseconds: 2_000_000)
                return r
            }
            let shots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
            try? await e.runTurn([], shots: shots, goal: "size dots by value", anchor: CGPoint(x: 700, y: 450), gen: 0)
            return (e, fake, { sends })
        }
        func settle() async { try? await Task.sleep(nanoseconds: 450_000_000) }
        func mid(_ r: CGRect) -> CGPoint { CGPoint(x: r.midX, y: r.midY) }
        let reply = "Symbology shows Single Symbol. Open the Renderer list and choose Graduated. [STEP:pick:400,90,694,20:Renderer list:Graduated]"
        let item = CGRect(x: 200, y: 800, width: 347, height: 11)

        do {
            let (e, fake, sends) = await walker(reply)
            let control = e.lesson?.armed?.ring ?? .zero
            check("list walk: the drop-down is the step, its words beside it, and the walk waits on it",
                  e.lesson?.armed?.label == "Renderer list" && e.walk != nil && e.walk?.depth == 0
                    && fake.caption.kicker == "YOUR MOVE · CLICK RENDERER LIST" && fake.caption.pinned == control)
            e.stepClicked(at: mid(control))
            check("list walk: opening the list isn't the step", sends() == 1 && e.lesson?.armed?.label == "Renderer list" && e.walk?.openedAt != nil)
            fake.ui.listFrames["Graduated"] = item
            await settle()
            check("list walk: when the list opens, the ring moves onto the item, named, and the words go beside it",
                  e.lesson?.armed?.label == "Graduated" && e.lesson?.armed?.area == item && e.walk?.depth == 1
                    && fake.caption.kicker == "YOUR MOVE · CLICK GRADUATED" && fake.caption.pinned == item
                    && fake.log.contains { $0.hasPrefix("target ") && $0.contains(" Graduated on ") })
            e.stepClicked(at: CGPoint(x: item.midX, y: item.minY - 20))
            check("list walk: the row below doesn't count", sends() == 1 && e.lesson?.armed?.label == "Graduated")
            e.stepClicked(at: mid(item))
            await settle()
            check("list walk: choosing the item is the step taken, in one trip", sends() == 2 && e.walk == nil)
        }

        do {
            let (e, fake, sends) = await walker(reply)
            let control = e.lesson?.armed?.ring ?? .zero
            e.stepClicked(at: mid(control))
            fake.ui.listFrames["Graduated"] = item
            await settle()
            fake.ui.listFrames = [:]   // closed again without a choice, the pointer elsewhere
            fake.screens.pointer = CGPoint(x: 900, y: 600)
            await settle()
            check("list walk: closing the list without choosing rings the drop-down again, no ring left on the list",
                  e.lesson?.armed?.label == "Renderer list" && e.walk?.depth == 0 && e.walk?.openedAt == nil && sends() == 1
                    && fake.caption.kicker == "YOUR MOVE · CLICK RENDERER LIST" && fake.caption.pinned == control
                    && fake.log.last(where: { $0.hasPrefix("target ") })?.contains(" Renderer list on ") == true)
        }

        do {
            let (e, fake, sends) = await walker(reply)
            e.stepClicked(at: mid(e.lesson?.armed?.ring ?? .zero))
            fake.ui.listFrames["Graduated"] = item
            fake.screens.pointer = mid(item)
            await settle()
            fake.ui.listFrames = [:]
            await settle()
            check("list walk: the list closing from the item is the step taken, click or no click", sends() == 2 && e.walk == nil)
        }

        do {
            // The list is open already (opened from its arrow): its item is ringed at once, with
            // no click on the control, which would close it.
            let fake = FakeShell(screens: 1)
            fake.ui.listFrames["Graduated"] = item
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.wait = { s in try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
            e.host = fake.host
            e.lessonWatch = fake.watch
            e.frontApp = { Shell.AppInfo(bundleID: "org.qgis.qgis3", name: "QGIS", pid: 99) }
            e.actions = fake.errands
            e.send = { _, _, onText in onText(reply); try? await Task.sleep(nanoseconds: 2_000_000); return reply }
            let shots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
            try? await e.runTurn([], shots: shots, goal: "size dots by value", anchor: CGPoint(x: 700, y: 450), gen: 0)
            await settle()
            check("list walk: a list already open has its item ringed at once", e.lesson?.armed?.label == "Graduated" && e.walk?.depth == 1)
        }

        do {
            // The wait for the item passes at once: the list never shows it.
            let (e, _, sends) = await walker(reply, realWait: false)
            e.stepClicked(at: mid(e.lesson?.armed?.ring ?? .zero))
            await settle()
            check("list walk: a list that never shows its item hands over to a look, as before", sends() == 2 && e.walk == nil)
        }

        do {
            // The move and the walk are up as soon as the step is named, while the sentence
            // is still being read: a quick click on the drop-down is a list opening, not a look.
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.wait = { _ in }
            e.host = fake.host
            e.lessonWatch = fake.watch
            e.frontApp = { Shell.AppInfo(bundleID: "org.qgis.qgis3", name: "QGIS", pid: 99) }
            var duringReply: (kicker: String?, walking: Bool, armed: String?)?
            e.send = { _, _, onText in
                onText(reply)
                try? await Task.sleep(nanoseconds: 50_000_000)   // the step is named on the main queue
                duringReply = (fake.caption.kicker, e.walk != nil, e.lesson?.armed?.label)
                return reply
            }
            let shots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
            try? await e.runTurn([], shots: shots, goal: "size dots by value", anchor: CGPoint(x: 700, y: 450), gen: 0)
            check("list walk: the move and the walk are up as the step is named, before its sentence is read",
                  duringReply?.kicker == "YOUR MOVE · CLICK RENDERER LIST" && duringReply?.walking == true && duringReply?.armed == "Renderer list")
            check("list walk: the walk started early isn't started again when the sentence lands", e.walk != nil && e.walkLoop == e.walk?.token)
        }

        do {
            let (e, _, _) = await walker("Open the Renderer list and choose Graduated. [TARGET:400,90,694,20:Renderer list]")
            check("list walk: the older TARGET form with the item in the words walks too", e.walk != nil && e.lesson?.armed?.label == "Renderer list")
        }

        do {
            let (e, _, _) = await walker("Open this drop-down to pick a renderer. [STEP:click:400,90,694,20:Renderer list]")
            check("list walk: a drop-down with no item named is a plain step", e.walk == nil && e.lesson?.armed?.label == "Renderer list")
        }

        do {
            let (e, _, _) = await walker("Double-click the layer and choose Graduated from the list. [STEP:double:400,90,694,20:UK cities]")
            check("list walk: only a click opens a list", e.walk == nil && e.lesson?.armed?.kind == .double)
        }

        do {
            // The 4 Nov take: they opened the list and its item was ringed while the sentence was
            // still being read. The reply's end must keep the item armed, not put the ring back
            // on the drop-down (it did, and choosing the item no longer took the step).
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.wait = { _ in try? await Task.sleep(nanoseconds: 500_000_000) }
            e.host = fake.host
            e.lessonWatch = fake.watch
            e.frontApp = { Shell.AppInfo(bundleID: "org.qgis.qgis3", name: "QGIS", pid: 99) }
            e.actions = fake.errands
            let method = "The Method is still Color, and it needs to be Size. [STEP:pick:490,246,547,22:Method list:Size]"
            let size = CGRect(x: 245, y: 760, width: 273, height: 11)
            var sends = 0
            e.send = { _, _, onText in
                sends += 1
                let r = sends == 1 ? method : "Size is set. [DONE]"
                onText(r)
                try? await Task.sleep(nanoseconds: 50_000_000)
                if sends == 1, let c = e.lesson?.armed?.ring { e.stepClicked(at: mid(c)); fake.ui.listFrames["Size"] = size }
                return r
            }
            let shots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
            try? await e.runTurn([], shots: shots, goal: "size dots by value", anchor: CGPoint(x: 700, y: 450), gen: 0)
            check("list walk: the reply ending while the list is open keeps its item armed",
                  e.lesson?.armed?.label == "Size" && e.walk?.depth == 1 && fake.caption.kicker == "YOUR MOVE · CLICK SIZE")
            e.stepClicked(at: mid(size))
            await settle()
            check("list walk: and choosing it is the step taken", sends == 2 && e.walk == nil)
        }
    }
}

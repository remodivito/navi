import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

/// Shortcuts and menu paths checked against the app's real menus (`MenuKeys`), on
/// QGIS 4.2's: Layer Styling has no key there, though Claude remembers F7.
public enum MenuKeysChecks {
    typealias C = MenuKeys.Chord
    static let qgis = MenuKeys.Index(app: "QGIS", items: [
        .init(path: ["View", "Panels", "Layer Styling"]),
        .init(path: ["Settings", "Style Manager…"]),
        .init(path: ["Layer", "Data Source Manager"], chord: C(.command, "L")),
        .init(path: ["Layer", "Add Layer", "Add Vector Layer…"], chord: C([.command, .shift], "V")),
        .init(path: ["Processing", "Toolbox"], chord: C([.command, .option], "T")),
        .init(path: ["Project", "Save"], chord: C(.command, "S")),
        .init(path: ["View", "Refresh"], chord: C([], "F5")),
        .init(path: ["Layer", "Open Attribute Table"], chord: C([], "F6")),
    ])

    @MainActor
    public static func run(_ check: (String, Bool) -> Void) async {
        func fixed(_ s: String) -> String { MenuKeys.fix(s, with: qgis).text }

        func quiet(_ s: String) -> String { MenuKeys.withoutReportBack(s) }
        check("report back: a trailing \"then tell me when\" goes",
              quiet("Open View › Panels and choose Layers, then tell me when it's showing.") == "Open View › Panels and choose Layers.")
        check("report back: a sentence of its own goes",
              quiet("Choose View › Panels › Layers. Let me know when the panel is open.") == "Choose View › Panels › Layers.")
        check("report back: \"and say continue\" goes",
              quiet("Choose View › Panels › Layers and say continue.") == "Choose View › Panels › Layers.")
        check("report back: other words are left alone",
              quiet("Choose View › Panels › Layers to see your layers.") == "Choose View › Panels › Layers to see your layers.")

        check("menu keys: a key the app doesn't have becomes the item's menu path",
              fixed("Press F7 to open the Layer Styling panel.") == "Choose View › Panels › Layer Styling to open the Layer Styling panel.")
        check("menu keys: \"the F7 key\" goes with it",
              fixed("Hit the F7 key to open Layer Styling.") == "Choose View › Panels › Layer Styling to open Layer Styling.")
        check("menu keys: mid-sentence it stays lower case",
              fixed("Then press F7 to open Layer Styling.") == "Then choose View › Panels › Layer Styling to open Layer Styling.")
        check("menu keys: a wrong key for an item with a key becomes the real key",
              fixed("Open the Data Source Manager (Cmd+D).") == "Open the Data Source Manager (⌘L).")
        check("menu keys: real keys are left as written",
              fixed("Press ⌘L to open the Data Source Manager, or Cmd+Shift+V to add a vector layer.")
                == "Press ⌘L to open the Data Source Manager, or Cmd+Shift+V to add a vector layer.")
        check("menu keys: a real key without ⌘ counts", fixed("Press F5 to refresh the map.") == "Press F5 to refresh the map.")
        check("menu keys: the path isn't said twice",
              fixed("Press F7 (or View › Panels › Layer Styling) to open Layer Styling.")
                == "Choose View › Panels › Layer Styling to open Layer Styling.")
        check("menu keys: a bracketed key with nothing to send them to just goes",
              fixed("Render the map again (F9).") == "Render the map again.")
        check("menu keys: a spoken key with nothing to send them to stays as written, never \"the menus\"",
              fixed("Press Ctrl+Alt+R to render.") == "Press Ctrl+Alt+R to render."
                && fixed("For undo, press Esc and then u. Ctrl+R redoes.") == "For undo, press Esc and then u. Ctrl+R redoes.")
        // Neovim in Ghostty (2026-11-20): Vim's keys aren't in the terminal's menus, and were
        // said as "use the menus and then u" and "the menus redoes".
        let term = MenuKeys.Index(app: "Ghostty", items: qgis.items + [.init(path: ["Edit", "Paste"], chord: C(.command, "V"))], hosts: true)
        let vim = "In insert mode, press Ctrl+o and then u. Ctrl+r redoes, and Ctrl+r also pastes a register (F7)."
        check("menu keys: in a terminal or a browser the reply's keys are never rewritten", MenuKeys.fix(vim, with: term).text == vim
                && MenuKeys.fix(vim, with: term).fixes.isEmpty)
        let termNote = MenuKeys.note(term, about: "how do I undo") ?? ""
        check("menu keys: there, the note says the menus are the app's own and what runs inside has its own keys",
              termNote.contains("Ghostty's own keyboard shortcuts") && termNote.contains("keys of its own")
                && !termNote.contains("the only keyboard shortcuts") && termNote.contains("Layer › Data Source Manager ⌘L"))
        check("menu keys: terminals are known by bundle id",
              Tutor.isTerminal(bundleID: "com.mitchellh.ghostty") && Tutor.isTerminal(bundleID: "com.apple.Terminal")
                && !Tutor.isTerminal(bundleID: "org.qgis.qgis3") && !Tutor.isTerminal(bundleID: nil))
        check("menu keys: macOS's own keys are real", fixed("Press ⌘Space to open Spotlight.") == "Press ⌘Space to open Spotlight.")
        check("menu keys: typing keys and plain words aren't shortcuts",
              fixed("Press Tab to move on. The F1 score was 0.8, so type F in the box.")
                == "Press Tab to move on. The F1 score was 0.8, so type F in the box.")
        check("menu keys: tags are never touched",
              fixed("[TARGET:200,100,30:F7] Click Layer Styling.") == "[TARGET:200,100,30:F7] Click Layer Styling.")
        let few = MenuKeys.Index(app: "Tiny", items: [.init(path: ["File", "Save"], chord: C(.command, "S"))])
        check("menu keys: an app whose menus say almost nothing isn't checked",
              MenuKeys.fix("Press F7 to open Layer Styling.", with: few).text == "Press F7 to open Layer Styling."
                && MenuKeys.note(few, about: "styling") == nil)
        check("menu keys: the chord reads as the Mac writes it",
              C([.command, .shift, .option, .control], "k").description == "⌃⌥⇧⌘K" && C(.command, "left").description == "⌘←")

        let note = MenuKeys.note(qgis, about: "how do I open layer styling") ?? ""
        check("menu keys: the note lists the real shortcuts", note.contains("Layer › Data Source Manager ⌘L") && note.contains("View › Refresh F5"))
        check("menu keys: the note names the items the question is about, keys or not",
              note.contains("View › Panels › Layer Styling (no shortcut)") && note.contains("Settings › Style Manager (no shortcut)"))

        // In the engine: the menus are read for the turn, sent to Claude, and the reply checked before it's said.
        do {
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.wait = { _ in }
            e.frontApp = { Shell.AppInfo(bundleID: "org.qgis.qgis3", name: "QGIS", pid: 99) }
            fake.ui.menuItems = qgis.items
            let reply = "[TARGET:200,100,30:View] Press F7 to open the Layer Styling panel."
            e.send = { _, _, onText in onText(reply); return reply }
            let sent = await e.readMenus(about: "open layer styling")
            let shots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
            let played = try? await e.playTurn([], shots: shots, anchor: CGPoint(x: 700, y: 450), gen: 0, explain: false,
                                               kind: .lessonStep)
            check("menu keys: the turn reads the front app's menus", sent?.contains("View › Panels › Layer Styling") == true)
            check("menu keys: the reply is checked before it's said",
                  fake.log.contains("say Choose View › Panels › Layer Styling to open the Layer Styling panel.")
                    && !fake.log.contains { $0.contains("F7") && $0.hasPrefix("say ") })
            check("menu keys: what's kept of the reply is the checked one", played?.reply.contains("F7") == false)
            fake.ui.menuItems = nil
            _ = await e.readMenus(about: "")
            check("menu keys: with no menus, nothing is checked or sent", e.menus == nil && e.checkedKeys("Press F7.") == "Press F7.")
        }

        // A menu path in the words, with nothing drawn.
        let walkable = MenuKeys.Index(app: "QGIS", items: qgis.items + [
            .init(path: ["View", "Toggle Panel Visibility"], chord: C(.command, "Tab")),
            .init(path: ["View", "Panels"]), .init(path: ["View", "Panels", "Layers"]),
        ])
        check("menu walk: a path is found in the words",
              MenuKeys.path(namedIn: "Open the View menu and choose Toggle Panel Visibility, then tell me.", in: walkable)?.path == ["View", "Toggle Panel Visibility"]
                && MenuKeys.path(namedIn: "Choose View › Panels › Layers.", in: walkable)?.path == ["View", "Panels", "Layers"])
        check("menu walk: an item's name in passing isn't a path",
              MenuKeys.path(namedIn: "Save your work first.", in: walkable) == nil
                && MenuKeys.path(namedIn: "Your Layers panel lists them.", in: walkable) == nil)

        func walker(_ reply: String, hidden: Bool = false) async -> (Tutor.Engine, FakeShell, () -> Int) {
            let fake = FakeShell(screens: 1)
            let e = Tutor.Engine(overlay: fake.overlay, light: fake.light, caption: fake.caption, ui: fake.ui,
                                 screens: fake.screens)
            e.wait = { _ in }
            e.frontApp = { Shell.AppInfo(bundleID: "org.qgis.qgis3", name: "QGIS", pid: 99) }
            fake.ui.menuItems = walkable.items
            fake.ui.menuBarHidden = hidden
            fake.ui.menuFrames = [["View"]: CGRect(x: 224, y: 903, width: 58, height: 29)]
            var sends = 0
            // The look after the step sees the panels back.
            e.send = { _, _, onText in sends += 1; let r = sends == 1 ? reply : "The Layers panel is back."; onText(r); return r }
            _ = await e.readMenus(about: "")
            let shots: [any Shell.Screenshot] = [FakeShell.Shot(screenID: 1, index: 1, hasCursor: true, origin: .zero)]
            try? await e.runTurn([], shots: shots, goal: "show the layers", anchor: CGPoint(x: 700, y: 450), gen: 0)
            return (e, fake, { sends })
        }
        func settle() async { try? await Task.sleep(nanoseconds: 400_000_000) }

        do {
            let (e, fake, sends) = await walker("Your Layers panel is hidden. Open the View menu and choose Toggle Panel Visibility.")
            check("menu walk: the menu bar's item is ringed and armed, hugging it",
                  e.lesson?.armed?.label == "View" && e.lesson?.armed?.area != nil && fake.log.contains { $0.hasPrefix("target 253,917") && $0.hasSuffix("hugging 58x29") }
                    && fake.caption.kicker == "YOUR MOVE · CLICK VIEW" && fake.caption.followingMenus)
            e.stepClicked(at: CGPoint(x: 253, y: 917))
            check("menu walk: opening the menu isn't the step", sends() == 1 && e.lesson?.armed?.label == "View")
            let item = CGRect(x: 224, y: 500, width: 220, height: 22)
            fake.ui.menuFrames[["View", "Toggle Panel Visibility"]] = item
            await settle()
            check("menu walk: when the menu opens, the ring moves onto the item",
                  e.lesson?.armed?.label == "Toggle Panel Visibility" && fake.caption.kicker == "YOUR MOVE · CLICK TOGGLE PANEL VISIBILITY")
            e.stepClicked(at: CGPoint(x: 330, y: 489))
            check("menu walk: the item below doesn't count", sends() == 1 && e.lesson?.armed?.label == "Toggle Panel Visibility")
            e.stepClicked(at: CGPoint(x: 330, y: 511))
            await settle()
            check("menu walk: choosing the last item is the step taken", sends() == 2 && e.walk == nil && !fake.caption.followingMenus)
        }

        do {
            let (e, fake, sends) = await walker("Open View › Panels › Layers to bring the list back.", hidden: true)
            check("menu walk: with the menu bar hidden, it says to move to the top",
                  fake.caption.kicker == "YOUR MOVE · MOVE TO THE TOP, THEN CLICK VIEW")
            fake.ui.menuFrames[["View", "Panels"]] = CGRect(x: 224, y: 300, width: 220, height: 22)
            await settle()
            check("menu walk: a submenu on the way is pointed at", e.lesson?.armed?.label == "Panels" && fake.caption.kicker == "YOUR MOVE · POINT AT PANELS"
                  && fake.log.contains("target verb Point at: Panels"))
            let layers = CGRect(x: 444, y: 280, width: 180, height: 22)
            fake.ui.menuFrames[["View", "Panels", "Layers"]] = layers
            fake.screens.pointer = CGPoint(x: 500, y: 291)
            await settle()
            check("menu walk: then the submenu's item, named on its ring", e.lesson?.armed?.label == "Layers"
                  && fake.log.contains { $0.hasPrefix("target ") && $0.contains(" Layers on ") })
            fake.ui.menuFrames = [["View"]: CGRect(x: 224, y: 903, width: 58, height: 29)]
            await settle()
            check("menu walk: the menu closing from the last item is the step taken, click or no click", sends() == 2 && e.walk == nil)
        }

        do {
            let (e, fake, _) = await walker("Open the View menu and choose Toggle Panel Visibility.")
            fake.ui.menuFrames[["View", "Toggle Panel Visibility"]] = CGRect(x: 224, y: 500, width: 220, height: 22)
            await settle()
            fake.ui.menuFrames = [["View"]: CGRect(x: 224, y: 903, width: 58, height: 29)]
            await settle()
            check("menu walk: closing the menu without choosing rings the menu bar again", e.lesson?.armed?.label == "View" && e.walk != nil)
            e.disarmAll()
        }

        do {
            let (e, _, _) = await walker("[TARGET:200,100,30:View] Open the View menu and choose Toggle Panel Visibility.")
            check("menu walk: a reply that draws its own ring isn't walked", e.walk == nil && e.lesson?.armed?.label == "View")
            e.disarmAll()
        }
    }
}

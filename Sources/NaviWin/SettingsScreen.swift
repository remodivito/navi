import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Navi's settings, the Windows twin of the Mac's SettingsWindow: one scrolling page
/// of short cards under kicker headings, in Navi's ink, with the Claude connection
/// first and lit by the lamp. The tray menu keeps only what's used every day.
/// Text first: no voice switches.
final class SettingsScreen {
    private weak var app: NaviApp?
    private var window: InkWindow?
    private var actions: [Int: () -> Void] = [:]
    private var nextID = 1
    /// The Advanced card, unfolded (for as long as Navi runs).
    private var showAdvanced = false
    private static let width = 520.0, pad = 22.0
    private static let lamp = Colour(rgb: [1, 0.84, 0.59])
    private static let green = Colour(rgb: [0.5, 0.88, 0.79]), greenFill = Colour(rgb: [51 / 255, 184 / 255, 158 / 255])

    init(app: NaviApp) { self.app = app }

    var isOpen: Bool { window?.isOpen == true }

    func show() {
        if let window, window.isOpen { rebuild(); window.show(); return }
        let content = layOut().height
        let work = Displays.display(at: WinScreens().pointerLocation(), in: Displays.current())?.workPoints.height ?? 800
        let w = InkWindow(title: "Navi Settings", size: CGSize(width: Self.width, height: min(content, Double(work) - 60)), resizable: false)
        // A control finishes its click before the page is rebuilt under it.
        w.onButton = { [weak self] id in
            self?.actions[id]?()
            DispatchQueue.main.async { self?.rebuild() }
        }
        window = w
        rebuild()
        w.show()
        app?.probeClaude { [weak self] in self?.rebuild() }
    }

    /// Rebuilds the cards if the window is open (a connection changed, say).
    func refresh() { if isOpen { DispatchQueue.main.async { [weak self] in self?.rebuild() } } }

    private func rebuild() {
        guard let window else { return }
        let page = layOut()
        window.change { p in
            let scroll = p.regions.first?.scroll ?? 0
            let height = Double(p.size.height)
            p.regions = [InkPage.Region(rect: CGRect(x: 0, y: 0, width: Self.width, height: height),
                                        scroll: min(scroll, max(0, page.height - height)), contentHeight: page.height, elements: page.elements)]
        }
    }

    // MARK: The page

    private enum Control {
        case button(String, () -> Void)
        case buttons([(String, () -> Void)])
        case choice([String], Int?, (Int) -> Void)
        case toggle(Bool, (Bool) -> Void)
        case chip(String)
        case label(String)
    }
    private struct Row { var title: String; var detail: String?; var control: Control }

    private func layOut() -> (elements: [InkPage.Element], height: Double) {
        actions = [:]
        nextID = 1
        guard let app else { return ([], 400) }
        let s = Settings.shared
        var c = Column(left: Self.pad, width: Self.width - 2 * Self.pad, top: 22)
        // The header: the owl, Navi's name, and what this is.
        c.elements.append(.owl(x: Self.pad, y: 22, pixel: 2, rows: 11))
        c.elements.append(.text("Navi", x: Self.pad + 36, y: 22, size: 18, weight: 600, colour: Ink.warmWhite, alpha: 1, wrap: 0))
        c.elements.append(.text("Everything in one place, nothing more than a scroll away", x: Self.pad + 36, y: 46, size: 12.5, weight: 400,
                                colour: Ink.warmWhite, alpha: 0.55, wrap: 0))
        c.y = 22 + 44

        // Claude: how Navi reaches it. Lit by the lamp: nothing works without it.
        let line = app.connectionLine()
        let cli = s.backend == .cli
        let model = ClaudeModels.menu(backend: s.backend, choice: s.model, listed: s.claudeModels, answered: s.claudeAnswered)
        card(&c, lit: true, [
            // One row for Claude: how it stands, and the one button that fits (Sign in, Sign in
            // again, Sign out), or the sign-in's own buttons while it runs or after it failed.
            Row(title: cli ? "Claude" : "Anthropic API key", detail: app.connect?.note ?? line.text,
                control: Self.claudeControl(app: app, cli: cli, ok: line.ok)),
            Row(title: "Connect with", detail: nil, control: .choice(["Claude Code", "API key"], cli ? 0 : 1) { i in
                app.setBackend(i == 0 ? .cli : .api)
            }),
            // Families, never versions: the number beside one is what Anthropic's list (an API key)
            // or Claude's last reply (a plan) says it is, so a new model needs no new Navi.
            Row(title: "Model", detail: model.detail, control: .choice(model.titles, model.selected) { i in
                app.setModel(model.values[i])
            }),
            Row(title: "Thinking", detail: "More is slower, and a little better",
                control: .choice(["Low", "Medium", "High"], ["low", "medium", "high"].firstIndex(of: s.effort) ?? 1) { i in
                    app.setEffort(["low", "medium", "high"][i])
                }),
            Row(title: "Connection details", detail: nil, control: .button("Open…") { app.setup.show() }),
        ])

        // Asking: the typing key only (Windows has no separate shortcut).
        let modes = TapTrigger.choices
        let key = app.hotkey.mode
        card(&c, [
            Row(title: "Type to Navi with", detail: key == .off ? "Off: ask from the tray menu" : "Tap it from any app to type a question",
                control: .choice(modes.map { TapTrigger.title($0) }, modes.firstIndex(of: key)) { i in app.setTypeTrigger(modes[i]) }),
        ])

        card(&c, [
            Row(title: "Send app and document context", detail: "The app's name, its window and a short excerpt",
                control: .toggle(s.context) { s.context = $0 }),
            Row(title: "Let Claude look at your PC",
                detail: "Read-only: installed apps, files you mention, your past conversations. Keys and passwords are off limits.",
                control: .toggle(s.readFiles) { s.readFiles = $0; app.newConversation() }),
            Row(title: "Look up pictures for sketches",
                detail: "Photos from Wikipedia and Wikimedia Commons, molecules from PubChem, searched with a few words, never your screen",
                control: .toggle(s.lookUpOnline) { s.lookUpOnline = $0 }),
            Row(title: "History", detail: "Your conversations from the last 7 days", control: .button("Open…") { app.historyScreen.show() }),
        ])

        card(&c, [
            Row(title: "Skills", detail: "What Navi knows about your apps, and learns as it teaches",
                control: .button("Open folder…") {
                    Skills.migrate()
                    try? FileManager.default.createDirectory(at: Skills.folder, withIntermediateDirectories: true)
                    Self.openFolder(Skills.folder.path)
                }),
            Row(title: "Saved notes", detail: "What you ask Navi to keep goes in Documents\\Navi",
                control: .button("Open folder…") { WinErrands.documentsFolder().map { Self.openFolder($0 + "\\Navi") } }),
        ])

        card(&c, [
            // The switch shows what Windows says, not what was asked for.
            Row(title: "Open at login", detail: LoginItem.blocked, control: .toggle(LoginItem.isOn) { LoginItem.set($0) }),
            Row(title: "Report a problem", detail: "Opens a new issue on GitHub with your version filled in. Nothing is sent until you submit it.",
                control: .button("Report…") { ReportProblem.open() }),
            // No updater of Navi's own: the Store installs and updates it.
            Row(title: "Navi \(AppVersion.number) \(AppVersion.stage) (\(AppVersion.build))", detail: AppVersion.kind == .installed ? "Updates come from the Microsoft Store" : nil,
                control: .label(AppVersion.kindName)),
        ])

        // Fine-tuning that the defaults already get right: last, and folded until asked for.
        card(&c, [
            Row(title: "Fine-tuning", detail: "Strokes, snapping, the pointer and screen recordings",
                control: .button(showAdvanced ? "Hide" : "Show…") { [weak self] in self?.showAdvanced.toggle() }),
        ] + (showAdvanced ? [
            Row(title: "Hand-drawn strokes", detail: nil, control: .toggle(s.sketch) { s.sketch = $0 }),
            Row(title: "Snap to buttons and fields", detail: "Experimental", control: .toggle(s.snap) { s.snap = $0 }),
            Row(title: "Keep Navi beside the pointer", detail: nil, control: .toggle(s.naviAlways) { app.setNaviAlways($0) }),
            Row(title: "Show Navi in screen recordings", detail: nil, control: .toggle(s.showInRecordings) { app.setShowInRecordings($0) }),
        ] : []))
        return (c.elements, c.y + 22 - 10)
    }

    /// A card: a kicker heading, then its rows, on a faint box (amber-edged and glowing when lit).
    /// The Claude row's control: the sign-in's own buttons while it runs or after it failed,
    /// else the one that fits (Sign in, Sign in again, Sign out), or Connected.
    private static func claudeControl(app: NaviApp, cli: Bool, ok: Bool) -> Control {
        guard cli else { return ok ? .chip("Connected") : .button("Fix…") { app.setup.show() } }
        if let c = app.connect {
            guard c.failed else { return .label(c.title) }
            return .buttons(app.signInButtons().map { ($0.title, $0.run) })
        }
        let row = app.claudeRow
        switch row.action {
        case .signIn: return .button(row.button ?? "Sign in") { app.connectClaude() }
        case .signOut: return .button(row.button ?? "Sign out") { app.signOut() }
        case .none: return .chip("Connected")
        }
    }

    /// A card's padding over its first row and under its last, each before the row's own 8 pt:
    /// the same, now that a card has no heading (the Mac's, 2026-12-09). Its first row says what it is.
    static let cardTop = 4.0, cardBottom = 4.0

    private func card(_ c: inout Column, lit: Bool = false, _ rows: [Row]) {
        let top = c.y
        let cardWidth = Self.width - 2 * Self.pad
        var inner = Column(left: Self.pad + 14, width: cardWidth - 28, top: top + Self.cardTop)
        for (i, r) in rows.enumerated() {
            if i > 0 { inner.elements.append(.fill(CGRect(x: inner.left, y: inner.y, width: inner.width, height: 1), radius: 0, colour: Ink.white, alpha: 0.05)) }
            row(&inner, r)
        }
        let height = inner.y - top + Self.cardBottom
        let rect = CGRect(x: Self.pad, y: top, width: cardWidth, height: height)
        if lit {
            c.elements.append(.box(rect.insetBy(dx: -6, dy: -6), radius: 20, fill: nil, fillAlpha: 0, stroke: Self.lamp, strokeAlpha: 0.05, width: 10))
            c.elements.append(.box(rect.insetBy(dx: -2, dy: -2), radius: 16, fill: nil, fillAlpha: 0, stroke: Self.lamp, strokeAlpha: 0.08, width: 4))
        }
        c.elements.append(.box(rect, radius: 14, fill: Ink.white, fillAlpha: 0.035, stroke: lit ? Self.lamp : Ink.white,
                               strokeAlpha: lit ? 0.35 : 0.07, width: 1))
        c.elements += inner.elements
        c.y = top + height + 10
    }

    /// One setting: its name and a line of detail on the left, its control on the right.
    private func row(_ c: inout Column, _ r: Row) {
        let top = c.y + 8
        // The control, right-aligned and centred on the row once its height is known.
        var parts: [(String, () -> Void, Bool)] = []   // title, action, is a menu
        var width = 0.0, controlHeight = 26.0
        switch r.control {
        case let .button(t, a): parts = [(t, a, false)]
        case let .buttons(list): parts = list.map { ($0.0, $0.1, false) }
        case let .choice(options, selected, chose):
            parts = [((selected.map { options[$0] } ?? "Choose") + "  ▾", { [weak self] in self?.window?.choose(options, selected: selected, chose) }, true)]
        case .toggle: width = 38; controlHeight = 22
        case let .chip(t): width = Double(Ink.measure(t, size: 11.5, weight: 600).width) + 18; controlHeight = 20
        case let .label(t): width = Double(Ink.measure(t, size: 12.5).width)
        }
        let buttonWidths = parts.map { Double(Ink.measure($0.0, size: 12.5).width) + 24 }
        if !parts.isEmpty { width = buttonWidths.reduce(0, +) + Double(parts.count - 1) * 6 }
        let textWidth = c.width - width - 12
        var text = Column(left: c.left, width: textWidth, top: top)
        text.text(r.title, size: 13, weight: 500, after: r.detail == nil ? 0 : 1)
        if let d = r.detail { text.text(d, size: 11.5, alpha: 0.55) }
        let height = max(text.y - top, controlHeight)
        let midY = top + height / 2
        var x = c.left + c.width - width
        switch r.control {
        case let .toggle(on, changed):
            let id = add { changed(!on) }
            c.elements.append(.toggle(id: id, CGRect(x: x, y: midY - 11, width: 38, height: 22), on: on))
        case let .chip(t):
            c.elements.append(.box(CGRect(x: x, y: midY - 10, width: width, height: 20), radius: 10, fill: Self.greenFill, fillAlpha: 0.15, stroke: nil, strokeAlpha: 0, width: 0))
            c.elements.append(.text(t, x: x + 9, y: midY - 8, size: 11.5, weight: 600, colour: Self.green, alpha: 1, wrap: 0))
        case let .label(t):
            c.elements.append(.text(t, x: x, y: midY - 9, size: 12.5, weight: 400, colour: Ink.warmWhite, alpha: 0.55, wrap: 0))
        default:
            for (i, p) in parts.enumerated() {
                let id = add(p.1)
                c.elements.append(.button(id: id, CGRect(x: x, y: midY - 13, width: buttonWidths[i], height: 26), title: p.0, primary: false, enabled: true))
                x += buttonWidths[i] + 6
            }
        }
        c.elements += text.elements
        c.y = top + height + 8
    }

    private func add(_ action: @escaping () -> Void) -> Int {
        let id = nextID
        nextID += 1
        actions[id] = action
        return id
    }

    /// Opens a folder of Navi's own in Explorer, making it first if need be.
    static func openFolder(_ path: String) {
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        _ = ShellExecuteW(nil, Array("open".utf16) + [0], Array(path.utf16) + [0], nil, nil, SW_SHOWNORMAL)
    }

    // MARK: Checks

    /// The cards' kickers and row titles, for checks.
    func unfoldAdvanced(_ on: Bool) { showAdvanced = on; refresh() }

    /// Scrolls to the end of the page (pictures of the Advanced card).
    func scrollToEnd() {
        window?.change { p in
            guard var r = p.regions.first else { return }
            r.scroll = max(0, r.contentHeight - Double(r.rect.height))
            p.regions[0] = r
        }
    }

    var outline: [String] {
        layOut().elements.compactMap { if case let .text(t, _, _, size, _, _, _, _) = $0, size == 10.5 || size == 13 { return t } else { return nil } }
    }
}

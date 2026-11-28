import AppKit

/// The app's floating surfaces share one material: Navi's own ink pane (no
/// system glass), so they look the same on every platform. Returns the view to
/// put in the window and the view to put things in.
enum Glass {
    static func make(size: NSSize, radius: CGFloat) -> (outer: NSView, content: NSView) {
        let outer = NSView(frame: NSRect(origin: .zero, size: size))
        outer.wantsLayer = true
        outer.appearance = NSAppearance(named: .darkAqua)   // controls and system colours read on dark
        let content = NSView(frame: outer.bounds)
        content.autoresizingMask = [.width, .height]
        content.wantsLayer = true
        let sheen = Look.Pane.style(content.layer!, radius: radius)
        sheen.frame = CGRect(x: 0, y: size.height - Look.Pane.sheenDepth, width: size.width, height: Look.Pane.sheenDepth)
        outer.addSubview(content)
        return (outer, content)
    }

    /// The one button style on a pane: tinted with Navi's ink when it's the action.
    static func style(_ b: NSButton) {
        b.bezelStyle = .rounded
    }
}

/// Borderless panels refuse key status by default; these need typing.
class KeyablePanel: NSPanel {
    override var canBecomeKey: Bool { true }

    /// A capsule of glass floating above everything.
    func styleAsHUD(size: NSSize) -> NSView {
        level = .screenSaver + 1
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let (outer, content) = Glass.make(size: size, radius: size.height / 2)
        contentView = outer
        return content
    }
}

/// The type-a-question box. Opens the moment the hotkey (or Fn) is tapped and
/// takes the keys straight away. Navi's light sits at the start of the line,
/// and the topic in hand, if any, at the end, with × to start fresh.
final class PromptPanel: KeyablePanel, NSTextFieldDelegate, NSWindowDelegate {
    let field = NSTextField()
    var onSubmit: ((String) -> Void)?
    var onCancel: (() -> Void)?
    /// × on the topic chip: forget the topic and start fresh.
    var onClearTopic: (() -> Void)?
    /// The Mark button: draw on the screen to show what you mean (Done, while drawing).
    var onMark: (() -> Void)?
    /// The bar lost the keys: they clicked away or switched apps.
    var onLostKeys: (() -> Void)?
    /// The paperclip: choose files for this conversation.
    var onAttach: (() -> Void)?
    /// Files dropped on the bar, for this conversation.
    var onDropFiles: (([URL]) -> Void)?
    private let clip = NSButton()
    /// Over the bar while files are dragged across it: says what dropping does.
    private let dropHint = NSView()
    /// How many marks are waiting to go with the question.
    private(set) var markCount = 0
    let markButton = NSButton()
    /// × at the end of the bar: Esc for the mouse, so the bar can be closed from another app.
    let closeButton = NSButton()
    private var drawing = false
    private var markTitle = " Mark"
    /// Nothing typed and nothing marked: there's nothing here to come back to.
    var isEmpty: Bool { field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty && markCount == 0 }

    private static let size = NSSize(width: 640, height: 60)
    /// Navi's face at the start of the line.
    private let owl = OwlView(pixel: 2)
    private let chip = NSButton()
    private let hint = NSTextField(labelWithString: "↩")
    private var content: NSView!

    init() {
        super.init(contentRect: NSRect(origin: .zero, size: Self.size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver + 1
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // Stays up when they switch apps to look something up (decision 11): AppKit hiding it
        // behind the controller's back left Esc grabbed and a lesson's typing flag stuck.
        hidesOnDeactivate = false
        let (outer, inner) = Glass.make(size: Self.size, radius: 20)
        contentView = outer
        content = inner

        owl.frame = NSRect(x: 12, y: (Self.size.height - 30) / 2, width: 32, height: 30)
        inner.addSubview(owl)

        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Look.ui(18)
        field.textColor = Look.warmWhite
        field.delegate = self
        field.cell?.isScrollable = true
        field.cell?.wraps = false

        chip.isBordered = false
        chip.wantsLayer = true
        chip.layer?.cornerRadius = 13
        chip.layer?.borderWidth = 1
        chip.layer?.borderColor = NSColor.white.withAlphaComponent(0.16).cgColor
        chip.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.05).cgColor
        chip.target = self
        chip.action = #selector(clearTopic)
        chip.toolTip = "What this conversation is about, and its files. × starts a new conversation."

        hint.font = Look.ui(13, .medium)
        hint.textColor = Look.warmWhite.withAlphaComponent(0.3)
        hint.alignment = .right
        markButton.isBordered = false
        markButton.wantsLayer = true
        markButton.layer?.cornerRadius = 13
        markButton.image = NSImage(systemSymbolName: "scribble", accessibilityDescription: "Mark something on screen")
        markButton.contentTintColor = Look.warmWhite.withAlphaComponent(0.6)
        markButton.imagePosition = .imageLeading
        markButton.imageHugsTitle = true   // the squiggle sits beside its word, the pair centred
        markButton.target = self
        markButton.action = #selector(mark)
        markButton.toolTip = "Circle, underline or point at something on screen (double-tap right ⌥)"
        clip.isBordered = false
        clip.image = NSImage(systemSymbolName: "paperclip", accessibilityDescription: "Add files to this conversation")
        clip.contentTintColor = Look.warmWhite.withAlphaComponent(0.6)
        clip.target = self
        clip.action = #selector(attach)
        clip.toolTip = "Add files to this conversation: lecture slides, a practical, notes, a folder. You can also drop them here."
        closeButton.isBordered = false
        closeButton.image = NSImage(systemSymbolName: "xmark", accessibilityDescription: "Close")
        closeButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        closeButton.contentTintColor = Look.warmWhite.withAlphaComponent(0.45)
        closeButton.target = self
        closeButton.action = #selector(closeBar)
        closeButton.toolTip = "Close (esc)"
        [field, chip, hint, markButton, clip, closeButton].forEach { inner.addSubview($0) }
        dropHint.wantsLayer = true
        dropHint.layer?.cornerRadius = 16
        // Lamp amber, as the caption's kicker: it's Navi saying what will happen.
        let amber = NSColor(calibratedRed: 1, green: 0.84, blue: 0.59, alpha: 1)
        dropHint.layer?.backgroundColor = NSColor(calibratedWhite: 0.08, alpha: 0.985).cgColor
        dropHint.layer?.borderWidth = 1.5
        dropHint.layer?.borderColor = amber.withAlphaComponent(0.75).cgColor
        let dropLabel = NSTextField(labelWithString: "Drop to add to this conversation")
        dropLabel.font = Look.ui(16, .medium)
        dropLabel.textColor = amber
        dropLabel.alignment = .center
        dropLabel.frame = NSRect(x: 0, y: (Self.size.height - 8 - 22) / 2, width: Self.size.width - 8, height: 22)
        dropHint.frame = NSRect(x: 4, y: 4, width: Self.size.width - 8, height: Self.size.height - 8)
        dropHint.addSubview(dropLabel)
        dropHint.isHidden = true
        inner.addSubview(dropHint)
        // The window hands drags to its delegate: files dropped anywhere on the bar.
        registerForDraggedTypes([.fileURL])
        delegate = self
        setMarks([])
    }

    @objc private func attach() { onAttach?() }

    private func fileURLs(_ info: NSDraggingInfo) -> [URL] {
        info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
    }
    func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !fileURLs(sender).isEmpty else { return [] }
        setDropHint(true)
        return .link
    }
    func draggingExited(_ sender: NSDraggingInfo?) { setDropHint(false) }
    func setDropHint(_ on: Bool) { dropHint.isHidden = !on }
    func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        dropHint.isHidden = true
        let urls = fileURLs(sender)
        guard !urls.isEmpty else { return false }
        onDropFiles?(urls)
        return true
    }

    /// ⌘V with files copied in Finder adds them to the conversation, rather than typing their names.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command, event.charactersIgnoringModifiers == "v",
           let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !urls.isEmpty {
            onDropFiles?(urls)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// The conversation chip, after files were added while the bar is open.
    func showTopic(_ topic: String?) { layOut(topic: topic) }

    @objc private func mark() { onMark?() }

    /// ×: what Esc does, by mouse.
    @objc private func closeBar() {
        orderOut(nil)
        onCancel?()
    }

    func windowDidResignKey(_ notification: Notification) { onLostKeys?() }

    /// While they draw, the Mark button is the way to stop drawing and keep the marks.
    func setDrawing(_ on: Bool) {
        drawing = on
        showMarkButton()
        layOut(topic: currentTopic)
    }

    private func showMarkButton() {
        let marked = markCount > 0, lit = marked || drawing
        markButton.image = NSImage(systemSymbolName: drawing ? "checkmark" : "scribble",
                                   accessibilityDescription: drawing ? "Done drawing" : "Mark something on screen")
        markButton.attributedTitle = NSAttributedString(string: drawing ? " Done" : markTitle, attributes: [
            .font: Look.ui(12.5, .medium), .foregroundColor: lit ? NSColor(calibratedRed: 0.97, green: 0.78, blue: 0.89, alpha: 1) : Look.warmWhite.withAlphaComponent(0.6)])
        markButton.contentTintColor = lit ? MarkMode.ink : Look.warmWhite.withAlphaComponent(0.6)
        markButton.layer?.backgroundColor = lit ? MarkMode.ink.withAlphaComponent(0.16).cgColor : NSColor.clear.cgColor
        markButton.toolTip = drawing ? "Stop drawing; your marks stay for the question"
            : "Circle, underline or point at something on screen (double-tap right ⌥)"
    }

    /// How wide a placeholder line is in the bar's font, so a long one isn't cut off.
    private static func placeholderWidth(_ s: String) -> CGFloat {
        ceil((s as NSString).size(withAttributes: [.font: Look.ui(18)]).width)
    }

    /// Shows the marks waiting to go ("2 marks") and the placeholder for them.
    func setMarks(_ marks: [Mark]) {
        markCount = marks.count
        markTitle = marks.isEmpty ? " Mark" : marks.count == 1 ? " 1 \(marks[0].verb)" : " \(marks.count) marks"
        showMarkButton()
        layOut(topic: currentTopic)
        if !marks.isEmpty, field.stringValue.isEmpty {
            let room = field.frame.width - 8
            field.placeholderAttributedString = NSAttributedString(string: Greeting.pick(marked: true) { Self.placeholderWidth($0) <= room }, attributes: [
                .font: Look.ui(18), .foregroundColor: Look.warmWhite.withAlphaComponent(0.36)])
        }
        layOut(topic: chip.isHidden ? nil : currentTopic)
    }
    private var currentTopic: String?

    @objc private func clearTopic() {
        onClearTopic?()
        layOut(topic: nil)
    }

    /// `topic`: what Navi is still talking about (the pill), shown with × to drop it.
    func show(on screen: NSScreen, markedSomething: Bool, topic: String? = nil, app: String? = nil) {
        field.stringValue = ""
        owl.tucked = false
        layOut(topic: topic)
        let room = field.frame.width - 8
        let hintText = Greeting.pick(app: app, topic: topic, marked: markedSomething) { Self.placeholderWidth($0) <= room }
        field.placeholderAttributedString = NSAttributedString(string: hintText, attributes: [
            .font: Look.ui(18), .foregroundColor: Look.warmWhite.withAlphaComponent(0.36)])
        let target = NSPoint(x: screen.frame.midX - frame.width / 2, y: screen.frame.minY + 140)
        let calm = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        setFrameOrigin(NSPoint(x: target.x, y: target.y - (calm ? 0 : 8)))
        // Never see-through. The bar used to start at nothing and fade in, and on 2026-11-24 it
        // took a whole question while invisible: the fade hadn't run and nothing else made it
        // visible. It is simply there, and only its small rise is animated, so an animation
        // that doesn't run costs 8 points of position, not the bar.
        alphaValue = 1
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        makeFirstResponder(field)
        (field.currentEditor() as? NSTextView)?.insertionPointColor = Look.warmWhite
        NSAnimationContext.runAnimationGroup { c in
            c.duration = Look.Motion.quick
            c.timingFunction = Look.Motion.settle
            animator().setFrameOrigin(target)
        }
        trace("Bar open at \(Int(target.x)),\(Int(target.y)) on a \(Int(screen.frame.width))×\(Int(screen.frame.height)) screen: "
              + "key \(isKeyWindow), Navi active \(NSApp.isActive).")
        // A look shortly after, in case it still isn't where and how it should be: put right, and
        // logged with how late this look ran (a long delay means Navi's timers were being held back).
        let opened = Date()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self, self.isVisible else { return }
            let late = Date().timeIntervalSince(opened) - 0.4
            let seen = self.occlusionState.contains(.visible), there = abs(self.frame.origin.y - target.y) < 1
            guard self.alphaValue < 0.99 || !seen || !there || late > 1 else { return }
            trace(String(format: "Bar check: opacity %.2f, on screen %@, in place %@, %.1f s late: put right.",
                         self.alphaValue, seen ? "yes" : "no", there ? "yes" : "no", late))
            self.alphaValue = 1
            self.setFrameOrigin(target)
            self.orderFrontRegardless()
        }
    }

    private func layOut(topic: String?) {
        currentTopic = topic
        let w = Self.size.width, h = Self.size.height
        var right = w - 16
        closeButton.frame = NSRect(x: right - 22, y: (h - 22) / 2, width: 22, height: 22)
        right -= 22 + 6
        hint.frame = NSRect(x: right - 20, y: (h - 18) / 2, width: 20, height: 18)
        right -= 30
        let mw = max(70, ceil(markButton.attributedTitle.size().width) + 34)
        markButton.frame = NSRect(x: right - mw, y: (h - 26) / 2, width: mw, height: 26)
        right -= mw + 6
        clip.frame = NSRect(x: right - 26, y: (h - 26) / 2, width: 26, height: 26)
        right -= 26 + 8
        if let topic {
            chip.attributedTitle = NSAttributedString(string: topic + "  ×", attributes: [
                .font: Look.ui(12.5, .medium), .foregroundColor: Look.warmWhite.withAlphaComponent(0.72)])
            let cw = min(220, ceil(chip.attributedTitle.size().width) + 24)
            chip.frame = NSRect(x: right - cw, y: (h - 26) / 2, width: cw, height: 26)
            chip.isHidden = false
            right -= cw + 12
        } else {
            chip.isHidden = true
        }
        field.frame = NSRect(x: 52, y: (h - 24) / 2, width: right - 52, height: 24)
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        // The caret in Navi's warm white, not the system blue.
        (field.currentEditor() as? NSTextView)?.insertionPointColor = Look.warmWhite
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.insertNewline(_:)) {
            let text = field.stringValue.trimmingCharacters(in: .whitespaces)
            orderOut(nil)
            // With marks waiting, an empty ↩ means "explain what I marked".
            if !text.isEmpty || markCount > 0 { onSubmit?(text) } else { onCancel?() }
            return true
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            orderOut(nil)
            onCancel?()
            return true
        }
        return false
    }
}

/// "Press your new shortcut" box. Needs at least one of ⌘ ⌥ ⌃.
final class ShortcutRecorder: KeyablePanel {
    private var monitor: Any?
    var onDone: ((_ code: Int, _ mods: Int, _ label: String) -> Void)?
    var onCancel: (() -> Void)?

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 380, height: 56),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let bg = styleAsHUD(size: frame.size)
        let label = NSTextField(labelWithString: "Press your new shortcut")
        label.font = Look.ui(15, .medium)
        label.textColor = .labelColor
        label.frame = NSRect(x: 26, y: 18, width: 260, height: 20)
        let hint = NSTextField(labelWithString: "esc to cancel")
        hint.font = Look.ui(11, .medium)
        hint.textColor = .tertiaryLabelColor
        hint.alignment = .right
        hint.frame = NSRect(x: 270, y: 20, width: 86, height: 16)
        [label, hint].forEach { bg.addSubview($0) }
    }

    func begin() {
        center()
        hidesOnDeactivate = false
        NSApp.activate(ignoringOtherApps: true)
        makeKeyAndOrderFront(nil)
        // Clicking away cancels: left armed, the next key anywhere would become the shortcut.
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: self, queue: .main) { [weak self] _ in
            guard let self, self.monitor != nil else { return }
            self.finish()
            self.onCancel?()
        }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            if e.keyCode == 53 { self.finish(); self.onCancel?(); return nil }   // Esc
            let mods = e.modifierFlags.intersection([.command, .option, .control, .shift])
            // ⌃ or ⌥ (or ⌘⇧ together): a bare ⌘ shortcut would take ⌘C, ⌘V or ⌘Q from every app.
            let ok = !mods.intersection([.option, .control]).isEmpty || mods.isSuperset(of: [.command, .shift])
            guard ok else { NSSound.beep(); return nil }
            self.finish()
            self.onDone?(Int(e.keyCode), Hotkey.carbonModifiers(mods), Hotkey.label(for: e))
            return nil
        }
    }

    private var resignObserver: Any?

    private func finish() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        orderOut(nil)
    }
}

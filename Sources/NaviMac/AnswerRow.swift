import AppKit

/// The caption's panel: it only takes the keys while a practice answer is being typed,
/// and never brings Navi's app forward (it's non-activating), so the app being learned
/// stays in front.
final class AnswerPanel: NSPanel {
    override var canBecomeKey: Bool { !ignoresMouseEvents }
}

/// A practice question's answer line, inside the caption under the question:
/// a field to type into and two ways out for when you're stuck.
///
///     YOUR TURN
///     Legs of 5 and 12. What's c?
///     ─────────────────────────────
///     Your answer                ↩
///     ( Hint )  ( Show me )
final class AnswerRow: NSView, NSTextFieldDelegate {
    typealias Help = Shell.AnswerHelp

    static let height: CGFloat = 64
    /// Resting: one quiet line saying how to reply.
    static let restHeight: CGFloat = 26
    /// The chips under a resting line (a lesson waiting on them).
    static let chipRowHeight: CGFloat = 28
    static let minWidth: CGFloat = 220

    /// A practice answer (Hint, Show me), a reply any time in a conversation (Stop), or
    /// resting: how to reply, shown without taking the keys.
    enum Mode: Equatable { case practice, reply, rest(String) }
    var mode: Mode = .practice { didSet { apply() } }

    let field = NSTextField()
    private let rule = NSView()
    private let enter = NSTextField(labelWithString: "↩")
    private let hint = AnswerRow.chip("Hint")
    private let showMe = AnswerRow.chip("Show me")
    private let stop = AnswerRow.chip("Stop")

    var onSubmit: ((String) -> Void)?
    var onHelp: ((Help) -> Void)?
    var onCancel: (() -> Void)?
    var onStop: (() -> Void)?
    var onChoice: ((Shell.PauseChoice) -> Void)?

    /// A waiting lesson's choices (I did it · Show me again · I'm stuck · Stop), as chips
    /// under the resting line. They take clicks, never the keys.
    var choices: [Shell.PauseChoice] = [] {
        didSet {
            guard choices != oldValue else { return }
            choiceChips.forEach { $0.removeFromSuperview() }
            choiceChips = choices.map { c in
                let b = AnswerRow.chip(c.title)
                b.tag = c.rawValue
                b.target = self
                b.action = #selector(chooseChip(_:))
                addSubview(b)
                return b
            }
            apply()
        }
    }
    private var choiceChips: [NSButton] = []
    private var showsChoices: Bool { if case .rest = mode { return !choices.isEmpty } else { return false } }
    /// The row's height for what it shows now.
    var preferredHeight: CGFloat {
        if case .rest = mode { return Self.restHeight + (choices.isEmpty ? 0 : Self.chipRowHeight) }
        return Self.height
    }
    /// How wide the chips need the caption to be.
    var chipsWidth: CGFloat {
        choiceChips.reduce(0) { $0 + $1.intrinsicContentSize.width + 18 + 6 }
    }

    /// The lamp colour of the "Your turn" kicker.
    private static let lamp = NSColor(calibratedRed: 0.94, green: 0.67, blue: 0.37, alpha: 1)

    override init(frame: NSRect) {
        super.init(frame: frame)
        rule.wantsLayer = true
        rule.layer?.backgroundColor = Look.warmWhite.withAlphaComponent(0.16).cgColor
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = Look.ui(14, .medium)
        field.textColor = Look.warmWhite
        field.placeholderAttributedString = NSAttributedString(string: "Your answer", attributes: [
            .font: Look.ui(14, .medium), .foregroundColor: Look.warmWhite.withAlphaComponent(0.38)])
        field.delegate = self
        field.cell?.isScrollable = true
        enter.font = Look.ui(12, .medium)
        enter.textColor = Look.warmWhite.withAlphaComponent(0.4)
        hint.target = self
        hint.action = #selector(askHint)
        showMe.target = self
        showMe.action = #selector(askShowMe)
        stop.target = self
        stop.action = #selector(stopAll)
        [rule, field, enter, hint, showMe, stop].forEach(addSubview)
        apply()
    }

    private func apply() {
        let resting: Bool, placeholder: String
        switch mode {
        case .practice: (resting, placeholder) = (false, "Your answer")
        case .reply: (resting, placeholder) = (false, "Reply…")
        case .rest(let how): (resting, placeholder) = (true, how)
        }
        // Resting, the line shows how to reply, never the last thing they sent.
        if resting { field.stringValue = "" }
        field.isEditable = !resting
        field.isSelectable = !resting
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: Look.ui(resting ? 12 : 14, .medium), .foregroundColor: Look.warmWhite.withAlphaComponent(resting ? 0.32 : 0.38)])
        enter.isHidden = resting
        hint.isHidden = mode != .practice
        showMe.isHidden = mode != .practice
        stop.isHidden = mode != .reply
        choiceChips.forEach { $0.isHidden = !showsChoices }
        needsLayout = true
        needsDisplay = true
    }
    required init?(coder: NSCoder) { fatalError() }

    func reset() { field.stringValue = "" }

    override func layout() {
        super.layout()
        let w = bounds.width
        rule.frame = NSRect(x: 0, y: bounds.height - 1, width: w, height: 0.5)
        if case .rest = mode {
            field.frame = NSRect(x: 0, y: bounds.height - 22, width: w, height: 18)
            var x: CGFloat = 0
            for b in choiceChips {
                let bw = b.intrinsicContentSize.width + 18
                b.frame = NSRect(x: x, y: 2, width: bw, height: 22)
                x += bw + 6
            }
            return
        }
        field.frame = NSRect(x: 0, y: bounds.height - 30, width: w - 22, height: 20)
        enter.frame = NSRect(x: w - 14, y: bounds.height - 29, width: 14, height: 16)
        let hw = hint.intrinsicContentSize.width + 18, sw = showMe.intrinsicContentSize.width + 18
        hint.frame = NSRect(x: 0, y: 2, width: hw, height: 22)
        showMe.frame = NSRect(x: hw + 6, y: 2, width: sw, height: 22)
        stop.frame = NSRect(x: 0, y: 2, width: stop.intrinsicContentSize.width + 18, height: 22)
    }

    /// The lamp-coloured underline shows where the answer goes.
    override func draw(_ dirtyRect: NSRect) {
        if case .rest = mode { return }
        Self.lamp.withAlphaComponent(0.85).setFill()
        NSRect(x: 0, y: field.frame.minY - 3, width: min(140, bounds.width - 22), height: 1.5).fill()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy sel: Selector) -> Bool {
        switch sel {
        case #selector(NSResponder.insertNewline(_:)):
            let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { field.stringValue = ""; onSubmit?(text) }
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            onCancel?()
            return true
        default:
            return false
        }
    }

    @objc private func askHint() { onHelp?(.hint) }
    @objc private func askShowMe() { onHelp?(.showMe) }
    @objc private func stopAll() { onStop?() }
    @objc private func chooseChip(_ sender: NSButton) {
        guard let c = Shell.PauseChoice(rawValue: sender.tag) else { return }
        onChoice?(c)
    }

    private static func chip(_ title: String) -> NSButton {
        let b = Chip(title: title, target: nil, action: nil)
        b.isBordered = false
        b.wantsLayer = true
        b.layer?.cornerRadius = 11
        b.layer?.borderWidth = 0.5
        b.layer?.borderColor = Look.warmWhite.withAlphaComponent(0.3).cgColor
        b.attributedTitle = NSAttributedString(string: title, attributes: [
            .font: Look.ui(11.5, .medium), .foregroundColor: Look.warmWhite.withAlphaComponent(0.78)])
        return b
    }
}

/// A chip under the words: the first click on it counts, though the caption isn't key.
private final class Chip: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

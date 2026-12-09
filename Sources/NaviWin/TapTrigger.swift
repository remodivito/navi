import Foundation
import WinSDK
import NaviCore

/// Watches the keys for the quick way to type to Navi and hands them to the
/// core's `TapDecider`, which decides what counts as a tap. The Windows twin
/// of the Mac's `TapTrigger`.
///
/// Low-level keyboard and mouse hooks see every key without focus or admin
/// rights, and never swallow anything: each event goes on to the next hook.
/// They live on the hook thread (HookThread); what they see is decided on the
/// main thread, in order.
/// Windows' virtual keys are translated into the Mac key codes the core uses.
final class TapTrigger {
    typealias Mode = TapDecider.Mode

    private let decider = TapDecider()
    var mode: Mode { get { decider.mode } set { decider.mode = newValue } }
    var onTrigger: (() -> Void)? { get { decider.onTrigger } set { decider.onTrigger = newValue } }

    /// Windows' default: right Alt is AltGr on most European layouts.
    static let defaultMode = Mode.rightControl

    /// The keys offered, in setup's first step and in Settings. Not every keyboard has a
    /// right Ctrl (many laptops don't), so setup asks before it says "tap it".
    static let choices: [Mode] = [.rightControl, .rightOption, .doubleOption, .doubleCommand, .off]

    /// The key to listen for at launch, from what's stored. The core's own default is the
    /// Mac's right ⌥, which on Windows means "never chosen" and reads as right Ctrl; once the
    /// person has picked a key themselves (`chosen`), a stored right Alt is right Alt.
    static func mode(stored: String, chosen: Bool) -> Mode {
        if !chosen && stored == Mode.rightOption.rawValue { return defaultMode }
        guard let m = Mode(rawValue: stored), choices.contains(m) else { return defaultMode }
        return m
    }

    /// The typing key as saved, for places with no app to ask.
    static var saved: Mode { mode(stored: Settings.shared.typeTrigger, chosen: chosen) }

    /// The tray icon's tip, and History's line when there's nothing in it: they name the key in use.
    static func tip(_ mode: Mode) -> String {
        mode == .off ? "Navi: ask from this menu" : "Navi: " + title(mode).prefix(1).lowercased() + title(mode).dropFirst() + " to ask"
    }
    /// Under a finished answer: how to reply, for the key in use (the Mac's "Tap right ⌥ to reply").
    /// With no typing key, the way in is the menu by the clock.
    static func replyHint(_ mode: Mode) -> String {
        mode == .off ? "Ask Navi… in the tray menu to reply" : title(mode) + " to reply"
    }
    static func nothingYet(_ mode: Mode) -> String {
        mode == .off ? "Nothing yet. Choose Ask Navi… from the tray menu to ask something." : "Nothing yet. \(title(mode)) to ask something."
    }

    /// Whether the person picked the typing key themselves (setup's first step, or Settings).
    static var chosen: Bool {
        get { UserDefaults.standard.bool(forKey: "typeTriggerChosen") }
        set { UserDefaults.standard.set(newValue, forKey: "typeTriggerChosen") }
    }

    /// AltGr (right Alt on UK and most European layouts) arrives as a left Ctrl that Windows
    /// makes up, then right Alt. The made-up Ctrl carries this scan code; it isn't a key the
    /// person pressed, so it's left out, or a tap of right Alt would always look like a chord.
    static let altGrControlScan: UInt32 = 0x21D
    static func isAltGrControl(vk: Int32, scan: UInt32) -> Bool { vk == VK_LCONTROL && scan == altGrControlScan }

    /// The modifier keys as Mac key codes, and which core modifier each is.
    static let modifiers: [Int32: (code: UInt16, mod: TapDecider.Mods)] = [
        VK_LSHIFT: (56, .shift), VK_RSHIFT: (60, .shift),
        VK_LCONTROL: (59, .control), VK_RCONTROL: (62, .control),
        VK_LMENU: (58, .option), VK_RMENU: (61, .option),       // Alt
        VK_LWIN: (55, .command), VK_RWIN: (54, .command),       // the Windows key
    ]

    /// Checks only: listen to injected events alone, so real typing and clicks
    /// during a check don't spoil its taps, and note what was seen.
    var injectedOnly = false
    private(set) var seen: [String] = []

    /// The modifier keys held now, so a repeat while held isn't taken for a new press.
    private var held: Set<UInt16> = []
    private var keyHook: HHOOK?
    private var mouseHook: HHOOK?

    /// The one trigger the hooks call; C callbacks can't capture.
    private static weak var current: TapTrigger?

    func start() {
        guard keyHook == nil else { return }
        Self.current = self
        keyHook = HookThread.shared.install(WH_KEYBOARD_LL) { code, wParam, lParam in
            if code == HC_ACTION, let info = UnsafePointer<KBDLLHOOKSTRUCT>(bitPattern: Int(lParam)), let t = TapTrigger.current {
                let injected = info.pointee.flags & DWORD(LLKHF_INJECTED) != 0
                let down = wParam == WPARAM(WM_KEYDOWN) || wParam == WPARAM(WM_SYSKEYDOWN)
                let vk = Int32(info.pointee.vkCode)
                let scan = UInt32(info.pointee.scanCode)
                // When the key moved, not when the main thread gets to it: a busy moment there
                // mustn't make a tap look held too long.
                let at = Date()
                DispatchQueue.main.async { t.received(vk, scan: scan, down: down, injected: injected, at: at) }
            }
            return CallNextHookEx(nil, code, wParam, lParam)
        }
        mouseHook = HookThread.shared.install(WH_MOUSE_LL) { code, wParam, lParam in
            if code == HC_ACTION, [WM_LBUTTONDOWN, WM_RBUTTONDOWN, WM_MBUTTONDOWN].map({ WPARAM($0) }).contains(wParam),
               let info = UnsafePointer<MSLLHOOKSTRUCT>(bitPattern: Int(lParam)), let t = TapTrigger.current {
                let injected = info.pointee.flags & DWORD(LLMHF_INJECTED) != 0
                DispatchQueue.main.async {
                    if t.injectedOnly { t.seen.append("\(injected ? "" : "real ")click") }
                    if injected || !t.injectedOnly { t.decider.otherKey() }
                }
            }
            return CallNextHookEx(nil, code, wParam, lParam)
        }
        if keyHook == nil || mouseHook == nil { print("TapTrigger: couldn't install the hooks (error \(GetLastError()))") }
    }

    /// A key from the hook, on the main thread.
    private func received(_ vk: Int32, scan: UInt32, down: Bool, injected: Bool, at: Date) {
        if injectedOnly { seen.append("\(injected ? "" : "real ")\(String(vk, radix: 16)) \(down ? "down" : "up")") }
        if injected || !injectedOnly { key(vk, scan: scan, down: down, at: at) }
    }

    func stop() {
        HookThread.shared.remove(keyHook)
        HookThread.shared.remove(mouseHook)
        keyHook = nil
        mouseHook = nil
        held = []
        decider.reset()
    }

    var running: Bool { keyHook != nil && mouseHook != nil }

    private var mods: TapDecider.Mods {
        held.reduce(into: []) { m, code in
            if let mod = Self.modifiers.values.first(where: { $0.code == code })?.mod { m.insert(mod) }
        }
    }

    func key(_ vk: Int32, scan: UInt32 = 0, down: Bool, at: Date = Date()) {
        if Self.isAltGrControl(vk: vk, scan: scan) { return }   // AltGr's made-up Ctrl
        guard let m = Self.modifiers[vk] else {
            if down { decider.otherKey() }
            return
        }
        if down {
            guard held.insert(m.code).inserted else { return }   // auto-repeat while held
        } else {
            held.remove(m.code)
        }
        decider.flags(keyCode: m.code, mods: mods, at: at)
    }

    /// How a mode reads in Windows' terms; the core's titles use Mac glyphs.
    static func title(_ mode: Mode) -> String {
        switch mode {
        case .rightOption: return "Tap right Alt"
        case .rightCommand: return "Tap right Windows key"
        case .rightControl: return "Tap right Ctrl"
        case .doubleCommand: return "Double-tap Windows key"
        case .doubleOption: return "Double-tap Alt"
        case .fn: return "Tap Fn"
        case .off: return "Off"
        }
    }

    /// The key alone, for a sentence: "right Ctrl", "the Windows key twice".
    static func keyName(_ mode: Mode) -> String {
        switch mode {
        case .rightOption: return "right Alt"
        case .rightCommand: return "the right Windows key"
        case .rightControl: return "right Ctrl"
        case .doubleCommand: return "the Windows key twice"
        case .doubleOption: return "Alt twice"
        case .fn: return "Fn"
        case .off: return "no key"
        }
    }

    /// What a choice means, for setup's list: where the key is, or what to do instead.
    static func hint(_ mode: Mode) -> String? {
        switch mode {
        case .rightControl: return "Bottom right of most keyboards"
        case .rightOption: return "Right of the space bar, often marked Alt Gr"
        case .doubleOption: return "Either Alt key, twice quickly"
        case .doubleCommand: return "Either Windows key, twice quickly"
        case .off: return "Ask from my menu by the clock instead"
        default: return nil
        }
    }
}

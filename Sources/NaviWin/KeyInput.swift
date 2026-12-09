import Foundation
import WinSDK

/// A line of text typed to Navi without Navi coming forward.
///
/// On the Mac the type bar and the answer line are non-activating panels: they
/// take the keys while the app being learned stays in front. Windows has no
/// such window, and a window that takes focus brings its app forward. So while
/// a field is open, a low-level keyboard hook takes the keys instead: modifiers
/// pass through (so Shift, Ctrl and Alt stay true for the system), everything
/// else is kept from the app underneath and turned into characters with the
/// foreground app's own keyboard layout (UK keys, AltGr, dead keys). The hook is
/// installed only while a field is open, and never logs what's typed.
///
/// The hook lives on the hook thread (HookThread): there it keeps every key but the
/// modifiers from the app and turns it into characters as it's pressed (the keyboard's
/// state is then); the editing happens on the main thread, in order.
final class KeyInput {
    enum Event: Equatable { case changed, submit, cancel, up, down }

    private(set) var text: [Character] = []
    private(set) var cursor = 0
    var onEvent: ((Event) -> Void)?
    /// Files pasted (Ctrl+V after copying them in Explorer).
    var onPasteFiles: (([String]) -> Void)?
    /// Takes a key first (Mark mode's Esc and Ctrl+Z): true if it used it.
    var intercept: ((_ vk: Int32, _ ctrl: Bool) -> Bool)?
    var string: String { String(text) }

    private var hook: HHOOK?
    /// Keys whose press was kept, so their release is kept too (the hook thread's own).
    private var swallowed: Set<DWORD> = []
    private static weak var current: KeyInput?

    var isOpen: Bool { hook != nil }

    func open(with initial: String = "") {
        set(initial)
        guard hook == nil else { return }
        Self.current = self
        hook = HookThread.shared.install(WH_KEYBOARD_LL) { code, wParam, lParam in
            if code == HC_ACTION, let info = UnsafePointer<KBDLLHOOKSTRUCT>(bitPattern: Int(lParam)), let input = KeyInput.current,
               input.keep(info.pointee, down: wParam == WPARAM(WM_KEYDOWN) || wParam == WPARAM(WM_SYSKEYDOWN)) {
                return 1   // kept from the app underneath
            }
            return CallNextHookEx(nil, code, wParam, lParam)
        }
    }

    func close() {
        HookThread.shared.remove(hook)
        hook = nil
        HookThread.shared.sync { [self] in swallowed = [] }
    }

    /// A key as the hook saw it: what the main thread needs to edit with.
    struct Key {
        var vk: Int32, scan: UInt32
        var ctrl: Bool, alt: Bool
        var typed: String   // the characters it makes in the foreground app's layout
    }

    /// On the hook thread: whether to keep the key from the app underneath (every key
    /// but the modifiers, press and release), handing each press to the main thread.
    private func keep(_ k: KBDLLHOOKSTRUCT, down: Bool) -> Bool {
        let vk = Int32(k.vkCode)
        if Self.modifiers.contains(vk) { return false }
        if !down { return swallowed.remove(k.vkCode) != nil }
        swallowed.insert(k.vkCode)
        let key = Key(vk: vk, scan: UInt32(k.scanCode), ctrl: GetAsyncKeyState(VK_CONTROL) < 0, alt: GetAsyncKeyState(VK_MENU) < 0,
                      typed: translate(k))
        DispatchQueue.main.async { [weak self] in self?.handle(key) }
        return true
    }

    func set(_ s: String) {
        text = Array(s)
        cursor = text.count
    }

    static let modifiers: Set<Int32> = [VK_SHIFT, VK_LSHIFT, VK_RSHIFT, VK_CONTROL, VK_LCONTROL, VK_RCONTROL,
                                        VK_MENU, VK_LMENU, VK_RMENU, VK_LWIN, VK_RWIN, VK_CAPITAL, VK_NUMLOCK]

    /// On the main thread: what a kept key does to the line.
    func handle(_ k: Key) {
        let vk = k.vk, ctrl = k.ctrl
        let altGr = ctrl && k.alt
        if let intercept, intercept(vk, ctrl && !altGr) { return }
        switch vk {
        case VK_RETURN: onEvent?(.submit); return
        case VK_ESCAPE: onEvent?(.cancel); return
        case VK_UP: onEvent?(.up); return
        case VK_DOWN: onEvent?(.down); return
        case VK_LEFT: cursor = ctrl ? wordStart(before: cursor) : max(0, cursor - 1); onEvent?(.changed); return
        case VK_RIGHT: cursor = ctrl ? wordEnd(after: cursor) : min(text.count, cursor + 1); onEvent?(.changed); return
        case VK_HOME: cursor = 0; onEvent?(.changed); return
        case VK_END: cursor = text.count; onEvent?(.changed); return
        case VK_BACK:
            let from = ctrl ? wordStart(before: cursor) : max(0, cursor - 1)
            text.removeSubrange(from..<cursor)
            cursor = from
            onEvent?(.changed)
            return
        case VK_DELETE:
            if cursor < text.count { text.remove(at: cursor) }
            onEvent?(.changed)
            return
        case VK_TAB: return
        default: break
        }
        if ctrl && !altGr {
            if vk == 0x56 {                                          // Ctrl+V: files, or text
                if let files = Files.onClipboard(), let onPasteFiles { onPasteFiles(files); return }
                insert(Self.clipboard() ?? "")
            }
            else if vk == 0x41 { cursor = text.count }               // Ctrl+A: to the end (no selection)
            onEvent?(.changed)
            return
        }
        // On-screen keyboards, remote desktop and some IMEs send whole characters.
        if vk == 0xE7, let scalar = Unicode.Scalar(k.scan) {   // VK_PACKET
            insert(String(Character(scalar)))
            return
        }
        if !k.typed.isEmpty { insert(k.typed) }
    }

    func insert(_ s: String) {
        let clean = s.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
            .filter { !$0.isASCII || $0.asciiValue! >= 32 }
        text.insert(contentsOf: clean, at: cursor)
        cursor += clean.count
        onEvent?(.changed)
    }

    private func wordStart(before i: Int) -> Int {
        var j = i
        while j > 0 && text[j - 1] == " " { j -= 1 }
        while j > 0 && text[j - 1] != " " { j -= 1 }
        return j
    }

    private func wordEnd(after i: Int) -> Int {
        var j = i
        while j < text.count && text[j] == " " { j += 1 }
        while j < text.count && text[j] != " " { j += 1 }
        return j
    }

    /// The character(s) a key makes in the foreground app's layout. Dead keys
    /// return nothing and combine with the next key, as Windows does.
    private func translate(_ k: KBDLLHOOKSTRUCT) -> String {
        var state = [UInt8](repeating: 0, count: 256)
        for vk in [VK_SHIFT, VK_LSHIFT, VK_RSHIFT, VK_CONTROL, VK_LCONTROL, VK_RCONTROL, VK_MENU, VK_LMENU, VK_RMENU] where GetAsyncKeyState(vk) < 0 {
            state[Int(vk)] = 0x80
        }
        if GetKeyState(VK_CAPITAL) & 1 != 0 { state[Int(VK_CAPITAL)] = 0x01 }
        let thread = GetWindowThreadProcessId(GetForegroundWindow(), nil)
        let layout = GetKeyboardLayout(thread)
        var buffer = [WCHAR](repeating: 0, count: 8)
        let n = ToUnicodeEx(UINT(k.vkCode), UINT(k.scanCode), &state, &buffer, Int32(buffer.count), 0, layout)
        guard n > 0 else { return "" }
        return String(decoding: buffer[0..<Int(n)], as: UTF16.self)
    }

    static func clipboard() -> String? {
        guard OpenClipboard(nil) else { return nil }
        defer { CloseClipboard() }
        guard let handle = GetClipboardData(UINT(CF_UNICODETEXT)), let p = GlobalLock(handle) else { return nil }
        defer { GlobalUnlock(handle) }
        return String(decodingCString: p.assumingMemoryBound(to: WCHAR.self), as: UTF16.self)
    }
}

import Foundation

public enum Backend: String {
    case cli, api
}

/// UserDefaults-backed preferences, edited from the menu bar.
///
/// The hotkey defaults are the Mac's Carbon key code and modifier mask, written
/// as plain numbers so the core needs no Carbon. A Windows shell would read
/// them as its own (or keep its hotkey elsewhere); everything else is shared.
public final class Settings {
    public static let shared = Settings()
    private let d = UserDefaults.standard

    private init() {
        Self.registerShortcutDefault(d)
        d.register(defaults: [
            "backend": NaviFiles.environment("BACKEND") == "api" ? "api" : "cli",
            "backendChosen": NaviFiles.environment("BACKEND") != nil,
            "claudePath": "",
            "model": "sonnet",
            "effort": "medium",
            "sketch": true,
            "snap": false,
            "buddy": true,
            "naviAlways": false,
            "fnTap": false,
            "typeTrigger": "rightOption",
            "followUpMinutes": 2.0,
            "onboarded": false,
            "context": true,
            "readFiles": true,
            "showInRecordings": false,
            "lookUpOnline": true,
        ])
        // Fn clashed with the Globe key: tapping right ⌥ replaces it (2026-10-22).
        if !d.bool(forKey: "tapTriggerMoved") {
            d.set(false, forKey: "fnTap")
            d.set("rightOption", forKey: "typeTrigger")
            d.set(true, forKey: "tapTriggerMoved")
        }
        // Someone who picked a backend before connections were detected keeps it.
        if let saved = d.persistentDomain(forName: Bundle.main.bundleIdentifier ?? ""),
           saved["backendChosen"] == nil, saved["backend"] != nil {
            d.set(true, forKey: "backendChosen")
        }
    }

    /// The shortcut for anyone who never chose one: ⌃⌥N (2026-10-26). It was ⌃⌥Space,
    /// which is macOS's own "Select the previous input source". A default only, so
    /// a shortcut someone recorded (saved in their defaults) is kept.
    public static func registerShortcutDefault(_ d: UserDefaults) {
        d.register(defaults: [
            "hotkeyCode": 45,                  // kVK_ANSI_N
            "hotkeyMods": 4096 | 2048,         // Carbon controlKey | optionKey
            "hotkeyLabel": "⌃⌥N",
        ])
    }

    public var hotkeyCode: Int { get { d.integer(forKey: "hotkeyCode") } set { d.set(newValue, forKey: "hotkeyCode") } }
    public var hotkeyMods: Int { get { d.integer(forKey: "hotkeyMods") } set { d.set(newValue, forKey: "hotkeyMods") } }
    public var hotkeyLabel: String { get { d.string(forKey: "hotkeyLabel") ?? "" } set { d.set(newValue, forKey: "hotkeyLabel") } }

    public var backend: Backend {
        get { Backend(rawValue: d.string(forKey: "backend") ?? "") ?? .cli }
        set { d.set(newValue.rawValue, forKey: "backend") }
    }
    /// False until the user picks a connection or the first run picks one that
    /// works (see `Connection.chooseOnFirstRun`).
    public var backendChosen: Bool { get { d.bool(forKey: "backendChosen") } set { d.set(newValue, forKey: "backendChosen") } }
    /// A `claude` the user located by hand; "" means search for it.
    public var claudePath: String { get { d.string(forKey: "claudePath") ?? "" } set { d.set(newValue, forKey: "claudePath") } }
    /// "" means the backend's default (Claude Code's own setting, or Opus 5.5 for the API).
    public var model: String { get { d.string(forKey: "model") ?? "" } set { d.set(newValue, forKey: "model") } }
    public var effort: String { get { d.string(forKey: "effort") ?? "medium" } set { d.set(newValue, forKey: "effort") } }

    public var sketch: Bool { get { d.bool(forKey: "sketch") } set { d.set(newValue, forKey: "sketch") } }
    public var snap: Bool { get { d.bool(forKey: "snap") } set { d.set(newValue, forKey: "snap") } }
    public var context: Bool { get { d.bool(forKey: "context") } set { d.set(newValue, forKey: "context") } }
    /// The blue companion cursor that follows the pointer.
    public var buddy: Bool { get { d.bool(forKey: "buddy") } set { d.set(newValue, forKey: "buddy") } }
    /// Navi always beside the pointer, rather than appearing when needed.
    public var naviAlways: Bool { get { d.bool(forKey: "naviAlways") } set { d.set(newValue, forKey: "naviAlways") } }
    /// The quick way to type to Navi (TapTrigger.Mode), as well as the shortcut.
    public var typeTrigger: String { get { d.string(forKey: "typeTrigger") ?? "rightOption" } set { d.set(newValue, forKey: "typeTrigger") } }
    /// Tap Fn to type (holding it is left to other apps, like Wispr Flow). Replaced by `typeTrigger`.
    public var fnTap: Bool { get { d.bool(forKey: "fnTap") } set { d.set(newValue, forKey: "fnTap") } }
    /// How long after an answer a question still counts as a follow-up.
    public var followUpMinutes: Double { get { d.double(forKey: "followUpMinutes") } set { d.set(newValue, forKey: "followUpMinutes") } }
    public var onboarded: Bool { get { d.bool(forKey: "onboarded") } set { d.set(newValue, forKey: "onboarded") } }
    /// Claude may look, read-only, at installed apps, files and past conversations.
    public var readFiles: Bool { get { d.bool(forKey: "readFiles") } set { d.set(newValue, forKey: "readFiles") } }
    public var showInRecordings: Bool { get { d.bool(forKey: "showInRecordings") } set { d.set(newValue, forKey: "showInRecordings") } }
    /// A sketch's photos and molecules are looked up online (Wikipedia, Wikimedia Commons,
    /// PubChem) with the few words Claude chose; never the screen. Off: they stay drawn placeholders.
    public var lookUpOnline: Bool { get { d.bool(forKey: "lookUpOnline") } set { d.set(newValue, forKey: "lookUpOnline") } }
}

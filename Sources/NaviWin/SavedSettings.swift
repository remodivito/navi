import Foundation
import WinSDK

/// Writing Navi's settings to disk. Foundation on Windows keeps `UserDefaults` in memory and
/// only writes the file (`%LOCALAPPDATA%\NaviWin.exe.plist`) when asked with `synchronize`:
/// not when a value is set, and not when the process ends (checked with a probe on 2026-12-07:
/// a value set and left came back nil in the next run; set and synchronized, it came back).
/// Nothing asked, so no setting outlived a run: the typing key, the model, "setup is done".
/// So the app asks, every couple of seconds while it runs and once more as it quits; whatever
/// ends the process, a change is on disk by then. There's no notice of a change to wait for
/// (`didChangeNotification` isn't posted here), and asking with nothing changed writes nothing.
enum SavedSettings {
    private static var timer: Timer?

    /// Writes anything changed since the last time, now.
    @discardableResult
    static func flush(_ defaults: UserDefaults = .standard) -> Bool { defaults.synchronize() }

    /// Keeps them written while Navi runs (the real app only: checks and demos don't call this,
    /// so what they set for a test never reaches the user's settings).
    static func keep(every seconds: TimeInterval = 2) {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: seconds, repeats: true) { _ in flush() }
    }

    /// Where Foundation keeps a domain's file: the app's own is named after the exe.
    static func file(_ domain: String? = nil) -> String? {
        guard let folder = ProcessInfo.processInfo.environment["LOCALAPPDATA"] else { return nil }
        if let domain { return folder + "\\" + domain + ".plist" }
        var path = [WCHAR](repeating: 0, count: 1024)
        let n = GetModuleFileNameW(nil, &path, DWORD(path.count))
        guard n > 0 else { return nil }
        let exe = String(decodingCString: path, as: UTF16.self)
        return folder + "\\" + (exe as NSString).lastPathComponent + ".plist"
    }
}

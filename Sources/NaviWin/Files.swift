import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Files given to Navi for a lesson: what's refused, and the ways in. The Mac takes drops
/// on its menu-bar owl; a notification-area icon can't take a drop, so the PC has three:
/// Send to → Navi in Explorer, dropping or pasting files into the typing box, and the
/// tray menu's "Add files…". All three refuse files in private places first.
enum Files {
    /// Keys, credentials, browser profiles and other apps' private data: never given to
    /// Claude, whatever the user drops (the same places `CLIBackend.offLimits` keeps it out of).
    static func isPrivate(_ path: String) -> Bool {
        let p = path.replacingOccurrences(of: "/", with: "\\").lowercased()
        let dirs = [#"\.ssh\"#, #"\.gnupg\"#, #"\.aws\"#, #"\.azure\"#, #"\.kube\"#, #"\.docker\"#, #"\.config\"#, #"\.claude\"#,
                    #"\appdata\roaming\microsoft\credentials\"#, #"\appdata\local\microsoft\credentials\"#,
                    #"\appdata\roaming\microsoft\protect\"#, #"\appdata\roaming\microsoft\crypto\"#, #"\microsoft\vault\"#,
                    #"\google\chrome\user data\"#, #"\microsoft\edge\user data\"#, #"\bravesoftware\"#, #"\appdata\roaming\mozilla\"#,
                    #"\appdata\local\packages\"#, #"\powershell\psreadline\"#, #"\microsoft\outlook\"#,
                    #"\1password\"#, #"\bitwarden\"#]
        if dirs.contains(where: { p.contains($0) }) { return true }
        let name = (p as NSString).lastPathComponent, ext = (p as NSString).pathExtension
        if ["pem", "key", "p12", "pfx", "kdbx", "ppk", "keychain-db", "ovpn", "env"].contains(ext) { return true }
        return name == ".env" || name.hasPrefix(".env.") || name == ".envrc" || name.hasPrefix("id_rsa") || name.hasPrefix("id_ed25519")
            || name.hasPrefix("id_ecdsa") || name.hasPrefix("credentials") || name.hasPrefix("ntuser.dat")
            || [".netrc", ".npmrc", ".pypirc", ".git-credentials", ".claude.json"].contains(name) || name.hasSuffix("_history")
    }

    /// The paths that exist and aren't private; a beep if any were refused.
    static func allowed(_ paths: [String]) -> [String] {
        let real = paths.filter { FileManager.default.fileExists(atPath: $0) }
        let fine = real.filter { !isPrivate($0) }
        if fine.count < real.count {
            MessageBeep(UINT(MB_ICONWARNING))
            trace("Not attached: \(real.count - fine.count) file(s) in a private place (keys, credentials, browser data…).")
        }
        return fine
    }

    /// The paths in a drop (WM_DROPFILES), which is then finished.
    static func dropped(_ drop: HDROP) -> [String] {
        defer { DragFinish(drop) }
        let count = DragQueryFileW(drop, 0xFFFF_FFFF, nil, 0)
        return (0..<count).compactMap { i in
            let n = DragQueryFileW(drop, i, nil, 0)
            var buffer = [WCHAR](repeating: 0, count: Int(n) + 1)
            guard DragQueryFileW(drop, i, &buffer, n + 1) > 0 else { return nil }
            return String(decodingCString: buffer, as: UTF16.self)
        }
    }

    /// Files copied in Explorer (Ctrl+C), if that's what's on the clipboard.
    static func onClipboard() -> [String]? {
        guard IsClipboardFormatAvailable(UINT(CF_HDROP)), OpenClipboard(nil) else { return nil }
        defer { CloseClipboard() }
        guard let handle = GetClipboardData(UINT(CF_HDROP)) else { return nil }
        let drop = HDROP(OpaquePointer(handle))
        let count = DragQueryFileW(drop, 0xFFFF_FFFF, nil, 0)
        let paths: [String] = (0..<count).compactMap { i in
            let n = DragQueryFileW(drop, i, nil, 0)
            var buffer = [WCHAR](repeating: 0, count: Int(n) + 1)
            guard DragQueryFileW(drop, i, &buffer, n + 1) > 0 else { return nil }
            return String(decodingCString: buffer, as: UTF16.self)
        }
        return paths.isEmpty ? nil : paths
    }

    /// The file picker, several at once; folders instead when `folders`. Nothing if cancelled.
    static func pick(owner: HWND?, folders: Bool = false) -> [String] {
        var out = [UInt16](repeating: 0, count: 65_536)
        guard nw_pick_files(owner.map { UnsafeMutableRawPointer($0) }, folders ? 1 : 0, &out, Int32(out.count)) == 0 else { return [] }
        return String(decodingCString: out, as: UTF16.self).split(separator: "\n").map(String.init)
    }

    // MARK: Send to → Navi

    /// The SendTo folder's shortcut to Navi, so Explorer's right-click › Send to › Navi hands
    /// it files. Made for the installed app (through its `navi.exe` alias); a development build
    /// makes one only when asked (`--install-sendto`).
    static var sendToLink: String? {
        guard let appData = ProcessInfo.processInfo.environment["APPDATA"] else { return nil }
        return appData + #"\Microsoft\Windows\SendTo\Navi.lnk"#
    }

    @discardableResult
    static func installSendTo(target: String) -> Bool {
        guard let link = sendToLink else { return false }
        let ok = nw_make_shortcut(Array(link.utf16) + [0], Array(target.utf16) + [0], Array("Give these files to Navi".utf16) + [0]) == 0
        trace(ok ? "Send to › Navi is in Explorer's menu." : "Couldn't add Send to › Navi.")
        return ok
    }

    /// Send to › Navi, pointing at this copy: the installed app's alias, or a portable
    /// folder's exe (re-pointed if the folder was moved). Not for development builds.
    static func keepSendTo() {
        let target: String
        switch AppVersion.kind {
        case .installed: guard let alias = packagedAlias else { return }; target = alias
        case .portable: target = CommandLine.arguments[0]
        case .development: return
        }
        guard let link = sendToLink else { return }
        // Kept in Navi's own folder: anything in SendTo shows in Explorer's menu.
        let marker = NaviFiles.support.appendingPathComponent("sendto-target.txt").path
        let known = (try? String(contentsOfFile: marker, encoding: .utf8)) ?? ""
        guard !FileManager.default.fileExists(atPath: link) || known != target else { return }
        if installSendTo(target: target) { try? target.write(toFile: marker, atomically: true, encoding: .utf8) }
    }

    static func removeSendTo() {
        guard let link = sendToLink else { return }
        try? FileManager.default.removeItem(atPath: link)
    }

    /// The installed app's alias, which starts it from anywhere with arguments.
    static var packagedAlias: String? {
        ProcessInfo.processInfo.environment["LOCALAPPDATA"].map { $0 + #"\Microsoft\WindowsApps\navi.exe"# }
    }
}

/// Paths handed from a second copy of Navi (Send to) to the one already running, over a
/// named pipe only this user's processes can write to. The running copy checks each one.
enum Handoff {
    static var pipeName: String {
        var session: DWORD = 0
        ProcessIdToSessionId(GetCurrentProcessId(), &session)
        let user = ProcessInfo.processInfo.environment["USERNAME"] ?? "user"
        return #"\\.\pipe\Navi-"# + "\(session)-" + user.filter { $0.isLetter || $0.isNumber }
    }

    /// What a second copy says to the running one: files for it to take, or (started again by
    /// hand, with nothing to give) to show itself.
    enum Message: Equatable { case files([String]), show }
    /// The line that asks the running copy to show itself. Never a path.
    static let showWord = "navi:show"

    /// The lines a second copy sends: its files, or the one word asking to be shown.
    static func lines(for given: [String]) -> [String] { given.isEmpty ? [showWord] : given }

    /// What the lines received mean. The word alone asks to be shown; anything else is files.
    static func read(_ lines: [String]) -> Message? {
        if lines == [showWord] { return .show }
        let files = lines.filter { $0 != showWord }
        return files.isEmpty ? nil : .files(files)
    }

    /// Whether a second copy asks the running one to show itself: started with no switches (the
    /// Start menu, a double-click), not a scripted run. The tray's overflow can hide Navi's icon,
    /// and this is then the only way in.
    static func asksToShow(_ arguments: [String]) -> Bool { arguments.dropFirst().allSatisfy { !$0.hasPrefix("--") } }

    /// From the second copy: true once the running one has them.
    static func send(_ paths: [String]) -> Bool {
        let name = Array(pipeName.utf16) + [0]
        _ = WaitNamedPipeW(name, 2000)
        let h = CreateFileW(name, DWORD(GENERIC_WRITE), 0, nil, DWORD(OPEN_EXISTING), 0, nil)
        guard let h, h != INVALID_HANDLE_VALUE else { return false }
        defer { CloseHandle(h) }
        let bytes = Array(paths.joined(separator: "\n").utf8)
        var written: DWORD = 0
        return WriteFile(h, bytes, DWORD(bytes.count), &written, nil) && Int(written) == bytes.count
    }

    /// In the running copy: listens on its own thread; `got` runs on the main thread.
    static func serve(_ got: @escaping ([String]) -> Void) {
        let name = Array(pipeName.utf16) + [0]
        Thread {
            while true {
                let pipe = CreateNamedPipeW(name, DWORD(PIPE_ACCESS_INBOUND),
                                            DWORD(PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS),
                                            1, 0, 65_536, 0, nil)
                guard let pipe, pipe != INVALID_HANDLE_VALUE else { trace("Handoff: no pipe (error \(GetLastError()))"); return }
                if ConnectNamedPipe(pipe, nil) || GetLastError() == DWORD(ERROR_PIPE_CONNECTED) {
                    var data = [UInt8]()
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    var read: DWORD = 0
                    while ReadFile(pipe, &buffer, DWORD(buffer.count), &read, nil), read > 0, data.count < 262_144 {
                        data += buffer[0..<Int(read)]
                    }
                    let paths = String(decoding: data, as: UTF8.self).split(separator: "\n").map(String.init).prefix(50)
                    if !paths.isEmpty { DispatchQueue.main.async { got(Array(paths)) } }
                }
                DisconnectNamedPipe(pipe)
                CloseHandle(pipe)
            }
        }.start()
    }
}

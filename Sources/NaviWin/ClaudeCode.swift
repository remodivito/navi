import Foundation
import NaviCore

/// Finding Claude Code on Windows (Shell.ClaudeLocator), the twin of the Mac's
/// `ClaudeCode` in Connection.swift.
///
/// The native installer puts `claude.exe` in ~\.local\bin; npm puts a
/// `claude.cmd` shim in %APPDATA%\npm. A .cmd can't be started by `Process`, and
/// going through cmd.exe would cap the command line at 8,191 characters (Navi's
/// system prompt alone is longer) and mangle `%`, `^`, `&` and quotes. So
/// `launch` reads the shim and runs its script with node directly.
final class WinClaudeLocator: Shell.ClaudeLocator {
    func candidates() -> [String] {
        let env = ProcessInfo.processInfo.environment
        let home = env["USERPROFILE"] ?? FileManager.default.homeDirectoryForCurrentUser.path
        var c: [String] = []
        if !Settings.shared.claudePath.isEmpty { c.append(Settings.shared.claudePath) }
        if let p = env["CLAUDE_PATH"] { c.append(p) }
        c.append("\(home)\\.local\\bin\\claude.exe")
        if let appData = env["APPDATA"] { c.append("\(appData)\\npm\\claude.cmd") }
        if let local = env["LOCALAPPDATA"] { c.append("\(local)\\Programs\\claude\\claude.exe") }
        for dir in Self.pathDirs(env) {
            c += ["\(dir)\\claude.exe", "\(dir)\\claude.cmd"]
        }
        return c
    }

    static func pathDirs(_ env: [String: String] = ProcessInfo.processInfo.environment) -> [String] {
        let value = env.first { $0.key.uppercased() == "PATH" }?.value ?? ""
        return value.split(separator: ";").map(String.init).filter { !$0.isEmpty }
    }

    func executable() -> String? {
        candidates().first { FileManager.default.fileExists(atPath: $0) }
    }

    /// The exe's own folder first, so an npm install's `node` resolves.
    func path(for exe: String, inherited: String?) -> String {
        (exe as NSString).deletingLastPathComponent + ";" + (inherited ?? "")
    }

    func launch(_ exe: String, _ args: [String]) -> (executable: String, arguments: [String]) {
        let arguments = Self.keepEmpty(args)
        let ext = (exe as NSString).pathExtension.lowercased()
        guard ext == "cmd" || ext == "bat" else { return (exe, arguments) }
        if let (node, script) = Self.shimTarget(exe) { return (node, [script] + arguments) }
        // An unfamiliar shim: cmd.exe as a last resort (short command lines only).
        trace("ClaudeLocator: couldn't read \(exe); running it through cmd.exe")
        let shell = ProcessInfo.processInfo.environment["ComSpec"] ?? "C:\\Windows\\System32\\cmd.exe"
        return (shell, ["/d", "/s", "/c", exe] + arguments)
    }

    /// Foundation's Process on Windows drops empty arguments, so `--tools ""` would lose
    /// its value and swallow the next flag; `--tools=` says the same and survives.
    static func keepEmpty(_ args: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < args.count {
            if args[i].hasPrefix("--"), !args[i].contains("="), i + 1 < args.count, args[i + 1].isEmpty {
                out.append(args[i] + "=")
                i += 2
            } else {
                out.append(args[i])
                i += 1
            }
        }
        return out
    }

    /// node.exe and the script an npm cmd-shim runs: its last `"%dp0%\…\*.js"`.
    static func shimTarget(_ shim: String) -> (node: String, script: String)? {
        guard let text = try? String(contentsOfFile: shim, encoding: .utf8) else { return nil }
        let dir = (shim as NSString).deletingLastPathComponent
        var script: String?
        var rest = text[...]
        while let open = rest.range(of: "\"%dp0%\\") {
            let after = rest[open.upperBound...]
            guard let close = after.firstIndex(of: "\"") else { break }
            let rel = String(after[..<close])
            if rel.lowercased().hasSuffix(".js") || rel.lowercased().hasSuffix(".mjs") || rel.lowercased().hasSuffix(".cjs") { script = rel }
            rest = after[after.index(after: close)...]
        }
        guard let script else { return nil }
        let full = dir + "\\" + script
        guard FileManager.default.fileExists(atPath: full) else { return nil }
        let besideShim = dir + "\\node.exe"
        if FileManager.default.fileExists(atPath: besideShim) { return (besideShim, full) }
        guard let node = pathDirs().map({ $0 + "\\node.exe" }).first(where: { FileManager.default.fileExists(atPath: $0) }) else { return nil }
        return (node, full)
    }

    enum Probe: Equatable {
        case notInstalled
        case unresponsive(path: String)
        case found(ClaudeCodeStatus)
    }

    func probe() -> Probe {
        guard let exe = executable() else { return .notInstalled }
        let env = ClaudeAccess.environment(for: exe)
        guard let v = run(exe, ["--version"], env: env, timeout: 10), v.status == 0 else { return .unresponsive(path: exe) }
        let version = v.out.split(separator: " ").first.map(String.init) ?? v.out
        // Exit 1 means signed out, and the JSON is still printed.
        guard let s = run(exe, ["auth", "status", "--json"], env: env, timeout: 10),
              let start = s.out.firstIndex(of: "{"),
              let obj = try? JSONSerialization.jsonObject(with: Data(s.out[start...].utf8)) as? [String: Any] else {
            return .unresponsive(path: exe)
        }
        return .found(ClaudeCodeStatus(path: exe, version: version.trimmingCharacters(in: .whitespacesAndNewlines),
                                       loggedIn: obj["loggedIn"] as? Bool ?? false,
                                       authMethod: obj["authMethod"] as? String ?? "none",
                                       subscription: obj["subscriptionType"] as? String))
    }

    /// Runs `exe` to completion (or `timeout`), in a temporary folder, returning its output.
    func run(_ exe: String, _ args: [String], env: [String: String], timeout: TimeInterval) -> (status: Int32, out: String)? {
        let (launch, arguments) = launch(exe, args)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launch)
        p.arguments = arguments
        p.environment = env
        p.currentDirectoryURL = FileManager.default.temporaryDirectory
        let out = Pipe()
        p.standardOutput = out
        p.standardError = Pipe()
        p.standardInput = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let done = DispatchSemaphore(value: 0)
        let box = Box()
        DispatchQueue.global().async {
            box.data = out.fileHandleForReading.readDataToEndOfFile()
            done.signal()
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            p.terminate()
            return nil
        }
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: box.data, as: UTF8.self))
    }

    private final class Box: @unchecked Sendable { var data = Data() }
}

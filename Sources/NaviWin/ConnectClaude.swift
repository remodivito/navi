import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import WinSDK
import NaviWinGfx
import NaviCore

/// "Connect Claude" in one click, the Windows twin of the Mac's ConnectClaude: install
/// Claude Code if it isn't here, then Navi's own sign-in in the browser.
///
/// Installing runs Anthropic's own installer (https://claude.ai/install.ps1) with no window:
/// it fetches the latest Claude Code, checks its SHA-256 against Anthropic's manifest, and
/// sets it up under the user's profile (%USERPROFILE%\.local\bin\claude.exe), exactly as the
/// documented PowerShell command does. It runs only from the user's click: unlike an
/// errand, where installers are only ever shown, never run.
///
/// Signing in runs `claude setup-token` in a pseudo-console (it wants a terminal): the
/// browser opens on Claude's usual sign-in, and the year-long token it prints goes into
/// Credential Manager. Nothing is copied by hand.
enum ConnectClaude {
    enum Stage { case installing, signingIn, checking }

    static let installer = URL(string: "https://claude.ai/install.ps1")!
    /// The command the button replaces, for "Use Terminal instead".
    static let terminalCommand = "irm https://claude.ai/install.ps1 | iex"
    /// Anthropic's install page, for the Store's Navi, which doesn't install other programs itself.
    static let installPage = URL(string: "https://code.claude.com/docs/en/setup#install-on-native-windows")!
    /// Whether the button installs Claude Code itself: not in the Store's Navi.
    static var installsForYou: Bool { AppVersion.kind != .installed }
    private(set) static var running = false

    /// Installs if needed, then signs in. `done` gets nil once connected, else what went
    /// wrong in a sentence (and PowerShell stays the fallback).
    static func run(stage: @escaping (Stage) -> Void, done: @escaping (String?) -> Void) {
        guard !running else { return }
        running = true
        let finish: (String?) -> Void = { problem in
            running = false
            done(problem)
        }
        let signIn = {
            stage(.signingIn)
            SignInRun.run { result in
                switch result {
                case .success(let token):
                    // One tiny request with it first: a sign-in Claude refuses is never kept or
                    // called connected (a misread token once was).
                    stage(.checking)
                    accepts(token) { accepted in
                        guard accepted else {
                            trace("Connect: Claude refused the new sign-in (\(token.count) characters); not kept.")
                            return finish("Claude didn't accept that sign-in. Try again, or sign in in a window instead.")
                        }
                        // Over whatever was saved, a refused sign-in too: no Remove first.
                        guard NaviApp.keepSignIn(token) else {
                            trace("Connect: Credential Manager wouldn't save the token.")
                            return finish("Windows wouldn't save the sign-in in Credential Manager. Try again.")
                        }
                        trace("Connect: signed in with Navi's own token.")
                        finish(nil)
                    }
                case .failure(.timedOut):
                    finish("The sign-in wasn't approved in time. Try again when you're ready.")
                case .failure(.notInstalled):
                    finish("Claude Code didn't install properly. Try again, or install it from PowerShell.")
                case .failure(.noToken(let tail)):
                    trace("Connect: no token from setup-token: \(tail)")
                    finish("The sign-in didn't finish. If your browser said you need a Claude plan, Pro or above works.")
                }
            }
        }
        if ClaudeAccess.executable() != nil { return signIn() }
        stage(.installing)
        install { problem in
            if let problem { return finish(problem) }
            signIn()
        }
    }

    /// Asks Claude one tiny question with a new sign-in. `done` gets false only when Claude
    /// refused it; no answer for another reason (offline, slow) isn't held against it.
    static func accepts(_ token: String, done: @escaping (Bool) -> Void) {
        guard let exe = ClaudeAccess.executable() else { return done(true) }
        let launch = ClaudeAccess.launch(exe, ["-p", "Reply with just the word ok.", "--model", "haiku"])
        let p = Process()
        p.executableURL = URL(fileURLWithPath: launch.executable)
        p.arguments = launch.arguments
        var env = ClaudeAccess.environment(for: exe)
        env["CLAUDE_CODE_OAUTH_TOKEN"] = token
        p.environment = env
        p.currentDirectoryURL = URL(fileURLWithPath: NSTemporaryDirectory())
        p.standardInput = FileHandle.nullDevice
        let out = Pipe()
        p.standardOutput = out
        p.standardError = out
        final class Box: @unchecked Sendable { var data = Data(); var answered = false; let lock = NSLock() }
        let box = Box()
        out.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            box.lock.lock(); box.data.append(d); box.lock.unlock()
        }
        func answer(_ accepted: Bool) {
            box.lock.lock(); let first = !box.answered; box.answered = true; box.lock.unlock()
            if first { DispatchQueue.main.async { done(accepted) } }
        }
        p.terminationHandler = { proc in
            out.fileHandleForReading.readabilityHandler = nil
            box.lock.lock()
            let text = String(decoding: box.data, as: UTF8.self)
            box.lock.unlock()
            let accepted = Self.accepted(exit: proc.terminationStatus, output: text)
            trace("Connect: checked the new sign-in with Claude (exit \(proc.terminationStatus)): \(accepted ? "accepted" : "refused"); \(Redact.secrets(in: String(text.suffix(160))))")
            answer(accepted)
        }
        do { try p.run() } catch { return answer(true) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60) {
            if p.isRunning { p.terminate() }
            answer(true)
        }
    }

    /// Whether `claude -p`'s ending shows Claude accepted the sign-in it ran with: refused only
    /// when it failed saying so.
    static func accepted(exit: Int32, output: String) -> Bool {
        guard exit != 0 else { return true }
        switch ConnectionProblem(cliText: output) {
        case .signInExpired?, .ownSignInRejected?, .notSignedIn?: return false
        default: return true
        }
    }

    /// Whether a downloaded script is Anthropic's installer: from claude.ai over https,
    /// small, and the script that fetches from Anthropic's own release server.
    static func isInstaller(_ data: Data, from url: URL?) -> Bool {
        guard url?.scheme == "https", let host = url?.host, host == "claude.ai" || host.hasSuffix(".claude.ai"),
              data.count < 512 * 1024 else { return false }
        let text = String(decoding: data, as: UTF8.self)
        return text.contains("https://downloads.claude.ai/claude-code-releases") && text.contains("Get-FileHash")
    }

    /// Runs Anthropic's installer with no window. `home` stands in for the user's profile
    /// (the self-check installs into a throwaway one).
    static func install(home: String? = nil, done: @escaping (String?) -> Void) {
        let profile = home ?? (ProcessInfo.processInfo.environment["USERPROFILE"] ?? NSHomeDirectory())
        let script = NSTemporaryDirectory() + "navi-claude-install-\(UUID().uuidString).ps1"
        var request = URLRequest(url: installer, timeoutInterval: 30)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        trace("Connect: fetching Claude Code's installer from claude.ai.")
        URLSession.shared.dataTask(with: request) { data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard error == nil, status == 200, let data, isInstaller(data, from: response?.url) else {
                trace("Connect: couldn't fetch the installer (status \(status), \(error?.localizedDescription ?? "not the installer")).")
                return DispatchQueue.main.async { done("Couldn't reach claude.ai to download Claude Code. Check your internet and try again.") }
            }
            guard FileManager.default.createFile(atPath: script, contents: data) else {
                return DispatchQueue.main.async { done("Couldn't save the installer. Try again.") }
            }
            let p = Process()
            p.executableURL = URL(fileURLWithPath: (ProcessInfo.processInfo.environment["SystemRoot"] ?? #"C:\Windows"#)
                                  + #"\System32\WindowsPowerShell\v1.0\powershell.exe"#)
            p.arguments = ["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script]
            var env = ProcessInfo.processInfo.environment
            env.removeValue(forKey: "ANTHROPIC_API_KEY")
            if home != nil { env["USERPROFILE"] = profile; env["HOME"] = profile }
            p.environment = env
            p.currentDirectoryURL = URL(fileURLWithPath: profile)
            p.standardInput = FileHandle.nullDevice
            let out = Pipe()
            p.standardOutput = out
            p.standardError = out
            final class Box: @unchecked Sendable { var data = Data(); let lock = NSLock() }
            let box = Box()
            out.fileHandleForReading.readabilityHandler = { h in
                let d = h.availableData
                box.lock.lock(); box.data.append(d); box.lock.unlock()
            }
            let timeout = DispatchWorkItem { if p.isRunning { p.terminate() } }
            p.terminationHandler = { proc in
                timeout.cancel()
                out.fileHandleForReading.readabilityHandler = nil
                try? FileManager.default.removeItem(atPath: script)
                box.lock.lock()
                let tail = String(String(decoding: box.data, as: UTF8.self).suffix(400))
                box.lock.unlock()
                trace("Connect: installer finished (exit \(proc.terminationStatus)): \(Redact.secrets(in: SignIn.clean(tail)))")
                let installed = FileManager.default.fileExists(atPath: profile + #"\.local\bin\claude.exe"#)
                DispatchQueue.main.async {
                    if proc.terminationStatus == 0, installed { return done(nil) }
                    if tail.contains("not available in your region") || tail.contains("supported-countries") {
                        return done("Claude Code isn't available in your region yet.")
                    }
                    if tail.contains("32-bit") { return done("Claude Code needs 64-bit Windows.") }
                    done("Claude Code didn't install. Try again, or install it from PowerShell.")
                }
            }
            // No window: Foundation's Process starts console programs without one here.
            do { try p.run() } catch {
                return DispatchQueue.main.async { done("Couldn't start the installer. Try again.") }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 300, execute: timeout)
            trace("Connect: installing Claude Code into \(home == nil ? "%USERPROFILE%" : "a test folder")\\.local.")
        }.resume()
    }
}

/// `claude setup-token` in a pseudo-console, waiting up to five minutes for the user to
/// approve it in their browser (the Windows twin of the Mac's SignIn.run).
enum SignInRun {
    static func run(completion: @escaping (Result<String, SignIn.Failure>) -> Void) {
        guard let exe = ClaudeAccess.executable() else { return completion(.failure(.notInstalled)) }
        let launch = ClaudeAccess.launch(exe, ["setup-token"])
        let line = ([launch.executable] + launch.arguments).map(quote).joined(separator: " ")
        var env = ClaudeAccess.environment(for: exe)
        env.removeValue(forKey: "CLAUDE_CODE_OAUTH_TOKEN")   // a fresh one, not the old
        env["COLUMNS"] = "1000"                              // keep the token on one line
        let block = env.sorted { $0.key.uppercased() < $1.key.uppercased() }.map { "\($0.key)=\($0.value)" }.joined(separator: "\0") + "\0\0"
        trace("Sign-in: starting claude setup-token (the browser will ask the user to approve).")
        capture(line, environment: block, timeout: 300, completion: completion)
    }

    /// Runs a command line in a 1000-column pseudo-console until its output holds a token,
    /// it ends, or `timeout` passes. Never keeps or logs the raw output.
    static func capture(_ line: String, environment block: String?, timeout: TimeInterval,
                        completion: @escaping (Result<String, SignIn.Failure>) -> Void) {
        let dir = NSTemporaryDirectory()
        let started: UnsafeMutableRawPointer? = block.map { b in nw_pty_start(Array(line.utf16) + [0], Array(b.utf16), Array(dir.utf16) + [0], 1000) }
            ?? nw_pty_start(Array(line.utf16) + [0], nil, Array(dir.utf16) + [0], 1000)
        guard let pty = started else { return completion(.failure(.notInstalled)) }
        let handle = UInt(bitPattern: pty)
        DispatchQueue.global().async {
            guard let pty = UnsafeMutableRawPointer(bitPattern: handle) else { return }
            var text = Data()
            var buffer = [UInt8](repeating: 0, count: 8192)
            let deadline = Date().addingTimeInterval(timeout)
            var result: Result<String, SignIn.Failure>?
            // The console passes output on a moment after the program prints it, even after it ends.
            var endedAt: Date?
            while result == nil {
                let n = nw_pty_read(pty, &buffer, Int32(buffer.count))
                if n > 0 { text.append(contentsOf: buffer[0..<Int(n)]) }
                let now = String(decoding: text, as: UTF8.self)
                if let token = SignIn.token(in: now) { result = .success(token); break }
                if n < 0, endedAt == nil { endedAt = Date() }
                if let ended = endedAt, Date().timeIntervalSince(ended) > 1 {   // it ended without one
                    result = .failure(.noToken(SignIn.redacted(now)))
                    break
                }
                if Date() > deadline { result = .failure(.timedOut); break }
                if n <= 0 { Thread.sleep(forTimeInterval: 0.05) }
            }
            // Never keep or log the raw output: it can hold a token.
            nw_pty_stop(pty)
            let r = result!
            DispatchQueue.main.async { completion(r) }
        }
    }

    /// One argument for a Windows command line.
    static func quote(_ s: String) -> String {
        guard s.isEmpty || s.contains(where: { " \t\"".contains($0) }) else { return s }
        return "\"" + s.replacingOccurrences(of: "\"", with: "\\\"") + "\""
    }
}

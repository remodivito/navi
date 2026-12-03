import Foundation

/// Finds Google's `agy` and asks it, read-only, how it stands. Never signs in for the
/// user, and never reads Antigravity's own files or credentials.
enum AntigravityProbe {
    enum Found: Equatable {
        case missing
        /// Installed; nothing asked of Google.
        case installed(version: String)
        /// `agy models` answered: signed in, with the models this plan has.
        case ready(version: String, models: [Antigravity.Model])
        case problem(ConnectionProblem, version: String)
    }

    /// `agy --version` only: local, instant, and nothing leaves the Mac.
    static func local() async -> Found {
        guard let exe = Antigravity.executable() else { return .missing }
        guard let v = await run(exe, ["--version"], timeout: 5), v.status == 0 else { return .installed(version: "") }
        return .installed(version: v.out.split(whereSeparator: \.isNewline).first.map { $0.trimmingCharacters(in: .whitespaces) } ?? "")
    }

    /// `agy models`: uses no plan quota, and fails as a signed-out `agy` would on a real ask.
    static func signIn() async -> Found {
        guard case .installed(let version) = await local(), let exe = Antigravity.executable() else { return .missing }
        guard let r = await run(exe, ["models"], timeout: 20) else {
            return .problem(.other("Antigravity didn't answer. Check that agy works in Terminal."), version: version)
        }
        let models = Antigravity.models(from: r.out)
        if r.status == 0, !models.isEmpty { return .ready(version: version, models: models) }
        switch Antigravity.failure(r.err.isEmpty ? r.out : r.err) {
        case .signedOut: return .problem(.antigravitySignIn, version: version)
        case .limit: return .problem(.antigravityLimit, version: version)
        default:
            let said = Redact.secrets(in: (r.err.isEmpty ? r.out : r.err)).trimmingCharacters(in: .whitespacesAndNewlines)
            return .problem(.other("Antigravity said: " + (said.isEmpty ? "nothing (exit \(r.status))" : String(said.suffix(200)))), version: version)
        }
    }

    /// Runs `agy` off the main thread in Navi's own folder; nil if it couldn't start or ran out of time.
    private static func run(_ exe: String, _ args: [String], timeout: TimeInterval) async -> (status: Int32, out: String, err: String)? {
        await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .utility).async {
                let p = Process()
                p.executableURL = URL(fileURLWithPath: exe)
                p.arguments = args
                var env = ProcessInfo.processInfo.environment
                env["PATH"] = (exe as NSString).deletingLastPathComponent + ":" + (env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin")
                p.environment = env
                p.currentDirectoryURL = FileManager.default.temporaryDirectory
                let out = Pipe(), err = Pipe()
                p.standardOutput = out
                p.standardError = err
                p.standardInput = FileHandle.nullDevice
                do { try p.run() } catch { cont.resume(returning: nil); return }
                let kill = DispatchWorkItem {
                    guard p.isRunning else { return }
                    p.terminate()
                    DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                        if p.isRunning { Darwin.kill(p.processIdentifier, SIGKILL) }
                    }
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + timeout, execute: kill)
                // stderr is read on its own queue, so a chatty one can't fill its pipe and stall the other.
                var errData = Data()
                let group = DispatchGroup()
                group.enter()
                DispatchQueue.global(qos: .utility).async { errData = err.fileHandleForReading.readDataToEndOfFile(); group.leave() }
                let data = out.fileHandleForReading.readDataToEndOfFile()
                group.wait()
                p.waitUntilExit()
                kill.cancel()
                guard p.terminationReason == .exit else { cont.resume(returning: nil); return }
                cont.resume(returning: (p.terminationStatus, String(decoding: data, as: UTF8.self), String(decoding: errData, as: UTF8.self)))
            }
        }
    }
}

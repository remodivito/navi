import Foundation

/// Answers through Google's Antigravity CLI on the user's Google AI plan. Like the Claude
/// Code backend it keeps one `agy` process per conversation and feeds it turns over
/// stream-json (a process takes two or three seconds to start), with a spare started
/// beside it so a fresh conversation never waits. Unlike it, a screenshot can't travel in
/// the turn: it is written into `agy`'s working folder, named in the text, read by the
/// agent's one tool, and deleted when the turn ends. All state lives on the main queue.
public final class AntigravityBackend: ChatBackend {
    public init() {}
    public static let staleAfter: TimeInterval = 15 * 60

    /// One `agy` process and its pipes.
    private final class Slot {
        let process: Process
        let stdin: FileHandle
        let args: [String]
        let spawnedAt = Date()
        var buffer = Data()
        var stderrBytes = Data()
        var stderrTail: String { String(decoding: stderrBytes, as: UTF8.self) }
        var hasHistory = false
        /// agy's ID for this process's conversation, from its first line.
        var conversation: String?
        /// The session's running token totals after its last turn.
        var totals: Antigravity.Outcome?
        var exitStatus: Int32?
        var outClosed = false, errClosed = false, ended = false
        init(process: Process, stdin: FileHandle, args: [String]) {
            (self.process, self.stdin, self.args) = (process, stdin, args)
        }
    }

    private var active: Slot?
    private var spare: Slot?
    private var lastUsed = Date.distantPast
    private var staleTimer: Timer?
    private var shutDown = false

    private var continuation: CheckedContinuation<String, Error>?
    private var streamed = ""
    private var onText: ((String) -> Void)?
    /// This turn's screenshot files, deleted when it ends.
    private var turnFiles: [URL] = []
    private var turns = 0

    public private(set) var lastStats: TurnStats?
    private var turnAt = Date.distantPast
    private var firstTextAt: Date?
    private var firstTagAt: Date?

    /// `agy`'s working folder: in the temporary directory, outside every folder its agent is
    /// refused (see `Antigravity.offLimits`), holding only the agent file and a turn's screenshots.
    public static var folder: URL { FileManager.default.temporaryDirectory.appendingPathComponent("navi-antigravity", isDirectory: true) }

    public var hasHistory: Bool { active?.hasHistory == true }
    public var holdsHistory: Bool { hasHistory && Date().timeIntervalSince(lastUsed) <= Self.staleAfter }

    private static var home: String { FileManager.default.homeDirectoryForCurrentUser.path }
    private static func arguments() -> [String] {
        Antigravity.arguments(model: Settings.shared.antigravityModel, home: home)
    }

    /// Start the process ahead of time so the first ask is quick. Nothing is sent to Google
    /// until a turn is.
    public func prewarm() {
        shutDown = false
        if active?.process.isRunning != true { active = try? spawn() }
    }

    public func reset() {
        shutDown = false
        let stale = active.map { $0.args != Self.arguments() } ?? false
        guard stale || continuation != nil || active?.hasHistory == true || active?.process.isRunning != true else { return }
        stop(error: continuation != nil ? CancellationError() : nil)
        if let s = spare, s.process.isRunning, s.args == Self.arguments() {
            spare = nil
            active = s
        } else {
            discardSpare()
            prewarm()
        }
    }

    /// Stops both processes for good (the app quitting, or another connection chosen).
    public func shutdown() {
        shutDown = true
        staleTimer?.invalidate()
        stop(error: continuation != nil ? CancellationError() : nil)
        discardSpare()
        Self.clearScreenshots()
        sweepSoon()
    }

    // MARK: Nothing kept

    /// agy saves each conversation (the screenshots it read included) in its own history.
    /// Navi's are deleted from it, by agy's own `conversations clean <id>`, once their process
    /// has gone. Only IDs that Navi's own processes reported are ever named. One that couldn't
    /// be deleted (the app quit first) stays listed in Settings and goes at the next start.
    private static let sweeping = DispatchQueue(label: "navi.antigravity.sweep", qos: .utility)

    private func sweepSoon() {
        // A moment for a process just told to stop to be gone. Which conversations are still
        // open is read then, not now: a process only says its ID a couple of seconds after it starts.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            let live = [self?.active?.conversation, self?.spare?.conversation].compactMap { $0 }
            let starting = (self?.active != nil && self?.active?.conversation == nil) || (self?.spare != nil && self?.spare?.conversation == nil)
            // One still starting hasn't said its ID yet: wait for the next sweep rather than guess.
            guard !starting else { return }
            Self.sweeping.async { Self.sweep(keeping: live) }
        }
    }

    /// Runs agy for the sweep; nil if it couldn't start.
    private static func agy(_ exe: String, _ args: [String]) -> (status: Int32, out: String)? {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        p.arguments = args
        p.currentDirectoryURL = folder
        let out = Pipe()
        p.standardInput = FileHandle.nullDevice
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        do { try p.run() } catch { return nil }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (p.terminationStatus, String(decoding: data, as: UTF8.self))
    }

    /// Deletes Navi's finished conversations from agy's history; returns how many went.
    @discardableResult
    public static func sweep(keeping live: [String] = []) -> Int {
        let ids = Settings.shared.antigravityConversations.filter { !live.contains($0) && Antigravity.isConversationID($0) }
        guard !ids.isEmpty, let exe = Antigravity.executable() else { return 0 }
        let args = Antigravity.cleanArguments(ids)
        // Never the command without an ID: on its own it would be agy's "clean everything that matches".
        guard args.count > 3 else { return 0 }
        guard let cleaned = agy(exe, args), cleaned.status == 0,
              // agy's word isn't taken for it (it skips one still open and still exits 0): its own
              // list says which are really gone, and only those leave Navi's.
              let listed = agy(exe, ["conversations", "list", "--limit", "0"]), listed.status == 0 else {
            trace("Antigravity: agy couldn't clear \(ids.count) finished conversation\(ids.count == 1 ? "" : "s"); they stay listed for next time.")
            return 0
        }
        let gone = Antigravity.gone(ids, from: listed.out)
        DispatchQueue.main.async {
            Settings.shared.antigravityConversations = Settings.shared.antigravityConversations.filter { !gone.contains($0) }
        }
        trace("Antigravity: cleared \(gone.count) of \(ids.count) finished conversation\(ids.count == 1 ? "" : "s") from agy's history.")
        return gone.count
    }

    public func send(_ content: [[String: Any]], onText: @escaping (String) -> Void) async throws -> String {
        if hasHistory, Date().timeIntervalSince(lastUsed) > Self.staleAfter { reset() }
        // A waiting process was started with the model chosen then. If that has changed since
        // and nothing has been said to it, a fresh one answers, on the model chosen now
        // (2026-12-01: a first question ran on another model than the one Settings showed).
        if let a = active, !a.hasHistory, a.args != Self.arguments() { reset() }
        shutDown = false
        if active?.process.isRunning != true { active = try spawn() }
        if continuation != nil {
            // A newer request replaces one still running: there's no interrupt over stdin.
            finish(.failure(CancellationError()))
            reset()
            if active?.process.isRunning != true { active = try spawn() }
        }
        guard continuation == nil, var slot = active else { throw AntigravityError.failed("a turn is already running") }
        lastUsed = Date()
        staleTimer?.invalidate()

        turns += 1
        let turn = Antigravity.turn(content, id: "\(Int(Date().timeIntervalSince1970))-\(turns)")
        var written: [URL] = []
        for image in turn.images {
            let url = Self.folder.appendingPathComponent(image.name)
            try image.data.write(to: url, options: .atomic)
            written.append(url)
        }
        var data = try JSONSerialization.data(withJSONObject: Antigravity.line(turn.text))
        data.append(0x0A)
        if !CLIBackend.deliver(data, to: slot.stdin) {
            Self.kill(slot)
            if active === slot { active = nil }
            slot = try spawn()
            active = slot
            guard CLIBackend.deliver(data, to: slot.stdin) else {
                written.forEach { try? FileManager.default.removeItem(at: $0) }
                throw AntigravityError.failed("couldn't reach agy")
            }
        }
        slot.hasHistory = true

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                self.continuation = cont
                self.streamed = ""
                self.onText = onText
                self.turnFiles = written
                self.turnAt = Date()
                self.firstTextAt = nil
                self.firstTagAt = nil
                self.lastStats = nil
                NotificationCenter.default.post(name: .naviWaiting, object: Shell.Waiting.sent)
                let model = slot.args.firstIndex(of: "--model").map { slot.args[$0 + 1] } ?? "Antigravity's default"
                trace("Antigravity: turn sent with \(written.count) screenshot\(written.count == 1 ? "" : "s") to \(model); "
                      + "process up for \(Timing.ms(slot.spawnedAt, self.turnAt)).")
            }
        } onCancel: {
            DispatchQueue.main.async {
                self.finish(.failure(CancellationError()))
                if !self.shutDown { self.reset() } else { self.stop() }
            }
        }
    }

    private func armStaleTimer() {
        staleTimer?.invalidate()
        staleTimer = Timer.scheduledTimer(withTimeInterval: Self.staleAfter, repeats: false) { [weak self] _ in
            guard let self, self.continuation == nil, self.hasHistory, !self.shutDown else { return }
            self.reset()
        }
    }

    /// The working folder with Navi's agent in it, made (or brought up to date) before each start.
    static func prepareFolder() throws {
        let fm = FileManager.default
        let file = folder.appendingPathComponent(Antigravity.agentPath)
        try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        // No web search here: the agent's one tool reads files.
        let text = Antigravity.agentFile(system: Prompt.system(for: .current, tools: [.errands]))
        if (try? String(contentsOf: file, encoding: .utf8)) != text {
            try text.write(to: file, atomically: true, encoding: .utf8)
        }
    }

    /// Screenshots a turn left behind (a crash, a kill): nothing of the screen stays on disk.
    static func clearScreenshots() {
        let fm = FileManager.default
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where name.hasPrefix("screen-") {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
    }

    private func spawn() throws -> Slot {
        guard let exe = Antigravity.executable() else { throw AntigravityError.notInstalled }
        try Self.prepareFolder()
        if active == nil, spare == nil, continuation == nil {
            Self.clearScreenshots()
            sweepSoon()   // anything a quit or a crash left in agy's history
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: exe)
        let args = Self.arguments()
        p.arguments = args
        p.currentDirectoryURL = Self.folder
        var env = ProcessInfo.processInfo.environment
        let bin = URL(fileURLWithPath: exe).deletingLastPathComponent().path
        env["PATH"] = bin + ":" + (env["PATH"] ?? "/usr/bin:/bin")
        p.environment = env

        let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
        p.standardInput = inPipe
        p.standardOutput = outPipe
        p.standardError = errPipe
        let slot = Slot(process: p, stdin: inPipe.fileHandleForWriting, args: args)

        // As with Claude Code: each pipe reads itself to its end, and the exit is dealt with
        // once both have closed, so a process that says why and exits at once isn't lost.
        outPipe.fileHandleForReading.readabilityHandler = { [weak self, weak slot] h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil }
            DispatchQueue.main.async {
                guard let self, let slot else { return }
                if chunk.isEmpty { slot.outClosed = true; self.ended(slot) } else { self.consume(chunk, from: slot) }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { [weak self, weak slot] h in
            let chunk = h.availableData
            if chunk.isEmpty { h.readabilityHandler = nil }
            DispatchQueue.main.async {
                guard let self, let slot else { return }
                if chunk.isEmpty { slot.errClosed = true; self.ended(slot) } else { slot.stderrBytes = (slot.stderrBytes + chunk).suffix(2000) }
            }
        }
        p.terminationHandler = { [weak self, weak slot] proc in
            DispatchQueue.main.async {
                guard let self, let slot else { return }
                slot.exitStatus = proc.terminationStatus
                self.ended(slot)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self, weak slot] in
                    guard let self, let slot else { return }
                    slot.outClosed = true
                    slot.errClosed = true
                    self.ended(slot)
                }
            }
        }
        try p.run()
        return slot
    }

    private func ended(_ slot: Slot) {
        guard let status = slot.exitStatus, slot.outClosed, slot.errClosed, !slot.ended else { return }
        slot.ended = true
        if spare === slot { spare = nil; sweepSoon(); return }
        guard active === slot else { return }
        active = nil
        sweepSoon()
        let lived = Date().timeIntervalSince(slot.spawnedAt)
        let words = Redact.secrets(in: slot.stderrTail)
        trace("Antigravity: agy exited (\(status)) after \(Int(lived)) s.")
        let failure = Antigravity.failure(words)
        if case .failed = failure { finish(.failure(AntigravityError.exited(words.isEmpty ? "exit \(status)" : words))) }
        else { finish(.failure(failure)) }
        if lived > 10, !shutDown { reset() }
    }

    private func spawnSpare() {
        guard !shutDown, active?.hasHistory == true, spare?.process.isRunning != true else { return }
        spare = try? spawn()
    }

    private static func kill(_ slot: Slot) {
        (slot.process.standardOutput as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        (slot.process.standardError as? Pipe)?.fileHandleForReading.readabilityHandler = nil
        slot.process.terminationHandler = nil
        if slot.process.isRunning { slot.process.terminate() }
        try? slot.stdin.close()
    }

    private func discardSpare() {
        if let s = spare { Self.kill(s) }
        spare = nil
    }

    private func stop(error: Error? = nil) {
        if let a = active { Self.kill(a) }
        let had = active != nil
        active = nil
        if had, !shutDown { sweepSoon() }
        staleTimer?.invalidate()
        if let error { finish(.failure(error)) }
    }

    private func consume(_ chunk: Data, from slot: Slot) {
        slot.buffer.append(chunk)
        while let nl = slot.buffer.firstIndex(of: 0x0A) {
            let line = slot.buffer[slot.buffer.startIndex..<nl]
            slot.buffer = Data(slot.buffer[slot.buffer.index(after: nl)...])
            guard let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            let event = Antigravity.event(obj)
            // The spare's first line matters too (its conversation's ID, to delete later); nothing else of it does.
            if case .ready = event {} else if slot !== active { continue }
            handle(event, from: slot)
        }
    }

    private func handle(_ event: Antigravity.Event, from slot: Slot) {
        switch event {
        case .ignore:
            break
        case .ready(let conversation, let agent, let model, let mode):
            if let conversation {
                slot.conversation = conversation
                if !Settings.shared.antigravityConversations.contains(conversation) { Settings.shared.antigravityConversations.append(conversation) }
            }
            trace("Antigravity: agy ready in \(Timing.ms(slot.spawnedAt, Date())) (agent \(agent ?? "-"), model \(model ?? "its default"), \(mode ?? "-")).")
        case .text(let t):
            guard continuation != nil else { return }
            streamed += t
            let now = Date()
            if firstTextAt == nil { firstTextAt = now }
            if firstTagAt == nil, !TagParser.parse(streamed).annotations.isEmpty { firstTagAt = now }
            onText?(streamed)
        case .looking:
            break
        case .tool(let name):
            trace("Antigravity tool: \(name)")
        case .result(let outcome):
            guard continuation != nil else { return }
            var stats = Antigravity.stats(outcome, since: slot.totals)
            slot.totals = outcome
            stats.firstText = firstTextAt.map { $0.timeIntervalSince(turnAt) }
            stats.firstTag = firstTagAt.map { $0.timeIntervalSince(turnAt) }
            stats.total = Date().timeIntervalSince(turnAt)
            lastStats = stats
            switch Antigravity.result(outcome, streamed: streamed, stderr: Redact.secrets(in: slot.stderrTail)) {
            case .success(let text): finish(.success(text))
            case .failure(let error): finish(.failure(error))
            }
        }
    }

    private func finish(_ result: Result<String, Error>) {
        guard let cont = continuation else { return }
        ClaudeAccess.report(result.map { _ in () }, .antigravity)
        continuation = nil
        onText = nil
        // The screenshots have been read (or never will be): nothing of the screen stays on disk.
        turnFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        turnFiles = []
        if active != nil {
            armStaleTimer()
            DispatchQueue.main.async { self.spawnSpare() }
        }
        cont.resume(with: result)
    }
}

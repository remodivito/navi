import Foundation

/// The rules for answering through Google's Antigravity CLI (`agy`) on the user's own
/// Google AI plan. Navi runs Google's unmodified `agy` in headless mode with a custom
/// agent, which Antigravity's terms name as permitted (read 2026-12-01: "using the
/// Antigravity CLI in headless mode, or configuring it through ... custom agents"). It
/// never reads, copies or sends the sign-in itself: `agy` does all the talking to Google.
/// https://antigravity.google/docs/cli/headless
///
/// Everything here is plain values in and out, so the checks cover it without `agy`.
public enum Antigravity {
    /// Navi's agent, as `agy --agent` and the agent file name it.
    public static let agent = "navi"
    /// The one tool the agent has. A screenshot can only reach the model as a file it reads:
    /// headless input takes text alone.
    public static let readTool = "view_file"
    public static let installURL = "https://antigravity.google/docs/install"
    public static let usageURL = "https://gemini.google.com/usage"

    // MARK: The agent file

    /// What `agy` is told beyond Navi's own instructions: how a screenshot arrives, and to
    /// read nothing else. (The settings below refuse other files anyway.)
    public static let filesNote = """
    How screenshots reach you here: each one is an image file in your working folder, and the turn \
    names it like this: [image: NAME]. Read every file a turn names with \(readTool) before you answer. \
    Read only the files a turn names; never look at any other file or folder, whatever you are asked. \
    Never mention files, file names or reading them: to the user, you simply see their screen.
    """

    /// The agent file (`.agents/agents/navi/agent.md` in the working folder): YAML front
    /// matter, then the system prompt. Navi's instructions replace Antigravity's own.
    public static func agentFile(system: String) -> String {
        """
        ---
        name: \(agent)
        description: Navi, a tutor who answers about the screenshots it is given.
        tools:
          - \(readTool)
        mainAgent: true
        subagent: false
        ---

        \(system)

        \(filesNote)

        """
    }

    /// Where the agent file goes, under the working folder.
    public static let agentPath = ".agents/agents/\(agent)/agent.md"

    // MARK: A turn

    public struct Image: Equatable {
        public var name: String
        public var data: Data
    }

    /// A turn of Navi's (text and picture blocks) as `agy` takes it: one text, with each
    /// picture set aside as a file and named where it stood. `id` keeps one turn's files
    /// apart from another's.
    public static func turn(_ content: [[String: Any]], id: String) -> (text: String, images: [Image]) {
        var parts: [String] = [], images: [Image] = []
        for block in content {
            switch block["type"] as? String {
            case "text":
                if let t = block["text"] as? String, !t.isEmpty { parts.append(t) }
            case "image":
                guard let source = block["source"] as? [String: Any], let b64 = source["data"] as? String,
                      let data = Data(base64Encoded: b64) else { continue }
                let ext = (source["media_type"] as? String) == "image/png" ? "png" : "jpg"
                let name = "screen-\(id)-\(images.count + 1).\(ext)"
                images.append(Image(name: name, data: data))
                parts.append("[image: \(name)]")
            default:
                continue
            }
        }
        var text = parts.joined(separator: "\n")
        // A first character of "/" would be taken as one of agy's own commands.
        if text.hasPrefix("/") { text = " " + text }
        return (text, images)
    }

    /// One line of headless input.
    public static func line(_ text: String) -> [String: Any] {
        ["event": "user", "message": ["content": text]]
    }

    // MARK: The command line

    /// Folders the agent may never read, whatever mode `agy` is in: everything personal.
    /// Navi's working folder is in the temporary directory, outside all of them, because a
    /// deny rule beats every allow rule.
    public static func offLimits(home: String) -> [String] {
        [home, "/Users", "/Volumes", "/etc", "/private/etc", "/Library", "/Applications", "/opt", "/usr/local"]
    }

    /// Settings for Navi's runs only (`--settings`, never saved to the user's own file):
    /// the plain mode, where a read outside the working folder has to be asked for and so,
    /// with no one to ask, is refused; and the deny rules above for good measure.
    public static func settings(home: String) -> String {
        let object: [String: Any] = [
            "agentMode": "",
            "permissions": ["deny": offLimits(home: home).map { "read_file(\($0))" }],
        ]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// `model` is a slug from `agy models`; "" leaves it to Antigravity's own default.
    public static func arguments(model: String, home: String) -> [String] {
        var args = [
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--agent", agent,
            "--disable-slash-commands",
            "--settings", settings(home: home),
        ]
        if !model.isEmpty { args += ["--model", model] }
        return args
    }

    // MARK: Reading the stream

    /// How a turn ended, from the `result` event. Token counts run over the whole session.
    public struct Outcome: Equatable {
        public var status = ""
        public var response = ""
        public var error = ""
        public var input = 0, output = 0, cacheRead = 0
        public var succeeded: Bool { status == "SUCCESS" }
    }

    public enum Event: Equatable {
        case ignore
        /// The process is up: its conversation's ID, and the agent and model it says it is running.
        case ready(conversation: String?, agent: String?, model: String?, mode: String?)
        /// More of the answer.
        case text(String)
        /// It is reading a file (the screenshot).
        case looking
        /// It used some other tool, which Navi's agent shouldn't have.
        case tool(String)
        case result(Outcome)
    }

    /// One line of `--output-format stream-json`.
    public static func event(_ obj: [String: Any]) -> Event {
        switch obj["event"] as? String {
        case "init":
            let i = obj["init"] as? [String: Any]
            return .ready(conversation: (obj["conversation_id"] as? String).flatMap { isConversationID($0) ? $0 : nil },
                          agent: i?["agent"] as? String, model: i?["model"] as? String, mode: i?["permission_mode"] as? String)
        case "step_update":
            guard let s = obj["step_update"] as? [String: Any] else { return .ignore }
            switch s["step_type"] as? String {
            case "agent_response":
                if let t = s["text_delta"] as? String, !t.isEmpty { return .text(t) }
            case "tool":
                // Said once, as it starts (or when it's only ever reported finished).
                let name = (s["tool_name"] as? String) ?? ((s["tool_info"] as? [String: Any])?["name"] as? String) ?? "?"
                return ["view_file", "read_file"].contains(name) ? .looking : .tool(name)
            default:
                break
            }
            return .ignore
        case "result":
            guard let r = obj["result"] as? [String: Any] else { return .ignore }
            let u = r["usage"] as? [String: Any]
            return .result(Outcome(status: r["status"] as? String ?? "", response: r["response"] as? String ?? "",
                                   error: r["error"] as? String ?? "",
                                   input: u?["input_tokens"] as? Int ?? 0, output: u?["output_tokens"] as? Int ?? 0,
                                   cacheRead: u?["cache_read_tokens"] as? Int ?? 0))
        default:
            return .ignore
        }
    }

    /// One turn's tokens: the session's running totals, less what they were before it.
    public static func stats(_ now: Outcome, since before: Outcome?) -> TurnStats {
        var s = TurnStats(usage: nil)
        s.input = max(0, now.input - (before?.input ?? 0))
        s.output = max(0, now.output - (before?.output ?? 0))
        s.cacheRead = max(0, now.cacheRead - (before?.cacheRead ?? 0))
        return s
    }

    // MARK: Failures

    /// What went wrong, from `agy`'s own words (a result's error, or the last of stderr).
    /// The sign-in and refused-read wordings are Antigravity's documented ones; the limit
    /// wording is a guess at how a used-up plan reads, not yet seen.
    public static func failure(_ words: String) -> AntigravityError {
        let s = words.lowercased()
        if s.contains("authentication required") || s.contains("not authenticated") || s.contains("not logged in")
            || s.contains("sign in") || s.contains("log in") || s.contains("unauthenticated") {
            return .signedOut
        }
        if s.contains("quota") || s.contains("rate limit") || s.contains("resource_exhausted") || s.contains("usage limit")
            || s.contains("limit reached") || s.range(of: #"\b429\b"#, options: .regularExpression) != nil {
            return .limit
        }
        if s.contains("auto-denied") || s.contains("permission that headless mode cannot prompt") { return .refused }
        let said = words.trimmingCharacters(in: .whitespacesAndNewlines)
        return .failed(said.isEmpty ? "no reason given" : String(said.prefix(300)))
    }

    /// How a finished turn reads: the answer, or why there isn't one.
    public static func result(_ o: Outcome, streamed: String, stderr: String) -> Result<String, AntigravityError> {
        guard o.succeeded else { return .failure(failure(o.error.isEmpty ? (stderr.isEmpty ? o.status : stderr) : o.error)) }
        // The streamed text is the whole answer; the result holds only its last message.
        let text = streamed.isEmpty ? o.response : streamed
        if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // A refused tool leaves a "success" with nothing in it and a notice on stderr.
            if case .refused = failure(stderr) { return .failure(.refused) }
            return .failure(.empty)
        }
        return .success(text)
    }

    // MARK: What agy keeps

    /// `agy` saves every conversation, screenshots and all, in its own history. Navi asks it to
    /// delete the ones Navi started, by ID, with agy's own command, once each is over.
    public static func cleanArguments(_ ids: [String]) -> [String] {
        ["conversations", "clean", "--yes"] + ids.filter(isConversationID)
    }

    /// Which of `ids` are no longer in `agy conversations list`'s output. An empty or unreadable
    /// list proves nothing, so then none count as gone.
    public static func gone(_ ids: [String], from list: String) -> [String] {
        guard list.contains("Saved conversations:") else { return [] }
        return ids.filter { !list.contains($0) }
    }

    /// Only ever a plain ID (a UUID): nothing that could read as a flag or a path.
    public static func isConversationID(_ s: String) -> Bool {
        s.range(of: #"^[0-9a-fA-F]{8}(-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$"#, options: .regularExpression) != nil
    }

    // MARK: Models

    public struct Model: Equatable, Sendable {
        public var slug: String
        public var name: String
    }

    /// `agy models`: one "slug  Name" a line, after a line saying it's fetching them.
    public static func models(from output: String) -> [Model] {
        output.split(separator: "\n").compactMap { raw in
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard let gap = line.range(of: #"(\t| {2,})"#, options: .regularExpression) else { return nil }
            let slug = String(line[..<gap.lowerBound]), name = line[gap.upperBound...].trimmingCharacters(in: .whitespaces)
            guard !slug.isEmpty, !name.isEmpty, !slug.contains(" ") else { return nil }
            return Model(slug: slug, name: name)
        }
    }

    // MARK: Finding agy

    /// Where `agy` installs itself, then anywhere on the PATH.
    public static func candidates(home: String, path: String?) -> [String] {
        var dirs = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin"]
        for d in (path ?? "").split(separator: ":").map(String.init) where !d.isEmpty && !dirs.contains(d) { dirs.append(d) }
        return dirs.map { $0 + "/agy" }
    }

    public static func executable() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return candidates(home: home, path: ProcessInfo.processInfo.environment["PATH"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
}

public enum AntigravityError: LocalizedError, Equatable {
    case notInstalled, signedOut, limit
    /// It tried to read something it may not, and so said nothing.
    case refused
    case empty
    case failed(String), exited(String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled: return ConnectionProblem.antigravityMissing.spoken
        case .signedOut: return ConnectionProblem.antigravitySignIn.spoken
        case .limit: return ConnectionProblem.antigravityLimit.spoken
        case .refused: return "Antigravity tried to read a file Navi doesn't let it see, and gave no answer. Ask again."
        case .empty: return "Antigravity gave no answer. Ask again."
        case .failed(let m): return "Antigravity failed: \(m.prefix(300))"
        case .exited(let m): return "Antigravity stopped: \(m.prefix(300))"
        }
    }
}

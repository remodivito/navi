import Foundation

/// Checks for the Antigravity connection's rules: what `agy` is told and given, how its
/// stream is read, and that its agent can never be pointed at the user's files.
enum AntigravityChecks {
    static func run(_ check: (String, Bool) -> Void) {
        // The agent file: front matter first, one tool, then Navi's own instructions.
        let file = Antigravity.agentFile(system: "SYSTEM WORDS")
        let lines = file.components(separatedBy: "\n")
        let close = lines.dropFirst().firstIndex(of: "---") ?? -1
        check("antigravity: the agent file opens with its front matter", lines.first == "---" && close > 0)
        let front = lines[1..<max(close, 1)].joined(separator: "\n")
        check("antigravity: the agent is named and may lead a session", front.contains("name: navi") && front.contains("mainAgent: true") && front.contains("subagent: false"))
        check("antigravity: the agent has the read tool and no other", front.contains("tools:\n  - view_file") && front.components(separatedBy: "  - ").count == 2)
        let body = lines[(close + 1)...].joined(separator: "\n")
        check("antigravity: Navi's instructions follow, then how screenshots arrive",
              body.contains("SYSTEM WORDS") && body.contains(Antigravity.filesNote)
                && (body.range(of: "SYSTEM WORDS")?.lowerBound ?? body.endIndex) < (body.range(of: Antigravity.filesNote)?.lowerBound ?? body.startIndex))
        check("antigravity: the note forbids other files", Antigravity.filesNote.contains("never look at any other file"))
        let real = Prompt.system(for: .mac, tools: [.errands])
        check("antigravity: the prompt it gets promises no web search", real != Prompt.system(for: .mac, tools: [.errands, .webSearch]) && !real.isEmpty)

        // A turn: pictures set aside as files and named where they stood.
        let jpeg = Data([0xFF, 0xD8, 0x01]), png = Data([0x89, 0x50])
        let pngBlock: [String: Any] = ["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png.base64EncodedString()]]
        let turn = Antigravity.turn([Prompt.text("Screen 1 (main):"), Prompt.image(jpeg), Prompt.text("Screen 2:"), pngBlock,
                                     ["type": "mystery"], Prompt.text("how do I save?")], id: "7")
        check("antigravity: each picture becomes a file", turn.images == [.init(name: "screen-7-1.jpg", data: jpeg), .init(name: "screen-7-2.png", data: png)])
        check("antigravity: the text names each file in its place",
              turn.text == "Screen 1 (main):\n[image: screen-7-1.jpg]\nScreen 2:\n[image: screen-7-2.png]\nhow do I save?")
        check("antigravity: file names carry no path", turn.images.allSatisfy { !$0.name.contains("/") && $0.name.hasPrefix("screen-") })
        check("antigravity: a leading slash isn't taken as agy's command", Antigravity.turn([Prompt.text("/model why?")], id: "1").text == " /model why?")
        let sent = Antigravity.line("hello")
        check("antigravity: a turn is a user event with its text", sent["event"] as? String == "user" && (sent["message"] as? [String: Any])?["content"] as? String == "hello")

        // The command line and its settings.
        let home = "/Users/someone"
        let args = Antigravity.arguments(model: "", home: home)
        func value(_ flag: String, in a: [String]) -> String? { a.firstIndex(of: flag).flatMap { $0 + 1 < a.count ? a[$0 + 1] : nil } }
        check("antigravity: headless, both ways as stream-json", value("--input-format", in: args) == "stream-json" && value("--output-format", in: args) == "stream-json")
        check("antigravity: Navi's agent, and no slash commands", value("--agent", in: args) == "navi" && args.contains("--disable-slash-commands"))
        check("antigravity: no model is forced by default", !args.contains("--model")
              && value("--model", in: Antigravity.arguments(model: "gemini-4-hydrogen-low", home: home)) == "gemini-4-hydrogen-low")
        check("antigravity: permissions are never skipped", !args.contains { $0.contains("skip-permissions") } && !args.contains("--mode"))
        let settings = (try? JSONSerialization.jsonObject(with: Data((value("--settings", in: args) ?? "").utf8))) as? [String: Any]
        let deny = (settings?["permissions"] as? [String: Any])?["deny"] as? [String] ?? []
        check("antigravity: the plain mode, where outside reads must be asked for", settings?["agentMode"] as? String == "")
        check("antigravity: the home folder and the system's are refused", deny.contains("read_file(\(home))") && deny.contains("read_file(/Users)")
              && deny.contains("read_file(/etc)") && deny.contains("read_file(/Volumes)"))
        check("antigravity: nothing is allowed by rule", (settings?["permissions"] as? [String: Any])?["allow"] == nil)
        // A deny rule beats every allow, so the working folder must sit outside them all.
        let work = AntigravityBackend.folder.resolvingSymlinksInPath().path, plain = AntigravityBackend.folder.path
        let realHome = FileManager.default.homeDirectoryForCurrentUser.path
        #if !os(Windows)   // Antigravity is a Mac backend: on Windows the temporary folder is under home
        check("antigravity: the working folder is outside every refused folder",
              Antigravity.offLimits(home: realHome).allSatisfy { !(work + "/").hasPrefix($0 + "/") && !(plain + "/").hasPrefix($0 + "/") })
        #else
        _ = (work, plain, realHome)
        #endif

        // Reading the stream.
        func event(_ json: String) -> Antigravity.Event {
            Antigravity.event(((try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]) ?? [:])
        }
        check("antigravity: init says what is running",
              event(#"{"event":"init","conversation_id":"c","init":{"cwd":"/x","tools":["view_file"],"permission_mode":"request-review","agent":"navi","model":"m"}}"#)
                == .ready(conversation: nil, agent: "navi", model: "m", mode: "request-review")
                && event(#"{"event":"init","conversation_id":"c3b66b04-872b-4fbe-a3a4-058a026ef20a","init":{}}"#)
                    == .ready(conversation: "c3b66b04-872b-4fbe-a3a4-058a026ef20a", agent: nil, model: nil, mode: nil))
        check("antigravity: only Navi's own conversations are deleted, by plain ID",
              Antigravity.cleanArguments(["c3b66b04-872b-4fbe-a3a4-058a026ef20a", "--older-than", "../x", ""])
                == ["conversations", "clean", "--yes", "c3b66b04-872b-4fbe-a3a4-058a026ef20a"]
                && !Antigravity.isConversationID("c3b66b04") && !Antigravity.isConversationID("-y")
                && Antigravity.cleanArguments([]).count == 3 && Antigravity.cleanArguments(["--older-than", "1d"]).count == 3)
        check("antigravity: answer text arrives as deltas",
              event(#"{"event":"step_update","step_update":{"step_index":2,"state":"ACTIVE","step_type":"agent_response","text_delta":"[RING"}}"#) == .text("[RING"))
        check("antigravity: a step with no text is nothing",
              event(#"{"event":"step_update","step_update":{"step_index":0,"state":"DONE","step_type":"user_input"}}"#) == .ignore
                && event(#"{"event":"step_update","step_update":{"step_index":4,"state":"DONE","step_type":"checkpoint"}}"#) == .ignore)
        check("antigravity: reading the screenshot is looking",
              event(#"{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"read_file","tool_info":{"name":"read_file"}}}"#) == .looking
                && event(#"{"event":"step_update","step_update":{"state":"ACTIVE","step_type":"tool","tool_name":"view_file"}}"#) == .looking)
        check("antigravity: any other tool is named", event(#"{"event":"step_update","step_update":{"state":"DONE","step_type":"tool","tool_name":"run_command"}}"#) == .tool("run_command"))
        let done = event(#"{"event":"result","result":{"conversation_id":"c","status":"SUCCESS","response":"last\n","num_turns":2,"usage":{"input_tokens":300,"output_tokens":40,"thinking_tokens":9,"cache_read_tokens":120,"total_tokens":340}}}"#)
        var outcome = Antigravity.Outcome()
        if case .result(let o) = done { outcome = o }
        check("antigravity: the result carries status, words and tokens",
              outcome == Antigravity.Outcome(status: "SUCCESS", response: "last\n", error: "", input: 300, output: 40, cacheRead: 120))
        check("antigravity: an unknown event is ignored", event(#"{"event":"future_thing"}"#) == .ignore && event("{}") == .ignore)

        // One turn's tokens come from the session's running totals.
        let first = Antigravity.stats(Antigravity.Outcome(status: "SUCCESS", input: 100, output: 10, cacheRead: 30), since: nil)
        let second = Antigravity.stats(outcome, since: Antigravity.Outcome(status: "SUCCESS", input: 100, output: 10, cacheRead: 30))
        check("antigravity: a turn's tokens are the totals' difference",
              (first.input, first.output, first.cacheRead) == (100, 10, 30) && (second.input, second.output, second.cacheRead) == (200, 30, 90))

        // How a turn ended.
        func ended(_ o: Antigravity.Outcome, _ streamed: String = "", _ stderr: String = "") -> Result<String, AntigravityError> {
            Antigravity.result(o, streamed: streamed, stderr: stderr)
        }
        check("antigravity: the streamed text is the answer", ended(outcome, "all of it") == .success("all of it") && ended(outcome) == .success("last\n"))
        let silent = Antigravity.Outcome(status: "SUCCESS", response: "")
        let notice = "jetski: no output produced — a tool required the \"read_file\" permission that headless mode cannot prompt for, so it was auto-denied."
        check("antigravity: a refused read is said, not shown as an empty answer", ended(silent, "", notice) == .failure(.refused) && ended(silent, " \n") == .failure(.empty))
        check("antigravity: a signed-out agy is recognised",
              ended(Antigravity.Outcome(status: "ERROR", error: "authentication required")) == .failure(.signedOut)
                && Antigravity.failure("Error: authentication required. Run agy to sign in.") == .signedOut)
        check("antigravity: a used-up plan is recognised", Antigravity.failure("RESOURCE_EXHAUSTED: quota exceeded for this model") == .limit
              && Antigravity.failure("HTTP 429 too many requests") == .limit)
        check("antigravity: anything else keeps agy's words",
              ended(Antigravity.Outcome(status: "ERROR", error: "invalid model selection")) == .failure(.failed("invalid model selection"))
                && ended(Antigravity.Outcome(status: "CANCELED")) == .failure(.failed("CANCELED")))

        let a = "c3b66b04-872b-4fbe-a3a4-058a026ef20a", b = "9ec58bfd-4d67-4f5e-83a5-9d907e9c6b1f"
        let history = "Saved conversations: 2 (total 1.0 MB)\n\nID  SIZE  MODIFIED  STATUS  TITLE\n\(b)  448.0 KB  2026-12-01 11:32  active  (untitled)\n"
        check("antigravity: a conversation counts as deleted only once agy's list has lost it",
              Antigravity.gone([a, b], from: history) == [a] && Antigravity.gone([a, b], from: "").isEmpty && Antigravity.gone([a], from: "error").isEmpty)

        // The plan's models, as `agy models` prints them.
        let listed = Antigravity.models(from: "Fetching available models...\ngemini-4-hydrogen-high\tGemini 4 Hydrogen (High)\ngemini-4-neon-low           Gemini 4 Neon (Low)\n\n")
        check("antigravity: models are read by slug and name", listed == [.init(slug: "gemini-4-hydrogen-high", name: "Gemini 4 Hydrogen (High)"),
                                                                         .init(slug: "gemini-4-neon-low", name: "Gemini 4 Neon (Low)")])
        check("antigravity: an error isn't a model list", Antigravity.models(from: "Error: authentication required").isEmpty)
        check("antigravity: with no model chosen none is named, so Antigravity's default runs",
              !Antigravity.arguments(model: "", home: "/Users/x").contains("--model")
                && Antigravity.arguments(model: "gemini-4-hydrogen-low", home: "/Users/x").suffix(2) == ["--model", "gemini-4-hydrogen-low"])

        // Finding agy, and how its troubles read.
        let places = Antigravity.candidates(home: home, path: "/usr/bin:/opt/homebrew/bin:/custom/bin")
        check("antigravity: agy is looked for where it installs, then on the PATH",
              places.first == "/Users/someone/.local/bin/agy" && places.contains("/custom/bin/agy") && places.filter { $0 == "/opt/homebrew/bin/agy" }.count == 1)
        check("antigravity: its troubles are connection problems",
              ConnectionProblem(error: AntigravityError.notInstalled) == .antigravityMissing && ConnectionProblem(error: AntigravityError.signedOut) == .antigravitySignIn
                && ConnectionProblem(error: AntigravityError.limit) == .antigravityLimit && ConnectionProblem(error: AntigravityError.empty) == nil)
        check("antigravity: the choice is saved by name", Backend(rawValue: "antigravity") == .antigravity && Backend(rawValue: "cli") == .cli)
        check("antigravity: Navi never says it signs in for you", ConnectionProblem.antigravitySignIn.sentence.contains("Run agy"))
    }
}

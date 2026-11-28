import Foundation

/// The keys a lesson's typing step asks for, read from its words, for the test learner
/// (`--demo-learner`, test builds only) to type: "Make sure you're in normal mode (press Esc),
/// then type 7k" is Esc, then 7k. In order of the words; nothing if they name no keys.
public enum LearnerKeys {
    public enum Key: Equatable {
        case text(String)
        case escape, enter, tab, space, backspace
    }

    /// Words that follow "type" or "press" without being what to type ("type any words").
    static let notKeys: Set<String> = ["a", "an", "the", "it", "in", "into", "your", "any", "some", "something",
                                       "to", "on", "out", "this", "that", "them", "its", "there", "here", "one", "and", "then",
                                       "new", "text", "words", "letters", "anything", "characters", "normally", "commands"]

    public static func keys(in said: String) -> [Key] {
        let s = said as NSString
        var found: [(at: Int, key: Key)] = []
        func each(_ pattern: String, _ make: ([String]) -> Key?) {
            guard let re = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return }
            for m in re.matches(in: said, range: NSRange(location: 0, length: s.length)) {
                let groups = (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : s.substring(with: m.range(at: $0)) }
                if let k = make(groups), !found.contains(where: { $0.at == m.range.location }) { found.append((m.range.location, k)) }
            }
        }
        // Named keys: "press Esc", "hit Enter", "press the Return key".
        each(#"\b(?:press|hit|tap)(?:ing)?\s+(?:the\s+)?(esc|escape|return|enter|tab|space|spacebar|backspace|delete)\b"#) { g in
            switch g[0].lowercased() {
            case "tab": return .tab
            case "space", "spacebar": return .space
            case "backspace", "delete": return .backspace
            case "esc", "escape": return .escape
            default: return .enter
            }
        }
        // Quoted text after type or press: type "pop", press "dd".
        each(#"\b(?:typ(?:e|ing)|press(?:ing)?|enter(?:ing)?)\s+[\"“'‘]([^\"”'’]+)[\"”'’]"#) { g in .text(g[0]) }
        // Anything they like: "type any words", "type a name, like Cities".
        each(#"\btype\s+(?:an?\s+(?:name|title|word)|a\s+few\s+words|some\s+(?:words|text))\b[^.]*?\blike\s+[\"“']?([^,.\"”']+)"#) { g in .text(g[0].trimmingCharacters(in: .whitespaces)) }
        each(#"\btype\s+(?:any|some|a\s+few)\s+(?:words|text)\b"#) { _ in .text("hello there") }
        // A short unquoted key or word: press i, press dd, type 7k, type :wq.
        each(#"\b(?:typ(?:e|ing)|press(?:ing)?)\s+(?:the\s+(?:letter|key)s?\s+)?([^\s,.;()\"“”]+)"#) { g in
            let w = g[0]
            guard !notKeys.contains(w.lowercased()), !["esc", "escape", "return", "enter", "tab", "space", "spacebar", "backspace", "delete"].contains(w.lowercased()) else { return nil }
            return .text(w)
        }
        // "press k twice", "press j five times": the key that many times.
        let counts = ["twice": 2, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8]
        let times = try? NSRegularExpression(pattern: #"^\s*(?:key\s+)?(?:about\s+|around\s+)?(twice|(two|three|four|five|six|seven|eight|\d+)\s+times)\b"#, options: [.caseInsensitive])
        return found.sorted { $0.at < $1.at }.flatMap { f -> [Key] in
            let w: String
            switch f.key {
            case .text(let t): w = t
            case .backspace: w = "backspace"
            default: return [f.key]
            }
            guard let times else { return [f.key] }
            let after = s.range(of: w, options: [.caseInsensitive], range: NSRange(location: f.at, length: s.length - f.at))
            let rest = after.location == NSNotFound ? "" : s.substring(from: after.location + after.length)
            guard let m = times.firstMatch(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) else { return [f.key] }
            let r = rest as NSString
            let word = m.range(at: 2).location == NSNotFound ? r.substring(with: m.range(at: 1)) : r.substring(with: m.range(at: 2))
            return Array(repeating: f.key, count: min(40, counts[word.lowercased()] ?? Int(word) ?? 1))
        }
    }
}

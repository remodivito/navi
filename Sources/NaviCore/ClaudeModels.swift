import Foundation

/// Claude's models, as Claude names them. Navi asks for a family ("opus"), never a version:
/// on a plan Claude Code resolves the family itself, and for an API key the family is resolved
/// against the list Anthropic serves for that key (`GET /v1/models`). What each choice last
/// answered as is remembered, so Settings can show the number without Navi holding one.
public enum ClaudeModels {
    public struct Model: Codable, Equatable, Sendable {
        public var id: String
        /// Anthropic's own name for it: "Claude Opus 5.5".
        public var name: String
        /// Its family, as Anthropic gives it: "opus", "sonnet", "haiku"…
        public var line: String?
        public init(id: String, name: String, line: String?) { (self.id, self.name, self.line) = (id, name, line) }
    }

    /// The families offered when there is no list to read them from: Claude Code's own aliases.
    public static let families = ["opus", "sonnet", "haiku"]

    /// Reads `GET /v1/models`: the models in use (not deprecated or retired) that take pictures,
    /// newest first, as served. Navi sends a screenshot with every question, so a model that
    /// can't see one is no use to it.
    public static func parse(_ data: Data) -> [Model] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["data"] as? [[String: Any]] else { return [] }
        return list.compactMap { m in
            guard let id = m["id"] as? String, !id.isEmpty else { return nil }
            if let stage = m["lifecycle"] as? String, stage != "active" { return nil }
            if let caps = m["capabilities"] as? [String: Any], let pictures = caps["image_input"] as? [String: Any],
               pictures["supported"] as? Bool == false { return nil }
            return Model(id: id, name: m["display_name"] as? String ?? readable(id), line: m["line"] as? String ?? family(of: id))
        }
    }

    /// The family in an id, for a list that doesn't say: "opus" in "claude-opus-5-5".
    static func family(of id: String) -> String? {
        let s = id.lowercased()
        guard s.hasPrefix("claude-") else { return nil }
        return s.dropFirst("claude-".count).split(separator: "-").map(String.init).first { !$0.isEmpty && $0.allSatisfy(\.isLetter) && $0 != "latest" }
    }

    /// The newest listed model of a family.
    public static func newest(_ line: String, in list: [Model]) -> Model? { list.first { $0.line == line } }

    /// The families a list offers: Navi's usual three first, then any others in the list's order.
    public static func lines(in list: [Model]) -> [String] {
        var seen: [String] = []
        for line in list.compactMap(\.line) where !seen.contains(line) { seen.append(line) }
        return families.filter(seen.contains) + seen.filter { !families.contains($0) }
    }

    /// "Opus 5.5" from "claude-opus-5-5", "claude-opus-5-5-20260921" or "claude-opus-5-5[1m]",
    /// and "Sonnet 3.5" from the older "claude-3-5-sonnet-20241022". Anything not shaped like
    /// that comes back as it was: better the plain id than a wrong name.
    public static func readable(_ id: String) -> String {
        var s = id.lowercased()
        if let bracket = s.firstIndex(of: "[") { s = String(s[..<bracket]) }
        guard s.hasPrefix("claude-") else { return id }
        var parts = s.dropFirst("claude-".count).split(separator: "-").map(String.init)
        if let last = parts.last, last == "latest" || (last.count == 8 && last.allSatisfy(\.isNumber)) { parts.removeLast() }
        let isNumber: (String) -> Bool = { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        let isWord: (String) -> Bool = { !$0.isEmpty && $0.allSatisfy(\.isLetter) }
        let words = parts.filter(isWord), numbers = parts.filter(isNumber)
        // Words then numbers, or numbers then words, and nothing else.
        guard !words.isEmpty, words.count + numbers.count == parts.count,
              parts == words + numbers || parts == numbers + words else { return id }
        let name = words.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
        return numbers.isEmpty ? name : name + " " + numbers.joined(separator: ".")
    }

    /// The key a remembered answer is kept under: the connection and the menu choice ("" is Default).
    public static func key(_ backend: Backend, _ choice: String) -> String { backend.rawValue + ":" + choice }

    /// The model id an API request names for a menu choice. A family is the newest model of it
    /// that Anthropic lists for this key; Default is Opus. Only with no list yet (a key never
    /// checked, or no network when it was) does it fall back to the ids Navi was built knowing.
    public static func apiModel(_ choice: String, list: [Model]) -> String {
        let family = choice.isEmpty ? "opus" : choice
        if let m = newest(family, in: list) { return m.id }
        return builtIn[family] ?? choice
    }
    /// Used only until Anthropic's list has been read once.
    static let builtIn = ["opus": "claude-opus-5-5", "sonnet": "claude-sonnet-5-5", "haiku": "claude-haiku-5-5"]

    public struct Menu: Equatable {
        /// What each entry stores as the choice; "" is Default.
        public var values: [String]
        public var titles: [String]
        public var selected: Int
        /// A line under the row, when the menu's own words don't already say which model answers.
        public var detail: String?
    }

    /// Settings' Model menu for Claude. `listed` is Anthropic's list for the API key (empty on a
    /// plan, where Claude Code has no list to give); `answered` is what each choice last answered
    /// as. A family shows its number when either source knows it, and is bare until then.
    public static func menu(backend: Backend, choice: String, listed: [Model], answered: [String: String]) -> Menu {
        let known = backend == .api ? listed : []
        var values = [""] + (known.isEmpty ? families : lines(in: known))
        if !choice.isEmpty, !values.contains(choice) { values.append(choice) }
        func name(of id: String) -> String {
            let listedName = listed.first { $0.id == id }?.name ?? readable(id)
            return listedName.hasPrefix("Claude ") ? String(listedName.dropFirst("Claude ".count)) : listedName
        }
        func resolved(_ value: String) -> String? {
            if backend == .api, let m = newest(value.isEmpty ? "opus" : value, in: known) { return name(of: m.id) }
            return answered[key(backend, value)].map(name(of:))
        }
        let titles = values.map { v -> String in
            if v.isEmpty { return "Default" }
            if let r = resolved(v) { return r }
            return (known.isEmpty ? families : lines(in: known)).contains(v) ? v.prefix(1).uppercased() + v.dropFirst() : name(of: v)
        }
        let selected = values.firstIndex(of: choice) ?? 0
        var detail: String?
        if choice.isEmpty, let r = resolved("") {
            detail = backend == .api && !known.isEmpty ? "Default is \(r)" : "Last answered as \(r)"
        }
        return Menu(values: values, titles: titles, selected: selected, detail: detail)
    }
}

import Foundation

/// Shortcuts and menu paths, checked against the app's real menus.
///
/// Claude knows apps from memory, and memory is often another version: it said F7
/// opens Layer Styling in a QGIS that has no F7. The shell reads the front app's
/// menu bar; the turn gets the real shortcuts and the items the question is about,
/// and a reply's keys and paths are checked before they're shown. A key the menus
/// don't have is swapped for the right one, or for the menu path when it has none.
public enum MenuKeys {
    /// A key with its modifiers.
    public struct Chord: Hashable, CustomStringConvertible {
        public struct Mods: OptionSet, Hashable {
            public let rawValue: Int
            public init(rawValue: Int) { self.rawValue = rawValue }
            public static let command = Mods(rawValue: 1)
            public static let shift = Mods(rawValue: 2)
            public static let option = Mods(rawValue: 4)
            public static let control = Mods(rawValue: 8)
        }
        public var mods: Mods
        /// Upper case: "L", "F7", ",", or a named key ("Tab", "Return", "Esc", "Space", "Delete", "Left"…).
        public var key: String
        public init(_ mods: Mods, _ key: String) { (self.mods, self.key) = (mods, Self.canonical(key)) }

        /// As the Mac writes it: ⌃⌥⇧⌘ then the key.
        public var description: String {
            var s = ""
            if mods.contains(.control) { s += "⌃" }
            if mods.contains(.option) { s += "⌥" }
            if mods.contains(.shift) { s += "⇧" }
            if mods.contains(.command) { s += "⌘" }
            return s + (Self.glyphs[key] ?? key)
        }

        static let glyphs = ["Left": "←", "Right": "→", "Up": "↑", "Down": "↓"]
        static let names: [String: String] = [
            "tab": "Tab", "return": "Return", "enter": "Return", "esc": "Esc", "escape": "Esc", "space": "Space",
            "delete": "Delete", "backspace": "Delete", "left": "Left", "right": "Right", "up": "Up", "down": "Down",
            "←": "Left", "→": "Right", "↑": "Up", "↓": "Down", "⇥": "Tab", "↩": "Return", "⎋": "Esc", "⌫": "Delete",
        ]
        static func canonical(_ key: String) -> String {
            let k = key.trimmingCharacters(in: .whitespaces)
            if let named = names[k.lowercased()] { return named }
            return k.uppercased()
        }
        /// A key on its own that's worth checking: function keys. Letters, Tab or Esc alone
        /// are typing, not shortcuts.
        var isFunctionKey: Bool { key.count >= 2 && key.hasPrefix("F") && Int(key.dropFirst()) != nil }
    }

    /// One menu item: where it sits ("View", "Panels", "Layer Styling") and its shortcut.
    public struct Item: Equatable {
        public var path: [String]
        public var chord: Chord?
        public init(path: [String], chord: Chord? = nil) { (self.path, self.chord) = (path, chord) }
        public var title: String { path.last ?? "" }
        public var pathText: String { path.map(MenuKeys.clean).joined(separator: " › ") }
    }

    /// The menus of one app, ready for checking.
    public struct Index {
        public let app: String
        public let items: [Item]
        /// The app runs other things inside it, with keys of their own that its menus never
        /// list: a terminal (the shell, Vim), a browser (the page). Its menus are still told
        /// to Claude, as the app's own, but a reply's keys are never rewritten against them:
        /// Neovim's Ctrl+r, missing from Ghostty's menus, was said as "the menus redoes"
        /// (2026-11-20).
        public let hosts: Bool
        let chords: Set<Chord>
        public init(app: String, items: [Item], hosts: Bool = false) {
            self.app = app
            self.items = items
            self.hosts = hosts
            chords = Set(items.compactMap(\.chord))
        }
        /// Enough real shortcuts that one missing from them means something. An app whose
        /// menus came back nearly empty isn't telling us what its keys are.
        public var checkable: Bool { chords.count >= 5 }
    }

    /// Keys macOS itself owns: never in an app's menus, always real.
    static let system: Set<Chord> = [
        Chord(.command, "Space"), Chord(.command, "Tab"), Chord(.command, "`"), Chord([.command, .option], "Esc"),
        Chord([.command, .shift], "3"), Chord([.command, .shift], "4"), Chord([.command, .shift], "5"),
        Chord(.control, "Up"), Chord(.control, "Down"), Chord(.control, "Left"), Chord(.control, "Right"),
        Chord([.control, .command], "Q"), Chord([.control, .command], "Space"), Chord([.control, .command], "F"),
        Chord(.command, "C"), Chord(.command, "V"), Chord(.command, "X"), Chord(.command, "A"), Chord(.command, "Z"),
        // Windows' own, which many apps don't list in a menu.
        Chord(.control, "C"), Chord(.control, "V"), Chord(.control, "X"), Chord(.control, "A"), Chord(.control, "Z"),
        Chord(.control, "Y"), Chord(.option, "Tab"), Chord(.option, "F4"),
    ]

    /// "Settings…" and "Settings..." are the same item.
    public static func clean(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespaces)
        for end in ["…", "..."] where t.hasSuffix(end) { t = String(t.dropLast(end.count)) }
        return t.trimmingCharacters(in: .whitespaces)
    }

    // MARK: The turn's note

    /// What the turn tells Claude: every real shortcut, and the items whose names match
    /// the question. Nil when the menus say too little to be worth sending.
    public static func note(_ index: Index, about question: String, maxShortcuts: Int = 150, maxMatches: Int = 15) -> String? {
        guard index.checkable else { return nil }
        let keyed = index.items.filter { $0.chord != nil }.prefix(maxShortcuts)
        var lines = ["THE APP'S MENUS, read from \(index.app) just now. These are the only keyboard shortcuts and menu "
            + "paths it has in this version: name a shortcut only if it's listed, and a menu path only as written "
            + "here. For anything with no shortcut listed, give its menu path instead of a key. When a menu isn't on screen "
            + "(a full-screen app hides the menu bar), name the path in words (View › Panels › Layers) and draw nothing "
            + "for it: Navi rings each item as its menu opens."]
        if index.hosts {
            lines = ["THE APP'S MENUS, read from \(index.app) just now. These are \(index.app)'s own keyboard shortcuts and "
                + "menu paths in this version: for something \(index.app) itself does (its windows, tabs, panes, settings), "
                + "name a shortcut only if it's listed, and a menu path only as written here. What runs inside it (a shell, "
                + "Vim or another program in a terminal, a page or web app in a browser) has keys of its own that are never "
                + "in these menus: give those as that program has them, written out in full (Ctrl+r, Esc then u), and "
                + "don't send them to the menus for them."]
        }
        lines.append("Shortcuts: " + keyed.map { "\($0.pathText) \($0.chord!)" }.joined(separator: "; "))
        let matches = matching(question, in: index).prefix(maxMatches)
        if !matches.isEmpty {
            lines.append("Menu items matching the question: "
                + matches.map { "\($0.pathText) (\($0.chord.map(\.description) ?? "no shortcut"))" }.joined(separator: "; "))
        }
        return lines.joined(separator: "\n")
    }

    static let stopwords: Set<String> = ["how", "what", "where", "when", "which", "this", "that", "with", "from", "into",
                                         "open", "show", "find", "make", "want", "need", "does", "there", "here", "about",
                                         "your", "have", "just", "like", "them", "then", "they", "these", "those", "please"]

    /// Items whose title shares a word stem with the question ("styling" finds Layer Styling and
    /// Style Manager), the ones sharing most first: "layer" alone matches half of QGIS.
    static func matching(_ question: String, in index: Index) -> [Item] {
        let stems = Set(words(question).filter { $0.count >= 4 && !stopwords.contains($0) }.map { String($0.prefix(4)) })
        guard !stems.isEmpty else { return [] }
        let scored = index.items.enumerated().compactMap { i, item -> (Int, Int, Item)? in
            let shared = Set(words(clean(item.title)).filter { $0.count >= 4 }.map { String($0.prefix(4)) }).intersection(stems).count
            return shared > 0 ? (shared, i, item) : nil
        }
        return scored.sorted { ($0.0, -$0.1) > ($1.0, -$1.1) }.map(\.2)
    }

    static func words(_ s: String) -> [String] {
        s.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    // MARK: A path in the words

    /// The words without a request to report back ("…, then tell me when it's showing."):
    /// on a menu path Navi follows the menus itself, so there's nothing for them to tell.
    public static func withoutReportBack(_ text: String) -> String {
        var t = reportBack.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length),
                                                    withTemplate: "")
        t = leftover.stringByReplacingMatches(in: t, range: NSRange(location: 0, length: (t as NSString).length), withTemplate: "$1")
        return t.hasPrefix(".") ? String(t.dropFirst()).trimmingCharacters(in: .whitespaces) : t
    }
    private static let reportBack = try! NSRegularExpression(
        pattern: #"\s*[,;]?\s*(?:and then |and |then )?(?:tell me|let me know|say (?:continue|done))\b(?: (?:when|once|if|that)\b[^.!?\n]*)?"#,
        options: [.caseInsensitive])
    // A sentence left with nothing in it, or a stop doubled up.
    private static let leftover = try! NSRegularExpression(pattern: #"([.!?])\s*[.!?]"#)

    /// The menu item a reply sends them to with nothing drawn: "Open the View menu and choose
    /// Toggle Panel Visibility", or "View › Panels › Layers". The item's name has to be there
    /// and its top menu's too (or a "›"), so a word like "Save" in passing isn't a path.
    public static func path(namedIn text: String, in index: Index) -> Item? {
        let clean = text.replacingOccurrences(of: "\\[[^\\]\\n]*\\]", with: " ", options: .regularExpression)
        let lower = clean.lowercased()
        let saysPath = clean.contains("›") || clean.contains(" > ")
        // The item whose path the words name most of, then the longest name: "View › Panels › Layers"
        // is Layers in Panels, not Panels.
        var best: (score: Int, length: Int, item: Item)?
        for item in index.items where item.path.count >= 2 {
            let t = MenuKeys.clean(item.title).lowercased()
            guard t.count >= 4, hasWords(t, in: lower) else { continue }
            guard saysPath || hasWords(MenuKeys.clean(item.path[0]).lowercased(), in: lower) else { continue }
            let score = item.path.filter { hasWords(MenuKeys.clean($0).lowercased(), in: lower) }.count
            if best.map({ (score, t.count) > ($0.score, $0.length) }) ?? true { best = (score, t.count, item) }
        }
        return best?.item
    }

    static func hasWords(_ words: String, in text: String) -> Bool {
        var from = text.startIndex
        while let r = text.range(of: words, range: from..<text.endIndex) {
            let before = r.lowerBound == text.startIndex ? nil : text[text.index(before: r.lowerBound)]
            let after = r.upperBound == text.endIndex ? nil : text[r.upperBound]
            if before?.isLetter != true, after?.isLetter != true { return true }
            from = r.upperBound
        }
        return false
    }

    // MARK: Checking a reply

    /// A key in the words: "⌘L", "Cmd+Shift+V", "Ctrl-Alt-T", "F7".
    static let keyPattern: NSRegularExpression = {
        let mod = "(?:cmd|command|ctrl|control|opt|option|alt|shift|fn)"
        let key = "(?:F1[0-9]|F[1-9]|tab|return|enter|esc|escape|space|delete|backspace|left|right|up|down|[←→↑↓⇥↩⎋⌫]|[a-z0-9]|[,./;'=`\\-\\[\\]])"
        let p = "(?<![a-z0-9])(?:(?:\(mod)\\s*[+\\-]\\s*)+|[⌃⌥⇧⌘]+\\s?)?\(key)(?![a-z0-9])"
        return try! NSRegularExpression(pattern: p, options: [.caseInsensitive])
    }()

    /// The chord a mention spells, if it's a shortcut at all: a bare letter isn't.
    static func chord(in mention: String) -> Chord? {
        var mods: Chord.Mods = []
        var rest = Substring(mention)
        // Symbols first ("⇧⌘V"), then words joined by + or - ("Cmd+Shift+V").
        while let c = rest.first, "⌃⌥⇧⌘".contains(c) {
            switch c { case "⌃": mods.insert(.control); case "⌥": mods.insert(.option); case "⇧": mods.insert(.shift); default: mods.insert(.command) }
            rest = rest.dropFirst()
        }
        var parts = rest.split(omittingEmptySubsequences: true) { $0 == "+" || $0 == " " }.map { $0.trimmingCharacters(in: .whitespaces) }
        if parts.count == 1, parts[0].count > 1, parts[0].contains("-"), parts[0] != "-" {
            parts = parts[0].split(separator: "-").map(String.init)   // "Ctrl-Alt-T"
        }
        guard let last = parts.last, !last.isEmpty else { return nil }
        for m in parts.dropLast() {
            switch m.lowercased() {
            case "cmd", "command": mods.insert(.command)
            case "ctrl", "control": mods.insert(.control)
            case "opt", "option", "alt": mods.insert(.option)
            case "shift": mods.insert(.shift)
            case "fn": break
            default: return nil
            }
        }
        let c = Chord(mods, last)
        return mods.isEmpty && !c.isFunctionKey ? nil : c
    }

    /// A bare function key only counts as a shortcut where the words say so ("press F7",
    /// "(F7)", "the F7 key"), so "an F1 score" is left alone.
    static func saysKey(before: Substring, after: Substring) -> Bool {
        let b = before.suffix(14).lowercased(), a = after.prefix(5).lowercased()
        return ["press", "hit", "tap", "use", "key", "shortcut", "type", "("].contains { b.hasSuffix($0) || b.hasSuffix($0 + " ") || b.hasSuffix($0 + " the ") }
            || b.hasSuffix("or ") || a.hasPrefix(" key")
    }

    /// The menu item a sentence is talking about: the longest title it names.
    static func item(namedIn sentence: String, in index: Index) -> Item? {
        let s = sentence.lowercased()
        var best: Item?
        for item in index.items {
            let t = clean(item.title).lowercased()
            guard t.count >= 4, best.map({ clean($0.title).count < t.count }) ?? true,
                  let r = s.range(of: t) else { continue }
            let before = r.lowerBound == s.startIndex ? nil : s[s.index(before: r.lowerBound)]
            let after = r.upperBound == s.endIndex ? nil : s[r.upperBound]
            if before?.isLetter == true || after?.isLetter == true { continue }
            best = item
        }
        return best
    }

    static let verb = try! NSRegularExpression(pattern: "(?:press|hit|tap|use|type)\\s+(?:the\\s+)?$", options: .caseInsensitive)

    /// Text inside tags ("[TARGET:…]", "[=a]", "[@x,y]") is never touched.
    static func tagRanges(_ text: NSString) -> [NSRange] {
        let tag = try! NSRegularExpression(pattern: "\\[[^\\]\\n]*\\]")
        return tag.matches(in: text as String, range: NSRange(location: 0, length: text.length)).map(\.range)
    }

    /// The sentence around a range: from the last full stop, question mark, exclamation or newline.
    static func sentence(around r: NSRange, in text: NSString) -> String {
        let ends = CharacterSet(charactersIn: ".!?\n")
        var start = r.location
        while start > 0, let u = UnicodeScalar(text.character(at: start - 1)), !ends.contains(u) { start -= 1 }
        var end = r.location + r.length
        while end < text.length, let u = UnicodeScalar(text.character(at: end)), !ends.contains(u) { end += 1 }
        return text.substring(with: NSRange(location: start, length: end - start))
    }

    /// The reply with a key the app doesn't have swapped for the real one, or for its item's
    /// menu path, when the sentence names the item; a bracketed key with no item goes, and a
    /// spoken one stays as written. What was changed is returned for the trace. Text is
    /// unchanged when the menus aren't `checkable` or the app `hosts` other programs' keys.
    /// Stable on a growing prefix of a reply, so it can run as it streams.
    public static func fix(_ text: String, with index: Index) -> (text: String, fixes: [String]) {
        guard index.checkable, !index.hosts else { return (text, []) }
        let ns = text as NSString
        let tags = tagRanges(ns)
        var edits: [(NSRange, String)] = []
        var fixes: [String] = []
        for m in keyPattern.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            var r = m.range
            guard !tags.contains(where: { NSIntersectionRange($0, r).length > 0 }) else { continue }
            let mention = ns.substring(with: r)
            guard let chord = chord(in: mention) else { continue }
            let before = (ns.substring(to: r.location) as String)[...]
            let after = (ns.substring(from: r.location + r.length) as String)[...]
            if chord.mods.isEmpty, !saysKey(before: before, after: after) { continue }
            if index.chords.contains(chord) || system.contains(chord) { continue }
            let sentence = Self.sentence(around: r, in: ns)
            let item = item(namedIn: sentence, in: index)
            let inBrackets = r.location > 0 && r.location + r.length < ns.length
                && ns.substring(with: NSRange(location: r.location - 1, length: 1)) == "("
                && ns.substring(with: NSRange(location: r.location + r.length, length: 1)) == ")"
            var replacement: String
            if let real = item?.chord {
                replacement = real.description
            } else if let item {
                replacement = item.pathText
            } else if inBrackets {
                // Nothing in the menus to send them to: a key in brackets just goes.
                let space = r.location >= 2 && ns.substring(with: NSRange(location: r.location - 2, length: 1)) == " " ? 1 : 0
                r = NSRange(location: r.location - 1 - space, length: r.length + 2 + space)
                replacement = ""
            } else {
                // A spoken key with nothing in the menus to send them to stays as written. It
                // used to become "the menus", which told them nothing and read as nonsense
                // without a verb before it ("the menus redoes"); and plenty of real keys are
                // in no menu (a text field's, a canvas's, a Vim mode's).
                fixes.append("\(mention) left as written, not in the menus")
                continue
            }
            if item?.chord == nil, !replacement.isEmpty {
                // "the F7 key" doesn't read once F7 is a path.
                if after.lowercased().hasPrefix(" key"), !after.dropFirst(4).hasPrefix("s") { r.length += 4 }
                // "press F7" → "choose View › Panels › Layer Styling"; with nothing to choose, "use the menus".
                let head = ns.substring(to: r.location)
                if let v = verb.firstMatch(in: head, range: NSRange(location: 0, length: (head as NSString).length)) {
                    let lead = (head as NSString).substring(to: v.range.location).trimmingCharacters(in: .whitespaces)
                    let capital = lead.last.map { ".!?:]\n".contains($0) } ?? true   // after a tag is a beat's start
                    r = NSRange(location: v.range.location, length: r.location + r.length - v.range.location)
                    replacement = (item == nil ? (capital ? "Use " : "use ") : (capital ? "Choose " : "choose ")) + replacement
                }
            }
            fixes.append("\(mention) → \(replacement.isEmpty ? "(removed)" : replacement)\(item == nil ? ", not in the menus" : "")")
            edits.append((r, replacement))
        }
        var out = ns
        for (r, s) in edits.reversed() { out = out.replacingCharacters(in: r, with: s) as NSString }
        var result = out as String
        // "Choose View › Panels › Layer Styling (or View › Panels › Layer Styling)" says it once.
        for e in edits where e.1.contains("›") {
            let path = e.1.replacingOccurrences(of: "Choose ", with: "").replacingOccurrences(of: "choose ", with: "")
            for twice in [" (or \(path))", " (\(path))"] where result.components(separatedBy: path).count > 2 {
                result = result.replacingOccurrences(of: twice, with: "")
            }
        }
        return (result, fixes)
    }
}

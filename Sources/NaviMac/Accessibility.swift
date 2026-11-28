import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Accessibility helpers: snapping pointers to real controls, reading the
/// front document for context, and typing into fields. All of these need the
/// Accessibility permission and quietly do nothing without it.
enum AX {
    static var trusted: Bool { AXIsProcessTrusted() }

    static func requestTrust() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// A password field has the keys: the focused element's own role first
    /// (a secure field, even in an app that doesn't turn secure input on), then secure input
    /// (which some apps leave on, and which needs no Accessibility).
    static var passwordFieldFocused: Bool {
        if trusted {
            let system = AXUIElementCreateSystemWide()
            AXUIElementSetMessagingTimeout(system, 0.2)
            if let focused: AXUIElement = attr(system, kAXFocusedUIElementAttribute) {
                AXUIElementSetMessagingTimeout(focused, 0.2)
                if isSecure(role: attr(focused, kAXRoleAttribute), subrole: attr(focused, kAXSubroleAttribute)) { return true }
            }
        }
        return IsSecureEventInputEnabled()
    }

    /// AppKit's secure fields report the role; web and Catalyst ones often only the subrole.
    static func isSecure(role: String?, subrole: String?) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    // MARK: Coordinates

    /// AX uses top-left global coordinates anchored on the primary screen.
    static func axPoint(_ p: NSPoint) -> CGPoint {
        CGPoint(x: p.x, y: (NSScreen.screens.first?.frame.maxY ?? 0) - p.y)
    }

    static func appKitRect(_ r: CGRect) -> NSRect {
        NSRect(x: r.minX, y: (NSScreen.screens.first?.frame.maxY ?? 0) - r.maxY, width: r.width, height: r.height)
    }

    // MARK: Attributes

    static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v as? T
    }

    static func frame(_ el: AXUIElement) -> CGRect? {
        var pos: CFTypeRef?, size: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &pos) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &size) == .success,
              let pos, let size, CFGetTypeID(pos) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(pos as! AXValue, .cgPoint, &p)
        AXValueGetValue(size as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }

    static func pid(_ el: AXUIElement) -> pid_t {
        var p: pid_t = 0
        AXUIElementGetPid(el, &p)
        return p
    }

    /// Element at a global AppKit point. Falls back to asking the front app
    /// directly if the system-wide hit test lands on our own overlay.
    static func element(at p: NSPoint, frontPID: pid_t?) -> AXUIElement? {
        let q = axPoint(p)
        let system = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(system, 0.3)
        var el: AXUIElement?
        if AXUIElementCopyElementAtPosition(system, Float(q.x), Float(q.y), &el) == .success,
           let el, pid(el) != getpid() { return el }
        guard let frontPID else { return nil }
        let app = AXUIElementCreateApplication(frontPID)
        AXUIElementSetMessagingTimeout(app, 0.3)
        var hit: AXUIElement?
        return AXUIElementCopyElementAtPosition(app, Float(q.x), Float(q.y), &hit) == .success ? hit : nil
    }

    // MARK: Snapping

    /// If the point sits on a real control, returns that control's frame
    /// (AppKit global) so the drawing can lock onto it. The rule lives in
    /// `SnapRule` so the eval scores exactly this behaviour.
    static func snap(_ p: NSPoint, on screen: NSScreen, frontPID: pid_t?) -> NSRect? {
        guard trusted, let hit = element(at: p, frontPID: frontPID) else { return nil }
        let screenArea = screen.frame.width * screen.frame.height
        var el = hit
        for _ in 0..<SnapRule.maxClimb {
            guard let role: String = attr(el, kAXRoleAttribute), SnapRule.climbsPast(role) else { break }
            if let f = frame(el), SnapRule.isSnappable(role: role, pressable: pressable(el), frame: f, screenArea: screenArea) {
                if named(el) || SnapRule.mayBeEmpty(role) {
                    // The field inside a combo box is the combo box, arrow and all.
                    if role == "AXTextField", let parent: AXUIElement = attr(el, kAXParentAttribute),
                       (attr(parent, kAXRoleAttribute) as String?) == "AXComboBox", let pf = frame(parent) { return appKitRect(pf) }
                    return appKitRect(f)
                }
                break   // something invisible on top: look under it
            }
            guard let parent: AXUIElement = attr(el, kAXParentAttribute) else { break }
            el = parent
        }
        return underneath(axPoint(p), pid: pid(hit), screenArea: screenArea).map(appKitRect)
    }

    static func pressable(_ el: AXUIElement) -> Bool {
        var names: CFArray?
        guard AXUIElementCopyActionNames(el, &names) == .success else { return false }
        return (names as? [String])?.contains(kAXPressAction) ?? false
    }

    static func named(_ el: AXUIElement) -> Bool {
        SnapRule.hasName([attr(el, kAXTitleAttribute), attr(el, kAXDescriptionAttribute),
                          attr(el, kAXValueAttribute), attr(el, kAXHelpAttribute)])
    }

    /// The control under whatever the hit test found: down from the app's window at `q`
    /// (AX coordinates), opening only elements that hold the point, within a budget.
    /// A few milliseconds in QGIS, where the window's undrawn title covers four toolbar buttons.
    static func underneath(_ q: CGPoint, pid: pid_t, screenArea: CGFloat) -> CGRect? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        let windows: [AXUIElement] = attr(app, kAXWindowsAttribute) ?? []
        var frontier = windows.filter { frame($0)?.contains(q) ?? false }.prefix(1).map { $0 }
        var seen: [SnapRule.Seen] = []
        var checked = 0
        let deadline = Date().addingTimeInterval(SnapRule.searchBudget)
        while !frontier.isEmpty, checked < SnapRule.searchLimit, Date() < deadline {
            var next: [AXUIElement] = []
            for e in frontier {
                for c in (attr(e, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
                    checked += 1
                    guard let f = frame(c), f.width > 0 || f.height > 0 else { next.append(c); continue }   // a container with no frame
                    guard f.insetBy(dx: -1, dy: -1).contains(q) else { continue }
                    if let role: String = attr(c, kAXRoleAttribute) {
                        seen.append(.init(role: role, frame: f, named: named(c), pressable: !SnapRule.controls.contains(role) && pressable(c)))
                    }
                    next.append(c)
                }
            }
            frontier = next
        }
        return SnapRule.underneath(seen, at: q, screenArea: screenArea)
    }

    /// Opens the line to the front app early, while Claude is thinking, so a search under
    /// a cover later doesn't pay for the first call (around 50 ms after a pause).
    static func warm(pid: pid_t) {
        guard trusted else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        let windows: [AXUIElement] = attr(app, kAXWindowsAttribute) ?? []
        if let w = windows.first { _ = attr(w, kAXChildrenAttribute) as [AXUIElement]? }
    }

    // MARK: Menus

    /// The menus last read from each app, so a question never waits on a slow one.
    private static let menuLock = NSLock()
    nonisolated(unsafe) private static var menuCache: [pid_t: [MenuKeys.Item]] = [:]

    /// The app's menu items with their real shortcuts, read now: a full read when it comes
    /// forward (in the background, ~80–200 ms), a quick one when asked (~15 ms once warm).
    /// Falls back to the last read when this one fails or runs out of time.
    static func menus(pid: pid_t) -> [MenuKeys.Item]? {
        guard trusted else { return nil }
        let t0 = Date()
        let read = readMenus(pid: pid)
        menuLock.lock(); defer { menuLock.unlock() }
        if let read, !read.partial { menuCache[pid] = read.items }
        let out = (read?.partial == false ? read?.items : nil) ?? menuCache[pid] ?? read?.items
        trace(String(format: "Menus: %d items in %.0f ms%@", out?.count ?? 0, Date().timeIntervalSince(t0) * 1000,
                          read == nil ? " (unreadable)" : read!.partial ? " (partial)" : ""))
        return out
    }

    /// Where `path[depth]` is now, in AppKit points: the menu-bar item for depth 0 (where it
    /// is even while a full-screen app hides the bar), an item of an open menu after that.
    /// Nil while its menu is closed: a closed menu's items have no size.
    static func menuItem(_ path: [String], depth: Int, pid: pid_t) -> Shell.MenuSpot? {
        guard trusted, depth < path.count else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        guard var el: AXUIElement = attr(app, kAXMenuBarAttribute) else { return nil }
        for i in 0...depth {
            // Under a menu-bar item or a submenu item sits an AXMenu; its children are the items.
            var kids: [AXUIElement] = attr(el, kAXChildrenAttribute) ?? []
            if i > 0, kids.count == 1, (attr(kids[0], kAXRoleAttribute) as String?) == kAXMenuRole {
                kids = attr(kids[0], kAXChildrenAttribute) ?? []
            }
            let want = MenuKeys.clean(path[i])
            guard let next = kids.first(where: { (attr($0, kAXTitleAttribute) as String?).map(MenuKeys.clean) == want }) else { return nil }
            el = next
        }
        guard let f = frame(el), f.width > 1, f.height > 1 else { return nil }
        var hidden = false
        if depth == 0, let window: AXUIElement = attr(app, kAXFocusedWindowAttribute) {
            hidden = (attr(window, "AXFullScreen") as Bool?) == true
        }
        return Shell.MenuSpot(frame: appKitRect(f), barHidden: hidden)
    }

    /// An item of an open list by its name, in AppKit points: a pop-up button's menu, a combo
    /// box's drop-down, a web page's select. Looked for among the app's open menus and its
    /// windows other than the one holding `control` first, then under that window, within a
    /// budget (1500 elements, 0.2 s), only inside the reach of a list opened from `control`
    /// (800 pt above or below it). Nil while the list is closed, or the app doesn't expose it:
    /// the shell then reads the screen (`Capture.find`).
    static func listItem(_ title: String, near control: CGRect, pid: pid_t) -> CGRect? {
        guard trusted else { return nil }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.1)
        let want = MenuKeys.clean(title).lowercased()
        let reach = control.insetBy(dx: -max(control.width, 200), dy: -800)
        var deadline = Date().addingTimeInterval(0.2)
        var seen = 0
        var loose = false   // a second pass: a row named by the start of the word (pop for population)
        func search(_ el: AXUIElement, depth: Int) -> CGRect? {
            seen += 1
            guard seen <= 1500, depth < 12, Date() < deadline else { return nil }
            let f = frame(el).map(appKitRect)
            if let f, !f.intersects(reach) { return nil }
            // A closed menu has no size, and its items would use up the budget (the Apple and
            // File menus alone, before View); an open one is where a pop-up's items are.
            if (f == nil || f!.width <= 1), (attr(el, kAXRoleAttribute) as String?) == kAXMenuRole { return nil }
            // A row of a list: short, and not the control itself showing its current choice. A Qt
            // pop-up lays its current item over the control and the rest touching it above and
            // below, so only a row whose middle is in the control's is the control.
            if let f, f.height <= 60, f.width > 1, !SnapRule.overControl(f, control) {
                let names: [String?] = [attr(el, kAXTitleAttribute), attr(el, kAXValueAttribute), attr(el, kAXDescriptionAttribute)]
                if names.contains(where: { $0.map { name in
                    let n = MenuKeys.clean(name).lowercased()
                    return n == want || loose && SnapRule.sameWord(n, want)
                } ?? false }) { return f }
            }
            for kid in (attr(el, kAXChildrenAttribute) as [AXUIElement]?) ?? [] {
                if let hit = search(kid, depth: depth + 1) { return hit }
            }
            return nil
        }
        // Open menus and small windows (a list of its own) first, then big windows, the one
        // holding the control last: a big window can use up the budget on its own.
        let focused: AXUIElement? = attr(app, kAXFocusedWindowAttribute)
        let kids: [AXUIElement] = attr(app, kAXChildrenAttribute) ?? []
        func rank(_ el: AXUIElement) -> Int {
            if (attr(el, kAXRoleAttribute) as String?) == kAXMenuRole { return 0 }
            guard let f = frame(el), f.width * f.height > 500 * 500 else { return 0 }
            return focused.map { CFEqual($0, el) } ?? false ? 2 : 1
        }
        let roots = kids.map({ ($0, rank($0)) }).sorted(by: { $0.1 < $1.1 }).map(\.0)
        for pass in [false, true] {
            loose = pass
            seen = 0
            deadline = Date().addingTimeInterval(0.2)
            for root in roots { if let hit = search(root, depth: 0) { return hit } }
        }
        return nil
    }

    /// Submenus that hold the user's documents or the system's, not the app's commands.
    static let privateMenus: Set<String> = ["Open Recent", "Recent Projects", "Recent Files", "Window", "Services"]

    /// The menu bar, one batched attribute read per item, within limits so a huge or hung
    /// app can't stall: 0.25 s per message, 3000 elements, 0.5 s in all, 7 levels.
    private static func readMenus(pid: pid_t) -> (items: [MenuKeys.Item], partial: Bool)? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let bar: AXUIElement = attr(app, kAXMenuBarAttribute) else { return nil }
        let keys = [kAXRoleAttribute, kAXTitleAttribute, kAXChildrenAttribute,
                    "AXMenuItemCmdChar", "AXMenuItemCmdVirtualKey", "AXMenuItemCmdModifiers"] as CFArray
        let deadline = Date().addingTimeInterval(0.5)
        var items: [MenuKeys.Item] = []
        var seen = 0, partial = false
        func walk(_ el: AXUIElement, _ path: [String], _ depth: Int) {
            guard !partial else { return }
            seen += 1
            if seen > 3000 || Date() > deadline { partial = true; return }
            var values: CFArray?
            guard depth < 8, AXUIElementCopyMultipleAttributeValues(el, keys, [], &values) == .success,
                  let v = values as? [Any], v.count == 6 else { return }
            let role = v[0] as? String ?? "", title = v[1] as? String ?? ""
            var here = path
            if role == kAXMenuBarItemRole || role == kAXMenuItemRole {
                // The Apple menu is the system's; recent files and windows are the user's.
                if title.isEmpty || privateMenus.contains(MenuKeys.clean(title)) || (depth == 1 && title == "Apple") { return }
                here.append(title)
                if role == kAXMenuItemRole {
                    items.append(MenuKeys.Item(path: here, chord: chord(char: v[3] as? String, virtualKey: v[4] as? Int, modifiers: v[5] as? Int ?? 0)))
                }
            }
            for child in v[2] as? [AXUIElement] ?? [] { walk(child, here, depth + 1) }
        }
        walk(bar, [], 0)
        return (items, partial)
    }

    /// Function and named keys by virtual key code.
    static let virtualKeys: [Int: String] = [
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7", 100: "F8", 101: "F9", 109: "F10",
        103: "F11", 111: "F12", 105: "F13", 107: "F14", 113: "F15", 106: "F16", 64: "F17", 79: "F18", 80: "F19",
        48: "Tab", 36: "Return", 76: "Return", 53: "Esc", 49: "Space", 51: "Delete", 117: "Delete",
        123: "Left", 124: "Right", 125: "Down", 126: "Up",
    ]

    /// A menu item's shortcut from its accessibility attributes. The modifier bits are
    /// Shift 1, Option 2, Control 4, and 8 for "no ⌘".
    static func chord(char: String?, virtualKey: Int?, modifiers: Int) -> MenuKeys.Chord? {
        var key = char ?? ""
        // Function and arrow keys come as control characters or AppKit's private ones (NSF3FunctionKey…).
        if key.isEmpty || key.unicodeScalars.allSatisfy({ CharacterSet.controlCharacters.contains($0) || (0xF700...0xF8FF).contains($0.value) }) {
            guard let vk = virtualKey, let named = virtualKeys[vk] else { return nil }
            key = named
        }
        var mods: MenuKeys.Chord.Mods = modifiers & 8 == 0 ? .command : []
        if modifiers & 1 != 0 { mods.insert(.shift) }
        if modifiers & 2 != 0 { mods.insert(.option) }
        if modifiers & 4 != 0 { mods.insert(.control) }
        return MenuKeys.Chord(mods, key)
    }

    /// The on/off switch for `name` in System Settings' open list (Screen Recording,
    /// Accessibility and so on), in AppKit coordinates, so setup can ring it.
    static func settingsSwitch(named name: String) -> NSRect? {
        guard trusted, let app = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.systempreferences").first else { return nil }
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.25)
        let toggles: Set<String> = [kAXCheckBoxRole, "AXSwitch", "AXToggle"]
        func label(_ el: AXUIElement) -> String {
            [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute].compactMap { attr(el, $0) as String? }.joined(separator: " ")
        }
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var seen = 0
        while !queue.isEmpty, seen < 4000 {
            let (el, depth) = queue.removeFirst()
            seen += 1
            let role: String = attr(el, kAXRoleAttribute) ?? ""
            if toggles.contains(role), label(el).contains(name), let f = frame(el) { return appKitRect(f) }
            // A row: the app's name as text, with its switch beside it.
            if role == kAXStaticTextRole, (attr(el, kAXValueAttribute) as String?) == name,
               let parent: AXUIElement = attr(el, kAXParentAttribute) {
                var level = parent
                for _ in 0..<3 {
                    let kids: [AXUIElement] = attr(level, kAXChildrenAttribute) ?? []
                    if let sw = kids.first(where: { toggles.contains((attr($0, kAXRoleAttribute) as String?) ?? "") }), let f = frame(sw) {
                        return appKitRect(f)
                    }
                    guard let up: AXUIElement = attr(level, kAXParentAttribute) else { break }
                    level = up
                }
            }
            if depth < 30 { queue += ((attr(el, kAXChildrenAttribute) as [AXUIElement]?) ?? []).map { ($0, depth + 1) } }
        }
        return nil
    }

    // MARK: Context

    private static let textExtensions: Set<String> = [
        "txt", "md", "markdown", "swift", "py", "js", "ts", "tsx", "jsx", "json", "yaml", "yml", "html", "css",
        "c", "h", "m", "cpp", "rs", "go", "rb", "java", "kt", "sh", "toml", "csv", "xml", "sql",
    ]

    /// What's in front: app, window, document, URL, selected text and a short
    /// excerpt of a plain-text document. Returns nil when there's nothing useful.
    static func context(for app: NSRunningApplication?) -> String? { frontContext(for: app).text }

    struct FrontContext {
        var text: String?
        /// The front browser page's host, for matching skills.
        var host: String?
    }

    static func frontContext(for app: NSRunningApplication?) -> FrontContext {
        guard trusted, let app else { return FrontContext() }
        var host: String?
        let root = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(root, 0.4)
        var lines = ["Frontmost app: \(app.localizedName ?? "unknown")"]

        if let window: AXUIElement = attr(root, kAXFocusedWindowAttribute) {
            if let title: String = attr(window, kAXTitleAttribute), !title.isEmpty { lines.append("Window title: \(title)") }
            if let doc: String = attr(window, kAXDocumentAttribute), let url = URL(string: doc) {
                lines.append("Open document: \(url.isFileURL ? url.path : doc)")
                if let excerpt = excerpt(url) { lines.append("Document start:\n\"\"\"\n\(excerpt)\n\"\"\"") }
            }
            if isBrowser(app), let url = webURL(in: window) {
                lines.append("Page URL: \(url)")
                host = URL(string: url)?.host
            }
        }
        if let focused: AXUIElement = attr(root, kAXFocusedUIElementAttribute),
           let selected: String = attr(focused, kAXSelectedTextAttribute),
           !selected.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            // Secrets in the selection (a key, a token) never leave the Mac.
            lines.append("Selected text:\n\"\"\"\n\(Redact.selection(String(selected.prefix(2000))))\n\"\"\"")
        }
        return FrontContext(text: lines.count > 1 ? lines.joined(separator: "\n") : nil, host: host)
    }

    /// Only browsers have a page URL worth searching the window for; in heavy apps
    /// like DaVinci Resolve that search is slow and finds nothing.
    static func isBrowser(_ app: NSRunningApplication?) -> Bool {
        let id = app?.bundleIdentifier?.lowercased() ?? ""
        return ["com.apple.safari", "com.google.chrome", "company.thebrowser", "org.mozilla.firefox", "com.microsoft.edgemac",
                "com.brave.browser", "com.operasoftware", "com.vivaldi", "com.kagi.kagimacos", "ai.perplexity.comet"]
            .contains { id.hasPrefix($0) }
    }

    /// The start of a plain-text document, with secrets taken out.
    static func excerpt(_ url: URL) -> String? {
        guard url.isFileURL, textExtensions.contains(url.pathExtension.lowercased()),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 512_000,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        // The core's rule: no excerpt for a secret-shaped file name, secrets redacted otherwise.
        return Redact.excerpt(String(text.prefix(3000)), fileName: url.lastPathComponent)
    }

    /// Breadth-first search for a web area's URL, with a visit budget so a
    /// huge tree can't stall us.
    private static func webURL(in window: AXUIElement) -> String? {
        var queue = [window]
        var visited = 0
        while !queue.isEmpty, visited < 400 {
            let el = queue.removeFirst()
            visited += 1
            if let role: String = attr(el, kAXRoleAttribute), role == "AXWebArea" {
                if let url: URL = attr(el, kAXURLAttribute) { return url.absoluteString }
            }
            if let children: [AXUIElement] = attr(el, kAXChildrenAttribute) { queue.append(contentsOf: children.prefix(40)) }
        }
        return nil
    }

    // MARK: Typing

    enum InsertOutcome {
        case typed, pasted, copied, refusedSecure

        var message: String {
            switch self {
            case .typed, .pasted: return "Typed it in."
            case .copied: return "Copied to your clipboard. Press ⌘V to paste it."
            case .refusedSecure: return "That looks like a password field, so I left it alone."
            }
        }
    }

    private static let singleLineRoles: Set<String> = ["AXTextField", "AXSearchField", "AXComboBox"]

    /// Puts text into a field: direct AX insertion first, then paste with the
    /// clipboard restored, then clipboard only.
    static func insert(_ text: String, at point: NSPoint?, frontPID: pid_t?) -> InsertOutcome {
        if passwordFieldFocused { return .refusedSecure }
        guard trusted else { return copyOnly(text) }

        var target: AXUIElement?
        if let point, let el = element(at: point, frontPID: frontPID) {
            // Check before focusing: focusing a password field can itself pop up autofill.
            let role: String? = attr(el, kAXRoleAttribute), subrole: String? = attr(el, kAXSubroleAttribute)
            if isSecure(role: role, subrole: subrole) { return .refusedSecure }
            target = el
            AXUIElementSetAttributeValue(el, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        }
        if target == nil {
            let system = AXUIElementCreateSystemWide()
            target = attr(system, kAXFocusedUIElementAttribute)
        }

        var body = text
        if let target {
            let role: String? = attr(target, kAXRoleAttribute)
            let subrole: String? = attr(target, kAXSubroleAttribute)
            if isSecure(role: role, subrole: subrole) { return .refusedSecure }
            if let role, singleLineRoles.contains(role) {
                body = text.components(separatedBy: .newlines).joined(separator: " ")
            }
            // Many apps report success here but do nothing, so check the value changed.
            let before: String? = attr(target, kAXValueAttribute)
            if AXUIElementSetAttributeValue(target, kAXSelectedTextAttribute as CFString, body as CFString) == .success {
                let after: String? = attr(target, kAXValueAttribute)
                if let after, after != before, after.contains(body.prefix(20)) { return .typed }
            }
        }
        return paste(body)
    }

    private static func copyOnly(_ text: String) -> InsertOutcome {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        return .copied
    }

    private static func paste(_ text: String) -> InsertOutcome {
        let pb = NSPasteboard.general
        let saved: [[NSPasteboard.PasteboardType: Data]] = (pb.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { t in item.data(forType: t).map { (t, $0) } })
        }
        pb.clearContents()
        pb.setString(text, forType: .string)

        let src = CGEventSource(stateID: .combinedSessionState)
        let down = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: true)
        let up = CGEvent(keyboardEventSource: src, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)

        // Give the app time to read the clipboard, then put the user's back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
            pb.clearContents()
            let items = saved.map { dict -> NSPasteboardItem in
                let item = NSPasteboardItem()
                for (t, d) in dict { item.setData(d, forType: t) }
                return item
            }
            if !items.isEmpty { pb.writeObjects(items) }
        }
        return .pasted
    }
}

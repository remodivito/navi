import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import WinSDK
import NaviWinGfx
import NaviCore

/// Navi's errands on Windows (Shell.Actions), the twin of the Mac's MacErrands: opening a
/// page, a Settings page, an app or a file straight away, and downloading a file after
/// asking in the caption. What's never done: running an installer, a script or a program
/// from outside Program Files (they're shown selected in Explorer for the user to open),
/// following anything but http, https and ms-settings links, or downloading without a yes.
final class WinErrands: NSObject, Shell.Actions, URLSessionDownloadDelegate {
    private let caption: WinCaption
    private var session: URLSession?
    private var pending: (url: URL, name: String, done: (String?, String?) -> Void)?

    init(caption: WinCaption) { self.caption = caption }

    // MARK: Opening

    func open(_ target: String, with app: String?) -> String? {
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = t.lowercased()
        let named = app.flatMap(Self.application)
        if let app, named == nil { return "there's no app called \(app) on this PC" }
        if lower.hasPrefix("http://") || lower.hasPrefix("https://") {
            guard URL(string: t) != nil else { return "that isn't a valid link" }
            if let named, Self.runsScripts(named) { return "\(app ?? "that app") isn't one Navi opens links in" }
            return named.map { Self.launch($0, argument: t) } ?? Self.shellOpen(t)
        }
        // A Settings page, opened where it's needed.
        if lower.hasPrefix("ms-settings:") { return Self.shellOpen(t) }
        if lower.range(of: #"^[a-z][a-z0-9+.-]+:(?![\\/])"#, options: .regularExpression) != nil || lower.hasPrefix("file:") || lower.hasPrefix("\\\\") {
            return "only web pages (http or https) and Settings pages are opened"
        }
        if let path = Self.path(t) {
            guard let real = Self.realPath(path) else { return "there's no file at \(t)" }
            // Apps that run what they're given (a terminal, a script host) never get a file from Navi,
            // and installers, scripts and programs from elsewhere are only ever shown.
            if named.map(Self.runsScripts) == true || Self.mustNotOpen(real) { return Self.reveal(real) }
            if let named { return Self.launch(named, argument: real) }
            return Self.shellOpen(real)
        }
        guard let found = Self.application(t) else { return "there's no app called \(t) on this PC" }
        return Self.launch(found, argument: nil)
    }

    /// An installed app, as the Start menu lists it: its name and how to start it.
    struct App: Equatable {
        var name: String
        /// The Apps folder's parsing name: an app id ("Microsoft.WindowsCalculator_…!App") or a path.
        var parsing: String
        /// The program, when the app is one (a Store app has none to hand a file to).
        var exe: String? { WinErrands.exe(fromParsing: parsing) }
    }

    /// The Start menu's apps, Store apps included.
    static func apps() -> [App] {
        var out = [UInt16](repeating: 0, count: 1 << 18)
        guard nw_apps(&out, Int32(out.count)) == 0 else { return [] }
        return String(decodingCString: out, as: UTF16.self).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: "\t", maxSplits: 1)
            return parts.count == 2 ? App(name: String(parts[0]), parsing: String(parts[1])) : nil
        }
    }

    /// An installed app by name ("Calculator", "notepad++.exe"): an exact name first, then
    /// the one app whose name contains it (never an uninstaller).
    static func application(_ name: String) -> App? { pick(name, from: apps()) }

    static func pick(_ name: String, from apps: [App]) -> App? {
        let wanted = name.lowercased().replacingOccurrences(of: ".exe", with: "").trimmingCharacters(in: .whitespaces)
        guard !wanted.isEmpty else { return nil }
        if let hit = apps.first(where: { $0.name.lowercased() == wanted }) { return hit }
        if let hit = apps.first(where: { (($0.exe ?? "") as NSString).lastPathComponent.lowercased() == wanted + ".exe" }) { return hit }
        let hits = apps.filter { $0.name.lowercased().contains(wanted) && !$0.name.lowercased().contains("uninstall") }
        return hits.count == 1 ? hits[0] : nil
    }

    /// "{6D809377-…}\\App\\app.exe" (a known folder and a path in it), or a plain path, as a path to an .exe.
    static func exe(fromParsing p: String) -> String? {
        var path = p
        if p.hasPrefix("{"), let close = p.firstIndex(of: "}") {
            guard let folder = knownFolder(String(p[p.index(after: p.startIndex)..<close])) else { return nil }
            path = folder + String(p[p.index(after: close)...])
        }
        return path.lowercased().hasSuffix(".exe") && path.contains("\\") ? path : nil
    }

    /// A known folder's path from its GUID string.
    static func knownFolder(_ guid: String) -> String? {
        var id = GUID()
        guard CLSIDFromString(Array(("{" + guid + "}").utf16) + [0], &id) == S_OK else { return nil }
        var p: PWSTR?
        defer { CoTaskMemFree(p) }
        guard SHGetKnownFolderPath(&id, 0, nil, &p) == S_OK, let p else { return nil }
        return String(decodingCString: p, as: UTF16.self)
    }

    static func downloadsFolder() -> String? { knownFolder("374DE290-123F-4565-9164-39C4925E467B") }
    static func documentsFolder() -> String? { knownFolder("FDD39AD0-238F-46AF-ADB4-6C85480369C7") }

    /// Programs that would run a file or link handed to them: terminals, script hosts, installers.
    static let runners: Set<String> = ["cmd.exe", "powershell.exe", "pwsh.exe", "wt.exe", "windowsterminal.exe", "wscript.exe", "cscript.exe",
                                       "python.exe", "pythonw.exe", "py.exe", "bash.exe", "wsl.exe", "mshta.exe", "msiexec.exe", "rundll32.exe",
                                       "regedit.exe", "reg.exe", "conhost.exe", "java.exe", "javaw.exe", "node.exe", "appinstaller.exe"]

    static func runsScripts(_ app: App) -> Bool {
        if let exe = app.exe { return runners.contains((exe as NSString).lastPathComponent.lowercased()) }
        let name = app.name.lowercased()
        return ["terminal", "command prompt", "powershell", "app installer", "python"].contains { name.contains($0) }
    }

    /// Installers, scripts, links to elsewhere, and programs outside Program Files: shown, never run.
    static let neverRun: Set<String> = ["msi", "msp", "msix", "msixbundle", "appx", "appxbundle", "appinstaller", "application", "appref-ms",
                                        "bat", "cmd", "ps1", "psm1", "psd1", "vbs", "vbe", "js", "jse", "wsf", "wsh", "hta", "jar", "py", "pyw",
                                        "sh", "reg", "scr", "pif", "com", "cpl", "msc", "lnk", "url", "inf", "sys", "dll", "ocx"]

    static func mustNotOpen(_ path: String) -> Bool {
        let ext = (path as NSString).pathExtension.lowercased()
        if neverRun.contains(ext) { return true }
        if ext == "exe" { return !installedPlaces().contains { path.lowercased().hasPrefix($0) } }
        return false
    }

    /// Where installed programs live: Program Files (both), and the per-user Programs folder.
    static func installedPlaces() -> [String] {
        let env = ProcessInfo.processInfo.environment
        return [env["ProgramFiles"], env["ProgramFiles(x86)"], env["LOCALAPPDATA"].map { $0 + "\\Programs" }]
            .compactMap { $0 }.map { $0.lowercased() + "\\" }
    }

    /// A path from what Claude wrote: "C:\…", "%USERPROFILE%\…", "~\…" or "~/…". nil if it isn't one.
    static func path(_ t: String) -> String? {
        var s = t
        if s.hasPrefix("~/") || s.hasPrefix("~\\") || s == "~" {
            s = (ProcessInfo.processInfo.environment["USERPROFILE"] ?? "") + String(s.dropFirst())
        }
        if s.contains("%") {
            var out = [WCHAR](repeating: 0, count: 2048)
            let n = ExpandEnvironmentStringsW(Array(s.utf16) + [0], &out, DWORD(out.count))
            if n > 0 { s = String(decodingCString: out, as: UTF16.self) }
        }
        s = s.replacingOccurrences(of: "/", with: "\\")
        guard s.range(of: #"^[A-Za-z]:\\"#, options: .regularExpression) != nil else { return nil }
        return s
    }

    /// The real file behind a path: "..", links and junctions resolved. nil if there's nothing there.
    static func realPath(_ p: String) -> String? {
        let h = CreateFileW(Array(p.utf16) + [0], 0, DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE), nil,
                            DWORD(OPEN_EXISTING), DWORD(FILE_FLAG_BACKUP_SEMANTICS), nil)
        guard let h, h != INVALID_HANDLE_VALUE else { return nil }
        defer { CloseHandle(h) }
        var out = [WCHAR](repeating: 0, count: 2048)
        let n = GetFinalPathNameByHandleW(h, &out, DWORD(out.count), DWORD(FILE_NAME_NORMALIZED))
        guard n > 0, Int(n) < out.count else { return p }
        var s = String(decodingCString: out, as: UTF16.self)
        if s.hasPrefix("\\\\?\\UNC\\") { s = "\\\\" + s.dropFirst(8) } else if s.hasPrefix("\\\\?\\") { s = String(s.dropFirst(4)) }
        return s
    }

    private static func shellOpen(_ target: String, arguments: String? = nil) -> String? {
        let r = ShellExecuteW(nil, Array("open".utf16) + [0], Array(target.utf16) + [0], arguments.map { Array($0.utf16) + [0] }, nil, SW_SHOWNORMAL)
        return Int(bitPattern: r) > 32 ? nil : "Windows couldn't open it"
    }

    private static func launch(_ app: App, argument: String?) -> String? {
        if let exe = app.exe { return shellOpen(exe, arguments: argument.map { "\"\($0)\"" }) }
        // A Store app: started as the Start menu starts it. A file goes to its usual app instead.
        if let argument, argument.contains(":\\") {
            trace("\(app.name) can't be handed a file: opening it in its usual app.")
            return shellOpen(argument)
        }
        let r = argument.map { nw_launch_app(Array(app.parsing.utf16) + [0], Array($0.utf16) + [0]) }
            ?? nw_launch_app(Array(app.parsing.utf16) + [0], nil)
        return r == 0 ? nil : "Windows couldn't start \(app.name)"
    }

    /// Shows the file selected in Explorer: nothing is opened or run.
    @discardableResult
    static func reveal(_ path: String) -> String? {
        trace("Shown in Explorer, not opened: \((path as NSString).lastPathComponent)")
        return nw_reveal(Array(path.utf16) + [0]) == 0 ? nil : "Explorer couldn't show it"
    }

    // MARK: Keeping

    /// Copies, saves a note (a Markdown file in Documents\Navi) or sets a reminder (a Windows
    /// notification at that time, in the installed app).
    func keep(_ k: Keep, done given: @escaping (String?, String?) -> Void) {
        // A failure is shown, not only traced: the user asked for it and Claude's words say it's done (M43).
        let done: (String?, String?) -> Void = { [weak self] said, problem in
            if said == nil, let problem { self?.caption.setKicker(Self.couldNotKeep(k.kind, problem)) }
            given(said, problem)
        }
        switch k.kind {
        case .copy:
            // The engine's kicker then says what was copied (Keep.copiedKicker).
            guard Self.copy(k.text) else { return done(nil, "the clipboard was busy") }
            done("Copied", nil)
        case .note:
            let title = (k.detail ?? String(k.text.prefix(40))).trimmingCharacters(in: .whitespacesAndNewlines)
            do {
                let saved = try Self.saveNote(title: title, body: k.text)
                caption.setKicker("SAVED TO DOCUMENTS · NAVI")
                trace("Note saved: \((saved as NSString).lastPathComponent)")
                done("Saved to Documents\\Navi: \(title)", nil)
            } catch {
                done(nil, "the note couldn't be saved: \(error.localizedDescription)")
            }
        case .remind:
            guard let detail = k.detail, let when = Self.date(detail) else { return done(nil, "there's no time to remind at") }
            guard when > Date() else { return done(nil, "that time has passed") }
            let r = nw_schedule_toast(Array(Self.toast(k.text, at: when, timed: detail.contains(":")).utf16) + [0], Int64(when.timeIntervalSince1970))
            if r == 0 {
                caption.setKicker("REMINDER SET")
                done("Reminder set", nil)
            } else if r == 2 {
                done(nil, Self.notificationsOff)
            } else if UInt32(bitPattern: r) == 0x80073D54 {   // APPMODEL_ERROR_NO_PACKAGE
                done(nil, "reminders work in the installed Navi; this build can't set one")
            } else {
                done(nil, "Windows didn't set the reminder")
            }
        }
    }

    static let notificationsOff = "turn on Navi's notifications in Windows Settings › System › Notifications"

    /// The kicker for a keep that failed: what didn't happen, then why.
    static func couldNotKeep(_ kind: Keep.Kind, _ problem: String) -> String {
        let what: String
        switch kind {
        case .copy: what = "COULDN'T COPY"
        case .note: what = "COULDN'T SAVE THE NOTE"
        case .remind: what = "COULDN'T SET THE REMINDER"
        }
        return (what + " · " + problem).uppercased()
    }

    static func copy(_ text: String) -> Bool {
        guard OpenClipboard(nil) else { return false }
        defer { CloseClipboard() }
        EmptyClipboard()
        let units = Array(text.utf16) + [0]
        guard let mem = GlobalAlloc(UINT(GMEM_MOVEABLE), SIZE_T(units.count * 2)), let p = GlobalLock(mem) else { return false }
        units.withUnsafeBytes { p.copyMemory(from: $0.baseAddress!, byteCount: $0.count) }
        GlobalUnlock(mem)
        return SetClipboardData(UINT(CF_UNICODETEXT), mem) != nil
    }

    /// A Markdown file in Documents\Navi, named for the title, never overwriting one. Returns its path.
    static func saveNote(title: String, body: String) throws -> String {
        guard let docs = documentsFolder() else { throw CocoaError(.fileNoSuchFile) }
        let folder = docs + "\\Navi"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let safe = String(title.map { "<>:\"/\\|?*".contains($0) || $0.asciiValue.map { $0 < 32 } == true ? "-" : $0 })
            .trimmingCharacters(in: CharacterSet(charactersIn: " .")).prefix(80)
        let path = unused(folder + "\\" + (safe.isEmpty ? "Note" : String(safe)) + ".md")
        try ("# " + title + "\n\n" + body + "\n").write(toFile: path, atomically: true, encoding: .utf8)
        return path
    }

    /// The path, or "name (2).ext", "name (3).ext"… as Explorer names copies, whichever is free.
    static func unused(_ path: String) -> String {
        let fm = FileManager.default
        guard fm.fileExists(atPath: path) else { return path }
        let dir = (path as NSString).deletingLastPathComponent, file = (path as NSString).lastPathComponent
        let base = (file as NSString).deletingPathExtension, ext = (file as NSString).pathExtension
        var n = 2
        while true {
            let next = dir + "\\" + "\(base) (\(n))" + (ext.isEmpty ? "" : ".\(ext)")
            if !fm.fileExists(atPath: next) { return next }
            n += 1
        }
    }

    /// "2026-10-30 09:00", "2026-10-30T09:00" or "2026-10-30" (a day: 9 in the morning).
    static func date(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for format in ["yyyy-MM-dd HH:mm", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd"] {
            f.dateFormat = format
            if let d = f.date(from: s.trimmingCharacters(in: .whitespaces)) {
                return format == "yyyy-MM-dd" ? d.addingTimeInterval(9 * 3600) : d
            }
        }
        return nil
    }

    static func toast(_ text: String, at when: Date, timed: Bool) -> String {
        func esc(_ s: String) -> String {
            s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        return "<toast scenario=\"reminder\"><visual><binding template=\"ToastGeneric\"><text>Navi reminder</text><text>\(esc(text))</text>"
            + "</binding></visual><actions><action content=\"Done\" arguments=\"dismiss\" activationType=\"system\"/></actions></toast>"
    }

    // MARK: Downloading

    /// A file bigger than this isn't offered, and a download that grows past it is stopped.
    static let sizeCap: Int64 = 2_000_000_000
    /// Bumped by `cancel()` and each new offer: a HEAD answer or a download from before is dropped.
    private var generation = 0
    /// The engine's callback for the offer under way, so `cancel()` can answer it.
    private var pendingDone: ((String?, String?) -> Void)?
    private var task: URLSessionDownloadTask?

    /// Esc: the offer goes and a download under way stops (decision 13). The engine hears
    /// "cancelled", so nothing carries on from a file that never landed.
    func cancel() {
        generation += 1
        let wasBusy = task != nil || pendingDone != nil
        task?.cancel()
        task = nil
        session?.invalidateAndCancel()
        session = nil
        pending = nil
        caption.onOfferChoice = nil
        caption.endOffer()
        if let done = pendingDone { pendingDone = nil; done(nil, "cancelled") }
        if wasBusy { trace("Download cancelled.") }
    }

    /// Answers the engine once, unless `cancel()` already did.
    private func finish(_ gen: Int, _ path: String?, _ problem: String?) {
        guard gen == generation, let done = pendingDone else { return }
        pendingDone = nil
        done(path, problem)
    }

    /// A new turn started while an offer was still asking: put it away, unanswered.
    func cancelOffer() {
        guard caption.offer?.phase == .asking else { return }
        caption.onOfferChoice = nil
        caption.endOffer()
        pendingDone = nil   // the engine forgets this offer itself
        trace("Download offer put away: a new turn started.")
    }

    func offerDownload(_ link: String, done: @escaping (String?, String?) -> Void) {
        guard var url = URL(string: link), url.scheme?.lowercased() == "https" else {
            return done(nil, "only secure (https) links are downloaded")
        }
        url = Self.direct(url)
        generation += 1   // a new offer replaces an old one's callback
        let gen = generation
        pendingDone = done
        let done: (String?, String?) -> Void = { [weak self] path, problem in self?.finish(gen, path, problem) }
        // Ask the server for its size and name first, but don't keep the question waiting long.
        var head = URLRequest(url: url, timeoutInterval: 4)
        head.httpMethod = "HEAD"
        URLSession.shared.dataTask(with: head) { [weak self] _, response, _ in
            let http = response as? HTTPURLResponse
            // Where it really comes from, after any redirects: that's the host the card names.
            let final = http?.url ?? url
            let size = (http?.expectedContentLength).flatMap { $0 > 0 ? $0 : nil }
            let name = Self.fileName(for: final, response: http)
            DispatchQueue.main.async {
                guard let self, gen == self.generation else { return }   // Esc came first
                guard final.scheme?.lowercased() == "https" else { return done(nil, "the link redirects to an insecure address") }
                if let size, size > Self.sizeCap { return done(nil, "the file is too big (over 2 GB)") }
                let host = final.host ?? "the web"
                trace("Offering a download: \(name) from \(host)\(size.map { " (\($0) bytes)" } ?? "")", content: true)
                guard self.caption.isShowing else { return done(nil, "the caption had gone, so the offer couldn't be shown") }
                self.caption.offer(file: name, size: size, from: host)
                self.caption.onOfferChoice = { [weak self] yes in
                    guard let self else { return }
                    self.caption.onOfferChoice = nil
                    guard yes else {
                        trace("Download declined.")
                        self.caption.endOffer()
                        return done(nil, "they said not now")
                    }
                    self.fetch(url, name: name, gen: gen, done: done)
                }
            }
        }.resume()
    }

    private func fetch(_ url: URL, name: String, gen: Int, done: @escaping (String?, String?) -> Void) {
        caption.setOffer(.downloading, progress: 0)
        pending = (url, name, done)
        let s = URLSession(configuration: .default, delegate: self, delegateQueue: OperationQueue.main)
        session = s
        let t = s.downloadTask(with: url)
        task = t
        t.resume()
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard session === self.session else { return }
        // A file that turns out bigger than it said is stopped at the cap.
        if totalBytesWritten > Self.sizeCap { downloadTask.cancel(); return }
        guard totalBytesExpectedToWrite > 0 else { return }
        caption.setOffer(.downloading, progress: Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // Cancelled with Esc: nothing carries on from it.
        guard session === self.session, let p = pending else { return }
        pending = nil
        task = nil
        // A redirect mid-download must not have dropped to plain http.
        if let final = downloadTask.response?.url, final.scheme?.lowercased() != "https" {
            return failed("it redirected to an insecure address", done: p.done)
        }
        if let code = (downloadTask.response as? HTTPURLResponse)?.statusCode, !(200..<300).contains(code) {
            return failed("the site answered \(code)", done: p.done)
        }
        do {
            let saved = try Self.keep(location, as: p.name, from: p.url)
            trace("Downloaded to \(saved)", content: true)
            caption.setOffer(.saved)
            let gen = generation
            // A moment to see it landed, then Navi carries on from it.
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
                guard let self, gen == self.generation else { return }
                self.caption.endOffer()
                if Self.mustNotOpen(saved) { Self.reveal(saved) }
                p.done(saved, nil)
            }
        } catch {
            failed(error.localizedDescription, done: p.done)
        }
        session.finishTasksAndInvalidate()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard session === self.session, let error, let p = pending else { return }
        pending = nil
        self.task = nil
        failed(error.localizedDescription, done: p.done)
        session.finishTasksAndInvalidate()
    }

    private func failed(_ why: String, done: (String?, String?) -> Void) {
        trace("Download failed: \(why)")
        caption.setOffer(.failed("Couldn't download it: \(why)"))
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in self?.caption.endOffer() }
        done(nil, why)
    }

    /// A GitHub "blob" page is the file's web page; the raw file is what's wanted.
    static func direct(_ url: URL) -> URL {
        guard url.host == "github.com", url.path.contains("/blob/") else { return url }
        let parts = url.path.split(separator: "/", omittingEmptySubsequences: true)
        guard parts.count >= 5, parts[2] == "blob" else { return url }
        let raw = "https://raw.githubusercontent.com/\(parts[0])/\(parts[1])/" + parts[3...].joined(separator: "/")
        return URL(string: raw) ?? url
    }

    static func fileName(for url: URL, response: HTTPURLResponse?) -> String {
        var name = url.lastPathComponent
        if let cd = response?.value(forHTTPHeaderField: "Content-Disposition"),
           let r = cd.range(of: #"filename="?([^";]+)"?"#, options: .regularExpression) {
            let n = String(cd[r]).replacingOccurrences(of: #"^filename="?|"$"#, with: "", options: .regularExpression)
            if !n.isEmpty { name = n }
        }
        // No folders, and nothing Windows won't allow in a name.
        name = (name.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent
        name = String(name.map { "<>:\"|?*".contains($0) ? "-" : $0 }).trimmingCharacters(in: CharacterSet(charactersIn: " ."))
        return name.isEmpty || name == "/" ? "download" : name
    }

    /// Moves the download into Downloads under a name that doesn't overwrite anything, marked
    /// as downloaded from the internet (Mark of the Web) before it's anywhere Explorer shows it.
    static func keep(_ temp: URL, as name: String, from source: URL) throws -> String {
        guard let downloads = downloadsFolder() else { throw CocoaError(.fileNoSuchFile) }
        let dest = unused(downloads + "\\" + name)
        // Belt and braces: whatever the name, the file lands inside Downloads.
        guard (dest as NSString).deletingLastPathComponent.lowercased() == downloads.lowercased() else {
            throw NSError(domain: "Navi", code: 1, userInfo: [NSLocalizedDescriptionKey: "that file name points outside Downloads"])
        }
        if !markOfTheWeb(temp.path, from: source) { trace("Download: couldn't mark it as from the internet before the move.") }
        try FileManager.default.moveItem(atPath: temp.path, toPath: dest)
        // A move that lost the stream (another drive without NTFS, say): mark it where it landed.
        if !hasMarkOfTheWeb(dest), !markOfTheWeb(dest, from: source) {
            trace("Download: \((dest as NSString).lastPathComponent) isn't marked as from the internet; Windows won't warn before it opens.", content: true)
        }
        return dest
    }

    static func hasMarkOfTheWeb(_ path: String) -> Bool {
        ((try? String(contentsOfFile: path + ":Zone.Identifier", encoding: .utf8)) ?? "").contains("ZoneId=3")
    }

    /// The Zone.Identifier stream Windows reads to treat a file as from the internet (zone 3).
    @discardableResult
    static func markOfTheWeb(_ path: String, from source: URL) -> Bool {
        var host = source
        if var c = URLComponents(url: source, resolvingAgainstBaseURL: false) { c.path = "/"; c.query = nil; c.fragment = nil; host = c.url ?? source }
        let text = "[ZoneTransfer]\r\nZoneId=3\r\nReferrerUrl=\(host.absoluteString)\r\nHostUrl=\(source.absoluteString)\r\n"
        let h = CreateFileW(Array((path + ":Zone.Identifier").utf16) + [0], DWORD(GENERIC_WRITE), 0, nil, DWORD(CREATE_ALWAYS), DWORD(FILE_ATTRIBUTE_NORMAL), nil)
        guard let h, h != INVALID_HANDLE_VALUE else { return false }
        defer { CloseHandle(h) }
        let bytes = Array(text.utf8)
        var written: DWORD = 0
        return WriteFile(h, bytes, DWORD(bytes.count), &written, nil) && Int(written) == bytes.count
    }
}

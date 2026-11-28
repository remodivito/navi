import AppKit
import WebKit

/// The paper note beside the app: a reply sketches on it ([SKETCH:title]<<<program>>>) while
/// it talks. Each piece is the statements of one `say`, run by the sketch engine
/// (`Resources/Shared/sketch/engine.js`) in the note's web view and
/// drawn across the time its words take to read. Lamplit paper, Navi's ink, the handwriting
/// font; dragged by its paper, closed with its dot, put away when the lesson ends or a new
/// question comes.
final class NoteCard: NSObject, Shell.NoteCard, WKScriptMessageHandler, WKNavigationDelegate {
    var isShown: Bool { panel.isVisible && !fadingOut }
    /// Where the lesson app's window is (AppKit points), for placing the note beside it.
    var windowFrame: (() -> NSRect?)?

    private let panel: NSPanel
    private let paper = DragView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let closeDot = NSButton()
    private let web: WKWebView
    private static let width: CGFloat = 400, pad: CGFloat = 20, header: CGFloat = 36, maxBody: CGFloat = 700   // 360 of sheet, the engine's W
    private var bodyHeight: CGFloat = 80
    private var ready = false
    private var queued: [String] = []
    private var fadingOut = false
    private var hideGen = 0
    private var lastState: [String] = []
    private var shownTitle: String?
    /// The screenshots a piece may draw on, set by the core before each piece.
    private var screens: [Shell.SketchScreen] = []
    /// What a sketch draws on the screen itself: a clear layer over each display.
    private let screenLayer = ScreenSketch()
    /// A `pause()` waiting for "go on".
    private var waiters: [CheckedContinuation<Void, Never>] = []
    /// Lookups already answered this run, by "kind|key", as the JavaScript to hand them over.
    private static var lookedUp: [String: String] = [:]
    private var plansSeen = 0
    /// A `before_after`'s "after" crops, waiting for a step taken or "go on".
    private var afterCrops: [String] = []
    /// The paper's colours: lamplight, a dark ink, Navi's blue for the one accent.
    static let paper = NSColor(calibratedRed: 1.0, green: 0.969, blue: 0.918, alpha: 1)   // #FFF7EA, the lamp token
    static let inkOnPaper = NSColor(calibratedRed: 0.165, green: 0.149, blue: 0.133, alpha: 1)

    override init() {
        panel = NSPanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 200),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        let config = WKWebViewConfiguration()
        web = WKWebView(frame: .zero, configuration: config)
        super.init()
        config.userContentController.add(self, name: "navi")
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.becomesKeyOnlyIfNeeded = true
        panel.hidesOnDeactivate = false

        paper.wantsLayer = true
        paper.layer?.backgroundColor = Self.paper.cgColor
        paper.layer?.cornerRadius = 14
        paper.layer?.borderWidth = 1
        paper.layer?.borderColor = NSColor.black.withAlphaComponent(0.08).cgColor
        // A touch of lamplight falling from the top.
        let sheen = CAGradientLayer()
        sheen.colors = [NSColor.white.withAlphaComponent(0.55).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
        sheen.cornerRadius = 14
        paper.layer?.addSublayer(sheen)
        paper.sheen = sheen
        panel.contentView = paper

        titleLabel.font = OverlayView.writingFont(size: 16)
        titleLabel.textColor = Self.inkOnPaper.withAlphaComponent(0.9)
        titleLabel.lineBreakMode = .byTruncatingTail
        paper.addSubview(titleLabel)
        closeDot.title = "×"
        closeDot.isBordered = false
        closeDot.font = Look.ui(15)
        closeDot.contentTintColor = Self.inkOnPaper.withAlphaComponent(0.45)
        closeDot.target = self
        closeDot.action = #selector(closeTapped)
        closeDot.toolTip = "Put the note away"
        paper.addSubview(closeDot)

        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = self
        paper.addSubview(web)
        web.loadHTMLString(Self.page(), baseURL: nil)
    }

    // MARK: Shell.NoteCard

    func show(title: String?, program: String, append: Bool, reading: TimeInterval, on screen: ScreenID) {
        let fresh = !append || !isShown
        if fresh {
            // A sketch that writes its own heading would say it twice: the bar stays bare then.
            titleLabel.stringValue = program.contains("heading(") ? "" : (title ?? "")
            shownTitle = title
            plansSeen = 0
            afterCrops = []
            goOn()
            run("navi.reset(\(Self.json(title ?? "")))")
            bodyHeight = 80
            place(on: Capture.screen(screen) ?? NSScreen.main ?? NSScreen.screens[0])
        }
        run("navi.piece(\(Self.json(program)), \(max(0.3, reading)))")
        panel.sharingType = Settings.shared.showInRecordings ? .readOnly : .none
        hideGen += 1
        if !panel.isVisible || fadingOut {
            fadingOut = false
            if !panel.isVisible {
                panel.alphaValue = 0
                panel.orderFrontRegardless()
            }
            Fade.window(panel, to: 1, over: Look.Motion.base, name: "The note card")
            let f = panel.frame
            trace("Note card at \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height)) on \(panel.screen.map { "\(Int($0.frame.minX)),\(Int($0.frame.minY)) \(Int($0.frame.width))×\(Int($0.frame.height))" } ?? "no screen"), visible \(panel.isVisible)")
        }
    }

    func hide() {
        guard panel.isVisible, !fadingOut else { return }
        fadingOut = true
        hideGen += 1
        let gen = hideGen
        Fade.window(panel, to: 0, over: Look.Motion.quick, name: "The note card") { [weak self] in
            guard let self, self.hideGen == gen else { return }
            self.fadingOut = false
            self.panel.orderOut(nil)
            self.run("navi.reset('')")
            self.lastState = []
        }
        goOn()
        afterCrops = []
        screenLayer.clear()
    }

    func stepTaken(_ label: String) {
        guard isShown else { return }
        lookAfter()
    }


    func finishNow() {
        if isShown { run("navi.finishNow()") }
        if !waiters.isEmpty { goOn() }
    }
    func state() -> [String] { isShown ? lastState : [] }
    var title: String? { isShown ? shownTitle : nil }
    func setScreens(_ screens: [Shell.SketchScreen]) { self.screens = screens }
    func clearScreen() { screenLayer.clear() }

    func waitForUser() async {
        guard isShown else { return }
        run("navi.askGoOn()")
        await withCheckedContinuation { waiters.append($0) }
    }

    /// "go on" was clicked, or there's nothing left to wait for: the paused sentence moves on.
    private func goOn() {
        let w = waiters
        waiters = []
        w.forEach { $0.resume() }
        run("navi.goneOn()")
    }

    @objc private func closeTapped() { hide() }

    // MARK: Placing and sizing

    /// Beside the lesson app's window: to its right with room, else to its left, else just
    /// inside its right edge; with no window known, the top right of the screen. Only when
    /// the note opens, so one that's been dragged stays where it was put.
    private func place(on screen: NSScreen) {
        let f = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let w = Self.width, h = Self.header + bodyHeight + Self.pad
        var origin = NSPoint(x: f.maxX - w, y: f.maxY - h)
        if let win = windowFrame?(), win.width > 0 {
            let top = min(win.maxY, f.maxY) - h
            if win.maxX + 12 + w <= f.maxX { origin = NSPoint(x: win.maxX + 12, y: top) }
            else if win.minX - 12 - w >= f.minX { origin = NSPoint(x: win.minX - 12 - w, y: top) }
            else { origin = NSPoint(x: min(win.maxX, f.maxX) - w - 12, y: top) }
        }
        // Always on this screen, whatever the window said.
        origin.x = min(max(f.minX, origin.x), f.maxX - w)
        origin.y = min(max(f.minY, origin.y), f.maxY - h)
        panel.setFrame(NSRect(origin: origin, size: NSSize(width: w, height: h)), display: false)
        layout()
    }

    private func layout() {
        let w = Self.width, h = Self.header + bodyHeight + Self.pad
        var frame = panel.frame
        let grew = h - frame.height
        frame.origin.y -= grew   // the top edge stays where it is; the note grows downward
        frame.size.height = h
        if let s = panel.screen, frame.minY < s.visibleFrame.minY + 12 { frame.origin.y = s.visibleFrame.minY + 12 }
        panel.setFrame(frame, display: true)
        paper.frame = NSRect(x: 0, y: 0, width: w, height: h)
        paper.sheen?.frame = CGRect(x: 0, y: h - 60, width: w, height: 60)
        titleLabel.frame = NSRect(x: Self.pad, y: h - Self.header + 8, width: w - Self.pad * 2 - 24, height: 20)
        closeDot.frame = NSRect(x: w - Self.pad - 16, y: h - Self.header + 8, width: 20, height: 20)
        web.frame = NSRect(x: Self.pad, y: Self.pad - 4, width: w - Self.pad * 2, height: bodyHeight)
    }

    // MARK: The page

    private func run(_ js: String) {
        guard ready else { queued.append(js); return }
        // `; undefined`: a call that returns a promise would otherwise be reported as an unsupported result.
        web.evaluateJavaScript(js + "; undefined") { _, error in if let error { trace("Note card: \(error.localizedDescription)") } }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        ready = true
        let pending = queued
        queued = []
        pending.forEach(run)
    }

    /// The page reports the sheet's height and the parts as the sketch grows, and any trouble.
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let dict = message.body as? [String: Any] else { return }
        if let h = dict["height"] as? Double {
            bodyHeight = min(Self.maxBody, max(60, CGFloat(h)))
            if panel.isVisible { layout() }
        }
        if let s = dict["state"] as? [String] { lastState = s }
        if dict["goOn"] != nil {
            trace("Sketch: go on")
            goOn()
            lookAfter()   // "do it, then go on": the after is the screen now
        }
        if let d = dict["drag"] as? [Double], d.count == 2 {
            panel.setFrameOrigin(NSPoint(x: panel.frame.minX + d[0], y: panel.frame.minY - d[1]))
        }
        if let plans = dict["plan"] as? [String], plans.count > plansSeen {
            for p in plans[plansSeen...] { trace("Sketch plan: \(p)", content: true) }
            plansSeen = plans.count
        }
        if let l = dict["lookup"] as? [String: Any], let kind = l["kind"] as? String, let key = l["key"] as? String { lookUp(kind, key) }
        if let sc = dict["screen"] as? [String: Any], let marks = sc["marks"] as? [[String: Any]] { drawOnScreen(marks, reading: sc["dur"] as? Double ?? 0.6) }
        if let e = dict["error"] as? String, !e.isEmpty { trace("Sketch: \(e)", content: true) }
        if let r = dict["report"] as? String, !r.isEmpty { trace("Sketch layout: \(r)") }
    }

    // MARK: Looking things up, drawing on the screen

    /// A `before_after` crop of the real screen: "before" now; "after" once a step is taken or
    /// "go on" is clicked. Keys are "before|after:<screen>:x,y,w,h" in that screenshot's pixels.
    private func crop(_ key: String) {
        if key.hasPrefix("after:") { if !afterCrops.contains(key) { afterCrops.append(key) }; return }
        supplyCrop(key, after: 0)
    }

    private func lookAfter() {
        let keys = afterCrops
        afterCrops = []
        keys.forEach { supplyCrop($0, after: 0.6) }   // a moment for what the click opened to settle
    }

    private func supplyCrop(_ key: String, after delay: Double) {
        let parts = key.split(separator: ":").map(String.init)
        let n = parts.count == 3 ? parts[2].split(separator: ",").compactMap { Double($0) } : []
        guard n.count == 4, let index = Int(parts[1]),
              let shot = screens.first(where: { $0.index == index }) ?? (index == 1 ? screens.first : nil),
              let screen = Capture.screen(shot.screen) else { trace("Sketch: no screen for \(key)"); return }
        let rect = CGRect(x: n[0] * shot.scale, y: n[1] * shot.scale, width: n[2] * shot.scale, height: n[3] * shot.scale)
        Task { @MainActor in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard self.isShown else { return }
            guard let image = await Capture.crop(screen, rect),
                  let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
                trace("Sketch: couldn't look at the screen for \(parts[0])")
                return
            }
            self.run("navi.supply('crop', \(Self.json(key)), {src: \(Self.json("data:image/png;base64," + png.base64EncodedString()))})")
            trace("Sketch: \(parts[0]) of screen \(index)")
        }
    }

    /// A photo or a molecule the sketch asked for, fetched here (never by the page) and handed back.
    private func lookUp(_ kind: String, _ key: String) {
        let id = kind + "|" + key
        if kind == "crop" { crop(key); return }   // the screen, not the web: never looked up online
        if let js = Self.lookedUp[id] { run(js); return }
        guard Settings.shared.lookUpOnline else {
            trace("Sketch: not looking up \(kind) (off in Settings)")
            run("navi.supply(\(Self.json(kind)), \(Self.json(key)), null)")
            return
        }
        Task { @MainActor in
            let started = Date()
            var data = "null"
            if kind == "photo", let p = await SketchLookup.photo(key, fetch: Self.fetch) {
                data = "{\"src\": \(Self.json(p.dataURL)), \"credit\": \(Self.json(p.credit))}"
                trace("Sketch: photo for \"\(key)\" (\(p.credit)) in \(String(format: "%.1f", Date().timeIntervalSince(started)))s", content: true)
            } else if kind == "molecule" {
                let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
                if parts.count == 2, let m = await SketchLookup.molecule(parts[1], threeD: parts[0] == "3d", fetch: Self.fetch) {
                    data = m
                    trace("Sketch: molecule \"\(parts[1])\" in \(String(format: "%.1f", Date().timeIntervalSince(started)))s", content: true)
                }
            }
            if data == "null" { trace("Sketch: nothing found for \(kind) \"\(key)\"", content: true) }
            let js = "navi.supply(\(Self.json(kind)), \(Self.json(key)), \(data))"
            if data != "null" { Self.lookedUp[id] = js }
            self.run(js)
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.httpAdditionalHeaders = ["User-Agent": "Navi/\(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev") (https://github.com/remodivito/navi; sketch pictures)"]
        return URLSession(configuration: c)
    }()

    private static func fetch(_ url: URL) async throws -> (data: Data, mime: String?) {
        let (data, response) = try await session.data(from: url)
        guard (response as? HTTPURLResponse)?.statusCode ?? 0 < 400 else { throw URLError(.badServerResponse) }
        return (data, response.mimeType)
    }

    /// screen.ring(…) and the rest: on the display of the screenshot each names, its pixels in points.
    private func drawOnScreen(_ marks: [[String: Any]], reading: Double) {
        let byScreen = Dictionary(grouping: marks) { $0["screen"] as? Int ?? 1 }
        for (index, group) in byScreen {
            guard let shot = screens.first(where: { $0.index == index }) ?? (index == 1 ? screens.first : nil),
                  let screen = Capture.screen(shot.screen) else { trace("Sketch: no screen \(index) to draw on"); continue }
            // The note itself, on that layer (top-left origin): words put where it sits step off it.
            let f = panel.frame
            let avoid = panel.isVisible && screen.frame.intersects(f)
                ? CGRect(x: f.minX - screen.frame.minX, y: screen.frame.maxY - f.maxY, width: f.width, height: f.height) : nil
            screenLayer.draw(group, on: screen, scale: shot.scale, reading: reading, avoid: avoid)
            trace("Sketch: \(group.count) mark\(group.count == 1 ? "" : "s") on screen \(index)")
        }
    }

    static func json(_ s: String) -> String {
        (try? JSONSerialization.data(withJSONObject: [s])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    /// A shared resource, from the app's bundle or the source tree (a debug build).
    static func shared(_ name: String) -> Data? {
        var candidates = [Bundle.main.resourceURL?.appendingPathComponent(name)].compactMap { $0 }
        var dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        for _ in 0..<4 { dir = dir.deletingLastPathComponent(); candidates.append(dir.appendingPathComponent("Resources/" + name)) }
        for url in candidates { if let data = try? Data(contentsOf: url) { return data } }
        return nil
    }

    /// The paper's page: the hand font, the engine, and `navi.piece` / `finishNow` / `reset`,
    /// which drive one engine session on the sheet and report its height and parts.
    static func page() -> String {
        let font = shared("Fonts/PatrickHand-Regular.ttf").map { "@font-face{font-family:'Hand';src:url(data:font/ttf;base64,\($0.base64EncodedString())) format('truetype')}" } ?? ""
        let engine = shared("Shared/sketch/engine.js").flatMap { String(data: $0, encoding: .utf8) } ?? "window.Sketch=null;"
        return """
        <!doctype html><html><head><meta charset="utf-8"><style>
        \(font)
        html,body{margin:0;background:transparent;overflow:hidden}
        svg{width:360px;display:block;font-family:'Hand','Patrick Hand',sans-serif;overflow:visible}
        #go{display:none;position:absolute;right:6px;bottom:4px;font:17px 'Hand','Patrick Hand',sans-serif;color:#FFFBF2;background:#3D85FF;
          border:0;border-radius:14px;padding:3px 14px 4px;cursor:pointer;box-shadow:0 1px 3px rgba(42,38,34,.25)}
        #go:hover{background:#2F6FE4}
        </style></head><body><svg id="s" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 360 80"></svg>
        <button id="go">go on ›</button>
        <script>\(engine)</script>
        <script>
        const s = document.getElementById('s'), go = document.getElementById('go');
        const post = m => { try { window.webkit.messageHandlers.navi.postMessage(m); } catch (e) {} };
        let session = null, waiting = false;
        // the sheet, and room under it for "go on" while a pause waits
        function fit(h) { s.setAttribute('viewBox', '0 0 360 ' + h); s.style.height = h + 'px'; return h + (waiting ? 36 : 0); }
        function open(title) {
          if (session) session.stop();
          session = Sketch.session({ svg: s, title,
            onHeight: h => post({ height: fit(h), state: session ? session.state() : [] }),
            onError: e => post({ error: String(e) }),
            onLookup: (kind, key) => post({ lookup: { kind, key } }),
            onScreen: (marks, dur) => post({ screen: { marks, dur } }) });
          session.reset(title);
        }
        go.onclick = () => { navi.goneOn(); post({ goOn: true }); };
        // dragging the paper moves the note: anywhere but a molecule (which turns) or a button
        let held = null;
        document.addEventListener('pointerdown', e => { if (e.button !== 0 || e.target.closest('[data-grab], button')) return; held = [e.screenX, e.screenY]; try { e.target.setPointerCapture(e.pointerId); } catch (err) {} });
        document.addEventListener('pointermove', e => { if (!held) return; post({ drag: [e.screenX - held[0], e.screenY - held[1]] }); held = [e.screenX, e.screenY]; });
        document.addEventListener('pointerup', () => { held = null; });
        window.navi = {
          reset(title) { open(title || ''); },
          async piece(code, reading) { if (!session) open(''); const r = await session.piece(code, reading);
            post({ height: fit(session.height()), state: session.state(), plan: r.plan || [], error: r.error || '', report: r.report && (r.report.overlaps || r.report.moved || r.report.clamped) ? JSON.stringify(r.report) : '' }); },
          finishNow() { if (session) session.finishNow(); },
          state() { return session ? session.state() : []; },
          supply(kind, key, data) { if (session) session.supply(kind, key, data); },
          askGoOn() { waiting = true; go.style.display = 'block'; if (session) post({ height: fit(session.height()) }); },
          goneOn() { if (!waiting) return; waiting = false; go.style.display = 'none'; if (session) post({ height: fit(session.height()) }); },
          async selfTest() { return Sketch.selfTest(); },
        };
        </script></body></html>
        """
    }

    /// The page for the layer over a whole display: a clear sheet as wide and tall as the screen,
    /// on which screen marks are drawn in Navi's hand (`navi.screen(marks, seconds, points a pixel)`).
    static func screenPage(width: CGFloat, height: CGFloat) -> String {
        let font = shared("Fonts/PatrickHand-Regular.ttf").map { "@font-face{font-family:'Hand';src:url(data:font/ttf;base64,\($0.base64EncodedString())) format('truetype')}" } ?? ""
        let engine = shared("Shared/sketch/engine.js").flatMap { String(data: $0, encoding: .utf8) } ?? "window.Sketch=null;"
        let w = Int(width), h = Int(height)
        return """
        <!doctype html><html><head><meta charset="utf-8"><style>
        \(font)
        html,body{margin:0;background:transparent;overflow:hidden}
        svg{width:\(w)px;height:\(h)px;display:block;font-family:'Hand','Patrick Hand',sans-serif;overflow:visible}
        </style></head><body><svg id="s" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 \(w) \(h)"></svg>
        <script>\(engine)</script>
        <script>
        const s = document.getElementById('s');
        let layer = null;
        window.navi = {
          reset() { if (layer) layer.stop(); layer = Sketch.session({ svg: s, width: \(w), title: 'screen', weight: 1.25 }); layer.reset('screen'); },
          screen(marks, dur, k, avoid) { if (!layer) navi.reset(); layer.screen(marks, dur, k, avoid); },
        };
        navi.reset();
        </script></body></html>
        """
    }
}

/// The note's paper: dragging anywhere on it (outside the sketch) moves the note.
private final class DragView: NSView {
    var sheen: CAGradientLayer?
    override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
}

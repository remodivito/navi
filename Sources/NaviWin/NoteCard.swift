import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import WinSDK
import NaviWinGfx
import NaviCore

/// A web page in a window of its own (WebView2, `Web.cpp`): the note's paper, a see-through
/// layer for marks on the screen, or a hidden page for the sketch engine's checks. Main thread.
final class WinWeb {
    private(set) var handle: UnsafeMutableRawPointer?
    var onLoad: (() -> Void)?
    var onMessage: (([String: Any]) -> Void)?
    /// Trouble starting or loading; anything said before this is set is traced instead.
    var onTrouble: ((String) -> Void)?
    private(set) var loaded = false

    init(layer: Bool) {
        handle = nw_web_open(layer ? 1 : 0, WinWeb.callback, Unmanaged.passUnretained(self).toOpaque())
    }

    deinit { if let handle { nw_web_close(handle) } }

    private static let callback: NWWebCallback = { context, event, text in
        guard let context else { return }
        let web = Unmanaged<WinWeb>.fromOpaque(context).takeUnretainedValue()
        let s = text.map { String(decodingCString: $0, as: UTF16.self) } ?? ""
        switch event {
        case 0: web.loaded = true; web.onLoad?()
        case 1:
            if let data = s.data(using: .utf8), let dict = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { web.onMessage?(dict) }
        default:
            if let trouble = web.onTrouble { trouble(s) } else { trace("Web page: \(s)") }
        }
    }

    func load(_ html: String) {
        loaded = false
        nw_web_load(handle, Array(html.utf16) + [0])
    }

    func run(_ js: String) { nw_web_run(handle, Array(js.utf16) + [0]) }

    /// Shows it over `frame` (global points) on the display under its top-left.
    func place(_ frame: CGRect, show: Bool = true) {
        let displays = Displays.current()
        guard let d = Displays.display(at: CGPoint(x: frame.minX + 1, y: frame.maxY - 1), in: displays) ?? displays.first else { return }
        let tl = Displays.pixel(CGPoint(x: frame.minX, y: frame.maxY), on: d)
        nw_web_place(handle, Int32(tl.x.rounded()), Int32(tl.y.rounded()), Int32((frame.width * d.scale).rounded()),
                     Int32((frame.height * d.scale).rounded()), show ? 1 : 0)
    }

    /// Moves it by physical pixels, keeping its size.
    func nudge(dx: Int32, dy: Int32) {
        var r = [Int32](repeating: 0, count: 4)
        nw_web_frame(handle, &r)
        nw_web_place(handle, r[0] + dx, r[1] + dy, r[2] - r[0], r[3] - r[1], 1)
    }

    func hide() { nw_web_hide(handle) }
    var isVisible: Bool { nw_web_visible(handle) == 1 }

    /// Its frame in global points.
    var frame: CGRect {
        var r = [Int32](repeating: 0, count: 4)
        nw_web_frame(handle, &r)
        let displays = Displays.current()
        guard let d = displays.first(where: { r[0] >= $0.pixels.left && r[0] < $0.pixels.right && r[1] >= $0.pixels.top && r[1] < $0.pixels.bottom })
                ?? displays.first else { return .zero }
        let tl = Displays.point(Double(r[0]), Double(r[1]), on: d), br = Displays.point(Double(r[2]), Double(r[3]), on: d)
        return CGRect(x: tl.x, y: br.y, width: br.x - tl.x, height: tl.y - br.y)
    }

    func excludeFromCapture(_ exclude: Bool) { nw_web_exclude_from_capture(handle, exclude ? 1 : 0) }
}

/// The paper note beside the app, the Windows twin of the Mac's NoteCard: a reply sketches on
/// it ([SKETCH:title]<<<program>>>) while it talks. Each piece is the statements of one `say`,
/// run by the sketch engine (`Resources/Shared/sketch/engine.js`) in the note's page and drawn
/// across the time its words take to read. Lamplit paper, Navi's ink, the handwriting font;
/// dragged by its paper, closed with its ×, put away when the lesson ends or a new question comes.
final class WinNoteCard: Shell.NoteCard {
    var isShown: Bool { web.isVisible && !fadingOut }
    /// Where the window of the app the question was asked over is (global points).
    var windowFrame: (() -> CGRect?)?

    private let web = WinWeb(layer: false)
    static let width: CGFloat = 400, header: CGFloat = 36, pad: CGFloat = 20, maxBody: CGFloat = 700
    private var bodyHeight: CGFloat = 80
    private var fadingOut = false
    private var lastState: [String] = []
    private var shownTitle: String?
    private var screens: [Shell.SketchScreen] = []
    private let screenLayer = WinScreenSketch()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private static var lookedUp: [String: String] = [:]
    private var plansSeen = 0
    private var afterCrops: [String] = []
    /// The note's top-left while it's up (global points): it grows downward from there.
    private var topLeft: CGPoint?
    private var screenFrame: CGRect = .zero

    init() {
        web.onMessage = { [weak self] in self?.received($0) }
        web.onTrouble = { trace("Note card: \($0)") }
        web.load(Self.page())
    }

    // MARK: Shell.NoteCard

    func show(title: String?, program: String, append: Bool, reading: TimeInterval, on screen: ScreenID) {
        let fresh = !append || !isShown
        if fresh {
            shownTitle = title
            plansSeen = 0
            afterCrops = []
            goOn()
            // A sketch that writes its own heading would say it twice: the bar stays bare then.
            web.run("navi.reset(\(Self.json(title ?? "")), \(Self.json(program.contains("heading(") ? "" : (title ?? ""))))")
            bodyHeight = 80
            place(on: screen)
        }
        web.run("navi.piece(\(Self.json(program)), \(max(0.3, reading)))")
        web.excludeFromCapture(!Settings.shared.showInRecordings && !Renderer.shared.capturable)
        if !web.isVisible || fadingOut {
            fadingOut = false
            layout(show: true)
            let f = web.frame
            trace("Note card at \(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))×\(Int(f.height)), visible \(web.isVisible)")
        }
    }

    func hide() {
        guard web.isVisible else { return }
        web.hide()
        web.run("navi.reset('', '')")
        lastState = []
        topLeft = nil
        goOn()
        afterCrops = []
        screenLayer.clear()
    }

    func stepTaken(_ label: String) {
        guard isShown else { return }
        lookAfter()
    }

    func finishNow() {
        if isShown { web.run("navi.finishNow()") }
        if !waiters.isEmpty { goOn() }
    }

    func state() -> [String] { isShown ? lastState : [] }
    var title: String? { isShown ? shownTitle : nil }
    func setScreens(_ screens: [Shell.SketchScreen]) { self.screens = screens }
    func clearScreen() { screenLayer.clear() }

    func waitForUser() async {
        guard isShown else { return }
        web.run("navi.askGoOn()")
        await withCheckedContinuation { waiters.append($0) }
    }

    /// Checks: clicks the page's "go on", as a person would.
    func clickGoOn() { web.run("document.getElementById('go').click()") }

    /// "go on" was clicked, or there's nothing left to wait for: the paused sentence moves on.
    private func goOn() {
        let w = waiters
        waiters = []
        w.forEach { $0.resume() }
        web.run("navi.goneOn()")
    }

    // MARK: Placing and sizing

    /// Beside the window of the app the question was asked over: to its right with room, else
    /// to its left, else just inside its right edge; with no window, the top right of the screen.
    /// Always on a screen, whatever the window says. Only when the note opens, so one that's been
    /// dragged stays where it was put.
    private func place(on screen: ScreenID) {
        let displays = Displays.current()
        let win = windowFrame?()
        let d = win.flatMap { w in Displays.display(at: CGPoint(x: w.midX, y: w.midY), in: displays) }
            ?? displays.first { $0.id == screen } ?? displays.first
        guard let d else { return }
        let f = d.workPoints.insetBy(dx: 12, dy: 12)
        screenFrame = f
        let w = Self.width, h = Self.header + bodyHeight + Self.pad
        var origin = CGPoint(x: f.maxX - w, y: f.maxY)   // top-left, y up
        if let win, win.width > 0 {
            let top = min(win.maxY, f.maxY)
            if win.maxX + 12 + w <= f.maxX { origin = CGPoint(x: win.maxX + 12, y: top) }
            else if win.minX - 12 - w >= f.minX { origin = CGPoint(x: win.minX - 12 - w, y: top) }
            else { origin = CGPoint(x: min(win.maxX, f.maxX) - w - 12, y: top) }
        }
        origin.x = min(max(f.minX, origin.x), f.maxX - w)
        origin.y = min(max(f.minY + h, origin.y), f.maxY)
        topLeft = origin
        layout(show: false)
    }

    /// The note's frame from its top-left and height; it grows downward, and stays on its screen.
    var frame: CGRect {
        let h = Self.header + bodyHeight + Self.pad
        let tl = topLeft ?? CGPoint(x: 0, y: h)
        var y = tl.y - h
        if screenFrame.height > 0, y < screenFrame.minY { y = screenFrame.minY }
        return CGRect(x: tl.x, y: y, width: Self.width, height: h)
    }

    private func layout(show: Bool) {
        guard topLeft != nil else { return }
        web.place(frame, show: show || web.isVisible)
    }

    // MARK: The page

    private func received(_ m: [String: Any]) {
        if let h = m["height"] as? Double {
            bodyHeight = min(Self.maxBody, max(60, CGFloat(h)))
            if web.isVisible { layout(show: true) }
        }
        if let s = m["state"] as? [String] { lastState = s }
        if m["close"] != nil { hide() }
        if m["goOn"] != nil {
            trace("Sketch: go on")
            goOn()
            lookAfter()   // "do it, then go on": the after is the screen now
        }
        if let d = m["drag"] as? [Double], d.count == 2, let tl = topLeft {
            // The page measures in its own pixels, which are points.
            topLeft = CGPoint(x: tl.x + d[0], y: tl.y - d[1])
            layout(show: true)
        }
        if let plans = m["plan"] as? [String], plans.count > plansSeen {
            for p in plans[plansSeen...] { trace("Sketch plan: \(p)", content: true) }
            plansSeen = plans.count
        }
        if let l = m["lookup"] as? [String: Any], let kind = l["kind"] as? String, let key = l["key"] as? String { lookUp(kind, key) }
        if let sc = m["screen"] as? [String: Any], let marks = sc["marks"] as? [[String: Any]] { drawOnScreen(marks, reading: sc["dur"] as? Double ?? 0.6) }
        if let e = m["error"] as? String, !e.isEmpty { trace("Sketch: \(e)", content: true) }
        if let r = m["report"] as? String, !r.isEmpty { trace("Sketch layout: \(r)") }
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
              let shot = screens.first(where: { $0.index == index }) ?? (index == 1 ? screens.first : nil) else {
            trace("Sketch: no screen for \(key)")
            return
        }
        let rect = CGRect(x: n[0] * shot.scale, y: n[1] * shot.scale, width: n[2] * shot.scale, height: n[3] * shot.scale)
        Task { @MainActor in
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard self.isShown else { return }
            guard let jpeg = await Capture.crop(shot.screen, rect) else {
                trace("Sketch: couldn't look at the screen for \(parts[0])")
                return
            }
            self.web.run("navi.supply('crop', \(Self.json(key)), {src: \(Self.json("data:image/jpeg;base64," + jpeg.base64EncodedString()))})")
            trace("Sketch: \(parts[0]) of screen \(index)")
        }
    }

    /// A photo or a molecule the sketch asked for, fetched here (never by the page) and handed back.
    private func lookUp(_ kind: String, _ key: String) {
        let id = kind + "|" + key
        if kind == "crop" { crop(key); return }   // the screen, not the web: never looked up online
        if let js = Self.lookedUp[id] { web.run(js); return }
        guard Settings.shared.lookUpOnline else {
            trace("Sketch: not looking up \(kind) (off in Settings)")
            web.run("navi.supply(\(Self.json(kind)), \(Self.json(key)), null)")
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
            self.web.run(js)
        }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 8
        c.httpAdditionalHeaders = ["User-Agent": "Navi/\(AppVersion.number) (https://github.com/remodivito/navi; sketch pictures)"]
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
                  let d = Displays.current().first(where: { $0.id == shot.screen }) else { trace("Sketch: no screen \(index) to draw on"); continue }
            // The note itself, on that layer (top-left origin): words put where it sits step off it.
            let f = frame, p = d.points
            let avoid = isShown && p.intersects(f) ? CGRect(x: f.minX - p.minX, y: p.maxY - f.maxY, width: f.width, height: f.height) : nil
            screenLayer.draw(group, on: d, scale: shot.scale, reading: reading, avoid: avoid)
            trace("Sketch: \(group.count) mark\(group.count == 1 ? "" : "s") on screen \(index)")
        }
    }

    static func json(_ s: String) -> String {
        (try? JSONSerialization.data(withJSONObject: [s])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
    }

    /// The hand font, embedded, and the engine, from Resources (the app's folder or the source tree).
    static var font: String {
        guard let folder = SharedFiles.folder?.deletingLastPathComponent(),
              let data = try? Data(contentsOf: folder.appendingPathComponent("Fonts/PatrickHand-Regular.ttf")) else { return "" }
        return "@font-face{font-family:'Hand';src:url(data:font/ttf;base64,\(data.base64EncodedString())) format('truetype')}"
    }
    static var engine: String { SharedFiles.data("sketch/engine.js").flatMap { String(data: $0, encoding: .utf8) } ?? "window.Sketch=null;" }

    /// The note's page: the paper itself (lamplight, its title bar and ×), the sheet, the engine
    /// and `navi.piece` / `finishNow` / `reset`, which drive one engine session and report its height
    /// and parts. The same as the Mac's page, which draws the paper natively instead.
    static func page() -> String {
        """
        <!doctype html><html><head><meta charset="utf-8"><style>
        \(font)
        html,body{margin:0;overflow:hidden;background:#FFF7EA;user-select:none;-webkit-user-select:none}
        body{background-image:linear-gradient(rgba(255,255,255,.55),rgba(255,255,255,0) 60px);border:1px solid rgba(0,0,0,.08);
          box-sizing:border-box;height:100vh}
        #bar{height:36px;position:relative}
        #title{position:absolute;left:20px;right:44px;top:8px;font:16px 'Hand','Patrick Hand',sans-serif;color:rgba(42,38,34,.9);
          white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
        #close{position:absolute;right:16px;top:6px;width:22px;height:22px;border:0;background:none;font:15px 'Segoe UI',sans-serif;
          color:rgba(42,38,34,.45);cursor:pointer;padding:0}
        #close:hover{color:rgba(42,38,34,.8)}
        #sheet{position:relative;margin:-4px 20px 0}
        svg{width:360px;display:block;font-family:'Hand','Patrick Hand',sans-serif;overflow:visible}
        #go{display:none;position:absolute;right:6px;bottom:4px;font:17px 'Hand','Patrick Hand',sans-serif;color:#FFFBF2;background:#3D85FF;
          border:0;border-radius:14px;padding:3px 14px 4px;cursor:pointer;box-shadow:0 1px 3px rgba(42,38,34,.25)}
        #go:hover{background:#2F6FE4}
        </style></head><body><div id="bar"><div id="title"></div><button id="close" title="Put the note away">×</button></div>
        <div id="sheet"><svg id="s" xmlns="http://www.w3.org/2000/svg" viewBox="0 0 360 80"></svg>
        <button id="go">go on ›</button></div>
        <script>\(engine)</script>
        <script>
        const s = document.getElementById('s'), go = document.getElementById('go');
        const post = m => { try { window.chrome.webview.postMessage(m); } catch (e) {} };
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
        document.getElementById('close').onclick = () => post({ close: true });
        // dragging the paper moves the note: anywhere but a molecule (which turns) or a button
        let held = null;
        document.addEventListener('pointerdown', e => { if (e.button !== 0 || e.target.closest('[data-grab], button')) return; held = [e.screenX, e.screenY]; try { e.target.setPointerCapture(e.pointerId); } catch (err) {} });
        document.addEventListener('pointermove', e => { if (!held) return; post({ drag: [e.screenX - held[0], e.screenY - held[1]] }); held = [e.screenX, e.screenY]; });
        document.addEventListener('pointerup', () => { held = null; });
        window.navi = {
          reset(title, bar) { document.getElementById('title').textContent = bar || ''; open(title || ''); },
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
    /// on which screen marks are drawn in Navi's hand (`navi.screen(marks, seconds, points a pixel, avoid)`).
    static func screenPage(width: CGFloat, height: CGFloat) -> String {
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

/// What a sketch draws on the screen itself (`screen.ring(…)`, `screen.label(…)` and the rest):
/// a see-through layer over each display, clicks passing through, the sketch engine drawing on
/// it in Navi's hand. Out of screen recordings unless Settings say otherwise; cleared when a new
/// turn starts or the note is put away.
final class WinScreenSketch {
    private var layers: [ScreenID: (web: WinWeb, frame: CGRect)] = [:]

    /// Marks in screenshot pixels; `scale` is points per pixel for that screenshot. `avoid` is the
    /// note's frame on this display, in points from its top left, for words to keep off.
    func draw(_ marks: [[String: Any]], on d: Display, scale: CGFloat, reading: Double, avoid: CGRect?) {
        guard let json = try? JSONSerialization.data(withJSONObject: marks), let list = String(data: json, encoding: .utf8) else { return }
        if layers[d.id] == nil || layers[d.id]?.frame != d.points {
            let web = WinWeb(layer: true)
            web.onTrouble = { trace("Screen sketch: \($0)") }
            web.load(WinNoteCard.screenPage(width: d.points.width, height: d.points.height))
            layers[d.id] = (web, d.points)
        }
        guard let layer = layers[d.id] else { return }
        layer.web.excludeFromCapture(!Settings.shared.showInRecordings && !Renderer.shared.capturable)
        layer.web.place(d.points)
        let note = avoid.map { "[\(Int($0.minX)), \(Int($0.minY)), \(Int($0.width)), \(Int($0.height))]" } ?? "null"
        layer.web.run("navi.screen(\(list), \(max(0.2, reading)), \(scale), \(note))")
    }

    func clear() {
        for (_, layer) in layers where layer.web.isVisible {
            layer.web.hide()
            layer.web.run("navi.reset()")
        }
    }
}

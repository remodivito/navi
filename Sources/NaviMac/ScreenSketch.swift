import AppKit
import WebKit

/// What a sketch draws on the screen itself (`screen.ring(…)`, `screen.label(…)` and the rest):
/// a clear layer over each display, the sketch engine drawing on it in
/// Navi's hand, so the note can point at the real thing while it explains it. Clicks pass
/// through; it stays out of screen recordings unless Settings say otherwise; it is cleared when
/// a new turn starts or the note is put away.
final class ScreenSketch {
    private var layers: [CGDirectDisplayID: (panel: NSPanel, web: WKWebView, loaded: Bool, queued: [String])] = [:]
    private let loader = Loader()

    /// Marks in screenshot pixels; `scale` is points per pixel for that screenshot. `avoid` is the
    /// note's frame on this screen, in points from its top left, for words to keep off.
    func draw(_ marks: [[String: Any]], on screen: NSScreen, scale: CGFloat, reading: Double, avoid: CGRect? = nil) {
        guard let json = try? JSONSerialization.data(withJSONObject: marks), let list = String(data: json, encoding: .utf8) else { return }
        let id = Capture.displayID(screen)
        if layers[id] == nil || layers[id]?.panel.frame != screen.frame { make(id, on: screen) }
        guard var layer = layers[id] else { return }
        layer.panel.sharingType = Settings.shared.showInRecordings ? .readOnly : .none
        if !layer.panel.isVisible { layer.panel.orderFrontRegardless() }
        let note = avoid.map { "[\(Int($0.minX)), \(Int($0.minY)), \(Int($0.width)), \(Int($0.height))]" } ?? "null"
        let js = "navi.screen(\(list), \(max(0.2, reading)), \(scale), \(note)); undefined"
        if layer.loaded { layer.web.evaluateJavaScript(js) { _, e in if let e { trace("Screen sketch: \(e.localizedDescription)") } } }
        else { layer.queued.append(js); layers[id] = layer }
    }

    func clear() {
        for (_, layer) in layers where layer.panel.isVisible {
            layer.panel.orderOut(nil)
            if layer.loaded { layer.web.evaluateJavaScript("navi.reset(); undefined") }
        }
    }

    private func make(_ id: CGDirectDisplayID, on screen: NSScreen) {
        layers[id]?.panel.orderOut(nil)
        let panel = NSPanel(contentRect: screen.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.setFrame(screen.frame, display: false)
        let web = WKWebView(frame: NSRect(origin: .zero, size: screen.frame.size))
        web.setValue(false, forKey: "drawsBackground")
        web.navigationDelegate = loader
        panel.contentView = web
        loader.loaded[ObjectIdentifier(web)] = { [weak self] in
            guard let self, var layer = self.layers[id] else { return }
            layer.loaded = true
            let pending = layer.queued
            layer.queued = []
            self.layers[id] = layer
            pending.forEach { layer.web.evaluateJavaScript($0) }
        }
        web.loadHTMLString(NoteCard.screenPage(width: screen.frame.width, height: screen.frame.height), baseURL: nil)
        layers[id] = (panel, web, false, [])
    }

    private final class Loader: NSObject, WKNavigationDelegate {
        var loaded: [ObjectIdentifier: () -> Void] = [:]
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { loaded[ObjectIdentifier(webView)]?() }
    }
}

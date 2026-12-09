import Foundation
import WinSDK
import NaviWinGfx
import NaviCore

/// Checks for the marks layer and the light, with made-up displays and no windows.
enum MarkChecks {
    static func run(_ check: (String, Bool) -> Void) {
        Fonts.load()
        check("Navi's fonts load privately (Figtree, Patrick Hand)",
              Fonts.loaded && nw_family_present(Fonts.interface) == 1 && nw_family_present(Fonts.hand) == 1)

        let renderer = Renderer()
        let laptop = Display(id: 1, monitor: nil, pixels: RECT(left: 0, top: 0, right: 2560, bottom: 1600), scale: 1.5)
        renderer.testDisplays = Displays.layout([laptop])
        let light = WinLight(renderer: renderer)
        let overlay: any Shell.Overlay = WinOverlay(renderer: renderer, light: light)
        let companion: any Shell.Companion = light

        // The light's timing, from the Mac's formulas.
        check("a stroke takes its length at 480 pt/s, 0.45–1.9 s", abs(companion.traceTime([.zero, CGPoint(x: 480, y: 0)]) - 1) < 1e-9
              && companion.traceTime([.zero, CGPoint(x: 10, y: 0)]) == 0.45 || Motion.reduce)
        companion.confidence = 0.5
        check("low confidence slows strokes (÷0.6 at most)", abs(companion.traceTime([.zero, CGPoint(x: 480, y: 0)]) - 1 / 0.6) < 1e-9 || Motion.reduce)
        companion.confidence = 1
        light.model.pos = .zero
        let flight = companion.trace([CGPoint(x: 750, y: 0), CGPoint(x: 800, y: 0)])
        check("trace returns the flight to the stroke's start (750 pt: 1 s)", abs(flight - 1) < 1e-9 || Motion.reduce)
        check("then flies there and traces", light.model.legs.count == 2 && light.model.legs[1].path.count == 2)
        companion.fly(to: CGPoint(x: 100, y: 100), clear: 20)
        check("fly lands below-right, 0.72·clear + 8 away", light.model.legs.last?.path.last == CGPoint(x: 122.4, y: 77.6))
        let path = light.model.legs.last?.path ?? []
        check("flights bow upwards: mid-flight is above the straight line", path.count > 13 && path[13].y > (path[0].y + path[path.count - 1].y) / 2 + 5)
        check("the bloom is a dot of about 3.8 closed and reaches 7.6 open",
              (3.8...4.1).contains(LightModel.bloom(0).map { hypot($0.x, $0.y) }.max()!) && abs(LightModel.bloom(1).map { hypot($0.x, $0.y) }.max()! - 7.6) < 0.01)
        check("the settle curve rises fast and lands softly", Bezier.settle(0.25) > 0.6 && Bezier.settle(1) == 1 && Bezier.settle(0) == 0)

        // Marks through the protocol.
        overlay.drawPoint(CGPoint(x: 400, y: 600), label: "Export", snapped: nil, on: 1, delay: 0)
        overlay.drawTarget(CGPoint(x: 800, y: 600), radius: 30, label: "Save", snapped: nil, hover: false, on: 1, delay: 0.2)
        overlay.drawShape(.circle, [CGPoint(x: 300, y: 300), CGPoint(x: 360, y: 300)], label: "this", on: 1, delay: 0)
        overlay.drawHighlight(CGRect(x: 1000, y: 200, width: 300, height: 80), label: nil, on: 1, delay: 0)
        let areas = overlay.markAreas
        check("marks report their areas: labels, a ring, a stroke, an edge (\(areas.count))", areas.count == 6 && overlay.hasDrawings)
        check("the target ring's area is its circle, with room to breathe", areas.contains { abs($0.midX - 800) < 0.01 && (64...74).contains($0.width) })
        check("a target breathes out over one period and back over the next",
              Pen.breath(0, period: 1) == 0 && abs(Pen.breath(1, period: 1) - 1) < 1e-9 && abs(Pen.breath(0.5, period: 1) - 0.5) < 1e-9
              && Pen.breath(2, period: 1) < 1e-9)
        var taken = Scene.Mark(group: .step, screen: 1, areas: [], born: 0, items: [])
        taken.takenAt = 10
        check("a taken step holds, then is gone within its flash",
              taken.opacity(at: 10) == 1 && taken.opacity(at: 10 + Scene.Mark.takenFor) == 0 && taken.gone(at: 10.5))
        overlay.drawPoint(CGPoint(x: 400, y: 600), label: "Again", snapped: nil, on: 1, delay: 0)
        // Beside the point's ring (22 pt, 6 clear), never on it (LabelPlace).
        let ring = CGRect(x: 372, y: 572, width: 56, height: 56)
        let labels = overlay.markAreas.filter { abs($0.minX - (ring.maxX + LabelPlace.gap)) < 0.01 }
        check("a point's label sits beside its ring, and a second moves off the first",
              labels.count == 2 && !labels[0].insetBy(dx: 1, dy: 1).intersects(labels[1]) && !labels.contains { $0.intersects(ring) })
        guard labels.count == 2 else { return }

        let spot = overlay.writeSpot("x + 1 = 3", at: CGPoint(x: labels[0].minX, y: labels[0].maxY), on: 1)
        check("writing asked for on a label moves below it", spot.y < labels.map(\.minY).min()!)
        overlay.write("x + 1 = 3", colours: [], at: CGPoint(x: 200, y: 900), anchor: CGPoint(x: 200, y: 900), on: 1, delay: 0)
        let written = renderer.scene.marks.filter { $0.written != nil }
        check("writing is placed by its top-left, sized in Patrick Hand 28", written.count == 1 && abs(written[0].areas[0].maxY - 900) < 0.01
              && written[0].areas[0].height > 25 && written[0].areas[0].height < 45)
        let moved = overlay.transformWrite(at: CGPoint(x: 210, y: 905), to: "x = 2", colours: [], on: 1)
        check("no line to transform far from any writing", overlay.transformWrite(at: CGPoint(x: 900, y: 100), to: "y", colours: [], on: 1) == nil)
        let after = renderer.scene.marks.filter { $0.written != nil }
        let isFormula: (Scene.Mark) -> Bool = { m in m.items.contains { if case .formula = $0 { return true } else { return false } } }
        check("the next step within 24 pt transforms the line in place, term by term", moved != nil && after.count == 1
              && isFormula(after[0]) && after[0].written?.text == "x = 2" && after[0].areas[0].minX == written[0].areas[0].minX)
        // x + 1 = 3 → x = 2: x and = slide, "+ 1" folds away, 3 cross-fades to 2.
        let pieces = Formula.pieces(from: "x + 1 = 3", to: "x = 2", letters: [:], reduce: false)
        let gone = pieces.filter { $0.alpha(at: 1) == 0 }.map(\.text), staying = pieces.filter { $0.alpha(at: 1) == 1 }.map(\.text)
        check("a transform keeps x and =, folds away + 1, and changes 3 into 2 (\(staying) stay, \(gone) go)",
              Set(staying) == ["x", "=", "2"] && Set(gone) == ["+", "1", "3"] && pieces.count == 6)
        let equals = pieces.first { $0.text == "=" }!
        check("a term that carries over slides left, along an arc", equals.toX < equals.fromX && equals.rise > 0)
        check("letters are coloured only where they stand alone",
              Handwriting.colouredLetters("a + ab = a", ["a": Colour(hex: "#F0AC5F")]).map(\.offset) == [0, 9])

        overlay.clearSteps()
        check("clearing steps fades only the target", renderer.scene.marks.filter { $0.fadeAt != nil && $0.group == .step }.count == 1
              && renderer.scene.marks.filter { $0.group != .step && $0.fadeAt == nil }.count >= 4)
        overlay.fadeDrawings()
        check("fading drawings fades the rest", renderer.scene.marks.allSatisfy { $0.fadeAt != nil } && overlay.markAreas.isEmpty)
        // A ring hugs the thing's box: three points, a loop, and its label placed from the loop's shape.
        let wideRing = Sketch.ring(CGRect(x: 400, y: 380, width: 200, height: 40))      // a wide button
        let wideShape = Sketch.loopShape(halfWidth: 100, halfHeight: 20)
        let wideLoop = Sketch.polyline(.circle, wideRing, sketchy: false)
        check("a ring round a wide button is a pill round it, not a circle as tall as it is wide",
              (wideLoop.map(\.y).max()! - wideLoop.map(\.y).min()!) < 80 && (wideLoop.map(\.x).max()! - wideLoop.map(\.x).min()!) > 200)
        check("a hugging ring's label hangs just below its right end, by the loop's shape and not a radius",
              WinOverlay.labelAnchor(.circle, wideRing, rightEdge: 1700) == CGPoint(x: 500 + wideShape.a * 0.6, y: 400 - wideShape.b - 10))
        let rowRing = Sketch.ring(CGRect(x: 400, y: 300, width: 220, height: 17))        // a row of text
        let rowShape = Sketch.loopShape(halfWidth: 110, halfHeight: 8.5)
        check("round a row of text the label goes on the same row, past the ring's end; with no room there, below",
              Sketch.isThinRing(.circle, rowRing) && !Sketch.isThinRing(.circle, wideRing)
                && WinOverlay.labelAnchor(.circle, rowRing, rightEdge: 1700) == CGPoint(x: 510 + rowShape.a + 8, y: 308.5 + 10)
                && WinOverlay.labelAnchor(.circle, rowRing, rightEdge: 700) == CGPoint(x: 510 + rowShape.a * 0.6, y: 308.5 - rowShape.b - 10))
        check("a two-point circle and an arrow keep their labels where they were",
              WinOverlay.labelAnchor(.circle, [CGPoint(x: 300, y: 300), CGPoint(x: 360, y: 300)], rightEdge: 1700) == CGPoint(x: 345, y: 247)
                && WinOverlay.labelAnchor(.arrow, [CGPoint(x: 10, y: 10), CGPoint(x: 90, y: 50)], rightEdge: 1700) == CGPoint(x: 102, y: 38))
        func strokes(_ m: Scene.Mark?) -> [[CGPoint]] {
            (m?.items ?? []).compactMap { if case let .stroke(points, _, _, _, _, _, _, _) = $0 { return points } else { return nil } }
        }
        let wasSketchy = Settings.shared.sketch
        Settings.shared.sketch = true
        overlay.drawShape(.circle, rowRing, label: "this line", on: 1, delay: 0)
        let thin = strokes(renderer.scene.marks.last)
        overlay.drawShape(.circle, wideRing, label: "Export", on: 1, delay: 0)
        let fat = strokes(renderer.scene.marks.last)
        Settings.shared.sketch = wasSketchy
        check("a ring round a thin thing is drawn as given: one steady stroke, no echo; a bigger one keeps its hand-drawn pair",
              thin.count == 1 && thin[0] == Sketch.polyline(.circle, rowRing, sketchy: false) && fat.count == 2)
        overlay.fadeDrawings()
        overlay.clearAll()
        check("clearing all removes everything at once", !overlay.hasDrawings)
        let wide = CGRect(x: 0, y: 0, width: 1600, height: 100)
        overlay.drawHighlight(wide, label: nil, on: 1, delay: 0)
        check("a mark 80% of the screen wide isn't an area", overlay.markAreas.isEmpty)
        overlay.clearAll()
        overlay.drawTarget(CGPoint(x: 800, y: 600), radius: 30, label: "Save", snapped: nil, hover: false, on: 1, delay: 0)
        overlay.stepTaken()
        overlay.clearAll()
        check("a taken step's flash survives clearing everything straight after",
              renderer.scene.marks.count == 1 && renderer.scene.marks[0].takenAt != nil)
        renderer.scene.remove { _ in true }

        func kinds(_ m: Scene.Mark) -> [String] { m.items.map { "\($0)".prefix(while: { $0 != "(" }).description } }
        overlay.drawHighlight(CGRect(x: 100, y: 100, width: 300, height: 22), label: nil, on: 1, delay: 0)
        overlay.drawHighlight(CGRect(x: 100, y: 300, width: 300, height: 120), label: nil, on: 1, delay: 0)
        let lit = renderer.scene.marks.map(kinds)
        check("a line of text gets a highlighter band, an area a tint and an edge (\(lit))", lit == [["band"], ["box", "edge"]])
        overlay.drawPoint(CGPoint(x: 500, y: 500), label: nil, snapped: nil, on: 1, delay: 0)
        check("the point mark breathes like a target, without a fill",
              renderer.scene.marks.last.map { m in m.items.contains { if case let .target(_, _, _, _, filled, _, _, _, _, _) = $0 { return !filled } else { return false } } } == true)
        overlay.drawDemo([CGPoint(x: 100, y: 100), CGPoint(x: 400, y: 200)], label: "drag", on: 1, delay: 0)
        check("show me draws a ghost drag, not an arrow", renderer.scene.marks.last.map(kinds) == ["ghost", "label"])
        renderer.scene.remove { _ in true }
        overlay.clearAll()

        // A ring drawn as a circle closes in on the control found late, only when it fits inside.
        overlay.drawTarget(CGPoint(x: 800, y: 600), radius: 30, label: "Save", snapped: nil, hover: false, on: 1, delay: 0)
        func targetRing() -> (CGRect, Scene.Morph?)? {
            for item in renderer.scene.marks.last?.items ?? [] { if case let .target(r, _, _, _, _, _, _, _, _, m) = item { return (r, m) } }
            return nil
        }
        let button = CGRect(x: 785, y: 590, width: 30, height: 20)
        overlay.tightenTarget(to: CGRect(x: 600, y: 590, width: 30, height: 20), on: 1)
        check("a control outside the ring leaves it a circle", targetRing()?.1 == nil && targetRing()?.0.width == 60)
        overlay.tightenTarget(to: button, on: 1)
        check("the ring tightens onto a control found late inside it, morphing from the circle",
              targetRing()?.0 == button.insetBy(dx: -4, dy: -4) && targetRing()?.1?.from.width == 60)
        let saveLabel = overlay.markAreas.first { $0.height < 40 && $0.minY > 0 && !$0.intersects(CGRect(x: 770, y: 570, width: 60, height: 60)) }
        check("a target's label sits clear of the ring at its widest", saveLabel != nil)
        overlay.clearAll()
        renderer.scene.remove { _ in true }

        let box = CGRect(x: 500, y: 400, width: 300, height: 24)
        overlay.drawHighlight(box, label: "Total row", on: 1, delay: 0)
        let rowLabel = renderer.scene.marks.last?.items.compactMap { item -> CGRect? in if case let .label(_, f, _, _, _) = item { return f }; return nil }.first
        check("a highlight's label sits above the box, never on it", rowLabel.map { !$0.intersects(box.insetBy(dx: -8, dy: -8)) && $0.minY > box.maxY } == true)
        overlay.clearAll()
        renderer.scene.remove { _ in true }

        let blue = Colour(hex: "#5C8FE8")
        overlay.write("base × height", colours: [Shell.InkSpan(location: 0, length: 4, colour: blue)], at: CGPoint(x: 200, y: 900),
                      anchor: nil, on: 1, delay: 0)
        let spans = renderer.scene.marks.last?.items.compactMap { item -> [Shell.InkSpan]? in if case let .writing(_, _, _, _, s, _, _, _) = item { return s }; return nil }.first
        check("a named part of the working keeps its thing's colour", spans == [Shell.InkSpan(location: 0, length: 4, colour: blue)])
        let coloured = Formula.pieces(from: "base × height", to: "base × 4", letters: [:], spans: [Shell.InkSpan(location: 0, length: 4, colour: blue)], reduce: false)
        check("and keeps it as the line transforms", coloured.first { $0.text == "base" && $0.alpha(at: 1) == 1 }?.colour == blue)
        overlay.clearAll()
        renderer.scene.remove { _ in true }

        let caption = WinCaption(renderer: renderer, light: nil)
        caption.view.inkMaps = { [] }   // a made-up display: the real screen's text is nothing to it
        caption.read("Open the File menu and choose Export.", named: ["File"], at: CGPoint(x: 500, y: 500), near: nil, wordsPerSecond: 6,
                     colours: [:], practice: false, stay: false, pauses: [])
        let swept = caption.view.words.compactMap(\.litAt)
        check("a sentence appears whole, in one quick sweep (12 ms a word)",
              swept.count == 7 && (swept.max()! - swept.min()!) < 0.012 * 6 + 0.001)
        caption.read("First File, then Export, then Save.", named: [], at: CGPoint(x: 500, y: 500), near: nil, wordsPerSecond: 6,
                     colours: [:], practice: false, stay: false, pauses: [1, 3])
        let tour = caption.view.words.compactMap(\.litAt)
        check("a tour still reveals word by word, pausing at its stops", tour.count == 6 && tour.max()! - tour.min()! > 1)
        caption.offer(file: "open_duck_mini_v2.xml", size: 38_912, from: "github.com")
        check("the download card says the size and where it's from", caption.offer?.detail == "38 KB · github.com"
              && caption.view.size.height > 100)
        caption.setOffer(.downloading, progress: 0.5)
        check("then it's downloading", caption.offer?.detail == "Downloading from github.com…")
        caption.setOffer(.saved)
        check("then it's saved", caption.offer?.detail == "Saved to Downloads")
        caption.endOffer()
        check("a long name is shortened in the middle", OfferCard.fit(String(repeating: "a", count: 80) + ".xml", room: 150).contains("…")
              && OfferCard.fit(String(repeating: "a", count: 80) + ".xml", room: 150).hasSuffix(".xml"))
        // A taken step is ticked in place of its instruction, and kept faded above the next step's words.
        caption.hide()
        caption.read("Double-click the UK cities layer.", named: [], at: CGPoint(x: 500, y: 500), near: nil, wordsPerSecond: 6,
                     colours: [:], practice: false, stay: true, pauses: [])
        caption.stepOver(done: "UK cities")
        let ticked = caption.view.words.map(\.text).joined(separator: " ")
        caption.read("Now open its Properties.", named: [], at: CGPoint(x: 500, y: 500), near: nil, wordsPerSecond: 6,
                     colours: [:], practice: false, stay: true, pauses: [])
        check("a taken step is ticked, and the tick stays faded above the next step (\(ticked); \(caption.view.prior ?? "nothing"))",
              ticked == "✓ UK cities" && caption.view.prior == "✓ UK cities")
        caption.stepOver(done: nil)
        caption.read("Then choose Style.", named: [], at: CGPoint(x: 500, y: 500), near: nil, wordsPerSecond: 6,
                     colours: [:], practice: false, stay: true, pauses: [])
        check("looking again keeps the words up but doesn't carry them above the next ones", caption.view.prior == nil)
        // Beside a step's ring, on a side with room, off the ring.
        let stepRing = CGRect(x: 600, y: 500, width: 60, height: 40)
        caption.pin(to: stepRing)
        renderer.scene.lock.lock()
        caption.view.advance(to: nw_now(), scene: renderer.scene)
        let beside = caption.view.frame
        renderer.scene.lock.unlock()
        check("a step's words sit beside its ring, not on it (\(beside.integral))",
              caption.view.ringSide == 0 && !beside.intersects(stepRing) && beside.maxY <= stepRing.minY)
        caption.pin(to: nil)
        caption.hide()
        renderer.scene.lock.lock()
        renderer.scene.panels.removeAll { $0 === caption.view }
        renderer.scene.lock.unlock()

        // The move named on the ring.
        overlay.drawTarget(CGPoint(x: 800, y: 600), radius: 30, label: "UK cities", snapped: nil, verb: "Double-click", on: 1, delay: 0)
        let verbLabel = renderer.scene.marks.last?.items.compactMap { item -> String? in if case let .label(t, _, _, _, _) = item { return t }; return nil }.first
        check("a double-click step says so on its ring (\(verbLabel ?? "no label"))", verbLabel == "Double-click: UK cities")
        overlay.clearAll()
        renderer.scene.remove { _ in true }

        // Menus as Windows writes them, and the screen moving on.
        check("menu titles lose their access-key marks", WinUIReader.menuTitle("Save &As…") == "Save As…" && WinUIReader.menuTitle("Tom && Jerry") == "Tom & Jerry")
        check("Windows shortcuts read as Ctrl, Alt and Shift, never ⌘",
              WinUIReader.chord("Ctrl+Shift+S") == MenuKeys.Chord([.control, .shift], "S") && WinUIReader.chord("Alt+F4") == MenuKeys.Chord(.option, "F4")
              && WinUIReader.chord("F7") == MenuKeys.Chord([], "F7") && WinUIReader.chord("Ctrl+Del") == MenuKeys.Chord(.control, "Delete")
              && WinUIReader.chord("Hyper+K") == nil)
        let flat = [UInt8](repeating: 100, count: 200 * 120), opened = flat.enumerated().map { $0.offset < 200 * 60 ? UInt8(220) : $0.element }
        check("a still screen measures 0, a panel opening over half of it far over 6",
              WinScreens.difference(WinScreens.boxed(flat, 200, 120), WinScreens.boxed(flat, 200, 120)) == 0
              && WinScreens.difference(WinScreens.boxed(flat, 200, 120), WinScreens.boxed(opened, 200, 120)) > 6)
        markModeChecks(check)
    }

    /// Mark mode's marks burned into a made-up screenshot, and their close-ups.
    static func markModeChecks(_ check: (String, Bool) -> Void) {
        let d = Displays.layout([Display(id: 1, monitor: nil, pixels: RECT(left: 0, top: 0, right: 2560, bottom: 1600), scale: 1.5)])[0]
        let w = 1568, h = 980
        var raw = [UInt8](repeating: 0, count: w * h * 4)
        for i in stride(from: 0, to: raw.count, by: 4) { raw[i] = 40; raw[i + 1] = 40; raw[i + 2] = 40; raw[i + 3] = 255 }
        let shot = WinShot(display: d, index: 1, hasCursor: true, width: w, height: h, data: Data([0xFF, 0xD8]), raw: raw,
                           grey: [], greyWidth: 0, greyHeight: 0)
        // A loop drawn round the middle of the screen, and a tap near the top left.
        let c = CGPoint(x: d.points.midX, y: d.points.midY)
        let loop = (0...40).map { i -> CGPoint in
            let a = Double(i) / 40 * 2 * .pi
            return CGPoint(x: Double(c.x) + 120 * cos(a), y: Double(c.y) + 70 * sin(a))
        }
        guard let ring = Mark.tidy(loop), let tap = Mark.tidy([CGPoint(x: 200, y: 900)]) else { return check("strokes tidy into marks", false) }
        check("a loop tidies into a ring, a tap into a point", ring.kind == .ring && tap.kind == .point)
        let burned = shot.burned(with: [(1, ring), (2, tap)])
        func isMagenta(_ x: Int, _ y: Int) -> Bool {
            let i = (y * w + x) * 4
            return burned.raw[i + 2] > 150 && burned.raw[i + 1] < 120 && burned.raw[i] > 100   // BGRA
        }
        let edge = burned.pixel(CGPoint(x: ring.rect.maxX, y: ring.rect.midY))
        let middle = burned.pixel(c)
        let badge = burned.pixel(ring.badge)
        check("a ring is burned into the screenshot on its outline, not across it",
              (-3...3).contains { isMagenta(Int(edge.x) + $0, Int(edge.y)) } && !isMagenta(Int(middle.x), Int(middle.y)))
        check("each mark gets its numbered badge", isMagenta(Int(badge.x) - 7, Int(badge.y)))
        check("the burned screenshot is a new JPEG", burned.data.starts(with: [0xFF, 0xD8]) && burned.data.count > 1000)
        let closeUp = burned.closeUp(of: ring)
        check("a mark has a close-up (\((closeUp?.count ?? 0) / 1024) KB)", closeUp?.starts(with: [0xFF, 0xD8]) == true)
        check("the mark is described to Claude in screenshot pixels",
              ring.describe(1, pixel: burned.pixel, elements: []).hasPrefix("1: circled the area ("))
        let bar = WinTypeBar(renderer: Renderer())
        bar.setMarks([ring])
        check("the type bar's button starts as \" Mark\"", bar.view.markTitle == " Mark")
        // The ask bar: from the right, ↩, Mark, the paperclip, then the conversation's chip.
        let l = bar.layout(topic: "GIS coursework · 2 files", marks: [])
        check("the paperclip sits between the topic chip and Mark",
              l.chip.maxX < l.clip.minX && l.clip.maxX < l.button.minX && l.clip.width == 26)
        let clip = TypeBarView.paperclip(at: .zero)
        let ys = clip.map(\.y), xs = clip.map(\.x)
        check("the paperclip is drawn inside its button",
              (ys.max()! - ys.min()!) <= 18 && (xs.max()! - xs.min()!) <= 8 && ys.max()! - ys.min()! >= 12)
        check("the chip leaves the typing room", l.room > 200)
        // The bar's own ×: what Esc does, by mouse. From the right: ×, ↩, Mark.
        let x = WinTypeBar.closeButton
        check("the bar has a × at its right end, 22 square, 16 in",
              x.maxX == 640 - 16 && x.width == 22 && x.height == 22 && x.midY == 30)
        check("Mark leaves room for ↩ and the ×", l.button.maxX == x.minX - 36 && l.button.maxX < x.minX)
        // Drawing: Mark reads Done, which stops drawing and keeps the marks.
        check("Mark's word counts the marks",
              WinTypeBar.markTitle(marks: [], drawing: false) == " Mark" && WinTypeBar.markTitle(marks: [ring], drawing: false) == " 1 \(ring.verb)"
                && WinTypeBar.markTitle(marks: [ring, ring], drawing: false) == " 2 marks")
        check("while they draw, Mark reads Done", WinTypeBar.markTitle(marks: [ring, ring], drawing: true) == " Done")
        bar.setDrawing(true)
        let done = bar.layout(topic: nil, marks: [ring])
        check("the bar's button reads Done while drawing, in the same place", done.title == " Done" && done.button.maxX == l.button.maxX)
        bar.setDrawing(false)
        check("and Mark again once drawing stops", bar.layout(topic: nil, marks: []).title == " Mark")
        let mm = WinMarkMode(renderer: Renderer())
        var told: [Bool] = []
        mm.onDrawing = { told.append($0) }
        mm.begin(); mm.begin(); mm.finish(); mm.finish()
        check("mark mode says when drawing starts and stops, once each", told == [true, false])
        // Report a problem: GitHub's new-issue page, filled in, nothing sent.
        let report = ReportProblem.url?.absoluteString ?? ""
        let body = ReportProblem.body()
        check("Report a problem opens a new issue labelled bug",
              report.hasPrefix("https://github.com/remodivito/navi/issues/new?") && report.contains("labels=bug"))
        check("its body names the version, Windows and the connection",
              body.contains("Navi \(AppVersion.number) \(AppVersion.stage)") && body.contains("· Windows 10.")
                && (body.hasSuffix("Claude Code") || body.hasSuffix("API key")))
        // Skills are tagged with the app's version: Explorer's, from its exe.
        var pid: DWORD = 0
        if let tray = FindWindowW(Array("Shell_TrayWnd".utf16) + [0], nil) { GetWindowThreadProcessId(tray, &pid) }
        let v = WinUIReader().version(of: Shell.AppInfo(bundleID: "explorer.exe", name: "Windows Explorer", pid: Int32(pid)))
        check("an app's version comes from its exe (Explorer \(v ?? "nil"))", pid == 0 || (v?.first?.isNumber == true && v!.contains(".")))
    }
}

/// `NaviWin --demo-marks`: every mark through the shell protocols, on the
/// display under the pointer, in about 20 seconds, with frame timing.
enum MarkDemo {
    static func run(capturable: Bool) -> Int32 {
        let renderer = Renderer.shared
        renderer.capturable = capturable
        guard renderer.start() else { print("FAIL graphics: \(renderer.startError)"); return 1 }
        let light = WinLight()
        let overlay = WinOverlay(light: light)
        let screens = WinScreens()
        let screen = screens.screenUnderPointer()
        guard let f = screens.frame(of: screen) else { return 1 }
        func at(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: f.minX + x * f.width, y: f.minY + y * f.height) }
        print("demo on a \(Int(f.width))×\(Int(f.height)) pt display; Esc stops it")

        light.summon()
        var steps: [(Double, () -> Void)] = []
        var t = 0.5
        func then(_ wait: Double, _ step: @escaping () -> Void) { steps.append((t, step)); t += wait }
        then(2.5) { overlay.drawPoint(at(0.2, 0.75), label: "A point", snapped: nil, on: screen, delay: light.trace([at(0.2, 0.75)])) }
        then(3) {
            let c = at(0.42, 0.72), pts = [c, CGPoint(x: c.x + 70, y: c.y)]
            light.set(.thinking)
            overlay.drawShape(.circle, pts, label: "A ring", on: screen, delay: light.trace(Sketch.polyline(.circle, pts, sketchy: true)))
        }
        then(3) {
            let pts = [at(0.6, 0.62), at(0.75, 0.78)]
            overlay.drawShape(.arrow, pts, label: "An arrow", on: screen, delay: light.trace(Sketch.polyline(.arrow, pts, sketchy: true)))
        }
        then(3) {
            let pts = [at(0.15, 0.4), at(0.25, 0.5), at(0.35, 0.38)]
            overlay.drawShape(.curve, pts, label: nil, on: screen, delay: light.trace(Sketch.polyline(.curve, pts, sketchy: true)))
        }
        then(3) {
            let r = CGRect(x: at(0.45, 0.35).x, y: at(0.45, 0.35).y, width: 260, height: 70)
            overlay.drawHighlight(r, label: "An area", on: screen, delay: light.trace(Overlay.corners(r)))
            light.roam(in: r)
        }
        then(3) {
            // A line of text: the highlighter band, swept behind the light.
            let r = CGRect(x: at(0.12, 0.25).x, y: at(0.12, 0.25).y, width: 300, height: 22)
            let run = [CGPoint(x: r.minX, y: r.midY), CGPoint(x: r.maxX, y: r.midY)]
            overlay.drawHighlight(r, label: nil, on: screen, delay: light.trace(run))
        }
        then(8.5) {
            // "Show me": the ghost drag, three times.
            light.comeBack()
            overlay.drawDemo([at(0.62, 0.3), at(0.7, 0.36), at(0.82, 0.33)], label: "drag it here", on: screen, delay: 0)
        }
        then(3) { overlay.write("x + 1 = 3", colours: [], at: at(0.72, 0.42), anchor: at(0.72, 0.42), on: screen, delay: light.trace([at(0.72, 0.42), at(0.82, 0.42)])) }
        then(3) {
            overlay.setInk(nil, letters: ["x": Colour(hex: "#F0AC5F")], on: screen)
            _ = overlay.transformWrite(at: at(0.72, 0.42), to: "x = 2", colours: [], on: screen)
        }
        then(3.5) {
            light.set(.idle)
            light.tint(.step)
            overlay.drawTarget(at(0.5, 0.18), radius: 28, label: "Save", snapped: nil, hover: false, on: screen, delay: 0)
            light.fly(to: at(0.5, 0.18), clear: 28)
        }
        // The click lands, and a new turn clearing everything at once doesn't cut the flash short.
        then(1.2) { overlay.stepTaken(); overlay.clearAll(); light.comeBack() }
        then(4) {
            // A control: the ring hugs it and breathes 8 points each side.
            let button = CGRect(x: at(0.3, 0.25).x, y: at(0.3, 0.25).y, width: 120, height: 32)
            overlay.drawTarget(CGPoint(x: button.midX, y: button.midY), radius: 20, label: "Export", snapped: button, hover: false, on: screen, delay: 0)
            overlay.drawTarget(at(0.7, 0.27), radius: 22, label: "the preview", snapped: nil, hover: true, on: screen, delay: 0)
        }
        then(1.2) { overlay.stepTaken() }
        then(0.5) { light.tint(.ink) }
        then(1) { overlay.fadeDrawings() }

        renderer.keepStats = true
        let began = Date()
        var next = 0
        while Date().timeIntervalSince(began) < t + 0.5 {
            RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            renderer.checkDisplays()
            while next < steps.count, Date().timeIntervalSince(began) >= steps[next].0 { steps[next].1(); next += 1 }
            if GetAsyncKeyState(VK_ESCAPE) < 0 { break }
        }
        renderer.keepStats = false
        light.rest(after: 0)
        RunLoop.main.run(until: Date().addingTimeInterval(0.7))
        print(renderer.stats.summary("marks demo"))
        renderer.stop()
        return 0
    }
}

extension Overlay {
    /// The order the light traces a highlight's corners, as the Mac.
    static func corners(_ r: CGRect) -> [CGPoint] {
        let e = r.insetBy(dx: -5, dy: -5)
        return [CGPoint(x: e.minX, y: e.minY), CGPoint(x: e.maxX, y: e.minY), CGPoint(x: e.maxX, y: e.maxY),
                CGPoint(x: e.minX, y: e.maxY), CGPoint(x: e.minX, y: e.minY)]
    }
}
enum Overlay {}

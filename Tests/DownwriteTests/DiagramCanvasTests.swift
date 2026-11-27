import XCTest
import AppKit
import WebKit
@testable import Downwrite
import DownwriteCore
import DownwriteDiagrams

/// The native diagram card (spec R12, R14 to R19; plan D5, D11): no web view, the picture drawn by `DiagramCanvas` as
/// WebKit draws the same SVG, the theme followed from the cache, typing that moves nothing and renders only what it must,
/// the error and unsupported cards, and the accessibility label.
@MainActor
final class DiagramCanvasTests: XCTestCase {
    private var windows: [NSWindow] = []

    override func tearDown() async throws {
        for w in windows { w.isReleasedWhenClosed = false; w.orderOut(nil); w.close() }
        windows = []
        try await super.tearDown()
    }

    private static let lightPalette = Palette.palette(for: .light)

    /// Every card, in the window or not (a card is in the text view only once placed near the screen: 2026-11-27-perf-pass, stage 5).
    private func cards(_ h: EditorHarness) -> [DiagramView] { h.coordinator.overlay.diagramViews }

    private func webViews(in view: NSView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap { webViews(in: $0) }
    }

    private func fence(_ source: String) -> String { "```mermaid\n\(source)\n```\n" }

    /// A source no other test (or earlier run in this process) has rendered, so the cache cannot answer for it.
    private func fresh(_ label: String) -> String { "\(label)\(UUID().uuidString.prefix(6))" }

    // MARK: R14

    func testNoWebViewForAnyDrawnTypeOrAnImageButOneForHTML() async throws {
        let sources = [
            "flowchart LR\n  A[Start] --> B{Ok?}\n  B -->|yes| C[Done]",
            "sequenceDiagram\n  Alice->>Bob: Hello\n  Bob-->>Alice: Hi",
            "classDiagram\n  Animal <|-- Dog\n  Animal : +int age",
            "stateDiagram-v2\n  [*] --> Idle\n  Idle --> Busy",
            "erDiagram\n  CUSTOMER ||--o{ ORDER : places",
            "gantt\n  title Plan\n  dateFormat YYYY-MM-DD\n  section A\n  Task :a1, 2026-01-01, 3d",
            "pie title Pets\n  \"Dogs\" : 5\n  \"Cats\" : 3",
            "mindmap\n  root((Idea))\n    A\n    B",
            "timeline\n  title History\n  2024 : Started\n  2025 : Shipped",
            "xychart-beta\n  x-axis [a, b, c]\n  bar [1, 3, 2]",
        ]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-canvas-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try ImageFixtures.png(width: 120, height: 60).write(to: dir.appendingPathComponent("pic.png"))
        let text = "# Diagrams\n\n" + sources.map { fence($0) }.joined(separator: "\nText.\n\n") + "\n![pic](pic.png)\n\nend\n"
        let h = EditorHarness(text: text, fileURL: dir.appendingPathComponent("doc.md"))
        h.select(0)
        let ready = await waitUntil {
            let c = cards(h)
            return c.count == 11 && c.filter { $0.drawing != nil }.count == 10 && c.contains(where: \.isImage)
        }
        XCTAssertTrue(ready, "cards: \(cards(h).map { ($0.drawing != nil, $0.isImage, $0.labelText ?? "") })")
        XCTAssertEqual(webViews(in: h.window.contentView!).count, 0, "a web view under the editor")
        XCTAssertFalse(cards(h).contains(where: \.hasWebView))

        let html = EditorHarness(text: "intro\n\n<p align=\"center\">Hello <b>world</b></p>\n\nafter\n")
        html.select(0)
        let shown = await waitUntil { cards(html).contains(where: \.isHTML) }
        XCTAssertTrue(shown, "the HTML card never rendered")
        XCTAssertEqual(webViews(in: html.window.contentView!).count, 1, "an HTML card keeps its web view")
    }

    // MARK: R15: the canvas against WebKit

    /// `size` points at `scale` pixels per point, white, then whatever `draw` puts in it; the luminance of each pixel, top row first.
    private func luminance(width: Int, height: Int, _ draw: (CGContext) -> Void) -> [Float] {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        draw(ctx)
        let data = ctx.data!.assumingMemoryBound(to: UInt8.self)
        var out = [Float](repeating: 1, count: width * height)
        for i in 0..<(width * height) {
            let r = Float(data[4 * i]) / 255, g = Float(data[4 * i + 1]) / 255, b = Float(data[4 * i + 2]) / 255
            out[i] = 0.2126 * r + 0.7152 * g + 0.0722 * b
        }
        return out
    }

    /// The page the export will use for a diagram: the SVG with the bundled Inter as `@font-face` rules.
    private func page(svg: String) -> String {
        var faces = ""
        for face in DiagramFonts.faces {
            faces += "@font-face{font-family:Inter;font-weight:\(face.weight);src:url(data:\(face.mime);base64,\(face.data.base64EncodedString())) format('woff2')}\n"
        }
        return "<!doctype html><html><head><meta charset=\"utf-8\"><style>\(faces)html,body{margin:0;padding:0;background:#ffffff}svg{display:block}</style></head><body>\(svg)</body></html>"
    }

    private final class Loader: NSObject, WKNavigationDelegate {
        var finished: CheckedContinuation<Void, Never>?
        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { finished?.resume(); finished = nil }
        func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { finished?.resume(); finished = nil }
    }

    /// The SVG as WebKit draws it, `width` × `height` points.
    private func webKitImage(svg: String, width: CGFloat, height: CGFloat) async throws -> (CGImage, CGSize) {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: WKWebViewConfiguration())
        let loader = Loader()
        web.navigationDelegate = loader
        window.contentView = web
        window.orderFront(nil)
        await withCheckedContinuation { cont in
            loader.finished = cont
            web.loadHTMLString(page(svg: svg), baseURL: nil)
        }
        _ = try await web.callAsyncJavaScript("await document.fonts.ready; return document.fonts.size", contentWorld: .page)
        try await Task.sleep(nanoseconds: 150_000_000)
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: width, height: height)
        let image: NSImage? = await withCheckedContinuation { cont in web.takeSnapshot(with: config) { img, _ in cont.resume(returning: img) } }
        let ns = try XCTUnwrap(image, "no WebKit snapshot")
        var rect = CGRect(origin: .zero, size: ns.size)
        return (try XCTUnwrap(ns.cgImage(forProposedRect: &rect, context: nil, hints: nil)), ns.size)
    }

    struct Agreement { var bboxDelta: CGFloat; var allPixels: Double; var inkMatched: Double; var inkA: Int; var inkB: Int }

    /// Pixels are ink when darker than mid-grey. `allPixels`: the share of all pixels on the same side; `inkMatched`: of
    /// each picture's ink, the share with ink of the other within `reach` pixels (anti-aliasing differs between CoreText
    /// and WebKit by a pixel at an edge, which this forgives; a shape or label drawn elsewhere it does not), the smaller
    /// of the two.
    private func compare(_ a: [Float], _ b: [Float], width: Int, height: Int, scale: CGFloat, reach: Int = 2) -> Agreement {
        let threshold: Float = 0.5
        let inkA = a.map { $0 < threshold }, inkB = b.map { $0 < threshold }
        var same = 0, countA = 0, countB = 0, matchedA = 0, matchedB = 0
        var boxA = (minX: Int.max, minY: Int.max, maxX: -1, maxY: -1), boxB = boxA
        func near(_ ink: [Bool], _ x: Int, _ y: Int) -> Bool {
            for yy in max(0, y - reach)...min(height - 1, y + reach) {
                for xx in max(0, x - reach)...min(width - 1, x + reach) where ink[yy * width + xx] { return true }
            }
            return false
        }
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                let pa = inkA[i], pb = inkB[i]
                if pa == pb { same += 1 }
                if pa {
                    countA += 1; boxA = (min(boxA.minX, x), min(boxA.minY, y), max(boxA.maxX, x), max(boxA.maxY, y))
                    if pb || near(inkB, x, y) { matchedA += 1 }
                }
                if pb {
                    countB += 1; boxB = (min(boxB.minX, x), min(boxB.minY, y), max(boxB.maxX, x), max(boxB.maxY, y))
                    if pa || near(inkA, x, y) { matchedB += 1 }
                }
            }
        }
        let delta = [abs(boxA.minX - boxB.minX), abs(boxA.minY - boxB.minY), abs(boxA.maxX - boxB.maxX), abs(boxA.maxY - boxB.maxY)].max() ?? 0
        let matched = min(countA == 0 ? 1 : Double(matchedA) / Double(countA), countB == 0 ? 1 : Double(matchedB) / Double(countB))
        return Agreement(bboxDelta: CGFloat(delta) / scale, allPixels: Double(same) / Double(width * height),
                         inkMatched: matched, inkA: countA, inkB: countB)
    }

    /// Measured on the first honest run (plan, build record), with a little headroom: the worst fixture's ink boxes within
    /// `maxBoxDelta`, its pixels at least `minAgreement` the same, and at least `minInkMatched` of either picture's ink
    /// matched by the other's within 1 pt.
    static let maxBoxDelta: CGFloat = 1.5
    static let minAgreement = 0.985
    static let minInkMatched = 0.99

    func testTheCanvasDrawsWhatWebKitDrawsForTheSameSVG() async throws {
        let scale: CGFloat = 2
        var report: [String] = []
        for name in ["flowchart-readme", "sequence-readme", "class-readme", "er-readme", "pie-basic", "gantt-basic"] {
            let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/diagrams/\(name).mmd")
            let source = try String(contentsOf: url, encoding: .utf8)
            guard case .svg(let svg, _, _) = NativeMermaid.render(source, theme: Self.lightPalette.diagramTheme()) else { return XCTFail(name) }
            let drawing = try XCTUnwrap(DiagramSVG.parse(svg), name)
            let w = CGFloat(drawing.size.width), h = CGFloat(drawing.size.height)
            let pw = Int((w * scale).rounded(.up)), ph = Int((h * scale).rounded(.up))
            let canvas = luminance(width: pw, height: ph) { ctx in
                ctx.translateBy(x: 0, y: CGFloat(ph))
                ctx.scaleBy(x: scale, y: -scale)
                DiagramCanvas.draw(drawing, in: ctx, fitting: CGRect(x: 0, y: 0, width: w, height: h))
            }
            let (image, size) = try await webKitImage(svg: svg, width: w, height: h)
            // At its own size, top-left aligned: stretching a snapshot of a whole-point window onto a fractional picture
            // would move its right and bottom edges by up to a pixel.
            let web = luminance(width: pw, height: ph) { ctx in
                ctx.interpolationQuality = .high
                ctx.draw(image, in: CGRect(x: 0, y: CGFloat(ph) - size.height * scale, width: size.width * scale, height: size.height * scale))
            }
            let a = compare(canvas, web, width: pw, height: ph, scale: scale)
            let line = String(format: "%@: ink box Δ %.2f pt, pixels %.4f, ink matched within 1 pt %.4f (canvas %d, WebKit %d ink pixels)",
                              name, a.bboxDelta, a.allPixels, a.inkMatched, a.inkA, a.inkB)
            report.append(line)
            XCTAssertGreaterThan(a.inkA, 100, "\(name): the canvas drew next to nothing")
            XCTAssertLessThanOrEqual(a.bboxDelta, Self.maxBoxDelta, line)
            XCTAssertGreaterThanOrEqual(a.allPixels, Self.minAgreement, line)
            XCTAssertGreaterThanOrEqual(a.inkMatched, Self.minInkMatched, line)
            if ProcessInfo.processInfo.environment["DW_CANVAS_DUMP"] != nil {
                let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["DW_CANVAS_DUMP"]!)
                try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
                try? NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name)-webkit.png"))
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                           isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                let ctx = NSGraphicsContext.current!.cgContext
                ctx.setFillColor(.white); ctx.fill(CGRect(x: 0, y: 0, width: pw, height: ph))
                ctx.translateBy(x: 0, y: CGFloat(ph)); ctx.scaleBy(x: scale, y: -scale)
                DiagramCanvas.draw(drawing, in: ctx, fitting: CGRect(x: 0, y: 0, width: w, height: h))
                NSGraphicsContext.restoreGraphicsState()
                try? rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("\(name)-canvas.png"))
            }
        }
        print("R15: " + report.joined(separator: "\nR15: "))
    }

    // MARK: R12

    func testANewPaletteRedrawsInItsColoursAndFromTheCacheWhenItCan() async throws {
        let label = fresh("Theme")
        let h = EditorHarness(text: "intro\n\n" + fence("flowchart LR\n  A[\(label)] --> B[Two]") + "\nafter\n")
        h.select(0)
        let lightShown = await waitUntil { cards(h).first?.drawing != nil }
        XCTAssertTrue(lightShown)
        let card = try XCTUnwrap(cards(h).first)
        let light = try XCTUnwrap(card.drawing)

        h.window.appearance = NSAppearance(named: .darkAqua)
        h.coordinator.appearanceDidChange()
        XCTAssertEqual(card.drawing, light, "the old picture stays until the dark one is ready")
        let darkShown = await waitUntil { card.drawing != nil && card.drawing != light }
        XCTAssertTrue(darkShown, "the card was not drawn again in the dark theme")
        let dark = try XCTUnwrap(card.drawing)
        func fills(_ d: DiagramDrawing) -> Set<String> {
            Set(d.ops.compactMap { op -> String? in
                switch op {
                case .shape(let s): return s.paint.fill?.hex
                case .text(let t): return t.spans.first?.fill?.hex
                }
            })
        }
        XCTAssertTrue(fills(dark).isDisjoint(with: fills(light)), "light \(fills(light).sorted()), dark \(fills(dark).sorted())")
        XCTAssertEqual(dark.ops.count, light.ops.count)

        let renders = DiagramRenderer.shared.renderCount
        h.window.appearance = NSAppearance(named: .aqua)
        h.coordinator.appearanceDidChange()
        XCTAssertEqual(card.drawing, light, "back to light at once, from the cache")
        XCTAssertEqual(DiagramRenderer.shared.renderCount, renders, "a cached theme is not rendered again")
        XCTAssertTrue(cards(h).first === card, "the same card")
    }

    // MARK: R17

    func testTypingMovesNothingAndRendersOnlyTheDiagramBeingEdited() async throws {
        let label = fresh("Start")
        let paragraph = "A paragraph of plain words that is long enough to wrap across the column at least once here."
        let text = (0..<6).map { "\(paragraph) \($0)" }.joined(separator: "\n\n") + "\n\n"
            + fence("flowchart LR\n  A[\(label)] --> B[Stop]") + "\n" + (6..<12).map { "\(paragraph) \($0)" }.joined(separator: "\n\n") + "\n"
        let h = EditorHarness(text: text)
        h.pinColumnWidth()
        h.select(0)
        let shown = await waitUntil { cards(h).first?.drawing != nil }
        XCTAssertTrue(shown)
        let card = try XCTUnwrap(cards(h).first)
        let before = try XCTUnwrap(card.drawing)
        let renderer = DiagramRenderer.shared

        // Inside the source: the caret goes into the label first (the source opens), then five keys.
        h.placeCaret(at: h.index(of: label) + label.utf16.count)
        let renders = renderer.renderCount
        let reservedBefore = h.coordinator.overlay.reservedHeights
        for key in ["x", "y", "z", "w", "v"] {
            var edits: [NSRange] = []
            let line = (h.textView.string as NSString).lineRange(for: h.textView.selectedRange())
            let g = h.recordGeometry { edits = h.recordEdits { h.type(key) } }
            XCTAssertLessThanOrEqual(g.clip, 0.5, "the scroll position moved: \(g)")
            XCTAssertLessThanOrEqual(g.height, 0.5, "the text view's height moved: \(g)")
            for e in edits {
                XCTAssertTrue(e.location >= line.location && NSMaxRange(e) <= NSMaxRange(line) + 1, "edit \(e) outside the typed line \(line)")
            }
            XCTAssertEqual(card.drawing, before, "the old picture stays while typing")
            XCTAssertNil(card.labelText, "no Rendering… over the picture")
        }
        XCTAssertEqual(renderer.renderCount, renders, "nothing is rendered before the pause")
        // The picture arrives once, and only the storage writes a changed height needs.
        let observed = Recorded<[NSRange]>([])
        let store = h.storage
        let token = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: store, queue: nil) { _ in
            MainActor.assumeIsolated { observed.value.append(store.editedRange) }
        }
        let redrawn = await waitUntil { card.drawing != nil && card.drawing != before }
        try await Task.sleep(nanoseconds: 400_000_000)
        NotificationCenter.default.removeObserver(token)
        XCTAssertTrue(redrawn, "the edited diagram was not drawn again")
        XCTAssertEqual(renderer.renderCount, renders + 1, "a burst of five keys renders once")
        let texts = card.drawing?.ops.compactMap { op -> String? in if case .text(let t) = op { return t.string }; return nil } ?? []
        XCTAssertTrue(texts.contains(label + "xyzwv"), "\(texts)")
        // (A left-to-right chart is as tall as its tallest node: a longer label widens it and leaves its height alone.)
        XCTAssertEqual(h.coordinator.overlay.reservedHeights, reservedBefore, "the label edit was chosen to keep the picture's height")
        XCTAssertEqual(observed.value, [], "the picture's height did not change, so nothing may write the text storage")
        XCTAssertTrue(cards(h).first === card)

        // Outside every diagram: no render, the card untouched.
        h.placeCaret(at: h.index(of: "\(paragraph) 9") + 10)
        let afterEdit = card.drawing
        let renders2 = renderer.renderCount
        for key in ["a", " ", "b", "c", " "] {
            var edits: [NSRange] = []
            let line = (h.textView.string as NSString).lineRange(for: h.textView.selectedRange())
            let g = h.recordGeometry { edits = h.recordEdits { h.type(key) } }
            XCTAssertLessThanOrEqual(g.clip, 0.5, "the scroll position moved: \(g)")
            XCTAssertLessThanOrEqual(g.height, 0.5, "the text view's height moved: \(g)")
            for e in edits {
                XCTAssertTrue(e.location >= line.location && NSMaxRange(e) <= NSMaxRange(line) + 1, "edit \(e) outside the typed paragraph \(line)")
            }
        }
        // Above the diagram too (the card moves with its block: same card, same picture).
        h.placeCaret(at: h.index(of: "\(paragraph) 2") + 10)
        for key in ["d", "\n", "e"] { h.type(key) }
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(renderer.renderCount, renders2, "a keystroke outside every diagram renders nothing")
        XCTAssertTrue(cards(h).count == 1 && cards(h).first === card, "the same card")
        XCTAssertEqual(card.drawing, afterEdit)
        XCTAssertEqual(h.coordinator.overlay.layoutProblems(analysis: h.coordinator.analysis), [])
    }

    // MARK: R16: the room below the block

    func testTheRoomBelowTheBlockIsThePictureAndItsPadding() async throws {
        let h = EditorHarness(text: "intro\n\n" + fence("flowchart TD\n  A[\(fresh("Room"))] --> B --> C") + "\nafter\n")
        h.pinColumnWidth()
        h.select(0)
        let shown = await waitUntil { cards(h).first?.drawing != nil && (h.coordinator.overlay.reservedHeights[2] ?? 0) > 100 }
        XCTAssertTrue(shown)
        let card = try XCTUnwrap(cards(h).first)
        h.textView.layoutManager?.ensureLayout(for: h.textView.textContainer!)
        h.coordinator.overlay.reposition(analysis: h.coordinator.analysis)
        let natural = try XCTUnwrap(card.naturalSize)
        let column = h.textView.bounds.width - h.textView.textContainerInset.width * 2
        let fit = MermaidSupport.fittedSize(natural, maxWidth: Double(column - 32))
        XCTAssertEqual(h.coordinator.overlay.reservedHeights[2] ?? 0, CGFloat(fit.height) + 32 + 14, accuracy: 0.01)
        XCTAssertEqual(card.frame.height, CGFloat(fit.height) + 32, accuracy: 0.01)
        // The next line (the blank one after the fence) starts below the card, 10 pt clear of it.
        let lm = h.textView.layoutManager!
        let after = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: h.index(of: "after") - 1), effectiveRange: nil)
        let top = after.minY + h.textView.textContainerOrigin.y
        XCTAssertGreaterThanOrEqual(top, card.frame.maxY, "the text after the block runs under the card")
        XCTAssertLessThanOrEqual(top, card.frame.maxY + 14, "a gap under the card")
        XCTAssertEqual(h.coordinator.overlay.layoutProblems(analysis: h.coordinator.analysis), [])
    }

    // MARK: R18, R19

    func testErrorAndUnsupportedCards() async throws {
        // An unknown keyword, and an error inside a type Downwrite draws (the flowchart reader refuses the direction `XY`).
        let h = EditorHarness(text: fence("not a diagram at all ???") + "\ntext\n\n" + fence("journey\n  title Day\n  section Work\n    Code: 5: Me")
                              + "\nmore\n\n" + fence("flowchart XY\n  A --> B") + "\nend\n")
        h.select(h.storage.length)
        let ready = await waitUntil { cards(h).count == 3 && cards(h).allSatisfy { $0.labelText != nil && $0.labelText != "Rendering…" } }
        XCTAssertTrue(ready)
        let byLine = Dictionary(uniqueKeysWithValues: h.coordinator.overlay.reservedHeights.map { ($0.key, $0.value) })
        XCTAssertEqual(byLine.values.sorted(), [56, 56, 56], "\(byLine)")
        let sorted = cards(h).sorted { $0.frame.minY < $1.frame.minY }
        let error = sorted[0], note = sorted[1], inType = sorted[2]
        XCTAssertTrue(error.labelText?.hasPrefix("Diagram error — ") ?? false, error.labelText ?? "")
        XCTAssertTrue(inType.labelText?.hasPrefix("Diagram error — ") ?? false, inType.labelText ?? "")
        XCTAssertTrue(inType.labelText?.contains("flowchart XY") ?? false, inType.labelText ?? "")
        XCTAssertEqual(inType.labelStyle, .error)
        XCTAssertEqual(inType.labelColor, .systemRed)
        XCTAssertNil(inType.drawing)
        XCTAssertEqual(error.labelStyle, .error)
        XCTAssertEqual(error.labelColor, .systemRed)
        XCTAssertEqual(note.labelText, MermaidSupport.unsupportedNote(kind: "journey"))
        XCTAssertEqual(note.labelText, "Downwrite cannot draw journey diagrams yet.")
        XCTAssertEqual(note.labelStyle, .note)
        let secondary = h.coordinator.styler.palette.secondaryText.nsColor.usingColorSpace(.sRGB)
        XCTAssertEqual(note.labelColor?.usingColorSpace(.sRGB), secondary, "the note is in the secondary text colour")
        XCTAssertNotEqual(note.labelColor, .systemRed)
        XCTAssertNil(error.drawing)
        XCTAssertNil(note.drawing)
    }

    func testTheCardSaysWhatItShows() async throws {
        let h = EditorHarness(text: fence("flowchart LR\n  accTitle: Release flow \(fresh(""))\n  A --> B") + "\ntext\n\n" + fence("pie\n  \"a\" : 1\n  \"b\" : 2") + "\nend\n")
        h.select(h.storage.length)
        let ready = await waitUntil { cards(h).count == 2 && cards(h).allSatisfy { $0.drawing != nil } }
        XCTAssertTrue(ready)
        let sorted = cards(h).sorted { $0.frame.minY < $1.frame.minY }
        let flow = sorted[0].diagramCanvas, pie = sorted[1].diagramCanvas
        XCTAssertTrue(flow.isAccessibilityElement())
        XCTAssertEqual(flow.accessibilityRole(), .image)
        XCTAssertTrue(flow.accessibilityLabel()?.hasPrefix("Diagram: flowchart, Release flow") ?? false, flow.accessibilityLabel() ?? "")
        XCTAssertEqual(pie.accessibilityLabel(), "Diagram: pie")
    }

    // MARK: A resized canvas is drawn again (final review P1)

    /// The ink box of what the canvas's layer renders at its current bounds. `CALayer.render(in:)` on a view's backing
    /// layer draws through the view (an honest readout of the stale bitmap does not exist: the layer's contents are a private
    /// `NSViewBackingLayerContents`), so this checks the shape a draw at the new size gives; whether that draw happened at all
    /// is what `drawCount` and `lastDrawnSize` show.
    private func layerInk(_ view: NSView) -> (width: CGFloat, height: CGFloat, pixels: Int) {
        let layer = view.layer!
        let scale: CGFloat = 2
        let w = Int(view.bounds.width * scale), h = Int(view.bounds.height * scale)
        let lum = luminance(width: w, height: h) { ctx in
            ctx.scaleBy(x: scale, y: scale)
            layer.render(in: ctx)
        }
        var box = (minX: Int.max, minY: Int.max, maxX: -1, maxY: -1), count = 0
        for y in 0..<h {
            for x in 0..<w where lum[y * w + x] < 0.9 {
                count += 1
                box = (min(box.minX, x), min(box.minY, y), max(box.maxX, x), max(box.maxY, y))
            }
        }
        guard count > 0 else { return (0, 0, 0) }
        return (CGFloat(box.maxX - box.minX + 1) / scale, CGFloat(box.maxY - box.minY + 1) / scale, count)
    }

    private func hostedCanvas(_ drawing: DiagramDrawing, size: NSSize) -> DiagramCanvas {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 400))
        content.wantsLayer = true
        window.contentView = content
        let canvas = DiagramCanvas(frame: NSRect(origin: .zero, size: size))
        canvas.drawing = drawing
        content.addSubview(canvas)
        window.orderFront(nil)
        return canvas
    }

    private func display(_ view: NSView) {
        view.window?.displayIfNeeded()
        view.displayIfNeeded()
        CATransaction.flush()
    }

    private func wideDrawing() throws -> DiagramDrawing {
        let source = "flowchart LR\n  A[Alpha] --> B[Beta] --> C[Gamma] --> D[Delta]"
        guard case .svg(let svg, _, _) = NativeMermaid.render(source, theme: Self.lightPalette.diagramTheme()) else {
            throw XCTSkip("no picture")
        }
        return try XCTUnwrap(DiagramSVG.parse(svg))
    }

    func testAResizedCanvasIsDrawnAgainAtItsNewSize() throws {
        let drawing = try wideDrawing()
        XCTAssertGreaterThan(drawing.size.width, 300, "the test needs a picture wider than the narrowed canvas")
        let canvas = hostedCanvas(drawing, size: NSSize(width: 700, height: 200))
        display(canvas)
        XCTAssertEqual(canvas.lastDrawnSize, CGSize(width: 700, height: 200))
        let wide = layerInk(canvas)
        XCTAssertGreaterThan(wide.pixels, 100, "nothing in the layer")

        // Narrower: a different aspect ratio, so a stretched old bitmap would be squashed sideways.
        let draws = canvas.drawCount
        canvas.setFrameSize(NSSize(width: 250, height: 200))
        display(canvas)
        XCTAssertGreaterThan(canvas.drawCount, draws, "the canvas was not drawn again after its size changed")
        XCTAssertEqual(canvas.lastDrawnSize, CGSize(width: 250, height: 200))
        let resized = layerInk(canvas)

        let fresh = hostedCanvas(drawing, size: NSSize(width: 250, height: 200))
        display(fresh)
        let expected = layerInk(fresh)
        let message = "resized ink \(resized), a fresh canvas \(expected), before the resize \(wide)"
        XCTAssertEqual(resized.width, expected.width, accuracy: 1.5, message)
        XCTAssertEqual(resized.height, expected.height, accuracy: 1.5, message)

        // A new backing scale (the window moved to another screen) draws again too.
        display(canvas)
        let settled = canvas.drawCount
        canvas.viewDidChangeBackingProperties()
        display(canvas)
        XCTAssertGreaterThan(canvas.drawCount, settled, "a backing-scale change does not draw again")
    }

    func testACardIsDrawnAgainWhenTheColumnNarrows() async throws {
        let source = "flowchart LR\n  A[\(fresh("Alpha"))] --> B[Beta] --> C[Gamma] --> D[Delta] --> E[Epsilon] --> F[Zeta]"
        let h = EditorHarness(text: "intro\n\n" + fence(source) + "\nafter\n")
        h.pinColumnWidth()
        h.select(h.storage.length)
        let shown = await waitUntil { cards(h).first?.drawing != nil && (h.coordinator.overlay.reservedHeights[2] ?? 0) > 60 }
        XCTAssertTrue(shown)
        let card = try XCTUnwrap(cards(h).first)
        let canvas = card.diagramCanvas
        let drawing = try XCTUnwrap(card.drawing)
        h.coordinator.overlay.reposition(analysis: h.coordinator.analysis)
        card.layoutSubtreeIfNeeded()
        display(canvas)
        let before = canvas.bounds.size
        XCTAssertEqual(canvas.lastDrawnSize, before)
        XCTAssertGreaterThan(CGFloat(drawing.size.width), 500, "the picture must be wider than the narrowed column")

        h.textView.setFrameSize(NSSize(width: 560, height: h.textView.frame.height))
        let moved = await waitUntil(timeout: 8) { card.frame.width < before.width + 32 - 1 }
        XCTAssertTrue(moved, "the card did not follow the column: \(h.geometryReport())")
        card.layoutSubtreeIfNeeded()
        display(canvas)
        XCTAssertNotEqual(canvas.bounds.size, before)
        XCTAssertEqual(canvas.lastDrawnSize, canvas.bounds.size, "the canvas was not drawn at its new size")
        let ink = layerInk(canvas)
        let fresh = hostedCanvas(drawing, size: canvas.bounds.size)
        display(fresh)
        let expected = layerInk(fresh)
        XCTAssertGreaterThan(ink.pixels, 100)
        let message = "the card's layer \(ink), a fresh canvas of its size \(expected)"
        XCTAssertEqual(ink.width, expected.width, accuracy: 1.5, message)
        XCTAssertEqual(ink.height, expected.height, accuracy: 1.5, message)
    }

    // MARK: A moved block keeps its own card (final review P2)

    func testLinesInsertedAboveTwoDiagramsLeaveEachWithItsOwnCard() async throws {
        let a = fresh("Alpha"), b = fresh("Beta")
        // Two pictures of different heights, so a card shown under the wrong block would reserve the wrong room.
        let text = "intro\n\n" + fence("flowchart TD\n  A[\(a)] --> B[Two] --> C[Three]") + "\nmiddle\n\n"
            + fence("flowchart LR\n  P[\(b)] --> Q[Other]") + "\nafter\n"
        let h = EditorHarness(text: text)
        h.pinColumnWidth()
        h.select(0)
        let overlay: DiagramOverlay = h.coordinator.overlay!
        let lines = h.coordinator.analysis.previewBlocks.map(\.firstLine)
        XCTAssertEqual(lines.count, 2)
        let (lineA, lineB) = (lines[0], lines[1])
        let ready = await waitUntil {
            overlay.card(firstLine: lineA)?.drawing != nil && overlay.card(firstLine: lineB)?.drawing != nil
                && (overlay.reservedHeights[lineA] ?? 72) != 72 && (overlay.reservedHeights[lineB] ?? 72) != 72
        }
        XCTAssertTrue(ready)
        let cardA = try XCTUnwrap(overlay.card(firstLine: lineA)), cardB = try XCTUnwrap(overlay.card(firstLine: lineB))
        let pictureA = try XCTUnwrap(cardA.drawing), pictureB = try XCTUnwrap(cardB.drawing)
        let roomA = try XCTUnwrap(overlay.reservedHeights[lineA]), roomB = try XCTUnwrap(overlay.reservedHeights[lineB])
        XCTAssertNotEqual(roomA, roomB, "the test needs two heights")
        let renders = DiagramRenderer.shared.renderCount

        // One edit that moves the first block exactly onto the line the second one started on.
        let shift = lineB - lineA
        let inserted = String(repeating: "x\n", count: shift)
        let at = h.index(of: "\n\n```mermaid") + 1
        h.select(at)
        var edits: [NSRange] = []
        let g = h.recordGeometry { edits = h.recordEdits { h.type(inserted) } }
        XCTAssertLessThanOrEqual(g.clip, 0.5, "the scroll position moved: \(g)")
        XCTAssertLessThanOrEqual(g.height, 0.5, "the text view's height went past where it settled: \(g)")
        let insertedRange = NSRange(location: at, length: inserted.utf16.count)
        for e in edits {
            XCTAssertTrue(e.location >= insertedRange.location && NSMaxRange(e) <= NSMaxRange(insertedRange) + 1,
                          "a storage write \(e) outside the inserted lines \(insertedRange)")
        }
        func check(_ when: String) {
            XCTAssertTrue(overlay.card(firstLine: lineA + shift) === cardA, "\(when): the first block lost its card")
            XCTAssertTrue(overlay.card(firstLine: lineB + shift) === cardB, "\(when): the second block lost its card")
            XCTAssertTrue(cardA.drawing == pictureA, "\(when): the first block shows another picture")
            XCTAssertTrue(cardB.drawing == pictureB, "\(when): the second block shows another picture")
            XCTAssertEqual(overlay.reservedHeights[lineA + shift], roomA, "\(when): the first block's room")
            XCTAssertEqual(overlay.reservedHeights[lineB + shift], roomB, "\(when): the second block's room")
            XCTAssertEqual(DiagramRenderer.shared.renderCount, renders, "\(when): nothing is rendered")
        }
        check("at once")
        func laidOutHeight() -> CGFloat {
            h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
            return h.textView.layoutManager!.usedRect(for: h.textView.textContainer!).height
        }
        let height = laidOutHeight()
        try await Task.sleep(nanoseconds: 400_000_000)
        check("after the pause")
        XCTAssertEqual(laidOutHeight(), height, "the text's height changed again after the edit")
        XCTAssertEqual(cards(h).count, 2)
        XCTAssertEqual(overlay.layoutProblems(analysis: h.coordinator.analysis), [])

        // An edit inside a diagram's source still keeps that block's card: the old picture stays, one render follows the pause.
        h.placeCaret(at: h.index(of: a) + a.utf16.count)
        h.type("q")
        XCTAssertTrue(overlay.card(firstLine: lineA + shift) === cardA, "the edited block lost its card")
        XCTAssertTrue(cardA.drawing == pictureA, "the old picture stays while the new one is drawn")
        let redrawn = await waitUntil { cardA.drawing != nil && cardA.drawing != pictureA }
        XCTAssertTrue(redrawn)
        XCTAssertEqual(DiagramRenderer.shared.renderCount, renders + 1, "one render for the edit")
        XCTAssertTrue(overlay.card(firstLine: lineB + shift) === cardB)
        XCTAssertTrue(cardB.drawing == pictureB)
    }

    // MARK: The renderer

    /// Final review #4: a request cancelled while it waits for its slot is not rendered when it wakes.
    func testACancelledWaitingRequestIsNotRendered() async {
        let r = DiagramRenderer.shared
        let theme = Self.lightPalette.diagramTheme()
        let gate = DispatchSemaphore(value: 0)
        let released = Recorded(false)
        func release() { if !released.value { released.value = true; gate.signal() } }
        addTeardownBlock { MainActor.assumeIsolated { release() } }
        let slot = DiagramRenderer.Slot()
        let tag = UUID().uuidString.prefix(6)
        let renders = r.renderCount
        r.runOnRenderThread { gate.wait() }                 // (holds the first request in flight)
        let first = Task { await r.render(source: "flowchart LR\n  C\(tag)1 --> D", theme: theme, slot: slot) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        let second = Task { await r.render(source: "flowchart LR\n  C\(tag)2 --> D", theme: theme, slot: slot) }
        try? await Task.sleep(nanoseconds: 100_000_000)
        second.cancel()
        release()
        let a = await first.value, b = await second.value
        XCTAssertNil(a, "the request in flight was superseded (its result is only cached)")
        XCTAssertNotNil(r.cached(source: "flowchart LR\n  C\(tag)1 --> D", theme: theme), "the request in flight finished")
        XCTAssertNil(b, "the cancelled request answers nil")
        XCTAssertEqual(r.renderCount, renders + 1, "the cancelled request was rendered anyway")
        XCTAssertNil(r.cached(source: "flowchart LR\n  C\(tag)2 --> D", theme: theme))
    }

    func testTheCacheIsBoundedAndLeastRecentlyUsedGoesFirst() async {
        let r = DiagramRenderer.shared
        let theme = Self.lightPalette.diagramTheme()
        let tag = UUID().uuidString.prefix(6)
        let first = "flowchart LR\n  A\(tag)0 --> B"
        _ = await r.render(source: first, theme: theme)
        for i in 1...DiagramRenderer.maxEntries {
            _ = await r.render(source: "flowchart LR\n  A\(tag)\(i) --> B", theme: theme)
            if i == DiagramRenderer.maxEntries / 2 { XCTAssertNotNil(r.cached(source: first, theme: theme), "used again: kept") }
        }
        XCTAssertLessThanOrEqual(r.cacheStatistics.entries, DiagramRenderer.maxEntries)
        XCTAssertLessThanOrEqual(r.cacheStatistics.bytes, DiagramRenderer.maxBytes)
        XCTAssertNotNil(r.cached(source: first, theme: theme), "the source used half way through is still there")
        XCTAssertNil(r.cached(source: "flowchart LR\n  A\(tag)1 --> B", theme: theme), "the least recently used is gone")
    }
}

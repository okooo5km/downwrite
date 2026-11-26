import XCTest
import AppKit
import WebKit
@testable import Downwrite
import DownwriteCore

/// Every kind of card in one document (after the math merge): a Mermaid diagram, a `math` fence, a `$$` block, an inline formula,
/// a CSV card, an image and an HTML block. Each gets its own card of the right kind under its own block, nothing overlaps, typing
/// in a paragraph renders and moves nothing, lines typed above all of them keep every card with its block, and the export carries
/// the diagram and the formulas each in its own slot. The harness windows are closed by `WindowSweeper`.
@MainActor
final class CoexistenceTests: XCTestCase {
    static let document = """
    # Everything at once

    Inline $x^2$ in a sentence.

    ```mermaid
    flowchart LR
      A[Start] --> B[Stop]
    ```

    ```math
    \\sum_{i=1}^{n} i
    ```

    $$
    \\frac{a}{b}
    $$

    ```csv
    name,n
    Ann,1
    ```

    ![pic](pic.png)

    <div align="center"><b>Hello</b> block</div>

    The end of the document, a paragraph long enough to type in.

    """

    private func folder() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("dw-coexist-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        try ImageFixtures.png(width: 120, height: 60).write(to: dir.appendingPathComponent("pic.png"))
        return dir
    }

    private func webViews(in view: NSView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap { webViews(in: $0) }
    }

    private func settle(_ h: EditorHarness) {
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
            h.coordinator.overlay.reposition(analysis: h.coordinator.analysis)
            h.coordinator.mathOverlay.reposition(analysis: h.coordinator.analysis)
        }
    }

    private func problems(_ h: EditorHarness) -> [String] {
        let a = h.coordinator.analysis
        return h.coordinator.overlay.layoutProblems(analysis: a) + h.coordinator.mathOverlay.layoutProblems(analysis: a)
            + h.coordinator.tableOverlay.layoutProblems()
    }

    /// Every card's frame, top to bottom.
    private func frames(_ h: EditorHarness) -> [NSRect] {
        let o = h.coordinator.overlay!
        return (o.diagramViews.map(\.frame) + o.tableCardViews.map(\.frame) + h.coordinator.mathOverlay.cards.map(\.frame)).sorted { $0.minY < $1.minY }
    }

    private struct Cards {
        var diagram: DiagramView, image: DiagramView, html: DiagramView, csv: DataTableCardView
        var fence: MathCardView, dollars: MathCardView
        var lines: (diagram: Int, image: Int, html: Int, csv: Int, fence: Int, dollars: Int)
    }

    private func cards(_ h: EditorHarness) throws -> Cards {
        let blocks = h.coordinator.analysis.previewBlocks
        func line(_ match: (PreviewBlock.Kind) -> Bool) throws -> [Int] { blocks.filter { match($0.kind) }.map(\.firstLine) }
        let diagram = try line { if case .mermaid = $0 { return true } else { return false } }
        let image = try line { if case .image = $0 { return true } else { return false } }
        let html = try line { if case .html = $0 { return true } else { return false } }
        let csv = try line { if case .dataTable = $0 { return true } else { return false } }
        let math = try line { if case .math = $0 { return true } else { return false } }
        XCTAssertEqual([diagram.count, image.count, html.count, csv.count, math.count], [1, 1, 1, 1, 2], "\(blocks.map(\.kind))")
        let o: DiagramOverlay = h.coordinator.overlay!, m: MathOverlay = h.coordinator.mathOverlay!
        return Cards(diagram: try XCTUnwrap(o.card(firstLine: diagram[0])), image: try XCTUnwrap(o.card(firstLine: image[0])),
                     html: try XCTUnwrap(o.card(firstLine: html[0])), csv: try XCTUnwrap(o.tableCardView(firstLine: csv[0])),
                     fence: try XCTUnwrap(m.card(forBlockAt: math[0])), dollars: try XCTUnwrap(m.card(forBlockAt: math[1])),
                     lines: (diagram[0], image[0], html[0], csv[0], math[0], math[1]))
    }

    private func ready(_ h: EditorHarness) async -> Bool {
        await waitUntil {
            let o = h.coordinator.overlay!
            let views = o.diagramViews
            return views.count == 3 && views.contains { $0.drawing != nil } && views.contains(where: \.isImage) && views.contains(where: \.isHTML)
                && o.reservedHeights.values.allSatisfy { $0 != 72 } && o.tableCardViews.count == 1 && h.coordinator.mathOverlay.cards.count == 2
        }
    }

    func testEveryBlockHasItsOwnCardAndTypingKeepsThemAll() async throws {
        let dir = try folder()
        let h = EditorHarness(text: Self.document, fileURL: dir.appendingPathComponent("doc.md"))
        h.pinColumnWidth()
        let endParagraph = h.index(of: "The end of the document")
        h.select(endParagraph + 10)
        let isReady = await ready(h)
        XCTAssertTrue(isReady, "cards: \(h.coordinator.overlay.diagramViews.map { ($0.drawing != nil, $0.isImage, $0.isHTML) }), "
                      + "csv \(h.coordinator.overlay.tableCardViews.count), math \(h.coordinator.mathOverlay.cards.count)")
        settle(h)
        let c = try cards(h)

        // The right kind of card under each block.
        let ops = try XCTUnwrap(c.diagram.drawing?.ops)
        XCTAssertFalse(ops.isEmpty, "the diagram card is a canvas with draw operations")
        let texts = ops.compactMap { op -> String? in if case .text(let t) = op { return t.string }; return nil }
        XCTAssertTrue(texts.contains("Start") && texts.contains("Stop"), "\(texts)")
        XCTAssertFalse(c.diagram.hasWebView, "no web view for a diagram")
        XCTAssertFalse(c.image.hasWebView, "no web view for an image")
        XCTAssertTrue(c.image.isImage)
        XCTAssertTrue(c.html.isHTML)
        XCTAssertEqual(c.fence.source, "\\sum_{i=1}^{n} i")
        XCTAssertEqual(c.dollars.source, "\\frac{a}{b}")
        for card in [c.fence, c.dollars] {
            XCTAssertTrue(card.layout?.isTypeset == true, "a typeset formula for \(card.source)")
            XCTAssertNil(card.note)
        }
        let inline = h.index(of: "$x^2$")
        XCTAssertNotNil(h.attrs(at: inline)[.dwMath], "the inline formula is drawn")
        XCTAssertEqual(webViews(in: h.window.contentView!).count, 1, "one web view, the HTML card's")
        XCTAssertEqual(problems(h), [], h.geometryReport())
        let f = frames(h)
        XCTAssertEqual(f.count, 6)
        for (a, b) in zip(f, f.dropFirst()) { XCTAssertLessThanOrEqual(a.maxY, b.minY + 0.5, "cards overlap: \(a) and \(b)") }
        // Each card sits under its own block: the cards are in the blocks' order.
        let byLine: [(Int, NSRect)] = [(c.lines.diagram, c.diagram.frame), (c.lines.fence, c.fence.frame), (c.lines.dollars, c.dollars.frame),
                                       (c.lines.csv, c.csv.frame), (c.lines.image, c.image.frame), (c.lines.html, c.html.frame)]
        XCTAssertEqual(byLine.sorted { $0.0 < $1.0 }.map(\.1.minY), byLine.map(\.1.minY).sorted())

        // Not syntax-highlighted: the Mermaid fence, the math fence and the CSV fence.
        let highlights = h.coordinator.styler.highlighting.highlights
        for line in [c.lines.diagram, c.lines.fence, c.lines.csv] {
            for l in line..<(line + 4) { XCTAssertTrue(highlights[line: l].isEmpty, "tokens on line \(l)") }
        }

        // Typing in a paragraph: no render, nothing moves, every card stays.
        let renderer = DiagramRenderer.shared
        let renders = renderer.renderCount
        let pictures = c.diagram.drawing
        for key in ["a", "b", " ", "c"] {
            var edits: [NSRange] = []
            let line = (h.textView.string as NSString).lineRange(for: h.textView.selectedRange())
            let g = h.recordGeometry { edits = h.recordEdits { h.type(key) } }
            XCTAssertLessThanOrEqual(g.clip, 0.5, "the scroll position moved: \(g)")
            XCTAssertLessThanOrEqual(g.height, 0.5, "the text view's height moved: \(g)")
            for e in edits { XCTAssertTrue(e.location >= line.location && NSMaxRange(e) <= NSMaxRange(line) + 1, "edit \(e) outside \(line)") }
        }
        try await Task.sleep(nanoseconds: 400_000_000)
        settle(h)
        XCTAssertEqual(renderer.renderCount, renders, "a keystroke outside every diagram renders nothing")
        let same = try cards(h)
        XCTAssertTrue(same.diagram === c.diagram && same.image === c.image && same.html === c.html && same.csv === c.csv
                      && same.fence === c.fence && same.dollars === c.dollars, "a card was replaced")
        XCTAssertTrue(c.diagram.drawing == pictures)
        XCTAssertEqual(problems(h), [], h.geometryReport())

        // Lines typed above all of them: each block keeps its own card instance, nothing is rendered.
        h.select(h.index(of: "Inline $x^2$"))
        h.type("New line one.\n\nNew line two.\n\n")
        try await Task.sleep(nanoseconds: 400_000_000)
        settle(h)
        let moved = try cards(h)
        XCTAssertEqual(moved.lines.diagram, c.lines.diagram + 4)
        XCTAssertTrue(moved.diagram === c.diagram, "the diagram lost its card")
        XCTAssertTrue(moved.image === c.image, "the image lost its card")
        XCTAssertTrue(moved.html === c.html, "the HTML block lost its card")
        XCTAssertTrue(moved.csv === c.csv, "the CSV block lost its card")
        XCTAssertTrue(moved.fence === c.fence && moved.dollars === c.dollars, "a formula lost its card")
        XCTAssertTrue(c.diagram.drawing == pictures, "the diagram shows another picture")
        XCTAssertEqual(renderer.renderCount, renders, "moving a diagram renders nothing")
        XCTAssertEqual(problems(h), [], h.geometryReport())
    }

    /// The export through the app's own controller with the real renderers: the diagram as inline SVG in a `dw-diagram` box and
    /// the formulas as `svg.math`, each in its own slot in document order, unique ids, the diagram font, the policy first; and the
    /// same bytes whatever the window's appearance (R13).
    func testTheExportCarriesTheDiagramAndTheFormulasEachInItsOwnSlot() async throws {
        let dir = try folder()
        let rig = DocumentOutputControllerTests.Rig()
        rig.controller.renderDiagram = { await DocumentOutputController.renderNatively($0) }
        rig.controller.diagramTimeout = 30
        rig.fileURL = dir.appendingPathComponent("doc.md")
        rig.displayName = "doc.md"
        rig.text = Self.document

        let saved = NSApp.appearance
        defer { NSApp.appearance = saved }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        let darkOut = try await rig.controller.makeHTML()
        let dark = try XCTUnwrap(darkOut?.html)
        NSApp.appearance = NSAppearance(named: .aqua)
        let lightOut = try await rig.controller.makeHTML()
        let html = try XCTUnwrap(lightOut?.html)
        XCTAssertEqual(dark, html, "the export depends on the window's appearance")

        let ns = NSString(string: html)
        func at(_ s: String, after start: Int = 0) -> Int {
            ns.range(of: s, range: NSRange(location: start, length: ns.length - start)).location
        }
        let inline = at("<svg class=\"math\""), diagram = at("<div class=\"dw-diagram\"><svg"), fence = at("<div class=\"math-block\">")
        let dollars = at("<div class=\"math-block\">", after: fence + 1), image = at("data:image/png;base64,"), block = at("Hello")
        XCTAssertFalse([inline, diagram, fence, dollars, image, block].contains(NSNotFound), html)
        XCTAssertEqual([inline, diagram, fence, dollars, image, block], [inline, diagram, fence, dollars, image, block].sorted())
        XCTAssertEqual(html.components(separatedBy: "<svg class=\"math\"").count - 1, 3)
        XCTAssertFalse(html.contains("<p class=\"dw-note\">"), "the diagram was refused or failed")
        XCTAssertFalse(html.contains("class=\"math-error\""))
        XCTAssertTrue(html.contains(">Start<") && html.contains(">Stop<"), "the diagram's labels")
        XCTAssertFalse(html.unicodeScalars.contains { (0xE000...0xE005).contains($0.value) })

        let re = try NSRegularExpression(pattern: "(?<![\\w:-])id=\"([^\"]*)\"")
        let ids = re.matches(in: html, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
        XCTAssertGreaterThan(ids.count, 1)
        XCTAssertEqual(ids.count, Set(ids).count, "duplicate ids: \(ids)")

        let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(HTMLSupport.contentSecurityPolicy(allowingEmbeddedFonts: true))\">"
        XCTAssertTrue(html.hasPrefix("<!doctype html>\n<html>\n<head>\n" + csp))
        XCTAssertEqual(html.components(separatedBy: "@font-face").count - 1, 4, "the four Inter faces, once")
        let face = at("<style>@font-face")
        XCTAssertNotEqual(face, NSNotFound)
        XCTAssertEqual(at("</style>", after: face), at("</style>\n</head>", after: face), "the font block is the last thing in <head>")
    }
}

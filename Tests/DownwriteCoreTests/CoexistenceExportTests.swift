import XCTest
@testable import DownwriteCore

/// Diagrams and formulas share the export's slot mechanism (`U+E000 D<n> U+E001` and `U+E000 M<n> U+E001 … U+E000 / U+E001`,
/// filled in one pass by `fillSlots`). One document with every kind of card: each slot is filled with its own outcome in document
/// order, the two never affect each other, and the page keeps one id per element, its policy first and the diagram font last.
final class CoexistenceExportTests: XCTestCase {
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

    The end.

    """

    /// A diagram whose ids would collide with the heading's id and with each other's references if they were kept.
    static let diagramSVG = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\" height=\"20\"><defs><marker id=\"everything-at-once\">"
        + "<path d=\"M0 0 L4 2 Z\"/></marker></defs><g id=\"node-a\"><text>Start</text></g>"
        + "<path d=\"M0 0 L10 0\" marker-end=\"url(#everything-at-once)\"/></svg>"
    static let drawing = MathDrawing(width: 10, ascent: 8, descent: 2, paths: [.init(d: "M0 0 L10 0 L10 8 Z")])
    static let font = DocumentHTML.FontFace(family: "Inter", weight: 400, mime: "font/woff2", data: Data([1, 2, 3, 4]))
    static let images: [String: DocumentHTML.ImageOutcome] = ["pic.png": .embedded(dataURI: "data:image/png;base64,iVBORw0KGgo=")]

    private func prepared() -> DocumentHTML.Prepared {
        DocumentHTML.prepare(Self.document, options: .init(target: .screen, documentName: "doc.md"))
    }

    private func ids(in html: String) -> [String] {
        let re = try! NSRegularExpression(pattern: "(?<![\\w:-])id=\"([^\"]*)\"")
        let ns = NSString(string: html)
        return re.matches(in: html, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }

    private func offset(of needle: String, in html: String, after start: Int = 0) -> Int? {
        let ns = NSString(string: html)
        let r = ns.range(of: needle, range: NSRange(location: start, length: ns.length - start))
        return r.location == NSNotFound ? nil : r.location
    }

    func testEveryCardKindGoesThroughItsOwnSlotInDocumentOrder() throws {
        let p = prepared()
        XCTAssertEqual(p.diagrams.count, 1, "one Mermaid fence")
        XCTAssertEqual(p.math.map(\.block), [false, true, true], "the inline formula, the math fence and the $$ block, in order")
        XCTAssertEqual(p.imageSources, ["pic.png"])

        let page = DocumentHTML.assemble(p, images: Self.images, diagrams: [.svg(Self.diagramSVG)],
                                         math: Array(repeating: .typeset(Self.drawing), count: 3), fonts: [Self.font])
        let html = page.html
        XCTAssertTrue(page.omissions.isEmpty, "\(page.omissions)")
        XCTAssertFalse(html.unicodeScalars.contains { (0xE000...0xE005).contains($0.value) }, "a slot marker was left in the page")

        // Each card where its block was, in document order.
        let inline = try XCTUnwrap(offset(of: "<svg class=\"math\"", in: html), html)
        let diagram = try XCTUnwrap(offset(of: "<div class=\"dw-diagram\">", in: html), "the diagram was not drawn: \(html)")
        let fence = try XCTUnwrap(offset(of: "<div class=\"math-block\">", in: html))
        let dollars = try XCTUnwrap(offset(of: "<div class=\"math-block\">", in: html, after: fence + 1))
        let table = try XCTUnwrap(offset(of: "Ann", in: html))
        let image = try XCTUnwrap(offset(of: "data:image/png;base64,iVBORw0KGgo=", in: html))
        let block = try XCTUnwrap(offset(of: "Hello", in: html))
        XCTAssertEqual([inline, diagram, fence, dollars, table, image, block], [inline, diagram, fence, dollars, table, image, block].sorted(), html)
        XCTAssertLessThan(try XCTUnwrap(offset(of: "Inline ", in: html)), inline)
        XCTAssertEqual(html.components(separatedBy: "<svg class=\"math\"").count - 1, 3)
        XCTAssertEqual(html.components(separatedBy: "<div class=\"dw-diagram\">").count - 1, 1)
        XCTAssertFalse(html.contains("<p class=\"dw-note\">"), "the diagram was refused: \(html)")
        XCTAssertFalse(html.contains("class=\"math-error\""))

        // One id per element: the diagram's ids are renamed by position, the formulas carry none, the heading keeps its own.
        let all = ids(in: html)
        XCTAssertEqual(all.count, Set(all).count, "duplicate ids: \(all)")
        XCTAssertTrue(all.contains("everything-at-once"), "the heading's id: \(all)")
        XCTAssertTrue(all.contains("dw-d1-1") && all.contains("dw-d1-2"), "the diagram's ids: \(all)")
        XCTAssertTrue(html.contains("url(#dw-d1-1)"), "the marker reference follows its id")

        // The policy first, the diagram font last in <head>, once.
        let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(HTMLSupport.contentSecurityPolicy(allowingEmbeddedFonts: true))\">"
        XCTAssertTrue(html.hasPrefix("<!doctype html>\n<html>\n<head>\n" + csp + "\n<meta charset=\"utf-8\">"), String(html.prefix(400)))
        XCTAssertTrue(csp.contains("font-src data:"))
        XCTAssertEqual(html.components(separatedBy: "@font-face").count - 1, 1)
        let face = try XCTUnwrap(offset(of: "<style>@font-face", in: html))
        XCTAssertEqual(offset(of: "</style>\n</head>", in: html, after: face), offset(of: "</style>", in: html, after: face), "the font block is the last thing in <head>")
    }

    /// A diagram that fails, is refused or is unsupported leaves the formulas as they were, and formulas that fail leave the diagram.
    func testDiagramAndFormulaOutcomesNeverAffectEachOther() throws {
        let p = prepared()
        let good = Array(repeating: MathOutcome.typeset(Self.drawing), count: 3)
        let drawn = DocumentHTML.assemble(p, images: Self.images, diagrams: [.svg(Self.diagramSVG)], math: good, fonts: [Self.font]).html

        for (outcome, what) in [(DocumentHTML.DiagramOutcome.failed(reason: "Parse error"), "failed"),
                                (.svg("<svg onload=\"x()\"><g/></svg>"), "unsafe"), (.unsupported(kind: "journey"), "unsupported")] {
            let html = DocumentHTML.assemble(p, images: Self.images, diagrams: [outcome], math: good, fonts: [Self.font]).html
            XCTAssertEqual(html.components(separatedBy: "<svg class=\"math\"").count - 1, 3, "\(what): the formulas")
            XCTAssertFalse(html.contains("<div class=\"dw-diagram\">"), what)
            XCTAssertTrue(html.contains("<p class=\"dw-note\">"), what)
            XCTAssertFalse(html.contains("@font-face"), "\(what): no diagram drawn, no font")
            XCTAssertFalse(html.contains("onload"), what)
        }

        let failedMath = DocumentHTML.assemble(p, images: Self.images, diagrams: [.svg(Self.diagramSVG)],
                                               math: [.failed, .failed, .failed], fonts: [Self.font]).html
        XCTAssertEqual(failedMath.components(separatedBy: "class=\"math-error\"").count - 1, 3, "every formula shown as typed")
        XCTAssertFalse(failedMath.contains("<svg class=\"math\""))
        func diagramBox(_ html: String) -> String? {
            guard let a = html.range(of: "<div class=\"dw-diagram\">"), let b = html.range(of: "</div>", range: a.upperBound..<html.endIndex) else { return nil }
            return String(html[a.lowerBound..<b.upperBound])
        }
        XCTAssertNotNil(diagramBox(failedMath))
        XCTAssertEqual(diagramBox(failedMath), diagramBox(drawn), "the diagram is the same whatever the formulas did")
        XCTAssertEqual(failedMath.components(separatedBy: "@font-face").count - 1, 1)
    }
}

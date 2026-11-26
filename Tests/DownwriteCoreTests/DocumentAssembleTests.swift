import Foundation
import XCTest
@testable import DownwriteCore
import DownwriteDiagrams

/// Step 2 of the renderer (`assemble`), the omission summary, file names and the size gate (R14 to R16, R23, R24, R27).
final class DocumentAssembleTests: XCTestCase {
    private let png = "data:image/png;base64,QQ=="

    /// Runs `body` and returns what it returned with the CPU seconds the calling thread spent in it. Time spent waiting for a core
    /// (a busy shared runner) does not count, so a duration measured with it does not move with the machine's load. Work handed to
    /// other threads would not be counted either; `prepare` and `assemble` run on the calling thread.
    private func cpuSeconds<T>(_ body: () throws -> T) rethrows -> (value: T, seconds: Double) {
        func now() -> Double {
            var ts = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
        }
        let start = now()
        let value = try body()
        return (value, now() - start)
    }

    private func page(_ markdown: String, name: String = "doc.md", target: DocumentHTML.Target = .screen,
                      images: [String: DocumentHTML.ImageOutcome] = [:], diagrams: [DocumentHTML.DiagramOutcome] = [],
                      fonts: [DocumentHTML.FontFace] = []) -> (html: String, omissions: [DocumentHTML.Omission]) {
        let p = DocumentHTML.prepare(markdown, options: .init(target: target, documentName: name))
        return DocumentHTML.assemble(p, images: images, diagrams: diagrams, fonts: fonts)
    }

    private func main(_ html: String) -> String {
        let start = html.range(of: "<main>\n")!.upperBound, end = html.range(of: "</main>")!.lowerBound
        return String(html[start..<end])
    }

    // MARK: The page (R23)

    func testThePageStartsWithTheDoctypeThenThePolicyBeforeAnythingElseInTheHead() {
        let html = page("# T\n\ntext\n").html
        let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(HTMLSupport.contentSecurityPolicy(allowingEmbeddedFonts: true))\">"
        XCTAssertTrue(csp.contains("font-src data:"), "the export page allows the embedded diagram fonts")
        XCTAssertTrue(html.hasPrefix("<!doctype html>\n<html>\n<head>\n\(csp)\n<meta charset=\"utf-8\">\n"), String(html.prefix(400)))
        XCTAssertEqual(html.components(separatedBy: "<head>").count, 2)
        XCTAssertTrue(html.hasSuffix("</main>\n</body>\n</html>\n"))
    }

    func testThePageDeclaresAViewportALightColourSchemeATitleAndInlineCSS() {
        let html = page("# Hello\n\ntext\n", target: .screen).html
        XCTAssertTrue(html.contains("<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"))
        XCTAssertTrue(html.contains("<meta name=\"color-scheme\" content=\"light\">"))
        XCTAssertTrue(html.contains("<title>Hello</title>"))
        XCTAssertTrue(html.contains("<style>" + PrintStyle.css(for: .screen) + "</style>"))
        XCTAssertEqual(html.components(separatedBy: "<style>").count, 2, "one style element: the document's own <style> is gone")
        XCTAssertFalse(html.contains("<script"))
        XCTAssertFalse(html.contains("<link"))
        XCTAssertTrue(page("x\n", target: .print).html.contains("<style>" + PrintStyle.css(for: .print) + "</style>"))
    }

    func testTheTitleIsEscapedAndFallsBackToTheDocumentNameThenUntitled() {
        XCTAssertTrue(page("# A & B <c> \"d\"\n\ntext\n").html.contains("<title>A &amp; B &lt;c&gt; \"d\"</title>"))
        XCTAssertTrue(page("no heading\n", name: "Notes.md").html.contains("<title>Notes</title>"))
        XCTAssertTrue(page("no heading\n", name: "").html.contains("<title>Untitled</title>"))
    }

    func testTheBodyIsInsideOneMain() {
        let html = page("# T\n\ntext\n").html
        XCTAssertEqual(main(html), "<div class=\"keep\">\n<h1 id=\"t\">T</h1>\n<p>text</p>\n</div>\n")
        XCTAssertEqual(html.components(separatedBy: "<main>").count, 2)
    }

    func testEmptyAndFrontMatterOnlyDocumentsMakeAValidPageWithAnEmptyBody() {
        for md in ["", "   \n", "---\ntitle: x\n---\n"] {
            let html = page(md).html
            XCTAssertEqual(main(html), "", md.debugDescription)
            XCTAssertTrue(html.hasPrefix("<!doctype html>") && html.hasSuffix("</html>\n"))
            XCTAssertTrue(html.contains("<title>doc</title>"))
        }
    }

    func testAssemblingTwiceGivesTheSameBytes() {
        let md = "# T\n\ntext ==hi== https://example.com\n\n![i](a.png)\n\n```mermaid\ngraph TD\n```\n"
        let images: [String: DocumentHTML.ImageOutcome] = ["a.png": .embedded(dataURI: png)]
        let svgs: [DocumentHTML.DiagramOutcome] = [.svg("<svg id=\"x-123\"><g id=\"y\"/></svg>")]
        XCTAssertEqual(page(md, images: images, diagrams: svgs).html, page(md, images: images, diagrams: svgs).html)
    }

    // MARK: Images (R14, R16)

    func testAnEmbeddedImageGetsItsDataURI() {
        let out = page("![alt](pic.png)\n", images: ["pic.png": .embedded(dataURI: png)])
        XCTAssertEqual(main(out.html), "<p><img src=\"\(png)\" alt=\"alt\"></p>\n")
        XCTAssertEqual(out.omissions, [])
    }

    func testAKeptImageIsLeftAsWritten() {
        let out = page("![a](https://e.test/p.png) ![b](data:image/png;base64,AAAA)\n",
                       images: ["https://e.test/p.png": .keep, "data:image/png;base64,AAAA": .keep])
        XCTAssertEqual(main(out.html), "<p><img src=\"https://e.test/p.png\" alt=\"a\"> <img src=\"data:image/png;base64,AAAA\" alt=\"b\"></p>\n")
        XCTAssertEqual(out.omissions, [])
    }

    func testALeftOutImageIsItsAltTextInMutedItalic() {
        let out = page("![the alt](missing.png)\n", images: ["missing.png": .leftOut(.notFound)])
        XCTAssertEqual(main(out.html), "<p><span class=\"dw-missing\">the alt</span></p>\n")
        XCTAssertEqual(out.omissions, [DocumentHTML.Omission(source: "missing.png", reason: .notFound)])
    }

    func testWithoutAltTextTheFileNameIsShown() {
        let out = page("![](dir/a%20b.png?raw=true) <img src=\"http://e.test/path/c.png\">\n",
                       images: ["dir/a%20b.png?raw=true": .leftOut(.notFound), "http://e.test/path/c.png": .leftOut(.insecure)])
        XCTAssertEqual(main(out.html), "<p><span class=\"dw-missing\">a b.png</span> <span class=\"dw-missing\">c.png</span></p>\n")
    }

    func testAltTextIsEscaped() {
        let out = page("![a <b> & \"c\"](m.png)\n", images: ["m.png": .leftOut(.tooLarge)])
        XCTAssertEqual(main(out.html), "<p><span class=\"dw-missing\">a &lt;b&gt; &amp; \"c\"</span></p>\n")
    }

    func testHTMLImagesAreRewrittenToo() {
        let out = page("<p align=\"center\"><img src=\"local.png\" width=\"48\" alt=\"c\"></p>\n", images: ["local.png": .embedded(dataURI: png)])
        XCTAssertEqual(main(out.html), "<p align=\"center\"><img src=\"\(png)\" width=\"48\" alt=\"c\"></p>\n")
    }

    func testAnImageInsideALinkKeepsTheLink() {
        let out = page("[![alt](gone.png)](https://x.test)\n", images: ["gone.png": .leftOut(.notFound)])
        XCTAssertEqual(main(out.html), "<p><a href=\"https://x.test\"><span class=\"dw-missing\">alt</span></a></p>\n")
    }

    func testOmissionsComeInDocumentOrderWithEachSourceOnce() {
        let md = "![a](b.png) ![c](a.png) ![d](b.png) ![e](c.png) ![f](http://e.test/f.png)\n"
        let out = page(md, images: ["a.png": .embedded(dataURI: png), "b.png": .leftOut(.tooLarge), "c.png": .leftOut(.notFound), "http://e.test/f.png": .leftOut(.insecure)])
        XCTAssertEqual(out.omissions, [
            DocumentHTML.Omission(source: "b.png", reason: .tooLarge), DocumentHTML.Omission(source: "c.png", reason: .notFound),
            DocumentHTML.Omission(source: "http://e.test/f.png", reason: .insecure),
        ])
    }

    func testASourceNobodyResolvedIsTreatedLikeAMissingFile() {
        let out = page("![a](unknown.png) ![b](https://e.test/p.png)\n")
        XCTAssertEqual(out.omissions, [DocumentHTML.Omission(source: "unknown.png", reason: .notFound)])
        XCTAssertTrue(main(out.html).contains("<img src=\"https://e.test/p.png\" alt=\"b\">"))
    }

    // MARK: Diagrams (R15)

    func testADiagramReplacesItsSlotInsideACentredBox() {
        let out = page("before\n\n```mermaid\ngraph TD\n```\n\nafter\n", diagrams: [.svg("<svg viewBox=\"0 0 10 10\"><path d=\"M0 0\"/></svg>")])
        XCTAssertEqual(main(out.html), "<p>before</p>\n<div class=\"dw-diagram\"><svg viewBox=\"0 0 10 10\"><path d=\"M0 0\"/></svg></div>\n<p>after</p>\n")
        XCTAssertFalse(out.html.contains("\u{E000}"))
    }

    func testTheDiagramsOwnStyleAndSVGSurviveTheSanitiser() {
        let svg = "<svg id=\"m\"><style>#m .a{fill:red}</style><foreignObject><div>label</div></foreignObject></svg>"
        let html = page("```mermaid\nA\n```\n", diagrams: [.svg(svg)]).html
        XCTAssertTrue(html.contains("<style>#dw-d1-1 .a{fill:red}</style>"))
        XCTAssertTrue(html.contains("<foreignObject><div>label</div></foreignObject>"))
    }

    func testAFailedDiagramIsANoteAboveItsSource() {
        let out = page("```mermaid\ngraph TD\n  A --> ((\n```\n", diagrams: [.failed(reason: "Parse error on line 2 <here>")])
        XCTAssertEqual(main(out.html), "<p class=\"dw-note\">Diagram could not be rendered: Parse error on line 2 &lt;here&gt;</p>\n<pre><code>graph TD\n  A --&gt; ((</code></pre>\n")
    }

    func testDiagramsWithoutAnOutcomeAreANoteToo() {
        let out = page("```mermaid\nA\n```\n\n```mermaid\nB\n```\n", diagrams: [.svg("<svg/>")])
        XCTAssertTrue(main(out.html).contains("<div class=\"dw-diagram\"><svg/></div>"))
        XCTAssertTrue(main(out.html).contains("<p class=\"dw-note\">Diagram could not be rendered: not rendered</p>\n<pre><code>B</code></pre>"))
    }

    func testAnUnsupportedDiagramIsTheNoteAboveItsSource() {
        let out = page("```mermaid\njourney\n  title <My day>\n```\n", diagrams: [.unsupported(kind: "journey")])
        XCTAssertEqual(main(out.html), "<p class=\"dw-note\">Downwrite cannot draw journey diagrams yet.</p>\n<pre><code>journey\n  title &lt;My day&gt;</code></pre>\n")
        let hostile = page("```mermaid\nx\n```\n", diagrams: [.unsupported(kind: "<b>&x")])
        XCTAssertTrue(main(hostile.html).contains("<p class=\"dw-note\">Downwrite cannot draw &lt;b&gt;&amp;x diagrams yet.</p>"), main(hostile.html))
    }

    /// The diagram slot is filled with the drawing or the note and the source as plain text: nothing (a code highlighter's spans
    /// included) gets inside either.
    func testADiagramSlotHoldsOnlyTheDrawingOrThePlainSource() {
        let md = "```mermaid\ngraph TD\n  A --> B\n```\n\n```mermaid\njourney\n```\n\n```mermaid\nflowchat TD\n```\n"
        let body = main(page(md, diagrams: [.svg("<svg viewBox=\"0 0 1 1\"><g/></svg>"), .unsupported(kind: "journey"), .failed(reason: "Unknown diagram type")]).html)
        XCTAssertEqual(body, "<div class=\"dw-diagram\"><svg viewBox=\"0 0 1 1\"><g/></svg></div>\n"
            + "<p class=\"dw-note\">Downwrite cannot draw journey diagrams yet.</p>\n<pre><code>journey</code></pre>\n"
            + "<p class=\"dw-note\">Diagram could not be rendered: Unknown diagram type</p>\n<pre><code>flowchat TD</code></pre>\n")
        XCTAssertFalse(body.contains("<span"))
    }

    /// With syntax highlighting in the export, a Mermaid fence is still a diagram slot: no `language-` class and no `tok-` span in
    /// or around the drawing, the note or the plain source, while a Swift fence in the same document is highlighted.
    func testHighlightingLeavesMermaidFencesAsDiagramSlots() {
        let source = "flowchart LR\n  A[\"let x = 1\"] -->|\"// no\"| B\n  %% if 1 then"
        let md = "```swift\nlet x = 1\n```\n\n```mermaid\n\(source)\n```\n\n```mermaid\n\(source)\n```\n\n```mermaid\nflowchat \"x\" 1\n```\n"
        let p = DocumentHTML.prepare(md, options: .init(documentName: "doc.md"))
        XCTAssertEqual(p.diagrams, [source, source, "flowchat \"x\" 1"])
        let body = main(DocumentHTML.assemble(p, images: [:], diagrams: [.svg("<svg viewBox=\"0 0 1 1\"><g/></svg>"), .unsupported(kind: "flowchart"),
                                                                     .failed(reason: "Unknown diagram type")]).html)
        let swift = body.range(of: "</code></pre>\n")!.upperBound
        XCTAssertTrue(body[..<swift].contains("<code class=\"language-swift\"><span class=\"tok-keyword\">let</span>"), "precondition: highlighting is on")
        let diagrams = String(body[swift...])
        XCTAssertEqual(diagrams, "<div class=\"dw-diagram\"><svg viewBox=\"0 0 1 1\"><g/></svg></div>\n"
            + "<p class=\"dw-note\">Downwrite cannot draw flowchart diagrams yet.</p>\n<pre><code>flowchart LR\n  A[\"let x = 1\"] --&gt;|\"// no\"| B\n  %% if 1 then</code></pre>\n"
            + "<p class=\"dw-note\">Diagram could not be rendered: Unknown diagram type</p>\n<pre><code>flowchat \"x\" 1</code></pre>\n")
        XCTAssertFalse(diagrams.contains("tok-")); XCTAssertFalse(diagrams.contains("language-"))
    }

    // MARK: Embedded diagram fonts (plan D8)

    private let fakeFonts = [
        DocumentHTML.FontFace(family: "Inter", weight: 700, mime: "font/woff2", data: Data("bold".utf8)),
        DocumentHTML.FontFace(family: "Inter", weight: 400, mime: "font/woff2", data: Data("regular".utf8)),
    ]

    func testTheFontsAreOneBlockInTheHeadWhenADiagramIsDrawn() {
        let html = page("# T\n\n```mermaid\ngraph TD\n```\n", diagrams: [.svg("<svg/>")], fonts: fakeFonts).html
        let head = String(html[..<html.range(of: "</head>")!.lowerBound])
        let regular = "@font-face{font-family:\"Inter\";font-weight:400;font-style:normal;font-display:block;src:url(data:font/woff2;base64,\(Data("regular".utf8).base64EncodedString())) format(\"woff2\")}"
        let bold = "@font-face{font-family:\"Inter\";font-weight:700;font-style:normal;font-display:block;src:url(data:font/woff2;base64,\(Data("bold".utf8).base64EncodedString())) format(\"woff2\")}"
        XCTAssertTrue(head.contains("<style>" + regular + "\n" + bold + "</style>\n"), "one block, by weight: \(head)")
        XCTAssertEqual(html.components(separatedBy: "@font-face").count - 1, 2)
        XCTAssertEqual(html.components(separatedBy: "<style>").count, 3, "the page's style and the font block")
        XCTAssertFalse(main(html).contains("@font-face"), "not in the body")
        // The policy is still the first element in the head, and `<meta charset>` still within the first 1,024 bytes.
        XCTAssertTrue(html.hasPrefix("<!doctype html>\n<html>\n<head>\n<meta http-equiv=\"Content-Security-Policy\""))
        XCTAssertLessThan(html.utf8.distance(from: html.startIndex, to: html.range(of: "<meta charset")!.lowerBound), 1024)
        XCTAssertLessThan(html.range(of: "<style>" + PrintStyle.css(for: .screen))!.lowerBound, html.range(of: "@font-face")!.lowerBound)
    }

    func testNoFontBlockWithoutADrawnDiagramOrWithoutFonts() {
        let noDiagram = page("# T\n\ntext\n", fonts: fakeFonts).html
        let failed = page("```mermaid\nx\n```\n", diagrams: [.failed(reason: "bad")], fonts: fakeFonts).html
        let unsupported = page("```mermaid\njourney\n```\n", diagrams: [.unsupported(kind: "journey")], fonts: fakeFonts).html
        let noFonts = page("```mermaid\nx\n```\n", diagrams: [.svg("<svg/>")]).html
        for (name, html) in [("no diagram", noDiagram), ("failed", failed), ("unsupported", unsupported), ("no fonts", noFonts)] {
            XCTAssertFalse(html.contains("@font-face"), name)
            XCTAssertEqual(html.components(separatedBy: "<style>").count, 2, name)
        }
    }

    func testTheFontBlockIsTheSameBytesWhateverOrderTheFontsComeIn() {
        let md = "```mermaid\ngraph TD\n```\n"
        let a = page(md, diagrams: [.svg("<svg/>")], fonts: fakeFonts).html
        let b = page(md, diagrams: [.svg("<svg/>")], fonts: fakeFonts.reversed()).html
        XCTAssertEqual(a, b)
        XCTAssertEqual(a, page(md, diagrams: [.svg("<svg/>")], fonts: fakeFonts).html)
    }

    func testDiagramOutputThatCarriesAScriptOrAHandlerIsNotIncluded() {
        for svg in ["<svg><script>alert(1)</script></svg>", "<svg onload=\"alert(1)\"></svg>", "<svg><a href=\"javascript:x\"><text>t</text></a></svg>"] {
            let out = page("```mermaid\nA\n```\n", diagrams: [.svg(svg)])
            XCTAssertTrue(main(out.html).contains("Diagram could not be rendered: the diagram output was not safe to include"), svg)
            XCTAssertFalse(out.html.contains("alert(1)</script>") || out.html.contains("onload"), svg)
        }
    }

    // MARK: SVG ids (R15)

    func testIdsAreRenamedByPositionAndEveryReferenceFollows() {
        let svg = "<svg id=\"m-1\"><style>#m-1 .a{fill:red} #m-1_x{}</style><defs><marker id=\"m-1_arrow\"/></defs>"
            + "<path marker-end=\"url(#m-1_arrow)\"/><use href=\"#flow-A\"/><use xlink:href=\"#flow-A\"/><g id=\"flow-A\" aria-labelledby=\"flow-A\"/></svg>"
        let out = DocumentHTML.rewriteSVGIDs(svg, prefix: "dw-d3-")
        XCTAssertEqual(out, "<svg id=\"dw-d3-1\"><style>#dw-d3-1 .a{fill:red} #m-1_x{}</style><defs><marker id=\"dw-d3-2\"/></defs>"
            + "<path marker-end=\"url(#dw-d3-2)\"/><use href=\"#dw-d3-3\"/><use xlink:href=\"#dw-d3-3\"/><g id=\"dw-d3-3\" aria-labelledby=\"dw-d3-3\"/></svg>")
    }

    /// Final review #5: a label that names a real marker id (`#arrowhead`) stays the label's text in the export; only the
    /// real references are renamed, and the drawn label still reads `#`.
    func testALabelThatNamesAMarkerIdIsNotRenamed() throws {
        guard case .svg(let svg, _, _) = NativeMermaid.render("flowchart LR\n  A[See #arrowhead] --> B", theme: DiagramTheme(bg: DiagramColor(hex: "#ffffff")!, fg: DiagramColor(hex: "#27272a")!)) else {
            return XCTFail("no picture")
        }
        XCTAssertTrue(svg.contains("id=\"arrowhead\""), "the fixture needs a marker with this id")
        XCTAssertTrue(svg.contains("See &#35;arrowhead"), "the label's # is written as a reference")
        let out = DocumentHTML.rewriteSVGIDs(svg, prefix: "dw-d1-")
        XCTAssertTrue(out.contains("See &#35;arrowhead"), "the label was rewritten")
        XCTAssertFalse(out.contains("dw-d1-1</text>") || out.contains("See #dw-d1-"))
        XCTAssertFalse(out.contains("id=\"arrowhead\""), "the marker itself is renamed")
        XCTAssertFalse(out.contains("url(#arrowhead)"), "and its references follow")
        let texts = DiagramSVG.parse(svg)?.ops.compactMap { op -> String? in if case .text(let t) = op { return t.string }; return nil } ?? []
        XCTAssertTrue(texts.contains("See #arrowhead"), "\(texts)")
        // A numeric reference in a label is never read as an id reference, whatever the ids are.
        XCTAssertEqual(DocumentHTML.rewriteSVGIDs("<svg><g id=\"35\"/><text>&#35;</text><use href=\"#35\"/></svg>", prefix: "p-"),
                       "<svg><g id=\"p-1\"/><text>&#35;</text><use href=\"#p-1\"/></svg>")
    }

    func testAnIdThatStartsLikeAnotherIsNotCaughtByIt() {
        let out = DocumentHTML.rewriteSVGIDs("<svg><g id=\"a\"/><g id=\"a-b\"/><use href=\"#a-b\"/><use href=\"#a\"/></svg>", prefix: "p-")
        XCTAssertEqual(out, "<svg><g id=\"p-1\"/><g id=\"p-2\"/><use href=\"#p-2\"/><use href=\"#p-1\"/></svg>")
    }

    func testRenamingDoesNotDependOnTheOriginalIds() {
        let a = DocumentHTML.rewriteSVGIDs("<svg id=\"mermaid-111\"><g id=\"n-1\"/></svg>", prefix: "dw-d1-")
        let b = DocumentHTML.rewriteSVGIDs("<svg id=\"mermaid-999\"><g id=\"n-1\"/></svg>", prefix: "dw-d1-")
        XCTAssertEqual(a, b, "two runs of the same renderer give the same text")
    }

    func testTwoDiagramsOrTheSameDiagramTwiceNeverShareAnId() {
        let svg = "<svg id=\"same\"><g id=\"node\"/></svg>"
        let html = page("```mermaid\nA\n```\n\n```mermaid\nA\n```\n", diagrams: [.svg(svg), .svg(svg)]).html
        let ids = html.components(separatedBy: "id=\"").dropFirst().map { String($0.prefix { $0 != "\"" }) }
        XCTAssertEqual(ids.filter { $0.hasPrefix("dw-d") }, ["dw-d1-1", "dw-d1-2", "dw-d2-1", "dw-d2-2"])
        XCTAssertEqual(Set(ids).count, ids.count)
    }

    func testASVGWithoutIdsIsUnchanged() {
        XCTAssertEqual(DocumentHTML.rewriteSVGIDs("<svg><g/></svg>", prefix: "p-"), "<svg><g/></svg>")
    }

    // MARK: The summary of left-out images (R16)

    func testSummaryLinesGiveEachSourceAndItsReason() {
        let lines = DocumentHTML.summaryLines(of: [
            .init(source: "missing.png", reason: .notFound), .init(source: "big.png", reason: .tooLarge), .init(source: "notes.txt", reason: .notAnImage),
            .init(source: "http://e.test/a.png", reason: .insecure), .init(source: "z.png", reason: .sizeLimit), .init(source: "rel.png", reason: .unsavedDocument),
        ])
        XCTAssertEqual(lines, ["missing.png (file not found)", "big.png (larger than 8 MB)", "notes.txt (not an image)",
                               "http://e.test/a.png (http images are not allowed)", "z.png (output size limit)", "rel.png (document not saved yet)"])
    }

    func testSummaryLinesStopAtTenAndSayHowManyMore() {
        let many = (1...13).map { DocumentHTML.Omission(source: "img\($0).png", reason: .notFound) }
        let lines = DocumentHTML.summaryLines(of: many)
        XCTAssertEqual(lines.count, 11)
        XCTAssertEqual(lines.first, "img1.png (file not found)")
        XCTAssertEqual(lines[9], "img10.png (file not found)")
        XCTAssertEqual(lines.last, "and 3 more")
        XCTAssertEqual(DocumentHTML.summaryLines(of: Array(many.prefix(10))).count, 10, "exactly ten is not 'and 0 more'")
        XCTAssertEqual(DocumentHTML.summaryLines(of: []), [])
    }

    func testALongSourceIsShortened() {
        let long = "https://example.com/" + String(repeating: "x", count: 200)
        let line = DocumentHTML.summaryLines(of: [.init(source: long, reason: .insecure)])[0]
        XCTAssertLessThan(line.count, 130)
        XCTAssertTrue(line.contains("…") && line.hasSuffix("(http images are not allowed)"))
    }

    // MARK: File names (R24)

    func testDefaultFileNames() {
        XCTAssertEqual(OutputNaming.defaultFileName(forDisplayName: "notes.md", extension: "pdf"), "notes.pdf")
        XCTAssertEqual(OutputNaming.defaultFileName(forDisplayName: "Notes.MARKDOWN", extension: "html"), "Notes.html")
        XCTAssertEqual(OutputNaming.defaultFileName(forDisplayName: "a.b.txt", extension: "pdf"), "a.b.pdf")
        XCTAssertEqual(OutputNaming.defaultFileName(forDisplayName: "no extension", extension: "pdf"), "no extension.pdf")
        XCTAssertEqual(OutputNaming.defaultFileName(forDisplayName: "report.docx", extension: "pdf"), "report.docx.pdf")
        XCTAssertEqual(OutputNaming.defaultFileName(forDisplayName: "  spaced.md ", extension: "html"), "spaced.html")
        XCTAssertEqual(OutputNaming.defaultFileName(forDisplayName: "", extension: "pdf"), "Untitled.pdf")
        XCTAssertEqual(OutputNaming.defaultFileName(forDisplayName: ".md", extension: "pdf"), "Untitled.pdf")
    }

    // MARK: Size (R27)

    /// `count` sections of mixed Markdown (22 lines each, after four lines of front matter): headings, a long paragraph, nested lists, a quote, a
    /// table, a fenced block holding markup that must be escaped, and an image reference (20 distinct ones).
    private func sections(_ count: Int) -> String {
        var lines: [String] = ["---", "title: big", "---", ""]
        for i in 0..<count {
            lines += ["## Section \(i % 50)", "",
                      "A paragraph with **bold**, *italic*, `code`, a [link](https://example.com/\(i)), ==highlight== and https://example.org/page\(i) in it. "
                          + String(repeating: "Some more words to make the line a realistic length. ", count: 12), "",
                      "- item one", "  - nested [ ] text", "- [x] done task", "1. first", "2. second", "",
                      "> quote with ==mark== text", "",
                      "| a | b |", "|---|--:|", "| 1 | `x` |", "",
                      "```swift", "let x = \(i) // </pre><script>", "```", "", "![img](pic\(i % 20).png)", ""]
        }
        return lines.joined(separator: "\n")
    }

    /// Both steps of the renderer, as a print does them.
    private func render(_ text: String) -> (html: String, imageSources: Int) {
        let p = DocumentHTML.prepare(text, options: .init(target: .print, documentName: "big.md"))
        let images = DocumentHTML.resolveImages(p.imageSources, documentHasFolder: true) { _ in .notFound }
        return (DocumentHTML.assemble(p, images: images, diagrams: []).html, p.imageSources.count)
    }

    /// R27: a megabyte of Markdown (20,000+ lines) is rendered in well under five seconds. Seconds on the wall measure the machine as much as
    /// the code (a runner about five times slower than a Mac took 7.3 s), so the check compares the big document with a quarter of it, measured
    /// in the same run in CPU time of this thread (waiting for a core does not count): a linear pass costs about 4.2 to 4.4 times as much, a
    /// quadratic one 16 times. The absolute budget is kept where the machine is known, a developer's (no `CI` variable), also in CPU time.
    func testATwentyThousandLineMegabyteDocumentIsRenderedWellUnderFiveSeconds() {
        let text = sections(1000), quarter = sections(250)
        XCTAssertGreaterThanOrEqual(text.split(separator: "\n", omittingEmptySubsequences: false).count, 20_000)
        XCTAssertGreaterThan(text.utf8.count, 900_000)
        // (The smaller one twice, keeping the quicker: the first run pays for one-off set-up, which would flatter the ratio.)
        let small = min(cpuSeconds { render(quarter) }.seconds, cpuSeconds { render(quarter) }.seconds)
        let (out, big) = cpuSeconds { render(text) }
        let ratio = big / max(small, 0.001)
        let timing = String(format: "assemble big=%.2fs small=%.2fs ratio=%.1f", big, small, ratio)
        print("TIMING: \(timing)")
        XCTAssertLessThanOrEqual(ratio, 8, "4× the document should cost about 4× the time, not more than 8×: \(timing)")
        XCTAssertLessThan(big, 30, "even on a slow runner: \(timing)")
        if ProcessInfo.processInfo.environment["CI"] == nil { XCTAssertLessThan(big, 5, "on a developer machine: \(timing)") }
        XCTAssertGreaterThan(out.html.count, 500_000)
        XCTAssertEqual(out.imageSources, 20)
    }
}

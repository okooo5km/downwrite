import XCTest
@testable import DownwriteCore

/// Heading attribute blocks, `{#id .class}`: the recogniser, the editor's reading of it (title, marker, anchors) and the export's.
final class HeadingAttributeTests: XCTestCase {
    private func parse(_ s: String) -> HeadingAttributes? { HeadingAttributes.parse(s) }

    // MARK: Recogniser (R7)

    func testRecognisedBlocks() {
        XCTAssertEqual(parse("Install {#setup}"), HeadingAttributes(id: "setup", classes: [], strippedLength: 9))
        XCTAssertEqual(parse("Install {#setup .wide}")?.classes, ["wide"])
        XCTAssertEqual(parse("Install {.a .b-c .d_e}")?.classes, ["a", "b-c", "d_e"])
        XCTAssertEqual(parse("Install {.a #x .b}")?.id, "x")
        XCTAssertEqual(parse("Install {#x}   ")?.strippedLength, 5, "trailing blanks after the brace are not part of the block")
        XCTAssertEqual(parse("Install \t {#x}")?.strippedLength, 7, "the blanks before it are")
        XCTAssertEqual(parse("{#only}")?.strippedLength, 7)
        XCTAssertEqual(parse("Install { #x  .y }")?.id, "x")
        XCTAssertEqual(parse("Install {#a-b_c.d:e}")?.id, "a-b_c.d:e")
        XCTAssertEqual(parse("Install {#café-日本語-٣}")?.id, "café-日本語-٣")
        XCTAssertEqual(parse("Emoji 🎉 {#x}")?.strippedLength, 5)
        XCTAssertEqual(parse("a {x} {#last}")?.id, "last", "only the last brace group is read")
    }

    func testRejectedBlocks() {
        for s in ["Install{#setup}", "Install {#a #b}", "Install {setup}", "Install {}", "Install { }", "Install {#setup", "Install #setup}",
                  "Install {key=value}", "Install {#}", "Install {.}", "Install {.1a}", "Install {#a b}", "Install {#a!}", "Install {#a} x",
                  "`Install {#x}`", "Install {#x}}", "Install {{#x}", "x {#a}{.b}", "Install {#a,b}", "Install {.a.b}", ""] {
            XCTAssertNil(parse(s), s.debugDescription)
        }
    }

    // MARK: Editor (R8, R10)

    private func analysis(_ s: String) -> MarkdownAnalysis { MarkdownAnalyzer.analyze(s) }

    func testTheBlockIsNotPartOfTheTitle() {
        let a = analysis("## Install {#setup}\n")
        XCTAssertEqual(a.headings.first?.title, "Install")
        XCTAssertEqual(a.headings.first?.plainTitle, "Install")
        XCTAssertEqual(a.headings.first?.id, "setup")
        XCTAssertEqual(a.headings.first?.classes, [])
        XCTAssertEqual(a.tableOfContents.rows.map(\.title), ["Install"])
        XCTAssertEqual(HeadingAnchor.anchors(for: a.headings), ["setup"])
    }

    func testTheTableRowsOfTheSpec() {
        let rows: [(source: String, title: String, id: String?, classes: [String])] = [
            ("## Install {#setup}", "Install", "setup", []),
            ("## Install {#setup .wide}", "Install", "setup", ["wide"]),
            ("## Install{#setup}", "Install{#setup}", nil, []),
            ("## Install {#a #b}", "Install {#a #b}", nil, []),
            ("## Install {setup}", "Install {setup}", nil, []),
            ("Setup {#setup}\n---", "Setup", "setup", []),
            ("Setup {#setup}\n=====", "Setup", "setup", []),
            ("## Install {#setup} ##", "Install", "setup", []),
            ("## Install {#setup}   ##   ", "Install", "setup", []),
            ("# {#bare}", "", "bare", []),
            ("### Deep {.only-class}", "Deep", nil, ["only-class"]),
            ("> ## Quoted {#q}", "Quoted", "q", []),
            ("- ## Listed {#l .c}", "Listed", "l", ["c"]),
            ("> Setext {#s}\n> ---", "Setext", "s", []),
            ("1. # Numbered {#n} #", "Numbered", "n", []),
        ]
        for row in rows {
            let a = analysis(row.source + "\n")
            XCTAssertEqual(a.headings.count, 1, row.source)
            let h = a.headings[0]
            XCTAssertEqual(h.plainTitle, row.title, row.source)
            XCTAssertEqual(h.id, row.id, row.source)
            XCTAssertEqual(h.classes, row.classes, row.source)
            if row.id == nil && row.classes.isEmpty { XCTAssertEqual(h.attributeLength, 0, row.source) }
        }
    }

    func testTheBlockIsAMarkerWithTheHeadingLineAsReveal() {
        let text = "para\n\n## Install {#setup}\n\ntail"
        let a = analysis(text)
        let line = NSRange(location: 6, length: 19)
        XCTAssertEqual(NSString(string: text).substring(with: line), "## Install {#setup}")
        let block = a.markers.first { NSString(string: text).substring(with: $0.range) == " {#setup}" }
        XCTAssertNotNil(block)
        XCTAssertEqual(block?.reveal, line)
        let index = a.markers.firstIndex { $0 == block }!
        XCTAssertTrue(a.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)).contains(index))
        XCTAssertTrue(a.hiddenMarkerIndices(selection: NSRange(location: 28, length: 0)).contains(index))
        for caret in [6, 12, 20, 25] { XCTAssertFalse(a.hiddenMarkerIndices(selection: NSRange(location: caret, length: 0)).contains(index), "caret \(caret)") }
    }

    /// In a setext heading over several lines the block shows with the line that holds it (first review, finding 3).
    func testTheBlockOfAMultiLineSetextHeadingRevealsOnItsOwnLine() {
        let text = "a\nb {#x}\n---"
        let a = analysis(text)
        let block = a.markers.first { NSString(string: text).substring(with: $0.range) == " {#x}" }
        XCTAssertEqual(block?.reveal, NSRange(location: 2, length: 6))
        let index = a.markers.firstIndex { $0 == block }!
        XCTAssertFalse(a.hiddenMarkerIndices(selection: NSRange(location: 3, length: 0)).contains(index))
        XCTAssertTrue(a.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)).contains(index))
    }

    func testClosingHashesAndTheBlockBothHide() {
        let text = "## Install {#setup} ##"
        let a = analysis(text)
        let hidden = a.hiddenMarkerIndices(selection: NSRange(location: text.utf16.count + 5, length: 0))
        let visible = (0..<text.utf16.count).filter { p in !a.markers.enumerated().contains { hidden.contains($0.offset) && NSLocationInRange(p, $0.element.range) } }
        XCTAssertEqual(String(decoding: visible.map { Array(text.utf16)[$0] }, as: UTF16.self), "Install")
    }

    func testHeadingsWithoutABlockAreUnchanged() {
        let a = analysis("# Plain heading\n\n## With `code {#x}`\n\n### Text {#x} more\n")
        XCTAssertEqual(a.headings.map(\.title), ["Plain heading", "With `code {#x}`", "Text {#x} more"])
        XCTAssertEqual(a.headings.map(\.id), [nil, nil, nil])
        XCTAssertEqual(a.headings.map(\.attributeLength), [0, 0, 0])
    }

    // MARK: Export (R9, R11, R12)

    private func body(_ markdown: String) -> String {
        DocumentHTML.prepare(markdown, options: .init(documentName: "doc.md")).body
    }

    func testTheExportCarriesIdAndClasses() {
        XCTAssertEqual(body("## Install {#setup}\n"), "<h2 id=\"setup\">Install</h2>\n")
        XCTAssertEqual(body("## Install {#setup .wide .big}\n"), "<h2 id=\"setup\" class=\"wide big\">Install</h2>\n")
        XCTAssertEqual(body("## Install {.wide}\n"), "<h2 id=\"install\" class=\"wide\">Install</h2>\n")
        XCTAssertEqual(body("Setup {#setup}\n---\n"), "<h2 id=\"setup\">Setup</h2>\n")
        XCTAssertEqual(body("## Install {#setup} ##\n"), "<h2 id=\"setup\">Install</h2>\n")
        XCTAssertEqual(body("## Install{#setup}\n"), "<h2 id=\"installsetup\">Install{#setup}</h2>\n")
        XCTAssertEqual(body("## Install {#a #b}\n"), "<h2 id=\"install-a-b\">Install {#a #b}</h2>\n")
    }

    func testTheExportKeepsInlineFormattingAroundTheBlock() {
        XCTAssertEqual(body("## **Bold** and `code` {#x}\n"), "<h2 id=\"x\"><strong>Bold</strong> and <code>code</code></h2>\n")
        XCTAssertEqual(body("## H~2~O {#water}\n"), "<h2 id=\"water\">H<sub>2</sub>O</h2>\n")
        XCTAssertEqual(body("## a_b {#x_y.z:1}\n"), "<h2 id=\"x_y.z:1\">a_b</h2>\n")
        XCTAssertEqual(body("## Area m^2^ {#area}\n"), "<h2 id=\"area\">Area m<sup>2</sup></h2>\n")
        XCTAssertEqual(body("## Emoji 🎉 {#e}\n"), "<h2 id=\"e\">Emoji 🎉</h2>\n")
        XCTAssertEqual(body("## *emph*{#x}\n"), "<h2 id=\"emphx\"><em>emph</em>{#x}</h2>\n")
        XCTAssertEqual(body("## *emph* {#x}\n"), "<h2 id=\"x\"><em>emph</em></h2>\n")
    }

    func testTheExportDropsClassesThePageUses() {
        XCTAssertEqual(body("## A {#a .keep .wide .dw-table .callout-note .toc .box}\n"), "<h2 id=\"a\" class=\"wide\">A</h2>\n")
        XCTAssertEqual(body("## A {.keep}\n"), "<h2 id=\"a\">A</h2>\n")
    }

    func testReservedClassNamesFollowTheStylesheet() {
        let names = PrintStyle.reservedClassNames
        for n in ["keep", "box", "done", "t", "task", "dw-table", "dw-diagram", "dw-missing", "dw-note", "callout-note", "callout-title", "toc",
                  "footnote-ref", "footnotes", "footnote-backref"] {
            XCTAssertTrue(names.contains(n), n)
        }
        // Every class selector of the stylesheet is in the set, whatever it is called.
        let css = PrintStyle.css(for: .print) + PrintStyle.css(for: .screen)
        let regex = try! NSRegularExpression(pattern: "\\.([A-Za-z_][A-Za-z0-9_-]*)")
        for m in regex.matches(in: css, range: NSRange(location: 0, length: NSString(string: css).length)) {
            XCTAssertTrue(names.contains(NSString(string: css).substring(with: m.range(at: 1))))
        }
        XCTAssertTrue(PrintStyle.isReservedClass("dw-anything"))
        XCTAssertTrue(PrintStyle.isReservedClass("callout"))
        XCTAssertFalse(PrintStyle.isReservedClass("wide"))
    }

    func testAnIdTheDocumentRepeatsOrCollidesWithGetsTheSameAnchorsInEditorAndExport() {
        // Explicit ids are claimed first (`intro`, then the repeat's `intro-1`), so the heading that only has the slug takes the next free one.
        let text = "# Intro\n\ntext\n\n# Other {#intro}\n\ntext\n\n# Third {#intro}\n"
        let html = body(text)
        for h in ["<h1 id=\"intro-2\">Intro</h1>", "<h1 id=\"intro\">Other</h1>", "<h1 id=\"intro-1\">Third</h1>"] { XCTAssertTrue(html.contains(h), html) }
        XCTAssertEqual(HeadingAnchor.anchors(for: analysis(text).headings), ["intro-2", "intro", "intro-1"])
    }

    func testFragmentLinksGoToTheAnchor() {
        let text = "# Intro\n\ntext\n\n## Setup {#Setup}\n\n[a](#intro) [b](#Intro) [c](#Setup) [d](#setup) [e](#nowhere) [f](#NoWhere)\n"
        let html = body(text)
        XCTAssertTrue(html.contains("<a href=\"#intro\">a</a> <a href=\"#intro\">b</a> <a href=\"#Setup\">c</a> <a href=\"#setup\">d</a> <a href=\"#nowhere\">e</a> <a href=\"#nowhere\">f</a>"), html)
        XCTAssertTrue(html.contains("<h2 id=\"Setup\">Setup</h2>"), html)
    }

    func testSuffixedAnchorsResolveInEditorAndExport() {
        let text = "# Intro\n\n# Intro\n\n[x](#intro-1)\n"
        XCTAssertTrue(body(text).contains("<a href=\"#intro-1\">x</a>"))
        let anchors = HeadingAnchor.anchors(for: analysis(text).headings)
        XCTAssertEqual(HeadingAnchor.resolve("intro-1", in: anchors), 1)
    }

    func testFrontMatterAndQuotedHeadingsStayAligned() {
        let text = "---\ntitle: x\n---\n\n# First {#one}\n\n> ## Quoted {#two .q}\n\n- # Listed {#three}\n\n# Last\n"
        let html = body(text)
        XCTAssertTrue(html.contains("<h1 id=\"one\">First</h1>"), html)
        XCTAssertTrue(html.contains("<h2 id=\"two\" class=\"q\">Quoted</h2>"), html)
        XCTAssertTrue(html.contains("<h1 id=\"three\">Listed</h1>"), html)
        XCTAssertTrue(html.contains("<h1 id=\"last\">Last</h1>"), html)
    }

    func testTheBlockTextNeverAppearsInTheOutput() {
        let html = body("# A {#x .y}\n\n## B {#z}\n")
        XCTAssertFalse(html.contains("{"), html)
        XCTAssertFalse(html.contains("}"), html)
    }

    func testTheSanitiserLeavesTheHeadingAsItIs() {
        let html = body("## Install {#setup .wide}\n")
        XCTAssertEqual(HTMLSanitizer.sanitize(html, allowImageSource: { _ in true }), html)
    }

    // MARK: Beside footnotes

    func testAHeadingIdAndAFootnoteReferenceInTheSameHeading() {
        let text = "# Title[^1] {#intro .wide}\n\n[^1]: The note.\n"
        let a = analysis(text)
        XCTAssertEqual(a.headings.map(\.id), ["intro"])
        XCTAssertEqual(a.headings.map(\.classes), [["wide"]])
        XCTAssertEqual(a.footnotes.notes.count, 1)
        XCTAssertEqual(a.footnotes.references.count, 1)
        let html = body(text)
        XCTAssertTrue(html.contains("<h1 id=\"intro\" class=\"wide\">Title<sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1\">1</a></sup></h1>"), html)
        XCTAssertTrue(html.contains("<li id=\"fn-1\">"), html)
        XCTAssertFalse(html.contains("{"), html)
    }

    func testExplicitIdsNeverTakeAFootnotesId() {
        // `fn-1` and `fnref-1` are the note's; the headings that ask for them, by `{#id}` or by slug, take the next free suffix.
        let text = "# One {#fn-1}\n\n# fnref 1\n\n# Two {#fnref-1}\n\nA[^a].\n\n[^a]: Note.\n"
        let html = body(text)
        for h in ["<h1 id=\"fn-1-1\">One</h1>", "<h1 id=\"fnref-1-2\">fnref 1</h1>", "<h1 id=\"fnref-1-1\">Two</h1>"] {
            XCTAssertTrue(html.contains(h), html)
        }
        XCTAssertTrue(html.contains("<li id=\"fn-1\">"), html)
        XCTAssertTrue(html.contains("id=\"fnref-1\">1</a></sup>"), html)
        // Without reserved ids this is the editor's reading, unchanged (footnotes spec R15).
        XCTAssertEqual(HeadingAnchor.anchors(for: analysis(text).headings), ["fn-1", "fnref-1-1", "fnref-1"])
        XCTAssertEqual(HeadingAnchor.anchors(for: analysis(text).headings, reserved: ["fn-1", "fnref-1"]), ["fn-1-1", "fnref-1-2", "fnref-1-1"])
    }

    func testAContentsListBesideFootnotes() {
        let text = "[TOC]\n\n# A[^1]\n\n## B {#b}\n\nText[^1].\n\n[^1]: Note with x^2^.\n"
        let html = body(text)
        XCTAssertTrue(html.contains("<nav class=\"toc\">"), html)
        XCTAssertTrue(html.contains("href=\"#b\""), html)
        XCTAssertTrue(html.contains("<li id=\"fn-1\">\n<p>Note with x<sup>2</sup>."), html)
        XCTAssertTrue(html.contains("id=\"fnref-1-2\""), html)
    }

    func testATOCLineInAFootnoteIsNotAPlaceholder() {
        let text = "# A\n\nText[^1].\n\n[^1]: Note.\n\n    [TOC]\n"
        XCTAssertEqual(analysis(text).tocBlocks.count, 0)
        let html = body(text)
        XCTAssertFalse(html.contains("<nav class=\"toc\">"), html)
    }
}

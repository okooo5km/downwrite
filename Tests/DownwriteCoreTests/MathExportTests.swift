import XCTest
@testable import DownwriteCore

/// LaTeX math in the export (spec R7, R23 to R26, plan D9): the slots `prepare` makes from the analyzer's records, the renderer's
/// handling of them, and the markup `assemble` writes from the app's numbers.
final class MathExportTests: XCTestCase {
    private func prepared(_ markdown: String, target: DocumentHTML.Target = .screen) -> DocumentHTML.Prepared {
        DocumentHTML.prepare(markdown, options: .init(target: target, documentName: "doc.md"))
    }

    private func slot(_ n: Int, _ typed: String) -> String { "\u{E000}M\(n)\u{E001}" + typed + "\u{E000}/\u{E001}" }

    private func count(_ needle: String, in haystack: String) -> Int { haystack.components(separatedBy: needle).count - 1 }

    private let square = MathDrawing(width: 10, ascent: 8, descent: 2, paths: [MathDrawing.Path(d: "M0 0 L10 0 L10 8 Z")])

    // MARK: R7 parity

    /// The export's formulas are the analyzer's, in order, with the same sources and kinds, and each one's slot is in the body exactly
    /// once (so the export's own parse put every formula where text is rendered).
    private func assertParity(_ text: String, _ context: String, file: StaticString = #filePath, line: UInt = #line) {
        let analysis = MarkdownAnalyzer.analyze(text)
        let p = prepared(text)
        XCTAssertEqual(p.math.map(\.source), analysis.math.map(\.source), context, file: file, line: line)
        XCTAssertEqual(p.math.map(\.block), analysis.math.map(\.isBlock), context, file: file, line: line)
        XCTAssertEqual(p.math.map(\.display), analysis.math.map { $0.kind != .inline }, context, file: file, line: line)
        for (i, m) in p.math.enumerated() {
            XCTAssertEqual(count("\u{E000}M\(i + 1)\u{E001}", in: p.body), 1, "slot \(i + 1) \(m.typed.debugDescription) \(context)", file: file, line: line)
            XCTAssertEqual(m.typed, NSString(string: text).substring(with: analysis.math[i].range), context, file: file, line: line)
        }
        XCTAssertEqual(count("\u{E000}M", in: p.body), p.math.count, "no other formula slot \(context)", file: file, line: line)
    }

    /// The structure around the formulas agrees too: the export has a link wherever the editor has one, with the same destination,
    /// and a heading wherever the editor has one (review C1: a parse that never settled left the editor a masked tree with a link the
    /// export, parsing the unmasked text, did not have).
    private func assertSameStructure(_ text: String, _ context: String, file: StaticString = #filePath, line: UInt = #line) {
        let analysis = MarkdownAnalyzer.analyze(text)
        let body = prepared(text).body
        let hrefs = body.components(separatedBy: "<a href=\"").dropFirst().map { String($0.prefix(while: { $0 != "\"" })) }
        XCTAssertEqual(hrefs, analysis.links.map { DocumentRenderer.escapeAttribute($0.destination) }, "links \(context)", file: file, line: line)
        let headings = (1...6).reduce(0) { $0 + count("<h\($1)", in: body) }
        XCTAssertEqual(headings, analysis.headings.count, "headings \(context)\n\(body)", file: file, line: line)
    }

    func testTheEditorAndTheExportAgreeOnTheStructureAroundFormulas() throws {
        let literals = [
            "[a]: $x y$\n\nSee [a].\n", "[t](é$x($)\n", "Before $y$.\n\n[a]: $x y$\n\nSee [a] and $z$.\n",
            "[$p$]\n\n[$p$]: https://u/p\n", "[$q$][]\n\n[$q$]: https://u/q\n", "[$s$][r]\n\n[r]: https://u/s\n",
            "$$x$$\n===\n", "$$$x$$\n",
        ]
        for text in literals { assertSameStructure(text, text.debugDescription) }
        for row in try MathSyntaxTests.rows() { assertSameStructure(row.source + "\n", "row \(row.id)") }
        for (n, text) in MathSyntaxTests.randomDocuments(300).enumerated() { assertSameStructure(text, "document \(n)") }
        // The two that never settle are plain text in both: no formula, no link.
        for text in literals.prefix(2) {
            XCTAssertTrue(prepared(text).math.isEmpty, text.debugDescription)
            XCTAssertFalse(prepared(text).body.contains("<a "), text.debugDescription)
        }
        XCTAssertEqual(prepared("[$p$]\n\n[$p$]: https://u/p\n").math.count, 0)
        XCTAssertTrue(prepared("[$s$][r]\n\n[r]: https://u/s\n").body.contains("<a href=\"https://u/s\">\u{E000}M1\u{E001}"))
    }

    func testEveryCorpusRowExportsTheFormulasTheFileSaysWithTheAnalyzersSources() throws {
        let rows = try MathSyntaxTests.rows()
        XCTAssertGreaterThan(rows.count, 70)
        for row in rows {
            assertParity(row.source + "\n", "row \(row.id)")
            // And they are what the file says (so a recogniser that goes wrong fails here too, not only in `MathSyntaxTests`).
            let exported = prepared(row.source + "\n").math.map { "\($0.block) \($0.display) \($0.source)" }
            let expected = row.formulas.map { f -> String in
                switch f.kind {
                case .inline: return "false false \(f.source)"
                case .inlineDisplay: return "false true \(f.source)"
                case .block: return "true true \(f.source)"
                }
            }
            XCTAssertEqual(exported, expected, "row \(row.id)")
        }
        assertParity(try MathSyntaxTests.fixture(), "the whole fixture")
    }

    func testThreeHundredRandomDocumentsExportWhatTheReferenceFinds() {
        for (n, text) in MathSyntaxTests.randomDocuments(300).enumerated() {
            assertParity(text, "document \(n)\n\(text.debugDescription)")
            XCTAssertEqual(prepared(text).math.map(\.source), MathSyntaxTests.Reference.formulas(text).map(\.source), "document \(n)")
        }
    }

    // MARK: Slots in the Markdown

    func testSlotsKeepTheBlockShapeAndTheDocumentsOwnSlotCharactersBecomeReplacementCharacters() {
        let math = MarkdownAnalyzer.analyze("a $x$ b\n\n$$\ny\n$$\n").math
        let s = MathExport.slotted("a $x$ b\n\n$$\ny\n$$\n", math: math)
        XCTAssertEqual(s.text, "a $\u{E003}1\u{E004}$ b\n\n# \u{E003}2\u{E004}\n")
        XCTAssertEqual(s.slots, [MathSlot(source: "x", display: false, block: false, typed: "$x$"),
                                 MathSlot(source: "y", display: true, block: true, typed: "$$\ny\n$$")])
        XCTAssertEqual(MathExport.slotted("a\u{E003}1\u{E004}b", math: []).text, "a\u{FFFD}1\u{FFFD}b")
    }

    func testASlotCannotBeForged() {
        for forged in ["# \u{E003}1\u{E004}\n\n$x$\n", "a $\u{E003}1\u{E004}$ b $x$\n", "\u{E000}M1\u{E001}x\u{E000}/\u{E001} $x$\n"] {
            let p = prepared(forged)
            XCTAssertEqual(count("\u{E000}M", in: p.body), p.math.count, forged.debugDescription)
            XCTAssertFalse(p.body.unicodeScalars.contains { $0.value == 0xE003 || $0.value == 0xE004 }, p.body.debugDescription)
            let html = DocumentHTML.assemble(p, images: [:], diagrams: [], math: p.math.map { _ in .typeset(square) }).html
            XCTAssertEqual(count("<svg class=\"math\"", in: html), p.math.count, forged.debugDescription)
        }
        // The pseudo-heading the document wrote itself is an ordinary heading with the replacement characters.
        let p = prepared("# \u{E003}1\u{E004}\n")
        XCTAssertEqual(p.math, [])
        XCTAssertTrue(p.body.contains("<h1 id="), p.body)
        XCTAssertTrue(p.body.contains("\u{FFFD}1\u{FFFD}</h1>"), p.body)
    }

    // MARK: Renderer

    func testInlineAndBlockSlotsInTheBody() {
        XCTAssertEqual(prepared("Inline $x^2$ here.\n").body, "<p>Inline " + slot(1, "$x^2$") + " here.</p>\n")
        XCTAssertEqual(prepared("$$\nx^2\n$$\n").body, slot(1, "$$\nx^2\n$$") + "\n")
        XCTAssertEqual(prepared("```math\nx^2\n```\n").body, slot(1, "```math\nx^2\n```") + "\n")
        XCTAssertEqual(prepared("a $$x$$ b\n").body, "<p>a " + slot(1, "$$x$$") + " b</p>\n")
        XCTAssertEqual(prepared("$a<b$\n").body, "<p>" + slot(1, "$a&lt;b$") + "</p>\n", "the typed text is escaped")
    }

    func testABlockHasNoHeadingIdAndLeavesTheIdsOfLaterHeadingsAlone() {
        let md = "# One\n\n$$\nx\n$$\n\n## Two\n\n$$\ny\n$$\n### Three\n"
        let html = prepared(md).body
        let analysis = MarkdownAnalyzer.analyze(md)
        XCTAssertEqual(analysis.headings.map(\.title), ["One", "Two", "Three"])
        XCTAssertTrue(html.contains("<h2 id=\"two\">Two</h2>"), html)
        XCTAssertTrue(html.contains("<h3 id=\"three\">Three</h3>"), html)
        XCTAssertEqual(count("<h", in: html), 3, html)
    }

    func testAHeadingIsKeptWithTheBlockAfterItAndABlockStartsNoRunOfItsOwn() {
        XCTAssertEqual(prepared("# T\n\n$$\nx\n$$\n").body,
                       "<div class=\"keep\">\n<h1 id=\"t\">T</h1>\n" + slot(1, "$$\nx\n$$") + "\n</div>\n")
        let blockThenHeading = prepared("$$\nx\n$$\n## H\n\ntext\n").body
        XCTAssertTrue(blockThenHeading.hasPrefix(slot(1, "$$\nx\n$$") + "\n<div class=\"keep\">\n<h2 id=\"h\">H</h2>\n<p>text</p>\n</div>\n"),
                      blockThenHeading)
        XCTAssertFalse(prepared("$$\nx\n$$\n\ntext\n").body.contains("keep"))
    }

    func testAFootnoteDefinitionLineInsideABlockIsPartOfTheFormula() {
        let p = prepared("$$\n[^1]: x\n$$\n\nA note[^1].\n")
        XCTAssertEqual(p.math.map(\.typed), ["$$\n[^1]: x\n$$"])
        XCTAssertEqual(p.math.map(\.source), ["[^1]: x"])
        XCTAssertFalse(p.body.contains("\\[^1]"), p.body)
        XCTAssertTrue(p.body.contains("<p>A note[^1].</p>"), p.body)
    }

    func testABareURLThatRunsIntoAFormulaIsNotALinkAndOneBeforeASpaceIs() {
        let into = prepared("see https://example.com/$x$ now\n")
        XCTAssertEqual(into.math.map(\.source), ["x"])
        XCTAssertFalse(into.body.contains("<a "), into.body)
        XCTAssertEqual(into.body, "<p>see https://example.com/" + slot(1, "$x$") + " now</p>\n")
        let apart = prepared("see https://example.com $x$ now\n").body
        XCTAssertEqual(apart, "<p>see <a href=\"https://example.com\">https://example.com</a> " + slot(1, "$x$") + " now</p>\n")
    }

    func testFormulasInHeadingsLinksCellsCalloutsAndHighlights() {
        XCTAssertEqual(prepared("## Energy $E=mc^2$\n").body, "<h2 id=\"energy-emc2\">Energy " + slot(1, "$E=mc^2$") + "</h2>\n")
        XCTAssertEqual(prepared("[a $x$ b](u)\n").body, "<p><a href=\"u\">a " + slot(1, "$x$") + " b</a></p>\n")
        XCTAssertTrue(prepared("| $a\\|b$ |\n| --- |\n").body.contains("<td>") == false)
        XCTAssertTrue(prepared("| $a\\|b$ |\n| --- |\n").body.contains("<th>" + slot(1, "$a\\|b$") + "</th>"))
        XCTAssertTrue(prepared("> [!NOTE] Title $x$\n> body\n").body.contains("Title " + slot(1, "$x$") + "</p>"))
        XCTAssertTrue(prepared("==a $x$ b==\n").body.contains("<mark>a " + slot(1, "$x$") + " b</mark>"))
    }

    func testATableColumnIsWeightedByTheFormulasSource() {
        // `\alphabet` is 9 characters; its slot in the parsed text is 5 units.
        XCTAssertTrue(prepared("| $\\alphabet$ |\n| --- |\n").body.contains("style=\"--w1:9\""), prepared("| $\\alphabet$ |\n| --- |\n").body)
    }

    // MARK: Markup (R24, R26)

    func testTheExactMarkupOfAnInlineFormulaAndABlock() {
        let drawing = MathDrawing(width: 31.25, ascent: 14.5, descent: 4.125, paths: [
            MathDrawing.Path(d: "M0 0 L1.5 2 Q3 4 5 6 C1 2 3 4 5 6 Z"), MathDrawing.Path(d: "M0 0 L1 1 Z", fill: "#FF0000"),
        ])
        let inline = MathSlot(source: "x^2", display: false, block: false, typed: "$x^2$")
        let svg = "<svg class=\"math\" xmlns=\"http://www.w3.org/2000/svg\" role=\"img\" aria-label=\"x^2\" width=\"1.5625em\" "
            + "height=\"0.9313em\" viewBox=\"0 0 31.25 18.62\" style=\"vertical-align:-0.2062em\">"
            + "<g fill=\"currentColor\" transform=\"matrix(1 0 0 -1 0 14.5)\"><path d=\"M0 0 L1.5 2 Q3 4 5 6 C1 2 3 4 5 6 Z\"/>"
            + "<path d=\"M0 0 L1 1 Z\" fill=\"#ff0000\"/></g></svg>"
        XCTAssertEqual(MathExport.html(for: inline, outcome: .typeset(drawing)), svg)
        var block = inline
        block.block = true
        block.display = true
        XCTAssertEqual(MathExport.html(for: block, outcome: .typeset(drawing)), "<div class=\"math-block\">" + svg + "</div>")

        let p = prepared("a $x^2$ b\n")
        let page = DocumentHTML.assemble(p, images: [:], diagrams: [], math: [.typeset(drawing)]).html
        XCTAssertTrue(page.contains("<p>a " + svg + " b</p>"), page)
        XCTAssertFalse(page.unicodeScalars.contains { (0xE000...0xE004).contains($0.value) })
        XCTAssertTrue(page.contains(HTMLSupport.contentSecurityPolicy(allowingEmbeddedFonts: true)), "the page keeps its policy")
    }

    func testTheAccessibleNameIsTheSourceEscaped() {
        let slot = MathSlot(source: "a<b & \"c\" > d \u{E000}", display: false, block: false, typed: "")
        let html = MathExport.html(for: slot, outcome: .typeset(square))
        XCTAssertTrue(html.contains("aria-label=\"a&lt;b &amp; &quot;c&quot; &gt; d &#xE000;\""), html)
        let page = DocumentHTML.assemble(prepared("$a<b \"c\"$\n"), images: [:], diagrams: [], math: [.typeset(square)]).html
        XCTAssertTrue(page.contains("aria-label=\"a&lt;b &quot;c&quot;\""), page)
        XCTAssertFalse(page.contains("<b \""), page)
    }

    func testOnlyCheckedPathDataAndPlainColoursReachThePage() {
        XCTAssertTrue(MathExport.isSafe(.init(d: "M0 0 L-1.5 2.25 Q1 2 3 4 C1 2 3 4 5 6 Z")))
        XCTAssertTrue(MathExport.isSafe(.init(d: "M0 0 Z", fill: "#a0B1c2")))
        for bad in ["M0 0\"/><script>alert(1)</script>", "M0 0 A1 1 0 0 1 2 2", "m0 0", "M0,0", "M0 0\nL1 1", "M1e5 0", "", "M0 0 Z\n", "M0 0 Z\r\n"] {
            XCTAssertFalse(MathExport.isSafe(.init(d: bad)), bad)
        }
        for bad in ["red", "#fff", "#ff00001", "url(#x)", "#ff0000\" onload=\"x", "currentColor", "#a0b1c2\n"] {
            XCTAssertFalse(MathExport.isSafe(.init(d: "M0 0 Z", fill: bad)), bad)
        }
        let drawing = MathDrawing(width: 1, ascent: 1, descent: 0, paths: [
            .init(d: "M0 0\"/><script>alert(1)</script><path d=\"M0 0"), .init(d: "M1 1 Z", fill: "red\" onload=\"x"), .init(d: "M2 2 Z"),
        ])
        let html = MathExport.html(for: MathSlot(source: "x", display: false, block: false, typed: "$x$"), outcome: .typeset(drawing))
        XCTAssertEqual(count("<path", in: html), 1, html)
        XCTAssertTrue(html.contains("<path d=\"M2 2 Z\"/>"), html)
        XCTAssertFalse(html.contains("script") || html.contains("onload"), html)
    }

    func testNumbersHaveOneFixedForm() {
        var b = MathDrawing.PathBuilder()
        b.move(0, -0.001)
        b.line(1.005, 2.5)
        b.quad(-3.14159, 10, 100, 1e-9)
        b.curve(.nan, .infinity, 1.2, 3.4, 5.6, 7.8)
        b.close()
        XCTAssertEqual(b.d, "M0 0 L1 2.5 Q-3.14 10 100 0 C0 0 1.2 3.4 5.6 7.8 Z")
        XCTAssertTrue(MathExport.isSafe(.init(d: b.d)))
    }

    func testAFormulaThatFailedOrHasNoOutcomeIsShownAsTypedInTheCodeStyleWithNoNote() {
        let p = prepared("a $\\frac{1}{$ b\n\n$$\n\\left( x < y\n$$\n\nc $y$\n")
        XCTAssertEqual(p.math.count, 3)
        let page = DocumentHTML.assemble(p, images: [:], diagrams: [], math: [.failed, .failed]).html
        XCTAssertTrue(page.contains("<p>a <code class=\"math-error\">$\\frac{1}{$</code> b</p>"), page)
        XCTAssertTrue(page.contains("<pre class=\"math-error\"><code>$$\n\\left( x &lt; y\n$$</code></pre>"), page)
        XCTAssertTrue(page.contains("<p>c <code class=\"math-error\">$y$</code></p>"), "a missing outcome: \(page)")
        XCTAssertFalse(page.contains("could not") || page.contains("class=\"dw-note\""), "no note in the export")
        XCTAssertFalse(page.unicodeScalars.contains { (0xE000...0xE004).contains($0.value) })
        // Without any outcome the page shows every formula as typed (the body already holds the typed text).
        let none = DocumentHTML.assemble(p, images: [:], diagrams: []).html
        XCTAssertEqual(count("class=\"math-error\"", in: none), 3)
    }

    func testFormulasAndDiagramsFillTheirSlotsTogether() {
        let p = prepared("$x$\n\n```mermaid\ngraph TD\n```\n\n$$\ny\n$$\n")
        XCTAssertEqual(p.diagrams.count, 1)
        let page = DocumentHTML.assemble(p, images: [:], diagrams: [.svg("<svg id=\"a\"></svg>")], math: [.typeset(square), .failed]).html
        XCTAssertTrue(page.contains("<div class=\"dw-diagram\"><svg id=\"dw-d1-1\"></svg></div>"), page)
        XCTAssertEqual(count("<svg class=\"math\"", in: page), 1)
        XCTAssertTrue(page.contains("<pre class=\"math-error\"><code>$$\ny\n$$</code></pre>"), page)
    }

    func testFrontMatterIsCutAndTheFormulasAfterItKeepTheirPlace() {
        let p = prepared("---\ntitle: $x$\n---\n$y$ and $z$\n")
        XCTAssertEqual(p.math.map(\.source), ["y", "z"])
        XCTAssertEqual(p.body, "<p>" + slot(1, "$y$") + " and " + slot(2, "$z$") + "</p>\n")
    }

    func testTheExportIsTheSameForBothTargetsAndDeterministic() {
        let md = try! MathSyntaxTests.fixture()
        for target in [DocumentHTML.Target.screen, .print] {
            let p = prepared(md, target: target)
            let outcomes = p.math.map { _ in MathOutcome.typeset(square) }
            let a = DocumentHTML.assemble(p, images: [:], diagrams: [], math: outcomes).html
            let b = DocumentHTML.assemble(prepared(md, target: target), images: [:], diagrams: [], math: outcomes).html
            XCTAssertEqual(a, b)
            XCTAssertEqual(count("<svg class=\"math\"", in: a), p.math.count)
            XCTAssertEqual(count("<div class=\"math-block\">", in: a), p.math.filter(\.block).count)
        }
    }

    func testPrintStyleSizesFormulasAndKeepsBlocksWhole() {
        let print = PrintStyle.css(for: .print), screen = PrintStyle.css(for: .screen)
        for css in [print, screen] {
            XCTAssertTrue(css.contains("svg.math{max-width:100%;height:auto;overflow:visible}"))
            XCTAssertTrue(css.contains(".math-block{text-align:center;margin:0 0 .8em}"))
        }
        XCTAssertTrue(print.contains(".keep,tr,li.task,blockquote,.dw-diagram,img,.math-block{break-inside:avoid;page-break-inside:avoid}"))
    }

    // MARK: Merge with syntax highlighting

    /// A top-level `math` fence is a formula, never highlighted code; a `math` fence in a quote stays an ordinary code block, which no
    /// language claims; a `swift` fence holding `$x$` and a `$$` line is highlighted code with no formula in it.
    func testMathFencesAreNotHighlightedAndHighlightedCodeHoldsNoMath() {
        XCTAssertNil(CodeLanguage(infoWord: "math"), "no language is called math")
        XCTAssertTrue(Highlighter.tokens("if (x) return 1;", infoWord: "math").isEmpty)

        let top = "Intro\n\n```math\nx = \\frac{1}{2}\n```\n"
        let a = MarkdownAnalyzer.analyze(top)
        XCTAssertEqual(a.math.map(\.kind), [.block(fenced: true)])
        XCTAssertTrue(a.codeBlocks.allSatisfy { CodeLanguage(infoWord: $0.language) == nil }, "nothing for the highlighter")
        let topBody = prepared(top).body
        XCTAssertEqual(count("\u{E000}M1\u{E001}", in: topBody), 1, "the math slot")
        XCTAssertFalse(topBody.contains("<pre"), topBody)
        XCTAssertFalse(topBody.contains("tok-"), topBody)

        let quoted = "> ```math\n> if (x) return 1;\n> ```\n"
        let q = MarkdownAnalyzer.analyze(quoted)
        XCTAssertTrue(q.math.isEmpty, "a fence in a quote is out of scope")
        XCTAssertEqual(q.codeBlocks.map(\.language), ["math"])
        let quotedBody = prepared(quoted).body
        XCTAssertTrue(quotedBody.contains("<pre><code class=\"language-math\">"), quotedBody)
        XCTAssertFalse(quotedBody.contains("tok-"), quotedBody)
        XCTAssertFalse(quotedBody.contains("\u{E000}M"), quotedBody)

        let swift = "```swift\nlet a = \"$x$\" // $y$\n$$\nfunc f() {}\n$$\n```\n"
        let s = MarkdownAnalyzer.analyze(swift)
        XCTAssertTrue(s.math.isEmpty, "no formula inside code")
        XCTAssertEqual(s.codeBlocks.map(\.language), ["swift"])
        XCTAssertNotNil(s.codeBlocks.first?.lineStarts, "placed, so the editor colours it")
        XCTAssertFalse(Highlighter.tokens(s.codeBlocks[0].text, infoWord: "swift").isEmpty)
        let swiftBody = prepared(swift).body
        XCTAssertTrue(swiftBody.contains("<span class=\"tok-keyword\">let</span>"), swiftBody)
        XCTAssertFalse(swiftBody.contains("\u{E000}M"), swiftBody)
    }

    // MARK: With sub/superscripts, heading ids and [TOC] (merge of 2026-11-26-supsub-ids-toc)

    private func supSub(_ runs: [SupSubTests.Run]) -> [SupSubTests.Run] { runs.filter { $0.kind != "strike" } }

    func testNothingInsideAFormulaIsASuperscriptOrASubscriptInTheEditorOrTheExport() {
        for md in ["$x^2$\n", "$x^2^$\n", "$a_1$\n", "$H~2~O$\n", "$$x^2^$$\n", "a $\\sum_{i}^{n}$ b\n", "$$\nx^2^ + H~2~O\n$$\n"] {
            XCTAssertEqual(MarkdownAnalyzer.analyze(md).math.count, 1, md)
            XCTAssertEqual(supSub(SupSubTests.editorReading(md)), [], md)
            XCTAssertEqual(supSub(SupSubTests.exportReading(md)), [], md)
        }
    }

    func testASuperscriptOutsideAFormulaAndRightAfterOneIsOne() {
        let sup2 = [SupSubTests.Run(kind: "sup", text: "2")]
        for (md, formulas) in [("x^2^\n", 0), ("$a$^2^\n", 1), ("H~2~O and $b$\n", 1), ("a$b x^2^ c$\n", 0)] {
            XCTAssertEqual(MarkdownAnalyzer.analyze(md).math.count, formulas, md)
            let expected = md.hasPrefix("H~") ? [SupSubTests.Run(kind: "sub", text: "2")] : sup2
            XCTAssertEqual(supSub(SupSubTests.editorReading(md)), expected, md)
            XCTAssertEqual(supSub(SupSubTests.exportReading(md)), expected, md)
        }
        let body = prepared("$a$^2^\n").body
        XCTAssertEqual(body, "<p>" + slot(1, "$a$") + "<sup>2</sup></p>\n")
        // A run never spans a formula: the formula is exempt like code.
        XCTAssertEqual(MarkdownAnalyzer.analyze("x^($b$)^\n").math.count, 1)
        XCTAssertEqual(supSub(SupSubTests.editorReading("x^($b$)^\n")), [])
        XCTAssertEqual(supSub(SupSubTests.exportReading("x^($b$)^\n")), [])
    }

    func testAHeadingIdBesideAFormulaAndABlockNeverInTheContents() {
        let withID = MarkdownAnalyzer.analyze("## Energy $E=mc^2$ {#energy}\n")
        let plain = MarkdownAnalyzer.analyze("## Energy $E=mc^2$\n")
        XCTAssertEqual(withID.math.map(\.source), ["E=mc^2"])
        XCTAssertEqual(withID.headings.map(\.id), ["energy"])
        XCTAssertEqual(withID.headings.map(\.plainTitle), plain.headings.map(\.plainTitle), "the block is not part of the title")
        let body = prepared("## Energy $E=mc^2$ {#energy}\n").body
        XCTAssertEqual(body, "<h2 id=\"energy\">Energy " + slot(1, "$E=mc^2$") + "</h2>\n")
        // Without a block the slug is the title's, as before the merge.
        XCTAssertEqual(prepared("## Energy $E=mc^2$\n").body,
                       "<h2 id=\"\(HeadingAnchor.slug(plain.headings[0].title))\">Energy " + slot(1, "$E=mc^2$") + "</h2>\n")

        // A display block's pseudo-heading is no heading: not in the contents, the sidebar's rows or the exported list.
        let md = "[TOC]\n\n# One\n\n$$\nx^2\n$$\n\n```math\ny\n```\n\n## Two\n"
        let analysis = MarkdownAnalyzer.analyze(md)
        XCTAssertEqual(analysis.tocBlocks.count, 1)
        XCTAssertEqual(analysis.math.count, 2)
        XCTAssertEqual(TableOfContents(headings: analysis.headings).rows.map(\.title), ["One", "Two"])
        let html = prepared(md).body
        XCTAssertEqual(count("<li>", in: html) + count("<li ", in: html), 2, html)
        XCTAssertEqual(count("<h", in: html), 2, html)
        XCTAssertTrue(html.contains("href=\"#one\"") && html.contains("href=\"#two\""), html)
    }

    // MARK: With the extension pack (merge of 2026-11-26-syntax-extensions)

    func testAShortcodeInsideAFormulaIsNeverAnEmojiAndOneBesideAFormulaIs() {
        for (md, source) in [("$a:b:c$\n", "a:b:c"), ("$x:smile:y$\n", "x:smile:y"), ("$$\n:tada: x\n$$\n", ":tada: x")] {
            let analysis = MarkdownAnalyzer.analyze(md)
            XCTAssertEqual(analysis.math.map(\.source), [source], md)
            XCTAssertEqual(analysis.emoji, [], md)
            let p = prepared(md)
            XCTAssertEqual(p.math.map(\.source), [source], md)
            XCTAssertFalse(p.body.contains("\u{1F604}") || p.body.contains("\u{1F389}"), p.body)
            XCTAssertTrue(p.body.contains(source.replacingOccurrences(of: "\n", with: "")), "the slot keeps the typed text: \(p.body)")
        }
        let md = ":smile: $x$ :tada:\n"
        let analysis = MarkdownAnalyzer.analyze(md)
        XCTAssertEqual(analysis.math.map(\.source), ["x"])
        XCTAssertEqual(analysis.emoji.map(\.emoji), ["\u{1F604}", "\u{1F389}"])
        XCTAssertEqual(prepared(md).body, "<p>\u{1F604} " + slot(1, "$x$") + " \u{1F389}</p>\n")
    }

    func testTOMLFrontMatterHoldsNoMath() {
        for md in ["+++\ntitle = \"$x$\"\nprice = \"$5 and $6\"\n+++\nBody $y$.\n", "---\ntitle: $x$\n---\nBody $y$.\n"] {
            XCTAssertEqual(MarkdownAnalyzer.analyze(md).math.map(\.source), ["y"], md)
            let p = prepared(md)
            XCTAssertEqual(p.math.map(\.source), ["y"], md)
            XCTAssertEqual(p.body, "<p>Body " + slot(1, "$y$") + ".</p>\n", md)
        }
    }

    func testAFormulaInADefinitionListIsMathInTheEditorAndTheExport() {
        let md = "Energy $E$\n: is $E=mc^2$ here\n"
        let analysis = MarkdownAnalyzer.analyze(md)
        XCTAssertEqual(analysis.definitionLists.count, 1, "precondition: a definition list")
        XCTAssertEqual(analysis.math.map(\.source), ["E", "E=mc^2"])
        let p = prepared(md)
        XCTAssertEqual(p.math.map(\.source), ["E", "E=mc^2"])
        XCTAssertTrue(p.body.contains("<dt>Energy " + slot(1, "$E$") + "</dt>"), p.body)
        XCTAssertTrue(p.body.contains("<dd>is " + slot(2, "$E=mc^2$") + " here</dd>"), p.body)
    }

    func testACSVFenceHoldsNoMath() {
        let md = "```csv\nitem,price\ntea,$3\ncake,\"$4, $5\"\n```\n\nAfter $z$.\n"
        let analysis = MarkdownAnalyzer.analyze(md)
        XCTAssertEqual(analysis.dataTables.count, 1, "precondition: a data table")
        XCTAssertEqual(analysis.math.map(\.source), ["z"])
        let p = prepared(md)
        XCTAssertEqual(p.math.map(\.source), ["z"])
        XCTAssertTrue(p.body.contains("$3") && p.body.contains("$4, $5"), p.body)
    }
}

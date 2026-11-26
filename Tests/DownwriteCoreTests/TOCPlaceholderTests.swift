import XCTest
@testable import DownwriteCore

/// The `[TOC]` placeholder: the recogniser (one rule, both sides), the analysis' list of them, and the export's nested list.
final class TOCPlaceholderTests: XCTestCase {
    private func blocks(_ text: String) -> [TOCBlock] { MarkdownAnalyzer.analyze(text).tocBlocks }

    private func body(_ markdown: String) -> String {
        DocumentHTML.prepare(markdown, options: .init(documentName: "doc.md")).body
    }

    // MARK: Recogniser (R13)

    func testPlaceholders() {
        for text in ["[TOC]", "[toc]", "[Toc]", "[tOc]", "  [Toc]  ", "   [TOC]", "[TOC]\t", "[TOC] "] {
            XCTAssertEqual(blocks("intro\n\n\(text)\n\nend").map(\.line), [2], text.debugDescription)
        }
        XCTAssertEqual(blocks("[TOC]").map(\.line), [0])
        XCTAssertEqual(blocks("[TOC]\n").map(\.line), [0])
    }

    func testNotPlaceholders() {
        let cases = ["[TOC] here", "here [TOC]", "> [TOC]", "- [TOC]", "1. [TOC]", "    [TOC]", "\\[TOC\\]", "[TOC]\nmore", "[[TOC]]", "[TOC]()",
                    "**[TOC]**", "`[TOC]`", "[ TOC ]", "[TOCS]", "[TO C]", "| [TOC] |\n| - |\n| x |", "> - [TOC]", "# [TOC]"]
        for text in cases { XCTAssertEqual(blocks(text).count, 0, text.debugDescription) }
    }

    func testALinkWithADefinitionIsNotAPlaceholder() {
        XCTAssertEqual(blocks("[toc]\n\n[toc]: https://example.com").count, 0)
        XCTAssertEqual(blocks("[TOC]\n\n[toc]: https://example.com").count, 0)
        XCTAssertTrue(body("[toc]\n\n[toc]: https://example.com\n\n# H\n").contains("<a href=\"https://example.com\">toc</a>"))
    }

    func testAPlaceholderInFrontMatterOrACodeFenceIsNot() {
        XCTAssertEqual(blocks("---\n[TOC]\n---\n").count, 0)
        XCTAssertEqual(blocks("```\n[TOC]\n```\n").count, 0)
    }

    func testRangeAndLine() {
        let text = "# A\n\n  [TOC]  \n\n## B\n"
        let a = MarkdownAnalyzer.analyze(text)
        XCTAssertEqual(a.tocBlocks, [TOCBlock(line: 2, range: NSRange(location: 5, length: 9))])
        XCTAssertEqual(a.lines[2].contentRange, NSRange(location: 5, length: 9))
    }

    func testSeveralPlaceholders() {
        XCTAssertEqual(blocks("[TOC]\n\n# A\n\n[toc]\n").map(\.line), [0, 4])
    }

    func testTheTextIsNotTouched() {
        let a = MarkdownAnalyzer.analyze("[TOC]\n")
        XCTAssertTrue(a.markers.isEmpty)
        XCTAssertEqual(a.lines[0].kind, .body)
    }

    func testCollapsibleExtentIncludesThePlaceholderLine() {
        let a = MarkdownAnalyzer.analyze("para\n\n[TOC]\n\npara\n")
        XCTAssertNil(a.collapsibleExtent(containingLine: 0))
        XCTAssertEqual(a.collapsibleExtent(containingLine: 2)?.first, 2)
        XCTAssertEqual(a.collapsibleExtent(containingLine: 2)?.last, 2)
        XCTAssertNil(a.collapsibleExtent(containingLine: 4))
        XCTAssertTrue(a.previewBlocks.isEmpty, "a placeholder is not a preview block")
    }

    // MARK: Export (R14, R21)

    func testNestedListMatchesTheSidebar() {
        let text = "[TOC]\n\n# One\n\n## One A\n\n## One B\n\n### Deep\n\n# Two\n"
        let rows = MarkdownAnalyzer.analyze(text).tableOfContents.rows
        XCTAssertEqual(rows.map(\.depth), [0, 1, 1, 2, 0])
        XCTAssertTrue(body(text).hasPrefix("""
        <nav class="toc">
        <ul>
        <li><a href="#one">One</a>
        <ul>
        <li><a href="#one-a">One A</a></li>
        <li><a href="#one-b">One B</a>
        <ul>
        <li><a href="#deep">Deep</a></li>
        </ul>
        </li>
        </ul>
        </li>
        <li><a href="#two">Two</a></li>
        </ul>
        </nav>

        """), body(text))
    }

    func testTheListHoldsHeadingsAboveAndBelowAndSkippedLevelsAddNoDepth() {
        let html = body("# A\n\n[TOC]\n\n### C\n\n## B\n")
        XCTAssertTrue(html.contains("<nav class=\"toc\">\n<ul>\n<li><a href=\"#a\">A</a>\n<ul>\n<li><a href=\"#c\">C</a></li>\n<li><a href=\"#b\">B</a></li>\n</ul>\n</li>\n</ul>\n</nav>\n"), html)
    }

    func testEachPlaceholderShowsTheSameList() {
        let html = body("[TOC]\n\n# A\n\n[toc]\n")
        XCTAssertEqual(html.components(separatedBy: "<nav class=\"toc\">").count, 3, html)
    }

    func testNoHeadingsProducesNothing() {
        XCTAssertEqual(body("[TOC]\n"), "")
        XCTAssertEqual(body("before\n\n[TOC]\n\nafter\n"), "<p>before</p>\n<p>after</p>\n")
    }

    func testTitlesAreTheSidebarsAndEscaped() {
        let html = body("[TOC]\n\n# H~2~O & 1 < 2\n\n## Install {#setup}\n")
        XCTAssertTrue(html.contains("<li><a href=\"#h2o--1--2\">H2O &amp; 1 &lt; 2</a>"), html)
        XCTAssertTrue(html.contains("<a href=\"#setup\">Install</a>"), html)
    }

    func testAHeadingWithoutAnAnchorIsPlainText() {
        let html = body("[TOC]\n\n# !!!\n\n# Real\n")
        XCTAssertTrue(html.contains("<li>!!!\n<li>") || html.contains("<li>!!!</li>"), html)
        XCTAssertTrue(html.contains("<a href=\"#real\">Real</a>"), html)
    }

    func testAnchorsAreTheHeadingsOwn() {
        let text = "[TOC]\n\n# Intro\n\n# Other {#intro}\n\n# Intro\n"
        let html = body(text)
        XCTAssertTrue(html.contains("<a href=\"#intro-2\">Intro</a>"), html)
        XCTAssertTrue(html.contains("<a href=\"#intro\">Other</a>"), html)
        XCTAssertTrue(html.contains("<a href=\"#intro-1\">Intro</a>") || html.contains("<a href=\"#intro-3\">Intro</a>"), html)
        for id in ["intro-2", "intro", "intro-1"] { XCTAssertTrue(html.contains("<h1 id=\"\(id)\">"), "\(id) in \(html)") }
    }

    func testAPlaceholderInAQuoteOrListStaysText() {
        XCTAssertTrue(body("> [TOC]\n\n# A\n").contains("<blockquote>\n<p>[TOC]</p>"))
        XCTAssertTrue(body("- [TOC]\n\n# A\n").contains("<li>[TOC]"))
    }

    func testTheListSurvivesTheSanitiserAndOtherTargets() {
        let text = "[TOC]\n\n# A\n\n## B\n"
        for target in [DocumentHTML.Target.screen, .print] {
            let html = DocumentHTML.prepare(text, options: .init(target: target, documentName: "d.md")).body
            XCTAssertEqual(HTMLSanitizer.sanitize(html, allowImageSource: { _ in true }), html)
            XCTAssertTrue(html.contains("<nav class=\"toc\">"))
        }
    }

    func testTheOutputDependsOnTheTextAlone() {
        let text = "[TOC]\n\n# A\n\n## B\n"
        XCTAssertEqual(body(text), body(text))
        XCTAssertTrue(PrintStyle.css(for: .print).contains("nav.toc"))
        XCTAssertTrue(PrintStyle.css(for: .screen).contains("nav.toc"))
    }
}

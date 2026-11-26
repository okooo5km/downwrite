import XCTest
@testable import DownwriteCore

/// The syntax-extensions pack against sup/sub, heading attributes and `[TOC]` (merged on `main` alongside it): the editor and the export
/// agree on each case.
final class ExtensionInteractionTests: XCTestCase {
    private func exported(_ text: String) -> String {
        DocumentHTML.prepare(text, options: .init(target: .screen, documentName: "doc.md")).body
    }

    private func count(_ needle: String, in hay: String) -> Int { hay.components(separatedBy: needle).count - 1 }

    private func spans(_ a: MarkdownAnalysis, _ flag: StyleFlags) -> Int { a.spans.filter { $0.flags.contains(flag) }.count }

    /// A shortcode right against `^sup^` / `~sub~`, and one inside each: every shortcode is an emoji on both sides, every sup/sub run
    /// is one on both sides.
    func testShortcodesNextToAndInsideSuperscriptAndSubscript() {
        let cases: [(String, emoji: Int, sup: Int, sub: Int)] = [
            ("x^2^:tada: and H~2~O :rocket:\n", 2, 1, 1),
            (":smile:^up^ and :bug:~down~ end\n", 2, 1, 1),
            ("a ^:tada:^ b ~:rocket:~ c\n", 2, 1, 1),
        ]
        for (text, emoji, sup, sub) in cases {
            let a = MarkdownAnalyzer.analyze(text)
            XCTAssertEqual(a.emoji.count, emoji, "editor emoji: \(text.debugDescription)")
            XCTAssertEqual(spans(a, .sup), sup, "editor sup: \(text.debugDescription)")
            XCTAssertEqual(spans(a, .sub), sub, "editor sub: \(text.debugDescription)")
            let body = exported(text)
            XCTAssertEqual(a.emoji.filter { body.contains($0.emoji) }.count, emoji, body)
            XCTAssertFalse(body.contains(":tada:") || body.contains(":rocket:") || body.contains(":smile:") || body.contains(":bug:"), body)
            XCTAssertEqual(count("<sup>", in: body), sup, body)
            XCTAssertEqual(count("<sub>", in: body), sub, body)
        }
    }

    /// Superscript and subscript in a definition list's term and in its definition (the first text after `: ` included).
    func testSuperscriptAndSubscriptInADefinitionList() {
        let text = "H~2~O and x^2^\n: Water ~aq~, also x^n^ here.\n: ^First^ word up.\n"
        let a = MarkdownAnalyzer.analyze(text)
        XCTAssertEqual(a.definitionLists.count, 1)
        XCTAssertEqual(a.definitionLists.first?.terms.count, 1)
        XCTAssertEqual(a.definitionLists.first?.definitions.count, 2)
        XCTAssertEqual(spans(a, .sup), 3)
        XCTAssertEqual(spans(a, .sub), 2)
        let body = exported(text)
        XCTAssertTrue(body.contains("<dt>H<sub>2</sub>O and x<sup>2</sup></dt>"), body)
        XCTAssertTrue(body.contains("<dd>Water <sub>aq</sub>, also x<sup>n</sup> here.</dd>"), body)
        XCTAssertTrue(body.contains("<dd><sup>First</sup> word up.</dd>"), body)
        XCTAssertEqual(count("<sup>", in: body), spans(a, .sup))
        XCTAssertEqual(count("<sub>", in: body), spans(a, .sub))
    }

    /// An emoji in a heading with `{#id}`: the title, the contents sidebar, the export's heading, `<title>` and a `[TOC]` show the
    /// emoji; the id is the one written in `{#id}`, never a slug of the shortcode or the emoji.
    func testAnEmojiInAHeadingWithAnExplicitID() {
        let text = "[TOC]\n\n# Party :tada: {#party}\n\nText.\n\n## Launch :rocket:\n"
        let a = MarkdownAnalyzer.analyze(text)
        XCTAssertEqual(a.headings.map(\.plainTitle), ["Party 🎉", "Launch 🚀"])
        XCTAssertEqual(a.headings.first?.id, "party")
        XCTAssertEqual(a.tableOfContents.rows.map(\.title), ["Party 🎉", "Launch 🚀"])
        let prepared = DocumentHTML.prepare(text, options: .init(target: .screen, documentName: "doc.md"))
        XCTAssertEqual(prepared.title, "Party 🎉")
        XCTAssertTrue(prepared.body.contains("<h1 id=\"party\">Party 🎉</h1>"), prepared.body)
        XCTAssertTrue(prepared.body.contains("href=\"#party\""), "the [TOC] links to the explicit id: \(prepared.body)")
        XCTAssertFalse(prepared.body.contains("{#party}") || prepared.body.contains(":tada:") || prepared.body.contains(":rocket:"), prepared.body)
        XCTAssertEqual(count("Party 🎉", in: prepared.body), 2, "in the heading and in the [TOC]: \(prepared.body)")
    }
}

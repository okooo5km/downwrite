import Foundation
import XCTest
@testable import DownwriteCore

/// Spec R20–R23, plan D13: the export's `language-x` class, its `tok-KIND` spans, that stripping them gives today's output,
/// that the sanitiser keeps them as written, and that the export's tokens are the editor's.
final class HighlightExportTests: XCTestCase {
    private func body(_ markdown: String) -> String {
        DocumentHTML.prepare(markdown, options: .init(documentName: "doc.md")).body
    }

    private func stripSpans(_ html: String) -> String {
        html.replacingOccurrences(of: "<span class=\"tok-[a-z]+\">", with: "", options: .regularExpression)
            .replacingOccurrences(of: "</span>", with: "")
    }

    private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">").replacingOccurrences(of: "&amp;", with: "&")
    }

    /// Every fixture case with the info word it is lexed with.
    private func everyCase() throws -> [(word: String, name: String, code: String)] {
        var out: [(String, String, String)] = []
        for language in CodeLanguage.allCases {
            for c in try HighlightFixtures.cases(for: language) {
                out.append((c.infoWord ?? language.rawValue, "\(language.rawValue): \(c.name)", c.code))
            }
        }
        XCTAssertGreaterThan(out.count, 200)
        return out
    }

    /// A fence long enough that no line of `code` closes it.
    private func fence(for code: String) -> String {
        var longest = 0
        for line in code.split(separator: "\n", omittingEmptySubsequences: false) {
            let run = line.drop(while: { $0 == " " }).prefix(while: { $0 == "`" }).count
            longest = max(longest, run)
        }
        return String(repeating: "`", count: max(3, longest + 1))
    }

    // MARK: R20: the class

    func testTheLanguageClassRule() {
        XCTAssertEqual(HighlightMarkup.languageClass("swift"), "swift")
        XCTAssertEqual(HighlightMarkup.languageClass("Swift"), "swift")
        XCTAssertEqual(HighlightMarkup.languageClass("C++"), "c++")
        XCTAssertEqual(HighlightMarkup.languageClass("objective-c"), "objective-c")
        XCTAssertEqual(HighlightMarkup.languageClass("c#"), "c#")
        XCTAssertEqual(HighlightMarkup.languageClass("x.y_z"), "x.y_z")
        XCTAssertEqual(HighlightMarkup.languageClass("zz"), "zz", "an unsupported language still gets its class")
        XCTAssertEqual(HighlightMarkup.languageClass(String(repeating: "a", count: 32)), String(repeating: "a", count: 32))
        XCTAssertNil(HighlightMarkup.languageClass(String(repeating: "a", count: 33)), "too long")
        XCTAssertNil(HighlightMarkup.languageClass(""))
        XCTAssertNil(HighlightMarkup.languageClass("a b"))
        XCTAssertNil(HighlightMarkup.languageClass("<script>"))
        XCTAssertNil(HighlightMarkup.languageClass("a\"b"))
        XCTAssertNil(HighlightMarkup.languageClass("\u{0455}wift"), "a Cyrillic look-alike")
        XCTAssertNil(HighlightMarkup.languageClass("café"))
    }

    func testTheClassInTheExport() {
        XCTAssertEqual(body("```zz\na < b\n```\n"), "<pre><code class=\"language-zz\">a &lt; b\n</code></pre>\n", "unsupported: class, no spans")
        XCTAssertEqual(body("```JSON\n1\n```\n"), "<pre><code class=\"language-json\"><span class=\"tok-number\">1</span>\n</code></pre>\n")
        XCTAssertEqual(body("```<b>\nx\n```\n"), "<pre><code>x\n</code></pre>\n", "a word outside the class alphabet")
        XCTAssertEqual(body("```\nlet x = 1\n```\n"), "<pre><code>let x = 1\n</code></pre>\n", "no word")
        XCTAssertEqual(body("    let x = 1\n"), "<pre><code>let x = 1\n</code></pre>\n", "indented code")
        XCTAssertEqual(body("```swift\n```\n"), "<pre><code class=\"language-swift\"></code></pre>\n", "empty")
        let mermaid = DocumentHTML.prepare("```mermaid\ngraph TD\n```\n", options: .init(documentName: "doc.md"))
        XCTAssertEqual(mermaid.diagrams, ["graph TD"])
        XCTAssertFalse(mermaid.body.contains("language-"), "a diagram is a slot, not code")
        let long = String(repeating: "x", count: Highlighter.maxLength + 1)
        XCTAssertEqual(body("```swift\n\(long)\n```\n"), "<pre><code class=\"language-swift\">\(long)\n</code></pre>\n", "over the cap: no spans")
    }

    // MARK: R21: spans, and the stripped text is today's

    func testStrippingTheTagsGivesTodaysOutputForEveryFixture() throws {
        var withEscapes = 0
        for c in try everyCase() {
            for code in [c.code + "\n", c.code] {
                let markup = HighlightMarkup.code(code, infoWord: c.word)
                XCTAssertEqual(stripSpans(markup), DocumentRenderer.escapeText(code), c.name)
                if markup.contains("&") { withEscapes += 1 }
            }
        }
        XCTAssertGreaterThan(withEscapes, 20, "the corpus has code with `&`, `<` and `>` in and around tokens")
    }

    func testSpansWrapTheTokensExactly() throws {
        for c in try everyCase() {
            let tokens = Highlighter.tokens(c.code, infoWord: c.word)
            XCTAssertEqual(readSpans(HighlightMarkup.code(c.code + "\n", infoWord: c.word)), HighlightFixtures.render(tokens, in: c.code), c.name)
        }
    }

    func testEscapingNeverSplitsAnEntity() {
        let markup = HighlightMarkup.code("a = \"<&>\" // <b> & c\n", infoWord: "js")
        XCTAssertEqual(markup, "a = <span class=\"tok-string\">\"&lt;&amp;&gt;\"</span> <span class=\"tok-comment\">// &lt;b&gt; &amp; c</span>\n")
        XCTAssertEqual(HighlightMarkup.code("x = \"\u{E000}\"\n", infoWord: "py"), "x = <span class=\"tok-string\">\"&#xE000;\"</span>\n",
                       "the sentinel characters are escaped inside a token too")
    }

    // MARK: R22: the sanitiser keeps the markup

    func testTheBodyPassesTheSanitizerUnchanged() throws {
        for c in try everyCase() {
            let html = "<pre><code class=\"language-\(HighlightMarkup.languageClass(c.word)!)\">" + HighlightMarkup.code(c.code + "\n", infoWord: c.word) + "</code></pre>\n"
            let scanned = HTMLSanitizer.scan(html, openDetails: false, allowImageSource: { _ in true }).html
            XCTAssertEqual(scanned, html, c.name)
            let f = fence(for: c.code)
            XCTAssertEqual(body(f + c.word + "\n" + c.code + "\n" + f + "\n"), html, "through the whole export: \(c.name)")
        }
    }

    // MARK: R23: the editor and the export agree

    /// `kind "text"` for every span in `html`, its text unescaped.
    private func readSpans(_ html: String) -> [String] {
        let regex = try! NSRegularExpression(pattern: "<span class=\"tok-([a-z]+)\">(.*?)</span>", options: [.dotMatchesLineSeparators])
        let ns = NSString(string: html)
        return regex.matches(in: html, range: NSRange(location: 0, length: ns.length)).map { m in
            HighlightFixtures.render(TokenKind(name: ns.substring(with: m.range(at: 1)))!, Self.unescape(ns.substring(with: m.range(at: 2))))
        }
    }

    /// The three blocks the editor cannot place (plan "Probe": a tab partly consumed by `>`, by a fence's indentation, by a list
    /// item's content indent) are plain in the export too, with their class; the same code placed normally is coloured.
    func testBlocksTheEditorCannotPlaceArePlainInTheExport() {
        let unplaceable = [
            ">\t```swift\n>\tlet a = 1\n>\t\tlet b\n",
            "  ```swift\n\tlet a = 1\n  ```\n",
            "- a\n\n\t```swift\n\tlet a = 1\n\t```\n",
        ]
        for doc in unplaceable {
            let analysis = MarkdownAnalyzer.analyze(doc)
            XCTAssertEqual(analysis.codeBlocks.count, 1, doc.debugDescription)
            XCTAssertNil(analysis.codeBlocks.first?.lineStarts, "precondition: the editor cannot place \(doc.debugDescription)")
            let html = body(doc)
            XCTAssertTrue(html.contains("<code class=\"language-swift\">"), html)
            XCTAssertFalse(html.contains("<span class=\"tok-"), "\(doc.debugDescription) is plain in the export: \(html)")
        }
        XCTAssertTrue(body("```swift\nlet a = 1\n```\n").contains("<span class=\"tok-keyword\">let</span>"))
        XCTAssertTrue(body("> ```swift\n> let a = 1\n> ```\n").contains("<span class=\"tok-keyword\">let</span>"))
    }

    /// The pieces the editor places, with their document text, in order; and the export's spans split the same way.
    func testTheExportsTokensAreTheEditorsInEveryNesting() throws {
        var placedInContainers = 0
        for c in try everyCase() {
            let f = fence(for: c.code)
            let lines = c.code.split(separator: "\n", omittingEmptySubsequences: false)
            let docs = [
                ("top level", f + c.word + "\n" + c.code + "\n" + f + "\n"),
                ("quote", "> " + f + c.word + "\n" + lines.map { "> " + $0 }.joined(separator: "\n") + "\n> " + f + "\n"),
                ("list item", "- item\n\n  " + f + c.word + "\n" + lines.map { $0.isEmpty ? "" : "  " + $0 }.joined(separator: "\n") + "\n  " + f + "\n"),
            ]
            for (nesting, doc) in docs {
                let analysis = MarkdownAnalyzer.analyze(doc)
                guard let block = analysis.codeBlocks.first, analysis.codeBlocks.count == 1 else {
                    XCTFail("\(c.name), \(nesting): one block"); continue
                }
                guard block.lineStarts != nil else {
                    // A tab the container's prefix partly consumes (plan "Probe"): the editor shows the block plain, and so
                    // does the export (review finding 4).
                    XCTAssertNotEqual(nesting, "top level", c.name)
                    XCTAssertFalse(body(doc).contains("<span class=\"tok-"), "\(c.name), \(nesting): plain in the export too")
                    continue
                }
                if nesting != "top level" { placedInContainers += 1 }
                let units = Array(doc.utf16)
                let highlights = HighlightCache().highlights(for: analysis.codeBlocks)
                let editor = highlights.lines.keys.sorted().flatMap { highlights[line: $0] }.map { t in
                    HighlightFixtures.render(t.kind, String(decoding: units[t.range.location..<NSMaxRange(t.range)], as: UTF16.self))
                }
                let exported = readSpans(body(doc)).flatMap { line -> [String] in
                    // A span over line breaks is one piece per line in the editor.
                    guard let space = line.firstIndex(of: " "), let text = HighlightFixtures.unquote(line[space...].trimmingCharacters(in: .whitespaces)),
                          let kind = TokenKind(name: String(line[..<space])) else { return [line] }
                    return text.split(separator: "\n", omittingEmptySubsequences: true).map { HighlightFixtures.render(kind, String($0)) }
                }
                XCTAssertEqual(editor, exported, "\(c.name), \(nesting)")
            }
        }
        XCTAssertGreaterThan(placedInContainers, 300, "most cases are placed in a quote and a list item")
    }
}

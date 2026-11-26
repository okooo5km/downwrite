import XCTest
import Markdown
@testable import DownwriteCore

/// cmark's inline positions on a paragraph's later lines (`InlinePositions`): every text node and code span must read back its own
/// text from the corrected range, on lazy and indented continuation lines, after backslash hard breaks, with CRLF and in containers.
final class InlinePositionsTests: XCTestCase {
    private func misreadings(_ text: String) -> [String] {
        let source = SourceText(text)
        var bad: [String] = []
        func walk(_ node: Markup) {
            for child in node.children {
                if let t = child as? Text, let r = InlinePositions.range(of: t, in: source) {
                    var read = source.string(r)
                    // cmark's own range of a text before a two-space hard break covers the spaces.
                    if child.indexInParent + 1 < node.childCount, node.child(at: child.indexInParent + 1) is LineBreak {
                        read = String(read.reversed().drop(while: { $0 == " " }).reversed())
                    }
                    if read != t.string { bad.append("\(t.string.debugDescription) read \(read.debugDescription)") }
                }
                // A code span's line break is a space in its code.
                if let c = child as? InlineCode, let r = InlinePositions.range(of: c, in: source),
                   source.string(r).replacingOccurrences(of: "\n", with: " ") != "`\(c.code)`" {
                    bad.append("code \(c.code.debugDescription) read \(source.string(r).debugDescription)")
                }
                walk(child)
            }
        }
        walk(Document(parsing: text))
        return bad
    }

    func testEveryInlineNodeReadsBackItsOwnText() {
        let cases = [
            "a\nb `c`", "foo\n   bar `c`", "a\n\tb `c`", "  foo\n bar `c`",
            "> a\nb `c`", "> a\n>    b `c`", ">  a\n> b `c`", "> a\n   b `c`", "> > a\n> b `c`", "> > a\n>   b `c`",
            "- a\nb `c`", "- a\n b `c`", "- a\n      b `c`", "> - a\n> b `c`", "> - a\n>   b `c`", "- > a\n  >  b `c`",
            "1. a\n   b `c`\n2. c\n d `e`",
            "a\\\nb `c`", "a\\\r\nb `c` d", "> a\\\n> b `c`", "> a\\\nb `c`", "x\n> a\\\n>  b\\\n  c `d`", "é\\\nb `c`",
            "- a\n  b\\\n  c `d` e", "a  \n  b `c`", "a\r\nb `c`", "日本\n  語 `c` x",
            // After a backslash hard break cmark's line numbers fall one short for the rest of the paragraph.
            "a\\\nb\nc `d`\ne `f`", "a\\\nb\\\nc\nd `e`", "> a\\\n> b\n> c `d`",
            // Inline nodes that run over a line break, and what follows them.
            "x~2\n[^1]c~ `d`", "*a\nb* `c`", "[a\nb](u) `c`", "`a\nb` c `d`",
            // Tables, also one that cmark starts on the (indented) text line above its header.
            "| a `b` |\n| - |\n| `x` y |", "> | a |\n> | - |\n> | `x` |", "  _ x\n| a `b` |\n| --- |\n| _H `c` |\n| d |",
            "x\n| `a` | b |\n| --- | --- |\n| c | `d` |",
        ]
        for text in cases { XCTAssertEqual(misreadings(text), [], text.debugDescription) }
    }

    func testAMultiLineNodeEndsWhereItEnds() {
        let text = "x~2\nab~ y"
        let source = SourceText(text)
        let strike = Document(parsing: text).child(at: 0)!.child(at: 1)!
        XCTAssertTrue(strike is Strikethrough)
        XCTAssertEqual(InlinePositions.range(of: strike, in: source).map { source.string($0) }, "~2\nab~")
    }

    func testTheEditorDrawsALazyLinesSyntaxWhereItIs() {
        // Before the correction the emphasis on the lazy line was drawn two characters early (`* x` instead of `*b*`).
        let text = "> a\n*b* x^2^"
        let a = MarkdownAnalyzer.analyze(text)
        let ns = NSString(string: text)
        XCTAssertEqual(a.spans.filter { $0.flags == .italic }.map { ns.substring(with: $0.range) }, ["*b*"])
        XCTAssertEqual(a.spans.filter { $0.flags == .sup }.map { ns.substring(with: $0.range) }, ["^2^"])
    }
}

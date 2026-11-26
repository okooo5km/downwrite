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
                    // cmark-gfm unescapes `\|` in a table cell before parsing it, so the text has `|` where the source has `\|`.
                    var read = source.string(r).replacingOccurrences(of: "\\|", with: "|")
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
            // List indentation is counted in columns with tab stops of 4, as cmark counts it (review finding 1).
            "- a\n\n\t*b* c\n\t*d* `e`", "1. a\n\n\tb\n\t*c* `d`", "- a\n\t*b* `c`", "* item one\n\n\tsecond para with *em*\n\tand **strong** `x`",
            "> - a\n>\n>\tb\n>\t`c` d", "- a\n  - b\n\n\t\tc\n\t\t`d` e", "  - a\n\n\t b\n\t `c` d",
            // A task item's content column is the item's, not where its paragraph starts after the checkbox (finding 2).
            "- [ ] a *x*\n\n  para *y*\n  line `z`", "- [ ] buy *milk*\n  and `eggs`", "- [x] a\n  `b`", "- [ ] ab\n  `c` x",
            "- a\n- [ ] b\n  c `d`", "1. [ ] a\n   b `c`", "> - [ ] a\n>   b `c`",
            // A backslash at the end of a line inside a code span or raw HTML is not a hard break (finding 4).
            "`a\\\nb` *c*\n`d`", "x `a\\\nb`\n`d`\n`e`", "<a href=\"x\\\ny\">t</a>\n`d`\n`e`", "a\\\n`b\\\nc` d\\\ne `f`",
            // An escaped pipe in a table cell (finding 7).
            "| p\\|q `r` |\n| - |", "| a | b\\|c `r` s |\n| --- | --- |\n| x\\|\\|y `z` | `w` |",
            // ...counted in UTF-8 before the column is converted, also after a character of more than one byte (fourth pass P3-3).
            "| p\\|水 `r` |\n| - |", "| p\\|éé*a* |\n| - |", "| p\\|😀 `r` |\n| - |", "| a | 日\\|本\\|語 `z` |\n| --- | --- |",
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

    func testTheEditorDrawsALazyLinesSuperscriptWhereItIs() {
        // cmark measures the lazy line's columns from the quote's content column, two characters early. The superscript goes
        // through `InlinePositions`; ordinary styling (the italic) keeps cmark's own positions in this change.
        let text = "> a\n*b* x^2^"
        let a = MarkdownAnalyzer.analyze(text)
        let ns = NSString(string: text)
        XCTAssertEqual(a.spans.filter { $0.flags == .sup }.map { ns.substring(with: $0.range) }, ["^2^"])
    }
}

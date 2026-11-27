import XCTest
import Markdown
@testable import DownwriteCore

/// Text right above a table's header row, in the same paragraph (`intro\n| a |\n| - |`). cmark-gfm splits it off into a paragraph with
/// no position and places that paragraph's inline nodes from the first line of the whole text; `TableTails.splitAboveHeaders` parses
/// with a blank line before the header instead, when that reads the same. Each case checks the records on the right characters, the
/// table's lines, and that the export reads it as the editor does. okooo5km(十里)
final class TextAboveTableTests: XCTestCase {
    /// The range of the `n`-th occurrence of `s` in `text`.
    private func find(_ s: String, in text: String, _ n: Int = 0) -> NSRange {
        let ns = text as NSString
        var from = 0
        var r = NSRange(location: NSNotFound, length: 0)
        for _ in 0...n {
            r = ns.range(of: s, range: NSRange(location: from, length: ns.length - from))
            precondition(r.location != NSNotFound, "\(s) not in \(text)")
            from = NSMaxRange(r)
        }
        return r
    }

    private func assertSpan(_ a: MarkdownAnalysis, _ text: String, _ s: String, _ flag: StyleFlags, _ n: Int = 0, file: StaticString = #filePath, line: UInt = #line) {
        let r = find(s, in: text, n)
        XCTAssertTrue(a.spans.contains { $0.range == r && $0.flags.contains(flag) }, "no \(flag) span on \(s.debugDescription) \(r) in \(text.debugDescription): \(a.spans.filter { $0.flags.contains(flag) })", file: file, line: line)
    }

    /// No span of `flag` touches the lines `lines`.
    private func assertNoSpan(_ a: MarkdownAnalysis, onLines lines: ClosedRange<Int>, _ flag: StyleFlags, file: StaticString = #filePath, line: UInt = #line) {
        let from = a.lines[lines.lowerBound].range.location, to = NSMaxRange(a.lines[lines.upperBound].range)
        let bad = a.spans.filter { $0.flags.contains(flag) && $0.range.location < to && NSMaxRange($0.range) > from }
        XCTAssertTrue(bad.isEmpty, "\(flag) spans on lines \(lines): \(bad)", file: file, line: line)
    }

    private func kinds(_ a: MarkdownAnalysis) -> [LineKind] { a.lines.map(\.kind) }

    func testTheTitleIsNotStyledAndTheTableStartsAtItsHeader() {
        let t = "Title line\n\nSome **bold** intro\nsecond `code` line\n| a | b |\n| - | - |\n| 1 | 2 |\n"
        let a = MarkdownAnalyzer.analyze(t)
        assertSpan(a, t, "**bold**", .bold)
        assertSpan(a, t, "`code`", .code)
        assertNoSpan(a, onLines: 0...1, .code)
        XCTAssertEqual(Array(kinds(a)[2...6]), [.body, .body, .tableHeader, .tableDelimiter, .tableRow])
        XCTAssertEqual(a.tables.first?.firstLine, 4)
        XCTAssertNotNil(a.tables.first?.model, "a top-level table under text is a grid")
    }

    func testTheShrunkFuzzDocuments() {
        let one = "\nx\n\n!\n|<t>\na\n:-"
        let a = MarkdownAnalyzer.analyze(one)
        assertSpan(a, one, "<t>", .html)
        XCTAssertFalse(a.spans.contains { $0.range.location == 0 }, "nothing on the empty first line: \(a.spans)")
        XCTAssertEqual(kinds(a)[5], .tableHeader)
        let two = "\nx\n\n]\n-<e>\na||\n\t-|-"
        let b = MarkdownAnalyzer.analyze(two)
        assertSpan(b, two, "<e>", .html)
        XCTAssertFalse(b.spans.contains { $0.range.location == 0 }, "\(b.spans)")
    }

    func testEveryContainer() {
        let quote = "Intro.\n\n> Some `c` intro\n> | a |\n> | - |\n"
        assertSpan(MarkdownAnalyzer.analyze(quote), quote, "`c`", .code)
        let item = "- Some **b** intro\n  | a |\n  | - |\n"
        assertSpan(MarkdownAnalyzer.analyze(item), item, "**b**", .bold)
        let nested = "> - Some **b**\n>   *i* too\n>   | a |\n>   | - |\n"
        let n = MarkdownAnalyzer.analyze(nested)
        assertSpan(n, nested, "**b**", .bold)
        assertSpan(n, nested, "*i*", .italic)
        let callout = "> [!NOTE] Title\n> **b** text\n> | a |\n> | - |\n"
        let c = MarkdownAnalyzer.analyze(callout)
        XCTAssertEqual(c.callouts.count, 1)
        XCTAssertEqual(c.callouts.first?.titleRange, find("Title", in: callout))
        assertSpan(c, callout, "**b**", .bold)
        let bare = "> [!NOTE]\n> | a | b |\n> |---|---|\n> | 1 | 2 |\n"
        XCTAssertEqual(MarkdownAnalyzer.analyze(bare).callouts.count, 1, "a callout whose body is a table")
        let note = "A[^1].\n\n[^1]: Some **b** note\n    | a |\n    | - |\n"
        let f = MarkdownAnalyzer.analyze(note)
        assertSpan(f, note, "**b**", .bold)
        XCTAssertEqual(f.footnotes.notes.count, 1)
        let dl = "Term\n: def `x`\n| a |\n| - |\n"
        let d = MarkdownAnalyzer.analyze(dl)
        XCTAssertEqual(d.definitionLists.count, 1)
        assertSpan(d, dl, "`x`", .code)
    }

    /// Spans, markers and links of `text` when a table follows it straight away are exactly those of `text` alone. (Not for the later
    /// lines where cmark's own columns are off in any paragraph, table or not: after a backslash hard break, a lazy line, a line
    /// indented less than the first; `InlinePositions` corrects those only for sub/superscripts, CLAUDE.md *Sub/superscripts*.)
    private func assertSameAsAlone(_ text: String, prefix: String = "", file: StaticString = #filePath, line: UInt = #line) {
        let alone = MarkdownAnalyzer.analyze(text)
        let joined = MarkdownAnalyzer.analyze(text + "\n\(prefix)| a |\n\(prefix)| - |\n")
        XCTAssertEqual(joined.tables.count, 1, text.debugDescription, file: file, line: line)
        let end = alone.length
        // (A quote's or list's own spans run over its whole lines, the table's too: compared without them.)
        let inline: (FormatSpan) -> Bool = { !$0.flags.contains(.table) && !$0.flags.contains(.quote) && !$0.flags.contains(.dim) }
        XCTAssertEqual(joined.spans.filter { NSMaxRange($0.range) <= end && inline($0) }, alone.spans.filter(inline), text.debugDescription, file: file, line: line)
        XCTAssertEqual(joined.markers.filter { NSMaxRange($0.range) <= end }.map(\.range), alone.markers.map(\.range), text.debugDescription, file: file, line: line)
        XCTAssertEqual(joined.links.filter { NSMaxRange($0.range) <= end }, alone.links, text.debugDescription, file: file, line: line)
        XCTAssertFalse(alone.spans.isEmpty, text.debugDescription, file: file, line: line)
    }

    func testBreaksIndentationAndNonASCIIText() {
        assertSameAsAlone("one *a*  \ntwo **b**\nthree `c`")
        assertSameAsAlone("- item *a*\n  next `c`", prefix: "  ")
        assertSameAsAlone("> q *a*\n> next `c` **b**", prefix: "> ")
        assertSameAsAlone("> - q *a*\n>   next `c`", prefix: ">   ")
        assertSameAsAlone("Héllo *wörld* 😀 `ç`\nnext 𝔸 **ü** [l](u)")
        let wide = "Héllo *wörld* 😀 `ç`\nnext 𝔸 **ü**\n| a |\n| - |\n"
        let w = MarkdownAnalyzer.analyze(wide)
        assertSpan(w, wide, "*wörld*", .italic)
        assertSpan(w, wide, "`ç`", .code)
        assertSpan(w, wide, "**ü**", .bold)
    }

    func testPipelessTablesAndOtherRecords() {
        let pipeless = "Some **b**\na\n:-\n"
        let p = MarkdownAnalyzer.analyze(pipeless)
        assertSpan(p, pipeless, "**b**", .bold)
        XCTAssertEqual(kinds(p), [.body, .tableHeader, .tableDelimiter, .body])
        let emoji = "Hi :tada: x\n| a |\n| - |\n"
        XCTAssertEqual(MarkdownAnalyzer.analyze(emoji).emoji.map(\.range), [find(":tada:", in: emoji)])
        let ref = "Text[^1] x\n| a |\n| - |\n\n[^1]: n\n"
        XCTAssertEqual(MarkdownAnalyzer.analyze(ref).footnotes.references.map(\.range), [find("[^1]", in: ref)])
        let math = "Price $x$ here\n| a |\n| - |\n"
        XCTAssertEqual(MarkdownAnalyzer.analyze(math).math.map(\.range), [find("$x$", in: math)])
        let sup = "x^2^ y and H~2~O\n| a |\n| - |\n"
        let s = MarkdownAnalyzer.analyze(sup)
        assertSpan(s, sup, "^2^", .sup)
        assertSpan(s, sup, "~2~", .sub)
        let link = "See [docs](https://e.com) and <b>x</b>\n| a |\n| - |\n"
        let l = MarkdownAnalyzer.analyze(link)
        XCTAssertEqual(l.links.map(\.range), [find("[docs](https://e.com)", in: link)])
        assertSpan(l, link, "x", .bold)
    }

    /// Where a blank line before the header would read differently, the split is refused and the text stays plain (no records, not
    /// records somewhere else).
    func testARefusedSplitLeavesTheTextPlain() {
        for t in ["- x **b**\n| a |\n  | - |\n",                  // a lazy header in a list item: the blank line would end the list
                  "[r]: /u\ntext **b**\n| a |\n| - |\n",          // a reference definition cmark never resolves in split-off text
                  "a `x\\|y` **b**\n| a |\n| - |\n"] {             // `\|` in a code span, which cmark unescapes there
            let a = MarkdownAnalyzer.analyze(t)
            let parsed = TableTails.parse(t, options: [.disableSmartOpts])
            XCTAssertTrue(parsed.split.isEmpty, t.debugDescription)
            XCTAssertFalse(a.spans.contains { $0.flags.contains(.bold) }, "\(t.debugDescription): \(a.spans)")
        }
    }

    /// The split changes nothing but positions: the tree without positions is cmark's own, and the export is what it was for every
    /// case except a list item, which cmark keeps tight (the inserted line separates nothing).
    func testTheExportReadsTheSameDocument() {
        let docs = ["Title line\n\nSome **bold** intro\nsecond `code` line\n| a | b |\n| - | - |\n| 1 | 2 |\n",
                    "- Some **b** intro\n  | a |\n  | - |\n- two\n", "> [!NOTE] Title\n> **b** text\n> | a |\n> | - |\n",
                    "Hi :tada: x^2^\n| a |\n| - |\n", "Text[^1] x\n| a |\n| - |\n\n[^1]: n\n", "Price $x$ here\n| a |\n| - |\n"]
        for t in docs {
            let plain = Document(parsing: t, options: [.disableSmartOpts]).debugDescription()
            XCTAssertEqual(TableTails.parse(t, options: [.disableSmartOpts]).document.debugDescription(), plain, t.debugDescription)
        }
        let item = DocumentHTML.prepare(docs[1], options: .init(documentName: "t.md")).body
        XCTAssertTrue(item.contains("<li>Some <strong>b</strong> intro"), "a tight item: \(item)")
        let loose = DocumentHTML.prepare("- a\n\n  text\n  | t |\n  | - |\n", options: .init(documentName: "t.md")).body
        XCTAssertTrue(loose.contains("<p>a</p>"), "a blank line between two blocks of an item still makes it loose: \(loose)")
        let emoji = DocumentHTML.prepare(docs[3], options: .init(documentName: "t.md")).body
        XCTAssertTrue(emoji.contains("🎉") && emoji.contains("<sup>2</sup>"), emoji)
        let ref = DocumentHTML.prepare(docs[4], options: .init(documentName: "t.md")).body
        XCTAssertTrue(ref.contains("footnote-ref"), ref)
        let math = DocumentHTML.prepare(docs[5], options: .init(documentName: "t.md")).body
        XCTAssertTrue(math.contains("\u{E000}M1\u{E001}"), "the formula is a slot: \(math)")
    }

    /// Every record sits on characters of the syntax it is for, and inside the block it came from (between two consecutive top-level
    /// blocks cmark starts), over every corpus and generated table-heavy documents. Records placed from the top of the text break both.
    func testEveryRecordIsOnItsOwnSyntaxInItsOwnBlock() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures")
        let corpora = ["callouts.md", "data-tables.md", "definition-lists.md", "emoji.md", "export-demo.md", "fold-demo.md",
                       "highlight-demo.md", "math.md", "supsub.md", "front-matter.txt"]
        var docs = try corpora.map { try String(contentsOf: root.appendingPathComponent($0), encoding: .utf8) }
        // Generated: tables of every shape, text right above them in every container, and other blocks, joined by a line break or a
        // blank line (so text runs straight into the table under it, lazily too).
        let blocks = ["| a | b |\n| --- | --- |\n| 1 | 2 |", "a | b\n--- | ---\n1 | 2", "a\n:---\nb", "intro\n| a |\n| - |\n| 1 |",
                      "| a |\n| - |\n| 1 |\ntail text", "> | a |\n> | - |\n> | 1 |", "- | a |\n  | - |\n  | 1 |",
                      "| :tada: | **b** |\n|:-:|--:|\n| <b>x</b> | ~~s~~ |", "Text with `code` and **bold**\nsecond *line* [l](u)\n| a |\n| - |",
                      "> [!NOTE] Title\n> **b** `c`\n> | a |\n> | - |", "- Some **b** intro\n  | a |\n  | - |", "Term\n: def `x`\n| a |\n| - |",
                      "Plain *paragraph* with `code`.", "> quote **b**\ncontinued lazily", "- item\n- item `two`", "# Heading *h*", "    code",
                      "<div>\nx\n</div>", "Para\n    still para", "  two-space para", "[^1]: note **n**", "Text[^1] and `c`."]
        var seed: UInt64 = 77
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for _ in 0..<200 {
            var t = ""
            for i in 0..<(6 + next(10)) { t += (i == 0 ? "" : (next(3) == 0 ? "\n" : "\n\n")) + blocks[next(blocks.count)] }
            docs.append(t + "\n")
        }
        for (index, t) in docs.enumerated() {
            // (The corpora hold the later-line cases where cmark's columns are known to be off, `supsub.md`'s `sup-lazy-line` and its
            // neighbours: the syntax checks run on the generated documents, the block check on all.)
            let generated = index >= corpora.count
            // (and on the first line of a top-level block only: a later line of a paragraph can carry cmark's known column errors, the
            // same with or without a table; records placed from the top of the text land on the first lines.)
            func firstLine(_ r: NSRange) -> Bool { generated && parts.blockStarts[a.lineIndex(at: r.location)] }
            let parts = MarkdownAnalyzer.analyzeParts(t)
            let a = parts.analysis
            let u = Array(t.utf16)
            func text(_ r: NSRange) -> String { String(decoding: u[r.location..<NSMaxRange(r)], as: UTF16.self) }
            // Blocks: from each line where a walked top-level block starts to the next one.
            var starts = [0] + parts.blockStarts.indices.filter { parts.blockStarts[$0] }
            starts.append(a.lines.count)
            func block(_ offset: Int) -> Int { var i = 0; let l = a.lineIndex(at: offset); while i + 1 < starts.count, starts[i + 1] <= l { i += 1 }; return i }
            for s in a.spans where s.range.length > 0 {
                XCTAssertLessThanOrEqual(NSMaxRange(s.range), u.count)
                guard NSMaxRange(s.range) <= u.count else { continue }
                if firstLine(s.range), s.flags.contains(.code), !s.flags.contains(.codeBlock), !s.flags.contains(.table) {
                    let x = text(s.range)
                    XCTAssertTrue(x.hasPrefix("`") && x.hasSuffix("`"), "code span on \(x.debugDescription) in \(t.prefix(200).debugDescription)")
                }
                if firstLine(s.range), s.flags.contains(.bold), !s.flags.contains(.table) {
                    let x = text(s.range)
                    XCTAssertTrue(x.hasPrefix("**") || x.hasPrefix("__") || (s.range.location > 0 && u[s.range.location - 1] == 62), "bold on \(x.debugDescription) in \(t.prefix(200).debugDescription)")
                }
                if !s.flags.contains(.frontMatter), !s.flags.contains(.footnote), !s.flags.contains(.math) {
                    XCTAssertEqual(block(s.range.location), block(NSMaxRange(s.range) - 1), "span \(s) \(text(s.range).debugDescription) crosses blocks in \(t.prefix(200).debugDescription)")
                }
            }
            for l in a.links where l.range.length > 0 && NSMaxRange(l.range) <= u.count {
                let first = u[l.range.location]
                if firstLine(l.range) { XCTAssertTrue(first == 91 || first == 60 || (first >= 65 && first <= 122), "link on \(text(l.range).debugDescription)") }
                XCTAssertEqual(block(l.range.location), block(NSMaxRange(l.range) - 1), "link crosses blocks: \(text(l.range).debugDescription)")
            }
        }
    }
}

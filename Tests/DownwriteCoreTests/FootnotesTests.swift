import XCTest
@testable import DownwriteCore

/// The footnote resolver and what the analyzer makes of it (footnotes spec R1 to R6, R11): definitions, continuation, references,
/// numbering, the table's lookups, the mapping of a note's own analysis back into the document, and an oracle over random documents.
/// The export's HTML is in `DocumentHTMLTests`.
final class FootnotesTests: XCTestCase {
    private func ns(_ s: String, _ r: NSRange) -> String { NSString(string: s).substring(with: r) }
    private func table(_ s: String) -> FootnoteTable { MarkdownAnalyzer.analyze(s).footnotes }
    private func footnoteStyled(_ a: MarkdownAnalysis) -> Bool {
        a.spans.contains { $0.flags.contains(.footnote) } || a.markers.contains { $0.flags.contains(.footnote) }
    }

    // MARK: Behaviour details (one test per row of the spec's table)

    func testOneNote() {
        let s = "A[^1].\n\n[^1]: Note."
        let a = MarkdownAnalyzer.analyze(s)
        let t = a.footnotes
        XCTAssertEqual(t.notes.count, 1)
        let note = t.notes[0]
        XCTAssertEqual(note.number, 1)
        XCTAssertEqual(note.label, "1")
        XCTAssertEqual(ns(s, note.tokenRange), "[^1]:")
        XCTAssertEqual(ns(s, note.labelRange), "1")
        XCTAssertEqual(ns(s, note.bodyRange), "Note.")
        XCTAssertEqual(ns(s, note.firstLineRange), "[^1]: Note.")
        XCTAssertEqual(ns(s, note.range), "[^1]: Note.")
        XCTAssertEqual(note.markdown, "Note.")
        XCTAssertEqual(t.references.count, 1)
        XCTAssertEqual(ns(s, t.references[0].range), "[^1]")
        XCTAssertEqual(ns(s, t.references[0].labelRange), "1")
        XCTAssertEqual(t.references[0].number, 1)
        XCTAssertEqual(t.references[0].occurrence, 1)
        XCTAssertEqual(note.references, [0])
        XCTAssertEqual(note.firstReference, 0)
        XCTAssertEqual(t.numberForKey, ["1": 1])

        // Editor: the reference hides unless the selection touches it; the token hides unless the selection is on its line.
        let refMarker = a.markers.firstIndex { ns(s, $0.range) == "[^1]" }!
        let tokenMarker = a.markers.firstIndex { ns(s, $0.range) == "[^1]:" }!
        XCTAssertEqual(a.markers[refMarker].flags, [.footnote, .marker])
        XCTAssertEqual(a.markers[tokenMarker].flags, [.footnote, .marker])
        let caretAtEnd = NSRange(location: (s as NSString).length, length: 0)
        XCTAssertTrue(a.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)).contains(refMarker))
        XCTAssertFalse(a.hiddenMarkerIndices(selection: NSRange(location: 1, length: 0)).contains(refMarker), "a caret right before `[` reveals it")
        XCTAssertFalse(a.hiddenMarkerIndices(selection: NSRange(location: 5, length: 0)).contains(refMarker), "and right after `]`")
        XCTAssertTrue(a.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)).contains(tokenMarker))
        XCTAssertFalse(a.hiddenMarkerIndices(selection: caretAtEnd).contains(tokenMarker))
    }

    func testNumberingFollowsTheFirstReference() {
        let s = "A[^x] B[^y] C[^x]\n\n[^y]: Y\n[^x]: X"
        let t = table(s)
        XCTAssertEqual(t.notes.map(\.label), ["x", "y"])
        XCTAssertEqual(t.notes.map(\.number), [1, 2])
        XCTAssertEqual(t.references.map(\.number), [1, 2, 1])
        XCTAssertEqual(t.references.map(\.occurrence), [1, 1, 2])
        XCTAssertEqual(t.notes[0].references, [0, 2])
        XCTAssertEqual(t.notes.map(\.markdown), ["X", "Y"])
        XCTAssertEqual(t.notes[1].firstLine, 2)
        XCTAssertEqual(t.notes[0].firstLine, 3, "consecutive definitions: the second interrupts the first")
    }

    func testAnUnresolvedReferenceIsPlainText() {
        let a = MarkdownAnalyzer.analyze("A[^nope]")
        XCTAssertEqual(a.footnotes, .empty)
        XCTAssertFalse(footnoteStyled(a))
        let b = MarkdownAnalyzer.analyze("A[^nope] B[^1]\n\n[^1]: one\n")
        XCTAssertEqual(b.footnotes.references.count, 1)
        XCTAssertFalse(b.markers.contains { ns("A[^nope] B[^1]\n\n[^1]: one\n", $0.range) == "[^nope]" })
    }

    func testLabelsMatchIgnoringCaseUnicodeToo() {
        XCTAssertEqual(table("A[^N].\n\n[^n]: lower").references.count, 1)
        XCTAssertEqual(table("A[^ÜNÏ].\n\n[^ünï]: x").references.count, 1)
        XCTAssertEqual(table("A[^Σοφία].\n\n[^ΣΟΦΊΑ]: x").references.count, 1)
        XCTAssertEqual(table("A[^日本].\n\n[^日本]: x").notes.first?.label, "日本")
        XCTAssertEqual(Footnotes.key("ABC"), Footnotes.key("abc"))
        XCTAssertNotEqual(Footnotes.key("a"), Footnotes.key("b"))
    }

    func testCodeIsNeverAReferenceOrADefinition() {
        let a = MarkdownAnalyzer.analyze("`[^1]` and\n\n```\n[^1]: x\n```\n\n    [^1]: indented code\n")
        XCTAssertEqual(a.footnotes, .empty)
        XCTAssertFalse(footnoteStyled(a))
        XCTAssertEqual(a.codeBlocks.map(\.text), ["[^1]: x", "[^1]: indented code"])
        let b = MarkdownAnalyzer.analyze("A[^1] `[^1]`\n\n[^1]: n\n")
        XCTAssertEqual(b.footnotes.references.count, 1, "only the one outside the code span")
    }

    func testANoteWithTwoParagraphsAndAList() {
        let s = "[^1]: First *para*\n\n    Second para\n\n    - item\n\nA[^1]"
        let a = MarkdownAnalyzer.analyze(s)
        let note = a.footnotes.notes[0]
        XCTAssertEqual(note.markdown, "First *para*\n\nSecond para\n\n- item")
        XCTAssertEqual(note.firstLine, 0)
        XCTAssertEqual(note.lastLine, 4)
        XCTAssertEqual(ns(s, note.bodyRange), "First *para*\n\n    Second para\n\n    - item")
        // The note's own analysis, in the document's coordinates: emphasis, a list item, and no code card for the indented lines.
        XCTAssertTrue(a.spans.contains { $0.flags.contains(.italic) && ns(s, $0.range) == "*para*" })
        XCTAssertEqual(a.markers.filter { ns(s, $0.range) == "*" }.count, 2)
        XCTAssertTrue(a.spans.contains { $0.flags.contains(.listMarker) && $0.range.location == 41 && ns(s, $0.range) == "-" })
        XCTAssertFalse(a.spans.contains { $0.flags.contains(.codeBlock) })
        XCTAssertEqual(a.lines[2].kind, .body)
        XCTAssertEqual(a.lines[4].listDepth, 1)
        XCTAssertEqual(a.lines[4].listPrefixLength, 6, "four columns of continuation, then `- `")
        XCTAssertEqual(a.lines[6].kind, .body)
        XCTAssertEqual(a.footnotes.plainText(of: note), "First para\n\nSecond para\n\nitem")
    }

    func testALazyLineBelongsToTheNote() {
        let s = "A[^1]\n\n[^1]: a\nlazy line\n"
        let note = table(s).notes[0]
        XCTAssertEqual(note.markdown, "a\nlazy line")
        XCTAssertEqual(ns(s, note.range), "[^1]: a\nlazy line")
    }

    func testAHeadingEndsTheNote() {
        let s = "A[^1]\n\n[^1]: a\n# H\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.footnotes.notes[0].markdown, "a")
        XCTAssertEqual(a.footnotes.notes[0].lastLine, 2)
        XCTAssertEqual(a.lines[3].kind, .heading(1))
        XCTAssertEqual(a.headings.map(\.title), ["H"])
    }

    func testADefinitionInAQuoteOrListIsNot() {
        for s in ["A[^1]\n\n> [^1]: q\n", "A[^1]\n\n- [^1]: l\n", "A[^1]\n\n- a\n\n  [^1]: in item\n", "A[^1]\n\n1. [^1]: o\n"] {
            let a = MarkdownAnalyzer.analyze(s)
            XCTAssertEqual(a.footnotes, .empty, s.debugDescription)
            XCTAssertFalse(footnoteStyled(a), s.debugDescription)
            XCTAssertTrue(a.links.isEmpty, "never a link reference definition either: \(s.debugDescription)")
        }
        // With a top-level definition as well, the reference resolves to it and the nested line stays text.
        let s = "A[^1]\n\n> [^1]: q\n\n[^1]: top\n"
        let t = table(s)
        XCTAssertEqual(t.notes.map(\.markdown), ["top"])
        XCTAssertEqual(t.references.count, 1)
    }

    func testADuplicateDefinitionIsDimmedAndNotANote() {
        let s = "A[^1]\n\n[^1]: a\n[^1]: b"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.footnotes.notes.map(\.markdown), ["a"])
        XCTAssertEqual(a.footnotes.duplicateDefinitions.map(\.markdown), ["b"])
        XCTAssertTrue(a.spans.contains { $0.flags == [.footnote, .dim] && $0.range == a.footnotes.duplicateDefinitions[0].tokenRange })
        XCTAssertFalse(a.markers.contains { $0.range == a.footnotes.duplicateDefinitions[0].tokenRange })
    }

    func testAnUnusedDefinitionIsDimmed() {
        let s = "[^u]: never used"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertTrue(a.footnotes.notes.isEmpty)
        XCTAssertEqual(a.footnotes.unusedDefinitions.map(\.label), ["u"])
        XCTAssertEqual(a.spans.filter { $0.flags.contains(.footnote) }.map { ns(s, $0.range) }, ["[^u]:"])
        // Referenced only from its own body, or only from another unused definition: unused as well.
        XCTAssertEqual(table("[^a]: see [^a]\n").unusedDefinitions.count, 1)
        let chain = table("[^a]: see [^b]\n[^b]: b\n")
        XCTAssertTrue(chain.notes.isEmpty)
        XCTAssertEqual(chain.unusedDefinitions.map(\.label), ["a", "b"])
        XCTAssertTrue(chain.references.isEmpty)
    }

    func testALinkIsALink() {
        let a = MarkdownAnalyzer.analyze("[^1](https://x)\n\n[^1]: n\n")
        XCTAssertTrue(a.footnotes.references.isEmpty)
        XCTAssertEqual(a.links.map(\.destination), ["https://x"])
        XCTAssertTrue(table("[a [^1] b](u) ![[^1]](i.png) <https://e.com/[^1]>\n\n[^1]: n\n").references.isEmpty, "link text, alt text and autolinks")
    }

    func testAHeadingNamedLikeAFootnoteIdKeepsItsEditorTitle() {
        let a = MarkdownAnalyzer.analyze("# fn 1\n\nA[^1]\n\n[^1]: n\n")
        XCTAssertEqual(a.headings.map(\.title), ["fn 1"])
        XCTAssertEqual(HeadingAnchor.unique(a.headings.map { HeadingAnchor.slug($0.title) }), ["fn-1"], "the editor's own ids are unchanged")
        XCTAssertEqual(a.footnotes.reservedIDs, ["fn-1", "fnref-1"])
        XCTAssertEqual(table("a[^1] b[^1] c[^1]\n\n[^1]: n\n").reservedIDs, ["fn-1", "fnref-1", "fnref-1-2", "fnref-1-3"])
    }

    // MARK: R2: continuation

    func testIndentedContinuationAfterBlankLines() {
        let s = "A[^1]\n\n[^1]: a\n\n    b\n\n\n    c\n\nafter\n"
        let a = MarkdownAnalyzer.analyze(s)
        let note = a.footnotes.notes[0]
        XCTAssertEqual(note.markdown, "a\n\nb\n\n\nc")
        XCTAssertEqual(note.lastLine, 7)
        XCTAssertFalse(a.spans.contains { $0.flags.contains(.codeBlock) })
        XCTAssertTrue((2...7).allSatisfy { a.lines[$0].kind == .body })
    }

    func testABlankLineThenUnindentedTextEndsIt() {
        let s = "A[^1]\n\n[^1]: a\n\nnot part\n"
        let note = table(s).notes[0]
        XCTAssertEqual(note.markdown, "a")
        XCTAssertEqual(note.lastLine, 2)
    }

    func testATabCountsAsFourColumns() {
        XCTAssertEqual(table("A[^1]\n\n[^1]: a\n\n\tb\n  \tc\n").notes[0].markdown, "a\n\nb\nc")
        XCTAssertEqual(table("A[^1]\n\n[^1]: a\n\n      deeper\n").notes[0].markdown, "a\n\n  deeper", "only four columns are removed")
    }

    func testLazyLinesAfterAnIndentedParagraph() {
        let s = "A[^1]\n\n[^1]: a\n\n    b\nlazy\n\n    c\n\npara\n"
        let note = table(s).notes[0]
        XCTAssertEqual(note.markdown, "a\n\nb\nlazy\n\nc")
        // After indented code inside the note, an unindented line is not lazy: it is not a paragraph's continuation.
        let code = table("A[^1]\n\n[^1]: a\n\n        code\nnot lazy\n").notes[0]
        XCTAssertEqual(code.markdown, "a\n\n    code")
    }

    func testEachBlockStarterEndsIt() {
        for (starter, kind) in [("# H", LineKind.heading(1)), ("***", .hr), ("---", .hr), ("```", .fence), ("> q", .body), ("- item", .body),
                                ("<div>", .html), ("1. one", .body)] {
            let s = "A[^1]\n\n[^1]: a\n\(starter)\n"
            let a = MarkdownAnalyzer.analyze(s)
            XCTAssertEqual(a.footnotes.notes.first?.markdown, "a", starter)
            XCTAssertEqual(a.footnotes.notes.first?.lastLine, 2, starter)
            XCTAssertEqual(a.lines[3].kind, kind, starter)
        }
        let quoted = MarkdownAnalyzer.analyze("A[^1]\n\n[^1]: a\n> q\n")
        XCTAssertEqual(quoted.lines[3].quoteDepth, 1)
        // Another definition ends it too.
        XCTAssertEqual(table("A[^1][^2]\n\n[^1]: a\n[^2]: b\n").notes.map(\.markdown), ["a", "b"])
        // A list item that cannot interrupt a paragraph (`2.`) is a lazy line, as in GFM.
        XCTAssertEqual(table("A[^1]\n\n[^1]: a\n2. b\n").notes[0].markdown, "a\n2. b")
    }

    /// Review finding 3: a definition whose first line is empty has no paragraph for a lazy line to continue, so the unindented text
    /// under it is the document's own paragraph (as in cmark-gfm); an indented line opens the note's paragraph, and lazy lines follow it.
    func testAnEmptyFirstLineTakesOnlyIndentedLines() {
        let s = "A[^1]\n\n[^1]:\nExisting paragraph\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.footnotes.notes.map(\.markdown), [""])
        XCTAssertEqual(a.footnotes.notes.first?.lastLine, 2)
        XCTAssertEqual(DocumentHTML.prepare(s, options: .init()).body.components(separatedBy: "<section").first, "<p>A<sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1\">1</a></sup></p>\n<p>Existing paragraph</p>\n")
        XCTAssertEqual(table("A[^1]\n\n[^1]:\n    indented\nlazy\n").notes.map(\.markdown), ["\nindented\nlazy"], "one line of Markdown per line of the document")
        XCTAssertEqual(table("A[^1]\n\n[^1]:\n    indented\n\n    more\n").notes.map(\.markdown), ["\nindented\n\nmore"])
        XCTAssertEqual(table("A[^1]\n\n[^1]:  \n===\n").notes.map(\.markdown), [""])
        XCTAssertEqual(table("A[^1][^2]\n\n[^1]:\ntext\n[^2]: two\n").notes.map(\.markdown), ["", "two"])
        XCTAssertEqual(MarkdownAnalyzer.analyze("A[^1]\n\n[^1]:\n===\n").lines[3].kind, .body)
    }

    func testUnderlinesUnderADefinition() {
        let eq = MarkdownAnalyzer.analyze("A[^1]\n\n[^1]: x\n===\nmore\n")
        XCTAssertEqual(eq.footnotes.notes[0].markdown, "x\n\\===\nmore", "lazy text, escaped so the note never reads it as an underline")
        XCTAssertEqual(Footnotes.plainText(ofMarkdown: eq.footnotes.notes[0].markdown), "x === more")
        XCTAssertTrue(eq.lines.allSatisfy { $0.kind == .body })
        XCTAssertTrue(eq.headings.isEmpty)
        let dash = MarkdownAnalyzer.analyze("A[^1]\n\n[^1]: x\n---\n")
        XCTAssertEqual(dash.footnotes.notes[0].markdown, "x")
        XCTAssertEqual(dash.lines[3].kind, .hr)
        XCTAssertTrue(dash.headings.isEmpty)
        // A definition that interrupts a paragraph cuts it: the text above is a paragraph, the rule stays a rule.
        let cut = MarkdownAnalyzer.analyze("para\n[^1]: x\n---\n\nA[^1]\n")
        XCTAssertEqual(cut.footnotes.notes[0].firstLine, 1)
        XCTAssertEqual(cut.lines[0].kind, .body)
        XCTAssertEqual(cut.lines[2].kind, .hr)
        XCTAssertTrue(cut.headings.isEmpty)
    }

    /// The walk reads the document with the definitions' lines blank, and cmark runs a code block or a list item over blank lines:
    /// neither may run into a note below it (its card would be drawn over the note, its copy text would hold the note's blanks).
    func testABlockAboveANoteStopsBeforeIt() {
        let s = "    code\n\n[^1]: note\n\nA[^1]\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.codeBlocks.map(\.lastLine), [1], "the blank line under it, as before, never the note")
        XCTAssertEqual(a.codeBlocks.map(\.text), ["code"])
        XCTAssertEqual(a.lines[2].kind, .body)
        XCTAssertFalse(a.spans.contains { $0.flags.contains(.codeBlock) && NSMaxRange($0.range) > 9 })
        let list = MarkdownAnalyzer.analyze("1. one\n\n        code\n[^1]: dup text here\n\nA[^1]\n")
        XCTAssertEqual(list.codeBlocks.map(\.text), [" code"])
        XCTAssertEqual(list.lines[3].listDepth, 0)
        XCTAssertEqual(list.lines[3].kind, .body)
    }

    /// cmark's range for a setext heading runs over the line after its underline; that line is not the underline (found while
    /// building the oracle: `Title\n===\nmore` used to dim `more` as an underline).
    func testTheLineAfterASetextUnderlineIsNotTheUnderline() {
        let s = "Title\n===\nmore\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.lines.prefix(3).map(\.kind), [.heading(1), .setextUnderline, .body])
        XCTAssertEqual(a.spans.filter { $0.flags.contains(.dim) }.map { ns(s, $0.range) }, ["==="])
    }

    /// Review finding 6: in a table's source the cell markers stay visible (hiding them would shift the monospaced columns), and a
    /// reference there follows the same rule.
    func testAReferenceInATableIsNeverHidden() {
        let s = "| a | b |\n| - | - |\n| x[^1] | y |\n\nA[^1]\n\n[^1]: n\n"
        let a = MarkdownAnalyzer.analyze(s)
        let inTable = a.markers.firstIndex { $0.flags.contains(.footnote) && $0.range.location == 23 }!
        let outside = a.markers.firstIndex { $0.flags.contains(.footnote) && ns(s, $0.range) == "[^1]" && $0.range.location > 30 }!
        XCTAssertFalse(a.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)).contains(inTable))
        XCTAssertTrue(a.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)).contains(outside))
        let quoted = "> | a |\n> | - |\n> | x[^1] |\n\n[^1]: n\n"
        let q = MarkdownAnalyzer.analyze(quoted)
        XCTAssertTrue(q.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)).isDisjoint(with: q.markers.indices.filter { q.markers[$0].flags.contains(.footnote) && ns(quoted, q.markers[$0].range) == "[^1]" }))
    }

    /// The reviewer's range check: cmark's ranges for a text node inside nested emphasis sharing a delimiter run, and after an escaped
    /// pipe in a table cell, put the reference exactly on `[^1]`.
    func testReferenceRangesInsideTripleEmphasisAndAfterAnEscapedPipe() {
        for s in ["***bold italic[^1]***\n\n[^1]: n\n", "*a **b[^1]***\n\n[^1]: n\n", "| a |\n| - |\n| x \\| y[^1] |\n\n[^1]: n\n",
                  "| a \\| b[^1] | c |\n| - | - |\n| d | e[^1] |\n\n[^1]: n\n"] {
            let t = table(s)
            XCTAssertFalse(t.references.isEmpty, s.debugDescription)
            for r in t.references {
                XCTAssertEqual(ns(s, r.range), "[^1]", s.debugDescription)
                XCTAssertEqual(ns(s, r.labelRange), "1", s.debugDescription)
            }
        }
        XCTAssertEqual(table("| a \\| b[^1] | c |\n| - | - |\n| d | e[^1] |\n\n[^1]: n\n").references.count, 2)
    }

    func testEmphasisAcrossTwoContinuationLinesMapsBack() {
        let s = "A[^1]\n\n[^1]: a\n\n    *b\n    c* `d`\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertTrue(a.spans.contains { $0.flags.contains(.italic) && ns(s, $0.range) == "*b\n    c*" })
        XCTAssertTrue(a.spans.contains { $0.flags.contains(.code) && ns(s, $0.range) == "`d`" })
        XCTAssertEqual(a.markers.filter { ns(s, $0.range) == "*" }.map(\.range.location), [20, 28])
    }

    func testAReferenceInsideANoteIsResolvedThere() {
        let s = "A[^1]\n\n[^1]: see [^2]\n\n    and **[^2]**\n\n[^2]: two"
        let t = table(s)
        XCTAssertEqual(t.notes.map(\.label), ["1", "2"])
        XCTAssertEqual(t.references.map { ns(s, $0.range) }, ["[^1]", "[^2]", "[^2]"])
        XCTAssertEqual(t.references.map(\.occurrence), [1, 1, 2])
        XCTAssertEqual(t.references[2].range.location, (s as NSString).range(of: "**[^2]**").location + 2)
    }

    // MARK: Ranges

    func testRangesAreUTF16WithEmojiAndCRLF() {
        let s = "😀👍🏽 A[^1]\n\n[^1]: 😀 note"
        let t = table(s)
        XCTAssertEqual(t.references[0].range, NSRange(location: 8, length: 4))
        XCTAssertEqual(ns(s, t.notes[0].bodyRange), "😀 note")
        let crlf = "A[^1]\r\n\r\n[^1]: n\r\n    more\r\n"
        let c = table(crlf)
        XCTAssertEqual(c.notes[0].markdown, "n\nmore")
        XCTAssertEqual(ns(crlf, c.notes[0].range), "[^1]: n\r\n    more")
    }

    func testFrontMatterAndTableTails() {
        let fm = table("---\nnote: [^1]: no\n---\nA[^1]\n\n[^1]: yes\n")
        XCTAssertEqual(fm.notes.map(\.markdown), ["yes"])
        let s = "| a |\n| - |\n| b |\ntext[^1]\n\n[^1]: n\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.footnotes.references.map { ns(s, $0.range) }, ["[^1]"])
        XCTAssertEqual(a.tables.count, 1)
        XCTAssertEqual(a.tables[0].lastLine, 2)
    }

    func testAnHTMLBlockOrATableHoldsNoDefinition() {
        let s = "<div>\n[^1]: x\n</div>\n\nA[^1]\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.footnotes, .empty)
        XCTAssertEqual(a.lines[1].kind, .html)
        XCTAssertFalse(footnoteStyled(a))
        let t = MarkdownAnalyzer.analyze("a | b\n--- | ---\n[^1]: x | y\n\nA[^1]\n")
        XCTAssertEqual(t.footnotes, .empty)
        XCTAssertEqual(t.lines[2].kind, .tableRow)
    }

    func testTheMaskNeverShows() {
        let docs = ["A[^1]\n\n[^1]: a `code [^2]: x`\n", "- a\n\n  ```\n  [^1]: in code\n  ```\n", "> [!NOTE] t\n> [^1]: in a callout\n",
                    "<div>\n[^1]: html\n</div>\n", "a | b\n--- | ---\n[^1]: x | y\n", "# [^1]: heading?\n", "[x\n[^1]: y](u)\n",
                    "- [^1]: l ![a](b.png)\n", "A[^1]\n\n[^1]: n\n\n    ```mermaid\n    graph\n    ```\n"]
        let mask = Character(Unicode.Scalar(0xE00F)!)
        for s in docs {
            let a = MarkdownAnalyzer.analyze(s)
            var strings = a.links.map(\.destination) + a.images.flatMap { [$0.alt, $0.source] } + a.codeBlocks.map(\.text)
            strings += a.headings.flatMap { [$0.title, $0.plainTitle] } + a.mermaid.map(\.source) + a.htmlBlocks.map(\.source)
            strings += a.footnotes.allDefinitions.flatMap { [$0.label, $0.markdown] }
            strings += a.footnotes.notes.map { a.footnotes.plainText(of: $0) }
            XCTAssertFalse(strings.contains { $0.contains(mask) }, s.debugDescription)
        }
        XCTAssertEqual(MarkdownAnalyzer.analyze("- a\n\n  ```\n  [^1]: in code\n  ```\n").codeBlocks.map(\.text), ["[^1]: in code"])
    }

    /// Review finding 7: a document's own U+E00F (the mask's character) stays itself; only masked positions turn back into `[`.
    func testADocumentsOwnMaskCharacterIsKept() {
        let own = "\u{E00F}"
        let a = MarkdownAnalyzer.analyze("```\na\(own)b\n```\n\n[l](u\(own)v) ![x\(own)y](i\(own).png)\n\n- [^1]: x\n")
        XCTAssertEqual(a.codeBlocks.map(\.text), ["a\(own)b"])
        XCTAssertEqual(a.links.map(\.destination), ["u\(own)v"])
        XCTAssertEqual(a.images.map(\.alt), ["x\(own)y"])
        XCTAssertEqual(a.images.map(\.source), ["i\(own).png"])
        let t = table("A[^1]\n\n[^1]: a\(own)b\n\n    - [^2]: c\n")
        XCTAssertEqual(t.plainText(of: t.notes[0]), "a\(own)b\n\n[^2]: c")
        XCTAssertEqual(Footnotes.plainText(ofMarkdown: "\(own)\n- [^2]: c"), "\(own)\n\n[^2]: c")
    }

    // MARK: The table's lookups

    func testLookups() {
        let s = "A[^1] B[^2]\n\n[^2]: two\n[^1]: one *x*\n\n    more"
        let t = table(s)
        XCTAssertEqual(t.referenceIndex(at: 1), 0)
        XCTAssertEqual(t.referenceIndex(at: 4), 0)
        XCTAssertNil(t.referenceIndex(at: 5))
        XCTAssertEqual(t.reference(at: 7)?.number, 2)
        XCTAssertEqual(t.referenceIndex(touching: NSRange(location: 5, length: 0)), 0, "a caret right after `]`")
        XCTAssertNil(t.referenceIndex(touching: NSRange(location: 6, length: 0)))
        XCTAssertEqual(t.referenceIndex(touching: NSRange(location: 7, length: 0)), 1)
        XCTAssertEqual(t.referenceIndex(touching: NSRange(location: 3, length: 6)), 0, "a selection over both: the first")
        XCTAssertNil(t.referenceIndex(touching: NSRange(location: 0, length: 0)))
        let one = t.notes.firstIndex { $0.label == "1" }!
        let tokenStart = t.notes[one].tokenRange.location
        XCTAssertEqual(t.noteIndex(tokenAt: tokenStart), one)
        XCTAssertNil(t.noteIndex(tokenAt: NSMaxRange(t.notes[one].tokenRange)))
        XCTAssertEqual(t.noteIndex(firstLineContaining: NSMaxRange(t.notes[one].firstLineRange)), one)
        XCTAssertNil(t.noteIndex(firstLineContaining: NSMaxRange(t.notes[one].firstLineRange) + 3))
        XCTAssertEqual(t.noteIndex(containing: (s as NSString).length), one)
        XCTAssertEqual(ns(s, t.references[t.notes[one].firstReference].range), "[^1]")
        XCTAssertEqual(t.plainText(of: t.notes[one]), "one x\n\nmore")
    }

    func testPlainTextDropsMarkdown() {
        XCTAssertEqual(Footnotes.plainText(ofMarkdown: "A **b** [link](u) `c` ![alt](i.png) <b>h</b>\nsoft\\\nhard\n\n- x\n- y\n\n> q\n\n    code"),
                       "A b link c alt h soft\nhard\n\nx\ny\n\nq\n\ncode")
        XCTAssertEqual(Footnotes.plainText(ofMarkdown: ""), "")
    }

    // MARK: Candidates and protection

    /// Review finding 1: a quoted fence line inside a top-level fence neither closes it nor opens another, so the candidate after it is
    /// still code (never masked, never protected) and a real definition below it still works.
    func testAPrefixedFenceLineDoesNotEndATopLevelFence() {
        let s = "```\n> ```\n[^1]: x\n```\n\nText[^n].\n\n[^n]: Note.\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.footnotes.notes.map(\.markdown), ["Note."])
        XCTAssertEqual(a.footnotes.references.count, 1)
        XCTAssertTrue(a.links.isEmpty, "[^n] is not a link to the note's text")
        XCTAssertEqual(a.codeBlocks.map(\.text), ["> ```\n[^1]: x"])
        XCTAssertEqual(Footnotes.protectCandidates(s), "```\n> ```\n[^1]: x\n```\n\nText[^n].\n\n\\[^n]: Note.\n")
        let html = DocumentHTML.prepare(s, options: .init()).body
        XCTAssertTrue(html.contains("<pre><code>&gt; ```\n[^1]: x\n</code></pre>"), html)
        XCTAssertTrue(html.contains("<li id=\"fn-1\">"), html)
        // And a plain fence line inside a quoted fence ends the quote (and its fence) but does not open a top-level one when it closes nothing.
        XCTAssertEqual(table("> ```\n> [^1]: in code\n> ```\n\nA[^1]\n\n[^1]: n\n").notes.map(\.markdown), ["n"])
    }


    func testCandidateLinesAndProtection() {
        let text = "[^1]: a\n   [^2]: b\n    [^3]: code\n> [^4]: q\n- [^5]: l\n```\n[^6]: fenced\n```\n[^ 7]: no\n[^8] : no\nx [^9]: no\n> ```\n> [^10]: quoted fence\n[^11]: after the quote\n"
        XCTAssertEqual(Footnotes.protectCandidates(text),
                       "\\[^1]: a\n   \\[^2]: b\n    [^3]: code\n> \\[^4]: q\n- \\[^5]: l\n```\n[^6]: fenced\n```\n[^ 7]: no\n[^8] : no\nx [^9]: no\n> ```\n> [^10]: quoted fence\n\\[^11]: after the quote\n")
        let found = Footnotes.candidates(in: SourceText(text))
        XCTAssertEqual(found.map(\.isPlain), [true, true, false, false, true])
        XCTAssertEqual(Footnotes.protectCandidates("no footnotes"), "no footnotes")
        XCTAssertEqual(Footnotes.protectCandidates("```a`b\n[^1]: x\n"), "```a`b\n\\[^1]: x\n", "backticks in the info string: not a fence")
    }

    // MARK: Oracle

    /// Analysing a document and analysing it with its definitions' lines blanked give the same result outside the definitions, apart
    /// from the resolved references; and the result is coherent (numbers 1…n by first reference, occurrences in order, ranges inside).
    func testRandomDocumentsAgreeWithTheirDefinitionsBlanked() {
        let pieces = ["A[^1] text", "[^1]: note", "[^2]: two *em*", "    continued [^1]", "", "", "lazy *x*", "# Head[^2]", "---", "===",
                      "> quote [^1]", "- item[^2]", "  [^1]: in item", "```", "code [^1]", "| a | b |", "| - | - |", "[^1]: dup", "B[^3] **bold**",
                      "<div>", "    - sub", "\ttabbed [^3]", "***", "[^3]:", "1. one", "x | y", "[^Ä]: umlaut", "C[^ä] `[^1]`", "        deep code",
                      "> [!NOTE] t[^2]", "[link [^1]](u)", "    ```", "==hi [^2]==", "text\\[^1]"]
        var rng = SplitMix(seed: 0xF007_2026)
        var withNotes = 0
        for round in 0..<300 {
            let count = 3 + Int(rng.next() % 12)
            var doc = (0..<count).map { _ in pieces[Int(rng.next() % UInt64(pieces.count))] }.joined(separator: "\n")
            if rng.next() % 2 == 0 { doc += "\n" }
            let a = MarkdownAnalyzer.analyze(doc)
            let src = SourceText(doc)
            let defs = a.footnotes.allDefinitions
            if !a.footnotes.notes.isEmpty { withNotes += 1 }
            var units = src.units
            var defLines = Set<Int>()
            for d in defs {
                for l in d.firstLine...d.lastLine {
                    defLines.insert(l)
                    for p in src.lineStarts[l]..<src.lineContentEnds[l] { units[p] = 32 }
                }
            }
            let blanked = String(decoding: units, as: UTF16.self)
            let b = MarkdownAnalyzer.analyze(blanked)
            let context = "round \(round): \(doc.debugDescription)"
            XCTAssertEqual(b.footnotes, .empty, context)

            func outside(_ r: NSRange) -> Bool {
                let first = src.lineIndex(containing: r.location), last = src.lineIndex(containing: max(r.location, NSMaxRange(r) - 1))
                return !(first...max(first, last)).contains { defLines.contains($0) }
            }
            func startsOutside(_ r: NSRange) -> Bool { !defLines.contains(src.lineIndex(containing: r.location)) }
            func isBlank(_ l: Int) -> Bool { ns(doc, a.lines[l].contentRange).allSatisfy(\.isWhitespace) }
            // A block of the blanked document (a code card, a list item) can run over the blank lines where the definitions were; in the
            // document it stops before them. So spans and markers are compared by where they start, and a's never run into a note.
            let refs = Set(a.footnotes.references.map { "\($0.range)" })
            func key(_ s: FormatSpan) -> String { "\(s.range.location)/\(s.flags.rawValue)" }
            func key(_ m: Marker) -> String { "\(m.range)\(m.reveal.location)/\(m.flags.rawValue)" }
            XCTAssertEqual(a.spans.filter { startsOutside($0.range) }.map(key).sorted(), b.spans.filter { startsOutside($0.range) }.map(key).sorted(), context)
            XCTAssertEqual(a.markers.filter { startsOutside($0.range) && !refs.contains("\($0.range)") }.map(key).sorted(),
                           b.markers.filter { startsOutside($0.range) }.map(key).sorted(), context)
            for span in a.spans where startsOutside(span.range) && span.range.length > 0 {
                let lines = src.lineIndex(containing: span.range.location)...src.lineIndex(containing: NSMaxRange(span.range) - 1)
                XCTAssertFalse(lines.contains { defLines.contains($0) }, "\(span) runs into a note: \(context)")
            }
            // cmark's range for a code block that took blanked lines in can run past them (in the blanked document only): those lines
            // are left out of the comparison, and so are such blocks.
            let swallowing = b.codeBlocks.filter { block in (block.firstLine...block.lastLine).contains { defLines.contains($0) } }
            let skipped = Set(swallowing.flatMap { Array($0.firstLine...$0.lastLine) })
            for l in a.lines.indices where !defLines.contains(l) && !isBlank(l) && !skipped.contains(l) {
                XCTAssertEqual(a.lines[l], b.lines[l], "line \(l), \(context)")
            }
            // A heading's plain title leaves out a resolved reference (it is a marker); its title is the same.
            XCTAssertEqual(a.headings.map(\.title), b.headings.map(\.title), context)
            XCTAssertEqual(a.headings.map(\.range), b.headings.map(\.range), context)
            XCTAssertEqual(a.callouts, b.callouts, context)
            XCTAssertEqual(a.links.filter { outside($0.range) }, b.links.filter { outside($0.range) }, context)
            // A block of the blanked document can run over the blank lines where the definitions were; in the document it stops there.
            let swallowed = Set(swallowing.map(\.firstLine))
            func starts(_ blocks: [CodeBlockInfo]) -> [String] {
                blocks.filter { !defLines.contains($0.firstLine) && !swallowed.contains($0.firstLine) }.map { "\($0.firstLine) \($0.text)" }
            }
            XCTAssertEqual(starts(a.codeBlocks), starts(b.codeBlocks), context)
            XCTAssertEqual(a.tables.filter { !defLines.contains($0.firstLine) }.map(\.range), b.tables.map(\.range), context)
            // Folds: the same ones, except that a region whose only content is notes folds in the document (the notes are its content).
            let bAnchors = Set(b.foldRegions.map(\.anchor)), aAnchors = Set(a.foldRegions.map(\.anchor))
            XCTAssertTrue(bAnchors.isSubset(of: aAnchors), context)
            for r in a.foldRegions where !bAnchors.contains(r.anchor) {
                XCTAssertTrue(r.hiddenLines.allSatisfy { defLines.contains($0) || ns(blanked, b.lines[$0].contentRange).allSatisfy(\.isWhitespace) }, context)
            }
            for block in a.codeBlocks { XCTAssertFalse((block.firstLine...block.lastLine).contains { defLines.contains($0) } && !defLines.contains(block.firstLine), "a code card runs into a note: \(context)") }

            // Coherence.
            let t = a.footnotes
            XCTAssertEqual(t.notes.map(\.number), Array(1...max(1, t.notes.count)).prefix(t.notes.count).map { $0 }, context)
            XCTAssertEqual(t.references.map(\.range.location), t.references.map(\.range.location).sorted(), context)
            for r in t.references {
                XCTAssertTrue(ns(doc, r.range).hasPrefix("[^") && ns(doc, r.range).hasSuffix("]"), context)
                XCTAssertEqual(Footnotes.key(ns(doc, r.labelRange)), t.notes[r.note].definition.key, context)
                XCTAssertFalse(a.codeBlocks.contains { NSIntersectionRange($0.range, r.range).length > 0 }, context)
            }
            for n in t.notes {
                XCTAssertEqual(n.references.map { t.references[$0].occurrence }, Array(1...n.references.count), context)
                XCTAssertTrue(ns(doc, n.tokenRange).hasPrefix("[^") && ns(doc, n.tokenRange).hasSuffix("]:"), context)
            }
            let firsts = t.notes.map { t.references[$0.firstReference].range.location }
            XCTAssertEqual(firsts, firsts.sorted(), "numbered by first reference: \(context)")
            for (d, e) in zip(defs, defs.dropFirst()) { XCTAssertLessThan(d.lastLine, e.firstLine, context) }
            for m in a.markers { XCTAssertLessThanOrEqual(NSMaxRange(m.range), a.length, context) }
        }
        XCTAssertGreaterThan(withNotes, 50, "the corpus exercises notes")
    }

    /// The single-parse path (the first parse walked without the definitions' blocks) gives exactly what parsing again with the definitions
    /// blank gives, over random documents built so that the fast path is often taken (notes and blocks set apart by blank lines) and often
    /// refused (lists, indented code, lazy lines, interrupted paragraphs).
    func testOneParseGivesWhatTheSecondParseGives() {
        let pieces = ["A[^1] text", "[^1]: note", "[^2]: two *em*", "    continued [^1]", "lazy *x*", "# Head[^2]", "---", "===",
                      "> quote [^1]", "- item[^2]", "1. one", "```", "code [^1]", "| a | b |", "| - | - |", "[^1]: dup", "B[^3] **bold**",
                      "<div>", "    indented code", "[^3]:", "[^Ä]: umlaut", "C[^ä] `[^1]`", "[a]: https://u", "see [a] and [x][a]",
                      "> [!NOTE] t[^2]", "==hi [^2]==", "Title", "***", "~~~"]
        var rng = SplitMix(seed: 0x0E_9A_25E)
        var fast = 0
        for round in 0..<600 {
            let count = 3 + Int(rng.next() % 14)
            var doc = ""
            for i in 0..<count {
                if i > 0 { doc += rng.next() % 3 == 0 ? "\n" : "\n\n" }
                doc += pieces[Int(rng.next() % UInt64(pieces.count))]
            }
            if rng.next() % 2 == 0 { doc += "\n" }
            var a = MarkdownAnalyzer.analyze(doc), b = MarkdownAnalyzer.analyzeReparsingDefinitions(doc)
            XCTAssertEqual(a.footnotes, b.footnotes, "round \(round): \(doc.debugDescription)")
            // (The table holds a dictionary, whose dump order is not stable; everything else is compared through its dump.)
            if !a.footnotes.allDefinitions.isEmpty { fast += 1 }
            a.footnotes = .empty
            b.footnotes = .empty
            var one = "", two = ""
            dump(a, to: &one)
            dump(b, to: &two)
            XCTAssertEqual(one, two, "round \(round): \(doc.debugDescription)")
            if one != two { return }
        }
        XCTAssertGreaterThan(fast, 150, "the corpus has definitions")
        // The usual document takes the single-parse path: it costs clearly less than parsing twice. (Prose ahead of the notes, as in a
        // real document: the second parse costs as much as the text it reads, the notes' own analyses are paid on both paths.)
        let prose = (0..<1500).map { "Paragraph \($0) with *emphasis*, `code` and a [link](https://x.y/\($0)).\n\n" }.joined()
        let text = prose + noteDocument(200).notes
        func best(_ f: () -> Void) -> Double { (0..<5).map { _ in cpuSeconds(f) }.min()! }
        _ = MarkdownAnalyzer.analyze(text)
        let single = best { _ = MarkdownAnalyzer.analyze(text) }, double = best { _ = MarkdownAnalyzer.analyzeReparsingDefinitions(text) }
        print("TIMING: footnotes one parse \(String(format: "%.1f", single * 1000)) ms, two parses \(String(format: "%.1f", double * 1000)) ms "
              + "(ratio \(String(format: "%.2f", single / double)))")
        XCTAssertLessThan(single / double, 0.85, "a document whose notes are set apart by blank lines is parsed once")
    }

    // MARK: Cost

    /// A 200-note document costs a small multiple of the same document with its definitions blanked (one more parse, and one parse of
    /// each note's body). Thread CPU time, compared within the run, so a slow runner does not fail it.
    /// A document with `n` notes, and the same document with the definitions' lines blanked.
    private func noteDocument(_ n: Int) -> (notes: String, blanked: String) {
        var text = ""
        for i in 1...n { text += "Paragraph \(i) with a reference[^n\(i)] and *emphasis* and another[^n\((i % n) + 1)].\n\n" }
        var defs = ""
        for i in 1...n { defs += "[^n\(i)]: Note \(i) with **bold** text\nand a lazy line.\n\n    A second paragraph of note \(i).\n\n" }
        return (text + defs, text + String(defs.map { $0 == "\n" ? "\n" : " " }))
    }

    func testManyNotesCostASmallMultipleOfNone() {
        let (text, blanked) = noteDocument(200)
        XCTAssertEqual(MarkdownAnalyzer.analyze(text).footnotes.notes.count, 200)
        // The baseline must not contain the work under test: the blanked text has no definition, so nothing is resolved or re-parsed.
        XCTAssertEqual(MarkdownAnalyzer.analyze(blanked).footnotes, .empty)
        func best(_ text: String) -> Double { (0..<3).map { _ in cpuSeconds { _ = MarkdownAnalyzer.analyze(text) } }.min()! }
        _ = best(blanked)
        let base = best(blanked), notes = best(text)
        let notes400 = best(noteDocument(400).notes)
        let ratio = notes / base, growth = notes400 / notes
        print("TIMING: footnotes 200 notes \(String(format: "%.1f", notes * 1000)) ms vs \(String(format: "%.1f", base * 1000)) ms blanked "
              + "(ratio \(String(format: "%.2f", ratio))), 400 notes \(String(format: "%.1f", notes400 * 1000)) ms (growth \(String(format: "%.2f", growth)))")
        // Measured on a Mac: about 4.5 (two parses of the text and one of each note's body, against one parse), and 2.3 for twice the
        // notes (linear, like the baseline). A cost per note that grew with the number of notes would break the second bound.
        XCTAssertLessThan(ratio, 6.5)
        XCTAssertLessThan(growth, 3.0)
    }

    /// Review finding 8: numbering walks the references once per used note only through a grouping made once, so four times the notes
    /// cost about four times as much (a walk over every reference per used note would cost sixteen).
    func testNumberingScalesLinearly() {
        func inputs(_ n: Int) -> ([FootnoteDefinition], [Footnotes.FoundReference]) {
            var defs: [FootnoteDefinition] = []
            var refs: [Footnotes.FoundReference] = []
            for i in 0..<n {
                refs.append(.init(range: NSRange(location: i * 10, length: 4), labelRange: NSRange(location: i * 10 + 2, length: 1), key: "n\(i)"))
                let at = n * 10 + i * 20
                defs.append(FootnoteDefinition(label: "n\(i)", range: NSRange(location: at, length: 15), tokenRange: NSRange(location: at, length: 5),
                                               labelRange: NSRange(location: at + 2, length: 1), bodyRange: NSRange(location: at + 6, length: 9),
                                               firstLineRange: NSRange(location: at, length: 15), firstLine: n + i, lastLine: n + i,
                                               markdown: "n", key: "n\(i)", lineMap: [.init(docStart: at + 6, bodyStart: 0, shift: 0)]))
                // A reference from inside the previous note: the walk through used notes has work to do.
                if i > 0 { refs.append(.init(range: NSRange(location: at - 10, length: 4), labelRange: NSRange(location: at - 8, length: 1), key: "n\(i)")) }
            }
            return (defs, refs)
        }
        let (small, smallRefs) = inputs(1500), (large, largeRefs) = inputs(6000)
        XCTAssertEqual(Footnotes.number(definitions: large, references: largeRefs).notes.count, 6000)
        let a = (0..<3).map { _ in cpuSeconds { _ = Footnotes.number(definitions: small, references: smallRefs) } }.min()!
        let b = (0..<3).map { _ in cpuSeconds { _ = Footnotes.number(definitions: large, references: largeRefs) } }.min()!
        print("TIMING: footnote numbering 1500 notes \(String(format: "%.1f", a * 1000)) ms, 6000 notes \(String(format: "%.1f", b * 1000)) ms (growth \(String(format: "%.1f", b / a)))")
        XCTAssertLessThan(b / a, 8)
    }

    private func cpuSeconds(_ body: () -> Void) -> Double {
        func now() -> Double {
            var ts = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
        }
        let start = now()
        body()
        return now() - start
    }
}

/// A small deterministic generator for the oracle.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

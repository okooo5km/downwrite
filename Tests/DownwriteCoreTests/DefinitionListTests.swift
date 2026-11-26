import XCTest
@testable import DownwriteCore

/// Definition lists (D1–D5): the recogniser, the line roles and markers the analyzer records, and the export's `<dl>`, which comes from
/// the same recogniser. The corpus is `Tests/Fixtures/definition-lists.md`.
final class DefinitionListTests: XCTestCase {
    struct Row {
        var id: String
        /// Terms and definitions the row holds; nil for `plain`.
        var expected: (terms: Int, definitions: Int)?
        var source: String
    }

    static func fixture(file: StaticString = #filePath) throws -> String {
        let url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/definition-lists.md")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// One row per `## <id> <expected>` heading; the text before the first such heading is not a row.
    static func rows(file: StaticString = #filePath) throws -> [Row] {
        var rows: [Row] = []
        var current: (id: String, expected: (Int, Int)?, lines: [String])?
        func close() {
            guard let c = current else { return }
            var lines = c.lines
            while lines.first == "" { lines.removeFirst() }
            while lines.last == "" { lines.removeLast() }
            rows.append(Row(id: c.id, expected: c.expected, source: lines.joined(separator: "\n")))
        }
        for line in try fixture(file: file).components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                close()
                let parts = line.dropFirst(3).split(separator: " ").map(String.init)
                switch parts.count {
                case 2 where parts[1] == "plain": current = (parts[0], nil, [])
                case 3 where parts[1] == "dl":
                    let n = parts[2].split(separator: ":").compactMap { Int($0) }
                    precondition(n.count == 2, "bad counts in definition-lists.md: \(line)")
                    current = (parts[0], (n[0], n[1]), [])
                default: preconditionFailure("bad row heading in definition-lists.md: \(line)")
                }
            } else {
                current?.lines.append(line)
            }
        }
        close()
        return rows
    }

    private func exported(_ text: String) -> String {
        DocumentHTML.prepare(text, options: .init(target: .screen, documentName: "doc.md")).body
    }

    private func count(_ needle: String, in hay: String) -> Int { hay.components(separatedBy: needle).count - 1 }

    /// Terms and definitions as the analyzer sees them.
    private func editorCounts(_ a: MarkdownAnalysis) -> (terms: Int, definitions: Int) {
        (a.definitionLists.reduce(0) { $0 + $1.terms.count }, a.definitionLists.reduce(0) { $0 + $1.definitions.count })
    }

    // MARK: The corpus

    func testEveryRowIsClassifiedAsTheFileSays() throws {
        let rows = try Self.rows()
        XCTAssertGreaterThanOrEqual(rows.count, 27, "the fixture lost rows")
        for row in rows {
            let got = editorCounts(MarkdownAnalyzer.analyze(row.source))
            if let e = row.expected {
                XCTAssertEqual(got.terms, e.terms, "\(row.id): terms")
                XCTAssertEqual(got.definitions, e.definitions, "\(row.id): definitions")
            } else {
                XCTAssertEqual(got.terms + got.definitions, 0, "\(row.id): plain")
            }
        }
    }

    func testEditorAndExportAgreeOnEveryRow() throws {
        for row in try Self.rows() {
            let editor = editorCounts(MarkdownAnalyzer.analyze(row.source))
            let body = exported(row.source)
            XCTAssertEqual(count("<dt>", in: body), editor.terms, "\(row.id): <dt> in \(body.debugDescription)")
            XCTAssertEqual(count("<dd>", in: body), editor.definitions, "\(row.id): <dd> in \(body.debugDescription)")
            XCTAssertEqual(count("<dl>", in: body), editor.terms > 0 ? 1 : 0, "\(row.id): one <dl> at most")
        }
    }

    func testTheWholeFixtureAgreesToo() throws {
        let text = try Self.fixture()
        let editor = editorCounts(MarkdownAnalyzer.analyze(text))
        let body = exported(text)
        let rows = try Self.rows()
        XCTAssertEqual(editor.terms, rows.reduce(0) { $0 + ($1.expected?.terms ?? 0) })
        XCTAssertEqual(editor.definitions, rows.reduce(0) { $0 + ($1.expected?.definitions ?? 0) })
        XCTAssertEqual(count("<dt>", in: body), editor.terms)
        XCTAssertEqual(count("<dd>", in: body), editor.definitions)
        XCTAssertEqual(count("<dl>", in: body), rows.filter { $0.expected != nil }.count, "one <dl> per row (two-groups is one)")
    }

    // MARK: The reference case and the markup

    func testTheSpecsReferenceRow() {
        XCTAssertTrue(exported("Apple\n: A fruit").contains("<dl>\n<dt>Apple</dt>\n<dd>A fruit</dd>\n</dl>"), exported("Apple\n: A fruit"))
        XCTAssertEqual(exported("Term\n:no space"), "<p>Term\n:no space</p>\n")
    }

    func testInlineFormattingIsRenderedAsInAParagraph() {
        let body = exported("Apple\n: A **red** fruit with `code`")
        XCTAssertTrue(body.contains("<dd>A <strong>red</strong> fruit with <code>code</code></dd>"), body)
        let across = exported("*Apple\npie*\n: A dessert")
        XCTAssertTrue(across.contains("<dt><em>Apple\npie</em></dt>"), "a break inside an inline keeps the two lines one term: \(across)")
    }

    func testTwoGroupsSeparatedByABlankLineAreOneList() {
        let body = exported("Apple\n: A fruit\n\nPear\n: Another fruit")
        XCTAssertEqual(count("<dl>", in: body), 1, body)
        XCTAssertTrue(body.contains("<dd>A fruit</dd>\n<dt>Pear</dt>"), body)
    }

    func testAHeadingRightBeforeIsKeptWithTheWholeList() {
        let body = exported("## Fruit\n\nApple\n: A fruit\n\nPear\n: Another fruit\n\nAfter.")
        XCTAssertTrue(body.contains("<div class=\"keep\">\n<h2 id=\"fruit\">Fruit</h2>\n<dl>"), body)
        XCTAssertTrue(body.contains("</dl>\n</div>\n<p>After.</p>"), "the wrapper closes after the whole list: \(body)")
    }

    func testAListItemAndACalloutHoldTheirList() {
        let item = exported("- Apple\n  : A fruit")
        XCTAssertTrue(item.contains("<li>\n<dl>\n<dt>Apple</dt>\n<dd>A fruit</dd>\n</dl>\n</li>"), item)
        let callout = exported("> [!NOTE] Title\n> body\n>\n> Apple\n> : A fruit")
        XCTAssertTrue(callout.contains("<blockquote class=\"callout callout-note\">"), callout)
        XCTAssertTrue(callout.contains("<dl>\n<dt>Apple</dt>\n<dd>A fruit</dd>\n</dl>"), callout)
        XCTAssertFalse(exported("> [!NOTE]\n> : not a definition").contains("<dl>"))
    }

    // MARK: What the analyzer records

    func testLineRolesAndMarkers() throws {
        let text = "intro\n\nApple\nPear\n: A fruit\n  that is red\n: A company\n\nafter"
        let a = MarkdownAnalyzer.analyze(text)
        XCTAssertEqual(a.lines.map(\.definition), [.none, .none, .term, .term, .definition, .definition, .definition, .none, .none])
        let dl = try XCTUnwrap(a.definitionLists.first)
        XCTAssertEqual(a.definitionLists.count, 1)
        XCTAssertEqual(dl.terms, [2...2, 3...3])
        XCTAssertEqual(dl.definitions, [4...5, 6...6])
        let ns = NSString(string: text)
        let first = ns.range(of: ": A fruit").location, second = ns.range(of: ": A company").location
        XCTAssertEqual(dl.markers, [NSRange(location: first, length: 2), NSRange(location: second, length: 2)])
        for (marker, line) in zip(dl.markers, [4, 6]) {
            let m = try XCTUnwrap(a.markers.first { $0.range == marker }, "a marker for \(marker)")
            XCTAssertEqual(m.flags, [], "a plain marker (no new style flag)")
            XCTAssertEqual(m.reveal, a.lines[line].contentRange, "it reveals with its line")
        }
        // Hidden off its line, shown on it.
        let hiddenAway = a.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0))
        let onLine = a.hiddenMarkerIndices(selection: NSRange(location: first + 4, length: 0))
        let index = try XCTUnwrap(a.markers.firstIndex { $0.range == dl.markers[0] })
        XCTAssertTrue(hiddenAway.contains(index))
        XCTAssertFalse(onLine.contains(index))
        XCTAssertTrue(onLine.contains(try XCTUnwrap(a.markers.firstIndex { $0.range == dl.markers[1] })), "the other definition's marker stays hidden")
    }

    func testTheMarkerTakesTheTabOrUpToFourSpaces() throws {
        for (text, length) in [("A\n:\tx", 2), ("A\n:    x", 5), ("A\n: x", 2), ("> A\n> :  x", 3), ("- A\n  : x", 2)] {
            let dl = try XCTUnwrap(MarkdownAnalyzer.analyze(text).definitionLists.first, text.debugDescription)
            XCTAssertEqual(dl.markers.first?.length, length, text.debugDescription)
            XCTAssertEqual(NSString(string: text).substring(with: dl.markers[0]).first, ":", text.debugDescription)
        }
    }

    func testRolesInAQuoteAndAListItemAndUnderATable() throws {
        let quoted = MarkdownAnalyzer.analyze("> Apple\n> : A fruit")
        XCTAssertEqual(quoted.lines.map(\.definition), [.term, .definition])
        XCTAssertEqual(quoted.lines.map(\.quoteDepth), [1, 1])
        let item = MarkdownAnalyzer.analyze("- Apple\n  : A fruit")
        XCTAssertEqual(item.lines.map(\.definition), [.term, .definition])
        // Text straight under a table ends it (DW-025); a definition list there keeps the document's line numbers.
        let tail = MarkdownAnalyzer.analyze("| a |\n| - |\n| 1 |\nApple\n: A fruit")
        XCTAssertEqual(tail.lines.map(\.definition), [.none, .none, .none, .term, .definition])
        let marker = try XCTUnwrap(tail.definitionLists.first?.markers.first)
        XCTAssertEqual(marker.location, NSString(string: "| a |\n| - |\n| 1 |\nApple\n: A fruit").range(of: ": A").location)
    }

    func testSetextHeadingsTablesAndListsAreUnchanged() {
        let setext = MarkdownAnalyzer.analyze("Term\n: def\n===")
        XCTAssertEqual(setext.headings.count, 1)
        XCTAssertTrue(setext.definitionLists.isEmpty)
        XCTAssertEqual(MarkdownAnalyzer.analyze("| a | b |\n| --- | --- |\n| : x | y |").tables.count, 1)
        XCTAssertEqual(exported("- a\n- b"), "<ul>\n<li>a</li>\n<li>b</li>\n</ul>\n")
    }

    func testAdversarialInputsNeverCrash() {
        var rng = SystemRandomNumberGenerator()
        let pieces = ["Term", ":", ": ", ":\t", "  ", "    ", "\n", "\n\n", "> ", "- ", "*", "**", "`", "\\", "[!NOTE]", "x", "| a |", "\r\n"]
        for _ in 0..<300 {
            let text = (0..<Int.random(in: 1...30, using: &rng)).map { _ in pieces.randomElement(using: &rng)! }.joined()
            let a = MarkdownAnalyzer.analyze(text)
            for dl in a.definitionLists {
                for r in dl.terms + dl.definitions { XCTAssertTrue(r.lowerBound >= 0 && r.upperBound < a.lines.count, text.debugDescription) }
                for m in dl.markers { XCTAssertTrue(NSMaxRange(m) <= a.length, text.debugDescription) }
            }
            let body = exported(text)
            XCTAssertEqual(count("<dt>", in: body) + count("<dd>", in: body),
                           a.definitionLists.reduce(0) { $0 + $1.terms.count + $1.definitions.count }, text.debugDescription)
        }
    }

    // MARK: With footnotes (rebase onto true footnotes)

    /// A reference in a term or a definition, and a definition list inside a note's body: the editor and the export count the same
    /// terms and definitions, the reference stays a footnote link, and the definition's own lines carry the roles.
    func testFootnotesAndDefinitionListsAgree() throws {
        let cases: [(String, Int, Int)] = [
            ("Term[^1]\n: A definition with a note[^2].\n\n[^1]: On the term.\n[^2]: On the definition.\n", 1, 1),
            ("Text with a note[^n].\n\n[^n]: Apple\n    : A fruit.\n", 1, 1),
            ("Apple\n: A fruit[^a].\n\nPear\n: Another[^a].\n\n[^a]: Both.\n", 2, 2),
            ("Apple\n: [^b] first, *then*[^c] more.\n\n[^b]: B.\n[^c]: C.\n", 1, 1),
            ("> Apple\n> : In a quote[^q].\n\n[^q]: Q.\n", 1, 1),
            ("- Apple\n  : In an item[^i].\n\n[^i]: I.\n", 1, 1),
        ]
        for (text, terms, definitions) in cases {
            let a = MarkdownAnalyzer.analyze(text)
            let editor = editorCounts(a)
            XCTAssertEqual(editor.terms, terms, text.debugDescription)
            XCTAssertEqual(editor.definitions, definitions, text.debugDescription)
            let body = exported(text)
            XCTAssertEqual(count("<dt>", in: body), editor.terms, body.debugDescription)
            XCTAssertEqual(count("<dd>", in: body), editor.definitions, body.debugDescription)
            XCTAssertEqual(count("class=\"footnote-ref\"", in: body), a.footnotes.references.filter { $0.occurrence > 0 }.count,
                           "every reference is a link: \(body.debugDescription)")
            XCTAssertFalse(body.contains("[^") || body.contains("&#xE003;") || body.contains("\u{E003}"), "no reference left as text: \(body.debugDescription)")
            for l in a.definitionLists {
                for t in l.terms { for i in t { XCTAssertEqual(a.lines[i].definition, .term, "\(text.debugDescription) line \(i)") } }
                for d in l.definitions { for i in d { XCTAssertEqual(a.lines[i].definition, .definition, "\(text.debugDescription) line \(i)") } }
            }
        }
    }
}

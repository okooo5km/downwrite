import XCTest
@testable import DownwriteCore
#if canImport(Glibc)
import Glibc
#endif

/// `:shortcode:` emoji (E1, E2, E5, E6): the scanner, what the analyzer records, titles and anchors, and the export, which takes the
/// analyzer's decision. The corpus is `Tests/Fixtures/emoji.md`.
final class EmojiTests: XCTestCase {
    struct Row {
        var id: String
        /// The emoji the row shows, in order; empty for `literal`.
        var expected: [String]
        var source: String
    }

    static func fixture(file: StaticString = #filePath) throws -> String {
        let url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/emoji.md")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// One row per `## <id> <expected>` heading; the text before the first such heading is not a row.
    static func rows(file: StaticString = #filePath) throws -> [Row] {
        var rows: [Row] = []
        var current: (id: String, expected: [String], lines: [String])?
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
                case 2 where parts[1] == "literal": current = (parts[0], [], [])
                case 3 where parts[1] == "emoji": current = (parts[0], parts[2].map(String.init), [])
                default: preconditionFailure("bad row heading in emoji.md: \(line)")
                }
            } else {
                current?.lines.append(line)
            }
        }
        close()
        return rows
    }

    private func exported(_ text: String) -> DocumentHTML.Prepared {
        DocumentHTML.prepare(text, options: .init(target: .screen, documentName: "doc.md"))
    }

    private func slice(_ text: String, _ r: NSRange) -> String { NSString(string: text).substring(with: r) }

    private func count(_ needle: String, in hay: String) -> Int { hay.components(separatedBy: needle).count - 1 }

    /// The export has exactly the emoji the analyzer recorded, plus any the source already had (a literal `:tada:` can still come out
    /// of `\\:tada:` or `&#58;tada:`, so the shortcode text itself is not counted).
    private func assertParity(_ text: String, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let a = MarkdownAnalyzer.analyze(text)
        let body = exported(text).body
        for e in Set(a.emoji.map(\.emoji)) {
            let expected = count(e, in: text) + a.emoji.filter { $0.emoji == e }.count
            XCTAssertEqual(count(e, in: body), expected, "\(label): \(e) in \(body.debugDescription)", file: file, line: line)
        }
    }

    // MARK: The scanner

    private func scan(_ s: String) -> [String] {
        Emoji.shortcodes(in: Array(s.utf16)).map { NSString(string: s).substring(with: $0.range) }
    }

    func testTheScannerFindsNamesBetweenColons() {
        XCTAssertEqual(scan("Party :tada:"), [":tada:"])
        XCTAssertEqual(scan(":smile::smile:"), [":smile:", ":smile:"])
        XCTAssertEqual(scan(":+1: :-1:"), [":+1:", ":-1:"])
        XCTAssertEqual(scan("::smile:"), [":smile:"], "an empty name is no shortcode, and its second colon may open one")
        XCTAssertEqual(scan(":nope:smile:"), [], "a miss resumes at its closing colon, which has a letter before it")
        XCTAssertEqual(scan(":nope: :smile:"), [":smile:"])
        XCTAssertEqual(Emoji.shortcodes(in: Array(":tada:".utf16)).map(\.emoji), ["\u{1F389}"])
    }

    func testTheBoundariesAreNotASCIILettersOrDigits() {
        XCTAssertEqual(scan("foo:smile:bar"), [])
        XCTAssertEqual(scan("a:smile:"), [])
        XCTAssertEqual(scan(":smile:a"), [])
        XCTAssertEqual(scan("1:smile:"), [])
        XCTAssertEqual(scan(":smile:1"), [])
        XCTAssertEqual(scan("10:30:45"), [])
        XCTAssertEqual(scan("a:b:c"), [])
        XCTAssertEqual(scan("é:smile:é"), [":smile:"], "only ASCII letters and digits are boundaries")
        XCTAssertEqual(scan("_:smile:_"), [":smile:"])
    }

    func testAnOddRunOfBackslashesEscapesTheOpeningColon() {
        XCTAssertEqual(scan("\\:smile:"), [])
        XCTAssertEqual(scan("\\\\:smile:"), [":smile:"])
        XCTAssertEqual(scan("\\\\\\:smile:"), [])
        XCTAssertEqual(scan("\\:smile::tada:"), [":tada:"], "the escaped one's closing colon cannot open (a letter is before it)")
    }

    func testNamesAreCaseSensitiveAndBounded() {
        XCTAssertEqual(scan(":SMILE: :Smile:"), [])
        XCTAssertEqual(scan(":" + String(repeating: "a", count: 200) + ":"), [])
        XCTAssertEqual(scan(": smile:"), [])
        XCTAssertEqual(scan(":smile :"), [])
    }

    func testRangesAreUTF16() {
        let s = "😀:smile:😀"
        let hits = Emoji.shortcodes(in: Array(s.utf16))
        XCTAssertEqual(hits.map(\.range), [NSRange(location: 2, length: 7)])
    }

    func testTheScannerIsLinearOnAWallOfColons() {
        let wall = Array(String(repeating: ":", count: 200_000).utf16)
        XCTAssertEqual(Emoji.shortcodes(in: wall).count, 0)
        let names = Array(String(repeating: ":a", count: 100_000).utf16)
        XCTAssertEqual(Emoji.shortcodes(in: names).count, 0)
    }

    // MARK: The corpus

    func testEveryRowShowsTheEmojiTheFileSays() throws {
        let rows = try Self.rows()
        XCTAssertGreaterThanOrEqual(rows.count, 48, "the fixture lost rows")
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "row ids must be unique")
        for row in rows {
            let a = MarkdownAnalyzer.analyze(row.source + "\n")
            XCTAssertEqual(a.emoji.map(\.emoji), row.expected, "row \(row.id)\n\(row.source)")
        }
    }

    func testCRLFRowsShowTheSame() throws {
        for row in try Self.rows() {
            let crlf = row.source.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n"
            let a = MarkdownAnalyzer.analyze(crlf)
            XCTAssertEqual(a.emoji.map(\.emoji), row.expected, "row \(row.id) with CRLF")
            for span in a.emoji {
                XCTAssertEqual(Emoji.table[String(slice(crlf, span.range).dropFirst().dropLast())], span.emoji, row.id)
            }
        }
    }

    func testTheWholeFixtureShowsEveryRowsEmojiInOrder() throws {
        let rows = try Self.rows()
        XCTAssertEqual(MarkdownAnalyzer.analyze(try Self.fixture()).emoji.map(\.emoji), rows.flatMap(\.expected))
    }

    /// Each shortcode is one marker with the same range that reveals exactly while the selection touches it (inclusive).
    func testEachShortcodeIsAMarkerThatRevealsOnTouch() {
        let s = "a :tada: b\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.emoji, [EmojiSpan(range: NSRange(location: 2, length: 6), emoji: "\u{1F389}")])
        let i = a.markers.firstIndex { $0.range == NSRange(location: 2, length: 6) }!
        XCTAssertEqual(a.markers[i].reveal, NSRange(location: 2, length: 6))
        XCTAssertEqual(a.markers[i].flags, [])
        XCTAssertTrue(a.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)).contains(i))
        for caret in 2...8 { XCTAssertFalse(a.hiddenMarkerIndices(selection: NSRange(location: caret, length: 0)).contains(i), "caret \(caret)") }
        XCTAssertTrue(a.hiddenMarkerIndices(selection: NSRange(location: 9, length: 0)).contains(i))
    }

    func testEmojiSpansAreInDocumentOrderAndOnTheirLines() throws {
        let text = try Self.fixture()
        let a = MarkdownAnalyzer.analyze(text)
        XCTAssertEqual(a.emoji.map(\.range.location), a.emoji.map(\.range.location).sorted())
        for (k, span) in a.emoji.enumerated() {
            let line = a.lineIndex(at: span.range.location)
            XCTAssertTrue(a.emojiIndices(onLine: line).contains(k))
            XCTAssertLessThanOrEqual(NSMaxRange(span.range), NSMaxRange(a.lines[line].contentRange), "a shortcode never spans lines")
        }
        var total = 0
        for l in a.lines.indices { total += a.emojiIndices(onLine: l).count }
        XCTAssertEqual(total, a.emoji.count)
        XCTAssertEqual(a.emojiIndices(onLine: 0), 0..<0)
    }

    /// In a table shown as Markdown source every marker stays visible (spec correction 2), the shortcode too; a grid cell hides it.
    func testATableShowsTheShortcodeAsSourceAndItsCellAsAnEmoji() {
        let s = "> | a | b |\n> | --- | --- |\n> | :tada: | x |\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.emoji.count, 1)
        let i = a.markers.firstIndex { $0.range == a.emoji[0].range }!
        XCTAssertFalse(a.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)).contains(i))
        let cell = MarkdownAnalyzer.analyzeTableCell("x :tada: y")
        XCTAssertEqual(cell.emoji, [EmojiSpan(range: NSRange(location: 2, length: 6), emoji: "\u{1F389}")])
        let j = cell.markers.firstIndex { $0.range == NSRange(location: 2, length: 6) }!
        XCTAssertTrue(cell.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)).contains(j))
    }

    // MARK: Titles and anchors (E6)

    func testHeadingTitlesShowTheEmojiAndAnchorsKeepTheShortcode() {
        let s = "# Party :tada: time\n\n## :+1: **Done** :white_check_mark:\n\n### 10:30:45 :nope:\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.headings.map(\.plainTitle), ["Party \u{1F389} time", "\u{1F44D} Done \u{2705}", "10:30:45 :nope:"])
        XCTAssertEqual(a.headings.map(\.title), ["Party :tada: time", ":+1: **Done** :white_check_mark:", "10:30:45 :nope:"])
        XCTAssertEqual(HeadingAnchor.slug(a.headings[0].title), "party-tada-time", "anchors come from the title as written")
        let rows = TableOfContents(headings: a.headings).rows
        XCTAssertEqual(rows.map(\.title), ["Party \u{1F389} time", "\u{1F44D} Done \u{2705}", "10:30:45 :nope:"])
        let html = exported(s).body
        XCTAssertTrue(html.contains("<h1 id=\"party-tada-time\">Party \u{1F389} time</h1>"), html)
        XCTAssertEqual(exported(s).title, "Party \u{1F389} time")
    }

    // MARK: The export (E5)

    func testTheSpecsReferenceRows() {
        XCTAssertEqual(exported("Party :tada:\n").body, "<p>Party \u{1F389}</p>\n")
        XCTAssertEqual(exported("`:tada:`\n").body, "<p><code>:tada:</code></p>\n")
        XCTAssertEqual(exported("at 10:30:45\n").body, "<p>at 10:30:45</p>\n")
        XCTAssertEqual(exported(":not_a_name:\n").body, "<p>:not_a_name:</p>\n")
        XCTAssertEqual(exported("\\:smile:\n").body, "<p>:smile:</p>\n")
        XCTAssertEqual(exported("![a :tada:](p.png)\n").body.contains("alt=\"a \u{1F389}\""), true)
    }

    func testEditorAndExportAgreeOnEveryRow() throws {
        for row in try Self.rows() {
            for (label, text) in [("LF", row.source + "\n"), ("CRLF", row.source.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n")] {
                assertParity(text, "row \(row.id) (\(label))")
                let a = MarkdownAnalyzer.analyze(text)
                if row.expected.isEmpty {
                    XCTAssertEqual(a.emoji.count, 0)
                    let body = exported(text).body
                    for e in ["\u{1F389}", "\u{1F604}"] {
                        XCTAssertEqual(count(e, in: body), count(e, in: text), "row \(row.id) (\(label)) has no emoji of its own: \(body)")
                    }
                }
            }
        }
        assertParity(try Self.fixture(), "whole fixture")
    }

    func testFrontMatterIsNeverScannedAndItsCutStillHolds() {
        let s = "---\ntitle: :tada:\n---\n\nBody :tada:\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.emoji.count, 1)
        XCTAssertEqual(exported(s).body, "<p>Body \u{1F389}</p>\n")
        let toml = "+++\ntitle = \":tada:\"\n+++\nBody :smile:\n"
        XCTAssertEqual(exported(toml).body, "<p>Body \u{1F604}</p>\n")
    }

    /// Spec correction 4, class one: a `*` or `_` right against a shortcode. The emoji is not punctuation to cmark, so the flanking
    /// rule can read the delimiter differently in the export than around `:tada:` in the editor. Pinned, not fixed.
    func testPinnedEmphasisRightAgainstAShortcode() {
        let s = "a*:tada:*b\n"
        XCTAssertEqual(MarkdownAnalyzer.analyze(s).emoji.count, 1)
        XCTAssertEqual(exported(s).body, "<p>a<em>\u{1F389}</em>b</p>\n")
        XCTAssertFalse(MarkdownAnalyzer.analyze(s).spans.contains { $0.flags.contains(.italic) },
                       "the editor reads `*:` as not left-flanking after a letter, so no emphasis there")
    }

    /// Spec correction 4, class two: a shortcode inside a reference link's label. The label no longer matches its definition once
    /// the emoji is in, so the export shows the brackets. Pinned, not fixed.
    func testPinnedShortcodeInAReferenceLabel() {
        let s = "[:tada:]\n\n[:tada:]: https://example.com\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.emoji.count, 1)
        XCTAssertEqual(a.links.count, 1, "the editor sees the link")
        XCTAssertEqual(exported(s).body, "<p>[\u{1F389}]</p>\n")
    }

    /// 300 random documents of shortcodes, escapes, entities, emphasis, code and links: wherever the editor shows an emoji the
    /// export has it and nowhere else, except the two pinned classes, which the generator avoids (no `*`/`_` against a colon, no
    /// reference definitions).
    func testRandomDocumentsAgree() {
        var seed: UInt64 = 0x5EED_E3011
        func next() -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int(truncatingIfNeeded: seed >> 33)
        }
        let pieces = [":tada:", ":smile:", ":+1:", ":nope:", "\\:smile:", "\\\\:tada:", "&#58;tada:", "a:b", "10:30", "`:tada:`", "*x* ", "**y** ",
                      "[t :smile:](u) ", "![:tada:](p.png) ", "<b>:tada:</b> ", "<https://e.com/:tada:> ", "https://e.com/:x: ", " ", " ", "\n",
                      "\n\n", "# ", "> ", "- ", "word", "é", "😀", "~~:tada:~~ ", "==:smile:== ", "$x$ ", ":", "::"]
        for n in 0..<300 {
            var doc = ""
            for _ in 0..<(5 + next() % 30) { doc += pieces[next() % pieces.count] }
            assertParity(doc, "random #\(n): \(doc.debugDescription)")
        }
    }

    // MARK: Cost

    private func cpuSeconds() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }

    /// A 2 MB document full of colons costs at most 1.25× the same document with the colons replaced (CPU time of this thread, a
    /// ratio, so a slow runner does not fail it).
    func testColonsCostLittle() {
        let line = "at 10:30:45 a:b:c :not_a_name: ::: x: y :Smile: and some ordinary words here\n"
        let withColons = String(repeating: line, count: 2_000_000 / line.utf16.count)
        let without = withColons.replacingOccurrences(of: ":", with: ";")
        func cost(_ s: String) -> Double {
            var best = Double.infinity
            for _ in 0..<2 {
                let t0 = cpuSeconds()
                _ = MarkdownAnalyzer.analyze(s)
                best = min(best, cpuSeconds() - t0)
            }
            return best
        }
        _ = Emoji.table.count
        let base = cost(without), colons = cost(withColons)
        print("TIMING: emoji colons \(colons)s vs \(base)s without (ratio \(colons / base))")
        XCTAssertLessThanOrEqual(colons / base, 1.25)
    }

    // MARK: With footnotes (rebase onto true footnotes)

    /// A shortcode in a note's body is an emoji in the editor (its span is in the document's coordinates, on the definition's line) and in
    /// the export's notes section; one in a reference's label is not (the reference wins).
    func testShortcodesInFootnotesAgree() throws {
        let text = "Party[^1] :tada: here.\n\n[^1]: A note :rocket: with an emoji.\n"
        let a = MarkdownAnalyzer.analyze(text)
        let ns = NSString(string: text)
        XCTAssertEqual(a.emoji.map { ns.substring(with: $0.range) }, [":tada:", ":rocket:"])
        let body = DocumentHTML.prepare(text, options: .init(target: .screen, documentName: "doc.md")).body
        XCTAssertTrue(body.contains("🎉"), body)
        XCTAssertTrue(body.contains("🚀"), body)
        XCTAssertFalse(body.contains(":rocket:") || body.contains(":tada:"), body)
        XCTAssertTrue(body.contains("footnotes"), "the notes section is there: \(body)")
        XCTAssertEqual(Set(a.emoji.map(\.range.location)).count, a.emoji.count, "no shortcode is recorded twice")
    }
}

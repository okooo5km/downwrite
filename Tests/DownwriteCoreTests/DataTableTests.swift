import XCTest
@testable import DownwriteCore

/// CSV and TSV fences (V1–V6): the parser, its limits, the markup it shares with GFM tables, and the editor's card and the export's
/// `<table>`, which come from the same recogniser. The corpus is `Tests/Fixtures/data-tables.md`.
final class DataTableTests: XCTestCase {
    struct Row {
        var id: String
        /// Rows and columns of the table; nil for `code`.
        var expected: (rows: Int, columns: Int)?
        var source: String
    }

    static func fixture(file: StaticString = #filePath) throws -> String {
        let url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/data-tables.md")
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
                case 2 where parts[1] == "code": current = (parts[0], nil, [])
                case 3 where parts[1] == "table":
                    let n = parts[2].split(separator: "x").compactMap { Int($0) }
                    precondition(n.count == 2, "bad size in data-tables.md: \(line)")
                    current = (parts[0], (n[0], n[1]), [])
                default: preconditionFailure("bad row heading in data-tables.md: \(line)")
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

    /// Rows and columns of the one table in `html` (`<tr>`s, and the header's `<th>`s), or nil when it has no table.
    private func size(_ html: String) -> (rows: Int, columns: Int)? {
        guard count("<table", in: html) == 1 else { return nil }
        return (count("<tr>", in: html), count("<th>", in: html))
    }

    /// Rows (the header included) and columns of the editor's table, counted as `size` counts the export's.
    private func editorSize(_ t: DataTableBlock) -> (rows: Int, columns: Int) { (t.table.rows.count, t.table.columnCount) }

    private func parse(_ s: String, tsv: Bool = false) -> [[String]]? { DataTable.parse(s, tsv: tsv)?.rows }

    // MARK: The corpus

    func testEveryRowIsClassifiedAsTheFileSays() throws {
        let rows = try Self.rows()
        XCTAssertGreaterThanOrEqual(rows.count, 31, "the fixture lost rows")
        for row in rows {
            let a = MarkdownAnalyzer.analyze(row.source)
            if let e = row.expected {
                XCTAssertEqual(a.dataTables.count, 1, "\(row.id): one data table")
                guard let got = a.dataTables.first.map(editorSize) else { XCTFail("\(row.id): no table"); continue }
                XCTAssertEqual(got.rows, e.rows, "\(row.id): rows")
                XCTAssertEqual(got.columns, e.columns, "\(row.id): columns")
            } else {
                XCTAssertTrue(a.dataTables.isEmpty, "\(row.id): an ordinary code block")
            }
        }
    }

    func testEditorAndExportAgreeOnEveryRow() throws {
        for row in try Self.rows() {
            let a = MarkdownAnalyzer.analyze(row.source)
            let body = exported(row.source)
            let editor = a.dataTables.first.map(editorSize)
            let export = size(body)
            XCTAssertEqual(editor?.rows, export?.rows, "\(row.id): rows\n\(body)")
            XCTAssertEqual(editor?.columns, export?.columns, "\(row.id): columns\n\(body)")
            if row.expected == nil, row.id != "mermaid-untouched" {
                XCTAssertTrue(body.contains("<pre><code"), "\(row.id): stays a code block in the export\n\(body)")
            }
        }
    }

    func testTheWholeFixtureAgreesToo() throws {
        let text = try Self.fixture()
        let tables = MarkdownAnalyzer.analyze(text).dataTables.count
        XCTAssertEqual(tables, try Self.rows().filter { $0.expected != nil }.count)
        XCTAssertEqual(count("<table", in: exported(text)), tables)
    }

    func testTheCardCollapsesItsWholeFenceAndShowsTheTable() throws {
        let text = "intro\n\n```csv\na,b\n1,\"x,y\"\n```\n\nafter\n"
        let a = MarkdownAnalyzer.analyze(text)
        let t = try XCTUnwrap(a.dataTables.first)
        XCTAssertEqual(t.firstLine, 2)
        XCTAssertEqual(t.lastLine, 5)
        XCTAssertEqual((text as NSString).substring(with: t.range), "```csv\na,b\n1,\"x,y\"\n```")
        let blocks = a.previewBlocks
        XCTAssertEqual(blocks.count, 1)
        XCTAssertEqual(blocks.first?.kind, .dataTable(t.table))
        XCTAssertEqual(blocks.first?.reveal, t.range)
        XCTAssertEqual(blocks.first?.firstLine, 2)
        XCTAssertEqual(blocks.first?.lastLine, 5)
        XCTAssertEqual(t.table.rows, [["a", "b"], ["1", "x,y"]])
        // The code block keeps everything else a code block has: its copy control and its look.
        XCTAssertEqual(a.codeBlocks.first?.text, "a,b\n1,\"x,y\"")
        XCTAssertEqual(a.lines[3].kind, .codeBlock)
    }

    func testCardsComeInDocumentOrderWithTheOtherPreviews() {
        let text = "```csv\na\n```\n\n```mermaid\ngraph TD\n```\n\n```tsv\nb\n```\n"
        let blocks = MarkdownAnalyzer.analyze(text).previewBlocks
        XCTAssertEqual(blocks.map(\.firstLine), [0, 4, 8])
    }

    // MARK: The parser (RFC 4180 for CSV)

    func testQuotedFieldsDoubledQuotesAndLineBreaksInsideQuotes() {
        XCTAssertEqual(parse("a,b\n1,\"x,y\"\n"), [["a", "b"], ["1", "x,y"]])
        XCTAssertEqual(parse("\"say \"\"hi\"\"\",2"), [["say \"hi\"", "2"]])
        XCTAssertEqual(parse("\"\"\"\""), [["\""]])
        XCTAssertEqual(parse("\"one\ntwo\",x\n"), [["one\ntwo", "x"]])
        XCTAssertEqual(parse("\"one\r\ntwo\",x\r\n"), [["one\r\ntwo", "x"]])
        XCTAssertEqual(parse("a,\"\",c"), [["a", "", "c"]])
    }

    func testCRLFAndCREndRecordsOutsideQuotes() {
        XCTAssertEqual(parse("a,b\r\n1,2\r\n"), [["a", "b"], ["1", "2"]])
        XCTAssertEqual(parse("a,b\r1,2\r"), [["a", "b"], ["1", "2"]])
        XCTAssertEqual(parse("a,b\r\n\r\n\r\n"), [["a", "b"]])
    }

    func testTextAfterAClosingQuoteAndAQuoteInsideAFieldAreKept() {
        XCTAssertEqual(parse("\"a\"b,c"), [["ab", "c"]])
        XCTAssertEqual(parse("a\"b,c"), [["a\"b", "c"]])
        XCTAssertEqual(parse(" \"a\",c"), [[" \"a\"", "c"]], "a quote that does not start the field is literal")
    }

    func testAnUnterminatedQuoteRunsToTheEndOfTheBlock() {
        XCTAssertEqual(parse("a,b\n\"open,2\n3,4\n"), [["a", "b"], ["open,2\n3,4\n", ""]])
        XCTAssertEqual(parse("\""), [[""]], "a lone quote is one empty quoted cell")
    }

    func testTSVSplitsOnTabsAndItsQuotesAreLiteral() {
        XCTAssertEqual(parse("a\tb\n\"x\"\ty,z\n", tsv: true), [["a", "b"], ["\"x\"", "y,z"]])
        XCTAssertEqual(parse("\"a\tb\"\n", tsv: true), [["\"a", "b\""]])
        XCTAssertEqual(parse("a,b\n", tsv: true), [["a,b"]])
    }

    func testRaggedRowsArePaddedToTheWidestRow() {
        XCTAssertEqual(parse("a,b,c\n1\n1,2\n"), [["a", "b", "c"], ["1", "", ""], ["1", "2", ""]])
        XCTAssertEqual(parse("a\n1,2,3\n"), [["a", "", ""], ["1", "2", "3"]])
    }

    func testTrailingEmptyLinesAreIgnoredAndInnerOnesAreRows() {
        XCTAssertEqual(parse("a,b\n1,2\n\n\n"), [["a", "b"], ["1", "2"]])
        XCTAssertEqual(parse("a\n\nb\n"), [["a"], [""], ["b"]])
        XCTAssertEqual(parse("a\n\"\"\n"), [["a"], [""]], "a quoted empty cell is a row, not a blank line")
    }

    func testABlankBodyIsNoTable() {
        XCTAssertNil(parse(""))
        XCTAssertNil(parse("\n"))
        XCTAssertNil(parse("  \n\t\n\r\n"))
        XCTAssertNil(parse("", tsv: true))
    }

    func testTheInfoStringsFirstWordDecidesInAnyASCIICase() {
        XCTAssertEqual(DataTableSyntax.isTSV(info: "csv"), false)
        XCTAssertEqual(DataTableSyntax.isTSV(info: "CsV title=x"), false)
        XCTAssertEqual(DataTableSyntax.isTSV(info: "tsv"), true)
        XCTAssertEqual(DataTableSyntax.isTSV(info: "TSV\tx"), true)
        XCTAssertEqual(DataTableSyntax.isTSV(info: "csv{.x}"), false)
        XCTAssertNil(DataTableSyntax.isTSV(info: nil))
        XCTAssertNil(DataTableSyntax.isTSV(info: ""))
        XCTAssertNil(DataTableSyntax.isTSV(info: "csvx"))
        XCTAssertNil(DataTableSyntax.isTSV(info: "x csv"))
        XCTAssertNil(DataTableSyntax.isTSV(info: "c\u{0455}v"), "a Cyrillic letter is not ASCII")
    }

    // MARK: Limits (V3): at the limit a table, one past it a code block, in the editor and the export alike

    private func fence(_ body: String) -> String { "```csv\n" + body + "```\n" }

    private func assertTable(_ body: String, _ isTable: Bool, _ what: String, line: UInt = #line) {
        XCTAssertEqual(DataTable.parse(body, tsv: false) != nil, isTable, what, line: line)
        let doc = fence(body)
        XCTAssertEqual(MarkdownAnalyzer.analyze(doc).dataTables.count, isTable ? 1 : 0, "editor: \(what)", line: line)
        let html = exported(doc)
        XCTAssertEqual(count("<table", in: html), isTable ? 1 : 0, "export: \(what)", line: line)
        XCTAssertEqual(html.contains("<pre><code"), !isTable, "export keeps a code block: \(what)", line: line)
    }

    func testRowLimit() {
        let rows = (0..<DataTable.maxRows).map { "\($0),x\n" }.joined()
        assertTable(rows, true, "2,000 rows")
        assertTable(rows + "y,z\n", false, "2,001 rows")
        assertTable(rows + "\n\n\n", true, "2,000 rows and trailing empty lines")
    }

    func testColumnLimit() {
        let cells = (0..<DataTable.maxColumns).map { "c\($0)" }
        assertTable(cells.joined(separator: ",") + "\n1\n", true, "64 columns")
        assertTable(cells.joined(separator: ",") + ",c64\n1\n", false, "65 columns")
        assertTable("a\n" + (cells + ["c64"]).joined(separator: ",") + "\n", false, "65 columns in a later row")
    }

    func testSizeLimit() {
        // 1,024 lines of 256 bytes is exactly 256 KB.
        let line = String(repeating: "x", count: 255) + "\n"
        let exact = String(repeating: line, count: 1_024)
        XCTAssertEqual(exact.utf8.count, DataTable.maxBytes)
        assertTable(exact, true, "256 KB")
        assertTable("x" + exact, false, "256 KB and one byte")
        XCTAssertNil(DataTable.parse(String(repeating: "\u{E9}", count: DataTable.maxBytes / 2 + 1), tsv: false), "bytes are UTF-8 bytes")
    }

    // MARK: Random input (V6)

    private struct Generator {
        var state: UInt64
        mutating func next() -> Int {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Int(truncatingIfNeeded: state >> 33)
        }
    }

    /// 1,000 random strings from the characters that matter to the parser: each parses (or is blank) in bounded time, and every table it
    /// gives is rectangular, within the limits and never empty.
    func testRandomInputAlwaysParsesUnderAWatchdog() {
        let alphabet: [String] = ["a", "b", ",", "\"", "\"\"", "\r", "\n", "\r\n", "\t", " ", "\u{E9}", "\u{1F600}", "\u{0}", "\\", "x,y"]
        let done = expectation(description: "1,000 random inputs parsed")
        var failures: [String] = []
        DispatchQueue.global().async {
            var g = Generator(state: 0xC5F)
            for n in 0..<1_000 {
                var s = ""
                for _ in 0..<(g.next() % 400) { s += alphabet[g.next() % alphabet.count] }
                for tsv in [false, true] {
                    guard let t = DataTable.parse(s, tsv: tsv) else { continue }
                    if t.rows.isEmpty || t.rows.count > DataTable.maxRows || t.columnCount == 0 || t.columnCount > DataTable.maxColumns
                        || t.rows.contains(where: { $0.count != t.columnCount }) {
                        failures.append("#\(n) tsv=\(tsv): \(s.debugDescription)")
                    }
                    _ = DataTableCard.shown(t)
                }
            }
            done.fulfill()
        }
        wait(for: [done], timeout: 60)
        XCTAssertEqual(failures, [])
    }

    /// RFC 4180 writing, quoting a cell only when it needs it (or when it is the only, empty cell of its row, which would be a blank line).
    private func written(_ rows: [[String]], crlf: Bool) -> String {
        rows.map { row in
            row.map { cell -> String in
                let needs = cell.contains { $0 == "," || $0 == "\"" || $0 == "\n" || $0 == "\r" || $0 == "\r\n" } || (row.count == 1 && cell.isEmpty)
                    || cell.hasPrefix("\"")
                return needs ? "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : cell
            }.joined(separator: ",")
        }.joined(separator: crlf ? "\r\n" : "\n") + (crlf ? "\r\n" : "\n")
    }

    func testThreeHundredRandomTablesRoundTripThroughRFC4180() {
        let pieces = ["a", "B", "7", " ", ",", "\"", "\"\"", "\n", "\r\n", "x y", "\u{E9}", "\u{1F600}", "\t", ""]
        var g = Generator(state: 0x4180)
        for n in 0..<300 {
            let columns = 1 + g.next() % 6, count = 1 + g.next() % 8
            var rows: [[String]] = []
            for _ in 0..<count {
                rows.append((0..<columns).map { _ in (0..<(g.next() % 4)).map { _ in pieces[g.next() % pieces.count] }.joined() })
            }
            // A last row of empty cells written without quotes would be a trailing blank line, which is dropped by design.
            let text = written(rows, crlf: n % 3 == 0)
            if text.unicodeScalars.allSatisfy({ $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }) {
                XCTAssertNil(parse(text), "#\(n): a blank body is no table: \(text.debugDescription)")
            } else {
                XCTAssertEqual(parse(text), rows, "#\(n): \(text.debugDescription)")
            }
        }
    }

    // MARK: Markup (V5): the same as a GFM table's, escaped

    func testTheMarkupIsAGFMTablesForTheSameCells() {
        let gfm = "| name | note |\n| --- | --- |\n| Ann & Bo | 3 > 2 |\n| x | |\n"
        let csv = "```csv\nname,note\nAnn & Bo,3 > 2\nx,\n```\n"
        XCTAssertEqual(exported(csv), exported(gfm))
        let headerOnly = exported("```csv\na,b\n```\n")
        XCTAssertEqual(headerOnly, exported("| a | b |\n| - | - |\n"))
        XCTAssertFalse(headerOnly.contains("<tbody>"))
    }

    func testAWideTableGetsNoWeightsLikeAGFMTable() {
        let cells = (1...40).map { "c\($0)" }
        let csv = "```csv\n" + cells.joined(separator: ",") + "\n```\n"
        let gfm = "|" + cells.joined(separator: "|") + "|\n|" + cells.map { _ in "-" }.joined(separator: "|") + "|\n"
        XCTAssertEqual(exported(csv), exported(gfm))
        XCTAssertFalse(exported(csv).contains("--w1"))
    }

    func testColumnWeightsAreTheLongestLineWithinFourAndForty() {
        XCTAssertEqual(PrintStyle.columnWeights([1, 10, 99]), "--w1:4;--w2:10;--w3:40")
        XCTAssertEqual(PrintStyle.columnWeights([]), "")
        XCTAssertEqual(PrintStyle.columnWeights([Int](repeating: 5, count: PrintStyle.maxWeightedColumns)).components(separatedBy: ";").count,
                       PrintStyle.maxWeightedColumns)
        XCTAssertEqual(PrintStyle.columnWeights([Int](repeating: 5, count: PrintStyle.maxWeightedColumns + 1)), "")
        let t = DataTable(rows: [["ab", "x"], ["line one\nlonger line two", ""]])
        XCTAssertTrue(DataTableHTML.table(t).contains("style=\"--w1:15;--w2:4\""), "a cell's longest line decides")
    }

    func testCellsArePlainTextEscapedAndALineBreakIsABreak() {
        let html = exported("```csv\n<script>alert(1)</script>,\"a\nb\"\n**x**,`y`\n```\n")
        XCTAssertFalse(html.contains("<script"), html)
        XCTAssertTrue(html.contains("<th>&lt;script&gt;alert(1)&lt;/script&gt;</th><th>a<br>b</th>"), html)
        XCTAssertTrue(html.contains("<td>**x**</td><td>`y`</td>"), html)
        // The editor's card draws the cells as text (no HTML is ever made of them), so it keeps them exactly as they are.
        let cells = MarkdownAnalyzer.analyze("```csv\n<b>x</b>,\u{E000}\n```\n").dataTables.first?.table.rows
        XCTAssertEqual(cells, [["<b>x</b>", "\u{E000}"]])
    }

    func testASanitiserCannotBeTrickedByACell() {
        // Whatever a cell holds, the export has exactly one table and no tag that came from a cell.
        let nasty = ["</td></tr></table><script>x</script>", "<img src=x onerror=alert(1)>", "\u{E002}<b>", "\"<a href='javascript:x'>\"", "&lt;"]
        for cell in nasty {
            let body = "a\n" + "\"" + cell.replacingOccurrences(of: "\"", with: "\"\"") + "\"\n"
            let html = exported(fence(body))
            XCTAssertEqual(count("<table", in: html), 1, cell)
            XCTAssertEqual(count("</table>", in: html), 1, cell)
            XCTAssertFalse(html.contains("<script") || html.contains("<img") || html.contains("<a "), "\(cell): \(html)")
        }
    }

    // MARK: Cost

    private func cpuSeconds() -> Double {
        var t = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
        return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
    }

    /// The analysis runs on every keystroke: a document with a 2,000-row CSV whose card is not cached (a keystroke in the table) costs at
    /// most 2× the same document with that fence marked `text` (CPU time of this thread, a ratio, so a slow runner does not fail it).
    func testAnalysingALargeCSVCostsLittle() {
        let rows = (0..<DataTable.maxRows).map { "\($0),\"name \($0)\",\($0 * 7),note with \"\"quotes\"\" and, commas\n" }.joined()
        let prose = String(repeating: "Some *ordinary* text with a [link](x) and `code`.\n\n", count: 400)
        let csv = prose + "```csv\n" + rows + "```\n" + prose
        let text = csv.replacingOccurrences(of: "```csv\n", with: "```text\n")
        func cost(_ s: String) -> Double {
            var best = Double.infinity
            for _ in 0..<3 {
                DataTableSyntax.clearCardCache()          // (as while typing in the table: its card is not cached)
                let t0 = cpuSeconds()
                _ = MarkdownAnalyzer.analyze(s)
                best = min(best, cpuSeconds() - t0)
            }
            return best
        }
        XCTAssertEqual(MarkdownAnalyzer.analyze(csv).dataTables.count, 1)
        let base = cost(text), tables = cost(csv)
        print("TIMING: csv analysis \(tables)s vs \(base)s as text (ratio \(tables / base))")
        XCTAssertLessThanOrEqual(tables / base, 2)
    }

    /// A CSV fence inside a footnote's body is a code block on both sides: the editor puts no card in a note (as for Mermaid), so the
    /// export's notes section does not make it a table either.
    func testACSVFenceInAFootnoteIsCodeOnBothSides() {
        let text = "See[^1].\n\n[^1]: The data:\n\n    ```csv\n    a,b\n    1,2\n    ```\n"
        let a = MarkdownAnalyzer.analyze(text)
        XCTAssertTrue(a.dataTables.isEmpty, "no card in a note")
        XCTAssertEqual(a.footnotes.notes.count, 1)
        let body = exported(text)
        XCTAssertFalse(body.contains("<table"), body)
        XCTAssertTrue(body.contains("<pre><code") && body.contains("a,b"), body)
        XCTAssertTrue(exported("```csv\na,b\n1,2\n```\n").contains("<table"), "a top-level fence is a table")
    }
}

import XCTest
@testable import DownwriteCore

/// Subscript (`H~2~O`) and superscript (`x^2^`) shorthand: one rule in Core that the editor and the export both ask. The corpus is
/// `Tests/Fixtures/supsub.md`, one row per `## <id> <expected>` heading.
final class SupSubTests: XCTestCase {
    // MARK: The corpus

    struct Run: Equatable, CustomStringConvertible {
        var kind: String
        var text: String
        var description: String { "\(kind):\"\(text)\"" }
    }

    struct Row {
        var id: String
        var expected: [Run]
        var source: String
    }

    static func rows(file: StaticString = #filePath) throws -> [Row] {
        let url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/supsub.md")
        var rows: [Row] = []
        var current: (id: String, expected: [Run], lines: [String])?
        func close() {
            guard let c = current else { return }
            var lines = c.lines
            while lines.first == "" { lines.removeFirst() }
            while lines.last == "" { lines.removeLast() }
            rows.append(Row(id: c.id, expected: c.expected, source: lines.joined(separator: "\n")))
        }
        let runPattern = try NSRegularExpression(pattern: "(sub|sup|strike):\"([^\"]*)\"")
        for line in try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                close()
                let rest = String(line.dropFirst(3))
                let parts = rest.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                guard let id = parts.first else { preconditionFailure("bad row heading: \(line)") }
                let tail = parts.count == 2 ? String(parts[1]) : ""
                let ns = NSString(string: tail)
                let runs = runPattern.matches(in: tail, range: NSRange(location: 0, length: ns.length)).map {
                    Run(kind: ns.substring(with: $0.range(at: 1)), text: ns.substring(with: $0.range(at: 2)))
                }
                if runs.isEmpty && tail != "none" { preconditionFailure("bad expectation in supsub.md: \(line)") }
                current = (String(id), runs, [])
            } else {
                current?.lines.append(line)
            }
        }
        close()
        return rows
    }

    private static func squash(_ s: String) -> String {
        s.split(whereSeparator: { $0 == " " || $0 == "\n" || $0 == "\t" }).joined(separator: " ")
    }

    /// What the editor makes of `source`: the `.sub`, `.sup` and `.strike` spans in order, each as the text left inside it once every
    /// marker in it is taken away.
    static func editorReading(_ source: String) -> [Run] {
        let analysis = MarkdownAnalyzer.analyze(source)
        let units = Array(source.utf16)
        let spans = analysis.spans.filter { $0.flags == .sub || $0.flags == .sup || $0.flags == .strike }
            .sorted { $0.range.location != $1.range.location ? $0.range.location < $1.range.location : $0.range.length > $1.range.length }
        return spans.map { span in
            var visible: [UInt16] = []
            for p in span.range.location..<NSMaxRange(span.range) where !analysis.markers.contains(where: { NSLocationInRange(p, $0.range) }) {
                visible.append(units[p])
            }
            let kind = span.flags == .sub ? "sub" : span.flags == .sup ? "sup" : "strike"
            return Run(kind: kind, text: squash(String(decoding: visible, as: UTF16.self)))
        }
    }

    /// What the export makes of `source`: the contents of each `<sub>`, `<sup>` and `<del>`, tags removed, in order of their opening tag.
    static func exportReading(_ source: String) -> [Run] {
        let body = DocumentHTML.prepare(source, options: .init(target: .screen, documentName: "doc.md")).body
        let ns = NSString(string: body)
        var out: [Run] = []
        let open = try! NSRegularExpression(pattern: "<(sub|sup|del)>")
        for m in open.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
            let tag = ns.substring(with: m.range(at: 1))
            let from = NSMaxRange(m.range)
            let close = ns.range(of: "</\(tag)>", options: [], range: NSRange(location: from, length: ns.length - from))
            guard close.location != NSNotFound else { XCTFail("unclosed <\(tag)> in \(body)"); continue }
            var inner = ns.substring(with: NSRange(location: from, length: close.location - from))
            inner = inner.replacingOccurrences(of: "<[^>]*>", with: "", options: .regularExpression)
            for (entity, char) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&amp;", "&")] { inner = inner.replacingOccurrences(of: entity, with: char) }
            out.append(Run(kind: tag == "del" ? "strike" : tag, text: squash(inner)))
        }
        return out
    }

    func testCorpusAgreesInEditorAndExport() throws {
        let rows = try Self.rows()
        XCTAssertGreaterThan(rows.count, 30)
        for row in rows {
            XCTAssertEqual(Self.editorReading(row.source), row.expected, "editor, row \(row.id): \(row.source.debugDescription)")
            XCTAssertEqual(Self.exportReading(row.source), row.expected, "export, row \(row.id): \(row.source.debugDescription)")
        }
    }

    // MARK: The rules

    func testSubscriptRule() {
        XCTAssertTrue(SupSubSyntax.isSubscript(open: 1, content: "2"))
        XCTAssertTrue(SupSubSyntax.isSubscript(open: 1, content: "*a*"))
        XCTAssertFalse(SupSubSyntax.isSubscript(open: 1, content: "two words"))
        XCTAssertFalse(SupSubSyntax.isSubscript(open: 1, content: "a\tb"))
        XCTAssertFalse(SupSubSyntax.isSubscript(open: 1, content: "a\nb"))
        XCTAssertFalse(SupSubSyntax.isSubscript(open: 2, content: "x"))
        XCTAssertFalse(SupSubSyntax.isSubscript(open: 1, content: ""))
    }

    func testSuperscriptRule() {
        func runs(_ s: String) -> [String] {
            let ns = NSString(string: s)
            return InlineExtensions.superscripts(in: s).map { ns.substring(with: $0) }
        }
        XCTAssertEqual(runs("x^2^"), ["^2^"])
        XCTAssertEqual(runs("a^b^c^d^"), ["^b^", "^d^"])
        XCTAssertEqual(runs("a^^b"), [])
        XCTAssertEqual(runs("[^1] [^note]:"), [])
        XCTAssertEqual(runs("\\^x^"), [])
        XCTAssertEqual(runs("x^a b^"), [])
        XCTAssertEqual(runs("x^a\u{1}b^"), [])
        XCTAssertEqual(runs("$x^2^$"), [])
        XCTAssertEqual(runs("^²^ and ^日本^"), ["^²^", "^日本^"])
        XCTAssertEqual(InlineExtensions.superscripts(in: "a^b^", noOpen: [1]), [])
    }

    // MARK: Editor look

    func testSubscriptDelimitersHideAndReveal() {
        let text = "H~2~O and ~~gone~~"
        let a = MarkdownAnalyzer.analyze(text)
        let sub = a.spans.first { $0.flags == .sub }
        XCTAssertEqual(sub?.range, NSRange(location: 1, length: 3))
        let delimiters = a.markers.filter { NSIntersectionRange($0.range, NSRange(location: 1, length: 3)).length > 0 }
        XCTAssertEqual(delimiters.map(\.range), [NSRange(location: 1, length: 1), NSRange(location: 3, length: 1)])
        // Caret outside: hidden. Caret touching either end or inside: shown (inclusive, the rule every marker follows).
        func hidden(_ sel: NSRange) -> Int { delimiters.filter { a.hiddenMarkerIndices(selection: sel).contains(a.markers.firstIndex(of: $0)!) }.count }
        XCTAssertEqual(hidden(NSRange(location: 10, length: 0)), 2)
        XCTAssertEqual(hidden(NSRange(location: 0, length: 0)), 2)
        XCTAssertEqual(hidden(NSRange(location: 1, length: 0)), 0)
        XCTAssertEqual(hidden(NSRange(location: 2, length: 0)), 0)
        XCTAssertEqual(hidden(NSRange(location: 4, length: 0)), 0)
        XCTAssertEqual(hidden(NSRange(location: 5, length: 0)), 2)
        // `~~` keeps its own look.
        XCTAssertEqual(a.spans.filter { $0.flags == .strike }.count, 1)
    }

    func testSuperscriptDelimitersHideAndReveal() {
        let text = "x^2^ y"
        let a = MarkdownAnalyzer.analyze(text)
        XCTAssertEqual(a.spans.filter { $0.flags == .sup }.map(\.range), [NSRange(location: 1, length: 3)])
        XCTAssertEqual(a.markers.map(\.range), [NSRange(location: 1, length: 1), NSRange(location: 3, length: 1)])
        XCTAssertEqual(a.hiddenMarkerIndices(selection: NSRange(location: 5, length: 0)), [0, 1])
        XCTAssertEqual(a.hiddenMarkerIndices(selection: NSRange(location: 4, length: 0)), [])
        XCTAssertEqual(a.hiddenMarkerIndices(selection: NSRange(location: 2, length: 0)), [])
    }

    func testHeadingTitlesDropTheDelimiters() {
        let a = MarkdownAnalyzer.analyze("# H~2~O and x^2^\n")
        XCTAssertEqual(a.headings.first?.plainTitle, "H2O and x2")
        XCTAssertEqual(a.headings.first?.title, "H~2~O and x^2^")
    }

    func testNoNewStyleFlagIsNeeded() {
        // The delimiters are plain markers: no marker carries a flag of its own.
        let a = MarkdownAnalyzer.analyze("H~2~O x^2^")
        XCTAssertTrue(a.markers.allSatisfy { $0.flags.isEmpty })
    }

    // MARK: Export

    func testExportWritesSubAndSupWithoutDelimiters() {
        func body(_ s: String) -> String { DocumentHTML.prepare(s, options: .init(documentName: "d.md")).body }
        XCTAssertEqual(body("H~2~O\n"), "<p>H<sub>2</sub>O</p>\n")
        XCTAssertEqual(body("x^2^\n"), "<p>x<sup>2</sup></p>\n")
        XCTAssertEqual(body("~~x~~ ~a b~\n"), "<p><del>x</del> <del>a b</del></p>\n")
        // A line break is whitespace too. (The editor's own ranges for an inline run across lines are cmark's and are not used by it, so
        // this is an export-only case.)
        XCTAssertEqual(body("~a\nb~\n"), "<p><del>a\nb</del></p>\n")
        XCTAssertEqual(body("^*a*^\n"), "<p><em><sup>a</sup></em></p>\n")
        XCTAssertEqual(body("==x^2^==\n"), "<p><mark>x</mark><mark><sup>2</sup></mark></p>\n")
        XCTAssertEqual(body("a^<b>c^\n"), "<p>a^<b>c^</p>\n")
    }

    func testUnsafeTextInsideASuperscriptIsEscaped() {
        let body = DocumentHTML.prepare("^a&b^ ^<x>^\n", options: .init(documentName: "d.md")).body
        XCTAssertEqual(body, "<p><sup>a&amp;b</sup> ^<x>^</p>\n")
    }
}

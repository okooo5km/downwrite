import XCTest
import Markdown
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

    /// The superscript texts the one recogniser finds in the first block of `s` (parsed as both sides parse it).
    private static func superscripts(_ s: String) -> [String] {
        let source = SourceText(s)
        let document = Document(parsing: s)
        guard let first = document.child(at: 0) else { return [] }
        return SupSubSyntax.superscripts(in: first, source: source).map { source.string($0.range) }
    }

    func testSuperscriptRule() {
        XCTAssertEqual(Self.superscripts("x^2^"), ["^2^"])
        XCTAssertEqual(Self.superscripts("a^b^c^d^"), ["^b^", "^d^"])
        XCTAssertEqual(Self.superscripts("a^^b"), [])
        XCTAssertEqual(Self.superscripts("[^1] [^note]:"), [])
        XCTAssertEqual(Self.superscripts("\\^x^"), [])
        XCTAssertEqual(Self.superscripts("x^a b^"), [])
        XCTAssertEqual(Self.superscripts("x^a`b`c^"), [])
        // Both callers parse text whose formulas `MathSyntax` already masked (the corpus's `$x^2^$` rows go through them): a
        // formula's content holds no `^`, and a run around a masked formula, the analyzer's or the export's slot, is refused.
        XCTAssertEqual(Self.superscripts("x^($\u{E005}\u{E005}$)^"), [])
        XCTAssertEqual(Self.superscripts("x^($\u{E003}1\u{E004}$)^"), [])
        XCTAssertEqual(Self.superscripts("x^(5$)^"), ["^(5$)^"], "a lone dollar is text")
        XCTAssertEqual(Self.superscripts("^²^ and ^日本^"), ["^²^", "^日本^"])
        // The link boundary (R2): wholly inside one link's text, or wholly outside every link.
        XCTAssertEqual(Self.superscripts("[a^2^](u)"), ["^2^"])
        XCTAssertEqual(Self.superscripts("x^a[b^c](u)"), [])
        XCTAssertEqual(Self.superscripts("[a^b](u)c^"), [])
        XCTAssertEqual(Self.superscripts("[x](u^2^)"), [])
    }

    func testRunsListSubscriptsAndSuperscriptsInOrder() {
        let s = "H~2~O and x^2^ and ~~gone~~"
        let source = SourceText(s)
        let runs = SupSubSyntax.runs(in: Document(parsing: s).child(at: 0)!, source: source)
        XCTAssertEqual(runs.map(\.kind), [.sub, .sup])
        XCTAssertEqual(runs.map { source.string($0.range) }, ["~2~", "^2^"])
        XCTAssertEqual(runs.map { source.string($0.open) + source.string($0.close) }, ["~~", "^^"])
    }

    // MARK: Beside footnotes

    private static func exportBody(_ source: String) -> String {
        DocumentHTML.prepare(source, options: .init(target: .screen, documentName: "doc.md")).body
    }

    /// With real footnotes the export no longer drops the second of two adjacent references after a superscript (cmark-gfm's reading of
    /// `^2^[^1][^2]` as text): both are notes, numbered and linked both ways, in the editor and the export.
    func testTwoReferencesAfterASuperscriptAreBothNotes() {
        let source = "E=mc^2^[^1][^2] and a^2^+b^2^=c^2^\n\n[^1]: One.\n\n[^2]: Two x^3^.\n"
        let analysis = MarkdownAnalyzer.analyze(source)
        XCTAssertEqual(analysis.footnotes.notes.map(\.number), [1, 2])
        XCTAssertEqual(analysis.footnotes.references.count, 2)
        let html = Self.exportBody(source)
        XCTAssertTrue(html.contains("E=mc<sup>2</sup><sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1\">1</a></sup><sup class=\"footnote-ref\"><a href=\"#fn-2\" id=\"fnref-2\">2</a></sup> and a<sup>2</sup>+b<sup>2</sup>=c<sup>2</sup>"), html)
        XCTAssertTrue(html.contains("<li id=\"fn-1\">\n<p>One. <a href=\"#fnref-1\" class=\"footnote-backref\""), html)
        XCTAssertTrue(html.contains("<li id=\"fn-2\">\n<p>Two x<sup>3</sup>. <a href=\"#fnref-2\" class=\"footnote-backref\""), html)
        XCTAssertFalse(html.contains("[^"), html)
    }

    func testRepeatedReferencesKeepTheirBackLinksBesideSuperscripts() {
        let source = "x^2^[^n] and y^3^[^n] and [^n]^4^\n\n[^n]: Note.\n"
        let html = Self.exportBody(source)
        XCTAssertTrue(html.contains("x<sup>2</sup><sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1\">1</a></sup>"), html)
        XCTAssertTrue(html.contains("y<sup>3</sup><sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1-2\">1</a></sup>"), html)
        XCTAssertTrue(html.contains("<sup class=\"footnote-ref\"><a href=\"#fn-1\" id=\"fnref-1-3\">1</a></sup><sup>4</sup>"), html)
        XCTAssertTrue(html.contains("aria-label=\"Back to reference 1-3\""), html)
        XCTAssertEqual(Self.editorReading(source), [Run(kind: "sup", text: "2"), Run(kind: "sup", text: "3"), Run(kind: "sup", text: "4")])
    }

    // MARK: Editor and export agree on random documents

    /// What a reader sees as subscript and as superscript, in document order: the letters and digits only. A run that crosses other
    /// syntax (a strikethrough, a link) shows that syntax's punctuation differently in the editor (markers hidden or not) and in the
    /// export (tags), and the export writes such a run as several pieces, so the oracle compares what tells the runs apart: which
    /// letters and digits are raised or lowered, and in which order.
    private struct Reading: Equatable, CustomStringConvertible {
        var sub = "", sup = ""
        var description: String { "sub:\(sub.debugDescription) sup:\(sup.debugDescription)" }
    }

    private static func alphanumerics(_ s: String) -> String {
        String(String.UnicodeScalarView(s.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }))
    }

    /// The source cmark-gfm leaves out of the tree: the second of two adjacent bracket pairs after a `^` (`^[a][b]` is the text
    /// `^[a]`). The editor shows it and the export cannot write it (fourth review, P3-6, left to the footnotes work), so the oracle
    /// reads it on neither side.
    private static func droppedByCmark(_ source: String) -> [Bool] {
        let ns = NSString(string: source)
        var dropped = [Bool](repeating: false, count: ns.length)
        let pattern = try! NSRegularExpression(pattern: "(?<!\\\\)\\^\\[[^\\[\\]\\n]*\\](\\[[^\\[\\]\\n]*\\])")
        for m in pattern.matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            for p in m.range(at: 1).location..<NSMaxRange(m.range(at: 1)) { dropped[p] = true }
        }
        return dropped
    }

    private static func reading(editor source: String) -> Reading {
        let analysis = MarkdownAnalyzer.analyze(source)
        let units = Array(source.utf16)
        var hidden = [Bool](repeating: false, count: units.count)
        for m in analysis.markers { for p in m.range.location..<NSMaxRange(m.range) where p < units.count { hidden[p] = true } }
        // Raw HTML is dim source in the editor and a tag in the export: not text on either side.
        for span in analysis.spans where span.flags == .html { for p in span.range.location..<NSMaxRange(span.range) where p < units.count { hidden[p] = true } }
        var inSub = [Bool](repeating: false, count: units.count), inSup = inSub
        for span in analysis.spans where span.flags == .sub || span.flags == .sup {
            for p in span.range.location..<NSMaxRange(span.range) where p < units.count {
                if span.flags == .sub { inSub[p] = true } else { inSup[p] = true }
            }
        }
        // The editor shows an entity as typed (`&#94;`, `&amp;` have letters and digits the export does not).
        var entity = [Bool](repeating: false, count: units.count)
        let ns = NSString(string: source)
        for m in try! NSRegularExpression(pattern: "(?<!\\\\)&(?:#[0-9]+|[A-Za-z]+);").matches(in: source, range: NSRange(location: 0, length: ns.length)) {
            for p in m.range.location..<NSMaxRange(m.range) { entity[p] = true }
        }
        let dropped = droppedByCmark(source)
        var sub: [UInt16] = [], sup: [UInt16] = []
        for p in units.indices where !hidden[p] && !entity[p] && !dropped[p] {
            if inSub[p] { sub.append(units[p]) }
            if inSup[p] { sup.append(units[p]) }
        }
        return Reading(sub: alphanumerics(String(decoding: sub, as: UTF16.self)), sup: alphanumerics(String(decoding: sup, as: UTF16.self)))
    }

    /// The weaker reading for a document where cmark misplaces some inline node (see `cmarkMisplacesInlineNodes`): the letters and
    /// digits of the `.sub` and `.sup` spans alone, with their own delimiters, entities, raw HTML tags and a link's destination taken
    /// out (and what cmark drops, `droppedByCmark`), and every other marker ignored. A neighbour's marker drawn at cmark's place over a run's letters does not change it; which
    /// characters the runs cover, and so a run lost or found one caret early, does.
    private static func spanReading(editor source: String) -> Reading {
        let analysis = MarkdownAnalyzer.analyze(source)
        let units = Array(source.utf16)
        let dropped = droppedByCmark(source)
        var sub = "", sup = ""
        for span in analysis.spans where (span.flags == .sub || span.flags == .sup) && span.range.length >= 2 {
            let interior = (span.range.location + 1)..<(NSMaxRange(span.range) - 1)
            var inner = String(decoding: interior.filter { !dropped[$0] }.map { units[$0] }, as: UTF16.self)
            // A link inside the run keeps its text and loses its destination; a `](u)` with no `[` before it is text.
            inner = inner.replacingOccurrences(of: "\\[([^\\[\\]]*)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
            for pattern in ["<[^>]*>", "(?<!\\\\)&(?:#[0-9]+|#[xX][0-9a-fA-F]+|[A-Za-z]+);"] {
                inner = inner.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
            }
            if span.flags == .sub { sub += inner } else { sup += inner }
        }
        return Reading(sub: alphanumerics(sub), sup: alphanumerics(sup))
    }

    private static func reading(export source: String) -> Reading {
        let body = DocumentHTML.prepare(source, options: .init(target: .screen, documentName: "doc.md")).body
        // Walk the body: text inside <sub>/<sup> (at any depth) is lowered/raised; tags and entities are not text.
        var sub = "", sup = ""
        var subDepth = 0, supDepth = 0
        let tag = try! NSRegularExpression(pattern: "<(/?)([a-zA-Z0-9]+)[^>]*>|&[#a-zA-Z0-9]+;|[^<&]+")
        let ns = NSString(string: body)
        for m in tag.matches(in: body, range: NSRange(location: 0, length: ns.length)) {
            let piece = ns.substring(with: m.range)
            if m.range(at: 2).location != NSNotFound {
                let name = ns.substring(with: m.range(at: 2)).lowercased(), closing = m.range(at: 1).length > 0
                if name == "sub" { subDepth += closing ? -1 : 1 }
                if name == "sup" { supDepth += closing ? -1 : 1 }
            } else if !piece.hasPrefix("&") {
                if subDepth > 0 { sub += piece }
                if supDepth > 0 { sup += piece }
            }
        }
        return Reading(sub: alphanumerics(sub), sup: alphanumerics(sup))
    }

    private static func hasInlineAttributes(_ node: Markup) -> Bool {
        node.children.contains { $0 is InlineAttributes || hasInlineAttributes($0) }
    }

    /// Whether cmark puts some inline node of `doc` somewhere else than `InlinePositions` does (a later line of a paragraph, a tab,
    /// a task item…). The editor draws ordinary inline syntax (a link's hidden destination, emphasis markers) at cmark's positions in
    /// this change and the sub/superscripts at `InlinePositions`'s, so in such a document a run's neighbours can be drawn on its
    /// letters; putting ordinary styling right there is the follow-up change (plan, Deviations).
    private static func cmarkMisplacesInlineNodes(_ doc: String) -> Bool {
        let parsed = TableTails.parse(doc)
        let source = SourceText(parsed.text)
        let positions = InlinePositions(source)
        func walk(_ node: Markup) -> Bool {
            for child in node.children {
                if child is InlineMarkup, let r = child.range {
                    let s = source.offset(line: r.lowerBound.line, column: r.lowerBound.column)
                    let e = source.offset(line: r.upperBound.line, column: r.upperBound.column)
                    if positions.range(of: child) != NSRange(location: s, length: max(0, e - s)) { return true }
                }
                if walk(child) { return true }
            }
            return false
        }
        return walk(parsed.document)
    }

    func testEditorAndExportAgreeOnRandomDocuments() {
        // Every piece the spec names, plus whole runs so that most documents have some to agree or disagree about, plus the shapes
        // the third and fourth reviews found read wrongly on both sides (task items, tabs, entities, an escaped pipe in a cell, dropped
        // bracket pairs).
        let fragments = ["^", "^", "^", "^", "~", "~", "[", "](u)", "]", "[^1]", "`", "$", "\\", "*", "**", " ", " ", "x", "2", "ab", "n",
                         "\n", "\n| a | b |\n| --- | --- |\n| ", " | ", "\n> ", "\n- ", "\n  ", "\\\n", "<b>x</b>", "https://e.com/", "_",
                         "&#94;", "x^2^", "^ab^", "H~2~O", "[a^2^](u)", "x^a[b", "^c](u)", "[^1]^x^",
                         "\n- [ ] ", "\n- [x] ", "\t", "\n\t", "&lt;", "&copy;", "&amp;", "\\|", "<",
                         // cmark-gfm drops the second of two bracket pairs straight after a `^` (fourth review, finding 1).
                         "x^2^[^1][^1]", "^[^1][^1]", "[a][b]", "[^1][^2]"]
        var seed: UInt64 = 0x5EED_5B5B_0000_0201
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        var disagreements: [String] = []
        var compared = 0, withRuns = 0, skipped = 0, misplaced = 0
        for _ in 0..<1000 {
            var doc = ""
            for _ in 0..<(6 + next(30)) { doc += fragments[next(fragments.count)] }
            // `^[text](attrs)` is swift-markdown's inline attributes, which the export writes and the editor shows as typed
            // (review P3-4, not this rule): such documents are left out, and counted.
            if Self.hasInlineAttributes(Document(parsing: doc)) { skipped += 1; continue }
            // Where cmark misplaces some inline node, the editor draws that node's markers at cmark's place and the runs at
            // their real one, so a neighbour's hidden marker can cover a run's letters (the plan's follow-up): such a document is
            // compared on the weaker reading of the runs' own spans, every other one on the strict reading of what is shown.
            let weak = Self.cmarkMisplacesInlineNodes(doc)
            compared += 1
            if weak { misplaced += 1 }
            let editor = weak ? Self.spanReading(editor: doc) : Self.reading(editor: doc), export = Self.reading(export: doc)
            if !editor.sub.isEmpty || !editor.sup.isEmpty { withRuns += 1 }
            if editor != export {
                disagreements.append("\(doc.debugDescription)\(weak ? " (weak)" : ""): editor \(editor) export \(export)")
            }
        }
        XCTAssertEqual(disagreements, [], "\(disagreements.count) of \(compared) documents read differently")
        XCTAssertGreaterThan(compared - misplaced, 250)
        XCTAssertGreaterThan(misplaced, 400, "the generator should make documents where cmark misplaces inline syntax")
        XCTAssertGreaterThan(withRuns, 180, "the generator should make documents with runs")
        print("ORACLE: 1000 documents, \(skipped) skipped (inline attributes), \(compared) compared (\(compared - misplaced) strict, \(misplaced) weak where cmark misplaces inline syntax), \(withRuns) with sub/sup runs, \(disagreements.count) disagreements")
    }

    /// R2 read straight from the text, for a document with no syntax but `^`: left to right, a `^` not after another `^`, at least
    /// one character that is neither whitespace nor `^`, and a `^`.
    private static func plainSuperscripts(_ doc: String) -> String {
        let u = Array(doc.unicodeScalars)
        var out = ""
        var i = 0
        while i < u.count {
            guard u[i] == "^", i == 0 || u[i - 1] != "^" else { i += 1; continue }
            var j = i + 1
            while j < u.count, u[j] != "^", !CharacterSet.whitespacesAndNewlines.contains(u[j]) { j += 1 }
            if j > i + 1, j < u.count, u[j] == "^" {
                out += String(String.UnicodeScalarView(u[(i + 1)..<j]))
                i = j + 1
            } else {
                i += 1
            }
        }
        return alphanumerics(out)
    }

    func testPlainTextDocumentsReadAsR2Says() {
        // Correctness, not agreement: both sides against an independent reading of R2. The fragments have no syntax, and no run of
        // four blanks (an indented code block).
        let fragments = ["^", "^", "^", "x", "2", "ab", "n", "日", " ", "\n", "x^2^", "^ab^"]
        var seed: UInt64 = 0x5EED_5B5B_0000_0302
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        var wrong: [String] = []
        var withRuns = 0
        for _ in 0..<300 {
            var doc = ""
            for _ in 0..<(4 + next(24)) { doc += fragments[next(fragments.count)] }
            let expected = Reading(sub: "", sup: Self.plainSuperscripts(doc))
            if !expected.sup.isEmpty { withRuns += 1 }
            let editor = Self.reading(editor: doc), export = Self.reading(export: doc)
            if editor != expected || export != expected {
                wrong.append("\(doc.debugDescription): expected \(expected) editor \(editor) export \(export)")
            }
        }
        XCTAssertEqual(wrong, [])
        XCTAssertGreaterThan(withRuns, 150)
        print("R2 ORACLE: 300 plain documents, \(withRuns) with runs, \(wrong.count) wrong")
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

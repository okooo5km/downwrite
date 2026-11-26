import XCTest
import Markdown
@testable import DownwriteCore

/// LaTeX math recognition (spec R1 to R6, plan D1): the one recogniser, run over the corpus in `Tests/Fixtures/math.md` (shared
/// with the editor tests and the real-app step), literals that cannot share that file, a reference recogniser over random documents,
/// and the limits of D8.
final class MathSyntaxTests: XCTestCase {
    // MARK: The corpus

    struct Formula: Equatable, CustomStringConvertible {
        var kind: MathInfo.Kind
        var source: String

        init(_ kind: MathInfo.Kind, _ source: String) { self.kind = kind; self.source = source }
        init(_ info: MathInfo) { self.init(info.kind, info.source) }

        var description: String {
            switch kind {
            case .inline: return "inline \"\(source)\""
            case .inlineDisplay: return "inline-display \"\(source)\""
            case .block(fenced: false): return "block \"\(source)\""
            case .block(fenced: true): return "fence \"\(source)\""
            }
        }
    }

    struct Row {
        var id: String
        var formulas: [Formula]
        /// `code`: no formula, and the row's Markdown is code.
        var isCode: Bool
        /// The note an `error "…"` row expects (checked where formulas are typeset, not here).
        var error: String?
        /// The row's Markdown with its blank lines at both ends dropped.
        var source: String
    }

    static func fixture(file: StaticString = #filePath) throws -> String {
        let url = URL(fileURLWithPath: "\(file)").deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/math.md")
        return try String(contentsOf: url, encoding: .utf8)
    }

    /// `text`, `code`, or `<kind> "<source>"` repeated, optionally followed by `error "<note>"`.
    static func expectation(_ text: String) -> (formulas: [Formula], isCode: Bool, error: String?) {
        if text == "text" { return ([], false, nil) }
        if text == "code" { return ([], true, nil) }
        var formulas: [Formula] = []
        var error: String?
        var rest = Substring(text)
        while !rest.isEmpty {
            rest = rest.drop(while: { $0 == " " })
            guard let space = rest.firstIndex(of: " ") else { preconditionFailure("bad expectation in math.md: \(text)") }
            let word = rest[..<space]
            rest = rest[rest.index(after: space)...]
            guard rest.first == "\"", let close = rest.dropFirst().firstIndex(of: "\"") else {
                preconditionFailure("bad source in math.md: \(text)")
            }
            let quoted = String(rest[rest.index(after: rest.startIndex)..<close])
            rest = rest[rest.index(after: close)...]
            switch word {
            case "inline": formulas.append(Formula(.inline, quoted))
            case "inline-display": formulas.append(Formula(.inlineDisplay, quoted))
            case "block": formulas.append(Formula(.block(fenced: false), quoted))
            case "fence": formulas.append(Formula(.block(fenced: true), quoted))
            case "error": error = quoted
            default: preconditionFailure("bad kind in math.md: \(word)")
            }
        }
        return (formulas, false, error)
    }

    /// One row per `## <id> <expected>` heading; the text before the first such heading is not a row.
    static func rows(file: StaticString = #filePath) throws -> [Row] {
        var rows: [Row] = []
        var current: (id: String, expected: String, lines: [String])?
        func close() {
            guard let c = current else { return }
            var lines = c.lines
            while lines.first == "" { lines.removeFirst() }
            while lines.last == "" { lines.removeLast() }
            let e = expectation(c.expected)
            rows.append(Row(id: c.id, formulas: e.formulas, isCode: e.isCode, error: e.error, source: lines.joined(separator: "\n")))
        }
        for line in try fixture(file: file).components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                close()
                let parts = line.dropFirst(3).split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
                guard parts.count == 2 else { preconditionFailure("bad row heading in math.md: \(line)") }
                current = (String(parts[0]), String(parts[1]), [])
            } else {
                current?.lines.append(line)
            }
        }
        close()
        return rows
    }

    // MARK: Helpers

    private func formulas(_ text: String) -> [Formula] { MathSyntax.parse(text).formulas.map(Formula.init) }

    private func slice(_ text: String, _ r: NSRange) -> String { NSString(string: text).substring(with: r) }

    private func nodes(in node: Markup) -> [Markup] {
        var out: [Markup] = [node]
        for c in node.children { out += nodes(in: c) }
        return out
    }

    /// Every record is consistent with the text it came from.
    private func assertWellFormed(_ parsed: MathSyntax.Parsed, _ text: String, _ context: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let length = text.utf16.count
        var previousEnd = 0
        for f in parsed.formulas {
            XCTAssertGreaterThanOrEqual(f.range.location, previousEnd, "overlapping formulas \(context)", file: file, line: line)
            previousEnd = NSMaxRange(f.range)
            XCTAssertLessThanOrEqual(NSMaxRange(f.range), length, context, file: file, line: line)
            XCTAssertTrue(f.range.location <= f.sourceRange.location && NSMaxRange(f.sourceRange) <= NSMaxRange(f.range),
                          "source outside the formula \(context)", file: file, line: line)
            XCTAssertFalse(f.source.isEmpty, context, file: file, line: line)
            XCTAssertLessThanOrEqual(f.firstLine, f.lastLine, context, file: file, line: line)
            if f.kind != .block(fenced: true), !f.source.contains("|") {
                XCTAssertEqual(slice(text, f.sourceRange), f.source, "source is not the text as typed \(context)", file: file, line: line)
            }
            for p in parsed.protected where NSIntersectionRange(p, f.range).length > 0 {
                XCTFail("formula \(slice(text, f.range).debugDescription) touches protected \(slice(text, p).debugDescription) \(context)",
                        file: file, line: line)
            }
        }
    }

    // MARK: Corpus

    func testEveryRowIsRecognisedAsTheFileSays() throws {
        let rows = try Self.rows()
        XCTAssertGreaterThanOrEqual(rows.count, 73, "the fixture lost rows")
        XCTAssertEqual(Set(rows.map(\.id)).count, rows.count, "row ids must be unique")
        for row in rows {
            let parsed = MathSyntax.parse(row.source)
            XCTAssertEqual(parsed.formulas.map(Formula.init), row.formulas, "row \(row.id)\n\(row.source.debugDescription)")
            assertWellFormed(parsed, row.source, "row \(row.id)")
            XCTAssertLessThanOrEqual(parsed.passes, MathSyntax.maxPasses)
            if row.isCode {
                let code = nodes(in: parsed.tails.document).contains { $0 is CodeBlock || $0 is InlineCode }
                XCTAssertTrue(code, "row \(row.id) is not code")
            }
        }
    }

    /// The rows in one document, as the editor and the real-app step see them: no row leaks into another, and a fence opened inside a
    /// block's content in the first parse (`block-content-fence`) does not hide the rows after it.
    func testWholeFixtureFindsExactlyTheExpectedFormulasInOrder() throws {
        let text = try Self.fixture()
        let parsed = MathSyntax.parse(text)
        XCTAssertEqual(parsed.formulas.map(Formula.init), try Self.rows().flatMap(\.formulas))
        assertWellFormed(parsed, text, "whole fixture")
    }

    // MARK: R6

    func testMathIsNotMarkdown() throws {
        for text in ["$a_i b_i$", "$a*b*c$", "x $_a_$ y", "$**b**$ and $~~c~~$"] {
            let parsed = MathSyntax.parse(text)
            XCTAssertFalse(nodes(in: parsed.tails.document).contains { $0 is Emphasis || $0 is Strong || $0 is InlineCode || $0 is Strikethrough },
                           "Markdown inside a formula: \(text)")
        }
        XCTAssertEqual(formulas("$x \\\\ y$"), [Formula(.inline, "x \\\\ y")])

        // `*a $x*y$ b*` is emphasis around a formula whose source is `x*y`.
        let text = "*a $x*y$ b*"
        let parsed = MathSyntax.parse(text)
        XCTAssertEqual(parsed.formulas.map(Formula.init), [Formula(.inline, "x*y")])
        let emphasis = nodes(in: parsed.tails.document).compactMap { $0 as? Emphasis }
        XCTAssertEqual(emphasis.count, 1)
        let masked = SourceText(parsed.tails.text)
        let r = try XCTUnwrap(emphasis.first?.range)
        XCTAssertEqual(masked.offset(line: r.lowerBound.line, column: r.lowerBound.column), 0)
        XCTAssertEqual(masked.offset(line: r.upperBound.line, column: r.upperBound.column), text.utf16.count)

        // Inside a formula a `[` or `]` pairs with nothing either.
        let link = MathSyntax.parse("[a $x]$ b](u)")
        XCTAssertEqual(link.formulas.map(Formula.init), [Formula(.inline, "x]")])
        XCTAssertEqual(nodes(in: link.tails.document).compactMap { ($0 as? Link)?.destination }, ["u"])
    }

    func testABlockEndsTheParagraphsAroundItAndARuleUnderItIsARule() {
        let parsed = MathSyntax.parse("para\n$$\nx\n$$\n---\nafter $y$\n")
        XCTAssertEqual(parsed.formulas.map(Formula.init), [Formula(.block(fenced: false), "x"), Formula(.inline, "y")])
        let kinds = parsed.tails.document.children.map { String(describing: type(of: $0)) }
        XCTAssertEqual(kinds, ["Paragraph", "Heading", "Paragraph", "Heading", "ThematicBreak", "Paragraph"])
    }

    // MARK: Offsets

    func testOffsetsAreUTF16WithEmojiAndCJKAroundFormulas() {
        let text = "😀中文 $x^2$ 😀 $$\\frac{a}{b}$$ 文\n\n$$\n🙂 y\n$$\n\n- 中 $z$\n"
        let parsed = MathSyntax.parse(text)
        let ns = NSString(string: text)
        XCTAssertEqual(parsed.formulas.map(Formula.init), [
            Formula(.inline, "x^2"), Formula(.inlineDisplay, "\\frac{a}{b}"), Formula(.block(fenced: false), "🙂 y"), Formula(.inline, "z"),
        ])
        XCTAssertEqual(parsed.formulas[0].range, ns.range(of: "$x^2$"))
        XCTAssertEqual(parsed.formulas[0].sourceRange, ns.range(of: "x^2"))
        XCTAssertEqual(parsed.formulas[1].range, ns.range(of: "$$\\frac{a}{b}$$"))
        XCTAssertEqual(parsed.formulas[2].range, ns.range(of: "$$\n🙂 y\n$$"))
        XCTAssertEqual(parsed.formulas[2].sourceRange, ns.range(of: "🙂 y"))
        XCTAssertEqual(parsed.formulas[2].firstLine, 2)
        XCTAssertEqual(parsed.formulas[2].lastLine, 4)
        XCTAssertEqual(parsed.formulas[3].range, ns.range(of: "$z$"))
        XCTAssertEqual(parsed.formulas[3].firstLine, 6)
        assertWellFormed(parsed, text, "emoji and CJK")
    }

    /// The masked parse has U+E005 (three UTF-8 bytes for one UTF-16 unit) where the formulas were, so nodes after a formula on its
    /// line are still found at their real offsets.
    func testNodesAfterAFormulaKeepTheirOffsets() {
        let text = "$\\alpha\\beta\\gamma$ `code` and $y$ [l](u)\n"
        let parsed = MathSyntax.parse(text)
        XCTAssertEqual(parsed.formulas.map(Formula.init), [Formula(.inline, "\\alpha\\beta\\gamma"), Formula(.inline, "y")])
        XCTAssertTrue(parsed.isMasked)
        let ns = NSString(string: text)
        XCTAssertTrue(parsed.protected.contains(ns.range(of: "`code`")), "\(parsed.protected)")
        XCTAssertTrue(parsed.protected.contains(ns.range(of: "](u)")), "\(parsed.protected)")
    }

    func testCRLFDocument() {
        let text = "a $x$ b\r\n$$\r\ny\r\n$$\r\nc $$z$$ d\r\n"
        let parsed = MathSyntax.parse(text)
        let ns = NSString(string: text)
        XCTAssertEqual(parsed.formulas.map(Formula.init),
                       [Formula(.inline, "x"), Formula(.block(fenced: false), "y"), Formula(.inlineDisplay, "z")])
        XCTAssertEqual(parsed.formulas[0].range, ns.range(of: "$x$"))
        XCTAssertEqual(parsed.formulas[1].range, ns.range(of: "$$\r\ny\r\n$$"))
        XCTAssertEqual(parsed.formulas[1].firstLine, 1)
        XCTAssertEqual(parsed.formulas[1].lastLine, 3)
        XCTAssertEqual(parsed.formulas[2].range, ns.range(of: "$$z$$"))
        assertWellFormed(parsed, text, "CRLF")
    }

    /// The analyzer blanks front matter before it parses; nothing in it is math.
    func testFrontMatterIsNotMath() {
        let text = "---\ntitle: $x$\nprice: $$y$$\n---\n$z$\n"
        let src = SourceText(text)
        var units = src.units
        if let end = FrontMatter.endLine(in: src) {
            for l in 0...end { for p in src.lineStarts[l]..<src.lineContentEnds[l] { units[p] = 32 } }
        }
        let parsed = MathSyntax.parse(String(decoding: units, as: UTF16.self))
        XCTAssertEqual(parsed.formulas.map(Formula.init), [Formula(.inline, "z")])
        XCTAssertEqual(parsed.formulas.first?.range, NSString(string: text).range(of: "$z$"))
    }

    func testAnUnclosedMathFenceAtTheEndIsABlock() {
        XCTAssertEqual(formulas("text\n\n```math\nx^2"), [Formula(.block(fenced: true), "x^2")])
        XCTAssertEqual(formulas("text\n\n```math\nx^2\n"), [Formula(.block(fenced: true), "x^2")])
        XCTAssertEqual(formulas("```math"), [])
        let parsed = MathSyntax.parse("```math\na\nb\n```\n")
        XCTAssertEqual(parsed.formulas.first?.range, NSRange(location: 0, length: 15))
        XCTAssertEqual(parsed.formulas.first?.sourceRange, NSRange(location: 8, length: 3))
        XCTAssertEqual(parsed.formulas.first?.lastLine, 3)
    }

    // MARK: Passes

    func testPasses() throws {
        XCTAssertEqual(MathSyntax.parse("No math here, just *text* and `code`.\n").passes, 1)
        XCTAssertEqual(MathSyntax.parse("Costs $5 and $10.\n").passes, 1, "dollars that are no formula cost no second parse")
        XCTAssertEqual(MathSyntax.parse("```math\nx\n```\n").passes, 1, "a fence needs no mask")
        XCTAssertFalse(MathSyntax.parse("```math\nx\n```\n").isMasked)
        XCTAssertEqual(MathSyntax.parse("Euler $e^{i\\pi}$ and\n\n$$\nx^2\n$$\n").passes, 2)
        // The block whose content opens a fence in the first parse hides what follows it until the second.
        XCTAssertEqual(MathSyntax.parse("$$\n```\n$$\nafter $y$\n").passes, 3)
        // In the whole fixture that chains once more: `block-then-indented`, hidden in the first parse, shows its `    $x$` line as
        // a paragraph line in the second and as indented code in the third, and the fourth confirms it.
        XCTAssertEqual(MathSyntax.parse(try Self.fixture()).passes, 4)
        for row in try Self.rows() { XCTAssertLessThanOrEqual(MathSyntax.parse(row.source).passes, MathSyntax.maxPasses, row.id) }
    }

    // MARK: A reference recogniser over random documents

    /// R1 to R5 written out naively, for documents made only of paragraph lines, blank lines, `$$` lines and backtick fences (no lists,
    /// quotes, HTML, links or headings), where the only protected ranges are code spans.
    private enum Reference {
        static func isBlank(_ s: [UInt16]) -> Bool { s.allSatisfy { $0 == 32 || $0 == 9 } }

        static func formulas(_ text: String) -> [Formula] {
            var lines = text.components(separatedBy: "\n").map { Array($0.utf16) }
            if lines.count > 1, lines.last!.isEmpty { lines.removeLast() }      // the document's final line break
            var out: [(Int, Formula)] = []
            var offsets: [Int] = []
            var o = 0
            for l in lines { offsets.append(o); o += l.count + 1 }
            var paragraph: [Int] = []
            func flush() {
                if let first = paragraph.first, let last = paragraph.last {
                    let start = offsets[first]
                    let units = Array(text.utf16)[start..<(offsets[last] + lines[last].count)]
                    out += inline(Array(units)).map { ($0.0 + start, $0.1) }
                }
                paragraph = []
            }
            var fence: (info: String, content: [Int])?
            var i = 0
            while i < lines.count {
                let line = lines[i]
                if let f = fence {
                    if line.count >= 3, line.prefix(3).allSatisfy({ $0 == 96 }), line.allSatisfy({ $0 == 96 || $0 == 32 }) {
                        if f.info.lowercased() == "math", let math = fenceSource(f.content, lines) {
                            out.append((offsets[f.content.first! - 1], Formula(.block(fenced: true), math)))
                        }
                        fence = nil
                    } else {
                        fence?.content.append(i)
                    }
                    i += 1
                    continue
                }
                if isBlank(line) { flush(); i += 1; continue }
                if line.count >= 3, line.prefix(3).allSatisfy({ $0 == 96 }) {
                    flush()
                    let info = String(decoding: line.drop(while: { $0 == 96 }), as: UTF16.self)
                    fence = (info.split(separator: " ").first.map(String.init) ?? "", [])
                    i += 1
                    continue
                }
                if let (last, source) = block(at: i, lines) {
                    flush()
                    out.append((offsets[i], Formula(.block(fenced: false), source)))
                    i = last + 1
                    continue
                }
                paragraph.append(i)
                i += 1
            }
            flush()
            if let f = fence, f.info.lowercased() == "math", !f.content.isEmpty, let math = fenceSource(f.content, lines) {
                out.append((offsets[f.content.first! - 1], Formula(.block(fenced: true), math)))
            }
            return out.sorted { $0.0 < $1.0 }.map(\.1)
        }

        static func fenceSource(_ content: [Int], _ lines: [[UInt16]]) -> String? {
            let s = content.map { String(decoding: lines[$0], as: UTF16.self) }.joined(separator: "\n")
            return s.allSatisfy(\.isWhitespace) ? nil : s
        }

        static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespacesAndNewlines) }

        /// R3: `$$` at the start of the line, no other `$$` before its end, closed on the line or by the first later line ending in `$$`
        /// before a blank line, content not blank. Returns the last line and the source.
        static func block(at i: Int, _ lines: [[UInt16]]) -> (Int, String)? {
            let line = lines[i]
            guard line.count >= 2, line[0] == 36, line[1] == 36 else { return nil }
            var end = line.count
            while end > 2, line[end - 1] == 32 { end -= 1 }
            let selfClosed = end >= 4 && line[end - 1] == 36 && line[end - 2] == 36 && line[end - 3] != 92
            let inner = selfClosed ? end - 2 : end
            var q = 2
            while q + 1 < inner { if line[q] == 36, line[q + 1] == 36, line[q - 1] != 92 { return nil }; q += 1 }
            if selfClosed {
                let s = trim(String(decoding: line[2..<(end - 2)], as: UTF16.self))
                return s.isEmpty ? nil : (i, s)
            }
            var body = String(decoding: line[2...], as: UTF16.self)
            var k = i + 1
            while k < lines.count, !isBlank(lines[k]) {
                var e = lines[k].count
                while e > 0, lines[k][e - 1] == 32 { e -= 1 }
                if e >= 2, lines[k][e - 1] == 36, lines[k][e - 2] == 36, e < 3 || lines[k][e - 3] != 92 {
                    body += "\n" + String(decoding: lines[k][0..<(e - 2)], as: UTF16.self)
                    let s = trim(body)
                    return s.isEmpty ? nil : (k, s)
                }
                body += "\n" + String(decoding: lines[k], as: UTF16.self)
                k += 1
            }
            return nil
        }

        /// Code spans as CommonMark pairs backtick runs (a backslash escapes the punctuation after it, outside code).
        static func codeSpans(_ u: [UInt16]) -> [Bool] {
            var code = [Bool](repeating: false, count: u.count)
            var i = 0
            func isPunct(_ c: UInt16) -> Bool { (33...47).contains(c) || (58...64).contains(c) || (91...96).contains(c) || (123...126).contains(c) }
            while i < u.count {
                if u[i] == 92, i + 1 < u.count, isPunct(u[i + 1]) { i += 2; continue }
                guard u[i] == 96 else { i += 1; continue }
                var n = 0
                while i + n < u.count, u[i + n] == 96 { n += 1 }
                var j = i + n
                var closed: Int?
                while j < u.count {
                    guard u[j] == 96 else { j += 1; continue }
                    var m = 0
                    while j + m < u.count, u[j + m] == 96 { m += 1 }
                    if m == n { closed = j; break }
                    j += m
                }
                if let c = closed {
                    for k in i..<(c + n) { code[k] = true }
                    i = c + n
                } else {
                    i += n
                }
            }
            return code
        }

        static func scalar(_ u: [UInt16], _ i: Int) -> Unicode.Scalar? {
            guard i >= 0, i < u.count else { return nil }
            return Unicode.Scalar(UInt32(u[i]))          // the pool is ASCII
        }

        static func letterOrDigit(_ s: Unicode.Scalar?) -> Bool {
            guard let s else { return false }
            return s.properties.isAlphabetic || s.properties.numericType != nil
        }

        static func inline(_ u: [UInt16]) -> [(Int, Formula)] {
            let code = codeSpans(u)
            var out: [(Int, Formula)] = []
            var p = 0
            func breaks(_ c: UInt16) -> Bool { c == 10 }
            while p < u.count {
                guard u[p] == 36, !code[p], scalar(u, p - 1) != "\\" else { p += 1; continue }
                var found: (end: Int, formula: Formula)?
                if p + 1 < u.count, u[p + 1] == 36 {
                    var q = p + 2
                    while q + 1 < u.count, !breaks(u[q]) {
                        if u[q] == 36, u[q + 1] == 36, u[q - 1] != 92 { break }
                        q += 1
                    }
                    if q + 1 < u.count, u[q] == 36, u[q + 1] == 36 {
                        let s = trim(String(decoding: u[(p + 2)..<q], as: UTF16.self))
                        if !s.isEmpty { found = (q + 2, Formula(.inlineDisplay, s)) }
                    }
                } else if let b = scalar(u, p - 1).map({ $0 == "$" || letterOrDigit($0) }), b {
                    // not an opener
                } else if let a = scalar(u, p + 1), !a.properties.isWhitespace, a != "$" {
                    var q = p + 1
                    while q < u.count, !breaks(u[q]) {
                        if u[q] == 36, let b = scalar(u, q - 1), !b.properties.isWhitespace, b != "\\" {
                            let after = scalar(u, q + 1)
                            if !(after == "$" || letterOrDigit(after)) { break }
                        }
                        q += 1
                    }
                    if q < u.count, u[q] == 36 { found = (q + 1, Formula(.inline, String(decoding: u[(p + 1)..<q], as: UTF16.self))) }
                }
                if let f = found, !(p..<f.end).contains(where: { code[$0] }) {
                    out.append((p, f.formula))
                    p = f.end
                } else {
                    p += 1
                }
            }
            return out
        }
    }

    private static let pool: [String] = [
        "a $x$ b", "$x$", "cost $5 and $10", "$a_i b_i$", "\\$x$", "a $x", "y$ b", "x*y $z$*", "_a $b_c$ d_",
        "`$x$` and $y$", "``a $b`` c$", "a `b $c` d $e$", "$x$$y$", "$$x$$ mid", "a $$y$$ b", "10$x$", "$ x$", "$x $",
        "plain words", "$a$b", "1 $2$ 3", "x \\$ y $z$", "`", "``", "$", "$$", "$$ x $$", "$$ $$", "x $$", "$$ q", "a*b*c",
        "q \\`$x$`", "$a`b$ c`", "$`$ x `", "**$x$**", "$x$ `", "w $$ $$ v", "```", "```math", "", "", "",
    ]

    private struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
        mutating func below(_ n: Int) -> Int { Int(next() % UInt64(n)) }
    }

    private func randomDocuments(_ count: Int) -> [String] {
        var rng = Rng(state: 20261126)
        return (0..<count).map { _ in
            (0..<(1 + rng.below(12))).map { _ in Self.pool[rng.below(Self.pool.count)] }.joined(separator: "\n") + "\n"
        }
    }

    func testThreeHundredRandomDocumentsAgreeWithTheReference() {
        var withMath = 0
        for (n, text) in randomDocuments(300).enumerated() {
            let parsed = MathSyntax.parse(text)
            let expected = Reference.formulas(text)
            if !expected.isEmpty { withMath += 1 }
            XCTAssertEqual(parsed.formulas.map(Formula.init), expected, "document \(n)\n\(text.debugDescription)")
            XCTAssertLessThanOrEqual(parsed.passes, MathSyntax.maxPasses)
            assertWellFormed(parsed, text, "document \(n)")
        }
        XCTAssertGreaterThan(withMath, 200, "the pool should make most documents hold math")
    }

    // MARK: Limits (D8)

    func testLimits() {
        XCTAssertNil(MathLimits.check("x^2"))
        XCTAssertNil(MathLimits.check(String(repeating: "x", count: MathLimits.maxLength)))
        XCTAssertEqual(MathLimits.check(String(repeating: "x", count: MathLimits.maxLength + 1)), .tooLong)
        XCTAssertEqual(MathLimits.check(String(repeating: "😀", count: MathLimits.maxLength / 2 + 1)), .tooLong, "UTF-16 units")
        let nest = { (n: Int) in String(repeating: "\\sqrt{", count: n) + "x" + String(repeating: "}", count: n) }
        XCTAssertNil(MathLimits.check(nest(MathLimits.maxDepth)))
        XCTAssertEqual(MathLimits.check(nest(MathLimits.maxDepth + 1)), .tooDeep)
        XCTAssertEqual(MathLimits.check(nest(500)), .tooDeep)
        XCTAssertEqual(MathLimits.check(nest(1_000)), .tooLong, "length is checked first")
        XCTAssertEqual(MathLimits.check(String(repeating: "{", count: 4_000)), .tooDeep)
        let lefts = { (n: Int) in String(repeating: "\\left(", count: n) + "x" + String(repeating: "\\right)", count: n) }
        XCTAssertNil(MathLimits.check(lefts(MathLimits.maxDepth)))
        XCTAssertEqual(MathLimits.check(lefts(MathLimits.maxDepth + 1)), .tooDeep)
        XCTAssertEqual(MathLimits.check(String(repeating: "\\begin{x}", count: 40)), .tooDeep)
        XCTAssertNil(MathLimits.check(String(repeating: "\\begin{x}a\\end{x}", count: 200)), "siblings do not nest")
        XCTAssertNil(MathLimits.check(String(repeating: "\\{", count: 100)), "escaped braces are delimiters")
        XCTAssertNil(MathLimits.check(String(repeating: "{x}", count: 1_000)))
        XCTAssertNil(MathLimits.check("\\leftarrow \\rightarrow \\beginning"), "only the whole command word counts")
    }
}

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
            if f.kind != .block(fenced: true) {          // an opening delimiter is never part of a longer run of dollars (`$$$x$$`)
                let after = f.range.location + (f.kind == .inline ? 1 : 2)
                XCTAssertFalse(after < length && text.utf16[text.utf16.index(text.utf16.startIndex, offsetBy: after)] == 36,
                               "the opener of \(slice(text, f.range).debugDescription) is followed by a dollar \(context)", file: file, line: line)
            }
            XCTAssertLessThanOrEqual(f.firstLine, f.lastLine, context, file: file, line: line)
            if f.kind != .block(fenced: true), !f.source.contains("|") {
                XCTAssertEqual(slice(text, f.sourceRange), f.source, "source is not the text as typed \(context)", file: file, line: line)
            }
            for p in parsed.protected where NSIntersectionRange(p, f.range).length > 0 {
                XCTFail("formula \(slice(text, f.range).debugDescription) touches protected \(slice(text, p).debugDescription) \(context)",
                        file: file, line: line)
            }
        }
        // The tree handed back was parsed with exactly the formulas handed back masked (and nothing else), converged or not.
        let wanted = parsed.formulas.filter { $0.kind != .block(fenced: true) }
        XCTAssertEqual(parsed.tails.text, TableTails.parse(MathSyntax.masked(SourceText(text), wanted)).text,
                       "the tree was not parsed with exactly its formulas masked \(context)", file: file, line: line)
    }

    /// Every string the analysis holds (titles, destinations, sources, alt texts…), found by reflection.
    static func strings(in value: Any) -> [String] {
        if let s = value as? String { return [s] }
        return Mirror(reflecting: value).children.flatMap { strings(in: $0.value) }
    }

    /// No masked unit leaks out of the analysis: U+E005 is only ever in what cmark parsed, never in what the editor shows or exports.
    private func assertNoInertUnitLeaks(_ text: String, _ context: String, file: StaticString = #filePath, line: UInt = #line) {
        let analysis = MarkdownAnalyzer.analyze(text)
        let leaked = Self.strings(in: analysis).filter { $0.utf16.contains(MathSyntax.inert) }
        XCTAssertEqual(leaked, [], "U+E005 in the analysis \(context)", file: file, line: line)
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
            assertNoInertUnitLeaks(row.source, "row \(row.id)")
            if Self.oscillating.contains(row.id) {
                XCTAssertFalse(parsed.converged, "row \(row.id) was expected to oscillate")
            } else {
                XCTAssertTrue(parsed.converged, "row \(row.id)")
                XCTAssertLessThanOrEqual(parsed.passes, 3, "row \(row.id): one row alone needs at most three parses")
            }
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
        assertNoInertUnitLeaks(text, "whole fixture")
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
        // Without the rows that never settle (which make the whole fixture stop at the cap), it converges below the cap.
        let settled = try Self.fixture(without: Self.oscillating)
        let whole = MathSyntax.parse(settled)
        XCTAssertTrue(whole.converged)
        XCTAssertEqual(whole.passes, 4)
        XCTAssertLessThan(whole.passes, MathSyntax.maxPasses, "the fixture must not need the cap to settle")
        XCTAssertFalse(MathSyntax.parse(try Self.fixture()).converged, "the oscillating rows keep the whole fixture from settling")
    }

    // MARK: A parse that never settles (review C1)

    /// Rows whose masked and unmasked parses disagree for good: the formula's own mask turns its line into a link reference
    /// definition (or its text into a link destination), and unmasking it undoes that.
    static let oscillating: Set<String> = ["oscillating-reference-definition", "oscillating-link-destination"]

    /// The fixture with some rows (heading and Markdown) left out.
    static func fixture(without ids: Set<String>) throws -> String {
        var out: [String] = []
        var skipping = false
        for line in try fixture().components(separatedBy: "\n") {
            if line.hasPrefix("## ") {
                let id = line.dropFirst(3).split(separator: " ").first.map(String.init) ?? ""
                skipping = ids.contains(id)
            }
            if !skipping { out.append(line) }
        }
        return out.joined(separator: "\n")
    }

    func testAParseThatNeverSettlesEndsOnATreeParsedWithExactlyItsFormulas() {
        for text in ["[a]: $x y$\n\nSee [a].\n", "[t](é$x($)\n", "Before $y$.\n\n[a]: $x y$\n\nSee [a] and $z$.\n"] {
            let parsed = MathSyntax.parse(text)
            XCTAssertFalse(parsed.converged, text.debugDescription)
            XCTAssertFalse(parsed.formulas.contains { $0.source.contains("x") }, "the oscillating formula is dropped \(text.debugDescription)")
            assertWellFormed(parsed, text, text.debugDescription)
            assertNoInertUnitLeaks(text, text.debugDescription)
            let links = nodes(in: parsed.tails.document).compactMap { $0 as? Link }
            XCTAssertEqual(links.count, 0, "with the formula unmasked neither input is a link \(text.debugDescription)")
            XCTAssertTrue(MarkdownAnalyzer.analyze(text).links.isEmpty, text.debugDescription)
        }
        // The formulas that do settle are kept.
        XCTAssertEqual(formulas("Before $y$.\n\n[a]: $x y$\n\nSee [a] and $z$.\n"), [Formula(.inline, "y"), Formula(.inline, "z")])
    }

    // MARK: Reference links (review C2)

    /// The label of a shortcut or collapsed reference link is its text: a formula there would mask the label and the link would
    /// no longer match its definition, so such a link holds no formula. A full reference matches by its own label, so its text may.
    func testAReferenceLinkWhoseLabelHoldsAFormulaStaysALink() {
        let cases: [(String, String, [Formula])] = [
            ("[$p$]\n\n[$p$]: https://u/p\n", "https://u/p", []),
            ("[$q$][]\n\n[$q$]: https://u/q\n", "https://u/q", []),
            ("[$s$][r]\n\n[r]: https://u/s\n", "https://u/s", [Formula(.inline, "s")]),
            ("[a $t$ b][]\n\n[a $t$ b]: https://u/t\n", "https://u/t", []),
        ]
        for (text, destination, expected) in cases {
            let parsed = MathSyntax.parse(text)
            XCTAssertEqual(parsed.formulas.map(Formula.init), expected, text.debugDescription)
            XCTAssertEqual(nodes(in: parsed.tails.document).compactMap { ($0 as? Link)?.destination }, [destination], text.debugDescription)
            XCTAssertEqual(MarkdownAnalyzer.analyze(text).links.map(\.destination), [destination], text.debugDescription)
            assertWellFormed(parsed, text, text.debugDescription)
        }
    }

    // MARK: Three dollars and a setext underline (review C6)

    func testThreeDollarsDoNotOpenAFormulaAndABlockOverAnUnderlineIsNoHeading() {
        XCTAssertEqual(formulas("$$$x$$\n"), [Formula(.inlineDisplay, "x")])
        XCTAssertEqual(formulas("a $$$x$$ b\n"), [Formula(.inlineDisplay, "x")])
        XCTAssertEqual(MathSyntax.parse("$$$x$$\n").formulas.first?.range, NSRange(location: 1, length: 5))
        // `$$x$$` over `===` was a setext heading; now it is a display block and the underline a paragraph of its own.
        let text = "$$x$$\n===\n"
        XCTAssertEqual(formulas(text), [Formula(.block(fenced: false), "x")])
        let analysis = MarkdownAnalyzer.analyze(text)
        XCTAssertTrue(analysis.headings.isEmpty)
        XCTAssertEqual(MathSyntax.parse(text).tails.document.children.map { String(describing: type(of: $0)) }, ["Heading", "Paragraph"])
    }

    // MARK: Cost of `$$` candidates (review C3)

    /// Many `$$` openers that never close in one paragraph: each candidate's search for its closing line is O(1) after its own line,
    /// so doubling the lines at most about doubles the work (the old forward search per candidate made it quadratic: about 4×).
    func testManyUnclosedBlockOpenersCostLinearTime() {
        func doc(_ n: Int) -> String { String(repeating: "$$ a\n", count: n) }
        let small = doc(3_000), large = doc(6_000)
        XCTAssertTrue(MathSyntax.parse(small).formulas.isEmpty)
        func cost(_ text: String) -> Double { (0..<3).map { _ in cpuSeconds { MathSyntax.parse(text) }.seconds }.min()! }
        let base = cost(small), doubled = cost(large)
        let ratio = doubled / max(base, 0.0005)
        let timing = String(format: "unclosed $$ openers 3000=%.3fs 6000=%.3fs ratio=%.2f", base, doubled, ratio)
        print("TIMING: \(timing)")
        XCTAssertLessThanOrEqual(ratio, 2.5, timing)
    }

    // MARK: A reference recogniser over random documents

    /// R1 to R5 written out naively, for documents made only of paragraph lines, blank lines, `$$` lines and backtick fences (no lists,
    /// quotes, HTML, links or headings), where the only protected ranges are code spans.
    enum Reference {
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
            guard line.count >= 2, line[0] == 36, line[1] == 36, line.count == 2 || line[2] != 36 else { return nil }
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
            return s.isASCII && (s.properties.isAlphabetic || s.properties.numericType != nil)   // R1: ASCII only
        }

        static func inline(_ u: [UInt16]) -> [(Int, Formula)] {
            let code = codeSpans(u)
            var out: [(Int, Formula)] = []
            var p = 0
            func breaks(_ c: UInt16) -> Bool { c == 10 }
            while p < u.count {
                guard u[p] == 36, !code[p], scalar(u, p - 1) != "\\" else { p += 1; continue }
                var found: (end: Int, formula: Formula)?
                if p + 2 < u.count, u[p + 1] == 36, u[p + 2] == 36 {
                    // `$$$` opens nothing (no source starts with a dollar)
                } else if p + 1 < u.count, u[p + 1] == 36 {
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
                    // The formula ends at the next `$` not preceded by `\`, if that one may close it.
                    var q = p + 1
                    while q < u.count, !breaks(u[q]), !(u[q] == 36 && u[q - 1] != 92) { q += 1 }
                    if q < u.count, u[q] == 36, let b = scalar(u, q - 1), !b.properties.isWhitespace,
                       !(scalar(u, q + 1) == "$" || letterOrDigit(scalar(u, q + 1))) {
                        found = (q + 1, Formula(.inline, String(decoding: u[(p + 1)..<q], as: UTF16.self)))
                    }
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

    struct Rng {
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

    static func randomDocuments(_ count: Int) -> [String] {
        var rng = Rng(state: 20261126)
        return (0..<count).map { _ in
            (0..<(1 + rng.below(12))).map { _ in Self.pool[rng.below(Self.pool.count)] }.joined(separator: "\n") + "\n"
        }
    }

    func testThreeHundredRandomDocumentsAgreeWithTheReference() {
        var withMath = 0
        for (n, text) in Self.randomDocuments(300).enumerated() {
            let parsed = MathSyntax.parse(text)
            let expected = Reference.formulas(text)
            if !expected.isEmpty { withMath += 1 }
            XCTAssertEqual(parsed.formulas.map(Formula.init), expected, "document \(n)\n\(text.debugDescription)")
            XCTAssertTrue(parsed.converged, "document \(n)")
            XCTAssertLessThanOrEqual(parsed.passes, 3, "document \(n)")
            assertWellFormed(parsed, text, "document \(n)")
            assertNoInertUnitLeaks(text, "document \(n)")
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

    /// Review C4: nesting with no braces is nesting too, and a closer with nothing open buys no headroom.
    func testLimitsCountBracelessNestingAndClampAtZero() {
        let chains: [(String, (Int) -> String)] = [
            ("sqrt", { String(repeating: "\\sqrt ", count: $0) + "x" }),
            ("frac", { String(repeating: "\\frac x ", count: $0) + "y" }),
            ("frac numerator", { String(repeating: "\\frac", count: $0) + " x" }),
            ("hat", { String(repeating: "\\hat ", count: $0) + "x" }),
            ("overline", { String(repeating: "\\overline", count: $0) + "{x}" }),
            ("mathbb", { String(repeating: "\\mathbb ", count: $0) + "R" }),
            ("color", { String(repeating: "\\color{#800000}", count: $0) + "x" }),
            ("operatorname*", { String(repeating: "\\operatorname*", count: $0) + "x" }),
            ("sqrt degree", { String(repeating: "\\sqrt[", count: $0) + "3" + String(repeating: "]{x}", count: $0) }),
            ("script tower", { String(repeating: "x^{", count: $0) + "x" + String(repeating: "}", count: $0) }),
            ("over", { String(repeating: "a \\over ", count: $0) + "b" }),
            ("mixed", { String(repeating: "\\left(\\sqrt{", count: $0 / 2) + "x" + String(repeating: "}\\right)", count: $0 / 2) }),
        ]
        for (name, make) in chains {
            XCTAssertNil(MathLimits.check(make(MathLimits.maxDepth)), name)
            XCTAssertEqual(MathLimits.check(make(MathLimits.maxDepth + 2)), .tooDeep, name)
            XCTAssertEqual(MathLimits.check(make(200)), .tooDeep, name)
        }
        // Siblings and chains that do not nest stay accepted, however long.
        for flat in [String(repeating: "x^x", count: 800), String(repeating: "x_x^y", count: 600), String(repeating: "^", count: 2_000),
                     String(repeating: "\\frac{a}{b}+", count: 300), String(repeating: "\\sqrt x \\hat y ", count: 200),
                     String(repeating: "\\alpha", count: 600), String(repeating: "\\left(x\\right)", count: 200),
                     String(repeating: "\\sqrt[3]{x}", count: 300), String(repeating: "\\big( x \\big)", count: 200)] {
            XCTAssertNil(MathLimits.check(flat), String(flat.prefix(30)))
        }
        // A closer with nothing open closes nothing: it cannot pay for deeper nesting after it.
        let nest = { (n: Int) in String(repeating: "{", count: n) + "x" + String(repeating: "}", count: n) }
        XCTAssertEqual(MathLimits.check(String(repeating: "}", count: 100) + nest(MathLimits.maxDepth + 1)), .tooDeep)
        XCTAssertEqual(MathLimits.check(String(repeating: "\\right)", count: 100) + String(repeating: "\\left(", count: 33)), .tooDeep)
        XCTAssertEqual(MathLimits.check(String(repeating: "\\end{x}", count: 100) + String(repeating: "\\begin{x}", count: 33)), .tooDeep)
        XCTAssertEqual(MathLimits.check(String(repeating: "]", count: 100) + String(repeating: "\\sqrt[", count: 33)), .tooDeep)
        XCTAssertEqual(MathLimits.argumentCounts["frac"], 2)
        XCTAssertEqual(MathLimits.argumentCounts["sqrt"], 1)
        XCTAssertNil(MathLimits.argumentCounts["alpha"])
    }

    // MARK: The analyzer (step 3)

    func testTheAnalysisRecordsTheFormulasWithLookupsAndPreviewBlocks() {
        let s = "Inline $a$ and $b$ here.\n\n$$\nx^2\n$$\n\n```math\ny\n```\n\ntext $$z$$ end\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.math, MathSyntax.parse(s).formulas)
        XCTAssertEqual(a.math.map(Formula.init), [
            Formula(.inline, "a"), Formula(.inline, "b"), Formula(.block(fenced: false), "x^2"),
            Formula(.block(fenced: true), "y"), Formula(.inlineDisplay, "z"),
        ])
        let ns = NSString(string: s)
        // `.math` spans: every formula but the fence, which stays a code block (with its copy record).
        XCTAssertEqual(a.spans.filter { $0.flags.contains(.math) }.map { ns.substring(with: $0.range) },
                       ["$a$", "$b$", "$$\nx^2\n$$", "$$z$$"])
        XCTAssertEqual(a.codeBlocks.map(\.text), ["y"])
        // Display blocks are preview blocks revealed by their whole range.
        let math = a.previewBlocks.filter { if case .math = $0.kind { return true } else { return false } }
        XCTAssertEqual(math.map(\.kind), [.math(source: "x^2"), .math(source: "y")])
        XCTAssertEqual(math.map(\.reveal), [a.math[2].range, a.math[3].range])
        XCTAssertEqual(math.map(\.firstLine), [2, 6])
        XCTAssertEqual(math.map(\.lastLine), [4, 8])
        // `$$` block lines stay body lines.
        XCTAssertEqual((2...4).map { a.lines[$0].kind }, [.body, .body, .body])

        // Lookups: inclusive of both ends, by line, all on one line.
        let first = a.math[0].range
        XCTAssertEqual(a.mathIndex(touching: NSRange(location: first.location, length: 0)), 0)
        XCTAssertEqual(a.mathIndex(touching: NSRange(location: NSMaxRange(first), length: 0)), 0)
        XCTAssertNil(a.mathIndex(touching: NSRange(location: NSMaxRange(first) + 1, length: 0)))
        XCTAssertEqual(a.mathIndex(touching: NSRange(location: 0, length: s.utf16.count)), 0)
        XCTAssertEqual(a.mathIndex(containingLine: 0), 0)
        XCTAssertEqual(a.math(onLine: 0).map(\.source), ["a", "b"])
        XCTAssertNil(a.mathIndex(containingLine: 1))
        XCTAssertEqual(a.mathIndex(containingLine: 3), 2)
        XCTAssertEqual(a.mathIndex(containingLine: 7), 3)
        XCTAssertEqual(a.math(onLine: 10).map(\.source), ["z"])
        XCTAssertTrue(a.math(onLine: 11).isEmpty)
    }

    /// R6 in the analysis: no emphasis inside a formula, emphasis around one.
    func testSubscriptsInAFormulaAreNotItalic() {
        let s = "$a_i b_i$ and $c*d*e$\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertFalse(a.spans.contains { $0.flags.contains(.italic) || $0.flags.contains(.bold) })
        XCTAssertEqual(a.markers.map(\.range), a.math.map(\.range), "one marker per formula, nothing inside")
        let around = "*a $x*y$ b*\n"
        let b = MarkdownAnalyzer.analyze(around)
        XCTAssertEqual(b.spans.filter { $0.flags.contains(.italic) }.map(\.range), [NSRange(location: 0, length: 11)])
        XCTAssertEqual(b.math.map(\.source), ["x*y"])
    }

    /// The pseudo-headings a `$$` block is parsed as are never headings, fold regions, contents rows or heading ids; a heading
    /// with a formula keeps its source in the contents.
    func testBlocksAreNoHeadingsAndTitlesKeepTheSource() {
        let s = "# Title\n\nText.\n$$\nx\n$$\n---\n\n## Euler $e^{i\\pi}$\n\nmore\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.headings.map(\.title), ["Title", "Euler $e^{i\\pi}$"])
        XCTAssertEqual(a.headings.map(\.plainTitle), ["Title", "Euler $e^{i\\pi}$"])
        XCTAssertEqual(TableOfContents(headings: a.headings).rows.map(\.title), ["Title", "Euler $e^{i\\pi}$"])
        XCTAssertEqual(a.foldRegions.map(\.anchor), [0, NSString(string: s).range(of: "## Euler").location])
        XCTAssertEqual(a.lines[6].kind, .hr, "a `---` under a block is a rule")
        XCTAssertEqual(a.math.map(Formula.init), [Formula(.block(fenced: false), "x"), Formula(.inline, "e^{i\\pi}")])
    }

    /// Formulas in table cells are recorded (the grid shows their source) with the cell's `\|` read as `|`; a cell analysed on its own
    /// finds them in its own coordinates.
    func testFormulasInTables() {
        let s = "| h |\n| - |\n| $a\\|b$ |\n"
        let a = MarkdownAnalyzer.analyze(s)
        XCTAssertEqual(a.math.map(Formula.init), [Formula(.inline, "a|b")])
        XCTAssertEqual(a.math.first?.range, NSString(string: s).range(of: "$a\\|b$"))
        XCTAssertEqual(a.lines[2].kind, .tableRow)
        XCTAssertTrue(a.spans.contains { $0.flags.contains(.math) && $0.range == a.math[0].range })

        XCTAssertEqual(a.markers.filter { $0.flags.contains(.math) }.map(\.reveal), [NSRange(location: 0, length: s.utf16.count)],
                       "a formula in a table's source is always revealed, like the table's other markers")
        XCTAssertTrue(a.hiddenMarkerIndices(selection: NSRange(location: 0, length: 0)).isEmpty)

        let cell = MarkdownAnalyzer.analyzeTableCell("x $y_1$ and $$z$$")
        XCTAssertEqual(cell.math.map(Formula.init), [Formula(.inline, "y_1"), Formula(.inlineDisplay, "z")])
        XCTAssertEqual(cell.math.map(\.range), [NSRange(location: 2, length: 5), NSRange(location: 12, length: 5)])
        XCTAssertFalse(cell.spans.contains { $0.flags.contains(.italic) })
        XCTAssertFalse(cell.markers.contains { $0.flags.contains(.math) }, "the grid shows a cell's formulas as source")
    }

    /// D2: each inline formula (either kind) is one `.math` marker over its whole range whose reveal is that range, so the selection
    /// touching either end reveals it; a display block has no marker (its card collapses the lines instead).
    func testAnInlineFormulaIsOneMarkerRevealedByTouchingIt() {
        let s = "a $x^2$ b $$y$$ c\n\n$$\nz\n$$\n\n# H $w$\n"
        let a = MarkdownAnalyzer.analyze(s)
        let ns = NSString(string: s)
        let math = a.markers.filter { $0.flags.contains(.math) }
        XCTAssertEqual(math.map { ns.substring(with: $0.range) }, ["$x^2$", "$$y$$", "$w$"])
        XCTAssertEqual(math.map(\.reveal), math.map(\.range))
        let x = ns.range(of: "$x^2$")
        func hidden(_ sel: NSRange) -> Bool {
            a.hiddenMarkerIndices(selection: sel).contains { a.markers[$0].range == x }
        }
        XCTAssertTrue(hidden(NSRange(location: 0, length: 0)))
        XCTAssertTrue(hidden(NSRange(location: NSMaxRange(x) + 1, length: 0)))
        XCTAssertFalse(hidden(NSRange(location: x.location, length: 0)), "a caret at the opening $")
        XCTAssertFalse(hidden(NSRange(location: NSMaxRange(x), length: 0)), "a caret after the closing $")
        XCTAssertFalse(hidden(NSRange(location: 3, length: 1)), "a selection inside")
        XCTAssertFalse(hidden(NSRange(location: 0, length: ns.length)), "a selection that covers it")
        XCTAssertEqual(a.headings.first { $0.level == 1 }?.plainTitle, "H $w$", "the contents title keeps the source")
    }

    /// Highlight, footnotes and bare URLs do not reach into a formula; a URL that runs into one is not linked.
    func testExtensionsDoNotReachIntoFormulas() {
        let s = "==a $x$ b== and $==y==$ and $[^1]$ and see https://e.com/$x$ here\n"
        let a = MarkdownAnalyzer.analyze(s)
        let ns = NSString(string: s)
        XCTAssertEqual(a.spans.filter { $0.flags.contains(.highlight) }.map { ns.substring(with: $0.range) }, ["==a $x$ b=="])
        XCTAssertFalse(a.spans.contains { $0.flags.contains(.footnote) })
        XCTAssertTrue(a.links.isEmpty, "\(a.links)")
        XCTAssertEqual(a.math.map(\.source), ["x", "==y==", "[^1]", "x"])
    }

    func testTheWholeFixtureThroughTheAnalyzer() throws {
        let text = try Self.fixture()
        let a = MarkdownAnalyzer.analyze(text)
        XCTAssertEqual(a.math.map(Formula.init), try Self.rows().flatMap(\.formulas))
        XCTAssertEqual(a.headings.filter { $0.level == 2 }.count, try Self.rows().count, "no block became a heading")
        XCTAssertEqual(a.headings.filter { $0.level != 2 }.map(\.title), ["Math corpus", "Heading $x^2$"])
    }

    // MARK: Cost (R20)

    private func cpuSeconds<T>(_ body: () throws -> T) rethrows -> (value: T, seconds: Double) {
        func now() -> Double {
            var ts = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
        }
        let start = now()
        let value = try body()
        return (value, now() - start)
    }

    /// A document with 1,000 formulas costs a bounded multiple of the same text with each `$` replaced by `¤` (no math): two parses
    /// plus the scans. Measured on an M-series Mac in a debug build: 2.2 to 2.3× (M14, always `maxPasses`: 4.15×, which fails).
    func testAnalysingADocumentFullOfMathCostsABoundedMultipleOfPlainText() {
        var math = ""
        for i in 0..<200 {
            math += "Paragraph \(i) with $x_{\(i)}^2$, **bold**, $\\frac{a}{b}$ and *it* $y$ and `code` $z_i$.\n\n"
            math += "$$\n\\sum_{k=1}^{\(i)} k\n$$\n\n"
        }
        let plain = String(math.map { $0 == "$" ? "¤" : $0 })
        XCTAssertEqual(MarkdownAnalyzer.analyze(math).math.count, 1_000)
        XCTAssertTrue(MarkdownAnalyzer.analyze(plain).math.isEmpty)
        let base = min(cpuSeconds { MarkdownAnalyzer.analyze(plain) }.seconds, cpuSeconds { MarkdownAnalyzer.analyze(plain) }.seconds)
        let cost = min(cpuSeconds { MarkdownAnalyzer.analyze(math) }.seconds, cpuSeconds { MarkdownAnalyzer.analyze(math) }.seconds)
        let ratio = cost / max(base, 0.0005)
        let timing = String(format: "analyze math=%.3fs plain=%.3fs ratio=%.2f", cost, base, ratio)
        print("TIMING: \(timing)")
        XCTAssertLessThanOrEqual(ratio, 3, timing)
    }
}

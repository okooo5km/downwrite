import XCTest
import Markdown
@testable import DownwriteCore

/// The incremental analysis (2026-11-28-perf, K2) is exactly the full analysis: over every fixture corpus and mixed documents,
/// thousands of random edits applied one after another, each step starting from the previous *incremental* result (so a mistake would
/// carry on and grow), and after each step the whole `MarkdownAnalysis` and the state the next step reads are compared with a full
/// analysis of the same text. okooo5km(十里)
final class IncrementalAnalysisTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func fixture(_ name: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("Tests/Fixtures").appendingPathComponent(name), encoding: .utf8)
    }

    static let corpora = ["callouts.md", "data-tables.md", "definition-lists.md", "emoji.md", "export-demo.md", "fold-demo.md",
                          "highlight-demo.md", "math.md", "supsub.md", "front-matter.txt"]

    /// Something of everything in one document: the corpora, footnotes, NFC next to NFD, tables, code, tasks, HTML, `$$`, lists, quotes.
    static func mixed() throws -> String {
        var parts = try ["export-demo.md", "highlight-demo.md", "callouts.md", "math.md"].map { try fixture($0) }
        parts.append("Café au lait, cafe\u{301} au lait. [^n] and [^m]\n\n[^n]: A note.\n[^m]: Another, with $x^2$ in it.\n")
        parts.append("| a | b |\n| --- | --- |\n| 1 | 2 |\n\n```swift\nlet s = \"text\" // done\n```\n\n- [ ] task\n- [x] done\n")
        parts.append("<details>\n<summary>More</summary>\n\nHidden **text**.\n\n</details>\n\n<!-- a\n\ncomment -->\n\nAfter.\n")
        parts.append("$$\nx^2\n$$\n\nText $a$ and 𝔸 astral 🎉 :tada:\n\n> quote\n> > nested\n\n1. one\n\n   two\n\n2. three\n")
        return parts.joined(separator: "\n\n")
    }

    /// A long document with no footnotes: headings, prose, lists, a table and code, repeated.
    static func prose(sections: Int) -> String {
        var out = ""
        for i in 0..<sections {
            out += "## Section \(i)\n\nSome **bold** text and *italic* text with `code` and a [link](https://example.com/\(i)).\n\n"
            out += "Another paragraph that runs on for a while, with :tada: and $x_\(i)$ inside, and ==marks== too.\n\n"
            out += "- item one\n- item two\n  continued\n\n| h | k |\n| --- | --- |\n| \(i) | v |\n\n```python\nprint(\(i))\n```\n\n"
        }
        return out
    }

    // MARK: Random edits

    struct Rng {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 33 }
        mutating func int(_ n: Int) -> Int { n <= 0 ? 0 : Int(next() % UInt64(n)) }
    }

    static let pieces = ["a", "x", " ", "\t", "\n", "\n\n", "*", "**", "_", "`", "```", "~~~", "$", "$$", "$$\n", "[", "]", "[^n]", "[^n]: x\n",
                         "^", "~", ":", ":tada:", "|", "| x |", "-", "- ", "1. ", "#", "## ", ">", "> [!NOTE] ", "é", "e\u{301}", "🎉", "𝔸",
                         "\\", "<b>", "</b>", "<div>", "<!--", "-->", "---\n", "+++\n", "===", "    ", "[TOC]", "=", "<", "\n- ",
                         ": def\n", "```csv\n", "```math\n"]

    /// How many edits of each kind `randomEdit` made (type, delete, paste, join, cut, replace), so a shrunk chain can show it still
    /// makes every kind.
    nonisolated(unsafe) static var editKinds: [String: Int] = [:]

    /// One random edit of `text`: typed pieces, deletions, multi-line pastes of the document's own lines, replacements, joins and splits.
    static func randomEdit(_ text: NSString, _ r: inout Rng) -> (NSRange, String) {
        let n = text.length
        func boundary(_ p: Int) -> Int {
            guard p > 0, p < n else { return max(0, min(p, n)) }
            return text.rangeOfComposedCharacterSequence(at: p).location
        }
        var at = boundary(r.int(n + 1))
        if r.int(3) == 0 { at = text.lineRange(for: NSRange(location: min(at, max(0, n - 1)), length: 0)).location }
        if r.int(8) == 0 { at = r.int(2) == 0 ? 0 : n }
        var range = NSRange(location: at, length: 0)
        var insert = ""
        let kind = r.int(11)
        editKinds[["type", "type", "type", "type", "type", "delete", "delete", "paste", "join", "cut", "replace"][kind], default: 0] += 1
        switch kind {
        case 0...4: insert = pieces[r.int(pieces.count)]
        case 5, 6: range.length = boundary(min(n, at + 1 + r.int(r.int(2) == 0 ? 2 : 40))) - at
        case 7:
            let from = boundary(r.int(n + 1))
            let lines = text.lineRange(for: NSRange(location: min(from, max(0, n - 1)), length: min(n - min(from, max(0, n - 1)), 1 + r.int(200))))
            insert = text.substring(with: lines)
        case 8:                                                    // join this line with the next
            let line = text.lineRange(for: NSRange(location: min(at, max(0, n - 1)), length: 0))
            if NSMaxRange(line) > 0, NSMaxRange(line) <= n, NSMaxRange(line) - 1 >= 0, text.character(at: NSMaxRange(line) - 1) == 10 {
                range = NSRange(location: NSMaxRange(line) - 1, length: 1)
            }
        case 9:                                                    // cut whole lines
            let line = text.lineRange(for: NSRange(location: min(at, max(0, n - 1)), length: min(n - min(at, max(0, n - 1)), r.int(120))))
            range = line
        default:
            range.length = boundary(min(n, at + 1 + r.int(6))) - at
            insert = pieces[r.int(pieces.count)]
        }
        return (range, insert)
    }

    /// The first stored property where two analyses differ, for a readable failure.
    static func difference(_ a: MarkdownAnalysis, _ b: MarkdownAnalysis) -> String {
        let ma = Mirror(reflecting: a), mb = Mirror(reflecting: b)
        for (x, y) in zip(ma.children, mb.children) {
            if String(describing: x.value) != String(describing: y.value) {
                if let xs = x.value as? [Any], let ys = y.value as? [Any] {
                    for i in 0..<max(xs.count, ys.count) {
                        let l = i < xs.count ? String(describing: xs[i]) : "-", r = i < ys.count ? String(describing: ys[i]) : "-"
                        if l != r { return "\(x.label ?? "?") [\(i)] (counts \(xs.count)/\(ys.count)):\n incremental \(l)\n full        \(r)" }
                    }
                }
                return "\(x.label ?? "?"):\n incremental \(String(describing: x.value).prefix(600))\n full        \(String(describing: y.value).prefix(600))"
            }
        }
        return "no difference"
    }

    /// What the next step reads must be the full analysis' too (or the next step would start from a different place).
    static func stateDifference(_ s: AnalysisState, _ f: AnalysisState) -> String? {
        let p = s.parts, q = f.parts
        if s.cuts != f.cuts { return "cuts \(s.cuts.prefix(40)) vs \(f.cuts.prefix(40))" }
        if p.spanEnds != q.spanEnds { return "spanEnds \(p.spanEnds) vs \(q.spanEnds)" }
        if p.markerEnds != q.markerEnds { return "markerEnds \(p.markerEnds) vs \(q.markerEnds)" }
        if p.blank != q.blank { return "blank" }
        if p.startsClean != q.startsClean { return "startsClean" }
        if p.blockStarts != q.blockStarts { return "blockStarts" }
        if p.fenceOpen != q.fenceOpen { return "fenceOpen" }
        if p.foldHeadings != q.foldHeadings { return "foldHeadings" }
        if p.foldItems != q.foldItems { return "foldItems" }
        if p.definitions != q.definitions { return "definitions" }
        if p.candidates != q.candidates { return "candidates" }
        if p.converged != q.converged { return "converged" }
        let sr = p.foundReferences.sorted { $0.range.location < $1.range.location }, fr = q.foundReferences.sorted { $0.range.location < $1.range.location }
        if sr != fr { return "foundReferences" }
        if s.referenceDefinitionMarks != max(0, f.referenceDefinitionMarks) && s.referenceDefinitionMarks != 0 { return "referenceDefinitionMarks" }
        return nil
    }

    /// Chains `edits` random edits from `text`; every step equal to a full analysis. Returns (incremental, total, reasons).
    @discardableResult
    func chain(_ text: String, label: String, edits: Int, seed: UInt64, file: StaticString = #filePath, line: UInt = #line) -> (Int, Int, [String: Int]) {
        let started = Date()
        defer { print("CHAIN-TIME: \(label) \(edits) edits \(String(format: "%.1f", Date().timeIntervalSince(started))) s, \(text.utf16.count) units") }
        var r = Rng(state: seed)
        var current = text as NSString
        var state = IncrementalAnalysis.analyzeFully(text)
        let initialPermanent = state.referenceDefinitionMarks > 0 || !state.parts.converged
        var fast = 0
        var reasons: [String: Int] = [:]
        var log: [String] = []
        for k in 0..<edits {
            let (range, insert) = Self.randomEdit(current, &r)
            let next = current.replacingCharacters(in: range, with: insert) as NSString
            log.append("replace \(range) with \(insert.debugDescription)")
            let edit = TextEdit(range: range, replacement: insert, selection: NSRange(location: range.location + (insert as NSString).length, length: 0))
            let outcome = IncrementalAnalysis.analyze(next as String, after: state, edit: edit)
            let full = IncrementalAnalysis.analyzeFully(next as String)
            if outcome.isIncremental { fast += 1 } else { reasons[outcome.fallbackReason!, default: 0] += 1 }
            if outcome.state.analysis != full.analysis {
                XCTFail("\(label), edit \(k) (\(log.suffix(3).joined(separator: "; "))): \(Self.difference(outcome.state.analysis, full.analysis))", file: file, line: line)
                return (fast, k + 1, reasons)
            }
            if k % 25 == 0, outcome.state.analysis != MarkdownAnalyzer.analyze(next as String) {
                XCTFail("\(label), edit \(k): analyzeFully differs from analyze", file: file, line: line)
                return (fast, k + 1, reasons)
            }
            if outcome.isIncremental, let d = Self.stateDifference(outcome.state, full) {
                XCTFail("\(label), edit \(k) (\(log.suffix(3).joined(separator: "; "))): state differs: \(d)", file: file, line: line)
                return (fast, k + 1, reasons)
            }
            state = outcome.state
            current = next
            // Keep it bounded, and start again from the corpus when an edit made the whole document one that is always analysed in
            // full (a `]:` typed somewhere, formulas that never settle), unless the corpus itself is one.
            let permanent = state.referenceDefinitionMarks > 0 || !state.parts.converged
            if current.length > 60_000 || (permanent && !(initialPermanent)) {
                current = text as NSString; state = IncrementalAnalysis.analyzeFully(text)
            }
        }
        return (fast, edits, reasons)
    }

    // MARK: Oracle

    /// DW_DEBUG_CHAIN=<corpus>:<seed>:<edit>: replays a chain and prints the window's view of the failing step (development aid).
    func testDebugChain() throws {
        guard let spec = ProcessInfo.processInfo.environment["DW_DEBUG_CHAIN"] else { return }
        let f = spec.split(separator: ":").map(String.init)
        let text = f[0] == "mixed" ? try Self.mixed() : (f[0] == "prose" ? Self.prose(sections: 30) : try Self.fixture(f[0]))
        var r = Rng(state: UInt64(f[1])!)
        var current = text as NSString
        var state = IncrementalAnalysis.analyzeFully(text)
        for k in 0...Int(f[2])! {
            let (range, insert) = Self.randomEdit(current, &r)
            let next = current.replacingCharacters(in: range, with: insert) as NSString
            let edit = TextEdit(range: range, replacement: insert, selection: range)
            let outcome = IncrementalAnalysis.analyze(next as String, after: state, edit: edit)
            if k == Int(f[2])! {
                let full = MarkdownAnalyzer.analyze(next as String)
                print("DEBUG edit \(range) \(insert.debugDescription) incremental=\(outcome.isIncremental) \(outcome.fallbackReason ?? "")")
                print("DEBUG old text head: \((current.substring(to: min(400, current.length))).debugDescription)")
                print("DEBUG cuts before: \(state.cuts.prefix(30))")
                print("DEBUG diff: \(Self.difference(outcome.state.analysis, full))")
                let a = outcome.state.analysis, b = full
                for (i, (x, y)) in zip(a.spans, b.spans).enumerated().prefix(12) { print("DEBUG span \(i): \(x) | \(y)") }
            }
            state = outcome.state
            current = next
        }
    }

    /// Every corpus, the mixed documents and long prose, each a chain of random edits from a fixed seed. Always on, it is sized for
    /// CI: 850 edits, about 21 s in a debug build (each step pays two or three full analyses). The mixed document holds math.md,
    /// whose formulas never settle, so every one of its edits is a full analysis (equal by construction) at about 0.5 s a step: it
    /// gets 10; the same document without math.md is the one whose edits take the window. The large version (8,000 edits, 285 s in debug, which alone ran
    /// `ci-local` out of its test time) runs when `DW_FUZZ` is set, the gate's own switch.
    func testRandomEditsOverEveryCorpusEqualAFullAnalysis() throws {
        let large = ProcessInfo.processInfo.environment["DW_FUZZ"] != nil
        let (perCorpus, mixedEdits, richEdits, refEdits, proseEdits) = large ? (400, 1_200, 2_000, 200, 600) : (60, 10, 100, 40, 100)
        Self.editKinds = [:]
        var fast = 0, total = 0
        var reasons: [String: Int] = [:]
        for (i, name) in Self.corpora.enumerated() {
            let (f, t, why) = chain(try Self.fixture(name), label: name, edits: perCorpus, seed: UInt64(2_000 + i))
            fast += f; total += t
            reasons.merge(why, uniquingKeysWith: +)
            print("INCREMENTAL-ANALYSIS: \(name): \(f) of \(t)")
        }
        let (f, t, why) = chain(try Self.mixed(), label: "mixed", edits: mixedEdits, seed: 99)
        fast += f; total += t
        reasons.merge(why, uniquingKeysWith: +)
        let rich = try Self.mixed().replacingOccurrences(of: try Self.fixture("math.md"), with: "$$\nx\n$$\n\nInline $a+b$ here.\n")
            .replacingOccurrences(of: "]: https://x", with: "] https://x").replacingOccurrences(of: "[!NOTE]: x", with: "[!NOTE] x")
        let (f1, t1, why1) = chain(rich, label: "mixed without math.md", edits: richEdits, seed: 31)
        fast += f1; total += t1
        reasons.merge(why1, uniquingKeysWith: +)
        print("INCREMENTAL-ANALYSIS: rich: \(f1) of \(t1)")
        // Link reference definitions far from the references that use them: always analysed in full, and still equal.
        let refs = "[link]: https://example.com\n[other]: /x \"T\"\n\n" + Self.prose(sections: 8).replacingOccurrences(of: "a [link](https://example.com/", with: "[link] and [text][other] (")
        chain(refs, label: "reference definitions", edits: refEdits, seed: 13)
        let (f2, t2, why2) = chain(Self.prose(sections: 30), label: "prose", edits: proseEdits, seed: 7)
        fast += f2; total += t2
        reasons.merge(why2, uniquingKeysWith: +)
        print("INCREMENTAL-ANALYSIS: \(fast) of \(total) random edits took the window; kinds \(Self.editKinds.sorted { $0.key < $1.key }); fallbacks: \(reasons.sorted { $0.value > $1.value })")
        XCTAssertGreaterThan(fast, total / 3, "a guard that always falls back proves nothing")
        for kind in ["type", "delete", "paste", "join", "cut", "replace"] {
            XCTAssertGreaterThanOrEqual(Self.editKinds[kind] ?? 0, 20, "every kind of edit is made: \(kind)")
        }
    }

    /// Ordinary typing in prose: a character typed at the end of each prose line of the mixed document and of a long footnote-free one,
    /// one after another. Nearly all take the window.
    func testTypingInProseTakesTheWindow() throws {
        // (The mixed document without math.md, whose formulas never settle by design: such a document is always analysed in full.)
        var docs = [("mixed", try Self.mixed().replacingOccurrences(of: try Self.fixture("math.md"), with: "")
                        .replacingOccurrences(of: "]: https://x", with: "] https://x").replacingOccurrences(of: "[!NOTE]: x", with: "[!NOTE] x")),
                    ("prose", Self.prose(sections: 40))]
        if let path = ProcessInfo.processInfo.environment["DW_PERF_DOC"] { docs.append(("bench", try String(contentsOfFile: path, encoding: .utf8))) }
        for (label, text) in docs {
            var current = text as NSString
            var state = IncrementalAnalysis.analyzeFully(text)
            var fast = 0, total = 0
            var reasons: [String: Int] = [:]
            var offset = 0
            while offset < current.length {
                let line = current.lineRange(for: NSRange(location: offset, length: 0))
                var inserted = 0
                defer { offset = NSMaxRange(line) + inserted }
                let a = state.analysis
                let li = a.lineIndex(at: line.location)
                let ls = a.lines[li]
                guard ls.kind == .body, ls.quoteDepth == 0, ls.listDepth == 0, ls.contentEnd - ls.range.location > 20,
                      let first = current.substring(with: ls.contentRange).unicodeScalars.first, CharacterSet.letters.contains(first) else { continue }
                let at = ls.contentEnd
                let next = current.replacingCharacters(in: NSRange(location: at, length: 0), with: "x") as NSString
                let outcome = IncrementalAnalysis.analyze(next as String, after: state,
                                                          edit: TextEdit(range: NSRange(location: at, length: 0), replacement: "x", selection: NSRange(location: at + 1, length: 0)))
                XCTAssertEqual(outcome.state.analysis, MarkdownAnalyzer.analyze(next as String), "\(label): typing at \(at)")
                total += 1
                if outcome.isIncremental { fast += 1 } else { reasons[outcome.fallbackReason!, default: 0] += 1 }
                state = outcome.state
                current = next
                inserted = 1
            }
            print("INCREMENTAL-ANALYSIS: prose typing in \(label): \(fast) of \(total) took the window; fallbacks: \(reasons)")
            // (The mixed document has three short paragraphs right above its footnote definitions, which are the guard block there.)
            XCTAssertGreaterThanOrEqual(Double(fast), (label == "mixed" ? 0.85 : 0.9) * Double(total), "\(label): \(reasons)")
        }
    }

    // MARK: The big fuzz (env-gated: DW_FUZZ=<edits> [DW_FUZZ_DISABLE=<check>] [DW_FUZZ_SEED=<n>]; DW_FUZZ_CORPORA=<edits per corpus>)

    /// Blocks for small documents built around what each check is for: lazy continuation, setext underlines, containers over blank
    /// lines, indented code after a list, HTML blocks of every start condition, link reference definitions, `$$` blocks, footnote
    /// definitions with continuation lines, rules against setext against list items, tables, fences, headings, definition lists.
    static let blocks = [
        "Lazy line one\ncontinued here", "Plain paragraph with *emphasis* and [ref] and [text][ref].", "> quote\ncontinued lazily",
        "> q\n>\n> more", "- item\n\n  continued para\n\n      code in item", "1. one\n2. two", "    indented code\n    more",
        "- a\n- b\n\n    code after a list", "Setext\n===", "Setext two\n---", "***", "---", "- - -", "* * *", "<div>\nx\n</div>",
        "<!-- c\n\nc -->", "<pre>\n\nx\n</pre>", "<script>\nx\n\ny\n</script>", "<style>\n\n</style>", "<?php x\n\n?>",
        "<!DOCTYPE html>", "<![CDATA[\nx\n\n]]>", "<custom-tag>\nx", "<span>inline</span> text",
        "$$\na\n$$", "$$ x $$", "Text $a$ and $$b$$.", "$$\nopen", "[^1]: note\n    continued\n\n    more para", "Text[^1] and[^2].",
        "[^2]: second", "| a | b |\n| - | - |\n| 1 | 2 |", "a\n:---\nb", "```\ncode\n\n```", "~~~\nx", "# H", "## H2 {#id}",
        "Term\n: def", "Para\n    still para", "  two-space para", "[TOC]", ":tada: emoji", "> [!NOTE] Title\n> body",
    ]
    static let biasedPieces = ["\n", "\n\n", "    ", "  ", "===", "---", "- ", "1. ", "> ", "<div>", "<!--", "-->", "<pre>", "</pre>",
                               "<script>", "$$", "[^1]: ", "[ref]: /u", "```", "~~~", "|", ":---", "* * *", "x", " ", "[", "]", ":", "\t", "#"]

    static func smallDocument(_ r: inout Rng) -> String {
        var out = ""
        // A link reference definition makes the whole document one the window never takes: only in one document in eight.
        if r.int(8) == 0 { out += r.int(2) == 0 ? "[ref]: /url\n\n" : "[ref]:\n  /url \"t\"\n\n" }
        for i in 0..<(8 + r.int(10)) {
            if i > 0 { out += r.int(5) == 0 ? "\n" : "\n\n" }
            out += blocks[r.int(blocks.count)]
        }
        return out + (r.int(2) == 0 ? "\n" : "")
    }

    /// One edit biased to line starts and ends, joins and splits, and pasted blocks.
    static func biasedEdit(_ text: NSString, _ r: inout Rng) -> (NSRange, String) {
        let n = text.length
        func boundary(_ p: Int) -> Int {
            guard p > 0, p < n else { return max(0, min(p, n)) }
            return text.rangeOfComposedCharacterSequence(at: p).location
        }
        var at = boundary(r.int(n + 1))
        let line = text.lineRange(for: NSRange(location: min(at, max(0, n - 1)), length: 0))
        switch r.int(4) {
        case 0: at = line.location
        case 1: at = max(line.location, NSMaxRange(line) - (NSMaxRange(line) > line.location && text.character(at: NSMaxRange(line) - 1) == 10 ? 1 : 0))
        default: break
        }
        switch r.int(8) {
        case 0...2: return (NSRange(location: at, length: 0), biasedPieces[r.int(biasedPieces.count)])
        case 3: return (NSRange(location: at, length: boundary(min(n, at + 1)) - at), "")
        case 4:                                                    // delete a line break: a join, often at a block's edge
            if NSMaxRange(line) > 0, NSMaxRange(line) <= n, text.character(at: NSMaxRange(line) - 1) == 10 {
                return (NSRange(location: NSMaxRange(line) - 1, length: 1), "")
            }
            return (NSRange(location: at, length: 0), "\n")
        case 5: return (line, "")
        case 6: return (NSRange(location: at, length: 0), "\n" + blocks[r.int(blocks.count)] + "\n")
        default: return (NSRange(location: at, length: boundary(min(n, at + 1 + r.int(4))) - at), biasedPieces[r.int(biasedPieces.count)])
        }
    }

    func testBigFuzz() throws {
        let env = ProcessInfo.processInfo.environment
        if let s = env["DW_FUZZ"], let edits = Int(s) {
            let disabled = env["DW_FUZZ_DISABLE"].map { Set($0.split(separator: ",").map(String.init)) } ?? []
            IncrementalAnalysis.disabledChecks = disabled
            defer { IncrementalAnalysis.disabledChecks = [] }
            var r = Rng(state: UInt64(env["DW_FUZZ_SEED"] ?? "1") ?? 1)
            var fast = 0, mismatches = 0, done = 0
            var reasons: [String: Int] = [:]
            while done < edits {
                let start = Self.smallDocument(&r)
                var current = start as NSString
                var state = IncrementalAnalysis.analyzeFully(start)
                var log: [String] = []
                for _ in 0..<200 where done < edits {
                    let (range, insert) = Self.biasedEdit(current, &r)
                    let next = current.replacingCharacters(in: range, with: insert) as NSString
                    log.append("replace \(range) with \(insert.debugDescription)")
                    let edit = TextEdit(range: range, replacement: insert, selection: range)
                    let outcome = IncrementalAnalysis.analyze(next as String, after: state, edit: edit)
                    let full = IncrementalAnalysis.analyzeFully(next as String)
                    done += 1
                    if outcome.isIncremental { fast += 1 } else { reasons[outcome.fallbackReason!, default: 0] += 1 }
                    let bad = outcome.state.analysis != full.analysis ? Self.difference(outcome.state.analysis, full.analysis)
                        : (outcome.isIncremental ? Self.stateDifference(outcome.state, full).map { "state: " + $0 } : nil)
                    if let bad {
                        mismatches += 1
                        if mismatches <= 5 {
                            print("FUZZ-MISMATCH \(mismatches): before \((current as String).debugDescription) edit \(range) \(insert.debugDescription) :: \(bad.prefix(600).replacingOccurrences(of: "\n", with: " / "))")
                        }
                        break                                       // (a fresh document: errors would only pile up)
                    }
                    state = outcome.state
                    current = next
                    // A `]:` typed somewhere makes the rest of this document full analyses: start a fresh one (unless that check is off).
                    if state.referenceDefinitionMarks > 0, !disabled.contains("refDocument"), r.int(4) == 0 { break }
                }
            }
            print("FUZZ: disabled \(disabled.sorted()) edits \(done) mismatches \(mismatches) window \(fast) fallbacks \(reasons.sorted { $0.value > $1.value }.prefix(8))")
            if disabled.isEmpty { XCTAssertEqual(mismatches, 0) }
        }
        if let s = env["DW_FUZZ_CORPORA"], let edits = Int(s) {
            var fast = 0, total = 0
            let rich = try Self.mixed().replacingOccurrences(of: try Self.fixture("math.md"), with: "$$\nx\n$$\n\nInline $a+b$ here.\n")
                .replacingOccurrences(of: "]: https://x", with: "] https://x").replacingOccurrences(of: "[!NOTE]: x", with: "[!NOTE] x")
            var docs = try Self.corpora.map { ($0, try Self.fixture($0)) }
            docs += [("rich", rich), ("prose", Self.prose(sections: 30))]
            for (i, (name, text)) in docs.enumerated() {
                let (f, t, _) = chain(text, label: name, edits: edits, seed: UInt64(90_000 + i))
                fast += f; total += t
                print("FUZZ-CORPUS: \(name) \(f) of \(t) in the window")
            }
            print("FUZZ-CORPORA: \(total) chained edits, \(fast) in the window")
        }
    }

    // MARK: Hand-written cases, one per thing the window must not get wrong

    /// Each case: a document, an edit (where `|` marks the place in the first string, replaced by the second) and the expected path.
    private func check(_ doc: String, insert: String, delete: Int = 0, _ label: String, file: StaticString = #filePath, line: UInt = #line) -> IncrementalAnalysis.Outcome {
        let marker = (doc as NSString).range(of: "‸")
        precondition(marker.location != NSNotFound)
        let before = (doc as NSString).replacingCharacters(in: marker, with: "")
        let range = NSRange(location: marker.location, length: delete)
        let after = (before as NSString).replacingCharacters(in: range, with: insert)
        let state = IncrementalAnalysis.analyzeFully(before)
        let outcome = IncrementalAnalysis.analyze(after, after: state, edit: TextEdit(range: range, replacement: insert, selection: range))
        let full = MarkdownAnalyzer.analyze(after)
        XCTAssertEqual(outcome.state.analysis, full, "\(label): \(Self.difference(outcome.state.analysis, full))", file: file, line: line)
        if outcome.isIncremental, let d = Self.stateDifference(outcome.state, IncrementalAnalysis.analyzeFully(after)) {
            XCTFail("\(label): the state differs: \(d)", file: file, line: line)
        }
        return outcome
    }

    func testAdversarialEdits() {
        let para = "Intro paragraph.\n\nSecond paragraph here.\n\nThird one.\n\nFourth.\n"
        XCTAssertTrue(check("Intro paragraph.\n\nSecond‸ paragraph here.\n\nThird one.\n\nFourth.\n", insert: "x", "plain typing").isIncremental)
        // Opening a fence swallows everything after it.
        _ = check("Intro.\n\nSecond ‸paragraph.\n\nThird.\n\nFourth.\n\nFifth.\n", insert: "\n```\n", "opening a fence")
        _ = check("Intro.\n\n```\ncode\n‸```\n\nThird.\n\nFourth.\n\nFifth.\n", insert: "", delete: 3, "closing fence removed")
        // HTML blocks that run over blank lines, and comments.
        _ = check("Intro.\n\nSecond ‸paragraph.\n\nThird.\n\nFourth.\n\nFifth.\n", insert: "\n<!--\n", "opening a comment")
        _ = check("Intro.\n\nSecond ‸paragraph.\n\nThird.\n\nFourth.\n\nFifth.\n", insert: "\n<pre>\n", "opening a pre block")
        // `$$` blocks.
        _ = check("Intro.\n\n‸\n\nThird.\n\nFourth.\n\nFifth.\n", insert: "$$\nx", "an unclosed $$")
        _ = check("Intro.\n\n$$\nx\n‸\n\nThird.\n\nFourth.\n", insert: "$$", "closing a $$")
        // Front matter at the very top.
        _ = check("‸Intro.\n\nSecond.\n\nThird.\n\nFourth.\n", insert: "---\ntitle: x\n---\n", "front matter typed")
        _ = check("---\ntitle: x\n‸---\n\nSecond.\n\nThird.\n\nFourth.\n", insert: "", delete: 3, "front matter opened")
        // Setext underline under the paragraph above, lazy continuation, tables and their tails.
        _ = check("Intro.\n\nSecond.\n‸\nThird.\n\nFourth.\n", insert: "===", "setext underline")
        _ = check("Intro.\n\n| a | b |\n| - | - |\n| 1 | 2 |\n‸\nAfter.\n\nMore.\n\nEnd.\n", insert: "tail", "table tail")
        _ = check("Intro.\n\n| a | b |\n| - | - |\n| 1 | 2 |\n\n‸After.\n\nMore.\n\nEnd.\n", insert: "", delete: 0, "under a table")
        _ = check("Intro.\n\n| a | b |\n| - | - |\n| 1 | 2 |\n‸\nAfter.\n\nMore.\n\nEnd.\n", insert: "", delete: 1, "joining text to a table")
        // Lists and quotes over blank lines.
        _ = check("- one\n\n‸Para.\n\nMore.\n\nEnd.\n", insert: "  ", "indenting into a list")
        _ = check("- one\n\n  two\n\n‸Para.\n\nMore.\n\nEnd.\n", insert: "- ", "a new item")
        _ = check("> quote\n‸\nPara.\n\nMore.\n\nEnd.\n", insert: "> ", "quote continued")
        _ = check("Para.\n\n    code\n‸\nMore.\n\nEnd.\n", insert: "    more", "indented code")
        // Link reference definitions anywhere change every link.
        XCTAssertFalse(check("Intro [x].\n\nSecond ‸para.\n\nThird.\n\nFourth.\n", insert: "\n\n[x]: /url\n", "a link definition typed").isIncremental)
        XCTAssertFalse(check("Intro [x].\n\nSecond ‸para.\n\n[x]: /url\n\nFourth.\n", insert: "y", "a document with a link definition").isIncremental)
        XCTAssertFalse(check("[x]: /url\n\nA.\n\nB.\n\nC.\n\nD.\n\nText with [x] ‸here.\n\nE.\n\nF.\n", insert: "y", "a reference far from its definition").isIncremental)
        _ = check("[x]: /url\n\nA.\n\nB.\n\nC.\n\nD.\n\nText with [x‸ here.\n\nE.\n\nF.\n", insert: "]", "a reference typed far from its definition")
        // Footnotes: references numbered by first use, definitions, used and unused.
        _ = check("A[^b] and B‸.\n\nPara.\n\nMore.\n\n[^a]: first\n\n[^b]: second\n", insert: "[^a]", "a reference that renumbers")
        _ = check("A[^b] and B.\n\nPa‸ra.\n\nMore.\n\n[^a]: first\n\n[^b]: second\n", insert: "x", "typing in a document with footnotes")
        _ = check("A[^a].\n\nPara.\n\n‸More.\n\n[^a]: first\n", insert: "[^a]: dup\n\n", "a duplicate definition typed")
        _ = check("# Title‸\n\nPara[^a].\n\nMore.\n\n[^a]: first\n", insert: "[^a]", "a reference in a heading")
        // Headings and folds (a heading's region runs to the next).
        _ = check("# One\n\nText.\n\n‸Para.\n\n# Two\n\nEnd.\n", insert: "## ", "a heading typed")
        _ = check("# One\n\nText.\n\n## Sub‸\n\nPara.\n\n# Two\n\nEnd.\n", insert: "", delete: 0, "nothing")
        // Callouts, emoji, definition lists, CSV, math, NFD and astral text.
        _ = check("Intro.\n\n> [!NOTE] Title\n> body‸\n\nAfter.\n\nEnd.\n", insert: " :tada:", "in a callout")
        _ = check("Intro.\n\nTerm‸\n\nAfter.\n\nEnd.\n", insert: "\n: definition", "a definition list")
        _ = check("Intro.\n\n```csv\na,b\n1,2‸\n```\n\nAfter.\n\nEnd.\n", insert: "\n3,4", "a CSV fence")
        _ = check("Intro.\n\nCafe\u{301} 𝔸 $x$‸.\n\nAfter.\n\nEnd.\n", insert: "🎉", "astral and NFD")
        _ = check("Intro.\n\n| a |\n| - |\n| $x$ ‸|\n\nAfter.\n\nEnd.\n", insert: "y", "a formula on a table line")
        _ = check(para.replacingOccurrences(of: "Fourth.", with: "Fourth.‸"), insert: "\n", "at the end")
        _ = check("‸" + para, insert: "x", "at the start")
        _ = check(para + "‸", insert: "tail", "after the last line")
        // Found by the big fuzz (2026-11-28), each wrong before its fix:
        // a closer typed far below an unclosed front-matter opener makes everything above it front matter;
        _ = check("---\n\nA.\n\nB.\n\nC.\n\nD.\n\nE‸.\n\nF.\n", insert: "\n---\n", "a far front-matter closer")
        _ = check("+++\n\nA.\n\nB.\n\nC.\n\nD.\n\nE‸.\n\nF.\n", insert: "\n+++\n", "a far TOML closer")
        // an HTML block ended by its end condition reports its end a line early: the lines inside it are not a cut.
        _ = check("<!-- c\n\nc -->\n[TOC]\n\nSetext two\n---\n\n> quote\ncontinued‸ lazily\n\nEnd.\n", insert: "[", "after a comment block")
        _ = check("<![CDATA[\nx\n\n]]>\n[TOC]\n\nSetext two\n---\n\n    code\n\nPlain‸ text.\n\nEnd.\n", insert: "```", "after a CDATA block")
        _ = check("<pre>\n\nx\n</pre>\nTail line\n\nAfter.\n\nMore‸.\n\nEnd.\n", insert: "x", "after a pre block")
    }

    /// Text right above a table's header row (cmark-gfm splits it off into a paragraph without a position, which `TableTails` gives
    /// one): typing anywhere near it is equal to a full analysis and takes the window. The first two are the big fuzz's two open
    /// mismatches of 2026-11-28, shrunk (`IncrementalShrinkTests`); before the split they differed from a full analysis.
    func testTextAboveATableHeaderTakesTheWindow() {
        let cases: [(String, String, Int, String)] = [
            ("‸\nx\n\n!\n|<t>\na\n:-", "", 0, "fuzz 1, shrunk: a pipeless table under `|<t>`, nothing typed"),
            ("\nx\n\n]\n-<e>\na||\n‸-|-", "\t", 0, "fuzz 2, shrunk: a tab before a delimiter row"),
            ("Title line\n\nMore‸ text.\n\nA.\n\nB.\n\nSome **bold** intro\nsecond `code` line\n| a | b |\n| - | - |\n| 1 | 2 |\n", "x", 0,
             "typing far above"),
            ("Intro.\n\nA.\n\nSome **bold**‸ intro\n| a |\n| - |\n\nAfter.\n\nEnd.\n", "x", 0, "typing in the text above the header"),
            ("Intro.\n\nA.\n\nSome **bold** intro\n| a |\n‸\nAfter.\n\nB.\n\nEnd.\n", "| - |", 0, "a delimiter row typed"),
            ("Intro.\n\nA.\n\nSome *em* intro\n‸\n| a |\n| - |\n| 1 |\n\nEnd.\n", "", 1, "the blank line above a table deleted"),
            ("Intro.\n\nA.\n\n> Some `c` intro\n> | a |\n> | - |\n\nB‸.\n\nEnd.\n", "x", 0, "in a quote"),
            ("- Some **b** intro\n  | a |\n  | - |\n\nIntro.\n\nB‸.\n\nC.\n\nEnd.\n", "x", 0, "in a list item"),
            ("Intro.\n\nA.\n\nSome **b**\na\n:-\n\nB‸.\n\nC.\n\nEnd.\n", "x", 0, "a pipeless table"),
            ("A[^1].\n\nB.\n\nC‸.\n\nD.\n\nE.\n\n[^1]: Some **b** note\n    | a |\n    | - |\n", "x", 0, "in a footnote's body"),
            ("Intro.\n\nA.\n\n- x\n| a |\n  | - |\n\nB‸.\n\nC.\n\nEnd.\n", "x", 0, "a lazy header the split refuses"),
        ]
        for (doc, insert, delete, label) in cases {
            _ = check(doc, insert: insert, delete: delete, label)
        }
        XCTAssertTrue(check(cases[2].0, insert: "x", "typing far above").isIncremental)
        XCTAssertTrue(check(cases[6].0, insert: "x", "in a quote").isIncremental)
    }

    /// Item 4b, reverted (2026-11-28, plan Deviations): the window in a document with link reference definitions. Its cases, the
    /// final gate's shrunk ones among them, kept for a later attempt: each is checked against a full analysis (today they all take
    /// it), and with `DW_REFS_4B=1` the test also asks that most of them take the window. The longest label
    /// cmark takes is 1,000 bytes (`MAX_LINK_LABEL_LENGTH`, `link_label` in cmark's `inlines.c`): a `[` typed in front of
    /// `<1,000 a>]: /long` makes a definition, with 1,001 it does not.
    func testLinkReferenceDefinitionsOutsideTheWindowForALaterAttempt() {
        let far = "[ref]: /url\n\nA.\n\nB.\n\nC.\n\nD.\n\n"
        let cases: [(String, String, Int, String)] = [
            ("[ref]:l\n\nm\n\nT‸[ref]", "]", 0, "fuzz, shrunk: a `]` in front of a use"),
            (far + "T‸ [ref] and [text][ref] and [ref][] and ![img][ref].\n\nE.\n\nF.\n\nG.\n\nH.\n", "x", 0, "a use far below its definition"),
            ("A.\n\nB.\n\nUse [ref]‸ here.\n\nC.\n\nD.\n\nE.\n\nF.\n\n[ref]: /below \"t\"\n", "x", 0, "a use far above its definition"),
            (far + "[Ref]: /second\n\nX.\n\nY.\n\nZ.\n\nW.\n\nUse [REF] ‸here.\n\nE.\n\nF.\n", "x", 0, "a shadowed duplicate, other case"),
            ("[a  b]: /ab\n\nA.\n\nB.\n\nC.\n\nD.\n\nUse [A b] and [a\nB]‸.\n\nE.\n\nF.\n", "x", 0, "labels that match after normalising"),
            (far + "Use [ref‸ here.\n\nE.\n\nF.\n\nG.\n", "]", 0, "a use made"),
            (far + "Use [ref]‸ here.\n\nE.\n\nF.\n\nG.\n", "", 0, "nothing changed"),
            (far + "Use [ref‸] here.\n\nE.\n\nF.\n\nG.\n", "", 1, "a use unmade"),
            (far + "Use [undefined]‸ here.\n\nE.\n\nF.\n\nG.\n", "x", 0, "an undefined label"),
            ("> [q]: /quoted\n\n- [l]: /listed\n\nA.\n\nB.\n\nC.\n\nD.\n\nUse [q] and [l]‸.\n\nE.\n\nF.\n", "x", 0, "definitions in a quote and a list item"),
            (far + "Use [ref]‸ here.\n\nE.\n\nF.\n\nG.\n", "\n\n[ref]: /new\n", 0, "a definition typed in the window"),
            ("A.\n\nB.\n\nC.\n\n[x]: /u‸\n\nD.\n\nE.\n\nF.\n\n[x]\n", "v", 0, "an edit in a definition"),
            (far + "Para\n[not]: /a-definition\n\nUse [not] ‸x.\n\nE.\n\nF.\n\nG.\n", "y", 0, "a paragraph continuation is no definition"),
            ("[d]: <a b> 'T'\n[e]: /x&amp;y\\(z\\)\n[f]: <>\n\nA.\n\nB.\n\nC.\n\nD.\n\nUse [d], [e] and [f]‸.\n\nE.\n\nF.\n", "x", 0, "destinations written back exactly"),
            ("[^n]: a note\n\n[r]: /r\n\nA.\n\nB.\n\nC.\n\nD.\n\nUse [r] and[^n]‸.\n\nE.\n\nF.\n", "x", 0, "a footnote and a reference"),
            // The final gate (2026-11-28), shrunk: a `^` label with a space is no footnote but a link reference definition to cmark;
            // a blank last line read with the definitions after it went into the list above; a `[` typed above a `]:` below the window.
            ("[^long label]:x\n\ng\n\nd[^long label]‸", "", 0, "a `^` label that is a link reference definition"),
            ("[^long label]‸\n\n`\n\n<\n\n[^long label]:x", "e", 0, "a `^` label defined below"),
            ("[x]:u\n\n.\n\n```‸\n```\n- :\n\n", "", 0, "a blank last line after a list"),
            ("[l]:d\n\ne\n\nT\n- i‸", "\n\n", 0, "a blank last line typed after a list"),
            ("[C]:d\n\n$\n\n𝔸\n1. e\n‸\n", "", 1, "a blank last line deleted after a list"),
            ("[r]: /r\n\nIntro ‸ text.\n\nA.\n\nB.\n\nC.\n\nD.\n\nE.\n\nnot]: a definition [r]\n", "[", 0, "a `[` typed above a `]:`"),
            ("[r]: /r\n\nIntro ‸[ text.\n\nA.\n\nB.\n\nC.\n\nD.\n\nE.\n\nnot]: a definition [r]\n", "", 1, "a `[` deleted above a `]:`"),
        ]
        var fast = 0
        for (doc, insert, delete, label) in cases where check(doc, insert: insert, delete: delete, label).isIncremental { fast += 1 }
        let filler = (0..<12).map { "Paragraph \($0) of filler text." }.joined(separator: "\n\n")
        for (n, links) in [(1_000, true), (1_001, false)] {
            let label = String(repeating: "a", count: n)
            let doc = "[r]: /r\n\n‸" + label + "]: /long\n\n" + filler + "\n\nUse [" + label + "] and [r] here.\n"
            _ = check(doc, insert: "[", "a label of \(n)")
            XCTAssertEqual(MarkdownAnalyzer.analyze(doc.replacingOccurrences(of: "‸", with: "[")).links.count, links ? 2 : 1, "a label of \(n)")
            _ = check("[" + label + "]: /long\n\n" + filler + "\n\nUse [" + label + "] here‸.\n", insert: "x", "a use of a label of \(n)")
        }
        if ProcessInfo.processInfo.environment["DW_REFS_4B"] != nil { XCTAssertGreaterThanOrEqual(fast, 10, "most of these take the window") }
    }

    /// Every stored property of the analysis is built by the stitcher (a new one fails here until it is handled).
    func testEveryStoredPropertyOfTheAnalysisIsStitched() {
        let labels = Set(Mirror(reflecting: MarkdownAnalyzer.analyze("x")).children.compactMap(\.label))
        XCTAssertEqual(labels, IncrementalAnalysis.handledProperties)
    }

    /// The incremental path costs a small part of a full analysis on a long document (thread CPU time, same run).
    func testAKeystrokeCostsLittleNextToAFullAnalysis() {
        let text = Self.prose(sections: 120)
        let ns = text as NSString
        let at = ns.range(of: "Section 60").location + 4
        let state = IncrementalAnalysis.analyzeFully(text)
        let next = ns.replacingCharacters(in: NSRange(location: at, length: 0), with: "x")
        let edit = TextEdit(range: NSRange(location: at, length: 0), replacement: "x", selection: NSRange(location: at + 1, length: 0))
        func cpu(_ body: () -> Void) -> Double {
            var ts = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            let t0 = Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
            body()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9 - t0
        }
        var full: [Double] = [], incremental: [Double] = []
        for _ in 0..<7 {
            full.append(cpu { _ = MarkdownAnalyzer.analyze(next) })
            incremental.append(cpu { XCTAssertTrue(IncrementalAnalysis.analyze(next, after: state, edit: edit).isIncremental) })
        }
        let f = full.sorted()[3], i = incremental.sorted()[3]
        print(String(format: "TIMING: incremental analysis %.2f ms, full %.2f ms (ratio %.3f)", i * 1000, f * 1000, i / f))
        XCTAssertLessThan(i / f, 0.25)
    }
}

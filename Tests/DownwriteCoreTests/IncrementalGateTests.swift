import XCTest
@testable import DownwriteCore

/// The merge gate of the incremental analysis (2026-11-28-perf, K2): chained random edits over every fixture corpus and over generated
/// documents of every kind, each step compared with a full analysis (the whole `MarkdownAnalysis` and the state the next step reads).
/// Env-gated, release build: `DW_GATE=<edits> [DW_GATE_SEED=<n>] [DW_GATE_WORKERS=<n>] [DW_GATE_OUT=<file>]`; `DW_GATE_DISABLE=<check>`
/// switches one check off and `DW_GATE_FOCUS=<check>` biases the documents and edits toward what that check is for (plan item 2b).
/// A mismatch is written to `DW_GATE_OUT` in `IncrementalShrinkTests`' format. A short always-on run is `testShortGate`.
/// okooo5km(十里)
final class IncrementalGateTests: XCTestCase {
    typealias Rng = IncrementalAnalysisTests.Rng

    // MARK: Documents

    static let tableBlocks = [
        "| a | b |\n| --- | --- |\n| 1 | 2 |", "a | b\n--- | ---\n1 | 2", "a\n:---\nb", "intro\n| a |\n| - |\n| 1 |",
        "| a |\n| - |\n| 1 |\ntail text", "> | a |\n> | - |\n> | 1 |", "- | a |\n  | - |\n  | 1 |", "```csv\na,b\n1,\"2\n3\"\n```",
        "```tsv\na\tb\n1\t2\n```", "| a |\n| - |\n| 1 |\n| b |\n| - |", "| `x|y` | \\| |\n| - | - |", "| $x$ | [^1] |\n|-|-|",
        "| :tada: | **b** |\n|:-:|--:|\n| <b>x</b> | ~~s~~ |", "Para\n\n| a |\n|---|", "| a |\n|---|\nx | y",
        "Text with `code` and **bold**\nsecond *line* [l](u)\n| a |\n| - |", "> [!NOTE] Title\n> **b** `c`\n> | a |\n> | - |",
    ]
    static let htmlBlocks = [
        "<script>\nx\n\ny\n</script>", "<pre>\n\nx\n</pre>", "<style>\n\n</style>", "<textarea>\n\n</textarea>", "<!-- c\n\nc -->",
        "<!-- one line -->", "<?php x\n\n?>", "<!DOCTYPE html>", "<![CDATA[\nx\n\n]]>", "<div>\n\n</div>", "<div>\nx\n</div>",
        "<table><tr><td>\n\nx\n</td></tr></table>", "<a href=\"x\">link</a> text", "<b>bold</b> and <i>x</i>", "</div>",
        "<custom-tag>\ntext\n</custom-tag>", "<img src=\"a.png\">", "<details>\n<summary>S</summary>\n\nbody\n\n</details>", "<br>",
        "<pre>\ncode\n</pre>\nafter", "<span>inline</span> text", "Text <!-- c --> more",
    ]
    static let footnoteBlocks = [
        "Text[^1] and [^2] and [^long label].", "[^1]: note", "[^2]: multi\n    continued\n\n    para two", "[^long label]: x",
        "[^dup]: one", "[^dup]: two", "[^unused]: never", "> [^q]: in quote", "- [^l]: in list", "Ref [^1] in **bold [^2]**",
        "# Heading [^1]", "| a [^1] |\n| - |", "[^1]:\n    empty first line", "$x[^1]$ math", "`[^1]` code", "\\[^1] escaped",
        "A [^dup] and [^unused].", "[^2]: lazy\ncontinued",
    ]
    static let mathBlocks = [
        "$x$", "$$\nx^2\n$$", "$$ inline $$", "```math\na\n```", "$$\nunclosed", "Price $5 and $6", "$a$b$", "\\$x\\$", "$$x$$ and $y$",
        "> $$\n> q\n> $$", "- $$\n  x\n  $$", "| $a|b$ |\n|-|", "$\\frac{1}{2}$", "$$\n\n$$", "text $$\nx\n$$ text", "Text $a$ and $$b$$.",
    ]
    static let listQuoteBlocks = [
        "- a\n- b\n  - c\n    - d", "1. x\n2) y", "> a\n> > b\n> c", "- a\n\n  b", "> quote\nlazy", "- item\nlazy", "* * *",
        "- [ ] task\n- [x] done", "    code", "\tcode", "- a\n\n\n- b", "> - a\n>   b", "10. ten", "+ plus", "- a\n\n      code in item",
        "> [!NOTE] Title\n> body", "Term\n: def", "Setext\n===", "Setext two\n---", "Lazy line one\ncontinued here",
    ]
    static let proseBlocks = [
        "## Section\n\nSome **bold** text and *italic* text with `code` and a [link](https://example.com).",
        "Another paragraph that runs on for a while, with :tada: and $x_1$ inside, and ==marks== too.",
        "Plain words, nothing else, just a sentence or two of ordinary prose.", "# Title", "### Small heading {#id}",
        "- item one\n- item two\n  continued", "```python\nprint(1)\n```", "> A quote of some length.", "[TOC]",
        "Café au lait, cafe\u{301} au lait, 𝔸 astral 🎉.",
    ]

    enum Kind: String, CaseIterable { case small, prose, tables, html, footnotes, math, listsQuotes }

    static func generated(_ kind: Kind, _ r: inout Rng) -> String {
        if kind == .small { return IncrementalAnalysisTests.smallDocument(&r) }
        let own: [String]
        switch kind {
        case .prose: own = proseBlocks
        case .tables: own = tableBlocks
        case .html: own = htmlBlocks
        case .footnotes: own = footnoteBlocks
        case .math: own = mathBlocks
        case .listsQuotes: own = listQuoteBlocks
        case .small: own = []
        }
        var out = ""
        let n = kind == .prose ? 20 + r.int(60) : 8 + r.int(14)
        for i in 0..<n {
            if i > 0 { out += [0, 1, 2].randomPick(&r) == 0 && kind != .prose ? "\n" : (r.int(9) == 0 ? "\n\n\n" : "\n\n") }
            // Mostly the kind's own blocks, some of anything (the kinds meet each other).
            out += r.int(4) == 0 ? IncrementalAnalysisTests.blocks[r.int(IncrementalAnalysisTests.blocks.count)] : own[r.int(own.count)]
        }
        return out + (r.int(2) == 0 ? "\n" : "")
    }

    // MARK: Edits

    /// An edit at the edge of the window: at a cut line or the blank line above it (where a block can start to run on or join).
    static func edgeEdit(_ text: NSString, _ state: AnalysisState, _ r: inout Rng) -> (NSRange, String)? {
        let a = state.analysis
        guard !state.cuts.isEmpty else { return nil }
        let k = state.cuts[r.int(state.cuts.count)]
        guard k < a.lines.count else { return nil }
        let cut = a.lines[k], above = a.lines[k - 1]
        let pieces = ["\n", "x", "  ", "    ", "-", "=", "---", "===", "> ", "- ", "1. ", "|", "$$", "```", "<div>", "<!--", "[^1]: ",
                      "[x]: /u", ":", ": def", "\t", "*", "+", "#", "[", "<pre>", "~~~"]
        switch r.int(7) {
        case 0: return (NSRange(location: cut.range.location, length: 0), pieces[r.int(pieces.count)])          // at the cut line's start
        case 1: return (NSRange(location: above.range.location, length: above.range.length), "")                 // delete the blank above
        case 2: return (NSRange(location: above.range.location, length: 0), pieces[r.int(pieces.count)])         // type on the blank line
        case 3:                                                                                                       // the line above the blank
            guard k >= 2 else { return nil }
            let l = a.lines[k - 2]
            return (NSRange(location: l.contentEnd, length: 0), ["\n", " x", "\\", "  ", "|", "$$", "-->", "</pre>"].randomPick(&r))
        case 4:                                                                                                       // join the cut to the line above
            return (NSRange(location: max(0, cut.range.location - 1), length: 1), "")
        case 5:                                                                                                       // paste a block at the cut
            return (NSRange(location: cut.range.location, length: 0), IncrementalAnalysisTests.blocks[r.int(IncrementalAnalysisTests.blocks.count)] + "\n")
        default:                                                                                                      // delete the cut line's first char
            return cut.contentEnd > cut.range.location ? (NSRange(location: cut.range.location, length: text.rangeOfComposedCharacterSequence(at: cut.range.location).length), "") : nil
        }
    }

    /// Ordinary typing: a letter, space or punctuation at the end of (or inside) a body line.
    static func typingEdit(_ text: NSString, _ state: AnalysisState, _ r: inout Rng) -> (NSRange, String)? {
        let a = state.analysis
        for _ in 0..<8 {
            let l = a.lines[r.int(a.lines.count)]
            guard l.kind == .body, l.contentEnd > l.range.location else { continue }
            var at = r.int(2) == 0 ? l.contentEnd : l.range.location + r.int(l.contentEnd - l.range.location + 1)
            if at > 0, at < text.length { at = text.rangeOfComposedCharacterSequence(at: at).location }
            if r.int(6) == 0, at > l.range.location { return (text.rangeOfComposedCharacterSequence(at: at - 1), "") }
            return (NSRange(location: at, length: 0), ["a", "e", "t", " ", ",", ".", "s", "x", "中", "🎉", "é", "e\u{301}", "✓"].randomPick(&r))
        }
        return nil
    }

    /// What each check is for (plan item 2b): documents and edits biased toward it.
    static func focusDocument(_ check: String, _ r: inout Rng) -> String {
        let pool: [String]
        switch check {
        case "guards", "cutDashEquals":
            pool = ["Lazy line one\ncontinued here", "Setext\n===", "Setext two\n---", "Para\nmore", "> q\n>\n> more", "- item\n\n  continued",
                    "- a\n- b\n\n    code after a list", "    indented code", "***", "---", "- - -", "* * *", "<div>\nx\n</div>", "<!-- c\n\nc -->",
                    "<pre>\n\nx\n</pre>", "[ref]: /u", "Term\n: def", "| a |\n| - |", "a\n:---\nb", "+ x", "= x", "-", "Plain words."]
        case "mathConvergence": pool = mathBlocks + ["Plain words.", "Text $a$ and $$b$$."]
        case "cutQuote":
            pool = ["> q", "> quote\ncontinued lazily", "> [!NOTE] Title\n> body", "> [!TIP]\n> tip", "> | a | b |\n> | - | - |\n> | 1 | 2 |",
                    "> ```\n> code\n> ```", "> ```\n> open fence", "> - item\n> - two\n  lazy", "> Setext\n> ===", "> Setext\n---", "> > nested",
                    ">", "> ", ">\n> x", "> 1. one\n> 2. two", "> $$\n> x\n> $$", "> [^1]: q", "> <div>\n> x", "Plain words.", "Para\nmore",
                    "    indented", "Term\n: def", "| a |\n| - |", "Text[^1].", "[^1]: note"]
        case "footnoteWindow": pool = footnoteBlocks + ["[^1]: note\n    continued\n\n    more para", "Plain words.", "    indented"]
        case "refDocument", "refWindow":
            pool = ["[ref]: /url", "[Ref]:  /u \"t\"", "[re f]:\n  /url", "[ref]", "[text][ref]", "[REF][]", "[re  f]", "Plain [ref] words.",
                    "[x]: <a b>", "> [q]: /q", "- [l]: /l", "[^1]: note", "Text[^1]."]
        default: pool = IncrementalAnalysisTests.blocks
        }
        var out = ""
        for i in 0..<(8 + r.int(12)) {
            if i > 0 { out += r.int(4) == 0 ? "\n" : "\n\n" }
            out += r.int(5) == 0 ? IncrementalAnalysisTests.blocks[r.int(IncrementalAnalysisTests.blocks.count)] : pool[r.int(pool.count)]
        }
        return out + "\n"
    }

    static func focusEdit(_ check: String, _ text: NSString, _ state: AnalysisState, _ r: inout Rng) -> (NSRange, String)? {
        let pieces: [String]
        switch check {
        case "guards": pieces = ["\n", "\n\n", "===", "---", "    ", "  ", "> ", "- ", "<div>", "<!--", "-->", "<pre>", "</pre>", "[ref]: /u", "x"]
        case "cutDashEquals": pieces = ["-", "=", "---", "===", "- ", "-\n", "=\n", "- - -", "\n"]
        case "mathConvergence": pieces = ["$", "$$", "$$\n", "\n$$", "\\$", "`", "\n"]
        case "cutQuote": pieces = ["> ", ">", "\n> ", "\n>", "> [!NOTE] ", "[!WARNING]", "===", "---", "\n", "\n\n", "|", "| - |", "```", "- ", "x", " ", "    "]
        case "footnoteWindow": pieces = ["    ", "\t", "[^1]: ", "\n    x", "\n", "[^1]"]
        case "refDocument", "refWindow": pieces = ["]:", "[ref]: /u\n", "[REF]", "[re f]", "]", "[", "\n", " ", ":"]
        default: pieces = IncrementalAnalysisTests.biasedPieces
        }
        if r.int(2) == 0, let e = edgeEdit(text, state, &r) { return r.int(2) == 0 ? e : (NSRange(location: e.0.location, length: 0), pieces.randomPick(&r)) }
        let at = r.int(text.length + 1)
        let p = at > 0 && at < text.length ? text.rangeOfComposedCharacterSequence(at: at).location : at
        return (NSRange(location: p, length: 0), pieces.randomPick(&r))
    }

    // MARK: Running

    struct Tally {
        var edits = 0, fast = 0, mismatches = 0, typing = 0, typingFast = 0
        /// The edits made in a document with no link reference definition, and how many of those took the window.
        var plainEdits = 0, plainFast = 0
        var reasons: [String: Int] = [:]
        mutating func add(_ o: Tally) {
            edits += o.edits; fast += o.fast; mismatches += o.mismatches; typing += o.typing; typingFast += o.typingFast
            plainEdits += o.plainEdits; plainFast += o.plainFast
            reasons.merge(o.reasons, uniquingKeysWith: +)
        }
    }

    struct Job { var label: String; var start: String?; var kind: Kind?; var seed: UInt64; var edits: Int }

    static func corpora() throws -> [(String, String)] {
        let rich = try IncrementalAnalysisTests.mixed()
            .replacingOccurrences(of: try IncrementalAnalysisTests.fixture("math.md"), with: "$$\nx\n$$\n\nInline $a+b$ here.\n")
            .replacingOccurrences(of: "]: https://x", with: "] https://x").replacingOccurrences(of: "[!NOTE]: x", with: "[!NOTE] x")
        var docs = try IncrementalAnalysisTests.corpora.map { ($0, try IncrementalAnalysisTests.fixture($0)) }
        docs += [("rich", rich),
                 ("mixed", try IncrementalAnalysisTests.mixed()), ("prose-long", IncrementalAnalysisTests.prose(sections: 30))]
        // Lines the fonts cannot draw alone (emoji, CJK, ✓ →, combining marks, a skin-tone emoji), in prose, headings, lists and code.
        let wide = (0..<40).map { i in
            ["## 第\(i)节 🎉 heading", "Prose with 中文字符 and ✓ done → next, a\u{308}o\u{308}, cafe\u{301} [^n\(i % 3)] and 👍🏽 here.",
             "- item ✓ 中 :tada:", "```\nlet s = \"🎉 中\" // ✓\n```", "> quote → 日本語 $x^2$"][i % 5]
        }.joined(separator: "\n\n") + "\n\n[^n0]: Note 一.\n[^n1]: Note 二 🎉.\n[^n2]: Note ✓.\n"
        docs.append(("wide-chars", wide))
        if let path = ProcessInfo.processInfo.environment["DW_PERF_DOC"] { docs.append(("bench", try String(contentsOfFile: path, encoding: .utf8))) }
        return docs
    }

    /// One chain: `job.edits` edits, each compared with a full analysis. Mismatches are appended to `out` (shrinker format).
    static func run(_ job: Job, focus: String?, out: inout [String]) -> Tally {
        var r = Rng(state: job.seed &* 0x9E3779B97F4A7C15 &+ 1)
        var t = Tally()
        func fresh() -> String {
            if let s = job.start { return s }
            if let f = focus { return focusDocument(f, &r) }
            return generated(job.kind!, &r)
        }
        var start = fresh()
        var current = start as NSString
        var state = IncrementalAnalysis.analyzeFully(start)
        var initialPermanent = state.referenceDefinitionMarks > 0 || !state.parts.converged
        var sinceFresh = 0
        while t.edits < job.edits {
            var e: (NSRange, String)?
            var isTyping = false
            if let f = focus { e = focusEdit(f, current, state, &r) }
            else {
                switch r.int(10) {
                case 0...2: e = IncrementalAnalysisTests.randomEdit(current, &r)
                case 3...5: e = IncrementalAnalysisTests.biasedEdit(current, &r)
                case 6, 7: e = edgeEdit(current, state, &r)
                default: e = typingEdit(current, state, &r); isTyping = true
                }
            }
            guard let (range, insert) = e else { continue }
            let next = current.replacingCharacters(in: range, with: insert) as NSString
            let edit = TextEdit(range: range, replacement: insert, selection: range)
            let outcome = IncrementalAnalysis.analyze(next as String, after: state, edit: edit)
            let full = IncrementalAnalysis.analyzeFully(next as String)
            t.edits += 1; sinceFresh += 1
            if isTyping { t.typing += 1; if outcome.isIncremental { t.typingFast += 1 } }
            if outcome.isIncremental { t.fast += 1 } else { t.reasons[outcome.fallbackReason!, default: 0] += 1 }
            if state.referenceDefinitionMarks == 0 { t.plainEdits += 1; if outcome.isIncremental { t.plainFast += 1 } }
            var bad = outcome.state.analysis != full.analysis ? IncrementalAnalysisTests.difference(outcome.state.analysis, full.analysis)
                : (outcome.isIncremental ? IncrementalAnalysisTests.stateDifference(outcome.state, full).map { "state: " + $0 } : nil)
            if bad == nil, t.edits % 50 == 0, full.analysis != MarkdownAnalyzer.analyze(next as String) { bad = "analyzeFully differs from analyze" }
            if let bad {
                t.mismatches += 1
                let enc = { (s: String) in String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }
                out.append("\(enc(current as String))\t\(range.location)\t\(range.length)\t\(enc(insert))\t\(job.label) seed=\(job.seed) edit=\(t.edits)\t\(bad.prefix(400).replacingOccurrences(of: "\n", with: " / ").replacingOccurrences(of: "\t", with: " "))")
                start = fresh(); current = start as NSString; state = IncrementalAnalysis.analyzeFully(start); sinceFresh = 0
                initialPermanent = state.referenceDefinitionMarks > 0 || !state.parts.converged
                continue
            }
            state = outcome.state
            current = next
            let permanent = state.referenceDefinitionMarks > 0 || !state.parts.converged
            // Bounded, and a fresh start when the document became one that is always analysed in full (unless it was one already, or
            // the check that makes it so is the one switched off).
            if current.length > 60_000 || sinceFresh >= 250 || (permanent && !initialPermanent && focus == nil && r.int(3) == 0) {
                start = fresh(); current = start as NSString; state = IncrementalAnalysis.analyzeFully(start); sinceFresh = 0
                initialPermanent = state.referenceDefinitionMarks > 0 || !state.parts.converged
            }
        }
        return t
    }

    static func gate(edits: Int, seed: UInt64, workers: Int, focus: String?) throws -> (Tally, [String: Tally], [String]) {
        let docs = try corpora()
        var jobs: [Job] = []
        let perJob = 250
        var i: UInt64 = 0
        var made = 0
        while made < edits {
            let n = min(perJob, edits - made)
            if focus != nil {
                jobs.append(Job(label: "focus", start: nil, kind: .small, seed: seed &+ i, edits: n))
            } else if i % 5 < 2 {                                           // 40 % on the corpora
                let d = docs[Int((i / 5 * 2 + i % 5) % UInt64(docs.count))]
                jobs.append(Job(label: "corpus:" + d.0, start: d.1, kind: nil, seed: seed &+ i, edits: n))
            } else {
                let k = Kind.allCases[Int((i / 5 * 3 + i % 5) % UInt64(Kind.allCases.count))]
                jobs.append(Job(label: k.rawValue, start: nil, kind: k, seed: seed &+ i, edits: n))
            }
            made += n; i += 1
        }
        let lock = NSLock()
        var byLabel: [String: Tally] = [:]
        var mismatches: [String] = []
        var next = 0
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            while true {
                lock.lock(); let j = next; next += 1; lock.unlock()
                guard j < jobs.count else { return }
                var out: [String] = []
                // (Each job in its own autorelease pool: a worker of `concurrentPerform` drains only when it ends, and every edit
                // leaves autoreleased copies of the document behind, so a 500,000-edit run grew past 8 GB without it.)
                let t = autoreleasepool { run(jobs[j], focus: focus, out: &out) }
                lock.lock(); byLabel[jobs[j].label, default: Tally()].add(t); mismatches += out; lock.unlock()
            }
        }
        var total = Tally()
        for t in byLabel.values { total.add(t) }
        return (total, byLabel, mismatches)
    }

    static func report(_ total: Tally, _ byLabel: [String: Tally], label: String) {
        func pct(_ a: Int, _ b: Int) -> String { b == 0 ? "-" : String(format: "%.1f%%", 100 * Double(a) / Double(b)) }
        print("GATE \(label): edits \(total.edits) mismatches \(total.mismatches) fast \(total.fast) (\(pct(total.fast, total.edits))) typing \(total.typingFast)/\(total.typing) (\(pct(total.typingFast, total.typing)))")
        for (k, t) in byLabel.sorted(by: { $0.key < $1.key }) {
            let top = t.reasons.sorted { $0.value > $1.value }.map { "\($0.key)=\($0.value)" }.joined(separator: "; ")
            print("GATE-KIND \(k): edits \(t.edits) mismatches \(t.mismatches) fast \(pct(t.fast, t.edits)) typing \(pct(t.typingFast, t.typing)) of \(t.typing) no-definitions fast \(pct(t.plainFast, t.plainEdits)) of \(t.plainEdits) :: \(top)")
        }
        let reasons = byLabel.values.reduce(into: [String: Int]()) { $0.merge($1.reasons, uniquingKeysWith: +) }
        for (k, v) in reasons.sorted(by: { $0.value > $1.value }) { print("GATE-REASON \(v) \(k)") }
    }

    func testGate() throws {
        let env = ProcessInfo.processInfo.environment
        guard let s = env["DW_GATE"], let edits = Int(s) else { return }
        let seed = UInt64(env["DW_GATE_SEED"] ?? "1") ?? 1
        let workers = Int(env["DW_GATE_WORKERS"] ?? "8") ?? 8
        let disabled = env["DW_GATE_DISABLE"].map { Set($0.split(separator: ",").map(String.init)) } ?? []
        IncrementalAnalysis.disabledChecks = disabled
        defer { IncrementalAnalysis.disabledChecks = [] }
        let (total, byLabel, mismatches) = try Self.gate(edits: edits, seed: seed, workers: workers, focus: env["DW_GATE_FOCUS"])
        Self.report(total, byLabel, label: "seed \(seed) disabled \(disabled.sorted()) focus \(env["DW_GATE_FOCUS"] ?? "-")")
        if let path = env["DW_GATE_OUT"] { try (mismatches.joined(separator: "\n") + (mismatches.isEmpty ? "" : "\n")).write(toFile: path, atomically: true, encoding: .utf8) }
        for m in mismatches.prefix(5) { print("GATE-MISMATCH \(m.prefix(1500))") }
        if disabled.isEmpty { XCTAssertEqual(total.mismatches, 0) }
    }

    /// `mathConvergence` is necessary (2026-11-28: 200,000 focused edits with it off, seed 41: 11 mismatches, 3 in the analysis, 8 in
    /// the carried state) and needs the chain to show it: a fresh analysis of the text before the edit does not reproduce it, the
    /// state the chain carries does. Pinned by two of those chains (`run` is deterministic from its seed): a mismatch at that edit with
    /// the check off, none with it on.
    func testTheMathConvergenceCheckIsPinnedByItsChains() {
        defer { IncrementalAnalysis.disabledChecks = [] }
        for (seed, edits, what) in [(UInt64(700), 159, "spans"), (728, 51, "state: converged")] {
            let job = Job(label: "focus", start: nil, kind: .small, seed: seed, edits: edits)
            var out: [String] = []
            IncrementalAnalysis.disabledChecks = ["mathConvergence"]
            XCTAssertEqual(Self.run(job, focus: "mathConvergence", out: &out).mismatches, 1, "off, seed \(seed): the chain's last edit mismatches")
            XCTAssertTrue(out.first?.contains("edit=\(edits)\t\(what)") ?? false, "seed \(seed): \(out.first?.prefix(300) ?? "none")")
            out = []
            IncrementalAnalysis.disabledChecks = []
            XCTAssertEqual(Self.run(job, focus: "mathConvergence", out: &out).mismatches, 0, "on, seed \(seed): \(out.first?.prefix(300) ?? "")")
        }
    }

    /// The gate in miniature, always on (a few seconds): every corpus and every kind of generated document, every kind of edit.
    func testShortGate() throws {
        IncrementalAnalysis.disabledChecks = []
        let (total, byLabel, mismatches) = try Self.gate(edits: 6_000, seed: 424_242, workers: 4, focus: nil)
        Self.report(total, byLabel, label: "short")
        XCTAssertEqual(total.mismatches, 0, mismatches.prefix(3).joined(separator: "\n"))
        XCTAssertGreaterThan(total.fast, total.edits / 3, "a check that always falls back proves nothing")
    }
}

extension Array {
    func randomPick(_ r: inout IncrementalAnalysisTests.Rng) -> Element { self[r.int(count)] }
}

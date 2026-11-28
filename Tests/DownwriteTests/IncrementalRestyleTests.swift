import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// A keystroke restyles only the lines whose look can change (2026-11-27-perf-pass, stage 4a): `StyleChange` (Core) decides which,
/// and the coordinator compares its own preview state. Whatever the edit, the storage afterwards is attribute-for-attribute what a full
/// restyle of the same text, selection and preview state gives, and on a long document the restyle costs a small part of a full one.
@MainActor
final class IncrementalRestyleTests: XCTestCase {
    private static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    static func fixture(_ name: String) throws -> String {
        try String(contentsOf: root.appendingPathComponent("Tests/Fixtures").appendingPathComponent(name), encoding: .utf8)
    }

    static let corpora = ["callouts.md", "data-tables.md", "definition-lists.md", "emoji.md", "export-demo.md", "fold-demo.md",
                          "highlight-demo.md", "math.md", "supsub.md", "front-matter.txt"]

    /// Something of everything in one document, with a long paragraph of NFD text next to its NFC form.
    static func mixed() throws -> String {
        var parts = try ["export-demo.md", "highlight-demo.md", "callouts.md", "math.md"].map { try fixture($0) }
        parts.append("Café au lait, cafe\u{301} au lait. [^n] and [^m]\n\n[^n]: A note.\n[^m]: Another, with $x^2$ in it.\n")
        parts.append("Fallback fonts: 🎉 party ✓ done → next, 中文字符, a\u{308}o\u{308}, 👍🏽 and Ω≈∑ in one paragraph.\n")
        parts.append("| a | b |\n| --- | --- |\n| 1 | 2 |\n\n```swift\nlet s = \"text\" // done\n```\n\n- [ ] task\n- [x] done\n")
        return parts.joined(separator: "\n\n")
    }

    /// Deterministic edits: typed characters (Markdown syntax among them), deletions, multi-line pastes taken from the document
    /// itself, replacements, NFC/NFD forms and an emoji, at random places with the caret moved now and then.
    private struct Editor {
        var state: UInt64
        mutating func next() -> UInt64 { state = state &* 6364136223846793005 &+ 1442695040888963407; return state >> 33 }
        mutating func int(_ n: Int) -> Int { n <= 0 ? 0 : Int(next() % UInt64(n)) }
        static let pieces = ["a", " ", "\n", "\n\n", "*", "**", "_", "`", "```", "$", "$$", "[", "]", "[^n]", "^", "~", ":", ":tada:",
                             "|", "| x |", "-", "- ", "#", "## ", ">", "> [!NOTE] ", "é", "e\u{301}", "🎉", "\\", "<b>", "</b>", "---\n", "+++\n",
                             // Characters AppKit gives a fallback font of its own when it fixes attributes (2026-11-28, item 4: the
                             // copy `restyle(lines:)` styles must end up with exactly what the editor's storage would hold).
                             "中文", "✓", "→", "a\u{308}", "👍🏽", " ✓ → 中 ", "Ω≈∑"]
    }

    /// One random edit through the text view (so it goes through `shouldChangeText`, `didChangeText` and the coordinator).
    private func edit(_ h: EditorHarness, _ r: inout Editor, log: Recorded<[String]>, check: (String) -> Void) {
        let text = h.textView.string as NSString
        let n = text.length
        func boundary(_ p: Int) -> Int {                          // never inside a surrogate pair
            guard p > 0, p < n else { return max(0, min(p, n)) }
            return text.rangeOfComposedCharacterSequence(at: p).location
        }
        var at = boundary(r.int(n + 1))
        // Line starts and ends often: that is where blocks begin and end.
        if r.int(3) == 0 { at = text.lineRange(for: NSRange(location: min(at, max(0, n - 1)), length: 0)).location }
        let kind = r.int(10)
        var range = NSRange(location: at, length: 0)
        var insert = ""
        switch kind {
        case 0...4: insert = Editor.pieces[r.int(Editor.pieces.count)]
        case 5, 6: range.length = boundary(min(n, at + 1 + r.int(kind == 5 ? 2 : 24))) - at
        case 7:                                                    // paste a few lines of the document somewhere else
            let from = boundary(r.int(n + 1))
            let lines = text.lineRange(for: NSRange(location: min(from, max(0, n - 1)), length: min(n - min(from, max(0, n - 1)), 1 + r.int(160))))
            insert = text.substring(with: lines)
        default:
            range.length = boundary(min(n, at + 1 + r.int(6))) - at
            insert = Editor.pieces[r.int(Editor.pieces.count)]
        }
        h.select(range.location, range.length)
        check("selected \(range)")
        log.value.append("replace \(range) with \(insert.debugDescription)")
        if insert.isEmpty {
            if range.length > 0 { h.textView.insertText("", replacementRange: range) } else { h.textView.deleteBackward(nil) }
        } else {
            h.textView.insertText(insert, replacementRange: range)
        }
        check("edited")
        // The caret wanders: sometimes far from the edit, sometimes a selection.
        if r.int(4) == 0 {
            let now = h.textView.string as NSString
            let m = now.length
            var p = r.int(m + 1)
            if p > 0, p < m { p = now.rangeOfComposedCharacterSequence(at: p).location }
            h.select(p, r.int(3) == 0 ? min(m - p, r.int(40)) : 0)
            log.value.append("select \(h.textView.selectedRange())")
            check("caret moved")
        }
    }

    /// The storage as the incremental path left it, then as a full restyle of the same state leaves it.
    private func assertMatchesAFullRestyle(_ h: EditorHarness, _ label: String, file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let incremental = NSAttributedString(attributedString: h.storage)
        let c = h.coordinator
        let state = "path \(c.lastFullRestyleReason ?? "incremental"), lastDirty \(c.lastDirtyLines.map { Array($0.rangeView) } ?? []), collapsed \(c.preview.collapsed.sorted()), heights \(c.preview.heights.keys.sorted()), source table \(String(describing: c.sourceTableFirstLine))"
        h.coordinator.restyleAll()
        let full = NSAttributedString(attributedString: h.storage)
        guard incremental.isEqual(to: full) else {
            XCTFail("\(label): \(state): \(Self.firstDifference(incremental, full))", file: file, line: line)
            return false
        }
        return true
    }

    static func firstDifference(_ a: NSAttributedString, _ b: NSAttributedString) -> String {
        guard a.string == b.string else { return "the texts differ" }
        for i in 0..<a.length where !(a.attributes(at: i, effectiveRange: nil) as NSDictionary).isEqual(to: b.attributes(at: i, effectiveRange: nil)) {
            let ctx = (a.string as NSString).lineRange(for: NSRange(location: i, length: 0))
            return "first difference at \(i) (\((a.string as NSString).substring(with: NSRange(location: i, length: 1)).debugDescription)) in line "
                + "\((a.string as NSString).substring(with: ctx).debugDescription):\nincremental \(a.attributes(at: i, effectiveRange: nil))\nfull \(b.attributes(at: i, effectiveRange: nil))"
        }
        return "no difference"
    }

    private static var reasons: [String: Int] = [:]

    private func run(_ text: String, label: String, edits: Int, seed: UInt64, incrementalAnalysis: Bool = true) -> (incremental: Int, full: Int) {
        let started = Date()
        defer { print("RESTYLE-CHAIN-TIME: \(label) \(edits) edits \(String(format: "%.1f", Date().timeIntervalSince(started))) s") }
        let h = EditorHarness(text: text)
        closeWhenDone(h)
        // The incremental analysis (K2) is checked against a full one after every edit; off, the old path runs.
        h.coordinator.incrementalAnalysisEnabled = incrementalAnalysis
        h.coordinator.verifyIncrementalAnalysis = true
        h.coordinator.onIncrementalAnalysisMismatch = { _, edit in XCTFail("\(label): the incremental analysis differs from a full one after \(edit)") }
        h.pinColumnWidth()
        h.window.makeFirstResponder(h.textView)
        var r = Editor(state: seed)
        let log = Recorded<[String]>([])
        let i0 = h.coordinator.incrementalRestyles, f0 = h.coordinator.fullRestyles
        for k in 0..<edits {
            let f = h.coordinator.fullRestyles
            var ok = true
            edit(h, &r, log: log) { step in
                if ok { ok = self.assertMatchesAFullRestyle(h, "\(label), edit \(k), \(step) (edits: \(log.value.suffix(4).joined(separator: "; ")))") }
            }
            if h.coordinator.fullRestyles > f {
                let why = h.coordinator.lastFullRestyleReason ?? "?"
                Self.reasons[why, default: 0] += 1
            }
            if !ok { break }
        }
        return (h.coordinator.incrementalRestyles - i0, h.coordinator.fullRestyles - f0)
    }

    /// Random edits over every fixture corpus and a mixed document: after each, the incremental restyle equals a full one, and most
    /// edits took the incremental path (a guard that falls back every time would prove nothing).
    func testEveryEditLooksLikeAFullRestyle() throws {
        var incremental = 0, full = 0
        for (i, name) in Self.corpora.enumerated() {
            let n = run(try Self.fixture(name), label: name, edits: 60, seed: UInt64(1_000 + i))
            incremental += n.incremental; full += n.full
        }
        // (The mixed document holds math.md, whose formulas never settle: every edit there is a full analysis checked against another,
        // about 0.3 s a step in a debug build; 150 edits were 45 s of this test's 60. `DW_FUZZ` set runs the 150.)
        let n = run(try Self.mixed(), label: "mixed", edits: ProcessInfo.processInfo.environment["DW_FUZZ"] != nil ? 150 : 25, seed: 77)
        incremental += n.incremental; full += n.full
        print("INCREMENTAL: \(incremental) edits restyled incrementally, \(full) in full: \(Self.reasons)")
        XCTAssertGreaterThan(incremental, 3 * full, "most edits are restyled incrementally (\(incremental) incremental, \(full) full)")
    }

    /// The same random edits with the incremental analysis switched off (the old path) and on: both restyle exactly as a full restyle,
    /// and the analysis is the same text for text (each run checks itself; this compares the two runs' final storages too).
    func testTheIncrementalAnalysisSwitchChangesNothingButTheWork() throws {
        // (Without math.md, whose formulas never settle, and the callouts' quoted `]:`: both make every analysis a full one.)
        let text = try Self.mixed().replacingOccurrences(of: try Self.fixture("math.md"), with: "$$\nx\n$$\n\nInline $a+b$ here.\n")
            .replacingOccurrences(of: "]: https://x", with: "] https://x").replacingOccurrences(of: "[!NOTE]: x", with: "[!NOTE] x")
        var finals: [NSAttributedString] = []
        for on in [false, true] {
            let h = EditorHarness(text: text)
            closeWhenDone(h)
            h.coordinator.incrementalAnalysisEnabled = on
            h.coordinator.verifyIncrementalAnalysis = true
            h.coordinator.onIncrementalAnalysisMismatch = { _, edit in XCTFail("mismatch after \(edit)") }
            h.pinColumnWidth()
            h.window.makeFirstResponder(h.textView)
            var r = Editor(state: 4242)
            let log = Recorded<[String]>([])
            for _ in 0..<(ProcessInfo.processInfo.environment["DW_FUZZ"] != nil ? 120 : 60) { edit(h, &r, log: log) { _ in } }   // (120 took 27.6 s in debug)
            XCTAssertEqual(h.coordinator.analysis, MarkdownAnalyzer.analyze(h.textView.string), "switch \(on)")
            if on { XCTAssertGreaterThan(h.coordinator.incrementalAnalyses, 30, "the window was used (\(h.coordinator.fullAnalyses) full)") }
            else { XCTAssertEqual(h.coordinator.incrementalAnalyses, 0); XCTAssertNil(h.coordinator.analysisState) }
            finals.append(NSAttributedString(attributedString: h.storage))
        }
        XCTAssertTrue(finals[0].isEqual(to: finals[1]), Self.firstDifference(finals[0], finals[1]))
    }

    /// A long document (about 1,800 lines): the restyle of a keystroke costs at most a quarter of a full restyle of the same state,
    /// both measured here in this thread's CPU time. The full restyle is the baseline and does not include the analysis, which a
    /// keystroke pays either way.
    func testAKeystrokeInALongDocumentCostsLittleNextToAFullRestyle() throws {
        let one = try Self.mixed()
        var text = one
        while text.components(separatedBy: "\n").count < 1_800 { text += "\n\n" + one }
        let h = EditorHarness(text: text)
        closeWhenDone(h)
        h.pinColumnWidth()
        h.window.makeFirstResponder(h.textView)
        h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
        let at = h.index(of: "Café au lait") + 4
        h.placeCaret(at: at)
        var keyCPU: [Double] = [], fullCPU: [Double] = []
        h.coordinator.restyleTimer = { work in keyCPU.append(cpuSeconds(work).seconds) }
        let i0 = h.coordinator.incrementalRestyles
        for _ in 0..<9 {
            h.type("x")
            h.coordinator.restyleTimer = nil
            fullCPU.append(cpuSeconds { h.coordinator.restyleAll() }.seconds)
            h.coordinator.restyleTimer = { work in keyCPU.append(cpuSeconds(work).seconds) }
        }
        h.coordinator.restyleTimer = nil
        XCTAssertEqual(h.coordinator.incrementalRestyles - i0, 9, "every keystroke took the incremental path (\(h.coordinator.lastFullRestyleReason ?? "-"))")
        let key = keyCPU.sorted()[keyCPU.count / 2], whole = fullCPU.sorted()[fullCPU.count / 2]
        let ratio = key / whole
        print(String(format: "TIMING: incremental restyle of a key %.2f ms, full restyle %.2f ms, ratio %.3f (limit 0.25), %d lines",
                     key * 1000, whole * 1000, ratio, h.coordinator.analysis.lines.count))
        XCTAssertLessThan(ratio, 0.25, "a keystroke's restyle costs \(key * 1000) ms against \(whole * 1000) ms for a full restyle")
    }

    /// The colours of a fenced block come from its info word and from where its code lines sit (`CodeBlockInfo.language` and
    /// `.lineStarts`): renaming the language (to another one, to an unknown word and back) recolours every line of a 30-line block, and
    /// a prefix that cmark expands partly (a tab after a quote's `>`) takes the colour off the whole block; each edit restyled
    /// incrementally and equal to a full restyle.
    func testRenamingAFencesLanguageRecoloursTheWholeBlock() throws {
        let body = (0..<30).map { "let value\($0) = \"text\" // note \($0)" }.joined(separator: "\n")
        let quoted = (0..<30).map { "> let value\($0) = \"text\" // note \($0)" }.joined(separator: "\n")
        let text = try Self.mixed() + "\n\nBefore the block.\n\n```swift\n" + body + "\n```\n\nBetween.\n\n> ```swift\n" + quoted + "\n> ```\n\nAfter the blocks.\n"
        let h = EditorHarness(text: text)
        closeWhenDone(h)
        h.pinColumnWidth()
        h.window.makeFirstResponder(h.textView)
        func colours(in range: NSRange) -> [NSColor?] {
            (0..<range.length).map { h.storage.attribute(.foregroundColor, at: range.location + $0, effectiveRange: nil) as? NSColor }
        }
        func lastLine(of probe: String) -> NSRange {             // the first line holding `probe`, without its line break
            let at = (h.textView.string as NSString).range(of: probe).location + (probe.hasPrefix("\n") ? 1 : 0)
            let r = (h.textView.string as NSString).lineRange(for: NSRange(location: at, length: 0))
            return NSRange(location: r.location, length: r.length - 1)
        }
        func probe(_ fence: String) -> String { fence == "```" ? "\nlet value29 " : "> let value29 " }
        func rename(_ from: String, _ to: String, fence: String, label: String) {
            let lead = "Before the block.\n\n" + fence             // the corpus above has blocks of its own
            let at = (h.textView.string as NSString).range(of: lead + from + "\n").location + (lead as NSString).length
            let before = colours(in: lastLine(of: probe(fence)))
            let i0 = h.coordinator.incrementalRestyles
            h.select(at, (from as NSString).length)
            h.textView.insertText(to, replacementRange: NSRange(location: at, length: (from as NSString).length))
            XCTAssertEqual(h.coordinator.incrementalRestyles, i0 + 1, "\(label): restyled incrementally (\(h.coordinator.lastFullRestyleReason ?? "-"))")
            XCTAssertNotEqual(colours(in: lastLine(of: probe(fence))), before, "\(label): the block's last code line changed colour")
            XCTAssertTrue(assertMatchesAFullRestyle(h, label))
        }
        rename("swift", "python", fence: "```", label: "swift to python")
        rename("python", "zzz", fence: "```", label: "python to an unknown word")
        rename("zzz", "swift", fence: "```", label: "unknown word to swift")
        // Placement: `>\t` is a tab cmark expands partly, so the code no longer sits line for line in the text and gets no colour.
        let line = (h.textView.string as NSString).range(of: "> let value15 ")
        let before = colours(in: lastLine(of: "> let value29 "))
        let i0 = h.coordinator.incrementalRestyles
        h.select(line.location, 2)
        h.textView.insertText(">\t", replacementRange: NSRange(location: line.location, length: 2))
        XCTAssertEqual(h.coordinator.incrementalRestyles, i0 + 1, "placement: restyled incrementally (\(h.coordinator.lastFullRestyleReason ?? "-"))")
        XCTAssertNotEqual(colours(in: lastLine(of: "> let value29 ")), before, "placement: the block's last code line lost its colour")
        XCTAssertTrue(assertMatchesAFullRestyle(h, "placement"))
    }

    /// A character typed in a code block, a heading, a quote, a list item or a callout already has its line's look (the typing attributes
    /// follow the caret's line), so the keystroke edits the storage once, for the character itself, and the layout of the text below
    /// it stays complete (stage 4b). Typed with the body look, it was restyled in a second edit and everything below was laid out again.
    func testTypingInsideALineKeepsTheLayoutBelowIt() throws {
        let one = try Self.mixed()
        var text = one
        while text.components(separatedBy: "\n").count < 600 { text += "\n\n" + one }
        let h = EditorHarness(text: text)
        closeWhenDone(h)
        h.pinColumnWidth()
        h.window.makeFirstResponder(h.textView)
        let lm = h.textView.layoutManager!
        for (label, probe, offset) in [("code", "count = 42", 3), ("heading", "## ", 5), ("callout", "> [!NOTE]\n> body", 13), ("list", "- [ ] task", 8),
                                       ("inline code", "let s = \"text\"", 5)] {
            let found = h.index(of: probe)
            XCTAssertNotEqual(found, NSNotFound, "\(label): \(probe) is in the document")
            guard found != NSNotFound else { continue }
            let at = found + offset
            lm.ensureLayout(for: h.textView.textContainer!)
            h.placeCaret(at: at)
            lm.ensureLayout(for: h.textView.textContainer!)
            let edits = h.recordEdits { h.type("x") }
            XCTAssertEqual(edits.count, 1, "\(label): one edit, the typed character (\(edits))")
            XCTAssertTrue(edits.allSatisfy { $0.length <= 1 }, "\(label): nothing restyled around it (\(edits))")
            XCTAssertEqual(lm.firstUnlaidCharacterIndex(), h.storage.length, "\(label): the layout below the line is still complete")
            XCTAssertTrue(assertMatchesAFullRestyle(h, label))
        }
    }

    /// A key typed in a paragraph whose characters take fallback fonts (an emoji, CJK, ✓ →, combining marks) writes the storage once,
    /// for the typed character: the restyled copy carries the same fixed fonts as the editor's storage, so the diff finds nothing to
    /// rewrite (2026-11-28, item 4). Mutation: a copy that skips attribute fixing rewrites the fallback runs on every key.
    func testAKeyNextToFallbackFontsWritesOnlyItself() throws {
        let line = "Fallback 🎉 party ✓ done → next, 中文字符, a\u{308}o\u{308}, 👍🏽 and Ω≈∑ here."
        let text = try Self.mixed() + "\n\n" + line + "\n\nAfter.\n"
        let h = EditorHarness(text: text)
        closeWhenDone(h)
        h.pinColumnWidth()
        h.window.makeFirstResponder(h.textView)
        let start = h.index(of: "Fallback 🎉")
        for (label, offset) in [("end", (line as NSString).length), ("after the emoji", 11), ("before the CJK", (line as NSString).range(of: "中").location)] {
            h.placeCaret(at: start + offset)
            let i0 = h.coordinator.incrementalRestyles
            let edits = h.recordEdits { h.type("x") }
            XCTAssertEqual(h.coordinator.incrementalRestyles, i0 + 1, "\(label): restyled incrementally (\(h.coordinator.lastFullRestyleReason ?? "-"))")
            XCTAssertEqual(edits.count, 1, "\(label): one edit, the typed character (\(edits))")
            XCTAssertTrue(edits.allSatisfy { $0.length <= 1 }, "\(label): no fallback run rewritten (\(edits))")
            XCTAssertTrue(assertMatchesAFullRestyle(h, label))
        }
    }

    /// AppKit's font fixing reuses, within one call, the fallback font it last picked, so a whole-document pass gave the heading's 🎉
    /// here the 15.3 pt emoji font picked for the lone skin-tone modifier in the code span above, and a line restyled alone the
    /// 26.35 pt one: the random edits above found it (emoji.md, seed 1003, edit 51; shrunk to this text). The copies are fixed one
    /// paragraph at a time (`MarkdownStyler.fixFallbackFonts`), so a line's fonts depend only on that line. Mutation: without
    /// that pass it fails.
    func testAFallbackFontDependsOnlyOnItsOwnLine() throws {
        let heading = "## party emoji 🎉"
        let alone = EditorHarness(text: heading)
        closeWhenDone(alone)
        let below = EditorHarness(text: " C\n`m`\u{1F3FD}\n" + heading)
        closeWhenDone(below)
        let a = alone.storage.attribute(.font, at: (heading as NSString).length - 2, effectiveRange: nil) as! NSFont
        let b = below.storage.attribute(.font, at: below.storage.length - 2, effectiveRange: nil) as! NSFont
        XCTAssertEqual(b, a, "the heading's emoji has the font it has on its own (\(b.fontName) \(b.pointSize) vs \(a.fontName) \(a.pointSize))")
        XCTAssertGreaterThan(b.pointSize, 20, "a heading-sized emoji")
    }
}

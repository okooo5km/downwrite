import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

@MainActor
final class StylerTests: XCTestCase {
    func testHeadingIsLargerAndBold() {
        let h = EditorHarness(text: "# Title\n\nBody text\n")
        h.select(12)   // in the body
        let title = h.font(at: h.index(of: "Title")), body = h.font(at: h.index(of: "Body"))
        XCTAssertGreaterThan(title.pointSize, body.pointSize * 1.5)
        XCTAssertTrue(title.isBold)
        XCTAssertFalse(body.isBold)
    }

    /// Text right above a table's header (cmark-gfm splits it off without a position, `TableTails.splitAboveHeaders`) is styled where
    /// it is: before, the code span of its second line landed on the word "line" of the title (2026-11-28).
    func testTextRightAboveATableIsStyledWhereItIs() {
        let h = EditorHarness(text: "Title line\n\nSome **bold** intro\nsecond `code` line\n| a | b |\n| - | - |\n| 1 | 2 |\n")
        closeWhenDone(h)
        h.select(0)
        XCTAssertFalse(h.font(at: h.index(of: "line")).isFixedPitch, "the title is plain")
        XCTAssertTrue(h.font(at: h.index(of: "code`")).isFixedPitch)
        XCTAssertTrue(h.font(at: h.index(of: "bold*")).isBold)
        XCTAssertFalse(h.font(at: h.index(of: "second")).isFixedPitch, "the text above the table is not table source")
    }

    func testBoldMarkersHiddenUntilCaretTouchesThem() {
        let h = EditorHarness(text: "plain **bold** tail")
        h.select(0)
        let marker = h.index(of: "**")
        XCTAssertTrue(h.isHidden(at: marker), "opening ** should be hidden with caret elsewhere")
        XCTAssertTrue(h.isHidden(at: marker + 6 + 1), "closing ** should be hidden")
        XCTAssertTrue(h.font(at: marker + 2).isBold)
        h.select(marker + 4)   // inside the word
        XCTAssertFalse(h.isHidden(at: marker), "marker must reappear when the caret is inside the pair")
        XCTAssertGreaterThan(h.font(at: marker).pointSize, 10)
        h.select(h.textView.string.utf16.count)   // far away again
        XCTAssertTrue(h.isHidden(at: marker))
    }

    func testItalicStrikeAndInlineCode() {
        let h = EditorHarness(text: "an *it* and ~~gone~~ and `code` end")
        h.select(h.textView.string.utf16.count)
        XCTAssertTrue(h.font(at: h.index(of: "it*") ).isItalic)
        XCTAssertNotNil(h.attrs(at: h.index(of: "gone"))[.strikethroughStyle])
        let code = h.font(at: h.index(of: "code`"))
        XCTAssertTrue(code.isFixedPitch)
        XCTAssertNotNil(h.attrs(at: h.index(of: "code`"))[.dwPill])
    }

    func testLinkTextStyledAndDestinationHidden() {
        let h = EditorHarness(text: "go [there](https://example.com) now")
        h.select(h.textView.string.utf16.count)
        XCTAssertNotNil(h.attrs(at: h.index(of: "there"))[.underlineStyle])
        XCTAssertTrue(h.isHidden(at: h.index(of: "](")))
        XCTAssertTrue(h.isHidden(at: h.index(of: "example")))
        h.select(h.index(of: "there") + 2)
        XCTAssertFalse(h.isHidden(at: h.index(of: "](")))
    }

    func testInlineHTMLTagsHideLikeMarkdownSyntax() {
        let h = EditorHarness(text: "press <kbd>⌘K</kbd> for <b>bold</b>, <u>under</u>, <mark>marked</mark>, x<sup>2</sup> and H<sub>2</sub>O end")
        h.select(h.textView.string.utf16.count)
        let kbd = h.index(of: "<kbd>"), bold = h.index(of: "<b>")
        XCTAssertTrue(h.isHidden(at: kbd), "tags hide while the caret is elsewhere")
        XCTAssertTrue(h.isHidden(at: h.index(of: "</kbd>")))
        XCTAssertTrue(h.isHidden(at: bold))
        XCTAssertNotNil(h.attrs(at: h.index(of: "⌘K"))[.dwPill], "kbd is drawn like inline code")
        XCTAssertTrue(h.font(at: h.index(of: "⌘K")).isFixedPitch)
        XCTAssertTrue(h.font(at: h.index(of: "bold<")).isBold)
        XCTAssertNotNil(h.attrs(at: h.index(of: "under"))[.underlineStyle])
        XCTAssertNotNil(h.attrs(at: h.index(of: "marked"))[.dwPill], "mark gets the highlight pill")
        h.select(kbd + 7)                                            // inside the pair
        XCTAssertFalse(h.isHidden(at: kbd), "the tags come back around the caret")
        XCTAssertFalse(h.isHidden(at: h.index(of: "</kbd>")))
        XCTAssertTrue(h.isHidden(at: bold), "…and only around it")
        XCTAssertGreaterThan(h.font(at: kbd).pointSize, 10)
    }

    func testSuperAndSubscriptAreSmallerAndShifted() {
        let h = EditorHarness(text: "x<sup>2</sup> and H<sub>2</sub>O\n")
        h.select(h.textView.string.utf16.count)
        let body = h.font(at: h.index(of: "x<")).pointSize
        let sup = h.index(of: "2</sup>"), sub = h.index(of: "2</sub>")
        XCTAssertLessThan(h.font(at: sup).pointSize, body)
        XCTAssertLessThan(h.font(at: sub).pointSize, body)
        XCTAssertGreaterThan((h.attrs(at: sup)[.baselineOffset] as? NSNumber)?.doubleValue ?? 0, 0, "raised")
        XCTAssertLessThan((h.attrs(at: sub)[.baselineOffset] as? NSNumber)?.doubleValue ?? 0, 0, "lowered")
        XCTAssertNil(h.attrs(at: h.index(of: " and"))[.baselineOffset])
    }

    func testHTMLAnchorIsALinkAndTheTagIsHidden() {
        let h = EditorHarness(text: "go <a href=\"https://example.com\">there</a> now")
        h.select(h.textView.string.utf16.count)
        XCTAssertNotNil(h.attrs(at: h.index(of: "there"))[.underlineStyle])
        XCTAssertEqual(h.color(at: h.index(of: "there")), h.coordinator.styler.palette.link.nsColor)
        XCTAssertTrue(h.isHidden(at: h.index(of: "<a href")))
        XCTAssertTrue(h.isHidden(at: h.index(of: "https://example.com")))
        XCTAssertEqual(h.coordinator.analysis.link(at: h.index(of: "there") + 1)?.destination, "https://example.com")
    }

    func testUnsupportedInlineHTMLStaysDimMonospaceSource() {
        let h = EditorHarness(text: "a <span style=\"color:red\">b</span> c <br> d\n")
        h.select(h.textView.string.utf16.count)
        let tag = h.index(of: "<span")
        XCTAssertFalse(h.isHidden(at: tag))
        XCTAssertTrue(h.font(at: tag).isFixedPitch)
        XCTAssertEqual(h.color(at: tag), h.coordinator.styler.palette.secondaryText.nsColor)
        XCTAssertFalse(h.isHidden(at: h.index(of: "<br>")))
    }

    func testCodeBlockCardAndHiddenFences() {
        let h = EditorHarness(text: "intro\n\n```swift\nlet x = 1\n```\n\nafter\n")
        h.select(0)
        let code = h.index(of: "let x")
        XCTAssertNotNil(h.attrs(at: code)[.dwBlockBackground])
        XCTAssertTrue(h.font(at: code).isFixedPitch)
        let fence = h.index(of: "```swift")
        XCTAssertTrue(h.isHidden(at: fence), "fence line collapses when the caret is outside the block")
        XCTAssertLessThan(h.paragraph(at: fence).maximumLineHeight, 1)
        h.select(code + 2)
        XCTAssertFalse(h.isHidden(at: fence), "fence returns when the caret enters the block")
    }

    func testBlockQuoteIndentAndBar() {
        let h = EditorHarness(text: "> quoted text\n\nplain\n")
        h.select(h.index(of: "plain"))
        let q = h.index(of: "quoted")
        XCTAssertGreaterThan(h.paragraph(at: q).headIndent, 8)
        XCTAssertEqual(h.attrs(at: q)[.dwQuoteDepth] as? Int, 1)
        XCTAssertTrue(h.isHidden(at: 0), "'> ' marker hidden off-line")
    }

    func testListHangingIndentAndAccentMarker() {
        let h = EditorHarness(text: "- first item that is long\n1. second\n")
        h.select(h.textView.string.utf16.count)
        XCTAssertGreaterThan(h.paragraph(at: 5).headIndent, 5)
        XCTAssertEqual(h.color(at: 0), AppearanceResolver.palette(for: h.textView.effectiveAppearance).accent.nsColor)
        XCTAssertTrue(h.font(at: 0).isBold)
    }

    func testCompletedTaskIsStruckThrough() {
        let h = EditorHarness(text: "- [x] done thing\n- [ ] open thing\n")
        h.select(h.textView.string.utf16.count)
        XCTAssertNotNil(h.attrs(at: h.index(of: "done")) [.strikethroughStyle])
        XCTAssertNil(h.attrs(at: h.index(of: "open"))[.strikethroughStyle])
    }

    func testHorizontalRuleDrawnOnlyWhenSyntaxHidden() {
        let h = EditorHarness(text: "above\n\n---\n\nbelow\n")
        h.select(0)
        let hr = h.index(of: "---")
        XCTAssertNotNil(h.attrs(at: hr)[.dwRule])
        XCTAssertTrue(h.isHidden(at: hr))
        h.select(hr + 1)
        XCTAssertNil(h.attrs(at: hr)[.dwRule])
        XCTAssertFalse(h.isHidden(at: hr))
    }

    func testTableSourceUsesMonospaceCardWhenShownAsMarkdown() {
        let h = EditorHarness(text: "| a | b |\n| - | - |\n| 1 | 2 |\n\nend\n")
        h.coordinator.showTableSource(order: 0, at: TableCellPosition(row: 1, column: 0))
        XCTAssertTrue(h.font(at: 2).isFixedPitch)
        XCTAssertNotNil(h.attrs(at: 2)[.dwBlockBackground])
        XCTAssertTrue(h.font(at: 2).isBold, "header row is bold")
    }

    func testQuotedTableKeepsTheMonospaceSourceCard() {
        let h = EditorHarness(text: "> | a | b |\n> | - | - |\n> | 1 | 2 |\n\nend\n")
        h.select(h.textView.string.utf16.count)
        XCTAssertEqual(h.coordinator.tableOverlay.grids.count, 0, "only top-level tables become grids")
        XCTAssertTrue(h.font(at: 4).isFixedPitch)
        XCTAssertNotNil(h.attrs(at: 4)[.dwBlockBackground])
    }

    func testTextUnderATableIsStyledAsBodyText() {
        let h = EditorHarness(text: "> | a | b |\n> | - | - |\n> | 1 | 2 |\n> tail text\n\nend\n")
        h.select(h.textView.string.utf16.count)
        XCTAssertTrue(h.font(at: 4).isFixedPitch)
        XCTAssertNotNil(h.attrs(at: 4)[.dwBlockBackground], "the table lines keep the card")
        let tail = h.index(of: "tail")
        XCTAssertFalse(h.font(at: tail).isFixedPitch, "the line under the last row is body text")
        XCTAssertNil(h.attrs(at: tail)[.dwBlockBackground])
        let flat = EditorHarness(text: "| a | b |\n| - | - |\n| 1 | 2 |\ntail text\n\nend\n")
        flat.select(flat.textView.string.utf16.count)
        let plain = flat.index(of: "tail")
        XCTAssertFalse(flat.font(at: plain).isFixedPitch)
        XCTAssertNil(flat.attrs(at: plain)[.dwBlockBackground])
        XCTAssertFalse((0.001..<1.0).contains(flat.paragraph(at: plain).maximumLineHeight), "it is not collapsed behind the grid")
    }

    func testGridTableSourceIsCollapsedBehindTheGrid() {
        let h = EditorHarness(text: "| a | b |\n| - | - |\n| 1 | 2 |\n\nend\n")
        h.select(h.textView.string.utf16.count)
        for i in [0, 2, 10, 20] { XCTAssertTrue(h.isHidden(at: i) || h.font(at: i).pointSize < 1, "source character \(i) is collapsed") }
        XCTAssertEqual(h.paragraph(at: 2).maximumLineHeight, 0.1, accuracy: 0.001)
        XCTAssertGreaterThan(h.coordinator.tableOverlay.grids[0].totalHeight, 60)
    }

    func testHighlightGetsPill() {
        let h = EditorHarness(text: "some ==marked== text")
        h.select(h.textView.string.utf16.count)
        XCTAssertNotNil(h.attrs(at: h.index(of: "marked"))[.dwPill])
        XCTAssertTrue(h.isHidden(at: h.index(of: "==")))
    }

    func testLightAndDarkPalettesDiffer() {
        let light = EditorHarness(text: "text", dark: false)
        let dark = EditorHarness(text: "text", dark: true)
        XCTAssertNotEqual(light.color(at: 0), dark.color(at: 0))
        XCTAssertNotEqual(light.textView.backgroundColor, dark.textView.backgroundColor)
        let lum: (NSColor) -> CGFloat = { $0.usingColorSpace(.sRGB)!.brightnessComponent }
        XCTAssertGreaterThan(lum(light.textView.backgroundColor), 0.8)
        XCTAssertLessThan(lum(dark.textView.backgroundColor), 0.2)
    }

    func testAppearanceSwitchRestylesLiveEditor() {
        let h = EditorHarness(text: "hello", dark: false)
        let before = h.color(at: 0)
        h.window.appearance = NSAppearance(named: .darkAqua)
        h.coordinator.appearanceDidChange()
        XCTAssertNotEqual(h.color(at: 0), before)
    }

    func testFontChoiceChangesBodyFont() {
        let a = EditorHarness(text: "x", font: .sfMono), b = EditorHarness(text: "x", font: .newYork)
        XCTAssertTrue(a.font(at: 0).isFixedPitch)
        XCTAssertFalse(b.font(at: 0).isFixedPitch)
    }

    /// The 180 KB document the cost tests use: 2,000 sections of a heading and a paragraph of inline formatting.
    static func largeDocument() -> String {
        var s = ""
        for i in 0..<2000 { s += "## Heading \(i)\n\nA paragraph with **bold**, *italic*, `code` and a [link](https://x.y/\(i)).\n\n" }
        return s
    }

    /// One short snippet per supported language (spec R1), each about the size of a section of `largeDocument()`.
    static let codeSnippets: [(word: String, code: String)] = [
        ("swift", "func area(_ r: Double) -> Double {\n    return .pi * r * r // \"circle\"\n}"),
        ("objc", "@interface Box : NSObject\n- (void)fill:(int)n; // @\"x\"\n@end"),
        ("c", "#include <stdio.h>\nint main(void) { printf(\"%d\\n\", 42); }"),
        ("cpp", "template <typename T>\nT twice(T x) { return x * 2; } // auto\nstd::string s = \"a\";"),
        ("java", "public final class Point {\n    private int x = 0x1F; // field\n}"),
        ("kotlin", "data class User(val name: String)\nfun greet(u: User) = \"hi ${u.name}\""),
        ("go", "package main\nfunc main() { fmt.Println(\"go\", 3.14) } // run"),
        ("rust", "fn main() {\n    let v: Vec<i32> = vec![1, 2]; // 'a\n    println!(\"{:?}\", v);\n}"),
        ("javascript", "const xs = [1, 2, 3].map(x => x * 2);\nif (/^a+$/.test(s)) { console.log(`ok`) }"),
        ("typescript", "interface Item { id: number; name: string }\nexport function f(i: Item): void {}"),
        ("php", "<?php\nfunction add(int $a, int $b): int { return $a + $b; } // sum\n?>"),
        ("python", "@cache\ndef fib(n: int) -> int:\n    return n if n < 2 else fib(n - 1) + fib(n - 2)  # r"),
        ("ruby", "class Greeter\n  def hello(name) = \"Hello, #{name}!\" # :sym\nend"),
        ("bash", "for f in *.md; do\n  echo \"$f\" | wc -l  # count\ndone"),
        ("json", "{\n  \"name\": \"downwrite\",\n  \"version\": 3, \"ok\": true, \"tags\": null\n}"),
        ("yaml", "server:\n  host: \"localhost\" # local\n  port: 8080\n  debug: false"),
        ("toml", "[package]\nname = \"downwrite\"\nversion = \"1.0\" # x\nedition = 2021"),
        ("html", "<!DOCTYPE html>\n<p class=\"lead\">Hello &amp; welcome</p> <!-- c -->"),
        ("xml", "<?xml version=\"1.0\"?>\n<plist version=\"1.0\"><dict/></plist> <!-- c -->"),
        ("css", "@media print {\n  .card > p { color: #333; margin: 2px 4em; } /* c */\n}"),
        ("sql", "SELECT id, count(*) FROM users\nWHERE name = 'x' AND age > 30; -- adults"),
        ("markdown", "# Title\n\nSome *emphasis* and a [link](https://x.y) here.\n> quote"),
        ("diff", "@@ -1,2 +1,2 @@\n-let a = 1\n+let a = 2\n context line"),
    ]

    /// `largeDocument()` with every tenth section replaced by a fenced block, cycling through the 23 languages (spec R12: about
    /// a tenth of the document in code). `unknown` writes every language word as that many `z`s instead (`zz` for `go`), which no
    /// alias matches: the same text length, the same analysis, cards and layout, and only highlighting differs (plan D15).
    static func codeHeavyDocument(unknown: Bool = false) -> String {
        var s = ""
        for i in 0..<2000 {
            if i % 10 == 5 {
                let (word, code) = codeSnippets[(i / 10) % codeSnippets.count]
                s += "```" + (unknown ? String(repeating: "z", count: word.count) : word) + "\n" + code + "\n```\n\n"
            } else {
                s += "## Heading \(i)\n\nA paragraph with **bold**, *italic*, `code` and a [link](https://x.y/\(i)).\n\n"
            }
        }
        return s
    }

    /// A caret move restyles only the lines whose look changes, so it costs a small fraction of restyling the whole document. Seconds on the
    /// wall measure the machine as much as the code (a runner about five times slower than a Mac took 4.3 s for 50 moves against a budget of 3 s),
    /// so the moves are compared with one full restyle of the same document, both in the CPU time of this thread (waiting for a core does not
    /// count): a move that restyled everything would cost about as much as the full restyle, and today's costs about a fifteenth of it. The
    /// absolute budget is kept where the machine is known, a developer's (no `CI` variable), also in CPU time. It runs on the plain
    /// document and on the code-heavy one (spec R12).
    func testLargeDocumentStylesQuickly() {
        assertStylesQuickly(Self.largeDocument(), "plain")
        assertStylesQuickly(Self.codeHeavyDocument(), "code-heavy")
    }

    private func assertStylesQuickly(_ s: String, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let start = Date()
        let h = EditorHarness(text: s)
        h.select(100)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 10, "initial style of ~180KB (\(label)) took \(elapsed)s", file: file, line: line)
        // (Twice, keeping the quicker: the first pass pays for one-off set-up, which would make the moves look cheap by comparison.)
        let full = min(cpuSeconds { h.coordinator.restyleAll() }.seconds, cpuSeconds { h.coordinator.restyleAll() }.seconds)
        let moves = (0..<50).map { i in cpuSeconds { h.select(200 + i * 40) }.seconds }
        let median = moves.sorted()[moves.count / 2]
        let timing = String(format: "styler move (\(label)) median=%.4fs full restyle=%.3fs ratio=%.3f (50 moves %.2fs)",
                            median, full, median / max(full, 0.001), moves.reduce(0, +))
        print("TIMING: \(timing)")
        XCTAssertLessThanOrEqual(median, full / 4, "a caret move should cost a fraction of restyling everything: \(timing)", file: file, line: line)
        if ProcessInfo.processInfo.environment["CI"] == nil {
            XCTAssertLessThan(moves.reduce(0, +), 3, "50 caret moves should stay interactive on a developer machine: \(timing)", file: file, line: line)
        }
    }

    /// DW-024: the restyle after an edit styles a detached copy of the text and writes only the runs that differ (`StyleDiff`). The copy and
    /// the comparison must cost little next to the styling itself, which the old whole-document write also paid. Both are measured here in
    /// this thread's CPU time on the same 180 KB document: a restyle of an unchanged document (copy + style + compare, nothing written)
    /// against the styling alone, into a fresh storage (`styleAll(into:)`), so the ratio is what the copy and the comparison add. A keystroke is also timed with today's restyle
    /// and with a whole-document attribute write added after it (what the old styler did on top of the styling), for the record; layout is
    /// not CPU work done here, so neither number claims typing got faster.
    func testRestylingCostsLittleMoreThanStyling() {
        assertRestylingCostsLittle(Self.largeDocument(), "plain")
        assertRestylingCostsLittle(Self.codeHeavyDocument(), "code-heavy")
    }

    private func assertRestylingCostsLittle(_ s: String, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let h = EditorHarness(text: s)
        h.placeCaret(at: h.storage.length)
        let c = h.coordinator
        func styleFresh() -> Double {
            // (`styleAll(into:)`, not `styleAll(storage:)`, which makes the copy and runs the diff itself: the baseline must not pay for them.)
            cpuSeconds { c.styler.styleAll(into: NSTextStorage(string: h.textView.string), analysis: c.analysis, selection: h.textView.selectedRange(), preview: c.preview) }.seconds
        }
        func restyle() -> Double { cpuSeconds { c.restyleAll() }.seconds }
        _ = styleFresh(); _ = restyle()                         // (one-off set-up on neither side)
        let fresh = (0..<5).map { _ in styleFresh() }.sorted()[2]
        let again = (0..<5).map { _ in restyle() }.sorted()[2]

        let keystroke = (0..<9).map { _ in cpuSeconds { h.type("a") }.seconds }.sorted()[4]
        let whole = (0..<9).map { _ in
            cpuSeconds {
                h.type("a")
                let store = h.storage, copy = NSAttributedString(attributedString: store)
                store.beginEditing()
                copy.enumerateAttributes(in: NSRange(location: 0, length: copy.length), options: []) { attrs, range, _ in store.setAttributes(attrs, range: range) }
                store.endEditing()
            }.seconds
        }.sorted()[4]

        let timing = String(format: "(\(label)) restyle unchanged=%.4fs style into fresh storage=%.4fs ratio=%.3f; keystroke=%.4fs, with a whole-document write=%.4fs",
                            again, fresh, again / max(fresh, 0.0001), keystroke, whole)
        print("TIMING: \(timing)")
        // (The comparison reads the runs through Core Foundation since the syntax-highlighting finishing pass: through Swift dictionaries it
        // cost about as much as the styling, ratio 2.0 to 2.3, and a highlighted document has about twelve times the runs; now it is
        // 1.24 to 1.29. The bound catches the bridged comparison coming back, or a per-character lookup. The claim that matters most is the
        // second: a keystroke costs less than it did with the whole-document write.)
        XCTAssertLessThanOrEqual(again, fresh * 1.7, "the copy and the comparison should cost little next to the styling: \(timing)", file: file, line: line)
        XCTAssertLessThanOrEqual(keystroke, whole, "a keystroke should cost no more than it did with the whole-document write: \(timing)", file: file, line: line)
        if ProcessInfo.processInfo.environment["CI"] == nil {
            XCTAssertLessThan(keystroke, 1, "a keystroke in a 180 KB document should stay interactive on a developer machine: \(timing)", file: file, line: line)
        }
    }

    /// Spec R12, plan D15: a keystroke in body text of the code-heavy document costs at most 1.25× the same keystroke in the same
    /// document with every language word unknown, so only highlighting differs (the baseline pays for the analysis, the cards and the
    /// layout, not for the cost under test). Both in this thread's CPU time, the two editors typed into in turn, median of nine. With
    /// a warm cache a keystroke lexes nothing, so the difference is applying the token colours to the detached copy on every restyle
    /// and `StyleDiff` comparing the extra runs. What it can catch is a cost of about a quarter of a keystroke (0.1 s of CPU on a Mac):
    /// looking up a line's pieces by scanning every piece of the document fails it (ratio 3.3). What it cannot catch, measured: applying
    /// the colours one UTF-16 unit at a time (M10; `NSTextStorage` merges the equal runs, so applying every line went from 2.4 to
    /// 3.3 ms, ratio 1.02), and no cache at all, every block lexed on every keystroke (1.02): lexing 16 KB of code is too cheap next to
    /// a keystroke to move the ratio (spec R12 as amended). The lexer-run counts here and in `HighlightEditorTests` prove the cache.
    func testHighlightingCostsLittleOnAKeystroke() {
        let lit = EditorHarness(text: Self.codeHeavyDocument()), dull = EditorHarness(text: Self.codeHeavyDocument(unknown: true))
        XCTAssertEqual(lit.storage.length, dull.storage.length)
        XCTAssertEqual(lit.coordinator.styler.highlighting.lexRuns, Self.codeSnippets.count, "every snippet is lexed once")
        XCTAssertEqual(dull.coordinator.styler.highlighting.lexRuns, 0, "the baseline highlights nothing")
        let code = lit.coordinator.analysis.codeBlocks.reduce(0) { $0 + $1.range.length }
        XCTAssertEqual(Double(code) / Double(lit.storage.length), 0.1, accuracy: 0.03, "about a tenth of the document is code")
        for h in [lit, dull] { h.placeCaret(at: h.storage.length); h.type("a") }     // (one-off set-up on neither side)
        var withTokens: [Double] = [], without: [Double] = []
        for _ in 0..<9 {
            withTokens.append(cpuSeconds { lit.type("a") }.seconds)
            without.append(cpuSeconds { dull.type("a") }.seconds)
        }
        XCTAssertEqual(lit.coordinator.styler.highlighting.lexRuns, Self.codeSnippets.count, "typing in body text lexes nothing")
        let a = withTokens.sorted()[4], b = without.sorted()[4]
        let timing = String(format: "keystroke highlighted=%.4fs unknown languages=%.4fs ratio=%.3f (code %d of %d units)",
                            a, b, a / max(b, 0.0001), code, lit.storage.length)
        print("TIMING: \(timing)")
        XCTAssertLessThanOrEqual(a, b * 1.25, "highlighting should add little to a keystroke: \(timing)")
    }

    /// DW-024: the editor uses contiguous layout, so the first time the caret reaches the end of a long document everything before it is laid
    /// out. That must cost no more than styling the document, which opening it already does: both are measured on the same 180 KB document
    /// in this thread's CPU time (the probe recorded in the plan put the jump at about 0.6 of a full restyle on the runner).
    func testReachingTheEndOfALongDocumentCostsLittle() {
        let h = EditorHarness(text: Self.largeDocument())
        h.placeCaret(at: 0)
        XCTAssertFalse(h.textView.layoutManager!.allowsNonContiguousLayout, "the editor uses contiguous layout")
        let full = min(cpuSeconds { h.coordinator.restyleAll() }.seconds, cpuSeconds { h.coordinator.restyleAll() }.seconds)
        h.textView.layoutManager!.invalidateLayout(forCharacterRange: NSRange(location: 0, length: h.storage.length), actualCharacterRange: nil)
        h.placeCaret(at: 0)
        let jump = cpuSeconds { h.placeCaret(at: h.storage.length); h.textView.displayIfNeeded() }.seconds
        let timing = String(format: "reach the end=%.3fs full restyle=%.3fs ratio=%.3f", jump, full, jump / max(full, 0.001))
        print("TIMING: \(timing)")
        XCTAssertLessThanOrEqual(jump, full * 2, "laying out a long document should cost no more than styling it: \(timing)")
        if ProcessInfo.processInfo.environment["CI"] == nil {
            XCTAssertLessThan(jump, 0.25, "reaching the end of a 180 KB document should not stall on a developer machine: \(timing)")
        }
    }

    // MARK: Callouts (DW-006)

    private func palette(_ h: EditorHarness) -> Palette { AppearanceResolver.palette(for: h.textView.effectiveAppearance) }

    /// The height of the line fragment that holds the character at `index`.
    private func lineHeight(_ h: EditorHarness, at index: Int) -> CGFloat {
        let layout = h.textView.layoutManager!
        layout.ensureLayout(for: h.textView.textContainer!)
        return layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil).height
    }

    func testEveryLineOfACalloutCarriesItsBarColourAndKeepsTheQuoteBar() {
        let h = EditorHarness(text: "intro\n\n> [!WARNING] T\n> body\n>\n> > deeper\n\nafter\n")
        h.select(0)
        let p = palette(h)
        for word in ["[!WARNING]", "body", "deeper"] {
            let at = h.index(of: word)
            XCTAssertEqual(h.attrs(at: at)[.dwCalloutBar] as? NSColor, p.calloutColor(.warning).nsColor, word)
            XCTAssertEqual(h.attrs(at: at)[.dwQuoteBarColor] as? NSColor, p.quoteBar.nsColor, "\(word) keeps the quote bar colour for deeper levels")
        }
        let blank = h.index(of: ">\n> >")
        XCTAssertEqual(h.attrs(at: blank)[.dwCalloutBar] as? NSColor, p.calloutColor(.warning).nsColor, "the empty `>` line too")
        XCTAssertEqual(h.attrs(at: h.index(of: "deeper"))[.dwQuoteDepth] as? Int, 2)
        for word in ["intro", "after"] { XCTAssertNil(h.attrs(at: h.index(of: word))[.dwCalloutBar], word) }
    }

    func testTheMarkerHidesAndTheLabelMarkSitsOnItsFirstCharacter() throws {
        let h = EditorHarness(text: "intro\n\n> [!NOTE] My title\n> body text\n\nafter\n")
        h.select(0)
        let p = palette(h)
        let marker = h.index(of: "[!NOTE]")
        let mark = try XCTUnwrap(h.attrs(at: marker)[.dwCallout] as? CalloutMark)
        XCTAssertEqual(mark.kind, .note)
        XCTAssertEqual(mark.name, "Note")
        XCTAssertEqual(mark.color, p.calloutColor(.note).nsColor)
        XCTAssertTrue(mark.font.isBold)
        XCTAssertGreaterThan(h.font(at: marker).pointSize, 10, "the mark's character keeps the line's real font")
        XCTAssertEqual(h.color(at: marker), NSColor.clear, "…but draws nothing itself")
        for offset in 1..<"[!NOTE] ".utf16.count {
            XCTAssertTrue(h.isHidden(at: marker + offset), "marker character \(offset) is hidden")
            XCTAssertNil(h.attrs(at: marker + offset)[.dwCallout], "only the first character carries the mark")
        }
        XCTAssertTrue(h.isHidden(at: h.index(of: "> [!NOTE]")), "the line's own `> ` hides too")
        XCTAssertNotNil(h.attrs(at: marker)[.kern], "a title follows, so the label's room is reserved")
        XCTAssertEqual(h.textView.string, "intro\n\n> [!NOTE] My title\n> body text\n\nafter\n", "nothing is deleted")
        for word in ["body", "intro", "My title"] { XCTAssertNil(h.attrs(at: h.index(of: word))[.dwCallout], word) }
    }

    func testTheTitleIsBoldInTheCalloutColourWithItsInlineFormatting() {
        let h = EditorHarness(text: "> [!TIP] Plain **strong** `code` end\n> body\n")
        h.select(h.textView.string.utf16.count)
        let tip = palette(h).calloutColor(.tip).nsColor
        for word in ["Plain", "end"] {
            XCTAssertTrue(h.font(at: h.index(of: word)).isBold, word)
            XCTAssertEqual(h.color(at: h.index(of: word)), tip, word)
        }
        XCTAssertTrue(h.font(at: h.index(of: "strong")).isBold)
        XCTAssertTrue(h.isHidden(at: h.index(of: "**")), "inline markers in the title still hide")
        XCTAssertNotNil(h.attrs(at: h.index(of: "code"))[.dwPill], "inline code keeps its pill")
        XCTAssertFalse(h.font(at: h.index(of: "body")).isBold, "the body is not part of the title")
        XCTAssertNotEqual(h.color(at: h.index(of: "body")), tip)
    }

    func testBodyLinesLookExactlyLikeAPlainQuotesLines() {
        let callout = EditorHarness(text: "> [!NOTE]\n> body **bold** text\n")
        let plain = EditorHarness(text: "> [?NOTE]\n> body **bold** text\n")
        callout.select(callout.textView.string.utf16.count); plain.select(plain.textView.string.utf16.count)
        let a = callout.index(of: "body"), b = plain.index(of: "body")
        for offset in [0, 1, 6, 7, 8, 12] {
            XCTAssertEqual(callout.font(at: a + offset), plain.font(at: b + offset), "font at +\(offset)")
            XCTAssertEqual(callout.color(at: a + offset), plain.color(at: b + offset), "colour at +\(offset)")
            XCTAssertEqual(callout.paragraph(at: a + offset), plain.paragraph(at: b + offset), "paragraph style at +\(offset)")
            XCTAssertEqual(callout.attrs(at: a + offset)[.dwQuoteDepth] as? Int, plain.attrs(at: b + offset)[.dwQuoteDepth] as? Int)
            XCTAssertEqual(callout.attrs(at: a + offset)[.dwQuoteBarColor] as? NSColor, plain.attrs(at: b + offset)[.dwQuoteBarColor] as? NSColor)
        }
        XCTAssertEqual(callout.isHidden(at: callout.index(of: "> body")), plain.isHidden(at: plain.index(of: "> body")), "`> ` hides alike")
    }

    func testSelectionOnTheMarkerLineShowsTheLiteralLineAndTheLabelComesBack() throws {
        let h = EditorHarness(text: "intro\n\n> [!NOTE] My title\n> body text\n\nafter\n")
        let p = palette(h)
        let marker = h.index(of: "[!NOTE]")
        let lineStart = h.index(of: "> [!NOTE]"), lineEnd = h.index(of: "\n> body")
        XCTAssertNotNil(h.attrs(at: marker)[.dwCallout], "precondition: the label shows while the caret is away")
        for caret in [lineStart, marker + 3, lineEnd] {
            h.select(caret)
            XCTAssertNil(h.attrs(at: marker)[.dwCallout], "no label with the caret at \(caret)")
            XCTAssertFalse(h.isHidden(at: marker), "the marker shows")
            XCTAssertFalse(h.isHidden(at: lineStart), "…and the line's `> `")
            XCTAssertEqual(h.color(at: marker), p.marker.nsColor)
            XCTAssertEqual(h.color(at: lineStart), p.marker.nsColor)
            XCTAssertNotNil(h.attrs(at: lineStart)[.dwCalloutBar], "the bar stays in the callout colour")
            XCTAssertTrue(h.font(at: h.index(of: "My title")).isBold, "the title is still styled as a title")
            XCTAssertEqual(h.color(at: h.index(of: "My title")), p.calloutColor(.note).nsColor)
        }
        h.select(marker + 3, 4)
        XCTAssertNil(h.attrs(at: marker)[.dwCallout], "a selection inside counts too")
        h.select(lineEnd + 3)                                  // body line
        XCTAssertNotNil(h.attrs(at: marker)[.dwCallout], "the label returns when the selection leaves the line")
        h.select(lineStart - 1)                                // the blank line above
        XCTAssertNotNil(h.attrs(at: marker)[.dwCallout])
    }

    func testAMarkerLineWithoutATitleKeepsItsHeightAndReservesNoRoom() throws {
        let h = EditorHarness(text: "intro\n\n> [!CAUTION]\n> body\n\nafter\n")
        h.select(0)
        let marker = h.index(of: "[!CAUTION]")
        let mark = try XCTUnwrap(h.attrs(at: marker)[.dwCallout] as? CalloutMark)
        XCTAssertEqual(mark.kind, .caution)
        let body = lineHeight(h, at: h.index(of: "body"))
        XCTAssertGreaterThan(lineHeight(h, at: marker), body * 0.9, "the marker line is not a sliver")
        let width = ("[" as NSString).size(withAttributes: [.font: h.font(at: marker)]).width
        XCTAssertEqual(((h.attrs(at: marker)[.kern] as? NSNumber)?.doubleValue ?? 99) + Double(width), 0, accuracy: 0.001, "nothing follows, so it advances by nothing")
    }

    func testTheKernReservesExactlyTheLabelAndTheGapBeforeATitle() throws {
        let h = EditorHarness(text: "> [!IMPORTANT] Title\n> body\n")
        h.select(h.textView.string.utf16.count)
        let marker = h.index(of: "[!IMPORTANT]")
        let mark = try XCTUnwrap(h.attrs(at: marker)[.dwCallout] as? CalloutMark)
        let width = ("[" as NSString).size(withAttributes: [.font: h.font(at: marker)]).width
        XCTAssertEqual(CGFloat((h.attrs(at: marker)[.kern] as? NSNumber)?.doubleValue ?? 0) + width, mark.reservedWidth, accuracy: 0.001)
        XCTAssertGreaterThan(mark.reservedWidth, mark.labelWidth, "a gap separates the label from the title")
        XCTAssertGreaterThan(mark.labelWidth, mark.nameWidth + mark.iconSide, "icon, gap and name")
    }

    func testEachKindGetsItsOwnMarkAndColour() throws {
        let text = CalloutKind.allCases.map { "> [!\($0.rawValue.uppercased())]\n> a\n" }.joined(separator: "\n")
        let h = EditorHarness(text: text)
        h.select(text.utf16.count)
        var colours: [NSColor] = []
        for kind in CalloutKind.allCases {
            let mark = try XCTUnwrap(h.attrs(at: h.index(of: "[!\(kind.rawValue.uppercased())]"))[.dwCallout] as? CalloutMark, kind.rawValue)
            XCTAssertEqual(mark.kind, kind)
            XCTAssertEqual(mark.name, kind.title)
            colours.append(mark.color)
        }
        XCTAssertEqual(Set(colours.prefix(CalloutKind.github.count).map { $0.hashValue }).count, 5, "GitHub's five are five colours")
        XCTAssertEqual(Set(colours.map { $0.hashValue }).count, 8, "Obsidian's kinds share hues, three have their own (C5)")
    }

    func testPlainQuotesCarryNoCalloutAttributesAtAll() throws {
        let rows = try CalloutFixture.rows().filter { !$0.isCallout }
        for row in rows {
            let h = EditorHarness(text: row.source + "\n")
            h.select(h.textView.string.utf16.count)
            h.storage.enumerateAttributes(in: NSRange(location: 0, length: h.storage.length), options: []) { attrs, range, _ in
                XCTAssertNil(attrs[.dwCallout], "row \(row.id) at \(range)")
                XCTAssertNil(attrs[.dwCalloutBar], "row \(row.id) at \(range)")
            }
        }
    }

    func testEveryCalloutRowOfTheFixtureIsStyledAsOneAndNothingElseIs() throws {
        let h = EditorHarness(text: try CalloutFixture.text(), size: NSSize(width: 900, height: 760))
        h.select(0)
        let analysis = h.coordinator.analysis
        var withMark = 0
        h.storage.enumerateAttribute(.dwCallout, in: NSRange(location: 0, length: h.storage.length), options: []) { value, _, _ in
            if value != nil { withMark += 1 }
        }
        XCTAssertEqual(withMark, analysis.callouts.count, "one label per callout, none for a plain quote")
        XCTAssertEqual(analysis.callouts.count, try CalloutFixture.rows().filter(\.isCallout).count)
        for c in analysis.callouts {
            for line in c.firstLine...c.lastLine where analysis.lines[line].range.length > 0 {
                XCTAssertNotNil(h.attrs(at: analysis.lines[line].range.location)[.dwCalloutBar], "line \(line + 1) of a \(c.kind) callout")
            }
        }
    }

    // MARK: Emoji shortcodes (E3, E4)

    private func emojiHarness(_ text: String) -> EditorHarness {
        let h = EditorHarness(text: text)
        closeWhenDone(h)
        h.select(h.textView.string.utf16.count)
        return h
    }

    private func emojiMark(_ h: EditorHarness, at index: Int) -> EmojiMark? { h.attrs(at: index)[.dwEmoji] as? EmojiMark }

    func testAHiddenShortcodeCarriesItsEmojiOnItsFirstCharacterInTheFontItWouldHave() throws {
        let text = "# Head :tada:\n\nParty :tada: and **bold :rocket:** end\n\nlast\n"
        let h = emojiHarness(text)
        let head = h.index(of: ":tada:\n"), body = h.index(of: ":tada: and"), bold = h.index(of: ":rocket:")
        let cases: [(at: Int, emoji: String, name: String, font: NSFont)] = [
            (head, "🎉", ":tada:", h.font(at: h.index(of: "Head"))),
            (body, "🎉", ":tada:", h.font(at: h.index(of: "Party"))),
            (bold, "🚀", ":rocket:", h.font(at: h.index(of: "bold"))),
        ]
        for c in cases {
            let mark = try XCTUnwrap(emojiMark(h, at: c.at), c.name)
            XCTAssertEqual(mark.emoji, c.emoji)
            XCTAssertEqual(mark.font, c.font, "\(c.name) at \(c.at): the font the shortcode would have if it showed")
            XCTAssertEqual(h.font(at: c.at), c.font, "the mark's character keeps that font, so the line keeps its height")
            XCTAssertEqual(h.color(at: c.at), NSColor.clear, "…but draws nothing itself")
            XCTAssertGreaterThan(mark.width, c.font.pointSize * 0.8, "an emoji is about a square")
            let colon = (":" as NSString).size(withAttributes: [.font: c.font]).width
            XCTAssertEqual(CGFloat((h.attrs(at: c.at)[.kern] as? NSNumber)?.doubleValue ?? 0) + colon, mark.width, accuracy: 0.001,
                           "the first character advances exactly the emoji's width")
            for offset in 1..<c.name.utf16.count {
                XCTAssertTrue(h.isHidden(at: c.at + offset), "\(c.name) character \(offset) is hidden")
                XCTAssertNil(emojiMark(h, at: c.at + offset), "only the first character carries the mark")
            }
        }
        XCTAssertGreaterThan(cases[0].font.pointSize, cases[1].font.pointSize, "precondition: the heading's emoji is larger")
        XCTAssertTrue(cases[2].font.isBold)
        XCTAssertEqual(h.textView.string, text, "nothing is deleted")
        XCTAssertNil(emojiMark(h, at: h.index(of: "Party")))
    }

    func testASelectionTouchingTheShortcodeShowsItsTextAndLeavingBringsTheEmojiBack() {
        let h = emojiHarness("Party :tada: end\n\nlast\n")
        let at = h.index(of: ":tada:"), end = at + ":tada:".utf16.count
        XCTAssertNotNil(emojiMark(h, at: at), "precondition: the emoji shows while the caret is away")
        for (loc, len) in [(at, 0), (at + 3, 0), (end, 0), (0, at + 1), (at + 2, 2), (end, 3)] {
            h.select(loc, len)
            XCTAssertNil(emojiMark(h, at: at), "no emoji with the selection at \(loc)+\(len)")
            for offset in 0..<(end - at) { XCTAssertFalse(h.isHidden(at: at + offset), "the literal shortcode shows (\(loc)+\(len), +\(offset))") }
            XCTAssertEqual(h.color(at: at), palette(h).marker.nsColor, "in the marker colour")
        }
        for (loc, len) in [(at - 1, 0), (0, at - 1), (end + 1, 0)] {
            h.select(loc, len)
            XCTAssertNotNil(emojiMark(h, at: at), "the emoji is back with the selection at \(loc)+\(len)")
        }
    }

    func testNoEmojiInATableShownAsSourceNorForAShortcodeThatIsNotOne() {
        let h = emojiHarness("> | a | b |\n> | --- | --- |\n> | :tada: | x |\n\n`:tada:` and 10:30:45 and :nope:\n\nlast\n")
        var marks = 0
        h.storage.enumerateAttribute(.dwEmoji, in: NSRange(location: 0, length: h.storage.length), options: []) { v, _, _ in if v != nil { marks += 1 } }
        XCTAssertEqual(marks, 0, "a quoted table shows its markers, and the rest are not shortcodes")
        XCTAssertFalse(h.isHidden(at: h.index(of: ":tada: |")), "the literal shows in the source table")
    }

    // MARK: Definition lists (D3)

    private let definitionText = "intro\n\nApple\nPear\n: A fruit that is long enough to wrap across the column of the editor at least once, and then some more words\n  that is red\n: A company\n\nlast\n"

    func testTermsAreBoldAndDefinitionsHangOneIndentInWrappedAndContinuedLinesToo() throws {
        let h = emojiHarness(definitionText)
        let size = h.coordinator.styler.typography.size
        let indent = h.coordinator.styler.definitionIndent(size)
        XCTAssertEqual(indent, (1.6 * size).rounded())
        for word in ["Apple", "Pear"] {
            XCTAssertTrue(h.font(at: h.index(of: word)).isBold, "\(word) is a term")
            XCTAssertEqual(h.paragraph(at: h.index(of: word)).headIndent, 0)
        }
        XCTAssertFalse(h.font(at: h.index(of: "intro")).isBold)
        for word in ["A fruit", "that is red", "A company"] {
            let p = h.paragraph(at: h.index(of: word))
            XCTAssertEqual(p.firstLineHeadIndent, indent, "\(word): the first line hangs one indent in")
            XCTAssertEqual(p.headIndent, indent, "\(word): wrapped lines too")
            XCTAssertFalse(h.font(at: h.index(of: word)).isBold, word)
        }
        XCTAssertEqual(h.paragraph(at: h.index(of: "last")).headIndent, 0)
        // The wrapped line really starts at the indent.
        let layout = h.textView.layoutManager!
        layout.ensureLayout(for: h.textView.textContainer!)
        let def = NSRange(location: h.index(of: "A fruit"), length: h.index(of: "\n  that") - h.index(of: "A fruit"))
        var starts: [CGFloat] = []
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(forCharacterRange: def, actualCharacterRange: nil)) { _, used, _, _, _ in starts.append(used.minX) }
        XCTAssertGreaterThan(starts.count, 1, "precondition: the definition wraps")
        let base = layout.lineFragmentUsedRect(forGlyphAt: layout.glyphIndexForCharacter(at: h.index(of: "intro")), effectiveRange: nil).minX
        for x in starts { XCTAssertEqual(x - base, indent, accuracy: 1, "every line of the definition starts one indent in (\(starts))") }
    }

    func testTheMarkerHidesOffItsLineAndShowsInTheMarkerColourOnIt() {
        let h = emojiHarness(definitionText)
        let first = h.index(of: ": A fruit"), second = h.index(of: ": A company")
        for at in [first, first + 1, second, second + 1] { XCTAssertTrue(h.isHidden(at: at), "the `: ` hides while the caret is away (\(at))") }
        h.select(h.index(of: "fruit"))
        XCTAssertFalse(h.isHidden(at: first))
        XCTAssertEqual(h.color(at: first), palette(h).marker.nsColor, "the marker shows in the marker colour")
        XCTAssertTrue(h.isHidden(at: second), "the other definition's marker stays hidden")
        XCTAssertEqual(h.paragraph(at: first).firstLineHeadIndent, h.coordinator.styler.definitionIndent(h.coordinator.styler.typography.size),
                       "the indent stays while the marker shows")
    }

    func testMovingTheCaretOntoADefinitionRestylesOnlyThatLine() {
        let h = emojiHarness(definitionText)
        let text = h.textView.string as NSString
        let line = text.paragraphRange(for: NSRange(location: h.index(of: ": A company"), length: 0))
        let edits = h.recordEdits { h.select(h.index(of: "company")) }
        XCTAssertFalse(edits.isEmpty, "precondition: the marker shows")
        for edit in edits {
            XCTAssertTrue(edit.location >= line.location && NSMaxRange(edit) <= NSMaxRange(line),
                          "moving onto the definition edited \(edit) outside its line \(line); all edits \(edits)")
        }
    }

    func testNoDefinitionLookInTheSourceViewOrOnAFoldedLine() throws {
        let h = emojiHarness("# Head\n\n" + definitionText + "\n# Next\n")
        h.coordinator.setSourceMode(true)
        XCTAssertFalse(h.font(at: h.index(of: "Apple")).isBold, "the source view is plain")
        XCTAssertEqual(h.paragraph(at: h.index(of: "A fruit")).headIndent, 0)
        XCTAssertFalse(h.isHidden(at: h.index(of: ": A fruit")))
        h.coordinator.setSourceMode(false)
        let region = try XCTUnwrap(h.coordinator.analysis.foldRegions.first { $0.headerLines.lowerBound == 0 })
        h.coordinator.setFoldState(FoldState().toggled(region))
        XCTAssertEqual(h.paragraph(at: h.index(of: "A fruit")).headIndent, 0, "a folded line keeps no definition indent")
        XCTAssertTrue(h.isHidden(at: h.index(of: "Apple")))
    }
}

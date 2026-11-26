import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// Inline formulas in the real editor (plan step 4, D5): the source hides and the typeset formula is drawn in its place, with exactly
/// its width reserved; a tall formula grows its line, a wide one is scaled to the column; the text storage keeps the source (R9–R13).
/// The math cases of `StylerTests`, `DrawingTests`, `TypingStabilityTests`, `SourceViewTests` and `FoldTests` are the extensions at the
/// end of this file, so the shared test files stay untouched.
@MainActor
final class MathEditorTests: XCTestCase {
    /// A 40-character formula (M7: without the hidden-rest term the kern drifts about 0.05 pt per character).
    static let fortyCharacters = "$a+b+c+d+e+f+g+h+i+j+k+l+m+n+o+p+q+r+s+t$"
    /// Display style on a line: limits above and below the sum and a full-size fraction, much taller than a line of body text.
    static let tall = "$$\\sum_{i=1}^{n} \\frac{x_i^2}{y_i}$$"

    func testTheTextAfterAFormulaStartsExactlyItsWidthLater() throws {
        XCTAssertEqual(Self.fortyCharacters.utf16.count, 41)
        let h = MathProbe.harness("pre \(Self.fortyCharacters) post\n")
        let f = h.index(of: "$a+")
        let mark = try MathProbe.mark(h, at: f)
        let lm = MathProbe.lm(h)
        lm.ensureLayout(for: h.textView.textContainer!)
        let x0 = lm.location(forGlyphAt: lm.glyphIndexForCharacter(at: f)).x
        let x1 = lm.location(forGlyphAt: lm.glyphIndexForCharacter(at: f + Self.fortyCharacters.utf16.count)).x
        XCTAssertGreaterThan(mark.width, 60)
        XCTAssertEqual(x1 - x0, mark.width, accuracy: 0.5, "the character after the formula starts one formula width later")
        let rect = try MathProbe.mathRect(h, at: f)
        XCTAssertEqual(rect.minX - h.textView.textContainerOrigin.x, x0 + lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: f), effectiveRange: nil).minX,
                       accuracy: 0.01)
    }

    func testATallFormulaGrowsItsLineAndTheLineShrinksBackOnReveal() throws {
        let h = MathProbe.harness("plain line\n\nBefore \(Self.tall) after.\n\nend\n")
        let f = h.index(of: "$$")
        let plain = MathProbe.fragment(h, at: 0).height
        let grown = MathProbe.fragment(h, at: f)
        let rect = try MathProbe.mathRect(h, at: f)
        XCTAssertGreaterThan(rect.height, plain, "precondition: the formula is taller than a line of text")
        XCTAssertGreaterThan(grown.height, plain + 4, "the line grows")
        XCTAssertGreaterThanOrEqual(rect.minY, grown.minY - 0.5, "the formula stays inside its line, above")
        XCTAssertLessThanOrEqual(rect.maxY, grown.maxY + 0.5, "and below")
        h.select(f + 3)
        XCTAssertNil(h.attrs(at: f)[.dwMath], "revealed: no mark")
        XCTAssertEqual(MathProbe.fragment(h, at: f).height, plain, accuracy: 1, "revealed, the line is a line of text again")
        h.select(0)
        XCTAssertEqual(MathProbe.fragment(h, at: f).height, grown.height, accuracy: 0.5, "and grows again when the caret leaves")
    }

    /// R11 (review A5): in a paragraph that wraps, a tall formula that starts its second visual line grows that line fragment only;
    /// the first and the last line of the paragraph keep the height of a line of text.
    func testATallFormulaOnTheSecondLineOfAWrappedParagraphGrowsOnlyThatLine() throws {
        let tail = " and then the rest of the paragraph goes on long enough to need a third line of its own, " +
            "with plenty of ordinary words after the formula."
        var found: (EditorHarness, Int)?
        for n in stride(from: 6, through: 60, by: 1) {
            let text = "plain\n\n" + Array(repeating: "words", count: n).joined(separator: " ") + " " + Self.tall + tail + "\n"
            let h = MathProbe.harness(text)
            let f = h.index(of: "$$")
            let lm = MathProbe.lm(h)
            let glyph = lm.glyphIndexForCharacter(at: f)
            var fragmentRange = NSRange()
            _ = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &fragmentRange)
            let paragraphStart = lm.glyphIndexForCharacter(at: h.index(of: "words"))
            if fragmentRange.location == glyph, glyph > paragraphStart { found = (h, f); break }
        }
        let (h, f) = try XCTUnwrap(found, "no filler length puts the formula at the start of the second line")
        let plain = MathProbe.fragment(h, at: 0).height
        let first = MathProbe.fragment(h, at: h.index(of: "words"))
        let second = MathProbe.fragment(h, at: f)
        let third = MathProbe.fragment(h, at: h.index(of: "ordinary"))
        XCTAssertLessThan(first.maxY, second.minY + 0.5, "precondition: the formula is on the second line")
        XCTAssertLessThan(second.maxY, third.minY + 0.5, "precondition: the paragraph has a later line")
        XCTAssertEqual(first.height, plain, accuracy: 1, "the first line is not grown")
        XCTAssertGreaterThan(second.height, plain + 4, "the formula's line grows")
        XCTAssertEqual(third.height, plain, accuracy: 1, "the last line is not grown")
        let rect = try MathProbe.mathRect(h, at: f)
        XCTAssertGreaterThanOrEqual(rect.minY, second.minY - 0.5)
        XCTAssertLessThanOrEqual(rect.maxY, second.maxY + 0.5)
    }

    /// R18 (review A5): a change of body size or font restyles every formula (a new size in its mark, a new kern for the new font)
    /// and the formula is drawn again at the new size.
    func testChangingTheBodyFontRestylesAndRepaintsFormulas() throws {
        let h = MathProbe.harness("a $x^2+y^2$ b\n\nend\n")
        let f = h.index(of: "$x^2")
        let before = try MathProbe.mark(h, at: f)
        let kern0 = try XCTUnwrap(h.attrs(at: f)[.kern] as? CGFloat)
        let rect0 = try MathProbe.mathRect(h, at: f)

        h.coordinator.update(text: h.textView.string, settings: EditorSettings(font: .avenirNext, size: 24, lineHeight: 1.45, width: 720))
        let bigger = try MathProbe.mark(h, at: f)
        XCTAssertEqual(bigger.size, 24)
        XCTAssertGreaterThan(bigger.width, before.width * 1.3, "typeset at the new size")
        let rect1 = try MathProbe.mathRect(h, at: f)
        XCTAssertGreaterThan(rect1.height, rect0.height * 1.3)
        XCTAssertNotEqual(try XCTUnwrap(h.attrs(at: f)[.kern] as? CGFloat), kern0, accuracy: 0.01)
        let rep = MathProbe.render(h)
        XCTAssertGreaterThan(MathProbe.ink(rep, in: rect1, h, page: MathProbe.page(rep, h, y: rect1.midY)).count, 20, "drawn at the new size")

        let kern1 = try XCTUnwrap(h.attrs(at: f)[.kern] as? CGFloat)
        h.coordinator.update(text: h.textView.string, settings: EditorSettings(font: .newYork, size: 24, lineHeight: 1.45, width: 720))
        XCTAssertNotEqual((h.attrs(at: f)[.font] as? NSFont)?.familyName, "Avenir Next", "the first character keeps the new body font")
        XCTAssertNotEqual(try XCTUnwrap(h.attrs(at: f)[.kern] as? CGFloat), kern1, accuracy: 0.001, "so its kern is measured again")
        XCTAssertEqual(try MathProbe.mark(h, at: f).width, bigger.width, accuracy: 0.01, "the math font does not follow the body font")
        let x0 = MathProbe.lm(h).location(forGlyphAt: MathProbe.lm(h).glyphIndexForCharacter(at: f)).x
        let x1 = MathProbe.lm(h).location(forGlyphAt: MathProbe.lm(h).glyphIndexForCharacter(at: f + 9)).x
        XCTAssertEqual(x1 - x0, bigger.width, accuracy: 0.5, "the formula still advances exactly its width")
    }

    func testAFormulaWiderThanTheColumnIsScaledToItAndFollowsANarrowerColumn() async throws {
        let wide = "$" + String(repeating: "x+", count: 200) + "x$"
        let h = MathProbe.harness("start\n\n\(wide)\n\nend\n")
        h.pinColumnWidth()
        let f = h.index(of: "$x+")
        func column() -> (minX: CGFloat, maxX: CGFloat) {
            let o = h.textView.textContainerOrigin.x
            return (o, o + h.coordinator.mathColumnWidth)
        }
        let mark = try MathProbe.mark(h, at: f)
        XCTAssertLessThan(mark.scale, 1, "scaled down")
        var rect = try MathProbe.mathRect(h, at: f)
        XCTAssertGreaterThanOrEqual(rect.minX, column().minX - 0.5)
        XCTAssertLessThanOrEqual(rect.maxX, column().maxX + 0.5, "never outside the column")
        XCTAssertGreaterThan(rect.width, column().maxX - column().minX - 2, "and as wide as it")

        var frame = h.window.frame
        frame.size.width -= 260
        h.window.setFrame(frame, display: true)
        h.scroll.layoutSubtreeIfNeeded()
        XCTAssertLessThan(h.coordinator.mathColumnWidth, 700, "precondition: the column narrowed\n\(h.geometryReport())")
        _ = await waitUntil { !h.coordinator.mathColumnCheckScheduled }      // (the restyle runs on the next turn, review A1)
        rect = try MathProbe.mathRect(h, at: f)
        XCTAssertLessThanOrEqual(rect.maxX, column().maxX + 0.5, "after the column narrows too\n\(h.geometryReport())")
        XCTAssertLessThan(try MathProbe.mark(h, at: f).scale, mark.scale)
    }

    /// Review A1: a width change restyles the formulas on the next turn of the run loop, never inside `setFrameSize` (which can run
    /// while the layout manager lays out: a legacy scroller appearing as the text grows past the window), and the wide formula then
    /// follows the column both ways. (Driven by `setFrameSize` itself: whether a legacy scroller appears is not reliable on this Mac,
    /// see the baseline failure of `TableLayoutTests.testGridFollowsTheColumnWhenTheScrollerComesAndGoes`.)
    func testAWideFormulaFollowsTheColumnWhenTheFrameNarrowsAndWidens() async throws {
        let wide = "$" + String(repeating: "x+", count: 200) + "x$"
        let h = EditorHarness(text: "start\n\n\(wide)\n\nend\n", size: NSSize(width: 900, height: 760))
        h.select(0)
        let f = h.index(of: "$x+")
        func settle() async { _ = await waitUntil { !h.coordinator.mathColumnCheckScheduled } }
        func assertInsideTheColumn(_ context: String, file: StaticString = #filePath, line: UInt = #line) throws {
            let rect = try MathProbe.mathRect(h, at: f, file: file, line: line)
            let o = h.textView.textContainerOrigin.x
            XCTAssertGreaterThanOrEqual(rect.minX, o - 0.5, "\(context)\n\(h.geometryReport())", file: file, line: line)
            XCTAssertLessThanOrEqual(rect.maxX, o + h.coordinator.mathColumnWidth + 0.5, "\(context)\n\(h.geometryReport())",
                                     file: file, line: line)
            XCTAssertLessThanOrEqual(rect.maxX, h.textView.bounds.width - h.textView.textContainerInset.width + 0.5, context,
                                     file: file, line: line)
        }
        await settle()
        try assertInsideTheColumn("before the width change")

        // The width change itself writes nothing: before the fix, `setFrameSize` restyled the formula on the spot, which it may be
        // asked to do while the layout manager is laying out.
        let size = h.textView.frame.size
        let wideScale = try MathProbe.mark(h, at: f).scale
        let during = h.recordEdits { h.textView.setFrameSize(NSSize(width: size.width - 320, height: size.height)) }
        XCTAssertEqual(during, [], "setFrameSize wrote the storage")
        XCTAssertTrue(h.coordinator.mathColumnCheckScheduled, "the restyle waits for the next turn of the run loop")
        await settle()
        try assertInsideTheColumn("after a narrower frame")
        let narrowScale = try MathProbe.mark(h, at: f).scale
        XCTAssertLessThan(narrowScale, wideScale, "the narrower column holds a smaller formula")

        // And back: the column widens and the formula grows back to it.
        h.textView.setFrameSize(size)
        await settle()
        try assertInsideTheColumn("after the frame widened again")
        XCTAssertEqual(try MathProbe.mark(h, at: f).scale, wideScale, accuracy: 0.001)
    }

    func testFormulasInAListItemAndInAQuoteAreDrawnAfterTheirIndent() throws {
        let h = MathProbe.harness("- item $x^2$ here\n\n> quote $y_1$ there\n\nend\n")
        for needle in ["$x^2$", "$y_1$"] {
            let f = h.index(of: needle)
            XCTAssertTrue(h.isHidden(at: f + 1), needle)
            let rect = try MathProbe.mathRect(h, at: f)
            let word = MathProbe.lm(h).boundingRect(forGlyphRange: NSRange(location: f - 2, length: 1), in: h.textView.textContainer!)
            XCTAssertGreaterThan(rect.minX - h.textView.textContainerOrigin.x, word.maxX, "\(needle) sits after the word before it")
        }
    }

    /// R13: the storage holds the source; a covering selection reveals it, copying copies it, undo brings the formula back.
    func testTheTextStorageKeepsTheSourceForCopyFindAndUndo() throws {
        let text = "Euler: $e^{i\\pi}+1=0$ is neat.\n\nmore\n"
        let h = MathProbe.harness(text)
        XCTAssertEqual(h.textView.string, text)
        let f = h.index(of: "$e^")
        XCTAssertNotNil(h.attrs(at: f)[.dwMath])
        XCTAssertEqual((h.textView.string as NSString).range(of: "e^{i\\pi}").location, f + 1, "find sees the source")

        h.select(0, (text as NSString).length)
        XCTAssertNil(h.attrs(at: f)[.dwMath], "a covering selection reveals the formula")
        XCTAssertFalse(h.isHidden(at: f + 1))
        let pb = NSPasteboard(name: NSPasteboard.Name("dw-math-copy-\(UUID().uuidString)"))
        addTeardownBlock { pb.releaseGlobally() }
        pb.clearContents()
        XCTAssertTrue(h.textView.writeSelection(to: pb, types: h.textView.writablePasteboardTypes))
        XCTAssertEqual(pb.string(forType: .string), text, "copying copies the source")

        h.select(h.index(of: "more") + 4)
        h.type("!")
        XCTAssertEqual(h.textView.string, text.replacingOccurrences(of: "more", with: "more!"))
        h.textView.undoManager?.undo()
        XCTAssertEqual(h.textView.string, text)
        h.select(h.index(of: "more"))
        XCTAssertNotNil(h.attrs(at: f)[.dwMath], "the formula is drawn again after undo")
    }

    /// Nothing that cannot be typeset is ever hidden (the error look itself is step 6).
    func testAFormulaThatCannotBeTypesetStaysVisibleSource() {
        let h = MathProbe.harness("bad $\\frac{1}{$ and ${}$ here, good $x$\n\nend\n")
        for needle in ["$\\frac", "${}$"] {
            let f = h.index(of: needle)
            XCTAssertNil(h.attrs(at: f)[.dwMath], needle)
            XCTAssertFalse(h.isHidden(at: f), needle)
            XCTAssertFalse(h.isHidden(at: f + 1), needle)
            XCTAssertTrue(h.font(at: f + 1).isFixedPitch, "\(needle) styles as revealed source")
        }
        XCTAssertNotNil(h.attrs(at: h.index(of: "$x$"))[.dwMath])
    }

    /// R17, D7: a formula that cannot be typeset keeps its source on show, with a dotted underline in the theme's warning colour, and its
    /// note is the tooltip (the `.toolTip` attribute, and the text view's tooltip delegate); fixing the source brings the formula back.
    func testAFormulaThatCannotBeTypesetIsUnderlinedAndExplainsItself() throws {
        let h = MathProbe.harness("bad $\\frac{1}{$ and $\\foo$ here, ${}$ empty, good $x$\n\nend\n")
        let warning = h.coordinator.styler.palette.calloutColor(.warning).nsColor
        let dotted = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
        func check(_ needle: String, _ note: String, _ what: String) throws {
            let f = try XCTUnwrap(h.coordinator.analysis.math.first { h.textView.string.utf16.count > $0.range.location
                && (h.textView.string as NSString).substring(with: $0.range).hasPrefix(needle) }, needle)
            for i in f.range.location..<NSMaxRange(f.range) {
                XCTAssertEqual(h.attrs(at: i)[.underlineStyle] as? Int, dotted, "\(what) \(needle) character \(i - f.range.location)")
                XCTAssertEqual(h.attrs(at: i)[.underlineColor] as? NSColor, warning, "\(what) \(needle)")
                XCTAssertEqual(h.attrs(at: i)[.toolTip] as? String, note, "\(what) \(needle)")
                XCTAssertFalse(h.isHidden(at: i), "\(what) \(needle): nothing is hidden")
            }
            XCTAssertNil(h.attrs(at: f.range.location)[.dwMath], "\(what) \(needle): nothing is drawn")
            XCTAssertEqual(h.coordinator.textView(h.textView, willDisplayToolTip: "other", forCharacterAt: f.range.location + 2), note,
                           "\(what) \(needle): the tooltip delegate gives the note")
            XCTAssertEqual(h.coordinator.mathErrorNote(at: f.range.location), note)
        }
        try check("$\\frac", "Missing closing brace.", "caret elsewhere")
        try check("$\\foo", "Unknown command \\foo.", "caret elsewhere")
        h.select(h.index(of: "foo") + 1)
        try check("$\\foo", "Unknown command \\foo.", "caret inside")
        h.select(h.storage.length)

        for needle in ["${}$", "$x$", "good"] {
            let i = h.index(of: needle)
            XCTAssertNil(h.attrs(at: i)[.underlineStyle], "\(needle) is not an error")
            XCTAssertNil(h.attrs(at: i)[.toolTip], needle)
            XCTAssertEqual(h.coordinator.textView(h.textView, willDisplayToolTip: "other", forCharacterAt: i), "other", needle)
        }

        h.coordinator.setSourceMode(true)
        XCTAssertNil(h.attrs(at: h.index(of: "$\\foo"))[.underlineStyle], "the source view shows plain text")
        XCTAssertNil(h.coordinator.mathErrorNote(at: h.index(of: "$\\foo")))
        h.coordinator.setSourceMode(false)

        // Fixing the source: `\foo` becomes `\alpha`.
        let foo = (h.textView.string as NSString).range(of: "foo")
        h.select(foo.location, foo.length)
        h.type("alpha")
        h.select(h.storage.length)
        let fixed = h.index(of: "$\\alpha$")
        XCTAssertNotNil(h.attrs(at: fixed)[.dwMath], "the formula is drawn again")
        XCTAssertNil(h.attrs(at: fixed)[.underlineStyle])
        XCTAssertNil(h.attrs(at: fixed + 2)[.toolTip])
    }

    /// D2: a formula in a table's source is always shown as source (the grid's own cells show source too).
    func testAFormulaOnATableLineIsAlwaysRevealed() {
        let h = MathProbe.harness("> | a | b |\n> | - | - |\n> | $x^2$ | 2 |\n\nend\n")
        let f = h.index(of: "$x^2$")
        XCTAssertEqual(h.coordinator.analysis.lines[2].kind, .tableRow, "precondition: a quoted table is shown as source")
        XCTAssertNil(h.attrs(at: f)[.dwMath])
        XCTAssertFalse(h.isHidden(at: f))
    }

    func testEachFormulaIsTypesetOnceAndReused() {
        let h = MathProbe.harness("a $x$ b $y$ c $x$\n\n# T $x$\n")
        let cache = h.coordinator.styler.mathCache
        XCTAssertEqual(cache.typesetCount, 3, "x and y at body size, x at the heading's size")
        h.coordinator.restyleAll()
        h.coordinator.reanalyze()
        XCTAssertEqual(cache.typesetCount, 3, "a restyle typesets nothing new")
    }

    /// Review A4: one source drawn in two colours (in a link and outside one) gets a layout per colour, so drawing never recolours a
    /// shared layout back and forth (each recolouring rebuilds the display's lines): after the first draw of each, repainting
    /// typesets nothing and changes no layout's colour.
    func testAFormulaDrawnInTwoColoursNeverRecoloursASharedLayout() throws {
        let h = MathProbe.harness("Plain $x^2$ and a link [$x^2$](https://e.com) here.\n\nend\n")
        let ns = NSString(string: h.textView.string)
        let a = ns.range(of: "$x^2$").location, b = ns.range(of: "$x^2$", options: .backwards).location
        let plain = try MathProbe.mark(h, at: a), linked = try MathProbe.mark(h, at: b)
        XCTAssertFalse(plain.color.isEqual(linked.color), "precondition: two colours")
        XCTAssertFalse(plain.layout === linked.layout, "a layout per colour")
        let cache = h.coordinator.styler.mathCache
        _ = MathProbe.render(h)
        let typesets = cache.typesetCount
        let changes = plain.layout.colourChanges + linked.layout.colourChanges
        XCTAssertLessThanOrEqual(changes, 2, "each layout is coloured once, on its first draw")
        for _ in 0..<3 {
            h.textView.setNeedsDisplay(h.textView.bounds)
            _ = MathProbe.render(h)
        }
        XCTAssertEqual(cache.typesetCount, typesets, "repainting typesets nothing")
        XCTAssertEqual(plain.layout.colourChanges + linked.layout.colourChanges, changes, "and recolours nothing")
        h.coordinator.restyleAll()
        _ = MathProbe.render(h)
        XCTAssertEqual(cache.typesetCount, typesets, "a full restyle typesets nothing either")
    }

    /// Review A2: a formula on a line that holds right-to-left text is not hidden (its mark would be drawn from the glyph's left edge,
    /// over the text beside it in a right-to-left run): it stays visible source with no mark, and with no error underline, since it is
    /// not broken. A formula on the next, left-to-right line is drawn as usual.
    func testAFormulaOnALineWithRightToLeftTextStaysSource() throws {
        let h = MathProbe.harness("مرحبا $x^2$ بالعالم\n\nשלום $y_1$ עולם\n\nplain $z^2$ text\n")
        for source in ["$x^2$", "$y_1$"] {
            let f = h.index(of: source)
            XCTAssertNil(h.attrs(at: f)[.dwMath], source)
            XCTAssertFalse(h.isHidden(at: f), source)
            XCTAssertFalse(h.isHidden(at: f + 1), source)
            XCTAssertNil(h.attrs(at: f)[.underlineStyle], "not an error: \(source)")
            XCTAssertNil(MathProbe.lm(h).mathRect(forCharacterAt: f), source)
        }
        XCTAssertNotNil(h.attrs(at: h.index(of: "$z^2$"))[.dwMath], "the left-to-right line is drawn as usual")
        XCTAssertTrue(MarkdownStyler.holdsRightToLeft(NSString(string: "a \u{05D0} b"), NSRange(location: 0, length: 5)))
        XCTAssertTrue(MarkdownStyler.holdsRightToLeft(NSString(string: "a \u{200F}b"), NSRange(location: 0, length: 4)), "a right-to-left mark")
        XCTAssertTrue(MarkdownStyler.holdsRightToLeft(NSString(string: "\u{10900}"), NSRange(location: 0, length: 2)), "Phoenician")
        XCTAssertFalse(MarkdownStyler.holdsRightToLeft(NSString(string: "中文 é 😀 $x$"), NSRange(location: 0, length: 11)))
    }

    func testTheCacheDropsWhatTheLastFullRestyleDidNotUse() {
        let cache = MathCache()
        cache.beginPass()
        for i in 0..<(MathCache.slack + 10) { _ = cache.layout("x_{\(i)}", display: false, size: 17) }
        cache.endPass(formulas: 0)
        XCTAssertEqual(cache.count, MathCache.slack + 10, "everything was used")
        cache.beginPass()
        _ = cache.layout("x_{1}", display: false, size: 17)
        cache.endPass(formulas: 1)
        XCTAssertEqual(cache.count, 1, "over 2 × 1 + slack: only what this pass used is kept")
    }

    func testLineGrowthAddsOnlyTheShortfall() {
        var fragment = NSRect(x: 0, y: 100, width: 500, height: 30)
        var used = NSRect(x: 0, y: 100, width: 300, height: 25)
        var baseline: CGFloat = 20                 // 20 above, 5 below in the used rect; 5 of paragraph spacing under it
        XCTAssertFalse(MathLineGrowth.grow(fragment: &fragment, used: &used, baselineOffset: &baseline, ascent: 18, descent: 4))
        XCTAssertTrue(MathLineGrowth.grow(fragment: &fragment, used: &used, baselineOffset: &baseline, ascent: 26, descent: 9))
        XCTAssertEqual(baseline, 26)
        XCTAssertEqual(used.height, 35)
        XCTAssertEqual(fragment.height, 40, "the spacing under the used rect is kept")
        XCTAssertEqual(used.minY, 100)
    }

    /// Merge with syntax highlighting: a top-level `math` fence gets no token colour, collapsed or with its source shown; a `math`
    /// fence in a quote is a plain code block; a `swift` fence holding `$x$` and `$$` lines is coloured and holds no formula.
    func testMathFencesAreNeverHighlightedAndHighlightedCodeHoldsNoFormula() throws {
        let text = "Intro\n\n```math\nx = \\frac{1}{2}\n```\n\n> ```math\n> if (x) return 1;\n> ```\n\n" +
            "```swift\nlet a = \"$x$\" // $y$\n$$\nfunc f() {}\n$$\n```\n"
        let h = MathProbe.harness(text)
        let analysis = h.coordinator.analysis
        XCTAssertEqual(analysis.math.map(\.kind), [.block(fenced: true)], "the top-level fence is the only formula")
        let highlights = h.coordinator.styler.highlighting.highlights
        let tokenColours = TokenKind.allCases.map { h.coordinator.styler.palette.tokens[$0].nsColor }
        func lines(of needle: String) -> ClosedRange<Int> {
            let i = h.index(of: needle)
            return analysis.lineIndex(at: i)...analysis.lineIndex(at: i)
        }
        func assertPlain(_ needle: String, _ label: String) {
            XCTAssertTrue(highlights[line: lines(of: needle).lowerBound].isEmpty, "\(label): no tokens")
            let i = h.index(of: needle)
            for k in i..<(i + needle.utf16.count) {
                let colour = h.attrs(at: k)[.foregroundColor] as? NSColor
                XCTAssertFalse(tokenColours.contains { colour?.isEqual($0) == true }, "\(label): offset \(k) has a token colour")
            }
        }
        assertPlain("x = \\frac", "collapsed math fence")
        assertPlain("if (x) return 1;", "quoted math fence")
        h.select(h.index(of: "\\frac") + 2)
        XCTAssertNil(h.attrs(at: h.index(of: "\\frac"))[.dwMath])
        assertPlain("x = \\frac", "math fence with its source shown")

        let swiftLine = analysis.lineIndex(at: h.index(of: "let a"))
        XCTAssertFalse(highlights[line: swiftLine].isEmpty, "the swift fence is coloured")
        XCTAssertFalse(highlights[line: analysis.lineIndex(at: h.index(of: "func f"))].isEmpty)
        let swiftRange = NSRange(location: h.index(of: "```swift"), length: h.storage.length - h.index(of: "```swift"))
        h.storage.enumerateAttribute(.dwMath, in: swiftRange) { value, range, _ in
            XCTAssertNil(value, "no formula drawn in code at \(range)")
        }
    }

    // MARK: Cost

    /// A document of `paragraphs` paragraphs, every other one holding an inline formula (40 distinct sources) and a display block
    /// after every sixteenth; `plain` writes every `$` as `D`, so the same text holds no math at all.
    static func formulaHeavyDocument(paragraphs: Int = 1_000, plain: Bool = false) -> String {
        let sources = (0..<40).map { "x_{\($0)}^2 + \\frac{a}{b_\($0)}" }
        let filler = "lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor incididunt ut labore et dolore magna aliqua"
        var out = "# Formulas\n\n"
        for i in 0..<paragraphs {
            if i % 2 == 0 { out += "Plain paragraph \(i) no formulas here, \(filler) \(filler)\n\n" }
            else { out += "Paragraph \(i) \(filler) $\(sources[i % 40])$ and more text.\n\n" }
            if i % 16 == 15 { out += "$$\n\\int_0^{\(i)} e^{-x^2}\\,dx\n$$\n\n" }
        }
        return plain ? out.replacingOccurrences(of: "$", with: "D") : out
    }

    /// A keystroke in a paragraph without a formula must not pay for the formulas elsewhere: it is timed in a document with 500
    /// inline formulas and 62 display blocks against the same keystroke in the same text with every `$` written as `D` (no math,
    /// the same lines, spans and layout work), in this thread's CPU time. What is left is the second parse of the mask-and-reparse
    /// (about a quarter of the analysis) and the formulas' own lines; a restyle that made every line pay for every block (building
    /// `previewBlocks` once per line in `collapsibleExtent`) measured about 2.4.
    func testAKeystrokeOutsideAFormulaCostsLittleMoreThanInTheSameTextWithoutMath() {
        let math = EditorHarness(text: Self.formulaHeavyDocument()), plain = EditorHarness(text: Self.formulaHeavyDocument(plain: true))
        XCTAssertEqual(math.storage.length, plain.storage.length)
        XCTAssertGreaterThan(math.coordinator.analysis.math.count, 500, "precondition: the formulas are found")
        XCTAssertTrue(plain.coordinator.analysis.math.isEmpty, "precondition: the baseline has no math")
        for h in [math, plain] {
            h.placeCaret(at: h.index(of: "Plain paragraph 500 ") + 6)
            h.type("a")                                                // (one-off set-up on neither side)
        }
        var withMath: [Double] = [], without: [Double] = []
        for _ in 0..<5 {
            withMath.append(cpuSeconds { math.type("a") }.seconds)
            without.append(cpuSeconds { plain.type("a") }.seconds)
        }
        let a = withMath.sorted()[2], b = without.sorted()[2]
        let timing = String(format: "keystroke with %d formulas=%.4fs without=%.4fs ratio=%.3f",
                            math.coordinator.analysis.math.count, a, b, a / max(b, 0.0001))
        print("TIMING: \(timing)")
        XCTAssertLessThanOrEqual(a, b * 1.7, "a keystroke outside a formula should not pay for the formulas: \(timing)")
    }

}

/// What the math tests share.
@MainActor
enum MathProbe {
    static func harness(_ text: String, dark: Bool = false, caretAtEnd: Bool = true) -> EditorHarness {
        let h = EditorHarness(text: text, dark: dark)
        if caretAtEnd { h.select(h.storage.length) }
        h.textView.layoutManager?.ensureLayout(for: h.textView.textContainer!)
        return h
    }

    static func lm(_ h: EditorHarness) -> DWLayoutManager { h.textView.layoutManager as! DWLayoutManager }

    static func mark(_ h: EditorHarness, at i: Int, file: StaticString = #filePath, line: UInt = #line) throws -> MathMark {
        try XCTUnwrap(h.attrs(at: i)[.dwMath] as? MathMark, "no formula drawn at \(i)", file: file, line: line)
    }

    /// The formula's box, in view coordinates.
    static func mathRect(_ h: EditorHarness, at i: Int, file: StaticString = #filePath, line: UInt = #line) throws -> NSRect {
        lm(h).ensureLayout(for: h.textView.textContainer!)
        let o = h.textView.textContainerOrigin
        return try XCTUnwrap(lm(h).mathRect(forCharacterAt: i), "no formula rect at \(i)", file: file, line: line).offsetBy(dx: o.x, dy: o.y)
    }

    /// The line fragment holding the character at `i`, in view coordinates.
    static func fragment(_ h: EditorHarness, at i: Int) -> NSRect {
        let layout = lm(h)
        layout.ensureLayout(for: h.textView.textContainer!)
        let o = h.textView.textContainerOrigin
        return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: i), effectiveRange: nil).offsetBy(dx: o.x, dy: o.y)
    }

    static func render(_ h: EditorHarness) -> NSBitmapImageRep {
        h.window.displayIfNeeded()
        lm(h).ensureLayout(for: h.textView.textContainer!)
        let tv: EditorTextView = h.textView
        let rep = tv.bitmapImageRepForCachingDisplay(in: tv.bounds)!
        tv.cacheDisplay(in: tv.bounds, to: rep)
        return rep
    }

    static func color(_ rep: NSBitmapImageRep, at p: NSPoint, in h: EditorHarness) -> NSColor {
        let scale = CGFloat(rep.pixelsWide) / h.textView.bounds.width
        let x = min(max(0, Int((p.x * scale).rounded())), rep.pixelsWide - 1)
        let y = min(max(0, Int((p.y * scale).rounded())), rep.pixelsHigh - 1)
        return (rep.colorAt(x: x, y: y) ?? .black).usingColorSpace(.sRGB) ?? .black
    }

    static func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let a = a.usingColorSpace(.sRGB)!, b = b.usingColorSpace(.sRGB)!
        return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
    }

    /// The pixels in `r` (view coordinates) that differ clearly from `page`, sampled every half point.
    static func ink(_ rep: NSBitmapImageRep, in r: NSRect, _ h: EditorHarness, page: NSColor) -> [NSColor] {
        var out: [NSColor] = []
        var y = r.minY
        while y < r.maxY {
            var x = r.minX
            while x < r.maxX {
                let c = color(rep, at: NSPoint(x: x, y: y), in: h)
                if distance(c, page) > 0.6 { out.append(c) }
                x += 0.5
            }
            y += 0.5
        }
        return out
    }

    /// The page colour as the bitmap shows it, in the right margin.
    static func page(_ rep: NSBitmapImageRep, _ h: EditorHarness, y: CGFloat) -> NSColor {
        color(rep, at: NSPoint(x: h.textView.bounds.maxX - 12, y: y), in: h)
    }

    /// The third of `pixels` furthest from `page`: the solid ink, without the anti-aliased edges (a grey edge of black text can be
    /// nearer a blue than black).
    static func core(_ pixels: [NSColor], page: NSColor) -> [NSColor] {
        let sorted = pixels.sorted { distance($0, page) > distance($1, page) }
        return Array(sorted.prefix(max(1, sorted.count / 3)))
    }

    /// How many of `pixels` are nearer `a` than `b` (CLAUDE.md: a drawn colour is never exactly its palette value in a bitmap).
    static func nearer(_ pixels: [NSColor], to a: NSColor, than b: NSColor) -> Int {
        pixels.filter { distance($0, a) < distance($0, b) }.count
    }
}

// MARK: - StylerTests (R9, R10, R18, R20)

extension StylerTests {
    func testMathIsHiddenAndMarkedWhileTheCaretIsElsewhere() throws {
        let h = MathProbe.harness("pre $x^2$ post\n")
        let f = h.index(of: "$x^2$")
        let mark = try MathProbe.mark(h, at: f)
        let palette = h.coordinator.styler.palette
        XCTAssertEqual(mark.source, "x^2")
        XCTAssertFalse(mark.display)
        XCTAssertEqual(mark.size, h.coordinator.typography.size)
        XCTAssertEqual(mark.color, palette.text.nsColor, "the body text colour")
        XCTAssertEqual(mark.scale, 1)
        XCTAssertEqual(h.color(at: f), NSColor.clear, "the first character is clear")
        XCTAssertEqual(h.font(at: f).pointSize, h.coordinator.typography.size, "and keeps the line's font")
        for i in (f + 1)..<(f + 5) { XCTAssertTrue(h.isHidden(at: i), "character \(i - f)") }
        XCTAssertNil(h.attrs(at: f + 1)[.dwMath], "the mark is on the first character only")
        let widths = h.coordinator.styler.mathCache.hiddenWidths(of: "$x^2$", font: h.font(at: f), hidden: h.coordinator.styler.hiddenFont)
        XCTAssertEqual(try XCTUnwrap(h.attrs(at: f)[.kern] as? CGFloat), mark.width - widths.first - widths.rest, accuracy: 0.0001)
        XCTAssertNil(h.attrs(at: h.index(of: "post"))[.dwMath])
    }

    func testMathRevealsWithTheSelectionOnEitherEdgeAndWhenCovered() {
        let h = MathProbe.harness("pre $x^2$ post\n")
        let f = h.index(of: "$x^2$"), end = f + 5
        let accent = h.coordinator.styler.palette.accent.nsColor
        for (sel, what) in [(NSRange(location: f, length: 0), "caret before the opening $"),
                            (NSRange(location: end, length: 0), "caret after the closing $"),
                            (NSRange(location: f + 2, length: 0), "caret inside"),
                            (NSRange(location: 0, length: h.storage.length), "a selection that covers it")] {
            h.select(sel.location, sel.length)
            XCTAssertNil(h.attrs(at: f)[.dwMath], what)
            for i in f..<end {
                XCTAssertFalse(h.isHidden(at: i), "\(what): character \(i - f)")
                XCTAssertTrue(h.font(at: i).isFixedPitch, what)
                XCTAssertEqual(h.color(at: i), accent, "\(what): the source is in the accent colour, delimiters included")
            }
            XCTAssertNil(h.attrs(at: f)[.kern], what)
        }
        h.select(h.storage.length)
        XCTAssertNotNil(h.attrs(at: f)[.dwMath], "hidden again")
    }

    func testMovingIntoAFormulaRestylesOnlyItsLine() {
        let h = MathProbe.harness("first $a$ line\n\nsecond $b^2$ line\n\nthird $c$ line\n")
        let b = h.index(of: "$b^2$")
        let line = (h.textView.string as NSString).lineRange(for: NSRange(location: b, length: 0))
        for target in [b + 2, h.storage.length] {
            let edits = h.recordEdits { h.select(target) }
            XCTAssertFalse(edits.isEmpty, "the formula's look changed")
            for e in edits { XCTAssertTrue(NSIntersectionRange(e, line) == e, "edit \(e) stays on the formula's line \(line)") }
        }
    }

    func testMathTakesTheSizeOfAHeadingAndInlineDisplayStyle() throws {
        let h = MathProbe.harness("# Title $x$\n\ntext $$\\sum_i y$$ more\n")
        let heading = try MathProbe.mark(h, at: h.index(of: "$x$"))
        XCTAssertEqual(heading.size, h.coordinator.typography.headingSize(1))
        XCTAssertGreaterThan(heading.size, h.coordinator.typography.size)
        let display = try MathProbe.mark(h, at: h.index(of: "$$"))
        XCTAssertTrue(display.display)
        XCTAssertEqual(display.source, "\\sum_i y")
    }

    func testMathTakesTheColourOfALinkAnH6AndACalloutTitle() throws {
        let h = MathProbe.harness("go [see $x$](https://e.com) now\n\n###### small $y$\n\n> [!TIP] Title $z$\n> body\n\nend\n")
        let p = h.coordinator.styler.palette
        XCTAssertEqual(try MathProbe.mark(h, at: h.index(of: "$x$")).color, p.link.nsColor)
        XCTAssertEqual(try MathProbe.mark(h, at: h.index(of: "$y$")).color, p.secondaryText.nsColor)
        XCTAssertEqual(try MathProbe.mark(h, at: h.index(of: "$z$")).color, p.calloutColor(.tip).nsColor)
    }

    /// R20: styling a document of 1,000 formulas with a warm cache costs a bounded multiple of the same text with every `$` replaced by
    /// `¤` (no math), in thread CPU time; a cold open is recorded too, with every formula typeset on this thread.
    func testStylingADocumentFullOfMathCostsABoundedMultipleOfPlainText() {
        let ratios = MathCost.measure()
        print("TIMING: \(ratios.report)")
        XCTAssertLessThanOrEqual(ratios.warm, MathCost.warmBound, ratios.report)
        XCTAssertLessThanOrEqual(ratios.cold, MathCost.coldBound, ratios.report)
        if ProcessInfo.processInfo.environment["CI"] == nil {
            XCTAssertLessThanOrEqual(ratios.warmSeconds, MathCost.warmBudget, ratios.report)
            XCTAssertLessThanOrEqual(ratios.coldSeconds, MathCost.coldBudget, ratios.report)
        }
    }
}

/// The measurement behind R20. M6 (`MathCache.isEnabled` false by default) makes the warm pass cost what a cold one does and fails.
@MainActor
enum MathCost {
    /// Measured on an M-series Mac in a debug build: warm 5.5–5.6×, cold (every formula typeset on this thread) 13–15×; with the cache
    /// off (M6) the warm pass costs what the cold one does, about 14×, and fails. The same text with every formula revealed already
    /// costs 4.2× (a revealed formula is a monospaced run, as before this change), so most of the warm ratio is not typesetting.
    static let warmBound: Double = 8
    static let coldBound: Double = 22
    /// Absolute CPU-time budgets on a Mac (debug build measured 0.06 s warm and 0.16 s cold); only checked when `CI` is unset.
    static let warmBudget = 0.25
    static let coldBudget = 0.6

    struct Ratios { var warm: Double; var cold: Double; var warmSeconds: Double; var coldSeconds: Double; var report: String }

    static func document() -> String {
        var s = ""
        for i in 0..<200 {
            s += "Paragraph \(i) with $x_{\(i)}^2$, **bold**, $\\frac{a}{b}$ and *it* $y$ and `code` $z_{\(i)}$ and $\\sqrt{\(i)}$.\n\n"
        }
        return s
    }

    static func measure() -> Ratios {
        let math = document()
        let plain = String(math.map { $0 == "$" ? "¤" : $0 })
        let mathAnalysis = MarkdownAnalyzer.analyze(math), plainAnalysis = MarkdownAnalyzer.analyze(plain)
        precondition(mathAnalysis.math.count == 1_000 && plainAnalysis.math.isEmpty)
        let palette = AppearanceResolver.palette(for: NSAppearance(named: .aqua)!)
        var preview = PreviewState()
        preview.mathColumn = 720
        let end = NSRange(location: (math as NSString).length, length: 0)
        func style(_ styler: MarkdownStyler, _ text: String, _ a: MarkdownAnalysis) -> Double {
            let storage = NSTextStorage(string: text)
            return cpuSeconds { styler.styleAll(into: storage, analysis: a, selection: end, preview: preview) }.seconds
        }
        let parallelism = MathRenderer.parallelism
        MathRenderer.parallelism = 1
        defer { MathRenderer.parallelism = parallelism }

        let typography = Typography()
        let plainStyler = MarkdownStyler(typography: typography, palette: palette)
        _ = style(plainStyler, plain, plainAnalysis)
        let base = min(style(plainStyler, plain, plainAnalysis), style(plainStyler, plain, plainAnalysis))

        let cold = MarkdownStyler(typography: typography, palette: palette)
        let coldCost = style(cold, math, mathAnalysis)
        let warmCost = min(style(cold, math, mathAnalysis), style(cold, math, mathAnalysis))
        let warm = warmCost / max(base, 0.0005), coldRatio = coldCost / max(base, 0.0005)
        let report = String(format: "math styleAll plain=%.3fs warm=%.3fs (%.2f×) cold=%.3fs (%.2f×)", base, warmCost, warm, coldCost, coldRatio)
        return Ratios(warm: warm, cold: coldRatio, warmSeconds: warmCost, coldSeconds: coldCost, report: report)
    }
}

// MARK: - DrawingTests (R9, R11, R18)

extension DrawingTests {
    func testMathInkLiesInsideItsRectOnTheBaselineInTheTextColour() throws {
        let h = MathProbe.harness("plain line\n\nsum: \(MathEditorTests.tall) ok and $x+z$ end\n\nlast\n")
        h.window.makeKeyAndOrderFront(nil)
        let p = h.coordinator.styler.palette
        let rep = MathProbe.render(h)
        for needle in ["$$", "$x+z$"] {
            let f = h.index(of: needle)
            let rect = try MathProbe.mathRect(h, at: f)
            let fragment = MathProbe.fragment(h, at: f)
            XCTAssertGreaterThanOrEqual(rect.minY, fragment.minY - 0.5, "\(needle): inside its line (the line grew)")
            XCTAssertLessThanOrEqual(rect.maxY, fragment.maxY + 0.5, needle)
            let page = MathProbe.page(rep, h, y: rect.midY)
            let ink = MathProbe.ink(rep, in: rect, h, page: page)
            XCTAssertGreaterThan(ink.count, 20, "\(needle): the formula is drawn")
            let core = MathProbe.core(ink, page: page)
            XCTAssertGreaterThan(MathProbe.nearer(core, to: p.text.nsColor, than: p.accent.nsColor), core.count * 9 / 10,
                                 "\(needle): in the text colour, not the accent colour of its source")
            // Nothing drawn just outside the box, left and right (the source glyphs are clear).
            let left = NSRect(x: rect.minX - 3, y: rect.minY, width: 2, height: rect.height)
            XCTAssertTrue(MathProbe.ink(rep, in: left, h, page: page).isEmpty, "\(needle): no ink left of the box")
        }
        // `x+z` sits on the baseline: its ink is above the baseline, give or take a pixel.
        let f = h.index(of: "$x+z$")
        let rect = try MathProbe.mathRect(h, at: f)
        let mark = try MathProbe.mark(h, at: f)
        let baseline = rect.minY + mark.ascent
        let page = MathProbe.page(rep, h, y: rect.midY)
        let above = MathProbe.ink(rep, in: NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: baseline - rect.minY + 1), h, page: page)
        let below = MathProbe.ink(rep, in: NSRect(x: rect.minX, y: baseline + 1, width: rect.width, height: 6), h, page: page)
        XCTAssertGreaterThan(above.count, 10)
        XCTAssertLessThan(below.count, above.count / 10, "the formula stands on the baseline")
    }

    func testMathInALinkIsDrawnInTheLinkColour() throws {
        let h = MathProbe.harness("go [see $x^2+y^2$](https://e.com) now\n\nend\n")
        let p = h.coordinator.styler.palette
        let rep = MathProbe.render(h)
        let rect = try MathProbe.mathRect(h, at: h.index(of: "$x^2"))
        let ink = MathProbe.ink(rep, in: rect, h, page: MathProbe.page(rep, h, y: rect.midY))
        XCTAssertGreaterThan(ink.count, 20)
        let core = MathProbe.core(ink, page: MathProbe.page(rep, h, y: rect.midY))
        XCTAssertGreaterThan(MathProbe.nearer(core, to: p.link.nsColor, than: p.text.nsColor), core.count * 9 / 10)
    }

    func testMathRepaintsWhenTheThemeChanges() throws {
        let h = MathProbe.harness("a $x^2+y^2$ b\n\nend\n")
        let light = h.coordinator.styler.palette
        h.window.appearance = NSAppearance(named: .darkAqua)
        h.coordinator.appearanceDidChange()
        let dark = h.coordinator.styler.palette
        XCTAssertNotEqual(light.text, dark.text, "precondition")
        let f = h.index(of: "$x^2")
        XCTAssertEqual(try MathProbe.mark(h, at: f).color, dark.text.nsColor)
        let rep = MathProbe.render(h)
        let rect = try MathProbe.mathRect(h, at: f)
        let ink = MathProbe.ink(rep, in: rect, h, page: MathProbe.page(rep, h, y: rect.midY))
        XCTAssertGreaterThan(ink.count, 20)
        let core = MathProbe.core(ink, page: MathProbe.page(rep, h, y: rect.midY))
        XCTAssertGreaterThan(MathProbe.nearer(core, to: dark.text.nsColor, than: light.text.nsColor), core.count * 9 / 10)
    }
}

// MARK: - TypingStabilityTests (R19, DW-024)

extension TypingStabilityTests {
    private func mathDocument() -> String {
        (0..<40).map { i in "Paragraph \(i) has $x_{\(i)}$ and \(MathEditorTests.tall) and $\\frac{1}{\(i)}$ in it, long enough to wrap across the column." }
            .joined(separator: "\n\n") + "\n\nThe last paragraph"
    }

    func testTypingOutsideFormulasTypesetsNothingAndWritesNothingOnThem() {
        let h = EditorHarness(text: mathDocument())
        h.placeCaret(at: h.storage.length)
        let cache = h.coordinator.styler.mathCache
        let before = cache.typesetCount
        let typed = (h.textView.string as NSString).lineRange(for: NSRange(location: h.storage.length, length: 0))
        let edits = h.recordEdits { for key in ["a", " ", "b"] { h.type(key) } }
        XCTAssertEqual(cache.typesetCount, before, "typing outside every formula typesets nothing")
        for e in edits {
            XCTAssertGreaterThanOrEqual(e.location, typed.location, "edit \(e) is in the typed paragraph")
        }
        for f in h.coordinator.analysis.math { XCTAssertNotNil(h.attrs(at: f.range.location)[.dwMath]) }
    }

    func testACaretMoveTypesetsNothing() {
        let h = EditorHarness(text: mathDocument())
        h.placeCaret(at: h.storage.length)
        let cache = h.coordinator.styler.mathCache
        let before = cache.typesetCount
        let f = h.coordinator.analysis.math[5].range
        for target in [0, f.location + 1, NSMaxRange(f) + 3, 40, h.storage.length] { h.select(target) }
        XCTAssertEqual(cache.typesetCount, before)
    }

    /// M5: with `MathMark.isEqual` always false this writes every formula's first character.
    func testARestyleWithNothingChangedWritesNoFormula() {
        let h = EditorHarness(text: mathDocument())
        h.placeCaret(at: h.storage.length)
        let edits = h.recordEdits { h.coordinator.restyleAll() }
        XCTAssertEqual(edits, [], "nothing differs, so nothing is written")
    }

    func testTypingBelowATallFormulaKeepsTheViewStill() {
        let h = EditorHarness(text: mathDocument())
        h.pinColumnWidth()
        let last = h.coordinator.analysis.math.last { $0.kind == .inlineDisplay }!
        let line = (h.textView.string as NSString).lineRange(for: last.range)
        h.placeCaret(at: NSMaxRange(line) - 1)          // the end of the paragraph holding the last tall formula
        h.type("\n\nNew ")
        for key in ["a", " ", "b", " "] {
            let g = h.recordGeometry { h.type(key) }
            XCTAssertLessThanOrEqual(g.clip, 0.5, "the view moved: \(g)\n\(h.geometryReport())")
            XCTAssertLessThanOrEqual(g.height, 0.5, "the height moved and came back: \(g)")
        }
        XCTAssertNotNil(h.attrs(at: last.range.location)[.dwMath], "the formula above is still drawn")
    }
}

// MARK: - SourceViewTests and FoldTests (R21)

extension SourceViewTests {
    func testTheSourceViewDrawsNoFormulaReservesNoWidthAndGrowsNoLine() {
        let h = MathProbe.harness("plain\n\nsum \(MathEditorTests.tall) and $x$\n\nend\n")
        let f = h.index(of: "$$")
        XCTAssertNotNil(h.attrs(at: f)[.dwMath], "precondition")
        h.coordinator.setSourceMode(true)
        let all = NSRange(location: 0, length: h.storage.length)
        h.storage.enumerateAttributes(in: all) { attrs, range, _ in
            XCTAssertNil(attrs[.dwMath], "\(range)")
            XCTAssertNil(attrs[.kern], "\(range)")
        }
        XCTAssertEqual(MathProbe.fragment(h, at: f).height, MathProbe.fragment(h, at: 0).height, accuracy: 0.5, "no line grows")
        h.coordinator.setSourceMode(false)
        XCTAssertNotNil(h.attrs(at: f)[.dwMath], "back in the formatted view")
    }
}

extension FoldTests {
    func testAFoldHidesFormulasAndAHeadingThatStartsWithOneKeepsItsChevronOnIt() throws {
        let h = MathProbe.harness("# $x^2$ heading\n\ntext $y$ here\n\n# Next\n\nend\n")
        let x = h.index(of: "$x^2$"), y = h.index(of: "$y$")
        XCTAssertNotNil(h.attrs(at: x)[.dwMath])
        XCTAssertNotNil(h.attrs(at: x)[.dwFold] as? FoldMark, "the chevron is on the formula, the first thing the heading shows")
        let region = try XCTUnwrap(h.coordinator.analysis.foldRegions.first { $0.headerLines.lowerBound == 0 })
        h.coordinator.setFoldState(FoldState().toggled(region))
        XCTAssertNil(h.attrs(at: y)[.dwMath], "a folded line draws no formula")
        XCTAssertNotNil(h.attrs(at: x)[.dwMath], "the header's own formula stays")
        h.coordinator.setFoldState(FoldState())
        XCTAssertNotNil(h.attrs(at: y)[.dwMath], "it comes back when the fold opens")
    }
}

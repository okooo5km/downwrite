import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// Pixel-level checks of what the custom drawing (code cards, inline pills) looks like, including that a selection
/// stays visible on top of them.
@MainActor
final class DrawingTests: XCTestCase {
    private func lm(_ h: EditorHarness) -> DWLayoutManager { h.textView.layoutManager as! DWLayoutManager }

    private func makeKey(_ h: EditorHarness) {
        h.window.makeKeyAndOrderFront(nil)
        h.window.makeFirstResponder(h.textView)
    }

    private func render(_ h: EditorHarness) -> NSBitmapImageRep {
        h.window.displayIfNeeded()
        h.textView.layoutManager?.ensureLayout(for: h.textView.textContainer!)
        let tv: EditorTextView = h.textView
        let rep = tv.bitmapImageRepForCachingDisplay(in: tv.bounds)!
        tv.cacheDisplay(in: tv.bounds, to: rep)
        return rep
    }

    /// The text view's rect (view coordinates) covering the glyphs of `range`.
    private func rect(of range: NSRange, in h: EditorHarness) -> NSRect {
        let layout = h.textView.layoutManager!
        let glyphs = layout.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var r = layout.boundingRect(forGlyphRange: glyphs, in: h.textView.textContainer!)
        r.origin.x += h.textView.textContainerOrigin.x
        r.origin.y += h.textView.textContainerOrigin.y
        return r
    }

    private func color(_ rep: NSBitmapImageRep, atViewPoint p: NSPoint, in h: EditorHarness) -> NSColor {
        let scale = CGFloat(rep.pixelsWide) / h.textView.bounds.width
        let x = min(max(0, Int((p.x * scale).rounded())), rep.pixelsWide - 1)
        let y = min(max(0, Int((p.y * scale).rounded())), rep.pixelsHigh - 1)
        return (rep.colorAt(x: x, y: y) ?? .black).usingColorSpace(.sRGB) ?? .black
    }

    private func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let a = a.usingColorSpace(.sRGB)!, b = b.usingColorSpace(.sRGB)!
        return abs(a.redComponent - b.redComponent) + abs(a.greenComponent - b.greenComponent) + abs(a.blueComponent - b.blueComponent)
    }

    /// Average colour of the *light* pixels (background, not glyph ink) inside `r`.
    private func meanLight(_ rep: NSBitmapImageRep, in r: NSRect, _ h: EditorHarness) -> NSColor {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, n: CGFloat = 0
        var y = r.minY
        while y < r.maxY {
            var x = r.minX
            while x < r.maxX {
                let c = color(rep, atViewPoint: NSPoint(x: x, y: y), in: h)
                if c.brightnessComponent > 0.55 { red += c.redComponent; green += c.greenComponent; blue += c.blueComponent; n += 1 }
                x += 0.5
            }
            y += 0.5
        }
        guard n > 0 else { return .black }
        return NSColor(srgbRed: red / n, green: green / n, blue: blue / n, alpha: 1)
    }

    /// How far the background inside `area` moves when `word` goes from "caret inside" to "selected" (same layout both
    /// times). Zero means the selection highlight is not visible; a selection tint moves it by about 0.3.
    private func selectionShift(_ h: EditorHarness, word: NSRange, area: () -> NSRect) -> CGFloat {
        h.select(word.location + 1)                        // caret inside: syntax revealed, so the layout matches the selected state
        let sample = area()
        XCTAssertGreaterThan(sample.width, 10)
        let before = meanLight(render(h), in: sample, h)
        h.select(word.location, word.length)
        let after = meanLight(render(h), in: sample, h)
        return distance(before, after)
    }

    /// The first inline pill's rectangle for `range`, in text view coordinates.
    private func pillRect(of range: NSRange, in h: EditorHarness) -> NSRect {
        let origin = h.textView.textContainerOrigin
        return (lm(h).pillRects(forCharacterRange: range).first ?? .zero).offsetBy(dx: origin.x, dy: origin.y)
    }

    // MARK: Item 1 — selection must stay visible

    func testSelectionIsVisibleInsideACodeBlock() {
        let h = EditorHarness(text: "intro\n\n```\ntest\n```\n\nafter\n")
        makeKey(h)
        let word = NSRange(location: h.index(of: "test"), length: 4)
        let shift = selectionShift(h, word: word) { self.rect(of: word, in: h).insetBy(dx: 1, dy: 3) }
        XCTAssertGreaterThan(shift, 0.12, "selected text in a code block must show a selection highlight (shift \(shift))")
    }

    /// Spec R13: token colours change the text's colour only, so a selection over coloured code still shows.
    func testSelectionIsVisibleInsideAHighlightedCodeBlock() {
        let h = EditorHarness(text: "intro\n\n```swift\nlet test = \"string\" // note\n```\n\nafter\n")
        makeKey(h)
        XCTAssertEqual(h.color(at: h.index(of: "\"string\"")), h.coordinator.styler.palette.tokens[.string].nsColor, "precondition: highlighted")
        let word = NSRange(location: h.index(of: "\"string\" // note"), length: 16)
        let shift = selectionShift(h, word: word) { self.rect(of: word, in: h).insetBy(dx: 1, dy: 3) }
        XCTAssertGreaterThan(shift, 0.12, "selected highlighted code must show a selection highlight (shift \(shift))")
    }

    func testSelectionIsVisibleInsideInlineCode() {
        let h = EditorHarness(text: "Some `Agy code` here and more words\n")
        makeKey(h)
        let word = NSRange(location: h.index(of: "Agy code"), length: 8)
        let shift = selectionShift(h, word: word) { self.pillRect(of: word, in: h).insetBy(dx: 1, dy: 1) }
        XCTAssertGreaterThan(shift, 0.12, "selected inline code must show a selection highlight (shift \(shift))")
    }

    func testSelectionStillShowsOverAHighlightPill() {
        let h = EditorHarness(text: "Some ==marked words== here\n")
        makeKey(h)
        let word = NSRange(location: h.index(of: "marked words"), length: 12)
        let shift = selectionShift(h, word: word) { self.pillRect(of: word, in: h).insetBy(dx: 1, dy: 1) }
        XCTAssertGreaterThan(shift, 0.1, "selected highlighted text must show a selection highlight (shift \(shift))")
    }

    // MARK: Item 2 — pill height

    func testInlineCodePillIsTightAroundCapitalsAndDescenders() throws {
        let h = EditorHarness(text: "Some `Agy` code here\n")
        h.select(h.textView.string.utf16.count)
        let code = NSRange(location: h.index(of: "Agy"), length: 3)
        let layout = lm(h)
        let rects = layout.pillRects(forCharacterRange: code)
        XCTAssertEqual(rects.count, 1)
        let pill = try XCTUnwrap(rects.first)

        let glyph = layout.glyphIndexForCharacter(at: code.location)
        let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let baseline = line.minY + layout.location(forGlyphAt: glyph).y
        let font = try XCTUnwrap(h.storage.attribute(.font, at: code.location, effectiveRange: nil) as? NSFont)

        let gapAbove = (baseline - font.capHeight) - pill.minY
        let gapBelow = pill.maxY - (baseline - font.descender)
        XCTAssertGreaterThan(gapAbove, 0, "the pill must reach above the capital letters")
        XCTAssertEqual(gapAbove, gapBelow, accuracy: 0.5, "same gap above capitals as below descenders")
        XCTAssertLessThan(gapAbove, font.pointSize * 0.3, "…and only a small one")
        XCTAssertLessThan(pill.height, line.height * 0.8, "much shorter than the full line (\(pill.height) vs \(line.height))")
    }

    func testPillPixelsStopJustAboveTheCapitals() throws {
        let h = EditorHarness(text: "Some `Agy` code here\n")
        h.select(h.textView.string.utf16.count)
        let code = NSRange(location: h.index(of: "Agy"), length: 3)
        let pill = try XCTUnwrap(lm(h).pillRects(forCharacterRange: code).first)
        let origin = h.textView.textContainerOrigin
        let rep = render(h)
        let palette = AppearanceResolver.palette(for: h.textView.effectiveAppearance)
        let x = pill.minX + origin.x - 1.25                       // in the side padding, clear of the glyphs
        func at(_ y: CGFloat) -> NSColor { color(rep, atViewPoint: NSPoint(x: x, y: y + origin.y), in: h) }
        // Colours read back from the bitmap differ slightly from the palette (colour space), the page white is ~0.18 away.
        XCTAssertLessThan(distance(at(pill.minY + 6), palette.inlineCodeBackground.nsColor), 0.09, "inside the pill")
        XCTAssertGreaterThan(distance(at(pill.minY - 3), palette.inlineCodeBackground.nsColor), 0.09, "just above the pill is page background")
        XCTAssertGreaterThan(distance(at(pill.maxY + 3), palette.inlineCodeBackground.nsColor), 0.09, "just below the pill is page background")
    }

    func testWrappedInlineCodeGetsOnePillPerLine() {
        let long = String(repeating: "word ", count: 60)
        let h = EditorHarness(text: "\(long)`" + String(repeating: "code ", count: 40) + "end`\n", size: NSSize(width: 520, height: 600))
        h.select(0)
        let start = h.index(of: "code code")
        let range = NSRange(location: start, length: 40 * 5)
        XCTAssertGreaterThan(lm(h).pillRects(forCharacterRange: range).count, 1)
    }

    // MARK: Task checkboxes

    func testCheckboxIsFilledWhenCheckedAndOutlinedWhenNot() throws {
        let h = EditorHarness(text: "- [ ] open\n- [x] done\n")
        makeKey(h)
        h.select(h.textView.string.utf16.count)
        let palette = AppearanceResolver.palette(for: h.textView.effectiveAppearance)
        func box(_ at: Int) throws -> NSRect {
            var r = try XCTUnwrap(lm(h).checkboxRect(forCharacterAt: at))
            r.origin.x += h.textView.textContainerOrigin.x; r.origin.y += h.textView.textContainerOrigin.y
            return r
        }
        let open = try box(0), done = try box(h.index(of: "- [x]"))
        let rep = render(h)
        /// Pixels in `r` that differ clearly from the page background (box fill, outline or tick), and their mean colour.
        func ink(_ r: NSRect) -> (share: CGFloat, mean: NSColor) {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, hit: CGFloat = 0, total: CGFloat = 0
            var y = r.minY
            while y < r.maxY {
                var x = r.minX
                while x < r.maxX {
                    total += 1
                    let c = color(rep, atViewPoint: NSPoint(x: x, y: y), in: h)
                    if distance(c, palette.background.nsColor) > 0.12 { hit += 1; red += c.redComponent; green += c.greenComponent; blue += c.blueComponent }
                    x += 0.5
                }
                y += 0.5
            }
            guard total > 0, hit > 0 else { return (0, .white) }
            return (hit / total, NSColor(srgbRed: red / hit, green: green / hit, blue: blue / hit, alpha: 1))
        }
        let filled = ink(done), outlined = ink(open)
        XCTAssertGreaterThan(filled.share, 0.6, "a ticked box is a filled square")
        XCTAssertGreaterThan(filled.mean.blueComponent - filled.mean.redComponent, 0.25, "…in the (blue) accent colour")
        XCTAssertGreaterThan(outlined.share, 0.1, "an open box has an outline")
        XCTAssertLessThan(outlined.share, 0.55, "…but is not filled")
        XCTAssertEqual(ink(open.insetBy(dx: 3, dy: 3)).share, 0, accuracy: 0.02, "an open box is empty inside")
        XCTAssertEqual(ink(open.offsetBy(dx: -(open.width + 8), dy: 0)).share, 0, accuracy: 0.02, "nothing is drawn to the left of the box")
    }

    // MARK: Fold chevron and chip (R8, R9)

    private func foldHarness(dark: Bool = false, theme: String? = nil, text: String? = nil) throws -> EditorHarness {
        let h = EditorHarness(text: try text ?? FoldTests.fixtureF(), dark: dark, size: NSSize(width: 900, height: 760))
        if let theme {
            h.coordinator.update(text: h.textView.string, settings: EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720,
                                                                                   lightTheme: theme, darkTheme: theme))
        }
        makeKey(h)
        h.select(h.textView.string.utf16.count)             // (away from every header: a caret on one shows its `#` markers)
        return h
    }

    private func folded(_ h: EditorHarness, _ headers: Int...) -> FoldState {
        headers.reduce(FoldState()) { s, n in s.toggled(h.coordinator.analysis.foldRegions.first { $0.headerLines.lowerBound == n - 1 }!) }
    }

    /// The chevron's click target for the header whose carrier character is the first character of `word`, in view coordinates.
    private func chevronTarget(_ h: EditorHarness, word: String) -> NSRect {
        let o = h.textView.textContainerOrigin
        return lm(h).foldChevronRect(forCharacterAt: h.index(of: word))!.offsetBy(dx: o.x, dy: o.y)
    }

    private func chipRect(_ h: EditorHarness, lastCharacterOf line: Int) -> NSRect {
        let o = h.textView.textContainerOrigin
        return lm(h).foldChipRect(forCharacterAt: h.coordinator.analysis.lines[line - 1].contentEnd - 1)!.offsetBy(dx: o.x, dy: o.y)
    }

    private func inkPoints(_ rep: NSBitmapImageRep, in r: NSRect, _ h: EditorHarness, threshold: CGFloat = 0.25) -> [NSPoint] {
        let page = h.coordinator.styler.palette.background.nsColor
        var out: [NSPoint] = []
        var y = r.minY
        while y < r.maxY {
            var x = r.minX
            while x < r.maxX {
                if distance(color(rep, atViewPoint: NSPoint(x: x, y: y), in: h), page) > threshold { out.append(NSPoint(x: x, y: y)) }
                x += 0.5
            }
            y += 0.5
        }
        return out
    }

    /// How the ink is spread: its horizontal extent in the upper and lower half of its own bounding box, and its vertical extent
    /// in the left and right half.
    private func shape(_ ink: [NSPoint]) -> (top: CGFloat, bottom: CGFloat, left: CGFloat, right: CGFloat) {
        guard let minX = ink.map(\.x).min(), let maxX = ink.map(\.x).max(), let minY = ink.map(\.y).min(), let maxY = ink.map(\.y).max() else { return (0, 0, 0, 0) }
        func extent(_ pts: [NSPoint], _ v: (NSPoint) -> CGFloat) -> CGFloat {
            guard let lo = pts.map(v).min(), let hi = pts.map(v).max() else { return 0 }
            return hi - lo
        }
        let midX = (minX + maxX) / 2, midY = (minY + maxY) / 2
        return (extent(ink.filter { $0.y < midY }, { $0.x }), extent(ink.filter { $0.y >= midY }, { $0.x }),
                extent(ink.filter { $0.x < midX }, { $0.y }), extent(ink.filter { $0.x >= midX }, { $0.y }))
    }

    func testChevronTargetIsSixteenPointsAndClearOfTheText() throws {
        let h = try foldHarness()
        h.coordinator.setFoldState(folded(h, 5))
        // (The chevron sits on the header's first visible character: a heading's first letter, an item's bullet.)
        for (needle, carrier) in [("Plan", 4), ("Notes", 5), ("Project", 7), ("- Groceries", 1)] {
            let target = chevronTarget(h, word: needle)
            XCTAssertEqual(target.width, 16, needle); XCTAssertEqual(target.height, 16, needle)
            let text = rect(of: NSRange(location: h.index(of: needle), length: carrier), in: h)
            XCTAssertLessThanOrEqual(target.maxX, text.minX, "\(needle): the target does not overlap the text")
            XCTAssertEqual(target.midY, text.midY, accuracy: 6, "\(needle): and sits on its line")
        }
        // Beside a drawn task checkbox it stays left of the box (Write spec is hidden while Plan is folded).
        h.coordinator.setFoldState(FoldState())
        let item = lm(h).foldChevronRect(forCharacterAt: h.index(of: "- [ ] Write spec"))!
        let box = lm(h).checkboxRect(forCharacterAt: h.index(of: "- [ ] Write spec"))!
        XCTAssertLessThanOrEqual(item.maxX, box.minX)
        XCTAssertEqual(item.midY, box.midY, accuracy: 6)
    }

    func testFoldedChevronPointsRightAndAnOpenOneShowsOnlyUnderThePointerPointingDown() throws {
        let h = try foldHarness()
        h.coordinator.setFoldState(folded(h, 5))
        let planTarget = chevronTarget(h, word: "Plan"), notesTarget = chevronTarget(h, word: "Notes")
        var rep = render(h)
        let folded = inkPoints(rep, in: planTarget, h)
        XCTAssertGreaterThan(folded.count, 15, "a folded header always shows its chevron")
        let right = shape(folded)
        XCTAssertGreaterThan(right.left, right.right + 2, "▸: tall on the left, a point on the right")
        XCTAssertEqual(inkPoints(rep, in: notesTarget, h).count, 0, "an open header shows no chevron while the pointer is elsewhere")

        // The pointer beside the header, in the left margin.
        h.coordinator.pointerMoved(to: NSPoint(x: 4, y: notesTarget.midY))
        rep = render(h)
        let open = inkPoints(rep, in: notesTarget, h)
        XCTAssertGreaterThan(open.count, 15, "the pointer over the header's margin shows the chevron")
        let down = shape(open)
        XCTAssertGreaterThan(down.top, down.bottom + 2, "▾: wide at the top, a point at the bottom")

        h.coordinator.pointerLeft()
        XCTAssertEqual(inkPoints(render(h), in: notesTarget, h).count, 0, "gone again when the pointer leaves")
        XCTAssertGreaterThan(inkPoints(render(h), in: planTarget, h).count, 15, "the folded one stays")
    }

    func testChipFollowsTheHeaderTextAndUsesTheChipColour() throws {
        for dark in [false, true] {
            let h = try foldHarness(dark: dark)
            h.coordinator.setFoldState(folded(h, 5))
            let chip = chipRect(h, lastCharacterOf: 5)
            let text = rect(of: NSRange(location: h.index(of: "Plan"), length: 4), in: h)
            XCTAssertGreaterThan(chip.minX, text.maxX, "dark=\(dark): the chip starts after the text")
            XCTAssertGreaterThan(chip.height, 8)
            let p = h.coordinator.styler.palette
            let rep = render(h)
            let sample = color(rep, atViewPoint: NSPoint(x: chip.minX + 2.5, y: chip.midY), in: h)
            XCTAssertLessThan(distance(sample, p.inlineCodeBackground.nsColor), 0.2, "dark=\(dark): chip fill")
            XCTAssertLessThan(distance(sample, p.inlineCodeBackground.nsColor), distance(sample, p.background.nsColor) + 0.02, "dark=\(dark): nearer the chip colour than the page")
            let dots = inkPoints(rep, in: chip.insetBy(dx: 4, dy: 3), h, threshold: 0.2)
            XCTAssertGreaterThan(dots.count, 6, "dark=\(dark): the three dots are drawn")
        }
    }

    func testCoveredChipIsDrawnInTheSelectionColour() throws {
        let h = try foldHarness()
        h.coordinator.setFoldState(folded(h, 5))
        let p = h.coordinator.styler.palette
        func probe() -> NSPoint { let chip = chipRect(h, lastCharacterOf: 5); return NSPoint(x: chip.minX + 2.5, y: chip.midY) }
        let plain = color(render(h), atViewPoint: probe(), in: h)
        // The selection runs from the paragraph above into the hidden lines. (It reveals the heading's `## `, so the chip moves.)
        let a = h.coordinator.analysis
        h.select(a.lines[2].range.location, a.lines[7].range.location + 3 - a.lines[2].range.location)
        let covered = color(render(h), atViewPoint: probe(), in: h)
        let page = p.background, sel = p.selection
        let tint = NSColor(srgbRed: page.r * (1 - sel.a) + sel.r * sel.a, green: page.g * (1 - sel.a) + sel.g * sel.a,
                           blue: page.b * (1 - sel.a) + sel.b * sel.a, alpha: 1)
        XCTAssertGreaterThan(distance(plain, covered), 0.1, "the chip changes colour when the selection covers hidden text")
        // (The system highlight of the selected line is painted over the chip as well, so it ends up a little deeper than the tint.)
        XCTAssertLessThan(distance(covered, tint), distance(plain, tint) - 0.01, "it moved from the chip colour towards the selection colour")
        // And goes back when the selection leaves.
        h.select(h.textView.string.utf16.count)
        XCTAssertLessThan(distance(color(render(h), atViewPoint: probe(), in: h), plain), 0.03)
    }

    func testChevronAndChipAreDrawnInEveryBuiltInTheme() throws {
        for theme in ThemeCatalog.builtIn {
            let h = try foldHarness(dark: theme.appearance == .dark, theme: theme.id)
            h.coordinator.setFoldState(folded(h, 5))
            let p = h.coordinator.styler.palette
            XCTAssertEqual(p, theme.palette, "\(theme.id): the editor uses the theme")
            let rep = render(h)
            let target = chevronTarget(h, word: "Plan"), chip = chipRect(h, lastCharacterOf: 5)
            XCTAssertGreaterThan(inkPoints(rep, in: target, h, threshold: 0.12).count, 10, "\(theme.id): chevron ink")
            // The chip fill is told apart from the page, and its dots from the fill (the palette floors give the contrast).
            let fill = color(rep, atViewPoint: NSPoint(x: chip.minX + 2.5, y: chip.midY), in: h)
            XCTAssertGreaterThan(distance(fill, p.background.nsColor), 0.01, "\(theme.id): chip fill differs from the page")
            XCTAssertGreaterThan(inkPoints(rep, in: chip.insetBy(dx: 4, dy: 3), h, threshold: 0.15).count, 4, "\(theme.id): dots")
            // Covered: dark text on the selection tint must stay readable.
            let tint = NSColor(srgbRed: p.background.r * (1 - p.selection.a) + p.selection.r * p.selection.a,
                               green: p.background.g * (1 - p.selection.a) + p.selection.g * p.selection.a,
                               blue: p.background.b * (1 - p.selection.a) + p.selection.b * p.selection.a, alpha: 1)
            let tintRGBA = RGBA(Double(tint.redComponent), Double(tint.greenComponent), Double(tint.blueComponent))
            XCTAssertGreaterThanOrEqual(p.text.contrast(with: tintRGBA), 4.5, "\(theme.id): chip dots over the selection colour")
        }
    }

    func testHiddenLinesLeaveNoHoleAndNoInk() throws {
        let h = try foldHarness()
        h.textView.layoutManager?.ensureLayout(for: h.textView.textContainer!)
        let before = rect(of: NSRange(location: h.index(of: "Notes"), length: 5), in: h).minY - rect(of: NSRange(location: h.index(of: "Plan"), length: 4), in: h).minY
        h.coordinator.setFoldState(folded(h, 5))
        h.textView.layoutManager?.ensureLayout(for: h.textView.textContainer!)
        let plan = rect(of: NSRange(location: h.index(of: "Plan"), length: 4), in: h), notes = rect(of: NSRange(location: h.index(of: "Notes"), length: 5), in: h)
        let gap = notes.minY - plan.minY
        XCTAssertLessThan(gap, before / 4, "Notes follows the folded Plan directly (was \(Int(before)) pt away, now \(Int(gap)))")
        XCTAssertLessThan(gap, 90, "a normal heading gap")
        let strip = NSRect(x: h.textView.textContainerOrigin.x, y: plan.maxY + 12, width: 500, height: max(0, notes.minY - plan.maxY - 16))
        XCTAssertEqual(inkPoints(render(h), in: strip, h).count, 0, "nothing is drawn between the two headings")
    }

    func testTheChipOnAFullLineHangsIntoTheRightMarginAndNeverCoversText() throws {
        // Find a folded heading whose single line ends within a chip's width of the right edge of the text container.
        var found: EditorHarness?
        for n in 25...60 {
            let h = try foldHarness(text: "## " + String(repeating: "w", count: n) + "\nbody text\n")
            h.coordinator.setFoldState(folded(h, 1))
            let lm = h.textView.layoutManager!
            lm.ensureLayout(for: h.textView.textContainer!)
            let lastChar = h.coordinator.analysis.lines[0].contentEnd - 1
            let oneLine = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: lastChar), effectiveRange: nil).minY
                == lm.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY
            let last = rect(of: NSRange(location: lastChar, length: 1), in: h).maxX - h.textView.textContainerOrigin.x
            // (A chip is about 38 pt wide plus a gap: it hangs out whenever the text ends within that of the right edge.)
            if oneLine, last > h.textView.textContainer!.size.width - 30, last <= h.textView.textContainer!.size.width - 6 { found = h; break }
        }
        let h = try XCTUnwrap(found, "a folded heading that fills its line")
        let lastChar = h.coordinator.analysis.lines[0].contentEnd - 1
        let container = h.textView.textContainer!.size.width, origin = h.textView.textContainerOrigin
        let chip = lm(h).foldChipRect(forCharacterAt: lastChar)!
        let text = rect(of: NSRange(location: lastChar, length: 1), in: h)
        XCTAssertGreaterThan(chip.maxX, container, "the chip hangs past the text column")
        XCTAssertGreaterThan(chip.minX + origin.x, text.maxX, "starting after the last character: it never covers text")
        XCTAssertLessThan(chip.maxX + origin.x, h.textView.bounds.width, "and stays inside the view")
        let p = h.coordinator.styler.palette
        let sample = color(render(h), atViewPoint: NSPoint(x: container + origin.x + 6, y: chip.midY + origin.y), in: h)
        XCTAssertLessThan(distance(sample, p.inlineCodeBackground.nsColor), distance(sample, p.background.nsColor) + 0.02, "its fill is painted out in the margin")
    }


    // MARK: Copy control on a code card (DW-012)

    /// A first code line that runs the full width of the card, so it passes under the control.
    private static let longLine = String(repeating: "w", count: 110)

    private func copyHarness(dark: Bool = false, theme: String? = nil, first: String = DrawingTests.longLine) -> EditorHarness {
        let h = EditorHarness(text: "intro\n\n```\n\(first)\nsecond line\n```\n\nafter\n", dark: dark, size: NSSize(width: 900, height: 760))
        if let theme {
            h.coordinator.update(text: h.textView.string, settings: EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720,
                                                                                   lightTheme: theme, darkTheme: theme))
        }
        makeKey(h)
        h.select(h.textView.string.utf16.count)             // outside the block: fences collapsed
        lm(h).codeBlocks = h.coordinator.analysis.codeBlocks
        lm(h).copyControlStyle = CopyControlStyle(palette: h.coordinator.styler.palette)
        return h
    }

    /// The control's rectangle in view coordinates.
    private func copyControl(_ h: EditorHarness) -> NSRect {
        let o = h.textView.textContainerOrigin
        return lm(h).copyControlRect(forBlock: lm(h).codeBlocks[0])!.offsetBy(dx: o.x, dy: o.y)
    }

    private func show(_ h: EditorHarness, active: Bool = false, copied: Bool = false) {
        lm(h).activeCodeBlock = active ? 0 : nil
        lm(h).copiedCodeBlock = copied ? 0 : nil
        h.textView.needsDisplay = true
    }

    /// The page as the offscreen bitmap renders it, from the empty top-left margin. (A dark page does not come out as its palette value
    /// there, so the checks below compare the control with this and not with the palette.)
    private func renderedPage(_ rep: NSBitmapImageRep, _ h: EditorHarness) -> NSColor { color(rep, atViewPoint: NSPoint(x: 4, y: 4), in: h) }

    /// The card as rendered, from the padding above its first line, clear of both the text and the control.
    private func renderedCard(_ rep: NSBitmapImageRep, _ h: EditorHarness, box: NSRect) -> NSColor {
        color(rep, atViewPoint: NSPoint(x: box.midX, y: box.minY - 3), in: h)
    }

    /// Sample points (half a point apart) inside `r`.
    private func points(in r: NSRect) -> [NSPoint] {
        stride(from: r.minY, to: r.maxY, by: 0.5).flatMap { y in stride(from: r.minX, to: r.maxX, by: 0.5).map { NSPoint(x: $0, y: y) } }
    }

    /// Points of the control's corners and edges between its glyph and its border: nothing but the fill belongs there.
    private func ringPoints(_ box: NSRect) -> [NSPoint] {
        points(in: box.insetBy(dx: 3, dy: 3)).filter { abs($0.x - box.midX) > 6.5 || abs($0.y - box.midY) > 6.5 }
    }

    /// Ring points that are neither the control's fill nor the card behind it: ink of the code underneath.
    private func codeInk(_ rep: NSBitmapImageRep, _ h: EditorHarness, box: NSRect, fill: NSColor, card: NSColor) -> Int {
        ringPoints(box).filter { p in
            let c = color(rep, atViewPoint: p, in: h)
            return distance(c, card) > 0.3 && distance(c, fill) > 0.3
        }.count
    }

    /// Points of the glyph's area that differ from the control's own fill.
    private func glyphInk(_ rep: NSBitmapImageRep, _ h: EditorHarness, box: NSRect, fill: NSColor) -> Int {
        points(in: box.insetBy(dx: 4, dy: 4)).filter { distance(color(rep, atViewPoint: $0, in: h), fill) > 0.12 }.count
    }

    /// Points of the control's inside that are close to the theme's accent colour (the tick).
    private func accentInk(_ rep: NSBitmapImageRep, _ h: EditorHarness, box: NSRect, accent: NSColor) -> Int {
        points(in: box.insetBy(dx: 3, dy: 3)).filter { distance(color(rep, atViewPoint: $0, in: h), accent) < 0.25 }.count
    }

    func testCopyControlCoversTheCodeThatRunsUnderIt() {
        let h = copyHarness()
        let box = copyControl(h)
        let bare = render(h)
        let page = renderedPage(bare, h), card = renderedCard(bare, h, box: box)
        show(h)
        XCTAssertGreaterThan(codeInk(render(h), h, box: box, fill: page, card: card), 3, "the first line runs under where the control goes")
        show(h, active: true)
        let rep = render(h)
        XCTAssertEqual(codeInk(rep, h, box: box, fill: page, card: card), 0, "and the control hides it")
        XCTAssertLessThan(distance(color(rep, atViewPoint: NSPoint(x: box.minX + 3, y: box.midY), in: h), page), 0.02, "its fill is the page colour")
    }

    func testCopyControlGlyphHasInkAndTheTickIsDrawnInTheAccentColour() {
        let h = copyHarness(first: "x")
        let box = copyControl(h)
        let accent = h.coordinator.styler.palette.accent.nsColor
        show(h, active: true)
        let glyph = render(h)
        let fill = renderedPage(glyph, h)
        XCTAssertGreaterThan(glyphInk(glyph, h, box: box, fill: fill), 10, "two overlapping squares")
        XCTAssertEqual(accentInk(glyph, h, box: box, accent: accent), 0, "the idle glyph is not the accent colour")
        show(h, copied: true)
        let tick = render(h)
        XCTAssertGreaterThan(accentInk(tick, h, box: box, accent: accent), 8, "the tick is the accent colour")
        XCTAssertNotEqual(glyphInk(glyph, h, box: box, fill: fill), glyphInk(tick, h, box: box, fill: fill), "a different shape in the same box")
    }

    func testCopyControlIsDrawnInEveryBuiltInTheme() {
        for theme in ThemeCatalog.builtIn {
            let h = copyHarness(dark: theme.appearance == .dark, theme: theme.id)
            let p = h.coordinator.styler.palette
            XCTAssertEqual(p, theme.palette, "\(theme.id): the editor uses the theme")
            let box = copyControl(h)
            let bare = render(h)
            let page = renderedPage(bare, h), card = renderedCard(bare, h, box: box)
            XCTAssertGreaterThan(distance(page, card), 0.01, "\(theme.id): the card is told apart from the page")
            show(h)
            XCTAssertGreaterThan(codeInk(render(h), h, box: box, fill: page, card: card), 3, "\(theme.id): the line runs under the control")
            show(h, active: true)
            let rep = render(h)
            let fill = color(rep, atViewPoint: NSPoint(x: box.minX + 3, y: box.midY), in: h)
            XCTAssertLessThan(distance(fill, page), 0.02, "\(theme.id): the control's fill is the page colour")
            XCTAssertGreaterThan(distance(fill, card), 0.01, "\(theme.id): which is told apart from the card behind it")
            XCTAssertEqual(codeInk(rep, h, box: box, fill: page, card: card), 0, "\(theme.id): the code under it is covered")
            XCTAssertGreaterThan(glyphInk(rep, h, box: box, fill: fill), 10, "\(theme.id): glyph ink")
            show(h, copied: true)
            XCTAssertGreaterThan(accentInk(render(h), h, box: box, accent: p.accent.nsColor), 8, "\(theme.id): the tick is the accent colour")
        }
    }

    // MARK: Callouts (DW-006)

    private let calloutText = "intro\n\n> [!NOTE] My title\n> body\n>\n> > nested\n\nplain after\n\n> plain quote\n\nend\n"

    private func calloutHarness(dark: Bool = false, theme: String? = nil, text: String? = nil, font: FontChoice = .avenirNext) -> EditorHarness {
        let h = EditorHarness(text: text ?? calloutText, dark: dark, size: NSSize(width: 900, height: 760), font: font)
        if let theme {
            h.coordinator.update(text: h.textView.string, settings: EditorSettings(font: font, size: 17, lineHeight: 1.45, width: 720,
                                                                                   lightTheme: theme, darkTheme: theme))
        }
        makeKey(h)
        h.select(h.textView.string.utf16.count)             // (away from the marker line: a caret on it shows the literal marker)
        return h
    }

    /// The label's rectangle in view coordinates.
    private func labelRect(_ h: EditorHarness, at index: Int) throws -> NSRect {
        let o = h.textView.textContainerOrigin
        return try XCTUnwrap(lm(h).calloutLabelRect(forCharacterAt: index), "no label at \(index)").offsetBy(dx: o.x, dy: o.y)
    }

    /// The line fragment that holds the character at `index`, in view coordinates.
    private func fragment(_ h: EditorHarness, at index: Int) -> NSRect {
        let layout = lm(h)
        layout.ensureLayout(for: h.textView.textContainer!)
        let o = h.textView.textContainerOrigin
        return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: index), effectiveRange: nil).offsetBy(dx: o.x, dy: o.y)
    }

    /// The page colour as the bitmap shows it, sampled in the empty margin at the right of `y`.
    private func renderedPageColour(_ rep: NSBitmapImageRep, _ h: EditorHarness, y: CGFloat) -> NSColor {
        color(rep, atViewPoint: NSPoint(x: h.textView.bounds.maxX - 24, y: y), in: h)
    }

    /// `c` drawn with its own alpha over `page`.
    private func over(_ c: RGBA, _ page: NSColor) -> NSColor {
        let p = page.usingColorSpace(.sRGB)!
        return NSColor(srgbRed: CGFloat(c.r * c.a) + p.redComponent * CGFloat(1 - c.a), green: CGFloat(c.g * c.a) + p.greenComponent * CGFloat(1 - c.a),
                       blue: CGFloat(c.b * c.a) + p.blueComponent * CGFloat(1 - c.a), alpha: 1)
    }

    /// Mean colour and count of the pixels in `r` that differ clearly from `page`.
    private func ink(_ rep: NSBitmapImageRep, in r: NSRect, page: NSColor, _ h: EditorHarness, threshold: CGFloat = 0.3) -> (count: Int, mean: NSColor) {
        var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0, n = 0
        var y = r.minY
        while y < r.maxY {
            var x = r.minX
            while x < r.maxX {
                let c = color(rep, atViewPoint: NSPoint(x: x, y: y), in: h)
                if distance(c, page) > threshold { red += c.redComponent; green += c.greenComponent; blue += c.blueComponent; n += 1 }
                x += 0.5
            }
            y += 0.5
        }
        guard n > 0 else { return (0, .clear) }
        return (n, NSColor(srgbRed: red / CGFloat(n), green: green / CGFloat(n), blue: blue / CGFloat(n), alpha: 1))
    }

    func testTheLabelIsDrawnOnTheMarkerLineInTheCalloutColourInEveryBuiltInTheme() throws {
        for theme in ThemeCatalog.builtIn {
            let h = calloutHarness(dark: theme.appearance == .dark, theme: theme.id)
            let p = h.coordinator.styler.palette
            XCTAssertEqual(p, theme.palette, "\(theme.id): the editor uses the theme")
            let marker = h.index(of: "[!NOTE]")
            let label = try labelRect(h, at: marker), line = fragment(h, at: marker)
            XCTAssertGreaterThanOrEqual(label.minY, line.minY - 1, "\(theme.id): the label is on the marker line")
            XCTAssertLessThanOrEqual(label.maxY, line.maxY + 1, theme.id)
            let rep = render(h)
            let page = renderedPageColour(rep, h, y: line.midY)
            let expected = p.calloutColor(.note).nsColor
            let all = ink(rep, in: label, page: page, h)
            XCTAssertGreaterThan(all.count, 80, "\(theme.id): the icon and the name leave ink")
            XCTAssertLessThan(distance(all.mean, expected), distance(all.mean, p.text.nsColor), "\(theme.id): the ink is the callout colour, not the text colour")
            let icon = NSRect(x: label.minX, y: label.minY, width: label.height, height: label.height)
            let name = NSRect(x: label.maxX - 20, y: label.minY, width: 20, height: label.height)
            XCTAssertGreaterThan(ink(rep, in: icon, page: page, h).count, 20, "\(theme.id): icon ink")
            XCTAssertGreaterThan(ink(rep, in: name, page: page, h).count, 10, "\(theme.id): name ink")
            // The label starts where the body text starts (the line's own `> ` is hidden on both lines), so it follows the text origin.
            let bodyGlyph = lm(h).glyphIndexForCharacter(at: h.index(of: "body"))
            let bodyX = lm(h).boundingRect(forGlyphRange: NSRange(location: bodyGlyph, length: 1), in: h.textView.textContainer!).minX + h.textView.textContainerOrigin.x
            XCTAssertEqual(label.minX, bodyX, accuracy: 1.5, "\(theme.id): the label starts at the text origin")
            // Left of the label there is only the bar.
            let left = NSRect(x: line.minX + 8, y: line.minY + 4, width: max(0, label.minX - line.minX - 12), height: line.height - 8)
            XCTAssertEqual(ink(rep, in: left, page: page, h).count, 0, "\(theme.id): nothing between the bar and the label")
        }
    }

    func testTheTitleStartsAfterTheLabelInEveryFont() throws {
        for font in FontChoice.allCases {
            let h = calloutHarness(font: font)
            let marker = h.index(of: "[!NOTE]")
            let label = try labelRect(h, at: marker)
            let layout = lm(h)
            let o = h.textView.textContainerOrigin
            let glyph = layout.glyphIndexForCharacter(at: h.index(of: "My title"))
            let title = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: h.textView.textContainer!).offsetBy(dx: o.x, dy: o.y)
            XCTAssertGreaterThanOrEqual(title.minX, label.maxX + 3, "\(font): the title's first glyph starts clear of the label (\(title.minX) vs \(label.maxX))")
            XCTAssertLessThan(title.minX, label.maxX + 40, "\(font): …and not far from it")
        }
    }

    /// An offscreen bitmap does not reproduce an exact colour (the page and the ink both shift a little), so a drawn colour is told
    /// from another by which it is closer to, and by how close.
    private func isCloser(_ c: NSColor, to a: NSColor, than b: NSColor) -> Bool { distance(c, a) < distance(c, b) && distance(c, a) < 0.4 }

    func testFirstBarLevelIsTheCalloutColourAndANestedQuotesSecondBarKeepsTheQuoteColour() throws {
        for theme in ThemeCatalog.builtIn {
            let h = calloutHarness(dark: theme.appearance == .dark, theme: theme.id)
            let p = h.coordinator.styler.palette
            let rep = render(h)
            let callout = p.calloutColor(.note).nsColor
            func bar(_ word: String, level: Int) -> NSColor {
                let line = fragment(h, at: h.index(of: word))
                return color(rep, atViewPoint: NSPoint(x: line.minX + 3.5 + CGFloat(level - 1) * 16, y: line.midY), in: h)
            }
            let page = renderedPageColour(rep, h, y: fragment(h, at: h.index(of: "body")).midY)
            let quote = over(p.quoteBar, page)
            // The attributes carry the exact colours (the layout manager draws what they say) …
            XCTAssertEqual(h.attrs(at: h.index(of: "body"))[.dwCalloutBar] as? NSColor, callout, "\(theme.id): the callout colour, exactly")
            XCTAssertEqual(h.attrs(at: h.index(of: "nested"))[.dwQuoteBarColor] as? NSColor, p.quoteBar.nsColor, "\(theme.id): the quote colour, exactly")
            // … and the pixels show them where they belong.
            for word in ["[!NOTE]", "body", "nested"] {
                XCTAssertTrue(isCloser(bar(word, level: 1), to: callout, than: quote), "\(theme.id): level 1 of the \(word) line is the callout colour")
            }
            XCTAssertTrue(isCloser(bar("nested", level: 2), to: quote, than: callout), "\(theme.id): the nested quote's own bar is the ordinary quote colour")
            XCTAssertTrue(isCloser(bar("plain quote", level: 1), to: quote, than: callout), "\(theme.id): a plain quote keeps the quote colour")
            XCTAssertGreaterThan(distance(callout, quote), 0.05, "\(theme.id): …and the two differ")
        }
    }

    func testNoLabelWhileTheCaretIsOnTheMarkerLine() throws {
        let h = calloutHarness()
        let marker = h.index(of: "[!NOTE]")
        XCTAssertNotNil(lm(h).calloutLabelRect(forCharacterAt: marker))
        XCTAssertNil(lm(h).calloutLabelRect(forCharacterAt: marker + 1), "only the first character carries it")
        XCTAssertNil(lm(h).calloutLabelRect(forCharacterAt: h.index(of: "body")))
        h.select(marker + 3)
        XCTAssertNil(lm(h).calloutLabelRect(forCharacterAt: marker), "the literal marker shows instead")
        h.select(h.textView.string.utf16.count)
        XCTAssertNotNil(lm(h).calloutLabelRect(forCharacterAt: marker), "…and the label returns")
    }

    func testAMarkerLineWithoutATitleStillDrawsItsLabelAndKeepsItsHeight() throws {
        let h = calloutHarness(text: "intro\n\n> [!CAUTION]\n> body\n\nend\n")
        let marker = h.index(of: "[!CAUTION]")
        let label = try labelRect(h, at: marker), line = fragment(h, at: marker), body = fragment(h, at: h.index(of: "body"))
        XCTAssertGreaterThan(line.height, body.height * 0.9)
        let rep = render(h)
        let page = renderedPageColour(rep, h, y: line.midY)
        XCTAssertGreaterThan(ink(rep, in: label, page: page, h).count, 80)
    }

    func testAThemeSwitchRepaintsTheBarAndTheLabel() throws {
        let h = calloutHarness(theme: "downwrite-light")
        let marker = h.index(of: "[!NOTE]")
        let line = fragment(h, at: marker)
        let barPoint = NSPoint(x: line.minX + 3.5, y: line.midY)
        func barColour(_ rep: NSBitmapImageRep) -> NSColor { color(rep, atViewPoint: barPoint, in: h) }
        func labelMean(_ rep: NSBitmapImageRep) throws -> NSColor {
            ink(rep, in: try labelRect(h, at: marker), page: renderedPageColour(rep, h, y: line.midY), h).mean
        }
        func settings(light: String, dark: String) -> EditorSettings {
            EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720, lightTheme: light, darkTheme: dark)
        }
        let light = ThemeCatalog.palette(id: "downwrite-light", for: .light).calloutColor(.note).nsColor
        XCTAssertEqual(h.attrs(at: h.index(of: "body"))[.dwCalloutBar] as? NSColor, light)
        let oldBar = barColour(render(h))

        // Another theme of the same appearance: the attributes (what the layout manager draws) take the new colour.
        h.coordinator.update(text: h.textView.string, settings: settings(light: "catppuccin-latte", dark: "catppuccin-mocha"))
        let latte = ThemeCatalog.palette(id: "catppuccin-latte", for: .light).calloutColor(.note).nsColor
        XCTAssertEqual(h.attrs(at: h.index(of: "body"))[.dwCalloutBar] as? NSColor, latte, "the bar follows the theme")
        XCTAssertEqual((h.attrs(at: marker)[.dwCallout] as? CalloutMark)?.color, latte, "…and so does the label")
        XCTAssertNotEqual(latte, light)

        // The other appearance: the pixels change too.
        h.window.appearance = NSAppearance(named: .darkAqua)
        h.coordinator.appearanceDidChange()
        let mocha = ThemeCatalog.palette(id: "catppuccin-mocha", for: .dark).calloutColor(.note).nsColor
        XCTAssertEqual(h.attrs(at: h.index(of: "body"))[.dwCalloutBar] as? NSColor, mocha)
        let rep = render(h)
        XCTAssertTrue(isCloser(barColour(rep), to: mocha, than: light), "the bar is drawn in the new colour")
        XCTAssertGreaterThan(distance(barColour(rep), oldBar), 0.05, "…which is not the old one")
        XCTAssertEqual((h.attrs(at: marker)[.dwCallout] as? CalloutMark)?.color, mocha, "the label takes the colour too")
        let mocha_ = ThemeCatalog.palette(id: "catppuccin-mocha", for: .dark)
        XCTAssertTrue(isCloser(try labelMean(rep), to: mocha, than: mocha_.text.nsColor), "…and is drawn in it, not in the text colour")
    }

    func testAFoldedCalloutLeavesNoInkAndNoHole() throws {
        let text = "# Head\n\nintro\n\n> [!NOTE] Title\n> body\n\n# Next\n"
        let h = calloutHarness(text: text)
        let before = rect(of: NSRange(location: h.index(of: "Next"), length: 4), in: h).minY - rect(of: NSRange(location: h.index(of: "Head"), length: 4), in: h).minY
        h.coordinator.setFoldState(folded(h, 1))
        h.textView.layoutManager?.ensureLayout(for: h.textView.textContainer!)
        XCTAssertNil(lm(h).calloutLabelRect(forCharacterAt: h.index(of: "[!NOTE]")), "a hidden line draws no label")
        let head = rect(of: NSRange(location: h.index(of: "Head"), length: 4), in: h), next = rect(of: NSRange(location: h.index(of: "Next"), length: 4), in: h)
        XCTAssertLessThan(next.minY - head.minY, before / 3, "the heading below follows directly")
        let strip = NSRect(x: h.textView.textContainerOrigin.x, y: head.maxY + 12, width: 600, height: max(0, next.minY - head.maxY - 16))
        XCTAssertEqual(inkPoints(render(h), in: strip, h).count, 0, "nothing is drawn where the callout was")
    }

    func testEveryKindsIconIsADifferentShapeEvenInOneColour() throws {
        let side = 48
        func alpha(_ kind: CalloutKind) throws -> [CGFloat] {
            let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
                                                     hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = context
            CalloutIcon.draw(kind, in: NSRect(x: 0, y: 0, width: side, height: side), color: .black)
            NSGraphicsContext.restoreGraphicsState()
            return (0..<side * side).map { rep.colorAt(x: $0 % side, y: $0 / side)?.alphaComponent ?? 0 }
        }
        XCTAssertEqual(CalloutKind.allCases.count, 15)
        XCTAssertEqual(Set(CalloutKind.allCases.map(CalloutIcon.symbolName)).count, 15, "fifteen different symbols")
        var shapes: [CalloutKind: [CGFloat]] = [:]
        for kind in CalloutKind.allCases {
            XCTAssertNotNil(NSImage(systemSymbolName: CalloutIcon.symbolName(for: kind), accessibilityDescription: nil), "\(kind)'s symbol exists")
            let a = try alpha(kind)
            shapes[kind] = a
            let covered = CGFloat(a.filter { $0 > 0.5 }.count) / CGFloat(a.count)
            XCTAssertGreaterThan(covered, 0.05, "\(kind) draws something")
            XCTAssertLessThan(covered, 0.6, "\(kind) is an outline, not a block")
        }
        let kinds = CalloutKind.allCases
        for i in kinds.indices {
            for j in kinds.indices where j > i {
                let a = shapes[kinds[i]]!, b = shapes[kinds[j]]!
                let differing = CGFloat(zip(a, b).filter { abs($0 - $1) > 0.3 }.count) / CGFloat(a.count)
                XCTAssertGreaterThanOrEqual(differing, 0.05, "\(kinds[i]) and \(kinds[j]) differ in at least 5 % of the icon square (\(differing))")
            }
        }
    }

    // MARK: Footnotes (R7, R8)

    /// A hidden reference is drawn as its number where the reference was, in the link colour; the definition's token as `1.` in the
    /// footnote colour. Told apart from the text colour by which one the ink is closer to (an offscreen bitmap shifts every colour).
    func testAHiddenReferenceAndItsTokenAreDrawnAsTheNumber() throws {
        let h = EditorHarness(text: "Hello[^1] world\n\n[^1]: The note.\n\nend\n", size: NSSize(width: 900, height: 500))
        makeKey(h)
        h.select(h.textView.string.utf16.count)
        let p = h.coordinator.styler.palette
        let o = h.textView.textContainerOrigin
        let ref = h.index(of: "[^1]")
        let box = try XCTUnwrap(lm(h).footnoteRect(forCharacterAt: ref)).offsetBy(dx: o.x, dy: o.y)
        let line = fragment(h, at: ref)
        let token0 = try XCTUnwrap(lm(h).footnoteRect(forCharacterAt: h.index(of: "[^1]:")))
        XCTAssertLessThan(box.minY - line.minY, token0.offsetBy(dx: o.x, dy: o.y).minY - fragment(h, at: h.index(of: "[^1]:")).minY,
                          "the reference's number sits higher in its line than the token's")
        addTeardownBlock { @MainActor in h.window.isReleasedWhenClosed = false; h.window.close() }
        let rep = render(h)
        let page = renderedPageColour(rep, h, y: line.midY)
        let number = ink(rep, in: box, page: page, h)
        XCTAssertGreaterThan(number.count, 6, "the number leaves ink")
        XCTAssertLessThan(distance(number.mean, p.link.nsColor), distance(number.mean, p.text.nsColor), "in the link colour (\(number.mean))")

        let token = h.index(of: "[^1]:")
        let tokenBox = try XCTUnwrap(lm(h).footnoteRect(forCharacterAt: token)).offsetBy(dx: o.x, dy: o.y)
        let label = ink(rep, in: tokenBox, page: renderedPageColour(rep, h, y: tokenBox.midY), h)
        XCTAssertGreaterThan(label.count, 6, "the token is drawn as its number")
        XCTAssertLessThan(distance(label.mean, p.accent.nsColor), distance(label.mean, p.secondaryText.nsColor), "in the footnote colour (\(label.mean))")

        // Revealed: the literal text, in the footnote colour, and no number.
        h.select(ref + 1)
        XCTAssertNil(lm(h).footnoteRect(forCharacterAt: ref))
        let literal = rect(of: NSRange(location: ref, length: 4), in: h)
        let text = ink(render(h), in: literal, page: page, h)
        XCTAssertGreaterThan(text.count, number.count, "the four characters leave more ink than the number did")
    }

    // MARK: Emoji (E3)

    private func emojiHarness(_ text: String) -> EditorHarness {
        let h = EditorHarness(text: text, size: NSSize(width: 900, height: 760))
        closeWhenDone(h)
        makeKey(h)
        h.select(h.textView.string.utf16.count)             // (away from every shortcode: a caret on one shows its text)
        lm(h).ensureLayout(for: h.textView.textContainer!)
        return h
    }

    /// The emoji's rectangle in view coordinates.
    private func emojiRect(_ h: EditorHarness, at index: Int) throws -> NSRect {
        let o = h.textView.textContainerOrigin
        return try XCTUnwrap(lm(h).emojiRect(forCharacterAt: index), "no emoji at \(index)").offsetBy(dx: o.x, dy: o.y)
    }

    func testTheEmojiIsDrawnInsideItsRectangleAndTheTextAfterItStartsAtItsRightEdge() throws {
        let h = emojiHarness("intro\n\nParty :tada:! and :rocket: end\n\nlast\n")
        let rep = render(h)
        for (name, after) in [(":tada:", "!"), (":rocket:", " end")] {
            let at = h.index(of: name)
            let box = try emojiRect(h, at: at), line = fragment(h, at: at)
            XCTAssertGreaterThan(box.width, 12, "\(name): about a square at 17 pt")
            XCTAssertGreaterThanOrEqual(box.minY, line.minY - 1, "\(name): on its line")
            XCTAssertLessThanOrEqual(box.maxY, line.maxY + 1, name)
            let next = rect(of: NSRange(location: h.index(of: after), length: 1), in: h)
            XCTAssertGreaterThanOrEqual(next.minX, box.maxX - 0.01, "\(name): the next glyph starts at or after the emoji's right edge")
            XCTAssertLessThan(next.minX, box.maxX + 2, "\(name): …and right there (the hidden characters take next to nothing)")
            XCTAssertGreaterThan(inkPoints(rep, in: box, h).count, 150, "\(name): the emoji leaves ink")
        }
        XCTAssertNil(lm(h).emojiRect(forCharacterAt: h.index(of: ":tada:") + 1), "only the first character carries it")
        XCTAssertNil(lm(h).emojiRect(forCharacterAt: h.index(of: "Party")))
    }

    func testALineHoldingOnlyAShortcodeKeepsTheBodyLineHeightAndAllItsInkIsTheEmoji() throws {
        let h = emojiHarness("intro\n\n:tada:\n\nbody text\n")
        let at = h.index(of: ":tada:")
        let line = fragment(h, at: at), body = fragment(h, at: h.index(of: "body"))
        XCTAssertEqual(line.height, body.height, accuracy: 0.5, "the line keeps the body line height")
        let box = try emojiRect(h, at: at)
        let rep = render(h)
        let inside = inkPoints(rep, in: box.insetBy(dx: -1, dy: -1), h).count
        let all = inkPoints(rep, in: NSRect(x: line.minX, y: line.minY, width: 600, height: line.height), h).count
        XCTAssertGreaterThan(inside, 150)
        XCTAssertGreaterThanOrEqual(Double(inside), Double(all) * 0.98, "the line's ink is the emoji, inside its rectangle (\(inside) of \(all))")
        h.select(at + 2)
        XCTAssertNil(lm(h).emojiRect(forCharacterAt: at), "with the caret on it the shortcode shows instead")
    }
}

import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// The `[TOC]` placeholder drawn as a card: rows from the headings, reveal on the caret, live updates, clicks, accessibility, the
/// source view and folds, and that typing elsewhere leaves it alone. Created by okooo5km(十里).
@MainActor
final class TOCCardTests: XCTestCase {
    private let doc = "# One\n\n## Two\n\n[TOC]\n\n### Three\n\nBody paragraph.\n"

    /// Every window these tests open is closed when the test ends (the harness leaves it on the desktop).
    private func harness(_ text: String) -> EditorHarness {
        let h = EditorHarness(text: text, size: NSSize(width: 900, height: 700))
        let window = h.window
        addTeardownBlock { @MainActor in
            window.isReleasedWhenClosed = false
            window.close()
        }
        return h
    }

    private func make(_ text: String? = nil) -> EditorHarness {
        let h = harness(text ?? doc)
        h.pinColumnWidth()
        h.select(h.index(of: "Body"))
        return h
    }

    private func card(_ h: EditorHarness) -> TOCCardView? { h.coordinator.tocOverlay.cards.first }
    private func settled(_ h: EditorHarness) async -> [String] {
        var found: [String] = []
        _ = await waitUntil(timeout: 8) { found = h.coordinator.tocOverlay.layoutProblems(); return found.isEmpty && !(self.card(h)?.isHidden ?? true) }
        return found
    }

    /// A real mouse-down on the card at `point` (card coordinates). The card does not call `super`, so no mouse tracking can hang.
    private func click(_ h: EditorHarness, _ c: TOCCardView, at point: NSPoint) {
        let e = NSEvent.mouseEvent(with: .leftMouseDown, location: c.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                   windowNumber: h.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        c.mouseDown(with: e)
    }

    func testCardListsTheHeadingsUnderTheCollapsedLine() async throws {
        let h = make()
        let c = try XCTUnwrap(card(h))
        XCTAssertFalse(c.isHidden)
        XCTAssertEqual(c.rows.map(\.title), ["One", "Two", "Three"])
        XCTAssertEqual(c.rows.map(\.depth), [0, 1, 2])
        _ = await settled(h)                       // (a card is in the text view once it is placed near the screen: stage 5)
        XCTAssertEqual(c.superview, h.textView)
        XCTAssertEqual(c.accessibilityLabel(), "Table of contents")
        let line = h.coordinator.analysis.tocBlocks[0].line
        XCTAssertEqual(h.coordinator.preview.heights[line] ?? 0, c.reservedHeight, accuracy: 0.01, "the text reserves the card's room")
        XCTAssertTrue(h.coordinator.preview.collapsed.contains(line))
        XCTAssertTrue(h.isHidden(at: h.index(of: "[TOC]") + 1), "the literal [TOC] is hidden")
        let problems = await settled(h)
        XCTAssertEqual(problems, [], "the card sits directly under its line")
    }

    func testCaretOnTheLineRevealsTheSourceAndHidesTheCard() async throws {
        let h = make()
        _ = await settled(h)
        let c = try XCTUnwrap(card(h))
        h.select(h.index(of: "[TOC]") + 2)
        XCTAssertTrue(c.isHidden)
        XCTAssertFalse(h.isHidden(at: h.index(of: "[TOC]") + 1), "the source shows")
        let line = h.coordinator.analysis.tocBlocks[0].line
        XCTAssertNil(h.coordinator.preview.heights[line], "no room is reserved while the card is hidden")
        XCTAssertEqual(h.paragraph(at: h.index(of: "[TOC]")).paragraphSpacing, 0, accuracy: 0.01)
        h.select(h.index(of: "Body"))
        XCTAssertFalse(c.isHidden, "the card is back when the caret leaves")
        XCTAssertEqual(h.paragraph(at: h.index(of: "[TOC]")).paragraphSpacing, c.reservedHeight, accuracy: 0.01)
        let problems = await settled(h)
        XCTAssertEqual(problems, [])
    }

    func testAddingAHeadingAddsARow() async throws {
        let h = make()
        let c = try XCTUnwrap(card(h))
        let before = c.reservedHeight
        h.select(h.textView.string.utf16.count)
        h.type("\n## Four\n")
        XCTAssertEqual(c.rows.map(\.title), ["One", "Two", "Three", "Four"])
        XCTAssertEqual(c.reservedHeight, before + c.rowHeight, accuracy: 0.01)
        let problems = await settled(h)
        XCTAssertEqual(problems, [], "still directly under the line after the height changed")
    }

    func testNoHeadingsShowsOneMutedLine() async throws {
        let h = make("[TOC]\n\nJust text.\n")
        h.select(h.index(of: "Just"))
        let c = try XCTUnwrap(card(h))
        XCTAssertTrue(c.rows.isEmpty)
        XCTAssertEqual(c.lineCount, 1)
        XCTAssertGreaterThan(c.reservedHeight, 0)
        XCTAssertFalse(c.isHidden)
    }

    func testClickingARowMovesTheCaretToTheHeadingLineEnd() async throws {
        let h = make()
        _ = await settled(h)
        let c = try XCTUnwrap(card(h))
        c.frame.size.width = 600
        for (k, title) in ["One", "Two", "Three"].enumerated() {
            click(h, c, at: NSPoint(x: 40, y: c.rowRect(k).midY))
            let heading = h.coordinator.analysis.headings[k]
            XCTAssertEqual(h.textView.selectedRange(), NSRange(location: NSMaxRange(heading.range), length: 0), "row \(title)")
        }
    }

    func testClickingTheCardOutsideRowsPutsTheCaretOnThePlaceholder() async throws {
        let h = make()
        _ = await settled(h)
        let c = try XCTUnwrap(card(h))
        click(h, c, at: NSPoint(x: 40, y: c.bounds.height - 2))
        XCTAssertEqual(h.textView.selectedRange().location, h.index(of: "[TOC]"))
        XCTAssertTrue(c.isHidden, "the source shows")
    }

    func testRowsAreAccessibilityButtonsThatPress() async throws {
        let h = make()
        let c = try XCTUnwrap(card(h))
        let kids = try XCTUnwrap(c.accessibilityChildren()) as? [NSAccessibilityElement] ?? []
        XCTAssertEqual(kids.map { $0.accessibilityLabel() }, ["One", "Two", "Three"])
        XCTAssertTrue(kids.allSatisfy { $0.accessibilityRole() == .button })
        XCTAssertTrue(kids[1].accessibilityPerformPress())
        XCTAssertEqual(h.textView.selectedRange().location, NSMaxRange(h.coordinator.analysis.headings[1].range))
    }

    /// VoiceOver puts its cursor where AppKit says a row is on the screen, and AppKit works that out from the frame in the parent's
    /// space, which has its origin at the bottom left though the card is flipped: the rows were reported mirrored top to bottom.
    func testVoiceOverFindsEachRowWhereItIsDrawn() async throws {
        let h = make()
        let c = try XCTUnwrap(card(h))
        _ = await settled(h)
        XCTAssertEqual(c.superview, h.textView)
        let kids = try XCTUnwrap(c.accessibilityChildren() as? [TOCRowElement])
        XCTAssertEqual(kids.count, 3)
        for (k, kid) in kids.enumerated() {
            let drawn = NSAccessibility.screenRect(fromView: c, rect: c.rowRect(k))
            let told = kid.accessibilityFrame()
            XCTAssertEqual(told.minX, drawn.minX, accuracy: 0.5, "row \(k)")
            XCTAssertEqual(told.minY, drawn.minY, accuracy: 0.5, "row \(k)")
            XCTAssertEqual(told.width, drawn.width, accuracy: 0.5, "row \(k)")
            XCTAssertEqual(told.height, drawn.height, accuracy: 0.5, "row \(k)")
        }
        XCTAssertGreaterThan(kids[0].accessibilityFrame().minY, kids[2].accessibilityFrame().minY, "the first row is the highest on the screen")
    }

    func testRowsHaveAPointingHandCursorRect() throws {
        let h = make()
        let c = try XCTUnwrap(card(h))
        XCTAssertEqual(c.rowRect(1).height, c.rowHeight)
        XCTAssertEqual(c.rowRect(1).minY - c.rowRect(0).minY, c.rowHeight, accuracy: 0.01)
    }

    func testSourceViewShowsNoCard() async throws {
        let h = make()
        _ = await settled(h)
        h.coordinator.setSourceMode(true)
        XCTAssertTrue(h.coordinator.tocOverlay.cards.isEmpty)
        XCTAssertFalse(h.textView.subviews.contains { $0 is TOCCardView })
        h.coordinator.setSourceMode(false)
        XCTAssertEqual(h.coordinator.tocOverlay.cards.count, 1)
        XCTAssertFalse(h.coordinator.tocOverlay.cards[0].isHidden)
    }

    func testAFoldedPlaceholderLineShowsNoCard() async throws {
        let h = harness("# A\n\n[TOC]\n\ntext\n\n# B\n\nmore\n")
        h.select(h.index(of: "more"))
        let c = try XCTUnwrap(card(h))
        XCTAssertFalse(c.isHidden)
        let region = try XCTUnwrap(h.coordinator.analysis.foldRegions.first { $0.headerLines.lowerBound == 0 })
        h.coordinator.setFoldState(FoldState().toggled(region))
        XCTAssertTrue(c.isHidden, "the fold hides the card")
        XCTAssertTrue(h.coordinator.tocOverlay.reservedHeights().isEmpty)
        h.coordinator.setFoldState(FoldState())
        XCTAssertFalse(c.isHidden, "opening the fold brings it back")
        XCTAssertEqual(c.rows.map(\.title), ["A", "B"], "a heading inside a fold is still listed")
    }

    func testTypingBelowChangesNothingForTheCard() async throws {
        let h = make()
        _ = await settled(h)
        let c = try XCTUnwrap(card(h))
        let frame = c.frame, height = c.reservedHeight, rows = c.rows
        let line = h.coordinator.analysis.tocBlocks[0].line
        let tocStart = h.index(of: "[TOC]")
        h.select(h.textView.string.utf16.count - 1)
        let edits = h.recordEdits { h.type("abc") }
        XCTAssertTrue(edits.allSatisfy { $0.location >= h.index(of: "Body") }, "nothing outside the typed paragraph is written: \(edits)")
        XCTAssertTrue(edits.allSatisfy { NSMaxRange($0) <= h.textView.string.utf16.count })
        XCTAssertTrue(edits.allSatisfy { $0.location > tocStart + 5 })
        XCTAssertEqual(c.rows, rows)
        XCTAssertEqual(c.reservedHeight, height)
        XCTAssertEqual(h.coordinator.preview.heights[line], height)
        _ = await settled(h)
        XCTAssertEqual(c.frame, frame)
    }

    func testTwoPlaceholdersShowTheSameList() async throws {
        let h = make("# One\n\n[TOC]\n\n## Two\n\n[toc]\n\nend\n")
        h.select(h.index(of: "end"))
        XCTAssertEqual(h.coordinator.tocOverlay.cards.count, 2)
        XCTAssertEqual(h.coordinator.tocOverlay.cards.map { $0.rows.map(\.title) }, [["One", "Two"], ["One", "Two"]])
    }

    // MARK: Drawing only what is visible (E4a)

    /// A card on its own (no window, no editor): 62 rows at several depths, among them a blank heading, titles too long for the
    /// column and titles in scripts the body font does not have.
    private func standaloneCard(rows count: Int = 62, palette: Palette = .palette(for: .light), size: CGFloat = 15) -> TOCCardView {
        var text = ""
        for k in 0..<count {
            let level = [1, 2, 3, 3, 2, 4][k % 6]
            let title: String
            switch k % 9 {
            case 3: title = "Section \(k) 标题 with 日本語 and an emoji 🎉"
            case 5: title = ""
            case 7: title = "A very long heading that cannot fit the column however wide it is made, number \(k), " + String(repeating: "and on ", count: 30)
            case 8: title = "ภาษาไทย ทดสอบ \(k) Ấ g̈ y̧"
            default: title = "Heading \(k) of the document"
            }
            text += String(repeating: "#", count: level) + " " + title + "\n\nbody\n\n"
        }
        let rows = MarkdownAnalyzer.analyze(text).tableOfContents.rows
        XCTAssertEqual(rows.count, count)
        let card = TOCCardView(palette: palette, font: .systemFont(ofSize: size))
        card.apply(rows: rows, palette: palette, font: .systemFont(ofSize: size))
        card.frame = NSRect(x: 0, y: 0, width: 720, height: card.cardHeight)
        return card
    }

    /// The card drawn into a bitmap of its own size at `scale`, one `drawCard(_:)` per rect with the context clipped to it (what
    /// AppKit does for a partial redraw). The bitmap's bytes.
    private func render(_ card: TOCCardView, rects: [NSRect], scale: Int = 1) throws -> [UInt8] {
        let w = Int(card.bounds.width) * scale, h = Int(card.bounds.height) * scale
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32))
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        let cg = context.cgContext
        cg.translateBy(x: 0, y: CGFloat(h))
        cg.scaleBy(x: CGFloat(scale), y: -CGFloat(scale))
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        for rect in rects {
            cg.saveGState()
            cg.clip(to: rect)
            card.drawCard(rect)
            cg.restoreGState()
        }
        NSGraphicsContext.current?.flushGraphics()
        return Array(UnsafeBufferPointer(start: rep.bitmapData, count: w * h * 4))
    }

    /// Horizontal strips `height` tall covering the card from `offset` (a first, shorter strip above it when it is not 0).
    private func strips(of card: TOCCardView, height: CGFloat, offset: CGFloat = 0) -> [NSRect] {
        var out: [NSRect] = [], y: CGFloat = 0
        if offset > 0 { out.append(NSRect(x: 0, y: 0, width: card.bounds.width, height: offset)); y = offset }
        while y < card.bounds.height {
            out.append(NSRect(x: 0, y: y, width: card.bounds.width, height: min(height, card.bounds.height - y)))
            y += height
        }
        return out
    }

    private func firstDifference(_ a: [UInt8], _ b: [UInt8], width: Int) -> String {
        guard a.count == b.count else { return "sizes differ: \(a.count) and \(b.count) bytes" }
        guard let k = a.indices.first(where: { a[$0] != b[$0] }) else { return "equal" }
        let differing = stride(from: 0, to: a.count, by: 4).filter { a[$0..<$0 + 4] != b[$0..<$0 + 4] }.count
        return "\(differing) pixels differ, the first at x=\((k / 4) % width) y=\((k / 4) / width)"
    }

    func testAFullRedrawIsThePictureThatMeasuredEveryRow() throws {
        for palette in [Palette.palette(for: .light), Palette.palette(for: .dark)] {
            for scale in [1, 2] {
                let card = standaloneCard(palette: palette)
                let reference = standaloneCard(palette: palette)
                reference.measuresEveryRowOnDraw = true
                let old = try render(reference, rects: [reference.bounds], scale: scale)
                XCTAssertEqual(reference.rowsMeasured, 62, "the reference still measures every row")
                let new = try render(card, rects: [card.bounds], scale: scale)
                XCTAssertTrue(old.contains { $0 != old[0] }, "something was drawn")
                XCTAssertTrue(new == old, "a full redraw at \(scale)x: " + firstDifference(new, old, width: 720 * scale))
                let again = try render(card, rects: [card.bounds], scale: scale)
                XCTAssertTrue(again == old, "and a second one, from the sizes it kept: " + firstDifference(again, old, width: 720 * scale))
                XCTAssertEqual(card.rowsMeasured, 62, "each row measured once for the two")
            }
        }
        let empty = TOCCardView(palette: .palette(for: .light), font: .systemFont(ofSize: 15))
        empty.frame = NSRect(x: 0, y: 0, width: 720, height: empty.cardHeight)
        let reference = TOCCardView(palette: .palette(for: .light), font: .systemFont(ofSize: 15))
        reference.frame = empty.frame
        reference.measuresEveryRowOnDraw = true
        let old = try render(reference, rects: [reference.bounds])
        XCTAssertTrue(try render(empty, rects: [empty.bounds]) == old, "the \"No headings\" card")
        XCTAssertTrue(try render(empty, rects: strips(of: empty, height: 5)) == old, "the \"No headings\" card in strips")
    }

    /// Strip redraws, whatever the strips' height and wherever they start against the rows, paint what the drawing that measured
    /// every row paints for the same strips; and each strip alone, drawn over nothing, likewise. (Strips against one full draw is
    /// not the measure: the old drawing itself differs there by a few glyph-edge pixels at strip boundaries, 12 of 1.26 million at
    /// 20 pt, because CoreText rasterises a clipped line a little differently. The test says so, so that it is known if it changes.)
    func testStripRedrawsAreWhatMeasuringEveryRowDrew() throws {
        for scale in [1, 2] {
            for (height, offset) in [(20, 0), (20, 7), (20, 13), (7, 0), (33, 5), (24, 10), (24, 0), (1, 0), (100, 3)] as [(CGFloat, CGFloat)] {
                let reference = standaloneCard()
                reference.measuresEveryRowOnDraw = true
                let rects = strips(of: reference, height: height, offset: offset)
                let old = try render(reference, rects: rects, scale: scale)
                let card = standaloneCard()
                let new = try render(card, rects: rects, scale: scale)
                XCTAssertTrue(new == old, "strips of \(height) pt from \(offset) at \(scale)x: " + firstDifference(new, old, width: 720 * scale))
                XCTAssertLessThanOrEqual(card.rowsMeasured, 62)
                // Close to the full picture too: every row is there (a missing row is hundreds of pixels).
                let full = try render(reference, rects: [reference.bounds], scale: scale)
                let differing = stride(from: 0, to: full.count, by: 4).filter { full[$0..<$0 + 4] != new[$0..<$0 + 4] }.count
                XCTAssertLessThan(differing, 250, "strips of \(height) pt from \(offset) at \(scale)x against one full draw")
            }
        }
        // Each strip on its own, on a card that has drawn nothing yet, against the same strip of the reference.
        let reference = standaloneCard()
        reference.measuresEveryRowOnDraw = true
        for strip in strips(of: reference, height: 20, offset: 9) {
            let card = standaloneCard()
            let new = try render(card, rects: [strip])
            let old = try render(reference, rects: [strip])
            XCTAssertTrue(new == old, "the strip at y=\(strip.minY): " + firstDifference(new, old, width: 720))
        }
    }

    /// A title in a font with a very tall line (its box is taller than the row) is still found by the strips beside its row.
    func testATitleTallerThanItsRowIsDrawnByTheStripsItReaches() throws {
        let font = try XCTUnwrap(NSFont(name: "Zapfino", size: 15))
        let rows = MarkdownAnalyzer.analyze((0..<12).map { "# Flourish \($0) gypsy\n\ntext\n\n" }.joined()).tableOfContents.rows
        func make() -> TOCCardView {
            let c = TOCCardView(palette: .palette(for: .light), font: font)
            c.apply(rows: rows, palette: .palette(for: .light), font: font)
            c.frame = NSRect(x: 0, y: 0, width: 720, height: c.cardHeight)
            return c
        }
        let reference = make()
        reference.measuresEveryRowOnDraw = true
        XCTAssertGreaterThan(("Flourish" as NSString).size(withAttributes: [.font: font]).height, reference.rowHeight, "the case is a line taller than the row")
        for height in [5, 20, 24] as [CGFloat] {
            let card = make()
            let old = try render(reference, rects: strips(of: reference, height: height))
            let new = try render(card, rects: strips(of: card, height: height))
            XCTAssertTrue(new == old, "strips of \(height) pt: " + firstDifference(new, old, width: 720))
        }
    }

    func testAStripMeasuresOnlyTheRowsItTouches() throws {
        let card = standaloneCard()
        XCTAssertEqual(card.rowHeight, 24)
        var most = 0
        for strip in strips(of: card, height: 20, offset: 11) where strip.height == 20 {
            let fresh = standaloneCard()
            _ = try render(fresh, rects: [strip])
            most = max(most, fresh.rowsMeasured)
            XCTAssertLessThanOrEqual(fresh.rowsMeasured, 3, "a 20 pt strip at y=\(strip.minY) measures at most 3 rows")
            XCTAssertLessThanOrEqual(fresh.rowsToDraw(in: strip).count, 3)
        }
        XCTAssertGreaterThan(most, 0, "and it does measure the ones it draws")
        // What was measured is kept: a scroll over the whole card measures each row once, a second pass none.
        _ = try render(card, rects: strips(of: card, height: 20))
        XCTAssertEqual(card.rowsMeasured, 62)
        _ = try render(card, rects: strips(of: card, height: 20, offset: 3))
        XCTAssertEqual(card.rowsMeasured, 62, "nothing is measured twice")
        // A rect off the rows measures nothing.
        let top = standaloneCard()
        _ = try render(top, rects: [NSRect(x: 0, y: -40, width: 720, height: 20), NSRect(x: 0, y: top.bounds.height + 30, width: 720, height: 20)])
        XCTAssertEqual(top.rowsMeasured, 0)
    }

    /// The sizes a card keeps follow the rows and the font, and a palette or a width needs none of them measured again.
    func testKeptSizesFollowTheRowsAndTheFont() throws {
        let card = standaloneCard()
        _ = try render(card, rects: [card.bounds])
        XCTAssertEqual(card.rowsMeasured, 62)
        func fresh(_ make: (TOCCardView) -> Void) throws -> [UInt8] {
            let c = standaloneCard()
            make(c)
            c.frame = NSRect(x: 0, y: 0, width: card.bounds.width, height: c.cardHeight)
            c.measuresEveryRowOnDraw = true
            return try render(c, rects: strips(of: c, height: 20))
        }
        let dark = Palette.palette(for: .dark)
        card.apply(rows: card.rows, palette: dark, font: card.font)
        var new = try render(card, rects: strips(of: card, height: 20))
        XCTAssertEqual(card.rowsMeasured, 62, "a palette measures nothing")
        var old = try fresh { $0.apply(rows: $0.rows, palette: dark, font: $0.font) }
        XCTAssertTrue(new == old, "the new palette: " + firstDifference(new, old, width: 720))

        card.frame.size.width = 400
        new = try render(card, rects: strips(of: card, height: 20))
        XCTAssertEqual(card.rowsMeasured, 62, "a width measures nothing")
        card.frame.size.width = 720

        let big = NSFont.systemFont(ofSize: 19)
        card.apply(rows: card.rows, palette: dark, font: big)
        card.frame.size.height = card.cardHeight
        new = try render(card, rects: strips(of: card, height: 20))
        XCTAssertEqual(card.rowsMeasured, 124, "a font measures every row again")
        old = try fresh { $0.apply(rows: $0.rows, palette: dark, font: big) }
        XCTAssertTrue(new == old, "the new font: " + firstDifference(new, old, width: 720))

        // Other titles in the same number of rows (the first heading renamed, the third too long now).
        let other = MarkdownAnalyzer.analyze((0..<62).map { "# \($0 == 0 ? "Renamed 标题" : $0 == 2 ? String(repeating: "long ", count: 80) : "Row \($0)")\n\nx\n\n" }.joined()).tableOfContents.rows
        card.apply(rows: other, palette: dark, font: big)
        new = try render(card, rects: strips(of: card, height: 20))
        XCTAssertEqual(card.rowsMeasured, 186, "new rows are measured")
        old = try fresh { $0.apply(rows: other, palette: dark, font: big) }
        XCTAssertTrue(new == old, "the new rows: " + firstDifference(new, old, width: 720))
    }

    /// Which heading a click selects, point by point down the card, is what the row rectangles say, before and after drawing
    /// (a strip draw must leave no state that a click reads).
    func testClickTargetsAreTheRowsFromEdgeToEdge() throws {
        let card = standaloneCard()
        var selected: [Int] = [], outside = 0
        card.onSelect = { selected.append($0) }
        card.onCardClick = { outside += 1 }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        addTeardownBlock { @MainActor in window.close() }
        window.contentView?.addSubview(card)
        func click(_ point: NSPoint) -> Int? {
            selected = []; outside = 0
            let e = NSEvent.mouseEvent(with: .leftMouseDown, location: card.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                       windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
            card.mouseDown(with: e)
            XCTAssertEqual(selected.count + outside, 1, "one answer per click at \(point)")
            return selected.first
        }
        func check(_ note: String) {
            let h = card.rowHeight, pad = TOCCardView.verticalPadding
            XCTAssertNil(click(NSPoint(x: 40, y: 0)), "top edge, \(note)")
            XCTAssertNil(click(NSPoint(x: 40, y: pad - 0.5)), "top padding, \(note)")
            XCTAssertEqual(click(NSPoint(x: 40, y: pad)), 0, "the first row starts at the padding, \(note)")
            XCTAssertNil(click(NSPoint(x: 40, y: card.bounds.height - pad)), "the bottom padding starts where the last row ends, \(note)")
            XCTAssertNil(click(NSPoint(x: 40, y: card.bounds.height - 1)), "bottom padding, \(note)")
            XCTAssertEqual(click(NSPoint(x: 40, y: card.bounds.height - pad - 0.5)), 61, "last row, \(note)")
            for k in [0, 1, 5, 30, 60, 61] {
                let r = card.rowRect(k)
                XCTAssertEqual(r, NSRect(x: 0, y: pad + CGFloat(k) * h, width: 720, height: h))
                XCTAssertEqual(click(NSPoint(x: 40, y: r.midY)), card.rows[k].id, "row \(k), \(note)")
                XCTAssertEqual(click(NSPoint(x: 1, y: r.minY)), card.rows[k].id, "row \(k) at its top edge and in the left padding, \(note)")
                XCTAssertEqual(click(NSPoint(x: 719, y: r.maxY - 0.25)), card.rows[k].id, "row \(k) just above its bottom edge, at the right, \(note)")
                if k < 61 { XCTAssertEqual(click(NSPoint(x: 300, y: r.maxY)), card.rows[k + 1].id, "between rows \(k) and \(k + 1) is the lower row, \(note)") }
            }
        }
        check("before any draw")
        _ = try render(card, rects: [NSRect(x: 0, y: 300, width: 720, height: 20)])
        check("after a strip was drawn")
        _ = try render(card, rects: [card.bounds])
        check("after a full draw")
    }

    /// VoiceOver's rows: one button per heading, labelled with its title, framed by its row, pressing selects it; the same
    /// whether or not the card has drawn (and whichever part of it).
    func testAccessibilityRowsAreTheSameWhateverWasDrawn() throws {
        let card = standaloneCard()
        var selected: [Int] = []
        card.onSelect = { selected.append($0) }
        func check(_ note: String) throws {
            let kids = try XCTUnwrap(card.accessibilityChildren() as? [TOCRowElement])
            XCTAssertEqual(kids.count, 62, note)
            XCTAssertEqual(kids.map { $0.accessibilityLabel() ?? "" }, card.rows.map { $0.title.isEmpty ? "Untitled" : $0.title }, note)
            XCTAssertTrue(kids.allSatisfy { $0.accessibilityRole() == .button }, note)
            XCTAssertTrue(kids.allSatisfy { ($0.accessibilityParent() as? TOCCardView) === card }, note)
            for (k, kid) in kids.enumerated() {
                XCTAssertEqual(kid.accessibilityFrameInParentSpace(), card.accessibilityRowRect(k), "row \(k)'s frame, \(note)")
            }
            selected = []
            XCTAssertTrue(kids[47].accessibilityPerformPress())
            XCTAssertEqual(selected, [card.rows[47].id], note)
            XCTAssertEqual(card.accessibilityLabel(), "Table of contents")
            XCTAssertEqual(card.accessibilityRole(), .group)
        }
        try check("before any draw")
        _ = try render(card, rects: [NSRect(x: 0, y: 500, width: 720, height: 20)])
        try check("after a strip was drawn")
        _ = try render(card, rects: [card.bounds])
        try check("after a full draw")
    }

    // MARK: Drawn by the text view (E4b)

    /// A view with a `draw(_:)` of its own is given its own backing store (12.9 MB for the card of `bench.md`); the card must have
    /// none, so that it is drawn into the text view's.
    func testTheCardHasNoDrawingOfItsOwn() {
        let draw = #selector(NSView.draw(_:))
        XCTAssertEqual(TOCCardView.instanceMethod(for: draw), NSView.instanceMethod(for: draw), "TOCCardView overrides draw(_:)")
        let palette = Palette.palette(for: .light)
        XCTAssertFalse(TOCCardView(palette: palette, font: .systemFont(ofSize: 15)).wantsLayer, "no layer of its own is asked for")
    }

    /// The text view drawn into a bitmap, and how many pixels of `rect` (its coordinates) are not the page's (the pixel at 2, 2).
    private func inked(_ h: EditorHarness, in rect: NSRect) -> (other: Int, total: Int) {
        let tv: EditorTextView = h.textView
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        let rep = tv.bitmapImageRepForCachingDisplay(in: tv.bounds)!
        tv.cacheDisplay(in: tv.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / tv.bounds.width
        let page = rep.colorAt(x: 2, y: 2)
        var other = 0, total = 0
        for y in stride(from: Int(rect.minY * scale) + 1, to: Int(rect.maxY * scale) - 1, by: 1) {
            for x in stride(from: Int(rect.minX * scale) + 1, to: Int(rect.maxX * scale) - 1, by: 1) {
                total += 1
                if rep.colorAt(x: x, y: y) != page { other += 1 }
            }
        }
        return (other, total)
    }

    func testTheTextViewDrawsTheCardInItsFrameAndOnlyWhileItShows() async throws {
        let h = make()
        _ = await settled(h)
        let c = try XCTUnwrap(card(h))
        XCTAssertEqual(c.superview, h.textView)
        let frame = c.frame
        // The inside of the card (clear of its rounded corners) is the card's fill and its titles: nothing of the page.
        let inside = frame.insetBy(dx: 14, dy: 4)
        var draws = h.textView.hostedCardDraws
        let shown = inked(h, in: inside)
        XCTAssertEqual(shown.other, shown.total, "the card covers its frame in the text view's own picture")
        XCTAssertGreaterThan(h.textView.hostedCardDraws, draws)
        // The first row holds its title's ink: pixels that are not the row's commonest colour (the fill).
        XCTAssertGreaterThan(titleInk(h, in: c.rowRect(0).offsetBy(dx: frame.minX, dy: frame.minY)), 40, "the first title is drawn")
        // Parked (a live resize): not drawn, the page shows.
        c.isParked = true
        draws = h.textView.hostedCardDraws
        XCTAssertEqual(inked(h, in: inside).other, 0, "a parked card is not drawn")
        XCTAssertEqual(h.textView.hostedCardDraws, draws)
        c.isParked = false
        XCTAssertEqual(inked(h, in: inside).other, shown.total)
        // Hidden (a fold, the caret on its line): not drawn.
        c.isHidden = true
        XCTAssertEqual(inked(h, in: inside).other, 0, "a hidden card is not drawn")
        c.isHidden = false
        // Out of the text view: not drawn.
        c.removeFromSuperview()
        XCTAssertEqual(inked(h, in: inside).other, 0, "a card that is not in the text view is not drawn")
        h.textView.addSubview(c)
        XCTAssertEqual(inked(h, in: inside).other, shown.total)
        // Just outside the frame the page shows: the card is drawn at its frame, not elsewhere.
        XCTAssertEqual(inked(h, in: NSRect(x: frame.minX, y: frame.maxY + 1, width: frame.width, height: 3)).other, 0)
    }

    private func titleInk(_ h: EditorHarness, in rect: NSRect) -> Int {
        let tv: EditorTextView = h.textView
        let rep = tv.bitmapImageRepForCachingDisplay(in: tv.bounds)!
        tv.cacheDisplay(in: tv.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / tv.bounds.width
        var counts: [String: Int] = [:]
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int((rect.minX + 14) * scale)..<Int((rect.minX + 200) * scale) { counts["\(String(describing: rep.colorAt(x: x, y: y)))", default: 0] += 1 }
        }
        return counts.values.reduce(0, +) - (counts.values.max() ?? 0)
    }

    /// Everything that changes the card's picture, its place or whether it shows asks the text view to draw the card's rectangle
    /// again: the text view does not know by itself (the card is not a view that draws).
    func testEveryChangeOfTheCardAsksTheTextViewToDrawItsRectangle() async throws {
        let h = make()
        _ = await settled(h)
        let c = try XCTUnwrap(card(h))
        var rects: [NSRect] = []
        h.textView.onCardInvalidated = { rects.append($0) }
        func covered(_ frame: NSRect) -> Bool { rects.contains { $0.contains(frame) } }
        func during(_ what: String, old: Bool = true, new: Bool = true, _ body: () -> Void, file: StaticString = #filePath, line: UInt = #line) async {
            let before = c.frame
            rects = []
            body()
            _ = await settled(h)
            if old { XCTAssertTrue(covered(before), "\(what): the card's rectangle before, \(before), is drawn again; asked for \(rects)", file: file, line: line) }
            if new { XCTAssertTrue(covered(c.frame), "\(what): the card's rectangle, \(c.frame), is drawn again; asked for \(rects)", file: file, line: line) }
        }
        // Its rows: a heading renamed (same number of rows, the card stays where it is).
        await during("a heading renamed") {
            h.select(h.index(of: "Three") + 5)
            h.type("s")
        }
        XCTAssertEqual(c.rows.map(\.title), ["One", "Two", "Threes"])
        // Its palette.
        await during("the appearance") {
            h.window.appearance = NSAppearance(named: .darkAqua)
            h.coordinator.appearanceDidChange()
        }
        // Its place: a line above it.
        let before = c.frame
        await during("a line typed above") {
            h.select(h.index(of: "## Two"))
            h.textView.insertText("words\n\n", replacementRange: NSRange(location: NSNotFound, length: 0))
        }
        XCTAssertGreaterThan(c.frame.minY, before.minY, "precondition: the card moved")
        // Whether it shows: the caret on its line and off it.
        await during("the caret on its line", new: false) { h.select(h.index(of: "[TOC]") + 2) }
        XCTAssertTrue(c.isHidden)
        rects = []
        h.select(h.index(of: "Body"))
        _ = await settled(h)
        XCTAssertTrue(covered(c.frame), "the caret off its line: \(rects)")
        // Parked and shown again.
        rects = []
        c.isParked = true
        XCTAssertTrue(covered(c.frame), "parked: \(rects)")
        rects = []
        c.isParked = false
        XCTAssertTrue(covered(c.frame), "shown again: \(rects)")
        // Taken out of the text view (the source view) and put back.
        let frame = c.frame
        rects = []
        c.removeFromSuperview()
        XCTAssertTrue(covered(frame), "taken out: \(rects)")
        rects = []
        h.textView.addSubview(c)
        XCTAssertTrue(covered(frame), "put back: \(rects)")
        // A new size alone.
        rects = []
        c.setFrameSize(NSSize(width: frame.width, height: frame.height + 28))
        XCTAssertTrue(covered(c.frame), "taller: \(rects)")
    }
}

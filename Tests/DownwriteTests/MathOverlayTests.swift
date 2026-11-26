import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// Display formulas' cards (plan step 5, D6): a `$$` block or a `math` fence collapses while the caret is outside and its formula is
/// drawn centred under it, natively; with the caret inside the source shows and the card stays under it, following the edits; a wide
/// block is scaled to the column and follows the column's width (R14–R16, R21, R22).
@MainActor
final class MathOverlayTests: XCTestCase {
    static let quadratic = "x = \\frac{-b \\pm \\sqrt{b^2-4ac}}{2a}"
    static let document = "Intro text.\n\n$$\n\(quadratic)\n$$\n\nMiddle $y$ text.\n\n```math\n\\sum_{i=1}^{n} i\n```\n\nThe end.\n"

    private func overlay(_ h: EditorHarness) -> MathOverlay { h.coordinator.mathOverlay }

    /// Lays everything out and runs the repositioning the editor schedules, until the cards stop moving.
    private func settle(_ h: EditorHarness) {
        for _ in 0..<3 {
            RunLoop.main.run(until: Date().addingTimeInterval(0.02))
            MathProbe.lm(h).ensureLayout(for: h.textView.textContainer!)
            h.coordinator.mathOverlay.reposition(analysis: h.coordinator.analysis)
        }
    }

    private func line(_ h: EditorHarness, _ n: Int) -> NSRange { h.coordinator.analysis.lines[n].range }

    private func blocks(_ h: EditorHarness) -> [PreviewBlock] {
        h.coordinator.analysis.previewBlocks.filter { if case .math = $0.kind { return true } else { return false } }
    }

    private func column(_ h: EditorHarness) -> (minX: CGFloat, maxX: CGFloat) {
        let x = h.textView.textContainerOrigin.x + (h.textView.textContainer?.lineFragmentPadding ?? 0)
        return (x, x + h.coordinator.mathColumnWidth)
    }

    /// R16 (review A5): a display block directly followed by an image and by a Mermaid diagram: each overlay reserves its own room
    /// on its own block's last line, and no card overlaps another.
    func testABlockDirectlyFollowedByAnImageOrADiagramDoesNotCollideWithItsCard() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("dw-math-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let image = NSImage(size: NSSize(width: 120, height: 80), flipped: false) { r in NSColor.systemTeal.setFill(); r.fill(); return true }
        let png = NSBitmapImageRep(data: image.tiffRepresentation!)!.representation(using: .png, properties: [:])!
        try png.write(to: folder.appendingPathComponent("pic.png"))
        let text = "Intro.\n\n$$\n\(Self.quadratic)\n$$\n![a picture](pic.png)\n\n$$\n\\sum_{i=1}^{n} i\n$$\n```mermaid\ngraph TD; A-->B\n```\n\nThe end.\n"
        let h = EditorHarness(text: text, fileURL: folder.appendingPathComponent("doc.md"))
        h.select(h.storage.length)
        let ready = await waitUntil { h.coordinator.overlay.diagramViews.count == 2 && h.coordinator.overlay.reservedHeights.count == 2 }
        XCTAssertTrue(ready, "the image and the diagram never rendered")
        for _ in 0..<3 {
            settle(h)
            h.coordinator.overlay.reposition(analysis: h.coordinator.analysis)
        }
        let math = blocks(h)
        XCTAssertEqual(math.count, 2, "precondition: two display blocks")
        let previews = h.coordinator.analysis.previewBlocks
        XCTAssertEqual(previews.count, 4, "two formulas, an image and a diagram: \(previews.map(\.kind))")
        // Each block reserves room on its own line, and the merged reservations keep every one of them.
        let heights = h.coordinator.preview.heights
        for block in previews { XCTAssertGreaterThan(heights[block.firstLine] ?? 0, 10, "room for the block at line \(block.firstLine)") }
        XCTAssertEqual(Set(previews.map(\.firstLine)).count, previews.count)
        // The cards, top to bottom, do not overlap.
        var frames = overlay(h).cards.map(\.frame) + h.coordinator.overlay.diagramViews.map(\.frame)
        frames.sort { $0.minY < $1.minY }
        XCTAssertEqual(frames.count, 4)
        for (a, b) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(a.maxY, b.minY + 0.5, "cards overlap: \(a) and \(b)\n\(h.geometryReport())")
        }
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
        XCTAssertEqual(h.coordinator.overlay.layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
    }

    /// Merge with [TOC] (2026-11-26-supsub-ids-toc): a placeholder directly above and below display blocks: each overlay reserves
    /// room on its own line, no card overlaps another, the contents card lists the headings and never a block's pseudo-heading.
    func testAContentsCardBesideDisplayBlocksDoesNotCollide() async throws {
        let text = "# One\n\n[TOC]\n$$\n\(Self.quadratic)\n$$\n[TOC]\n\n```math\n\\sum_{i=1}^{n} i\n```\n\n## Two\n\nBody.\n"
        let h = MathProbe.harness(text)
        h.select(h.storage.length)
        let ready = await waitUntil(timeout: 8) { h.coordinator.tocOverlay.cards.count == 2 && h.coordinator.tocOverlay.layoutProblems().isEmpty }
        XCTAssertTrue(ready, "the contents cards never settled: \(h.coordinator.tocOverlay.layoutProblems())")
        settle(h)
        h.coordinator.tocOverlay.reposition()
        XCTAssertEqual(blocks(h).count, 2, "precondition: two display blocks")
        XCTAssertEqual(h.coordinator.tocOverlay.cards.map { $0.rows.map(\.title) }, [["One", "Two"], ["One", "Two"]])
        let heights = h.coordinator.preview.heights
        let lines = blocks(h).map(\.firstLine) + h.coordinator.analysis.tocBlocks.map(\.line)
        XCTAssertEqual(Set(lines).count, 4)
        for l in lines { XCTAssertGreaterThan(heights[l] ?? 0, 10, "room for line \(l): \(heights)") }
        var frames = overlay(h).cards.map(\.frame) + h.coordinator.tocOverlay.cards.map(\.frame)
        frames.sort { $0.minY < $1.minY }
        for (a, b) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(a.maxY, b.minY + 0.5, "cards overlap: \(a) and \(b)\n\(h.geometryReport())")
        }
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
        XCTAssertEqual(h.coordinator.tocOverlay.layoutProblems(), [], h.geometryReport())
    }

    /// Merge with the extension pack: a CSV card directly above and below display blocks: each overlay reserves room on its own
    /// block's line, and no card overlaps another.
    func testACSVCardBesideDisplayBlocksDoesNotCollide() throws {
        let text = "Intro.\n\n$$\n\(Self.quadratic)\n$$\n```csv\na,b\n1,$2\n```\n$$\n\\sum_{i=1}^{n} i\n$$\n\nThe end.\n"
        let h = MathProbe.harness(text)
        h.pinColumnWidth()
        h.select(h.storage.length)
        for _ in 0..<2 {
            settle(h)
            h.coordinator.overlay.reposition(analysis: h.coordinator.analysis)
        }
        XCTAssertEqual(blocks(h).count, 2, "precondition: two display blocks")
        XCTAssertEqual(h.coordinator.analysis.dataTables.count, 1, "precondition: a CSV card")
        let csvLine = h.coordinator.analysis.dataTables[0].firstLine
        let heights = h.coordinator.preview.heights
        let lines = blocks(h).map(\.firstLine) + [csvLine]
        XCTAssertEqual(Set(lines).count, 3)
        for l in lines { XCTAssertGreaterThan(heights[l] ?? 0, 10, "room for line \(l): \(heights)") }
        var frames = overlay(h).cards.map(\.frame) + h.coordinator.overlay.tableCardViews.map(\.frame)
        XCTAssertEqual(frames.count, 3)
        frames.sort { $0.minY < $1.minY }
        for (a, b) in zip(frames, frames.dropFirst()) {
            XCTAssertLessThanOrEqual(a.maxY, b.minY + 0.5, "cards overlap: \(a) and \(b)\n\(h.geometryReport())")
        }
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
        XCTAssertEqual(h.coordinator.overlay.layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
    }

    func testEveryDisplayBlockHasOneCardAndInlineFormulasHaveNone() throws {
        let h = MathProbe.harness(Self.document)
        settle(h)
        let math = blocks(h)
        XCTAssertEqual(math.count, 2, "precondition: a $$ block and a math fence")
        XCTAssertEqual(overlay(h).cards.count, 2)
        XCTAssertEqual(overlay(h).card(forBlockAt: math[0].firstLine)?.source, Self.quadratic)
        XCTAssertEqual(overlay(h).card(forBlockAt: math[1].firstLine)?.source, "\\sum_{i=1}^{n} i")
        XCTAssertTrue(h.coordinator.overlay.diagramViews.isEmpty, "no web card for math")
        for block in math { XCTAssertGreaterThan(h.coordinator.preview.heights[block.firstLine] ?? 0, 20, "room is reserved") }
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
    }

    /// R14, R15: collapsed outside, source and card inside, and the card follows the source while typing.
    func testTheSourceCollapsesOutsideAndShowsWithALiveCardInside() throws {
        let h = MathProbe.harness(Self.document)
        settle(h)
        let block = blocks(h)[0]
        let card = try XCTUnwrap(overlay(h).card(forBlockAt: block.firstLine))
        for n in block.firstLine...block.lastLine {
            XCTAssertTrue(h.coordinator.preview.collapsed.contains(block.firstLine))
            XCTAssertEqual(h.paragraph(at: line(h, n).location).maximumLineHeight, 0.1, accuracy: 0.01, "line \(n) collapsed")
            XCTAssertTrue(h.isHidden(at: line(h, n).location), "line \(n) shows nothing")
        }
        let width = try XCTUnwrap(card.layout).width

        let inside = h.index(of: "2a}") + 3
        h.select(inside)
        settle(h)
        XCTAssertFalse(h.coordinator.preview.collapsed.contains(block.firstLine), "the caret inside opens the source")
        XCTAssertFalse(h.isHidden(at: h.index(of: "\\frac")), "the source shows")
        XCTAssertTrue(h.font(at: h.index(of: "\\frac")).isFixedPitch, "monospaced")
        XCTAssertGreaterThan(MathProbe.fragment(h, at: line(h, block.firstLine + 1).location).height, 10, "the source line has its height back")
        XCTAssertTrue(overlay(h).card(forBlockAt: block.firstLine) === card, "the card stays under the source")
        XCTAssertFalse(card.isHidden)
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
        let lastText = MathProbe.fragment(h, at: line(h, block.lastLine).location)
        XCTAssertGreaterThanOrEqual(card.frame.minY, lastText.minY, "the card is under the source's last line")

        h.type(" + c")
        settle(h)
        XCTAssertEqual(card.source, Self.quadratic + " + c", "the card follows the edit")
        XCTAssertGreaterThan(try XCTUnwrap(card.layout).width, width + 5)
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())

        h.select(h.storage.length)
        settle(h)
        XCTAssertTrue(h.coordinator.preview.collapsed.contains(block.firstLine), "collapsed again outside")
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
    }

    /// R14, R18: centred in the column, at the body size, in the page's text colour, inked where it says.
    func testTheCardIsCentredAtBodySizeInTheTextColour() throws {
        let h = MathProbe.harness(Self.document)
        h.pinColumnWidth()
        h.window.makeKeyAndOrderFront(nil)
        settle(h)
        let card = try XCTUnwrap(overlay(h).card(forBlockAt: blocks(h)[0].firstLine))
        let layout = try XCTUnwrap(card.layout)
        let body = MathRenderer.typeset(Self.quadratic, display: true, size: h.coordinator.typography.size)
        XCTAssertEqual(layout.width, body.width, accuracy: 0.01, "display style at the body size")
        XCTAssertEqual(card.scale, 1)
        let drawn = card.formulaRect.offsetBy(dx: card.frame.minX, dy: card.frame.minY)
        let col = column(h)
        XCTAssertEqual(drawn.midX, (col.minX + col.maxX) / 2, accuracy: 1, "centred in the column")
        XCTAssertEqual(card.color, h.coordinator.styler.palette.text.nsColor)
        XCTAssertEqual(card.accessibilityLabel(), "Math " + Self.quadratic, "R22")
        XCTAssertEqual(card.accessibilityRole(), .image)
        XCTAssertTrue(card.isAccessibilityElement())
        XCTAssertNil(card.hitTest(NSPoint(x: card.frame.midX, y: card.frame.midY)), "clicks fall through")

        let rep = MathProbe.render(h)
        let page = MathProbe.page(rep, h, y: drawn.midY)
        let ink = MathProbe.ink(rep, in: drawn, h, page: page)
        XCTAssertGreaterThan(ink.count, 40, "the formula is drawn")
        let p = h.coordinator.styler.palette
        let core = MathProbe.core(ink, page: page)
        XCTAssertGreaterThan(MathProbe.nearer(core, to: p.text.nsColor, than: p.accent.nsColor), core.count * 9 / 10)
        let leftOfIt = NSRect(x: col.minX, y: drawn.minY, width: drawn.minX - col.minX - 3, height: drawn.height)
        XCTAssertTrue(MathProbe.ink(rep, in: leftOfIt, h, page: page).isEmpty, "nothing else drawn on the card's row")
    }

    /// R16 (M12, card half): a block wider than the column is scaled to it, and follows a narrower column.
    func testAWideBlockIsScaledToTheColumnAndFollowsItsWidth() throws {
        let wide = (1...80).map { "x_{\($0)}" }.joined(separator: "+")
        let h = MathProbe.harness("Intro.\n\n$$\n\(wide)\n$$\n\nAfter.\n")
        h.pinColumnWidth()
        settle(h)
        let first = blocks(h)[0].firstLine
        let card = try XCTUnwrap(overlay(h).card(forBlockAt: first))
        func check(_ what: String) throws {
            let col = column(h)
            let drawn = card.formulaRect.offsetBy(dx: card.frame.minX, dy: card.frame.minY)
            XCTAssertLessThan(card.scale, 1, what)
            XCTAssertGreaterThanOrEqual(drawn.minX, col.minX - 0.5, "\(what)\n\(h.geometryReport())")
            XCTAssertLessThanOrEqual(drawn.maxX, col.maxX + 0.5, "\(what): never outside the column\n\(h.geometryReport())")
            XCTAssertGreaterThan(drawn.width, col.maxX - col.minX - 2, "\(what): as wide as the column")
            let reserved = try XCTUnwrap(h.coordinator.preview.heights[first], what)
            XCTAssertEqual(reserved, (try XCTUnwrap(card.layout).height * card.scale).rounded(.up) + MathOverlay.gap, accuracy: 0.01,
                           "\(what): the room is the scaled height")
            XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], "\(what)\n\(h.geometryReport())")
        }
        try check("wide window")
        let scale = card.scale
        var frame = h.window.frame
        frame.size.width -= 260
        h.window.setFrame(frame, display: true)
        h.scroll.layoutSubtreeIfNeeded()
        settle(h)
        XCTAssertLessThan(h.coordinator.mathColumnWidth, 700, "precondition: the column narrowed\n\(h.geometryReport())")
        try check("narrow window")
        XCTAssertLessThan(card.scale, scale)
    }

    /// R21: a fold hides the card and its room; it comes back when the fold opens.
    func testAFoldedBlockHasNoCardAndNoRoom() throws {
        let h = MathProbe.harness("# Section\n\n$$\n\(Self.quadratic)\n$$\n\n# Next\n\nend\n")
        settle(h)
        let first = blocks(h)[0].firstLine
        let card = try XCTUnwrap(overlay(h).card(forBlockAt: first))
        XCTAssertNotNil(h.coordinator.preview.heights[first])
        let region = try XCTUnwrap(h.coordinator.analysis.foldRegions.first { $0.headerLines.lowerBound == 0 })
        h.coordinator.setFoldState(FoldState().toggled(region))
        settle(h)
        XCTAssertTrue(card.isHidden, "a folded block shows no card")
        XCTAssertNil(h.coordinator.preview.heights[first], "and keeps no room")
        XCTAssertNil(overlay(h).reservedHeights[first])
        h.coordinator.setFoldState(FoldState())
        settle(h)
        XCTAssertFalse(card.isHidden, "back when the fold opens")
        XCTAssertNotNil(h.coordinator.preview.heights[first])
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
    }

    /// R21: the source view has no card and collapses nothing.
    func testTheSourceViewHasNoCard() throws {
        let h = MathProbe.harness(Self.document)
        settle(h)
        XCTAssertEqual(overlay(h).cards.count, 2, "precondition")
        h.coordinator.setSourceMode(true)
        XCTAssertTrue(overlay(h).cards.isEmpty)
        XCTAssertTrue(h.textView.subviews.allSatisfy { !($0 is MathCardView) }, "no card view is left")
        XCTAssertTrue(h.coordinator.preview.collapsed.isEmpty)
        XCTAssertFalse(h.isHidden(at: h.index(of: "\\frac")))
        h.coordinator.setSourceMode(false)
        XCTAssertEqual(overlay(h).cards.count, 2, "back in the formatted view")
    }

    /// R21: a `math` fence drawn as a formula has no copy control; with its source shown it has one.
    func testAMathFenceHasACopyControlOnlyWhileItsSourceShows() throws {
        let h = MathProbe.harness(Self.document)
        settle(h)
        let lm = MathProbe.lm(h)
        let index = try XCTUnwrap(lm.codeBlocks.firstIndex { NSLocationInRange(h.index(of: "\\sum"), $0.range) }, "the math fence is a code block")
        XCTAssertNil(lm.copyControlRect(forBlock: lm.codeBlocks[index]), "collapsed: no control")
        h.select(h.index(of: "\\sum") + 2)
        settle(h)
        XCTAssertNotNil(lm.copyControlRect(forBlock: lm.codeBlocks[index]), "revealed: the code block's control")
    }

    /// R18: a theme switch repaints the card in the new text colour.
    func testAThemeSwitchRepaintsTheCard() throws {
        let h = MathProbe.harness(Self.document)
        h.pinColumnWidth()
        settle(h)
        let light = h.coordinator.styler.palette
        let card = try XCTUnwrap(overlay(h).card(forBlockAt: blocks(h)[0].firstLine))
        h.window.appearance = NSAppearance(named: .darkAqua)
        h.coordinator.appearanceDidChange()
        settle(h)
        let dark = h.coordinator.styler.palette
        XCTAssertNotEqual(light.text, dark.text, "precondition")
        XCTAssertEqual(card.color, dark.text.nsColor)
        let rep = MathProbe.render(h)
        let drawn = card.formulaRect.offsetBy(dx: card.frame.minX, dy: card.frame.minY)
        let page = MathProbe.page(rep, h, y: drawn.midY)
        let core = MathProbe.core(MathProbe.ink(rep, in: drawn, h, page: page), page: page)
        XCTAssertGreaterThan(core.count, 10)
        XCTAssertGreaterThan(MathProbe.nearer(core, to: dark.text.nsColor, than: light.text.nsColor), core.count * 9 / 10)
    }

    /// Typing outside the blocks typesets no block again; typing inside typesets only the edited one.
    func testTypingOutsideTypesetsNoBlock() {
        let h = MathProbe.harness(Self.document)
        settle(h)
        let cache = overlay(h).cache
        let before = cache.typesetCount
        h.select(h.index(of: "The end") + 3)
        h.type("xy")
        XCTAssertEqual(cache.typesetCount, before, "no block was typeset again")
        h.select(h.index(of: "\\sum") + 4)
        h.type("2")
        XCTAssertEqual(cache.typesetCount, before + 1, "only the edited block")
    }

    /// Cards move with their blocks when lines are typed above them, and the view is kept.
    func testACardMovesWithItsBlockWhenLinesAreTypedAbove() throws {
        let h = MathProbe.harness(Self.document)
        settle(h)
        let card = try XCTUnwrap(overlay(h).card(forBlockAt: blocks(h)[0].firstLine))
        let y = card.frame.minY
        h.select(0)
        h.type("New line\n\n")
        h.select(h.storage.length)
        settle(h)
        XCTAssertTrue(overlay(h).card(forBlockAt: blocks(h)[0].firstLine) === card, "the same card, filed under the new line")
        XCTAssertGreaterThan(card.frame.minY, y + 10)
        XCTAssertEqual(overlay(h).cards.count, 2)
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
    }

    /// R17 (M9): a block that cannot be typeset keeps its source on show (never collapsed) and its note is shown under it, in the
    /// secondary text colour, where the formula would be; fixing the source brings the formula back.
    func testABrokenBlockKeepsItsSourceAndShowsItsNoteWhereTheFormulaWouldBe() throws {
        let h = MathProbe.harness("Intro.\n\n$$\n\\frac{1}{\n$$\n\nAfter.\n")
        h.pinColumnWidth()
        h.window.makeKeyAndOrderFront(nil)
        settle(h)
        let first = blocks(h)[0].firstLine
        XCTAssertFalse(h.coordinator.preview.collapsed.contains(first), "never collapsed")
        XCTAssertFalse(h.isHidden(at: h.index(of: "\\frac")), "the source shows")
        let card = try XCTUnwrap(overlay(h).card(forBlockAt: first), "a note card")
        XCTAssertEqual(card.note, "Missing closing brace.")
        XCTAssertNil(card.layout)
        let p = h.coordinator.styler.palette
        XCTAssertEqual(card.color, p.secondaryText.nsColor)
        XCTAssertEqual(card.accessibilityLabel(), "Math \\frac{1}{")
        XCTAssertEqual(card.accessibilityValue() as? String, "Missing closing brace.")
        let noteHeight = MathCardView.noteSize("Missing closing brace.", font: card.noteFont, width: card.frame.width).height
        XCTAssertEqual(h.coordinator.preview.heights[first] ?? 0, noteHeight + MathOverlay.gap, accuracy: 0.01, "the note's room is kept")
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
        let lastText = MathProbe.fragment(h, at: line(h, blocks(h)[0].lastLine).location)
        XCTAssertGreaterThanOrEqual(card.frame.minY, lastText.minY + 4, "the note is under the source")

        let rep = MathProbe.render(h)
        let drawn = card.formulaRect.offsetBy(dx: card.frame.minX, dy: card.frame.minY)
        let page = MathProbe.page(rep, h, y: drawn.midY)
        let core = MathProbe.core(MathProbe.ink(rep, in: drawn, h, page: page), page: page)
        XCTAssertGreaterThan(core.count, 10, "the note is drawn")
        XCTAssertGreaterThan(MathProbe.nearer(core, to: p.secondaryText.nsColor, than: p.text.nsColor), core.count * 9 / 10,
                             "in the secondary text colour")

        // The caret leaving and coming back changes nothing: the source stays shown.
        h.select(h.index(of: "\\frac") + 2)
        settle(h)
        h.select(h.storage.length)
        settle(h)
        XCTAssertFalse(h.coordinator.preview.collapsed.contains(first))

        // Fixing it: `\frac{1}{` becomes `\frac{1}{2}`.
        h.select(h.index(of: "{1}{") + 4)
        h.type("2}")
        h.select(h.storage.length)
        settle(h)
        XCTAssertTrue(h.coordinator.preview.collapsed.contains(first), "the source collapses behind its formula")
        XCTAssertTrue(overlay(h).card(forBlockAt: first) === card, "the same card")
        XCTAssertNil(card.note)
        XCTAssertEqual(card.layout?.isTypeset, true)
        XCTAssertEqual(card.color, p.text.nsColor)
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
    }

    /// A long note wraps at the column and its room grows with it.
    func testALongNoteWrapsInsideTheColumn() throws {
        let h = MathProbe.harness("Intro.\n\n$$\n\\" + String(repeating: "a", count: 300) + "\n$$\n\nAfter.\n")
        h.pinColumnWidth()
        settle(h)
        let card = try XCTUnwrap(overlay(h).card(forBlockAt: blocks(h)[0].firstLine))
        XCTAssertNotNil(card.note)
        let drawn = card.formulaRect.offsetBy(dx: card.frame.minX, dy: card.frame.minY)
        XCTAssertLessThanOrEqual(drawn.maxX, column(h).maxX + 0.5)
        XCTAssertGreaterThan(drawn.height, card.noteFont.pointSize * 2, "it wraps")
        XCTAssertEqual(overlay(h).layoutProblems(analysis: h.coordinator.analysis), [], h.geometryReport())
    }
}

import XCTest
import AppKit
import SwiftUI
@testable import Downwrite
import DownwriteCore

/// Opening a long document (2026-11-27-perf-pass, stage 5). Until TextKit has laid out the whole text once, the overlays place only
/// the cards and grids near the screen (`EditorTextView.placementReach`), so the first screen does not wait for the layout of the whole
/// document; once the layout reaches the end everything is placed. Grids and cards are in the view hierarchy only once placed near the
/// screen (each one in the window is drawn into its own backing store wherever it is), and grids and CSV cards are measured for the
/// column they will have even before the view is in a window.
@MainActor
final class OpeningTests: XCTestCase {
    /// About 1,500 lines: diagrams, formulas, CSV, callouts and footnotes from the fixtures, with 30 tables spread through prose.
    static func document() -> String {
        let prose = "The quiet river carried small boats past old stone houses while evening light settled over the fields and hills."
        var parts = ["# Opening", "", "| Top | Table |", "| --- | --- |", "| a | 1 |", ""]
        for i in 0..<30 {
            parts += ["## Part \(i)", "", prose, "", "| Name | Count |", "| --- | --- |", "| item \(i) | \(i) |", "| other \(i) | \(i + 1) |", "",
                      "```mermaid", "graph TD", "  A\(i) --> B\(i)", "```", "", "$$", "x_{\(i)} = \\frac{a}{b}", "$$", "", prose, ""]
        }
        var text = parts.joined(separator: "\n")
        if let mixed = try? IncrementalRestyleTests.mixed() { text = text + "\n\n" + mixed }
        return text
    }

    private func harness(_ given: String? = nil) -> EditorHarness {
        let h = EditorHarness(text: given ?? Self.document(), size: NSSize(width: 960, height: 700))
        closeWhenDone(h)
        h.coordinator.tableOverlay.voiceOverOverride = false   // whatever the Mac running the tests has
        return h
    }

    /// Places everything the way a reposition does, synchronously.
    private func reposition(_ h: EditorHarness) {
        let c = h.coordinator
        c.overlay.reposition(analysis: c.analysis)
        c.mathOverlay.reposition(analysis: c.analysis)
        c.tableOverlay.reposition()
        c.tocOverlay.reposition()
    }

    private func pump(_ seconds: TimeInterval = 0.05) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    func testTheFirstPlacementLaysOutOnlyTheTextNearTheScreen() {
        let h = harness()
        let tv = h.textView, lm = tv.layoutManager!
        XCTAssertTrue(tv.awaitsFullLayout, "a document that opens waits for its first full layout")
        XCTAssertTrue(h.coordinator.tableOverlay.attachedGrids.isEmpty, "no grid is in the window before it has a place")
        reposition(h)
        let length = h.storage.length
        XCTAssertLessThan(lm.firstUnlaidCharacterIndex(), length / 2, "placing the cards did not lay the whole document out")
        let grids = h.coordinator.tableOverlay.grids
        XCTAssertGreaterThan(grids.count, 20)
        XCTAssertTrue(grids.last!.isParked, "the last grid waits, parked, for the layout to reach it")
        XCTAssertNil(grids.last!.superview, "and is not in the window")
        let far = h.coordinator.overlay.attachableViews.filter { !$0.always && $0.view.isParked }.map(\.view)
        XCTAssertFalse(far.isEmpty, "diagram cards past the reach wait too")
        XCTAssertTrue(far.allSatisfy { $0.superview == nil }, "parked cards are out of the window")
        XCTAssertGreaterThan(h.coordinator.tableOverlay.attachedGrids.count, 0, "the grids near the screen are placed and in the window")
        // A table typed far below the screen gets its grid out of the window: it is in it only once placed near the screen.
        let before = grids.count
        // (Written to the storage and analysed directly: typing would scroll to the caret, and the scroll updates the attachment.)
        h.storage.replaceCharacters(in: NSRange(location: h.storage.length, length: 0), with: "\n\n| New | Table |\n| --- | --- |\n| x | y |\n")
        h.coordinator.reanalyze()
        let added = h.coordinator.tableOverlay.grids
        XCTAssertEqual(added.count, before + 1)
        XCTAssertNil(added.last!.superview, "a new grid is not in the window before it has a place")
    }

    func testWhenTheLayoutReachesTheEndEverythingIsPlaced() async {
        let h = harness()
        let tv = h.textView, lm = tv.layoutManager!
        reposition(h)
        lm.ensureLayout(for: tv.textContainer!)                      // (what TextKit's background layout does in slices)
        let ended = await waitUntil(timeout: 10) { !tv.awaitsFullLayout }
        XCTAssertTrue(ended, "the layout manager reported the end of the layout")
        let c = h.coordinator
        func problems() -> [String] {
            c.tableOverlay.layoutProblems() + c.overlay.layoutProblems(analysis: c.analysis) + c.mathOverlay.layoutProblems(analysis: c.analysis)
                + c.tocOverlay.layoutProblems()
        }
        _ = await waitUntil(timeout: 20) { problems().isEmpty }        // (diagrams render on their own thread, then take their room)
        XCTAssertTrue(c.tableOverlay.grids.allSatisfy { !$0.isParked }, "every grid has its place")
        XCTAssertTrue(c.overlay.diagramViews.filter { !$0.isHidden }.allSatisfy { !$0.isParked }, "every diagram card has its place")
        XCTAssertTrue(c.mathOverlay.cards.filter { !$0.isHidden }.allSatisfy { !$0.isParked }, "every formula card has its place")
        XCTAssertTrue(c.tableOverlay.layoutProblems().isEmpty, c.tableOverlay.layoutProblems().joined(separator: "\n"))
        XCTAssertTrue(c.overlay.layoutProblems(analysis: c.analysis).isEmpty, c.overlay.layoutProblems(analysis: c.analysis).joined(separator: "\n"))
        XCTAssertTrue(c.mathOverlay.layoutProblems(analysis: c.analysis).isEmpty, c.mathOverlay.layoutProblems(analysis: c.analysis).joined(separator: "\n"))
        XCTAssertTrue(c.tocOverlay.layoutProblems().isEmpty, c.tocOverlay.layoutProblems().joined(separator: "\n"))
    }

    func testCardsFarFromTheScreenAreOutOfTheWindowUntilScrolledTo() async {
        let h = harness()
        let tv = h.textView
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        _ = await waitUntil(timeout: 10) { !tv.awaitsFullLayout }
        for _ in 0..<5 { pump(); reposition(h) }
        let c = h.coordinator
        let near = tv.nearVisibleRect
        let cards: [NSView] = c.overlay.attachableViews.filter { !$0.always }.map(\.view) + c.mathOverlay.cards
        let far = cards.filter { !$0.frame.intersects(near) }
        XCTAssertGreaterThan(far.count, 20)
        XCTAssertTrue(far.allSatisfy { $0.superview == nil }, "cards far from the screen are not in the window (\(far.filter { $0.superview != nil }.map { "\(type(of: $0)) \($0.frame) hidden \($0.isHidden)" }))")
        XCTAssertTrue(cards.filter { $0.frame.intersects(near) && !$0.isHidden }.allSatisfy { $0.superview === tv }, "cards near it are")
        // Scrolled to, the last card is back in the text view, in place.
        let last = cards.max { $0.frame.minY < $1.frame.minY }!
        let clip = h.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: last.frame.minY - 100))
        h.scroll.reflectScrolledClipView(clip)
        XCTAssertTrue(last.superview === tv, "the card scrolled to is in the window")
        XCTAssertTrue(c.overlay.layoutProblems(analysis: c.analysis).isEmpty, c.overlay.layoutProblems(analysis: c.analysis).joined(separator: "\n"))
        // With VoiceOver on every card stays in the window (a view out of it is out of the accessibility tree).
        c.tableOverlay.voiceOverOverride = true
        XCTAssertTrue(cards.allSatisfy { $0.superview === tv }, "with VoiceOver every card is in the window")
    }

    /// The document's lines on screen.
    private func linesInView(_ h: EditorHarness) -> ClosedRange<Int> {
        let tv = h.textView, lm = tv.layoutManager!, o = tv.textContainerOrigin
        let glyphs = lm.glyphRange(forBoundingRect: tv.visibleRect.offsetBy(dx: -o.x, dy: -o.y), in: tv.textContainer!)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let lines = h.coordinator.analysis.lines
        let first = lines.firstIndex { NSMaxRange($0.range) >= chars.location } ?? 0
        let last = lines.lastIndex { $0.range.location <= NSMaxRange(chars) } ?? first
        return first...max(first, last)
    }

    /// What is on screen is placed: every overlay agrees with the text for the blocks in view (there is one), and every card that
    /// shows there is in the text view and not parked.
    private func assertPlacedInView(_ h: EditorHarness, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        let c = h.coordinator, tv = h.textView
        let lines = linesInView(h)
        let blocks = c.analysis.previewBlocks.filter { lines.contains($0.lastLine) }
        XCTAssertFalse(blocks.isEmpty && !c.analysis.tables.contains { lines.contains($0.lastLine) }, "\(what): a block is in view", file: file, line: line)
        let problems = c.tableOverlay.layoutProblems(lines: lines) + c.overlay.layoutProblems(analysis: c.analysis, lines: lines)
            + c.mathOverlay.layoutProblems(analysis: c.analysis, lines: lines) + c.tocOverlay.layoutProblems(lines: lines)
        XCTAssertTrue(problems.isEmpty, "\(what): " + problems.joined(separator: "\n"), file: file, line: line)
        let views: [NSView] = c.tableOverlay.grids + c.overlay.diagramViews + c.mathOverlay.cards + c.tocOverlay.cards
        let shown = views.filter { !$0.isHidden && !$0.frame.isEmpty && $0.frame.intersects(tv.visibleRect) }
        XCTAssertFalse(shown.isEmpty, "\(what): cards show in view", file: file, line: line)
        XCTAssertTrue(shown.allSatisfy { $0.superview === tv && !$0.isParked },
                      "\(what): \(shown.filter { $0.superview !== tv || $0.isParked }.map { "\(type(of: $0)) \($0.frame)" })", file: file, line: line)
    }

    private func scroll(_ h: EditorHarness, toY y: CGFloat) {
        let clip = h.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(0, min(y, h.textView.frame.height - clip.bounds.height))))
        h.scroll.reflectScrolledClipView(clip)
    }

    /// Scrolled into text that is laid out before TextKit reports the end of its layout (background layout off, so the end never comes
    /// by itself), the cards there are placed at once: the scroll schedules a reposition while only the cards near the screen are placed.
    func testScrollingIntoLaidOutTextPlacesItsCardsBeforeTheLayoutEnds() {
        let h = harness()
        let tv = h.textView, lm = tv.layoutManager!
        lm.backgroundLayoutEnabled = false
        tv.fullLayoutWaitLimit = 3600                                    // (the limit would end the wait and place everything)
        tv.beginAwaitingFullLayout()
        reposition(h)
        let target = h.index(of: "## Part 20")
        // Every diagram renders and takes its room first (a new room restyles and repositions, which would place what is in view
        // whatever the scroll does), then the text is laid out past where the scroll goes, and the slices' callbacks reposition.
        for _ in 0..<20 { pump(0.1) }
        lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: h.index(of: "## Part 26")))
        pump(0.2)
        XCTAssertTrue(tv.awaitsFullLayout, "the layout has not reached the end")
        let y = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: target), effectiveRange: nil).minY + tv.textContainerOrigin.y
        scroll(h, toY: y)
        pump(0.1)
        XCTAssertTrue(tv.awaitsFullLayout, "still waiting for the end")
        assertPlacedInView(h, "scrolled to part 20")
        // A little further: the formula of the same part.
        let formula = h.index(of: "x_{20}")
        scroll(h, toY: lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: formula), effectiveRange: nil).minY + tv.textContainerOrigin.y - 100)
        pump(0.1)
        XCTAssertTrue(tv.awaitsFullLayout, "still waiting for the end")
        let lines = linesInView(h)
        XCTAssertTrue(h.coordinator.analysis.previewBlocks.contains { lines.contains($0.lastLine) && { if case .math = $0.kind { return true }; return false }($0) },
                      "a formula block is in view")
        assertPlacedInView(h, "scrolled to its formula")
    }

    /// Once the whole text is laid out the wait ends at the next placement, even when TextKit's end-of-layout callback never came.
    func testTheWaitEndsWhenTheTextIsFoundLaidOutWithoutTheCallback() {
        let h = harness()
        let tv = h.textView, lm = tv.layoutManager!
        lm.backgroundLayoutEnabled = false
        tv.fullLayoutWaitLimit = 3600                                    // (the limit would end the wait and place everything)
        tv.beginAwaitingFullLayout()
        reposition(h)
        let delegate = lm.delegate
        lm.delegate = nil                                                // (no callback: nothing but the check can end the wait)
        lm.ensureLayout(for: tv.textContainer!)
        lm.delegate = delegate
        XCTAssertTrue(tv.awaitsFullLayout)
        reposition(h)
        XCTAssertFalse(tv.awaitsFullLayout, "the placement found the text laid out and ended the wait")
        XCTAssertTrue(h.coordinator.tableOverlay.grids.allSatisfy { !$0.isParked }, "every grid has its place")
        scroll(h, toY: .greatestFiniteMagnitude)
        pump(0.1)
        let c = h.coordinator
        let lines = linesInView(h)
        let problems = c.tableOverlay.layoutProblems(lines: lines) + c.overlay.layoutProblems(analysis: c.analysis, lines: lines)
            + c.mathOverlay.layoutProblems(analysis: c.analysis, lines: lines) + c.tocOverlay.layoutProblems(lines: lines)
        XCTAssertTrue(problems.isEmpty, "at the end: " + problems.joined(separator: "\n"))
    }

    /// The wait cannot last for ever: past its limit everything is placed, though the layout's end never came.
    func testTheWaitEndsAfterItsLimitWithoutTheLayoutsEnd() async {
        let h = harness()
        let tv = h.textView, lm = tv.layoutManager!
        lm.backgroundLayoutEnabled = false
        tv.fullLayoutWaitLimit = 0.3
        tv.beginAwaitingFullLayout()
        reposition(h)
        XCTAssertTrue(tv.awaitsFullLayout)
        XCTAssertTrue(h.coordinator.tableOverlay.grids.last!.isParked)
        let ended = await waitUntil(timeout: 5) { !tv.awaitsFullLayout }
        XCTAssertTrue(ended, "the wait ended at its limit")
        _ = await waitUntil(timeout: 5) { h.coordinator.tableOverlay.grids.allSatisfy { !$0.isParked } }
        XCTAssertTrue(h.coordinator.tableOverlay.grids.allSatisfy { !$0.isParked }, "and everything was placed")
    }

    /// Analysed before its view is in a window (as SwiftUI does), a document's grids and CSV cards are measured for the readable width,
    /// the column of any window wider than it, and the first window wider than that measures nothing again.
    func testGridsAndCSVCardsAreMeasuredForTheColumnBeforeThereIsAWindow() {
        let text = "Intro.\n\n| Name | Count |\n| --- | --- |\n| a | 1 |\n\n```csv\na,b\n1,2\n```\n"
        let (scroll, tv) = EditorTextView.make()
        let box = TextBox(text)
        let c = EditorCoordinator(text: Binding(get: { box.value }, set: { box.value = $0 }))
        c.attach(scroll: scroll, textView: tv, settings: EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720), initialText: text)
        XCTAssertNil(tv.window)
        XCTAssertEqual(c.tableOverlay.grids.first?.maxTableWidth ?? 0, 720, accuracy: 0.5, "the grid was measured for the readable width")
        let csv = c.analysis.previewBlocks.first { if case .dataTable = $0.kind { return true }; return false }!
        XCTAssertEqual(c.overlay.tableCardLayout(firstLine: csv.firstLine)?.width ?? 0, 720, accuracy: 0.5, "the CSV card too")
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 700), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        addTeardownBlock { w.close() }
        w.contentView = scroll
        tv.updateInsets()
        XCTAssertEqual(tv.expectedColumnWidth, 720, accuracy: 0.5, "the window's column is the one measured for")
        let measured = c.overlay.tableLayoutsMeasured
        c.overlay.reposition(analysis: c.analysis)
        XCTAssertEqual(c.overlay.tableLayoutsMeasured, measured, "nothing is measured again")
    }

    /// A cell's accessibility names and selection colour are set only when they change (setting them was a quarter of building the
    /// grids); they still follow the cell when rows move and the palette when it changes.
    func testCellNamesAndSelectionColourFollowTheirCell() {
        let h = harness("| Name | Count |\n| --- | --- |\n| a | 1 |\n| b | 2 |\n")
        h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
        reposition(h)
        let grid = h.coordinator.tableOverlay.grids[0]
        XCTAssertEqual(grid.cells[2][1].accessibilityIdentifier(), "table-cell-2-1")
        XCTAssertEqual(grid.cells[0][1].accessibilityLabel(), "Table header, column 2")
        // A row inserted above: the cells keep their views and take their new names.
        let model = grid.model.applying(.insertRowAbove, at: TableCellPosition(row: 1, column: 0))!.model
        grid.apply(model: model)
        XCTAssertEqual(grid.cells[3][0].accessibilityIdentifier(), "table-cell-3-0")
        XCTAssertEqual(grid.cells[3][0].accessibilityLabel(), "Table cell, row 3, column 1")
        // A new palette reaches the selection colour of every cell.
        h.coordinator.styler.palette = ThemeCatalog.palette(id: "catppuccin-latte", for: .light)
        grid.restyleAllCells()
        let wanted = h.coordinator.styler.palette.selection.nsColor
        XCTAssertEqual(grid.cells[1][1].selectedTextAttributes[.backgroundColor] as? NSColor, wanted)
    }
}

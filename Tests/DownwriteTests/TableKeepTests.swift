import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// A table is measured only when its own text or the font changed (2026-11-28-everyday-ops, E3): the grids wait through the source
/// view with everything they measured, an edit above a table moves its grid with it, and a cell styled again with the text it had
/// is not analysed again. After each operation everything is where an editor opened on that text has it. okooo5km(十里)
@MainActor
final class TableKeepTests: XCTestCase {
    /// Twenty plain tables, then the tables that measure in every way a cell can (wrapped, empty, twelve columns…), far from the screen.
    static let text = GridSleepTests.document(tables: 20) + "\n" + GridSleepTests.variety
    static let base = EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720)

    func harness(_ text: String = TableKeepTests.text, dark: Bool = false, settings: EditorSettings = TableKeepTests.base) -> EditorHarness {
        let h = EditorHarness(text: text, dark: dark, size: NSSize(width: 960, height: 700), settings: settings)
        closeWhenDone(h)
        h.pinColumnWidth()
        h.coordinator.tableOverlay.voiceOverOverride = false
        h.coordinator.tableOverlay.wakesNearGridsOverTime = false
        h.window.makeFirstResponder(h.textView)
        h.textView.setSelectedRange(NSRange(location: 0, length: 0))       // (the source view scrolls to the caret, both ways)
        settle(h)
        return h
    }

    func settle(_ h: EditorHarness) {
        for _ in 0..<3 {
            h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
            h.coordinator.tableOverlay.reposition()
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }

    struct Geometry: Equatable, CustomStringConvertible {
        var columns: [CGFloat], rows: [CGFloat], table: CGSize, total: CGFloat, frame: NSRect, asleep: Bool
        var description: String { "columns \(columns) rows \(rows) table \(table) total \(total) frame \(frame) asleep \(asleep)" }
    }

    func geometry(_ g: TableGridView) -> Geometry {
        Geometry(columns: g.columnWidths, rows: g.rowHeights, table: g.tableSize, total: g.totalHeight, frame: g.frame, asleep: g.isAsleep)
    }

    /// `h` shows what an editor opened on its text with its settings shows: as many grids, each with the same sizes and frame, each
    /// awake cell the same attributed text, and nothing out of place.
    func assertLikeAFreshEditor(_ h: EditorHarness, _ what: String, dark: Bool = false, file: StaticString = #filePath, line: UInt = #line) {
        settle(h)
        let fresh = harness(h.textView.string, dark: dark, settings: h.coordinator.settings ?? Self.base)
        // (The same part of the document on screen, so the same grids are awake.)
        fresh.scroll.contentView.scroll(to: h.scroll.contentView.bounds.origin)
        fresh.scroll.reflectScrolledClipView(fresh.scroll.contentView)
        settle(fresh)
        let a = h.coordinator.tableOverlay!, b = fresh.coordinator.tableOverlay!
        XCTAssertEqual(a.layoutProblems(), [], "\(what)\n\(h.geometryReport())", file: file, line: line)
        XCTAssertEqual(a.grids.count, b.grids.count, "\(what): grids", file: file, line: line)
        XCTAssertEqual(h.textView.frame.height, fresh.textView.frame.height, accuracy: 0.01, "\(what): the text's height", file: file, line: line)
        func close(_ x: [CGFloat], _ y: [CGFloat]) -> Bool { x.count == y.count && zip(x, y).allSatisfy { abs($0 - $1) <= 0.01 } }
        var cells = 0
        for (k, (mine, theirs)) in zip(a.grids, b.grids).enumerated() {
            XCTAssertTrue(mine.model.hasSameUnits(as: theirs.model), "\(what): grid \(k) shows its table", file: file, line: line)
            XCTAssertEqual(mine.order, k, "\(what): grid \(k)'s order", file: file, line: line)
            let same = close(mine.columnWidths, theirs.columnWidths) && close(mine.rowHeights, theirs.rowHeights)
                && abs(mine.totalHeight - theirs.totalHeight) <= 0.01 && abs(mine.frame.minY - theirs.frame.minY) <= 0.01
                && abs(mine.frame.height - theirs.frame.height) <= 0.01 && abs(mine.frame.width - theirs.frame.width) <= 0.01
            XCTAssertTrue(same, "\(what): grid \(k)\n  \(geometry(mine))\n  \(geometry(theirs))", file: file, line: line)
            // (Not which grids sleep: a grid out of the view sleeps a screen further out than it wakes, so that follows the scrolling.)
            XCTAssertEqual(mine.superview != nil, theirs.superview != nil, "\(what): grid \(k) attached", file: file, line: line)
            guard !mine.isAsleep, !theirs.isAsleep else { continue }
            for (x, y) in zip(mine.cells.joined(), theirs.cells.joined()) {
                let s = NSAttributedString(attributedString: x.textStorage!), t = NSAttributedString(attributedString: y.textStorage!)
                XCTAssertTrue(s.isEqual(to: t), "\(what): grid \(k) cell \(x.position): \(IncrementalRestyleTests.firstDifference(s, t))", file: file, line: line)
                cells += 1
            }
        }
        XCTAssertGreaterThan(cells, 0, "\(what): some awake cell was compared", file: file, line: line)
    }

    private func gridMeasures(_ c: TableOverlay.Counts) -> Int { c.asleepMeasures + c.awakeMeasures }

    // MARK: E3a, the source view

    /// Into the source view and back: the same grids, nothing measured asleep, only the grids near the screen woken (as they are when
    /// a document opens), and in the source view there is no grid and no cell view that was not there before this change.
    func testTheSourceViewAndBackMeasuresNoSleepingGrid() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        let grids = overlay.grids
        let awake = grids.filter { !$0.isAsleep }
        XCTAssertGreaterThanOrEqual(awake.count, 1)
        XCTAssertGreaterThanOrEqual(grids.count - awake.count, 15)
        XCTAssertGreaterThan(grids.reduce(0) { $0 + $1.keptSleepingTexts }, 0, "some sleeping cell keeps its styled text")
        let before = grids.map(geometry), keptTexts = grids.map(\.keptSleepingTexts)
        let awakeCells = awake.reduce(0) { $0 + $1.cells.joined().count }
        let loose = overlay.pool.count + overlay.retired.count + 1          // (the pool and the measurer: what the source view held before)

        h.coordinator.setSourceMode(true)
        XCTAssertTrue(overlay.grids.isEmpty, "no grids in the source view")
        XCTAssertFalse(h.textView.subviews.contains { $0 is TableGridView })
        XCTAssertEqual(overlay.reservedHeights(), [:])
        XCTAssertEqual(overlay.shelved?.count, grids.count)
        XCTAssertTrue(grids.allSatisfy { $0.isAsleep && $0.cells.isEmpty && $0.warmCells.isEmpty && $0.superview == nil }, "the kept grids have no cell view")
        XCTAssertLessThanOrEqual(overlay.liveCellViewCount, loose, "no more cell views than the source view had")
        settle(h)
        let inSource = overlay.counts

        h.coordinator.setSourceMode(false)
        XCTAssertTrue(overlay.grids.elementsEqual(grids, by: ===), "the same grids")
        XCTAssertNil(overlay.shelved)
        XCTAssertEqual(overlay.counts.asleepMeasures, inSource.asleepMeasures, "no sleeping grid measured at once")
        settle(h)
        let after = overlay.counts
        XCTAssertEqual(after.asleepMeasures, inSource.asleepMeasures, "no sleeping grid measured")
        XCTAssertEqual(after.asleepStylings, inSource.asleepStylings)
        XCTAssertEqual(after.asleepLayouts, inSource.asleepLayouts)
        XCTAssertEqual(after.wakes - inSource.wakes, awake.count, "the grids near the screen wake")
        XCTAssertLessThanOrEqual(after.cellAnalyses - inSource.cellAnalyses, awakeCells, "only their cells are styled")
        XCTAssertEqual(after.cellStylings - inSource.cellStylings, awakeCells)
        XCTAssertEqual(grids.map(geometry), before, "every size and frame as it was")
        XCTAssertEqual(grids.map(\.keptSleepingTexts), keptTexts, "sleeping grids keep what they measured")
        assertLikeAFreshEditor(h, "back from the source view")
    }

    /// Only the tables edited in the source view are measured on the way back; one added there gets a grid, one removed loses its.
    func testOnlyTablesEditedInTheSourceViewAreMeasuredOnTheWayBack() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        let grids = overlay.grids
        h.coordinator.setSourceMode(true)
        // A cell of table 9 gets longer (the same lines: every later table is where it was).
        h.placeCaret(at: h.index(of: "item 9 ") + 6)
        h.type(" and more text in this cell")
        settle(h)
        let inSource = overlay.counts
        h.coordinator.setSourceMode(false)
        settle(h)
        XCTAssertTrue(overlay.grids.elementsEqual(grids, by: ===), "the same grids")
        XCTAssertEqual(overlay.counts.asleepMeasures - inSource.asleepMeasures, 1, "the edited table and no other")
        XCTAssertEqual(overlay.counts.asleepStylings - inSource.asleepStylings, GridSleepTests.cellsPerTable)
        XCTAssertEqual(overlay.grids[9].model.cell(1, 0), "item 9 and more text in this cell")
        assertLikeAFreshEditor(h, "a cell edited in the source view")

        // A table removed in the source view, and one added at the end.
        h.coordinator.setSourceMode(true)
        let start = h.index(of: "| Name | Count | Note | Tag |"), end = h.index(of: "## Part 1\n")
        h.textView.setSelectedRange(NSRange(location: start, length: end - start))
        h.type("gone\n\n")
        h.placeCaret(at: (h.textView.string as NSString).length)
        h.type("\n| new | table |\n| --- | --- |\n| 1 | 2 |\n")
        // (The caret at the very end gives the last, empty line the typing attributes' height, with or without this change: a fresh
        // editor's caret is at the start.)
        h.textView.setSelectedRange(NSRange(location: 0, length: 0))
        settle(h)
        h.coordinator.setSourceMode(false)
        settle(h)
        XCTAssertEqual(overlay.grids.count, grids.count)
        assertLikeAFreshEditor(h, "a table removed and one added in the source view")
    }

    /// A font size chosen in the source view measures every grid on the way back.
    func testAFontChangedInTheSourceViewMeasuresEveryGridOnTheWayBack() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        let grids = overlay.grids
        let before = grids.map(\.rowHeights)
        h.coordinator.setSourceMode(true)
        var bigger = Self.base
        bigger.size = 21
        h.coordinator.update(text: h.textView.string, settings: bigger)
        settle(h)
        XCTAssertTrue(overlay.grids.isEmpty)
        let inSource = overlay.counts
        h.coordinator.setSourceMode(false)
        XCTAssertEqual(gridMeasures(overlay.counts) - gridMeasures(inSource), grids.count, "every grid measured")
        settle(h)
        XCTAssertTrue(overlay.grids.elementsEqual(grids, by: ===))
        for (k, grid) in grids.enumerated() { XCTAssertNotEqual(grid.rowHeights, before[k], "grid \(k) has other row heights at 21 pt") }
        assertLikeAFreshEditor(h, "a font size changed in the source view")
    }

    /// A palette chosen in the source view measures nothing on the way back, and the cells have its colours.
    func testAPaletteChangedInTheSourceViewMeasuresNothingOnTheWayBack() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        let grids = overlay.grids
        h.coordinator.setSourceMode(true)
        h.window.appearance = NSAppearance(named: .darkAqua)
        h.coordinator.appearanceDidChange()
        settle(h)
        let inSource = overlay.counts
        h.coordinator.setSourceMode(false)
        settle(h)
        XCTAssertTrue(overlay.grids.elementsEqual(grids, by: ===))
        XCTAssertEqual(overlay.counts.asleepMeasures, inSource.asleepMeasures)
        XCTAssertEqual(overlay.counts.asleepStylings, inSource.asleepStylings)
        assertLikeAFreshEditor(h, "a palette changed in the source view", dark: true)
    }

    /// A column width chosen in the source view: every grid is laid out for it on the way back (from what it kept, where it kept it).
    func testAColumnWidthChangedInTheSourceViewIsFollowedOnTheWayBack() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        h.coordinator.setSourceMode(true)
        var narrow = Self.base
        narrow.width = 560
        h.coordinator.update(text: h.textView.string, settings: narrow)
        settle(h)
        let inSource = overlay.counts
        h.coordinator.setSourceMode(false)
        settle(h)
        XCTAssertGreaterThan(gridMeasures(overlay.counts) - gridMeasures(inSource), 15)
        assertLikeAFreshEditor(h, "a column width changed in the source view")
    }

    // MARK: E3b, a grid moves with its table

    private func insert(_ h: EditorHarness, _ text: String, at offset: Int) {
        h.textView.insertText(text, replacementRange: NSRange(location: offset, length: 0))
    }

    private func delete(_ h: EditorHarness, _ range: NSRange) { h.textView.insertText("", replacementRange: range) }

    private static let pastedTable = "| pasted | table |\n| --- | --- |\n| with | **four** cells |\n\n"

    /// Lines pasted above tables, with a table among them, and the paste undone: every table that was there keeps its grid and what
    /// it measured, and only the pasted table is measured.
    func testATablePastedAboveMeasuresOnlyItself() throws {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        let grids = overlay.grids
        XCTAssertGreaterThan(grids.filter(\.isAsleep).reduce(0) { $0 + $1.keptSleepingTexts }, 0)
        let before = grids.map(geometry), keptTexts = grids.map(\.keptSleepingTexts)
        let counts = overlay.counts
        // In front of the heading of part 3: tables 0 to 2 stay, 3 to 24 move down.
        let at = h.index(of: "## Part 3\n")
        insert(h, "Pasted line one.\n\nPasted line two.\n\n" + Self.pastedTable, at: at)
        XCTAssertEqual(overlay.grids.count, grids.count + 1)
        XCTAssertTrue(overlay.grids[..<3].elementsEqual(grids[..<3], by: ===), "the tables above keep their grids")
        XCTAssertTrue(overlay.grids[4...].elementsEqual(grids[3...], by: ===), "the tables below keep theirs, one place on")
        XCTAssertFalse(grids.contains { $0 === overlay.grids[3] }, "the pasted table has a new grid")
        var wanted = counts
        wanted.asleepMeasures += 1                      // (the pasted table, far from the screen)
        wanted.asleepStylings += 4
        wanted.asleepLayouts = overlay.counts.asleepLayouts
        wanted.cellAnalyses += 4
        wanted.cellStylings += 4
        XCTAssertEqual(overlay.counts.asleepLayouts - counts.asleepLayouts, 4, "its four cells laid out")
        XCTAssertEqual(overlay.counts, wanted, "the pasted table is measured and no other")
        XCTAssertEqual(grids.map(\.keptSleepingTexts), keptTexts)
        for (k, grid) in grids.enumerated() {
            var was = before[k]
            was.frame = grid.frame                       // (the frame follows at the next reposition)
            XCTAssertEqual(geometry(grid), was, "grid \(k) keeps every size")
        }
        assertLikeAFreshEditor(h, "a table pasted above")
        XCTAssertEqual(overlay.counts.asleepMeasures, wanted.asleepMeasures, "nor once placed")

        // Undone: the pasted table's grid goes and every other is where it was, unmeasured.
        let settled = overlay.counts
        try XCTUnwrap(h.textView.undoManager).undo()
        XCTAssertEqual(h.textView.string, Self.text)
        XCTAssertTrue(overlay.grids.elementsEqual(grids, by: ===), "the same grids")
        XCTAssertEqual(overlay.counts.asleepMeasures, settled.asleepMeasures)
        XCTAssertEqual(overlay.counts.asleepStylings, settled.asleepStylings)
        XCTAssertEqual(overlay.counts.asleepLayouts, settled.asleepLayouts)
        // (Undo scrolls to where the paste was: the grids that come near the screen wake, which measures each once with its own cells.)
        let woken = overlay.counts.wakes - settled.wakes
        XCTAssertEqual(overlay.counts.awakeMeasures - settled.awakeMeasures, woken, "no awake grid measured but the ones that woke")
        XCTAssertLessThanOrEqual(overlay.counts.cellAnalyses - settled.cellAnalyses, woken * GridSleepTests.cellsPerTable)
        assertLikeAFreshEditor(h, "the paste undone")
        // (Undo scrolls to where the paste was, so other grids are awake now: every size and frame, not who sleeps.)
        func sizes(_ g: Geometry) -> Geometry { var g = g; g.asleep = false; return g }
        XCTAssertEqual(grids.map(geometry).map(sizes), before.map(sizes), "every size and frame as before the paste")
    }

    /// A table removed in the middle, and the removal undone: the others keep their grids; the one that comes back is measured.
    func testATableRemovedAboveMeasuresNoOtherTable() throws {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        let grids = overlay.grids
        let counts = overlay.counts
        let start = h.index(of: "| item 5 ") - ("| Name | Count | Note | Tag |\n| --- | ---: | :---: | :--- |\n" as NSString).length
        let end = h.index(of: "## Part 6\n")
        XCTAssertEqual((h.textView.string as NSString).substring(with: NSRange(location: start, length: 6)), "| Name")
        delete(h, NSRange(location: start, length: end - start))
        XCTAssertEqual(overlay.grids.count, grids.count - 1)
        XCTAssertTrue(overlay.grids.elementsEqual(grids[..<5] + grids[6...], by: ===), "every other table keeps its grid")
        XCTAssertEqual(overlay.counts, counts, "nothing measured, styled or woken")
        assertLikeAFreshEditor(h, "a table removed")
        let settled = overlay.counts
        try XCTUnwrap(h.textView.undoManager).undo()
        XCTAssertEqual(h.textView.string, Self.text)
        XCTAssertEqual(overlay.grids.count, grids.count)
        XCTAssertTrue((overlay.grids[..<5] + overlay.grids[6...]).elementsEqual(grids[..<5] + grids[6...], by: ===))
        XCTAssertEqual(overlay.counts.asleepMeasures - settled.asleepMeasures, 1, "the table that came back")
        XCTAssertEqual(overlay.counts.asleepStylings - settled.asleepStylings, GridSleepTests.cellsPerTable)
        assertLikeAFreshEditor(h, "the removal undone")
    }

    private static let twin = "| Name | Qty |\n| :--- | ---: |\n| apple | 3 |\n| pear | 12 |\n"
    /// Two tables with the same cells, text around them, and a third that differs.
    private static let twins = "# Twins\n\nFirst paragraph.\n\n" + twin + "\nBetween the two.\n\n" + twin + "\nAfter both.\n\n| other | table |\n| --- | --- |\n| x | y |\n\nThe end.\n"

    /// Two tables with the same cells: each keeps its own grid through edits above, between and below them; the one with the
    /// keyboard keeps its cell, selection and marked text, and the other never gets them.
    func testTwoTablesWithTheSameCellsKeepTheirOwnGrids() throws {
        let h = harness(Self.twins)
        let overlay = h.coordinator.tableOverlay!
        XCTAssertEqual(overlay.grids.count, 3)
        let first = overlay.grids[0], second = overlay.grids[1], third = overlay.grids[2]
        XCTAssertTrue(first.model.hasSameUnits(as: second.model))
        XCTAssertFalse(first.isAsleep || second.isAsleep)
        second.focus(TableCellPosition(row: 2, column: 0), selection: NSRange(location: 1, length: 2))
        let cell = second.cells[2][0]
        XCTAssertTrue(h.window.firstResponder === cell)
        func check(_ what: String, file: StaticString = #filePath, line: UInt = #line) {
            XCTAssertTrue(overlay.grids.count == 3 && overlay.grids[0] === first && overlay.grids[1] === second && overlay.grids[2] === third, "\(what): each table its own grid", file: file, line: line)
            XCTAssertTrue(h.window.firstResponder === cell, "\(what): the same cell has the keyboard", file: file, line: line)
            XCTAssertTrue(second.hasFocus && !first.hasFocus && !third.hasFocus, "\(what): the second table and no other", file: file, line: line)
            XCTAssertEqual(second.focusedPosition, TableCellPosition(row: 2, column: 0), "\(what)", file: file, line: line)
            XCTAssertEqual(cell.selectedRange(), NSRange(location: 1, length: 2), "\(what): the selection", file: file, line: line)
            XCTAssertEqual(cell.string, "pear", "\(what)", file: file, line: line)
            XCTAssertFalse(first.cells.joined().contains { $0.selectedRange().length > 0 }, "\(what): no selection in the first", file: file, line: line)
        }
        check("at first")
        let counts = overlay.counts
        insert(h, "A line above both.\n\n", at: h.index(of: "First paragraph."))
        check("a line above both")
        insert(h, "A line between.\n\n", at: h.index(of: "Between the two."))
        check("a line between them")
        insert(h, "A line below.\n\n", at: h.index(of: "After both."))
        check("a line below both")
        insert(h, Self.pastedTable, at: h.index(of: "The end."))
        XCTAssertTrue(overlay.grids.count == 4 && overlay.grids[0] === first && overlay.grids[1] === second && overlay.grids[2] === third)
        try XCTUnwrap(h.textView.undoManager).undo()
        check("a table added at the end and removed")
        XCTAssertEqual(overlay.counts.awakeMeasures, counts.awakeMeasures, "neither twin measured by any of it")
        XCTAssertEqual(overlay.counts.cellAnalyses + overlay.counts.cellAnalysisHits - counts.cellAnalyses - counts.cellAnalysisHits, 4, "only the pasted table's cells styled in full")

        // Marked text (an input method composing) in the second table's cell survives an edit above.
        cell.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: 4, length: 0))
        XCTAssertTrue(cell.hasMarkedText())
        insert(h, "More above.\n\n", at: h.index(of: "First paragraph."))
        XCTAssertTrue(overlay.grids[0] === first && overlay.grids[1] === second)
        XCTAssertTrue(cell.hasMarkedText() && h.window.firstResponder === cell, "still composing in the same cell")
        XCTAssertFalse(first.cells.joined().contains { $0.hasMarkedText() })
        cell.unmarkText()
        settle(h)
        XCTAssertEqual(overlay.layoutProblems(), [], h.geometryReport())
    }

    /// The first of two tables with the same cells is deleted while the second has the keyboard: the survivor is the second, with
    /// its grid, cell and selection. Undone, the first comes back with a grid of its own and takes nothing from the second.
    func testDeletingTheFirstOfTwoTablesWithTheSameCellsKeepsTheSecondsGrid() throws {
        let h = harness(Self.twins)
        let overlay = h.coordinator.tableOverlay!
        let first = overlay.grids[0], second = overlay.grids[1], third = overlay.grids[2]
        second.focus(TableCellPosition(row: 1, column: 1), selection: NSRange(location: 0, length: 1))
        let cell = second.cells[1][1]
        XCTAssertTrue(h.window.firstResponder === cell)
        let start = h.index(of: Self.twin), end = h.index(of: "Between the two.")
        delete(h, NSRange(location: start, length: end - start))
        XCTAssertEqual(overlay.grids.count, 2)
        XCTAssertTrue(overlay.grids[0] === second && overlay.grids[1] === third, "the survivor keeps the grid it had")
        XCTAssertNil(first.superview, "the deleted table's grid is gone")
        XCTAssertTrue(h.window.firstResponder === cell && second.hasFocus, "and the keyboard")
        XCTAssertEqual(cell.selectedRange(), NSRange(location: 0, length: 1))
        XCTAssertEqual(second.order, 0)
        settle(h)
        XCTAssertEqual(overlay.layoutProblems(), [], h.geometryReport())

        try XCTUnwrap(h.textView.undoManager).undo()
        XCTAssertEqual(h.textView.string, Self.twins)
        XCTAssertEqual(overlay.grids.count, 3)
        XCTAssertTrue(overlay.grids[1] === second && overlay.grids[2] === third, "undone: the second is the second again")
        XCTAssertFalse(overlay.grids[0] === second)
        XCTAssertTrue(h.window.firstResponder === cell && second.hasFocus && !overlay.grids[0].hasFocus, "the table that came back takes no keyboard")
        XCTAssertEqual(cell.selectedRange(), NSRange(location: 0, length: 1))
        h.window.makeFirstResponder(h.textView)
        h.textView.setSelectedRange(NSRange(location: 0, length: 0))
        assertLikeAFreshEditor(h, "the first twin deleted and brought back")
    }

    /// Typing in a cell of one of two tables with the same cells: that table keeps its grid and the keyboard, the twin is untouched.
    func testATableEditedInPlaceKeepsItsGridAndItsTwinIsUntouched() {
        let h = harness(Self.twins)
        let overlay = h.coordinator.tableOverlay!
        let first = overlay.grids[0], second = overlay.grids[1], third = overlay.grids[2]
        second.focus(TableCellPosition(row: 1, column: 0), atEnd: true)
        let cell = second.cells[1][0]
        let firstCells = Array(first.cells.joined())
        cell.insertText("s", replacementRange: cell.selectedRange())
        XCTAssertTrue(overlay.grids.count == 3 && overlay.grids[0] === first && overlay.grids[1] === second && overlay.grids[2] === third)
        XCTAssertEqual(second.model.cell(1, 0), "apples")
        XCTAssertEqual(first.model.cell(1, 0), "apple", "the twin's table is as it was")
        XCTAssertTrue(h.window.firstResponder === cell && second.hasFocus && !first.hasFocus)
        XCTAssertEqual(cell.selectedRange(), NSRange(location: 6, length: 0))
        XCTAssertTrue(Array(first.cells.joined()).elementsEqual(firstCells, by: ===))
        XCTAssertTrue(h.textView.string.contains("| apples") && h.textView.string.contains("| apple "), h.textView.string)
        // Typed back: the two are twins again, and each still has its own grid.
        cell.deleteBackward(nil)
        XCTAssertTrue(first.model.hasSameUnits(as: second.model))
        XCTAssertTrue(overlay.grids[0] === first && overlay.grids[1] === second && h.window.firstResponder === cell)
        h.window.makeFirstResponder(h.textView)
        h.textView.setSelectedRange(NSRange(location: 0, length: 0))
        assertLikeAFreshEditor(h, "a twin edited in place")
    }

    // MARK: E3c, a cell's analysis is kept

    private func cellCount(_ h: EditorHarness) -> Int { h.coordinator.tableOverlay.grids.reduce(0) { $0 + $1.model.rowCount * $1.model.columnCount } }

    /// A font size change styles and measures every cell again, and analyses none: each text was analysed when the document opened.
    func testAFontChangeAnalysesNoCell() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        let cells = cellCount(h)
        XCTAssertGreaterThan(overlay.counts.cellAnalyses, 100, "the cells were analysed on opening")
        XCTAssertLessThanOrEqual(overlay.cellAnalysisCache.count, cells)
        let counts = overlay.counts
        var bigger = Self.base
        bigger.size = 20
        h.coordinator.update(text: h.textView.string, settings: bigger)
        XCTAssertEqual(overlay.counts.cellAnalyses, counts.cellAnalyses, "no cell analysed")
        XCTAssertGreaterThanOrEqual(overlay.counts.cellAnalysisHits - counts.cellAnalysisHits, cells, "every cell's analysis found")
        XCTAssertEqual(overlay.counts.asleepMeasures + overlay.counts.awakeMeasures - counts.asleepMeasures - counts.awakeMeasures, overlay.grids.count, "every grid measured")
        assertLikeAFreshEditor(h, "a font size change")
        // The tables whose cells measure in every way (two normalisations of the same letters among them), awake and compared.
        let y = overlay.grids[overlay.grids.count - 4].frame.minY - 60
        h.scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
        h.scroll.reflectScrolledClipView(h.scroll.contentView)
        assertLikeAFreshEditor(h, "a font size change, the variety tables on screen")
        XCTAssertEqual(overlay.counts.cellAnalyses, counts.cellAnalyses, "nor when they wake")
    }

    /// Everything deleted and the deletion undone: every table comes back with the cells it had, and none is analysed.
    func testUndoOfDeletingEverythingAnalysesNoCell() throws {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        let cells = cellCount(h), grids = overlay.grids.count
        h.textView.insertText("", replacementRange: NSRange(location: 0, length: (h.textView.string as NSString).length))
        XCTAssertTrue(overlay.grids.isEmpty)
        settle(h)
        let counts = overlay.counts
        try XCTUnwrap(h.textView.undoManager).undo()
        XCTAssertEqual(h.textView.string, Self.text)
        XCTAssertEqual(overlay.grids.count, grids)
        XCTAssertEqual(overlay.counts.cellAnalyses, counts.cellAnalyses, "no cell analysed")
        XCTAssertGreaterThanOrEqual(overlay.counts.cellAnalysisHits - counts.cellAnalysisHits, cells)
        XCTAssertEqual(overlay.counts.asleepStylings - counts.asleepStylings >= cells - 64, true, "every cell styled and measured")
        h.textView.setSelectedRange(NSRange(location: 0, length: 0))
        h.scroll.contentView.scroll(to: .zero)
        h.scroll.reflectScrolledClipView(h.scroll.contentView)
        assertLikeAFreshEditor(h, "everything deleted and brought back")
    }

    /// The analyses are this editor's own: another editor on the same text analyses its cells itself, a cell being typed in is
    /// analysed on every key and not kept, and closing the window empties the cache.
    func testTheCacheIsTheEditorsOwnAndGoesWithItsWindow() {
        let a = harness(Self.twins)
        let first = a.coordinator.tableOverlay!
        XCTAssertGreaterThan(first.cellAnalysisCache.count, 0)
        XCTAssertLessThanOrEqual(first.cellAnalysisCache.count, 10, "ten different texts in twenty cells")
        let b = harness(Self.twins)
        let second = b.coordinator.tableOverlay!
        XCTAssertFalse(first.cellAnalysisCache === second.cellAnalysisCache)
        XCTAssertGreaterThanOrEqual(second.counts.cellAnalyses, 10, "the second editor analyses its own cells")
        XCTAssertEqual(second.counts.cellAnalyses, first.counts.cellAnalyses, "as many as the first did: nothing came from it")

        // Typing in a cell: analysed on every key, and none of the passing texts is kept.
        let grid = first.grids[2]
        grid.focus(TableCellPosition(row: 1, column: 0), atEnd: true)
        let cell = grid.cells[1][0]
        let kept = first.cellAnalysisCache.count, analyses = first.counts.cellAnalyses
        for ch in ["a", "b", "*", "c", "*"] { cell.insertText(ch, replacementRange: cell.selectedRange()) }
        XCTAssertEqual(cell.string, "xab*c*")
        XCTAssertGreaterThanOrEqual(first.counts.cellAnalyses - analyses, 5)
        XCTAssertEqual(first.cellAnalysisCache.count, kept, "none of the texts typed through is kept")
        a.window.makeFirstResponder(a.textView)

        a.coordinator.windowWillClose()
        XCTAssertEqual(first.cellAnalysisCache.count, 0)
        XCTAssertEqual(first.cellAnalysisCache.units, 0)
        XCTAssertGreaterThan(second.cellAnalysisCache.count, 0, "the other editor's is its own")
    }
}

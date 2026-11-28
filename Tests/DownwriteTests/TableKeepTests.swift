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
            XCTAssertTrue(mine.model == theirs.model, "\(what): grid \(k) shows its table", file: file, line: line)
            XCTAssertEqual(mine.order, k, "\(what): grid \(k)'s order", file: file, line: line)
            let same = close(mine.columnWidths, theirs.columnWidths) && close(mine.rowHeights, theirs.rowHeights)
                && abs(mine.totalHeight - theirs.totalHeight) <= 0.01 && abs(mine.frame.minY - theirs.frame.minY) <= 0.01
                && abs(mine.frame.height - theirs.frame.height) <= 0.01 && abs(mine.frame.width - theirs.frame.width) <= 0.01
            XCTAssertTrue(same, "\(what): grid \(k)\n  \(geometry(mine))\n  \(geometry(theirs))", file: file, line: line)
            XCTAssertEqual(mine.isAsleep, theirs.isAsleep, "\(what): grid \(k) asleep", file: file, line: line)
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
}

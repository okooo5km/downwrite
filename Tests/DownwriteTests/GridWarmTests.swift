import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// Waking a grid costs about a quarter of a millisecond a cell, and `TableOverlay.updateAttachment` runs inside every scroll step
/// (2026-11-28-resident-memory, A1b). So only a grid on the screen (or within `wakeNowMargin` of it) wakes in that call; one that is
/// only near is given its cells a few at a time by timed steps (`warmCellsPerStep`, `warmInterval`) and goes in when they are all
/// there, and cells given back are reset the same way.
@MainActor
final class GridWarmTests: XCTestCase {
    private let perTable = GridSleepTests.cellsPerTable

    /// The default pacing, with steps far enough apart for a test to look between two of them.
    private func harness(interval: TimeInterval = 0.02) -> EditorHarness {
        let h = EditorHarness(text: GridSleepTests.document(), size: NSSize(width: 960, height: 700))
        closeWhenDone(h)
        h.pinColumnWidth()
        let overlay = h.coordinator.tableOverlay!
        overlay.voiceOverOverride = false
        overlay.warmInterval = interval
        XCTAssertTrue(overlay.wakesNearGridsOverTime, "the default")
        h.window.makeFirstResponder(h.textView)
        for _ in 0..<3 {
            h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
            overlay.reposition()
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        XCTAssertTrue(finish(h), "the grids near the screen at opening are in")
        return h
    }

    private func scroll(_ h: EditorHarness, toY y: CGFloat) {
        let clip = h.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: y))
        h.scroll.reflectScrolledClipView(clip)
    }

    private func cellCount(_ grid: TableGridView) -> Int { grid.cells.reduce(0) { $0 + $1.count } }

    /// Turns the run loop until one more step was taken or none is due. False: no step came.
    private func nextStep(_ h: EditorHarness) -> Bool {
        let overlay = h.coordinator.tableOverlay!
        let steps = overlay.warmSteps
        let end = Date().addingTimeInterval(5)
        while overlay.isWarming, overlay.warmSteps == steps, Date() < end {
            _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.002))
        }
        return overlay.warmSteps > steps
    }

    /// Lets every step run. True when none is due any more.
    private func finish(_ h: EditorHarness) -> Bool {
        let overlay = h.coordinator.tableOverlay!
        let end = Date().addingTimeInterval(20)
        while overlay.isWarming, Date() < end { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.005)) }
        return !overlay.isWarming
    }

    private struct Zones { var now: [TableGridView] = [], near: [TableGridView] = [] }

    /// The grids on the screen or within the margin of it, and the ones that are only near.
    private func zones(_ h: EditorHarness) -> Zones {
        let now = h.textView.visibleRect.insetBy(dx: 0, dy: -TableOverlay.wakeNowMargin), near = h.textView.nearVisibleRect
        var z = Zones()
        for grid in h.coordinator.tableOverlay.grids where grid.frame.intersects(near) {
            if grid.frame.intersects(now) { z.now.append(grid) } else { z.near.append(grid) }
        }
        return z
    }

    private func problems(_ h: EditorHarness) -> String { h.coordinator.tableOverlay.layoutProblems().joined(separator: "\n") }

    // MARK: 1. The bound

    func testAScrollStepWakesOnlyWhatIsOnScreenAndTheRestComesInAFewCellsAtATime() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        XCTAssertEqual(overlay.warmCellsPerStep, 6, "the default")
        XCTAssertEqual(overlay.warmInterval, 0.02)
        // A jump far down the document: every grid there was asleep.
        let target = overlay.grids[30]
        XCTAssertTrue(overlay.grids[26...36].allSatisfy { $0.isAsleep && $0.warmCells.isEmpty })
        let heights = overlay.grids.map(\.totalHeight)
        var reports = 0
        let report = overlay.onReservedHeightsChanged
        overlay.onReservedHeightsChanged = { reports += 1; report?() }
        let before = overlay.counts
        scroll(h, toY: target.frame.minY - 200)
        let z = zones(h)
        XCTAssertGreaterThanOrEqual(z.now.count, 1)
        XCTAssertGreaterThanOrEqual(z.near.count, 3, "several grids came near the screen in one step")
        // In the call: the grids on screen, whole; nothing of the others.
        XCTAssertEqual(overlay.counts.wakes - before.wakes, z.now.count, "only the grids on the screen woke in the scroll step")
        XCTAssertEqual(overlay.counts.cellsMade + overlay.counts.cellsReused - before.cellsMade - before.cellsReused, z.now.count * perTable)
        XCTAssertTrue(z.near.allSatisfy { $0.isAsleep && $0.cells.isEmpty && $0.warmCells.isEmpty && $0.superview == nil },
                      "a grid that is only near the screen waits, out of the view")
        XCTAssertTrue(overlay.isWarming, "and a step is due")
        // Step by step: at most the bound's cells, or one grid put in, never both.
        var steps = 0
        var last = overlay.counts
        var pool = overlay.pool.count
        while nextStep(h) {
            steps += 1
            let cells = overlay.counts.cellsMade + overlay.counts.cellsReused - last.cellsMade - last.cellsReused
            let wakes = overlay.counts.wakes - last.wakes
            XCTAssertLessThanOrEqual(cells, overlay.warmCellsPerStep, "step \(steps)")
            XCTAssertLessThanOrEqual(wakes, 1, "step \(steps)")
            XCTAssertFalse(cells > 0 && wakes > 0, "step \(steps): cells are made in one step and the grid goes in in another")
            XCTAssertLessThanOrEqual(overlay.pool.count - pool, overlay.warmCellsPerStep, "step \(steps): cells given back are reset a few at a time")
            XCTAssertEqual(overlay.counts.awakeMeasures - last.awakeMeasures, wakes, "step \(steps): a grid is measured when it goes in")
            last = overlay.counts
            pool = overlay.pool.count
            if steps > 500 { break }
        }
        XCTAssertFalse(overlay.isWarming)
        XCTAssertGreaterThanOrEqual(steps, z.near.count * (perTable / overlay.warmCellsPerStep + 1))
        XCTAssertTrue(z.near.allSatisfy { !$0.isAsleep && cellCount($0) == perTable && $0.superview === h.textView && $0.warmCells.isEmpty },
                      "after the steps every grid near the screen is in, with its cells")
        XCTAssertTrue(z.near.allSatisfy { g in g.cells.joined().allSatisfy { $0.superview === g && $0.grid === g } })
        XCTAssertEqual(overlay.counts.wakes - before.wakes, z.now.count + z.near.count)
        XCTAssertEqual(overlay.grids.map(\.totalHeight), heights, "no height changed by waking")
        XCTAssertEqual(reports, 0)
        XCTAssertTrue(overlay.retired.isEmpty, "every cell given back was reset")
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    // MARK: 2. On the screen at once

    func testAGridThatComesOntoTheScreenIsAwakeAndInTheViewInTheSameCall() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        // Straight onto the screen from far away.
        let a = overlay.grids[40]
        XCTAssertTrue(a.isAsleep)
        scroll(h, toY: a.frame.minY - 100)
        XCTAssertTrue(a.frame.intersects(h.textView.visibleRect))
        XCTAssertFalse(a.isAsleep, "a grid on the screen is never without its cells")
        XCTAssertEqual(cellCount(a), perTable)
        XCTAssertTrue(a.superview === h.textView)
        // Within the margin below the screen, not on it.
        let b = overlay.grids[20]
        XCTAssertTrue(b.isAsleep)
        scroll(h, toY: b.frame.minY - h.textView.visibleRect.height - TableOverlay.wakeNowMargin + 10)
        XCTAssertFalse(b.frame.intersects(h.textView.visibleRect))
        XCTAssertTrue(!b.isAsleep && cellCount(b) == perTable && b.superview === h.textView, "within the margin of the screen")
        XCTAssertTrue(finish(h))
        // Half made ahead, then onto the screen before the steps are done: it takes the cells it has and makes the rest.
        let c = overlay.grids[5]
        XCTAssertTrue(c.isAsleep)
        scroll(h, toY: c.frame.maxY + 300)                   // (above the screen, near)
        XCTAssertTrue(c.isAsleep && c.frame.intersects(h.textView.nearVisibleRect))
        while c.warmCells.count < overlay.warmCellsPerStep, nextStep(h) {}
        let ahead = c.warmCells
        XCTAssertTrue(c.isAsleep, "still waiting")
        XCTAssertTrue(!ahead.isEmpty && ahead.count < perTable, "\(ahead.count) cells made ahead")
        XCTAssertTrue(ahead.allSatisfy { $0.superview == nil && $0.grid === c })
        let before = overlay.counts
        scroll(h, toY: c.frame.minY - 50)
        XCTAssertTrue(!c.isAsleep && cellCount(c) == perTable && c.superview === h.textView)
        XCTAssertTrue(c.warmCells.isEmpty)
        let flat = Array(c.cells.joined())
        XCTAssertTrue(zip(flat, ahead).allSatisfy { $0 === $1 }, "the cells made ahead are the grid's first cells")
        XCTAssertTrue(flat.allSatisfy { $0.superview === c })
        // (Other grids may have woken in the same call: at least this one's cells were not made twice.)
        let woken = overlay.counts.wakes - before.wakes
        XCTAssertEqual(overlay.counts.cellsMade + overlay.counts.cellsReused - before.cellsMade - before.cellsReused, woken * perTable - ahead.count)
        guard cellCount(c) == perTable else { return }       // (reported above; the cells below are not there to read)
        for r in 0..<c.model.rowCount { for col in 0..<c.model.columnCount { XCTAssertEqual(c.cells[r][col].string, c.model.cell(r, col)) } }
        XCTAssertTrue(finish(h))
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    // MARK: 3. Closing

    func testClosingWhileGridsWaitLeavesNoCellViewAndNothingWakesAfterwards() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        scroll(h, toY: overlay.grids[30].frame.minY - 200)
        XCTAssertTrue(nextStep(h))
        XCTAssertTrue(nextStep(h))
        XCTAssertTrue(overlay.isWarming)
        XCTAssertTrue(overlay.grids.contains { !$0.warmCells.isEmpty }, "some grid has cells made ahead")
        XCTAssertFalse(overlay.retired.isEmpty, "and the grids that slept gave cells back that wait to be reset")
        h.window.close()
        XCTAssertTrue(h.coordinator.isClosed)
        XCTAssertEqual(overlay.liveCellViewCount, 0, "no cell view in a grid, made ahead, given back, in the pool or measuring")
        XCTAssertTrue(overlay.grids.allSatisfy { $0.isAsleep && $0.warmCells.isEmpty && $0.cells.isEmpty && $0.superview == nil })
        XCTAssertFalse(overlay.isWarming, "no step is due after closing")
        let closed = overlay.counts, steps = overlay.warmSteps
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(overlay.counts, closed, "nothing woke, was made or measured after closing")
        XCTAssertEqual(overlay.warmSteps, steps)
        XCTAssertEqual(overlay.liveCellViewCount, 0)
    }

    // MARK: 4. VoiceOver

    func testWithVoiceOverOnEveryGridWakesAtOnce() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        XCTAssertGreaterThan(overlay.grids.filter(\.isAsleep).count, 40)
        overlay.voiceOverOverride = true
        // (No run-loop turn in between.)
        XCTAssertTrue(overlay.grids.allSatisfy { !$0.isAsleep && cellCount($0) == perTable && $0.superview === h.textView },
                      "with VoiceOver on every grid is in with its cells, in the same call")
        scroll(h, toY: overlay.grids[30].frame.minY)
        XCTAssertTrue(overlay.grids.allSatisfy { !$0.isAsleep && $0.superview === h.textView })
    }

    // MARK: 5. Cells made ahead go when what they show does

    func testCellsMadeAheadAreDroppedWhenTheTableOrTheStyleChanges() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        func waitingGrid() -> TableGridView? {
            scroll(h, toY: overlay.grids[30].frame.minY - 200)
            XCTAssertTrue(nextStep(h))
            XCTAssertTrue(nextStep(h))
            return overlay.grids.first { $0.isAsleep && !$0.warmCells.isEmpty }
        }
        guard let grid = waitingGrid() else { return XCTFail("no grid has cells made ahead") }
        let k = grid.order
        // The table's text changes while it waits.
        let text = h.textView.string
        let changed = text.replacingOccurrences(of: "| item \(k) |", with: "| changed \(k) |")
        XCTAssertNotEqual(changed, text)
        h.coordinator.update(text: changed, settings: EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720))
        XCTAssertTrue(overlay.grids[k] === grid)
        XCTAssertTrue(grid.warmCells.isEmpty || grid.warmCells.allSatisfy { $0.string != "item \(k)" }, "no cell made for the old text is kept")
        for _ in 0..<3 { overlay.reposition(); RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
        XCTAssertTrue(finish(h))
        if grid.isAsleep { scroll(h, toY: grid.frame.minY - 50) }
        guard cellCount(grid) == perTable else { return XCTFail("the changed grid did not wake") }
        XCTAssertEqual(grid.cells[1][0].string, "changed \(k)")
        XCTAssertTrue(problems(h).isEmpty, problems(h))
        // The style changes while another waits.
        scroll(h, toY: 0)
        XCTAssertTrue(finish(h))
        guard let second = waitingGrid() else { return XCTFail("no grid has cells made ahead the second time") }
        h.window.appearance = NSAppearance(named: .darkAqua)       // (a new palette: colours only, but these cells have the old ones)
        h.coordinator.appearanceDidChange()
        XCTAssertTrue(h.coordinator.styler.palette.isDark)
        XCTAssertTrue(second.warmCells.isEmpty, "cells styled for the old look are not kept")
    }
}

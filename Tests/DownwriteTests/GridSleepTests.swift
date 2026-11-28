import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// Grids far from the screen sleep (2026-11-28-resident-memory, A1): a grid out of the view hierarchy and a further screen's height
/// away has no cell views (a text view with its own text system each), only its model and sizes, which the overlay's one measuring
/// cell keeps up to date. It wakes (cells made, or taken from the overlay's pool) before it is attached or given the keyboard.
@MainActor
final class GridSleepTests: XCTestCase {
    static let cellsPerTable = 16

    /// 60 tables of 4 × 4 cells between paragraphs: 960 cells, far taller than the window.
    static func document(tables: Int = 60) -> String {
        let prose = "The quiet river carried small boats past old stone houses while evening light settled over the fields and hills."
        var out = ["# Tables", ""]
        for i in 0..<tables {
            out += ["## Part \(i)", "", prose, "", prose, "",
                    "| Name | Count | Note | Tag |", "| --- | ---: | :---: | :--- |",
                    "| item \(i) | \(i) | **bold** \(i) | `t\(i)` |", "| other \(i) | \(i + 1) | *it* | x |",
                    "| last \(i) | 0 | [l](https://example.com) | y |", ""]
        }
        out += ["The end.", ""]
        return out.joined(separator: "\n")
    }

    /// Tables that measure in every way a cell can: wrapped text, hidden syntax, fallback fonts, line breaks, empty cells, many
    /// columns, every alignment, one row only.
    static let variety = """
    # Variety

    | Name | Qty |
    | :--- | ---: |
    | apple | 3 |
    | pear | **12** |

    Text.

    | Left | Centre | Right | None |
    | :--- | :---: | ---: | --- |
    | a long cell that has to wrap once the column is narrow enough for it, with **bold words** and *italic ones* in it | `code span` and [a link](https://example.com/path) | :tada: 🎉 emoji | $x^2 + y_1$ math |
    |  | first<br>second<br>third |  | ~~gone~~ and <u>under</u> |
    | cafe\u{301} and café | 表格里的中文内容，足够长的时候也要换行 | H~2~O x^2^ | \\| pipe \\| |
    | \u{212B}\u{212B}\u{212B}\u{212B} | \u{C5}\u{C5}\u{C5}\u{C5} | \u{212A}\u{212A}\u{212A}\u{2126}\u{2126} | KKK\u{3A9}\u{3A9} |
    | e\u{301}e\u{301}e\u{301} | ééé | x |  |

    More text.

    | A | B | C | D | E | F | G | H | I | J | K | L |
    | - | - | - | - | - | - | - | - | - | - | - | - |
    | one | two | three | four | five | six | seven | eight | nine | ten | eleven | twelve |
    | 1 | 22 | 333 | 4444 | 55555 | 666666 | 7777777 | 88888888 | 999999999 | 0 | **b** | *i* |

    Header only:

    | **Only** | a `header` | |
    | --- | :---: | ---: |

    Empty body cells:

    |  |  |
    | --- | --- |
    |  |  |
    | x |  |

    End.

    """

    private func harness(_ text: String, size: NSSize = NSSize(width: 960, height: 700)) -> EditorHarness {
        let h = EditorHarness(text: text, size: size)
        closeWhenDone(h)
        h.pinColumnWidth()
        h.coordinator.tableOverlay.voiceOverOverride = false   // whatever the Mac running the tests has
        // These tests are about which grids have cells: a grid near the screen wakes at once here (over time: `GridWarmTests`).
        h.coordinator.tableOverlay.wakesNearGridsOverTime = false
        h.window.makeFirstResponder(h.textView)
        settle(h)
        return h
    }

    private func settle(_ h: EditorHarness) {
        for _ in 0..<3 {
            h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
            h.coordinator.tableOverlay.reposition()
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
    }

    private func tick(_ seconds: TimeInterval = 0.03) { RunLoop.current.run(until: Date().addingTimeInterval(seconds)) }

    private func scroll(_ h: EditorHarness, toY y: CGFloat) {
        let clip = h.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: y))
        h.scroll.reflectScrolledClipView(clip)
    }

    private func maxScrollY(_ h: EditorHarness) -> CGFloat { max(0, h.textView.frame.height - h.scroll.contentView.bounds.height) }

    /// Scrolls from the top to the end a screen at a time, so every grid comes near the screen once.
    private func scrollToEndInSteps(_ h: EditorHarness) {
        let step = h.scroll.contentView.bounds.height
        var y: CGFloat = 0
        while y < maxScrollY(h) { scroll(h, toY: y); y += step }
        scroll(h, toY: maxScrollY(h))
    }

    /// Table `k` as the document's text has it now.
    private func documentModel(_ h: EditorHarness, _ k: Int) -> TableModel? {
        let tables = MarkdownAnalyzer.analyze(h.textView.string).tables.filter(\.isGrid)
        return k < tables.count ? tables[k].model : nil
    }

    private func cellCount(_ grid: TableGridView) -> Int { grid.cells.reduce(0) { $0 + $1.count } }

    private struct Sizes: CustomStringConvertible {
        var columns: [CGFloat], rows: [CGFloat], table: CGSize, total: CGFloat
        var description: String { "columns \(columns) rows \(rows) table \(table) total \(total)" }
    }

    private func sizes(_ g: TableGridView) -> Sizes { Sizes(columns: g.columnWidths, rows: g.rowHeights, table: g.tableSize, total: g.totalHeight) }

    private func assertSame(_ a: Sizes, _ b: Sizes, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        func close(_ x: [CGFloat], _ y: [CGFloat]) -> Bool { x.count == y.count && zip(x, y).allSatisfy { abs($0 - $1) <= 0.01 } }
        let same = close(a.columns, b.columns) && close(a.rows, b.rows) && abs(a.total - b.total) <= 0.01
            && abs(a.table.width - b.table.width) <= 0.01 && abs(a.table.height - b.table.height) <= 0.01
        XCTAssertTrue(same, "\(what):\n  \(a)\n  \(b)", file: file, line: line)
    }

    private func problems(_ h: EditorHarness) -> String { h.coordinator.tableOverlay.layoutProblems().joined(separator: "\n") }

    // MARK: 1. The measuring cell and a grid's own cells agree

    /// For every table, at three column widths and two font sizes: the sizes measured asleep (by the overlay's one measuring cell) are
    /// the sizes its own cells measure once awake, whichever came first, and a width change measured asleep from the kept natural
    /// widths agrees too.
    func testSizesAreTheSameAsleepAndAwake() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let readme = try String(contentsOf: root.appendingPathComponent("README.md"), encoding: .utf8)
        let text = Self.variety + "\n" + TableGridTests.doc + "\n" + (try FoldTests.fixtureF()) + "\n\n" + readme
        let h = harness(text)
        let overlay = h.coordinator.tableOverlay!
        XCTAssertGreaterThanOrEqual(overlay.grids.count, 7)
        var compared = 0, wrapped = 0
        for size in [17.0, 24.0] {
            h.coordinator.update(text: text, settings: EditorSettings(font: .avenirNext, size: size, lineHeight: 1.45, width: 720))
            settle(h)
            let minLine = h.coordinator.styler.cellLineHeight
            for (k, grid) in overlay.grids.enumerated() {
                grid.removeFromSuperview()
                grid.sleep(force: true)
                XCTAssertTrue(grid.isAsleep)
                XCTAssertTrue(grid.cells.isEmpty)
                for (n, width) in [CGFloat(720), 480, 300].enumerated() {
                    let what = "grid \(k), size \(size), width \(width)"
                    // (The first width is measured in full; the others from the natural widths kept while asleep.)
                    if n == 0 { grid.apply(model: grid.model, forceRestyle: true) }
                    grid.relayout(maxTableWidth: width)
                    let asleep = sizes(grid)
                    XCTAssertEqual(asleep.columns.count, grid.model.columnCount, what)
                    XCTAssertEqual(asleep.rows.count, grid.model.rowCount, what)
                    XCTAssertFalse(grid.wake(), "\(what): waking changed the height")
                    XCTAssertFalse(grid.isAsleep)
                    XCTAssertEqual(cellCount(grid), grid.model.rowCount * grid.model.columnCount, what)
                    let awake = sizes(grid)
                    assertSame(asleep, awake, "\(what), asleep then awake")
                    if awake.rows.contains(where: { $0 > 2 * minLine + 2 * GridMetrics.padY - 1 }) { wrapped += 1 }
                    // The cells tile the table exactly as the sizes say.
                    var y = GridMetrics.top
                    for r in 0..<grid.model.rowCount {
                        var x = GridMetrics.leftGutter
                        for c in 0..<grid.model.columnCount {
                            XCTAssertEqual(grid.cells[r][c].frame, NSRect(x: x, y: y, width: awake.columns[c], height: awake.rows[r]), what)
                            x += awake.columns[c]
                        }
                        y += awake.rows[r]
                    }
                    grid.sleep(force: true)
                    XCTAssertTrue(grid.isAsleep)
                    grid.relayout(maxTableWidth: width)
                    assertSame(awake, sizes(grid), "\(what), awake then asleep")
                    compared += 1
                }
            }
        }
        XCTAssertGreaterThanOrEqual(compared, 42)
        XCTAssertGreaterThan(wrapped, 6, "some of the tables wrapped: the heights compared are not all one line")
    }

    /// The measuring cell shows one cell after another: it must take each text as given. A cell's own view keeps what the user typed
    /// when the model's text means the same, and to `String` a text and its canonical equivalent are equal (KELVIN SIGN and K, which
    /// a font may draw at different widths), so the measurer never takes that shortcut.
    func testTheMeasuringCellTakesEveryTextItIsGiven() {
        let h = harness(TableGridTests.doc)
        let measurer = h.coordinator.tableOverlay.measurer
        func show(_ text: String) -> [UInt16] {
            measurer.configure(position: TableCellPosition(row: 1, column: 0), text: text, header: false, alignment: .none, force: true)
            return Array(measurer.string.utf16)
        }
        for (first, second) in [("K", "\u{212A}"), ("\u{212A}", "K"), ("\u{C5}", "A\u{30A}"), ("e\u{301}", "\u{E9}"), ("\u{2126}", "\u{3A9}")] {
            XCTAssertEqual(first, second, "the two are canonically equivalent")
            XCTAssertNotEqual(Array(first.utf16), Array(second.utf16))
            XCTAssertEqual(show(first), Array(first.utf16))
            XCTAssertEqual(show(second), Array(second.utf16), "the measuring cell kept the text of the cell before")
            XCTAssertEqual(measurer.textStorage?.length, second.utf16.count)
        }
        XCTAssertEqual(measurer.accessibilityIdentifier(), "", "the measuring cell sets no accessibility names")
        XCTAssertNil(measurer.superview)
    }

    /// A cell view is styled in full by its first `configure` after it was made or given back, whatever it is given: an empty body
    /// cell with the default alignment is what a reset view already holds, and nothing else would style it.
    func testAReusedCellViewIsStyledInFullByItsFirstConfigure() {
        let h = harness(TableGridTests.doc)
        let overlay = h.coordinator.tableOverlay!
        let grid = overlay.grids[0]
        let styler = h.coordinator.styler!
        let body = styler.cellBaseAttributes(header: false, alignment: .left)[.font] as? NSFont
        let header = styler.cellBaseAttributes(header: true, alignment: .left)[.font] as? NSFont
        XCTAssertNotNil(body)
        XCTAssertNotEqual(body, header, "header cells are set in another font")
        for reused in [false, true] {
            let cell = TableCellView.make()
            cell.grid = grid
            if reused {
                cell.configure(position: TableCellPosition(row: 0, column: 1), text: "**Head**", header: true, alignment: .right)
                XCTAssertEqual(cell.typingAttributes[.font] as? NSFont, header)
                overlay.recycle(cell)
                XCTAssertTrue(overlay.pool.last === cell)
                XCTAssertTrue(overlay.dequeueCell() === cell)
                cell.grid = grid
            }
            cell.configure(position: TableCellPosition(row: 2, column: 0), text: "", header: false, alignment: .none)
            XCTAssertEqual(cell.typingAttributes[.font] as? NSFont, body, reused ? "a reused view" : "a new view")
            XCTAssertEqual(cell.selectedTextAttributes[.backgroundColor] as? NSColor, styler.palette.selection.nsColor)
            XCTAssertEqual(cell.insertionPointColor, styler.palette.accent.nsColor)
            XCTAssertEqual(cell.accessibilityIdentifier(), "table-cell-2-0")
            XCTAssertEqual(cell.accessibilityLabel(), "Table cell, row 2, column 1")
            cell.takeTextSystemApart()
        }
    }

    // MARK: 2. Which grids sleep

    func testFarGridsHaveNoCellsAndNearOnesDo() {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        XCTAssertEqual(overlay.grids.count, 60)
        func check(_ what: String) {
            let near = h.textView.nearVisibleRect
            let awakeZone = near.insetBy(dx: 0, dy: -max(h.textView.visibleRect.height, 200))
            for (k, grid) in overlay.grids.enumerated() {
                if grid.frame.intersects(near) {
                    XCTAssertFalse(grid.isAsleep, "\(what): grid \(k) is near the screen")
                    XCTAssertEqual(cellCount(grid), Self.cellsPerTable, "\(what): grid \(k)")
                    XCTAssertTrue(grid.superview === h.textView, "\(what): grid \(k)")
                    XCTAssertTrue(grid.cells.joined().allSatisfy { $0.superview === grid && $0.grid === grid }, "\(what): grid \(k)")
                } else if !grid.frame.intersects(awakeZone) {
                    XCTAssertTrue(grid.isAsleep, "\(what): grid \(k) is far from the screen")
                    XCTAssertTrue(grid.cells.isEmpty, "\(what): grid \(k)")
                    XCTAssertNil(grid.superview, "\(what): grid \(k)")
                    XCTAssertTrue(grid.subviews.isEmpty, "\(what): grid \(k)")
                }
            }
        }
        // Opening: the far grids never had cells, and each cell of a sleeping grid was styled once.
        check("opened")
        let opened = overlay.counts
        let awakeAtOpen = overlay.grids.filter { !$0.isAsleep }.count
        XCTAssertGreaterThan(awakeAtOpen, 0)
        XCTAssertLessThan(awakeAtOpen, 16)
        XCTAssertEqual(opened.cellsMade, awakeAtOpen * Self.cellsPerTable, "only the grids near the screen made cell views")
        XCTAssertEqual(opened.sleeps, 0)
        XCTAssertLessThanOrEqual(opened.asleepStylings, 2 * 60 * Self.cellsPerTable, "at most two stylings a cell to open")
        print("TIMING: opening 60 tables (960 cells) styled the measuring cell \(opened.asleepStylings) times and made \(opened.cellsMade) cell views")
        XCTAssertTrue(overlay.grids[59].isAsleep)

        scrollToEndInSteps(h)
        check("at the end")
        XCTAssertTrue(overlay.grids[0].isAsleep, "the first grid sleeps once the view is at the end")
        XCTAssertTrue(overlay.grids[0].cells.isEmpty)
        XCTAssertFalse(overlay.grids[59].isAsleep, "the last grid is awake")
        XCTAssertEqual(cellCount(overlay.grids[59]), Self.cellsPerTable)
        // Every grid came near the screen on the way: without sleeping all 960 cell views would be alive.
        XCTAssertLessThan(overlay.liveCellViewCount, 450, "cell views alive after scrolling through every table")
        XCTAssertLessThanOrEqual(overlay.pool.count, TableOverlay.poolLimit)
        XCTAssertGreaterThan(overlay.counts.sleeps, 30)
        XCTAssertGreaterThan(overlay.counts.cellsReused, 300, "the grids that woke on the way took their cells from the pool")
        XCTAssertLessThan(overlay.counts.cellsMade, 450)
        XCTAssertTrue(problems(h).isEmpty, problems(h))

        scroll(h, toY: 0)
        check("back at the top")
        XCTAssertTrue(overlay.grids[59].isAsleep)
        XCTAssertFalse(overlay.grids[0].isAsleep)
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    /// A grid at the edge of the near rect goes in and out of the text view as the view moves by it, and keeps its cells: it sleeps
    /// only a further screen's height away.
    func testAGridAtTheNearEdgeKeepsItsCells() {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        let grid = overlay.grids[30]
        XCTAssertTrue(grid.isAsleep)
        // How far below the scroll position the near rect ends.
        scroll(h, toY: 1000)
        let reach = h.textView.nearVisibleRect.maxY - 1000
        let inside = grid.frame.minY - reach + 5, outside = grid.frame.minY - reach - 5
        scroll(h, toY: inside)
        XCTAssertTrue(grid.superview === h.textView)
        XCTAssertFalse(grid.isAsleep)
        let cells = Array(grid.cells.joined())
        let before = overlay.counts
        for _ in 0..<6 {
            scroll(h, toY: outside)
            XCTAssertNil(grid.superview, "just outside the near rect the grid is out of the text view")
            XCTAssertFalse(grid.isAsleep, "but it keeps its cells")
            scroll(h, toY: inside)
            XCTAssertTrue(grid.superview === h.textView)
        }
        XCTAssertEqual(overlay.counts, before, "no cell view was made, reused or given back, and nothing was measured")
        XCTAssertTrue(zip(cells, grid.cells.joined()).allSatisfy { $0 === $1 }, "the same cell views")
        // A further screen away it sleeps.
        scroll(h, toY: outside - 2 * h.textView.visibleRect.height)
        XCTAssertTrue(grid.isAsleep)
        XCTAssertTrue(grid.cells.isEmpty)
    }

    // MARK: 3. Typing in the text

    func testTypingInTheTextMeasuresNoGridAndWakesNone() {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        h.placeCaret(at: h.index(of: "The quiet river") + 3)
        settle(h)
        let asleepBefore = overlay.grids.map(\.isAsleep)
        let before = overlay.counts
        for ch in ["x", "y", " ", "z"] {
            h.type(ch)
            settle(h)
        }
        XCTAssertTrue(h.textView.string.contains("Thexy z quiet river"))
        XCTAssertEqual(overlay.counts, before, "typing in a paragraph measured, woke or made nothing in any grid")
        XCTAssertEqual(overlay.grids.map(\.isAsleep), asleepBefore)
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    // MARK: 4. A far table changes

    func testAFarTableThatChangesIsMeasuredAsleep() {
        let text = Self.document()
        let h = harness(text)
        let overlay = h.coordinator.tableOverlay!
        let far = overlay.grids[50]
        XCTAssertTrue(far.isAsleep)
        let oldHeight = far.totalHeight
        let before = overlay.counts
        // The file changed on disk: two more rows, one of them long enough to wrap.
        let long = String(repeating: "a much longer note ", count: 12)
        let reloaded = text.replacingOccurrences(of: "| last 50 | 0 | [l](https://example.com) | y |",
                                                 with: "| last 50 | 0 | [l](https://example.com) | y |\n| new 50 | 1 | \(long)| z |\n| newer 50 | 2 | n | z |")
        XCTAssertNotEqual(reloaded, text)
        h.coordinator.update(text: reloaded, settings: EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720))
        settle(h)
        XCTAssertTrue(overlay.grids[50] === far)
        XCTAssertTrue(far.isAsleep, "the changed table is still far from the screen")
        XCTAssertTrue(far.cells.isEmpty)
        XCTAssertEqual(far.model.rowCount, 6)
        XCTAssertEqual(far.rowHeights.count, 6)
        XCTAssertGreaterThan(far.totalHeight, oldHeight + 2 * h.coordinator.styler.cellLineHeight, "two more rows, one wrapped")
        XCTAssertEqual(overlay.counts.cellsMade, before.cellsMade, "no cell view was made")
        XCTAssertEqual(overlay.counts.cellsReused, before.cellsReused)
        XCTAssertEqual(overlay.counts.wakes, before.wakes)
        XCTAssertEqual(overlay.counts.asleepMeasures, before.asleepMeasures + 1, "only the changed grid was measured")
        let firstLine = overlay.gridBlocks[50].firstLine
        XCTAssertEqual(overlay.reservedHeights()[firstLine] ?? 0, far.totalHeight, accuracy: 0.01)
        XCTAssertTrue(problems(h).isEmpty, problems(h))
        let asleep = sizes(far)
        XCTAssertFalse(far.wake(), "its own cells measure what the measuring cell did")
        assertSame(asleep, sizes(far), "the reloaded table")
    }

    /// The source view removes every grid; coming back makes them again, asleep, and only the ones near the screen get cells. A table
    /// edited as source meanwhile comes back with its new content.
    func testComingBackFromTheSourceViewMakesCellsOnlyNearTheScreen() {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        let c = h.coordinator
        c.setSourceMode(true)
        XCTAssertEqual(overlay.grids.count, 0)
        let at = (h.textView.string as NSString).range(of: "| item 55 |").location
        XCTAssertNotEqual(at, NSNotFound)
        h.select(at + 2)
        h.type("kiwi ")
        let before = overlay.counts
        c.setSourceMode(false)
        settle(h)
        XCTAssertEqual(overlay.grids.count, 60)
        let awake = overlay.grids.filter { !$0.isAsleep }
        XCTAssertFalse(awake.isEmpty)
        XCTAssertLessThan(awake.count, 16)
        XCTAssertEqual(overlay.counts.cellsMade + overlay.counts.cellsReused - before.cellsMade - before.cellsReused, awake.count * Self.cellsPerTable)
        // (Leaving the source view scrolls to the caret, which is in table 55.)
        XCTAssertTrue(overlay.grids[0].isAsleep)
        XCTAssertTrue(overlay.grids[0].cells.isEmpty)
        XCTAssertEqual(overlay.grids[55].model.cell(1, 0), "kiwi item 55")
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    // MARK: 5. The keyboard

    func testTheCaretMovingIntoAFarTableWakesIt() {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        let original = h.textView.string
        let far = overlay.grids[40]
        XCTAssertTrue(far.isAsleep)
        let block = overlay.gridBlocks[40]
        // The caret lands in the table's source (an arrow key, a find match): the keyboard goes to that cell.
        let target = block.range(of: TableCellPosition(row: 2, column: 0))!
        h.select(target.location)
        XCTAssertTrue(overlay.handOffNow())
        XCTAssertFalse(far.isAsleep)
        XCTAssertTrue(far.superview === h.textView)
        let cell = far.cells[2][0]
        XCTAssertTrue(h.window.firstResponder === cell, "the cell has the keyboard")
        XCTAssertEqual(cell.string, "other 40")
        // Typing writes the document, and undo takes it back.
        cell.insertText("kiwi ", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(h.textView.string.contains("| kiwi other 40 |"), "the edit reached the document")
        tick()
        h.textView.undoManager?.undo()
        XCTAssertEqual(h.textView.string, original)
        XCTAssertEqual(far.cells[2][0].string, "other 40")
        // A grid that has the keyboard stays awake wherever the view scrolls.
        scroll(h, toY: 0)
        if far.hasFocus {
            XCTAssertFalse(far.isAsleep)
            XCTAssertTrue(far.superview === h.textView)
        }
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    func testBackspaceBelowAFarTableGoesIntoItsLastCell() {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        let far = overlay.grids[45]
        XCTAssertTrue(far.isAsleep)
        let block = overlay.gridBlocks[45]
        XCTAssertTrue(overlay.enterTable(adjacentToCaret: NSMaxRange(block.range) + 1, backwards: true))
        XCTAssertFalse(far.isAsleep)
        XCTAssertTrue(h.window.firstResponder === far.cells[3][3])
        // Tab from the last cell adds a row; the keyboard follows into it.
        far.cells[3][3].insertTab(nil)
        tick()
        XCTAssertEqual(far.model.rowCount, 5)
        XCTAssertTrue(h.window.firstResponder === far.cells[4][0])
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    /// A command on a table that sleeps (Format ▸ Table with the caret in its source) changes the document and puts the keyboard in
    /// the cell the command names: the pending focus wakes the grid. Undo of the row takes the focused cell away and leaves the
    /// keyboard in the table.
    func testACommandOnASleepingTablePutsTheKeyboardInIt() {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        let original = h.textView.string
        let far = overlay.grids[35]
        XCTAssertTrue(far.isAsleep)
        let offset = overlay.gridBlocks[35].range(of: TableCellPosition(row: 3, column: 1))!.location
        overlay.perform(.insertRowBelow, atOffset: offset)
        tick()
        XCTAssertEqual(far.model.rowCount, 5)
        XCTAssertFalse(far.isAsleep)
        XCTAssertTrue(far.superview === h.textView)
        XCTAssertEqual(cellCount(far), 20)
        XCTAssertTrue(h.window.firstResponder === far.cells[4][1], "the new row's cell has the keyboard")
        far.cells[4][1].insertText("plum", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(documentModel(h, 35)?.cell(4, 1), "plum", "typing in the cell reached the document")
        tick()
        h.textView.undoManager?.undo()
        tick()
        h.textView.undoManager?.undo()
        tick()
        XCTAssertEqual(h.textView.string, original)
        XCTAssertEqual(far.model.rowCount, 4)
        XCTAssertEqual(cellCount(far), 16)
        XCTAssertTrue(h.window.firstResponder is TableCellView, "the keyboard stays in the table when its focused row goes")
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    func testAPasteIntoASleepingTableFillsItsCells() {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        let far = overlay.grids[38]
        XCTAssertTrue(far.isAsleep)
        far.pasteGrid([["p1", "p2"], ["p3", "p4"]], from: TableCellPosition(row: 1, column: 0))
        tick()
        XCTAssertEqual(documentModel(h, 38)?.rows[1].prefix(2).map { $0 }, ["p1", "p2"], "the pasted values are in the document")
        XCTAssertEqual(documentModel(h, 38)?.rows[2].prefix(2).map { $0 }, ["p3", "p4"])
        XCTAssertFalse(far.isAsleep)
        XCTAssertEqual(far.cells[2][1].string, "p4")
        XCTAssertTrue(h.window.firstResponder === far.cells[2][1], "the keyboard is in the last pasted cell")
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    /// Input-method text in a cell keeps its grid awake and in the text view wherever the view scrolls; once it is committed and the
    /// keyboard is back in the text, the grid sleeps.
    func testMarkedTextKeepsAGridAwake() {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        let grid = overlay.grids[30]
        grid.focus(TableCellPosition(row: 1, column: 0), atEnd: true)
        let cell = grid.cells[1][0]
        XCTAssertTrue(h.window.firstResponder === cell)
        cell.setMarkedText("ㅎ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(cell.hasMarkedText())
        XCTAssertTrue(grid.holdsKeyboard)
        let made = overlay.counts.cellsMade + overlay.counts.cellsReused
        scroll(h, toY: 0)
        overlay.updateAttachment()
        scroll(h, toY: maxScrollY(h))
        XCTAssertFalse(grid.isAsleep, "a grid with input-method text never sleeps")
        XCTAssertTrue(grid.superview === h.textView)
        XCTAssertTrue(grid.cells[1][0] === cell)
        XCTAssertTrue(cell.hasMarkedText(), "the marked text is still there")
        XCTAssertFalse(h.textView.string.contains("ㅎ"), "and not yet in the document")
        cell.unmarkText()
        cell.didChangeText()
        XCTAssertTrue(h.textView.string.contains("| item 30ㅎ |"), "committed, it is in the document")
        h.window.makeFirstResponder(h.textView)
        XCTAssertFalse(grid.holdsKeyboard)
        scroll(h, toY: 0)
        XCTAssertTrue(grid.isAsleep)
        XCTAssertGreaterThan(overlay.counts.cellsMade + overlay.counts.cellsReused, made - 1)
    }

    func testTheContextMenuOfACellInAGridThatSleptIsTheTableMenu() throws {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        let grid = overlay.grids[1]
        XCTAssertFalse(grid.isAsleep)
        scroll(h, toY: maxScrollY(h))
        XCTAssertTrue(grid.isAsleep)
        scroll(h, toY: 0)
        XCTAssertFalse(grid.isAsleep)
        XCTAssertGreaterThan(overlay.counts.cellsReused, 0)
        let cell = grid.cells[2][1]
        let event = try XCTUnwrap(NSEvent.mouseEvent(with: .rightMouseDown, location: .zero, modifierFlags: [], timestamp: 0,
                                                     windowNumber: h.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
        let menu = try XCTUnwrap(cell.menu(for: event))
        XCTAssertEqual(menu.title, "Table")
        let item = try XCTUnwrap(menu.items.first { $0.title == "Insert Row Below" })
        XCTAssertTrue(item.target === grid)
        XCTAssertTrue(item.isEnabled)
        XCTAssertEqual((item.representedObject as? TableMenuPayload)?.position, TableCellPosition(row: 2, column: 1))
        NSApp.sendAction(try XCTUnwrap(item.action), to: item.target, from: item)
        tick()
        XCTAssertEqual(grid.model.rowCount, 5)
        XCTAssertEqual(grid.model.cell(2, 0), "other 1")
        XCTAssertEqual(grid.model.cell(3, 0), "")
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    // MARK: 6. VoiceOver

    func testWithVoiceOverOnEveryGridIsAwake() {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        XCTAssertGreaterThan(overlay.grids.filter(\.isAsleep).count, 40)
        overlay.voiceOverOverride = true
        XCTAssertEqual(overlay.attachedGrids.count, 60)
        XCTAssertTrue(overlay.grids.allSatisfy { !$0.isAsleep && cellCount($0) == Self.cellsPerTable }, "with VoiceOver on every grid has its cells")
        XCTAssertTrue(overlay.grids.allSatisfy { g in g.cells.joined().allSatisfy { $0.superview === g } })
        settle(h)
        scroll(h, toY: overlay.grids[30].frame.minY)
        XCTAssertTrue(overlay.grids.allSatisfy { !$0.isAsleep && $0.superview === h.textView })
        XCTAssertTrue(problems(h).isEmpty, problems(h))
        overlay.voiceOverOverride = false
        XCTAssertGreaterThan(overlay.grids.filter { $0.isAsleep && $0.cells.isEmpty && $0.superview == nil }.count, 40, "off, the far grids sleep")
        XCTAssertLessThan(overlay.liveCellViewCount, 450)
        overlay.voiceOverOverride = true
        XCTAssertTrue(overlay.grids.allSatisfy { !$0.isAsleep && cellCount($0) == Self.cellsPerTable && $0.superview === h.textView }, "on again, all awake")
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    // MARK: 7. Reused cell views

    /// A cell view given back to the pool is what a new one is, and in its next table it shows what a new one would.
    func testAReusedCellViewCarriesNothingOver() {
        let h = harness(Self.variety + "\n" + Self.document(tables: 20))
        let overlay = h.coordinator.tableOverlay!
        // The variety tables are at the top: awake, with header cells, every alignment, hidden syntax and a selection.
        let donor = overlay.grids[1]
        XCTAssertFalse(donor.isAsleep)
        donor.focus(TableCellPosition(row: 1, column: 0), selection: NSRange(location: 2, length: 9))
        XCTAssertEqual(donor.cells[1][0].selectedRange(), NSRange(location: 2, length: 9))
        h.window.makeFirstResponder(h.textView)
        let top = overlay.grids[0...4].filter { !$0.isAsleep }
        XCTAssertGreaterThanOrEqual(top.count, 4)
        let donated = top.flatMap { Array($0.cells.joined()) }
        XCTAssertTrue(donated.contains { $0.isHeader })
        XCTAssertTrue(donated.contains { $0.cellAlignment == .right })
        XCTAssertTrue(donated.contains { $0.cellAlignment == .center })
        scroll(h, toY: maxScrollY(h))
        XCTAssertTrue(top.allSatisfy(\.isAsleep))
        XCTAssertFalse(overlay.pool.isEmpty)
        let fresh = TableCellView.make()
        for cell in overlay.pool {
            XCTAssertTrue(donated.contains { $0 === cell } || cell.grid == nil)
            XCTAssertNil(cell.grid)
            XCTAssertNil(cell.superview)
            XCTAssertEqual(cell.string, "")
            XCTAssertEqual(cell.textStorage?.length, 0)
            XCTAssertEqual(cell.selectedRange(), NSRange(location: 0, length: 0))
            XCTAssertEqual(cell.position, TableCellPosition(row: 0, column: 0))
            XCTAssertFalse(cell.isHeader)
            XCTAssertEqual(cell.cellAlignment, .none)
            XCTAssertEqual(cell.accessibilityIdentifier(), "")
            XCTAssertEqual(cell.accessibilityLabel(), fresh.accessibilityLabel())
            XCTAssertEqual(cell.frame, fresh.frame)
            XCTAssertEqual(cell.textContainer?.containerSize, fresh.textContainer?.containerSize)
            XCTAssertFalse(cell.hasMarkedText())
        }
        XCTAssertTrue(overlay.pool.contains { p in donated.contains { $0 === p } }, "the pool holds cells of the tables that slept")
        // Back at the top the variety tables wake with cells from the pool, most of them in another place and another table.
        let reusedBefore = overlay.counts.cellsReused
        scroll(h, toY: 0)
        XCTAssertGreaterThan(overlay.counts.cellsReused, reusedBefore)
        var compared = 0
        for (k, grid) in top.enumerated() {
            XCTAssertFalse(grid.isAsleep, "grid \(k) \(grid.frame) near \(h.textView.nearVisibleRect) parked \(grid.isParked)")
            if grid.isAsleep { continue }
            let model = grid.model
            var y = GridMetrics.top
            for r in 0..<model.rowCount {
                var x = GridMetrics.leftGutter
                for c in 0..<model.columnCount {
                    let cell = grid.cells[r][c]
                    let new = TableCellView.make()
                    new.grid = grid
                    new.configure(position: TableCellPosition(row: r, column: c), text: model.cell(r, c), header: r == 0, alignment: model.alignments[c])
                    XCTAssertTrue(cell.textStorage!.isEqual(to: new.textStorage!), "cell \(r),\(c): \(cell.textStorage!) is not \(new.textStorage!)")
                    XCTAssertEqual(cell.string, model.cell(r, c))
                    XCTAssertEqual(cell.isHeader, r == 0)
                    XCTAssertEqual(cell.cellAlignment, model.alignments[c])
                    XCTAssertEqual(cell.position, TableCellPosition(row: r, column: c))
                    XCTAssertEqual(cell.accessibilityIdentifier(), new.accessibilityIdentifier())
                    XCTAssertEqual(cell.accessibilityLabel(), new.accessibilityLabel())
                    XCTAssertEqual(cell.selectedRange().length, 0)
                    XCTAssertEqual(cell.typingAttributes[.font] as? NSFont, new.typingAttributes[.font] as? NSFont)
                    XCTAssertEqual(cell.naturalWidth, new.naturalWidth, accuracy: 0.01)
                    XCTAssertEqual(cell.frame, NSRect(x: x, y: y, width: grid.columnWidths[c], height: grid.rowHeights[r]))
                    XCTAssertEqual(new.height(forColumnWidth: grid.columnWidths[c], minLine: h.coordinator.styler.cellLineHeight),
                                   cell.height(forColumnWidth: grid.columnWidths[c], minLine: h.coordinator.styler.cellLineHeight), accuracy: 0.01)
                    XCTAssertTrue(cell.grid === grid)
                    new.takeTextSystemApart()
                    x += grid.columnWidths[c]
                    compared += 1
                }
                y += grid.rowHeights[r]
            }
        }
        XCTAssertGreaterThan(compared, 50)
        fresh.takeTextSystemApart()
        XCTAssertTrue(problems(h).isEmpty, problems(h))
    }

    // MARK: 8. Closing (see also `EditorLifetimeTests`)

    func testAClosedEditorHoldsNoCellViewAndAReopenedOneMakesThemAgain() {
        let h = harness(Self.document())
        let overlay = h.coordinator.tableOverlay!
        scrollToEndInSteps(h)
        // A cell has the keyboard when the window closes.
        overlay.grids[59].focus(TableCellPosition(row: 1, column: 1))
        XCTAssertTrue(h.window.firstResponder is TableCellView)
        XCTAssertFalse(overlay.pool.isEmpty)
        XCTAssertGreaterThan(overlay.liveCellViewCount, Self.cellsPerTable)
        h.window.close()
        XCTAssertTrue(h.coordinator.isClosed)
        XCTAssertEqual(overlay.liveCellViewCount, 0, "no cell view in a grid, in the pool or measuring")
        XCTAssertTrue(overlay.pool.isEmpty)
        XCTAssertTrue(overlay.grids.allSatisfy { $0.isAsleep && $0.cells.isEmpty && $0.subviews.isEmpty && $0.superview == nil })
        // In a window again, the grids near the screen wake.
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 700), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        addTeardownBlock { MainActor.assumeIsolated { w.close() } }
        w.contentView = h.scroll
        XCTAssertFalse(h.coordinator.isClosed)
        settle(h)
        let awake = overlay.grids.filter { !$0.isAsleep }
        XCTAssertFalse(awake.isEmpty, "the grids near the screen are awake again")
        XCTAssertTrue(awake.allSatisfy { cellCount($0) == Self.cellsPerTable && $0.superview === h.textView })
        XCTAssertTrue(problems(h).isEmpty, problems(h))
        // A far grid that changes is measured by a new measuring cell.
        let far = overlay.grids.first { $0.isAsleep }!
        far.apply(model: far.model, forceRestyle: true)
        let old = sizes(far)
        far.relayout(maxTableWidth: far.maxTableWidth)
        assertSame(old, sizes(far), "measured again after reopening")
        w.close()
        XCTAssertEqual(overlay.liveCellViewCount, 0)
    }

    // MARK: 9. Layout through sleep and wake

    func testGridsStayInPlaceThroughSleepAndWakeAtOtherWidthsAndFontSizes() {
        let text = Self.variety + "\n" + Self.document(tables: 40)
        let h = harness(text)
        let overlay = h.coordinator.tableOverlay!
        func cycle(_ what: String) {
            settle(h)
            XCTAssertTrue(problems(h).isEmpty, "\(what):\n\(problems(h))\n\(h.geometryReport())")
            scrollToEndInSteps(h)
            settle(h)
            XCTAssertTrue(problems(h).isEmpty, "\(what), at the end:\n\(problems(h))\n\(h.geometryReport())")
            scroll(h, toY: maxScrollY(h) / 2)
            settle(h)
            XCTAssertTrue(problems(h).isEmpty, "\(what), in the middle:\n\(problems(h))\n\(h.geometryReport())")
            XCTAssertTrue(overlay.grids.contains(where: \.isAsleep))
            XCTAssertTrue(overlay.grids.contains { !$0.isAsleep })
        }
        cycle("opened")
        h.window.setContentSize(NSSize(width: 620, height: 700))
        cycle("narrow")
        // The font changes while most grids sleep.
        h.coordinator.update(text: text, settings: EditorSettings(font: .avenirNext, size: 23, lineHeight: 1.45, width: 720))
        cycle("larger font")
        h.window.setContentSize(NSSize(width: 960, height: 700))
        cycle("wide again")
        // Every sleeping grid's sizes are what its own cells measure.
        for (k, grid) in overlay.grids.enumerated() where grid.isAsleep {
            let asleep = sizes(grid)
            XCTAssertFalse(grid.wake(), "grid \(k)")
            assertSame(asleep, sizes(grid), "grid \(k) at the end")
        }
    }
}

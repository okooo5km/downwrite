import XCTest
@testable import DownwriteCore

/// The pure rules of the editor's native CSV/TSV card (V4, spec correction 6): what it shows, the footer, the fit-to-width metrics and
/// the column widths.
final class DataTableCardTests: XCTestCase {
    private func table(rows: Int, columns: Int) -> DataTable {
        DataTable(rows: (0...rows).map { r in (0..<columns).map { r == 0 ? "h\($0)" : "r\(r)c\($0)" } })
    }

    func testASmallTableIsShownWholeWithNoFooter() {
        let s = DataTableCard.shown(table(rows: 3, columns: 4))
        XCTAssertEqual(s.rows.count, 4)
        XCTAssertEqual(s.shownRows, 3)
        XCTAssertEqual(s.shownColumns, 4)
        XCTAssertNil(s.footer)
    }

    func testABigTableShowsTwoHundredRowsAndThirtyColumnsAndSaysSo() {
        let s = DataTableCard.shown(table(rows: 1_999, columns: 64))
        XCTAssertEqual(s.rows.count, 201, "the header and 200 rows")
        XCTAssertTrue(s.rows.allSatisfy { $0.count == 30 })
        XCTAssertEqual(s.rows[0][0], "h0")
        XCTAssertEqual(s.rows[200][29], "r200c29")
        XCTAssertEqual(s.footer, "Showing 200 of 1,999 rows and 30 of 64 columns")
        XCTAssertEqual(DataTableCard.shown(table(rows: 201, columns: 3)).footer, "Showing 200 of 201 rows")
        XCTAssertNil(DataTableCard.shown(table(rows: 200, columns: 30)).footer)
        XCTAssertEqual(DataTableCard.shown(table(rows: 2, columns: 31)).footer, "Showing 30 of 31 columns")
    }

    func testLineBreaksInsideACellAreNewlines() {
        let s = DataTableCard.shown(DataTable(rows: [["a\r\nb", "c\rd"]]))
        XCTAssertEqual(s.rows, [["a\nb", "c\nd"]])
    }

    func testUpToEightColumnsKeepTheBodySizeAndAboveShrinkToFit() {
        let few = DataTableCard.metrics(columns: 8, width: 720, fontSize: 17)
        XCTAssertEqual(few, .init(fontSize: 17, padX: 0.7 * 17, padY: 0.35 * 17, equalColumns: false))
        let many = DataTableCard.metrics(columns: 30, width: 720, fontSize: 17)
        XCTAssertTrue(many.equalColumns)
        XCTAssertEqual(many.fontSize, 0.7 * 720 / 30, accuracy: 1e-9)
        XCTAssertEqual(many.padX, 0.1 * 720 / 30, accuracy: 1e-9)
        // One glyph (at most the font size) and its padding always fit a column.
        for n in 9...DataTableCard.maxShownColumns {
            for width in [200.0, 480, 720, 1_400] {
                let m = DataTableCard.metrics(columns: n, width: width, fontSize: 17)
                XCTAssertLessThanOrEqual(m.fontSize + 2 * m.padX, width / Double(n) + 1e-9, "n=\(n) width=\(width)")
            }
        }
        XCTAssertEqual(DataTableCard.metrics(columns: 9, width: 1_400, fontSize: 17).fontSize, 17, "a wide column keeps the body size")
    }

    func testColumnWidthsAlwaysFillTheColumnAndFollowTheContent() {
        func sum(_ a: [Double]) -> Double { a.reduce(0, +) }
        // Fits: the room left over goes in proportion to the natural widths.
        let fit = DataTableCard.columnWidths(natural: [100, 300], minimum: [20, 20], available: 800, equal: false)
        XCTAssertEqual(sum(fit), 800, accuracy: 1e-9)
        XCTAssertEqual(fit[1] / fit[0], 3, accuracy: 1e-9)
        // Too wide: each column keeps its minimum and shares the rest by how much more it wants.
        let tight = DataTableCard.columnWidths(natural: [60, 2_000, 20], minimum: [20, 20, 20], available: 400, equal: false)
        XCTAssertEqual(sum(tight), 400, accuracy: 1e-9)
        XCTAssertGreaterThanOrEqual(tight.min()!, 20)
        XCTAssertGreaterThan(tight[1], tight[0])
        XCTAssertEqual(tight[2], 20, accuracy: 1e-9, "a column that wants no more than its minimum gets its minimum")
        // Equal columns ignore the content.
        XCTAssertEqual(DataTableCard.columnWidths(natural: [1, 900, 3], minimum: [1, 1, 1], available: 300, equal: true), [100, 100, 100])
        // Random inputs: never wider than the column, never a negative width.
        var g = SystemRandomNumberGenerator()
        for _ in 0..<500 {
            let n = Int.random(in: 1...30, using: &g)
            let natural = (0..<n).map { _ in Double.random(in: 0...900, using: &g) }
            let available = Double.random(in: 200...1_400, using: &g)
            let w = DataTableCard.columnWidths(natural: natural, minimum: [Double](repeating: available / Double(n) / 2, count: n),
                                               available: available, equal: false)
            XCTAssertEqual(sum(w), available, accuracy: 1e-6)
            XCTAssertTrue(w.allSatisfy { $0 >= 0 })
        }
        XCTAssertEqual(DataTableCard.columnWidths(natural: [], minimum: [], available: 300, equal: false), [])
    }
}

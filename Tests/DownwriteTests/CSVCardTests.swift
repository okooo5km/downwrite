import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// CSV/TSV fences (V4, spec correction 6) are drawn as a native read-only card under their collapsed source: measured synchronously,
/// drawn by AppKit, only near the screen, at most 200 rows × 30 columns.
@MainActor
final class CSVCardTests: XCTestCase {
    private let csvDocument = "intro\n\n```csv\nname,note\nAnn,\"x,y\"\nBo,2\n```\n\nafter\n"

    private func reserved(_ h: EditorHarness, _ line: Int) -> CGFloat { h.coordinator.overlay.reservedHeights[line] ?? 0 }
    private func column(_ h: EditorHarness) -> CGFloat { h.textView.bounds.width - h.textView.textContainerInset.width * 2 }

    /// Lays everything out and places the cards, as the run loop does after an edit.
    private func settle(_ h: EditorHarness) {
        h.textView.layoutManager?.ensureLayout(for: h.textView.textContainer!)
        h.coordinator.overlay.reposition(analysis: h.coordinator.analysis)
    }

    /// Draws `rect` of `view` into a bitmap, synchronously (as AppKit does when that part comes on screen).
    private func draw(_ view: NSView, _ rect: NSRect) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: rect) else { return XCTFail("no bitmap for \(rect)") }
        view.cacheDisplay(in: rect, to: rep)
    }

    private func harness(_ text: String) -> EditorHarness {
        let h = EditorHarness(text: text)
        closeWhenDone(h)
        h.pinColumnWidth()
        h.select((text as NSString).length)
        settle(h)
        return h
    }

    /// Every cell's text, set at its column's width, fits inside its row: the height formula covers wrapped and multi-line cells.
    private func assertEveryCellFits(_ layout: DataTableCardLayout, file: StaticString = #filePath, line: UInt = #line) {
        var worst: (row: Int, column: Int, need: CGFloat, have: CGFloat)?
        for (r, row) in layout.shown.rows.enumerated() {
            let attrs = r == 0 ? layout.headerAttributes : layout.bodyAttributes
            for (c, cell) in row.enumerated() where !cell.isEmpty {
                let rect = layout.textRect(row: r, column: c)
                let need = ceil((cell as NSString).boundingRect(with: NSSize(width: rect.width, height: .greatestFiniteMagnitude),
                                                                options: [.usesLineFragmentOrigin], attributes: attrs).height)
                if need > rect.height + 0.5, worst == nil || need - rect.height > worst!.need - worst!.have { worst = (r, c, need, rect.height) }
            }
        }
        XCTAssertNil(worst.map { "cell (\($0.row), \($0.column)) needs \($0.need) pt, its row gives \($0.have)" }, file: file, line: line)
    }

    /// CSV and TSV are not highlighter languages (`CodeLanguage(infoWord:)` is nil for them), so the card owns the block: with the caret
    /// outside it is the card over the collapsed source, with the caret inside the source is plain code text, never token colours, while
    /// a Python fence in the same document is coloured.
    func testCSVAndTSVFencesAreCardsAndTheirSourceIsNeverHighlighted() throws {
        let text = "intro\n\n```csv\nid,\"name\",n\n# 1,\"if\",42\n```\n\n```tsv\nk\tv\nreturn\t3.5\n```\n\n```py\nx = 42  # c\n```\n\nend\n"
        XCTAssertNil(CodeLanguage(infoWord: "csv"))
        XCTAssertNil(CodeLanguage(infoWord: "TSV"))
        let h = harness(text)
        let code = h.coordinator.styler.palette.codeText.nsColor
        XCTAssertNotEqual(h.color(at: h.index(of: "42  #")), code, "precondition: the Python fence is coloured")
        for (fence, body) in [("```csv", "id,"), ("```tsv", "k\tv")] {
            let first = h.coordinator.analysis.lines.firstIndex { NSLocationInRange(h.index(of: fence), $0.range) }!
            XCTAssertNotNil(h.coordinator.overlay.tableCardView(firstLine: first), "\(fence): a card while the caret is outside")
            XCTAssertTrue(h.isHidden(at: h.index(of: body)), "\(fence): its source collapsed")
        }
        for (body, end) in [("id,", "```\n\n```tsv"), ("k\tv", "```\n\n```py")] {
            let start = h.index(of: body)
            h.select(start + 1)
            for i in start..<h.index(of: end) where h.textView.string.utf16[h.textView.string.utf16.index(h.textView.string.utf16.startIndex, offsetBy: i)] != 10 {
                XCTAssertEqual(h.color(at: i), code, "\(body): character \(i) is plain code text with the caret inside")
            }
        }
    }

    func testACSVFenceIsANativeCardAsWideAsTheColumnAndItsSourceCollapses() throws {
        let h = harness(csvDocument)
        let overlay = h.coordinator.overlay!
        XCTAssertGreaterThan(reserved(h, 2), 30, "the room is reserved at once, with no render to wait for")
        let card = try XCTUnwrap(overlay.tableCardView(firstLine: 2))
        XCTAssertEqual(overlay.tableCardViews.count, 1)
        XCTAssertFalse(h.textView.subviews.contains { $0 is DiagramView }, "no web view for a CSV fence")
        let layout = try XCTUnwrap(card.layout)
        XCTAssertEqual(layout.shown.rows, [["name", "note"], ["Ann", "x,y"], ["Bo", "2"]], "the first row is the header")
        XCTAssertTrue((layout.headerAttributes[.font] as? NSFont)?.isBold ?? false, "the header is bold")
        XCTAssertFalse((layout.bodyAttributes[.font] as? NSFont)?.isBold ?? true)
        XCTAssertEqual((layout.bodyAttributes[.font] as? NSFont)?.familyName, h.coordinator.typography.font().familyName, "the editor's font")
        XCTAssertNil(layout.footer)
        XCTAssertNil(card.hitTest(NSPoint(x: 5, y: 5)), "clicks pass through")
        // It draws: every cell, in the text colour, inside the card.
        draw(card, card.bounds)
        XCTAssertEqual(card.lastDrawnCells, 6)
        let fence = h.index(of: "```csv")
        for at in [fence, h.index(of: "Ann,"), h.index(of: "Bo,2")] { XCTAssertTrue(h.isHidden(at: at), "the source takes no room while the card shows it") }
        XCTAssertEqual(h.paragraph(at: h.index(of: "```\n\nafter")).paragraphSpacing, reserved(h, 2), accuracy: 0.5,
                       "the closing fence reserves the card's room")
        XCTAssertEqual(reserved(h, 2), layout.height + 14, accuracy: 0.5)
        XCTAssertEqual(card.frame.width, column(h), accuracy: 1.5, "the card is as wide as the column\n\(h.geometryReport())")
        XCTAssertEqual(layout.columnX.last ?? 0, card.frame.width, accuracy: 0.5, "…and so is the table in it")
        XCTAssertEqual(overlay.layoutProblems(analysis: h.coordinator.analysis), [])
        assertEveryCellFits(layout)

        h.select(h.index(of: "Ann,") + 1)
        XCTAssertFalse(h.isHidden(at: fence), "the source comes back when the caret is in the block")
        XCTAssertFalse(h.isHidden(at: h.index(of: "Ann,")))
        h.select(h.index(of: "after"))
        XCTAssertTrue(h.isHidden(at: fence))
        XCTAssertEqual(h.textView.string, csvDocument, "the file is never changed")
    }

    /// A 2,000-row table: the card shows the header and 200 rows with a footer, its room covers all of them, and drawing a strip of it
    /// draws only the rows in that strip.
    func testATwoThousandRowTableShowsTwoHundredRowsCoveredByItsRoomAndDrawsOnlyWhatIsAsked() throws {
        let csv = (0..<2_000).map { "row \($0),Ann Example,ann@example.com,a note of some length that wraps in a narrow column" }.joined(separator: "\n")
        let h = harness("```csv\n\(csv)\n```\n\nafter\n")
        let layout = try XCTUnwrap(h.coordinator.overlay.tableCardLayout(firstLine: 0))
        XCTAssertEqual(layout.shown.rows.count, 201)
        XCTAssertEqual(layout.footer, "Showing 200 of 1,999 rows")
        XCTAssertGreaterThanOrEqual(reserved(h, 0), layout.rowY.last! + layout.footerHeight, "the room covers every shown row and the footer")
        XCTAssertGreaterThan(layout.rowY.last!, 200 * layout.lineHeight, "every row is at least a line tall")
        assertEveryCellFits(layout)
        let card = try XCTUnwrap(h.coordinator.overlay.tableCardView(firstLine: 0))
        XCTAssertEqual(card.frame.height, layout.height, accuracy: 0.5)
        draw(card, NSRect(x: 0, y: (layout.rowY[100] + layout.rowY[101]) / 2 - 1, width: card.bounds.width, height: 2))
        XCTAssertLessThanOrEqual(card.lastDrawnCells, 2 * 4, "a two-point strip draws one or two rows, not \(card.lastDrawnCells) cells")
        XCTAssertGreaterThan(card.lastDrawnCells, 0)
    }

    /// The tallest table the limits allow: one wrapped column of about 120 characters per row. The 200 rows it shows still fit.
    func testWrappedCellsAreNeverCutOff() throws {
        let csv = "header\n" + (0..<1_999).map { "r\($0) " + String(repeating: "word ", count: 23) }.joined(separator: "\n")
        XCTAssertLessThanOrEqual(csv.utf8.count, DataTable.maxBytes)
        let h = harness("```csv\n\(csv)\n```\n\nafter\n")
        let layout = try XCTUnwrap(h.coordinator.overlay.tableCardLayout(firstLine: 0))
        assertEveryCellFits(layout)
        XCTAssertGreaterThan(layout.rowY[2] - layout.rowY[1], 1.5 * layout.lineHeight, "a long cell wraps onto more lines")
    }

    func testSixtyFourColumnsShowThirtyFittedToTheColumn() throws {
        let header = (1...64).map { "column number \($0)" }.joined(separator: ",")
        let row = (1...64).map { "value \($0) with words" }.joined(separator: ",")
        let h = harness("```csv\n\(header)\n\(row)\n```\n\nafter\n")
        let layout = try XCTUnwrap(h.coordinator.overlay.tableCardLayout(firstLine: 0))
        XCTAssertEqual(layout.shown.shownColumns, 30)
        XCTAssertEqual(layout.footer, "Showing 30 of 64 columns")
        XCTAssertTrue(layout.metrics.equalColumns)
        XCTAssertLessThan(layout.metrics.fontSize, 17, "the text shrinks to fit")
        XCTAssertEqual(layout.columnX.first ?? -1, 0)
        XCTAssertEqual(layout.columnX.last ?? 0, column(h), accuracy: 1.5, "the table is exactly as wide as the column, never wider")
        let font = CGFloat(layout.metrics.fontSize)
        for c in 0..<30 { XCTAssertGreaterThanOrEqual(layout.textRect(row: 0, column: c).width, font * 0.99, "column \(c) holds a glyph") }
        assertEveryCellFits(layout)
        XCTAssertEqual(h.coordinator.overlay.layoutProblems(analysis: h.coordinator.analysis), [])
    }

    func testAThemeChangeRepaintsTheCardWithoutMeasuringIt() throws {
        let h = harness(csvDocument)
        let overlay = h.coordinator.overlay!
        let card = try XCTUnwrap(overlay.tableCardView(firstLine: 2))
        let light = card.palette
        let measured = overlay.tableLayoutsMeasured
        h.window.appearance = NSAppearance(named: .darkAqua)
        h.coordinator.appearanceDidChange()
        settle(h)
        let after = try XCTUnwrap(overlay.tableCardView(firstLine: 2))
        XCTAssertNotEqual(after.palette, light, "the card takes the dark palette")
        XCTAssertEqual(after.palette, h.coordinator.styler.palette)
        XCTAssertTrue(after.palette.isDark)
        XCTAssertEqual(overlay.tableLayoutsMeasured, measured, "colours do not change the measurement")
    }

    func testAFontChangeMeasuresTheCardAgain() throws {
        let h = harness(csvDocument)
        let before = try XCTUnwrap(h.coordinator.overlay.tableCardLayout(firstLine: 2))
        h.coordinator.update(text: csvDocument, settings: EditorSettings(font: .avenirNext, size: 26, lineHeight: 1.45, width: 720))
        settle(h)
        let after = try XCTUnwrap(h.coordinator.overlay.tableCardLayout(firstLine: 2))
        XCTAssertEqual(after.style.font.pointSize, 26)
        XCTAssertGreaterThan(after.height, before.height)
        XCTAssertEqual(reserved(h, 2), after.height + 14, accuracy: 0.5)
    }

    /// A width change lays the cards out again but keeps each cell's unwrapped width where the font is the same (up to 8 columns it
    /// never depends on the width); a wide table whose font follows the width is measured again. Either way the layout is the one a
    /// card measured from nothing has at that width.
    func testAWidthChangeKeepsTheCellsUnwrappedWidthsWhereTheFontStays() throws {
        let header = (1...30).map { "c\($0)" }.joined(separator: ",")
        let row = (1...30).map { "value \($0)" }.joined(separator: ",")
        let doc = "intro\n\n```csv\nname,note\nAnn,\"a rather long note that wraps in a narrow column, twice over\"\nBo,\"two\nlines\"\n```\n\nmiddle\n\n```csv\n\(header)\n\(row)\n```\n\nafter\n"
        let h = harness(doc)
        let overlay = h.coordinator.overlay!
        let small = try XCTUnwrap(h.coordinator.analysis.dataTables.first), wide = try XCTUnwrap(h.coordinator.analysis.dataTables.last)
        let smallLine = small.firstLine, wideLine = wide.firstLine
        func equal(_ a: DataTableCardLayout, _ b: DataTableCardLayout) -> Bool {
            a.columnX == b.columnX && a.rowY == b.rowY && a.cellWidths == b.cellWidths && a.metrics == b.metrics && a.height == b.height
        }
        var sawTheWideFontChange = false
        for width: CGFloat in [700, 520, 640] {
            let before = try XCTUnwrap(overlay.tableCardLayout(firstLine: wideLine))
            let layouts = overlay.tableLayoutsMeasured, cells = overlay.tableCellWidthsMeasured
            h.window.setContentSize(NSSize(width: width, height: 760))
            h.pinColumnWidth()
            settle(h)
            let a = try XCTUnwrap(overlay.tableCardLayout(firstLine: smallLine)), b = try XCTUnwrap(overlay.tableCardLayout(firstLine: wideLine))
            XCTAssertEqual(a.width, column(h), accuracy: 0.5, "the card follows the column at \(width)")
            XCTAssertEqual(overlay.tableLayoutsMeasured, layouts + 2, "both cards are laid out for the new width")
            let fontChanged = b.metrics.fontSize != before.metrics.fontSize
            sawTheWideFontChange = sawTheWideFontChange || fontChanged
            XCTAssertEqual(overlay.tableCellWidthsMeasured - cells, fontChanged ? 60 : 0,
                           "at \(width): the two-column card measures no cell again; the wide one only when its font changed")
            XCTAssertEqual(a.cellWidthsMeasured, 0)
            XCTAssertTrue(equal(a, DataTableCardLayout(table: small.table, style: a.style, width: a.width)), "the small card at \(width) is a fresh one's layout")
            XCTAssertTrue(equal(b, DataTableCardLayout(table: wide.table, style: b.style, width: b.width)), "the wide card at \(width) is a fresh one's layout")
            assertEveryCellFits(a); assertEveryCellFits(b)
        }
        XCTAssertTrue(sawTheWideFontChange, "the test must see a width change that changes the wide card's font")
        XCTAssertEqual(overlay.layoutProblems(analysis: h.coordinator.analysis), [])
    }

    /// A keystroke in one table measures that table's card alone; the other card keeps its measurement and its view, wherever it moved.
    func testEditingOneTableMeasuresOnlyItsCard() throws {
        let doc = "intro\n\n```csv\na,b\n1,2\n```\n\nmiddle\n\n```tsv\nx\ty\n3\t4\n```\n\nafter\n"
        let h = harness(doc)
        let overlay = h.coordinator.overlay!
        let other = try XCTUnwrap(overlay.tableCardView(firstLine: 9))
        let otherLayout = try XCTUnwrap(overlay.tableCardLayout(firstLine: 9))
        let measured = overlay.tableLayoutsMeasured
        let at = h.index(of: "1,2") + 3
        h.select(at)
        h.textView.insertText("\n5,6", replacementRange: NSRange(location: at, length: 0))
        _ = h.coordinator.flushPendingAnalysis()
        settle(h)
        XCTAssertEqual(overlay.tableLayoutsMeasured, measured + 1, "only the edited table is measured")
        XCTAssertEqual(overlay.tableCardLayout(firstLine: 2)?.shown.rows.count, 3, "the new row shows at once")
        XCTAssertTrue(overlay.tableCardView(firstLine: 10) === other, "the other card moved down a line with the same view")
        XCTAssertEqual(overlay.tableCardLayout(firstLine: 10)?.height, otherLayout.height)
        XCTAssertEqual(overlay.layoutProblems(analysis: h.coordinator.analysis), [])
    }

    /// Only the cards near the screen have views, never more than the cap; every block still reserves its room.
    func testOnlyCardsNearTheScreenHaveViews() async throws {
        let doc = (0..<120).map { "Paragraph \($0)\n\n```csv\nname,value\nrow \($0),x\n```\n" }.joined(separator: "\n") + "\nend\n"
        let h = harness(doc)
        let overlay = h.coordinator.overlay!
        XCTAssertEqual(h.coordinator.analysis.dataTables.count, 120)
        XCTAssertEqual(h.coordinator.analysis.dataTables.filter { (overlay.reservedHeights[$0.firstLine] ?? 0) > 30 }.count, 120,
                       "every block reserves its room")
        h.placeCaret(at: 0)
        settle(h)
        let top = overlay.tableCardViews
        XCTAssertFalse(top.isEmpty)
        XCTAssertLessThanOrEqual(top.count, DiagramOverlay.maxLiveTableCards)
        XCTAssertLessThan(top.count, 60, "not every card has a view")
        let visible = h.textView.visibleRect
        for v in top { XCTAssertTrue(v.frame.intersects(visible.insetBy(dx: 0, dy: -2 * visible.height - 1)), "a view far from the screen: \(v.frame)") }
        // Scrolling to the end gives the cards there views and takes them from the cards at the top.
        h.placeCaret(at: (doc as NSString).length)
        settle(h)
        let bottom = overlay.tableCardViews
        XCTAssertNotNil(overlay.tableCardView(firstLine: h.coordinator.analysis.dataTables.last!.firstLine))
        XCTAssertNil(overlay.tableCardView(firstLine: h.coordinator.analysis.dataTables.first!.firstLine))
        XCTAssertLessThanOrEqual(bottom.count, DiagramOverlay.maxLiveTableCards)
        XCTAssertEqual(h.textView.subviews.filter { $0 is DataTableCardView }.count, bottom.count, "recycled views leave the text view")
        XCTAssertEqual(overlay.layoutProblems(analysis: h.coordinator.analysis), [])
    }

    func testABlankOrOverLimitCSVFenceIsAnOrdinaryCodeBlock() {
        let wide = (1...65).map { "c\($0)" }.joined(separator: ",")
        let h = harness("```csv\n\n```\n\n```csv\n\(wide)\n```\n\nafter\n")
        XCTAssertTrue(h.coordinator.analysis.dataTables.isEmpty)
        XCTAssertTrue(h.coordinator.overlay.tableCardViews.isEmpty)
        XCTAssertFalse(h.isHidden(at: h.index(of: "c1,c2")), "the code shows as code")
    }
}

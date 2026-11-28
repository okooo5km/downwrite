import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// A change of the palette alone (appearance, theme, an imported theme replaced) decides colours and no size
/// (2026-11-28-everyday-ops, E2a): the table grids analyse no cell, lay nothing out and measure nothing; awake grids' cells take the
/// new colours, sleeping grids keep the sizes they hold, and everything is where an editor opened in the new palette has it. A font
/// change still measures every grid. okooo5km(十里)
@MainActor
final class PaletteChangeTests: XCTestCase {
    /// Twenty plain tables, then the tables that measure in every way a cell can (wrapped, empty, twelve columns…), far from the screen.
    private static let text = GridSleepTests.document(tables: 20) + "\n" + GridSleepTests.variety
    private static let base = EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720)

    private func harness(dark: Bool = false, settings: EditorSettings = PaletteChangeTests.base) -> EditorHarness {
        let h = EditorHarness(text: Self.text, dark: dark, size: NSSize(width: 960, height: 700), settings: settings)
        closeWhenDone(h)
        h.pinColumnWidth()
        h.coordinator.tableOverlay.voiceOverOverride = false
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

    private func scroll(_ h: EditorHarness, toY y: CGFloat) {
        let clip = h.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: y))
        h.scroll.reflectScrolledClipView(clip)
        settle(h)
    }

    /// Everything a grid holds about where things are.
    private struct Geometry: Equatable, CustomStringConvertible {
        var columns: [CGFloat], rows: [CGFloat], table: CGSize, total: CGFloat, frame: NSRect, cells: [NSRect], asleep: Bool, attached: Bool
        var description: String { "columns \(columns) rows \(rows) table \(table) total \(total) frame \(frame) cells \(cells.count) asleep \(asleep) attached \(attached)" }
    }

    private func geometry(_ g: TableGridView) -> Geometry {
        Geometry(columns: g.columnWidths, rows: g.rowHeights, table: g.tableSize, total: g.totalHeight, frame: g.frame,
                 cells: g.cells.joined().map(\.frame), asleep: g.isAsleep, attached: g.superview != nil)
    }

    private func assertSameSizes(_ a: TableGridView, _ b: TableGridView, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        func close(_ x: [CGFloat], _ y: [CGFloat]) -> Bool { x.count == y.count && zip(x, y).allSatisfy { abs($0 - $1) <= 0.01 } }
        let same = close(a.columnWidths, b.columnWidths) && close(a.rowHeights, b.rowHeights) && abs(a.totalHeight - b.totalHeight) <= 0.01
            && abs(a.frame.minY - b.frame.minY) <= 0.01 && abs(a.frame.height - b.frame.height) <= 0.01
        XCTAssertTrue(same, "\(what):\n  \(geometry(a))\n  \(geometry(b))", file: file, line: line)
    }

    /// The cells of every awake grid of `h` are, attribute for attribute, the cells of the same grid in `fresh`.
    private func assertSameCells(_ h: EditorHarness, _ fresh: EditorHarness, _ what: String, file: StaticString = #filePath, line: UInt = #line) -> Int {
        var compared = 0
        for (k, grid) in h.coordinator.tableOverlay.grids.enumerated() where !grid.isAsleep {
            let other = fresh.coordinator.tableOverlay.grids[k]
            guard !other.isAsleep else { XCTFail("\(what): grid \(k) is awake here and asleep in the fresh editor", file: file, line: line); continue }
            for (mine, theirs) in zip(grid.cells.joined(), other.cells.joined()) {
                let a = NSAttributedString(attributedString: mine.textStorage!), b = NSAttributedString(attributedString: theirs.textStorage!)
                XCTAssertTrue(a.isEqual(to: b), "\(what): grid \(k) cell \(mine.position): \(IncrementalRestyleTests.firstDifference(a, b))", file: file, line: line)
                // (Not the frames: a text view rounds its own frame to the pixel grid from where it is in the window. The grid's column
                // widths and row heights, which the frames are made from, are compared by `assertSameSizes`.)
                XCTAssertEqual(mine.insertionPointColor, theirs.insertionPointColor, file: file, line: line)
                XCTAssertEqual(mine.selectedTextAttributes[.backgroundColor] as? NSColor, theirs.selectedTextAttributes[.backgroundColor] as? NSColor, file: file, line: line)
                compared += 1
            }
        }
        return compared
    }

    /// `change` gives `h` another palette and nothing else. Nothing is analysed or measured, no geometry moves, the awake cells have the
    /// colours of `fresh`'s (an editor opened in that palette), and every grid has the sizes `fresh` measured.
    private func check(_ what: String, _ h: EditorHarness, fresh: EditorHarness, change: () -> Void, file: StaticString = #filePath, line: UInt = #line) {
        let overlay = h.coordinator.tableOverlay!
        let grids = overlay.grids
        let awake = grids.filter { !$0.isAsleep }, asleep = grids.filter(\.isAsleep)
        XCTAssertGreaterThanOrEqual(awake.count, 1, "\(what): awake grids", file: file, line: line)
        XCTAssertGreaterThanOrEqual(asleep.count, 15, "\(what): sleeping grids", file: file, line: line)
        let keptTexts = asleep.map(\.keptSleepingTexts)
        XCTAssertGreaterThan(keptTexts.reduce(0, +), 0, "\(what): some sleeping cell keeps its styled text (a wrapped one)", file: file, line: line)
        let awakeCells = awake.reduce(0) { $0 + $1.cells.joined().count }
        let body = awake[0].cells[1][0]
        let colourBefore = body.textStorage!.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        let paletteBefore = h.coordinator.styler.palette
        let before = grids.map(geometry), counts = overlay.counts, textHeight = h.textView.frame.height

        change()

        let palette = h.coordinator.styler.palette
        XCTAssertNotEqual(palette, paletteBefore, "\(what): the palette changed", file: file, line: line)
        XCTAssertTrue(overlay.grids.elementsEqual(grids, by: ===), "\(what): the same grids", file: file, line: line)
        var wanted = counts
        wanted.recolours += 1
        wanted.cellStylings += awakeCells              // (each awake cell styled once, from the analysis it had)
        XCTAssertEqual(overlay.counts, wanted, "\(what): no cell analysed, nothing measured or laid out, no grid woken", file: file, line: line)
        XCTAssertEqual(grids.map(geometry), before, "\(what): sizes and frames at once", file: file, line: line)
        settle(h)
        XCTAssertEqual(overlay.counts, wanted, "\(what): nor afterwards", file: file, line: line)
        XCTAssertEqual(grids.map(geometry), before, "\(what): sizes and frames once settled", file: file, line: line)
        XCTAssertEqual(asleep.map(\.keptSleepingTexts), keptTexts, "\(what): sleeping grids keep what they measured", file: file, line: line)
        XCTAssertEqual(h.textView.frame.height, textHeight, "\(what): the text is as tall", file: file, line: line)
        XCTAssertEqual(overlay.layoutProblems(), [], "\(what)\n\(h.geometryReport())", file: file, line: line)

        // The colours did change, to what an editor opened in this palette shows.
        XCTAssertEqual(fresh.coordinator.styler.palette, palette, file: file, line: line)
        let colour = body.textStorage!.attribute(.foregroundColor, at: 0, effectiveRange: nil) as? NSColor
        XCTAssertEqual(colour, palette.text.nsColor, "\(what): a body cell's text", file: file, line: line)
        XCTAssertNotEqual(colour, colourBefore, "\(what): a body cell's text changed colour", file: file, line: line)
        XCTAssertEqual(assertSameCells(h, fresh, what, file: file, line: line), awakeCells, file: file, line: line)
        for (k, grid) in grids.enumerated() { assertSameSizes(grid, fresh.coordinator.tableOverlay.grids[k], "\(what): grid \(k) and a fresh editor's", file: file, line: line) }
    }

    /// After a palette change, a grid that slept through it wakes with the new colours and the sizes it had, and a sleeping grid
    /// measured at another width (from the styled texts it kept, which hold the old colours) gets the sizes a fresh editor's does.
    private func checkLater(_ what: String, _ h: EditorHarness, fresh: EditorHarness, file: StaticString = #filePath, line: UInt = #line) {
        let a = h.coordinator.tableOverlay!, b = fresh.coordinator.tableOverlay!
        for width in [CGFloat(420), 560, 720] {
            for (k, grid) in a.grids.enumerated() where grid.isAsleep && b.grids[k].isAsleep {
                grid.relayout(maxTableWidth: width)
                b.grids[k].relayout(maxTableWidth: width)
                func close(_ x: [CGFloat], _ y: [CGFloat]) -> Bool { x.count == y.count && zip(x, y).allSatisfy { abs($0 - $1) <= 0.01 } }
                XCTAssertTrue(close(grid.columnWidths, b.grids[k].columnWidths) && close(grid.rowHeights, b.grids[k].rowHeights),
                              "\(what): sleeping grid \(k) at width \(width):\n  \(geometry(grid))\n  \(geometry(b.grids[k]))", file: file, line: line)
            }
        }
        settle(h); settle(fresh)
        let last = a.grids.count - 3                       // (a variety table with wrapped cells, asleep until now)
        XCTAssertTrue(a.grids[last].isAsleep, file: file, line: line)
        let y = a.grids[last].frame.minY - 100
        scroll(h, toY: y); scroll(fresh, toY: y)
        XCTAssertFalse(a.grids[last].isAsleep, "\(what): scrolled to, it wakes", file: file, line: line)
        XCTAssertGreaterThan(assertSameCells(h, fresh, "\(what), after scrolling", file: file, line: line), 0, file: file, line: line)
        for (k, grid) in a.grids.enumerated() { assertSameSizes(grid, b.grids[k], "\(what), after scrolling: grid \(k)", file: file, line: line) }
        XCTAssertEqual(a.layoutProblems(), [], "\(what)\n\(h.geometryReport())", file: file, line: line)
    }

    func testAnAppearanceChangeMeasuresNoGrid() {
        let h = harness()
        check("light to dark", h, fresh: harness(dark: true)) {
            h.window.appearance = NSAppearance(named: .darkAqua)
            h.coordinator.appearanceDidChange()
        }
        check("dark to light", h, fresh: harness()) {
            h.window.appearance = NSAppearance(named: .aqua)
            h.coordinator.appearanceDidChange()
        }
        checkLater("light again", h, fresh: harness())
    }

    func testAThemeChangeMeasuresNoGrid() {
        var s = Self.base
        s.lightTheme = "catppuccin-latte"
        let h = harness(), fresh = harness(settings: s)
        check("theme", h, fresh: fresh) { h.coordinator.update(text: h.textView.string, settings: s) }
        checkLater("theme", h, fresh: fresh)
    }

    /// An imported theme replaced by one of the same name with other colours: only `themeRevision` differs in the settings.
    func testAnImportedThemeReplacedMeasuresNoGrid() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("downwrite-themes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let store = ThemeStore.shared, savedDirectory = store.directory
        addTeardownBlock {
            MainActor.assumeIsolated { store.directory = savedDirectory; store.reload() }
            try? FileManager.default.removeItem(at: scratch)
        }
        store.directory = scratch.appendingPathComponent("Themes", isDirectory: true)
        store.reload()
        func theme(_ background: String, _ text: String) -> String {
            "{ \"name\": \"Palette Probe\", \"type\": \"light\", \"colors\": { \"editor.background\": \"\(background)\", \"editor.foreground\": \"\(text)\" } }"
        }
        let file = scratch.appendingPathComponent("probe.json")
        try theme("#fffaf0", "#1b1b1f").write(to: file, atomically: true, encoding: .utf8)
        var s = Self.base
        s.lightTheme = try store.importTheme(from: file).theme.id
        s.themeRevision = store.revision
        let h = harness(settings: s)
        try theme("#f0f4ff", "#101840").write(to: file, atomically: true, encoding: .utf8)
        try store.importTheme(from: file)
        var replaced = s
        replaced.themeRevision = store.revision
        check("imported theme replaced", h, fresh: harness(settings: replaced)) { h.coordinator.update(text: h.textView.string, settings: replaced) }
    }

    /// The other side of the split: a font size decides every size, so every grid is styled and measured again, and the sizes are a
    /// fresh editor's at that size (not the ones it had).
    func testAFontSizeChangeStillMeasuresEveryGrid() {
        var s = Self.base
        s.size = 21
        let h = harness(), fresh = harness(settings: s)
        let overlay = h.coordinator.tableOverlay!
        let grids = overlay.grids
        let cells = grids.reduce(0) { $0 + $1.model.rowCount * $1.model.columnCount }
        let before = grids.map(geometry), counts = overlay.counts
        h.coordinator.update(text: h.textView.string, settings: s)
        settle(h)
        XCTAssertEqual(overlay.counts.recolours, counts.recolours, "not a recolour")
        XCTAssertGreaterThanOrEqual(overlay.counts.asleepMeasures + overlay.counts.awakeMeasures - counts.asleepMeasures - counts.awakeMeasures, grids.count,
                                    "every grid measured again")
        // (Styled in full with the analysis of its text, which the overlay kept from the first time: E3c.)
        XCTAssertGreaterThanOrEqual(overlay.counts.cellAnalyses + overlay.counts.cellAnalysisHits - counts.cellAnalyses - counts.cellAnalysisHits, cells, "every cell styled in full again")
        XCTAssertTrue(overlay.grids.elementsEqual(grids, by: ===))
        var changed = 0
        for (k, grid) in grids.enumerated() {
            assertSameSizes(grid, fresh.coordinator.tableOverlay.grids[k], "grid \(k) and a fresh editor's at the new size")
            if geometry(grid).rows != before[k].rows { changed += 1 }
        }
        XCTAssertEqual(changed, grids.count, "every grid's rows are another height")
        XCTAssertGreaterThan(assertSameCells(h, fresh, "font size"), 0)
        XCTAssertEqual(overlay.layoutProblems(), [], h.geometryReport())
    }

    /// A font size and a palette in one change: the palette's part must not hide the font's (every grid is measured, not recoloured).
    func testAFontSizeChangeWithAPaletteChangeStillMeasuresEveryGrid() {
        var s = Self.base
        s.size = 21
        s.lightTheme = "radix-light"
        let h = harness(), fresh = harness(settings: s)
        let overlay = h.coordinator.tableOverlay!
        let counts = overlay.counts
        h.coordinator.update(text: h.textView.string, settings: s)
        settle(h)
        XCTAssertEqual(h.coordinator.styler.palette, ThemeCatalog.palette(id: "radix-light", for: .light))
        XCTAssertEqual(overlay.counts.recolours, counts.recolours, "not a recolour")
        XCTAssertGreaterThanOrEqual(overlay.counts.asleepMeasures + overlay.counts.awakeMeasures - counts.asleepMeasures - counts.awakeMeasures, overlay.grids.count)
        for (k, grid) in overlay.grids.enumerated() { assertSameSizes(grid, fresh.coordinator.tableOverlay.grids[k], "grid \(k) and a fresh editor's") }
        XCTAssertGreaterThan(assertSameCells(h, fresh, "font size and palette"), 0)
        XCTAssertEqual(overlay.layoutProblems(), [], h.geometryReport())
    }

    /// And a font: the same split by the font's name.
    func testAFontChangeStillMeasuresEveryGrid() {
        var s = Self.base
        s.font = .newYork
        let h = harness(), fresh = harness(settings: s)
        let overlay = h.coordinator.tableOverlay!
        let counts = overlay.counts
        h.coordinator.update(text: h.textView.string, settings: s)
        settle(h)
        XCTAssertEqual(overlay.counts.recolours, counts.recolours)
        XCTAssertGreaterThanOrEqual(overlay.counts.asleepMeasures + overlay.counts.awakeMeasures - counts.asleepMeasures - counts.awakeMeasures, overlay.grids.count)
        for (k, grid) in overlay.grids.enumerated() { assertSameSizes(grid, fresh.coordinator.tableOverlay.grids[k], "grid \(k) and a fresh editor's in the new font") }
        XCTAssertGreaterThan(assertSameCells(h, fresh, "font"), 0)
    }
}

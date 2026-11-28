import XCTest
import AppKit
@testable import Downwrite
@testable import DownwriteCore

/// A change of settings, of the palette or of the source view shows the same text another way (2026-11-28-everyday-ops, E1): the
/// analysis is a function of the text alone, so none is made, `analysisState` and the safety net's wait are left as they are, and the
/// editor ends up exactly as one opened with the new settings. okooo5km(十里)
@MainActor
final class SettingsChangeTests: XCTestCase {
    /// Something of every kind that reserves room or is drawn from the analysis and needs no web view or renderer thread: headings, a
    /// contents card, grids, a CSV card, code, a callout, a definition list, formulas, footnotes, tasks, emoji, NFC next to NFD.
    static let document = """
    # Settings

    [TOC]

    Some **bold**, *italic*, `code`, a [link](https://example.com) and :tada: here. Café, cafe\u{301}. A note[^n] and $x^2 + y_1$.

    ## Tables

    | Name | Count | Note |
    | :--- | ---: | :---: |
    | apple | 3 | **bold** and a long cell that wraps once the column is narrow enough for it to have to |
    | pear | 12 | `code` |

    Between the tables.

    | A | B |
    | - | - |
    | 1 | 2 |

    ```csv
    name,count
    apple,3
    pear,12
    ```

    ## Code

    ```swift
    let value = "text" // done
    func run() { print(value) }
    ```

    > [!NOTE] A title
    > The body of the callout.

    Term
    : Its definition.

    $$
    \\frac{a}{b} + \\sqrt{x}
    $$

    - [ ] open
    - [x] done
      - nested item

    ### Last

    The quiet river carried small boats past old stone houses while evening light settled over the fields and distant hills slowly.

    [^n]: The note, with *emphasis*.

    """

    private static let base = EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720)

    private func harness(dark: Bool = false, settings: EditorSettings = SettingsChangeTests.base, sourceMode: Bool = false,
                         text: String = SettingsChangeTests.document) -> EditorHarness {
        let h = EditorHarness(text: text, dark: dark, settings: settings, sourceMode: sourceMode)
        closeWhenDone(h)
        h.pinColumnWidth()
        h.coordinator.tableOverlay.voiceOverOverride = false
        h.coordinator.tableOverlay.wakesNearGridsOverTime = false
        h.coordinator.onReconcileMismatch = { XCTFail("unexpected difference: \($0)") }
        settle(h)
        return h
    }

    private func settle(_ h: EditorHarness) {
        for _ in 0..<4 {
            h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        }
    }

    /// What must not move when the text did not change: the counts, the analysis and its state (the very same array buffers, not
    /// equal ones made again), and the safety net's timer and generation.
    private struct Kept: Equatable {
        var full: Int, incremental: Int, lines: UnsafeRawPointer?, cuts: UnsafeRawPointer?, generation: Int, started: Int
        var timer: ObjectIdentifier?, timerCancelled: Bool, owed: Bool
    }

    private func kept(_ c: EditorCoordinator) -> Kept {
        Kept(full: c.fullAnalyses, incremental: c.incrementalAnalyses,
             lines: c.analysis.lines.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) },
             cuts: c.analysisState?.cuts.withUnsafeBufferPointer { UnsafeRawPointer($0.baseAddress) },
             generation: c.reconcileGeneration, started: c.reconcilesStarted,
             timer: c.reconcileTimer.map { ObjectIdentifier($0) }, timerCancelled: c.reconcileTimer?.isCancelled ?? false,
             owed: c.incrementalSinceFull)
    }

    /// `h` shows what `fresh`, opened with the settings `h` was changed to, shows: storage, room, cards.
    private func assertSame(_ h: EditorHarness, _ fresh: EditorHarness, _ what: String, file: StaticString = #filePath, line: UInt = #line) {
        fresh.textView.setSelectedRange(h.textView.selectedRange())      // (the caret decides which syntax shows)
        settle(h); settle(fresh)
        let a = NSAttributedString(attributedString: h.storage), b = NSAttributedString(attributedString: fresh.storage)
        XCTAssertTrue(a.isEqual(to: b), "\(what): \(IncrementalRestyleTests.firstDifference(a, b))", file: file, line: line)
        XCTAssertEqual(h.coordinator.preview.heights.keys.sorted(), fresh.coordinator.preview.heights.keys.sorted(), what, file: file, line: line)
        for (key, value) in fresh.coordinator.preview.heights {
            XCTAssertEqual(h.coordinator.preview.heights[key] ?? -1, value, accuracy: 0.01, "\(what): room under line \(key)", file: file, line: line)
        }
        XCTAssertEqual(h.coordinator.preview.collapsed, fresh.coordinator.preview.collapsed, what, file: file, line: line)
        XCTAssertEqual(h.coordinator.analysis, fresh.coordinator.analysis, what, file: file, line: line)
        for e in [h, fresh] {
            let c = e.coordinator
            let problems = c.tableOverlay.layoutProblems() + c.overlay.layoutProblems(analysis: c.analysis)
                + c.mathOverlay.layoutProblems(analysis: c.analysis) + c.tocOverlay.layoutProblems()
            XCTAssertEqual(problems, [], "\(what)\n\(e.geometryReport())", file: file, line: line)
        }
        XCTAssertEqual(h.coordinator.tableOverlay.grids.map(\.totalHeight), fresh.coordinator.tableOverlay.grids.map(\.totalHeight), what, file: file, line: line)
        XCTAssertEqual(h.coordinator.tableOverlay.grids.map(\.columnWidths), fresh.coordinator.tableOverlay.grids.map(\.columnWidths), what, file: file, line: line)
        XCTAssertEqual(h.textView.frame.height, fresh.textView.frame.height, accuracy: 0.01, what, file: file, line: line)
    }

    /// An editor with an incremental analysis behind it (so a safety-net run is owed and its timer waits), changed by `change`: no
    /// analysis is made, nothing of the analysis or the safety net moves, and it ends up as `fresh` does.
    private func check(_ what: String, dark: Bool = false, fresh: () -> EditorHarness, change: (EditorHarness) -> Void,
                       file: StaticString = #filePath, line: UInt = #line) {
        let h = harness(dark: dark)
        let c = h.coordinator
        c.reconcileDelay = 60                                // (the wait outlasts the test: the timer must still be the same one)
        h.select(h.index(of: "Between the tables"))
        h.type("x")
        h.textView.doCommand(by: #selector(NSText.deleteBackward(_:)))
        XCTAssertEqual(h.textView.string, Self.document, file: file, line: line)
        XCTAssertGreaterThan(c.incrementalAnalyses, 0, "typed in prose: an incremental analysis (\(c.lastAnalysisFallback ?? "-"))", file: file, line: line)
        XCTAssertTrue(c.incrementalSinceFull, file: file, line: line)
        XCTAssertNotNil(c.reconcileTimer, file: file, line: line)
        h.select(0)
        settle(h)
        let before = kept(c), keptBefore = c.analysesKept, restyles = c.fullRestyles
        change(h)
        XCTAssertEqual(kept(c), before, "\(what): nothing is analysed and the safety net is left alone", file: file, line: line)
        XCTAssertGreaterThan(c.analysesKept, keptBefore, "\(what): the look was refreshed", file: file, line: line)
        XCTAssertGreaterThan(c.fullRestyles, restyles, "\(what): restyled", file: file, line: line)
        assertSame(h, fresh(), what, file: file, line: line)
    }

    private func settings(_ change: (inout EditorSettings) -> Void) -> EditorSettings { var s = Self.base; change(&s); return s }

    func testAFontSizeChangeAnalysesNothing() {
        let s = settings { $0.size = 20 }
        check("font size", fresh: { self.harness(settings: s) }) { $0.coordinator.update(text: $0.textView.string, settings: s) }
    }

    func testALineHeightChangeAnalysesNothing() {
        let s = settings { $0.lineHeight = 1.7 }
        check("line height", fresh: { self.harness(settings: s) }) { $0.coordinator.update(text: $0.textView.string, settings: s) }
    }

    func testAColumnWidthChangeAnalysesNothing() {
        let s = settings { $0.width = 560 }
        check("column width", fresh: { self.harness(settings: s) }) { $0.coordinator.update(text: $0.textView.string, settings: s) }
    }

    func testAFontChangeAnalysesNothing() {
        let s = settings { $0.font = .newYork }
        check("font", fresh: { self.harness(settings: s) }) { $0.coordinator.update(text: $0.textView.string, settings: s) }
    }

    func testAThemeChangeWithinAnAppearanceAnalysesNothing() {
        let s = settings { $0.lightTheme = "catppuccin-latte" }
        check("theme", fresh: { self.harness(settings: s) }) { h in
            h.coordinator.update(text: h.textView.string, settings: s)
            XCTAssertEqual(h.coordinator.styler.palette, ThemeCatalog.palette(id: "catppuccin-latte", for: .light))
        }
    }

    func testAnAppearanceChangeAnalysesNothing() {
        check("light to dark", fresh: { self.harness(dark: true) }) { h in
            h.window.appearance = NSAppearance(named: .darkAqua)
            h.coordinator.appearanceDidChange()
            XCTAssertTrue(h.coordinator.styler.palette.isDark)
        }
        check("dark to light", dark: true, fresh: { self.harness() }) { h in
            h.window.appearance = NSAppearance(named: .aqua)
            h.coordinator.appearanceDidChange()
            XCTAssertFalse(h.coordinator.styler.palette.isDark)
        }
    }

    /// An imported theme re-imported with other colours: only `themeRevision` differs in the settings, and the palette follows.
    func testAnImportedThemesNewRevisionAnalysesNothing() throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("downwrite-themes-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        let store = ThemeStore.shared, savedDirectory = store.directory
        addTeardownBlock {
            MainActor.assumeIsolated { store.directory = savedDirectory; store.reload() }
            try? FileManager.default.removeItem(at: scratch)
        }
        store.directory = scratch.appendingPathComponent("Themes", isDirectory: true)
        store.reload()
        func theme(_ background: String) -> String {
            "{ \"name\": \"Settings Probe\", \"type\": \"light\", \"colors\": { \"editor.background\": \"\(background)\", \"editor.foreground\": \"#1b1b1f\" } }"
        }
        let file = scratch.appendingPathComponent("probe.json")
        try theme("#fffaf0").write(to: file, atomically: true, encoding: .utf8)
        let id = try store.importTheme(from: file).theme.id
        let first = settings { $0.lightTheme = id; $0.themeRevision = store.revision }
        var second = first
        check("imported theme revision", fresh: { self.harness(settings: second) }) { h in
            h.coordinator.update(text: h.textView.string, settings: first)
            let palette = h.coordinator.styler.palette
            XCTAssertEqual(palette.background, RGBA(hex: 0xFFFAF0))
            try? theme("#f0f4ff").write(to: file, atomically: true, encoding: .utf8)
            _ = try? store.importTheme(from: file)
            second.themeRevision = store.revision
            XCTAssertNotEqual(second, first)
            h.coordinator.update(text: h.textView.string, settings: second)
            XCTAssertEqual(h.coordinator.styler.palette.background, RGBA(hex: 0xF0F4FF), "the palette followed the revision")
        }
    }

    func testTheSourceViewOnAndOffAnalysesNothing() {
        check("source view on", fresh: { self.harness(sourceMode: true) }) { h in
            h.coordinator.setSourceMode(true)
            XCTAssertTrue(h.coordinator.tableOverlay.grids.isEmpty)
        }
        check("source view on and off", fresh: { self.harness() }) { h in
            h.coordinator.update(text: h.textView.string, settings: Self.base, sourceMode: true)
            h.coordinator.update(text: h.textView.string, settings: Self.base, sourceMode: false)
            XCTAssertEqual(h.coordinator.tableOverlay.grids.count, 2)
        }
    }

    /// The safety net still runs after a settings change, at the time it was due, and its result counts.
    func testTheSafetyNetStillRunsAfterASettingsChange() {
        let h = harness()
        let c = h.coordinator
        c.reconcileDelay = 0.2
        h.select(h.index(of: "Between the tables"))
        h.type("x")
        XCTAssertGreaterThan(c.incrementalAnalyses, 0)
        let s = settings { $0.size = 19 }
        c.update(text: h.textView.string, settings: s)
        XCTAssertEqual(c.reconcilesStarted, 0)
        let end = Date().addingTimeInterval(5)
        while c.reconciliations == 0, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertEqual(c.reconciliations, 1)
        XCTAssertEqual(c.reconcileDiscarded, 0)
        XCTAssertEqual(c.reconcileMismatches, 0)
        XCTAssertFalse(c.incrementalSinceFull)
    }

    /// A new text and new settings in one update: one analysis, of the new text.
    func testATextChangeWithASettingsChangeAnalysesOnce() {
        let h = harness()
        let c = h.coordinator
        let new = Self.document.replacingOccurrences(of: "Between the tables.", with: "Between the *two* tables.")
        let s = settings { $0.size = 20; $0.lightTheme = "radix-light" }
        let analyses = c.fullAnalyses + c.incrementalAnalyses, keptBefore = c.analysesKept
        c.update(text: new, settings: s)
        XCTAssertEqual(c.fullAnalyses + c.incrementalAnalyses, analyses + 1)
        XCTAssertEqual(c.analysesKept, keptBefore)
        XCTAssertEqual(c.analysis, MarkdownAnalyzer.analyze(new))
        assertSame(h, harness(settings: s, text: new), "text and settings")
    }

    /// The analysis is kept only for the very text it was made from: a storage that was written without an analysis (the same length,
    /// and equal as a `String`: U+212B for U+00C5) is analysed when the settings change.
    func testAStorageThatIsNotTheAnalysedTextIsAnalysed() {
        let text = "# \u{C5}ngstr\u{F6}m\n\nSome **bold** text.\n"
        let h = harness(text: text)
        let c = h.coordinator
        h.storage.replaceCharacters(in: NSRange(location: 2, length: 1), with: "\u{212B}")
        XCTAssertEqual(h.textView.string, text, "canonically equivalent")
        XCTAssertFalse(EditorCoordinator.sameUnits(h.textView.string, c.analyzedText))
        let analyses = c.fullAnalyses + c.incrementalAnalyses, keptBefore = c.analysesKept
        c.update(text: h.textView.string, settings: settings { $0.size = 20 })
        XCTAssertEqual(c.fullAnalyses + c.incrementalAnalyses, analyses + 1)
        XCTAssertEqual(c.analysesKept, keptBefore)
        XCTAssertTrue(EditorCoordinator.sameUnits(h.textView.string, c.analyzedText))
    }
}

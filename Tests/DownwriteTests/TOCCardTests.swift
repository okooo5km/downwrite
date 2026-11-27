import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// The `[TOC]` placeholder drawn as a card: rows from the headings, reveal on the caret, live updates, clicks, accessibility, the
/// source view and folds, and that typing elsewhere leaves it alone. Created by okooo5km(十里).
@MainActor
final class TOCCardTests: XCTestCase {
    private let doc = "# One\n\n## Two\n\n[TOC]\n\n### Three\n\nBody paragraph.\n"

    /// Every window these tests open is closed when the test ends (the harness leaves it on the desktop).
    private func harness(_ text: String) -> EditorHarness {
        let h = EditorHarness(text: text, size: NSSize(width: 900, height: 700))
        let window = h.window
        addTeardownBlock { @MainActor in
            window.isReleasedWhenClosed = false
            window.close()
        }
        return h
    }

    private func make(_ text: String? = nil) -> EditorHarness {
        let h = harness(text ?? doc)
        h.pinColumnWidth()
        h.select(h.index(of: "Body"))
        return h
    }

    private func card(_ h: EditorHarness) -> TOCCardView? { h.coordinator.tocOverlay.cards.first }
    private func settled(_ h: EditorHarness) async -> [String] {
        var found: [String] = []
        _ = await waitUntil(timeout: 8) { found = h.coordinator.tocOverlay.layoutProblems(); return found.isEmpty && !(self.card(h)?.isHidden ?? true) }
        return found
    }

    /// A real mouse-down on the card at `point` (card coordinates). The card does not call `super`, so no mouse tracking can hang.
    private func click(_ h: EditorHarness, _ c: TOCCardView, at point: NSPoint) {
        let e = NSEvent.mouseEvent(with: .leftMouseDown, location: c.convert(point, to: nil), modifierFlags: [], timestamp: 0,
                                   windowNumber: h.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        c.mouseDown(with: e)
    }

    func testCardListsTheHeadingsUnderTheCollapsedLine() async throws {
        let h = make()
        let c = try XCTUnwrap(card(h))
        XCTAssertFalse(c.isHidden)
        XCTAssertEqual(c.rows.map(\.title), ["One", "Two", "Three"])
        XCTAssertEqual(c.rows.map(\.depth), [0, 1, 2])
        _ = await settled(h)                       // (a card is in the text view once it is placed near the screen: stage 5)
        XCTAssertEqual(c.superview, h.textView)
        XCTAssertEqual(c.accessibilityLabel(), "Table of contents")
        let line = h.coordinator.analysis.tocBlocks[0].line
        XCTAssertEqual(h.coordinator.preview.heights[line] ?? 0, c.reservedHeight, accuracy: 0.01, "the text reserves the card's room")
        XCTAssertTrue(h.coordinator.preview.collapsed.contains(line))
        XCTAssertTrue(h.isHidden(at: h.index(of: "[TOC]") + 1), "the literal [TOC] is hidden")
        let problems = await settled(h)
        XCTAssertEqual(problems, [], "the card sits directly under its line")
    }

    func testCaretOnTheLineRevealsTheSourceAndHidesTheCard() async throws {
        let h = make()
        _ = await settled(h)
        let c = try XCTUnwrap(card(h))
        h.select(h.index(of: "[TOC]") + 2)
        XCTAssertTrue(c.isHidden)
        XCTAssertFalse(h.isHidden(at: h.index(of: "[TOC]") + 1), "the source shows")
        let line = h.coordinator.analysis.tocBlocks[0].line
        XCTAssertNil(h.coordinator.preview.heights[line], "no room is reserved while the card is hidden")
        XCTAssertEqual(h.paragraph(at: h.index(of: "[TOC]")).paragraphSpacing, 0, accuracy: 0.01)
        h.select(h.index(of: "Body"))
        XCTAssertFalse(c.isHidden, "the card is back when the caret leaves")
        XCTAssertEqual(h.paragraph(at: h.index(of: "[TOC]")).paragraphSpacing, c.reservedHeight, accuracy: 0.01)
        let problems = await settled(h)
        XCTAssertEqual(problems, [])
    }

    func testAddingAHeadingAddsARow() async throws {
        let h = make()
        let c = try XCTUnwrap(card(h))
        let before = c.reservedHeight
        h.select(h.textView.string.utf16.count)
        h.type("\n## Four\n")
        XCTAssertEqual(c.rows.map(\.title), ["One", "Two", "Three", "Four"])
        XCTAssertEqual(c.reservedHeight, before + c.rowHeight, accuracy: 0.01)
        let problems = await settled(h)
        XCTAssertEqual(problems, [], "still directly under the line after the height changed")
    }

    func testNoHeadingsShowsOneMutedLine() async throws {
        let h = make("[TOC]\n\nJust text.\n")
        h.select(h.index(of: "Just"))
        let c = try XCTUnwrap(card(h))
        XCTAssertTrue(c.rows.isEmpty)
        XCTAssertEqual(c.lineCount, 1)
        XCTAssertGreaterThan(c.reservedHeight, 0)
        XCTAssertFalse(c.isHidden)
    }

    func testClickingARowMovesTheCaretToTheHeadingLineEnd() async throws {
        let h = make()
        _ = await settled(h)
        let c = try XCTUnwrap(card(h))
        c.frame.size.width = 600
        for (k, title) in ["One", "Two", "Three"].enumerated() {
            click(h, c, at: NSPoint(x: 40, y: c.rowRect(k).midY))
            let heading = h.coordinator.analysis.headings[k]
            XCTAssertEqual(h.textView.selectedRange(), NSRange(location: NSMaxRange(heading.range), length: 0), "row \(title)")
        }
    }

    func testClickingTheCardOutsideRowsPutsTheCaretOnThePlaceholder() async throws {
        let h = make()
        _ = await settled(h)
        let c = try XCTUnwrap(card(h))
        click(h, c, at: NSPoint(x: 40, y: c.bounds.height - 2))
        XCTAssertEqual(h.textView.selectedRange().location, h.index(of: "[TOC]"))
        XCTAssertTrue(c.isHidden, "the source shows")
    }

    func testRowsAreAccessibilityButtonsThatPress() async throws {
        let h = make()
        let c = try XCTUnwrap(card(h))
        let kids = try XCTUnwrap(c.accessibilityChildren()) as? [NSAccessibilityElement] ?? []
        XCTAssertEqual(kids.map { $0.accessibilityLabel() }, ["One", "Two", "Three"])
        XCTAssertTrue(kids.allSatisfy { $0.accessibilityRole() == .button })
        XCTAssertTrue(kids[1].accessibilityPerformPress())
        XCTAssertEqual(h.textView.selectedRange().location, NSMaxRange(h.coordinator.analysis.headings[1].range))
    }

    func testRowsHaveAPointingHandCursorRect() throws {
        let h = make()
        let c = try XCTUnwrap(card(h))
        XCTAssertEqual(c.rowRect(1).height, c.rowHeight)
        XCTAssertEqual(c.rowRect(1).minY - c.rowRect(0).minY, c.rowHeight, accuracy: 0.01)
    }

    func testSourceViewShowsNoCard() async throws {
        let h = make()
        _ = await settled(h)
        h.coordinator.setSourceMode(true)
        XCTAssertTrue(h.coordinator.tocOverlay.cards.isEmpty)
        XCTAssertFalse(h.textView.subviews.contains { $0 is TOCCardView })
        h.coordinator.setSourceMode(false)
        XCTAssertEqual(h.coordinator.tocOverlay.cards.count, 1)
        XCTAssertFalse(h.coordinator.tocOverlay.cards[0].isHidden)
    }

    func testAFoldedPlaceholderLineShowsNoCard() async throws {
        let h = harness("# A\n\n[TOC]\n\ntext\n\n# B\n\nmore\n")
        h.select(h.index(of: "more"))
        let c = try XCTUnwrap(card(h))
        XCTAssertFalse(c.isHidden)
        let region = try XCTUnwrap(h.coordinator.analysis.foldRegions.first { $0.headerLines.lowerBound == 0 })
        h.coordinator.setFoldState(FoldState().toggled(region))
        XCTAssertTrue(c.isHidden, "the fold hides the card")
        XCTAssertTrue(h.coordinator.tocOverlay.reservedHeights().isEmpty)
        h.coordinator.setFoldState(FoldState())
        XCTAssertFalse(c.isHidden, "opening the fold brings it back")
        XCTAssertEqual(c.rows.map(\.title), ["A", "B"], "a heading inside a fold is still listed")
    }

    func testTypingBelowChangesNothingForTheCard() async throws {
        let h = make()
        _ = await settled(h)
        let c = try XCTUnwrap(card(h))
        let frame = c.frame, height = c.reservedHeight, rows = c.rows
        let line = h.coordinator.analysis.tocBlocks[0].line
        let tocStart = h.index(of: "[TOC]")
        h.select(h.textView.string.utf16.count - 1)
        let edits = h.recordEdits { h.type("abc") }
        XCTAssertTrue(edits.allSatisfy { $0.location >= h.index(of: "Body") }, "nothing outside the typed paragraph is written: \(edits)")
        XCTAssertTrue(edits.allSatisfy { NSMaxRange($0) <= h.textView.string.utf16.count })
        XCTAssertTrue(edits.allSatisfy { $0.location > tocStart + 5 })
        XCTAssertEqual(c.rows, rows)
        XCTAssertEqual(c.reservedHeight, height)
        XCTAssertEqual(h.coordinator.preview.heights[line], height)
        _ = await settled(h)
        XCTAssertEqual(c.frame, frame)
    }

    func testTwoPlaceholdersShowTheSameList() async throws {
        let h = make("# One\n\n[TOC]\n\n## Two\n\n[toc]\n\nend\n")
        h.select(h.index(of: "end"))
        XCTAssertEqual(h.coordinator.tocOverlay.cards.count, 2)
        XCTAssertEqual(h.coordinator.tocOverlay.cards.map { $0.rows.map(\.title) }, [["One", "Two"], ["One", "Two"]])
    }
}

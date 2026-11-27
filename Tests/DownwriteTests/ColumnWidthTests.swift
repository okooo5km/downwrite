import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// The text column's width (2026-11-27-perf-pass, item B): once the window is wider than the column's maximum, a width step changes
/// only the side insets and lays out nothing again; a step that does change the column sets the container's width once. With the
/// container tracking the view, every step set its size twice and threw the whole layout away even when the width came out the same,
/// and a whole-point inset made the column 1 pt narrower in every window an odd number of points wide.
@MainActor
final class ColumnWidthTests: XCTestCase {
    private func harness() -> EditorHarness {
        let h = EditorHarness(text: longPlainDocument(paragraphs: 200), size: NSSize(width: 1100, height: 800))
        closeWhenDone(h)
        h.pinColumnWidth()
        return h
    }

    private func setWidth(_ h: EditorHarness, _ width: CGFloat) {
        var f = h.window.frame
        f.size.width = width
        h.window.setFrame(f, display: false)
    }

    /// Every time the container's size is set while `body` runs.
    private func containerSizes(_ h: EditorHarness, during body: () -> Void) -> [CGFloat] {
        let sizes = Recorded<[CGFloat]>([])
        let observation = h.textView.textContainer!.observe(\.size, options: [.new]) { c, _ in
            MainActor.assumeIsolated { sizes.value.append(c.size.width) }
        }
        body()
        observation.invalidate()
        return sizes.value
    }

    func testAWidthStepThatKeepsTheColumnLaysOutNothing() {
        let h = harness()
        let lm = h.textView.layoutManager!, container = h.textView.textContainer!
        let length = h.storage.length
        // (The view sits at the clip's origin: sized to its text before it was in the flipped clip view, it once sat 330 pt down.)
        XCTAssertEqual(h.textView.frame.origin, .zero)
        for width in [1098, 1097, 1096, 1001, 781, 780] as [CGFloat] {
            lm.ensureLayout(for: container)
            XCTAssertEqual(lm.firstUnlaidCharacterIndex(), length)
            let sizes = containerSizes(h) { setWidth(h, width) }
            XCTAssertEqual(sizes, [], "a step to \(width) set the container's size: \(sizes)")
            XCTAssertEqual(lm.firstUnlaidCharacterIndex(), length, "a step to \(width) threw the layout away; \(h.geometryReport())")
            XCTAssertEqual(container.size.width, 720, accuracy: 0.001)
        }
    }

    func testAWidthStepThatChangesTheColumnSetsItOnce() {
        let h = harness()
        for width in [779, 770, 700, 760, 1100] as [CGFloat] {
            let sizes = containerSizes(h) { setWidth(h, width) }
            let expected = min(720, width - 60)
            XCTAssertEqual(sizes.count, 1, "a step to \(width) set the container's size \(sizes.count) times: \(sizes)")
            XCTAssertEqual(h.textView.textContainer!.size.width, expected, accuracy: 0.001)
            XCTAssertEqual(h.textView.textContainer!.size.width, h.textView.bounds.width - 2 * h.textView.textContainerInset.width, accuracy: 0.001)
        }
    }

    /// The side inset is rounded to the backing pixel, so a window an odd number of points wide keeps the full column on a Retina
    /// screen (it was 719 pt there).
    func testAnOddWidthKeepsTheFullColumnOnARetinaScreen() throws {
        let h = harness()
        let scale = h.window.backingScaleFactor
        try XCTSkipIf(scale < 2, "a screen at \(scale)×: the inset is whole points there")
        for width in [1099, 1001, 781] as [CGFloat] {
            setWidth(h, width)
            XCTAssertEqual(h.textView.textContainer!.size.width, 720, accuracy: 0.001, "at \(width)")
            XCTAssertEqual(h.textView.textContainerInset.width * 2 + 720, width, accuracy: 0.001)
        }
    }
}

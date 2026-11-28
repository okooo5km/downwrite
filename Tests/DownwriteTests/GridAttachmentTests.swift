import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// Grids far from the screen are out of the view hierarchy (2026-11-27-perf-pass, item C): each grid is a stack of text views, and
/// AppKit walks every view in the window on each step of a resize or move. A grid within a screen's height of the visible rect is in
/// the text view; the others keep their model, size, frame and the room they reserve, come back in place when scrolled to, and come
/// back at once when they are given the keyboard.
@MainActor
final class GridAttachmentTests: XCTestCase {
    /// 40 small tables between paragraphs: far taller than the window.
    static func document() -> String {
        let prose = "The quiet river carried small boats past old stone houses while evening light settled over the fields and hills."
        var out = ["# Tables", ""]
        for i in 0..<40 {
            out += ["## Part \(i)", "", prose, "", prose, "", "| Name | Count |", "| --- | --- |", "| item \(i) | \(i) |", "| other \(i) | \(i + 1) |", ""]
        }
        out += ["The end.", ""]
        return out.joined(separator: "\n")
    }

    private func harness() -> EditorHarness {
        let h = EditorHarness(text: Self.document(), size: NSSize(width: 960, height: 700))
        closeWhenDone(h)
        h.pinColumnWidth()
        h.coordinator.tableOverlay.voiceOverOverride = false   // whatever the Mac running the tests has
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

    private func gridViewsInTextView(_ h: EditorHarness) -> Int { h.textView.subviews.filter { $0 is TableGridView }.count }

    private func scroll(_ h: EditorHarness, toY y: CGFloat) {
        let clip = h.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: y))
        h.scroll.reflectScrolledClipView(clip)
    }

    func testOnlyTheGridsNearTheScreenAreInTheWindow() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        XCTAssertEqual(overlay.grids.count, 40)
        let near = h.textView.visibleRect.insetBy(dx: 0, dy: -h.textView.visibleRect.height)
        XCTAssertEqual(gridViewsInTextView(h), overlay.grids.filter { $0.frame.intersects(near) }.count)
        XCTAssertLessThan(gridViewsInTextView(h), 12, "grids far below the screen are not in the window")
        XCTAssertGreaterThan(gridViewsInTextView(h), 0)
        // Every grid, in the window or not, is where its table is and reserves its room.
        XCTAssertTrue(overlay.layoutProblems().isEmpty, overlay.layoutProblems().joined(separator: "\n"))
        XCTAssertEqual(overlay.reservedHeights().count, 40)
    }

    func testAGridScrolledToIsInTheWindowAndInPlace() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        let last = overlay.grids[39]
        XCTAssertNil(last.superview)
        scroll(h, toY: last.frame.minY - 100)
        XCTAssertTrue(last.superview === h.textView, "the grid scrolled to is back in the text view")
        XCTAssertNil(overlay.grids[0].superview, "the first grid, now far above, left the window")
        XCTAssertTrue(overlay.layoutProblems().isEmpty, overlay.layoutProblems().joined(separator: "\n"))
        // And typing in it writes the document, after it was out of the window and came back.
        last.focus(.init(row: 1, column: 0))
        let cell = last.cells[1][0]
        XCTAssertTrue(h.window.firstResponder === cell)
        cell.insertText("kiwi ", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertTrue(h.textView.string.contains("| kiwi item 39 |"), "the edit reached the document")
    }

    func testAGridOutOfTheWindowComesBackWhenItIsGivenTheKeyboard() {
        let h = harness()
        let far = h.coordinator.tableOverlay.grids[30]
        XCTAssertNil(far.superview)
        far.focus(.init(row: 1, column: 1))
        XCTAssertTrue(far.superview === h.textView)
        XCTAssertTrue(h.window.firstResponder === far.cells[1][1], "the cell has the keyboard")
        XCTAssertTrue(far.hasFocus)
        // A grid that has the keyboard stays in the window wherever the view scrolls.
        scroll(h, toY: 0)
        XCTAssertTrue(far.superview === h.textView)
    }

    /// With VoiceOver on every grid stays in the window (a grid out of the view hierarchy is out of the accessibility tree), turning it
    /// on brings the far ones back at once, and turning it off lets them go again on the next update.
    func testWithVoiceOverOnEveryGridStaysInTheWindow() {
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        overlay.voiceOverOverride = false
        XCTAssertLessThan(overlay.attachedGrids.count, 12)
        overlay.voiceOverOverride = true
        XCTAssertEqual(overlay.attachedGrids.count, 40, "turning VoiceOver on puts every grid back at once")
        settle(h)
        scroll(h, toY: overlay.grids[20].frame.minY)
        XCTAssertEqual(overlay.attachedGrids.count, 40, "scrolling or placing keeps every grid while VoiceOver is on")
        XCTAssertTrue(overlay.layoutProblems().isEmpty, overlay.layoutProblems().joined(separator: "\n"))
        overlay.voiceOverOverride = false
        overlay.updateAttachment()
        XCTAssertLessThan(overlay.attachedGrids.count, 12, "with VoiceOver off the far grids leave again")
        XCTAssertNil(overlay.grids[0].superview)
    }

    /// An `NSTextView` whose superview is not a clip view observes the frame changes of every view in the app (AppKit's
    /// `_setWatchingSuperviewClipView:` registers for `NSViewFrameDidChangeNotification` with no object), and a cell's superview is its
    /// grid. A grid built out of the window and never placed near the screen kept every one of its cells on that list, so each frame
    /// change anywhere (hundreds per step of a window resize or move) called about 1,100 cells on `bench.md`: 90–250 µs a notification,
    /// 82 fps instead of 119 in a live resize. Measured as the CPU time of posting frame changes for an unrelated view, against the same
    /// posts before the document existed (same run, same thread).
    func testTableCellsDoNotWatchEveryViewsFrame() {
        let dummy = NSView(frame: .zero)
        func postCost() -> Double {
            cpuSeconds { for _ in 0..<4000 { NotificationCenter.default.post(name: NSView.frameDidChangeNotification, object: dummy) } }.seconds
        }
        _ = postCost()
        // The editors of the tests before this one are deallocated up to a second after their windows close, and their views answer
        // these posts meanwhile (a post cost 0.4 µs, then 3 to 6 µs for 0.7 s, then 0.4 µs again, before this test's editor existed).
        // Until grids slept, cells left behind by those tests made the baseline 54 µs and the ratio below 0.08 whatever this test's
        // own cells did. The baseline is taken once a post has cost the same for a second and a half.
        var quiet = 0, low = Double.infinity
        let deadline = Date().addingTimeInterval(10)
        while quiet < 15, Date() < deadline {
            let cost = postCost()
            low = min(low, cost)
            quiet = cost < 2 * low ? quiet + 1 : 0
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
        let before = postCost()
        let h = harness()
        let overlay = h.coordinator.tableOverlay!
        XCTAssertEqual(overlay.grids.count, 40)
        // Grids that came into the window and left it again, and a live resize step, as well as the ones never near the screen.
        scroll(h, toY: overlay.grids[20].frame.minY)
        scroll(h, toY: 0)
        h.textView.viewWillStartLiveResize()
        h.window.setContentSize(NSSize(width: 900, height: 700))
        h.textView.viewDidEndLiveResize()
        settle(h)
        let after = postCost()
        let ratio = after / max(before, 1e-6)
        print(String(format: "TIMING: frame-change post %.2f µs with 240 cells, %.2f µs before, ratio %.2f (limit 4)",
                     after / 4000 * 1e6, before / 4000 * 1e6, ratio))
        XCTAssertLessThan(ratio, 4, "table cells are called on every view's frame change")
    }
}

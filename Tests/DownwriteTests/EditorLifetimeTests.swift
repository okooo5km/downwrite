import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// Closing an editor gives back what it held (2026-11-27-perf-pass, stage 6): once its window is closed and its owner lets go of it,
/// the coordinator, the text view and its TextKit objects, the styler, the four overlays and every grid and card are deallocated —
/// nothing (a timer, an observer, a render or a closure) keeps them alive.
@MainActor
final class EditorLifetimeTests: XCTestCase {
    private final class Weak { weak var object: AnyObject?; let name: String; init(_ o: AnyObject?, _ n: String) { object = o; name = n } }

    func testClosingAnEditorReleasesEverythingItHeld() async throws {
        var refs: [Weak] = []
        do {
            // (In its own pool: what is autoreleased before the first `await` goes into the pool around the whole test, which is
            // drained only after it, and a cell's text storage sometimes is.)
            let h = autoreleasepool { () -> EditorHarness in
                let h = EditorHarness(text: OpeningTests.document(), size: NSSize(width: 960, height: 700))
                h.coordinator.tableOverlay.voiceOverOverride = false
                return h
            }
            let tv = h.textView, lm = tv.layoutManager!
            lm.ensureLayout(for: tv.textContainer!)
            _ = await waitUntil(timeout: 10) { !tv.awaitsFullLayout }
            // Typing, a caret move and a scroll, so every per-edit path has run.
            h.window.makeFirstResponder(tv)
            h.placeCaret(at: h.index(of: "The quiet river"))
            h.type("x")
            h.scroll.contentView.scroll(to: NSPoint(x: 0, y: 3000))
            try await Task.sleep(nanoseconds: 200_000_000)
            let c = h.coordinator
            refs = [Weak(c, "EditorCoordinator"), Weak(tv, "EditorTextView"), Weak(tv.textStorage, "NSTextStorage"), Weak(lm, "DWLayoutManager"),
                    Weak(tv.textContainer, "NSTextContainer"), Weak(c.styler, "MarkdownStyler"), Weak(c.overlay, "DiagramOverlay"),
                    Weak(c.tableOverlay, "TableOverlay"), Weak(c.mathOverlay, "MathOverlay"), Weak(c.tocOverlay, "TOCCardOverlay"),
                    Weak(h.scroll, "NSScrollView"), Weak(h.window, "NSWindow")]
            refs += c.tableOverlay.grids.map { Weak($0, "TableGridView attached=\($0.superview != nil) parked=\($0.isParked)") }
            refs += c.overlay.diagramViews.map { Weak($0, "DiagramView attached=\($0.superview != nil) parked=\($0.isParked)") }
            for grid in c.tableOverlay.grids { for cell in grid.cells.joined() {
                refs.append(Weak(cell.textStorage, "cell NSTextStorage attached=\(grid.superview != nil)"))
                refs.append(Weak(cell, "TableCellView attached=\(grid.superview != nil)"))
                refs.append(Weak(cell.layoutManager, "cell layout manager attached=\(grid.superview != nil)"))
            } }
            refs += c.mathOverlay.cards.map { Weak($0, "MathCardView attached=\($0.superview != nil) parked=\($0.isParked)") }
            XCTAssertTrue(refs.allSatisfy { $0.object != nil })
            h.window.isReleasedWhenClosed = false
            h.window.close()
        }
        // Renders, debounced work and the one-second file check finish or notice that the editor is gone.
        let released = await waitUntil(timeout: 10) {
            autoreleasepool {}
            return refs.allSatisfy { $0.object == nil }
        }
        let alive = Dictionary(grouping: refs.filter { $0.object != nil }.map(\.name), by: { $0 }).mapValues(\.count)
        let all = Dictionary(grouping: refs.map(\.name), by: { $0 }).mapValues(\.count)
        XCTAssertTrue(released, "still alive: \(alive) of \(all)")
    }
}

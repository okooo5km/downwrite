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

    /// Turns the run loop in a pool of its own each time until `condition` holds. Synchronous on purpose: in an async test the work
    /// the run loop does while the test waits (a reposition, a slice of background layout) autoreleases into the pool around the whole
    /// test, which is drained only after it, so a cell's text storage sometimes looked leaked when nothing but that pool held it
    /// (`leaks --traceTree`: the only roots were autorelease pool pages).
    private func spin(timeout: TimeInterval, until condition: () -> Bool) -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if autoreleasepool(invoking: condition) { return true }
            autoreleasepool { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
        }
        return autoreleasepool(invoking: condition)
    }

    func testClosingAnEditorReleasesEverythingItHeld() {
        var refs: [Weak] = []
        autoreleasepool {
            let h = EditorHarness(text: OpeningTests.document(), size: NSSize(width: 960, height: 700))
            h.coordinator.tableOverlay.voiceOverOverride = false
            let tv = h.textView, lm = tv.layoutManager!
            lm.ensureLayout(for: tv.textContainer!)
            _ = spin(timeout: 10) { !tv.awaitsFullLayout }
            // Typing, a caret move and a scroll, so every per-edit path has run.
            h.window.makeFirstResponder(tv)
            h.placeCaret(at: h.index(of: "The quiet river"))
            h.type("x")
            // To the end and back, so grids have slept and woken with reused cell views; then every grid awake (VoiceOver on) and the
            // far ones asleep again (off), which leaves cell views in the overlay's pool.
            h.scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, tv.frame.height - h.scroll.contentView.bounds.height)))
            _ = spin(timeout: 0.2) { false }
            h.coordinator.tableOverlay.voiceOverOverride = true
            h.coordinator.tableOverlay.voiceOverOverride = false
            h.scroll.contentView.scroll(to: NSPoint(x: 0, y: 3000))
            _ = spin(timeout: 0.2) { false }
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
            // The cell views no grid holds: the pool of the grids that sleep (and the ones given back that wait to be reset for it),
            // the ones made ahead for a grid that waits near the screen, and the one that measures them.
            let o = c.tableOverlay!
            XCTAssertFalse(o.pool.isEmpty && o.retired.isEmpty, "some grid slept and gave its cells back: \(o.counts)")
            XCTAssertTrue(o.grids.contains(where: \.isAsleep))
            let loose = o.pool.map({ ($0, "pooled") }) + o.retired.map({ ($0, "given back") })
                + o.grids.flatMap { $0.warmCells.map { ($0, "made ahead") } } + [(o.measurer, "measuring")]
            for (cell, name) in loose {
                refs.append(Weak(cell.textStorage, "\(name) cell NSTextStorage"))
                refs.append(Weak(cell, "\(name) TableCellView"))
                refs.append(Weak(cell.layoutManager, "\(name) cell layout manager"))
            }
            refs += c.mathOverlay.cards.map { Weak($0, "MathCardView attached=\($0.superview != nil) parked=\($0.isParked)") }
            XCTAssertTrue(refs.allSatisfy { $0.object != nil })
            h.window.isReleasedWhenClosed = false
            h.window.close()
        }
        // Renders, debounced work and the one-second file check finish or notice that the editor is gone.
        let released = spin(timeout: 10) { refs.allSatisfy { $0.object == nil } }
        let alive = Dictionary(grouping: refs.filter { $0.object != nil }.map(\.name), by: { $0 }).mapValues(\.count)
        let all = Dictionary(grouping: refs.map(\.name), by: { $0 }).mapValues(\.count)
        XCTAssertTrue(released, "still alive: \(alive) of \(all)")
    }

    /// Closed while the source view shows: the grids that wait for the formatted view (E3a) go with the editor.
    func testClosingInTheSourceViewReleasesTheGridsThatWait() {
        var refs: [Weak] = []
        autoreleasepool {
            let h = EditorHarness(text: OpeningTests.document(), size: NSSize(width: 960, height: 700))
            h.coordinator.tableOverlay.voiceOverOverride = false
            let tv = h.textView
            tv.layoutManager!.ensureLayout(for: tv.textContainer!)
            _ = spin(timeout: 10) { !tv.awaitsFullLayout }
            let c = h.coordinator, o = c.tableOverlay!
            o.reposition()
            o.wakesNearGridsOverTime = false          // (the grids near the screen awake now, with their cell views)
            let grids = o.grids
            XCTAssertTrue(grids.contains { !$0.isAsleep }, "\(o.counts)")
            let cells = grids.flatMap { Array($0.cells.joined()) }
            refs = [Weak(c, "EditorCoordinator"), Weak(o, "TableOverlay"), Weak(tv, "EditorTextView")]
            refs += grids.map { Weak($0, "TableGridView") }
            for cell in cells {
                refs.append(Weak(cell, "TableCellView"))
                refs.append(Weak(cell.textStorage, "cell NSTextStorage"))
                refs.append(Weak(cell.layoutManager, "cell layout manager"))
            }
            XCTAssertTrue(refs.allSatisfy { $0.object != nil })
            c.setSourceMode(true)
            XCTAssertEqual(o.shelved?.count, grids.count)
            h.window.isReleasedWhenClosed = false
            h.window.close()
        }
        let released = spin(timeout: 10) { refs.allSatisfy { $0.object == nil } }
        let alive = Dictionary(grouping: refs.filter { $0.object != nil }.map(\.name), by: { $0 }).mapValues(\.count)
        XCTAssertTrue(released, "still alive: \(alive)")
    }

    /// An editor whose view is put in another window after its window closed comes back: the file check runs again, the cards near
    /// the screen are in the text view again, and closing the new window strips them again.
    func testAnEditorShownInAWindowAgainAfterItsWindowClosedComesBack() async {
        let h = EditorHarness(text: OpeningTests.document(), size: NSSize(width: 960, height: 700))
        closeWhenDone(h)
        let c = h.coordinator, tv = h.textView
        c.tableOverlay.voiceOverOverride = false
        tv.layoutManager!.ensureLayout(for: tv.textContainer!)
        _ = await waitUntil(timeout: 10) { !tv.awaitsFullLayout && !c.tableOverlay.attachedGrids.isEmpty }
        XCTAssertTrue(c.isWatchingFile)
        h.window.isReleasedWhenClosed = false
        h.window.close()
        XCTAssertTrue(c.isClosed)
        XCTAssertFalse(c.isWatchingFile)
        XCTAssertTrue(c.tableOverlay.attachedGrids.isEmpty, "a closed editor holds no grid in its view")
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 700), styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        w.isReleasedWhenClosed = false
        addTeardownBlock { w.close() }
        w.contentView = h.scroll
        XCTAssertFalse(c.isClosed, "in a window again, the editor is open")
        XCTAssertTrue(c.isWatchingFile, "and checks its file again")
        let back = await waitUntil(timeout: 10) { !c.tableOverlay.attachedGrids.isEmpty }
        XCTAssertTrue(back, "the grids near the screen are in the text view again")
        w.close()
        XCTAssertTrue(c.isClosed, "closing the new window closes the editor again")
        XCTAssertTrue(c.tableOverlay.attachedGrids.isEmpty)
    }
}

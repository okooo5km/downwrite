import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// A live resize (2026-11-27-perf-pass, stage 1): while the window is being resized by the mouse, the overlays place only the cards a
/// screen's height past the visible rect, so a width step does not lay out the whole document (it did, from every card's
/// `ensureLayout`: 5 fps on a long document with cards). Cards further down are parked out of sight; the end of the resize places
/// everything exactly as a resize outside a live resize does. A live resize is started and ended by calling the text view's
/// `viewWillStartLiveResize`/`viewDidEndLiveResize`, as AppKit does.
@MainActor
final class LiveResizeTests: XCTestCase {

    /// About 900 lines (40 sections): a `[TOC]` at the top and another near the end, a grid table and a `$$` block in every section, a Mermaid
    /// diagram every 12th section and a CSV fence every 15th, so there are cards on the first screen and far below it.
    static func mixedDocument(sections: Int = 40) -> String {
        let prose = "The quiet river carried small boats past old stone houses while evening light settled over fields and distant hills, "
            + "and the ferryman counted the lanterns along the bank before the bell in the square rang for the last time that day."
        var out = ["# Live resize", "", "[TOC]", "", "| a | b |", "| --- | --- |", "| 1 | 2 |", "", "$$", "e^{i\\pi} + 1 = 0", "$$", ""]
        for i in 0..<sections {
            out += ["## Section \(i)", "", prose, "", prose + " Again \(i).", ""]
            out += ["| Name | Value | Notes |", "| --- | --- | --- |"]
            for r in 0..<4 { out.append("| row \(r) of \(i) | \(r * i) | a longer note that wraps over more lines as the column narrows, and back again as it widens, row \(r) of section \(i) |") }
            out += ["", "$$", "x_{\(i)}^2 + y_{\(i)}^2 = z_{\(i)}^2", "$$", "", prose, ""]
            if i % 12 == 5 { out += ["```mermaid", "graph TD", "  A\(i)[Start \(i)] --> B\(i)[End \(i)]", "```", ""] }
            if i % 15 == 7 { out += ["```csv", "name,count,note", "alpha \(i),1,first", "beta \(i),2,second", "```", ""] }
            if i == sections - 4 { out += ["[TOC]", ""] }
        }
        out += ["The end.", ""]
        return out.joined(separator: "\n")
    }

    /// Plain prose about as long as `length` UTF-16 units: the control a live-resize step is compared with.
    static func plainDocument(length: Int) -> String {
        var text = longPlainDocument(paragraphs: 40, words: 60)
        while text.utf16.count < length { text += "\n\n" + longPlainDocument(paragraphs: 10, words: 60) }
        return text
    }

    /// `backgroundLayout: false` turns TextKit's own background layout off, which goes on laying out the rest of the text a few thousand
    /// characters per turn of the run loop, in event-tracking mode too: a test of how far the editor itself asks for layout (or what a
    /// step itself costs) must not count it.
    private func harness(_ text: String, backgroundLayout: Bool = true) -> EditorHarness {
        let h = EditorHarness(text: text, size: NSSize(width: 1100, height: 800))
        closeWhenDone(h)
        h.pinColumnWidth()
        h.textView.layoutManager!.backgroundLayoutEnabled = backgroundLayout
        return h
    }

    /// Runs what the editor scheduled on the main queue (the reposition after a width change): the test itself runs on the main queue,
    /// which the run loop does not drain again from inside, so each turn also yields. During a drag the run loop is in event-tracking
    /// mode, where TextKit's background layout (default mode only) does not run; `tracking` pumps that mode, as a real live resize does.
    private func pump(_ turns: Int = 6, tracking: Bool = false) async {
        for _ in 0..<turns {
            if tracking {
                _ = RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.003))
            } else {
                RunLoop.main.run(until: Date().addingTimeInterval(0.003))
            }
            await Task.yield()
        }
    }

    /// Lays everything out and lets the diagrams render until nothing has been rendered for 0.4 s.
    private func settle(_ h: EditorHarness) async {
        let lm = h.textView.layoutManager!
        var last = -1
        var stable = Date()
        let end = Date().addingTimeInterval(20)
        while Date() < end {
            lm.ensureLayout(for: h.textView.textContainer!)
            await pump(3)
            try? await Task.sleep(nanoseconds: 20_000_000)
            let count = DiagramRenderer.shared.renderCount
            if count != last { last = count; stable = Date() }
            if Date().timeIntervalSince(stable) > 0.4 { break }
        }
        lm.ensureLayout(for: h.textView.textContainer!)
        await pump()
    }

    private func setWidth(_ h: EditorHarness, _ width: CGFloat) {
        var f = h.window.frame
        f.size.width = width
        h.window.setFrame(f, display: false)
    }

    /// Every card's frame and whether it shows, keyed by kind and block, so two editors of the same text can be compared.
    private func cards(_ h: EditorHarness) -> [String: (frame: NSRect, shows: Bool)] {
        let c = h.coordinator
        let a = c.analysis
        var out: [String: (NSRect, Bool)] = [:]
        func add(_ key: String, _ v: NSView?) { if let v { out[key] = (v.frame, !v.isHidden && !v.isParked) } }
        for b in a.previewBlocks {
            add("diagram \(b.firstLine)", c.overlay.card(firstLine: b.firstLine))
            add("math \(b.firstLine)", c.mathOverlay.card(forBlockAt: b.firstLine))
        }
        for (k, g) in c.tableOverlay.grids.enumerated() { add("grid \(k)", g) }
        for (k, t) in c.tocOverlay.cards.enumerated() { add("toc \(k)", t) }
        return out
    }

    private func problems(_ h: EditorHarness) -> [String] {
        let c = h.coordinator
        let a = c.analysis
        return c.tableOverlay.layoutProblems() + c.overlay.layoutProblems(analysis: a) + c.mathOverlay.layoutProblems(analysis: a)
            + c.tocOverlay.layoutProblems()
    }

    private func describe(_ key: String, _ v: (frame: NSRect, shows: Bool)?) -> String {
        guard let v else { return "\(key): none" }
        return String(format: "%@: (%.1f, %.1f, %.1f×%.1f) %@", key, Double(v.frame.minX), Double(v.frame.minY), Double(v.frame.width),
                      Double(v.frame.height), v.shows ? "shows" : "out of sight")
    }

    // MARK: Guard 1 and 2

    /// At the top of the document, live width steps lay out only about two screens of text, and every card that shows is exactly where a
    /// resize to that width outside a live resize puts it (the cards further down are out of sight, not at their old place). When the
    /// resize ends everything is placed: no layout problems, every card shows, the same frames as the resize outside a live resize.
    func testALiveResizeAtTheTopPlacesOnlyTheCardsNearTheScreenUntilItEnds() async throws {
        let text = Self.mixedDocument()
        let live = harness(text, backgroundLayout: false)
        await settle(live)
        let length = live.storage.length
        let a = live.coordinator.analysis
        XCTAssertGreaterThan(a.tables.filter(\.isGrid).count, 30)
        XCTAssertEqual(a.tocBlocks.count, 2)
        XCTAssertTrue(problems(live).isEmpty, problems(live).joined(separator: "\n"))

        let lm = live.textView.layoutManager!
        live.textView.viewWillStartLiveResize()
        for width in [760, 700, 730, 740] as [CGFloat] {        // (each changes the column: a step that keeps it lays out nothing, ColumnWidthTests)
            setWidth(live, width)
            await pump(tracking: true)
            let unlaid = lm.firstUnlaidCharacterIndex()
            XCTAssertLessThan(unlaid, length / 4, "a live step at \(width) laid out \(unlaid) of \(length) characters")
        }
        let during = cards(live)

        let reference = harness(text)
        await settle(reference)
        setWidth(reference, 740)
        await pump()
        await settle(reference)
        let expected = cards(reference)
        XCTAssertTrue(problems(reference).isEmpty, problems(reference).joined(separator: "\n"))

        var shown = 0, parked = 0
        for (key, card) in during {
            guard card.shows else { parked += 1; continue }
            shown += 1
            guard let want = expected[key] else { XCTFail("\(key) has no card in the reference"); continue }
            XCTAssertTrue(abs(card.frame.minY - want.frame.minY) <= 0.5 && abs(card.frame.minX - want.frame.minX) <= 0.5
                            && abs(card.frame.width - want.frame.width) <= 0.5 && abs(card.frame.height - want.frame.height) <= 0.5,
                          "shown during the resize at a stale place: \(describe(key, card)), resized outside a live resize \(describe(key, want))")
        }
        XCTAssertGreaterThanOrEqual(shown, 3, "the cards on the first screens are placed during the resize")
        XCTAssertGreaterThan(parked, 20, "the cards far below the screen are out of sight during the resize")

        // Only the run loop runs now (no `ensureLayout`, no background layout): what places the rest is the end of the resize itself.
        // The frames are read before `layoutProblems`, which lays the text out and so could start a reposition of its own.
        live.textView.viewDidEndLiveResize()
        await pump(10)
        let after = cards(live)
        let views: [NSView] = live.coordinator.overlay.diagramViews + live.coordinator.mathOverlay.cards + live.coordinator.tableOverlay.grids
            + live.coordinator.tocOverlay.cards + live.coordinator.overlay.tableCardViews
        XCTAssertEqual(views.filter(\.isParked).count, 0, "cards still parked out of sight after the resize")
        XCTAssertEqual(after.values.filter { !$0.shows }.count, 0, "every card shows after the resize")
        XCTAssertEqual(Set(after.keys), Set(expected.keys))
        for (key, want) in expected {
            guard let got = after[key] else { continue }
            XCTAssertEqual(got.shows, want.shows, "after the resize: \(describe(key, got)), resized outside a live resize \(describe(key, want))")
            XCTAssertTrue(abs(got.frame.minY - want.frame.minY) <= 0.5 && abs(got.frame.minX - want.frame.minX) <= 0.5
                            && abs(got.frame.width - want.frame.width) <= 0.5 && abs(got.frame.height - want.frame.height) <= 0.5,
                          "after the resize: \(describe(key, got)), resized outside a live resize \(describe(key, want))")
        }
        XCTAssertTrue(problems(live).isEmpty, problems(live).joined(separator: "\n") + "\n" + live.geometryReport())
    }

    /// Scrolled to the middle, the text on screen is where a live resize that places every card puts it (the behaviour before this rule),
    /// during the drag and after it ends: the cards above the screen are kept up to date during the drag, and the ones placed at the
    /// end are all below it, so the end adds no jump of its own. (The two are compared, not the text with itself: ending a live resize
    /// by hand in a test makes `NSTextView` scroll back to the character that was at the top when it started, in both editors alike.)
    func testTheEndOfALiveResizeInTheMiddleMovesTheTextNoMoreThanBeforeTheRule() async throws {
        let text = Self.mixedDocument()
        let lazy = harness(text)
        let eager = harness(text)
        eager.textView.placesNearCardsOnlyDuringLiveResize = false
        func onScreenY(_ h: EditorHarness, _ index: Int) -> CGFloat {
            let lm = h.textView.layoutManager!
            let rect = lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: index), effectiveRange: nil)
            return rect.minY + h.textView.textContainerOrigin.y - h.scroll.contentView.bounds.origin.y
        }
        func firstVisible(_ h: EditorHarness) -> Int {
            let lm = h.textView.layoutManager!
            let origin = h.textView.textContainerOrigin
            let visible = h.textView.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y)
            return lm.characterIndexForGlyph(at: lm.glyphRange(forBoundingRect: visible, in: h.textView.textContainer!).location)
        }
        for h in [lazy, eager] {
            await settle(h)
            let clip = h.scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: ((h.textView.frame.height - clip.bounds.height) / 2).rounded()))
            h.scroll.reflectScrolledClipView(clip)
            await pump()
            h.textView.viewWillStartLiveResize()
        }
        for width in [1060, 740, 640, 600] as [CGFloat] {
            for h in [lazy, eager] {
                setWidth(h, width)
                await pump(tracking: true)
            }
        }
        let index = firstVisible(lazy)
        let during = (lazy: onScreenY(lazy, index), eager: onScreenY(eager, index))
        XCTAssertEqual(during.lazy, during.eager, accuracy: 0.5, "during the drag, character \(index) is on screen at another height")
        for h in [lazy, eager] {
            h.textView.viewDidEndLiveResize()
            await pump(10)
        }
        XCTAssertTrue(problems(lazy).isEmpty, problems(lazy).joined(separator: "\n"))
        XCTAssertEqual(lazy.scroll.contentView.bounds.origin.y, eager.scroll.contentView.bounds.origin.y, accuracy: 0.5)
        let after = (lazy: onScreenY(lazy, index), eager: onScreenY(eager, index))
        XCTAssertEqual(after.lazy - during.lazy, after.eager - during.eager, accuracy: 0.5,
                       "character \(index) moved on screen at the end of the resize by \(after.lazy - during.lazy) pt, before this rule by \(after.eager - during.eager) pt")
    }

    /// The cards parked during a live resize show again when it ends even when the reposition that follows cannot place them (the
    /// overlays return early while the analysis is stale: text changed during the drag), and everything is in place once the text is
    /// analysed again.
    func testCardsParkedDuringALiveResizeShowAgainWhenItEndsWithTheAnalysisStale() async throws {
        let h = harness(Self.mixedDocument(), backgroundLayout: false)
        await settle(h)
        func parked() -> Int {
            let c = h.coordinator
            let views: [NSView] = c.overlay.diagramViews + c.mathOverlay.cards + c.tableOverlay.grids + c.tocOverlay.cards
            return views.filter(\.isParked).count
        }
        h.textView.viewWillStartLiveResize()
        setWidth(h, 760)
        await pump(tracking: true)
        XCTAssertGreaterThan(parked(), 20)
        // The storage changes behind the analysis's back (as a reload or a debounced edit would leave it for a moment).
        h.storage.replaceCharacters(in: NSRange(location: h.storage.length, length: 0), with: "\nmore")
        XCTAssertNotEqual(h.coordinator.analysis.length, h.storage.length)
        h.textView.viewDidEndLiveResize()
        await pump(10)
        XCTAssertEqual(parked(), 0, "cards still out of sight after the resize ended")
        h.box.value = h.storage.string
        h.coordinator.reanalyze()
        await pump(10)
        XCTAssertEqual(parked(), 0)
        XCTAssertTrue(problems(h).isEmpty, problems(h).joined(separator: "\n"))
    }

    // MARK: Restyles during a resize

    /// A width that re-wraps the grids changes their room, and the restyle that reserves it writes only the lines whose room changed,
    /// each in its own edit. It used to write every card's line in one edit, which the storage reported as one range from the first
    /// card to the last: TextKit then threw away the glyphs and layout of nearly the whole document (0.8 s in a test window).
    func testAGridWhoseRoomChangesRestylesOnlyItsOwnLine() async throws {
        let h = harness(Self.mixedDocument())
        await settle(h)
        let edits = Recorded<[NSRange]>([])
        let store = h.storage
        let token = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: store, queue: nil) { _ in
            MainActor.assumeIsolated { edits.value.append(store.editedRange) }
        }
        setWidth(h, 640)
        await pump(10)
        NotificationCenter.default.removeObserver(token)
        XCTAssertFalse(edits.value.isEmpty, "narrowing the column re-wraps the grids, so their room changes")
        let longest = edits.value.map(\.length).max() ?? 0
        XCTAssertLessThan(longest, 1_000, "one edit covered \(longest) of \(store.length) characters: \(edits.value.prefix(5))")
        XCTAssertTrue(problems(h).isEmpty, problems(h).joined(separator: "\n"))
    }

    /// Scrolled to the middle, width steps that re-wrap the grids (so the room of the grids near the screen changes and is restyled)
    /// cost about what they cost with the rule off. An attribute edit made while the text past the reach was not laid out made the next
    /// width step generate the glyphs of most of the document again (a 1–4 s freeze at the turn of a drag in the app), until the rest
    /// is laid out right after such a restyle (`finishLayoutAfterLiveResizeEdit`).
    func testLiveStepsInTheMiddleThatRestyleCostNoMoreThanWithTheRuleOff() async throws {
        let text = Self.mixedDocument(sections: 80)
        func cost(eager: Bool) async -> Double {
            let h = harness(text, backgroundLayout: false)
            h.textView.placesNearCardsOnlyDuringLiveResize = !eager
            await settle(h)
            let clip = h.scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: ((h.textView.frame.height - clip.bounds.height) / 2).rounded()))
            h.scroll.reflectScrolledClipView(clip)
            await pump()
            h.textView.viewWillStartLiveResize()
            var total = 0.0
            for (i, width) in ([1060, 600, 1084, 1096, 600, 1084, 1096, 600, 1084, 1096] as [CGFloat]).enumerated() {
                let start = threadCPUSeconds()
                setWidth(h, width)
                await pump(4, tracking: true)
                if i > 0 { total += threadCPUSeconds() - start }
            }
            h.textView.viewDidEndLiveResize()
            await pump()
            return total
        }
        let eager = await cost(eager: true)
        let lazy = await cost(eager: false)
        let ratio = lazy / max(eager, 0.000_05)
        print(String(format: "TIMING: live steps that restyle, middle: rule on %.1f ms, rule off %.1f ms, ratio %.2f (limit %.1f)", lazy * 1000,
                     eager * 1000, ratio, Self.maxRestyleRatio))
        XCTAssertLessThan(ratio, Self.maxRestyleRatio, "live steps in the middle cost \(ratio)× what they cost with the rule off")
    }

    static let maxRestyleRatio = 0.6

    // MARK: Guard 3

    /// CPU time of live width steps (set the frame, run the reposition it schedules), median over `steps`.
    private func liveStepCost(_ h: EditorHarness, steps: Int = 16) async -> Double {
        h.textView.viewWillStartLiveResize()
        var costs: [Double] = []
        for i in 0..<steps {
            let width: CGFloat = 780 - CGFloat(i % 8 + 1) * 12      // (under 780 the 720 pt column narrows and the text wraps again)
            let start = threadCPUSeconds()          // (the main actor's jobs run on this thread, so the awaits stay on it)
            setWidth(h, width)
            await pump(3, tracking: true)
            if i > 1 { costs.append(threadCPUSeconds() - start) }
        }
        h.textView.viewDidEndLiveResize()
        await pump()
        return costs.sorted()[costs.count / 2]
    }

    /// A live width step at the top of the mixed document costs a small multiple of one on plain prose of the same length (it was about
    /// 40×: every step laid out the whole document from the cards' placement).
    func testALiveResizeStepWithCardsCostsAboutAsMuchAsOneOnPlainText() async throws {
        let text = Self.mixedDocument(sections: 80)       // (about 1,700 lines: the longer the document, the more a whole layout costs)
        XCTAssertLessThan(text.split(separator: "\n", omittingEmptySubsequences: false).count, 2_000)
        let mixed = harness(text, backgroundLayout: false)
        await settle(mixed)
        let plain = harness(Self.plainDocument(length: mixed.storage.length), backgroundLayout: false)
        await settle(plain)
        _ = await liveStepCost(plain, steps: 4)                   // (warm up)
        let plainCost = await liveStepCost(plain)
        let mixedCost = await liveStepCost(mixed)
        let ratio = mixedCost / max(plainCost, 0.000_05)
        print(String(format: "TIMING: live resize step, mixed %.2f ms, plain %.2f ms, ratio %.2f (limit %.1f)", mixedCost * 1000,
                     plainCost * 1000, ratio, Self.maxStepRatio))
        XCTAssertLessThan(ratio, Self.maxStepRatio, "a live resize step with cards costs \(ratio)× one on plain text")
    }

    static let maxStepRatio = 3.0
}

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

    // MARK: Below the column width, in the middle (2026-11-28-everyday-ops, E5a)

    /// The source lines in view (those the visible rect's glyphs belong to).
    private func visibleLines(_ h: EditorHarness) -> ClosedRange<Int> {
        let tv = h.textView, lm = tv.layoutManager!, origin = tv.textContainerOrigin
        let glyphs = lm.glyphRange(forBoundingRect: tv.visibleRect.offsetBy(dx: -origin.x, dy: -origin.y), in: tv.textContainer!)
        let chars = lm.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        let lines = h.coordinator.analysis.lines
        let first = lines.firstIndex { NSMaxRange($0.range) >= chars.location } ?? 0
        let last = lines.lastIndex { $0.range.location <= NSMaxRange(chars) } ?? first
        return first...max(first, last)
    }

    private func problems(_ h: EditorHarness, lines: ClosedRange<Int>) -> [String] {
        let c = h.coordinator, a = c.analysis
        return c.tableOverlay.layoutProblems(lines: lines) + c.overlay.layoutProblems(analysis: a, lines: lines)
            + c.mathOverlay.layoutProblems(analysis: a, lines: lines) + c.tocOverlay.layoutProblems(lines: lines)
    }

    private func scrollToMiddle(_ h: EditorHarness) {
        let clip = h.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: ((h.textView.frame.height - clip.bounds.height) / 2).rounded()))
        h.scroll.reflectScrolledClipView(clip)
    }

    /// A drag below the column width with the view in the middle of the document. Every step changes the column, so TextKit's
    /// layout starts again from the top. The repositioning of a step, alone (nothing is drawn between the width and the check),
    /// asks for layout only as far as the placement reach, unless it had to restyle a line whose room changed (then the rest is
    /// laid out at once, see `finishLayoutAfterLiveResizeEdit`: without that the next step costs forty times as much); no grid past
    /// the reach is measured or placed; every card in view is where the text says, and where an editor that is not in a live
    /// resize has it at that width. When the drag ends everything is as in an editor opened at the final width.
    func testADragBelowTheColumnInTheMiddleAsksForNothingPastTheReach() async throws {
        let text = Self.mixedDocument(sections: 80)
        let live = harness(text, backgroundLayout: false)
        await settle(live)
        let eager = harness(text, backgroundLayout: false)          // (the same steps outside a live resize: everything placed)
        await settle(eager)
        for h in [live, eager] { setWidth(h, 780); await pump(); scrollToMiddle(h); await pump() }
        let tv = live.textView, lm = tv.layoutManager!, c = live.coordinator, length = live.storage.length
        let startWidth = c.tableOverlay.grids.map(\.maxTableWidth)
        XCTAssertEqual(Set(startWidth), [720], "every grid is measured for the full column before the drag")
        var edits = 0
        let token = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: live.storage, queue: nil) { _ in
            MainActor.assumeIsolated { edits += 1 }
        }
        defer { NotificationCenter.default.removeObserver(token) }

        tv.viewWillStartLiveResize()
        var stepsWithinReach = 0, stepsThatRestyled = 0, placedDuring = 0
        let widths: [CGFloat] = [776, 772, 768, 764, 760, 756, 740, 716, 690, 660, 630, 600, 630, 660, 690, 716, 740, 756, 764, 772]
        for width in widths {
            setWidth(live, width)
            setWidth(eager, width)
            XCTAssertLessThan(lm.firstUnlaidCharacterIndex(), length / 4, "the width step at \(width) starts the layout again")
            let editsBefore = edits, fullBefore = tv.liveResizeFullLayouts, counts = c.tableOverlay.counts
            let csvBefore = c.overlay.tableLayoutsMeasured
            let widthBefore = c.tableOverlay.grids.map(\.maxTableWidth)
            // (Asking lays the text out that far, which is what the reposition does first. A restyle moves the text under the
            // view, and the reach with it, so a step is held to the further of the reach before it and after.)
            let reachBefore = try XCTUnwrap(tv.placementReach())
            // The reposition the width step scheduled, by hand: no draw, no other turn of the run loop in between.
            c.overlay.reposition(analysis: c.analysis)
            c.mathOverlay.reposition(analysis: c.analysis)
            c.tableOverlay.reposition()
            c.tocOverlay.reposition()
            let unlaid = lm.firstUnlaidCharacterIndex()
            let reachAfter = try XCTUnwrap(tv.placementReach())
            let reach = max(reachBefore, reachAfter), nearer = min(reachBefore, reachAfter)
            XCTAssertLessThan(reach, length * 3 / 4, "the reach at \(width) is a screen below the view, not the document's end")
            if edits == editsBefore {
                stepsWithinReach += 1
                XCTAssertEqual(tv.liveResizeFullLayouts, fullBefore, "no restyle at \(width), so no layout of the rest")
                // (TextKit lays out whole paragraphs, and a little more when it fills to a rect.)
                XCTAssertLessThanOrEqual(unlaid, reach + 2_000, "repositioning at \(width) laid out \(unlaid) of \(length) characters, the reach is \(reach)")
            } else {
                stepsThatRestyled += 1
                XCTAssertGreaterThan(tv.liveResizeFullLayouts, fullBefore, "a restyle during the drag at \(width) lays out the rest")
            }
            // Grids past the reach: not measured in this step (the width they had before it), and out of sight unless an earlier
            // step had them within its reach; the grids within it follow the column. No grid is measured twice.
            let blocks = c.tableOverlay.gridBlocks, lines = c.analysis.lines
            var within = 0
            for (k, grid) in c.tableOverlay.grids.enumerated() {
                let location = lines[blocks[k].lastLine].range.location
                if location > reach {
                    XCTAssertTrue(grid.isParked, "grid \(k) past the reach is out of sight at \(width)")
                    XCTAssertEqual(grid.maxTableWidth, widthBefore[k], "grid \(k) past the reach was measured at \(width)")
                } else {
                    within += 1
                    if location <= nearer {
                        XCTAssertFalse(grid.isParked, "grid \(k) within the reach at \(width)")
                        XCTAssertEqual(grid.maxTableWidth, width - 60, accuracy: 0.6, "grid \(k) within the reach follows the column at \(width)")
                    }
                }
            }
            XCTAssertGreaterThan(c.tableOverlay.grids.count - within, 20, "grids past the reach")
            let measured = c.tableOverlay.counts.asleepMeasures + c.tableOverlay.counts.awakeMeasures - counts.asleepMeasures - counts.awakeMeasures
            // (A grid that comes near the screen wakes and is measured again with its own cells.)
            let woken = c.tableOverlay.counts.wakes - counts.wakes
            XCTAssertLessThanOrEqual(measured, within + woken, "\(measured) grid measurements at \(width) for \(within) grids within the reach, \(woken) woken")
            XCTAssertLessThanOrEqual(c.overlay.tableLayoutsMeasured - csvBefore, c.analysis.dataTables.filter { $0.range.location <= reach }.count,
                                     "CSV cards measured at \(width)")
            // What is in view is consistent, and is where the editor outside a live resize has it.
            await pump(4, tracking: true)
            let inView = visibleLines(live)
            let found = problems(live, lines: inView)
            XCTAssertTrue(found.isEmpty, "at \(width), lines \(inView): " + found.joined(separator: "\n"))
            let near = tv.nearVisibleRect
            let want = cards(eager)
            for (key, card) in cards(live) where card.shows && card.frame.intersects(near) {
                guard let other = want[key] else { XCTFail("\(key) has no card outside the live resize"); continue }
                placedDuring += 1
                XCTAssertTrue(abs(card.frame.minY - other.frame.minY) <= 0.5 && abs(card.frame.minX - other.frame.minX) <= 0.5
                                && abs(card.frame.width - other.frame.width) <= 0.5 && abs(card.frame.height - other.frame.height) <= 0.5,
                              "at \(width): \(describe(key, card)), outside a live resize \(describe(key, other))")
            }
        }
        XCTAssertGreaterThan(stepsWithinReach, 3, "steps that restyle nothing")
        XCTAssertGreaterThan(stepsThatRestyled, 1, "steps that change a grid's room")
        XCTAssertGreaterThan(placedDuring, widths.count * 3, "cards near the screen compared at every step")

        tv.viewDidEndLiveResize()
        await pump(10)
        let after = cards(live)
        XCTAssertEqual(after.values.filter { !$0.shows }.count, 0, "every card shows after the drag")
        let fresh = harness(text, backgroundLayout: false)
        setWidth(fresh, 772)
        await settle(fresh)
        let expected = cards(fresh)
        XCTAssertEqual(Set(after.keys), Set(expected.keys))
        for (key, want) in expected {
            guard let got = after[key] else { continue }
            XCTAssertTrue(got.shows == want.shows && abs(got.frame.minY - want.frame.minY) <= 0.5 && abs(got.frame.minX - want.frame.minX) <= 0.5
                            && abs(got.frame.width - want.frame.width) <= 0.5 && abs(got.frame.height - want.frame.height) <= 0.5,
                          "after the drag: \(describe(key, got)), in an editor opened at that width \(describe(key, want))")
        }
        XCTAssertEqual(c.tableOverlay.grids.map(\.maxTableWidth), fresh.coordinator.tableOverlay.grids.map(\.maxTableWidth))
        XCTAssertEqual(c.tableOverlay.grids.map(\.totalHeight), fresh.coordinator.tableOverlay.grids.map(\.totalHeight))
        XCTAssertEqual(c.preview.heights, fresh.coordinator.preview.heights, "the room every card reserves")
        lm.ensureLayout(for: tv.textContainer!)
        fresh.textView.layoutManager!.ensureLayout(for: fresh.textView.textContainer!)
        XCTAssertEqual(lm.usedRect(for: tv.textContainer!).height, fresh.textView.layoutManager!.usedRect(for: fresh.textView.textContainer!).height,
                       accuracy: 0.5, "the text is as tall")
        XCTAssertTrue(problems(live).isEmpty, problems(live).joined(separator: "\n") + "\n" + live.geometryReport())
    }

    /// A width step draws nothing by itself: the frame is set, the view is marked, and the draw comes with the next commit (a turn
    /// of the run loop), once, however the reposition goes. So several draws in one frame of a real drag are several resize events
    /// each followed by its own commit (AppKit's and Core Animation's doing), not something the editor asks for.
    func testAWidthStepIsDrawnOnceByTheNextCommitNotByTheEditor() async throws {
        let h = harness(Self.mixedDocument(sections: 80), backgroundLayout: false)
        await settle(h)
        setWidth(h, 780); await pump(); scrollToMiddle(h); await pump()
        h.textView.viewWillStartLiveResize()
        for width in [776, 760, 740, 716, 740, 760] as [CGFloat] {
            let before = h.textView.drawCount
            setWidth(h, width)
            XCTAssertEqual(h.textView.drawCount, before, "setting the frame to \(width) drew the text")
            let c = h.coordinator
            c.overlay.reposition(analysis: c.analysis); c.mathOverlay.reposition(analysis: c.analysis)
            c.tableOverlay.reposition(); c.tocOverlay.reposition()
            XCTAssertEqual(h.textView.drawCount, before, "repositioning at \(width) drew the text")
            await pump(6, tracking: true)
            XCTAssertLessThanOrEqual(h.textView.drawCount - before, 2, "the step at \(width) was drawn \(h.textView.drawCount - before) times")
        }
        h.textView.viewDidEndLiveResize()
        await pump()
    }
}

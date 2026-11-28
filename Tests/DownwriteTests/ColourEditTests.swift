import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// An attribute edit that changes colours alone keeps the layout (2026-11-28-everyday-ops, E2b): `StyleDiff.apply` tells the layout
/// manager, which draws the text again and lays nothing out. Guarded here: the layout and the picture after a palette change are a
/// fresh editor's in that palette; a real edit right after one leaves a fresh editor's layout too; and a change of font, size or
/// line height is never taken for one. okooo5km(十里)
@MainActor
final class ColourEditTests: XCTestCase {
    private static let base = EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720)
    /// Window widths: wider than the column, and two that narrow it.
    private static let widths: [CGFloat] = [960, 700, 560]

    private func fixture(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// Tables, fenced code in several languages, formulas inline and in blocks, callouts, task lists and footnotes in one document.
    private func heavy() throws -> String {
        var parts: [String] = []
        for k in 0..<6 {
            parts.append("## Part \(k) with `code` and $x_\(k)^2$\n\nSome *words* and **more** with a [link](https://example.com), ==marked== text[^n\(k)] and :tada:.\n")
            parts.append("| name | value | note |\n| --- | :-: | --: |\n| a\(k) | `1` | $\\frac{1}{\(k + 2)}$ |\n| **b** | two | a longer cell that wraps when the column is narrow enough |\n")
            parts.append("```swift\nfunc f\(k)(_ x: Int) -> String {\n    // a comment → with an arrow\n    return \"value \\(x)\"\n}\n```\n")
            parts.append("$$\n\\sum_{i=0}^{\(k + 3)} i^2 = \\frac{n(n+1)(2n+1)}{6}\n$$\n")
            parts.append("> [!NOTE] Title \(k)\n> A callout with $e^{i\\pi}$ and `code`.\n")
            parts.append("- [ ] a task\n- [x] done, H~2~O and x^2^\n  1. nested\n\n```python\ndef g(x):\n    return x * \(k)  # comment\n```\n")
            parts.append("[^n\(k)]: The note \(k).\n")
        }
        return parts.joined(separator: "\n")
    }

    private func documents() throws -> [(name: String, text: String)] {
        var out = try ["Tests/Fixtures/callouts.md", "Tests/Fixtures/fold-demo.md", "Tests/Fixtures/export-demo.md", "README.md",
                       "Tests/Fixtures/highlight-demo.md", "Tests/Fixtures/math.md"].map { (name: $0, text: try fixture($0)) }
        out.append((name: "heavy", text: try heavy()))
        return out
    }

    private func harness(_ text: String, width: CGFloat = 960, dark: Bool = false, settings: EditorSettings = ColourEditTests.base) -> EditorHarness {
        let h = EditorHarness(text: text, dark: dark, size: NSSize(width: width, height: 700), settings: settings)
        closeWhenDone(h)
        h.pinColumnWidth()
        h.coordinator.tableOverlay.voiceOverOverride = false
        settle(h)
        return h
    }

    /// `DW_E2B_CONTROL`: the same tests with every edit handed to TextKit, to tell a difference the tests make from one E2b makes.
    override func setUp() {
        super.setUp()
        DWLayoutManager.keepsLayoutOnColourEdits = ProcessInfo.processInfo.environment["DW_E2B_CONTROL"] == nil
    }

    override func tearDown() {
        DWLayoutManager.keepsLayoutOnColourEdits = true
        super.tearDown()
    }

    private func settle(_ h: EditorHarness, turns: Int = 4) {
        for _ in 0..<turns {
            h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
            RunLoop.current.run(until: Date().addingTimeInterval(0.02))
        }
        h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
    }

    private func manager(_ h: EditorHarness) -> DWLayoutManager { h.textView.layoutManager as! DWLayoutManager }

    /// One line fragment: its rectangle, its used rectangle, its glyphs and where each of them is.
    private struct Line: Equatable, CustomStringConvertible {
        var rect: NSRect, used: NSRect, glyphs: NSRange, locations: [NSPoint]
        var description: String { "rect \(rect) used \(used) glyphs \(glyphs) first \(locations.first ?? .zero) last \(locations.last ?? .zero)" }
    }

    private func lines(_ h: EditorHarness) -> [Line] {
        let lm = manager(h)
        lm.ensureLayout(for: h.textView.textContainer!)
        var out: [Line] = []
        var g = 0
        let n = lm.numberOfGlyphs
        while g < n {
            var r = NSRange()
            let rect = lm.lineFragmentRect(forGlyphAt: g, effectiveRange: &r)
            let used = lm.lineFragmentUsedRect(forGlyphAt: g, effectiveRange: nil)
            out.append(Line(rect: rect, used: used, glyphs: r, locations: (r.location..<NSMaxRange(r)).map { lm.location(forGlyphAt: $0) }))
            g = max(g + 1, NSMaxRange(r))
        }
        // (No extra line fragment is an empty rectangle, whose origin says nothing. Its used rectangle is not compared: it starts at
        // the indent of the typing attributes the text view had when it was laid out, the caret's line's, and an editor that was
        // typed in and one opened with the text were at different carets then, with or without this change.)
        if !lm.extraLineFragmentRect.isEmpty {
            out.append(Line(rect: lm.extraLineFragmentRect, used: lm.extraLineFragmentRect, glyphs: NSRange(location: n, length: 0), locations: []))
        }
        return out
    }

    /// Equal to a thousandth of a point: a line laid out again alone and the same line in a whole pass sum their advances in
    /// another order (83.229609375 against 83.22960937500001).
    private func same(_ a: Line, _ b: Line) -> Bool {
        func eq(_ x: CGFloat, _ y: CGFloat) -> Bool { abs(x - y) <= 0.001 }
        func eq(_ x: NSRect, _ y: NSRect) -> Bool { eq(x.minX, y.minX) && eq(x.minY, y.minY) && eq(x.width, y.width) && eq(x.height, y.height) }
        return a.glyphs == b.glyphs && eq(a.rect, b.rect) && eq(a.used, b.used) && a.locations.count == b.locations.count
            && zip(a.locations, b.locations).allSatisfy { eq($0.x, $1.x) && eq($0.y, $1.y) }
    }

    private func difference(_ a: [Line], _ b: [Line]) -> String? {
        if let k = zip(a, b).enumerated().first(where: { !same($0.element.0, $0.element.1) })?.offset { return "line fragment \(k) of \(a.count)/\(b.count):\n  \(a[k])\n  \(b[k])" }
        return a.count == b.count ? nil : "\(a.count) line fragments against \(b.count)"
    }

    /// `h` has the attributes, the layout and (when `pixels`) the picture of `fresh`. Cards that are drawn later (a diagram, a web
    /// page) are given the time to arrive in both.
    private func assertSame(_ h: EditorHarness, _ fresh: EditorHarness, pixels: Bool = false, _ what: String, file: StaticString = #filePath, line: UInt = #line) async {
        _ = await waitUntil(timeout: 3) { self.settle(h, turns: 1); self.settle(fresh, turns: 1); return self.difference(self.lines(h), self.lines(fresh)) == nil }
        let a = NSAttributedString(attributedString: h.storage), b = NSAttributedString(attributedString: fresh.storage)
        XCTAssertTrue(a.isEqual(to: b), "\(what): attributes: \(IncrementalRestyleTests.firstDifference(a, b))", file: file, line: line)
        if let d = difference(lines(h), lines(fresh)) { XCTFail("\(what): layout: \(d)\n\(h.geometryReport())\n\(fresh.geometryReport())", file: file, line: line) }
        XCTAssertEqual(h.textView.frame, fresh.textView.frame, what, file: file, line: line)
        guard pixels else { return }
        var differing = -1
        _ = await waitUntil(timeout: 6) { differing = self.differingPixels(h, fresh); return differing == 0 }
        XCTAssertEqual(differing, 0, "\(what): pixels that differ from a fresh editor's", file: file, line: line)
    }

    /// The whole text views drawn, compared with each other (never with a palette value: an offscreen bitmap does not reproduce one).
    private func differingPixels(_ h: EditorHarness, _ fresh: EditorHarness) -> Int {
        func render(_ h: EditorHarness) -> NSBitmapImageRep {
            h.window.displayIfNeeded()
            h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
            let rep = h.textView.bitmapImageRepForCachingDisplay(in: h.textView.bounds)!
            h.textView.cacheDisplay(in: h.textView.bounds, to: rep)
            return rep
        }
        let a = render(h), b = render(fresh)
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh, a.bytesPerRow == b.bytesPerRow, let p = a.bitmapData, let q = b.bitmapData else { return Int.max }
        let bytes = a.bitmapFormat == b.bitmapFormat ? a.bitsPerPixel / 8 : 0
        guard bytes > 0 else { return Int.max }
        var count = 0
        for y in 0..<a.pixelsHigh {
            let row = y * a.bytesPerRow
            if memcmp(p + row, q + row, a.pixelsWide * bytes) == 0 { continue }
            for x in 0..<a.pixelsWide where memcmp(p + row + x * bytes, q + row + x * bytes, bytes) != 0 { count += 1 }
        }
        return count
    }

    private func settings(_ change: (inout EditorSettings) -> Void) -> EditorSettings { var s = Self.base; change(&s); return s }

    // MARK: Criterion 1: a palette change leaves a fresh editor's layout and picture

    func testAnAppearanceChangeKeepsTheLayoutAndIsAFreshEditorsInEveryDocumentAndWidth() async throws {
        for (name, text) in try documents() {
            for width in Self.widths {
                let h = harness(text, width: width)
                let before = lines(h), frame = h.textView.frame
                let edits = manager(h).colourOnlyEdits
                h.window.appearance = NSAppearance(named: .darkAqua)
                h.coordinator.appearanceDidChange()
                let what = "\(name) at \(Int(width)) pt, light → dark"
                // Read before anything asks for layout: nothing was thrown away, and it went through the colour-only path.
                XCTAssertEqual(manager(h).firstUnlaidCharacterIndex(), h.storage.length, "\(what): the layout is kept")
                XCTAssertGreaterThan(manager(h).colourOnlyEdits, edits, "\(what): the edit was one of colour alone")
                let fresh = harness(text, width: width, dark: true)
                await assertSame(h, fresh, pixels: true, what)
                XCTAssertNil(difference(before, lines(h)), "\(what): the layout is the one before the change")
                XCTAssertEqual(h.textView.frame, frame, what)
                // And back, against the first picture's editor made new.
                h.window.appearance = NSAppearance(named: .aqua)
                h.coordinator.appearanceDidChange()
                XCTAssertEqual(manager(h).firstUnlaidCharacterIndex(), h.storage.length, "\(what), back: the layout is kept")
                await assertSame(h, harness(text, width: width), pixels: width == 960, "\(what) and back")
            }
        }
    }

    func testAThemeWithinTheAppearanceKeepsTheLayoutAndIsAFreshEditors() async throws {
        for (name, text) in try documents() {
            let h = harness(text)
            let edits = manager(h).colourOnlyEdits
            let latte = settings { $0.lightTheme = "catppuccin-latte" }
            h.coordinator.update(text: h.textView.string, settings: latte)
            XCTAssertEqual(manager(h).firstUnlaidCharacterIndex(), h.storage.length, "\(name): the layout is kept")
            XCTAssertGreaterThan(manager(h).colourOnlyEdits, edits, "\(name): the edit was one of colour alone")
            await assertSame(h, harness(text, settings: latte), pixels: true, "\(name), Downwrite → Latte")
        }
    }

    // MARK: Criterion 2: a real edit right after a colour-only edit

    func testTypingAPasteAndAnUndoRightAfterAPaletteChangeLeaveAFreshEditorsLayout() async throws {
        for (name, text) in try documents() {
            for width in [Self.widths[0], Self.widths[2]] {
                let h = harness(text, width: width)
                h.window.makeFirstResponder(h.textView)
                let middle = (text as NSString).lineRange(for: NSRange(location: (text as NSString).length / 2, length: 0)).location
                func fresh() -> EditorHarness {
                    let f = harness(h.textView.string, width: width, dark: h.window.appearance?.name == .darkAqua)
                    f.textView.setSelectedRange(h.textView.selectedRange())
                    settle(f)
                    return f
                }
                func flip() {
                    let dark = h.window.appearance?.name == .darkAqua
                    let edits = manager(h).colourOnlyEdits
                    h.window.appearance = NSAppearance(named: dark ? .aqua : .darkAqua)
                    h.coordinator.appearanceDidChange()
                    XCTAssertGreaterThan(manager(h).colourOnlyEdits, edits, "\(name): the edit was one of colour alone")
                }
                let what = "\(name) at \(Int(width)) pt"
                // A character typed with nothing between the colour edit and the key (no layout asked for, no draw).
                h.textView.setSelectedRange(NSRange(location: middle, length: 0))
                settle(h)
                flip()
                h.textView.insertText("q", replacementRange: NSRange(location: NSNotFound, length: 0))
                await assertSame(h, fresh(), "\(what): a character typed after the change")
                // Several lines put in as a paste does, at the start of a line.
                flip()
                h.textView.insertText("pasted one\n\n| a | b |\n| - | - |\n| 1 | 2 |\n\n`code` and $x^2$\n", replacementRange: NSRange(location: NSNotFound, length: 0))
                await assertSame(h, fresh(), "\(what): lines pasted after the change")
                // Undo of that paste, and of the character.
                flip()
                h.textView.undoManager?.undo()
                await assertSame(h, fresh(), "\(what): an undo after the change")
                flip()
                h.textView.undoManager?.undo()
                await assertSame(h, fresh(), "\(what): a second undo after the change")
                // A caret move (markers shown and hidden: a real attribute edit) and a delete.
                flip()
                h.textView.setSelectedRange(NSRange(location: min(middle + 40, h.storage.length), length: 0))
                h.textView.deleteBackward(nil)
                await assertSame(h, fresh(), "\(what): a delete after the change")
            }
        }
    }

    // MARK: Criterion 5: what is not a change of colour alone

    func testAFontSizeLineHeightOrFontChangeIsNeverTakenForAColourChange() async throws {
        let changes: [(String, EditorSettings)] = [
            ("size", settings { $0.size = 19 }),
            ("line height", settings { $0.lineHeight = 1.7 }),
            ("font", settings { $0.font = .charter }),
            ("size with a theme", settings { $0.size = 15; $0.lightTheme = "radix-light" }),
            ("column width", settings { $0.width = 600 }),
        ]
        for (name, text) in try documents() where name.hasSuffix("export-demo.md") || name == "heavy" || name.hasSuffix("math.md") {
            for (label, changed) in changes {
                let h = harness(text)
                let before = lines(h)
                h.coordinator.update(text: h.textView.string, settings: changed)
                let fresh = harness(text, settings: changed)
                await assertSame(h, fresh, "\(name): \(label)")
                XCTAssertNotNil(difference(before, lines(h)), "\(name): \(label) moved something")
            }
        }
    }

    /// Fonts changed by a restyle with no setting changed and no character edit on the lines themselves: the source view (every
    /// line in one monospaced font) and an opening fence put in above the text (everything under it becomes code). Only the
    /// classification stands between these edits and a kept layout: a settings change is also laid out again for its own reasons
    /// (the test above passes whatever is classified), and so is the line a key was typed on.
    func testTheSourceViewAndAFenceOpenedAboveAreNeverTakenForAColourChange() async throws {
        for (name, text) in try documents() where name.hasSuffix("export-demo.md") || name == "heavy" || name.hasSuffix("callouts.md") {
            for width in [Self.widths[0], Self.widths[2]] {
                let what = "\(name) at \(Int(width)) pt"
                let h = harness(text, width: width)
                var before = lines(h), edits = manager(h).colourOnlyEdits
                h.coordinator.setSourceMode(true)
                let source = EditorHarness(text: text, size: NSSize(width: width, height: 700), settings: Self.base, sourceMode: true)
                closeWhenDone(source)
                source.pinColumnWidth()
                settle(source)
                await assertSame(h, source, "\(what): the source view")
                XCTAssertEqual(manager(h).colourOnlyEdits, edits, "\(what): the source view is not a colour edit")
                XCTAssertNotNil(difference(before, lines(h)), "\(what): the source view moved something")
                h.coordinator.setSourceMode(false)
                await assertSame(h, harness(text, width: width), "\(what): back from the source view")

                before = lines(h); edits = manager(h).colourOnlyEdits
                h.window.makeFirstResponder(h.textView)
                h.textView.setSelectedRange(NSRange(location: 0, length: 0))
                settle(h)
                h.textView.insertText("~~~~~\n", replacementRange: NSRange(location: 0, length: 0))
                let fenced = harness(h.textView.string, width: width)
                fenced.textView.setSelectedRange(h.textView.selectedRange())
                settle(fenced)
                await assertSame(h, fenced, "\(what): a fence opened above everything")
                XCTAssertNotNil(difference(before, lines(h)), "\(what): the fence moved something")
            }
        }
    }

    /// `ColourOnly` itself: what it lets through and what it does not.
    func testWhatCountsAsAColourDifference() {
        let font = NSFont.systemFont(ofSize: 15), p = NSMutableParagraphStyle()
        let a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.black, .paragraphStyle: p, .kern: 2.0,
                                                .dwBlockBackground: NSColor.white, .dwQuoteDepth: 1,
                                                .dwCheckbox: CheckboxMark(checked: true, side: 12, centerAboveBaseline: 4, accent: .red, outline: .gray, tick: .white)]
        func differ(_ change: (inout [NSAttributedString.Key: Any]) -> Void) -> Bool {
            var b = a
            change(&b)
            return ColourOnly.differ(a as NSDictionary, b as NSDictionary) && ColourOnly.differ(b as NSDictionary, a as NSDictionary)
        }
        XCTAssertTrue(differ { _ in })
        XCTAssertTrue(differ { $0[.foregroundColor] = NSColor.white })
        XCTAssertTrue(differ { $0[.dwBlockBackground] = NSColor.black })
        XCTAssertTrue(differ { $0[.dwCheckbox] = CheckboxMark(checked: true, side: 12, centerAboveBaseline: 4, accent: .blue, outline: .white, tick: .black) })
        XCTAssertTrue(differ { $0[.foregroundColor] = NSColor.white; $0[.dwBlockBackground] = NSColor.black })
        XCTAssertFalse(differ { $0[.font] = NSFont.systemFont(ofSize: 16) })
        XCTAssertFalse(differ { $0[.font] = NSFont.boldSystemFont(ofSize: 15) })
        XCTAssertFalse(differ { $0[.kern] = 3.0 })
        XCTAssertFalse(differ { let q = NSMutableParagraphStyle(); q.headIndent = 4; $0[.paragraphStyle] = q })
        XCTAssertFalse(differ { $0[.dwQuoteDepth] = 2 })
        XCTAssertFalse(differ { $0[.dwCheckbox] = CheckboxMark(checked: true, side: 13, centerAboveBaseline: 4, accent: .red, outline: .gray, tick: .white) })
        XCTAssertFalse(differ { $0[.dwCheckbox] = CheckboxMark(checked: false, side: 12, centerAboveBaseline: 4, accent: .red, outline: .gray, tick: .white) })
        XCTAssertFalse(differ { $0[.baselineOffset] = 2.0 })
        XCTAssertFalse(differ { $0[.kern] = nil })
        XCTAssertFalse(differ { $0[.foregroundColor] = nil })
        XCTAssertFalse(differ { $0[.foregroundColor] = NSColor.white; $0[.font] = NSFont.systemFont(ofSize: 16) })
        XCTAssertFalse(differ { $0[.attachment] = NSTextAttachment() })
    }

    /// A storage edit of both kinds in one diff is not a colour edit, and one that changes characters never is.
    func testADiffWithOneGeometryChangeAmongColourChangesIsHandedToTextKit() {
        let h = harness("one two three\n\nfour five six\n\nseven eight nine\n")
        let lm = manager(h)
        let styled = NSMutableAttributedString(attributedString: h.storage)
        styled.addAttribute(.foregroundColor, value: NSColor.red, range: NSRange(location: 0, length: 3))
        let edits = lm.colourOnlyEdits
        // (Asked of the layer: a layer-backed view's own `needsDisplay` reads false whatever was asked of it.)
        h.textView.displayIfNeeded()
        XCTAssertEqual(h.textView.layer?.needsDisplay(), false, "precondition: nothing waits to be drawn")
        StyleDiff.apply(styled, to: h.storage)
        XCTAssertEqual(lm.colourOnlyEdits, edits + 1)
        XCTAssertEqual(h.textView.layer?.needsDisplay(), true, "the text is drawn again in its new colours")
        XCTAssertEqual(lm.firstUnlaidCharacterIndex(), h.storage.length)
        XCTAssertFalse(lm.editChangesColoursOnly, "the flag does not outlive the edit")
        styled.addAttribute(.foregroundColor, value: NSColor.blue, range: NSRange(location: 0, length: 3))
        styled.addAttribute(.font, value: NSFont.systemFont(ofSize: 30), range: NSRange(location: 20, length: 4))
        StyleDiff.apply(styled, to: h.storage)
        XCTAssertEqual(lm.colourOnlyEdits, edits + 1, "a font among the colours")
        XCTAssertLessThan(lm.firstUnlaidCharacterIndex(), h.storage.length)
    }
}

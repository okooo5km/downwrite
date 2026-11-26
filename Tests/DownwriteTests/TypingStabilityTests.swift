import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// DW-024: typing never moves the text on screen except to keep the caret in view. The restyle after every edit used to write the
/// attributes of the whole document, which threw its layout away; with non-contiguous layout the text view's height then fell back to an
/// estimate and the clip view clamped its scroll position to it, and layout grew both back inside the same keystroke — a flash about a line
/// lower near the end of a long document. These tests watch the scroll position and the height *during* each key (the notifications are
/// synchronous), not only where they settle, and the ranges the text storage reports as edited, which does not depend on the scroller.
/// The stillness tests guard the editor's contiguous layout (with the whole-document write put back they still pass: the plan's M1); the
/// edited-range test and the no-op restyle test are what guard the diff.
@MainActor
final class TypingStabilityTests: XCTestCase {
    /// Points a value may wander outside the interval between where it started and where it settled.
    private let tolerance: CGFloat = 0.5

    /// A long document of headings, lists, a task, quotes, a callout, an emoji shortcode, a definition list and a code fence (no table, diagram or image card: those load web
    /// content), ending in a plain paragraph to type at.
    private var mixedDocument: String {
        let section = { (i: Int) in
            """
            ## Section \(i)

            Some text with **bold**, *italic*, :tada: and `code` in it, long enough to wrap across the column at least once or twice here.

            - item one
            - item two
            - [ ] a task

            > a quote line

            Term \(i)
            : its definition

            > [!NOTE] A title
            > The callout's body.

            ```swift
            let x = \(i)
            ```

            \(i % 30 == 0 ? "```csv\nname,value\nrow \(i),\"a, b\"\n```\n" : "")
            """
        }
        return (0..<60).map(section).joined(separator: "\n") + "\nThe last paragraph of the document"
    }

    private func harness(_ text: String, source: Bool = false) -> EditorHarness {
        let h = EditorHarness(text: text)
        if source { h.coordinator.setSourceMode(true) }
        h.placeCaret(at: h.storage.length)
        return h
    }

    /// Types each key and checks that neither the scroll position nor the text view's height left the interval between its values before
    /// and after the key.
    private func assertStill(_ h: EditorHarness, keys: [String], viaKeyEvent: Bool, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        for key in keys {
            var edits: [NSRange] = []
            let g = h.recordGeometry { edits = h.recordEdits { h.type(key, viaKeyEvent: viaKeyEvent) } }
            let tail = String(h.textView.string.suffix(30)).debugDescription
            let what = "\(label), \(key == " " ? "Space" : key) via \(viaKeyEvent ? "keyDown" : "insertText"): \(g); edits \(edits); text ends \(tail)\n\(h.geometryReport())"
            XCTAssertLessThanOrEqual(g.clip, tolerance, "the scroll position moved and came back: " + what, file: file, line: line)
            XCTAssertLessThanOrEqual(g.height, tolerance, "the text view's height moved and came back: " + what, file: file, line: line)
        }
    }

    private let keys = ["a", " ", " ", "b", " "]

    // MARK: Stillness

    func testTypingAtTheEndOfALongDocumentNeverMovesTheView() {
        for viaKeyEvent in [false, true] {
            let h = harness(longPlainDocument())
            XCTAssertGreaterThan(h.textView.frame.height, h.scroll.contentView.bounds.height * 4, "precondition: the document is far taller than the window")
            assertStill(h, keys: keys, viaKeyEvent: viaKeyEvent, "formatted editor, at the end")
        }
    }

    func testTheSourceViewDoesNotMoveEither() {
        for viaKeyEvent in [false, true] {
            let h = harness(longPlainDocument(), source: true)
            XCTAssertTrue(h.coordinator.sourceMode)
            assertStill(h, keys: keys, viaKeyEvent: viaKeyEvent, "source view, at the end")
        }
    }

    func testTypingInTheMiddleOfALongDocumentDoesNotMoveTheView() {
        let h = EditorHarness(text: longPlainDocument())
        h.placeCaret(at: 2_000)
        h.type("a")                                   // (the first key may settle the height estimate around the caret once)
        for key in [" ", "b", " ", " "] {
            let g = h.recordGeometry { h.type(key) }
            let what = "\(key == " " ? "Space" : key): \(g)\n\(h.geometryReport())"
            XCTAssertLessThanOrEqual(abs((g.clipTrace.last ?? 0) - (g.clipTrace.first ?? 0)), tolerance, "the view scrolled: " + what)
            XCTAssertLessThanOrEqual(g.clip, tolerance, what)
            XCTAssertLessThanOrEqual(abs((g.heightTrace.last ?? 0) - (g.heightTrace.first ?? 0)), tolerance, "the height changed: " + what)
            XCTAssertLessThanOrEqual(g.height, tolerance, what)
        }
    }

    func testAMixedMarkdownDocumentDoesNotMoveEither() {
        let h = harness(mixedDocument)
        XCTAssertFalse(h.coordinator.analysis.callouts.isEmpty, "precondition: the document has callouts")
        XCTAssertEqual(h.coordinator.analysis.dataTables.count, 2, "precondition: the document has CSV fences")
        assertStill(h, keys: keys, viaKeyEvent: false, "mixed Markdown, at the end")
    }

    /// The 180 KB document of `StylerTests.testLargeDocumentStylesQuickly`: headings and paragraphs with inline Markdown, ending in an
    /// empty line.
    func testALongMarkdownDocumentDoesNotMoveEither() {
        var s = ""
        for i in 0..<2000 { s += "## Heading \(i)\n\nA paragraph with **bold**, *italic*, `code` and a [link](https://x.y/\(i)).\n\n" }
        let h = harness(s)
        assertStill(h, keys: keys, viaKeyEvent: false, "long Markdown, at the end")
    }

    // MARK: What a keystroke writes

    /// Independent of the scroller, layout estimates and timing, so CI can always rely on it: a key at the end of the document edits
    /// nothing outside the paragraph it was typed in.
    func testAKeystrokeEditsOnlyItsOwnLine() {
        for source in [false, true] {
            let h = harness(longPlainDocument(), source: source)
            for key in ["a", " ", " "] {
                let edits = h.recordEdits { h.type(key) }
                let text = h.textView.string as NSString
                let paragraph = text.paragraphRange(for: NSRange(location: text.length - 1, length: 0))
                XCTAssertFalse(edits.isEmpty, "precondition: the key is reported")
                for edit in edits {
                    XCTAssertTrue(edit.location >= paragraph.location && NSMaxRange(edit) <= NSMaxRange(paragraph),
                                  "\(source ? "source view" : "formatted editor"), \(key == " " ? "Space" : key): edited \(edit) outside the last paragraph \(paragraph); all edits \(edits)")
                }
            }
        }
    }

    // MARK: The restyle writes only what changed, and ends where a full style would

    private let everyMark = """
    # Top

    Intro with **bold**, ==marked==, `code`, :rocket: and a [link](https://example.com), with a note[^1].

    [^1]: The note.

    - bullet one
    - [ ] a task
    - [x] a done task

    > a quote
    > > nested

    Term
    : definition

    > [!TIP] Callout title
    > callout body

    ---

    ```swift
    let x = 1
    ```

    ```csv
    a,b
    1,2
    ```

    ## Folded section

    hidden body line

    ## Last

    caret here
    """

    /// The attribute keys a document with every kind of mark must carry, so that the no-op test cannot pass on a plain document.
    private let everyKey: [NSAttributedString.Key] = [.dwBullet, .dwCheckbox, .dwCallout, .dwCalloutBar, .dwFootnote, .dwFold, .dwFoldChip, .dwEmoji, .dwPill, .dwRule,
                                                      .dwQuoteDepth, .dwQuoteBarColor, .dwBlockBackground, .kern, .strikethroughStyle, .underlineStyle]

    func testRestylingAnUnchangedDocumentWritesNothing() throws {
        let h = EditorHarness(text: everyMark)
        h.placeCaret(at: h.index(of: "caret here"))
        let anchor = h.index(of: "## Folded section")
        let region = try XCTUnwrap(h.coordinator.analysis.foldRegions.first { $0.anchor == anchor }, "precondition: the section is foldable")
        h.coordinator.toggleFold(headerLine: region.headerLines.lowerBound)
        var present = Set<String>()
        var hiddenMarkers = 0
        h.storage.enumerateAttributes(in: NSRange(location: 0, length: h.storage.length), options: []) { attrs, range, _ in
            for key in attrs.keys { present.insert(key.rawValue) }
            if let f = attrs[.font] as? NSFont, f.pointSize < 1 { hiddenMarkers += range.length }
        }
        for key in everyKey { XCTAssertTrue(present.contains(key.rawValue), "precondition: the document carries \(key.rawValue)") }
        XCTAssertGreaterThan(hiddenMarkers, 0, "precondition: some markers are hidden")

        let edits = h.recordEdits { h.coordinator.restyleAll() }
        XCTAssertEqual(edits, [], "restyling a document whose look has not changed writes nothing")
        h.coordinator.setSourceMode(true)
        XCTAssertEqual(h.recordEdits { h.coordinator.restyleAll() }, [], "nor in the source view")

        // Highlighted code (spec R9): the token colours are cached objects that compare by value, so they are not rewritten either,
        // after typing in a block and moving the caret out of it too.
        let code = EditorHarness(text: try fixture("Tests/Fixtures/highlight-demo.md"))
        code.placeCaret(at: code.index(of: "count = 42") + 5)
        XCTAssertNotEqual(code.color(at: code.index(of: "42")), code.coordinator.styler.palette.codeText.nsColor, "precondition: code is coloured")
        XCTAssertEqual(code.recordEdits { code.coordinator.restyleAll() }, [], "highlighted code, caret in a block")
        code.type("x")
        code.placeCaret(at: code.storage.length)
        XCTAssertEqual(code.recordEdits { code.coordinator.restyleAll() }, [], "highlighted code, after typing in a block")
    }

    /// E4: typing a shortcode shows its text while the caret is on it, and moving the caret away turns it into an emoji by restyling that
    /// one line, nothing else.
    func testTypingAShortcodeThenLeavingItRestylesOnlyItsLine() {
        let h = harness(longPlainDocument(paragraphs: 40))
        closeWhenDone(h)
        h.type(" :tada")
        let at = h.storage.length - ":tada".utf16.count
        XCTAssertTrue(h.coordinator.analysis.emoji.isEmpty, "precondition: no closing colon yet")
        h.type(":")
        XCTAssertEqual(h.coordinator.analysis.emoji.map(\.range), [NSRange(location: at, length: 6)], "the closing colon makes it a shortcode")
        XCTAssertNil(h.attrs(at: at)[.dwEmoji], "the caret touches it, so its text shows")
        let text = h.textView.string as NSString
        let paragraph = text.paragraphRange(for: NSRange(location: at, length: 0))
        let edits = h.recordEdits { h.select(paragraph.location - 2) }
        XCTAssertNotNil(h.attrs(at: at)[.dwEmoji], "the caret left: the emoji shows")
        XCTAssertFalse(edits.isEmpty, "precondition: the move is reported")
        for edit in edits {
            XCTAssertTrue(edit.location >= paragraph.location && NSMaxRange(edit) <= NSMaxRange(paragraph),
                          "moving the caret away edited \(edit) outside the shortcode's line \(paragraph); all edits \(edits)")
        }
    }

    /// The first position where two attributed strings differ, with both sides' attributes, for a failure message.
    private func firstDifference(_ a: NSAttributedString, _ b: NSAttributedString) -> String {
        guard a.string == b.string else { return "the texts differ" }
        for i in 0..<a.length where !(a.attributes(at: i, effectiveRange: nil) as NSDictionary).isEqual(to: b.attributes(at: i, effectiveRange: nil)) {
            return "first difference at \(i) (\((a.string as NSString).substring(with: NSRange(location: i, length: 1)).debugDescription)):\n"
                + "editor \(a.attributes(at: i, effectiveRange: nil))\nfresh \(b.attributes(at: i, effectiveRange: nil))"
        }
        return "no difference"
    }

    private func fixture(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    /// After each kind of change, the editor's storage is attribute-for-attribute what a freshly opened editor with the same text, caret
    /// and appearance shows. The appearance switch changes the colour of every run, so a diff that skipped or misplaced a run would show.
    func testRestyleMatchesAFreshStyle() throws {
        enum Change: String, CaseIterable { case nothing, typedLetter, backspace, undo, darkAppearance, typedInCode, backspaceInCode, undoInCode }
        let demo = "Tests/Fixtures/highlight-demo.md"
        let inCode: Set<Change> = [.typedInCode, .backspaceInCode, .undoInCode]
        for path in ["Tests/Fixtures/callouts.md", "Tests/Fixtures/fold-demo.md", "Tests/Fixtures/export-demo.md", "README.md", demo] {
            let text = try fixture(path)
            for change in Change.allCases where !inCode.contains(change) || path == demo {
                let h = EditorHarness(text: text)
                h.pinColumnWidth()
                // In code: inside an identifier of the first Swift block, then the caret moves out to the end (R9).
                h.placeCaret(at: inCode.contains(change) ? h.index(of: "count = 42") + 3 : h.storage.length)
                var dark = false
                switch change {
                case .nothing: break
                case .typedLetter, .typedInCode: h.type("x")
                case .backspace, .backspaceInCode: h.textView.deleteBackward(nil)
                case .undo, .undoInCode:
                    h.type("x")
                    h.textView.breakUndoCoalescing()
                    h.textView.undoManager?.undo()
                    XCTAssertEqual(h.textView.string, text, "\(path): undo restores the text")
                case .darkAppearance:
                    h.window.appearance = NSAppearance(named: .darkAqua)
                    h.coordinator.appearanceDidChange()
                    dark = true
                }
                if inCode.contains(change) { h.placeCaret(at: h.storage.length) }
                assertMatchesAFreshStyle(h, dark: dark, "\(path), \(change.rawValue)")
            }
        }
    }

    /// `h`'s storage is attribute-for-attribute what a freshly opened editor with the same text, caret and appearance shows, given the
    /// same reserved heights. The heights are the cards' state, not the styler's: a card keeps its old picture's room while its new
    /// picture is drawn, and a picture already in `DiagramRenderer`'s cache (shared by every editor) is shown at once, so two editors
    /// with the same text can hold different rooms at the same moment (a light picture kept through a switch to dark against the dark
    /// placeholder). What must agree is the editor's storage with its own overlay, and the restyle with a full style of the same inputs.
    private func assertMatchesAFreshStyle(_ h: EditorHarness, dark: Bool, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(h.coordinator.preview.heights, h.coordinator.combinedHeights(), "\(label): the styled heights are the overlay's", file: file, line: line)
        let fresh = EditorHarness(text: h.textView.string, dark: dark)
        fresh.pinColumnWidth()
        let sel = h.textView.selectedRange()
        fresh.select(sel.location, sel.length)
        fresh.coordinator.preview.heights = h.coordinator.preview.heights
        fresh.coordinator.restyleAll()
        let editor = NSAttributedString(attributedString: h.storage), reference = NSAttributedString(attributedString: fresh.storage)
        XCTAssertTrue(editor.isEqual(to: reference), "\(label): \(firstDifference(editor, reference))", file: file, line: line)
    }

    /// The order dependence `testRestyleMatchesAFreshStyle` had in a full run: an earlier test (the export draws in the light theme) left
    /// the fixtures' diagrams in the shared cache in light only, so the editor showed them at once, kept their room through the switch to
    /// dark while the dark pictures were drawn, and the fresh dark editor held the 72 pt placeholder. On purpose here, whatever ran before.
    func testRestyleMatchesAFreshStyleWithTheLightPicturesCached() async throws {
        let renderer = DiagramRenderer.shared
        renderer.clearCache()
        addTeardownBlock { MainActor.assumeIsolated { DiagramRenderer.shared.clearCache() } }
        let light = Palette.palette(for: .light).diagramTheme()
        for path in ["Tests/Fixtures/export-demo.md", "Tests/Fixtures/highlight-demo.md"] {
            let text = try fixture(path)
            let blocks = MarkdownAnalyzer.analyze(text).previewBlocks.compactMap { b -> (line: Int, source: String)? in
                if case .mermaid(let source) = b.kind { return (b.firstLine, source) } else { return nil }
            }
            XCTAssertFalse(blocks.isEmpty, "\(path) has diagrams")
            for b in blocks { _ = await renderer.render(source: b.source, theme: light) }
            let h = EditorHarness(text: text)
            h.pinColumnWidth()
            h.placeCaret(at: h.storage.length)
            let drawn = blocks.filter { (h.coordinator.overlay.reservedHeights[$0.line] ?? 72) != 72 }
            XCTAssertFalse(drawn.isEmpty, "\(path): the light pictures come from the cache at once")
            h.window.appearance = NSAppearance(named: .darkAqua)
            h.coordinator.appearanceDidChange()
            XCTAssertTrue(drawn.allSatisfy { (h.coordinator.overlay.reservedHeights[$0.line] ?? 72) != 72 },
                          "\(path): the light pictures' room is kept while the dark ones are drawn")
            assertMatchesAFreshStyle(h, dark: true, "\(path), light cached")
        }
    }

    // MARK: What must not change (characterisation)

    func testTheCaretStaysInViewWhileTypingNewLinesAtTheEnd() {
        let h = harness(longPlainDocument(paragraphs: 120))
        for i in 0..<40 {
            h.textView.insertNewline(nil)
            h.type("line \(i)")
            let caret = h.caretRect(), visible = h.textView.visibleRect
            XCTAssertTrue(caret.midY >= visible.minY && caret.midY <= visible.maxY, "line \(i): caret \(caret) is outside the visible \(visible)")
        }
    }

    func testUndoAfterTypingRestoresTextAndLook() throws {
        let original = "# Title\n\nSome **bold** and `code`.\n\n- [ ] a task\n\nlast line"
        let h = harness(original)
        let um = try XCTUnwrap(h.textView.undoManager)
        h.type("abc")
        h.textView.insertNewline(nil)
        h.type("# new heading")
        XCTAssertNotEqual(h.textView.string, original)
        h.textView.breakUndoCoalescing()
        while um.canUndo, h.textView.string != original { um.undo() }
        XCTAssertEqual(h.textView.string, original)
        XCTAssertEqual(h.box.value, original, "the binding follows the undo")
        let fresh = EditorHarness(text: original)
        fresh.select(h.textView.selectedRange().location, h.textView.selectedRange().length)
        XCTAssertTrue(NSAttributedString(attributedString: fresh.storage).isEqual(to: h.storage), "after undo the document looks as if it had just been opened")
    }

    func testMarkedTextIsLeftAloneUntilItIsCommitted() {
        let h = harness(longPlainDocument(paragraphs: 40))
        let end = h.storage.length
        h.textView.setMarkedText("ni", selectedRange: NSRange(location: 2, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(h.textView.hasMarkedText())
        XCTAssertEqual(h.textView.string.utf16.count, end + 2)
        XCTAssertEqual(h.coordinator.analysis.length, end, "no analysis (or restyle) while text is marked")
        h.textView.insertText("你", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertFalse(h.textView.hasMarkedText())
        XCTAssertTrue(h.textView.string.hasSuffix("你") && !h.textView.string.hasSuffix("ni你"), "the committed text replaces the marked text")
        XCTAssertEqual(h.coordinator.analysis.length, h.storage.length, "analysed again once committed")
        XCTAssertEqual(h.textView.markedRange().length, 0)
        XCTAssertEqual(h.box.value, h.textView.string)
    }
}

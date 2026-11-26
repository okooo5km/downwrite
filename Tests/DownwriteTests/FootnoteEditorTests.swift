import XCTest
import AppKit
@testable import Downwrite
import DownwriteCore

/// Footnotes in a real editor (spec R7 to R12): what a hidden and a revealed reference and label token look like, that the line keeps
/// its height, the definition colour, the source view and folds, and typing next to a reference.
@MainActor
final class FootnoteEditorTests: XCTestCase {
    static let doc = """
    Intro with a note[^n] and more[^b] text.

    Again[^N] and none[^nope].

    [^b]: Second *note*
        continued line

    [^n]: First note.

    [^u]: unused body

    end
    """

    private func lm(_ h: EditorHarness) -> DWLayoutManager { h.textView.layoutManager as! DWLayoutManager }

    private func ready(_ text: String = FootnoteEditorTests.doc) -> EditorHarness {
        let h = EditorHarness(text: text, size: NSSize(width: 900, height: 760))
        let window = h.window
        addTeardownBlock { @MainActor in window.isReleasedWhenClosed = false; window.close() }   // (the harness never closes its window)
        h.window.makeKeyAndOrderFront(nil)
        h.window.makeFirstResponder(h.textView)
        h.select(h.textView.string.utf16.count)            // away from every footnote
        h.textView.layoutManager?.ensureLayout(for: h.textView.textContainer!)
        return h
    }

    private func mark(_ h: EditorHarness, at i: Int) -> FootnoteMark? { h.attrs(at: i)[.dwFootnote] as? FootnoteMark }

    private func lineHeight(_ h: EditorHarness, at i: Int) -> CGFloat {
        let layout = lm(h)
        layout.ensureLayout(for: h.textView.textContainer!)
        return layout.lineFragmentRect(forGlyphAt: layout.glyphIndexForCharacter(at: i), effectiveRange: nil).height
    }

    private func allMarks(_ h: EditorHarness) -> [(Int, FootnoteMark)] {
        var out: [(Int, FootnoteMark)] = []
        h.storage.enumerateAttribute(.dwFootnote, in: NSRange(location: 0, length: h.storage.length), options: []) { value, range, _ in
            if let m = value as? FootnoteMark { out.append((range.location, m)) }
        }
        return out
    }

    // MARK: R7 — references

    func testAHiddenReferenceIsItsNumberSmallRaisedInTheLinkColour() throws {
        let h = ready()
        let p = h.coordinator.styler.palette
        let ref = h.index(of: "[^n]")
        let m = try XCTUnwrap(mark(h, at: ref), "the first character carries the number")
        XCTAssertEqual(m.text, "1", "n is referenced first")
        XCTAssertEqual(m.color, p.link.nsColor)
        XCTAssertEqual(m.font.pointSize, 17 * 0.7, accuracy: 0.01)
        XCTAssertGreaterThan(m.raise, 0)
        XCTAssertEqual(try XCTUnwrap(mark(h, at: h.index(of: "[^b]"))).text, "2")
        XCTAssertEqual(try XCTUnwrap(mark(h, at: h.index(of: "[^N]"))).text, "1", "a second reference to the same note, case-folded")
        // The first character keeps the line's font (so the line keeps its height) and is clear; the rest is the 0.1 pt hidden font.
        XCTAssertEqual(h.font(at: ref).pointSize, 17, accuracy: 0.01)
        XCTAssertEqual(h.color(at: ref), NSColor.clear)
        for i in ref + 1 ..< ref + 4 { XCTAssertTrue(h.isHidden(at: i), "\(i) hidden") }
        // The kern makes the first character advance by the number's room.
        let width = ("[" as NSString).size(withAttributes: [.font: h.font(at: ref)]).width
        XCTAssertEqual(h.attrs(at: ref)[.kern] as? CGFloat ?? 0, m.advance - width, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(m.advance, m.width)
        XCTAssertNil(mark(h, at: ref + 1), "only the first character carries it")
        XCTAssertNotNil(lm(h).footnoteRect(forCharacterAt: ref))
        XCTAssertNil(lm(h).footnoteRect(forCharacterAt: ref + 1))
    }

    func testTheNumberLeavesRoomBeforeTheNextCharacter() throws {
        let h = ready()
        let ref = h.index(of: "[^n]")
        let rect = try XCTUnwrap(lm(h).footnoteRect(forCharacterAt: ref))
        let layout = lm(h)
        let after = layout.boundingRect(forGlyphRange: NSRange(location: layout.glyphIndexForCharacter(at: ref + 4), length: 1), in: h.textView.textContainer!)
        let before = layout.boundingRect(forGlyphRange: NSRange(location: layout.glyphIndexForCharacter(at: ref - 1), length: 1), in: h.textView.textContainer!)
        XCTAssertGreaterThanOrEqual(rect.minX, before.maxX - 0.5, "the number starts after the word")
        XCTAssertGreaterThanOrEqual(after.minX, rect.minX + (mark(h, at: ref)?.width ?? 0) - 0.5, "the next character starts after the number")
    }

    func testARevealedReferenceIsLiteralInTheFootnoteColour() {
        let h = ready()
        let p = h.coordinator.styler.palette
        let ref = h.index(of: "[^n]")
        for caret in [ref, ref + 2, ref + 4] {
            h.select(caret)
            XCTAssertNil(mark(h, at: ref), "caret at \(caret): no number")
            for i in ref ..< ref + 4 {
                XCTAssertFalse(h.isHidden(at: i), "caret at \(caret): \(i) shows")
                XCTAssertEqual(h.color(at: i), p.accent.nsColor, "caret at \(caret): the footnote colour, not the marker colour")
            }
        }
        h.select(h.textView.string.utf16.count)
        XCTAssertNotNil(mark(h, at: ref), "…and the number returns")
    }

    func testTheLineKeepsItsHeightWhenAReferenceIsRevealed() {
        for text in [FootnoteEditorTests.doc, "[^1]\n\n[^1]: alone on its line\n", "# Heading[^1]\n\n[^1]: in a heading\n"] {
            let h = ready(text)
            let ref = h.index(of: "[^")
            let hidden = lineHeight(h, at: ref)
            h.select(ref + 1)
            let revealed = lineHeight(h, at: ref)
            XCTAssertEqual(hidden, revealed, accuracy: 0.01, "\(text.debugDescription)")
            XCTAssertGreaterThan(hidden, 10)
        }
    }

    func testAReferenceWithNoDefinitionIsPlainText() {
        let h = ready()
        let p = h.coordinator.styler.palette
        let ref = h.index(of: "[^nope]")
        for i in ref ..< ref + 7 {
            XCTAssertFalse(h.isHidden(at: i))
            XCTAssertEqual(h.color(at: i), p.text.nsColor, "R11: no footnote colour")
        }
        XCTAssertNil(mark(h, at: ref))
    }

    // MARK: R8 — definitions

    func testANumberedDefinitionShowsItsNumberUntilTheCaretIsOnItsFirstLine() throws {
        let h = ready()
        let p = h.coordinator.styler.palette
        let token = h.index(of: "[^n]:")
        let m = try XCTUnwrap(mark(h, at: token))
        XCTAssertEqual(m.text, "1.")
        XCTAssertEqual(m.color, p.accent.nsColor)
        XCTAssertEqual(m.raise, 0)
        XCTAssertEqual(h.font(at: token).pointSize, 17, accuracy: 0.01)
        for i in token + 1 ..< token + 5 { XCTAssertTrue(h.isHidden(at: i)) }
        XCTAssertEqual(try XCTUnwrap(mark(h, at: h.index(of: "[^b]:"))).text, "2.")
        let height = lineHeight(h, at: token)

        h.select(h.index(of: "First note.") + 3)           // anywhere on the first line
        XCTAssertNil(mark(h, at: token))
        for i in token ..< token + 5 {
            XCTAssertFalse(h.isHidden(at: i))
            XCTAssertEqual(h.color(at: i), p.accent.nsColor)
        }
        XCTAssertEqual(lineHeight(h, at: token), height, accuracy: 0.01)
    }

    func testEveryLineOfADefinitionIsSecondaryTextAndInlineStylingStays() {
        let h = ready()
        let p = h.coordinator.styler.palette
        XCTAssertEqual(h.color(at: h.index(of: "Second")), p.secondaryText.nsColor)
        XCTAssertEqual(h.color(at: h.index(of: "continued line")), p.secondaryText.nsColor, "a continuation line")
        XCTAssertEqual(h.color(at: h.index(of: "First note.")), p.secondaryText.nsColor)
        XCTAssertEqual(h.color(at: h.index(of: "unused body")), p.secondaryText.nsColor, "an unused definition's body too")
        XCTAssertTrue(h.font(at: h.index(of: "note*")).isItalic, "emphasis inside a note")
        XCTAssertEqual(h.color(at: h.index(of: "end")), p.text.nsColor, "text after the notes is body text")
        XCTAssertEqual(h.color(at: h.index(of: "Intro")), p.text.nsColor)
    }

    func testUnusedAndDuplicateTokensAreDimmedLiterals() {
        let h = ready(FootnoteEditorTests.doc + "\n\n[^n]: duplicate\n")
        let p = h.coordinator.styler.palette
        for token in [h.index(of: "[^u]:"), h.index(of: "[^n]: duplicate")] {
            XCTAssertNil(mark(h, at: token))
            for i in token ..< token + 5 {
                XCTAssertFalse(h.isHidden(at: i))
                XCTAssertEqual(h.color(at: i), p.marker.nsColor, "dimmed")
            }
        }
        XCTAssertEqual(h.color(at: h.index(of: "duplicate")), p.secondaryText.nsColor)
    }

    // MARK: R12 — value equality, the source view, folds

    func testTheMarkComparesByValue() {
        let font = NSFont.systemFont(ofSize: 12)
        let a = FootnoteMark(text: "1", color: .red, font: font, raise: 4, gap: 1)
        let b = FootnoteMark(text: "1", color: .red, font: font, raise: 4, gap: 1)
        XCTAssertEqual(a, b)
        XCTAssertEqual(a.hash, b.hash)
        XCTAssertNotEqual(a, FootnoteMark(text: "2", color: .red, font: font, raise: 4, gap: 1))
        XCTAssertNotEqual(a, FootnoteMark(text: "1", color: .blue, font: font, raise: 4, gap: 1))
        XCTAssertNotEqual(a, FootnoteMark(text: "1", color: .red, font: font, raise: 0, gap: 1))
    }

    func testAMoveAwayAndBackWritesNothingNew() {
        let h = ready()
        let end = h.textView.string.utf16.count
        let ref = h.index(of: "[^n]")
        h.select(ref + 1)
        h.select(end)
        let edits = h.recordEdits { h.coordinator.restyleAll() }
        XCTAssertEqual(edits, [], "the restyle finds nothing changed: the mark compares by value")
    }

    func testTheSourceViewShowsNoNumbersAndHidesNothing() {
        let h = ready()
        XCTAssertFalse(allMarks(h).isEmpty, "precondition")
        h.coordinator.setSourceMode(true)
        XCTAssertTrue(allMarks(h).isEmpty)
        for i in 0 ..< h.storage.length { XCTAssertFalse(h.isHidden(at: i), "\(i)") }
        h.coordinator.setSourceMode(false)
        XCTAssertEqual(allMarks(h).count, 5, "three references and two numbered tokens come back")
    }

    func testFoldedLinesDrawNoNumber() throws {
        let h = ready("# A\n\ntext[^1] here\n\n# B\n\n[^1]: note\n\nend\n")
        let ref = h.index(of: "[^1] here")
        XCTAssertNotNil(mark(h, at: ref), "precondition")
        let region = try XCTUnwrap(h.coordinator.analysis.foldRegions.first { $0.anchor == 0 })
        h.coordinator.toggleFold(headerLine: region.headerLines.lowerBound)
        XCTAssertNil(mark(h, at: ref), "a folded line shows nothing")
        XCTAssertNil(lm(h).footnoteRect(forCharacterAt: ref))
        h.coordinator.toggleFold(headerLine: region.headerLines.lowerBound)
        XCTAssertNotNil(mark(h, at: ref))
    }

    // MARK: Typing (DW-024)

    func testAKeystrokeOnALineWithAReferenceEditsOnlyThatParagraph() {
        let text = longPlainDocument(paragraphs: 40) + "\n\nTyping by a reference[^1] here\n\n[^1]: The note.\n"
        let h = ready(text)
        h.pinColumnWidth()
        let caret = h.index(of: " here") + 5
        h.placeCaret(at: caret)
        for key in ["a", " ", "b"] {
            let edits = h.recordEdits { h.type(key) }
            let ns = h.textView.string as NSString
            let paragraph = ns.paragraphRange(for: NSRange(location: h.index(of: "[^1] here"), length: 0))
            XCTAssertFalse(edits.isEmpty)
            for edit in edits {
                XCTAssertTrue(edit.location >= paragraph.location && NSMaxRange(edit) <= NSMaxRange(paragraph),
                              "\(key.debugDescription): edited \(edit) outside the typed paragraph \(paragraph); all \(edits)")
            }
            XCTAssertNotNil(mark(h, at: h.index(of: "[^1] here")), "the reference stays hidden while typing beside it")
        }
    }
}

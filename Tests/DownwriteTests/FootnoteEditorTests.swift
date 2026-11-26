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
        let coordinator = h.coordinator
        addTeardownBlock { @MainActor in
            coordinator.closeFootnotePopover()
            window.isReleasedWhenClosed = false
            window.close()                                 // (the harness never closes its window)
        }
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

    // MARK: R9 — jumps

    private final class Log { var messages: [String] = [] }

    private func announcements(_ h: EditorHarness) -> Log {
        let log = Log()
        h.coordinator.onAnnouncement = { log.messages.append($0) }
        return log
    }

    /// A left click at `point` (text view coordinates). A click the editor does not take falls through to `NSTextView`, which tracks the
    /// mouse until the button comes up, so `release` posts that mouse-up first.
    private func click(_ h: EditorHarness, at point: NSPoint, command: Bool, release: Bool = false) {
        func event(_ type: NSEvent.EventType) -> NSEvent {
            NSEvent.mouseEvent(with: type, location: h.textView.convert(point, to: nil), modifierFlags: command ? [.command] : [],
                               timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: h.window.windowNumber, context: nil,
                               eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
        }
        if release { NSApp.postEvent(event(.leftMouseUp), atStart: false) }
        h.textView.mouseDown(with: event(.leftMouseDown))
    }

    private func centre(_ r: NSRect) -> NSPoint { NSPoint(x: r.midX, y: r.midY) }

    private func frame(_ h: EditorHarness, of range: NSRange) throws -> NSRect {
        try XCTUnwrap(h.coordinator.footnoteFrame(of: range, in: h.textView))
    }

    private func refRange(_ h: EditorHarness, _ s: String) -> NSRange { NSRange(location: h.index(of: s), length: 4) }
    private func tokenRange(_ h: EditorHarness, _ s: String) -> NSRange { NSRange(location: h.index(of: s), length: 5) }

    func testCommandClickOnAHiddenReferenceGoesToTheNote() throws {
        let h = ready()
        let log = announcements(h)
        click(h, at: centre(try frame(h, of: refRange(h, "[^n]"))), command: true)
        XCTAssertEqual(h.textView.selectedRange(), NSRange(location: h.index(of: "First note."), length: 0), "the start of the note's body")
        XCTAssertEqual(log.messages, ["Footnote 1"])
        XCTAssertTrue(h.textView.visibleRect.contains(h.caretRect()), "scrolled into view")
    }

    func testCommandClickOnANumberedTokenGoesBackToItsFirstReference() throws {
        let h = ready()
        let log = announcements(h)
        XCTAssertNotNil(h.attrs(at: h.index(of: "[^b]:"))[.dwFootnote], "precondition: the token shows its number")
        click(h, at: centre(try frame(h, of: tokenRange(h, "[^b]:"))), command: true)
        XCTAssertEqual(h.textView.selectedRange(), NSRange(location: NSMaxRange(refRange(h, "[^b]")), length: 0), "just after the first reference")
        XCTAssertEqual(log.messages, ["Reference to footnote 2"])
    }

    func testCommandClickOnARevealedReferenceJumpsToo() throws {
        let h = ready()
        let ref = refRange(h, "[^N]")
        h.select(ref.location + 1)
        XCTAssertNil(h.attrs(at: ref.location)[.dwFootnote], "precondition: revealed")
        click(h, at: centre(try frame(h, of: ref)), command: true)
        XCTAssertEqual(h.textView.selectedRange().location, h.index(of: "First note."))
    }

    func testAPlainClickOnAReferenceOnlyPlacesTheCaret() throws {
        let h = ready()
        let log = announcements(h)
        let ref = refRange(h, "[^n]")
        click(h, at: centre(try frame(h, of: ref)), command: false, release: true)
        XCTAssertTrue(log.messages.isEmpty)
        let caret = h.textView.selectedRange().location
        XCTAssertTrue(caret >= ref.location - 1 && caret <= NSMaxRange(ref) + 1, "the caret is at the reference (\(caret)), not in the note")
    }

    func testAJumpIntoAFoldOpensIt() throws {
        let h = ready("# A\n\ntext[^1] here\n\n# B\n\n[^1]: the note\n\nend\n")
        let anchor = h.index(of: "# B")
        let region = try XCTUnwrap(h.coordinator.analysis.foldRegions.first { $0.anchor == anchor })
        h.coordinator.toggleFold(headerLine: region.headerLines.lowerBound)
        XCTAssertTrue(h.coordinator.foldState.isFolded(region), "precondition")
        click(h, at: centre(try frame(h, of: refRange(h, "[^1] here"))), command: true)
        XCTAssertEqual(h.textView.selectedRange().location, h.index(of: "the note"))
        XCTAssertNil(h.coordinator.foldState.foldHiding(offset: h.index(of: "the note"), in: h.coordinator.analysis), "the fold opened")
        XCTAssertFalse(h.isHidden(at: h.index(of: "the note")))
    }

    func testTheMenuCommandsActFromTheCaretAndBeepElsewhere() {
        let h = ready()
        let log = announcements(h)
        var beeps = 0
        h.coordinator.beep = { beeps += 1 }
        h.select(h.index(of: "[^b]") + 4)                   // just after the reference: it touches it
        h.textView.dwGoToFootnote(nil)
        XCTAssertEqual(h.textView.selectedRange().location, h.index(of: "Second"))
        h.select(h.index(of: "continued"))                  // a continuation line is not the first line
        h.textView.dwBackToFootnoteReference(nil)
        XCTAssertEqual(beeps, 1)
        h.select(h.index(of: "Second") + 2)
        h.textView.dwBackToFootnoteReference(nil)
        XCTAssertEqual(h.textView.selectedRange().location, NSMaxRange(refRange(h, "[^b]")))
        h.select(h.index(of: "end"))
        h.textView.dwGoToFootnote(nil)
        h.textView.dwBackToFootnoteReference(nil)
        XCTAssertEqual(beeps, 3)
        XCTAssertEqual(log.messages, ["Footnote 2", "Reference to footnote 2"])
        h.select(h.index(of: "[^nope]") + 2)
        h.textView.dwGoToFootnote(nil)
        XCTAssertEqual(beeps, 4, "an unresolved reference has no note")
    }

    func testTheMenuItemsAreEnabledOnlyWhereThereIsAJump() async {
        let h = ready()
        let goTo = NSMenuItem(title: "Go to Footnote", action: #selector(EditorTextView.dwGoToFootnote(_:)), keyEquivalent: "")
        let back = NSMenuItem(title: "Back to Footnote Reference", action: #selector(EditorTextView.dwBackToFootnoteReference(_:)), keyEquivalent: "")
        XCTAssertEqual(goTo.keyEquivalent, "", "no default shortcut")
        let state = FootnoteMenuState()
        h.coordinator.footnoteMenu = state
        func check(_ caret: Int, goTo g: Bool, back b: Bool, _ what: String) async {
            h.select(caret)
            XCTAssertEqual(h.textView.validateUserInterfaceItem(goTo), g, "\(what): Go to Footnote")
            XCTAssertEqual(h.textView.validateUserInterfaceItem(back), b, "\(what): Back to Footnote Reference")
            let published = await waitUntil(timeout: 5) { state.canGoToFootnote == g && state.canGoBack == b }
            XCTAssertTrue(published, "\(what): the Edit menu's state follows the caret")
        }
        await check(h.index(of: "[^n]") + 2, goTo: true, back: false, "in a reference")
        await check(h.index(of: "First note.") + 4, goTo: false, back: true, "on a note's first line")
        await check(h.index(of: "end"), goTo: false, back: false, "elsewhere")
        await check(h.index(of: "[^u]:") + 2, goTo: false, back: false, "an unused definition")
        await check(h.index(of: "[^nope]") + 2, goTo: false, back: false, "an unresolved reference")
    }

    func testVoiceOverOffersTheJumpsAsCustomActions() throws {
        let h = ready()
        func names() -> [String] { (h.textView.accessibilityCustomActions() ?? []).map(\.name) }
        XCTAssertFalse(names().contains("Go to Footnote"))
        XCTAssertFalse(names().contains("Back to Footnote Reference"))
        h.select(h.index(of: "[^n]") + 1)
        XCTAssertTrue(names().contains("Go to Footnote"))
        let action = try XCTUnwrap((h.textView.accessibilityCustomActions() ?? []).first { $0.name == "Go to Footnote" })
        XCTAssertTrue(action.handler?() ?? false)
        XCTAssertEqual(h.textView.selectedRange().location, h.index(of: "First note."))
        XCTAssertTrue(names().contains("Back to Footnote Reference"))
    }

    func testTheSourceViewHasNoFootnoteClicks() throws {
        let h = ready()
        let log = announcements(h)
        let point = centre(try frame(h, of: refRange(h, "[^n]")))
        h.coordinator.setSourceMode(true)
        XCTAssertNil(h.coordinator.footnoteHit(at: point))
        click(h, at: point, command: true, release: true)
        XCTAssertTrue(log.messages.isEmpty, "⌘-click does nothing special")
        XCTAssertNotEqual(h.textView.selectedRange().location, h.index(of: "First note."))
    }

    // MARK: R10 — the popover

    private final class PopoverLog { var events: [String?] = [] }

    private func popoverReady(_ text: String = FootnoteEditorTests.doc) -> (EditorHarness, PopoverLog) {
        let h = ready(text)
        let log = PopoverLog()
        h.coordinator.footnotePopoverDelay = 0
        h.coordinator.footnotePopoverGrace = 0
        h.coordinator.footnotePointerLocation = { NSPoint(x: -100_000, y: -100_000) }      // nowhere near the popover
        h.coordinator.onFootnotePopover = { log.events.append($0) }
        return (h, log)
    }

    func testRestingOnAReferenceShowsTheNoteWithoutTakingFocusOrMovingTheCaret() throws {
        let (h, log) = popoverReady()
        let wasKey = h.window.isKeyWindow
        let caret = h.textView.selectedRange()
        h.coordinator.pointerMoved(to: centre(try frame(h, of: refRange(h, "[^b]"))))
        XCTAssertEqual(log.events, ["2. Second note continued line"])
        XCTAssertNotNil(h.coordinator.footnotePopover)
        XCTAssertTrue(h.coordinator.footnotePopover?.isShown ?? false)
        XCTAssertEqual(h.coordinator.footnotePopover?.behavior, .applicationDefined)
        XCTAssertTrue(h.window.firstResponder === h.textView, "never takes focus")
        let popoverWindow = try XCTUnwrap(h.coordinator.footnotePopover?.contentViewController?.view.window)
        XCTAssertFalse(popoverWindow.isKeyWindow, "the popover's window is not key")
        if wasKey { XCTAssertTrue(h.window.isKeyWindow, "the editor's window stays key") }
        XCTAssertEqual(h.textView.selectedRange(), caret, "never moves the caret")
        h.coordinator.pointerMoved(to: centre(try frame(h, of: refRange(h, "[^b]"))).applying(.init(translationX: 1, y: 0)))
        XCTAssertEqual(log.events.count, 1, "moving on the same reference keeps the one popover")
    }

    func testTheDelayComesFromTheSeam() throws {
        let (h, log) = popoverReady()
        h.coordinator.footnotePopoverDelay = 60
        h.coordinator.pointerMoved(to: centre(try frame(h, of: refRange(h, "[^n]"))))
        XCTAssertTrue(log.events.isEmpty, "nothing before the delay")
        XCTAssertNotNil(h.coordinator.footnoteHoverTimer, "a timer waits")
        h.coordinator.pointerMoved(to: NSPoint(x: 5, y: 5))
        XCTAssertNil(h.coordinator.footnoteHoverTimer, "leaving the reference drops it")
        XCTAssertTrue(log.events.isEmpty)
    }

    func testAKeyPressClosesThePopover() throws {
        let (h, log) = popoverReady()
        h.coordinator.pointerMoved(to: centre(try frame(h, of: refRange(h, "[^n]"))))
        XCTAssertEqual(log.events, ["1. First note."])
        let right = String(UnicodeScalar(NSRightArrowFunctionKey)!)
        let e = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.numericPad, .function], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: h.window.windowNumber, context: nil, characters: right, charactersIgnoringModifiers: right,
                                               isARepeat: false, keyCode: 124))
        h.textView.keyDown(with: e)
        XCTAssertEqual(log.events, ["1. First note.", nil])
        XCTAssertNil(h.coordinator.footnotePopover)
    }

    func testLeavingTheReferenceScrollingAndLosingKeyCloseThePopover() throws {
        let (h, log) = popoverReady()
        let point = centre(try frame(h, of: refRange(h, "[^n]")))
        h.coordinator.pointerMoved(to: point)
        h.coordinator.pointerMoved(to: NSPoint(x: point.x, y: point.y + 200))
        XCTAssertEqual(log.events.last ?? "x", nil, "the pointer left the reference")

        h.coordinator.pointerMoved(to: point)
        XCTAssertEqual(log.events.count, 3, "shown again")
        h.coordinator.pointerLeft()
        XCTAssertEqual(log.events.last ?? "x", nil, "the pointer left the editor")

        h.coordinator.pointerMoved(to: point)
        XCTAssertNotNil(h.coordinator.footnotePopover)
        let clip = h.scroll.contentView
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y + 10))   // a scroll, as the clip view sees any
        XCTAssertEqual(log.events.last ?? "x", nil, "a scroll")
        clip.setBoundsOrigin(NSPoint(x: clip.bounds.origin.x, y: clip.bounds.origin.y - 10))

        h.coordinator.pointerMoved(to: point)
        XCTAssertNotNil(h.coordinator.footnotePopover)
        NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: h.window)
        XCTAssertNil(h.coordinator.footnotePopover, "the window lost key status")
        XCTAssertEqual(log.events.last ?? "x", nil)
    }

    func testAnEditClosesThePopover() throws {
        let (h, log) = popoverReady()
        h.coordinator.pointerMoved(to: centre(try frame(h, of: refRange(h, "[^n]"))))
        h.type("x")
        XCTAssertEqual(log.events, ["1. First note.", nil])
    }

    func testALongNoteIsCutAtFiveHundredCharacters() throws {
        let long = String(repeating: "word ", count: 200)            // 1,000 characters
        let (h, log) = popoverReady("See[^1].\n\n[^1]: \(long)\n")
        h.coordinator.pointerMoved(to: centre(try frame(h, of: refRange(h, "[^1]."))))
        let shown = try XCTUnwrap(log.events.first ?? nil)
        XCTAssertTrue(shown.hasPrefix("1. word word"))
        XCTAssertTrue(shown.hasSuffix("…"))
        XCTAssertEqual(shown.count, "1. ".count + 500 + 1)
    }

    func testNoPopoverInTheSourceViewOrOverPlainText() throws {
        let (h, log) = popoverReady()
        let point = centre(try frame(h, of: refRange(h, "[^n]")))
        h.coordinator.pointerMoved(to: centre(try frame(h, of: NSRange(location: h.index(of: "Intro"), length: 5))))
        XCTAssertTrue(log.events.isEmpty, "plain text")
        h.coordinator.setSourceMode(true)
        h.coordinator.pointerMoved(to: point)
        XCTAssertTrue(log.events.isEmpty, "the source view")
    }

    func testTheEditorKeepsResponsiveScrolling() {
        // Overriding `scrollWheel(with:)` would opt the editor out of AppKit's responsive scrolling for every document.
        XCTAssertEqual(class_getMethodImplementation(EditorTextView.self, #selector(NSResponder.scrollWheel(with:))),
                       class_getMethodImplementation(NSTextView.self, #selector(NSResponder.scrollWheel(with:))))
    }

    func testAKeyEquivalentClosesThePopover() throws {
        let (h, log) = popoverReady()
        h.coordinator.pointerMoved(to: centre(try frame(h, of: refRange(h, "[^n]"))))
        XCTAssertNotNil(h.coordinator.footnotePopover)
        let e = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime,
                                               windowNumber: h.window.windowNumber, context: nil, characters: "g", charactersIgnoringModifiers: "g",
                                               isARepeat: false, keyCode: 5))
        _ = h.textView.performKeyEquivalent(with: e)
        XCTAssertNil(h.coordinator.footnotePopover)
        XCTAssertEqual(log.events.last ?? "x", nil)
    }

    func testAPopoverStaysWhileThePointerIsInItAndClosesWhenItMovesOn() throws {
        let (h, log) = popoverReady()
        let point = centre(try frame(h, of: refRange(h, "[^n]")))
        h.coordinator.pointerMoved(to: point)
        let popoverFrame = try XCTUnwrap(h.coordinator.footnotePopover?.contentViewController?.view.window?.frame)
        h.coordinator.footnotePointerLocation = { NSPoint(x: popoverFrame.midX, y: popoverFrame.midY) }
        h.coordinator.pointerMoved(to: NSPoint(x: point.x, y: point.y + 60))
        XCTAssertNotNil(h.coordinator.footnotePopover, "the pointer went into the popover")
        h.coordinator.footnotePointerLocation = { NSPoint(x: -100_000, y: -100_000) }
        h.coordinator.pointerMoved(to: NSPoint(x: point.x, y: point.y + 70))
        XCTAssertNil(h.coordinator.footnotePopover, "…and moved on: the next move off every reference checks again")
        XCTAssertEqual(log.events.last ?? "x", nil)
    }

    func testAWaitingPopoverThatIsCancelledStartsAgainOnTheSameReference() throws {
        let (h, _) = popoverReady()
        h.coordinator.footnotePopoverDelay = 60
        let point = centre(try frame(h, of: refRange(h, "[^n]")))
        h.coordinator.pointerMoved(to: point)
        XCTAssertNotNil(h.coordinator.footnoteHoverTimer)
        h.coordinator.closeFootnotePopover()                 // a key press while only the timer waits
        XCTAssertNil(h.coordinator.footnoteHoverTimer)
        h.coordinator.pointerMoved(to: point.applying(.init(translationX: 1, y: 0)))
        XCTAssertNotNil(h.coordinator.footnoteHoverTimer, "resting on the reference again waits again")
    }

    func testAGridTableHidesTheFootnotesOfItsRows() throws {
        let (h, log) = popoverReady("Intro[^1].\n\n| a | b |\n| --- | --- |\n| x[^1] | yy[^averyveryverylonglabel] |\n\nafter\n\n[^1]: one\n\n[^averyveryverylonglabel]: two\n")
        h.textView.layoutManager?.ensureLayout(for: h.textView.textContainer!)
        let row = h.index(of: "| x[^1]")
        XCTAssertTrue(h.coordinator.analysis.tables.first?.isGrid ?? false, "precondition: a grid")
        let lm = h.textView.layoutManager!
        let o = h.textView.textContainerOrigin
        var band = NSRect.null
        for i in [h.index(of: "| a |"), row] {
            band = band.union(lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: i), effectiveRange: nil).offsetBy(dx: o.x, dy: o.y))
        }
        var y = band.minY
        while y < band.maxY {
            var x = band.minX
            while x < band.maxX {
                XCTAssertNil(h.coordinator.footnoteHit(at: NSPoint(x: x, y: y)), "nothing at (\(x), \(y)) behind the grid")
                h.coordinator.pointerMoved(to: NSPoint(x: x, y: y))
                x += 6
            }
            y += 3
        }
        XCTAssertTrue(log.events.isEmpty, "no popover from behind the grid")
    }
}

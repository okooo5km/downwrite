import AppKit
import SwiftUI
import DownwriteCore

/// Whether Edit ▸ Go to Footnote and Edit ▸ Back to Footnote Reference have something to act on in a window. SwiftUI decides a menu
/// item's enabled state from what its `Commands` body reads, not from the responder chain, so the coordinator publishes these here
/// (one turn of the run loop later: `reanalyze` runs inside `updateNSView`, where publishing is forbidden) and `FormatCommands` reads
/// them through `focusedSceneObject`.
@MainActor
final class FootnoteMenuState: ObservableObject {
    @Published private(set) var canGoToFootnote = false
    @Published private(set) var canGoBack = false

    init() { noteRender(\.windowModels) }

    func set(goTo: Bool, back: Bool) {
        if canGoToFootnote != goTo { canGoToFootnote = goTo }
        if canGoBack != back { canGoBack = back }
    }
}

/// The popover's content: the note as plain text, and a tracking area that tells the coordinator when the pointer leaves it.
final class FootnotePopoverView: NSView {
    var onExit: (() -> Void)?
    let label: NSTextField

    init(text: String) {
        label = NSTextField(wrappingLabelWithString: text)
        label.isSelectable = false
        label.isEditable = false
        label.font = .systemFont(ofSize: NSFont.systemFontSize(for: .small))
        label.preferredMaxLayoutWidth = 320
        label.setAccessibilityIdentifier("footnote-popover-text")
        super.init(frame: .zero)
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            label.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            label.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -10),
            label.widthAnchor.constraint(lessThanOrEqualToConstant: 320),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var acceptsFirstResponder: Bool { false }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseExited(with event: NSEvent) { onExit?() }
}

/// Footnotes in the editor (spec R9, R10): ⌘-click and the two Edit commands jump between a reference and its note, and resting the
/// pointer on a reference shows the note in a popover. Drawing is the styler's (`FootnoteMark`); none of this runs in the source view.
extension EditorCoordinator {
    // MARK: Where the caret is

    /// The reference the selection touches (both ends included), as an index into `analysis.footnotes.references`.
    private func footnoteReferenceAtCaret() -> Int? {
        guard let tv = textView, analysis.length == tv.textStorage?.length else { return nil }
        return analysis.footnotes.referenceIndex(touching: tv.selectedRange())
    }

    /// The numbered note whose definition's first line holds the caret, as an index into `analysis.footnotes.notes`.
    private func footnoteNoteAtCaret() -> Int? {
        guard let tv = textView, analysis.length == tv.textStorage?.length else { return nil }
        return analysis.footnotes.noteIndex(firstLineContaining: tv.selectedRange().location)
    }

    /// Go to Footnote has a reference to act on.
    var canGoToFootnote: Bool { footnoteReferenceAtCaret() != nil }
    /// Back to Footnote Reference has a numbered note to act on.
    var canGoBackToFootnoteReference: Bool { footnoteNoteAtCaret() != nil }

    /// Hands the menu the current answers, one run-loop turn later (see `FootnoteMenuState`).
    func scheduleFootnoteMenuPublish() {
        guard footnoteMenu != nil, !footnoteMenuPublishScheduled else { return }
        footnoteMenuPublishScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.footnoteMenuPublishScheduled = false
            self.footnoteMenu?.set(goTo: self.canGoToFootnote, back: self.canGoBackToFootnoteReference)
        }
    }

    // MARK: Jumps (R9)

    /// Edit ▸ Go to Footnote: the caret goes to the start of the body of the note the caret's reference points at. Beeps elsewhere.
    @discardableResult
    func goToFootnote() -> Bool {
        flushPendingAnalysis()
        guard let i = footnoteReferenceAtCaret() else { beep(); return false }
        jumpToNote(ofReference: i)
        return true
    }

    /// Edit ▸ Back to Footnote Reference: the caret goes to just after the note's first reference. Beeps elsewhere.
    @discardableResult
    func backToFootnoteReference() -> Bool {
        flushPendingAnalysis()
        guard let n = footnoteNoteAtCaret() else { beep(); return false }
        jumpToReference(ofNote: n)
        return true
    }

    private func jumpToNote(ofReference i: Int) {
        let table = analysis.footnotes
        guard table.references.indices.contains(i), table.notes.indices.contains(table.references[i].note) else { return }
        let note = table.notes[table.references[i].note]
        jumpCaret(to: note.bodyRange.location, announcing: "Footnote \(note.number)")
    }

    private func jumpToReference(ofNote n: Int) {
        let table = analysis.footnotes
        guard table.notes.indices.contains(n), table.references.indices.contains(table.notes[n].firstReference) else { return }
        let note = table.notes[n]
        jumpCaret(to: NSMaxRange(table.references[note.firstReference].range), announcing: "Reference to footnote \(note.number)")
    }

    /// Puts the caret at `offset`, opening the folds that hide it first, scrolls it into view and announces the jump.
    private func jumpCaret(to offset: Int, announcing message: String) {
        guard let tv = textView else { return }
        closeFootnotePopover()
        let target = NSRange(location: offset, length: 0)
        if !sourceMode, !foldState.isEmpty, foldState.foldHiding(offset: offset, in: analysis) != nil {
            setFoldState(foldState.revealing(target, in: analysis))
        }
        if tv.window?.firstResponder !== tv { tv.window?.makeFirstResponder(tv) }
        tv.setSelectedRange(target)
        tv.scrollRangeToVisible(target)
        onAnnouncement?(message)
        NSAccessibility.post(element: tv, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    // MARK: Hit testing

    enum FootnoteHit: Equatable {
        /// An index into `analysis.footnotes.references`.
        case reference(Int)
        /// An index into `analysis.footnotes.notes`: its label token.
        case note(Int)
    }

    /// What footnote syntax is at `point` (text view coordinates): the drawn number while it is hidden, the literal characters while they
    /// show. Nil in the source view, off the text and while the analysis is older than the text.
    func footnoteHit(at point: NSPoint) -> FootnoteHit? {
        let table = analysis.footnotes
        guard !table.references.isEmpty, let tv = textView, let hit = pointerLine(at: point), hit.inColumn else { return nil }
        // A line behind a grid, a collapsed preview source or a fold shows no footnote (its glyphs are slivers, and its last line's
        // reserved room is the card's).
        if preview.folded.contains(hit.line) { return nil }
        if let extent = analysis.collapsibleExtent(containingLine: hit.line), preview.collapsed.contains(extent.first) { return nil }
        let line = analysis.lines[hit.line].range
        for i in table.referenceIndices(in: line) {
            if let frame = footnoteFrame(of: table.references[i].range, in: tv), frame.contains(point) { return .reference(i) }
        }
        if let n = table.notes.firstIndex(where: { $0.firstLine == hit.line }),
           let frame = footnoteFrame(of: table.notes[n].tokenRange, in: tv), frame.contains(point) {
            return .note(n)
        }
        return nil
    }

    /// Where the syntax of `range` is on screen (text view coordinates): the drawn number's box while hidden, the characters' box (the
    /// whole line fragment's height) while shown.
    func footnoteFrame(of range: NSRange, in tv: NSTextView) -> NSRect? {
        guard let lm = tv.layoutManager as? DWLayoutManager, let tc = tv.textContainer, let storage = tv.textStorage,
              range.length > 0, NSMaxRange(range) <= storage.length else { return nil }
        let origin = tv.textContainerOrigin
        let glyphs = lm.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return nil }
        // The used rect: a line's reserved paragraph spacing (the room under a card) is not the reference.
        let fragment = lm.lineFragmentUsedRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let box: NSRect
        if let drawn = lm.footnoteRect(forCharacterAt: range.location) {
            box = NSRect(x: drawn.minX, y: fragment.minY, width: drawn.width, height: fragment.height)
        } else {
            // Revealed syntax is in a real font; 0.1 pt slivers (hidden by something else) are not a target.
            guard ((storage.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)?.pointSize ?? 0) > 1 else { return nil }
            let chars = lm.boundingRect(forGlyphRange: glyphs, in: tc)
            box = NSRect(x: chars.minX, y: fragment.minY, width: chars.width, height: fragment.height)
        }
        guard box.width > 0.5 else { return nil }
        return box.insetBy(dx: -2, dy: 0).offsetBy(dx: origin.x, dy: origin.y)
    }

    /// A ⌘-click at `point`: on a reference it goes to the note, on a numbered note's label token back to its first reference. Returns
    /// whether the click was on footnote syntax (and was taken). The source view has none (R12).
    func handleFootnoteClick(at point: NSPoint) -> Bool {
        guard !sourceMode else { return false }
        flushPendingAnalysis()                            // (a big document's last edit may still be waiting)
        switch footnoteHit(at: point) {
        case .reference(let i)?: jumpToNote(ofReference: i)
        case .note(let n)?: jumpToReference(ofNote: n)
        case nil: return false
        }
        return true
    }

    // MARK: The hover popover (R10)

    /// The pointer moved: resting on a resolved reference for `footnotePopoverDelay` shows its note. Leaving it closes the popover after
    /// `footnotePopoverGrace`, unless by then the pointer is in the popover (it is anchored below the reference, with a gap the size of its
    /// arrow) or back on the reference.
    func updateFootnoteHover(at point: NSPoint) {
        var reference: Int?
        if !sourceMode, case .reference(let i)? = footnoteHit(at: point) { reference = i }
        guard reference != hoveredFootnote else {
            // Off every reference with the popover open and nothing pending (the pointer was in the popover's window at the last check
            // and has moved on): check again.
            if reference == nil, footnotePopover != nil, footnoteHoverTimer == nil { closeFootnotePopoverAfterGrace() }
            return
        }
        footnoteHoverTimer?.invalidate()
        footnoteHoverTimer = nil
        hoveredFootnote = reference
        if footnotePopover != nil {
            if reference == footnotePopoverReference { return }         // back on the reference it shows
            if reference == nil { closeFootnotePopoverAfterGrace(); return }
            closeFootnotePopover()
            hoveredFootnote = reference
        }
        guard let reference else { return }
        if footnotePopoverDelay <= 0 { showFootnotePopover(reference: reference); return }
        footnoteHoverTimer = scheduledTimer(footnotePopoverDelay) { [weak self] in
            guard let self, self.hoveredFootnote == reference else { return }
            self.showFootnotePopover(reference: reference)
        }
    }

    /// The pointer left the text view: nothing is waiting to show any more, and an open popover closes unless the pointer went into it.
    func pointerLeftFootnote() {
        footnoteHoverTimer?.invalidate()
        footnoteHoverTimer = nil
        hoveredFootnote = nil
        if footnotePopover != nil { closeFootnotePopoverAfterGrace() }
    }

    private func closeFootnotePopoverAfterGrace() {
        let check = { [weak self] in
            guard let self, let popover = self.footnotePopover else { return }
            if self.hoveredFootnote != nil, self.hoveredFootnote == self.footnotePopoverReference { return }
            if let frame = popover.contentViewController?.view.window?.frame, frame.contains(self.footnotePointerLocation()) { return }
            self.closeFootnotePopover()
        }
        if footnotePopoverGrace <= 0 { check(); return }
        footnoteHoverTimer = scheduledTimer(footnotePopoverGrace) { check() }
    }

    private func scheduledTimer(_ interval: TimeInterval, _ body: @escaping @MainActor () -> Void) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.footnoteHoverTimer = nil
                body()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }

    /// The popover's text: the note's number and its plain text, at most `footnotePopoverLimit` characters, then "…".
    func footnotePopoverText(reference i: Int) -> String? {
        let table = analysis.footnotes
        guard table.references.indices.contains(i), table.notes.indices.contains(table.references[i].note) else { return nil }
        let note = table.notes[table.references[i].note]
        var body = table.plainText(of: note)
        if body.count > Self.footnotePopoverLimit { body = String(body.prefix(Self.footnotePopoverLimit)) + "…" }
        return "\(note.number). \(body)"
    }

    static let footnotePopoverLimit = 500

    private func showFootnotePopover(reference i: Int) {
        guard !sourceMode, let tv = textView, tv.window != nil, let text = footnotePopoverText(reference: i),
              let anchor = footnoteFrame(of: analysis.footnotes.references[i].range, in: tv) else { return }
        closeFootnotePopover()
        hoveredFootnote = i                               // (the pointer is on it: the close above forgot that)
        let view = FootnotePopoverView(text: text)
        view.onExit = { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.hoveredFootnote != self.footnotePopoverReference || self.hoveredFootnote == nil else { return }
                self.closeFootnotePopover()
            }
        }
        let controller = NSViewController()
        controller.view = view
        let popover = NSPopover()
        popover.behavior = .applicationDefined
        popover.animates = false
        popover.contentViewController = controller
        // The closers are in place before the popover shows, so a popover that took key status would close at once (and a test sees it).
        footnotePopover = popover
        footnotePopoverReference = i
        let center = NotificationCenter.default
        if let window = tv.window {
            footnoteResignObserver = center.addObserver(forName: NSWindow.didResignKeyNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.closeFootnotePopover() }
            }
        }
        if let clip = tv.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            footnoteScrollObserver = center.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.closeFootnotePopover() }
            }
        }
        footnoteKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.closeFootnotePopover() }
            return event
        }
        popover.show(relativeTo: anchor, of: tv, preferredEdge: .maxY)
        guard footnotePopover === popover else { return }   // (closed while showing)
        onFootnotePopover?(text)
    }

    /// Closes the popover, if one is showing (a key press, a scroll, the window losing key status, an edit, a jump).
    func closeFootnotePopover() {
        footnoteHoverTimer?.invalidate()
        footnoteHoverTimer = nil
        hoveredFootnote = nil                             // (also when only a timer was pending: hovering the reference again restarts it)
        for observer in [footnoteResignObserver, footnoteScrollObserver].compactMap({ $0 }) { NotificationCenter.default.removeObserver(observer) }
        footnoteResignObserver = nil
        footnoteScrollObserver = nil
        if let monitor = footnoteKeyMonitor { NSEvent.removeMonitor(monitor) }
        footnoteKeyMonitor = nil
        guard let popover = footnotePopover else { return }
        footnotePopover = nil
        footnotePopoverReference = nil
        popover.close()
        onFootnotePopover?(nil)
    }
}

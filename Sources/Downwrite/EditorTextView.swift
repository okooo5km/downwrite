import AppKit
import DownwriteCore

/// Carries a `FormatCommand` through the responder chain (`NSApp.sendAction` takes an `Any?` sender).
final class FormatCommandBox: NSObject {
    let command: FormatCommand
    init(_ command: FormatCommand) { self.command = command }
}

/// Carries the level of a Fold to Level command through the responder chain.
final class FoldLevelBox: NSObject {
    let level: Int
    init(_ level: Int) { self.level = level }
}

/// The Markdown editing surface: a TextKit 1 `NSTextView` with Markdown-aware commands, smart Return/Tab,
/// clickable task boxes and a centred readable column.
final class EditorTextView: NSTextView {
    weak var coordinator: EditorCoordinator?
    /// Identifies the cell whose keystrokes are currently being merged into one undo step (see `applyTableText`).
    var gridTypingKey: AnyHashable?
    private var isApplyingGridEdit = false
    var maxContentWidth: CGFloat = 720 { didSet { if oldValue != maxContentWidth { updateInsets() } } }
    private let minSideInset: CGFloat = 30

    // MARK: Construction

    static func make() -> (NSScrollView, EditorTextView) {
        let storage = NSTextStorage()
        let layout = DWLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        // The container's width is set by `updateInsets`, not by AppKit tracking the view: see there.
        container.widthTracksTextView = false
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)

        let tv = EditorTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 400), textContainer: container)
        tv.minSize = NSSize(width: 0, height: 0)
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = true
        tv.usesFindBar = true
        tv.isIncrementalSearchingEnabled = true
        tv.usesFontPanel = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.isContinuousSpellCheckingEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.drawsBackground = true
        tv.textContainerInset = NSSize(width: 30, height: 28)
        tv.setAccessibilityIdentifier("editor")
        tv.setAccessibilityLabel("Markdown editor")

        let scroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 600, height: 400))
        scroll.documentView = tv
        // The container's width (it does not track the view, see `updateInsets`), once the view is in the flipped clip view: a text
        // view resized to fit its text before that keeps its top edge in unflipped coordinates and ends up below the clip's origin.
        tv.updateInsets()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.automaticallyAdjustsContentInsets = true
        return (scroll, tv)
    }

    // MARK: Layout

    override func setFrameSize(_ newSize: NSSize) {
        let widthChanged = abs(newSize.width - frame.width) > 0.5
        super.setFrameSize(newSize)
        updateInsets()
        // Table grids and preview cards are placed from this view's geometry. A width change re-flows the text but does
        // not reliably produce a layout-completion callback once layout is idle (the sidebar opening and closing), which
        // used to leave a grid in the old column, overlapping the paragraphs below it. Ask for a reposition explicitly.
        if widthChanged { coordinator?.scheduleReposition(); coordinator?.scheduleMathColumnCheck() }
    }

    // MARK: Live resize

    /// True between `viewWillStartLiveResize` and `viewDidEndLiveResize` (the window is being resized by the mouse). Our own flag, not
    /// `inLiveResize`, so a test can start and end a live resize by calling those two methods.
    private(set) var isLiveResizing = false
    /// Test seam: false places every card during a live resize too, as before this rule, to compare a live resize against.
    var placesNearCardsOnlyDuringLiveResize = true

    override func viewWillStartLiveResize() {
        super.viewWillStartLiveResize()
        isLiveResizing = true
    }

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        isLiveResizing = false
        // Cards past `placementReach` were left where they were (and parked out of sight) during the drag: show them, and place
        // everything through the same path as any other width change.
        coordinator?.unparkAllCards()
        coordinator?.scheduleReposition()
    }

    // MARK: Opening (2026-11-27-perf-pass, stage 5)

    /// True from `attach` until TextKit has laid out the whole text once (`layoutManager(_:didCompleteLayoutFor:atEnd:)` with the end
    /// reached). Meanwhile the overlays place only the cards up to `placementReach`, as during a live resize: placing the last card laid
    /// out the whole document before the first screen could show (about 0.4 s on `bench.md`), where TextKit's own background layout
    /// lays out the rest in slices while the window is already usable. Anything that needs exact positions before then lays the text
    /// out itself, as it always has (`scrollTarget`, `layoutProblems`), and that completes the layout.
    private(set) var awaitsFullLayout = false
    /// Test seam: false places every card at once when a document opens, as before this rule.
    var placesNearCardsOnlyUntilLaidOut = true

    /// The longest the wait lasts: past it everything is placed whether or not TextKit reported the end of its layout (background layout
    /// can pause, in an inactive or covered window for one, and then the end never comes on its own).
    var fullLayoutWaitLimit: TimeInterval = 5
    private var awaitGeneration = 0

    func beginAwaitingFullLayout() {
        awaitsFullLayout = placesNearCardsOnlyUntilLaidOut && (textStorage?.length ?? 0) > 0
        guard awaitsFullLayout else { return }
        awaitGeneration += 1
        let generation = awaitGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + fullLayoutWaitLimit) { [weak self] in
            guard let self, self.awaitGeneration == generation, self.endAwaitingFullLayout() else { return }
            self.coordinator?.scheduleReposition()
        }
    }

    /// Ends the wait; true when it was waiting (the caller then places everything).
    func endAwaitingFullLayout() -> Bool {
        guard awaitsFullLayout else { return false }
        awaitsFullLayout = false
        return true
    }

    /// True while the overlays place only the cards near the screen (a live resize, or the wait for the first full layout). Scrolling
    /// then schedules a reposition (`TableOverlay`'s bounds observer): the cards a scroll brings into reach were parked, and only a
    /// reposition places them.
    var placesOnlyNearCards: Bool { (isLiveResizing && placesNearCardsOnlyDuringLiveResize) || awaitsFullLayout }

    /// How far the overlays place cards during a live resize and until the first full layout: the last character of the text a screen's
    /// height below the visible rect, the same reach as the CSV/TSV card views (`DiagramOverlay.updateTableViews`). Every width step
    /// throws the text's layout away, and placing a card asks for layout up to it; with contiguous layout (DW-024) placing the last card
    /// laid out the whole document on every step (5 fps on a long document with cards), and before the first screen of a document that
    /// opens. Text past this reach does not move what is on screen, so its cards wait (parked) for the end of the resize or of the first
    /// layout. Nil otherwise: everything is placed. Asking lays the text out that far. The wait for the first full layout also ends
    /// here once the whole text is found laid out, with or without TextKit's end-of-layout callback (anything that lays the text out
    /// itself, `scrollTarget` or `layoutProblems`, completes it without one).
    func placementReach() -> Int? {
        guard placesOnlyNearCards, let lm = layoutManager, let container = textContainer, let length = textStorage?.length else { return nil }
        if awaitsFullLayout, lm.firstUnlaidCharacterIndex() >= length {
            awaitsFullLayout = false
            if !placesOnlyNearCards { return nil }
        }
        let near = nearVisibleRect
        let origin = textContainerOrigin
        let glyphs = lm.glyphRange(forBoundingRect: near.offsetBy(dx: -origin.x, dy: -origin.y), in: container)
        guard glyphs.length > 0 else { return length }
        return lm.characterIndexForGlyph(at: NSMaxRange(glyphs) - 1)
    }

    /// The width of the text column that grids and cards are measured for. A document being opened is analysed before its view is in
    /// a window, at the text view's initial width (600 pt), which is never the column's: measuring the grids and CSV cards there was
    /// thrown away by the first reposition, which measured all of them again for the real column (25 grids twice on `bench.md`, and the
    /// rooms they reserve changed under the first screen). Until there is a window, the column it will most likely have: the readable
    /// width, which is the column in any window wider than it.
    var expectedColumnWidth: CGFloat {
        guard window != nil else { return max(200, maxContentWidth) }
        return max(200, bounds.width - textContainerInset.width * 2)
    }

    /// The visible rect and a screen's height (at least 200 pt) above and below it: where cards and grids are placed during a live
    /// resize, and where card views stay in the view hierarchy.
    var nearVisibleRect: NSRect {
        let visible = visibleRect
        return visible.insetBy(dx: 0, dy: -max(visible.height, 200))
    }

    /// Puts a card view into the text view, or takes it out. A layer-backed view is drawn into its own backing store whenever it needs
    /// display, on screen or not: with every card in the window, opening `bench.md` drew all of them at once (212 MB of surfaces, a
    /// 440 MB peak footprint), so only the cards near the screen are in it (`EditorCoordinator.updateCardAttachment`).
    func setCard(_ view: NSView, attached: Bool) {
        if attached, view.superview == nil { addSubview(view) }
        else if !attached, view.superview === self { view.removeFromSuperview() }
    }

    /// Lays out the rest of the text after a restyle during a live resize. TextKit pays dearly for an attribute edit made while the
    /// text past `placementReach` is not laid out: the next width step then generated the glyphs of most of the document again (0.7 s
    /// per step in a test window on `bench.md` scrolled to the middle, a 1–4 s freeze in the app), where laying out the rest at once
    /// costs about 15 ms. Only restyles call this (a grid or card whose room changed), not every width step.
    ///
    /// Tried again in E5a (2026-11-28-everyday-ops), on `bench.md` in the middle, a drag from 780 to 620 pt and back: laying out only
    /// as far as `placementReach` after the edit, or nothing, makes the layout of the text above the view 1,119 ms a step (median;
    /// 25 ms with this), so the layout of the rest stays, though it is past the reach.
    func finishLayoutAfterLiveResizeEdit() {
        guard isLiveResizing, placesNearCardsOnlyDuringLiveResize, let lm = layoutManager, let container = textContainer else { return }
        liveResizeFullLayouts += 1
        lm.ensureLayout(for: container)
    }
    /// Times a restyle during a live resize laid out the rest of the text (tests and probes).
    private(set) var liveResizeFullLayouts = 0

    /// Centres the column: the side inset, and the container's width (the view's width less both insets), set here only when it
    /// changes. With the container tracking the view, every width step set its size twice (AppKit with the old inset, then the new
    /// inset), and setting it threw the whole layout away even when the width came out the same; and a whole-point inset made the
    /// column 719 pt in every window an odd number of points wide, so a wide window re-wrapped the document on every other step of a
    /// resize. The inset is rounded to the backing pixel instead (half points on a Retina screen), so the column stays exactly the
    /// maximum width once the window is wider than it, and a width step there lays out nothing again.
    func updateInsets() {
        let width = bounds.width
        guard width > 0 else { return }
        let scale = max(1, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 1)
        let side = max(minSideInset, (((width - maxContentWidth) / 2) * scale).rounded() / scale)
        let inset = NSSize(width: side, height: 28)
        if textContainerInset != inset { textContainerInset = inset }
        if let container = textContainer {
            let column = max(0, width - 2 * side)
            if abs(container.size.width - column) > 0.001 { container.size = NSSize(width: column, height: container.size.height) }
        }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateInsets()                             // (the inset is rounded to the backing pixel: a 1× or 2× screen)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        coordinator?.appearanceDidChange()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        coordinator?.appearanceDidChange()
        coordinator?.applyChrome()                 // (the window may only exist now)
        coordinator?.watchForClosing(window)
    }

    // MARK: Scrolling

    /// Scrolls so the line holding `range.location` sits `margin` points below the top edge of the visible area, as far
    /// as the ends of the document allow.
    func scrollToTop(of range: NSRange, margin: CGFloat = 28, animated: Bool) {
        guard let scroll = enclosingScrollView, let target = scrollTarget(for: range, margin: margin) else { return }
        let clip = scroll.contentView
        let animate = animated && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if animate {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                clip.animator().setBoundsOrigin(target)
            }
        } else {
            clip.setBoundsOrigin(target)
        }
        scroll.reflectScrolledClipView(clip)
        // Diagram and image cards reserve their height after layout; if the line moved meanwhile, follow it
        // (unless the reader has already scrolled elsewhere).
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: animate ? 400_000_000 : 50_000_000)
            guard let self, abs(clip.bounds.origin.y - target.y) <= 1,
                  let settled = self.scrollTarget(for: range, margin: margin), abs(settled.y - target.y) > 1 else { return }
            clip.setBoundsOrigin(settled)
            scroll.reflectScrolledClipView(clip)
        }
    }

    private func scrollTarget(for range: NSRange, margin: CGFloat) -> NSPoint? {
        guard let lm = layoutManager, let storage = textStorage, let scroll = enclosingScrollView, storage.length > 0 else { return nil }
        let location = min(range.location, storage.length - 1)
        // The whole text is laid out first: the line's position needs everything above it, and the clamp below needs the text view's final
        // height (the layout is contiguous, DW-024: the height grows as layout proceeds).
        if let container = textContainer { lm.ensureLayout(for: container) }
        let used = lm.lineFragmentUsedRect(forGlyphAt: lm.glyphIndexForCharacter(at: location), effectiveRange: nil)
        let clip = scroll.contentView
        let lineY = used.minY + textContainerOrigin.y
        // A heading that already sits within a margin or two of the start just shows the top of the document.
        let y = lineY <= margin * 2 ? -clip.contentInsets.top : lineY - margin - clip.contentInsets.top
        let wanted = NSRect(x: clip.bounds.origin.x, y: y, width: clip.bounds.width, height: clip.bounds.height)
        return clip.constrainBoundsRect(wanted).origin
    }

    // MARK: Placeholder

    /// Times `draw(_:)` ran (tests and probes: when a width step is drawn).
    private(set) var drawCount = 0

    override func draw(_ dirtyRect: NSRect) {
        drawCount += 1
        super.draw(dirtyRect)
        // After the text, so the copy control covers whatever the first line of its card puts under it.
        (layoutManager as? DWLayoutManager)?.drawCodeCopyControls(in: dirtyRect, origin: textContainerOrigin)
        (layoutManager as? DWLayoutManager)?.drawDropMarker(in: dirtyRect, origin: textContainerOrigin)
        drawHostedCards(in: dirtyRect)
        guard string.isEmpty, !hasMarkedText(), let coordinator, let styler = coordinator.styler else { return }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: coordinator.typography.font(),
            .foregroundColor: styler.palette.marker.nsColor.withAlphaComponent(0.8),
        ]
        "Start writing…".draw(at: NSPoint(x: textContainerOrigin.x, y: textContainerOrigin.y), withAttributes: attrs)
    }

    /// The `[TOC]` cards in the text view are drawn here, in the text view's own backing store, each at its frame (`TOCCardView`
    /// has no drawing of its own, so no backing store of its own). After the text and everything else the text view draws: a card
    /// was a subview, above all of it.
    private func drawHostedCards(in dirtyRect: NSRect) {
        for case let card as TOCCardView in subviews where card.isDrawn {
            let frame = card.frame
            guard frame.insetBy(dx: 0, dy: -card.drawReach).intersects(dirtyRect) else { continue }
            NSGraphicsContext.saveGraphicsState()
            let move = NSAffineTransform()
            move.translateX(by: frame.minX, yBy: frame.minY)
            move.concat()
            card.drawCard(dirtyRect.offsetBy(dx: -frame.minX, dy: -frame.minY))
            NSGraphicsContext.restoreGraphicsState()
            hostedCardDraws += 1
        }
    }

    /// Cards drawn by `drawHostedCards` since the text view was made (tests).
    private(set) var hostedCardDraws = 0
    /// Each rectangle a card drawn by the text view asked to have drawn again (tests).
    var onCardInvalidated: ((NSRect) -> Void)?

    /// A card the text view draws changed its picture, its place or whether it shows: `rect` (the text view's coordinates) is
    /// drawn again.
    func cardNeedsDisplay(in rect: NSRect) {
        setNeedsDisplay(rect)
        onCardInvalidated?(rect)
    }

    /// Fold chevrons and chips are drawn here, before the text: they reach into the margins, outside the layout manager's clip.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        (layoutManager as? DWLayoutManager)?.drawFoldControls(in: rect, origin: textContainerOrigin)
    }

    override func didChangeText() {
        super.didChangeText()
        if !isApplyingGridEdit { gridTypingKey = nil }
        if string.utf16.count <= 1 { needsDisplay = true }
    }

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok { coordinator?.tableOverlay?.scheduleHandOff() }
        return ok
    }

    // MARK: Applying edits

    /// Applies a computed edit through the text system so that undo, the delegate and SwiftUI all see it.
    func apply(_ edit: TextEdit, scrollToSelection: Bool = true) {
        guard shouldChangeText(in: edit.range, replacementString: edit.replacement) else { return }
        textStorage?.replaceCharacters(in: edit.range, with: edit.replacement)
        didChangeText()
        setSelectedRange(edit.selection)
        if scrollToSelection { scrollRangeToVisible(edit.selection) }
    }

    /// Replaces the Markdown of the grid table that starts at `tableStart` — the one write path for everything done in a
    /// grid. Undo is registered by hand so that a run of keystrokes in one cell (`coalesceKey`) is a single step and
    /// every structural change (add row, move column …) is its own.
    func applyTableText(tableStart: Int, markdown: String, undoName: String, coalesceKey: AnyHashable? = nil) {
        guard let storage = textStorage, let analysis = coordinator?.analysis, analysis.length == storage.length,
              let block = analysis.tables.first(where: { $0.isGrid && $0.range.location == tableStart }) else { return }
        let old = (string as NSString).substring(with: block.range)
        guard old != markdown else { return }
        let um = undoManager
        let undoing = um?.isUndoing == true || um?.isRedoing == true
        let continuing = coalesceKey != nil && coalesceKey == gridTypingKey && !undoing
        um?.disableUndoRegistration()
        isApplyingGridEdit = true
        var applied = false
        if shouldChangeText(in: block.range, replacementString: markdown) {
            storage.replaceCharacters(in: block.range, with: markdown)
            didChangeText()
            applied = true
        }
        isApplyingGridEdit = false
        um?.enableUndoRegistration()
        guard applied else { return }
        if !continuing {
            let payload: [String: Any] = ["start": tableStart, "text": old, "name": undoName]
            um?.registerUndo(withTarget: self, selector: #selector(dwUndoTableEdit(_:)), object: payload as NSDictionary)
            um?.setActionName(undoName)
        }
        gridTypingKey = undoing ? nil : coalesceKey
    }

    /// Undo/redo of `applyTableText`: puts the remembered Markdown back (which registers the opposite action).
    @objc func dwUndoTableEdit(_ payload: Any?) {
        guard let d = payload as? [String: Any], let start = d["start"] as? Int, let text = d["text"] as? String else { return }
        gridTypingKey = nil
        applyTableText(tableStart: start, markdown: text, undoName: (d["name"] as? String) ?? "Table Edit")
    }

    func perform(_ command: FormatCommand) {
        guard let edit = Formatter.apply(command, to: string, selection: selectedRange()) else { NSSound.beep(); return }
        apply(edit)
    }

    // MARK: Actions (menu items / shortcuts reach these via the responder chain)

    @objc func dwApplyFormat(_ sender: Any?) {
        guard let box = sender as? FormatCommandBox else { return }
        perform(box.command)
    }

    /// Table commands from the Format menu when the caret is in a table whose Markdown is showing.
    @objc func dwTableCommand(_ sender: Any?) {
        guard let box = sender as? TableCommandBox, let overlay = coordinator?.tableOverlay else { NSSound.beep(); return }
        overlay.perform(box.command, atOffset: selectedRange().location)
    }

    /// Edit ▸ Copy Code Block (⇧⌘C): the code of the block the caret is in.
    @objc func dwCopyCodeBlock(_ sender: Any?) { coordinator?.copyCodeBlockAtCaret() }

    /// Edit ▸ Go to Footnote / Back to Footnote Reference (no shortcut): the jumps a ⌘-click makes, from the caret.
    @objc func dwGoToFootnote(_ sender: Any?) { coordinator?.goToFootnote() }
    @objc func dwBackToFootnoteReference(_ sender: Any?) { coordinator?.backToFootnoteReference() }

    /// VoiceOver's actions menu offers Copy Code Block while the caret is in a code block, for anyone who cannot see or point at
    /// the drawn control.
    override func accessibilityCustomActions() -> [NSAccessibilityCustomAction]? {
        var actions = super.accessibilityCustomActions() ?? []
        if coordinator?.hasCodeBlockAtCaret == true {
            actions.append(NSAccessibilityCustomAction(name: "Copy Code Block") { [weak self] in
                MainActor.assumeIsolated { self?.coordinator?.copyCodeBlockAtCaret() ?? false }
            })
        }
        if coordinator?.canGoToFootnote == true {
            actions.append(NSAccessibilityCustomAction(name: "Go to Footnote") { [weak self] in
                MainActor.assumeIsolated { self?.coordinator?.goToFootnote() ?? false }
            })
        }
        if coordinator?.canGoBackToFootnoteReference == true {
            actions.append(NSAccessibilityCustomAction(name: "Back to Footnote Reference") { [weak self] in
                MainActor.assumeIsolated { self?.coordinator?.backToFootnoteReference() ?? false }
            })
        }
        return actions.isEmpty ? nil : actions
    }

    // Folding (View menu): the commands live on the coordinator, which owns the fold state.
    @objc func dwFold(_ sender: Any?) { coordinator?.foldAtCaret() }
    @objc func dwUnfold(_ sender: Any?) { coordinator?.unfoldAtCaret() }
    @objc func dwFoldAll(_ sender: Any?) { coordinator?.foldAll() }
    @objc func dwUnfoldAll(_ sender: Any?) { coordinator?.unfoldAll() }
    @objc func dwFoldToLevel(_ sender: Any?) {
        guard let box = sender as? FoldLevelBox else { return }
        coordinator?.fold(toLevel: box.level)
    }

    @objc func dwIndent(_ sender: Any?) { apply(ListEditing.indent(in: string, selection: selectedRange(), outdent: false)) }
    @objc func dwOutdent(_ sender: Any?) { apply(ListEditing.indent(in: string, selection: selectedRange(), outdent: true)) }

    // MARK: Caret movement over folds (R14)

    /// Arrow keys (with ⌥ and ⌘), Page Up/Down and their Shift forms: run the command, then, if the end that moved landed in
    /// folded text, step it to the nearest visible position in the direction of travel.
    override func doCommand(by selector: Selector) {
        guard let coordinator, coordinator.isCaretMovement(selector), !hasMarkedText() else { super.doCommand(by: selector); return }
        let before = selectedRange()
        coordinator.isMovingCaret = true
        super.doCommand(by: selector)
        coordinator.snapCaretOverFolds(from: before, after: selector)
        coordinator.isMovingCaret = false
    }

    // MARK: Smart keys

    /// Backspace / forward-delete next to a grid table go into the table instead of merging text with its hidden source, and next
    /// to a fold they open it instead of joining a visible line to hidden text.
    override func deleteBackward(_ sender: Any?) {
        if guardDelete(backwards: true) { return }
        super.deleteBackward(sender)
    }

    override func deleteForward(_ sender: Any?) {
        if guardDelete(backwards: false) { return }
        super.deleteForward(sender)
    }

    // Word and line deletes would eat the hidden newline next to a table (or a fold) just the same.
    override func deleteWordBackward(_ sender: Any?) { if !guardDelete(backwards: true, byWord: true) { super.deleteWordBackward(sender) } }
    override func deleteToBeginningOfLine(_ sender: Any?) { if !guardDelete(backwards: true) { super.deleteToBeginningOfLine(sender) } }
    override func deleteToBeginningOfParagraph(_ sender: Any?) { if !guardDelete(backwards: true) { super.deleteToBeginningOfParagraph(sender) } }
    override func deleteBackwardByDecomposingPreviousCharacter(_ sender: Any?) { if !guardDelete(backwards: true) { super.deleteBackwardByDecomposingPreviousCharacter(sender) } }
    override func deleteWordForward(_ sender: Any?) { if !guardDelete(backwards: false, byWord: true) { super.deleteWordForward(sender) } }
    override func deleteToEndOfLine(_ sender: Any?) { if !guardDelete(backwards: false) { super.deleteToEndOfLine(sender) } }
    override func deleteToEndOfParagraph(_ sender: Any?) { if !guardDelete(backwards: false) { super.deleteToEndOfParagraph(sender) } }

    /// `byWord`: the word delete skips punctuation and line breaks, so it can reach hidden text from further than the line's edge.
    private func guardDelete(backwards: Bool, byWord: Bool = false) -> Bool {
        coordinator?.openFoldInsteadOfDeleting(backwards: backwards, byWord: byWord) == true || guardTableDelete(backwards: backwards)
    }

    private func guardTableDelete(backwards: Bool) -> Bool {
        guard !hasMarkedText(), selectedRange().length == 0 else { return false }
        return coordinator?.tableOverlay?.enterTable(adjacentToCaret: selectedRange().location, backwards: backwards) == true
    }

    override func insertNewline(_ sender: Any?) {
        coordinator?.openFoldBeforeReturn()
        if !hasMarkedText(), let edit = FenceEditing.returnEdit(in: string, selection: selectedRange()) {
            // Return on a freshly opened fence steps into its empty body; nothing is inserted.
            setSelectedRange(edit.selection)
            scrollRangeToVisible(edit.selection)
        } else if !hasMarkedText(), let edit = ListEditing.returnKey(in: string, selection: selectedRange()) {
            apply(edit)
        } else {
            super.insertNewline(sender)
        }
    }

    /// Typing the third backtick at the start of a line closes the code fence for you.
    override func insertText(_ string: Any, replacementRange: NSRange) {
        let typed = (string as? String) ?? (string as? NSAttributedString)?.string
        let sel = selectedRange()
        let atCaret = replacementRange.location == NSNotFound || (replacementRange.length == 0 && replacementRange.location == sel.location)
        if !hasMarkedText(), atCaret, let typed, let edit = FenceEditing.autoCloseEdit(typing: typed, in: self.string, selection: sel) {
            apply(edit)
        } else {
            super.insertText(string, replacementRange: replacementRange)
        }
    }

    override func insertTab(_ sender: Any?) {
        if !hasMarkedText(), shouldHandleTabAsIndent() { dwIndent(sender) } else { super.insertTab(sender) }
    }

    override func insertBacktab(_ sender: Any?) {
        if !hasMarkedText(), shouldHandleTabAsIndent() { dwOutdent(sender) } else { super.insertBacktab(sender) }
    }

    private func shouldHandleTabAsIndent() -> Bool {
        let sel = selectedRange()
        if sel.length > 0, (string as NSString).substring(with: sel).contains("\n") { return true }
        return ListEditing.isListLine(in: string, selection: sel)
    }

    /// Images on the pasteboard are saved next to the document and linked (DW-002); the coordinator takes the paste or leaves it to
    /// the code below. Paste and Match Style and rich-text paste are other commands and never come here.
    override func paste(_ sender: Any?) {
        if coordinator?.pasteImages() == true { return }
        pasteOtherThanImages(sender)
    }

    /// Edit ▸ Paste is available for an image-only pasteboard too: the text view alone cannot read one and would disable it.
    override func validateUserInterfaceItem(_ item: any NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(NSText.paste(_:)), coordinator?.canPasteImages() == true { return true }
        if item.action == #selector(dwGoToFootnote(_:)) { return coordinator?.canGoToFootnote == true }
        if item.action == #selector(dwBackToFootnoteReference(_:)) { return coordinator?.canGoBackToFootnoteReference == true }
        return super.validateUserInterfaceItem(item)
    }

    /// Pasting a URL over selected text turns the selection into a link.
    private func pasteOtherThanImages(_ sender: Any?) {
        let sel = selectedRange()
        let pasteboard = coordinator?.imagePasteboard ?? .general
        if sel.length > 0, let s = pasteboard.string(forType: .string), Formatter.looksLikeURL(s),
           !(string as NSString).substring(with: sel).contains("\n") {
            let text = (string as NSString).substring(with: sel)
            let link = "[\(text)](\(s.trimmingCharacters(in: .whitespacesAndNewlines)))"
            apply(TextEdit(range: sel, replacement: link, selection: NSRange(location: sel.location + link.utf16.count, length: 0)))
            return
        }
        super.paste(sender)
    }

    // MARK: Dropping images (DW-002)

    // An image drag (image files, file promises, image data: `ImagePasteRule`, in a place R5 allows) is handled by the coordinator;
    // AppKit refuses image data outright, and would insert a file's path as text. Every other drag, text dragged within the editor
    // included, goes to AppKit unchanged.

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        coordinator?.imageDragOperation(sender) ?? super.draggingEntered(sender)
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        guard let operation = coordinator?.imageDragOperation(sender) else { return super.draggingUpdated(sender) }
        // AppKit scrolls for a text drag near the edge; an image drag does not go through `super`, so it scrolls here.
        if let event = NSApp.currentEvent, event.type == .leftMouseDragged { _ = autoscroll(with: event) }
        return operation
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        coordinator?.setDropMarker(nil)
        super.draggingExited(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        coordinator?.isImageDrag(sender) == true ? true : super.prepareForDragOperation(sender)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        coordinator?.performImageDrop(sender) ?? super.performDragOperation(sender)
    }

    override func concludeDragOperation(_ sender: (any NSDraggingInfo)?) {
        coordinator?.setDropMarker(nil)
        super.concludeDragOperation(sender)
    }

    // MARK: Mouse

    /// The task whose checkbox is under `point` (text view coordinates): the drawn square while the `- [ ] ` source is
    /// hidden, otherwise the raw `[ ]` characters.
    func taskBox(at point: NSPoint) -> TaskBox? {
        guard coordinator?.sourceMode != true, let analysis = coordinator?.analysis, let lm = layoutManager, let tc = textContainer else { return nil }
        return taskBox(atPoint: point, index: characterIndexForInsertion(at: point), analysis: analysis, layout: lm, container: tc)
    }

    private func taskBox(atPoint point: NSPoint, index: Int, analysis: MarkdownAnalysis, layout lm: NSLayoutManager, container tc: NSTextContainer) -> TaskBox? {
        let origin = textContainerOrigin
        if let drawn = lm as? DWLayoutManager, let box = analysis.taskBox(onLine: analysis.lineIndex(at: index)), let prefix = box.prefix,
           textStorage?.attribute(.dwCheckbox, at: prefix.location, effectiveRange: nil) != nil {
            guard var rect = drawn.checkboxRect(forCharacterAt: prefix.location) else { return nil }
            rect.origin.x += origin.x; rect.origin.y += origin.y
            return rect.insetBy(dx: -4, dy: -4).contains(point) ? box : nil
        }
        guard let box = analysis.taskBox(at: index) else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: box.range, actualCharacterRange: nil)
        var rect = lm.boundingRect(forGlyphRange: glyphs, in: tc)
        rect.origin.x += origin.x; rect.origin.y += origin.y
        return rect.insetBy(dx: -4, dy: -3).contains(point) ? box : nil
    }

    // MARK: Fold controls

    private var foldTrackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = foldTrackingArea { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        foldTrackingArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        super.mouseMoved(with: event)
        coordinator?.pointerMoved(to: convert(event.locationInWindow, from: nil))
    }

    /// A key press, a key equivalent included, closes the footnote popover (R10). (A scroll closes it through the clip view's bounds
    /// notification, so this view keeps AppKit's responsive scrolling; keys typed elsewhere in the window go through the coordinator's
    /// key monitor.)
    override func keyDown(with event: NSEvent) {
        coordinator?.closeFootnotePopover()
        super.keyDown(with: event)
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        coordinator?.closeFootnotePopover()
        return super.performKeyEquivalent(with: event)
    }

    override func mouseExited(with event: NSEvent) {
        super.mouseExited(with: event)
        coordinator?.pointerLeft()
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        // A click on a code card's copy control copies the block and does nothing else: the caret and the selection stay.
        if coordinator?.handleCopyControlClick(at: point, clickCount: event.clickCount) == true { return }
        // A click on a chevron or a ⋯ chip folds or unfolds without touching the selection.
        if let header = coordinator?.foldControl(at: point) {
            if event.clickCount == 1 {
                if window?.firstResponder !== self { window?.makeFirstResponder(self) }
                coordinator?.toggleFold(headerLine: header.firstLine)
            }
            return
        }
        if coordinator?.tableOverlay?.focusNearestCell(atTextViewPoint: point) == true { return }
        if let analysis = coordinator?.analysis, let lm = layoutManager, let tc = textContainer {
            let index = characterIndexForInsertion(at: point)
            if event.clickCount == 1, let box = taskBox(atPoint: point, index: index, analysis: analysis, layout: lm, container: tc) {
                // Keep the caret where it was: moving it into the hidden `- [ ] ` would reveal the source.
                if window?.firstResponder !== self { window?.makeFirstResponder(self) }
                apply(ListEditing.toggleTask(in: string, box: box.range, keeping: selectedRange()), scrollToSelection: false)
                return
            }
            // ⌘-click on a footnote reference or a numbered note's label jumps between them (R9), before the link branch.
            if event.modifierFlags.contains(.command), event.clickCount == 1, coordinator?.handleFootnoteClick(at: point) == true { return }
            if event.modifierFlags.contains(.command), let link = analysis.link(at: index) {
                coordinator?.open(destination: link.destination)
                return
            }
        }
        // A click or drag is caret movement: where it leaves the start of the selection in folded text (the blank page below a
        // document whose end is folded) it steps over the fold like the arrow keys, instead of opening it.
        coordinator?.isMovingCaret = true
        super.mouseDown(with: event)
        coordinator?.isMovingCaret = false
        coordinator?.snapSelectionAfterMouse()
    }
}

extension NSView {
    /// A card left where it was during a live resize (past `EditorTextView.placementReach`) is parked out of sight, so it never shows
    /// at a stale place; placing it shows it again. Kept apart from `isHidden`, which means folded away or "Markdown showing" and
    /// decides the room a card reserves (and hiding a view takes the keyboard from a grid that has it).
    var isParked: Bool {
        get { alphaValue == 0 }
        set {
            let alpha: CGFloat = newValue ? 0 : 1
            if alphaValue != alpha { alphaValue = alpha }
        }
    }
}

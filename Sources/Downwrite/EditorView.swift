import SwiftUI
import AppKit
import DownwriteCore

struct EditorSettings: Equatable {
    var font: FontChoice
    var size: Double
    var lineHeight: Double
    var width: Double
    var spellCheck: Bool = false
    /// Colour themes (`ThemeCatalog` ids) used while the editor is light / dark.
    var lightTheme: String = ThemeCatalog.defaultLightID
    var darkTheme: String = ThemeCatalog.defaultDarkID
    /// `ThemeStore.revision`: changes when imported themes are added, replaced or removed, so editors repaint.
    var themeRevision = 0
}

/// SwiftUI wrapper around the AppKit editor.
struct EditorView: NSViewRepresentable {
    @Binding var text: String
    var settings: EditorSettings
    var fileURL: URL?
    /// Feeds the table-of-contents sidebar.
    var toc: TOCModel?
    /// Feeds the status pill's word count.
    var stats: DocumentStatsModel?
    /// Whether the footnote commands of the Edit menu have something to act on; nil when no menu is attached.
    var footnoteMenu: FootnoteMenuState?
    /// Shows the raw Markdown like a plain text editor (nothing hidden, no tables, diagrams or checkboxes drawn).
    var sourceMode = false

    func makeCoordinator() -> EditorCoordinator { EditorCoordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let (scroll, textView) = EditorTextView.make()
        context.coordinator.toc = toc
        context.coordinator.statsModel = stats
        context.coordinator.footnoteMenu = footnoteMenu
        context.coordinator.attach(scroll: scroll, textView: textView, settings: settings, initialText: text, sourceMode: sourceMode)
        context.coordinator.fileURL = fileURL
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        noteRender(\.editorUpdates)
        context.coordinator.text = $text
        context.coordinator.fileURL = fileURL
        context.coordinator.toc = toc
        context.coordinator.statsModel = stats
        context.coordinator.footnoteMenu = footnoteMenu
        context.coordinator.update(text: text, settings: settings, sourceMode: sourceMode)
    }
}

/// Owns the analysis → styling → overlay pipeline for one editor.
@MainActor
final class EditorCoordinator: NSObject, NSTextViewDelegate, NSLayoutManagerDelegate {
    var text: Binding<String>
    var fileURL: URL? {
        didSet {
            guard fileURL != oldValue else { return }
            watchedDate = Self.modificationDate(of: fileURL)
            refreshPreviewBase()
        }
    }

    /// The document's folder is what relative image paths mean, so when the document gets a URL (SwiftUI hands it over after the view is
    /// made) or a different one (it was moved with its images, or saved elsewhere) the cards are rendered again from it, without
    /// waiting for the next edit.
    private func refreshPreviewBase() {
        guard let overlay, styler != nil, textView != nil else { return }
        overlay.baseURL = fileURL?.deletingLastPathComponent()
        overlay.sync(blocks: sourceMode ? [] : analysis.previewBlocks, style: htmlStyle, tableStyle: tableCardStyle)
    }
    private(set) weak var textView: EditorTextView?
    private weak var scroll: NSScrollView?
    private(set) var analysis = MarkdownAnalyzer.analyze("")
    private(set) var styler: MarkdownStyler!
    private(set) var overlay: DiagramOverlay!
    private(set) var tableOverlay: TableOverlay!
    /// Display formulas' cards (`MathOverlay.swift`, `EditorMath.swift`).
    private(set) var mathOverlay: MathOverlay!
    private(set) var tocOverlay: TOCCardOverlay!
    /// First line of the grid table that is currently shown as Markdown source (chosen with "Edit as Markdown").
    /// Ends as soon as the caret leaves the table.
    private(set) var sourceTableFirstLine: Int?
    let typography = Typography()
    /// The table-of-contents sidebar's model; nil when no sidebar is attached.
    var toc: TOCModel? {
        didSet {
            guard toc !== oldValue else { return }
            oldValue?.onSelect = nil
            toc?.onSelect = { [weak self] id in self?.revealHeading(at: id) }
            scheduleTOCPublish()
        }
    }

    /// The status pill's model (`EditorStats.swift`); nil when no pill is attached. A new one is counted for at once.
    var statsModel: DocumentStatsModel? {
        didSet { if statsModel !== oldValue { scheduleStatsCount(after: 0) } }
    }
    /// How long typing must pause before the document is counted again, the pending count, the generation that tells a count made
    /// before the last edit from a current one, how the text is counted (a seam: tests count the calls) and how many counts started.
    var statsDelay: TimeInterval = 0.2
    var statsTimer: DispatchWorkItem?
    var statsGeneration = 0
    var statsCount: @Sendable (String) -> DocumentStats = { EditorCoordinator.countStats($0) }
    var statsCountsStarted = 0

    /// The source view: raw Markdown in a plain monospaced style, nothing hidden and no overlays (see `setSourceMode`).
    private(set) var sourceMode = false

    /// Which headings and list items are folded in this window (see `EditorFolding.swift`): in memory only, one per window.
    /// Change it with `setFoldState`, which also updates what is drawn.
    var foldState = FoldState()
    /// The text `analysis` was made from, so the folds can be carried through the next change by diffing (R18).
    var analyzedText = ""
    /// What a command with nothing to act on does (the system beep; tests listen instead).
    var beep: () -> Void = { NSSound.beep() }
    /// Told each rectangle (text view coordinates) the copy controls ask to have redrawn; tests listen to prove that moving the
    /// pointer or the caret redraws nothing but the controls.
    var onCopyControlInvalidated: ((NSRect) -> Void)?
    /// Where Copy Code Block puts the code. Tests use a private named pasteboard so the person's clipboard is left alone.
    var codeCopyPasteboard = NSPasteboard.general
    /// The pasteboard Edit ▸ Paste reads for what Downwrite handles itself (a URL over a selection, and pasted images). Tests use a
    /// private named pasteboard so the person's clipboard is left alone.
    var imagePasteboard = NSPasteboard.general
    /// Names a pasted image (`image-YYYYMMDD-HHMMSS`) from this clock and time zone. Tests fix them.
    var imageClock: () -> Date = { Date() }
    var imageTimeZone: TimeZone = .current
    /// The size the preview and the export accept. A test lowers it instead of making a huge image.
    var imageMaxBytes = ImageLoader.maxEmbeddedBytes
    /// Reads, converts and writes one image (source, document folder, now, time zone, size cap); it runs off the main thread. A
    /// test swaps in a slow one.
    var imagePrepare: @Sendable (ImageSource, URL, Date, TimeZone, Int) throws -> PreparedImage = {
        try ImageIntake.prepare($0, documentFolder: $1, now: $2, timeZone: $3, maxBytes: $4)
    }
    /// Shows the sheet that says what happened to an image (R21, R22). Tests record the title and message instead.
    var onImageNotice: ((_ title: String, _ message: String) -> Void)?
    /// Asks the person to save an untitled document first (R17); returns the saved file, or nil if they cancelled. nil here means
    /// the standard sheet (see `EditorImages.swift`).
    var requestSave: (() async -> URL?)?
    /// How a dragged-in file promise is received (see `PromisedFiles`): AppKit's, except in tests.
    var promiseStarter: PromisedFiles.Starter = PromisedFiles.appKit
    /// Paste and drop jobs: a serial queue (the tail), and the ones still waiting or running.
    var imageQueueTail: Task<Void, Never>?
    var pendingImageJobs: [ImageJob] = []
    var nextImageJobID = 0
    var imageWindowClosed = false
    var imageCloseObserver: NSObjectProtocol?
    /// How long the tick stays on a copied block's control (a test shortens it).
    var codeCopyTickDuration: TimeInterval = 1.5
    var codeCopyTickTimer: Timer?
    /// Told the message of each "Copied code block" announcement (the accessibility notification itself cannot be observed).
    var onAnnouncement: ((String) -> Void)?
    /// The callout the selection touches (an index into `analysis.callouts`), so entering one can be announced (see `EditorCallouts.swift`).
    var activeCallout: Int?
    /// Footnotes (`EditorFootnotes.swift`): the Edit menu's state, the hover popover and its seams. Tests set the delay and the grace
    /// to 0 (the popover shows and closes at once) and listen to `onFootnotePopover` (the text shown, nil when it closes).
    var footnoteMenu: FootnoteMenuState? { didSet { if footnoteMenu !== oldValue { scheduleFootnoteMenuPublish() } } }
    var footnoteMenuPublishScheduled = false
    var footnotePopoverDelay: TimeInterval = 0.5
    var footnotePopoverGrace: TimeInterval = 0.3
    var onFootnotePopover: ((String?) -> Void)?
    var footnoteHoverTimer: Timer?
    var hoveredFootnote: Int?
    var footnotePopover: NSPopover?
    var footnotePopoverReference: Int?
    /// While the popover shows: the window losing key status, the clip view scrolling (any scroll, programmatic ones too) and any key
    /// press in the app close it.
    var footnoteResignObserver: NSObjectProtocol?
    var footnoteScrollObserver: NSObjectProtocol?
    var footnoteKeyMonitor: Any?
    /// Where the pointer is, in screen coordinates (a seam: tests put it inside or outside the popover).
    var footnotePointerLocation: () -> NSPoint = { NSEvent.mouseLocation }
    /// True while a caret-movement command runs: the selection it leaves may sit in hidden text, which `snapCaretOverFolds`
    /// then steps over, instead of the fold being opened.
    var isMovingCaret = false

    private(set) var settings: EditorSettings?
    var preview = PreviewState()
    /// The markers hidden in the storage as it was last styled (indices into `analysis.markers`).
    var lastHidden = Set<Int>()
    /// What the storage was last fully styled with (nil in the source view): an edit is restyled line by line only when it is unchanged.
    var styledStamp: StyleStamp?
    /// Test seams (EditorIncrementalStyle.swift): turn the line-by-line restyle of an edit off, count which path edits took, and time
    /// the restyle step of an edit (the closure runs it).
    var incrementalRestyleEnabled = true
    var incrementalRestyles = 0
    var fullRestyles = 0
    var restyleTimer: ((() -> Void) -> Void)?
    /// Why the last edit was restyled in full (nil after a line-by-line restyle); for tests.
    var lastFullRestyleReason: String?
    /// The lines the last line-by-line restyle styled; for tests.
    var lastDirtyLines: IndexSet?
    /// The characters edited in the storage since `analyzedText` was read (EditorIncrementalStyle.swift).
    var editedSinceStyle = EditTracker()
    /// The incremental analysis (EditorIncrementalAnalysis.swift): the switch (from the defaults, read once), the state the next edit
    /// starts from, and for tests which path each analysis took, why the last one was full, and a check of every incremental result
    /// against a full analysis (`verifyIncrementalAnalysis`, never on in the app).
    var incrementalAnalysisEnabled = EditorCoordinator.incrementalAnalysisDefault
    var analysisState: AnalysisState?
    var incrementalAnalyses = 0
    var fullAnalyses = 0
    var lastAnalysisFallback: String?
    var verifyIncrementalAnalysis = false
    var onIncrementalAnalysisMismatch: ((String, TextEdit) -> Void)?
    /// The safety net (EditorReconcile.swift): a full analysis off the main thread once typing pauses after an incremental one.
    var reconcileDelay: TimeInterval = 0.3
    var reconcileAnalyze: @Sendable (String) -> AnalysisState = { IncrementalAnalysis.analyzeFully($0) }
    var reconcileTimer: DispatchWorkItem?
    var reconcileGeneration = 0
    var incrementalSinceFull = false
    var adoptedAnalysis: AnalysisState?
    var reconcilesStarted = 0
    var reconciliations = 0
    var reconcileMismatches = 0
    var reconcileDiscarded = 0
    var onReconcileMismatch: (([String]) -> Void)?
    /// Tests only: changes an incremental result before the editor uses it (to see the safety net put it right).
    var corruptIncrementalAnalysis: ((inout MarkdownAnalysis) -> Void)?
    var storageEditObserver: NSObjectProtocol?
    /// True from the start of `reanalyze` to its restyle: the overlays' syncs can report new heights then, keyed by the new lines while
    /// `preview` still holds the old ones, so those restyles wait for the one at the end (which reads the new heights).
    var isReanalyzing = false
    private var heightsChangedDuringAnalysis = false
    /// Attribute-only edits of the storage made while `isReanalyzing` (none is expected): any makes the restyle a full one.
    var styleWritesDuringAnalysis = 0
    var isStyling = false
    private var repositionScheduled = false
    /// A width change's math restyle is waiting for the next turn of the run loop (`scheduleMathColumnCheck`, EditorMath.swift).
    var mathColumnCheckScheduled = false
    private var tocPublishScheduled = false
    private var tableOfContents = TableOfContents(headings: [])
    private var debounce: DispatchWorkItem?
    /// Modification date of the file on disk as last seen by `checkForExternalChange`.
    private var watchedDate: Date?
    private var fileTimer: Timer?
    private var activationObserver: NSObjectProtocol?

    init(text: Binding<String>) {
        self.text = text
        super.init()
    }

    deinit {
        for observer in [imageCloseObserver, closeObserver, storageEditObserver, activationObserver].compactMap({ $0 }) {
            NotificationCenter.default.removeObserver(observer)
        }
        fileTimer?.invalidate()
        footnoteHoverTimer?.invalidate()
        for observer in [footnoteResignObserver, footnoteScrollObserver].compactMap({ $0 }) { NotificationCenter.default.removeObserver(observer) }
        if let monitor = footnoteKeyMonitor { NSEvent.removeMonitor(monitor) }
        if let popover = footnotePopover, Thread.isMainThread { MainActor.assumeIsolated { popover.close() } }
    }

    // MARK: Setup

    func attach(scroll: NSScrollView, textView tv: EditorTextView, settings s: EditorSettings, initialText: String, sourceMode: Bool = false) {
        self.sourceMode = sourceMode
        self.scroll = scroll
        textView = tv
        tv.coordinator = self
        tv.delegate = self
        tv.layoutManager?.delegate = self
        // Contiguous layout (DW-024): with non-contiguous layout AppKit re-estimated the height of the text after every insertion, and the
        // view dipped by a line and came back inside the keystroke. The cost is laying out the text before the caret the first time the
        // end of a long document is reached (`TypingStabilityTests`, `StylerTests.testReachingTheEndOfALongDocumentCostsLittle`).
        tv.layoutManager?.allowsNonContiguousLayout = false
        applySettings(s)
        styler = MarkdownStyler(typography: typography, palette: currentPalette(for: tv.effectiveAppearance))
        refreshCopyControlStyle()
        overlay = DiagramOverlay(textView: tv, palette: styler.palette)
        overlay.onReservedHeightsChanged = { [weak self] in self?.reservedHeightsChanged() }
        tableOverlay = TableOverlay(coordinator: self, textView: tv)
        tableOverlay.onReservedHeightsChanged = { [weak self] in self?.reservedHeightsChanged() }
        mathOverlay = MathOverlay(textView: tv, palette: styler.palette)
        mathOverlay.onReservedHeightsChanged = { [weak self] in self?.reservedHeightsChanged() }
        tocOverlay = TOCCardOverlay(coordinator: self, textView: tv)
        tv.string = initialText
        tv.beginAwaitingFullLayout()               // (cards far below wait for TextKit's first full layout: `placementReach`)
        observeStorageEdits()
        applyChrome()
        reanalyze()
        scheduleStatsCount(after: 0)               // (the pill is right when the window opens, before any key)
        startWatchingFile()
        watchForClosing(tv.window)                 // (when the view is already in its window; otherwise `viewDidMoveToWindow` does it)
    }

    private func applySettings(_ s: EditorSettings) {
        settings = s
        typography.update(choice: s.font, size: CGFloat(s.size), lineHeight: CGFloat(s.lineHeight), readableWidth: CGFloat(s.width))
        textView?.maxContentWidth = CGFloat(s.width)
        textView?.isContinuousSpellCheckingEnabled = s.spellCheck
    }

    func update(text newText: String, settings s: EditorSettings, sourceMode wanted: Bool? = nil) {
        guard let tv = textView else { return }
        if let wanted, wanted != sourceMode { setSourceMode(wanted) }
        var textChanged = false, settingsChanged = false
        if !Self.sameUnits(tv.string, newText) {
            applyExternalText(newText)
            textChanged = true
        }
        if s != settings {
            applySettings(s)
            _ = refreshPalette()                      // a different light/dark theme may have been chosen
            settingsChanged = true
        }
        // (A change of settings alone shows the same text another way: `refreshLook` keeps the analysis.)
        if textChanged { reanalyze() } else if settingsChanged { refreshLook() }
    }

    /// Switches between the formatted editor and the source view. The text, the caret and undo are untouched; only what
    /// is drawn changes: the source view restyles everything plain and removes the table grids and diagram/image cards.
    func setSourceMode(_ on: Bool) {
        guard on != sourceMode, let tv = textView else { return }
        sourceMode = on
        let selection = tv.selectedRange()
        // A grid cell that has the keyboard goes away with the grids (its text is already in the document).
        if tableOverlay.hasFocus { tv.window?.makeFirstResponder(tv) }
        sourceTableFirstLine = nil
        refreshLook()                             // (the same text drawn another way: nothing is analysed)
        tv.setSelectedRange(selection)
        tv.scrollRangeToVisible(selection)
    }

    // MARK: Changes from outside

    /// The document's text changed underneath the editor (the file was reloaded after another app rewrote it). Applies the
    /// smallest replacement instead of resetting the whole text, so the scroll position and the caret stay where they were.
    /// The undo history is dropped: its entries refer to offsets in text that no longer exists.
    private func applyExternalText(_ newText: String) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        guard let edit = TextDiff.replacement(from: tv.string, to: newText) else { return }
        let selection = tv.selectedRange()
        moveImagePlaces(through: edit.range, inserted: edit.replacement.utf16.count)      // a paste or drop at work keeps its place (R20)
        isStyling = true
        tv.undoManager?.disableUndoRegistration()
        storage.replaceCharacters(in: edit.range, with: edit.replacement)
        tv.undoManager?.enableUndoRegistration()
        tv.undoManager?.removeAllActions()
        tv.setSelectedRange(TextDiff.map(selection, through: edit))
        isStyling = false
        scheduleStatsCount(after: 0)               // (a reload is one change, not typing: count it at once)
    }

    private static func modificationDate(of url: URL?) -> Date? {
        guard let url else { return nil }
        return (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
    }

    /// Looks for the file being changed by another process (an editor, a sync client, `git checkout`…) once a second and
    /// whenever the app comes back to the front, and reloads it.
    private func startWatchingFile() {
        guard fileTimer == nil else { return }
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }   // (a reopened editor)
        let timer = Timer(timeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, self.textView != nil else { timer.invalidate(); return }
                self.checkForExternalChange()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        fileTimer = timer
        let token = ObserverToken()
        token.observer = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.textView != nil else {                // the window is gone: stop listening
                    if let o = token.observer { NotificationCenter.default.removeObserver(o) }
                    return
                }
                self.checkForExternalChange()
            }
        }
        activationObserver = token.observer
    }

    /// Lets a notification block remove its own observer.
    private final class ObserverToken { var observer: NSObjectProtocol? }

    /// If the file on disk was modified by someone else and the document has no unsaved edits, asks the document to revert to
    /// the file (SwiftUI then hands the new text to `update(text:settings:)`). With unsaved edits nothing happens here: the
    /// document system's own "changed by another application" alert handles that when it is next saved.
    /// Returns whether a reload was started.
    @discardableResult
    func checkForExternalChange() -> Bool {
        guard let url = fileURL, let tv = textView, !tv.hasMarkedText() else { return false }
        guard let date = Self.modificationDate(of: url) else { return false }
        guard date != watchedDate else { return false }
        watchedDate = date
        guard let document = NSDocumentController.shared.document(for: url), !document.isDocumentEdited,
              let data = try? Data(contentsOf: url) else { return false }
        guard !Self.sameUnits(TextCoding.decode(data).text, tv.string) else { return false }      // our own save, or a touch: nothing to show
        do {
            try document.revert(toContentsOf: url, ofType: document.fileType ?? "")
            return true
        } catch {
            return false
        }
    }

    // MARK: Pipeline

    /// How HTML blocks are drawn in their cards: the editor's font and the current palette. (TextKit's line-height multiple
    /// scales the font's own line height, about 1.2 × the size, which is what CSS's `line-height` multiplies.)
    private var htmlStyle: HTMLPageStyle {
        HTMLPageStyle(fontFamily: typography.choice.cssFontFamily, fontSize: Double(typography.size),
                      lineHeight: Double(typography.lineHeight) * 1.2, palette: styler.palette)
    }

    /// How CSV/TSV cards set their text: the editor's body font at the HTML cards' line height.
    private var tableCardStyle: DataTableCardStyle {
        DataTableCardStyle(font: typography.font(), lineHeight: typography.lineHeight * 1.2)
    }

    /// The palette for the appearance the editor is showing in, from the light/dark themes chosen in Settings.
    private func currentPalette(for appearance: NSAppearance) -> Palette {
        AppearanceResolver.palette(for: appearance, lightTheme: settings?.lightTheme ?? ThemeCatalog.defaultLightID,
                                   darkTheme: settings?.darkTheme ?? ThemeCatalog.defaultDarkID)
    }

    /// Re-reads the palette (appearance or chosen theme changed) and applies it to the styler, overlays and window chrome.
    /// Returns whether it changed; the caller re-analyses and restyles.
    private func refreshPalette() -> Bool {
        guard let tv = textView, styler != nil else { return false }
        let palette = currentPalette(for: tv.effectiveAppearance)
        guard palette != styler.palette else { return false }
        styler.palette = palette
        overlay.setPalette(palette)
        mathOverlay.setPalette(palette)
        tableOverlay.setPalette()
        refreshCopyControlStyle()
        applyChrome()
        return true
    }

    /// The text changed (or may have): analyses it and brings everything drawn in line with the analysis.
    func reanalyze() { refresh(keepingAnalysis: false) }

    /// The look changed and the text did not (a setting, the palette, the source view): everything `reanalyze` does but the analysis,
    /// which is a function of the text alone (`MarkdownAnalyzer.Builder` is given the text and nothing else; no setting, width, fold or
    /// palette reaches Core's analysis). The analysis, `analysisState` and the safety net's wait and generation (EditorReconcile.swift)
    /// stay exactly as they are. If the storage is not the analysed text after all, or an edit is recorded, this is `reanalyze`.
    func refreshLook() { refresh(keepingAnalysis: true) }

    /// Whether `analysis` is the analysis of `text`, the storage's text: the same UTF-16 units as the text it was made from (never
    /// `String ==`, which is canonical equivalence), with no edit recorded since and no analysis waiting to be adopted.
    private func analysisIsCurrent(for text: String) -> Bool {
        editedSinceStyle.range == nil && adoptedAnalysis == nil && debounce == nil
            && analysis.length == (text as NSString).length && Self.sameUnits(text, analyzedText)
    }

    /// For tests: how many times the look was refreshed with the analysis kept.
    private(set) var analysesKept = 0

    private func refresh(keepingAnalysis: Bool) {
        guard let tv = textView else { return }
        let text = tv.string
        let previous = analysis
        let before = StyledState(analysis: previous, text: analyzedText, preview: preview, hidden: lastHidden)
        let wasReanalyzing = isReanalyzing
        isReanalyzing = true
        styleWritesDuringAnalysis = 0
        closeFootnotePopover()                    // (its reference belongs to the old text, and to the old look)
        if keepingAnalysis, analysisIsCurrent(for: text) {
            analysesKept += 1                     // (same text: same analysis, same folds)
        } else {
            analysis = analyzeText(text)          // (incremental when proven: EditorIncrementalAnalysis.swift)
            carryFolds(from: previous, previousText: analyzedText, to: text)
            analyzedText = text
        }
        (tv.layoutManager as? DWLayoutManager)?.hoveredFoldRange = nil        // (its offsets may have moved; the next mouse move sets it)
        tableOfContents = analysis.tableOfContents
        scheduleTOCPublish()
        if let first = sourceTableFirstLine, !analysis.tables.contains(where: { $0.isGrid && $0.firstLine == first }) {
            sourceTableFirstLine = nil
        }
        // R15 for edits, undo, paste and leaving the source view; then the folds decide what is hidden (none in the source view).
        revealSelectionIfHidden()
        if sourceMode {
            preview.folded = FoldedLines()
            preview.foldHeaders = [:]
        } else {
            preview.setFolds(foldState, analysis: analysis, selection: tv.selectedRange())
        }
        overlay.setHiddenLines(preview.folded)
        tableOverlay.setHiddenLines(preview.folded)
        tocOverlay.setHiddenLines(preview.folded)
        overlay.baseURL = fileURL?.deletingLastPathComponent()
        overlay.sync(blocks: sourceMode ? [] : analysis.previewBlocks, style: htmlStyle, tableStyle: tableCardStyle)
        syncMath()                                // (display formulas' cards: EditorMath.swift)
        tableOverlay.sync()                       // (no grids in the source view: `gridBlocks` is empty then)
        tocOverlay.sync(blocks: sourceMode ? [] : analysis.tocBlocks, rows: tableOfContents.rows)
        preview.heights = sourceMode ? [:] : combinedHeights()
        preview.collapsed = sourceMode ? [] : collapsedBlocks(selection: tv.selectedRange())
        isReanalyzing = wasReanalyzing
        restyle(since: before)                    // (only the lines an edit can change, when that is proven: EditorIncrementalStyle.swift)
        editedSinceStyle = EditTracker()          // (what was edited since `analyzedText`, which is now this text)
        if heightsChangedDuringAnalysis, !isReanalyzing {
            heightsChangedDuringAnalysis = false
            tv.finishLayoutAfterLiveResizeEdit()
        }
        syncCodeBlocks()                          // (after the restyle: the copy controls sit on the cards it lays out)
        syncActiveCallout()                       // (silently: an edit, undo or reload is not a move into a callout)
        scheduleFootnoteMenuPublish()
    }

    func combinedHeights() -> [Int: CGFloat] {
        overlay.reservedHeights.merging(tableOverlay.reservedHeights()) { a, _ in a }
            .merging(mathOverlay.reservedHeights) { a, _ in a }
            .merging(tocOverlay.reservedHeights()) { a, _ in a }
    }

    /// Blocks whose source is hidden behind a card or grid: Mermaid/image previews while the caret is outside, and
    /// every grid table except the one being edited as Markdown. Keyed by first line.
    func collapsedBlocks(selection: NSRange) -> Set<Int> {
        var set = Set(analysis.previewBlocks.filter { block in
            if mathBlockStaysOpen(block) { return false }     // a formula that cannot be typeset keeps its source (EditorMath.swift)
            return !MarkdownAnalysis.isRevealed(block.reveal, by: selection)
        }.map(\.firstLine))
        for t in analysis.tables where t.isGrid && t.firstLine != sourceTableFirstLine { set.insert(t.firstLine) }
        for t in analysis.tocBlocks where !MarkdownAnalysis.isRevealed(t.range, by: selection) { set.insert(t.line) }
        return set
    }

    /// Shows the grid again for a table that was being edited as Markdown (unless the caret is still inside it).
    func endTableSource() {
        guard let first = sourceTableFirstLine, let tv = textView else { return }
        if let t = analysis.tables.first(where: { $0.isGrid && $0.firstLine == first }),
           tableOverlay.hasFocus || !MarkdownAnalysis.isRevealed(t.range, by: tv.selectedRange()) {
            sourceTableFirstLine = nil
            reanalyze()
        }
    }

    /// "Edit as Markdown": shows one table as source until the caret leaves it.
    func showTableSource(order: Int, at pos: TableCellPosition) {
        let blocks = analysis.tables.filter(\.isGrid)
        guard let tv = textView, order < blocks.count else { return }
        let block = blocks[order]
        sourceTableFirstLine = block.firstLine
        let caret = NSRange(location: block.range(of: pos)?.location ?? block.range.location, length: 0)
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(caret)
        reanalyze()
        tv.setSelectedRange(caret)
        tv.scrollRangeToVisible(caret)
    }

    func restyleAll() {
        guard let tv = textView, let storage = tv.textStorage else { return }
        isStyling = true
        defer { isStyling = false }
        let sel = tv.selectedRange()
        if sourceMode {
            styler.styleSource(storage: storage)
            styledStamp = nil
            lastHidden = []
            tv.typingAttributes = styler.sourceAttributes()
            scheduleReposition()
            return
        }
        syncMathColumn()                          // (formulas are scaled to the column: EditorMath.swift)
        styler.styleAll(storage: storage, analysis: analysis, selection: sel, preview: preview)
        styledStamp = styleStamp
        lastHidden = analysis.hiddenMarkerIndices(selection: sel)
        tv.typingAttributes = typingAttributes(at: sel)
        scheduleReposition()
    }

    func applyChrome() {
        guard let tv = textView else { return }
        let p = styler.palette
        tv.backgroundColor = p.background.nsColor
        tv.insertionPointColor = p.accent.nsColor
        tv.selectedTextAttributes = [.backgroundColor: p.selection.nsColor]
        tv.linkTextAttributes = [:]
        scroll?.backgroundColor = p.background.nsColor
        scroll?.drawsBackground = true
        // The strip behind the toolbar shows the window's own colour: keep it the page colour so there is no band at the top.
        tv.window?.backgroundColor = p.background.nsColor
        tv.window?.titlebarAppearsTransparent = true
    }

    func appearanceDidChange() {
        if refreshPalette() { refreshLook() }
    }

    private func reservedHeightsChanged() {
        if isReanalyzing { heightsChangedDuringAnalysis = true; return }      // (the restyle at its end reads the new heights)
        guard !sourceMode, let tv = textView, let storage = tv.textStorage, analysis.length == storage.length else { return }
        let old = preview.heights
        preview.heights = combinedHeights()
        // Only the lines whose room changed, each in its own edit. `style(lines:)` writes every line it is given inside one
        // begin/endEditing, so the storage reported one edited range from the first card's line to the last card's, and TextKit threw
        // away the glyphs and layout of nearly the whole document whenever one grid's height changed (a resize that re-wraps the
        // grids: a 0.8 s step, a 1–4 s freeze in a live resize in the middle of a long document).
        var lines = Set<Int>()
        for key in Set(old.keys).union(preview.heights.keys) where old[key] != preview.heights[key] {
            lines.insert(analysis.collapsibleExtent(containingLine: key)?.last ?? key)
        }
        isStyling = true
        for line in lines.sorted() {
            styler.style(lines: [line], storage: storage, analysis: analysis, selection: tv.selectedRange(), preview: preview)
        }
        isStyling = false
        if !lines.isEmpty { tv.finishLayoutAfterLiveResizeEdit() }
        scheduleReposition()
    }

    /// Shows every card parked during a live resize (`NSView.isParked`) again, at once, whether or not the reposition that follows
    /// can place it: each overlay's `reposition` returns early while the analysis is stale (text typed or reloaded during the drag, a
    /// big document's debounced analysis pending), and a card must never stay invisible until some later reposition happens to run.
    func unparkAllCards() {
        guard overlay != nil, mathOverlay != nil, tableOverlay != nil, tocOverlay != nil else { return }
        let views: [NSView] = overlay.diagramViews + mathOverlay.cards + tableOverlay.grids + tocOverlay.cards
        for view in views where view.isParked { view.isParked = false }
    }

    /// Keeps in the text view only the card views near the screen (`EditorTextView.setCard`), placed ones only (a parked card waits
    /// for its place), every one while VoiceOver runs (a view out of the hierarchy is out of the accessibility tree), and HTML cards
    /// always. Runs after each overlay places its cards and whenever the grids' attachment is updated (scrolling, VoiceOver).
    func updateCardAttachment() {
        guard !isClosed, let tv = textView, overlay != nil, mathOverlay != nil, tocOverlay != nil, tableOverlay != nil else { return }
        let near = tv.nearVisibleRect
        let all = tableOverlay.keepsEveryGridAttached
        func wanted(_ v: NSView) -> Bool { all || (!v.isParked && !v.frame.isEmpty && v.frame.intersects(near)) }
        for (v, always) in overlay.attachableViews { tv.setCard(v, attached: always || wanted(v)) }
        for v in mathOverlay.cards { tv.setCard(v, attached: wanted(v)) }
        for v in tocOverlay.cards { tv.setCard(v, attached: wanted(v)) }
    }

    /// True once the editor's window has closed: nothing is put back into it.
    private(set) var isClosed = false
    private var closeObserver: NSObjectProtocol?

    private weak var watchedWindow: NSWindow?

    /// Watches the window the text view is in for closing, and reopens the editor if its view is shown in a window again after one
    /// closed. Nothing in the app does that (one `DocumentGroup` scene per document, no window controller, no re-shown window;
    /// tabbing and full screen keep the same window and post no close), but if AppKit or SwiftUI ever puts the view in a window again
    /// the cards and the file check come back instead of staying stripped for good.
    func watchForClosing(_ window: NSWindow?) {
        guard let window else { return }
        if isClosed { reopen() }
        guard window !== watchedWindow || closeObserver == nil else { return }
        if let closeObserver { NotificationCenter.default.removeObserver(closeObserver) }
        watchedWindow = window
        closeObserver = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.windowWillClose() }
        }
    }

    /// True while the once-a-second check for changes on disk runs.
    var isWatchingFile: Bool { fileTimer != nil }

    /// The view is in a window again after its window closed: the file check restarts and the cards are placed and attached again.
    private func reopen() {
        isClosed = false
        startWatchingFile()
        unparkAllCards()
        scheduleReposition()
    }

    /// The window is closing: every grid and card leaves the text view, and the file check stops. A view that is still in a window when
    /// it closes is kept alive by AppKit (a notification block that `-[NSView _commonAwake]` registers holds it strongly, for views with
    /// accessibility properties set, as all of ours have: measured on macOS 27.2), so without this a closed document kept every grid,
    /// cell and card it had near the screen.
    func windowWillClose() {
        guard !isClosed, let tv = textView else { return }
        isClosed = true
        fileTimer?.invalidate()
        fileTimer = nil
        if tableOverlay.hasFocus { tv.window?.makeFirstResponder(tv) }
        let views: [NSView] = overlay.diagramViews + mathOverlay.cards + tocOverlay.cards + tableOverlay.grids + overlay.tableCardViews
        for v in views where v.superview != nil { v.removeFromSuperview() }
        tableOverlay.releaseCells()                   // (every grid sleeps; the pool and the measurer are taken apart)
    }

    func scheduleReposition() {
        guard !repositionScheduled else { return }
        repositionScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.repositionScheduled = false
            self.overlay.reposition(analysis: self.analysis)
            self.mathOverlay.reposition(analysis: self.analysis)
            self.tableOverlay.reposition()
            self.tocOverlay.reposition()
        }
    }

    // MARK: Table of contents

    /// Hands the sidebar its rows and active heading. Deferred one turn of the run loop: `reanalyze` also runs from
    /// `updateNSView`, where SwiftUI forbids publishing changes.
    private func scheduleTOCPublish() {
        guard toc != nil, !tocPublishScheduled else { return }
        tocPublishScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.tocPublishScheduled = false
            guard let toc = self.toc, let tv = self.textView else { return }
            toc.update(rows: self.tableOfContents.rows, activeID: self.analysis.headingIndex(at: tv.selectedRange().location))
        }
    }

    /// Sidebar click: puts the caret at the end of heading `index` (a `TOCRow.id`), gives the editor the keyboard so
    /// typing carries on there, and scrolls the heading to the top of the window.
    func revealHeading(at index: Int, animated: Bool = true) {
        guard let tv = textView, let storage = tv.textStorage else { return }
        if analysis.length != storage.length { reanalyze() }
        guard analysis.headings.indices.contains(index) else { return }
        let heading = analysis.headings[index]
        tv.window?.makeFirstResponder(tv)
        tv.setSelectedRange(NSRange(location: NSMaxRange(heading.range), length: 0))
        tv.scrollToTop(of: heading.range, animated: animated)
    }

    // MARK: NSTextViewDelegate

    /// Whether two texts are the same UTF-16 units. Swift's `==` is canonical equivalence (CLAUDE.md gotcha): `é` typed as U+00E9 over
    /// `e` + U+0301 (or U+212B over U+00C5, the same length) is equal to it, so a change that is only a different normalisation never
    /// reached the document binding (nothing to save, the document not marked edited) or, the other way, the editor (a file reloaded
    /// from disk that differs only so was not applied). It also normalised both strings up to the first difference, about a
    /// millisecond a key in the middle of an 1,800-line document (2026-11-28, perf pass item 4); the lengths decide nearly every key.
    nonisolated static func sameUnits(_ a: String, _ b: String) -> Bool {
        let x = a as NSString, y = b as NSString
        return x.length == y.length && x.isEqual(to: b)
    }

    func textDidChange(_ notification: Notification) {
        guard !isStyling, let tv = textView else { return }
        let s = tv.string
        if !Self.sameUnits(text.wrappedValue, s) { text.wrappedValue = s }
        scheduleStatsCount(after: statsDelay)      // (off the key path: once typing pauses, on a background queue)
        if tv.hasMarkedText() { return }
        debounce?.cancel()
        debounce = nil
        if s.utf16.count > 400_000 {
            let work = DispatchWorkItem { [weak self] in
                self?.debounce = nil
                self?.reanalyze()
            }
            debounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        } else {
            reanalyze()
        }
    }

    /// Runs the re-analysis a big document's last edit is still waiting for (see `textDidChange`), so that something read from
    /// `analysis` right now is not older than the text. Returns whether there was one.
    @discardableResult
    func flushPendingAnalysis() -> Bool {
        guard let pending = debounce else { return false }
        pending.cancel()
        debounce = nil
        reanalyze()
        return true
    }

    func textViewDidChangeSelection(_ notification: Notification) { selectionChanged() }

    /// Everything that follows a change of selection: syntax markers show and hide, collapsed sources open and close, the
    /// sidebar learns the active heading. (Also run by hand after the editor has moved the selection itself.)
    func selectionChanged() {
        guard !isStyling, let tv = textView, let storage = tv.textStorage,
              analysis.length == storage.length, !tv.hasMarkedText() else { return }
        let sel = tv.selectedRange()
        scheduleTOCPublish()
        scheduleFootnoteMenuPublish()
        if sourceMode { return }                  // plain text: moving the caret changes nothing that is drawn
        let controlsBefore = (tv.layoutManager as? DWLayoutManager).map { copyControlFrames(in: $0) } ?? []
        // R15: Find, the sidebar, `#links`, undo… that put the start of the selection into hidden text open the folds hiding it.
        // (Caret movement keys step over folds instead: see `snapCaretOverFolds`.)
        if !isMovingCaret, !foldState.isEmpty, foldState.foldHiding(offset: sel.location, in: analysis) != nil {
            setFoldState(foldState.revealing(sel, in: analysis))     // (draws the unfolded lines and runs this again)
            return
        }
        // Markdown source of a table is only shown while the caret is in it.
        if let first = sourceTableFirstLine,
           let t = analysis.tables.first(where: { $0.isGrid && $0.firstLine == first }),
           !MarkdownAnalysis.isRevealed(t.range, by: sel) {
            sourceTableFirstLine = nil
            announceCalloutIfEntered(selection: sel)      // (before the re-analysis, which records the callout silently)
            reanalyze()
            tableOverlay.scheduleHandOff()
            return
        }
        let hidden = analysis.hiddenMarkerIndices(selection: sel)
        var dirty = Set<Int>()
        for i in hidden.symmetricDifference(lastHidden) where i < analysis.markers.count {
            dirty.insert(analysis.lineIndex(at: analysis.markers[i].range.location))
        }
        let collapsed = collapsedBlocks(selection: sel)
        let collapseChanged = collapsed != preview.collapsed
        for first in collapsed.symmetricDifference(preview.collapsed) {
            if let e = analysis.collapsibleExtent(containingLine: first) { for l in e.first...e.last { dirty.insert(l) } }
        }
        preview.collapsed = collapsed
        if collapseChanged {                      // (a `[TOC]` line reserves room for its card only while the card shows)
            tocOverlay.updateVisibility()
            preview.heights = combinedHeights()
        }
        dirty.formUnion(refreshFoldCoverage(selection: sel))
        lastHidden = hidden
        if !dirty.isEmpty {
            isStyling = true
            styler.style(lines: dirty, storage: storage, analysis: analysis, selection: sel, preview: preview)
            isStyling = false
        }
        tv.typingAttributes = typingAttributes(at: sel)
        if collapseChanged { scheduleReposition() }
        tableOverlay.highlightSelection()
        tableOverlay.scheduleHandOff()
        updateActiveCodeBlock(selection: sel, framesBefore: controlsBefore)
        announceCalloutIfEntered(selection: sel)
    }

    // MARK: NSLayoutManagerDelegate

    nonisolated func layoutManager(_ layoutManager: NSLayoutManager, didCompleteLayoutFor textContainer: NSTextContainer?, atEnd layoutFinishedFlag: Bool) {
        Task { @MainActor in
            // The first full layout after opening: the cards past `placementReach` waited for it, and are placed now.
            if layoutFinishedFlag { _ = self.textView?.endAwaitingFullLayout() }
            self.scheduleReposition()
        }
    }

    /// Draws `-`/`*`/`+` list markers as a real bullet glyph while the Markdown character stays in the text.
    nonisolated func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>,
                                   properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                                   characterIndexes charIndexes: UnsafePointer<Int>, font aFont: NSFont,
                                   forGlyphRange glyphRange: NSRange) -> Int {
        guard let storage = layoutManager.textStorage, glyphRange.length > 0 else { return 0 }
        var newGlyphs = Array(UnsafeBufferPointer(start: glyphs, count: glyphRange.length))
        var changed = false
        for i in 0..<glyphRange.length {
            let ci = charIndexes[i]
            guard ci < storage.length, storage.attribute(.dwBullet, at: ci, effectiveRange: nil) != nil else { continue }
            var ch: UniChar = 0x2022
            var glyph: CGGlyph = 0
            if CTFontGetGlyphsForCharacters(aFont, &ch, &glyph, 1) { newGlyphs[i] = glyph; changed = true }
        }
        guard changed else { return 0 }
        let properties = Array(UnsafeBufferPointer(start: props, count: glyphRange.length))
        let indexes = Array(UnsafeBufferPointer(start: charIndexes, count: glyphRange.length))
        layoutManager.setGlyphs(newGlyphs, properties: properties, characterIndexes: indexes, font: aFont, forGlyphRange: glyphRange)
        return glyphRange.length
    }

    // MARK: Links

    func open(destination: String) {
        let dest = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !dest.isEmpty else { return }
        if dest.hasPrefix("#") { scrollToHeading(slug: String(dest.dropFirst())); return }
        if let url = URL(string: dest), let scheme = url.scheme, !scheme.isEmpty {
            NSWorkspace.shared.open(url)
            return
        }
        let base = fileURL?.deletingLastPathComponent() ?? textView?.window?.representedURL?.deletingLastPathComponent()
        let path = dest.removingPercentEncoding ?? dest
        let url = path.hasPrefix("/") ? URL(fileURLWithPath: path) : URL(fileURLWithPath: path, relativeTo: base)
        NSWorkspace.shared.open(url)
    }

    private func scrollToHeading(slug: String) {
        guard let tv = textView,
              let index = HeadingAnchor.resolve(slug, in: HeadingAnchor.anchors(for: analysis.headings)) else { return }
        let h = analysis.headings[index]
        tv.setSelectedRange(NSRange(location: h.range.location, length: 0))
        tv.scrollRangeToVisible(h.range)
    }
}

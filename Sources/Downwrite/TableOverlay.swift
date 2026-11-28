import AppKit
import DownwriteCore

/// Keeps one `TableGridView` per grid table in the document, sits it over the table's collapsed source, writes every
/// edit back to the document as Markdown, and moves focus between the text view and the grids.
@MainActor
final class TableOverlay {
    private struct TypingKey: Hashable { var order: Int; var row: Int; var column: Int }
    /// What the cells were last styled with. The font decides every size; the palette decides none (colours only).
    private struct StyleSignature: Equatable {
        var choice: FontChoice; var size: CGFloat; var palette: Palette
        func sameFont(as other: StyleSignature) -> Bool { choice == other.choice && size == other.size }
    }

    unowned let coordinator: EditorCoordinator
    private weak var textView: EditorTextView?
    private(set) var grids: [TableGridView] = []
    var onReservedHeightsChanged: (() -> Void)?
    private var pendingFocus: (order: Int, position: TableCellPosition, selection: NSRange?)?
    private var lastSignature: StyleSignature?
    private var handOffScheduled = false
    /// Source lines hidden by folds. A grid whose table is in them is hidden like one whose Markdown is showing, but it is not
    /// that: nothing is shown in its place.
    private(set) var hiddenLines = FoldedLines()

    private var scrollObserver: NSObjectProtocol?
    private var voiceOverObservation: NSKeyValueObservation?

    /// Test seam for "VoiceOver is on" (nil: ask the system). Setting it acts like VoiceOver being turned on or off.
    var voiceOverOverride: Bool? { didSet { voiceOverChanged() } }

    /// While VoiceOver runs every grid stays in the view hierarchy: a grid taken out of it is out of the accessibility tree too, so
    /// VoiceOver could not reach the tables off screen. With VoiceOver on, resizing and moving a window with many tables costs what it
    /// did before grids were detached, by choice.
    var keepsEveryGridAttached: Bool { voiceOverOverride ?? NSWorkspace.shared.isVoiceOverEnabled }

    init(coordinator: EditorCoordinator, textView: EditorTextView) {
        self.coordinator = coordinator
        self.textView = textView
        // Grids are in the view hierarchy only near what is on screen (`updateAttachment`), so scrolling decides which ones are. While
        // only the cards near the screen are placed (opening, a live resize), the ones a scroll brings near it are parked and only a
        // reposition places them, so a scroll then schedules one (coalesced).
        if let clip = textView.enclosingScrollView?.contentView {
            clip.postsBoundsChangedNotifications = true
            scrollObserver = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification, object: clip, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if self.textView?.placesOnlyNearCards == true { self.coordinator.scheduleReposition() }
                    self.updateAttachment()
                }
            }
        }
        // Turning VoiceOver on or off takes effect at once, without a relaunch.
        voiceOverObservation = NSWorkspace.shared.observe(\.isVoiceOverEnabled) { [weak self] _, _ in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.voiceOverChanged() } }
        }
    }

    private func voiceOverChanged() { updateAttachment() }

    deinit {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        if Thread.isMainThread { warmTimer?.invalidate() }
        // (As `TableGridView.deinit` does for its cells: a cell view that was never in a window leaves its text system alive.)
        let cells = pool + retired + [measuringCell].compactMap { $0 }
        if Thread.isMainThread { MainActor.assumeIsolated { for cell in cells { cell.takeTextSystemApart() } } }
    }

    // MARK: Sleeping grids' cells

    /// What the grids did, for tests: views made and reused, measurements asleep and awake, wakes and sleeps.
    struct Counts: Equatable {
        var cellsMade = 0, cellsReused = 0, asleepMeasures = 0, awakeMeasures = 0, wakes = 0, sleeps = 0
        /// Times the measuring cell was configured (analysed and styled) for a cell of a sleeping grid.
        var asleepStylings = 0
        /// Times the measuring cell laid a cell of a sleeping grid out for its height. A cell whose column kept its width, or whose
        /// one line still fits, is not laid out again.
        var asleepLayouts = 0
        /// Times any cell view (a grid's own, one made ahead, the measurer) analysed its text (`analyzeTableCell`) and styled it.
        var cellAnalyses = 0, cellStylings = 0
        /// Times a cell's analysis was taken from `cellAnalysisCache` instead (the text had been analysed before).
        var cellAnalysisHits = 0
        /// Times an awake grid's cells were only given the new colours (`TableGridView.recolour`).
        var recolours = 0
    }
    var counts = Counts()

    /// The analyses of the cells' texts, for a cell styled again with the text it had (a font change, a table that comes back with an
    /// undo, a grid that wakes): `TableCellAnalysisCache` (Core), by code units, bounded. This editor's own, emptied when the window
    /// closes; the analyzer keeps no state for it.
    let cellAnalysisCache = TableCellAnalysisCache()
    /// Test seam: false analyses every time, as before.
    var cachesCellAnalyses = true

    /// The analysis of a cell's text. `typing`: the cell is being edited, so its text is one of a run of texts that will not come
    /// again (every key another); it is analysed without being kept.
    func cellAnalysis(of text: String, typing: Bool) -> MarkdownAnalysis {
        guard cachesCellAnalyses, !typing, !coordinator.isClosed else {
            counts.cellAnalyses += 1
            return MarkdownAnalyzer.analyzeTableCell(text)
        }
        let misses = cellAnalysisCache.misses
        let analysis = cellAnalysisCache.analysis(of: text)
        if cellAnalysisCache.misses == misses { counts.cellAnalysisHits += 1 } else { counts.cellAnalyses += 1 }
        return analysis
    }

    /// Cell views given back by sleeping grids, reset, for the next grid that wakes: scrolling through tables reuses views instead of
    /// making a text system per cell per screen. Bounded; emptied when the window closes.
    private(set) var pool: [TableCellView] = []
    static let poolLimit = 150

    private var measuringCell: TableCellView?

    /// The one cell view that measures every sleeping grid (`TableGridView.relayout`). In no grid and never in a window.
    var measurer: TableCellView {
        if let measuringCell { return measuringCell }
        let cell = TableCellView.make()
        cell.measuringFor = self
        cell.isMeasurer = true
        measuringCell = cell
        return cell
    }

    func dequeueCell() -> TableCellView {
        if let cell = pool.popLast() { counts.cellsReused += 1; return cell }
        counts.cellsMade += 1
        return TableCellView.make()
    }

    /// Cell views given back and not reset yet. Resetting one costs about what styling it did (its text, its names), and a grid goes
    /// to sleep inside a scroll step, so its cells wait here and `warmStep` resets a few at a time. In no view and with no grid.
    private(set) var retired: [TableCellView] = []

    func recycle(_ cell: TableCellView) {
        cell.grid = nil
        // (A view that will not be used again is not reset.)
        guard pool.count + retired.count < Self.poolLimit, !coordinator.isClosed else { cell.takeTextSystemApart(); return }
        if wakesNearGridsOverTime {
            cell.stopWatchingEveryViewsFrame()      // (it has just left its grid, and AppKit put it back on that list)
            retired.append(cell)
            scheduleWarmStep()
        } else {
            reset(cell)
        }
    }

    private func reset(_ cell: TableCellView) {
        cell.resetForReuse()
        cell.stopWatchingEveryViewsFrame()          // (AppKit registers it again when the superview changes, to none as well)
        pool.append(cell)
    }

    /// Every grid sleeps and the pool and the measurer are taken apart (the window is closing). Grids wake again when the view is
    /// shown in a window again and they are placed near the screen.
    func releaseCells() {
        warmTimer?.invalidate()
        warmTimer = nil
        for grid in grids { grid.dropWarmCells() }
        for grid in grids where grid.superview == nil { grid.sleep(force: true) }
        for cell in pool + retired { cell.takeTextSystemApart() }
        pool = []
        retired = []
        measuringCell?.takeTextSystemApart()
        measuringCell = nil
        cellAnalysisCache.removeAll()
    }

    /// Cell views alive in this overlay: in awake grids, in the pool, and the measurer (tests).
    var liveCellViewCount: Int {
        (grids + (shelved ?? [])).reduce(0) { $0 + $1.cells.reduce(0) { $0 + $1.count } + $1.warmCells.count } + pool.count + retired.count + (measuringCell == nil ? 0 : 1)
    }

    var styler: MarkdownStyler { coordinator.styler }
    private var analysis: MarkdownAnalysis { coordinator.analysis }

    /// The document's tables that are shown as grids, in order.
    /// (None in the source view, which shows every table as plain Markdown.)
    var gridBlocks: [TableBlock] { coordinator.sourceMode ? [] : analysis.tables.filter(\.isGrid) }

    private var availableWidth: CGFloat { textView?.expectedColumnWidth ?? 600 }

    /// True while the keyboard focus is inside any grid.
    var hasFocus: Bool { grids.contains { $0.hasFocus } }

    /// First source line of the table whose grid has the keyboard, if one does.
    var focusedTableFirstLine: Int? {
        gridBlocks.enumerated().first { $0.offset < grids.count && grids[$0.offset].hasFocus }?.element.firstLine
    }

    // MARK: Sync

    /// Re-reads the document's tables into the grids (creating, updating and removing views as needed).
    func sync() {
        guard let tv = textView else { return }
        if coordinator.sourceMode { shelve(); consumePendingFocus(); return }
        // Back from the source view the grids are the ones that were here, compared with the tables as after any edit (where they
        // were is not known any more). `lastSignature` is still what they were measured with, so a font changed meanwhile measures all.
        let returning = shelved != nil
        let old = shelved ?? grids
        shelved = nil
        let blocks = gridBlocks
        // Which grid each table keeps (`TableMatching`): the one that showed it, wherever the edit moved it.
        let pairs: [Int?]
        if matchesGridsByTable {
            pairs = TableMatching.match(old: old.map { TableMatching.Old(model: $0.model, range: returning ? nil : $0.sourceRange) },
                                        new: blocks.compactMap { b in b.model.map { TableMatching.New(model: $0, location: b.range.location) } },
                                        edit: returning ? nil : editSinceLastSync)
        } else {
            pairs = blocks.indices.map { $0 < old.count ? $0 : nil }
        }
        var next: [TableGridView] = []
        var created = Set<ObjectIdentifier>()
        for (k, block) in blocks.enumerated() {
            guard let model = block.model else { continue }
            if k < pairs.count, let i = pairs[k] {
                next.append(old[i])
            } else {
                // Not in the text view until it is placed near the screen (`updateAttachment`): a grid in the window is drawn into its own
                // backing store at the next display wherever it is, and drawing all 25 grids of `bench.md` at once on opening was a
                // 225 MB peak of surfaces.
                let grid = TableGridView(overlay: self, model: model)
                created.insert(ObjectIdentifier(grid))
                next.append(grid)
            }
        }
        let kept = Set(next.map(ObjectIdentifier.init))
        for gone in old where !kept.contains(ObjectIdentifier(gone)) {
            // Do not leave the window without a first responder when the focused grid disappears.
            if gone.hasFocus { tv.window?.makeFirstResponder(tv) }
            gone.removeFromSuperview()
        }
        grids = next
        recolourIfOnlyThePaletteChanged()             // (colours only: nothing below finds a grid to measure because of it)
        let signature = currentSignature
        let restyle = signature != lastSignature
        lastSignature = signature
        let width = availableWidth
        for (k, block) in blocks.enumerated() where k < grids.count {
            guard let model = block.model else { continue }
            let grid = grids[k]
            grid.order = k
            grid.sourceRange = block.range
            grid.isHidden = block.firstLine == coordinator.sourceTableFirstLine || hiddenLines.contains(block.firstLine)
            // Typing elsewhere re-analyses the document on every keystroke: leave untouched tables alone, wherever they moved.
            if restyle || created.contains(ObjectIdentifier(grid)) || !grid.model.hasSameUnits(as: model) {
                grid.apply(model: model, forceRestyle: restyle)
                grid.relayout(maxTableWidth: width)
            } else if abs(grid.maxTableWidth - width) > 0.5 {
                grid.relayout(maxTableWidth: width)
            }
        }
        highlightSelection()
        consumePendingFocus()
    }

    /// Test seam: false pairs grids with tables by their order alone, as before (a table added or removed above measured every later one).
    var matchesGridsByTable = true

    /// What the text view's storage was edited by since the last sync, as one replacement in the text the grids' `sourceRange`s are
    /// in (nil: not known, the places are not compared). No edit recorded is the same text.
    private var editSinceLastSync: TableMatching.Edit? {
        let tracker = coordinator.editedSinceStyle
        guard let edited = tracker.range else { return TableMatching.Edit(range: NSRange(location: 0, length: 0), newLength: 0) }
        guard edited.length >= tracker.delta else { return nil }
        return TableMatching.Edit(range: NSRange(location: edited.location, length: edited.length - tracker.delta), newLength: edited.length)
    }

    /// The grids of the formatted view while the source view shows (nil: it does not). The source view has no grids (`grids` is empty:
    /// nothing is placed, attached, focused or given room), but leaving it used to make and measure every one again, 105 ms of the
    /// 182 ms that took on `bench.md`. They wait here instead, asleep and out of the view hierarchy, each with its model and every
    /// size it holds (and what a sleeping grid keeps of its cells), and with no cell view: an awake grid's views and the ones made
    /// ahead are taken apart, not pooled, so the source view holds no more views than it did.
    private(set) var shelved: [TableGridView]?

    /// Test seam: false forgets the grids on entering the source view, as before.
    var keepsGridsThroughSourceView = true

    /// The source view is showing: the grids are put away (once; the later syncs of the source view find nothing to do). Nothing of
    /// the style is recorded while they are away, so `lastSignature` stays the font they were measured with.
    private func shelve() {
        guard shelved == nil else { return }
        guard let tv = textView else { return }
        for grid in grids {
            if grid.hasFocus { tv.window?.makeFirstResponder(tv) }
            grid.removeFromSuperview()
            grid.putAway()
        }
        shelved = keepsGridsThroughSourceView ? grids : []
        grids = []
    }

    /// Hides and shows the grids to match the folds. A cell that has the keyboard when its table goes gives it back.
    func setHiddenLines(_ lines: FoldedLines) {
        hiddenLines = lines
        let blocks = gridBlocks
        for (k, block) in blocks.enumerated() where k < grids.count {
            let hidden = block.firstLine == coordinator.sourceTableFirstLine || lines.contains(block.firstLine)
            if hidden, grids[k].hasFocus { textView?.window?.makeFirstResponder(textView) }
            if grids[k].isHidden != hidden { grids[k].isHidden = hidden }
        }
    }

    private var currentSignature: StyleSignature {
        StyleSignature(choice: styler.typography.choice, size: styler.typography.size, palette: styler.palette)
    }

    /// The styler's palette changed (appearance, theme, an imported theme replaced).
    func setPalette() { recolourIfOnlyThePaletteChanged() }

    /// A palette decides colours and no size, so when the cells were styled with this font and only the palette differs, nothing is
    /// analysed, laid out or measured: awake grids give their cells the new colours (`TableGridView.recolour`), sleeping grids keep
    /// every size they hold, and cells made ahead (styled for the old colours) are given back. A font change, or no style yet, is
    /// left to `sync`, which styles and measures everything again.
    private func recolourIfOnlyThePaletteChanged() {
        let signature = currentSignature
        guard let last = lastSignature, last.sameFont(as: signature), last.palette != signature.palette else { return }
        lastSignature = signature
        counts.recolours += 1
        for grid in grids { grid.recolour() }
    }

    /// Reserved vertical space below each grid table's first line (keyed like the Mermaid cards, by first source line).
    func reservedHeights() -> [Int: CGFloat] {
        var out: [Int: CGFloat] = [:]
        for (k, block) in gridBlocks.enumerated() where k < grids.count && !grids[k].isHidden {
            out[block.firstLine] = grids[k].totalHeight
        }
        return out
    }

    func heightsChanged() { onReservedHeightsChanged?() }

    /// Places every grid over its table. Call after layout changes.
    func reposition() {
        guard let tv = textView, let lm = tv.layoutManager else { return }
        let total = tv.textStorage?.length ?? 0
        guard total > 0, analysis.length == total else { return }
        let blocks = gridBlocks
        guard blocks.count == grids.count else { return }
        let origin = tv.textContainerOrigin
        let width = availableWidth
        // During a live resize the grids past the reach are neither measured nor placed (that would lay the text out that far) until
        // it ends; they keep the room they reserve (`isHidden` is not touched) and are parked out of sight meanwhile.
        let reach = grids.isEmpty ? nil : tv.placementReach()
        var heightChanged = false
        for (k, block) in blocks.enumerated() {
            let grid = grids[k]
            guard !grid.isHidden, block.lastLine < analysis.lines.count else { continue }
            let line = analysis.lines[block.lastLine]
            if let reach, line.range.location > reach { grid.isParked = true; continue }
            grid.isParked = false
            if abs(grid.maxTableWidth - width) > 0.5, grid.relayout(maxTableWidth: width) { heightChanged = true }
            // Non-contiguous layout can report stale estimates for unlaid text; make everything above exact.
            lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(total, NSMaxRange(line.range))))
            let glyph = lm.glyphIndexForCharacter(at: min(max(0, line.range.location), total - 1))
            // The fragment of the last (collapsed) line carries the spacing we reserved; its *used* rect is just the line.
            let frag = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let frame = NSRect(x: origin.x - GridMetrics.leftGutter, y: frag.maxY + origin.y,
                               width: max(width, grid.tableSize.width) + GridMetrics.leftGutter + GridMetrics.rightGutter,
                               height: grid.totalHeight)
            if grid.frame != frame { grid.frame = frame }
        }
        updateAttachment()
        if heightChanged { onReservedHeightsChanged?() }
    }

    // MARK: Attachment

    /// Keeps in the text view only the grids within a screen's height of the visible rect (and one that has the keyboard); the others
    /// are taken out of the view hierarchy and keep their model, size, frame and room. A grid is woken (cells made) before it goes in,
    /// and one out of the hierarchy that is more than a further screen's height away sleeps (gives its cells back): the screen between
    /// the two distances is the hysteresis, so a grid at the edge of the near rect is attached and detached as the view scrolls by it
    /// but never made and freed on alternate steps. With VoiceOver on every grid is in and awake.
    /// Waking is the cost (about a quarter of a millisecond a cell, three quarters of it analysing and styling the cell's text: 6 to
    /// 20 ms for a table of 24 to 50 cells), and this runs inside a scroll step, so only a grid that is on screen or within
    /// `wakeNowMargin` of it is woken here; one that is only near is made ready a few cells at a time (`warmStep`) and goes in
    /// when it is. Every grid is a stack of text views (one per cell, about 1,100 views for 25 tables), and AppKit walks every view in the window on each step of a resize or move and posts
    /// geometry notifications for it: the largest cost of resizing a document with many tables, and the window-move stalls. The
    /// frames are still kept up to date by `reposition` (from the layout, not from the view), so a grid comes back in place.
    func updateAttachment() {
        guard let tv = textView, !coordinator.isClosed else { return }
        let near = tv.nearVisibleRect
        let awake = near.insetBy(dx: 0, dy: -max(tv.visibleRect.height, 200))
        let now = tv.visibleRect.insetBy(dx: 0, dy: -Self.wakeNowMargin)
        let all = keepsEveryGridAttached
        var heightChanged = false, waiting = false
        for grid in grids {
            // (A grid never placed has an empty frame at the origin, which `intersects` counts as inside.)
            let wanted = all || grid.holdsKeyboard || (!grid.isParked && !grid.frame.isEmpty && grid.frame.intersects(near))
            if wanted {
                // A sleeping grid that is not about to be seen waits for `warmStep`, out of the view (never in it without its cells).
                if grid.isAsleep, wakesNearGridsOverTime, !all, !grid.holdsKeyboard, !grid.frame.intersects(now) { waiting = true; continue }
                if grid.wake() { heightChanged = true }
                if grid.superview == nil { tv.addSubview(grid) }
            } else {
                if grid.superview != nil { grid.removeFromSuperview() }
                if grid.frame.isEmpty || !grid.frame.intersects(awake) {
                    if grid.isAsleep { grid.dropWarmCells() } else { grid.sleep() }
                }
            }
        }
        if waiting { scheduleWarmStep() }
        coordinator.updateCardAttachment()          // (the other cards follow the same rule: scrolling and VoiceOver reach them here)
        // (After the loop: the restyle this asks for must find every grid where this pass left it.)
        if heightChanged { onReservedHeightsChanged?() }
    }

    // MARK: Waking near grids over time

    /// A sleeping grid this close to what is on screen (above or below) is woken in the same call that finds it there.
    static let wakeNowMargin: CGFloat = 100

    /// Test seam: false wakes every grid near the screen at once, in `updateAttachment`, and resets a cell view as it is given back.
    var wakesNearGridsOverTime = true {
        didSet {
            guard !wakesNearGridsOverTime else { return }
            while let cell = retired.popLast() { reset(cell) }
            updateAttachment()
        }
    }
    /// Cells made per step for the grids that wait near the screen, and the time between two steps. A step is one of: this many
    /// cells of the nearest waiting grid made and styled (about 2 ms in a debug build), one grid whose cells are all ready put in
    /// and laid out, or, when no grid waits, this many cells that were given back reset. Steps are paced by a timer, not by run-loop
    /// turns, which can follow each other inside one frame: at one step per 120 Hz frame a table of 50 cells is in after 10 frames,
    /// and at 2,400 pt/s a grid enters the near rect 40 frames before the screen.
    var warmCellsPerStep = 6
    var warmInterval: TimeInterval = 1.0 / 120
    private var warmTimer: Timer?
    /// Steps taken (tests).
    private(set) var warmSteps = 0

    /// True while a step is due: some grid near the screen was still asleep at the last look.
    var isWarming: Bool { warmTimer != nil }

    private func scheduleWarmStep() {
        guard warmTimer == nil, !coordinator.isClosed else { return }
        let timer = Timer(timeInterval: warmInterval, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.warmTimer = nil
                self?.warmStep()
            }
        }
        warmTimer = timer
        RunLoop.main.add(timer, forMode: .common)       // (common modes: it runs while a scroll is tracked)
    }

    /// One step for the nearest grid that waits near the screen, then another is scheduled while one is left. The grids are looked up
    /// again every time (the view scrolls and the document changes between steps); nothing is kept from step to step but the cells
    /// each grid has ready, which the grid drops itself when its table or the style changes.
    private func warmStep() {
        guard let tv = textView, !coordinator.isClosed, wakesNearGridsOverTime else { return }
        // (Not inside a restyle or with a stale analysis: the next reposition or scroll asks again.)
        guard !coordinator.isStyling, analysis.length == tv.textStorage?.length else { scheduleWarmStep(); return }
        let near = tv.nearVisibleRect, visible = tv.visibleRect
        let waiting = grids.filter { $0.isAsleep && !$0.isParked && !$0.frame.isEmpty && $0.frame.intersects(near) }
        func distance(_ g: TableGridView) -> CGFloat { max(0, g.frame.minY - visible.maxY, visible.minY - g.frame.maxY) }
        guard let grid = waiting.min(by: { distance($0) < distance($1) }) else {
            // No grid waits: the cells given back are reset for the next one.
            guard !retired.isEmpty else { return }
            warmSteps += 1
            for _ in 0..<min(retired.count, max(1, warmCellsPerStep)) { reset(retired.removeLast()) }
            if !retired.isEmpty { scheduleWarmStep() }
            return
        }
        warmSteps += 1
        if grid.cellsLeftToWarm > 0 {
            grid.warm(cells: max(1, warmCellsPerStep))
        } else {
            attach(grid)
        }
        if waiting.count > 1 || grid.isAsleep || !retired.isEmpty { scheduleWarmStep() }
    }

    /// Puts `grid` back into the text view at once (it is about to take the keyboard).
    func attach(_ grid: TableGridView) {
        let heightChanged = grid.wake()
        if grid.superview == nil, let tv = textView { tv.addSubview(grid) }
        if heightChanged { onReservedHeightsChanged?() }
    }

    /// Grids that are in the view hierarchy now (tests).
    var attachedGrids: [TableGridView] { grids.filter { $0.superview != nil } }

    /// Every way a visible grid disagrees with the text around it (empty means consistent): wrong column width, not
    /// lined up with the text column, wrong reserved height, or overlapping the paragraph below. Used by tests and the
    /// end-to-end run; it never changes anything.
    /// `lines`: only the blocks whose last line is in it (what is in view; nil checks every block).
    func layoutProblems(lines: ClosedRange<Int>? = nil) -> [String] {
        guard let tv = textView, let lm = tv.layoutManager, let storage = tv.textStorage else { return ["no text view"] }
        let total = storage.length
        guard total > 0, analysis.length == total else { return ["analysis is stale (\(analysis.length) vs \(total) characters)"] }
        let blocks = gridBlocks
        guard blocks.count == grids.count else { return ["\(blocks.count) tables but \(grids.count) grids"] }
        var out: [String] = []
        let origin = tv.textContainerOrigin
        let width = availableWidth
        for (k, block) in blocks.enumerated() {
            let grid = grids[k]
            guard !grid.isHidden, block.lastLine < analysis.lines.count else { continue }
            if let lines, !lines.contains(block.lastLine) { continue }
            let line = analysis.lines[block.lastLine]
            lm.ensureLayout(forCharacterRange: NSRange(location: 0, length: min(total, NSMaxRange(line.range))))
            let glyph = lm.glyphIndexForCharacter(at: min(max(0, line.range.location), total - 1))
            let used = lm.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            let frag = lm.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            func f(_ v: CGFloat) -> String { String(format: "%.1f", Double(v)) }
            if abs(grid.maxTableWidth - width) > 1 {
                out.append("grid \(k) was sized for a \(f(grid.maxTableWidth)) pt column but the text column is \(f(width)) pt")
            }
            let expectedX = origin.x - GridMetrics.leftGutter
            if abs(grid.frame.minX - expectedX) > 1 {
                out.append("grid \(k) starts at x=\(f(grid.frame.minX)) but the text column implies x=\(f(expectedX))")
            }
            let expectedY = used.maxY + origin.y
            if abs(grid.frame.minY - expectedY) > 1 {
                out.append("grid \(k) is at y=\(f(grid.frame.minY)) but its source line ends at y=\(f(expectedY))")
            }
            let spacing = (storage.attribute(.paragraphStyle, at: line.range.location, effectiveRange: nil) as? NSParagraphStyle)?.paragraphSpacing ?? -1
            if abs(spacing - grid.totalHeight) > 1 {
                out.append("grid \(k): the text reserves \(f(spacing)) pt but the grid is \(f(grid.totalHeight)) pt tall")
            }
            let overlap = grid.frame.maxY - (frag.maxY + origin.y)
            if overlap > 1 { out.append("grid \(k) overlaps the text below it by \(f(overlap)) pt") }
        }
        return out
    }

    // MARK: Writing edits back

    /// Writes `model` into the document as the table's new Markdown. `typing` marks keystrokes in one cell so they
    /// share a single undo step; `focus` is where the keyboard should land once the grid has been rebuilt.
    func commit(grid: TableGridView, model: TableModel, undoName: String, focus: TableCellPosition?,
                selection: NSRange? = nil, typing: TableCellPosition? = nil) {
        guard let tv = textView else { return }
        if analysis.length != tv.textStorage?.length { coordinator.reanalyze() }
        let blocks = gridBlocks
        guard grid.order < blocks.count else { return }
        if let focus { pendingFocus = (grid.order, focus, selection) }
        let key: AnyHashable? = typing.map { AnyHashable(TypingKey(order: grid.order, row: $0.row, column: $0.column)) }
        tv.applyTableText(tableStart: blocks[grid.order].range.location, markdown: model.markdown, undoName: undoName, coalesceKey: key)
        consumePendingFocus()
    }

    func endTypingSession() { textView?.gridTypingKey = nil }

    /// Clicking into a grid ends "Edit as Markdown" on another table (the text view's selection did not change).
    func focusMovedIntoGrid() {
        guard coordinator.sourceTableFirstLine != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.coordinator.endTableSource() }
    }

    private func consumePendingFocus() {
        guard let pending = pendingFocus else { return }
        // A debounced re-analysis (huge documents) has not rebuilt the grids yet: keep waiting for it.
        let current = analysis.length == textView?.textStorage?.length
        guard pending.order < grids.count, grids[pending.order].model.contains(pending.position) else {
            if current { pendingFocus = nil }
            return
        }
        pendingFocus = nil
        let grid = grids[pending.order]
        let blocks = gridBlocks
        if pending.order < blocks.count, blocks[pending.order].firstLine == coordinator.sourceTableFirstLine {
            // Markdown source is showing: put the caret in the same cell of the source.
            if let r = blocks[pending.order].range(of: pending.position) {
                textView?.setSelectedRange(NSRange(location: r.location, length: 0))
            }
        } else if !grid.isHidden {
            grid.focus(pending.position, selection: pending.selection)
        }
    }

    /// Runs a table command on a cell (context menu, Format menu, grips).
    func perform(_ command: TableCommand, grid: TableGridView, at pos: TableCellPosition) {
        switch command {
        case .editAsMarkdown:
            coordinator.showTableSource(order: grid.order, at: pos)
        case .deleteTable:
            deleteTable(grid)
        default:
            guard let result = grid.model.applying(command, at: pos) else { NSSound.beep(); return }
            commit(grid: grid, model: result.model, undoName: command.title, focus: result.focus)
        }
    }

    /// Same, addressed by table order and a document offset (Markdown source showing, no cell has focus).
    func perform(_ command: TableCommand, atOffset offset: Int) {
        let blocks = gridBlocks
        guard let k = blocks.firstIndex(where: { offset >= $0.range.location && offset <= NSMaxRange($0.range) }), k < grids.count,
              let found = blocks[k].cell(nearest: offset) else { NSSound.beep(); return }
        perform(command, grid: grids[k], at: found.position)
    }

    private func deleteTable(_ grid: TableGridView) {
        guard let tv = textView else { return }
        let blocks = gridBlocks
        guard grid.order < blocks.count else { return }
        let edit = TableEditing.deleteTable(in: tv.string, table: blocks[grid.order])
        tv.window?.makeFirstResponder(tv)
        tv.apply(edit)
    }

    // MARK: Leaving the grid

    func leave(grid: TableGridView, after: Bool) {
        guard let tv = textView else { return }
        let blocks = gridBlocks
        guard grid.order < blocks.count else { return }
        let block = blocks[grid.order]
        let edit = after ? TableEditing.exitAfter(in: tv.string, table: block) : TableEditing.exitBefore(in: tv.string, table: block)
        tv.window?.makeFirstResponder(tv)
        if edit.replacement.isEmpty {
            tv.setSelectedRange(edit.selection)
            tv.scrollRangeToVisible(edit.selection)
        } else {
            tv.apply(edit)
        }
    }

    // MARK: Focus coming from the text view

    /// When the text view's caret lands inside a grid table (arrow keys, a click beside the table, Insert Table, undo,
    /// a find match), keyboard focus moves into the matching cell. Wider selections only tint the grid.
    func scheduleHandOff() {
        guard !handOffScheduled else { return }
        handOffScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.handOffScheduled = false
            self.handOffNow()
        }
    }

    @discardableResult
    func handOffNow() -> Bool {
        guard let tv = textView, let window = tv.window, window.firstResponder === tv, !hasFocus,
              analysis.length == tv.textStorage?.length else { return false }
        let sel = tv.selectedRange()
        let blocks = gridBlocks
        guard let k = blocks.firstIndex(where: { sel.location >= $0.range.location && sel.location <= NSMaxRange($0.range) }),
              k < grids.count, !grids[k].isHidden, blocks[k].firstLine != coordinator.sourceTableFirstLine,
              let found = blocks[k].cell(nearest: sel.location) else { return false }
        var local = NSRange(location: found.local, length: 0)
        if sel.length > 0 {
            guard let r = blocks[k].range(of: found.position), sel.location >= r.location, NSMaxRange(sel) <= NSMaxRange(r) else { return false }
            local.length = sel.length
        }
        grids[k].focus(found.position, selection: local)
        return true
    }

    /// Tints the cells covered by a ranged selection in the document text.
    func highlightSelection() {
        guard let tv = textView else { return }
        let sel = tv.selectedRange()
        for (k, block) in gridBlocks.enumerated() where k < grids.count {
            var set = Set<TableCellPosition>()
            if sel.length > 0, NSIntersectionRange(sel, block.range).length > 0 || (sel.location <= block.range.location && NSMaxRange(sel) >= NSMaxRange(block.range)) {
                let whole = sel.location <= block.range.location && NSMaxRange(sel) >= NSMaxRange(block.range)
                for (r, row) in block.cellRanges.enumerated() {
                    for (c, range) in row.enumerated() where whole || NSIntersectionRange(range, sel).length > 0 {
                        set.insert(TableCellPosition(row: r, column: c))
                    }
                }
            }
            grids[k].highlighted = set
        }
    }

    /// A click in the reserved space around a grid (not on a cell) focuses the nearest cell.
    func focusNearestCell(atTextViewPoint point: NSPoint) -> Bool {
        guard let tv = textView else { return false }
        for grid in grids where !grid.isHidden && grid.frame.contains(point) {
            let local = grid.convert(point, from: tv)
            if let pos = grid.nearestCell(toLocal: local) { grid.focus(pos, atEnd: true); return true }
        }
        return false
    }

    /// Backspace at the start of the line below a grid table, or forward-delete at the end of the line above it,
    /// would silently merge text into the table; send the caret into the neighbouring cell instead.
    func enterTable(adjacentToCaret caret: Int, backwards: Bool) -> Bool {
        let blocks = gridBlocks
        for (k, block) in blocks.enumerated() where k < grids.count && !grids[k].isHidden {
            if backwards, caret == NSMaxRange(block.range) + 1 {
                grids[k].focus(TableCellPosition(row: block.cellRanges.count - 1, column: max(0, (block.model?.columnCount ?? 1) - 1)), atEnd: true)
                return true
            }
            if !backwards, caret + 1 == block.range.location {
                grids[k].focus(TableCellPosition(row: 0, column: 0), selection: NSRange(location: 0, length: 0))
                return true
            }
        }
        return false
    }

    func forwardFindAction(_ sender: Any?) { textView?.performTextFinderAction(sender) }
    func open(destination: String) { coordinator.open(destination: destination) }
}

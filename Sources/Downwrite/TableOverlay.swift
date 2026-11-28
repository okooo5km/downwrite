import AppKit
import DownwriteCore

/// Keeps one `TableGridView` per grid table in the document, sits it over the table's collapsed source, writes every
/// edit back to the document as Markdown, and moves focus between the text view and the grids.
@MainActor
final class TableOverlay {
    private struct TypingKey: Hashable { var order: Int; var row: Int; var column: Int }
    private struct StyleSignature: Equatable { var choice: FontChoice; var size: CGFloat; var palette: Palette }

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
        // (As `TableGridView.deinit` does for its cells: a cell view that was never in a window leaves its text system alive.)
        let cells = pool + [measuringCell].compactMap { $0 }
        if Thread.isMainThread { MainActor.assumeIsolated { for cell in cells { cell.takeTextSystemApart() } } }
    }

    // MARK: Sleeping grids' cells

    /// What the grids did, for tests: views made and reused, measurements asleep and awake, wakes and sleeps.
    struct Counts: Equatable {
        var cellsMade = 0, cellsReused = 0, asleepMeasures = 0, awakeMeasures = 0, wakes = 0, sleeps = 0
        /// Times the measuring cell was configured (analysed and styled) for a cell of a sleeping grid.
        var asleepStylings = 0
    }
    var counts = Counts()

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

    func recycle(_ cell: TableCellView) {
        cell.resetForReuse()
        cell.stopWatchingEveryViewsFrame()          // (AppKit registers it again when the superview changes, to none as well)
        if pool.count < Self.poolLimit, !coordinator.isClosed { pool.append(cell) } else { cell.takeTextSystemApart() }
    }

    /// Every grid sleeps and the pool and the measurer are taken apart (the window is closing). Grids wake again when the view is
    /// shown in a window again and they are placed near the screen.
    func releaseCells() {
        for grid in grids where grid.superview == nil { grid.sleep(force: true) }
        for cell in pool { cell.takeTextSystemApart() }
        pool = []
        measuringCell?.takeTextSystemApart()
        measuringCell = nil
    }

    /// Cell views alive in this overlay: in awake grids, in the pool, and the measurer (tests).
    var liveCellViewCount: Int { grids.reduce(0) { $0 + $1.cells.reduce(0) { $0 + $1.count } } + pool.count + (measuringCell == nil ? 0 : 1) }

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
        let blocks = gridBlocks
        while grids.count > blocks.count {
            let gone = grids.removeLast()
            // Do not leave the window without a first responder when the focused grid disappears.
            if gone.hasFocus { tv.window?.makeFirstResponder(tv) }
            gone.removeFromSuperview()
        }
        let signature = StyleSignature(choice: styler.typography.choice, size: styler.typography.size, palette: styler.palette)
        let restyle = signature != lastSignature
        lastSignature = signature
        for (k, block) in blocks.enumerated() {
            guard let model = block.model else { continue }
            let grid: TableGridView
            var created = false
            if k < grids.count {
                grid = grids[k]
            } else {
                // Not in the text view until it is placed near the screen (`updateAttachment`): a grid in the window is drawn into its own
                // backing store at the next display wherever it is, and drawing all 25 grids of `bench.md` at once on opening was a
                // 225 MB peak of surfaces.
                grid = TableGridView(overlay: self, model: model)
                grids.append(grid)
                created = true
            }
            grid.order = k
            grid.isHidden = block.firstLine == coordinator.sourceTableFirstLine || hiddenLines.contains(block.firstLine)
            // Typing elsewhere re-analyses the document on every keystroke: leave untouched tables alone.
            let width = availableWidth
            if grid.model != model || restyle || created {
                grid.apply(model: model, forceRestyle: restyle)
                grid.relayout(maxTableWidth: width)
            } else if abs(grid.maxTableWidth - width) > 0.5 {
                grid.relayout(maxTableWidth: width)
            }
        }
        highlightSelection()
        consumePendingFocus()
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

    func setPalette() {
        lastSignature = nil           // forces a restyle on the next sync
        grids.forEach { $0.restyleAllCells() }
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
    /// but never made and freed on alternate steps. With VoiceOver on every grid is in and awake. Every grid is a stack of text views (one per
    /// cell, about 1,100 views for 25 tables), and AppKit walks every view in the window on each step of a resize or move and posts
    /// geometry notifications for it: the largest cost of resizing a document with many tables, and the window-move stalls. The
    /// frames are still kept up to date by `reposition` (from the layout, not from the view), so a grid comes back in place.
    func updateAttachment() {
        guard let tv = textView, !coordinator.isClosed else { return }
        let near = tv.nearVisibleRect
        let awake = near.insetBy(dx: 0, dy: -max(tv.visibleRect.height, 200))
        let all = keepsEveryGridAttached
        var heightChanged = false
        for grid in grids {
            // (A grid never placed has an empty frame at the origin, which `intersects` counts as inside.)
            let wanted = all || grid.holdsKeyboard || (!grid.isParked && !grid.frame.isEmpty && grid.frame.intersects(near))
            if wanted {
                if grid.wake() { heightChanged = true }
                if grid.superview == nil { tv.addSubview(grid) }
            } else {
                if grid.superview != nil { grid.removeFromSuperview() }
                if !grid.isAsleep, grid.frame.isEmpty || !grid.frame.intersects(awake) { grid.sleep() }
            }
        }
        coordinator.updateCardAttachment()          // (the other cards follow the same rule: scrolling and VoiceOver reach them here)
        // (After the loop: the restyle this asks for must find every grid where this pass left it.)
        if heightChanged { onReservedHeightsChanged?() }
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

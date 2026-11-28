import AppKit
import DownwriteCore

// MARK: - Shared bits

enum GridMetrics {
    static let padX: CGFloat = 12
    static let padY: CGFloat = 7
    static let minColumn: CGFloat = 76
    /// Floor for the squeeze that keeps a table with many columns inside the text column.
    static let narrowestColumn: CGFloat = 40
    /// Room left of the table for the row grips, right of it for the "add column" strip.
    static let leftGutter: CGFloat = 28
    static let rightGutter: CGFloat = 28
    /// Room above the table for the column grips.
    static let top: CGFloat = 18
    /// Room below the table for the "add row" strip and some air before the next paragraph.
    static let bottom: CGFloat = 30
    static let corner: CGFloat = 9
}

/// Carries a `TableCommand` through the responder chain (`NSApp.sendAction` takes an `Any?` sender).
final class TableCommandBox: NSObject {
    let command: TableCommand
    init(_ command: TableCommand) { self.command = command }
}

/// What a context-menu item should do and where.
final class TableMenuPayload: NSObject {
    let command: TableCommand
    let position: TableCellPosition
    init(_ command: TableCommand, _ position: TableCellPosition) { self.command = command; self.position = position }
}

extension TableCommand {
    var title: String {
        switch self {
        case .insertRowAbove: return "Insert Row Above"
        case .insertRowBelow: return "Insert Row Below"
        case .insertColumnLeft: return "Insert Column Left"
        case .insertColumnRight: return "Insert Column Right"
        case .deleteRow: return "Delete Row"
        case .deleteColumn: return "Delete Column"
        case .moveRowUp: return "Move Row Up"
        case .moveRowDown: return "Move Row Down"
        case .moveColumnLeft: return "Move Column Left"
        case .moveColumnRight: return "Move Column Right"
        case .duplicateRow: return "Duplicate Row"
        case .duplicateColumn: return "Duplicate Column"
        case .clearRow: return "Clear Row"
        case .clearColumn: return "Clear Column"
        case .align(let a):
            switch a {
            case .left: return "Align Left"
            case .center: return "Align Center"
            case .right: return "Align Right"
            case .none: return "Default Alignment"
            }
        case .sortAscending: return "Sort Column A → Z"
        case .sortDescending: return "Sort Column Z → A"
        case .editAsMarkdown: return "Edit as Markdown"
        case .deleteTable: return "Delete Table"
        }
    }
}

// MARK: - Cell

/// One editable cell of a table grid: a small TextKit 1 text view that edits the cell's Markdown source and shows it
/// with the same hide-the-syntax behaviour as the main editor.
final class TableCellView: NSTextView, NSTextViewDelegate {
    weak var grid: TableGridView?
    /// Set on the overlay's one measuring cell (`TableOverlay.measurer`), which belongs to no grid: where it takes its styler from.
    weak var measuringFor: TableOverlay?
    var position = TableCellPosition(row: 0, column: 0)
    private(set) var isHeader = false
    private(set) var cellAlignment = TableModel.Alignment.none
    private var analysis = TableCellView.emptyAnalysis
    private var lastHidden = Set<Int>()
    private var isStyling = false
    private var focused = false
    /// A new or recycled view is styled in full by its first `configure`, whatever it is given, so a view's look never depends on what
    /// it showed before (or on its having shown nothing): a reused view and a new one end up the same, and the same as the measurer's.
    private var needsFirstStyle = true
    /// True on the overlay's measuring cell. It has no accessibility names, and it always takes the text it is given: a cell's own view keeps what the user typed when that means the
    /// same, the measurer shows one cell after another and must never keep the last one's text for the next.
    var isMeasurer = false
    /// True once `configure` has given the view its place in a table, until it is given back (`resetForReuse`); never on the
    /// measurer. The accessibility names are worked out from the place when they are asked for (below) instead of being stored
    /// through `setAccessibilityIdentifier` / `setAccessibilityLabel`: each of those calls costs about 0.02 ms whatever the value
    /// (AppKit's `NSAccessibilitySetObjectValueForAttribute` formats a string on every call), which was 0.04 ms of the 0.11 ms it
    /// takes to reset a cell and a tenth of configuring one.
    private var isNamed = false

    override func accessibilityIdentifier() -> String {
        isNamed ? "table-cell-\(position.row)-\(position.column)" : super.accessibilityIdentifier()
    }

    override func accessibilityLabel() -> String? {
        guard isNamed else { return super.accessibilityLabel() }
        return isHeader ? "Table header, column \(position.column + 1)" : "Table cell, row \(position.row), column \(position.column + 1)"
    }

    private static let emptyAnalysis = MarkdownAnalyzer.analyzeTableCell("")

    static func make() -> TableCellView {
        let storage = NSTextStorage()
        let layout = DWLayoutManager()
        storage.addLayoutManager(layout)
        let container = NSTextContainer(size: NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        layout.addTextContainer(container)
        let tv = TableCellView(frame: NSRect(x: 0, y: 0, width: 100, height: 30), textContainer: container)
        tv.minSize = .zero
        tv.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        tv.isVerticallyResizable = false
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = []
        tv.isRichText = false
        tv.importsGraphics = false
        tv.allowsUndo = false          // edits are written to the document, which owns undo
        tv.usesFindBar = false
        tv.usesFontPanel = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticDashSubstitutionEnabled = false
        tv.isAutomaticLinkDetectionEnabled = false
        tv.isAutomaticTextReplacementEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.isAutomaticTextCompletionEnabled = false
        tv.isGrammarCheckingEnabled = false
        tv.drawsBackground = false
        tv.focusRingType = .none
        tv.textContainerInset = NSSize(width: GridMetrics.padX, height: GridMetrics.padY)
        tv.delegate = tv
        return tv
    }

    // MARK: Content

    /// Brings the view in line with the model. Text the user is typing is left alone when it already means the same.
    func configure(position p: TableCellPosition, text: String, header: Bool, alignment: TableModel.Alignment, force: Bool = false) {
        isNamed = !isMeasurer          // (the names follow `position` and `isHeader`: see `accessibilityIdentifier()`)
        position = p
        var restyle = force || needsFirstStyle
        needsFirstStyle = false
        if isMeasurer || TableModel.normalize(string) != text {
            string = text
            if focused { setSelectedRange(NSRange(location: (text as NSString).length, length: 0)) }
            restyle = true
        }
        if header != isHeader || alignment != cellAlignment { isHeader = header; cellAlignment = alignment; restyle = true }
        if restyle || textStorage?.length != analysis.length { restyleCell(reanalyze: true) }
    }

    private var textAlignment: NSTextAlignment {
        switch cellAlignment {
        case .center: return .center
        case .right: return .right
        default: return .left
        }
    }

    /// While the cell is not being edited no selection touches it, so every marker is hidden.
    private var effectiveSelection: NSRange { focused ? selectedRange() : NSRange(location: Int.max / 2, length: 0) }

    func restyleCell(reanalyze: Bool) {
        guard let styler = grid?.styler ?? measuringFor?.styler, let storage = textStorage, !isStyling else { return }
        isStyling = true
        defer { isStyling = false }
        let overlay = grid?.overlay ?? measuringFor
        if reanalyze || analysis.length != storage.length {
            // (Kept by the overlay for the next time this text is styled: `TableOverlay.cellAnalysis`.)
            analysis = overlay?.cellAnalysis(of: string, typing: focused) ?? MarkdownAnalyzer.analyzeTableCell(string)
        }
        overlay?.counts.cellStylings += 1
        let sel = effectiveSelection
        styler.styleCell(storage: storage, analysis: analysis, selection: sel, header: isHeader, alignment: textAlignment)
        let hidden = analysis.hiddenMarkerIndices(selection: sel)
        let markersMoved = hidden != lastHidden
        lastHidden = hidden
        typingAttributes = styler.cellBaseAttributes(header: isHeader, alignment: textAlignment)
        let accent = styler.palette.accent.nsColor, selection = styler.palette.selection.nsColor
        if insertionPointColor != accent { insertionPointColor = accent }
        // (Setting the selection attributes asks for a redisplay of the selection, which lays the cell out: only when they change.)
        if (selectedTextAttributes[.backgroundColor] as? NSColor) != selection { selectedTextAttributes = [.backgroundColor: selection] }
        needsDisplay = true
        // Showing or hiding `**` changes how wide the text is, so the column has to follow.
        if markersMoved { grid?.cellMetricsChanged() }
    }

    // MARK: Reuse

    /// Back to what `make()` returns, for another cell of any table (`TableOverlay.recycle`): text, selection, position, header,
    /// alignment, analysis, focus, names, frame and container. The look is redone in full by the next `configure` (`needsFirstStyle`).
    func resetForReuse() {
        // (First: with no grid and `isStyling` set, nothing below can reach the document through `textDidChange`.)
        grid = nil
        isStyling = true
        if hasMarkedText() { unmarkText() }
        string = ""
        setSelectedRange(NSRange(location: 0, length: 0))
        isStyling = false
        position = TableCellPosition(row: 0, column: 0)
        isHeader = false
        cellAlignment = .none
        analysis = Self.emptyAnalysis
        lastHidden = []
        focused = false
        needsFirstStyle = true
        isNamed = false
        frame = NSRect(x: 0, y: 0, width: 100, height: 30)
        textContainer?.containerSize = NSSize(width: 100, height: CGFloat.greatestFiniteMagnitude)
    }

    /// Takes the view's own text system apart (storage → layout manager): a cell text view that was never in a window otherwise leaves
    /// them alive after it is gone (see `TableGridView.deinit`). The view is not used again.
    func takeTextSystemApart() {
        if let layout = layoutManager { textStorage?.removeLayoutManager(layout) }
    }

    // MARK: Measuring

    var naturalWidth: CGFloat {
        guard let storage = textStorage else { return 0 }
        return ceil(storage.size().width) + 2 * GridMetrics.padX + 2
    }

    func height(forColumnWidth width: CGFloat, minLine: CGFloat) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer else { return minLine + 2 * GridMetrics.padY }
        tc.containerSize = NSSize(width: Self.containerWidth(forColumnWidth: width), height: CGFloat.greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        return max(lm.usedRect(for: tc).height, minLine) + 2 * GridMetrics.padY
    }

    static func containerWidth(forColumnWidth width: CGFloat) -> CGFloat { max(1, width - 2 * GridMetrics.padX) }

    /// What the text laid out for a column `width` wide took: the height of the used rect (what `height(forColumnWidth:minLine:)`
    /// reads, before the minimum line and the padding), and, when all of it is on one line, that line's width (0 for no text).
    /// The same calls as `height(forColumnWidth:minLine:)`, so a height made from `usedHeight` is the height that would return.
    func fit(forColumnWidth width: CGFloat) -> (usedHeight: CGFloat, oneLineWidth: CGFloat?) {
        guard let lm = layoutManager, let tc = textContainer else { return (0, nil) }
        tc.containerSize = NSSize(width: Self.containerWidth(forColumnWidth: width), height: CGFloat.greatestFiniteMagnitude)
        lm.ensureLayout(for: tc)
        let usedHeight = lm.usedRect(for: tc).height
        let glyphs = lm.numberOfGlyphs
        if glyphs == 0 { return (usedHeight, 0) }
        // (A text that ends in a line break has a second, empty line: not one line.)
        guard lm.extraLineFragmentTextContainer == nil else { return (usedHeight, nil) }
        var first = NSRange(location: 0, length: 0)
        let used = lm.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: &first)
        return (usedHeight, NSMaxRange(first) >= glyphs ? used.width : nil)
    }

    // MARK: Superview

    /// An `NSTextView` whose superview is not a clip view observes the frame changes of *every* view in the app: AppKit's private
    /// `-[NSTextView _setSuperview:]` registers it for `NSViewFrameDidChangeNotification` with no object (to notice being put into a
    /// scroll view later), after `viewDidMoveToSuperview` has run, so a subclass cannot undo it there. A cell's superview is always its
    /// grid, so every cell of every grid was on that list, and each frame change anywhere (hundreds per step of a window resize or
    /// move) called about 1,100 cells on `bench.md`: 90–250 µs a notification, 82 fps instead of 119 in a live resize. A cell is never
    /// in a clip view: the grid calls this right after adding it. (Only the cell as observer: its container's own observation of the
    /// cell's frame stays.)
    func stopWatchingEveryViewsFrame() {
        NotificationCenter.default.removeObserver(self, name: NSView.frameDidChangeNotification, object: nil)
    }

    // MARK: Focus

    override func becomeFirstResponder() -> Bool {
        let ok = super.becomeFirstResponder()
        if ok {
            focused = true
            restyleCell(reanalyze: false)
            grid?.cellDidBecomeFocused(self)
        }
        return ok
    }

    override func resignFirstResponder() -> Bool {
        let ok = super.resignFirstResponder()
        if ok {
            focused = false
            // An unfocused cell must not keep drawing its old selection (e.g. the text Tab selected on arrival).
            if selectedRange().length > 0 { setSelectedRange(NSRange(location: 0, length: 0)) }
            restyleCell(reanalyze: false)
            grid?.cellDidResignFocus(self)
        }
        return ok
    }

    // MARK: Delegate

    func textDidChange(_ notification: Notification) {
        guard !isStyling, !hasMarkedText() else { return }
        restyleCell(reanalyze: true)
        grid?.cellTextChanged(self)
    }

    func textViewDidChangeSelection(_ notification: Notification) {
        guard !isStyling, focused, !hasMarkedText() else { return }
        if analysis.hiddenMarkerIndices(selection: selectedRange()) != lastHidden { restyleCell(reanalyze: false) }
    }

    // MARK: Keys

    override func insertTab(_ sender: Any?) {
        if hasMarkedText() { super.insertTab(sender) } else { grid?.tab(from: position, backwards: false) }
    }

    override func insertBacktab(_ sender: Any?) {
        if hasMarkedText() { super.insertBacktab(sender) } else { grid?.tab(from: position, backwards: true) }
    }

    override func insertNewline(_ sender: Any?) {
        if hasMarkedText() { super.insertNewline(sender); return }
        // Depending on the key bindings ⇧Return arrives here rather than as a line break.
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true { insertLineBreak(sender) } else { grid?.returnKey(from: position) }
    }

    /// ⇧Return / ⌥Return: a line break inside the cell (Markdown tables cannot hold real newlines).
    override func insertLineBreak(_ sender: Any?) { insertText("<br>", replacementRange: selectedRange()) }
    override func insertNewlineIgnoringFieldEditor(_ sender: Any?) { insertText("<br>", replacementRange: selectedRange()) }

    override func cancelOperation(_ sender: Any?) { grid?.leave(after: true) }

    private func fragmentTop(forCharacter loc: Int) -> CGFloat {
        guard let lm = layoutManager, let tc = textContainer, (string as NSString).length > 0 else { return 0 }
        lm.ensureLayout(for: tc)
        let ch = min(max(0, loc), (string as NSString).length - 1)
        return lm.lineFragmentRect(forGlyphAt: lm.glyphIndexForCharacter(at: ch), effectiveRange: nil).minY
    }

    private var caretOnFirstLine: Bool { fragmentTop(forCharacter: selectedRange().location) <= fragmentTop(forCharacter: 0) + 0.5 }
    private var caretOnLastLine: Bool {
        fragmentTop(forCharacter: selectedRange().location) >= fragmentTop(forCharacter: (string as NSString).length - 1) - 0.5
    }

    override func moveUp(_ sender: Any?) {
        if selectedRange().length == 0, caretOnFirstLine, !hasMarkedText() { grid?.step(from: position, dRow: -1, dColumn: 0, atEnd: true) }
        else { super.moveUp(sender) }
    }

    override func moveDown(_ sender: Any?) {
        if selectedRange().length == 0, caretOnLastLine, !hasMarkedText() { grid?.step(from: position, dRow: 1, dColumn: 0, atEnd: false) }
        else { super.moveDown(sender) }
    }

    override func moveLeft(_ sender: Any?) {
        let sel = selectedRange()
        if sel.length == 0, sel.location == 0, !hasMarkedText() { grid?.step(from: position, dRow: 0, dColumn: -1, atEnd: true) }
        else { super.moveLeft(sender) }
    }

    override func moveRight(_ sender: Any?) {
        let sel = selectedRange()
        if sel.length == 0, sel.location == (string as NSString).length, !hasMarkedText() { grid?.step(from: position, dRow: 0, dColumn: 1, atEnd: false) }
        else { super.moveRight(sender) }
    }

    // MARK: Editing commands

    /// Pasting spreadsheet or Markdown-table data fills several cells; anything else is flattened to one line.
    override func paste(_ sender: Any?) {
        guard let s = NSPasteboard.general.string(forType: .string) else { return }
        if let values = TableModel.pastedGrid(from: s) {
            grid?.pasteGrid(values, from: position)
        } else {
            let flat = s.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ")
                .replacingOccurrences(of: "\r", with: " ").replacingOccurrences(of: "\t", with: " ")
            insertText(flat, replacementRange: selectedRange())
        }
    }

    /// ⌘B, ⌘I … format the text of the cell.
    @objc func dwApplyFormat(_ sender: Any?) {
        guard let box = sender as? FormatCommandBox, !box.command.isBlockLevel,
              let edit = Formatter.apply(box.command, to: string, selection: selectedRange()) else { NSSound.beep(); return }
        let flat = edit.replacement.replacingOccurrences(of: "\n", with: " ")
        guard shouldChangeText(in: edit.range, replacementString: flat) else { return }
        textStorage?.replaceCharacters(in: edit.range, with: flat)
        didChangeText()
        setSelectedRange(edit.selection)
    }

    @objc func dwIndent(_ sender: Any?) { grid?.tab(from: position, backwards: false) }
    @objc func dwOutdent(_ sender: Any?) { grid?.tab(from: position, backwards: true) }

    override func performTextFinderAction(_ sender: Any?) { grid?.forwardFindAction(sender) }

    override func menu(for event: NSEvent) -> NSMenu? { grid?.makeMenu(at: position, includeEditing: true) }

    override func mouseDown(with event: NSEvent) {
        if event.modifierFlags.contains(.command), event.clickCount == 1 {
            let index = characterIndexForInsertion(at: convert(event.locationInWindow, from: nil))
            if let link = analysis.link(at: index) { grid?.open(destination: link.destination); return }
        }
        super.mouseDown(with: event)
    }
}

private extension FormatCommand {
    /// Commands that only make sense for whole lines of the document, not inside a table cell.
    var isBlockLevel: Bool {
        switch self {
        case .heading, .body, .bulletList, .numberedList, .taskList, .blockQuote, .codeBlock, .horizontalRule, .formatTable, .insertTable:
            return true
        default:
            return false
        }
    }
}

// MARK: - Grid

/// An editable grid for one Markdown table, drawn over the table's (collapsed) source: row and column grips that
/// drag to reorder and click for a menu, add strips, a right-click menu, Tab navigation. All changes go back to the
/// document as Markdown through `TableOverlay`.
final class TableGridView: NSView {
    private enum AddKind { case row, column }
    private struct Drag {
        var isRow: Bool
        var index: Int
        var gap: Int
    }
    private enum Hit {
        case none, cell(TableCellPosition), rowGrip(Int), columnGrip(Int), addRow, addColumn
    }

    /// Weak: during teardown a focused cell can resign after the overlay (owned by the coordinator) is gone.
    weak var overlay: TableOverlay?
    private(set) var model: TableModel
    /// The cell views, row by row. Empty while the grid sleeps (`isAsleep`): call `wake()` first to reach a cell.
    private(set) var cells: [[TableCellView]] = []
    /// Position among the document's grid tables.
    var order = 0
    /// Where the table this grid shows was in the text at the last sync (`TableBlock.range`): with the edit made since, what tells
    /// this grid's table from another with the same cells (`TableMatching`). Nil when not known.
    var sourceRange: NSRange?

    /// A sleeping grid has no cell views: it keeps its model and every size (column widths, row heights, table size, total height,
    /// the width it was measured for), which the overlay's one measuring cell keeps up to date (`relayout`). A grid is made asleep and
    /// woken (`wake`, cells made or taken from the overlay's pool and configured, `relayout`) only before it goes into the text view;
    /// it goes back to sleep far from the screen (`TableOverlay.updateAttachment`). Never asleep while it has the keyboard or is in
    /// the view hierarchy.
    private(set) var isAsleep = true
    /// Cell views made ahead for a sleeping grid that has come near the screen (`warm`), row by row in one list, each configured for
    /// `model` and the current style and in no view yet. `wake()` takes them, so what is left for it is to put them in and lay out.
    /// Dropped when the model or the style changes, when the grid goes far again, and when the window closes.
    private(set) var warmCells: [TableCellView] = []
    /// What a sleeping grid keeps of one cell between measurements, so that a change of the column width alone (a window resize)
    /// neither analyses nor styles it again.
    private struct SleepingCell {
        /// The cell's natural width as the measurer found it.
        var natural: CGFloat
        /// The cell's styled text as the measurer made it, for laying out again at another width: kept only once the text has taken
        /// more than one line or had to be styled again for a layout, since a text on one line is rarely laid out again
        /// (`knownUsedHeight`) and a styled text is about 2.5 KB a cell. Never for an empty text or one that ends in a line break:
        /// their layout also reads the view's typing attributes.
        var text: NSAttributedString?
        /// The column width of the last layout (negative: none yet), the used height it gave, and, when the text was all on one
        /// line there, that line's width.
        var width: CGFloat = -1
        var usedHeight: CGFloat = 0
        var oneLineWidth: CGFloat?

        /// The used height at column width `w`, when the last layout says it without another: the same width, or a text that was
        /// on one line and still fits on one (a line is as tall whatever room is left beside it). The line must fit with a point
        /// to spare; anything closer is laid out.
        func knownUsedHeight(forColumnWidth w: CGFloat) -> CGFloat? {
            guard width >= 0 else { return nil }
            if w == width { return usedHeight }
            if let line = oneLineWidth, TableCellView.containerWidth(forColumnWidth: w) >= ceil(line) + 1 { return usedHeight }
            return nil
        }
    }

    /// While asleep: what the measurer found for each cell of the current model in the current style (nil: measure again in full).
    /// Dropped whenever the model or the font changes (`apply`) and when the grid wakes or sleeps; kept through a change of the
    /// palette alone (`recolour`). Never looked up by a cell's text: it is the grid's own model's, position by position.
    private var sleepingCells: [[SleepingCell]]?

    /// Sleeping cells whose styled text is kept (tests).
    var keptSleepingTexts: Int { sleepingCells?.joined().filter { $0.text != nil }.count ?? 0 }

    private(set) var columnWidths: [CGFloat] = []
    private(set) var rowHeights: [CGFloat] = []
    private(set) var tableSize = CGSize.zero
    private(set) var totalHeight: CGFloat = GridMetrics.top + GridMetrics.bottom
    private(set) var maxTableWidth: CGFloat = 0

    private(set) var focusedPosition: TableCellPosition?
    /// Cells touched by a ranged selection in the document text (e.g. a find match), tinted.
    var highlighted: Set<TableCellPosition> = [] { didSet { if oldValue != highlighted { needsDisplay = true } } }
    private var hoverRow: Int?
    private var hoverColumn: Int?
    private var hoverAdd: AddKind?
    private var pointerInside = false
    private var drag: Drag?
    private var isReconciling = false

    var styler: MarkdownStyler? { overlay?.styler }
    private var palette: Palette? { overlay?.styler.palette }
    private var rowCount: Int { model.rowCount }
    private var columnCount: Int { model.columnCount }

    init(overlay: TableOverlay, model: TableModel) {
        self.overlay = overlay
        self.model = model
        super.init(frame: .zero)
        setAccessibilityIdentifier("table-grid")
        setAccessibilityLabel("Table")
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    /// Each cell's own text system (`TableCellView.make`) is taken apart with the grid: a cell text view that was never in a window
    /// leaves its text storage and layout manager alive after it is gone (211 of 1,060 cells' on `bench.md`, measured in
    /// `EditorLifetimeTests`), and a grid far from the screen is never in one.
    deinit {
        let systems = (cells.joined() + warmCells).compactMap { cell in cell.layoutManager.map { (cell.textStorage, $0) } }
        for (storage, layout) in systems { storage?.removeLayoutManager(layout) }
    }

    override var isFlipped: Bool { true }

    // MARK: Model → views

    func apply(model new: TableModel, forceRestyle: Bool = false) {
        if isAsleep {
            // No views to bring in line: the sizes are measured again by the next `relayout`.
            dropWarmCells()
            model = new
            sleepingCells = nil
            return
        }
        let focusBefore = focusedPosition
        model = new
        isReconciling = true
        defer {
            isReconciling = false
            // The focused cell can vanish (undoing an added row or column): keep the keyboard in the table.
            if let f = focusBefore, !(window?.firstResponder is TableCellView) {
                focus(TableCellPosition(row: min(f.row, new.rowCount - 1), column: min(f.column, new.columnCount - 1)), atEnd: true)
            }
        }
        // Rows and columns beyond the new shape go; missing ones are created.
        while cells.count > new.rowCount { cells.removeLast().forEach { discard($0) } }
        for r in 0..<new.rowCount {
            if r >= cells.count { cells.append([]) }
            while cells[r].count > new.columnCount { discard(cells[r].removeLast()) }
            while cells[r].count < new.columnCount {
                let cell = overlay?.dequeueCell() ?? TableCellView.make()
                cell.grid = self
                addSubview(cell)
                cell.stopWatchingEveryViewsFrame()     // (AppKit's watch of every view's frame for a text view outside a clip view)
                cells[r].append(cell)
            }
        }
        for r in 0..<new.rowCount {
            for c in 0..<new.columnCount {
                cells[r][c].configure(position: TableCellPosition(row: r, column: c), text: new.cell(r, c), header: r == 0,
                                      alignment: new.alignments[c], force: forceRestyle)
            }
        }
        if let f = focusedPosition, !new.contains(f) { focusedPosition = nil }
        needsDisplay = true
    }

    /// A cell view this grid no longer shows goes back to the overlay's pool (or is taken apart when there is no overlay).
    private func discard(_ cell: TableCellView) {
        cell.removeFromSuperview()
        if let overlay { overlay.recycle(cell) } else { cell.takeTextSystemApart() }
    }

    /// The palette changed and nothing else (`TableOverlay.recolourIfOnlyThePaletteChanged`): colours only, so no size this grid holds
    /// can change and none is measured. Awake, each cell is styled again from the analysis it has (no `analyzeTableCell`, and the
    /// grid's column widths, row heights and frames are not touched: the cell's fonts, kerns and paragraph are what they were, so
    /// its own layout comes out the same when it is next drawn). Asleep, `sleepingCells` stays as it is: the sizes are right, and the
    /// styled texts kept in it hold the old colours, which is harmless because they are only ever put into the overlay's measuring
    /// cell to be laid out for a height (`relayout`), never drawn and never handed to a cell that is (waking configures real cells
    /// from the model). Cells made ahead are real cells styled with the old colours: they go back to the pool.
    func recolour() {
        if isAsleep { dropWarmCells(); return }
        isReconciling = true          // (a restyle that only changes colours must never measure the grid)
        for row in cells { for cell in row { cell.restyleCell(reanalyze: false) } }
        isReconciling = false
        needsDisplay = true
    }

    // MARK: Layout

    /// Sizes columns and rows for `maxTableWidth` and positions the cells. Returns true when the height changed.
    /// Awake, the cells measure themselves; asleep, the overlay's one measuring cell is configured as each cell would be (`configure`
    /// → `naturalWidth` / `height(forColumnWidth:minLine:)`, the same calls), so the sizes are the same either way (`GridSleepTests`).
    @discardableResult
    func relayout(maxTableWidth width: CGFloat) -> Bool {
        maxTableWidth = width
        let naturals: [[CGFloat]]
        let cellHeight: (Int, Int, CGFloat, CGFloat) -> CGFloat
        var kept: [[SleepingCell]] = []
        if isAsleep {
            guard let overlay else { return false }
            let measurer = overlay.measurer
            overlay.counts.asleepMeasures += 1
            // The measurer's styled text of the cell it shows, when that text lays out as the cell's own would from the storage alone:
            // an empty text, or one that ends in a line break, also gets an extra line fragment from the view's typing attributes,
            // which are the last configured cell's, so such a cell is configured whenever it is laid out.
            func styledText() -> NSAttributedString? {
                guard let storage = measurer.textStorage, storage.length > 0, !Self.endsInLineBreak(storage.string) else { return nil }
                return NSAttributedString(attributedString: storage)
            }
            // (A full measure styles each cell once; the styled texts serve the heights below, which need the column widths first.)
            var styled: [[NSAttributedString?]]?
            if let known = sleepingCells, known.count == rowCount, known.allSatisfy({ $0.count == columnCount }) {
                kept = known
            } else {
                overlay.counts.asleepStylings += rowCount * columnCount
                var texts: [[NSAttributedString?]] = []
                for r in 0..<rowCount {
                    var row: [SleepingCell] = [], rowTexts: [NSAttributedString?] = []
                    for c in 0..<columnCount {
                        configureMeasurer(measurer, r, c)
                        row.append(SleepingCell(natural: measurer.naturalWidth))
                        rowTexts.append(styledText())
                    }
                    kept.append(row); texts.append(rowTexts)
                }
                styled = texts
            }
            naturals = kept.map { $0.map(\.natural) }
            cellHeight = { r, c, w, minLine in
                // Known without a layout: the column kept its width, or the cell's one line still fits.
                if let known = kept[r][c].knownUsedHeight(forColumnWidth: w) { return max(known, minLine) + 2 * GridMetrics.padY }
                var text = kept[r][c].text ?? styled?[r][c]
                var styledNow = false
                if let text {
                    measurer.textStorage?.setAttributedString(text)
                } else {
                    // An empty cell (once: nothing fits in less), or a one-line cell whose column has become too narrow for it, or
                    // nearly (once: its text is kept below).
                    overlay.counts.asleepStylings += 1
                    self.configureMeasurer(measurer, r, c)
                    text = styledText()
                    styledNow = true
                }
                overlay.counts.asleepLayouts += 1
                let fit = measurer.fit(forColumnWidth: w)
                kept[r][c].width = w
                kept[r][c].usedHeight = fit.usedHeight
                kept[r][c].oneLineWidth = fit.oneLineWidth
                if fit.oneLineWidth == nil || styledNow { kept[r][c].text = text }
                return max(fit.usedHeight, minLine) + 2 * GridMetrics.padY
            }
        } else {
            guard cells.count == rowCount, cells.allSatisfy({ $0.count == columnCount }) else { return false }
            overlay?.counts.awakeMeasures += 1
            naturals = cells.map { $0.map(\.naturalWidth) }
            cellHeight = { [unowned self] r, c, w, minLine in self.cells[r][c].height(forColumnWidth: w, minLine: minLine) }
        }
        let natural = (0..<columnCount).map { c in (0..<rowCount).map { naturals[$0][c] }.max() ?? 0 }
        // Many columns shrink below the usual minimum (and wrap) rather than run off the edge of the text column.
        let minimum = max(GridMetrics.narrowestColumn, min(GridMetrics.minColumn, width / CGFloat(max(1, columnCount))))
        columnWidths = TableLayout.columnWidths(natural: natural.map { Double($0) }, available: Double(width),
                                                minimum: Double(minimum)).map { CGFloat($0) }
        guard let styler else { return false }
        let minLine = styler.cellLineHeight
        rowHeights = (0..<rowCount).map { r in
            (0..<columnCount).map { cellHeight(r, $0, columnWidths[$0], minLine) }.max() ?? (minLine + 2 * GridMetrics.padY)
        }
        if isAsleep {
            sleepingCells = kept           // (with the heights just laid out, for the next width)
        } else {
            var y = GridMetrics.top
            for r in 0..<rowCount {
                var x = GridMetrics.leftGutter
                for c in 0..<columnCount {
                    let frame = NSRect(x: x, y: y, width: columnWidths[c], height: rowHeights[r])
                    if cells[r][c].frame != frame { cells[r][c].frame = frame }
                    x += columnWidths[c]
                }
                y += rowHeights[r]
            }
        }
        tableSize = CGSize(width: columnWidths.reduce(0, +), height: rowHeights.reduce(0, +))
        let total = GridMetrics.top + tableSize.height + GridMetrics.bottom
        let changed = abs(total - totalHeight) > 0.5
        totalHeight = total
        needsDisplay = true
        window?.invalidateCursorRects(for: self)
        return changed
    }

    private static func endsInLineBreak(_ s: String) -> Bool {
        guard let last = s.utf16.last else { return false }
        return last == 10 || last == 13 || last == 0x85 || last == 0x2028 || last == 0x2029 || last == 0x0C || last == 0x0B
    }

    /// The measurer shows cell (r, c) as that cell's own view would, unfocused (a grid with the keyboard never sleeps).
    private func configureMeasurer(_ measurer: TableCellView, _ r: Int, _ c: Int) {
        measurer.configure(position: TableCellPosition(row: r, column: c), text: model.cell(r, c), header: r == 0,
                           alignment: model.alignments[c], force: true)
    }

    // MARK: Sleeping

    /// True while a cell has the keyboard or input-method text: such a grid stays awake and in the view hierarchy.
    var holdsKeyboard: Bool {
        hasFocus || cells.contains { row in row.contains { $0.hasMarkedText() || ($0.window != nil && $0.window?.firstResponder === $0) } }
    }

    /// Makes the cell views (from the overlay's pool when it has some) and measures with them: the code a new grid ran before grids
    /// slept. Sizes come out as they were measured asleep (`GridSleepTests`); returns true if the height did change after all, and the
    /// caller then tells the overlay (`heightsChanged`) once it is done with the grids.
    @discardableResult
    func wake() -> Bool {
        guard isAsleep, let overlay else { return false }
        isAsleep = false
        sleepingCells = nil
        overlay.counts.wakes += 1
        // The cells made ahead go in first; `apply` makes the ones still missing and finds nothing to do for these.
        let columns = max(1, columnCount)
        for (k, cell) in warmCells.enumerated() {
            if k % columns == 0 { cells.append([]) }
            addSubview(cell)
            cell.stopWatchingEveryViewsFrame()
            cells[cells.count - 1].append(cell)
        }
        warmCells = []
        apply(model: model)
        return relayout(maxTableWidth: maxTableWidth)
    }

    /// Cells this sleeping grid still lacks before `wake()` has none to make.
    var cellsLeftToWarm: Int { isAsleep ? max(0, rowCount * columnCount - warmCells.count) : 0 }

    /// Makes and configures up to `limit` more of a sleeping grid's cells ahead of its wake, without putting them in a view or
    /// measuring anything: `TableOverlay` spreads the cost of waking a grid that comes near the screen over several steps this way.
    /// Returns how many it made.
    @discardableResult
    func warm(cells limit: Int) -> Int {
        guard isAsleep, let overlay, columnCount > 0 else { return 0 }
        let total = rowCount * columnCount
        isReconciling = true          // (a cell showing its markers for the first time must not measure the grid: it is asleep)
        defer { isReconciling = false }
        var made = 0
        while made < limit, warmCells.count < total {
            let r = warmCells.count / columnCount, c = warmCells.count % columnCount
            let cell = overlay.dequeueCell()
            cell.grid = self
            cell.stopWatchingEveryViewsFrame()
            cell.configure(position: TableCellPosition(row: r, column: c), text: model.cell(r, c), header: r == 0, alignment: model.alignments[c])
            warmCells.append(cell)
            made += 1
        }
        return made
    }

    /// Gives the cells made ahead back (the table or the style changed, the grid is far again, or the window is closing).
    func dropWarmCells() {
        let views = warmCells
        warmCells = []
        for cell in views { if let overlay { overlay.recycle(cell) } else { cell.takeTextSystemApart() } }
    }

    /// Gives the cell views back to the overlay's pool. Never while the grid is in a view (it would be drawn without its cells), and
    /// not while it has the keyboard, unless `force` (the window is closing).
    func sleep(force: Bool = false, recycling: Bool = true) {
        guard !isAsleep, superview == nil, force || !holdsKeyboard else { return }
        let views = Array(cells.joined())
        cells = []
        isAsleep = true
        sleepingCells = nil
        focusedPosition = nil
        hoverRow = nil; hoverColumn = nil; hoverAdd = nil; pointerInside = false; drag = nil
        overlay?.counts.sleeps += 1
        for cell in views {
            cell.removeFromSuperview()
            if recycling, let overlay { overlay.recycle(cell) } else { cell.grid = nil; cell.takeTextSystemApart() }
        }
    }

    /// The source view is showing (`TableOverlay.shelve`): asleep, with the model and every size kept, and the cell views (and the
    /// ones made ahead) taken apart instead of going to the pool. The grid is out of the view hierarchy already.
    func putAway() {
        let ahead = warmCells
        warmCells = []
        for cell in ahead { cell.grid = nil; cell.takeTextSystemApart() }
        sleep(force: true, recycling: false)
    }

    var tableRect: NSRect { NSRect(x: GridMetrics.leftGutter, y: GridMetrics.top, width: tableSize.width, height: tableSize.height) }

    private func rowRect(_ r: Int) -> NSRect {
        let y = GridMetrics.top + rowHeights.prefix(r).reduce(0, +)
        return NSRect(x: tableRect.minX, y: y, width: tableRect.width, height: rowHeights.indices.contains(r) ? rowHeights[r] : 0)
    }

    private func columnRect(_ c: Int) -> NSRect {
        let x = GridMetrics.leftGutter + columnWidths.prefix(c).reduce(0, +)
        return NSRect(x: x, y: tableRect.minY, width: columnWidths.indices.contains(c) ? columnWidths[c] : 0, height: tableRect.height)
    }

    private func rowGripRect(_ r: Int) -> NSRect {
        let rr = rowRect(r)
        let h = min(30, max(18, rr.height - 8))
        return NSRect(x: tableRect.minX - 22, y: rr.midY - h / 2, width: 15, height: h)
    }

    private func columnGripRect(_ c: Int) -> NSRect {
        let cr = columnRect(c)
        let w = min(36, max(20, cr.width - 16))
        return NSRect(x: cr.midX - w / 2, y: 3, width: w, height: 12)
    }

    private var addColumnRect: NSRect { NSRect(x: tableRect.maxX + 6, y: tableRect.minY, width: 18, height: tableRect.height) }
    private var addRowRect: NSRect { NSRect(x: tableRect.minX, y: tableRect.maxY + 6, width: tableRect.width, height: 18) }

    private func rowIndex(atY y: CGFloat) -> Int? {
        guard y >= tableRect.minY, y < tableRect.maxY else { return nil }
        var edge = tableRect.minY
        for (r, h) in rowHeights.enumerated() { edge += h; if y < edge { return r } }
        return rowHeights.indices.last
    }

    private func columnIndex(atX x: CGFloat) -> Int? {
        guard x >= tableRect.minX, x < tableRect.maxX else { return nil }
        var edge = tableRect.minX
        for (c, w) in columnWidths.enumerated() { edge += w; if x < edge { return c } }
        return columnWidths.indices.last
    }

    private func hit(at p: NSPoint) -> Hit {
        guard tableSize.width > 0 else { return .none }
        if tableRect.contains(p), let r = rowIndex(atY: p.y), let c = columnIndex(atX: p.x) { return .cell(TableCellPosition(row: r, column: c)) }
        if addColumnRect.insetBy(dx: -3, dy: 0).contains(p) { return .addColumn }
        if addRowRect.insetBy(dx: 0, dy: -3).contains(p) { return .addRow }
        if p.x >= tableRect.minX - 26, p.x < tableRect.minX - 1, let r = rowIndex(atY: p.y) { return .rowGrip(r) }
        if p.y >= 0, p.y < GridMetrics.top - 1, let c = columnIndex(atX: p.x) { return .columnGrip(c) }
        return .none
    }

    // MARK: Hit testing and mouse

    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        guard bounds.contains(local), !isHidden else { return nil }
        switch hit(at: local) {
        case .none: return nil
        case .cell: return super.hitTest(point) ?? self
        default: return self
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        for area in trackingAreas { removeTrackingArea(area) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { pointerInside = true; needsDisplay = true }

    override func mouseExited(with event: NSEvent) {
        pointerInside = false
        hoverRow = nil; hoverColumn = nil; hoverAdd = nil
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        pointerInside = true
        var row: Int?, column: Int?, add: AddKind?
        if p.x >= tableRect.minX - 28, p.x <= tableRect.maxX + 28 { row = rowIndex(atY: p.y) }
        if p.y >= 0, p.y <= tableRect.maxY + 28 { column = columnIndex(atX: p.x) }
        switch hit(at: p) {
        case .addRow: add = .row
        case .addColumn: add = .column
        default: break
        }
        if row != hoverRow || column != hoverColumn || add != hoverAdd { hoverRow = row; hoverColumn = column; hoverAdd = add; needsDisplay = true }
    }

    override func resetCursorRects() {
        guard tableSize.width > 0 else { return }
        for r in 0..<rowCount { addCursorRect(rowGripRect(r), cursor: .openHand) }
        for c in 0..<columnCount { addCursorRect(columnGripRect(c), cursor: .openHand) }
        addCursorRect(addColumnRect, cursor: .pointingHand)
        addCursorRect(addRowRect, cursor: .pointingHand)
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        switch hit(at: p) {
        case .rowGrip(let r): trackGrip(isRow: true, index: r, event: event)
        case .columnGrip(let c): trackGrip(isRow: false, index: c, event: event)
        case .addRow:
            perform(.insertRowBelow, at: TableCellPosition(row: rowCount - 1, column: 0))
        case .addColumn:
            perform(.insertColumnRight, at: TableCellPosition(row: 0, column: columnCount - 1))
        case .cell(let pos): focus(pos, atEnd: true)
        case .none: break
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        switch hit(at: p) {
        case .rowGrip(let r): return makeMenu(at: TableCellPosition(row: r, column: focusedPosition?.column ?? 0), includeEditing: false)
        case .columnGrip(let c): return makeMenu(at: TableCellPosition(row: focusedPosition?.row ?? 0, column: c), includeEditing: false)
        case .cell(let pos): return makeMenu(at: pos, includeEditing: false)
        default: return nil
        }
    }

    // MARK: Grip dragging

    private func gap(forPointer p: NSPoint, isRow: Bool) -> Int {
        if isRow {
            var g = 1
            for r in 1..<max(1, rowCount) where p.y > rowRect(r).midY { g = r + 1 }
            return min(max(1, g), max(1, rowCount))
        }
        var g = 0
        for c in 0..<columnCount where p.x > columnRect(c).midX { g = c + 1 }
        return min(max(0, g), columnCount)
    }

    /// Final index of an item dragged from `index` and dropped into the gap before item `gap`.
    static func destination(from index: Int, gap: Int) -> Int { gap > index ? gap - 1 : gap }

    private func trackGrip(isRow: Bool, index: Int, event: NSEvent) {
        guard let window else { return }
        let start = convert(event.locationInWindow, from: nil)
        let draggable = isRow ? index >= 1 : true
        var dragging = false
        // A press that never moves is a click: it opens the menu for that row or column.
        while let e = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]) {
            let p = convert(e.locationInWindow, from: nil)
            if e.type == .leftMouseUp {
                if dragging, let d = drag {
                    let to = Self.destination(from: d.index, gap: d.gap)
                    drag = nil
                    needsDisplay = true
                    if to != d.index { commitMove(isRow: d.isRow, from: d.index, to: to) }
                } else {
                    drag = nil
                    needsDisplay = true
                    popUpMenu(isRow: isRow, index: index)
                }
                return
            }
            if !dragging, draggable, hypot(p.x - start.x, p.y - start.y) > 4 { dragging = true }
            if dragging {
                drag = Drag(isRow: isRow, index: index, gap: gap(forPointer: p, isRow: isRow))
                needsDisplay = true
                displayIfNeeded()          // this loop owns the run loop, so draw by hand
            }
        }
        drag = nil
    }

    func commitMove(isRow: Bool, from: Int, to: Int) {
        var m = model
        let anchor = focusedPosition ?? TableCellPosition(row: isRow ? to : 0, column: isRow ? 0 : to)
        let moved = isRow ? m.moveRow(from: from, to: to) : m.moveColumn(from: from, to: to)
        guard moved else { return }
        let focus = isRow ? TableCellPosition(row: to, column: anchor.column) : TableCellPosition(row: anchor.row, column: to)
        overlay?.commit(grid: self, model: m, undoName: isRow ? "Move Row" : "Move Column", focus: focus)
    }

    private func popUpMenu(isRow: Bool, index: Int) {
        let pos = isRow ? TableCellPosition(row: index, column: focusedPosition?.column ?? 0)
                        : TableCellPosition(row: focusedPosition?.row ?? 0, column: index)
        let menu = makeMenu(at: pos, includeEditing: false)
        let anchor = isRow ? NSPoint(x: rowGripRect(index).maxX, y: rowGripRect(index).maxY)
                           : NSPoint(x: columnGripRect(index).minX, y: columnGripRect(index).maxY + 2)
        menu.popUp(positioning: nil, at: anchor, in: self)
    }

    // MARK: Menu

    func makeMenu(at pos: TableCellPosition, includeEditing: Bool) -> NSMenu {
        let menu = NSMenu(title: "Table")
        menu.autoenablesItems = false
        func add(_ command: TableCommand, title: String? = nil, to target: NSMenu? = nil) {
            let item = NSMenuItem(title: title ?? command.title, action: #selector(runMenuItem(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = TableMenuPayload(command, pos)
            switch command {
            case .editAsMarkdown, .deleteTable: item.isEnabled = true
            case .align(let a): item.isEnabled = true; item.state = (model.alignments[min(pos.column, columnCount - 1)] == a) ? .on : .off
            default: item.isEnabled = model.applying(command, at: pos) != nil
            }
            (target ?? menu).addItem(item)
        }
        add(.insertRowAbove); add(.insertRowBelow)
        add(.insertColumnLeft); add(.insertColumnRight)
        menu.addItem(.separator())
        add(.moveRowUp); add(.moveRowDown)
        add(.moveColumnLeft); add(.moveColumnRight)
        menu.addItem(.separator())
        add(.duplicateRow); add(.duplicateColumn)
        add(.clearRow); add(.clearColumn)
        menu.addItem(.separator())
        add(.deleteRow); add(.deleteColumn)
        menu.addItem(.separator())
        let alignItem = NSMenuItem(title: "Column Alignment", action: nil, keyEquivalent: "")
        let alignMenu = NSMenu(title: "Column Alignment")
        alignMenu.autoenablesItems = false
        for a in [TableModel.Alignment.left, .center, .right, .none] { add(.align(a), to: alignMenu) }
        alignItem.submenu = alignMenu
        menu.addItem(alignItem)
        add(.sortAscending); add(.sortDescending)
        menu.addItem(.separator())
        add(.editAsMarkdown)
        add(.deleteTable)
        if includeEditing {
            menu.addItem(.separator())
            menu.addItem(NSMenuItem(title: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: ""))
            menu.addItem(NSMenuItem(title: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: ""))
        }
        return menu
    }

    @objc private func runMenuItem(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? TableMenuPayload else { return }
        perform(payload.command, at: payload.position)
    }

    /// Menu-bar commands (Format ▸ Table) reach the grid through the responder chain.
    @objc func dwTableCommand(_ sender: Any?) {
        guard let box = sender as? TableCommandBox, let pos = focusedPosition else { NSSound.beep(); return }
        perform(box.command, at: pos)
    }

    func perform(_ command: TableCommand, at pos: TableCellPosition) {
        overlay?.perform(command, grid: self, at: pos)
    }

    // MARK: Focus and navigation

    func focus(_ p: TableCellPosition, selection: NSRange? = nil, atEnd: Bool = false) {
        if wake() { overlay?.heightsChanged() }                 // (a grid far from the screen has no cells)
        guard cells.indices.contains(p.row), cells[p.row].indices.contains(p.column) else { return }
        let cell = cells[p.row][p.column]
        if cell.window == nil { overlay?.attach(self) }        // (a grid far from the screen is out of the view hierarchy)
        guard let window = cell.window else { return }
        window.makeFirstResponder(cell)
        let length = (cell.string as NSString).length
        if let s = selection {
            let loc = min(max(0, s.location), length)
            cell.setSelectedRange(NSRange(location: loc, length: min(max(0, s.length), length - loc)))
        } else if atEnd {
            cell.setSelectedRange(NSRange(location: length, length: 0))
        } else {
            cell.setSelectedRange(NSRange(location: 0, length: length))
        }
        // Right after an edit the text view has not laid out the reserved space yet: scroll once it has.
        DispatchQueue.main.async { [weak cell] in
            guard let cell, cell.window?.firstResponder === cell else { return }
            cell.scrollToVisible(cell.bounds.insetBy(dx: 0, dy: -24))
        }
    }

    func cellDidBecomeFocused(_ cell: TableCellView) {
        focusedPosition = cell.position
        overlay?.endTypingSession()
        overlay?.focusMovedIntoGrid()
        needsDisplay = true
    }

    func cellDidResignFocus(_ cell: TableCellView) {
        if focusedPosition == cell.position { focusedPosition = nil }
        needsDisplay = true
    }

    var hasFocus: Bool { focusedPosition != nil }

    func tab(from p: TableCellPosition, backwards: Bool) {
        guard let result = model.tab(from: p, backwards: backwards) else {
            if backwards { leave(after: false) }
            return
        }
        if result.model == model { focus(result.focus) }
        else { overlay?.commit(grid: self, model: result.model, undoName: "Add Row", focus: result.focus) }
    }

    func returnKey(from p: TableCellPosition) {
        guard let result = model.returnKey(from: p) else { return }
        if result.model == model { focus(result.focus) }
        else { overlay?.commit(grid: self, model: result.model, undoName: "Add Row", focus: result.focus) }
    }

    /// Arrow keys at the edge of a cell move to the neighbouring cell, or out of the table.
    func step(from p: TableCellPosition, dRow: Int, dColumn: Int, atEnd: Bool) {
        var target = TableCellPosition(row: p.row + dRow, column: p.column + dColumn)
        if dColumn != 0 {                                // left/right wrap across rows like Tab
            guard let wrapped = dColumn > 0 ? model.nextCell(after: p) : model.previousCell(before: p) else {
                leave(after: dColumn > 0)
                return
            }
            target = wrapped
        }
        if !model.contains(target) { leave(after: dRow > 0); return }
        focus(target, selection: atEnd ? nil : NSRange(location: 0, length: 0), atEnd: atEnd)
    }

    func leave(after: Bool) { overlay?.leave(grid: self, after: after) }

    /// The cell closest to a point in this view's coordinates (for clicks next to the table).
    func nearestCell(toLocal p: NSPoint) -> TableCellPosition? {
        guard !columnWidths.isEmpty, !rowHeights.isEmpty else { return nil }
        let y = min(max(p.y, tableRect.minY), tableRect.maxY - 0.5)
        let x = min(max(p.x, tableRect.minX), tableRect.maxX - 0.5)
        guard let r = rowIndex(atY: y), let c = columnIndex(atX: x) else { return nil }
        return TableCellPosition(row: r, column: c)
    }

    func pasteGrid(_ values: [[String]], from p: TableCellPosition) {
        var m = model
        let end = m.paste(values, at: p)
        overlay?.commit(grid: self, model: m, undoName: "Paste", focus: end)
    }

    func cellTextChanged(_ cell: TableCellView) {
        guard !isReconciling else { return }
        var m = model
        m.setCell(cell.string, at: cell.position)
        guard m != model else { cellMetricsChanged(); return }
        overlay?.commit(grid: self, model: m, undoName: "Typing", focus: nil, typing: cell.position)
    }

    /// Revealed markers, wrapped lines or trailing spaces can change a cell's size even when the Markdown did not.
    func cellMetricsChanged() {
        guard !isReconciling, maxTableWidth > 0 else { return }
        if relayout(maxTableWidth: maxTableWidth) { overlay?.heightsChanged() }
    }

    /// Puts the grid into its hover (or drag) look without a pointer — for snapshots and tests.
    func simulateHover(row: Int?, column: Int?, add: Bool = false) {
        pointerInside = row != nil || column != nil || add
        hoverRow = row; hoverColumn = column; hoverAdd = add ? .row : nil
        needsDisplay = true
    }

    func simulateDrag(isRow: Bool, index: Int, gap: Int) {
        drag = Drag(isRow: isRow, index: index, gap: gap)
        needsDisplay = true
    }

    func endSimulatedDrag() { drag = nil; needsDisplay = true }

    func forwardFindAction(_ sender: Any?) { overlay?.forwardFindAction(sender) }
    func open(destination: String) { overlay?.open(destination: destination) }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let t = tableRect
        guard t.width > 0, t.height > 0, rowHeights.count == rowCount, columnWidths.count == columnCount else { return }
        guard let p = palette else { return }
        let accent = p.accent.nsColor
        let rule = p.rule.nsColor

        // Body: header band, tints, separators — clipped to the rounded card.
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(roundedRect: t, xRadius: GridMetrics.corner, yRadius: GridMetrics.corner).addClip()
        p.codeBackground.nsColor.withAlphaComponent(0.35).setFill()
        t.fill()
        p.codeBackground.nsColor.setFill()
        NSRect(x: t.minX, y: t.minY, width: t.width, height: rowHeights[0]).fill()
        if let r = hoverRow, drag == nil { accent.withAlphaComponent(0.05).setFill(); rowRect(r).fill() }
        if let c = hoverColumn, drag == nil { accent.withAlphaComponent(0.05).setFill(); columnRect(c).fill() }
        // (A sleeping grid is never in a window, so never drawn; the index checks are for a draw asked for by hand.)
        for pos in highlighted where model.contains(pos) && pos.row < cells.count && pos.column < cells[pos.row].count {
            p.selection.nsColor.setFill(); cells[pos.row][pos.column].frame.fill()
        }
        if let d = drag {
            accent.withAlphaComponent(0.13).setFill()
            (d.isRow ? rowRect(d.index) : columnRect(d.index)).fill()
        }
        rule.setFill()
        var edge = t.minY
        for r in 0..<(rowCount - 1) { edge += rowHeights[r]; NSRect(x: t.minX, y: edge - 0.5, width: t.width, height: 1).fill() }
        edge = t.minX
        for c in 0..<(columnCount - 1) { edge += columnWidths[c]; NSRect(x: edge - 0.5, y: t.minY, width: 1, height: t.height).fill() }
        NSGraphicsContext.restoreGraphicsState()

        // Focused cell.
        if let f = focusedPosition, model.contains(f), f.row < cells.count, f.column < cells[f.row].count {
            let r = cells[f.row][f.column].frame
            accent.withAlphaComponent(0.07).setFill()
            NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3).fill()
            accent.setStroke()
            let ring = NSBezierPath(roundedRect: r.insetBy(dx: 1, dy: 1), xRadius: 3, yRadius: 3)
            ring.lineWidth = 2
            ring.stroke()
        }

        // Outer border.
        rule.setStroke()
        let border = NSBezierPath(roundedRect: t.insetBy(dx: 0.5, dy: 0.5), xRadius: GridMetrics.corner, yRadius: GridMetrics.corner)
        border.lineWidth = 1
        border.stroke()

        // Drop indicator.
        if let d = drag {
            accent.setFill()
            if d.isRow {
                let y = d.gap >= rowCount ? t.maxY : rowRect(d.gap).minY
                NSBezierPath(roundedRect: NSRect(x: t.minX - 4, y: y - 1.5, width: t.width + 8, height: 3), xRadius: 1.5, yRadius: 1.5).fill()
            } else {
                let x = d.gap >= columnCount ? t.maxX : columnRect(d.gap).minX
                NSBezierPath(roundedRect: NSRect(x: x - 1.5, y: t.minY - 4, width: 3, height: t.height + 8), xRadius: 1.5, yRadius: 1.5).fill()
            }
        }

        // Grips for the active row/column, "+" strips while the pointer is over the table.
        let activeRows = Set([hoverRow, focusedPosition?.row, drag.flatMap { $0.isRow ? $0.index : nil }].compactMap { $0 })
        let activeColumns = Set([hoverColumn, focusedPosition?.column, drag.flatMap { $0.isRow ? nil : $0.index }].compactMap { $0 })
        for r in activeRows where r < rowCount { drawGrip(rowGripRect(r), vertical: true, strong: r == hoverRow || drag?.index == r && drag?.isRow == true) }
        for c in activeColumns where c < columnCount { drawGrip(columnGripRect(c), vertical: false, strong: c == hoverColumn || drag?.index == c && drag?.isRow == false) }
        if pointerInside || focusedPosition != nil {
            drawAddStrip(addColumnRect, strong: hoverAdd == .column)
            drawAddStrip(addRowRect, strong: hoverAdd == .row)
        }
    }

    private func drawGrip(_ rect: NSRect, vertical: Bool, strong: Bool) {
        guard let p = palette else { return }
        (strong ? p.accent.nsColor.withAlphaComponent(0.2) : p.codeBackground.nsColor).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 5, yRadius: 5).fill()
        p.rule.nsColor.setStroke()
        let outline = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 5, yRadius: 5)
        outline.lineWidth = 1
        outline.stroke()
        (strong ? p.accent.nsColor : p.marker.nsColor).setFill()
        let dot: CGFloat = 2.4, gap: CGFloat = 3.6
        let columns = vertical ? 2 : 3, lines = vertical ? 3 : 2
        let w = CGFloat(columns) * dot + CGFloat(columns - 1) * gap
        let h = CGFloat(lines) * dot + CGFloat(lines - 1) * gap
        for i in 0..<columns {
            for j in 0..<lines {
                let x = rect.midX - w / 2 + CGFloat(i) * (dot + gap)
                let y = rect.midY - h / 2 + CGFloat(j) * (dot + gap)
                NSBezierPath(ovalIn: NSRect(x: x, y: y, width: dot, height: dot)).fill()
            }
        }
    }

    private func drawAddStrip(_ rect: NSRect, strong: Bool) {
        guard let accent = palette?.accent.nsColor else { return }
        accent.withAlphaComponent(strong ? 0.24 : 0.08).setFill()
        NSBezierPath(roundedRect: rect, xRadius: 6, yRadius: 6).fill()
        accent.withAlphaComponent(strong ? 1 : 0.7).setStroke()
        let plus = NSBezierPath()
        let c = NSPoint(x: rect.midX, y: rect.midY)
        plus.move(to: NSPoint(x: c.x - 4.5, y: c.y)); plus.line(to: NSPoint(x: c.x + 4.5, y: c.y))
        plus.move(to: NSPoint(x: c.x, y: c.y - 4.5)); plus.line(to: NSPoint(x: c.x, y: c.y + 4.5))
        plus.lineWidth = 1.6
        plus.lineCapStyle = .round
        plus.stroke()
    }
}

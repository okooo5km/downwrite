import AppKit
import DownwriteCore

/// What a CSV/TSV card's measurement depends on: the editor's body font and its line height (a multiple of the font size). The palette
/// only colours what is drawn, so a theme change repaints the cards without measuring them again.
struct DataTableCardStyle: Equatable {
    var font: NSFont
    var lineHeight: CGFloat
}

/// A CSV/TSV card measured for one width: where every row and column is and how tall the card is. Made synchronously from the text
/// measurement (no WebKit round trip), so the editor reserves the card's room in the same pass that analyses the text.
struct DataTableCardLayout {
    let shown: DataTableCard.Shown
    let width: CGFloat
    let style: DataTableCardStyle
    let metrics: DataTableCard.Metrics
    /// Column boundaries (`columns + 1` values, from 0 to `width`) and row boundaries (`rows + 1` values, the header's top is 0).
    let columnX: [CGFloat]
    let rowY: [CGFloat]
    let footer: String?
    let footerHeight: CGFloat
    let bodyAttributes: [NSAttributedString.Key: Any]
    let headerAttributes: [NSAttributedString.Key: Any]
    let footerAttributes: [NSAttributedString.Key: Any]
    let lineHeight: CGFloat
    /// Every shown cell's width unwrapped (its longest line; 0 for an empty cell), by row and column. It depends on the text and the
    /// font, not on the card's width, so a card measured again for another width takes it from its last layout (`reusing`).
    let cellWidths: [[CGFloat]]
    /// How many cells this layout measured unwrapped itself (0 when it took them from the layout before; tests and probes).
    let cellWidthsMeasured: Int

    /// The card's whole height: the rows, then the footer line if part of the table is not shown.
    var height: CGFloat { (rowY.last ?? 0) + footerHeight }

    /// `previous` is a layout of the same table: its cells' unwrapped widths are kept when its font is this one's (the same style,
    /// the same font size and wrapping, which for more than `equalColumnsAbove` columns depend on the width).
    init(table: DataTable, style: DataTableCardStyle, width: CGFloat, reusing previous: DataTableCardLayout? = nil) {
        let shown = DataTableCard.shown(table)
        self.shown = shown
        self.width = width
        self.style = style
        let n = shown.shownColumns
        metrics = DataTableCard.metrics(columns: n, width: Double(width), fontSize: Double(style.font.pointSize))
        let size = CGFloat(metrics.fontSize)
        let body = NSFont(descriptor: style.font.fontDescriptor, size: size) ?? style.font
        let bold = NSFontManager.shared.convert(body, toHaveTrait: .boldFontMask)
        let lineHeight = ceil(size * style.lineHeight)
        self.lineHeight = lineHeight
        func attributes(_ font: NSFont, wrapAnywhere: Bool) -> [NSAttributedString.Key: Any] {
            let p = NSMutableParagraphStyle()
            p.minimumLineHeight = lineHeight
            p.maximumLineHeight = lineHeight
            p.lineBreakMode = wrapAnywhere ? .byCharWrapping : .byWordWrapping
            // (A line taller than the font puts the room above the text: centre it instead, as CSS's line-height does.)
            let offset = max(0, (lineHeight - (font.ascender - font.descender)) / 2)
            return [.font: font, .paragraphStyle: p, .baselineOffset: offset]
        }
        let metrics = self.metrics
        let bodyAttributes = attributes(body, wrapAnywhere: metrics.equalColumns)
        let headerAttributes = attributes(bold, wrapAnywhere: metrics.equalColumns)
        self.bodyAttributes = bodyAttributes
        self.headerAttributes = headerAttributes
        let small = NSFont.systemFont(ofSize: max(9, round(style.font.pointSize * 0.8)))
        var footerAttrs = attributes(small, wrapAnywhere: false)
        let fp = (footerAttrs[.paragraphStyle] as! NSParagraphStyle).mutableCopy() as! NSMutableParagraphStyle
        fp.minimumLineHeight = 0; fp.maximumLineHeight = 0
        footerAttrs[.paragraphStyle] = fp
        footerAttrs[.baselineOffset] = 0
        footerAttributes = footerAttrs

        let padX = CGFloat(metrics.padX), padY = CGFloat(metrics.padY)
        // Natural widths: each column's longest line unwrapped. Measured only when they decide the columns.
        var natural = [Double](repeating: 0, count: n)
        var widths = [[CGFloat]](repeating: [CGFloat](repeating: 0, count: n), count: shown.rows.count)
        var measured = 0
        if let previous, previous.style == style, previous.metrics.fontSize == metrics.fontSize,
           previous.metrics.equalColumns == metrics.equalColumns, previous.cellWidths.count == shown.rows.count,
           previous.cellWidths.first?.count ?? n == n {
            widths = previous.cellWidths
        } else {
            for (r, row) in shown.rows.enumerated() {
                let attrs = r == 0 ? headerAttributes : bodyAttributes
                for (c, cell) in row.enumerated() where !cell.isEmpty {
                    widths[r][c] = Self.unwrappedWidth(cell, attrs)
                    measured += 1
                }
            }
        }
        cellWidths = widths
        cellWidthsMeasured = measured
        if !metrics.equalColumns {
            for (r, row) in shown.rows.enumerated() {
                for (c, cell) in row.enumerated() where !cell.isEmpty { natural[c] = max(natural[c], Double(widths[r][c] + 2 * padX)) }
            }
        }
        let minimum = [Double](repeating: Double(size + 2 * padX), count: n)
        let cols = DataTableCard.columnWidths(natural: natural, minimum: minimum, available: Double(width), equal: metrics.equalColumns)
        var xs: [CGFloat] = [0]
        for w in cols { xs.append(xs.last! + CGFloat(w)) }
        if n > 0 { xs[n] = width }
        columnX = xs
        let footer = shown.footer
        // Row heights: a cell that fits on one line is one line tall; only a wrapped or multi-line cell is set to find its height.
        var ys: [CGFloat] = [0]
        for (r, row) in shown.rows.enumerated() {
            let attrs = r == 0 ? headerAttributes : bodyAttributes
            var tallest = lineHeight
            for (c, cell) in row.enumerated() where !cell.isEmpty {
                let inner = max(1, xs[c + 1] - xs[c] - 2 * padX)
                if widths[r][c] <= inner && !cell.contains("\n") { continue }
                let rect = (cell as NSString).boundingRect(with: NSSize(width: inner, height: .greatestFiniteMagnitude),
                                                           options: [.usesLineFragmentOrigin], attributes: attrs)
                tallest = max(tallest, ceil(rect.height))
            }
            ys.append(ys.last! + tallest + 2 * padY)
        }
        rowY = ys
        self.footer = footer
        footerHeight = footer == nil ? 0 : ceil(small.ascender - small.descender + small.leading) + 10
    }

    private static func unwrappedWidth(_ cell: String, _ attrs: [NSAttributedString.Key: Any]) -> CGFloat {
        guard cell.contains("\n") else { return ceil((cell as NSString).size(withAttributes: attrs).width) }
        return cell.split(separator: "\n", omittingEmptySubsequences: false)
            .map { ceil((String($0) as NSString).size(withAttributes: attrs).width) }.max() ?? 0
    }

    /// The rows whose band meets `minY...maxY` (binary search: a 200-row card draws only what is on screen).
    func rows(between minY: CGFloat, and maxY: CGFloat) -> Range<Int> {
        let count = rowY.count - 1
        guard count > 0 else { return 0..<0 }
        func firstRow(endingAfter y: CGFloat) -> Int {
            var lo = 0, hi = count
            while lo < hi { let mid = (lo + hi) / 2; if rowY[mid + 1] <= y { lo = mid + 1 } else { hi = mid } }
            return lo
        }
        let start = firstRow(endingAfter: minY)
        var end = start
        while end < count && rowY[end] < maxY { end += 1 }
        return start..<end
    }

    /// Where the text of cell (`row`, `column`) is drawn.
    func textRect(row: Int, column: Int) -> NSRect {
        let padX = CGFloat(metrics.padX), padY = CGFloat(metrics.padY)
        return NSRect(x: columnX[column] + padX, y: rowY[row] + padY,
                      width: max(1, columnX[column + 1] - columnX[column] - 2 * padX), height: rowY[row + 1] - rowY[row] - 2 * padY)
    }
}

/// The editor's read-only CSV/TSV card: the table drawn straight onto the page (bold header, a rule round every cell in the palette's
/// rule colour, the body font), with a footer line when only part of a large table is shown. Drawn by AppKit, not WebKit, and only
/// the rows inside the rectangle being drawn. It never takes mouse events, so clicks and scrolling fall through to the text view.
final class DataTableCardView: NSView {
    private(set) var layout: DataTableCardLayout?
    private(set) var palette: Palette
    /// How many cells the last `draw(_:)` drew (for tests: a small part of a tall card costs a small part of its cells).
    private(set) var lastDrawnCells = 0

    init(palette: Palette) {
        self.palette = palette
        super.init(frame: .zero)
        setAccessibilityIdentifier("data-table-card")
        setAccessibilityRole(.table)
    }

    required init?(coder: NSCoder) { fatalError("not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override var isOpaque: Bool { false }

    func show(_ layout: DataTableCardLayout) {
        self.layout = layout
        let s = layout.shown
        setAccessibilityLabel("Table, \(s.totalRows) rows, \(s.totalColumns) columns")
        needsDisplay = true
    }

    func applyPalette(_ p: Palette) {
        guard p != palette else { return }
        palette = p
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        lastDrawnCells = 0
        guard let layout, let rowsBottom = layout.rowY.last else { return }
        let rows = layout.rows(between: dirtyRect.minY, and: dirtyRect.maxY)
        let text = palette.text.nsColor
        if !rows.isEmpty {
            var body = layout.bodyAttributes; body[.foregroundColor] = text
            var head = layout.headerAttributes; head[.foregroundColor] = text
            for r in rows {
                let cells = layout.shown.rows[r]
                for c in cells.indices where !cells[c].isEmpty {
                    let rect = layout.textRect(row: r, column: c)
                    guard rect.intersects(dirtyRect) else { continue }
                    (cells[c] as NSString).draw(with: rect, options: [.usesLineFragmentOrigin], attributes: r == 0 ? head : body)
                    lastDrawnCells += 1
                }
            }
            // The grid: a rule round every cell (1 pt, inside the card's bounds).
            palette.rule.nsColor.setFill()
            let top = layout.rowY[rows.lowerBound], bottom = layout.rowY[rows.upperBound]
            for r in rows.lowerBound...rows.upperBound {
                let y = min(layout.rowY[r], rowsBottom - 1)
                NSRect(x: 0, y: y, width: layout.width, height: 1).fill()
            }
            for x in layout.columnX {
                NSRect(x: min(x, layout.width - 1), y: top, width: 1, height: bottom - top).fill()
            }
        }
        if let footer = layout.footer, dirtyRect.maxY > rowsBottom {
            var attrs = layout.footerAttributes
            attrs[.foregroundColor] = palette.secondaryText.nsColor
            (footer as NSString).draw(with: NSRect(x: 0, y: rowsBottom + 6, width: layout.width, height: layout.footerHeight - 6),
                                      options: [.usesLineFragmentOrigin], attributes: attrs)
        }
    }
}

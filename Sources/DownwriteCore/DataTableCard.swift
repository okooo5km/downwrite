import Foundation

/// The pure half of the editor's CSV/TSV card (V4): which cells it shows, how wide its columns are and how its text and padding shrink
/// for a wide table. The app measures the text and draws it (`DataTableCardView`); the export never uses any of this (it writes the
/// whole table with `DataTableHTML.table`).
public enum DataTableCard {
    /// The most body rows the card shows (spec correction 6): the header and this many, then a footer line.
    public static let maxShownRows = 200
    /// The most columns the card shows (spec correction 6).
    public static let maxShownColumns = 30
    /// More columns than this and the card lays them out in equal widths, breaks text at any character and shrinks it (see ``metrics``).
    public static let equalColumnsAbove = 8

    /// What the card shows of a table.
    public struct Shown: Equatable, Sendable {
        /// The header first, then at most ``maxShownRows`` body rows, each at most ``maxShownColumns`` cells; line breaks are `\n`.
        public var rows: [[String]]
        /// Body rows and columns of the whole table.
        public var totalRows: Int
        public var totalColumns: Int
        public var shownRows: Int { max(0, rows.count - 1) }
        public var shownColumns: Int { rows.first?.count ?? 0 }

        /// "Showing 200 of 2,000 rows", "Showing 30 of 64 columns", both joined, or nil when the whole table is shown.
        public var footer: String? {
            var parts: [String] = []
            if totalRows > shownRows { parts.append("\(Self.number(shownRows)) of \(Self.number(totalRows)) rows") }
            if totalColumns > shownColumns { parts.append("\(Self.number(shownColumns)) of \(Self.number(totalColumns)) columns") }
            return parts.isEmpty ? nil : "Showing " + parts.joined(separator: " and ")
        }

        private static func number(_ n: Int) -> String {
            let digits = String(n)
            var out = ""
            for (i, c) in digits.enumerated() {
                if i > 0 && (digits.count - i) % 3 == 0 { out.append(",") }
                out.append(c)
            }
            return out
        }
    }

    public static func shown(_ t: DataTable) -> Shown {
        let columns = min(t.columnCount, maxShownColumns)
        let rows = t.rows.prefix(maxShownRows + 1).map { row in
            row.prefix(columns).map { cell -> String in
                guard cell.contains(where: { $0 == "\r" || $0 == "\r\n" }) else { return cell }
                return DataTableHTML.lines(of: cell).joined(separator: "\n")
            }
        }
        return Shown(rows: Array(rows), totalRows: max(0, t.rows.count - 1), totalColumns: t.columnCount)
    }

    /// How a card of `columns` columns `width` points wide sets its text, as the HTML card's CSS did: up to ``equalColumnsAbove``
    /// columns the body size with `.35em .7em` padding and columns sized by their content; above, equal columns, the font at
    /// `min(1em, 70% of width / columns)` and the horizontal padding at `min(.7em, 10% of width / columns)`, so that one glyph and its
    /// padding always fit a column.
    public struct Metrics: Equatable, Sendable {
        public var fontSize: Double
        public var padX: Double
        public var padY: Double
        public var equalColumns: Bool
    }

    public static func metrics(columns: Int, width: Double, fontSize: Double) -> Metrics {
        let n = Double(max(columns, 1))
        guard columns > equalColumnsAbove else {
            return Metrics(fontSize: fontSize, padX: 0.7 * fontSize, padY: 0.35 * fontSize, equalColumns: false)
        }
        let size = min(fontSize, 0.7 * width / n)
        return Metrics(fontSize: size, padX: min(0.7 * size, 0.1 * width / n), padY: 0.2 * size, equalColumns: true)
    }

    /// The columns' widths (padding included) for a card `available` points wide, from each column's natural width (its longest line
    /// unwrapped, padding included) and its narrowest (one glyph and the padding): the browser's automatic table layout for a table of
    /// `width:100%`. When the natural widths fit, the room left over is shared in proportion to them; otherwise each column gets its
    /// narrowest width and the rest of the room in proportion to how much more it would like. Equal columns ignore the content. The widths
    /// always add up to `available`.
    public static func columnWidths(natural: [Double], minimum: [Double], available: Double, equal: Bool) -> [Double] {
        let n = natural.count
        guard n > 0 else { return [] }
        if equal { return [Double](repeating: available / Double(n), count: n) }
        let sumNatural = natural.reduce(0, +)
        if sumNatural <= available {
            guard sumNatural > 0 else { return [Double](repeating: available / Double(n), count: n) }
            return natural.map { $0 + (available - sumNatural) * $0 / sumNatural }
        }
        let mins = zip(natural, minimum).map { min($0, $1) }
        let sumMin = mins.reduce(0, +)
        if sumMin >= available {
            // (Cannot happen for a shown table, whose padding shrinks with the number of columns; stay inside the column anyway.)
            return mins.map { available * $0 / max(sumMin, 1) }
        }
        let wants = zip(natural, mins).map { $0 - $1 }
        let sumWants = wants.reduce(0, +)
        return zip(mins, wants).map { $0 + (available - sumMin) * $1 / max(sumWants, 1e-9) }
    }
}

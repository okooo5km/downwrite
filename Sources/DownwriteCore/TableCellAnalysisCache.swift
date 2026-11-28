import Foundation

// okooo5km(十里)

/// The analyses of table cells' texts, kept for the cells that are styled again with the text they had (2026-11-28-everyday-ops,
/// E3c): a font change styles every cell of every table again, and undoing the deletion of a document brings every cell back.
/// `MarkdownAnalyzer.analyzeTableCell` is a function of the text alone and was 21 to 33 ms of those operations on a document with
/// 1,060 cells.
///
/// Keyed by the text's code units, never by `String` equality (canonical equivalence: `é` as one scalar and as two are equal
/// `String`s with different lengths, and an analysis holds UTF-16 offsets).
///
/// Bounded, in two generations: a text found is moved into the newer one, and when the newer one is full the older is dropped. So
/// every cell stays while the document has at most `generationEntries` different cell texts of at most `generationUnits` units
/// together, and never more than twice that is held. A cell of plain text (nothing to hide, style or link: most cells) costs its key
/// alone; its analysis is made from the length. A text longer than `longestText` is not kept.
///
/// One per editor, used on the main thread only (not a process-wide cache: the analyzer itself stays free of shared state, and one
/// editor's cells never decide another's).
public final class TableCellAnalysisCache {
    private struct Key: Hashable {
        let text: String
        init(_ text: String) {
            var text = text
            text.makeContiguousUTF8()               // (a string bridged from the text view hashes and compares through NSString otherwise)
            self.text = text
        }
        static func == (a: Key, b: Key) -> Bool { HighlightCache.sameUnits(a.text, b.text) }
        func hash(into hasher: inout Hasher) {
            var text = text
            text.withUTF8 { hasher.combine(bytes: UnsafeRawBufferPointer($0)) }
        }
    }

    private enum Entry {
        /// Nothing but the line: made again from the length.
        case plain(length: Int)
        case full(Box)
    }

    private final class Box {
        let analysis: MarkdownAnalysis
        init(_ analysis: MarkdownAnalysis) { self.analysis = analysis }
    }

    public let generationEntries: Int
    public let generationUnits: Int
    public let longestText: Int

    private var newer: [Key: Entry] = [:], older: [Key: Entry] = [:]
    private var newerUnits = 0, olderUnits = 0

    /// Times the analyzer ran, and times a kept analysis was returned.
    public private(set) var misses = 0, hits = 0
    /// Test seam: the analyzer.
    public var analyze: (String) -> MarkdownAnalysis = MarkdownAnalyzer.analyzeTableCell

    /// The defaults: 1,536 texts and 96,000 units a generation, so at most 3,072 texts and 192,000 units (about 400 KB of keys at the
    /// very worst, and far less for ordinary cells: `bench.md`'s 1,060 cells are measured in the plan). 512 units for one text: a
    /// cell longer than a paragraph is rare, and one such cell must not push hundreds of short ones out.
    public init(generationEntries: Int = 1_536, generationUnits: Int = 96_000, longestText: Int = 512) {
        self.generationEntries = max(1, generationEntries)
        self.generationUnits = max(1, generationUnits)
        self.longestText = longestText
    }

    /// Texts held now, and their units.
    public var count: Int { newer.count + older.count }
    public var units: Int { newerUnits + olderUnits }

    public func removeAll() {
        newer = [:]; older = [:]
        newerUnits = 0; olderUnits = 0
    }

    /// The analysis of `text` as a table cell: `MarkdownAnalyzer.analyzeTableCell(text)`, or the one kept for these units.
    public func analysis(of text: String) -> MarkdownAnalysis {
        let length = text.utf16.count
        guard length <= longestText else { misses += 1; return analyze(text) }
        let key = Key(text)
        if let entry = newer[key] { hits += 1; return Self.analysis(entry) }
        if let entry = older.removeValue(forKey: key) {
            olderUnits -= length
            hits += 1
            store(key, entry, length)
            return Self.analysis(entry)
        }
        misses += 1
        let analysis = analyze(text)
        store(key, Self.isPlain(analysis) ? .plain(length: analysis.length) : .full(Box(analysis)), length)
        return analysis
    }

    private func store(_ key: Key, _ entry: Entry, _ length: Int) {
        if newer.count >= generationEntries || newerUnits + length > generationUnits {
            older = newer; olderUnits = newerUnits
            newer = [:]; newerUnits = 0
        }
        newer[key] = entry
        newerUnits += length
    }

    private static func analysis(_ entry: Entry) -> MarkdownAnalysis {
        switch entry {
        case .plain(let length): return MarkdownAnalyzer.plainTableCell(length: length)
        case .full(let box): return box.analysis
        }
    }

    private static func isPlain(_ a: MarkdownAnalysis) -> Bool { a == MarkdownAnalyzer.plainTableCell(length: a.length) }
}

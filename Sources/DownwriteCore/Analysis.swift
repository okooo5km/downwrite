import Foundation

/// Per-character style facts produced by `MarkdownAnalysis`. The app layer maps these onto
/// fonts, colours and paragraph styles; the engine itself knows nothing about AppKit.
public struct StyleFlags: OptionSet, Hashable, Sendable {
    public let rawValue: UInt32
    public init(rawValue: UInt32) { self.rawValue = rawValue }

    public static let bold = StyleFlags(rawValue: 1 << 0)
    public static let italic = StyleFlags(rawValue: 1 << 1)
    public static let strike = StyleFlags(rawValue: 1 << 2)
    public static let highlight = StyleFlags(rawValue: 1 << 3)
    /// Inline code span.
    public static let code = StyleFlags(rawValue: 1 << 4)
    public static let link = StyleFlags(rawValue: 1 << 5)
    public static let image = StyleFlags(rawValue: 1 << 6)
    /// A syntax character (`**`, `#`, `>` …). Hidden unless the caret is inside its pair.
    public static let marker = StyleFlags(rawValue: 1 << 7)
    /// Set on markers that are currently hidden (computed against a selection).
    public static let hidden = StyleFlags(rawValue: 1 << 8)
    public static let codeBlock = StyleFlags(rawValue: 1 << 9)
    public static let quote = StyleFlags(rawValue: 1 << 10)
    public static let fence = StyleFlags(rawValue: 1 << 11)
    public static let frontMatter = StyleFlags(rawValue: 1 << 12)
    public static let html = StyleFlags(rawValue: 1 << 13)
    public static let math = StyleFlags(rawValue: 1 << 14)
    public static let footnote = StyleFlags(rawValue: 1 << 15)
    /// Any character on a table line.
    public static let table = StyleFlags(rawValue: 1 << 16)
    public static let tableHeader = StyleFlags(rawValue: 1 << 17)
    public static let tableDelimiter = StyleFlags(rawValue: 1 << 18)
    public static let hr = StyleFlags(rawValue: 1 << 19)
    /// The `[ ]` / `[x]` checkbox of a task item.
    public static let task = StyleFlags(rawValue: 1 << 20)
    /// Text of a completed task item.
    public static let taskDone = StyleFlags(rawValue: 1 << 21)
    public static let listMarker = StyleFlags(rawValue: 1 << 22)
    /// De-emphasised punctuation that is never hidden (table pipes, setext underline …).
    public static let dim = StyleFlags(rawValue: 1 << 23)
    public static let headingMarker = StyleFlags(rawValue: 1 << 24)
    /// A `-`, `*` or `+` list marker that the editor draws as a bullet glyph.
    public static let bullet = StyleFlags(rawValue: 1 << 25)
    /// The `- [ ] ` prefix of a bulleted task item. While its source is not revealed the editor draws a checkbox in its place.
    public static let taskPrefix = StyleFlags(rawValue: 1 << 26)
    /// Underlined text (`<u>`, `<ins>`).
    public static let underline = StyleFlags(rawValue: 1 << 27)
    /// Subscript (`<sub>`) and superscript (`<sup>`) text.
    public static let sub = StyleFlags(rawValue: 1 << 28)
    public static let sup = StyleFlags(rawValue: 1 << 29)
    /// The `[!TYPE]` and the whitespace after it on a callout's marker line. Hidden while the selection is off that line.
    public static let calloutMarker = StyleFlags(rawValue: 1 << 30)
    /// The title after a callout's marker (the last free bit: the next flag needs `StyleFlags` and `runs` widened to `UInt64`).
    public static let calloutTitle = StyleFlags(rawValue: 1 << 31)
}

public struct FormatSpan: Equatable, Sendable {
    public var range: NSRange
    public var flags: StyleFlags
}

/// A run of syntax characters. `reveal` is the range the selection has to touch for the marker to show.
public struct Marker: Equatable, Sendable {
    public var range: NSRange
    public var reveal: NSRange
    public var flags: StyleFlags
}

public struct LinkSpan: Equatable, Sendable {
    public var range: NSRange
    public var textRange: NSRange
    public var destination: String
}

public struct ImageSpan: Equatable, Sendable {
    public var range: NSRange
    public var alt: String
    public var source: String
}

public struct TaskBox: Equatable, Sendable {
    /// The three characters `[ ]` / `[x]`.
    public var range: NSRange
    public var checked: Bool
    /// The whole `- [ ] ` prefix (bullet, box and the whitespace around them) of a bulleted task. Shown as a checkbox
    /// until the caret enters it. `nil` for numbered tasks (`1. [ ]`), which keep their number and the raw box.
    public var prefix: NSRange? = nil
}

public struct MermaidBlock: Equatable, Sendable {
    /// Whole fenced block, fences included.
    public var range: NSRange
    public var source: String
    /// Index of the first/last source line of the block (closing is nil if unterminated).
    public var firstLine: Int
    public var lastLine: Int
}

/// A code block that has something to copy: fenced (closed or not), indented, or nested in a quote or list.
public struct CodeBlockInfo: Equatable, Sendable {
    /// Whole block, fences included, from the start of its first line to the end of its last line's content. This is the
    /// range of the block's card.
    public var range: NSRange
    /// Index of the first and last source line of the block (fence lines included).
    public var firstLine: Int
    public var lastLine: Int
    /// What a reader would copy: cmark's `CodeBlock.code` (no fence lines, language tag, quote or list prefix) with one final
    /// line break removed. Never empty; a block with nothing to copy has no record.
    public var text: String
    /// The first word of the info string as written, lower-cased in ASCII (`CodeLanguage.firstWord(of:)`); `""` for none and
    /// for indented blocks. Whether it names a supported language is `CodeLanguage(infoWord:)`'s business.
    public var language: String = ""
    /// Where each `\n`-separated line of `text` starts in the document (`CodePlacement`), or nil when the block has no
    /// language word or cannot be placed line for line (a tab partly consumed by its container): then it gets no tokens.
    public var lineStarts: [Int]? = nil
}

/// A top-level block quote that is a callout (`> [!NOTE]` …), as decided by `CalloutSyntax`.
public struct CalloutInfo: Equatable, Sendable {
    public var kind: CalloutKind
    /// The whole quote, from the start of its first line to the end of its last line's content. The bar covers every one of
    /// these lines, so a blank `>` line before the marker is inside it.
    public var range: NSRange
    /// Index of the first and last source line of the quote.
    public var firstLine: Int
    public var lastLine: Int
    /// The line `[!TYPE]` is on: `firstLine`, or a later one when the quote opens with blank `>` lines.
    public var markerLine: Int
    /// `[!TYPE]`, its fold sign (`+`/`-`) if any, and the whitespace after it, up to the title or the end of the line's content.
    /// This is what hides.
    public var markerRange: NSRange
    /// The title: the rest of the marker line, trimmed. Nil when the author wrote none.
    public var titleRange: NSRange?
}

/// A line that consists of nothing but one image (`![alt](src)`): previewed under the line.
public struct ImageBlock: Equatable, Sendable {
    public var line: Int
    public var range: NSRange
    public var alt: String
    public var source: String
}

/// A top-level HTML block (`<p align="center"><img …></p>`, `<div>…</div>`, `<details>` …) that is worth rendering:
/// shown as a card under its (collapsed) source.
public struct RawHTMLBlock: Equatable, Sendable {
    /// Whole block, from the start of its first line to the end of its last line's content.
    public var range: NSRange
    public var source: String
    public var firstLine: Int
    public var lastLine: Int
}

/// A ```` ```csv ```` / ```` ```tsv ```` fence that is a data table (V1–V4), shown as a read-only card while the caret is outside it.
public struct DataTableBlock: Equatable, Sendable {
    /// Whole fenced block, fences included (the card's reveal range).
    public var range: NSRange
    public var firstLine: Int
    public var lastLine: Int
    /// The cells (shown by the editor's native card; the export renders the same table with `DataTableHTML.table`).
    public var table: DataTable
}

/// Anything shown as a rendered card under (or instead of) its source: Mermaid diagrams, standalone images and HTML blocks.
public struct PreviewBlock: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case mermaid(source: String)
        case image(source: String, alt: String)
        case html(source: String)
        /// A display block (`$$` lines or a `math` fence): the formula, as `MathInfo.source`.
        case math(source: String)
        /// A CSV/TSV fence (V4): drawn natively by the app, not by WebKit.
        case dataTable(DataTable)
    }
    public var kind: Kind
    public var firstLine: Int
    public var lastLine: Int
    /// The source collapses while the selection is outside this range.
    public var reveal: NSRange
}

public struct TableBlock: Equatable, Sendable {
    public var range: NSRange
    public var firstLine: Int
    public var lastLine: Int
    /// The parsed table. Only set for top-level tables (not inside a quote or list), which the editor shows as a grid.
    public var model: TableModel?
    /// `cellRanges[row][column]`: document range of each cell's text (row 0 = header; the delimiter line is skipped).
    public var cellRanges: [[NSRange]] = []

    /// Whether the editor presents this table as an editable grid.
    public var isGrid: Bool { model != nil }

    /// Index of the source line holding model row `row`.
    public func line(forRow row: Int) -> Int { row == 0 ? firstLine : firstLine + 1 + row }

    /// Document range of one cell's text.
    public func range(of p: TableCellPosition) -> NSRange? {
        guard cellRanges.indices.contains(p.row), cellRanges[p.row].indices.contains(p.column) else { return nil }
        return cellRanges[p.row][p.column]
    }

    /// The cell closest to a document offset, with the offset clamped into that cell's text (`local` is relative to it).
    public func cell(nearest offset: Int) -> (position: TableCellPosition, local: Int)? {
        var best: (p: TableCellPosition, distance: Int, range: NSRange)?
        for (r, row) in cellRanges.enumerated() {
            for (c, range) in row.enumerated() {
                let d = offset < range.location ? range.location - offset : (offset > NSMaxRange(range) ? offset - NSMaxRange(range) : 0)
                if best == nil || d < best!.distance { best = (TableCellPosition(row: r, column: c), d, range) }
            }
        }
        guard let b = best else { return nil }
        return (b.p, min(max(offset, b.range.location), NSMaxRange(b.range)) - b.range.location)
    }
}

public struct HeadingInfo: Equatable, Sendable {
    public var level: Int
    /// The heading line's text without `#` / setext syntax; inline Markdown is left in.
    public var title: String
    /// The heading line's content (the first line, for setext headings), syntax included.
    public var range: NSRange
    /// What the editor shows for the heading while the caret is elsewhere: `title` with every syntax marker
    /// (`**`, link brackets, quote `>` …) removed and whitespace collapsed. Empty for a bare `#`.
    public var plainTitle: String = ""
    /// The id from a trailing `{#id .class}` attribute block (nil if there is none or it has no id). The block is not part of `title` or
    /// `plainTitle`.
    public var id: String?
    /// The classes of the attribute block, in written order.
    public var classes: [String] = []
    /// UTF-16 length of the attribute block and the whitespace before it, counted back from the end of the heading's content; 0 when the
    /// heading has none. The export drops this many units from the end of the heading's text.
    public var attributeLength: Int = 0
}

/// A heading or list item whose content can be hidden ("folded") behind its own first line(s). Line numbers are 0-based
/// indices into `MarkdownAnalysis.lines`.
public struct FoldRegion: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case heading(level: Int)
        case item
    }
    public var kind: Kind
    /// Source lines that stay visible when folded. `headerLines.lowerBound` carries the chevron, `upperBound` the ⋯ chip.
    /// A heading's header is the heading itself (both lines of a setext heading); an item's is its first paragraph, with
    /// every line the paragraph wraps over, or just its first line when the item does not start with a paragraph.
    public var headerLines: ClosedRange<Int>
    /// Source lines that hide when folded. Never empty; at least one of them is not blank.
    public var hiddenLines: ClosedRange<Int>
    /// UTF-16 offset of the start of `headerLines.lowerBound`. This is the fold's identity: it is what `FoldState` stores and
    /// what is mapped through edits.
    public var anchor: Int
    /// The hidden characters: from the start of `hiddenLines.lowerBound` through the end (terminator included) of
    /// `hiddenLines.upperBound`.
    public var hiddenRange: NSRange
}

public enum LineKind: Equatable, Sendable {
    case body
    case heading(Int)
    case setextUnderline
    case codeBlock
    case fence
    case frontMatter
    case hr
    case html
    case tableHeader
    case tableDelimiter
    case tableRow
}

public struct LineStyle: Equatable, Sendable {
    /// Range including the line terminator.
    public var range: NSRange
    /// End of the content, excluding the terminator.
    public var contentEnd: Int
    public var kind: LineKind = .body
    public var quoteDepth = 0
    /// UTF-16 length of leading indent + list marker (+ checkbox) used for hanging indents; 0 outside lists.
    public var listPrefixLength = 0
    public var listDepth = 0
    public var isListStart = false
    /// The line's part in a definition list (a term or a definition), `.none` elsewhere.
    public var definition: DefinitionRole = .none

    public var contentRange: NSRange { NSRange(location: range.location, length: contentEnd - range.location) }
}

public struct StyleRun: Equatable, Sendable {
    public var range: NSRange
    public var flags: StyleFlags
}

/// Immutable result of analysing a Markdown document. Re-created on every text change; selection-dependent
/// queries (`runs(in:selection:)`) are cheap and can be repeated on every caret move.
public struct MarkdownAnalysis: Equatable, Sendable {
    public let length: Int
    public let spans: [FormatSpan]
    public let markers: [Marker]
    public let lines: [LineStyle]
    public let links: [LinkSpan]
    public let images: [ImageSpan]
    public let taskBoxes: [TaskBox]
    public let mermaid: [MermaidBlock]
    public let tables: [TableBlock]
    public let headings: [HeadingInfo]
    public let imageBlocks: [ImageBlock]
    public let htmlBlocks: [RawHTMLBlock]
    /// Code blocks with something to copy, in document order. Their ranges never overlap.
    public let codeBlocks: [CodeBlockInfo]
    /// Callouts in document order. Their ranges never overlap (a callout is a top-level quote).
    public let callouts: [CalloutInfo]
    /// Everything that can fold, in document order (ascending `anchor`, which is unique).
    public let foldRegions: [FoldRegion]
    /// Every formula (`MathSyntax`), in document order. Their ranges never overlap.
    public internal(set) var math: [MathInfo] = []
    /// The document's footnotes (spec R6): numbered notes, resolved references, unused and duplicate definitions. Empty for a document
    /// without definitions and for a table cell. The export reads the same table, so a document's footnotes are the same in both.
    public internal(set) var footnotes: FootnoteTable = .empty
    /// `[TOC]` placeholders in document order. Not preview blocks: the editor draws their card itself (`collapsibleExtent` includes them).
    public internal(set) var tocBlocks: [TOCBlock] = []
    /// `:shortcode:` emoji in document order (ascending location; ranges never overlap). Each has a marker with the same range.
    public internal(set) var emoji: [EmojiSpan] = []
    /// Paragraphs that are definition lists, in document order.
    public internal(set) var definitionLists: [DefinitionListInfo] = []
    /// CSV/TSV fences that are data tables, in document order.
    public internal(set) var dataTables: [DataTableBlock] = []

    /// Mermaid diagrams, standalone images, HTML blocks, display math and CSV/TSV tables in document order.
    public var previewBlocks: [PreviewBlock] {
        var out: [PreviewBlock] = mermaid.map {
            PreviewBlock(kind: .mermaid(source: $0.source), firstLine: $0.firstLine, lastLine: $0.lastLine, reveal: $0.range)
        }
        out += imageBlocks.map {
            PreviewBlock(kind: .image(source: $0.source, alt: $0.alt), firstLine: $0.line, lastLine: $0.line, reveal: lines[$0.line].contentRange)
        }
        out += htmlBlocks.map {
            PreviewBlock(kind: .html(source: $0.source), firstLine: $0.firstLine, lastLine: $0.lastLine, reveal: $0.range)
        }
        out += math.filter(\.isBlock).map {
            PreviewBlock(kind: .math(source: $0.source), firstLine: $0.firstLine, lastLine: $0.lastLine, reveal: $0.range)
        }
        out += dataTables.map { PreviewBlock(kind: .dataTable($0.table), firstLine: $0.firstLine, lastLine: $0.lastLine, reveal: $0.range) }
        return out.sorted { $0.firstLine < $1.firstLine }
    }

    /// Indices into `emoji` of the shortcodes on line `line` (a shortcode never spans lines), by binary search.
    public func emojiIndices(onLine line: Int) -> Range<Int> {
        guard line >= 0, line < lines.count, !emoji.isEmpty else { return 0..<0 }
        let r = lines[line].range
        func first(atOrAfter offset: Int) -> Int {
            var lo = 0, hi = emoji.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if emoji[mid].range.location < offset { lo = mid + 1 } else { hi = mid }
            }
            return lo
        }
        let a = first(atOrAfter: r.location)
        return a..<max(a, first(atOrAfter: NSMaxRange(r)))
    }

    /// Index of the line containing `offset` (offsets past the end map to the last line).
    public func lineIndex(at offset: Int) -> Int {
        var lo = 0, hi = lines.count - 1
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            if lines[mid].range.location <= offset { lo = mid } else { hi = mid - 1 }
        }
        return lo
    }

    public func line(at offset: Int) -> LineStyle { lines[lineIndex(at: offset)] }

    public static func isRevealed(_ reveal: NSRange, by selection: NSRange) -> Bool {
        selection.location <= NSMaxRange(reveal) && NSMaxRange(selection) >= reveal.location
    }

    /// Markers that are hidden for the given selection.
    public func hiddenMarkerIndices(selection: NSRange) -> Set<Int> {
        var result = Set<Int>()
        for (i, m) in markers.enumerated() where !Self.isRevealed(m.reveal, by: selection) {
            result.insert(i)
        }
        return result
    }

    /// Flattened, non-overlapping style runs covering exactly `range` (every character appears in some run).
    public func runs(in range: NSRange, selection: NSRange) -> [StyleRun] {
        let lo = max(0, range.location), hi = min(length, NSMaxRange(range))
        guard hi > lo else { return [] }
        var flags = [UInt32](repeating: 0, count: hi - lo)

        @inline(__always) func paint(_ r: NSRange, _ f: StyleFlags) {
            let a = max(lo, r.location), b = min(hi, NSMaxRange(r))
            guard b > a else { return }
            for i in a..<b { flags[i - lo] |= f.rawValue }
        }
        for s in spans where s.range.location < hi && NSMaxRange(s.range) > lo { paint(s.range, s.flags) }
        for m in markers where m.range.location < hi && NSMaxRange(m.range) > lo {
            var f = m.flags.union(.marker)
            if !Self.isRevealed(m.reveal, by: selection) { f.insert(.hidden) }
            paint(m.range, f)
        }

        var runs: [StyleRun] = []
        var start = 0
        for i in 1...(hi - lo) {
            if i == hi - lo || flags[i] != flags[start] {
                runs.append(StyleRun(range: NSRange(location: lo + start, length: i - start),
                                     flags: StyleFlags(rawValue: flags[start])))
                start = i
            }
        }
        return runs
    }

    /// The task checkbox whose `[ ]` range contains `offset`.
    public func taskBox(at offset: Int) -> TaskBox? {
        taskBoxes.first { offset >= $0.range.location && offset <= NSMaxRange($0.range) }
    }

    /// The task whose box sits on source line `line` (task boxes are in document order, so this is a binary search).
    public func taskBox(onLine line: Int) -> TaskBox? {
        guard lines.indices.contains(line) else { return nil }
        let r = lines[line].range
        var lo = 0, hi = taskBoxes.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if taskBoxes[mid].range.location < r.location { lo = mid + 1 } else { hi = mid }
        }
        guard lo < taskBoxes.count, taskBoxes[lo].range.location < NSMaxRange(r) else { return nil }
        return taskBoxes[lo]
    }

    public func link(at offset: Int) -> LinkSpan? {
        links.first { offset >= $0.textRange.location && offset <= NSMaxRange($0.textRange) }
    }

    public func mermaidBlock(containing offset: Int) -> MermaidBlock? {
        mermaid.first { offset >= $0.range.location && offset <= NSMaxRange($0.range) }
    }

    /// Index into `codeBlocks` of the first block the selection touches, ends included: the rule that reveals a block's fences
    /// (`isRevealed`). For a caret that is the block holding it. The blocks are in order and do not overlap, so this is a binary search.
    public func codeBlockIndex(touching selection: NSRange) -> Int? {
        var lo = 0, hi = codeBlocks.count
        while lo < hi {                                   // the first block that ends at or after the selection starts
            let mid = (lo + hi) / 2
            if NSMaxRange(codeBlocks[mid].range) < selection.location { lo = mid + 1 } else { hi = mid }
        }
        guard lo < codeBlocks.count, codeBlocks[lo].range.location <= NSMaxRange(selection) else { return nil }
        return lo
    }

    /// Index into `codeBlocks` of the block that occupies source line `line`.
    public func codeBlockIndex(containingLine line: Int) -> Int? {
        var lo = 0, hi = codeBlocks.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if codeBlocks[mid].firstLine <= line { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0, line <= codeBlocks[lo - 1].lastLine else { return nil }
        return lo - 1
    }

    /// The code block whose range contains `offset`, ends included.
    public func codeBlock(containing offset: Int) -> CodeBlockInfo? {
        codeBlockIndex(touching: NSRange(location: offset, length: 0)).map { codeBlocks[$0] }
    }

    /// The code block that occupies source line `line`.
    public func codeBlock(containingLine line: Int) -> CodeBlockInfo? {
        codeBlockIndex(containingLine: line).map { codeBlocks[$0] }
    }

    /// Index into `callouts` of the first callout the selection touches, ends included (the rule every marker follows, so a
    /// caret at the very start or end of the quote counts). The callouts are in order and do not overlap: a binary search.
    public func calloutIndex(touching selection: NSRange) -> Int? {
        var lo = 0, hi = callouts.count
        while lo < hi {                                   // the first callout that ends at or after the selection starts
            let mid = (lo + hi) / 2
            if NSMaxRange(callouts[mid].range) < selection.location { lo = mid + 1 } else { hi = mid }
        }
        guard lo < callouts.count, callouts[lo].range.location <= NSMaxRange(selection) else { return nil }
        return lo
    }

    /// Index into `callouts` of the callout that occupies source line `line`.
    public func calloutIndex(containingLine line: Int) -> Int? {
        var lo = 0, hi = callouts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if callouts[mid].firstLine <= line { lo = mid + 1 } else { hi = mid }
        }
        guard lo > 0, line <= callouts[lo - 1].lastLine else { return nil }
        return lo - 1
    }

    /// The callout that occupies source line `line`.
    public func callout(containingLine line: Int) -> CalloutInfo? {
        calloutIndex(containingLine: line).map { callouts[$0] }
    }

    /// Index into `tables` of the grid table whose source contains `offset` (end of the last line included).
    public func gridTableIndex(containing offset: Int) -> Int? {
        tables.firstIndex { $0.isGrid && offset >= $0.range.location && offset <= NSMaxRange($0.range) }
    }

    /// First and last source line of whichever collapsible block (preview, grid table or `[TOC]` placeholder) contains `line`.
    /// The styler asks this for every line, so it searches each kind of block (each in document order, never overlapping one another)
    /// by binary search instead of building `previewBlocks`: with 376 CSV fences that was most of a restyle of a 10,000-line document.
    public func collapsibleExtent(containingLine line: Int) -> (first: Int, last: Int)? {
        var best: (first: Int, last: Int)?
        func consider<C: RandomAccessCollection>(_ blocks: C, _ first: (C.Element) -> Int, _ last: (C.Element) -> Int) where C.Index == Int {
            var lo = blocks.startIndex, hi = blocks.endIndex
            while lo < hi { let mid = (lo + hi) / 2; if first(blocks[mid]) <= line { lo = mid + 1 } else { hi = mid } }
            guard lo > blocks.startIndex else { return }
            let b = blocks[lo - 1]
            guard last(b) >= line, best.map({ first(b) < $0.first }) ?? true else { return }
            best = (first(b), last(b))
        }
        consider(mermaid, \.firstLine, \.lastLine)
        consider(imageBlocks, \.line, \.line)
        consider(htmlBlocks, \.firstLine, \.lastLine)
        consider(dataTables, \.firstLine, \.lastLine)
        if !math.isEmpty, let b = math(onLine: line).first(where: \.isBlock), best.map({ b.firstLine < $0.first }) ?? true {
            best = (b.firstLine, b.lastLine)                    // (display formulas: `math` is in document order, by binary search)
        }
        if let best { return best }
        if let t = tables.first(where: { $0.isGrid && line >= $0.firstLine && line <= $0.lastLine }) { return (t.firstLine, t.lastLine) }
        if let b = tocBlocks.first(where: { $0.line == line }) { return (b.line, b.line) }
        return nil
    }
}

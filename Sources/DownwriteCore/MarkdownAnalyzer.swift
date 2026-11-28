import Foundation
import Markdown

/// Turns Markdown text into a `MarkdownAnalysis`.
///
/// CommonMark + GFM structure (tables, strikethrough, task lists, autolinks) comes from swift-markdown (cmark-gfm).
/// Extensions cmark does not know — `==highlight==`, YAML front matter and Mermaid fences — are handled here; what is math (`$…$`,
/// `$$…$$`, ```` ```math ````) is decided by `MathSyntax` before the walk, and footnotes (`[^label]` / `[^label]: …`) through
/// `Footnotes`, whose result is `MarkdownAnalysis.footnotes`.
public enum MarkdownAnalyzer {
    public static func analyze(_ text: String) -> MarkdownAnalysis {
        var b = Builder(text)
        b.run()
        return b.finish()
    }

    /// `analyze` that always parses a second time with the definitions blanked, never walking the first parse: the reference the
    /// single-parse path is tested against (`FootnotesTests.testOneParseGivesWhatTheSecondParseGives`).
    /// `analyze` and the number of times it parsed the text (sub-parses of footnote bodies not counted).
    static func analyzeCountingParses(_ text: String) -> (analysis: MarkdownAnalysis, parses: Int) {
        var b = Builder(text)
        b.run()
        return (b.finish(), b.parses)
    }

    /// The analysis and what the incremental path (`IncrementalAnalysis`) needs from the same run. `window`: the text is a stretch of a
    /// document cut at clean block boundaries (2026-11-28-perf, K2), so a reveal that means "always shown" (a table's source, a formula
    /// on a table line) is `alwaysLength` long instead of the stretch's length, which a real reveal can also be.
    static func analyzeParts(_ text: String, window: Bool = false) -> AnalysisParts {
        var b = Builder(text)
        b.windowMode = window
        b.recordsBlockStarts = true
        b.run()
        return b.parts()
    }

    static func analyzeReparsingDefinitions(_ text: String) -> MarkdownAnalysis {
        var b = Builder(text)
        b.alwaysReparse = true
        b.run()
        return b.finish()
    }

    /// Inline analysis of one table cell's source text, as if it were rendered inside a table: spans, markers (which
    /// hide and reveal like anywhere else) and links, all relative to `text`. Block syntax (`#`, `-`, `>`) is not
    /// interpreted, and a bare `|` cannot split the cell (it is masked before parsing; offsets are unchanged).
    public static func analyzeTableCell(_ text: String) -> MarkdownAnalysis {
        let masked = String(String.UnicodeScalarView(text.unicodeScalars.map { s -> Unicode.Scalar in
            (s == "\n" || s == "\r" || s == "\t" || s == "\u{2028}" || s == "\u{2029}") ? " " : s
        }))
        var units = Array(masked.utf16)
        var i = 0
        while i < units.count {                       // mask unescaped pipes, keeping UTF-16 length
            if units[i] == 92, i + 1 < units.count { i += 2; continue }
            if units[i] == 124 { units[i] = 0x00A6 }  // ¦
            i += 1
        }
        let cell = String(decoding: units, as: UTF16.self)
        let prefix = "| x |\n| - |\n| "
        let shift = prefix.utf16.count
        var b = Builder(prefix + cell + " |")
        b.cellMode = true
        b.run()
        let whole = b.finish()
        let window = NSRange(location: shift, length: units.count)
        func inside(_ r: NSRange) -> Bool { r.location >= window.location && NSMaxRange(r) <= NSMaxRange(window) }
        func moved(_ r: NSRange) -> NSRange { NSRange(location: r.location - shift, length: r.length) }
        let spans = whole.spans.filter { inside($0.range) && !$0.flags.contains(.table) && !$0.flags.contains(.dim) }
            .map { FormatSpan(range: moved($0.range), flags: $0.flags) }
        let markers = whole.markers.filter { inside($0.range) }
            .map { Marker(range: moved($0.range), reveal: moved($0.reveal), flags: $0.flags) }
        let links = whole.links.filter { inside($0.range) }
            .map { LinkSpan(range: moved($0.range), textRange: moved($0.textRange), destination: $0.destination) }
        let math = whole.math.filter { inside($0.range) }.map {
            MathInfo(kind: $0.kind, range: moved($0.range), sourceRange: moved($0.sourceRange), source: $0.source, firstLine: 0, lastLine: 0)
        }
        let line = LineStyle(range: NSRange(location: 0, length: units.count), contentEnd: units.count)
        var cellAnalysis = MarkdownAnalysis(length: units.count, spans: spans, markers: markers, lines: [line], links: links, images: [],
                                            taskBoxes: [], mermaid: [], tables: [], headings: [], imageBlocks: [], htmlBlocks: [],
                                            codeBlocks: [], callouts: [], foldRegions: [], math: math)   // a cell has no footnote definitions: `[^1]` in it stays text
        cellAnalysis.emoji = whole.emoji.filter { inside($0.range) }.map { EmojiSpan(range: moved($0.range), emoji: $0.emoji) }
        return cellAnalysis
    }

    /// What `analyzeTableCell` returns for a text of `length` units with nothing in it to hide, style, link or draw: the one line.
    /// (`TableCellAnalysisCache` keeps such a cell as its length alone.)
    static func plainTableCell(length: Int) -> MarkdownAnalysis {
        let line = LineStyle(range: NSRange(location: 0, length: length), contentEnd: length)
        return MarkdownAnalysis(length: length, spans: [], markers: [], lines: [line], links: [], images: [],
                                taskBoxes: [], mermaid: [], tables: [], headings: [], imageBlocks: [], htmlBlocks: [],
                                codeBlocks: [], callouts: [], foldRegions: [], math: [])
    }
}

// MARK: - Builder

private struct Context {
    var quoteDepth = 0
    var listDepth = 0
}

private struct Builder {
    let src: SourceText
    let original: String
    var spans: [FormatSpan] = []
    var markers: [Marker] = []
    var lines: [LineStyle] = []
    var links: [LinkSpan] = []
    var images: [ImageSpan] = []
    var taskBoxes: [TaskBox] = []
    var mermaid: [MermaidBlock] = []
    var tables: [TableBlock] = []
    var headings: [HeadingInfo] = []
    var htmlBlocks: [RawHTMLBlock] = []
    var codeBlocks: [CodeBlockInfo] = []
    var callouts: [CalloutInfo] = []
    /// Every formula `MathSyntax` found, in document order.
    var math: [MathInfo] = []
    var tocBlocks: [TOCBlock] = []
    var emoji: [EmojiSpan] = []
    var definitionLists: [DefinitionListInfo] = []
    var dataTables: [DataTableBlock] = []
    /// Top-level headings in document order, with every line each one occupies (`finish` turns them into fold regions).
    var foldHeadings: [(level: Int, lines: ClosedRange<Int>)] = []
    /// List items with content after their first paragraph: the header lines (the paragraph) and the item's last line.
    var foldItems: [(header: ClosedRange<Int>, last: Int)] = []
    /// Analysing a single table cell: inline markers keep their real reveal ranges instead of staying visible.
    var cellMode = false
    /// Tests only: never walk the first parse when the document has definitions (see `blocksOutsideDefinitions`).
    var alwaysReparse = false
    /// Analysing a window of a document for the incremental path (see `analyzeParts`).
    var windowMode = false
    /// Where the walk's records end and the formulas' begin, where those end and the footnote definitions' begin, and where those end
    /// and the footnotes' own begin, in `spans` and in `markers` (the order the analyzer writes them, which `IncrementalAnalysis` keeps).
    private var spanEnds: [Int] = []
    private var markerEnds: [Int] = []
    private var candidatesFound: [Footnotes.Candidate] = []
    private var mathConverged = true
    /// The incremental path asks for `blockStarts` (always in `windowMode`).
    var recordsBlockStarts = false
    /// Lines where a direct child of the walked document starts (cmark's start positions, which are exact; its end positions are not:
    /// an HTML block ended by its end condition reports its end a line early).
    private var blockStarts: [Bool] = []
    /// How many times the text was parsed (`MathSyntax`'s passes plus the parse with the definitions blank), for tests.
    private(set) var parses = 0
    /// Analysing the body of a footnote definition (see `analyzeDefinitions`): no front matter, no definitions of its own, nothing that
    /// only a top-level block of the document can be (callouts, grids, HTML cards, folds, contents entries).
    let subMode: Bool
    /// The text cmark parsed, in the document's coordinates: front matter blanked, every footnote candidate's `[` masked, the lines of
    /// every definition blanked. Inline text is read from here, so a masked candidate is never mistaken for a reference.
    private var maskedUnits: [UInt16] = []
    /// Whether any candidate was masked: node strings (code, alt text, destinations) may then carry the mask and are unmasked.
    private var hasMasks = false
    /// The character the candidates' `[` became: one the document does not contain (`Footnotes.mask(for:)`).
    private var mask = Footnotes.mask
    /// Footnote definitions found in the document (never in `subMode` or `cellMode`), in document order.
    private var definitions: [FootnoteDefinition] = []
    /// Every `[^label]` found in inline text, in this builder's coordinates, before matching.
    private(set) var foundReferences: [Footnotes.FoundReference] = []
    private var footnotes: FootnoteTable = .empty
    /// `isDefinitionLine[l]`: line `l` belongs to a footnote definition (blank in the parse the walk reads). Empty without definitions.
    private var isDefinitionLine: [Bool] = []
    /// Above zero while walking the inside of a link or an image, whose text holds no references.
    private var linkDepth = 0
    /// The table cell being walked, when its source holds an escaped pipe (see `cellContent`).
    private var escapedCell: NSRange?
    /// What was parsed when a table has text straight under its last row (`TableTails`): the text with blank lines inserted, its line
    /// table, and which lines they are. Nil when nothing was inserted, so `src` is what cmark's positions refer to.
    private var tails: TableTails.Parsed?
    private var parsedSrc: SourceText
    /// Where the sub/superscript recogniser's inline nodes really are in `parsedSrc` (`InlinePositions`; ordinary inline styling
    /// uses cmark's own positions through `range(of:)`).
    private var positions: InlinePositions

    init(_ text: String, subMode: Bool = false) {
        self.subMode = subMode
        original = text
        src = SourceText(text)
        parsedSrc = src
        positions = InlinePositions(src)
        lines = (0..<src.lineCount).map { i in
            LineStyle(range: NSRange(location: src.lineStarts[i], length: src.lineEnds[i] - src.lineStarts[i]),
                      contentEnd: src.lineContentEnds[i])
        }
    }

    // MARK: Driver

    mutating func run() {
        var units = maskFrontMatter()
        var candidates: [Footnotes.Candidate] = []
        if !cellMode {
            candidates = Footnotes.candidates(in: src, from: subMode ? 0 : (FrontMatter.endLine(in: src).map { $0 + 1 } ?? 0))
            if !candidates.isEmpty { mask = Footnotes.mask(for: src.units) }
            for c in candidates { units[c.bracket] = mask }
            hasMasks = !candidates.isEmpty
            candidatesFound = candidates
        }
        // Math first: `MathSyntax` parses the footnote-masked text and masks each formula's content (R6 of the math spec), so the tree,
        // the definitions decided from it and the references read from `maskedUnits` never see inside a formula: `$a[^1]b$` is math,
        // and a `$$` block's content line that reads `[^1]: x` is no definition. A document without `$` takes one parse here.
        // Smart punctuation off, as in `parse(_:)` and the export: the tree this parse ends on is the one walked (`adopt`).
        let found = MathSyntax.parse(String(decoding: units, as: UTF16.self), options: [.disableSmartOpts])
        parses = found.passes
        mathConverged = found.converged
        math = found.formulas
        let maskable = math.filter { $0.kind != MathInfo.Kind.block(fenced: true) }
        if !maskable.isEmpty { units = Array(MathSyntax.masked(SourceText(String(decoding: units, as: UTF16.self)), maskable).utf16) }
        if hasMasks {
            // A formula's source was read from the masked text: put back the `[` of a candidate inside it.
            for i in math.indices { math[i].source = Footnotes.unmask(math[i].source, mask) }
            candidates.removeAll { !formulas(overlapping: NSRange(location: $0.bracket, length: 1)).isEmpty }
        }
        var parsed = adopt(found.tails, units: units, differs: hasMasks || found.isMasked)
        var walked: [Markup] = Array(parsed.document.children)
        // Footnote definitions are decided from the top-level blocks of the masked parse; their lines are then blanked and the text parsed
        // again, so the walk reads the document exactly as the export does (which leaves those lines blank). A definition that interrupts
        // a paragraph cuts it, as in GFM. When blanking provably changes nothing but the definitions' own blocks, the first parse is
        // walked without them instead (one parse instead of two: the usual document, notes set apart by blank lines).
        if !subMode, candidates.contains(where: \.isPlain) {
            definitions = Footnotes.definitions(in: src, candidates: candidates, blocks: topLevelBlocks(parsed.document))
            if !definitions.isEmpty {
                isDefinitionLine = [Bool](repeating: false, count: src.lineCount)
                for d in definitions { for l in d.firstLine...d.lastLine { isDefinitionLine[l] = true } }
                // A note's formulas are its own (`analyzeDefinitions` finds them in its body); one that ran into a definition from the
                // text above it is no formula once the definition cuts that text off, and its units are put back.
                let (kept, dropped) = partitionFormulasOutsideDefinitions()
                math = kept
                if !alwaysReparse, let outside = blocksOutsideDefinitions(walked) {
                    walked = outside
                } else {
                    for f in dropped { for p in f.range.location..<NSMaxRange(f.range) { units[p] = src.units[p] } }
                    for c in candidates { units[c.bracket] = mask }
                    for d in definitions {
                        for l in d.firstLine...d.lastLine { for p in src.lineStarts[l]..<src.lineContentEnds[l] { units[p] = 32 } }
                    }
                    parsed = parse(units)
                    parses += 1
                    walked = Array(parsed.document.children)
                }
            }
        }
        // A `$$` block's lines were parsed as pseudo-headings around an inert paragraph: never walked, so they are no heading, fold
        // region, contents row or heading id.
        var blockLine: [Bool] = []
        for f in math where f.kind == MathInfo.Kind.block(fenced: false) {
            if blockLine.isEmpty { blockLine = [Bool](repeating: false, count: src.lineCount) }
            for l in f.firstLine...f.lastLine { blockLine[l] = true }
        }
        if windowMode || recordsBlockStarts { blockStarts = [Bool](repeating: false, count: src.lineCount) }
        for child in walked {
            if !blockStarts.isEmpty, let r = range(of: child) { blockStarts[src.lineIndex(containing: r.location)] = true }
            if !blockLine.isEmpty, let r = range(of: child), blockLine[src.lineIndex(containing: r.location)] { continue }
            walk(child, Context())
        }
        spanEnds = [spans.count]; markerEnds = [markers.count]
        for f in math where f.kind != MathInfo.Kind.block(fenced: true) { addSpan(f.range, .math) }
        addMathMarkers()
        spanEnds.append(spans.count); markerEnds.append(markers.count)
        guard !definitions.isEmpty else { return }
        analyzeDefinitions()
        spanEnds.append(spans.count); markerEnds.append(markers.count)
        resolveFootnotes()
    }

    /// The formulas outside every definition, and those that touch one (the main parse found them before the definitions were known).
    private func partitionFormulasOutsideDefinitions() -> (kept: [MathInfo], dropped: [MathInfo]) {
        var kept: [MathInfo] = [], dropped: [MathInfo] = []
        for f in math {
            let a = src.lineIndex(containing: f.range.location)
            let b = max(a, src.lineIndex(containing: max(f.range.location, NSMaxRange(f.range) - 1)))
            if (a...b).contains(where: { isDefinitionLine[$0] }) {
                // Entirely inside a definition: found again in its body. Running into one from outside: dropped for good.
                let inside = (a...b).allSatisfy { isDefinitionLine[$0] }
                if !inside { dropped.append(f) }
            } else {
                kept.append(f)
            }
        }
        return (kept, dropped)
    }

    /// The parse `MathSyntax` ended on, adopted as the walk's: `range(of:)` reads its positions, `maskedUnits` (the text in the
    /// document's coordinates, footnote candidates and formula content masked) its inline text.
    private mutating func adopt(_ parsed: TableTails.Parsed, units: [UInt16], differs: Bool) -> TableTails.Parsed {
        maskedUnits = units
        tails = parsed.inserted.isEmpty ? nil : parsed
        parsedSrc = parsed.inserted.isEmpty && !differs ? src : SourceText(parsed.text)
        positions = InlinePositions(parsedSrc)
        return parsed
    }

    /// Parses `units` (the document with masks, the same UTF-16 length) through `TableTails` and points `range(of:)` at the result.
    private mutating func parse(_ units: [UInt16]) -> TableTails.Parsed {
        maskedUnits = units
        // Smart punctuation off, as in the export: both hand `SupSubSyntax` the same text, and every tree string reads as typed.
        let parsed = TableTails.parse(String(decoding: units, as: UTF16.self), options: [.disableSmartOpts])
        tails = parsed.inserted.isEmpty ? nil : parsed
        // cmark's columns count UTF-8 bytes of what it parsed: a mask (three bytes for one `[`) or a blanked line changes them.
        parsedSrc = parsed.inserted.isEmpty && !hasMasks && definitions.isEmpty && math.isEmpty ? src : SourceText(parsed.text)
        positions = InlinePositions(parsedSrc)
        return parsed
    }

    /// The first parse's top-level blocks without the definitions' blocks, when parsing the text again with the definitions' lines blank
    /// would give exactly these blocks; nil when it might not. That holds when every block lies wholly inside or wholly outside the
    /// definitions (none interrupted a paragraph or took a lazy line), every run of definition lines has a blank line (or the document's
    /// edge) on both sides, and the block before each run is one that a blank line ends and that nothing after blank lines can join (a
    /// list item could take an indented line after them, two lists or two indented code blocks would merge, an HTML block can run on).
    private func blocksOutsideDefinitions(_ children: [Markup]) -> [Markup]? {
        func isBlank(_ l: Int) -> Bool { firstNonSpace(line: l) == src.lineContentEnds[l] }
        for d in definitions {
            if d.firstLine > 0, !isDefinitionLine[d.firstLine - 1], !isBlank(d.firstLine - 1) { return nil }
            if d.lastLine + 1 < src.lineCount, !isDefinitionLine[d.lastLine + 1], !isBlank(d.lastLine + 1) { return nil }
        }
        var kept: [Markup] = []
        var previous: Markup?
        var inRun = false
        for child in children {
            guard let r = range(of: child) else { return nil }
            let a = src.lineIndex(containing: r.location), b = max(a, src.lineIndex(containing: max(r.location, NSMaxRange(r) - 1)))
            var inside = 0, content = 0
            for l in a...b where !isBlank(l) {
                content += 1
                if isDefinitionLine[l] { inside += 1 }
            }
            if inside == 0 {
                kept.append(child)
                previous = child
                inRun = false
            } else if inside == content {
                if !inRun, let p = previous {
                    switch p {
                    case is Paragraph, is Heading, is BlockQuote, is ThematicBreak, is Table: break
                    case is CodeBlock:
                        // Fenced only (as `topLevelBlocks` tells them apart): an indented code block would take the indented lines of a
                        // block after the blank lines.
                        guard let pr = range(of: p) else { return nil }
                        let start = src.lineStarts[src.lineIndex(containing: pr.location)]
                        let u = pr.location < src.length ? src.units[pr.location] : 0
                        if !(pr.location - start <= 3 && (u == 96 || u == 126)) { return nil }
                    default: return nil
                    }
                }
                inRun = true
            } else {
                return nil
            }
        }
        return kept
    }

    /// The document's top-level blocks, as `Footnotes.definitions` needs them.
    /// A `$$` block (parsed as two pseudo-headings around an inert paragraph) is one block of its own lines.
    private func topLevelBlocks(_ document: Document) -> [Footnotes.TopLevelBlock] {
        var out: [Footnotes.TopLevelBlock] = []
        let mathBlocks = math.filter { $0.kind == MathInfo.Kind.block(fenced: false) }
        var m = 0
        for child in document.children {
            guard let r = range(of: child) else { continue }
            var ls = lineSpan(r)
            while m < mathBlocks.count, mathBlocks[m].lastLine < ls.lowerBound { m += 1 }
            if m < mathBlocks.count, mathBlocks[m].firstLine <= ls.lowerBound {
                if out.last?.lines != mathBlocks[m].firstLine...mathBlocks[m].lastLine {
                    out.append(Footnotes.TopLevelBlock(kind: .other, lines: mathBlocks[m].firstLine...mathBlocks[m].lastLine))
                }
                continue
            }
            var kind = Footnotes.TopLevelBlock.Kind.other
            switch child {
            case is Paragraph:
                kind = .paragraph
            case is Heading:
                let first = firstNonSpace(line: ls.lowerBound)
                let isATX = first < src.lineContentEnds[ls.lowerBound] && src.units[first] == 35
                let real = headingLines(ls)
                if !isATX, real.count > 1 {
                    kind = .setextHeading(underline: real.upperBound)
                    ls = real.lowerBound...(real.upperBound - 1)
                }
            case is CodeBlock:
                let start = src.lineStarts[ls.lowerBound]
                let u = r.location < src.length ? src.units[r.location] : 0
                if !(r.location - start <= 3 && (u == 96 || u == 126)) {
                    kind = .indentedCode
                    var last = ls.upperBound
                    while last > ls.lowerBound, firstNonSpace(line: last) == src.lineContentEnds[last] { last -= 1 }
                    ls = ls.lowerBound...last
                }
            default:
                break
            }
            out.append(Footnotes.TopLevelBlock(kind: kind, lines: ls))
        }
        return out
    }

    /// Each definition's body is Markdown: it is analysed on its own (dedented, as `markdown`) and the result is put back through the
    /// definition's line map, so emphasis, links, code and references in a note look as they do anywhere else, and a note's indented
    /// paragraphs are not code.
    private mutating func analyzeDefinitions() {
        for d in definitions {
            var sub = Builder(d.markdown, subMode: true)
            sub.run()
            func offset(_ p: Int) -> Int { d.documentOffset(ofBody: p) }
            func map(_ r: NSRange) -> NSRange {
                let a = offset(r.location)
                return NSRange(location: a, length: max(0, offset(NSMaxRange(r)) - a))
            }
            func reveal(_ r: NSRange) -> NSRange { r.length >= Self.alwaysLength ? NSRange(location: 0, length: src.length) : map(r) }
            for s in sub.spans { addSpan(map(s.range), s.flags) }
            for m in sub.markers { addMarker(map(m.range), reveal: reveal(m.reveal), flags: m.flags) }
            links += sub.links.map { LinkSpan(range: map($0.range), textRange: map($0.textRange), destination: $0.destination) }
            images += sub.images.map { ImageSpan(range: map($0.range), alt: $0.alt, source: $0.source) }
            taskBoxes += sub.taskBoxes.map { TaskBox(range: map($0.range), checked: $0.checked, prefix: $0.prefix.map(map)) }
            codeBlocks += sub.codeBlocks.map {
                CodeBlockInfo(range: map($0.range), firstLine: $0.firstLine + d.firstLine, lastLine: $0.lastLine + d.firstLine, text: $0.text)
            }
            tables += sub.tables.map { TableBlock(range: map($0.range), firstLine: $0.firstLine + d.firstLine, lastLine: $0.lastLine + d.firstLine) }
            for (i, line) in sub.lines.enumerated() where d.firstLine + i <= d.lastLine {
                let l = d.firstLine + i
                lines[l].kind = line.kind
                lines[l].quoteDepth = line.quoteDepth
                lines[l].listDepth = line.listDepth
                lines[l].isListStart = line.isListStart
                lines[l].definition = line.definition
                lines[l].listPrefixLength = line.listPrefixLength > 0
                    ? offset(line.range.location + line.listPrefixLength) - lines[l].range.location : 0
            }
            emoji += sub.emoji.map { EmojiSpan(range: map($0.range), emoji: $0.emoji) }
            definitionLists += sub.definitionLists.map {
                DefinitionListInfo(terms: $0.terms.map { ($0.lowerBound + d.firstLine)...($0.upperBound + d.firstLine) },
                                   definitions: $0.definitions.map { ($0.lowerBound + d.firstLine)...($0.upperBound + d.firstLine) },
                                   markers: $0.markers.map(map))
            }
            foundReferences += sub.foundReferences.map { Footnotes.FoundReference(range: map($0.range), labelRange: map($0.labelRange), key: $0.key) }
            math += sub.math.map {
                MathInfo(kind: $0.kind, range: map($0.range), sourceRange: map($0.sourceRange), source: $0.source,
                         firstLine: $0.firstLine + d.firstLine, lastLine: $0.lastLine + d.firstLine)
            }
        }
        images.sort { $0.range.location < $1.range.location }
        taskBoxes.sort { $0.range.location < $1.range.location }
        codeBlocks.sort { $0.range.location < $1.range.location }
        tables.sort { $0.range.location < $1.range.location }
        definitionLists.sort { ($0.terms.first?.lowerBound ?? 0) < ($1.terms.first?.lowerBound ?? 0) }
        links.sort { $0.range.location < $1.range.location }
        math.sort { $0.range.location < $1.range.location }
    }

    /// Numbers the notes and records what the editor styles: a resolved reference is a marker that hides unless the selection touches it,
    /// a numbered definition's `[^label]:` a marker that hides unless the selection is on its first line, and the token of an unused or
    /// duplicate definition a dimmed span. A `[^label]` that resolves to nothing gets nothing (spec R11).
    private mutating func resolveFootnotes() {
        footnotes = Footnotes.number(definitions: definitions, references: foundReferences)
        // In a table's source every cell marker stays shown (hiding one would shift the monospaced columns, see `table`): so does a reference.
        let whole = NSRange(location: 0, length: src.length)
        for r in footnotes.references {
            let inTable = tables.contains { $0.range.location <= r.range.location && NSMaxRange(r.range) <= NSMaxRange($0.range) }
            addMarker(r.range, reveal: inTable ? whole : r.range, flags: [.footnote, .marker])
        }
        for n in footnotes.notes { addMarker(n.tokenRange, reveal: n.firstLineRange, flags: [.footnote, .marker]) }
        for d in footnotes.unusedDefinitions + footnotes.duplicateDefinitions { addSpan(d.tokenRange, [.footnote, .dim]) }
    }

    /// The reveal length that means "always shown" (table cells outside the grid). Larger than any document; mapped to the whole document.
    static let alwaysLength = 1 << 40

    /// A string cmark took from the parsed text, with any footnote mask put back to the `[` it stands for.
    private func unmasked(_ s: String) -> String {
        hasMasks ? Footnotes.unmask(s, mask) : s
    }

    /// An inline formula (`$…$`, `$$…$$` on a line) is one marker over its whole range that reveals while the selection touches any of
    /// it (D2), so the app hides the source and draws the formula in its place. On a table line it stays revealed, like every marker
    /// in a table's source; a cell analysed on its own (the grid) shows the source, so it gets none.
    private mutating func addMathMarkers() {
        guard !cellMode else { return }
        let always = NSRange(location: 0, length: windowMode ? Self.alwaysLength : src.length)
        for f in math where !f.isBlock {
            switch lines[f.firstLine].kind {
            case .tableHeader, .tableRow, .tableDelimiter: addMarker(f.range, reveal: always, flags: .math)
            default: addMarker(f.range, reveal: f.range, flags: .math)
            }
        }
    }

    func finish() -> MarkdownAnalysis {
        // An image that is the whole content of its line gets a preview.
        var blocks: [ImageBlock] = []
        for img in images {
            let l = src.lineIndex(containing: img.range.location)
            guard lines[l].kind == .body, lines[l].quoteDepth == 0 else { continue }
            let content = lines[l].contentRange
            let before = src.string(NSRange(location: content.location, length: img.range.location - content.location))
            let after = src.string(NSRange(location: NSMaxRange(img.range), length: NSMaxRange(content) - NSMaxRange(img.range)))
            if before.allSatisfy({ $0 == " " || $0 == "\t" }) && after.allSatisfy({ $0 == " " || $0 == "\t" }) && !img.source.isEmpty {
                blocks.append(ImageBlock(line: l, range: img.range, alt: img.alt, source: img.source))
            }
        }
        let sortedEmoji = emoji.sorted { $0.range.location < $1.range.location }
        var analysis = MarkdownAnalysis(
            length: src.length, spans: spans, markers: markers, lines: lines, links: links, images: images,
            taskBoxes: taskBoxes, mermaid: mermaid, tables: tables, headings: withPlainTitles(headings, emoji: sortedEmoji), imageBlocks: blocks,
            htmlBlocks: htmlBlocks, codeBlocks: codeBlocks, callouts: callouts, foldRegions: cellMode || subMode ? [] : foldRegions(),
            math: math, footnotes: footnotes, tocBlocks: tocBlocks
        )
        analysis.emoji = sortedEmoji
        analysis.definitionLists = definitionLists
        analysis.dataTables = dataTables
        return analysis
    }

    /// The regions that can fold. A top-level heading hides everything up to the next top-level heading of the same or a
    /// higher level (or the end of the document); an item hides what follows its first paragraph. A region needs at least
    /// one non-blank hidden line. Two items that start on the same line (`- - a`) share an anchor, which is a fold's identity,
    /// so only the outer one is kept.
    private func foldRegions() -> [FoldRegion] {
        MarkdownAnalyzer.foldRegions(headings: foldHeadings, items: foldItems, lines: lines, isBlank: isBlankLine)
    }

    /// Whether line `i` holds nothing but spaces and tabs.
    private func isBlankLine(_ i: Int) -> Bool {
        var p = src.lineStarts[i]
        while p < src.lineContentEnds[i] { if !src.isSpaceOrTab(p) { return false }; p += 1 }
        return true
    }

    /// The analysis and the run's parts the incremental path needs (`AnalysisParts`).
    func parts() -> AnalysisParts {
        var blank = [Bool](repeating: false, count: lines.count)
        for i in lines.indices { blank[i] = isBlankLine(i) }
        var spanEnds = spanEnds, markerEnds = markerEnds
        while spanEnds.count < 3 { spanEnds.append(spans.count) }
        while markerEnds.count < 3 { markerEnds.append(markers.count) }
        return AnalysisParts(analysis: finish(), spanEnds: spanEnds, markerEnds: markerEnds,
                             foldHeadings: foldHeadings.map { FoldHeading(level: $0.level, lines: $0.lines) },
                             foldItems: foldItems.map { FoldItem(header: $0.header, last: $0.last) }, blank: blank,
                             startsClean: startsClean(), blockStarts: blockStarts.isEmpty ? [Bool](repeating: false, count: lines.count) : blockStarts, fenceOpen: Footnotes.fenceStates(in: src, from: candidateStartLine),
                             definitions: definitions, foundReferences: foundReferences, candidates: candidatesFound, converged: mathConverged)
    }

    /// The first line `Footnotes.candidates` reads (after the front matter), as `run` asks it.
    private var candidateStartLine: Int { subMode ? 0 : (FrontMatter.endLine(in: src).map { $0 + 1 } ?? 0) }

    /// For each line, whether it can begin a stretch that parses on its own once the line above is blank and closes everything
    /// (`IncrementalAnalysis.isCut`): it is not blank and starts in the first column with a character that cannot continue or join
    /// anything above a blank line (no indentation, list marker, digit, `[`, setext or table or definition syntax, `>`).
    private func startsClean() -> [Bool] {
        var out = [Bool](repeating: false, count: src.lineCount)
        for l in 0..<src.lineCount where src.lineStarts[l] < src.lineContentEnds[l] {
            out[l] = IncrementalAnalysis.startsClean(src.units[src.lineStarts[l]])
        }
        return out
    }
}

/// A top-level heading and the lines it occupies, and a list item with content after its first paragraph (what fold regions come from).
struct FoldHeading: Equatable, Sendable { var level: Int; var lines: ClosedRange<Int> }
struct FoldItem: Equatable, Sendable { var header: ClosedRange<Int>; var last: Int }

/// One run of the analyzer as the incremental path needs it (`IncrementalAnalysis`): the analysis, where each group of records the
/// analyzer writes in turn ends in `spans` and `markers` (the walk, the formulas, the footnote definitions' bodies; the footnotes' own
/// records follow), what fold regions are made from, which lines are blank, and the footnote inputs (definitions, every `[^label]`
/// found, every candidate line), and whether the formulas settled.
struct AnalysisParts: Sendable {
    var analysis: MarkdownAnalysis
    var spanEnds: [Int]
    var markerEnds: [Int]
    var foldHeadings: [FoldHeading]
    var foldItems: [FoldItem]
    var blank: [Bool]
    var startsClean: [Bool]
    /// Whether a direct child of the document starts on each line (cmark's own block structure).
    var blockStarts: [Bool]
    /// Whether `Footnotes.candidates`' fence tracker is inside a fence at the start of each line.
    var fenceOpen: [Bool]
    var definitions: [FootnoteDefinition]
    var foundReferences: [Footnotes.FoundReference]
    var candidates: [Footnotes.Candidate]
    var converged: Bool
}

extension MarkdownAnalyzer {
    /// The regions that can fold (see `Builder.foldRegions`), from the top-level headings and the list items with more than their
    /// first paragraph.
    static func foldRegions(headings foldHeadings: [(level: Int, lines: ClosedRange<Int>)], items foldItems: [(header: ClosedRange<Int>, last: Int)],
                            lines: [LineStyle], isBlank: (Int) -> Bool) -> [FoldRegion] {
        guard !foldHeadings.isEmpty || !foldItems.isEmpty else { return [] }
        // nonBlank[i] = number of non-blank lines before line i, so "any content in a..b" is two lookups.
        var nonBlank = [Int](repeating: 0, count: lines.count + 1)
        for i in lines.indices { nonBlank[i + 1] = nonBlank[i] + (isBlank(i) ? 0 : 1) }
        var out: [FoldRegion] = []
        func add(_ kind: FoldRegion.Kind, header: ClosedRange<Int>, through last: Int) {
            guard header.upperBound < last, nonBlank[last + 1] - nonBlank[header.upperBound + 1] > 0 else { return }
            let hidden = (header.upperBound + 1)...last
            let first = lines[hidden.lowerBound].range, end = lines[hidden.upperBound].range
            out.append(FoldRegion(kind: kind, headerLines: header, hiddenLines: hidden, anchor: lines[header.lowerBound].range.location,
                                  hiddenRange: NSRange(location: first.location, length: NSMaxRange(end) - first.location)))
        }

        // Sections: a stack of open headings with strictly rising levels; a heading closes every open one that is as shallow or deeper.
        var open: [Int] = []
        for (i, h) in foldHeadings.enumerated() {
            while let top = open.last, foldHeadings[top].level >= h.level {
                add(.heading(level: foldHeadings[top].level), header: foldHeadings[top].lines, through: h.lines.lowerBound - 1)
                open.removeLast()
            }
            open.append(i)
        }
        for top in open.reversed() {
            add(.heading(level: foldHeadings[top].level), header: foldHeadings[top].lines, through: lines.count - 1)
        }
        for item in foldItems { add(.item, header: item.header, through: item.last) }

        out.sort { $0.anchor != $1.anchor ? $0.anchor < $1.anchor : $0.hiddenRange.length > $1.hiddenRange.length }
        var unique: [FoldRegion] = []
        for r in out where unique.last?.anchor != r.anchor { unique.append(r) }
        return unique
    }
}

extension Builder {

    /// Fills in `HeadingInfo.plainTitle`: each heading line minus the marker ranges that fall on it, except that a shortcode's marker
    /// is replaced by its emoji, as the editor shows it (E6). `title`, which anchors come from, keeps the shortcode.
    private func withPlainTitles(_ headings: [HeadingInfo], emoji: [EmojiSpan]) -> [HeadingInfo] {
        guard !headings.isEmpty else { return headings }
        let sorted = markers.sorted { $0.range.location < $1.range.location }
        /// The shortcode whose range is exactly `m` (`emoji` is sorted by location), by binary search.
        func emojiAt(_ m: NSRange) -> EmojiSpan? {
            var lo = 0, hi = emoji.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if emoji[mid].range.location < m.location { lo = mid + 1 } else { hi = mid }
            }
            return lo < emoji.count && emoji[lo].range == m ? emoji[lo] : nil
        }
        return headings.map { h in
            var lo = 0, hi = sorted.count
            while lo < hi {
                let mid = (lo + hi) / 2
                if sorted[mid].range.location < h.range.location { lo = mid + 1 } else { hi = mid }
            }
            let end = NSMaxRange(h.range)
            var visible: [UInt16] = []
            var p = h.range.location
            var i = lo
            var sawHeadingMarker = false
            while i < sorted.count, sorted[i].range.location < end {
                let m = sorted[i].range
                if sorted[i].flags.contains(.math) { i += 1; continue }      // a formula's source stays in the title (as specified)
                if sorted[i].flags.contains(.headingMarker) { sawHeadingMarker = true }
                if m.location > p { visible += src.units[p..<m.location] }
                if m.location >= p, let e = emojiAt(m) { visible += Array(e.emoji.utf16) }
                p = max(p, min(NSMaxRange(m), end))
                i += 1
            }
            if p < end { visible += src.units[p..<end] }
            var title = String(decoding: visible, as: UTF16.self).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            if !sawHeadingMarker {
                // `# Title` inside a quote or list item is not marked up as an ATX heading; drop its syntax here.
                title = title.replacingOccurrences(of: "^(?:(?:[-*+]|[0-9]{1,9}[.)])\\s+)*(?:#{1,6}(?:\\s+|$))?", with: "", options: .regularExpression)
                    .replacingOccurrences(of: "\\s+#+$", with: "", options: .regularExpression)
            }
            var out = h
            out.plainTitle = title
            return out
        }
    }

    /// YAML front matter (`---` … `---` at the very top) is blanked out before parsing so cmark does not
    /// see a thematic break / setext heading, while line numbers stay intact.
    private mutating func maskFrontMatter() -> [UInt16] {
        guard !subMode, let end = FrontMatter.endLine(in: src) else { return src.units }
        var units = src.units
        for l in 0...end {
            for p in src.lineStarts[l]..<src.lineContentEnds[l] { units[p] = 32 }
            lines[l].kind = .frontMatter
        }
        let r = NSRange(location: 0, length: src.lineContentEnds[end])
        spans.append(FormatSpan(range: r, flags: .frontMatter))
        return units
    }

    private func content(_ line: Int) -> String {
        src.string(NSRange(location: src.lineStarts[line], length: src.lineContentEnds[line] - src.lineStarts[line]))
    }

    // MARK: Helpers

    private func range(of node: Markup) -> NSRange? {
        guard let r = node.range else { return nil }
        let s = original(parsedSrc.offset(line: r.lowerBound.line, column: r.lowerBound.column))
        let e = original(parsedSrc.offset(line: r.upperBound.line, column: r.upperBound.column))
        return NSRange(location: s, length: max(0, e - s))
    }

    /// An offset in the text cmark parsed as an offset in the document. A position on an inserted line is the start of the line that
    /// follows it, which is where cmark ends a node that a blank line follows.
    private func original(_ parsedOffset: Int) -> Int {
        tails?.original(parsedOffset, parsed: parsedSrc, source: src) ?? parsedOffset
    }

    /// A range in the text cmark parsed as a range in the document.
    private func original(_ r: NSRange) -> NSRange {
        guard tails != nil else { return r }
        let start = original(r.location)
        return NSRange(location: start, length: max(0, original(NSMaxRange(r)) - start))
    }

    /// A callout match read from the parsed text, put back into the document's coordinates.
    private func original(_ match: CalloutMatch) -> CalloutMatch {
        guard let tails else { return match }
        var out = match
        out.markerLine = tails.originalLine(ofParsed: match.markerLine)
        out.markerRange = original(match.markerRange)
        out.titleRange = match.titleRange.map { original($0) }
        return out
    }

    /// The lines a node occupies. A definition's lines are blank in the parse the walk reads, and cmark runs a code block or a list
    /// item over blank lines (or takes them in as its own whitespace), so a node that starts before a definition ends before it.
    private func lineSpan(_ r: NSRange) -> ClosedRange<Int> {
        let a = src.lineIndex(containing: r.location)
        var b = max(a, src.lineIndex(containing: max(r.location, NSMaxRange(r) - 1)))
        if !isDefinitionLine.isEmpty, b > a, let first = (a + 1...b).first(where: { isDefinitionLine[$0] }) { b = first - 1 }
        return a...b
    }

    private func firstNonSpace(line: Int) -> Int {
        var p = src.lineStarts[line]
        let end = src.lineContentEnds[line]
        while p < end && src.isSpaceOrTab(p) { p += 1 }
        return p
    }

    private mutating func addMarker(_ r: NSRange, reveal: NSRange, flags: StyleFlags = []) {
        guard r.length > 0 else { return }
        markers.append(Marker(range: r, reveal: reveal, flags: flags))
    }

    private mutating func addSpan(_ r: NSRange, _ f: StyleFlags) {
        guard r.length > 0 else { return }
        spans.append(FormatSpan(range: r, flags: f))
    }

    private func lineReveal(_ line: Int) -> NSRange {
        NSRange(location: src.lineStarts[line], length: src.lineContentEnds[line] - src.lineStarts[line])
    }

    // MARK: Blocks

    private mutating func walk(_ node: Markup, _ ctx: Context) {
        switch node {
        case let h as Heading: heading(h, ctx)
        case let p as Paragraph: paragraph(p, ctx)
        case let q as BlockQuote: blockQuote(q, ctx)
        case let c as CodeBlock: codeBlock(c, ctx)
        case is ThematicBreak: thematicBreak(node)
        case let li as ListItem: listItem(li, ctx)
        case is UnorderedList, is OrderedList:
            var inner = ctx; inner.listDepth += 1
            for c in node.children { walk(c, inner) }
        case let t as Table: table(t, ctx)
        case is HTMLBlock: htmlBlock(node, ctx)
        default:
            for c in node.children { walk(c, ctx) }
        }
    }

    private mutating func heading(_ h: Heading, _ ctx: Context) {
        guard let r = range(of: h) else { return }
        let ls = lineSpan(r)
        let l0 = ls.lowerBound
        var p = firstNonSpace(line: l0)
        let end = src.lineContentEnds[l0]
        // Where the heading's text ends (before a closing `#` sequence and trailing blanks), on which line, and where it starts there.
        var content: (line: Int, start: Int, end: Int)?
        if p < end, src.units[p] == 35 {            // ATX
            let hashStart = p
            while p < end && src.units[p] == 35 { p += 1 }
            var q = p
            while q < end && src.isSpaceOrTab(q) { q += 1 }
            let reveal = lineReveal(l0)
            addMarker(NSRange(location: hashStart, length: q - hashStart), reveal: reveal, flags: .headingMarker)
            let (textEnd, closing) = closingSequence(from: q, to: end)
            if let closing { addMarker(closing, reveal: reveal, flags: .headingMarker) }
            content = (l0, q, textEnd)
            lines[l0].kind = .heading(h.level)
        } else {                                      // Setext (cmark's range can run over the line after the underline), or in a quote/list
            let ls = headingLines(ls)
            for l in ls { lines[l].kind = .heading(h.level) }
            if ls.count > 1 {
                let u = ls.upperBound
                lines[u].kind = .setextUnderline
                addSpan(lines[u].contentRange, .dim)
            }
            content = containerContent(of: ls)
        }
        inlineContent(of: h)
        let titleRange = NSRange(location: src.lineStarts[l0], length: src.lineContentEnds[l0] - src.lineStarts[l0])
        var titleSource = titleRange
        var id: String?, classes: [String] = [], attributeLength = 0
        if let c = content, c.end > c.start,
           let attributes = HeadingAttributes.parse(src.string(NSRange(location: c.start, length: c.end - c.start))) {
            // The block and the blanks before it are one marker that shows with the rest of the heading's syntax.
            let block = NSRange(location: c.end - attributes.strippedLength, length: attributes.strippedLength)
            addMarker(block, reveal: lineReveal(c.line))
            id = attributes.id
            classes = attributes.classes
            attributeLength = attributes.strippedLength
            if c.line == l0 { titleSource.length = block.location - titleSource.location }
        }
        let title = src.string(titleSource).replacingOccurrences(of: "^\\s*#{1,6}\\s*|\\s+#+\\s*$", with: "", options: .regularExpression)
        headings.append(HeadingInfo(level: h.level, title: title, range: titleRange, id: id, classes: classes, attributeLength: attributeLength))
        // Only top-level headings fold; one inside a quote or a list item neither folds nor ends the enclosing section.
        if ctx.quoteDepth == 0, ctx.listDepth == 0 { foldHeadings.append((h.level, headingLines(ls))) }
    }

    /// Where the text of an ATX heading's content (`q ..< end`) stops: before an optional closing sequence (` ###`, which is also
    /// returned, with the blanks before it, to be hidden) and the blanks before that.
    private func closingSequence(from q: Int, to end: Int) -> (textEnd: Int, closing: NSRange?) {
        var e = end
        while e > q && src.isSpaceOrTab(e - 1) { e -= 1 }
        var h0 = e
        while h0 > q && src.units[h0 - 1] == 35 { h0 -= 1 }
        guard h0 < e, h0 > q, src.isSpaceOrTab(h0 - 1) else { return (e, nil) }
        var s = h0 - 1
        while s > q && src.isSpaceOrTab(s - 1) { s -= 1 }
        return (s, NSRange(location: s, length: end - s))
    }

    private static let containerPrefix = try! NSRegularExpression(
        pattern: "^(?:[ \\t]*>[ \\t]?|[ \\t]*(?:[-*+]|[0-9]{1,9}[.)])[ \\t]+)*[ \\t]*")
    private static let atxOpening = try! NSRegularExpression(pattern: "#{1,6}(?:[ \\t]+|$)")
    private static let setextUnderline = try! NSRegularExpression(pattern: "^[ \\t]*(?:=+|-+)[ \\t]*$")

    /// The text of a heading that is not a top-level ATX heading (setext, or any heading inside a quote or list item): on which line it
    /// ends, where its text starts on that line and where it stops. Nil if the heading's lines cannot be read that way.
    private func containerContent(of ls: ClosedRange<Int>) -> (line: Int, start: Int, end: Int)? {
        func bodyStart(_ l: Int) -> Int {
            let line = src.string(lines[l].contentRange)
            let ns = NSString(string: line)
            let prefix = Self.containerPrefix.firstMatch(in: line, range: NSRange(location: 0, length: ns.length))?.range.length ?? 0
            return src.lineStarts[l] + prefix
        }
        let first = ls.lowerBound
        let start = bodyStart(first)
        let end = src.lineContentEnds[first]
        let rest = src.string(NSRange(location: start, length: end - start))
        if let m = Self.atxOpening.firstMatch(in: rest, options: .anchored, range: NSRange(location: 0, length: NSString(string: rest).length)) {
            let q = start + m.range.length
            return (first, q, closingSequence(from: q, to: end).textEnd)
        }
        // Setext: the text ends on the line above the underline.
        var last = first
        for l in ls.dropFirst() {
            let line = src.string(NSRange(location: bodyStart(l), length: src.lineContentEnds[l] - bodyStart(l)))
            if Self.setextUnderline.firstMatch(in: line, range: NSRange(location: 0, length: NSString(string: line).length)) != nil { break }
            last = l
        }
        let s = bodyStart(last)
        var e = src.lineContentEnds[last]
        while e > s && src.isSpaceOrTab(e - 1) { e -= 1 }
        return (last, s, e)
    }

    /// The lines a heading really occupies. For a setext heading directly followed by text, cmark's range runs over that next
    /// line as well, so its last line is taken to be the first line that is nothing but `=` or `-`.
    private func headingLines(_ ls: ClosedRange<Int>) -> ClosedRange<Int> {
        let first = firstNonSpace(line: ls.lowerBound)
        guard ls.count > 1, !(first < src.lineContentEnds[ls.lowerBound] && src.units[first] == 35) else { return ls }
        for l in (ls.lowerBound + 1)...ls.upperBound where isSetextUnderline(l) { return ls.lowerBound...l }
        return ls
    }

    private func isSetextUnderline(_ l: Int) -> Bool {
        var p = src.lineStarts[l]
        let end = src.lineContentEnds[l]
        var indent = 0
        while p < end, src.units[p] == 32, indent < 3 { p += 1; indent += 1 }
        guard p < end, src.units[p] == 61 || src.units[p] == 45 else { return false }
        let c = src.units[p]
        while p < end, src.units[p] == c { p += 1 }
        while p < end, src.isSpaceOrTab(p) { p += 1 }
        return p == end
    }

    private mutating func paragraph(_ p: Paragraph, _ ctx: Context) {
        // A paragraph without a position is text cmark-gfm split off above a table's header row that `TableTails.splitAboveHeaders`
        // could not give a position (the split would have changed the reading). cmark places its inline nodes from the first line of
        // the parsed text, not from the paragraph, so they would be styled somewhere else entirely: it is left plain.
        guard p.range != nil else { return }
        // A paragraph that is just `[TOC]`: the editor puts the table of contents there (the text stays what it is). Never in a table
        // cell or a footnote's body (`subMode`), which are not the document's top level.
        if !cellMode, !subMode, ctx.quoteDepth == 0, ctx.listDepth == 0, TOCPlaceholder.isPlaceholder(p, in: parsedSrc), let r = range(of: p) {
            let ls = lineSpan(r)
            if ls.count == 1 { tocBlocks.append(TOCBlock(line: ls.lowerBound, range: lines[ls.lowerBound].contentRange)) }
        }
        inlineContent(of: p)
        definitionList(p)
    }

    /// Records the paragraph as a definition list when `DefinitionListSyntax` says it is one: a role per line, and per definition a plain
    /// marker (the `:` and its whitespace) that reveals with its line. Lines and offsets are read from the parsed text and mapped back.
    private mutating func definitionList(_ p: Paragraph) {
        guard !cellMode, let found = DefinitionListSyntax.match(p, in: parsedSrc) else { return }
        func line(_ parsed: Int) -> Int { min(tails.map { $0.originalLine(ofParsed: parsed) } ?? parsed, src.lineCount - 1) }
        var info = DefinitionListInfo(terms: [], definitions: [], markers: [])
        for item in found.items {
            let lines = line(item.lines.lowerBound)...max(line(item.lines.lowerBound), line(item.lines.upperBound))
            for l in lines { self.lines[l].definition = item.isTerm ? .term : .definition }
            if item.isTerm {
                info.terms.append(lines)
            } else {
                info.definitions.append(lines)
                if let m = item.marker {
                    let start = original(m.location)
                    let r = NSRange(location: start, length: original(NSMaxRange(m)) - start)
                    info.markers.append(r)
                    addMarker(r, reveal: lineReveal(lines.lowerBound))
                }
            }
        }
        definitionLists.append(info)
    }

    private mutating func blockQuote(_ q: BlockQuote, _ ctx: Context) {
        if let r = range(of: q) {
            let ls = lineSpan(r)
            for l in ls {
                lines[l].quoteDepth = ctx.quoteDepth + 1
                if ctx.quoteDepth == 0 { quoteMarkers(line: l) }
            }
            addSpan(r, .quote)
            callout(q, lines: ls)
        }
        var inner = ctx; inner.quoteDepth += 1
        for c in q.children { walk(c, inner) }
    }

    /// Records the quote as a callout when `CalloutSyntax` says it is one (only top-level quotes can be). The `[!TYPE]` marker
    /// hides like the line's own `>` does: it reveals when the selection touches the marker line, and only then.
    private mutating func callout(_ q: BlockQuote, lines span: ClosedRange<Int>) {
        guard !subMode, let found = CalloutSyntax.match(q, in: parsedSrc) else { return }
        let m = original(found)
        guard span.contains(m.markerLine) else { return }
        let start = lines[span.lowerBound].range.location
        callouts.append(CalloutInfo(
            kind: m.kind, range: NSRange(location: start, length: lines[span.upperBound].contentEnd - start),
            firstLine: span.lowerBound, lastLine: span.upperBound, markerLine: m.markerLine,
            markerRange: m.markerRange, titleRange: m.titleRange))
        addMarker(m.markerRange, reveal: lineReveal(m.markerLine), flags: .calloutMarker)
        if let title = m.titleRange { addSpan(title, .calloutTitle) }
    }

    private mutating func quoteMarkers(line l: Int) {
        var p = src.lineStarts[l]
        let end = src.lineContentEnds[l]
        let reveal = lineReveal(l)
        while true {
            var q = p, spaces = 0
            while q < end && src.units[q] == 32 && spaces < 3 { q += 1; spaces += 1 }
            guard q < end, src.units[q] == 62 else { break }
            var e = q + 1
            if e < end && src.units[e] == 32 { e += 1 }
            addMarker(NSRange(location: q, length: e - q), reveal: reveal, flags: .quote)
            p = e
        }
    }

    private mutating func codeBlock(_ c: CodeBlock, _ ctx: Context) {
        guard let r = range(of: c) else { return }
        let ls = lineSpan(r)
        let l0 = ls.lowerBound, l1 = ls.upperBound
        let first = firstNonSpace(line: l0)
        let end0 = src.lineContentEnds[l0]
        var fenceChar: UInt16 = 0, fenceLen = 0
        if first < end0, src.units[first] == 96 || src.units[first] == 126 {
            fenceChar = src.units[first]
            var q = first
            while q < end0 && src.units[q] == fenceChar { q += 1 }
            fenceLen = q - first
        }
        let whole = NSRange(location: src.lineStarts[l0], length: src.lineContentEnds[l1] - src.lineStarts[l0])
        addSpan(whole, .codeBlock)
        recordCopyableText(c, range: whole, lines: l0...l1)
        // A CSV/TSV fence gets a card at any depth (V4). Before the fence check below, which reads a fence inside a quote (`> ```csv`) as an
        // indented block because its first non-space character is the `>`: cmark's info string is the one decider, as in the export.
        if !cellMode, let table = DataTableSyntax.table(for: c) {
            dataTables.append(DataTableBlock(range: whole, firstLine: l0, lastLine: l1, table: table))
        }
        guard fenceLen >= 3 else {                      // indented code block
            for l in ls { lines[l].kind = .codeBlock }
            return
        }
        let reveal = NSRange(location: src.lineStarts[l0], length: src.lineContentEnds[l1] - src.lineStarts[l0])
        lines[l0].kind = .fence
        addMarker(NSRange(location: first, length: end0 - first), reveal: reveal, flags: .fence)
        var closed = false
        if l1 > l0 {
            let cf = firstNonSpace(line: l1), ce = src.lineContentEnds[l1]
            var q = cf
            while q < ce && src.units[q] == fenceChar { q += 1 }
            var t = q
            while t < ce && src.isSpaceOrTab(t) { t += 1 }
            if q - cf >= fenceLen && t == ce && cf < ce {
                closed = true
                lines[l1].kind = .fence
                addMarker(NSRange(location: cf, length: ce - cf), reveal: reveal, flags: .fence)
            }
        }
        let innerEnd = closed ? l1 - 1 : l1
        if innerEnd >= l0 + 1 { for l in (l0 + 1)...innerEnd { lines[l].kind = .codeBlock } }

        let lang = (c.language ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "{" }).first.map(String.init) ?? ""
        if lang.lowercased() == "mermaid" {
            var codeLines: [String] = []
            if innerEnd >= l0 + 1 { for l in (l0 + 1)...innerEnd { codeLines.append(content(l)) } }
            mermaid.append(MermaidBlock(range: reveal, source: codeLines.joined(separator: "\n"),
                                        firstLine: l0, lastLine: closed ? l1 : l1))
        }
    }

    /// Records what the block's copy control puts on the clipboard: cmark's code (it already lacks the fence lines, the language
    /// tag and any quote or list prefix) with one final line break removed. Blocks with nothing left have no record. Also
    /// records the language word and, for a block that has one, where each code line sits (`CodePlacement`, highlighting).
    private mutating func recordCopyableText(_ c: CodeBlock, range: NSRange, lines span: ClosedRange<Int>) {
        guard !cellMode else { return }
        var text = unmasked(c.code)
        if text.last == "\n" || text.last == "\r\n" { text.removeLast() }
        // A footnote definition right under the block is blank in the parse, and cmark may have taken its lines into the code.
        if span.upperBound + 1 < isDefinitionLine.count, isDefinitionLine[span.upperBound + 1] {
            var kept = text.components(separatedBy: "\n")
            while kept.count > 1, kept.count > span.count || kept.last!.allSatisfy({ $0 == " " || $0 == "\t" }) { kept.removeLast() }
            text = kept.joined(separator: "\n")
        }
        guard !text.isEmpty else { return }
        let language = CodeLanguage.firstWord(of: c.language ?? "")
        let placed = language.isEmpty ? nil : CodePlacement.lineStarts(text: text, firstLine: span.lowerBound, lastLine: span.upperBound, in: src)
        codeBlocks.append(CodeBlockInfo(range: range, firstLine: span.lowerBound, lastLine: span.upperBound, text: text,
                                        language: language, lineStarts: placed))
    }

    private mutating func thematicBreak(_ node: Markup) {
        guard let r = range(of: node) else { return }
        let l = lineSpan(r).lowerBound
        lines[l].kind = .hr
        let first = firstNonSpace(line: l)
        addSpan(lines[l].contentRange, .hr)
        addMarker(NSRange(location: first, length: src.lineContentEnds[l] - first), reveal: lineReveal(l), flags: .hr)
    }

    private mutating func htmlBlock(_ node: Markup, _ ctx: Context) {
        guard let r = range(of: node) else { return }
        let ls = lineSpan(r)
        for l in ls { lines[l].kind = .html }
        addSpan(NSRange(location: src.lineStarts[ls.lowerBound], length: NSMaxRange(r) - src.lineStarts[ls.lowerBound]), .html)
        // Top-level blocks that draw something are also rendered as a card (nested ones keep showing their source, like tables).
        guard !cellMode, !subMode, ctx.quoteDepth == 0, ctx.listDepth == 0 else { return }
        let whole = NSRange(location: src.lineStarts[ls.lowerBound], length: src.lineContentEnds[ls.upperBound] - src.lineStarts[ls.lowerBound])
        let source = src.string(whole)
        guard HTMLSupport.isRenderable(source) else { return }
        htmlBlocks.append(RawHTMLBlock(range: whole, source: source, firstLine: ls.lowerBound, lastLine: ls.upperBound))
    }

    private mutating func listItem(_ li: ListItem, _ ctx: Context) {
        guard let r = range(of: li) else { for c in li.children { walk(c, ctx) }; return }
        let ls = lineSpan(r)
        let l0 = ls.lowerBound
        // The header of a fold is the item's first paragraph (every line it wraps over); the rest of the item hides.
        var headerLast = l0
        if let first = li.child(at: 0) as? Paragraph, let pr = range(of: first) { headerLast = min(max(l0, lineSpan(pr).upperBound), ls.upperBound) }
        if ls.upperBound > headerLast { foldItems.append((l0...headerLast, ls.upperBound)) }
        let start = src.lineStarts[l0], end = src.lineContentEnds[l0]
        var p = start
        while p < end && src.isSpaceOrTab(p) { p += 1 }
        let tokenStart = p
        if p < end, [42, 43, 45].contains(src.units[p]) {
            p += 1
        } else {
            var q = p
            while q < end && src.units[q] >= 48 && src.units[q] <= 57 && q - p < 9 { q += 1 }
            if q > p, q < end, src.units[q] == 46 || src.units[q] == 41 { p = q + 1 }
        }
        if p > tokenStart {
            let isBullet = p - tokenStart == 1 && [42, 43, 45].contains(src.units[tokenStart])
            addSpan(NSRange(location: tokenStart, length: p - tokenStart), isBullet ? [.listMarker, .bullet] : .listMarker)
            var q = p
            while q < end && src.isSpaceOrTab(q) { q += 1 }
            if q - p > 4 { q = p + 1 }
            var prefix = q - start
            if li.checkbox != nil, q + 2 < end, src.units[q] == 91, src.units[q + 2] == 93 {
                let checked = li.checkbox == .checked
                let box = NSRange(location: q, length: 3)
                addSpan(box, .task)
                var after = q + 3
                while after < end && src.isSpaceOrTab(after) { after += 1 }
                prefix = after - start
                // A bulleted task is drawn as a checkbox: its whole `- [ ] ` prefix hides as one marker, and shows its source
                // only while the caret is *inside* it (so a caret at the start of the item's text, where you type, never reveals it).
                var taskPrefix: NSRange?
                if isBullet {
                    let whole = NSRange(location: tokenStart, length: after - tokenStart)
                    taskPrefix = whole
                    addMarker(whole, reveal: NSRange(location: whole.location + 1, length: max(0, whole.length - 2)), flags: .taskPrefix)
                }
                taskBoxes.append(TaskBox(range: box, checked: checked, prefix: taskPrefix))
                if checked { addSpan(NSRange(location: after, length: end - after), .taskDone) }
            }
            for l in ls {
                lines[l].listDepth = ctx.listDepth
                if l == l0 {
                    lines[l].listPrefixLength = prefix
                    lines[l].isListStart = true
                } else {
                    var w = src.lineStarts[l]
                    while w < src.lineContentEnds[l] && src.isSpaceOrTab(w) { w += 1 }
                    lines[l].listPrefixLength = min(w - src.lineStarts[l], prefix)
                    lines[l].isListStart = false
                }
            }
        }
        for c in li.children { walk(c, ctx) }
    }

    private mutating func table(_ t: Table, _ ctx: Context) {
        guard let r = range(of: t) else { return }
        let ls = lineSpan(r)
        guard ls.count >= 2 else { return }
        for l in ls {
            lines[l].kind = l == ls.lowerBound ? .tableHeader : (l == ls.lowerBound + 1 ? .tableDelimiter : .tableRow)
            var f: StyleFlags = [.table]
            if l == ls.lowerBound { f.insert(.tableHeader) }
            if l == ls.lowerBound + 1 { f.insert(.tableDelimiter) }
            addSpan(lines[l].contentRange, f)
            var i = src.lineStarts[l]
            let e = src.lineContentEnds[l]
            while i < e {
                if src.units[i] == 124, i == src.lineStarts[l] || src.units[i - 1] != 92 {
                    addSpan(NSRange(location: i, length: 1), .dim)
                }
                i += 1
            }
        }
        var block = TableBlock(range: NSRange(location: src.lineStarts[ls.lowerBound],
                                              length: src.lineContentEnds[ls.upperBound] - src.lineStarts[ls.lowerBound]),
                               firstLine: ls.lowerBound, lastLine: ls.upperBound)
        // Top-level tables are edited as a grid; the model must agree with what cmark parsed, otherwise fall back to source.
        if !cellMode, !subMode, ctx.quoteDepth == 0, ctx.listDepth == 0,
           let parsed = TableModel.parse(lines: ls.map { content($0) }),
           parsed.model.columnCount == t.head.childCount, parsed.model.rowCount == 1 + t.body.childCount {
            block.model = parsed.model
            block.cellRanges = parsed.cellRanges.enumerated().map { (r, row) in
                let start = src.lineStarts[ls.lowerBound + (r == 0 ? 0 : r + 1)]
                return row.map { NSRange(location: start + $0.lowerBound, length: $0.count) }
            }
        }
        tables.append(block)
        // Inline formatting inside cells. In the source view markers stay visible: hiding them would shift the
        // monospaced columns. (Cells of the grid are analysed on their own and do hide them.)
        let firstMarker = markers.count
        for cell in t.head.children { cellContent(cell) }
        for row in t.body.children { for cell in row.children { cellContent(cell) } }
        guard !cellMode else { return }
        let always = NSRange(location: 0, length: subMode || windowMode ? Self.alwaysLength : src.length)
        for i in firstMarker..<markers.count { markers[i].reveal = always }
    }

    /// A table cell's inline content. cmark-gfm unescapes `\|` in a cell and reports the ranges of the nodes inside it as if each `\|`
    /// were one character (the cell's own start is right), so while such a cell is walked text ranges are mapped back (`escapedCell`).
    private mutating func cellContent(_ cell: Markup) {
        if let r = range(of: cell), r.length > 1, (r.location..<(NSMaxRange(r) - 1)).contains(where: { src.units[$0] == 92 && src.units[$0 + 1] == 124 }) {
            escapedCell = r
        }
        inlineContent(of: cell)
        escapedCell = nil
    }

    /// A range cmark reported inside `escapedCell`, in the document: each `\|` counts as one reported character.
    private func unescaped(_ r: NSRange, in cell: NSRange) -> NSRange {
        func offset(_ p: Int) -> Int {
            var q = cell.location, left = p - cell.location
            while left > 0, q < NSMaxRange(cell) {
                q += (src.units[q] == 92 && q + 1 < NSMaxRange(cell) && src.units[q + 1] == 124) ? 2 : 1
                left -= 1
            }
            return q
        }
        let a = offset(r.location)
        return NSRange(location: a, length: max(0, offset(NSMaxRange(r)) - a))
    }

    // MARK: Inline

    private mutating func inlineContent(of container: Markup) {
        var protected: [NSRange] = []
        let firstLink = links.count
        inline(container, &protected, parent: nil)
        guard let cr = range(of: container), cr.length > 0 else { return }
        extensions(in: cr, protected: protected, firstLink: firstLink)
        // Superscripts come from the one recogniser the export uses too, run on the tree and the text cmark parsed.
        for run in SupSubSyntax.superscripts(in: container, positions: positions) {
            let r = original(run.range), open = original(run.open), close = original(run.close)
            addSpan(r, .sup)
            addMarker(open, reveal: r)
            addMarker(close, reveal: r)
        }
    }

    /// A delimited parent (emphasis/strong/strike): cmark reports wrong ranges when nested nodes share a delimiter
    /// run (`***x***`), so children that share an edge are shifted inward by the parent's delimiter width.
    private struct Parent {
        var reported: NSRange
        var effective: NSRange
        var open: Int
    }

    private func effective(_ r: NSRange, in parent: Parent?) -> NSRange {
        guard let p = parent, p.open > 0 else { return r }
        var s = r.location, e = NSMaxRange(r)
        if r.location == p.reported.location { s = p.effective.location + p.open }
        if NSMaxRange(r) == NSMaxRange(p.reported) { e = NSMaxRange(p.effective) - p.open }
        return NSRange(location: s, length: max(0, e - s))
    }

    private mutating func inline(_ node: Markup, _ protected: inout [NSRange], parent: Parent?) {
        // Inline HTML tags that are open at this level, waiting for their closing tag (see `htmlTag`).
        var openTags: [(tag: HTMLSupport.Tag, range: NSRange)] = []
        for child in node.children {
            let reported = range(of: child)
            switch child {
            case is Emphasis, is Strong, is Strikethrough:
                guard let reported else { inline(child, &protected, parent: nil); continue }
                let eff = effective(reported, in: parent)
                var open = child is Strong ? 2 : 1
                var flags: StyleFlags = child is Strong ? .bold : .italic
                // A subscript is drawn where the recogniser found it (`InlinePositions`), every other run where cmark says.
                var drawn = eff
                if child is Strikethrough {
                    flags = .strike
                    open = 0
                    while eff.location + open < NSMaxRange(eff), src.units[eff.location + open] == 126, open < 2 { open += 1 }
                    open = max(1, open)
                    if let s = child as? Strikethrough, SupSubSyntax.isSubscript(s, positions: positions) {
                        flags = .sub
                        open = 1
                        if let r = positions.range(of: s) { drawn = original(r) }
                    }
                }
                delimited(drawn, openLen: open, flags: flags, reveal: drawn)
                inline(child, &protected, parent: Parent(reported: reported, effective: eff, open: open))
            case is InlineCode:
                if let r = reported {
                    var n = 0
                    while r.location + n < NSMaxRange(r), src.units[r.location + n] == 96 { n += 1 }
                    delimited(r, openLen: max(1, n), flags: .code, reveal: r)
                    protected.append(r)
                }
            case let l as Link:
                if let r = reported { link(l, r, &protected) } else { inline(child, &protected, parent: nil) }
            case let i as Image:
                if let r = reported {
                    let (head, tail) = linkDelimiters(child, r)
                    addSpan(r, .image)
                    addMarker(head, reveal: r, flags: .image)
                    addMarker(tail, reveal: r, flags: .image)
                    images.append(ImageSpan(range: r, alt: unmasked(i.plainText), source: unmasked(i.source ?? "")))
                    protected.append(tail)
                }
                linkDepth += 1
                inline(child, &protected, parent: nil)
                linkDepth -= 1
            case is InlineHTML:
                if let r = reported { htmlTag(r, &openTags); protected.append(r) }
            case is Text:
                if linkDepth == 0, var r = reported {
                    if let cell = escapedCell { r = unescaped(r, in: cell) }
                    guard r.length >= 4 else { break }
                    // cmark merges a paragraph's adjacent text into one node, escapes included, so `[^1]` is read from the node's source.
                    foundReferences += Footnotes.referenceTokens(in: maskedUnits[r.location..<NSMaxRange(r)], base: r.location)
                        .map { Footnotes.FoundReference(range: $0.range, labelRange: $0.labelRange, key: $0.key) }
                }
            default:
                inline(child, &protected, parent: nil)
            }
        }
        for open in openTags { addSpan(open.range, .html) }          // never closed: stays visible source
    }

    /// What an inline HTML tag pair means for the editor, for the tags that have a Markdown-style equivalent.
    private static func flags(forTag tag: HTMLSupport.Tag) -> StyleFlags? {
        switch tag.name {
        case "b", "strong": return .bold
        case "i", "em": return .italic
        case "s", "del", "strike": return .strike
        case "u", "ins": return .underline
        case "mark": return .highlight
        case "code", "kbd", "samp": return .code
        case "sub": return .sub
        case "sup": return .sup
        case "a": return (tag.attributes["href"] ?? "").isEmpty ? nil : .link
        default: return nil
        }
    }

    /// One `InlineHTML` node, which is a single tag. An opening tag of a supported element waits in `openTags` for the closing
    /// tag at the same level; the pair then styles the text between them and hides like `**` does — both tags are markers that
    /// show while the caret is anywhere in the pair. Everything else (other elements, `<br>`, strays, never-closed tags)
    /// stays visible source in the dim HTML style.
    private mutating func htmlTag(_ r: NSRange, _ openTags: inout [(tag: HTMLSupport.Tag, range: NSRange)]) {
        guard let tag = HTMLSupport.parseTag(src.string(r)), !tag.isSelfClosing, Self.flags(forTag: tag) != nil || tag.isClosing else {
            addSpan(r, .html)
            return
        }
        if !tag.isClosing {
            openTags.append((tag, r))
            return
        }
        guard let i = openTags.lastIndex(where: { $0.tag.name == tag.name }) else {
            addSpan(r, .html)
            return
        }
        let open = openTags[i]
        for later in openTags[(i + 1)...] { addSpan(later.range, .html) }       // opened inside the pair, never closed
        openTags.removeSubrange(i...)
        let whole = NSRange(location: open.range.location, length: NSMaxRange(r) - open.range.location)
        let content = NSRange(location: NSMaxRange(open.range), length: r.location - NSMaxRange(open.range))
        guard let flags = Self.flags(forTag: open.tag) else { return }
        addSpan(content, flags)
        addMarker(open.range, reveal: whole)
        addMarker(r, reveal: whole)
        if flags == .link, content.length > 0, let href = open.tag.attributes["href"] {
            links.append(LinkSpan(range: whole, textRange: content, destination: href))
        }
    }

    private mutating func delimited(_ r: NSRange, openLen: Int, flags: StyleFlags, reveal: NSRange) {
        guard r.length >= openLen * 2 else { return }
        addSpan(r, flags)
        // Closing delimiter can be shorter than the opening one for odd `***a***` nesting; use the symmetric length.
        addMarker(NSRange(location: r.location, length: openLen), reveal: reveal)
        addMarker(NSRange(location: NSMaxRange(r) - openLen, length: openLen), reveal: reveal)
    }

    /// Opening `[`/`![` and closing `](dest)` of a link or image, derived from its children.
    private func linkDelimiters(_ node: Markup, _ r: NSRange) -> (NSRange, NSRange) {
        var firstStart = r.location, lastEnd = NSMaxRange(r)
        let kids = Array(node.children)
        if let f = kids.first, let fr = range(of: f), let l = kids.last, let lr = range(of: l) {
            firstStart = fr.location; lastEnd = NSMaxRange(lr)
        } else {
            // Empty text: `[]( … )` — opening bracket is 1 (or 2 for images) chars.
            firstStart = r.location + (node is Image ? 2 : 1); lastEnd = firstStart
        }
        firstStart = max(r.location, min(firstStart, NSMaxRange(r)))
        lastEnd = max(firstStart, min(lastEnd, NSMaxRange(r)))
        return (NSRange(location: r.location, length: firstStart - r.location),
                NSRange(location: lastEnd, length: NSMaxRange(r) - lastEnd))
    }

    private mutating func link(_ l: Link, _ r: NSRange, _ protected: inout [NSRange]) {
        let (head, tail) = linkDelimiters(l, r)
        let textRange = NSRange(location: NSMaxRange(head), length: max(0, tail.location - NSMaxRange(head)))
        addSpan(textRange.length > 0 ? textRange : r, .link)
        if head.length > 0 || tail.length > 0 {
            addMarker(head, reveal: r, flags: .link)
            addMarker(tail, reveal: r, flags: .link)
            protected.append(tail)
        }
        links.append(LinkSpan(range: r, textRange: textRange.length > 0 ? textRange : r, destination: unmasked(l.destination ?? "")))
        linkDepth += 1
        inline(l, &protected, parent: nil)
        linkDepth -= 1
    }

    // MARK: Extensions (highlight, bare URLs)


    /// The formulas that overlap `r` (math is found by `MathSyntax`, before the walk).
    private func formulas(overlapping r: NSRange) -> ArraySlice<MathInfo> {
        var lo = 0, hi = math.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if NSMaxRange(math[mid].range) <= r.location { lo = mid + 1 } else { hi = mid }
        }
        var end = lo
        while end < math.count, math[end].range.location < NSMaxRange(r) { end += 1 }
        return math[lo..<end]
    }

    /// True when a link's source is a CommonMark autolink: `<scheme:…>` or `<name@host>`, with no whitespace inside. An `<a href="…">`
    /// pair (which also starts with `<`) has a space and is not one.
    static func isAutolinkSource(_ text: String) -> Bool {
        guard text.hasPrefix("<"), text.hasSuffix(">"), text.count > 2 else { return false }
        let inner = text.dropFirst().dropLast()
        guard !inner.contains(where: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" || $0 == "<" || $0 == ">" }) else { return false }
        return inner.contains("@") || inner.contains(":")
    }

    /// `firstLink`: the first entry of `links` recorded for this container (its autolinks are among the ones after it).
    private mutating func extensions(in container: NSRange, protected given: [NSRange], firstLink: Int) {
        // Nothing inside a formula is highlight, a footnote, a bare URL or an emoji, and a bare URL that runs into one is not linked.
        let formulaRanges = formulas(overlapping: container).map(\.range)
        let protected = given + formulaRanges
        var units = Array(src.units[container.location..<NSMaxRange(container)])
        for p in protected {
            let a = max(container.location, p.location), b = min(NSMaxRange(container), NSMaxRange(p))
            if b > a { for i in a..<b { units[i - container.location] = 1 } }
        }
        let s = String(decoding: units, as: UTF16.self)
        let whole = NSRange(location: 0, length: s.utf16.count)
        func shift(_ r: NSRange) -> NSRange { NSRange(location: r.location + container.location, length: r.length) }

        for m in InlineExtensions.highlight.matches(in: s, range: whole) {
            let r = shift(m.range)
            addSpan(r, .highlight)
            addMarker(NSRange(location: r.location, length: 2), reveal: r)
            addMarker(NSRange(location: NSMaxRange(r) - 2, length: 2), reveal: r)
        }
        var bareURLs: [NSRange] = []
        for m in InlineExtensions.bareURL.matches(in: s, range: whole) {
            let r = shift(m.range)
            bareURLs.append(r)
            let overlapsLink = links.contains { NSIntersectionRange($0.range, r).length > 0 }
            let inProtected = protected.contains { NSIntersectionRange($0, r).length > 0 }
            guard !overlapsLink, !inProtected else { continue }
            let text = src.string(r)
            addSpan(r, .link)
            links.append(LinkSpan(range: r, textRange: r, destination: InlineExtensions.destination(forBareURL: text)))
        }
        // `:shortcode:` emoji (E1, E2), on the same buffer (code, link destinations and inline HTML are already masked), but never in a
        // bare URL, an autolink (`<https://…>` is a `Link` whose text is the URL) or a formula (`$a :x: b$`, `$$…$$`: TeX, not prose; `MathSyntax`'s, masked above, and refused again here). A link
        // written as `<a href>…</a>` is not one: its text counts as text (E1).
        let hits = Emoji.shortcodes(in: units)
        guard !hits.isEmpty else { return }
        let autolinks = links[firstLink...].filter { $0.range.length > 0 && Self.isAutolinkSource(src.string($0.range)) }.map(\.range)
        for hit in hits {
            let r = shift(hit.range)
            guard !bareURLs.contains(where: { NSIntersectionRange($0, r).length > 0 }),
                  !autolinks.contains(where: { NSIntersectionRange($0, r).length > 0 }),
                  !formulaRanges.contains(where: { NSIntersectionRange($0, r).length > 0 }) else { continue }
            emoji.append(EmojiSpan(range: r, emoji: hit.emoji))
            addMarker(r, reveal: r)
        }
    }
}

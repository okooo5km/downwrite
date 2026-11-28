import Foundation
import Markdown

/// Writes the body of the page from a swift-markdown tree (the library's own `HTMLFormatter` is not used: it writes text, code and `href`
/// unescaped and passes raw HTML through).
///
/// Everything the document says is escaped here. Raw HTML from the document is passed through untouched, to be locked down by
/// ``HTMLSanitizer`` afterwards, together with the markup written here. After each block the renderer writes a block boundary (see
/// ``HTMLSanitizer/blockBoundary``) so that a broken tag in one block cannot swallow the next. A diagram is a slot, `U+E000 D<n> U+E001`;
/// the document cannot forge one because every use of these three characters in its text is written as a numeric reference. A formula
/// (`MathExport`'s slot in the parsed text) becomes `U+E000 M<n> U+E001`, its text as typed, then `U+E000 / U+E001`.
/// The footnote references one export may write: each sentinel `N-k` the table expects, once (`Footnotes.exportText`). The document's body
/// and every note's body share one, so a reference can be written only once in the whole page.
final class FootnoteLedger {
    private var expected: [String: Int] = [:]

    init(_ table: FootnoteTable) {
        for r in table.references where r.occurrence > 0 { expected["\(r.number)-\(r.occurrence)", default: 0] += 1 }
    }

    /// Takes `token` if it is still expected.
    func take(_ token: String) -> Bool {
        guard let n = expected[token], n > 0 else { return false }
        expected[token] = n - 1
        return true
    }
}

final class DocumentRenderer {
    private(set) var html = ""
    private(set) var diagrams: [String] = []
    private let headingIDs: [String?]
    /// What each heading's attribute block (`{#id .class}`) means for the page, by heading order: the classes to write and how many
    /// UTF-16 units to cut off the end of its text. Shorter than the headings (or empty) for a document without any.
    private let headingAttributes: [ExportHeadingAttributes]
    /// The exact text the tree was parsed from, which `CalloutSyntax` reads where cmark's tree cannot say (the marker's characters).
    private let source: SourceText
    /// The formulas whose slots the parsed text holds, in slot order.
    private let math: [MathSlot]
    /// Where the sub/superscript recogniser's inline nodes are in `source`, measured once per block (`InlinePositions`).
    private let positions: InlinePositions
    private var nextHeading = 0
    /// Whether a top-level quote may be a callout and a CSV/TSV fence a table: not in a footnote's body, where the editor shows neither.
    private let allowsCallouts: Bool
    /// The number of the first diagram slot this renderer writes (a note's renderer continues the body's numbering).
    private let firstDiagram: Int
    /// Which reference sentinels may become references; nil writes none.
    private let ledger: FootnoteLedger?
    /// The sentinels the text node being written holds *literally* in the parsed text, as opposed to ones a character reference
    /// (`&#xE003;`) decoded to: only those can be references.
    private var literalSentinels: [String: Int] = [:]
    /// The literal sentinels of a callout's marker node, for the title text made from it (a new node, with no range).
    private var calloutTitleSentinels: [String: Int] = [:]

    static let boundary = "\u{E002}"
    static func slot(_ number: Int) -> String { "\u{E000}D\(number)\u{E001}" }

    /// One heading's attribute block as the page needs it.
    struct ExportHeadingAttributes {
        var classes: [String] = []
        var strip = 0
    }

    /// The lines of `source` (0-based) that `TableTails` inserted to split text off above a table's header row: no separation.
    private let splitLines: Set<Int>
    /// The contents list a `[TOC]` placeholder is replaced by (empty when the document has no headings).
    private let tocHTML: String
    /// Whether a `[TOC]` paragraph is a placeholder: not in a footnote's body, which is not the document's top level.
    private let allowsTOC: Bool

    init(headingIDs: [String?], headingAttributes: [ExportHeadingAttributes] = [], tocRows: [TOCRow] = [], source: SourceText,
         allowsCallouts: Bool = true, allowsTOC: Bool = true, firstDiagram: Int = 1, ledger: FootnoteLedger? = nil,
         math: [MathSlot] = [], splitLines: [Int] = []) {
        self.splitLines = Set(splitLines)
        self.allowsTOC = allowsTOC
        self.headingIDs = headingIDs
        self.tocHTML = TOCHTML.list(rows: tocRows, anchors: headingIDs)
        self.headingAttributes = headingAttributes
        self.source = source
        self.positions = InlinePositions(source)
        self.allowsCallouts = allowsCallouts
        self.firstDiagram = firstDiagram
        self.ledger = ledger
        self.math = math
    }
    /// The sentinels written literally in `node`'s source.
    private func sentinels(inSourceOf node: Markup) -> [String: Int] {
        guard let r = node.range else { return [:] }
        let a = source.offset(line: r.lowerBound.line, column: r.lowerBound.column)
        let b = source.offset(line: r.upperBound.line, column: r.upperBound.column)
        guard b > a else { return [:] }
        let text = source.string(NSRange(location: a, length: b - a))
        guard text.unicodeScalars.contains(Footnotes.sentinelOpen) else { return [:] }
        var out: [String: Int] = [:]
        let ns = NSString(string: text)
        for m in Self.referenceSentinel.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out[ns.substring(with: m.range(at: 1)) + "-" + ns.substring(with: m.range(at: 2)), default: 0] += 1
        }
        return out
    }

    /// The renderer's own slot for formula `n` (1-based). The typed text inside is what the body shows before `assemble` fills it.
    private func mathSlot(_ n: Int) -> String {
        "\u{E000}M\(n)\u{E001}" + Self.escapeText(math[n - 1].typed) + "\u{E000}/\u{E001}"
    }

    /// The formula number of a display block: a level-1 heading whose only text is a block slot (`MathExport.slotted`).
    private func mathBlock(_ node: Markup) -> Int? {
        guard let h = node as? Heading, h.level == 1, h.childCount == 1, let t = h.child(at: 0) as? Text,
              let n = MathExport.blockSlot(t.string), n >= 1, n <= math.count, math[n - 1].block else { return nil }
        return n
    }

    /// A heading the document wrote (not a display block's pseudo-heading).
    private func isHeading(_ node: Markup) -> Bool { node is Heading && mathBlock(node) == nil }

    func render(_ document: Document) { blocks(of: document) }

    // MARK: Footnotes

    /// The notes section (footnotes spec R14), after everything else: one `<li id="fn-N">` per numbered note in number order, its body
    /// rendered from its Markdown like the rest of the document (no heading ids, no callouts), and one back-link per reference at the
    /// end of its last paragraph, or in a paragraph of its own when it does not end with one.
    func renderNotes(_ table: FootnoteTable, emoji: [EmojiSpan] = [], markdown: ((FootnoteNote) -> String)? = nil) {
        guard !table.notes.isEmpty else { return }
        html += "<section class=\"footnotes\" data-footnotes>\n<ol>\n"
        endBlock()
        for note in table.notes {
            let n = note.number
            html += "<li id=\"fn-\(n)\">\n"
            endBlock()
            let text = markdown?(note) ?? Footnotes.exportMarkdown(of: note, table: table, emoji: emoji)
            let parsed = TableTails.parse(text, options: [.disableSmartOpts])
            let inner = DocumentRenderer(headingIDs: [], source: SourceText(parsed.text), allowsCallouts: false, allowsTOC: false,
                                         firstDiagram: firstDiagram + diagrams.count, ledger: ledger, math: math, splitLines: parsed.split)
            let backlinks = (1...max(1, note.references.count)).map { i in
                i == 1
                    ? "<a href=\"#fnref-\(n)\" class=\"footnote-backref\" aria-label=\"Back to reference \(n)\">↩</a>"
                    : "<a href=\"#fnref-\(n)-\(i)\" class=\"footnote-backref\" aria-label=\"Back to reference \(n)-\(i)\">↩<sup>\(i)</sup></a>"
            }.joined(separator: " ")
            inner.note(parsed.document, backlinks: backlinks)
            html += inner.html
            diagrams += inner.diagrams
            html += "</li>\n"
            endBlock()
        }
        html += "</ol>\n</section>\n"
        endBlock()
    }

    private func note(_ document: Document, backlinks: String) {
        let kids = Array(document.children)
        // A last paragraph that is a definition list is a `<dl>` here too (as in the editor), so its back-links get a paragraph of their own.
        if let last = kids.last as? Paragraph, DefinitionListSyntax.match(last, in: source) == nil {
            blocks(Array(kids.dropLast()))
            html += "<p>" + inlines(of: last) + " " + backlinks + "</p>\n"
        } else {
            blocks(kids)
            html += "<p>" + backlinks + "</p>\n"
        }
        endBlock()
    }

    // MARK: Escaping

    /// U+E000 to U+E002 are the slot and block markers; U+E003 and U+E004 enclose a footnote reference (`[` U+E003 `N-k` U+E004 `]`,
    /// `Footnotes.exportText`) and a formula slot (`$` U+E003 `n` U+E004 `$` or a heading `# ` U+E003 `n` U+E004, `MathExport`): the
    /// two shapes never overlap, and the document's own U+E003/U+E004 are U+FFFD in the text the export parses.
    private static func isSentinel(_ c: Unicode.Scalar) -> Bool { c.value >= 0xE000 && c.value <= 0xE004 }

    private static func escape(_ s: String, quotes: Bool) -> String {
        var needs = false
        for c in s.unicodeScalars where c == "&" || c == "<" || c == ">" || (quotes && c == "\"") || isSentinel(c) { needs = true; break }
        guard needs else { return s }
        var out = ""
        out.reserveCapacity(s.utf8.count + 16)
        for c in s.unicodeScalars {
            switch c {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"" where quotes: out += "&quot;"
            default:
                if isSentinel(c) { out += "&#x" + String(c.value, radix: 16, uppercase: true) + ";" } else { out.unicodeScalars.append(c) }
            }
        }
        return out
    }

    static func escapeText(_ s: String) -> String { escape(s, quotes: false) }
    static func escapeAttribute(_ s: String) -> String { escape(s, quotes: true) }

    /// Raw HTML from the document, with the three sentinel characters made harmless.
    private static func raw(_ s: String) -> String {
        guard s.unicodeScalars.contains(where: isSentinel) else { return s }
        return String(String.UnicodeScalarView(s.unicodeScalars.map { isSentinel($0) ? "\u{FFFD}" : $0 }))
    }

    private func endBlock() { html += Self.boundary }

    // MARK: Blocks

    /// The children of a document, quote or list item. A run of headings is kept together with the block after it (R19), unless that
    /// block is raw HTML, which may open a tag that closes several blocks later.
    private func blocks(of parent: Markup) { blocks(Array(parent.children)) }

    /// One block, or a run of sibling paragraphs that are definition lists (D4: one `<dl>`, kept with a heading before it as a whole).
    private enum Unit {
        case node(Markup)
        case definitions([(Paragraph, DefinitionListMatch)])
    }

    private func units(_ kids: [Markup]) -> [Unit] {
        var out: [Unit] = []
        var group: [(Paragraph, DefinitionListMatch)] = []
        for kid in kids {
            if let p = kid as? Paragraph, let m = DefinitionListSyntax.match(p, in: source) { group.append((p, m)); continue }
            if !group.isEmpty { out.append(.definitions(group)); group = [] }
            out.append(.node(kid))
        }
        if !group.isEmpty { out.append(.definitions(group)) }
        return out
    }

    private func unit(_ u: Unit) {
        switch u {
        case .node(let n): block(n)
        case .definitions(let group): definitionList(group)
        }
    }

    private func blocks(_ kids: [Markup]) {
        let us = units(kids)
        // (A display formula's pseudo-heading is no heading: `isHeading(_:)`.)
        func isHeadingUnit(_ u: Unit) -> Bool { if case .node(let n) = u { return isHeading(n) }; return false }
        func mayJoin(_ u: Unit) -> Bool { if case .node(let n) = u { return Self.mayJoinAHeading(n) }; return true }
        var i = 0
        while i < us.count {
            guard isHeadingUnit(us[i]) else { unit(us[i]); i += 1; continue }
            var j = i
            while j < us.count, isHeadingUnit(us[j]) { j += 1 }
            let end = (j < us.count && mayJoin(us[j])) ? j + 1 : j
            let wrap = end - i > 1
            if wrap { html += "<div class=\"keep\">\n" }
            for k in i..<end { unit(us[k]) }
            if wrap { html += "</div>\n"; endBlock() }
            i = end
        }
    }

    /// A `<dl>` from definition-list paragraphs (decided by `DefinitionListSyntax`, the editor's own rule): a `<dt>` per term and a `<dd>`
    /// per definition, with the inline content a paragraph would get; a definition's first text loses its `:` and the whitespace after it.
    private func definitionList(_ group: [(Paragraph, DefinitionListMatch)]) {
        html += "<dl>\n"
        for (paragraph, match) in group {
            let kids = Array(paragraph.inlineChildren)
            for item in match.items {
                var part = Array(kids[item.children])
                var lead = 0
                // The marker text node stays (cut at the front when written), so its place in the source is still known: superscripts,
                // subscripts and footnote references in it are read from the paragraph as anywhere else (as a callout's title is).
                if !item.isTerm, let marker = part.first as? Text {
                    let rest = marker.string.dropFirst().drop(while: { $0 == " " || $0 == "\t" })
                    if rest.isEmpty { part.removeFirst() } else { lead = marker.string.utf16.count - rest.utf16.count }
                }
                let tag = item.isTerm ? "dt" : "dd"
                html += "<\(tag)>" + inlines(of: Paragraph(part), dropLeading: lead, runsOf: paragraph,
                                             caretBase: Self.carets(in: Array(kids[..<item.children.lowerBound]))) + "</\(tag)>\n"
                endBlock()
            }
        }
        html += "</dl>\n"
        endBlock()
    }

    /// Whether a block can be wrapped together with the heading before it: anything but raw HTML that is not self-contained (a `<details>`
    /// that closes three blocks later would be closed early by the wrapper).
    private static func mayJoinAHeading(_ node: Markup) -> Bool {
        guard let html = node as? HTMLBlock else { return true }
        return isBalanced(html.rawHTML)
    }

    /// Every tag the HTML opens it also closes, in order. `script` and `style` count as closed (the tokeniser skips their content).
    static func isBalanced(_ html: String) -> Bool {
        let voids: Set<String> = ["area", "base", "br", "col", "embed", "hr", "img", "input", "link", "meta", "param", "source", "track", "wbr", "script", "style"]
        var open: [String] = []
        var matched = true
        HTMLTokenizer(html).run { token in
            switch token {
            case .start(let tag):
                let name = tag.name.lowercased()
                if !tag.selfClosing && !voids.contains(name) { open.append(name) }
            case .end(let name):
                if open.last == name.lowercased() { open.removeLast() } else if !voids.contains(name.lowercased()) { matched = false }
            case .text: break
            }
        }
        return matched && open.isEmpty
    }

    private func block(_ node: Markup) {
        if let n = mathBlock(node) {
            html += mathSlot(n) + "\n"
            endBlock()
            return
        }
        switch node {
        case let h as Heading:
            let id = nextHeading < headingIDs.count ? headingIDs[nextHeading] : nil
            let attributes = nextHeading < headingAttributes.count ? headingAttributes[nextHeading] : ExportHeadingAttributes()
            nextHeading += 1
            let classes = attributes.classes.isEmpty ? "" : " class=\"\(Self.escapeAttribute(attributes.classes.joined(separator: " ")))\""
            html += "<h\(h.level)" + (id.map { " id=\"\(Self.escapeAttribute($0))\"" } ?? "") + classes + ">"
                + inlines(of: h, dropTrailing: attributes.strip) + "</h\(h.level)>\n"
            endBlock()
        case let p as Paragraph:
            if allowsTOC, TOCPlaceholder.isPlaceholder(p, in: source) {
                if !tocHTML.isEmpty { html += tocHTML; endBlock() }
                return
            }
            if let m = DefinitionListSyntax.match(p, in: source) {
                definitionList([(p, m)])
            } else {
                html += "<p>" + inlines(of: p) + "</p>\n"
                endBlock()
            }
        case let q as BlockQuote:
            if allowsCallouts, let match = CalloutSyntax.match(q, in: source) {
                callout(q, match)
            } else {
                html += "<blockquote>\n"
                blocks(of: node)
                html += "</blockquote>\n"
                endBlock()
            }
        case is ThematicBreak:
            html += "<hr />\n"
            endBlock()
        case let l as UnorderedList:
            list(l, open: "<ul>\n", close: "</ul>\n")
        case let l as OrderedList:
            list(l, open: l.startIndex == 1 ? "<ol>\n" : "<ol start=\"\(l.startIndex)\">\n", close: "</ol>\n")
        case let c as CodeBlock:
            codeBlock(c)
        case let h as HTMLBlock:
            html += Self.raw(h.rawHTML.trimmingCharacters(in: .newlines)) + "\n"
            endBlock()
        case let t as Table:
            table(t)
        default:
            blocks(of: node)
        }
    }

    /// A callout (decided by `CalloutSyntax`, the editor's own rule): a quote whose first line is the type name, in bold and the
    /// callout's colour (see `PrintStyle`), then the title if there is one, then the body. The first paragraph is taken apart at its
    /// first top-level break: what the marker line holds (without `[!TYPE]`) is the title, what follows is an ordinary paragraph, and
    /// the quote's other blocks come as they are. An inline element that spans the marker line and the next one cannot be split, so it
    /// stays whole in the title.
    private func callout(_ quote: BlockQuote, _ match: CalloutMatch) {
        html += "<blockquote class=\"callout callout-\(match.kind.rawValue)\">\n"
        var title = ""
        var body: Paragraph?
        var first: Paragraph?
        var bodyCarets = 0
        if let paragraph = quote.child(at: 0) as? Paragraph {
            first = paragraph
            var kids = Array(paragraph.inlineChildren)
            var lead = 0
            if let marker = kids.first as? Text {               // `[!NOTE] My title` is one text node: drop the marker and the space
                calloutTitleSentinels = sentinels(inSourceOf: marker)
                var rest = Substring(marker.string)
                rest = rest.firstIndex(of: "]").map { rest[rest.index(after: $0)...] } ?? ""
                if rest.first == "+" || rest.first == "-" { rest = rest.dropFirst() }   // the fold sign (`CalloutSyntax` accepted it)
                rest = rest.drop(while: { $0 == " " || $0 == "\t" })
                // The node itself stays (cut at the front when written), so its place in the source is still known.
                if rest.isEmpty { kids.removeFirst() } else { lead = marker.string.utf16.count - rest.utf16.count }
            }
            let end = kids.firstIndex { $0 is SoftBreak || $0 is LineBreak }
            let titleKids = end.map { Array(kids[..<$0]) } ?? kids
            let bodyKids = end.map { Array(kids[($0 + 1)...]) } ?? []
            if !titleKids.isEmpty { title = inlines(of: Paragraph(titleKids), dropLeading: lead, runsOf: paragraph) }
            if !bodyKids.isEmpty { body = Paragraph(bodyKids) }
            bodyCarets = Self.carets(in: titleKids)
        }
        html += "<p class=\"callout-title\"><span class=\"callout-type\">" + match.kind.title + "</span>" + (title.isEmpty ? "" : " " + title) + "</p>\n"
        endBlock()
        if let body {
            html += "<p>" + inlines(of: body, runsOf: first, caretBase: bodyCarets) + "</p>\n"
            endBlock()
        }
        blocks(Array(quote.children.dropFirst()))
        html += "</blockquote>\n"
        endBlock()
    }

    private func codeBlock(_ c: CodeBlock) {
        let language = (c.language ?? "").split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "{" }).first.map(String.init) ?? ""
        if language.lowercased() == "mermaid" {
            diagrams.append(c.code.hasSuffix("\n") ? String(c.code.dropLast()) : c.code)
            html += Self.slot(firstDiagram + diagrams.count - 1) + "\n"
        } else if allowsCallouts, let table = DataTableSyntax.match(c) {
            // A CSV/TSV fence (V5): the markup a GFM table of the same cells gets, from the one function the editor's card uses too.
            html += DataTableHTML.table(table)
        } else {
            let cls = HighlightMarkup.languageClass(language).map { " class=\"language-\($0)\"" } ?? ""
            // Only a block the editor can place is coloured, so the two agree on every block (`CodePlacement.isPlaceable`).
            let supported = CodeLanguage(infoWord: language) != nil
            let text = c.code.hasSuffix("\n") ? String(c.code.dropLast()) : c.code
            let placeable = supported && CodePlacement.isPlaceable(c, text: text, in: source)
            html += "<pre><code" + cls + ">" + HighlightMarkup.code(c.code, infoWord: language, highlight: placeable) + "</code></pre>\n"
        }
        endBlock()
    }

    // MARK: Lists

    /// The last line of a node that has any content: cmark ends a node at column 1 of the following line when a blank line follows it.
    private func lastContentLine(_ range: SourceRange) -> Int {
        range.upperBound.column == 1 && range.upperBound.line > range.lowerBound.line ? range.upperBound.line - 1 : range.upperBound.line
    }

    /// CommonMark: a list is loose if two of its items, or two blocks directly inside one item, are separated by a blank line.
    private func isLoose(_ items: [ListItem]) -> Bool {
        func separated(_ blocks: [Markup]) -> Bool {
            for (a, b) in zip(blocks, blocks.dropFirst()) {
                if let ra = a.range, let rb = b.range, rb.lowerBound.line - lastContentLine(ra) > 1 {
                    // (Lines are 1-based here; a blank line `TableTails` put between a text and the table under it separates nothing.)
                    if splitLines.isEmpty || ((lastContentLine(ra) + 1)..<rb.lowerBound.line).contains(where: { !splitLines.contains($0 - 1) }) { return true }
                }
            }
            return false
        }
        return separated(items) || items.contains { separated(Array($0.children)) }
    }

    private func list(_ list: Markup, open: String, close: String) {
        let items = list.children.compactMap { $0 as? ListItem }
        let tight = !isLoose(items)
        html += open
        for item in items { listItem(item, tight: tight) }
        html += close
        endBlock()
    }

    private func listItem(_ item: ListItem, tight: Bool) {
        let kids = Array(item.children)
        let task = item.checkbox
        html += task == nil ? "<li>" : (task == .checked ? "<li class=\"task done\">" : "<li class=\"task\">")
        var rest = kids[...]
        if task != nil { html += "<span class=\"box\"></span>" }
        let firstIsList = (kids.first as? Paragraph).map { DefinitionListSyntax.match($0, in: source) != nil } ?? false
        if let first = kids.first as? Paragraph, !firstIsList, tight || task != nil {
            // The item's own text, without a paragraph around it: a tight list, or the line a task box belongs to.
            html += (task != nil ? "<span class=\"t\">" : "") + inlines(of: first) + (task != nil ? "</span>" : "")
            rest = kids.dropFirst()
        } else if !tight || firstIsList {
            html += "\n"
        }
        for u in units(Array(rest)) {
            if tight || task != nil, case .node(let child) = u, !(child is Paragraph) { html += "\n" }
            unit(u)
        }
        html += "</li>\n"
        endBlock()
    }

    // MARK: Tables

    private func table(_ t: Table) {
        let alignments = t.columnAlignments
        let headCells = Array(t.head.children)
        let rows = Array(t.body.children).map { Array($0.children) }
        // On paper a table is laid out as flex rows (see `PrintStyle`), which need to be told how wide each column is: in proportion to
        // its longest text, within limits. The markup stays an ordinary table.
        var longest = [Int](repeating: 0, count: max(headCells.count, rows.map(\.count).max() ?? 0))
        for cells in [headCells] + rows {
            for (i, cell) in cells.enumerated() where i < longest.count {
                for line in plainText(of: cell).components(separatedBy: "\n") { longest[i] = max(longest[i], Footnotes.drawnLength(line)) }
            }
        }
        let weights = PrintStyle.columnWeights(longest)
        html += "<div class=\"dw-table\"><table" + (weights.isEmpty ? "" : " style=\"\(weights)\"") + ">\n<thead>\n"
        tableRow(headCells, tag: "th", alignments: alignments)
        html += "</thead>\n"
        if !rows.isEmpty {
            html += "<tbody>\n"
            for cells in rows { tableRow(cells, tag: "td", alignments: alignments) }
            html += "</tbody>\n"
        }
        html += "</table></div>\n"
        endBlock()
    }

    /// The text of an inline container as a reader sees it: no markup, a line break as `\n`.
    private func plainText(of node: Markup) -> String {
        var out = ""
        for child in node.children {
            switch child {
            case let t as Text: out += withMathSources(t.string)
            case let c as InlineCode: out += c.code
            case is SoftBreak, is LineBreak: out += "\n"
            case is InlineHTML, is Image: break
            default: out += plainText(of: child)
            }
        }
        return out
    }

    private func tableRow(_ cells: [Markup], tag: String, alignments: [Table.ColumnAlignment?]) {
        html += "<tr>"
        for (i, cell) in cells.enumerated() {
            var style = ""
            if i < alignments.count, let a = alignments[i] {
                style = " style=\"text-align:" + (a == .left ? "left" : a == .center ? "center" : "right") + "\""
            }
            html += "<\(tag)\(style)>" + inlines(of: cell) + "</\(tag)>"
            endBlock()
        }
        html += "</tr>\n"
    }

    // MARK: Inline content

    /// What the container's text says beyond cmark: which units are `==highlighted==` and which are its delimiters (UTF-16 offsets in
    /// `flatten`'s text), and where the superscripts' delimiters stand (offsets in `source`, from `SupSubSyntax`, the editor's rule).
    private struct Marks {
        var marked: [Range<Int>] = []
        var delimiters: [Range<Int>] = []
        var offsets: [Int] = []
        /// Text nodes at the end of a heading and how many units to cut off each (its attribute block).
        var trims: [(text: Text, units: Int)] = []
        /// How many units to cut off the front of the container's first child, a text node (a callout's `[!TYPE]` marker).
        var lead = 0
        /// The superscript delimiters, by which caret of the text nodes each is (`SupSubRun.openCaret`): true opens, false closes.
        var supCarets: [Int: Bool] = [:]
        /// The strikethrough nodes that are subscripts (`SupSubSyntax`), decided in the paragraph the container's children come from.
        var subscripts: [Strikethrough] = []
        var isEmpty: Bool { marked.isEmpty && supCarets.isEmpty }
        func isMarked(_ offset: Int) -> Bool { marked.contains { $0.contains(offset) } }
    }

    /// Where `render` is in the container: the next text unit (`Marks.offsets`), the next caret of the text nodes, and whether it is
    /// inside a superscript.
    private struct InlineState {
        var unit = 0
        var caret = 0
        var inSup = false
    }

    /// The inline children of `container` as HTML. `==highlight==` is found on the container's text as a whole and `^superscript^` by
    /// `SupSubSyntax` on its source (run on `runsOf` when the container was rebuilt from that paragraph's children, as a callout's
    /// title is, `caretBase` being the carets of that paragraph's text before the container's first child); both may span emphasis and are written as `<mark>` / `<sup>` around the text inside each element they touch, which
    /// keeps the markup well nested. A bare URL in a text run outside a link becomes a link.
    private func inlines(of container: Markup, dropTrailing: Int = 0, dropLeading: Int = 0, runsOf: Markup? = nil,
                         caretBase: Int = 0) -> String {
        var marks = Marks()
        if dropTrailing > 0 { marks.trims = Self.trailingTrims(of: container, units: dropTrailing) }
        marks.lead = dropLeading
        marks.subscripts = subscripts(in: runsOf ?? container)
        // The patterns only matter where the text has `==` or `^`, so everything else skips the flattening.
        if Self.containsMarker(container) {
            var flat = ""
            Self.flatten(container, into: &flat, offsets: &marks.offsets)
            for m in InlineExtensions.highlight.matches(in: flat, range: NSRange(location: 0, length: flat.utf16.count)) {
                let a = m.range.location, b = NSMaxRange(m.range)
                marks.delimiters += [a..<(a + 2), (b - 2)..<b]
                marks.marked.append((a + 2)..<(b - 2))
            }
            for run in SupSubSyntax.superscripts(in: runsOf ?? container, positions: positions) {
                marks.supCarets[run.openCaret] = true
                marks.supCarets[run.closeCaret] = false
            }
        }
        var state = InlineState(caret: caretBase)
        return render(container, marks: marks, state: &state, inLink: false)
    }

    /// The Text nodes at the end of `container` that hold its last `units` UTF-16 units, with how many to drop from each. Empty (nothing is
    /// cut) unless those units are what the analyzer said: they end in `}` and start with a blank or `{`.
    private static func trailingTrims(of container: Markup, units: Int) -> [(text: Text, units: Int)] {
        var remaining = units
        var trims: [(text: Text, units: Int)] = []
        var dropped: [UInt16] = []
        for child in Array(container.children).reversed() {
            guard remaining > 0, let t = child as? Text else { break }
            let u = Array(t.string.utf16)
            let n = min(remaining, u.count)
            trims.append((t, n))
            dropped = Array(u[(u.count - n)...]) + dropped
            remaining -= n
        }
        guard remaining == 0, let first = dropped.first, let last = dropped.last, last == 125, first == 123 || first == 32 || first == 9 else { return [] }
        return trims
    }

    /// How many `^` the text nodes of `nodes` hold, counted as `render` meets them (it does not go into an image).
    private static func carets(in nodes: [Markup]) -> Int {
        nodes.reduce(0) { n, node in
            if let t = node as? Text { return n + t.string.utf16.filter { $0 == 94 }.count }
            return node is Image ? n : n + carets(in: Array(node.children))
        }
    }

    private static func containsMarker(_ node: Markup) -> Bool {
        node.children.contains { child in
            if let t = child as? Text { return t.string.contains("==") || t.string.contains("^") }
            return !(child is Image) && containsMarker(child)
        }
    }

    /// The container's text as the highlight pattern sees it: text as written, a line break as `\n`, and one placeholder for anything
    /// that is not text (code, an image, inline HTML). `offsets` has the UTF-16 offset of every such unit, in the order `render` meets them.
    private static func flatten(_ node: Markup, into flat: inout String, offsets: inout [Int]) {
        for child in node.children {
            switch child {
            case let t as Text: offsets.append(flat.utf16.count); flat += t.string
            case is SoftBreak, is LineBreak: offsets.append(flat.utf16.count); flat += "\n"
            case is InlineCode, is Image, is InlineHTML, is SymbolLink: offsets.append(flat.utf16.count); flat += "\u{1}"
            default: flatten(child, into: &flat, offsets: &offsets)
            }
        }
    }

    /// The strikethrough nodes in `node` that are subscripts (`SupSubSyntax`, read from the text the tree was parsed from).
    private func subscripts(in node: Markup) -> [Strikethrough] {
        node.children.flatMap { child -> [Strikethrough] in
            let inner = subscripts(in: child)
            if let s = child as? Strikethrough, SupSubSyntax.isSubscript(s, positions: positions) { return [s] + inner }
            return inner
        }
    }

    private func render(_ node: Markup, marks: Marks, state: inout InlineState, inLink: Bool) -> String {
        let tracking = !marks.isEmpty
        let offsets = marks.offsets
        func isMarked(_ offset: Int) -> Bool { marks.isMarked(offset) }
        var out = ""
        for child in node.children {
            switch child {
            case let t as Text:
                let start = tracking && state.unit < offsets.count ? offsets[state.unit] : 0
                state.unit += 1
                let cut = marks.trims.first(where: { $0.text.isIdentical(to: t) })?.units ?? 0
                let lead = state.unit == 1 ? marks.lead : 0          // the first leaf: the callout marker's text node
                if t.string.unicodeScalars.contains(Footnotes.sentinelOpen) {
                    if t.range == nil { literalSentinels = calloutTitleSentinels; calloutTitleSentinels = [:] } else { literalSentinels = sentinels(inSourceOf: t) }
                }
                if tracking {
                    out += highlightedRuns(t, start: start, marks: marks, drop: (lead, cut), state: &state, linkify: !inLink)
                } else {
                    let u = Array(t.string.utf16)
                    out += textRun(String(decoding: u[min(lead, u.count)..<max(min(lead, u.count), u.count - cut)], as: UTF16.self), linkify: !inLink)
                }
                literalSentinels = [:]
            case is SoftBreak:
                state.unit += 1
                out += "\n"
            case is LineBreak:
                state.unit += 1
                out += "<br />\n"
            case let c as InlineCode:
                let at = tracking && state.unit < offsets.count ? offsets[state.unit] : -1
                state.unit += 1
                let code = "<code>" + Self.escapeText(c.code) + "</code>"
                out += at >= 0 && isMarked(at) ? "<mark>" + code + "</mark>" : code
            case let s as SymbolLink:
                state.unit += 1
                out += "<code>" + Self.escapeText(s.destination ?? "") + "</code>"
            case let i as Image:
                let at = tracking && state.unit < offsets.count ? offsets[state.unit] : -1
                state.unit += 1
                let image = self.image(i)
                out += at >= 0 && isMarked(at) ? "<mark>" + image + "</mark>" : image
            case let h as InlineHTML:
                state.unit += 1
                out += Self.raw(h.rawHTML)
            case let l as Link:
                let inner = render(l, marks: marks, state: &state, inLink: true)
                let destination = l.destination ?? ""
                if !destination.isEmpty, LinkPolicy.isAllowedLinkDestination(destination) {
                    // A fragment goes to the heading's anchor (`HeadingAnchor.resolve`, as in the editor); one that matches no heading is
                    // lower-cased, as the editor reads a slug.
                    var href = destination
                    if destination.hasPrefix("#") {
                        let fragment = String(destination.dropFirst())
                        href = "#" + (HeadingAnchor.resolve(fragment, in: headingIDs).flatMap { headingIDs[$0] } ?? fragment.lowercased())
                    }
                    out += "<a href=\"" + Self.escapeAttribute(href) + "\"" + (l.title.map { $0.isEmpty ? "" : " title=\"" + Self.escapeAttribute($0) + "\"" } ?? "") + ">" + inner + "</a>"
                } else {
                    out += inner
                }
            case is Emphasis:
                out += "<em>" + render(child, marks: marks, state: &state, inLink: inLink) + "</em>"
            case is Strong:
                out += "<strong>" + render(child, marks: marks, state: &state, inLink: inLink) + "</strong>"
            case let s as Strikethrough:
                // By range: a callout's title and body are rebuilt from the paragraph's children, which keep their ranges, not their identity.
                let tag = marks.subscripts.contains { $0.range != nil && $0.range == s.range } ? "sub" : "del"
                out += "<\(tag)>" + render(child, marks: marks, state: &state, inLink: inLink) + "</\(tag)>"
            default:
                out += render(child, marks: marks, state: &state, inLink: inLink)
            }
        }
        return out
    }

    /// One text node with the `==` and `^` delimiters taken out and `<mark>` / `<sup>` around the parts inside a highlight / superscript
    /// (`<mark>` outermost). `state` carries the caret count and "inside a superscript" from one text node to the next; `drop` cuts units off the front and
    /// the end (a callout's marker, a heading's attribute block) after the delimiters are known.
    private func highlightedRuns(_ t: Text, start: Int, marks: Marks, drop: (lead: Int, trail: Int), state: inout InlineState, linkify: Bool) -> String {
        let units = Array(t.string.utf16)
        enum Kind: Equatable { case delimiter, text(mark: Bool, sup: Bool) }
        var kinds: [Kind] = []
        kinds.reserveCapacity(units.count)
        for i in units.indices {
            let o = start + i
            var opens: Bool?
            if units[i] == 94 {
                opens = marks.supCarets[state.caret]
                state.caret += 1
            }
            if let opens {
                state.inSup = opens
                kinds.append(.delimiter)
            } else if marks.delimiters.contains(where: { $0.contains(o) }) {
                kinds.append(.delimiter)
            } else {
                kinds.append(.text(mark: marks.marked.contains { $0.contains(o) }, sup: state.inSup))
            }
        }
        let lo = min(drop.lead, units.count), hi = max(lo, units.count - drop.trail)
        var out = ""
        var i = lo
        while i < hi {
            let k = kinds[i]
            var j = i + 1
            while j < hi, kinds[j] == k { j += 1 }
            if case .text(let mark, let sup) = k {
                var piece = textRun(String(decoding: units[i..<j], as: UTF16.self), linkify: linkify)
                if sup { piece = "<sup>" + piece + "</sup>" }
                if mark { piece = "<mark>" + piece + "</mark>" }
                out += piece
            }
            i = j
        }
        return out
    }

    private static let referenceSentinel = try! NSRegularExpression(pattern: "\\[\u{E003}([0-9]+)-([0-9]+)\u{E004}\\]")

    /// Text, escaped, with each bare URL in it made a link (`https://…`, `www.…`) and each footnote reference sentinel the reference's
    /// markup (footnotes spec R13); the text between them goes through `linkified` (formula slots and bare URLs). A sentinel becomes a
    /// reference only if the node holds it literally and the ledger still expects it; anything else (one decoded from a character
    /// reference, a repeat) stays text, its private characters escaped.
    private func textRun(_ s: String, linkify: Bool) -> String {
        guard s.unicodeScalars.contains(Footnotes.sentinelOpen) else { return linkified(s, linkify: linkify) }
        let ns = NSString(string: s)
        var out = ""
        var at = 0
        for m in Self.referenceSentinel.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let n = ns.substring(with: m.range(at: 1)), k = ns.substring(with: m.range(at: 2))
            let token = n + "-" + k
            guard let left = literalSentinels[token], left > 0, ledger?.take(token) == true else { continue }
            literalSentinels[token] = left - 1
            out += linkified(ns.substring(with: NSRange(location: at, length: m.range.location - at)), linkify: linkify)
            let id = k == "1" ? "fnref-\(n)" : "fnref-\(n)-\(k)"
            out += "<sup class=\"footnote-ref\"><a href=\"#fn-\(n)\" id=\"\(id)\">\(n)</a></sup>"
            at = NSMaxRange(m.range)
        }
        return out + linkified(ns.substring(from: at), linkify: linkify)
    }

    /// Text, escaped, with each bare URL in it made a link (`https://…`, `www.…`) and each formula slot made the renderer's. A URL that
    /// runs into a formula is not a link, as in the editor (the formula is protected there).
    private func linkified(_ s: String, linkify: Bool) -> String {
        let slots = MathExport.inlineSlots(in: s).filter { $0.number >= 1 && $0.number <= math.count && !math[$0.number - 1].block }
        guard linkify && (s.contains("http") || s.contains("www.")) || !slots.isEmpty else { return Self.escapeText(s) }
        let ns = NSString(string: s)
        enum Piece { case link(NSRange), slot(NSRange, Int) }
        var pieces: [Piece] = slots.map { .slot($0.range, $0.number) }
        if linkify, s.contains("http") || s.contains("www.") {
            for m in InlineExtensions.bareURL.matches(in: s, range: NSRange(location: 0, length: ns.length))
            where !slots.contains(where: { NSIntersectionRange($0.range, m.range).length > 0 }) {
                pieces.append(.link(m.range))
            }
        }
        func start(_ p: Piece) -> Int { switch p { case .link(let r), .slot(let r, _): return r.location } }
        pieces.sort { start($0) < start($1) }
        var out = ""
        var at = 0
        for piece in pieces {
            switch piece {
            case .link(let r):
                let url = ns.substring(with: r)
                out += Self.escapeText(ns.substring(with: NSRange(location: at, length: r.location - at)))
                out += "<a href=\"" + Self.escapeAttribute(InlineExtensions.destination(forBareURL: url)) + "\">" + Self.escapeText(url) + "</a>"
                at = NSMaxRange(r)
            case .slot(let r, let n):
                out += Self.escapeText(ns.substring(with: NSRange(location: at, length: r.location - at))) + mathSlot(n)
                at = NSMaxRange(r)
            }
        }
        return out + Self.escapeText(ns.substring(from: at))
    }

    /// A text run as a reader sees it: each formula slot is its source.
    private func withMathSources(_ s: String) -> String {
        let slots = MathExport.inlineSlots(in: s).filter { $0.number >= 1 && $0.number <= math.count }
        guard !slots.isEmpty else { return s }
        let ns = NSString(string: s)
        var out = ""
        var at = 0
        for slot in slots {
            out += ns.substring(with: NSRange(location: at, length: slot.range.location - at)) + math[slot.number - 1].source
            at = NSMaxRange(slot.range)
        }
        return out + ns.substring(from: at)
    }

    /// An image whose source can never be loaded (empty, or a scheme the output does not allow) is shown as its alt text, muted.
    private func image(_ i: Image) -> String {
        let source = i.source ?? ""
        let alt = i.plainText
        guard !source.isEmpty, LinkPolicy.isCandidateImageSource(source) else {
            return "<span class=\"dw-missing\">" + Self.escapeText(alt.isEmpty ? "image" : alt) + "</span>"
        }
        let title = i.title.flatMap { $0.isEmpty ? nil : " title=\"" + Self.escapeAttribute($0) + "\"" } ?? ""
        return "<img src=\"" + Self.escapeAttribute(source) + "\" alt=\"" + Self.escapeAttribute(alt) + "\"" + title + ">"
    }
}

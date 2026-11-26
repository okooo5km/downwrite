import Foundation
import Markdown

/// Writes the body of the page from a swift-markdown tree (the library's own `HTMLFormatter` is not used: it writes text, code and `href`
/// unescaped and passes raw HTML through).
///
/// Everything the document says is escaped here. Raw HTML from the document is passed through untouched, to be locked down by
/// ``HTMLSanitizer`` afterwards, together with the markup written here. After each block the renderer writes a block boundary (see
/// ``HTMLSanitizer/blockBoundary``) so that a broken tag in one block cannot swallow the next. A diagram is a slot, `U+E000 D<n> U+E001`;
/// the document cannot forge one because every use of these three characters in its text is written as a numeric reference.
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
    private var nextHeading = 0
    /// Whether a top-level quote may be a callout: not in a footnote's body, where the editor does not show one either.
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

    /// The contents list a `[TOC]` placeholder is replaced by (empty when the document has no headings).
    private let tocHTML: String
    /// Whether a `[TOC]` paragraph is a placeholder: not in a footnote's body, which is not the document's top level.
    private let allowsTOC: Bool

    init(headingIDs: [String?], headingAttributes: [ExportHeadingAttributes] = [], tocRows: [TOCRow] = [], source: SourceText,
         allowsCallouts: Bool = true, allowsTOC: Bool = true, firstDiagram: Int = 1, ledger: FootnoteLedger? = nil) {
        self.allowsTOC = allowsTOC
        self.headingIDs = headingIDs
        self.tocHTML = TOCHTML.list(rows: tocRows, anchors: headingIDs)
        self.headingAttributes = headingAttributes
        self.source = source
        self.allowsCallouts = allowsCallouts
        self.firstDiagram = firstDiagram
        self.ledger = ledger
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

    func render(_ document: Document) { blocks(of: document) }

    // MARK: Footnotes

    /// The notes section (footnotes spec R14), after everything else: one `<li id="fn-N">` per numbered note in number order, its body
    /// rendered from its Markdown like the rest of the document (no heading ids, no callouts), and one back-link per reference at the
    /// end of its last paragraph, or in a paragraph of its own when it does not end with one.
    func renderNotes(_ table: FootnoteTable) {
        guard !table.notes.isEmpty else { return }
        html += "<section class=\"footnotes\" data-footnotes>\n<ol>\n"
        endBlock()
        for note in table.notes {
            let n = note.number
            html += "<li id=\"fn-\(n)\">\n"
            endBlock()
            let parsed = TableTails.parse(Footnotes.exportMarkdown(of: note, table: table), options: [.disableSmartOpts])
            let inner = DocumentRenderer(headingIDs: [], source: SourceText(parsed.text), allowsCallouts: false, allowsTOC: false,
                                         firstDiagram: firstDiagram + diagrams.count, ledger: ledger)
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
        if let last = kids.last as? Paragraph {
            blocks(Array(kids.dropLast()))
            html += "<p>" + inlines(of: last) + " " + backlinks + "</p>\n"
        } else {
            blocks(kids)
            html += "<p>" + backlinks + "</p>\n"
        }
        endBlock()
    }

    // MARK: Escaping

    /// U+E000 to U+E002 are the slot and block markers, U+E003 and U+E004 enclose a footnote reference (`Footnotes.exportText`).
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

    private func blocks(_ kids: [Markup]) {
        var i = 0
        while i < kids.count {
            guard kids[i] is Heading else { block(kids[i]); i += 1; continue }
            var j = i
            while j < kids.count, kids[j] is Heading { j += 1 }
            let end = (j < kids.count && Self.mayJoinAHeading(kids[j])) ? j + 1 : j
            let wrap = end - i > 1
            if wrap { html += "<div class=\"keep\">\n" }
            for k in i..<end { block(kids[k]) }
            if wrap { html += "</div>\n"; endBlock() }
            i = end
        }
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
            html += "<p>" + inlines(of: p) + "</p>\n"
            endBlock()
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
        if let first = quote.child(at: 0) as? Paragraph {
            var kids = Array(first.inlineChildren)
            if let marker = kids.first as? Text {               // `[!NOTE] My title` is one text node: drop the marker and the space
                calloutTitleSentinels = sentinels(inSourceOf: marker)
                var rest = Substring(marker.string)
                rest = rest.firstIndex(of: "]").map { rest[rest.index(after: $0)...] } ?? ""
                rest = rest.drop(while: { $0 == " " || $0 == "\t" })
                kids.removeFirst()
                if !rest.isEmpty { kids.insert(Text(String(rest)), at: 0) }
            }
            let end = kids.firstIndex { $0 is SoftBreak || $0 is LineBreak }
            let titleKids = end.map { Array(kids[..<$0]) } ?? kids
            let bodyKids = end.map { Array(kids[($0 + 1)...]) } ?? []
            if !titleKids.isEmpty { title = inlines(of: Paragraph(titleKids)) }
            if !bodyKids.isEmpty { body = Paragraph(bodyKids) }
        }
        html += "<p class=\"callout-title\"><span class=\"callout-type\">" + match.kind.title + "</span>" + (title.isEmpty ? "" : " " + title) + "</p>\n"
        endBlock()
        if let body {
            html += "<p>" + inlines(of: body) + "</p>\n"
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
                if let ra = a.range, let rb = b.range, rb.lowerBound.line - lastContentLine(ra) > 1 { return true }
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
        if let first = kids.first as? Paragraph, tight || task != nil {
            // The item's own text, without a paragraph around it: a tight list, or the line a task box belongs to.
            html += (task != nil ? "<span class=\"t\">" : "") + inlines(of: first) + (task != nil ? "</span>" : "")
            rest = kids.dropFirst()
        } else if !tight {
            html += "\n"
        }
        for child in rest {
            if tight || task != nil, !(child is Paragraph) { html += "\n" }
            block(child)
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
                for line in Self.plainText(of: cell).components(separatedBy: "\n") { longest[i] = max(longest[i], Footnotes.drawnLength(line)) }
            }
        }
        let weights = longest.count > PrintStyle.maxWeightedColumns ? "" :
            longest.enumerated().map { "--w\($0.offset + 1):\(min(max($0.element, 4), 40))" }.joined(separator: ";")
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
    private static func plainText(of node: Markup) -> String {
        var out = ""
        for child in node.children {
            switch child {
            case let t as Text: out += t.string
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

    /// What the container's text says beyond cmark: which units are `==highlighted==` or `^superscript^`, and which are the delimiters
    /// (written as nothing). Offsets are UTF-16 offsets in `flatten`'s text.
    private struct Marks {
        var marked: [Range<Int>] = []
        var sup: [Range<Int>] = []
        var delimiters: [Range<Int>] = []
        var offsets: [Int] = []
        /// Text nodes at the end of a heading and how many units to cut off each (its attribute block).
        var trims: [(text: Text, units: Int)] = []
        /// Offsets of a `^` that had a backslash before it in the source (the tree has dropped the backslash).
        var escapedCarets: Set<Int> = []
        var isEmpty: Bool { marked.isEmpty && sup.isEmpty }
        func isMarked(_ offset: Int) -> Bool { marked.contains { $0.contains(offset) } }
    }

    /// The inline children of `container` as HTML. `==highlight==` and `^superscript^` are found on the container's text as a whole (so
    /// they may span emphasis and links, as in the editor) and written as `<mark>` / `<sup>` around the text inside each element they
    /// touch, which keeps the markup well nested. A bare URL in a text run outside a link becomes a link.
    private func inlines(of container: Markup, dropTrailing: Int = 0) -> String {
        var marks = Marks()
        if dropTrailing > 0 { marks.trims = Self.trailingTrims(of: container, units: dropTrailing) }
        // The patterns only matter where the text has `==` or `^`, so everything else skips the flattening.
        if Self.containsMarker(container) {
            var flat = ""
            var linked: [Range<Int>] = []
            var exempt: [Range<Int>] = []
            var escaped: Set<Int> = []
            Self.flatten(container, into: &flat, offsets: &marks.offsets, linked: &linked, exempt: &exempt, escaped: &escaped, source: source)
            let whole = NSRange(location: 0, length: flat.utf16.count)
            for m in InlineExtensions.highlight.matches(in: flat, range: whole) {
                let a = m.range.location, b = NSMaxRange(m.range)
                marks.delimiters += [a..<(a + 2), (b - 2)..<b]
                marks.marked.append((a + 2)..<(b - 2))
            }
            // A bare URL (a URL in text outside any link) and an autolink's text are links whole: no superscript starts or ends in one.
            for u in InlineExtensions.bareURL.matches(in: flat, range: whole) {
                let r = u.range.location..<NSMaxRange(u.range)
                if !linked.contains(where: { $0.overlaps(r) }) { exempt.append(r) }
            }
            // A footnote definition's first line (`[^id]: …`) holds no superscript: the editor's cmark reads it as a link reference
            // definition, so it has none either (spec R2).
            var definitionEnd = 0
            if flat.hasPrefix("[^"), let close = flat.range(of: "]:"), !flat[..<close.lowerBound].contains(where: { $0 == " " || $0 == "\n" }) {
                definitionEnd = flat.firstIndex(of: "\n").map { flat.utf16.distance(from: flat.startIndex, to: $0) } ?? flat.utf16.count
            }
            for r0 in InlineExtensions.superscripts(in: flat, noOpen: escaped) {
                let a = r0.location, b = NSMaxRange(r0)
                if a < definitionEnd { continue }
                if exempt.contains(where: { $0.overlaps(a..<b) }) { continue }
                // A run never spans a link boundary: it lies wholly in one link's text or wholly outside every link.
                if linked.contains(where: { $0.overlaps(a..<b) && !($0.lowerBound <= a && b <= $0.upperBound) }) { continue }
                marks.delimiters += [a..<(a + 1), (b - 1)..<b]
                marks.sup.append((a + 1)..<(b - 1))
            }
        }
        var unit = 0
        return render(container, marks: marks, unit: &unit, inLink: false)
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

    private static func containsMarker(_ node: Markup) -> Bool {
        node.children.contains { child in
            if let t = child as? Text { return t.string.contains("==") || t.string.contains("^") }
            return !(child is Image) && containsMarker(child)
        }
    }

    /// The container's text as the patterns see it: text as written, a line break as `\n`, and one placeholder for anything that is not
    /// text (code, an image, inline HTML). `offsets` has the UTF-16 offset of every such unit, in the order `render` meets them. `linked`
    /// collects the ranges inside links and `exempt` those of autolinks (`<https://…>`).
    private static func flatten(_ node: Markup, into flat: inout String, offsets: inout [Int], linked: inout [Range<Int>],
                                exempt: inout [Range<Int>], escaped: inout Set<Int>, source: SourceText) {
        for child in node.children {
            switch child {
            case let t as Text:
                offsets.append(flat.utf16.count)
                if t.string.contains("^"), let r = t.range {
                    // The tree drops the backslash of `\^`; the source still has it.
                    let from = source.offset(line: r.lowerBound.line, column: r.lowerBound.column)
                    let to = source.offset(line: r.upperBound.line, column: r.upperBound.column)
                    if from >= 0, to <= source.length, to > from {
                        let slice = Array(source.units[from..<to])
                        let carets = slice.indices.filter { slice[$0] == 94 }
                        let units = Array(t.string.utf16)
                        let inString = units.indices.filter { units[$0] == 94 }
                        if carets.count == inString.count {
                            for (k, c) in carets.enumerated() where c > 0 && slice[c - 1] == 92 { escaped.insert(flat.utf16.count + inString[k]) }
                        }
                    }
                }
                flat += t.string
            case is SoftBreak, is LineBreak: offsets.append(flat.utf16.count); flat += "\n"
            case is InlineCode, is Image, is InlineHTML, is SymbolLink: offsets.append(flat.utf16.count); flat += "\u{1}"
            case is Link:
                let start = flat.utf16.count
                flatten(child, into: &flat, offsets: &offsets, linked: &linked, exempt: &exempt, escaped: &escaped, source: source)
                linked.append(start..<flat.utf16.count)
                if let r = child.range, source.units.indices.contains(source.offset(line: r.lowerBound.line, column: r.lowerBound.column)),
                   source.units[source.offset(line: r.lowerBound.line, column: r.lowerBound.column)] == 60 {
                    exempt.append(start..<flat.utf16.count)
                }
            default: flatten(child, into: &flat, offsets: &offsets, linked: &linked, exempt: &exempt, escaped: &escaped, source: source)
            }
        }
    }

    /// Whether a strikethrough node is a subscript (`SupSubSyntax`), read from the text the tree was parsed from.
    private func isSubscript(_ node: Strikethrough) -> Bool {
        guard let r = node.range else { return false }
        let start = source.offset(line: r.lowerBound.line, column: r.lowerBound.column)
        let end = source.offset(line: r.upperBound.line, column: r.upperBound.column)
        guard start >= 0, end <= source.length, end > start else { return false }
        var open = 0
        while start + open < end, source.units[start + open] == 126, open < 2 { open += 1 }
        return SupSubSyntax.isSubscript(in: source, range: NSRange(location: start, length: end - start), open: open)
    }

    private func render(_ node: Markup, marks: Marks, unit: inout Int, inLink: Bool) -> String {
        let tracking = !marks.isEmpty
        let offsets = marks.offsets
        func isMarked(_ offset: Int) -> Bool { marks.isMarked(offset) }
        var out = ""
        for child in node.children {
            switch child {
            case let t as Text:
                let start = tracking && unit < offsets.count ? offsets[unit] : 0
                unit += 1
                var string = t.string
                if let cut = marks.trims.first(where: { $0.text.isIdentical(to: t) }) {
                    string = String(decoding: Array(string.utf16).dropLast(cut.units), as: UTF16.self)
                }
                if string.unicodeScalars.contains(Footnotes.sentinelOpen) {
                    if t.range == nil { literalSentinels = calloutTitleSentinels; calloutTitleSentinels = [:] } else { literalSentinels = sentinels(inSourceOf: t) }
                }
                out += tracking ? highlightedRuns(string, start: start, marks: marks, linkify: !inLink) : textRun(string, linkify: !inLink)
                literalSentinels = [:]
            case is SoftBreak:
                unit += 1
                out += "\n"
            case is LineBreak:
                unit += 1
                out += "<br />\n"
            case let c as InlineCode:
                let at = tracking && unit < offsets.count ? offsets[unit] : -1
                unit += 1
                let code = "<code>" + Self.escapeText(c.code) + "</code>"
                out += at >= 0 && isMarked(at) ? "<mark>" + code + "</mark>" : code
            case let s as SymbolLink:
                unit += 1
                out += "<code>" + Self.escapeText(s.destination ?? "") + "</code>"
            case let i as Image:
                let at = tracking && unit < offsets.count ? offsets[unit] : -1
                unit += 1
                let image = self.image(i)
                out += at >= 0 && isMarked(at) ? "<mark>" + image + "</mark>" : image
            case let h as InlineHTML:
                unit += 1
                out += Self.raw(h.rawHTML)
            case let l as Link:
                let inner = render(l, marks: marks, unit: &unit, inLink: true)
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
                out += "<em>" + render(child, marks: marks, unit: &unit, inLink: inLink) + "</em>"
            case is Strong:
                out += "<strong>" + render(child, marks: marks, unit: &unit, inLink: inLink) + "</strong>"
            case let s as Strikethrough:
                let tag = isSubscript(s) ? "sub" : "del"
                out += "<\(tag)>" + render(child, marks: marks, unit: &unit, inLink: inLink) + "</\(tag)>"
            default:
                out += render(child, marks: marks, unit: &unit, inLink: inLink)
            }
        }
        return out
    }

    /// One text node with the `==` and `^` delimiters taken out and `<mark>` / `<sup>` around the parts inside a highlight / superscript
    /// (`<mark>` outermost).
    private func highlightedRuns(_ text: String, start: Int, marks: Marks, linkify: Bool) -> String {
        let units = Array(text.utf16)
        enum Kind: Equatable { case delimiter, text(mark: Bool, sup: Bool) }
        func kind(at i: Int) -> Kind {
            let o = start + i
            if marks.delimiters.contains(where: { $0.contains(o) }) { return .delimiter }
            return .text(mark: marks.marked.contains { $0.contains(o) }, sup: marks.sup.contains { $0.contains(o) })
        }
        var out = ""
        var i = 0
        while i < units.count {
            let k = kind(at: i)
            var j = i + 1
            while j < units.count, kind(at: j) == k { j += 1 }
            let run = String(decoding: units[i..<j], as: UTF16.self)
            if case .text(let mark, let sup) = k {
                var piece = textRun(run, linkify: linkify)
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
    /// markup (footnotes spec R13). A sentinel becomes a reference only if the node holds it literally and the ledger still expects it;
    /// anything else (one decoded from a character reference, a repeat) stays text, its private characters escaped.
    private func textRun(_ s: String, linkify: Bool) -> String {
        guard s.unicodeScalars.contains(Footnotes.sentinelOpen) else { return Self.linkified(s, linkify: linkify) }
        let ns = NSString(string: s)
        var out = ""
        var at = 0
        for m in Self.referenceSentinel.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let n = ns.substring(with: m.range(at: 1)), k = ns.substring(with: m.range(at: 2))
            let token = n + "-" + k
            guard let left = literalSentinels[token], left > 0, ledger?.take(token) == true else { continue }
            literalSentinels[token] = left - 1
            out += Self.linkified(ns.substring(with: NSRange(location: at, length: m.range.location - at)), linkify: linkify)
            let id = k == "1" ? "fnref-\(n)" : "fnref-\(n)-\(k)"
            out += "<sup class=\"footnote-ref\"><a href=\"#fn-\(n)\" id=\"\(id)\">\(n)</a></sup>"
            at = NSMaxRange(m.range)
        }
        return out + Self.linkified(ns.substring(from: at), linkify: linkify)
    }

    private static func linkified(_ s: String, linkify: Bool) -> String {
        guard linkify, s.contains("http") || s.contains("www.") else { return escapeText(s) }
        let ns = NSString(string: s)
        var out = ""
        var at = 0
        for m in InlineExtensions.bareURL.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
            let url = ns.substring(with: m.range)
            out += escapeText(ns.substring(with: NSRange(location: at, length: m.range.location - at)))
            out += "<a href=\"" + escapeAttribute(InlineExtensions.destination(forBareURL: url)) + "\">" + escapeText(url) + "</a>"
            at = NSMaxRange(m.range)
        }
        return out + escapeText(ns.substring(from: at))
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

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
final class DocumentRenderer {
    private(set) var html = ""
    private(set) var diagrams: [String] = []
    private let headingIDs: [String?]
    /// The exact text the tree was parsed from, which `CalloutSyntax` reads where cmark's tree cannot say (the marker's characters).
    private let source: SourceText
    /// The formulas whose slots the parsed text holds, in slot order.
    private let math: [MathSlot]
    private var nextHeading = 0

    static let boundary = "\u{E002}"
    static func slot(_ number: Int) -> String { "\u{E000}D\(number)\u{E001}" }

    init(headingIDs: [String?], source: SourceText, math: [MathSlot] = []) {
        self.headingIDs = headingIDs
        self.source = source
        self.math = math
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

    // MARK: Escaping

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
            guard isHeading(kids[i]) else { block(kids[i]); i += 1; continue }
            var j = i
            while j < kids.count, isHeading(kids[j]) { j += 1 }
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
        if let n = mathBlock(node) {
            html += mathSlot(n) + "\n"
            endBlock()
            return
        }
        switch node {
        case let h as Heading:
            let id = nextHeading < headingIDs.count ? headingIDs[nextHeading] : nil
            nextHeading += 1
            html += "<h\(h.level)" + (id.map { " id=\"\(Self.escapeAttribute($0))\"" } ?? "") + ">" + inlines(of: h) + "</h\(h.level)>\n"
            endBlock()
        case let p as Paragraph:
            html += "<p>" + inlines(of: p) + "</p>\n"
            endBlock()
        case let q as BlockQuote:
            if let match = CalloutSyntax.match(q, in: source) {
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
            html += Self.slot(diagrams.count) + "\n"
        } else {
            html += "<pre><code>" + Self.escapeText(c.code) + "</code></pre>\n"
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
                for line in plainText(of: cell).components(separatedBy: "\n") { longest[i] = max(longest[i], line.count) }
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

    /// The inline children of `container` as HTML. `==highlight==` is found on the container's text as a whole (so it may span emphasis
    /// and links, as in the editor) and written as `<mark>` around the text inside each element it touches, which keeps the markup
    /// well nested. A bare URL in a text run outside a link becomes a link.
    private func inlines(of container: Markup) -> String {
        var offsets: [Int] = []
        var marked: [Range<Int>] = []
        var delimiters: [Range<Int>] = []
        // The highlight pattern only matters where the text has `==`, so everything else skips the flattening.
        if Self.containsEquals(container) {
            var flat = ""
            Self.flatten(container, into: &flat, offsets: &offsets)
            for m in InlineExtensions.highlight.matches(in: flat, range: NSRange(location: 0, length: flat.utf16.count)) {
                let a = m.range.location, b = NSMaxRange(m.range)
                delimiters += [a..<(a + 2), (b - 2)..<b]
                marked.append((a + 2)..<(b - 2))
            }
        }
        var unit = 0
        return render(container, offsets: offsets, marked: marked, delimiters: delimiters, unit: &unit, inLink: false)
    }

    private static func containsEquals(_ node: Markup) -> Bool {
        node.children.contains { child in
            if let t = child as? Text { return t.string.contains("==") }
            return !(child is Image) && containsEquals(child)
        }
    }

    /// The container's text as the highlight pattern sees it: text as written, a line break as `\n`, and one placeholder for anything that
    /// is not text (code, an image, inline HTML). `offsets` has the UTF-16 offset of every such unit, in the order `render` meets them.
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

    private func render(_ node: Markup, offsets: [Int], marked: [Range<Int>], delimiters: [Range<Int>], unit: inout Int, inLink: Bool) -> String {
        let tracking = !marked.isEmpty
        func isMarked(_ offset: Int) -> Bool { marked.contains { $0.contains(offset) } }
        var out = ""
        for child in node.children {
            switch child {
            case let t as Text:
                let start = tracking && unit < offsets.count ? offsets[unit] : 0
                unit += 1
                out += tracking ? highlightedRuns(t.string, start: start, marked: marked, delimiters: delimiters, linkify: !inLink) : textRun(t.string, linkify: !inLink)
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
                let inner = render(l, offsets: offsets, marked: marked, delimiters: delimiters, unit: &unit, inLink: true)
                let destination = l.destination ?? ""
                if !destination.isEmpty, LinkPolicy.isAllowedLinkDestination(destination) {
                    // The editor lower-cases a fragment before it looks the heading up, so the link says it in lower case.
                    let href = destination.hasPrefix("#") ? destination.lowercased() : destination
                    out += "<a href=\"" + Self.escapeAttribute(href) + "\"" + (l.title.map { $0.isEmpty ? "" : " title=\"" + Self.escapeAttribute($0) + "\"" } ?? "") + ">" + inner + "</a>"
                } else {
                    out += inner
                }
            case is Emphasis:
                out += "<em>" + render(child, offsets: offsets, marked: marked, delimiters: delimiters, unit: &unit, inLink: inLink) + "</em>"
            case is Strong:
                out += "<strong>" + render(child, offsets: offsets, marked: marked, delimiters: delimiters, unit: &unit, inLink: inLink) + "</strong>"
            case is Strikethrough:
                out += "<del>" + render(child, offsets: offsets, marked: marked, delimiters: delimiters, unit: &unit, inLink: inLink) + "</del>"
            default:
                out += render(child, offsets: offsets, marked: marked, delimiters: delimiters, unit: &unit, inLink: inLink)
            }
        }
        return out
    }

    /// One text node with the `==` delimiters taken out and `<mark>` around the parts inside a highlight.
    private func highlightedRuns(_ text: String, start: Int, marked: [Range<Int>], delimiters: [Range<Int>], linkify: Bool) -> String {
        let units = Array(text.utf16)
        enum Kind { case plain, mark, delimiter }
        func kind(at i: Int) -> Kind {
            let o = start + i
            if delimiters.contains(where: { $0.contains(o) }) { return .delimiter }
            return marked.contains(where: { $0.contains(o) }) ? .mark : .plain
        }
        var out = ""
        var i = 0
        while i < units.count {
            let k = kind(at: i)
            var j = i + 1
            while j < units.count, kind(at: j) == k { j += 1 }
            let run = String(decoding: units[i..<j], as: UTF16.self)
            switch k {
            case .plain: out += textRun(run, linkify: linkify)
            case .mark: out += "<mark>" + textRun(run, linkify: linkify) + "</mark>"
            case .delimiter: break
            }
            i = j
        }
        return out
    }

    /// Text, escaped, with each bare URL in it made a link (`https://…`, `www.…`) and each formula slot made the renderer's. A URL that
    /// runs into a formula is not a link, as in the editor (the formula is protected there).
    private func textRun(_ s: String, linkify: Bool) -> String {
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

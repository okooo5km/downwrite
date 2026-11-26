import Foundation
import Markdown

/// The `[TOC]` placeholder: a top-level paragraph that is exactly `[TOC]` (any ASCII letter case, up to three leading and any trailing
/// spaces or tabs). The editor shows a live table of contents card in its place and the export writes a nested list of links; both ask
/// this one recogniser.
enum TOCPlaceholder {
    /// Whether `p` is a placeholder. `source` is the text the tree was parsed from. A paragraph cmark reads as a link (`[toc]` with a
    /// `[toc]: …` definition), one that spans lines, one with an escaped bracket (`\[TOC\]`) and one inside a quote, list item or table is
    /// not.
    static func isPlaceholder(_ p: Paragraph, in source: SourceText) -> Bool {
        guard p.parent is Document, p.childCount == 1, let text = p.child(at: 0) as? Text, let r = p.range else { return false }
        guard text.string.lowercased() == "[toc]" else { return false }
        let start = source.offset(line: r.lowerBound.line, column: r.lowerBound.column)
        let end = source.offset(line: r.upperBound.line, column: r.upperBound.column)
        guard start >= 0, end <= source.length, end > start else { return false }
        let raw = source.string(NSRange(location: start, length: end - start))
        guard !raw.contains("\n"), !raw.contains("\r") else { return false }
        return raw.trimmingCharacters(in: CharacterSet(charactersIn: " \t")).lowercased() == "[toc]"
    }
}

/// A `[TOC]` placeholder in the document: its line and the line's content range (what the selection has to touch to reveal the source).
public struct TOCBlock: Equatable, Sendable {
    public var line: Int
    public var range: NSRange
}

/// The export's list for a `[TOC]` placeholder.
enum TOCHTML {
    /// `<nav class="toc">` holding a nested list of the headings (`TableOfContents` rows: depth from the hierarchy), each a link to its
    /// anchor with the title as escaped text. A heading with no anchor, or no title, is plain text. Empty for no headings.
    static func list(rows: [TOCRow], anchors: [String?]) -> String {
        guard !rows.isEmpty else { return "" }
        var out = "<nav class=\"toc\">\n<ul>\n"
        var depth = 0
        for (i, row) in rows.enumerated() {
            if i > 0 {
                if row.depth > depth {
                    out += "\n<ul>\n"
                } else {
                    out += "</li>\n"
                    while depth > row.depth { out += "</ul>\n</li>\n"; depth -= 1 }
                }
            }
            depth = row.depth
            let title = DocumentRenderer.escapeText(row.title)
            if row.id < anchors.count, let anchor = anchors[row.id], !row.title.isEmpty {
                out += "<li><a href=\"#" + DocumentRenderer.escapeAttribute(anchor) + "\">" + title + "</a>"
            } else {
                out += "<li>" + title
            }
        }
        out += "</li>\n"
        while depth > 0 { out += "</ul>\n</li>\n"; depth -= 1 }
        return out + "</ul>\n</nav>\n"
    }
}

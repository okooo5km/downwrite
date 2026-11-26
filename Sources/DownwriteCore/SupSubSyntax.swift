import Foundation

/// Subscript and superscript shorthand (`H~2~O`, `x^2^`). The editor (`MarkdownAnalyzer`) and the export (`DocumentRenderer`) both ask
/// these rules, so they cannot read the same text two ways.
///
/// A subscript is a cmark `Strikethrough` node: `~two words~` and `~~x~~` stay strikethrough, a single-tilde run without whitespace is
/// a subscript. A superscript is a pattern (`InlineExtensions.superscript`), like `==highlight==`.
enum SupSubSyntax {
    /// Whether a strikethrough whose opening run is `open` tildes long and whose source between the delimiters is `content` is a
    /// subscript: exactly one tilde, and no space, tab or line break inside.
    static func isSubscript(open: Int, content: String) -> Bool {
        guard open == 1, !content.isEmpty else { return false }
        return !content.unicodeScalars.contains { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }
    }

    /// The same question for a delimited run `range` of `src` (delimiters included), `open` tildes at each end.
    static func isSubscript(in src: SourceText, range: NSRange, open: Int) -> Bool {
        guard open == 1, range.length >= 2 * open else { return false }
        let content = NSRange(location: range.location + open, length: range.length - 2 * open)
        return isSubscript(open: open, content: src.string(content))
    }
}

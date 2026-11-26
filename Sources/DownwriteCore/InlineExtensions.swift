import Foundation

/// YAML front matter: `---` on the very first line (trailing spaces allowed), closed by the first following line that is exactly `---` or
/// `...`. The editor (`MarkdownAnalyzer`) and the exported document (`DocumentHTML`) both ask this one rule where it ends.
enum FrontMatter {
    /// The index of the line that closes the front matter, or nil if the document has none. A document of fewer than three lines never does.
    static func endLine(in src: SourceText) -> Int? {
        func content(_ line: Int) -> String {
            src.string(NSRange(location: src.lineStarts[line], length: src.lineContentEnds[line] - src.lineStarts[line]))
        }
        guard src.lineCount > 2, content(0) == "---" || content(0).hasPrefix("---") && content(0).dropFirst(3).allSatisfy({ $0 == " " }) else {
            return nil
        }
        for i in 1..<src.lineCount where content(i) == "---" || content(i) == "..." { return i }
        return nil
    }
}

/// Inline syntax that cmark does not produce on its own and that both the editor and the exported document apply to text outside code
/// and links, so the two cannot drift apart.
enum InlineExtensions {
    /// `==highlight==`: the opening `==` is not followed by a space and the closing one is not preceded by one.
    static let highlight = try! NSRegularExpression(pattern: "==(?!\\s)(.+?)(?<!\\s)==")

    /// Bare URLs (GFM "autolink literals"), which the bundled cmark build does not produce on its own.
    static let bareURL = try! NSRegularExpression(
        pattern: "(?<![\\w/@(\\[])(?:https?://|www\\.)[^\\s<>\\[\\]]*[^\\s<>\\[\\].,;:!?'\"”’)\\]*_~]")

    /// `$inline math$` and `$$display math$$`, which both the analyzer and the renderer keep other inline syntax out of.
    static let mathInline = try! NSRegularExpression(pattern: "(?<![\\\\$])\\$(?![\\s$])([^$\\n]+?)(?<![\\s\\\\])\\$(?![\\d$])")
    static let mathBlock = try! NSRegularExpression(pattern: "\\$\\$(.+?)\\$\\$", options: [.dotMatchesLineSeparators])

    /// The superscript runs in `text` (UTF-16 ranges, delimiters included), left to right and without overlap, minus any that overlap
    /// math (`$x^2^$`). A run is `^`, one or more characters that are not whitespace, `^` or the placeholder U+0001 (code, an image or
    /// raw HTML in the text), and `^`; a `^` directly after `[` (a footnote) neither opens nor closes a run, the opening `^` is not directly after `\` (an escape) or another `^`, and not
    /// at an offset in `noOpen` (the renderer's way of saying "a backslash stood here in the source": the tree has dropped it). What
    /// else may not hold a run (a bare URL, an autolink) is the caller's to leave out, because only it knows which text is a link.
    static func superscripts(in text: String, noOpen: Set<Int> = []) -> [NSRange] {
        guard text.contains("^") else { return [] }
        let u = Array(text.utf16)
        var found: [NSRange] = []
        var i = 0
        while i < u.count {
            guard u[i] == 94, !noOpen.contains(i), i == 0 || (u[i - 1] != 91 && u[i - 1] != 92 && u[i - 1] != 94) else { i += 1; continue }
            var j = i + 1
            while j < u.count, u[j] != 94, u[j] != 1, !isWhitespace(u[j]) { j += 1 }
            // A `^` directly after `[` is a footnote's: it neither opens (above) nor closes a run.
            if j > i + 1, j < u.count, u[j] == 94, u[j - 1] != 91 {
                found.append(NSRange(location: i, length: j + 1 - i))
                i = j + 1
            } else {
                i += 1
            }
        }
        guard !found.isEmpty else { return [] }
        let whole = NSRange(location: 0, length: u.count)
        var math = mathBlock.matches(in: text, range: whole).map(\.range)
        math += mathInline.matches(in: text, range: whole).map(\.range)
        return found.filter { r in !math.contains { NSIntersectionRange($0, r).length > 0 } }
    }

    /// The characters a regular expression's `\s` means.
    private static func isWhitespace(_ c: UInt16) -> Bool {
        switch c {
        case 9...13, 0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }

    /// Where a bare URL points: `www.…` gets a scheme, anything else is already one.
    static func destination(forBareURL text: String) -> String { text.hasPrefix("www.") ? "https://" + text : text }
}

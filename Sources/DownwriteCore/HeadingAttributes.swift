import Foundation

/// A heading's trailing attribute block, `{#id .class}`: the one rule the editor (`MarkdownAnalyzer`) and the export (`DocumentRenderer`,
/// through the analysis) share.
///
/// It is read from the heading's content as it stands once cmark has removed any closing `#` sequence. The block is the last brace
/// group, at the very end (trailing spaces and tabs ignored); its `{` is the first character of the content or follows a space or tab;
/// it holds one or more items separated by spaces or tabs, each `#id` (at most one) or `.class`. Anything else leaves the text as it is.
struct HeadingAttributes: Equatable, Sendable {
    var id: String?
    /// The classes in written order.
    var classes: [String]
    /// UTF-16 length of the block and the spaces and tabs before it, counted back from the end of the content (trailing spaces and tabs
    /// after the `}` are not part of it).
    var strippedLength: Int

    static func parse(_ content: String) -> HeadingAttributes? {
        let u = Array(content.unicodeScalars)
        var end = u.count
        while end > 0, isBlank(u[end - 1]) { end -= 1 }
        guard end >= 3, u[end - 1] == "}", let open = u[..<(end - 1)].lastIndex(of: "{") else { return nil }
        guard open == 0 || isBlank(u[open - 1]) else { return nil }
        let inner = u[(open + 1)..<(end - 1)]
        guard !inner.contains("}") else { return nil }

        var id: String?
        var classes: [String] = []
        var item: [Unicode.Scalar] = []
        func finish() -> Bool {
            defer { item.removeAll() }
            guard let first = item.first else { return true }
            let rest = item.dropFirst()
            guard !rest.isEmpty else { return false }
            if first == "#" {
                guard id == nil, rest.allSatisfy(isIDCharacter) else { return false }
                id = String(String.UnicodeScalarView(rest))
            } else if first == "." {
                guard isClassStart(rest.first!), rest.dropFirst().allSatisfy(isClassCharacter) else { return false }
                classes.append(String(String.UnicodeScalarView(rest)))
            } else {
                return false
            }
            return true
        }
        var seen = false
        for s in inner {
            if isBlank(s) { guard finish() else { return nil } } else { item.append(s); seen = true }
        }
        guard finish(), seen else { return nil }

        var start = open
        while start > 0, isBlank(u[start - 1]) { start -= 1 }
        let length = u[start..<end].reduce(0) { $0 + String($1).utf16.count }
        return HeadingAttributes(id: id, classes: classes, strippedLength: length)
    }

    private static func isBlank(_ s: Unicode.Scalar) -> Bool { s == " " || s == "\t" }

    private static func isIDCharacter(_ s: Unicode.Scalar) -> Bool {
        if s == "-" || s == "_" || s == "." || s == ":" { return true }
        switch s.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter,
             .nonspacingMark, .spacingMark, .enclosingMark, .decimalNumber: return true
        default: return false
        }
    }

    private static func isASCIILetter(_ s: Unicode.Scalar) -> Bool { (s.value >= 65 && s.value <= 90) || (s.value >= 97 && s.value <= 122) }
    private static func isClassStart(_ s: Unicode.Scalar) -> Bool { isASCIILetter(s) || s == "_" || s == "-" }
    private static func isClassCharacter(_ s: Unicode.Scalar) -> Bool { isClassStart(s) || (s.value >= 48 && s.value <= 57) }
}

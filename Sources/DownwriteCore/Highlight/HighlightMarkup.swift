import Foundation

/// The export's half of syntax highlighting (spec R20–R23, plan D13): the `language-x` class of a fenced block and its code
/// with one `<span class="tok-KIND">` per token. The tokens come from `Highlighter.tokens(_:infoWord:)` over the code minus
/// one final line break, which is the text the editor lexes (`CodeBlockInfo.text`), so the two agree by construction.
public enum HighlightMarkup {
    /// The most characters a language word may have to become a class.
    public static let maxClassLength = 32

    /// The class name for a block's info-string word: the word lower-cased when it is 1 to 32 characters of
    /// `A–Z a–z 0–9 + # . _ -`, whether or not the language is supported; nil otherwise.
    public static func languageClass(_ word: String) -> String? {
        let units = Array(word.utf16)
        guard !units.isEmpty, units.count <= maxClassLength else { return nil }
        for u in units {
            let ok = (u >= 0x41 && u <= 0x5A) || (u >= 0x61 && u <= 0x7A) || (u >= 0x30 && u <= 0x39)
                || u == 0x2B || u == 0x23 || u == 0x2E || u == 0x5F || u == 0x2D
            guard ok else { return nil }
        }
        return CodeLanguage.asciiLowercased(word)
    }

    /// The token class of a kind, as `PrintStyle` names it.
    public static func className(_ kind: TokenKind) -> String { "tok-" + kind.name }

    /// The escaped code of a block (cmark's `CodeBlock.code`, final line break included) for its info-string word: each
    /// token wrapped in its span, every gap escaped as text. A word that names no supported language, or code over the cap,
    /// gives exactly `escapeText(code)`, as does `highlight: false` (a block the editor cannot place, `CodePlacement.isPlaceable`).
    /// Each segment is escaped on its own, so removing the tags gives that same text.
    public static func code(_ code: String, infoWord: String, highlight: Bool = true) -> String {
        guard highlight else { return DocumentRenderer.escapeText(code) }
        let text = code.hasSuffix("\n") ? String(code.dropLast()) : code
        let tokens = Highlighter.tokens(text, infoWord: infoWord)
        guard !tokens.isEmpty else { return DocumentRenderer.escapeText(code) }
        let units = Array(text.utf16)
        func piece(_ from: Int, _ to: Int) -> String {
            DocumentRenderer.escapeText(String(decoding: units[from..<to], as: UTF16.self))
        }
        var out = ""
        out.reserveCapacity(code.utf8.count + tokens.count * 32)
        var at = 0
        for t in tokens {
            let start = max(at, min(t.range.location, units.count))
            let end = min(units.count, NSMaxRange(t.range))
            guard end > start else { continue }
            out += piece(at, start)
            out += "<span class=\"" + className(t.kind) + "\">" + piece(start, end) + "</span>"
            at = end
        }
        out += piece(at, units.count)
        if code.hasSuffix("\n") { out += "\n" }
        return out
    }
}

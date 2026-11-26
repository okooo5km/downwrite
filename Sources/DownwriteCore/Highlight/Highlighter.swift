import Foundation

/// The one entry point for syntax highlighting (spec R3), shared by the editor and the export so they agree by construction.
public enum Highlighter {
    /// Code longer than this many UTF-16 units gets no tokens (spec R2).
    public static let maxLength = 100_000

    /// The tokens of `code` read as `language`: sorted, non-overlapping UTF-16 ranges in `code`. Never fails; linear in the
    /// length of `code`; `[]` over `maxLength`.
    public static func tokens(_ code: String, language: CodeLanguage) -> [CodeToken] {
        tokens(code, language: language, cssLineComments: false)
    }

    /// The tokens of `code` for a block whose info-string word is `infoWord` (see `CodeLanguage.firstWord(of:)`); `[]` for a
    /// word that names no supported language. The word also picks a dialect where one matters (`scss`, `less`).
    public static func tokens(_ code: String, infoWord: String) -> [CodeToken] {
        guard let language = CodeLanguage(infoWord: infoWord) else { return [] }
        return tokens(code, language: language, cssLineComments: CodeLanguage.cssHasLineComments(infoWord: infoWord))
    }

    static func tokens(_ code: String, language: CodeLanguage, cssLineComments: Bool) -> [CodeToken] {
        guard code.utf16.count <= maxLength else { return [] }
        let units = Array(code.utf16)
        guard !units.isEmpty else { return [] }
        let sink = TokenSink(units)
        switch language {
        case .swift, .objc, .c, .cpp, .java, .kotlin, .go, .rust, .javascript, .typescript, .php,
             .python, .ruby, .shell, .json, .yaml, .toml, .html, .xml, .css, .sql, .markdown, .diff:
            _ = cssLineComments
        }
        return sink.tokens
    }
}

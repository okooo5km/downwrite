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
    /// word that names no supported language. The word also picks a dialect where one matters (`scss`, `less`, `console`).
    public static func tokens(_ code: String, infoWord: String) -> [CodeToken] {
        guard let language = CodeLanguage(infoWord: infoWord) else { return [] }
        return tokens(code, language: language, cssLineComments: CodeLanguage.cssHasLineComments(infoWord: infoWord),
                      console: CodeLanguage.shellIsConsole(infoWord: infoWord))
    }

    static func tokens(_ code: String, language: CodeLanguage, cssLineComments: Bool, console: Bool = false) -> [CodeToken] {
        guard code.utf16.count <= maxLength else { return [] }
        let units = Array(code.utf16)
        guard !units.isEmpty else { return [] }
        return units.withUnsafeBufferPointer { units in
            var sink = TokenSink(units)
            switch language {
            case .swift: CLikeLexer.lex(units, .swift, into: &sink)
            case .objc: CLikeLexer.lex(units, .objc, into: &sink)
            case .c: CLikeLexer.lex(units, .c, into: &sink)
            case .cpp: CLikeLexer.lex(units, .cpp, into: &sink)
            case .java: CLikeLexer.lex(units, .java, into: &sink)
            case .kotlin: CLikeLexer.lex(units, .kotlin, into: &sink)
            case .go: CLikeLexer.lex(units, .go, into: &sink)
            case .rust: CLikeLexer.lex(units, .rust, into: &sink)
            case .javascript: CLikeLexer.lex(units, .javascript, into: &sink)
            case .typescript: CLikeLexer.lex(units, .typescript, into: &sink)
            case .php: CLikeLexer.lex(units, .php, into: &sink)
            case .python: PythonLexer.lex(units, into: &sink)
            case .ruby: RubyLexer.lex(units, into: &sink)
            case .shell: ShellLexer.lex(units, console: console, into: &sink)
            case .json: JSONLexer.lex(units, into: &sink)
            case .yaml: YAMLLexer.lex(units, into: &sink)
            case .toml: TOMLLexer.lex(units, into: &sink)
            case .html: MarkupLexer.lex(units, html: true, into: &sink)
            case .xml: MarkupLexer.lex(units, html: false, into: &sink)
            case .css: CSSLexer.lex(units, lineComments: cssLineComments, into: &sink)
            case .sql: SQLLexer.lex(units, into: &sink)
            case .markdown: MarkdownLexer.lex(units, into: &sink)
            case .diff: DiffLexer.lex(units, into: &sink)
            }
            return sink.tokens
        }
    }
}

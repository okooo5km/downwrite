import Foundation

/// What a token is, for colouring. Text with no token keeps the ordinary code colour.
public enum TokenKind: UInt8, CaseIterable, Sendable {
    case comment, string, number, keyword, type, function, constant, property, tag, attribute, meta, inserted, deleted

    /// The name used in fixtures, the export's `tok-` classes and stored themes.
    public var name: String {
        switch self {
        case .comment: return "comment"
        case .string: return "string"
        case .number: return "number"
        case .keyword: return "keyword"
        case .type: return "type"
        case .function: return "function"
        case .constant: return "constant"
        case .property: return "property"
        case .tag: return "tag"
        case .attribute: return "attribute"
        case .meta: return "meta"
        case .inserted: return "inserted"
        case .deleted: return "deleted"
        }
    }

    public init?(name: String) {
        guard let k = TokenKind.allCases.first(where: { $0.name == name }) else { return nil }
        self = k
    }
}

/// One token: a UTF-16 range in the code it was lexed from, and its kind.
public struct CodeToken: Equatable, Sendable {
    public var range: NSRange
    public var kind: TokenKind
    public init(range: NSRange, kind: TokenKind) {
        self.range = range
        self.kind = kind
    }
}

/// The 23 languages Downwrite highlights. The raw value is the language's fixture name.
public enum CodeLanguage: String, CaseIterable, Sendable {
    case swift, objc, c, cpp, java, kotlin, go, rust, javascript, typescript, python, ruby, php, shell,
         json, yaml, toml, html, xml, css, sql, markdown, diff

    /// The info-string words of each language (spec R1). Compared ASCII case-insensitively.
    public static let aliases: [String: CodeLanguage] = {
        var table: [String: CodeLanguage] = [:]
        func add(_ language: CodeLanguage, _ words: String...) { for w in words { table[w] = language } }
        add(.swift, "swift")
        add(.objc, "objc", "objective-c", "objectivec", "obj-c", "m", "mm")
        add(.c, "c", "h")
        add(.cpp, "cpp", "c++", "cc", "cxx", "hpp")
        add(.java, "java")
        add(.kotlin, "kotlin", "kt", "kts")
        add(.go, "go", "golang")
        add(.rust, "rust", "rs")
        add(.javascript, "javascript", "js", "jsx", "mjs", "cjs", "node")
        add(.typescript, "typescript", "ts", "tsx")
        add(.python, "python", "py", "python3")
        add(.ruby, "ruby", "rb")
        add(.php, "php")
        add(.shell, "bash", "sh", "zsh", "shell", "console")
        add(.json, "json", "jsonc", "json5")
        add(.yaml, "yaml", "yml")
        add(.toml, "toml")
        add(.html, "html", "htm", "xhtml", "vue", "svelte")
        add(.xml, "xml", "svg", "plist", "xsd", "xsl")
        add(.css, "css", "scss", "less")
        add(.sql, "sql", "mysql", "postgresql", "postgres", "sqlite", "plsql")
        add(.markdown, "markdown", "md")
        add(.diff, "diff", "patch")
        return table
    }()

    /// The language named by an info-string word (already cut, see `firstWord(of:)`), or nil. Only ASCII letters are
    /// folded, so a look-alike such as a Cyrillic `ѕ` or the Kelvin sign never matches.
    public init?(infoWord: String) {
        guard let language = CodeLanguage.aliases[CodeLanguage.asciiLowercased(infoWord)] else { return nil }
        self = language
    }

    /// The first word of an info string, cut at a space, tab or `{` as the analyzer and the renderer cut it, lower-cased in ASCII.
    public static func firstWord(of info: String) -> String {
        let word = info.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "{" }).first.map(String.init) ?? ""
        return asciiLowercased(word)
    }

    /// `true` for the CSS words whose dialect has `//` line comments (`scss`, `less`).
    static func cssHasLineComments(infoWord: String) -> Bool {
        let w = asciiLowercased(infoWord)
        return w == "scss" || w == "less"
    }

    /// `true` for `console`, a transcript of a shell session: its output lines are not shell, so a quote there (`Don't`)
    /// closes at the end of its line instead of running on (verifier finding P3).
    static func shellIsConsole(infoWord: String) -> Bool {
        asciiLowercased(infoWord) == "console"
    }

    static func asciiLowercased(_ s: String) -> String {
        var units = Array(s.utf16)
        for i in units.indices where units[i] >= 0x41 && units[i] <= 0x5A { units[i] += 0x20 }
        return String(decoding: units, as: UTF16.self)
    }

    static func asciiUppercased(_ s: String) -> String {
        var units = Array(s.utf16)
        for i in units.indices where units[i] >= 0x61 && units[i] <= 0x7A { units[i] -= 0x20 }
        return String(decoding: units, as: UTF16.self)
    }
}

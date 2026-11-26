import Foundation
import Markdown

/// The callout types: GitHub's five, then Obsidian's (C1). Each has a name (its raw value) and may have aliases.
public enum CalloutKind: String, CaseIterable, Sendable {
    case note, tip, important, warning, caution
    case abstract, info, todo, success, question, failure, danger, bug, example, quote

    /// GitHub's five, which keep their own colours and are told apart by colour alone.
    public static let github: [CalloutKind] = [.note, .tip, .important, .warning, .caution]

    /// The name shown on the marker line, in the export and in the announcement: "Note", "Question" (also for `[!faq]`) …
    public var title: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// Other words for a kind. Obsidian's, plus `hint` (tip) and `attention` (warning); in Obsidian `important` and `caution` are
    /// aliases too, but GitHub makes them kinds of their own, and Downwrite keeps GitHub's reading.
    static let aliases: [(name: String, kind: CalloutKind)] = [
        ("hint", .tip), ("attention", .warning), ("summary", .abstract), ("tldr", .abstract), ("check", .success), ("done", .success),
        ("help", .question), ("faq", .question), ("fail", .failure), ("missing", .failure), ("error", .danger), ("cite", .quote),
    ]

    /// Every word that names a kind, as UTF-16 units: the kinds' own names, then the aliases.
    private static let words: [(units: [UInt16], kind: CalloutKind)] =
        allCases.map { (Array($0.rawValue.utf16), $0) } + aliases.map { (Array($0.name.utf16), $0.kind) }

    /// `"note"`, `"NOTE"`, `"Note"`, `"faq"` …: the word between `[!` and `]`, in any ASCII letter case.
    public init?(marker: String) {
        self.init(units: Array(marker.utf16)[...])
    }

    /// Case-insensitive on UTF-16 units and ASCII only (no Foundation folding), so Linux and macOS agree and a dotless ı or a
    /// Kelvin sign is not a letter of the name.
    init?(units: ArraySlice<UInt16>) {
        for word in CalloutKind.words {
            guard units.count == word.units.count else { continue }
            var same = true
            for (u, n) in zip(units, word.units) where (u >= 65 && u <= 90 ? u + 32 : u) != n { same = false; break }
            if same { self = word.kind; return }
        }
        return nil
    }
}

/// What the shared recogniser found in a block quote that is a callout (offsets are UTF-16 in the text it was given).
struct CalloutMatch: Equatable {
    var kind: CalloutKind
    /// The line the marker is on (0-based). Not always the quote's first line: `>` / `> [!NOTE]` / `> body` is a callout.
    var markerLine: Int
    /// `[!TYPE]`, its fold sign if any, and the spaces and tabs after it, up to the title or the end of the line's content. This is
    /// what hides.
    var markerRange: NSRange
    /// The title: the rest of the marker line, trimmed at both ends; nil when there is none.
    var titleRange: NSRange?
}

/// The one rule for "is this block quote a callout", used by the analyzer (the editor) and the renderer (the export), so the
/// two agree on what a callout is (the export leaves footnote definitions' lines blank, as the analyzer's own parse does, and
/// protects other `[^x]:` lines as the analyzer masks them, so both read the same block structure). cmark does the Markdown work (block structure, indentation, reference definitions); this reads the source
/// only where the tree cannot tell (a trailing hard break, the exact characters of the marker).
enum CalloutSyntax {
    private static let openBracket: UInt16 = 91, bang: UInt16 = 33, closeBracket: UInt16 = 93, greater: UInt16 = 62
    private static let plus: UInt16 = 43, minus: UInt16 = 45

    /// The callout `quote` is, or nil. `src` must be the text the quote was parsed from.
    ///
    /// - It is top level: its parent is the document (not another quote, a list item or a table cell).
    /// - Its first block is a paragraph that starts with plain text, which is how cmark reports `[!NOTE]` (a reference named
    ///   `!note` turns it into a link; `**[!NOTE]**`, a heading or an indented code block start with another node).
    /// - At the paragraph's first character the source reads `[!`, a name or alias from `CalloutKind`, `]`, optionally one fold
    ///   sign `+` or `-` (accepted, part of the marker, and the callout is shown open), then the end of the line or a space or tab.
    ///   This rules out `:`, `\`, `+x` and the like, and it also guards against a column cmark reports differently than expected:
    ///   an offset that does not hold `[` is a plain quote, never a wrong hide.
    /// - Something follows the marker: a title, a second block, or more lines in the paragraph.
    static func match(_ quote: BlockQuote, in src: SourceText) -> CalloutMatch? {
        guard quote.parent is Document,
              let paragraph = quote.child(at: 0) as? Paragraph,
              paragraph.child(at: 0) is Text else { return nil }

        // Where the paragraph starts. cmark-gfm gives the paragraph no source range when its table extension splits it off from a table
        // right below (`> [!NOTE]` then `> | a | b |`); then it is the first content of the quote itself.
        let p: Int
        if let start = paragraph.range?.lowerBound {
            p = src.offset(line: start.line, column: start.column)
        } else if let first = firstContent(of: quote, in: src) {
            p = first
        } else {
            return nil
        }
        let line = src.lineIndex(containing: p)
        let end = src.lineContentEnds[line]
        guard p + 2 < end, src.units[p] == openBracket, src.units[p + 1] == bang else { return nil }
        var q = p + 2
        while q < end, isASCIILetter(src.units[q]) { q += 1 }
        guard q < end, src.units[q] == closeBracket,
              let kind = CalloutKind(units: src.units[(p + 2)..<q]) else { return nil }
        var after = q + 1
        if after < end, src.units[after] == plus || src.units[after] == minus { after += 1 }
        guard after == end || src.isSpaceOrTab(after) else { return nil }

        var titleStart = after
        while titleStart < end, src.isSpaceOrTab(titleStart) { titleStart += 1 }
        var titleEnd = end
        while titleEnd > titleStart, src.isSpaceOrTab(titleEnd - 1) { titleEnd -= 1 }
        let title = titleStart < titleEnd ? NSRange(location: titleStart, length: titleEnd - titleStart) : nil

        guard title != nil || quote.childCount > 1 || paragraph.childCount > 1 else { return nil }
        return CalloutMatch(kind: kind, markerLine: line, markerRange: NSRange(location: p, length: titleStart - p), titleRange: title)
    }

    /// The offset of the first character after the quote's `>` prefixes that is not a space or tab, scanning from the quote's first line
    /// (blank `>` lines are skipped): the start of the quote's first block. Nil when a line does not start with `>`, or there is none.
    private static func firstContent(of quote: BlockQuote, in src: SourceText) -> Int? {
        guard let start = quote.range?.lowerBound, start.line >= 1 else { return nil }
        var line = start.line - 1
        while line < src.lineCount {
            let end = src.lineContentEnds[line]
            var p = src.lineStarts[line]
            var spaces = 0
            while p < end, src.units[p] == 32, spaces < 3 { p += 1; spaces += 1 }
            guard p < end, src.units[p] == greater else { return nil }
            p += 1
            while p < end, src.isSpaceOrTab(p) { p += 1 }
            if p < end { return p }
            line += 1
        }
        return nil
    }

    private static func isASCIILetter(_ u: UInt16) -> Bool { (u >= 65 && u <= 90) || (u >= 97 && u <= 122) }
}

public extension Palette {
    /// The colour of a callout's bar, icon, type name and title on this page. Pure, opaque, and a function of the page and the
    /// text colour only, so no stored theme needs a new field and imported themes get callouts too.
    ///
    /// The kind's own hue is mixed 15 % toward the text colour (so it sits in the page's tone), then moved toward white or
    /// black, whichever the page is further from, until it has at least 4.5:1 against the page. Either pole has at least 4.58:1
    /// on any page, so the floor holds for every page, including random imported ones. On the six built-in themes GitHub's five
    /// colours are also at least ΔE*ab 25 apart (`ThemeCatalogTests`); on an imported page near luminance 0.18 they can converge,
    /// and the icon and the type name still tell them apart.
    func calloutColor(_ kind: CalloutKind) -> RGBA {
        kind.hue.mixed(with: text, 0.15)
            .ensuringContrast(4.5, against: background, toward: VSCodeTheme.bestPole(for: background))
    }
}

private extension CalloutKind {
    /// Downwrite's own hues (blue, green, purple, amber, red, then teal, orange and grey for the Obsidian kinds that have their own);
    /// not taken from any third-party palette. Kinds share a hue as they do in Obsidian.
    var hue: RGBA {
        switch self {
        case .note, .info, .todo: return RGBA(hex: 0x2978E0)
        case .tip, .success: return RGBA(hex: 0x29AE55)
        case .important, .example: return RGBA(hex: 0x8F51D6)
        case .warning: return RGBA(hex: 0xF59F0A)
        case .caution, .failure, .danger, .bug: return RGBA(hex: 0xE42532)
        case .abstract: return RGBA(hex: 0x0E9FB5)
        case .question: return RGBA(hex: 0xE8790C)
        case .quote: return RGBA(hex: 0x7D8590)
        }
    }
}

import AppKit
import DownwriteCore

/// The editor's half of syntax highlighting (spec R7–R14, plan D6–D8), owned by `MarkdownStyler`.
///
/// `prepare` brings the per-line token table up to date with an analysis: only when the analysis's code blocks differ from the
/// ones it last built from, and then through `HighlightCache`, which lexes only blocks whose (language, code) it has not seen.
/// A caret move, or an edit that leaves every block as it was, does neither. `apply` colours the token pieces of one line; the
/// colours are one cached `NSColor` per kind, built from the palette's `tokens` and dropped when the palette changes, so a
/// restyle that changes nothing writes nothing (`StyleDiff` compares by value) and a theme switch repaints without lexing.
/// Comments are colour only: an italic monospaced font changes the width of some fallback characters (D8).
final class CodeHighlighting {
    let cache: HighlightCache
    private var blocks: [CodeBlockInfo] = []
    private(set) var highlights = CodeHighlights()
    private var colors: [NSColor] = []

    /// The palette whose token colours are applied. Setting it drops the colour table (not the tokens).
    var palette: Palette { didSet { colors.removeAll() } }

    init(palette: Palette, cache: HighlightCache = HighlightCache()) {
        self.palette = palette
        self.cache = cache
    }

    /// How many times the lexer has run (the R10 tests count it).
    var lexRuns: Int { cache.lexRuns }

    /// Brings the token table up to date with `analysis`.
    func prepare(_ analysis: MarkdownAnalysis) {
        guard !HighlightCache.sameBlocks(analysis.codeBlocks, blocks) else { return }   // exact in code units (P2)
        blocks = analysis.codeBlocks
        highlights = cache.highlights(for: blocks)
    }

    /// Adds the token colours of document line `index` (whose range is `range`) to `storage`.
    func apply(line index: Int, range: NSRange, storage: NSTextStorage) {
        guard !highlights.isEmpty else { return }
        let pieces = highlights[line: index]
        guard !pieces.isEmpty else { return }
        for piece in pieces {
            let r = NSIntersectionRange(piece.range, range)
            guard r.length > 0, NSMaxRange(r) <= storage.length else { continue }
            storage.addAttribute(.foregroundColor, value: color(piece.kind), range: r)
        }
    }

    /// The cached colour of a kind for the current palette.
    func color(_ kind: TokenKind) -> NSColor {
        if colors.isEmpty {
            let tokens = palette.tokens
            colors = TokenKind.allCases.map { tokens[$0].nsColor }
        }
        return colors[Int(kind.rawValue)]
    }
}

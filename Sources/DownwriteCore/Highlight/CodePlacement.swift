import Foundation
import Markdown

/// Where the lines of a fenced block's code sit in the document (spec R6, plan "Probe" and D6).
///
/// cmark's `CodeBlock.code` is the block's lines with a prefix removed (quote markers, the fence's indentation, a list
/// item's content indent), except that a tab the prefix only partly consumed becomes spaces. So code line *i*, which is
/// always on document line `firstLine + 1 + i`, is placed at the end of that line's content exactly when it is a suffix of
/// it; when it is not (the tab cases), the block cannot be placed line for line and gets no tokens.
public enum CodePlacement {
    /// The UTF-16 offset in the document where each line of `text` (cmark's code minus one final line break, split at `\n`)
    /// starts, or nil when one of them is not a suffix of its document line's content, or the block has fewer lines than
    /// its code (defensive; cmark never skips a line inside a fence). Empty code lines past `lastLine` are allowed: an
    /// unclosed block's code keeps the empty lines at the end of the document, while the analyzer's block stops before them.
    static func lineStarts(text: String, firstLine: Int, lastLine: Int, in src: SourceText) -> [Int]? {
        let code = Array(text.utf16)
        var starts: [Int] = []
        var lineStart = 0
        var line = firstLine + 1
        var i = 0
        while true {
            guard i == code.count || code[i] == 10 else { i += 1; continue }
            let length = i - lineStart
            guard line < src.lineCount else { return nil }
            // An unclosed block that ends in empty lines: cmark's code keeps them, the analyzer's block stops at the last
            // non-blank line. An empty code line holds no token, so past the block it only needs to exist.
            guard line <= lastLine || length == 0 else { return nil }
            let contentStart = src.lineStarts[line], contentEnd = src.lineContentEnds[line]
            guard contentEnd - contentStart >= length else { return nil }
            let start = contentEnd - length
            var k = 0
            while k < length, src.units[start + k] == code[lineStart + k] { k += 1 }
            guard k == length else { return nil }
            starts.append(start)
            if i == code.count { return starts }
            i += 1
            lineStart = i
            line += 1
        }
    }

    /// Whether the export may highlight `c`, a block of the text `src` was made from: exactly when the editor can place it
    /// (`lineStarts` on the same lines the analyzer gives the block), so a block the editor shows plain, such as one under a
    /// `>\t` prefix, is plain in print and HTML too (review finding 4). `text` is the block's code minus one final line break.
    static func isPlaceable(_ c: CodeBlock, text: String, in src: SourceText) -> Bool {
        guard let r = c.range, !text.isEmpty else { return false }
        let start = src.offset(line: r.lowerBound.line, column: r.lowerBound.column)
        let end = src.offset(line: r.upperBound.line, column: r.upperBound.column)
        let first = src.lineIndex(containing: start)
        let last = max(first, src.lineIndex(containing: max(start, end - 1)))
        return lineStarts(text: text, firstLine: first, lastLine: last, in: src) != nil
    }

    /// The UTF-16 offset in `text` where each of its `\n`-separated lines starts.
    static func codeLineStarts(_ text: String) -> [Int] {
        var starts = [0]
        var i = 0
        for u in text.utf16 {
            i += 1
            if u == 10 { starts.append(i) }
        }
        return starts
    }
}

/// The tokens of the current analysis's code blocks in document coordinates, by document line (plan D6). A token that
/// spans line breaks is split into one piece per line, so a piece never covers a quote's `> ` or a list indent, which lie
/// before the placed code; empty pieces (a line break alone) are dropped.
public struct CodeHighlights: Equatable, Sendable {
    /// Document line index → the token pieces on that line, sorted, as document ranges.
    public private(set) var lines: [Int: [CodeToken]] = [:]

    public init() {}

    /// The pieces on document line `line`, in order; empty for a line with none.
    public subscript(line line: Int) -> [CodeToken] { lines[line] ?? [] }

    public var isEmpty: Bool { lines.isEmpty }

    /// Adds `tokens` (ranges in `block.text`) at the block's placed lines. A block without `lineStarts` adds nothing.
    public mutating func add(_ tokens: [CodeToken], of block: CodeBlockInfo) {
        guard let starts = block.lineStarts, !tokens.isEmpty else { return }
        let codeStarts = CodePlacement.codeLineStarts(block.text)
        let codeLength = block.text.utf16.count
        guard codeStarts.count == starts.count else { return }
        var i = 0                                                        // code line of the current piece
        for token in tokens {
            var p = token.range.location
            let end = min(NSMaxRange(token.range), codeLength)
            while p < end {
                if p < codeStarts[i] { i = 0 }                               // an unsorted list (a test's lexer)
                while i + 1 < codeStarts.count, codeStarts[i + 1] <= p { i += 1 }
                let lineEnd = i + 1 < codeStarts.count ? codeStarts[i + 1] - 1 : codeLength   // before its `\n`
                let pieceEnd = min(end, lineEnd)
                if pieceEnd > p {
                    let location = starts[i] + (p - codeStarts[i])
                    lines[block.firstLine + 1 + i, default: []].append(CodeToken(range: NSRange(location: location, length: pieceEnd - p), kind: token.kind))
                }
                p = pieceEnd == lineEnd ? lineEnd + 1 : pieceEnd
            }
        }
    }
}

/// Tokens per code block, kept by info word and code text (spec R10, plan D6). A pass (`highlights(for:)`) keeps exactly
/// the entries it used and drops the rest, so the cache holds only what the current document needs; text that comes back
/// later (an undo of a block edit) is lexed once more. `lexRuns` counts lexer calls; `lexer` is the test seam.
public final class HighlightCache {
    /// A block's info word and code. Equal only when the code is the same code units: `String`'s `==` is canonical
    /// equivalence, under which `é` (U+00E9) and `e` + U+0301 are one string, though their tokens' UTF-16 offsets differ
    /// (verifier finding P2). The hash stays `String`'s, which is consistent with the stricter equality.
    public struct Key: Hashable, Sendable {
        public var language: String
        public var text: String

        public static func == (a: Key, b: Key) -> Bool {
            a.language == b.language && HighlightCache.sameUnits(a.text, b.text)
        }

        public func hash(into hasher: inout Hasher) {
            hasher.combine(language)
            hasher.combine(text)
        }
    }

    /// Whether `a` and `b` are the same code units, not merely canonically equivalent. Same scalars means same UTF-8 bytes and
    /// same UTF-16 units; the UTF-8 view of a native string is its storage, so this is a byte comparison.
    public static func sameUnits(_ a: String, _ b: String) -> Bool {
        a.utf8.count == b.utf8.count && a.utf8.elementsEqual(b.utf8)
    }

    /// Whether two lists of code blocks are equal and every block's code is the same code units (see `sameUnits`).
    /// `CodeBlockInfo`'s own `==` compares `text` by canonical equivalence.
    public static func sameBlocks(_ a: [CodeBlockInfo], _ b: [CodeBlockInfo]) -> Bool {
        a == b && zip(a, b).allSatisfy { sameUnits($0.text, $1.text) }
    }

    /// How many times the lexer has run.
    public private(set) var lexRuns = 0
    /// Lexes a block's code for its info word.
    public var lexer: (_ code: String, _ infoWord: String) -> [CodeToken]
    private var entries: [Key: [CodeToken]] = [:]

    public init(lexer: @escaping (_ code: String, _ infoWord: String) -> [CodeToken] = { Highlighter.tokens($0, infoWord: $1) }) {
        self.lexer = lexer
    }

    /// Number of blocks' tokens kept.
    public var count: Int { entries.count }

    /// Whether a block can be highlighted at all: a supported language, placed line for line, within the length cap.
    public static func isHighlightable(_ block: CodeBlockInfo) -> Bool {
        block.lineStarts != nil && CodeLanguage(infoWord: block.language) != nil && block.text.utf16.count <= Highlighter.maxLength
    }

    /// The tokens of every highlightable block in `blocks`, placed in the document. Lexes only blocks whose (language, text)
    /// the previous pass did not have; keeps only this pass's entries.
    public func highlights(for blocks: [CodeBlockInfo]) -> CodeHighlights {
        var kept: [Key: [CodeToken]] = [:]
        var result = CodeHighlights()
        for block in blocks where HighlightCache.isHighlightable(block) {
            let key = Key(language: block.language, text: block.text)
            let tokens: [CodeToken]
            if let hit = kept[key] ?? entries[key] {
                tokens = hit
            } else {
                lexRuns += 1
                tokens = lexer(block.text, block.language)
            }
            kept[key] = tokens
            result.add(tokens, of: block)
        }
        entries = kept
        return result
    }
}

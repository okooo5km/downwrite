import Foundation

/// `:shortcode:` emoji (E1, E2): the one recogniser. The analyzer runs `shortcodes(in:)` over the inline text it already scans for its
/// other extensions (code, link destinations and inline HTML masked) and records an `EmojiSpan` per hit; the export does not decide
/// anything of its own, it substitutes the analyzer's spans into the text before parsing (`substituting(_:spans:)`), so the editor and
/// the export agree by construction (plan D3).
public enum Emoji {
    /// gemoji's aliases (`EmojiTable`, generated), parsed on first use. Swift initialises a static `let` once and thread-safely.
    static let table: [String: String] = {
        var out: [String: String] = [:]
        out.reserveCapacity(EmojiTable.aliasCount)
        for line in EmojiTable.data.split(separator: "\n", omittingEmptySubsequences: true) {
            guard let tab = line.firstIndex(of: "\t") else { continue }
            out[String(line[..<tab])] = String(line[line.index(after: tab)...])
        }
        return out
    }()

    private static let colon: UInt16 = 58, backslash: UInt16 = 92

    /// A unit a gemoji name may hold: `a`–`z`, `0`–`9`, `_`, `+`, `-`.
    static func isNameUnit(_ u: UInt16) -> Bool {
        (u >= 97 && u <= 122) || (u >= 48 && u <= 57) || u == 95 || u == 43 || u == 45
    }

    private static func isASCIIAlphanumeric(_ u: UInt16) -> Bool {
        (u >= 65 && u <= 90) || (u >= 97 && u <= 122) || (u >= 48 && u <= 57)
    }

    /// Every shortcode in `units`, in order, with UTF-16 ranges relative to `units.startIndex`. One forward pass that stops only at a
    /// colon; at most one dictionary lookup per candidate.
    ///
    /// - The unit before the opening `:` is not an ASCII letter or digit, and an odd run of backslashes before it escapes it.
    /// - The name is one to `EmojiTable.maxNameLength` name units, then a closing `:`, then a unit that is not an ASCII letter or digit.
    /// - A miss resumes at the closing colon (it may open the next one); a hit resumes after it, so `:smile::smile:` is two.
    static func shortcodes(in array: [UInt16]) -> [(range: NSRange, emoji: String)] {
        // (A concrete buffer, not a generic collection: the analysis runs this over every paragraph on every keystroke.)
        array.withUnsafeBufferPointer { shortcodes(inBuffer: $0) }
    }

    private static func shortcodes(inBuffer units: UnsafeBufferPointer<UInt16>) -> [(range: NSRange, emoji: String)] {
        var out: [(range: NSRange, emoji: String)] = []
        let start = 0, end = units.count
        guard units.contains(colon) else { return out }
        var i = start
        while i < end {
            guard units[i] == colon else { i += 1; continue }
            // The opening colon's left side.
            if i > start {
                let before = units[i - 1]
                if isASCIIAlphanumeric(before) { i += 1; continue }
                if before == backslash {
                    var run = 0, k = i - 1
                    while k >= start, units[k] == backslash { run += 1; k -= 1 }
                    if run % 2 == 1 { i += 1; continue }
                }
            }
            // The name.
            var j = i + 1
            while j < end, j - i - 1 < EmojiTable.maxNameLength, isNameUnit(units[j]) { j += 1 }
            guard j < end, units[j] == colon else { i = max(i + 1, j); continue }
            guard j > i + 1 else { i = j; continue }
            if j + 1 < end, isASCIIAlphanumeric(units[j + 1]) { i = j; continue }
            let name = String(decoding: UnsafeBufferPointer(rebasing: units[(i + 1)..<j]), as: UTF16.self)
            if let emoji = table[name] {
                out.append((NSRange(location: i - start, length: j + 1 - i), emoji))
                i = j + 1
            } else {
                i = j
            }
        }
        return out
    }

    /// `text` with every recorded shortcode replaced by its emoji, in one forward pass (replacing in place from the end moved the rest of
    /// the text once per shortcode). Spans that overlap one already taken, or run past the end, are left as they are.
    public static func substituting(_ text: String, spans: [EmojiSpan]) -> String {
        guard !spans.isEmpty else { return text }
        let units = Array(text.utf16)
        var out: [UInt16] = []
        out.reserveCapacity(units.count)
        var p = 0
        for span in spans.sorted(by: { $0.range.location < $1.range.location }) {
            let a = span.range.location, b = NSMaxRange(span.range)
            guard a >= p, b <= units.count else { continue }
            out += units[p..<a]
            out += span.emoji.utf16
            p = b
        }
        out += units[p...]
        return String(decoding: out, as: UTF16.self)
    }
}

/// A shortcode the editor shows as an emoji while the selection does not touch it (its marker has the same range).
public struct EmojiSpan: Equatable, Sendable {
    /// The whole `:name:`, in UTF-16 offsets of the document.
    public var range: NSRange
    /// The emoji it stands for.
    public var emoji: String

    public init(range: NSRange, emoji: String) {
        self.range = range
        self.emoji = emoji
    }
}

import Foundation

/// `:shortcode:` emoji: gemoji's names (E7).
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

    /// A unit a gemoji name may hold: `a`–`z`, `0`–`9`, `_`, `+`, `-`.
    static func isNameUnit(_ u: UInt16) -> Bool {
        (u >= 97 && u <= 122) || (u >= 48 && u <= 57) || u == 95 || u == 43 || u == 45
    }
}

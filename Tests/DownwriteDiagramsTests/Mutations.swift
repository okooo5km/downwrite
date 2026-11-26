import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Darwin)
import Darwin
#endif

/// The calling thread's CPU time in seconds (CLAUDE.md: waiting for a core does not count, so ratios hold on a slow
/// runner).
func threadCPUSeconds() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
    return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
}

/// SplitMix64: a fixed, portable sequence (no `SystemRandomNumberGenerator`).
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// 0..<n, without the modulo bias mattering for a test (n is small).
    mutating func below(_ n: Int) -> Int { n <= 1 ? 0 : Int(next() % UInt64(n)) }
}

/// Broken sources made from the fixtures (spec R9): line deletions, duplications and swaps, and insertions of random
/// bytes and scalars (brackets, quotes, arrows, CJK, emoji, control characters, very long tokens), deletions of
/// character ranges, truncations and replacements, one to four per source.
enum Mutator {
    static let pieces: [String] = [
        "[", "]", "(", ")", "{", "}", "<", ">", "|", "\"", "'", "`", ";", ":", ",", "&", "#", "%%", "\\", "/", "*",
        "-->", "---", "-.->", "==>", "--x", "->>", "-->>", "||--o{", "}o--|{", "<|--", "*--", "o--", "..>", "[*]",
        "subgraph X", "end", "}", "state S {", "class C {", "loop", "alt x", "else", "Note over A,B: n", "activate Q",
        "deactivate Q", "x-axis [a, b]", "bar [1, 2, 3]", "line [", "y-axis 0 --> ", "direction LR", "classDef c fill:#f00",
        "style A fill:url(x)", "linkStyle 99 stroke:red", "&lt;", "&#", "&amp;", "<br>", "<br/>", "\\n", "\n", "\n\n",
        "\t", "\r", "\r\n", "\u{0}", "\u{7}", "\u{1B}", "\u{7F}", "\u{85}", "\u{2028}", "\u{200B}", "\u{200F}", "\u{FEFF}",
        "\u{301}", "\u{E000}", "\u{FFFD}", "中文", "日本語", "한국어", "🙂", "👨‍👩‍👧", "🏳️‍🌈", "é", "ß", "Ω", "ſ", "K",
        "-1e309", "1e400", "NaN", "-0", "999999999999999999999", "0.000001", "-", "+", "=", "onerror=", "javascript:",
    ]

    static func mutate(_ source: String, _ rng: inout SplitMix64) -> String {
        var s = source
        for _ in 0..<(1 + rng.below(4)) { s = once(s, &rng) }
        return s
    }

    static func once(_ source: String, _ rng: inout SplitMix64) -> String {
        var lines = source.components(separatedBy: "\n")
        let chars = Array(source)
        switch rng.below(9) {
        case 0 where lines.count > 1:  // delete a line
            lines.remove(at: rng.below(lines.count))
            return lines.joined(separator: "\n")
        case 1:  // duplicate a line (sometimes many times)
            let i = rng.below(lines.count)
            let times = rng.below(5) == 0 ? 1 + rng.below(8) : 1
            lines.insert(contentsOf: Array(repeating: lines[i], count: times), at: i)
            return lines.joined(separator: "\n")
        case 2 where lines.count > 1:  // swap two lines
            lines.swapAt(rng.below(lines.count), rng.below(lines.count))
            return lines.joined(separator: "\n")
        case 3:  // insert a piece
            let at = rng.below(chars.count + 1)
            return String(chars[..<at]) + pieces[rng.below(pieces.count)] + String(chars[at...])
        case 4:  // insert random bytes, read as UTF-8 with repair
            let at = rng.below(chars.count + 1)
            let bytes = (0..<(1 + rng.below(6))).map { _ in UInt8(truncatingIfNeeded: rng.next()) }
            return String(chars[..<at]) + String(decoding: bytes, as: UTF8.self) + String(chars[at...])
        case 5:  // a very long token
            let at = rng.below(chars.count + 1)
            let token = String(repeating: ["x", "中", "-", "[", "a b "][rng.below(5)], count: 200 + rng.below(3_000))
            return String(chars[..<at]) + token + String(chars[at...])
        case 6 where !chars.isEmpty:  // delete a range
            let a = rng.below(chars.count), b = min(chars.count, a + 1 + rng.below(12))
            return String(chars[..<a]) + String(chars[b...])
        case 7 where !chars.isEmpty:  // truncate
            return String(chars[..<rng.below(chars.count)])
        case 8 where !chars.isEmpty:  // replace one character with a random scalar
            let i = rng.below(chars.count)
            let scalar = Unicode.Scalar(UInt32(rng.below(0x3_0000))).map(String.init) ?? "?"
            return String(chars[..<i]) + scalar + String(chars[(i + 1)...])
        default:
            return source + "\n" + pieces[rng.below(pieces.count)]
        }
    }
}

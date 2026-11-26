import Foundation

// Text widths for the diagram layouts (spec R7, plan D7).
//
// The vendored measurer (`original_src_text_metrics.measureTextWidth`) asks `em(of:…)` for a line's width in em:
// characters the bundled Inter subset covers get Inter's own advance at the nearest table weight, plus the kerning
// CoreText applies between two printable ASCII characters; everything else is drawn in a fallback font and keeps a
// heuristic (full-width = upstream's two units, an emoji `emojiEm`, any other uncovered character upstream's one unit at
// `uncoveredRatio`, combining marks nothing). The caller multiplies by `margin`. Nothing here reads a font, the locale
// or ICU, so a width is the same on macOS and Linux.
enum TextWidths {
    /// The spec's 6 % margin over the summed advances.
    static let margin = 1.06

    /// An emoji, in em before the margin. Apple Color Emoji draws (size + 4 pt) wide: 1.31 em at 13 pt, 1.36 em at
    /// 11 pt, 1.4 em at 10 pt; with the margin this covers 10 pt and up. Upstream's two units (1.08 to 1.2 em) did not.
    static let emojiEm = 1.32

    /// The em per unit for a character Inter does not cover and that is not full-width (Greek, Cyrillic, …): the
    /// heaviest of upstream's ratios at every weight, because the fallback font's width does not follow the weight's
    /// ratio (the system font's lowercase Cyrillic is about 0.58 em, more than 400's 0.54 × 1.06).
    static let uncoveredRatio = 0.60

    /// The width of one line in em, before the margin. `baseRatio` is upstream's em per unit for the weight, `units` its
    /// per-character units (`getCharWidth`).
    static func em(of text: String, fontWeight: Int, baseRatio: Double, units: (Character) -> Double) -> Double {
        let w = weightIndex(fontWeight)
        var total = 0.0
        var previousASCII: UInt16?
        for char in text {
            let ascii = printableASCII(char)
            if let advance = interAdvance(char, weightIndex: w) {
                total += advance
                if let first = previousASCII, let second = ascii { total += kerning(first, second, weightIndex: w) }
            } else if isEmoji(char) {
                total += emojiEm
            } else {
                let u = units(char)
                total += u * (u >= 2 ? baseRatio : uncoveredRatio)
            }
            previousASCII = ascii
        }
        return total
    }

    /// Index into `InterWidths.advances` of the table weight nearest to `fontWeight` (a tie goes to the heavier, wider
    /// face; below 400 is 400, above 700 is 700).
    static func weightIndex(_ fontWeight: Int) -> Int {
        var best = 0
        for (index, weight) in InterWidths.weights.enumerated()
        where abs(weight - fontWeight) <= abs(InterWidths.weights[best] - fontWeight) {
            best = index
        }
        return best
    }

    /// Inter's advance for the character in em, or nil when the bundled subset does not cover it. The character's first
    /// scalar decides, as in upstream's `getCharWidth`; a character asking for emoji presentation (U+FE0F) is never
    /// Inter's.
    static func interAdvance(_ char: Character, fontWeight: Int) -> Double? {
        interAdvance(char, weightIndex: weightIndex(fontWeight))
    }

    static func interAdvance(_ char: Character, weightIndex w: Int) -> Double? {
        let scalars = char.unicodeScalars
        guard let first = scalars.first, !scalars.contains("\u{FE0F}"),
              let index = tableIndex(first.value) else { return nil }
        return InterWidths.advances[w][index] / 1000
    }

    /// The character's code if it is one printable ASCII scalar (U+0020 to U+007E), the range kerning is recorded for.
    static func printableASCII(_ char: Character) -> UInt16? {
        let scalars = char.unicodeScalars
        guard scalars.count == 1, let value = scalars.first?.value, (0x20...0x7E).contains(value) else { return nil }
        return UInt16(value)
    }

    /// Inter's kerning between two printable ASCII characters at a table weight, in em (0 for most pairs).
    static func kerning(_ first: UInt16, _ second: UInt16, weightIndex w: Int) -> Double {
        let key = first << 8 | second
        let pairs = InterWidths.kernPairs[w]
        var low = 0, high = pairs.count - 1
        while low <= high {
            let mid = (low + high) / 2
            if pairs[mid] == key { return InterWidths.kernValues[w][mid] / 1000 }
            if pairs[mid] < key { low = mid + 1 } else { high = mid - 1 }
        }
        return 0
    }

    /// Position of `code` in `InterWidths.codePoints` (binary search; the list is ascending).
    static func tableIndex(_ code: UInt32) -> Int? {
        let codes = InterWidths.codePoints
        var low = 0, high = codes.count - 1
        while low <= high {
            let mid = (low + high) / 2
            if codes[mid] == code { return mid }
            if codes[mid] < code { low = mid + 1 } else { high = mid - 1 }
        }
        return nil
    }

    /// Whether any scalar of the character is an emoji: Extended_Pictographic or Emoji_Presentation in Unicode 15.1
    /// (`emoji-data.txt`, https://www.unicode.org/Public/15.1.0/ucd/emoji/emoji-data.txt), the two properties
    /// upstream's ICU expression `[\p{Emoji_Presentation}\p{Extended_Pictographic}]` matched. A fixed table, so the
    /// answer does not follow the ICU version of the machine (plan D7). Emoji_Presentation adds only the regional
    /// indicators and the skin-tone modifiers to Extended_Pictographic; both properties keep reserved code points in
    /// the pictographic blocks, so later emoji are already in.
    static func isEmoji(_ char: Character) -> Bool {
        char.unicodeScalars.contains { isEmojiScalar($0.value) }
    }

    static func isEmojiScalar(_ code: UInt32) -> Bool {
        var low = 0, high = emojiRanges.count - 1
        while low <= high {
            let mid = (low + high) / 2
            let range = emojiRanges[mid]
            if code < range.lowerBound { high = mid - 1 } else if code > range.upperBound { low = mid + 1 } else { return true }
        }
        return false
    }

    /// Extended_Pictographic ∪ Emoji_Presentation, Unicode 15.1, merged and ascending.
    static let emojiRanges: [ClosedRange<UInt32>] = [
        0x00A9...0x00A9, 0x00AE...0x00AE, 0x203C...0x203C, 0x2049...0x2049, 0x2122...0x2122, 0x2139...0x2139,
        0x2194...0x2199, 0x21A9...0x21AA, 0x231A...0x231B, 0x2328...0x2328, 0x2388...0x2388, 0x23CF...0x23CF,
        0x23E9...0x23F3, 0x23F8...0x23FA, 0x24C2...0x24C2, 0x25AA...0x25AB, 0x25B6...0x25B6, 0x25C0...0x25C0,
        0x25FB...0x25FE, 0x2600...0x2605, 0x2607...0x2612, 0x2614...0x2685, 0x2690...0x2705, 0x2708...0x2712,
        0x2714...0x2714, 0x2716...0x2716, 0x271D...0x271D, 0x2721...0x2721, 0x2728...0x2728, 0x2733...0x2734,
        0x2744...0x2744, 0x2747...0x2747, 0x274C...0x274C, 0x274E...0x274E, 0x2753...0x2755, 0x2757...0x2757,
        0x2763...0x2767, 0x2795...0x2797, 0x27A1...0x27A1, 0x27B0...0x27B0, 0x27BF...0x27BF, 0x2934...0x2935,
        0x2B05...0x2B07, 0x2B1B...0x2B1C, 0x2B50...0x2B50, 0x2B55...0x2B55, 0x3030...0x3030, 0x303D...0x303D,
        0x3297...0x3297, 0x3299...0x3299,
        0x1F000...0x1F0FF, 0x1F10D...0x1F10F, 0x1F12F...0x1F12F, 0x1F16C...0x1F171, 0x1F17E...0x1F17F,
        0x1F18E...0x1F18E, 0x1F191...0x1F19A, 0x1F1AD...0x1F1FF, 0x1F201...0x1F20F, 0x1F21A...0x1F21A,
        0x1F22F...0x1F22F, 0x1F232...0x1F23A, 0x1F23C...0x1F23F, 0x1F249...0x1F3FA, 0x1F3FB...0x1F3FF,
        0x1F400...0x1F53D, 0x1F546...0x1F64F, 0x1F680...0x1F6FF, 0x1F774...0x1F77F, 0x1F7D5...0x1F7FF,
        0x1F80C...0x1F80F, 0x1F848...0x1F84F, 0x1F85A...0x1F85F, 0x1F888...0x1F88F, 0x1F8AE...0x1F8FF,
        0x1F90C...0x1F93A, 0x1F93C...0x1F945, 0x1F947...0x1FAFF, 0x1FC00...0x1FFFD,
    ]
}

import XCTest
@testable import DownwriteDiagrams

/// Plan D7 / spec R7: the diagrams measure text with Inter's advance widths (a committed table), upstream's heuristic
/// for characters the bundled subset does not cover, and a 6 % margin. No font, locale or ICU is read, so these values
/// are the same on macOS and Linux.
final class TextWidthsTests: XCTestCase {
    private typealias Metrics = original_src_text_metrics

    private func tableEm(_ char: Character, weightIndex: Int) throws -> Double {
        let scalar = try XCTUnwrap(char.unicodeScalars.first)
        let index = try XCTUnwrap(TextWidths.tableIndex(scalar.value), "\(char) not in the table")
        return InterWidths.advances[weightIndex][index] / 1000
    }

    func testTheTableHasFourWeightsAndCoversASCII() {
        XCTAssertEqual(InterWidths.weights, [400, 500, 600, 700])
        XCTAssertEqual(InterWidths.advances.count, 4)
        for row in InterWidths.advances {
            XCTAssertEqual(row.count, InterWidths.codePoints.count)
            XCTAssertTrue(row.allSatisfy { $0 >= 0 && $0 < 2000 })
        }
        XCTAssertEqual(InterWidths.codePoints, InterWidths.codePoints.sorted())
        XCTAssertEqual(Set(InterWidths.codePoints).count, InterWidths.codePoints.count)
        for code in UInt32(0x20)...0x7E {
            XCTAssertNotNil(TextWidths.tableIndex(code), String(format: "U+%04X not covered", code))
        }
        for char in "éüßçñŁœ€£¥–—…“”’•→←↑↓✓✗×÷≤≥≠≈∞°" {
            XCTAssertNotNil(TextWidths.interAdvance(char, fontWeight: 400), "\(char) not covered")
        }
        // Heavier faces are wider.
        let m = TextWidths.tableIndex(0x4D)!
        XCTAssertLessThan(InterWidths.advances[0][m], InterWidths.advances[3][m])
    }

    func testNearestTableWeight() {
        let weights = [100: 400, 400: 400, 449: 400, 450: 500, 500: 500, 550: 600, 600: 600, 650: 700, 700: 700, 900: 700]
        for (input, expected) in weights {
            XCTAssertEqual(InterWidths.weights[TextWidths.weightIndex(input)], expected, "\(input)")
        }
    }

    func testAKnownStringIsTheSumOfItsAdvancesWithTheMargin() throws {
        for (size, weight, w) in [(13.0, 500, 1), (11.0, 400, 0), (12.0, 600, 2), (13.0, 700, 3)] {
            // No kerning between any two of these: the width is the advances alone.
            let plain = "lime milli 1110"
            for (a, b) in zip(plain.utf16, plain.utf16.dropFirst()) {
                XCTAssertEqual(TextWidths.kerning(a, b, weightIndex: w), 0, "\(plain) has a kern pair")
            }
            var em = 0.0
            for char in plain { em += try tableEm(char, weightIndex: w) }
            XCTAssertEqual(Metrics.measureTextWidth(plain, fontSize: size, fontWeight: weight), em * size * 1.06 + size * 0.15,
                           accuracy: 1e-6)

            // With kerning between ASCII neighbours (none across "→" or "€").
            let text = "Yes, AV To → 42 €"
            em = 0
            for char in text { em += try tableEm(char, weightIndex: w) }
            var kern = 0.0
            let chars = Array(text)
            for (a, b) in zip(chars, chars.dropFirst()) {
                if let x = TextWidths.printableASCII(a), let y = TextWidths.printableASCII(b) {
                    kern += TextWidths.kerning(x, y, weightIndex: w)
                }
            }
            XCTAssertLessThan(kern, 0, "Ye, AV and To kern closer")
            XCTAssertEqual(Metrics.measureTextWidth(text, fontSize: size, fontWeight: weight),
                           (em + kern) * size * 1.06 + size * 0.15, accuracy: 1e-6)
        }
    }

    func testTheKerningTableIsSortedAndASCIIOnly() {
        XCTAssertEqual(InterWidths.kernPairs.count, 4)
        XCTAssertEqual(InterWidths.kernValues.count, 4)
        for (pairs, values) in zip(InterWidths.kernPairs, InterWidths.kernValues) {
            XCTAssertEqual(pairs.count, values.count)
            XCTAssertEqual(pairs, pairs.sorted())
            XCTAssertEqual(Set(pairs).count, pairs.count)
            for pair in pairs {
                XCTAssertTrue((0x20...0x7E).contains(pair >> 8) && (0x20...0x7E).contains(pair & 0xFF))
            }
            XCTAssertTrue(values.allSatisfy { $0 != 0 && abs($0) < 300 })
        }
        XCTAssertLessThan(TextWidths.kerning(0x59, 0x65, weightIndex: 3), -0.1)  // "Ye" in Bold
    }

    func testUncoveredCharactersKeepUpstreamsUnits() throws {
        // Full-width: 2 units × the weight's ratio; the margin applies to them too.
        XCTAssertEqual(Metrics.getCharWidth("中"), 2)
        XCTAssertEqual(Metrics.getCharWidth("か"), 2)
        XCTAssertEqual(Metrics.getCharWidth("한"), 2)
        XCTAssertEqual(Metrics.getCharWidth("Ａ"), 2)
        XCTAssertEqual(Metrics.measureTextWidth("中文", fontSize: 13, fontWeight: 500), 4 * 0.57 * 13 * 1.06 + 13 * 0.15, accuracy: 1e-9)
        XCTAssertEqual(Metrics.measureTextWidth("中文", fontSize: 12, fontWeight: 600), 4 * 0.60 * 12 * 1.06 + 12 * 0.15, accuracy: 1e-9)
        XCTAssertEqual(Metrics.measureTextWidth("中文", fontSize: 11, fontWeight: 400), 4 * 0.54 * 11 * 1.06 + 11 * 0.15, accuracy: 1e-9)
        // Mixed: table for the Latin, units for the Chinese.
        let mixed = "a中"
        let expected = (try tableEm("a", weightIndex: 1) + 2 * 0.57) * 13 * 1.06 + 13 * 0.15
        XCTAssertEqual(Metrics.measureTextWidth(mixed, fontSize: 13, fontWeight: 500), expected, accuracy: 1e-9)
        // A lone combining mark counts nothing; a decomposed "é" is its base letter's advance.
        XCTAssertEqual(Metrics.getCharWidth("\u{0301}"), 0)
        XCTAssertEqual(Metrics.measureTextWidth("\u{0301}", fontSize: 13, fontWeight: 500), 13 * 0.15, accuracy: 1e-9)
        XCTAssertEqual(Metrics.measureTextWidth("e\u{0301}", fontSize: 13, fontWeight: 500),
                       Metrics.measureTextWidth("e", fontSize: 13, fontWeight: 500), accuracy: 1e-9)
        // Greek and Cyrillic are outside the subset: upstream's 1 unit at the heaviest ratio, at every weight.
        XCTAssertNil(TextWidths.interAdvance("λ", fontWeight: 500))
        for weight in [400, 500, 600, 700] {
            XCTAssertEqual(Metrics.measureTextWidth("λж", fontSize: 13, fontWeight: weight), 2 * 0.60 * 13 * 1.06 + 13 * 0.15, accuracy: 1e-9)
        }
    }

    func testEmojiClassification() {
        for emoji: Character in ["😀", "👍🏽", "🇨🇳", "❤️", "👩‍💻", "🦀", "⌚", "🫨", "✔"] {
            XCTAssertTrue(TextWidths.isEmoji(emoji), "\(emoji)")
            XCTAssertEqual(Metrics.getCharWidth(emoji), 2, "\(emoji)")
        }
        for plain: Character in ["a", "中", "1", "-", "λ", "→", "✓", "€"] {
            XCTAssertFalse(TextWidths.isEmoji(plain), "\(plain)")
        }
        // The range edges, from Unicode 15.1's emoji-data.txt.
        XCTAssertTrue(TextWidths.isEmojiScalar(0x1F1E6))   // regional indicator A (Emoji_Presentation only)
        XCTAssertTrue(TextWidths.isEmojiScalar(0x1F3FB))   // skin-tone modifier (Emoji_Presentation only)
        XCTAssertTrue(TextWidths.isEmojiScalar(0x1FFFD))
        XCTAssertFalse(TextWidths.isEmojiScalar(0x1FFFE))
        XCTAssertFalse(TextWidths.isEmojiScalar(0x2606))
        XCTAssertFalse(TextWidths.isEmojiScalar(0x1F946))
        // Ranges are ascending and disjoint, so the binary search is valid.
        for (a, b) in zip(TextWidths.emojiRanges, TextWidths.emojiRanges.dropFirst()) {
            XCTAssertLessThan(a.upperBound, b.lowerBound)
        }
        // An emoji Inter also draws (™ is Extended_Pictographic) is measured with Inter unless it asks for emoji
        // presentation.
        XCTAssertNotNil(TextWidths.interAdvance("™", fontWeight: 400))
        XCTAssertNil(TextWidths.interAdvance("™\u{FE0F}", fontWeight: 400))
        // An emoji is `emojiEm` at every weight (upstream's two units for `getCharWidth`'s callers are unchanged).
        for weight in [400, 700] {
            XCTAssertEqual(Metrics.measureTextWidth("™\u{FE0F}", fontSize: 10, fontWeight: weight), 1.32 * 10 * 1.06 + 1.5, accuracy: 1e-9)
            XCTAssertEqual(Metrics.measureTextWidth("😀👍🏽", fontSize: 10, fontWeight: weight), 2 * 1.32 * 10 * 1.06 + 1.5, accuracy: 1e-9)
        }
    }

    func testWidthsAreDeterministic() {
        let labels = ["Start", "处理用户请求并返回结果", "Mixed 中文 and English 标签", "Ünïcödé café", "🚀 Launch", "a\tb"]
        let first = labels.map { Metrics.measureTextWidth($0, fontSize: 13, fontWeight: 500) }
        for _ in 0..<20 {
            XCTAssertEqual(labels.map { Metrics.measureTextWidth($0, fontSize: 13, fontWeight: 500) }, first)
        }
        // Pinned, so a macOS and a Linux run must agree to the last bit.
        XCTAssertEqual(Metrics.measureTextWidth("Start", fontSize: 13, fontWeight: 500), Self.pinnedStart)
        XCTAssertEqual(Metrics.measureTextWidth("Mixed 中文 and English 标签", fontSize: 13, fontWeight: 500), Self.pinnedMixed)
    }

    static let pinnedStart = 33.688408203125
    static let pinnedMixed = 191.949016796875
}

import XCTest
@testable import DownwriteCore

/// `TokenColors` (spec R15, R17, R19): the six built-in sets as the plan's D12 table has them, the derivation for every other
/// palette, and the floors against the code card.
final class TokenColorsTests: XCTestCase {
    /// Plan D12, kind by kind (comment, string, number, keyword, type, function, constant, property, tag, attribute, meta,
    /// inserted, deleted), per built-in theme id.
    private let table: [String: [UInt32]] = [
        "downwrite-light": [0x6E7180, 0x197C44, 0xB5470B, 0x9A2FB8, 0x0E7490, 0x3548C9, 0xB5470B, 0x0E7490, 0x0E7490, 0x975F0F, 0xB4237A, 0x197C44, 0xC0262D],
        "catppuccin-latte": [0x7B7E92, 0x2E731F, 0xAD4407, 0x8337E5, 0x8F5B13, 0x1B5DDF, 0xAD4407, 0x1B5DDF, 0x1B5DDF, 0x8F5B13, 0x8D584D, 0x2E731F, 0xCA0E37],
        "radix-light": [0x60646C, 0x1E7951, 0xB84600, 0x6550B9, 0x9C5B00, 0x0C6CC0, 0xCB1D63, 0x0F748D, 0x007868, 0x9C5B00, 0x953EA3, 0x1E7951, 0xCA2B30],
        "downwrite-dark": [0x8C8C9C, 0x8FD19E, 0xF0A46C, 0xDD94F0, 0x6CCFE0, 0x86AFFF, 0xF0A46C, 0x6CCFE0, 0x6CCFE0, 0xE5C07B, 0xF28FC8, 0x8FD19E, 0xFF8A8A],
        "catppuccin-mocha": [0x9399B2, 0xA6E3A1, 0xFAB387, 0xCBA6F7, 0xF9E2AF, 0x89B4FA, 0xFAB387, 0x89B4FA, 0x89B4FA, 0xF9E2AF, 0xF5E0DC, 0xA6E3A1, 0xF38BA8],
        "radix-dark": [0xB0B4BA, 0x3DD68C, 0xFFA057, 0xBAA7FF, 0xFFCA16, 0x70B8FF, 0xFF92AD, 0x4CCCE6, 0x0BD8B6, 0xFFCA16, 0xE796F3, 0x3DD68C, 0xFF9592],
    ]

    func testBuiltInThemesCarryTheTableExactly() {
        XCTAssertEqual(TokenKind.allCases.map(\.name), ["comment", "string", "number", "keyword", "type", "function", "constant",
                                                        "property", "tag", "attribute", "meta", "inserted", "deleted"])
        XCTAssertEqual(Set(table.keys), Set(ThemeCatalog.builtIn.map(\.id)))
        for theme in ThemeCatalog.builtIn {
            let expected = table[theme.id]!
            XCTAssertNotNil(theme.palette.customTokens, "\(theme.id) has its own set")
            for kind in TokenKind.allCases {
                XCTAssertEqual(theme.palette.tokens[kind], RGBA(hex: expected[Int(kind.rawValue)]), "\(theme.id) \(kind.name)")
            }
        }
        XCTAssertEqual(Palette.palette(for: .light).tokens, .downwriteLight)
        XCTAssertEqual(Palette.palette(for: .dark).tokens, .downwriteDark)
    }

    /// The D12 values were computed against these cards; a card that moves needs the table recomputed.
    func testTheTableWasComputedOnTheseCards() {
        let cards: [String: UInt32] = ["downwrite-light": 0xF3F3F6, "catppuccin-latte": 0xE6E9EF, "radix-light": 0xF0F0F3,
                                       "downwrite-dark": 0x26262C, "catppuccin-mocha": 0x181825, "radix-dark": 0x212225]
        for theme in ThemeCatalog.builtIn {
            XCTAssertEqual(theme.palette.codeBackground, RGBA(hex: cards[theme.id]!), theme.id)
        }
    }

    func testBuiltInSetsAreAlreadyLegible() {
        for theme in ThemeCatalog.builtIn {
            let tokens = theme.palette.tokens
            XCTAssertEqual(tokens.legible(on: theme.palette.codeBackground), tokens, "\(theme.id): no value needs nudging")
        }
    }

    // MARK: Derivation (R17)

    func testAPaletteWithoutItsOwnSetGetsTheDerivedOne() {
        let p = Palette.palette(for: .light).with(tokens: nil)
        XCTAssertNil(p.customTokens)
        XCTAssertEqual(p.tokens, TokenColors.derived(from: p))
        XCTAssertNotEqual(p.tokens, .downwriteLight)
    }

    func testDerivedColoursDependOnlyOnTheCodeColours() {
        let base = Palette.palette(for: .light).with(tokens: nil)
        var other = base
        other.background = RGBA(hex: 0x000000); other.text = RGBA(hex: 0xFF00FF); other.accent = RGBA(hex: 0x00FF00)
        other.link = RGBA(hex: 0x123456); other.rule = RGBA(hex: 0x654321); other.selection = RGBA(hex: 0x00FF00, alpha: 0.3)
        XCTAssertEqual(TokenColors.derived(from: other), TokenColors.derived(from: base))
        var card = base
        card.codeBackground = RGBA(hex: 0x202020); card.codeText = RGBA(hex: 0xEEEEEE)
        XCTAssertNotEqual(TokenColors.derived(from: card), TokenColors.derived(from: base), "the card matters")
    }

    func testDerivedColoursFollowTheD10Formula() {
        let p = Palette.palette(for: .dark)
        let d = TokenColors.derived(from: p)
        let pole = VSCodeTheme.bestPole(for: p.codeBackground)
        XCTAssertEqual(d[.comment], p.codeText.mixed(with: p.codeBackground, 0.45).ensuringContrast(3.0, against: p.codeBackground, toward: pole))
        XCTAssertEqual(d[.keyword], RGBA(hex: 0xA35FE0).mixed(with: p.codeText, 0.15).ensuringContrast(4.5, against: p.codeBackground, toward: pole))
        XCTAssertEqual(d[.string], d[.inserted])
        XCTAssertEqual(d[.type], d[.property])
        XCTAssertEqual(d[.type], d[.tag])
        // Each hue keeps its family on a neutral dark card.
        XCTAssertTrue(d[.string].g > d[.string].r && d[.string].g > d[.string].b, "string is green")
        XCTAssertTrue(d[.function].b > d[.function].r && d[.function].b > d[.function].g, "function is blue")
        XCTAssertTrue(d[.deleted].r > d[.deleted].g && d[.deleted].r > d[.deleted].b, "deleted is red")
        XCTAssertTrue(d[.number].r > d[.number].g && d[.number].g > d[.number].b, "number is orange")
    }

    /// The D10 page set and 300 random cards: derived colours always clear the floors, mid-grey and low-contrast cards too.
    func testDerivedColoursMeetTheFloorsOnAnyCard() {
        var pages: [(RGBA, RGBA)] = ThemeCatalog.builtIn.map { ($0.palette.codeBackground, $0.palette.codeText) }
        pages += [(0x000000, 0xFFFFFF), (0xFFFFFF, 0x000000), (0x777777, 0xFFFFFF), (0x767676, 0x000000), (0x0000AA, 0xFFFFFF),
                  (0xFFFF00, 0x000000), (0xCC0000, 0xFFFFFF), (0x444444, 0x5A5A5A)].map { (RGBA(hex: $0.0), RGBA(hex: $0.1)) }
        var seed: UInt64 = 0x0DDB_1A5E_5BAD_5EED
        func next() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
        for _ in 0..<300 {
            let card = RGBA(next(), next(), next())
            let text = RGBA(next(), next(), next()).ensuringContrast(4.5, against: card, toward: VSCodeTheme.bestPole(for: card))
            pages.append((card, text))
        }
        for (card, text) in pages {
            var p = Palette.palette(for: .light).with(tokens: nil)
            p.codeBackground = card; p.codeText = text
            assertFloors(p.tokens, on: card, "card \(card.hexString) text \(text.hexString)")
        }
    }

    // MARK: Legibility (R19)

    func testLegibleNudgesOnlyWhatIsUnderItsFloorAndMakesItOpaque() {
        let card = RGBA(hex: 0xFFFFFF)
        var set = TokenColors.downwriteLight
        set[.keyword] = RGBA(hex: 0xEEEEEE)                     // illegible
        set[.comment] = RGBA(hex: 0x6E7180, alpha: 0.5)         // translucent
        let fixed = set.legible(on: card)
        assertFloors(fixed, on: card, "nudged")
        XCTAssertEqual(fixed[.string], set[.string], "already legible: unchanged")
        XCTAssertEqual(fixed[.comment].a, 1)
        XCTAssertNotEqual(fixed[.keyword], set[.keyword])
    }

    func testEveryKindHasItsOwnSlot() {
        var set = TokenColors { _ in RGBA(hex: 0) }
        for kind in TokenKind.allCases { set[kind] = RGBA(hex: UInt32(kind.rawValue) + 1) }
        for kind in TokenKind.allCases { XCTAssertEqual(set[kind], RGBA(hex: UInt32(kind.rawValue) + 1)) }
    }

    private func assertFloors(_ t: TokenColors, on card: RGBA, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        for kind in TokenKind.allCases {
            XCTAssertEqual(t[kind].a, 1, "\(label) \(kind.name) opaque", file: file, line: line)
            XCTAssertGreaterThanOrEqual(t[kind].contrast(with: card), TokenColors.floor(for: kind), "\(label) \(kind.name)", file: file, line: line)
        }
    }
}

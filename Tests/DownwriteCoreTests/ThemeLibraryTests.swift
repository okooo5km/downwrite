import XCTest
@testable import DownwriteCore

final class ThemeLibraryTests: XCTestCase {
    private func imported(_ name: String, _ appearance: Theme, bg: UInt32) -> ThemeDefinition {
        let json = "{\"name\": \"\(name)\", \"colors\": {\"editor.background\": \"#\(String(bg, radix: 16))\"}}"
        let t = try! VSCodeTheme.convert(json, fallbackName: name)
        XCTAssertEqual(t.appearance, appearance)
        return ThemeDefinition(id: StoredTheme.identifier(name: name, appearance: appearance), name: name, appearance: appearance, palette: t.palette)
    }

    func testImportedThemesFollowTheBuiltInOnesAndAreSortedByName() {
        let lib = ThemeLibrary(imported: [imported("Zen", .light, bg: 0xfafafa), imported("Ash", .light, bg: 0xeeeeee), imported("Night", .dark, bg: 0x101010)])
        XCTAssertEqual(lib.themes(for: .light).map(\.name), ["Downwrite", "Catppuccin Latte", "Radix", "Ash", "Zen"])
        XCTAssertEqual(lib.themes(for: .dark).map(\.name), ["Downwrite", "Catppuccin Mocha", "Radix", "Night"])
    }

    func testLookupFindsImportedThemesAndFallsBackToDownwrite() {
        let night = imported("Night", .dark, bg: 0x101010)
        let lib = ThemeLibrary(imported: [night])
        XCTAssertEqual(lib.palette(id: night.id, for: .dark), night.palette)
        XCTAssertEqual(lib.palette(id: night.id, for: .light), Palette.palette(for: .light), "a dark theme never colours a light appearance")
        XCTAssertEqual(lib.palette(id: "custom-removed-dark", for: .dark), Palette.palette(for: .dark), "removed: back to Downwrite")
        XCTAssertEqual(lib.palette(id: "catppuccin-mocha", for: .dark), ThemeCatalog.palette(id: "catppuccin-mocha", for: .dark), "built-ins still resolve")
    }

    func testIdentifiersAreStableSluggedAndPerAppearance() {
        XCTAssertEqual(StoredTheme.identifier(name: "Tokyo Night", appearance: .dark), "custom-tokyo-night-dark")
        XCTAssertEqual(StoredTheme.identifier(name: "Tokyo Night", appearance: .light), "custom-tokyo-night-light")
        XCTAssertEqual(StoredTheme.identifier(name: "  Rosé  Pine!! ", appearance: .dark), "custom-ros-pine-dark")
        XCTAssertEqual(StoredTheme.identifier(name: "日本語", appearance: .dark), "custom-theme-dark")
        XCTAssertEqual(StoredTheme.identifier(name: "A", appearance: .dark), StoredTheme.identifier(name: "A", appearance: .dark))
    }

    func testAStoredThemeRoundTripsThroughJSON() throws {
        let t = try VSCodeTheme.convert(##"{"name": "Night", "type": "dark", "colors": {"editor.background": "#101820", "editor.foreground": "#e0e8f0", "editor.selectionBackground": "#4488ff55"}}"##, fallbackName: "x")
        let id = StoredTheme.identifier(name: t.name, appearance: t.appearance)
        let stored = StoredTheme(id: id, name: t.name, appearance: t.appearance, source: "night.json", palette: t.palette)
        let data = try JSONEncoder().encode(stored)
        let decoded = try JSONDecoder().decode(StoredTheme.self, from: data)
        XCTAssertEqual(decoded, stored)
        let definition = try XCTUnwrap(decoded.definition())
        XCTAssertEqual(definition.id, id)
        XCTAssertEqual(definition.appearance, .dark)
        for (a, b) in [(definition.palette.background, t.palette.background), (definition.palette.text, t.palette.text),
                       (definition.palette.selection, t.palette.selection), (definition.palette.accent, t.palette.accent)] {
            XCTAssertEqual(a.r, b.r, accuracy: 0.003); XCTAssertEqual(a.g, b.g, accuracy: 0.003)
            XCTAssertEqual(a.b, b.b, accuracy: 0.003); XCTAssertEqual(a.a, b.a, accuracy: 0.003)
        }
    }

    func testDamagedRecordsAreRejected() throws {
        let t = try VSCodeTheme.convert(##"{"colors": {"editor.background": "#101010"}}"##, fallbackName: "n")
        var stored = StoredTheme(id: "custom-n-dark", name: "n", appearance: .dark, source: "n.json", palette: t.palette)
        XCTAssertNotNil(stored.definition())
        stored.colors["accent"] = "not a colour"
        XCTAssertNil(stored.definition(), "an unreadable colour")
        stored.colors["accent"] = nil
        XCTAssertNil(stored.definition(), "a missing colour")
        var other = StoredTheme(id: "custom-n-dark", name: "n", appearance: .dark, source: "n.json", palette: t.palette)
        other.appearance = "sepia"
        XCTAssertNil(other.definition(), "an unknown appearance")
        var builtin = StoredTheme(id: "radix-dark", name: "n", appearance: .dark, source: "n.json", palette: t.palette)
        XCTAssertNil(builtin.definition(), "a stored theme may not take a built-in theme's id")
        builtin.id = ""
        XCTAssertNil(builtin.definition())
    }

    /// R15: callout colours add no stored field. A record written before callouts existed loads as it is and gets them.
    func testAThemeStoredBeforeCalloutsLoadsUnchangedAndGetsCalloutColours() throws {
        let json = ##"{"version":1,"id":"custom-night-dark","name":"Night","appearance":"dark","source":"night.json","colors":{"background":"#101820","text":"#E0E8F0","secondaryText":"#9AA4B0","marker":"#5F6B78","accent":"#6AA9FF","link":"#7CB7FF","codeText":"#E0E8F0","codeBackground":"#17212B","inlineCodeBackground":"#223040","quoteBar":"#4488FF73","highlightBackground":"#F0C04059","rule":"#2C3948","selection":"#4488FF55"}}"##
        let stored = try JSONDecoder().decode(StoredTheme.self, from: Data(json.utf8))
        let theme = try XCTUnwrap(stored.definition())
        let library = ThemeLibrary(imported: [theme])
        let palette = library.palette(id: theme.id, for: .dark)
        XCTAssertEqual(palette, theme.palette)
        for kind in CalloutKind.allCases {
            let c = palette.calloutColor(kind)
            XCTAssertEqual(c.a, 1)
            XCTAssertGreaterThanOrEqual(c.contrast(with: palette.background), 4.5, "\(kind)")
        }
        XCTAssertEqual(Set(CalloutKind.github.map { palette.calloutColor($0).hexString }).count, 5, "the GitHub five are five different colours on this page")
    }

    func testStoredThemesStillWriteExactlyThePaletteKeys() throws {
        let t = try VSCodeTheme.convert(##"{"colors": {"editor.background": "#101010"}}"##, fallbackName: "n")
        let stored = StoredTheme(id: "custom-n-dark", name: "n", appearance: .dark, source: "n.json", palette: t.palette)
        XCTAssertEqual(Set(stored.colors.keys), ["background", "text", "secondaryText", "marker", "accent", "link", "codeText", "codeBackground",
                                                 "inlineCodeBackground", "quoteBar", "highlightBackground", "rule", "selection"])
    }

    // MARK: Token colours (spec R18)

    private let version1 = ##"{"version":1,"id":"custom-night-dark","name":"Night","appearance":"dark","source":"night.json","colors":{"background":"#101820","text":"#E0E8F0","secondaryText":"#9AA4B0","marker":"#5F6B78","accent":"#6AA9FF","link":"#7CB7FF","codeText":"#E0E8F0","codeBackground":"#17212B","inlineCodeBackground":"#223040","quoteBar":"#4488FF73","highlightBackground":"#F0C04059","rule":"#2C3948","selection":"#4488FF55"}}"##

    /// The version 1 literal with `"tokens": <tokensJSON>` added (an object, or any other JSON value).
    private func stored(tokens tokensJSON: String) throws -> StoredTheme {
        let json = String(version1.dropLast()) + ",\"tokens\":" + tokensJSON + "}"
        return try JSONDecoder().decode(StoredTheme.self, from: Data(json.utf8))
    }

    private let nightTheme = ##"{"name": "Night", "colors": {"editor.background": "#101820", "editor.foreground": "#e0e8f0"}, "tokenColors": [{"scope": "comment", "settings": {"foreground": "#7a8899"}}, {"scope": "keyword", "settings": {"foreground": "#ff79c6"}}, {"scope": "string", "settings": {"foreground": "#a1e88b"}}]}"##

    func testAVersion1RecordLoadsAsBeforeWithDerivedTokens() throws {
        let stored = try JSONDecoder().decode(StoredTheme.self, from: Data(version1.utf8))
        XCTAssertNil(stored.tokens)
        let theme = try XCTUnwrap(stored.definition())
        XCTAssertNil(theme.palette.customTokens)
        XCTAssertEqual(theme.palette.tokens, TokenColors.derived(from: theme.palette))
        let expected = Palette(background: RGBA(hex: 0x101820), text: RGBA(hex: 0xE0E8F0), secondaryText: RGBA(hex: 0x9AA4B0),
                               marker: RGBA(hex: 0x5F6B78), accent: RGBA(hex: 0x6AA9FF), link: RGBA(hex: 0x7CB7FF),
                               codeText: RGBA(hex: 0xE0E8F0), codeBackground: RGBA(hex: 0x17212B), inlineCodeBackground: RGBA(hex: 0x223040),
                               quoteBar: RGBA(hex: 0x4488FF, alpha: Double(0x73) / 255),
                               highlightBackground: RGBA(hex: 0xF0C040, alpha: Double(0x59) / 255), rule: RGBA(hex: 0x2C3948),
                               selection: RGBA(hex: 0x4488FF, alpha: Double(0x55) / 255))
        XCTAssertEqual(theme.palette, expected, "the thirteen colours exactly as before, no token set of its own")
        // Written again it is still a version 1 record without a tokens key.
        let written = try XCTUnwrap(String(data: try JSONEncoder().encode(stored), encoding: .utf8))
        XCTAssertFalse(written.contains("tokens"), written)
        XCTAssertTrue(written.contains("\"version\":1"), written)
    }

    func testAStoredThemeWithTokensRoundTrips() throws {
        let t = try VSCodeTheme.convert(nightTheme, fallbackName: "x")
        let custom = try XCTUnwrap(t.palette.customTokens, "the theme colours comments, keywords and strings")
        let stored = StoredTheme(id: StoredTheme.identifier(name: t.name, appearance: t.appearance), name: t.name,
                                 appearance: t.appearance, source: "night.json", palette: t.palette)
        let decoded = try JSONDecoder().decode(StoredTheme.self, from: try JSONEncoder().encode(stored))
        XCTAssertEqual(decoded, stored)
        XCTAssertEqual(decoded.version, 1)
        let loaded = try XCTUnwrap(try XCTUnwrap(decoded.definition()).palette.customTokens)
        for kind in TokenKind.allCases {
            XCTAssertEqual(loaded[kind].hexString, custom[kind].hexString, kind.name)
        }
        XCTAssertEqual(loaded[.keyword].hexString, "#FF79C6")
    }

    func testStoredThemesWriteTheThirteenTokenKeys() throws {
        let t = try VSCodeTheme.convert(nightTheme, fallbackName: "x")
        let stored = StoredTheme(id: "custom-night-dark", name: "Night", appearance: .dark, source: "n.json", palette: t.palette)
        let tokens = try XCTUnwrap(stored.tokens)
        XCTAssertEqual(Set(tokens.values.keys), Set(TokenKind.allCases.map(\.name)))
        XCTAssertTrue(tokens.values.values.allSatisfy { RGBA(cssHex: $0) != nil && $0.count == 7 }, "opaque #RRGGBB")
        XCTAssertEqual(stored.colors.count, 13, "colors keeps only the palette keys")
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: try JSONEncoder().encode(stored)) as? [String: Any])
        XCTAssertEqual((object["tokens"] as? [String: Any])?.count, 13)
        // A theme without token rules writes no tokens key.
        let plain = try VSCodeTheme.convert(##"{"colors": {"editor.background": "#101010"}}"##, fallbackName: "n")
        let plainStored = StoredTheme(id: "custom-n-dark", name: "n", appearance: .dark, source: "n.json", palette: plain.palette)
        XCTAssertNil(plainStored.tokens)
        let plainObject = try XCTUnwrap(JSONSerialization.jsonObject(with: try JSONEncoder().encode(plainStored)) as? [String: Any])
        XCTAssertNil(plainObject["tokens"])
    }

    func testMalformedTokenEntriesFallBackPerKindAndNeverDropTheTheme() throws {
        let base = try XCTUnwrap(JSONDecoder().decode(StoredTheme.self, from: Data(version1.utf8)).definition()).palette
        let derived = TokenColors.derived(from: base)

        let mixed = try stored(tokens: ##"{"comment": 5, "string": "#zz", "keyword": null, "nonsense": "#FF0000", "number": "#E0A0FF", "function": ["#fff"]}"##)
        let palette = try XCTUnwrap(mixed.definition(), "bad entries never drop the theme").palette
        XCTAssertEqual(palette.tokens[.number].hexString, "#E0A0FF", "the one good entry is used")
        for kind in TokenKind.allCases where kind != .number {
            XCTAssertEqual(palette.tokens[kind], derived[kind], "\(kind.name) falls back to the derived colour")
        }

        for bad in [##""x""##, "5", "null", "[1, 2]", "{}", ##"{"comment": {"a": 1}}"##, "true"] {
            let s = try stored(tokens: bad)
            let p = try XCTUnwrap(s.definition(), "tokens: \(bad)").palette
            XCTAssertNil(p.customTokens, "tokens: \(bad) gives derived colours")
            XCTAssertEqual(p.tokens, derived, "tokens: \(bad)")
        }
    }

    func testStoredTokenColoursAreMadeLegible() throws {
        // A hand-edited file with a keyword the colour of the code card and a translucent comment.
        let s = try stored(tokens: ##"{"keyword": "#17212B", "comment": "#17212B80"}"##)
        let p = try XCTUnwrap(s.definition()).palette
        XCTAssertGreaterThanOrEqual(p.tokens[.keyword].contrast(with: p.codeBackground), 4.5)
        XCTAssertGreaterThanOrEqual(p.tokens[.comment].contrast(with: p.codeBackground), 3.0)
        XCTAssertEqual(p.tokens[.comment].a, 1)
    }
}

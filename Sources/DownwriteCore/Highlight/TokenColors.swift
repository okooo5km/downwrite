import Foundation

/// One colour per `TokenKind` (spec R15): what a highlighted code block's tokens are drawn in. Every palette has a set,
/// its own (`Palette.customTokens`) or one derived from its code colours (`derived(from:)`).
public struct TokenColors: Equatable, Sendable {
    /// Indexed by `TokenKind.rawValue`; always `TokenKind.allCases.count` entries.
    private var colors: [RGBA]

    /// A set with each kind's colour given by `color`.
    public init(_ color: (TokenKind) -> RGBA) {
        colors = TokenKind.allCases.map(color)
    }

    public subscript(kind: TokenKind) -> RGBA {
        get { colors[Int(kind.rawValue)] }
        set { colors[Int(kind.rawValue)] = newValue }
    }

    /// Minimum contrast against the code background (spec R19): comments 3.0, every other kind 4.5.
    public static func floor(for kind: TokenKind) -> Double { kind == .comment ? 3.0 : 4.5 }

    /// This set with every colour made opaque and nudged towards black or white, whichever reads better on `background`,
    /// until it meets its floor. Since the pole itself has at least 4.58 on any page, the floors always hold afterwards.
    public func legible(on background: RGBA) -> TokenColors {
        let pole = VSCodeTheme.bestPole(for: background)
        return TokenColors { kind in
            self[kind].flattened(over: background).ensuringContrast(TokenColors.floor(for: kind), against: background, toward: pole)
        }
    }

    /// The set for a palette without its own (spec R17): comments are the code text faded 45 % into the card, every other
    /// kind a fixed hue mixed 15 % towards the code text, then all of them made legible on the card. A pure function of
    /// `codeText` and `codeBackground`, in the manner of `Palette.calloutColor`.
    public static func derived(from palette: Palette) -> TokenColors {
        let text = palette.codeText, card = palette.codeBackground
        return TokenColors { kind in
            kind == .comment ? text.mixed(with: card, 0.45) : kind.derivedHue.mixed(with: text, 0.15)
        }.legible(on: card)
    }
}

private extension TokenKind {
    /// Downwrite's own hues for derived sets (plan D10); not taken from any third-party palette.
    var derivedHue: RGBA {
        switch self {
        case .comment: return RGBA(hex: 0x808080)          // unused: comments are derived from the code text
        case .string, .inserted: return RGBA(hex: 0x3FA45B)
        case .number: return RGBA(hex: 0xE07B30)
        case .keyword: return RGBA(hex: 0xA35FE0)
        case .type, .property, .tag: return RGBA(hex: 0x2A9BB8)
        case .function: return RGBA(hex: 0x4C7FE8)
        case .constant: return RGBA(hex: 0xD9553A)
        case .attribute: return RGBA(hex: 0xC9962A)
        case .meta: return RGBA(hex: 0xD04F9E)
        case .deleted: return RGBA(hex: 0xE04848)
        }
    }
}

// MARK: - The built-in sets (plan D12)

public extension TokenColors {
    /// A set from opaque `0xRRGGBB` values, one per kind.
    static func hex(comment: UInt32, string: UInt32, number: UInt32, keyword: UInt32, type: UInt32, function: UInt32,
                    constant: UInt32, property: UInt32, tag: UInt32, attribute: UInt32, meta: UInt32,
                    inserted: UInt32, deleted: UInt32) -> TokenColors {
        let values: [TokenKind: UInt32] = [
            .comment: comment, .string: string, .number: number, .keyword: keyword, .type: type, .function: function,
            .constant: constant, .property: property, .tag: tag, .attribute: attribute, .meta: meta,
            .inserted: inserted, .deleted: deleted,
        ]
        return TokenColors { RGBA(hex: values[$0]!) }
    }

    /// Designed for Downwrite (on the `#F3F3F6` card): a violet keyword, a blue function beside the accent and link.
    static let downwriteLight = hex(
        comment: 0x6E7180, string: 0x197C44, number: 0xB5470B, keyword: 0x9A2FB8, type: 0x0E7490, function: 0x3548C9,
        constant: 0xB5470B, property: 0x0E7490, tag: 0x0E7490, attribute: 0x975F0F, meta: 0xB4237A,
        inserted: 0x197C44, deleted: 0xC0262D)

    /// Designed for Downwrite (on the `#26262C` card).
    static let downwriteDark = hex(
        comment: 0x8C8C9C, string: 0x8FD19E, number: 0xF0A46C, keyword: 0xDD94F0, type: 0x6CCFE0, function: 0x86AFFF,
        constant: 0xF0A46C, property: 0x6CCFE0, tag: 0x6CCFE0, attribute: 0xE5C07B, meta: 0xF28FC8,
        inserted: 0x8FD19E, deleted: 0xFF8A8A)

    /// Catppuccin's "Language Defaults" on Latte (© 2021 Catppuccin, MIT): overlay2 comments, green strings, peach numbers
    /// and constants, mauve keywords, yellow types and attributes, blue functions, properties and tags, rosewater meta,
    /// green/red diff. Most are darkened towards black in 1 % steps to 4.7:1 on mantle `#E6E9EF` (comments to 3.3), since
    /// Latte's own colours are not designed to that contrast (yellow `#DF8E1D` is 2.15 there).
    static let catppuccinLatte = hex(
        comment: 0x7B7E92, string: 0x2E731F, number: 0xAD4407, keyword: 0x8337E5, type: 0x8F5B13, function: 0x1B5DDF,
        constant: 0xAD4407, property: 0x1B5DDF, tag: 0x1B5DDF, attribute: 0x8F5B13, meta: 0x8D584D,
        inserted: 0x2E731F, deleted: 0xCA0E37)

    /// Catppuccin's "Language Defaults" on Mocha, as published (all clear the floors on mantle `#181825`).
    static let catppuccinMocha = hex(
        comment: 0x9399B2, string: 0xA6E3A1, number: 0xFAB387, keyword: 0xCBA6F7, type: 0xF9E2AF, function: 0x89B4FA,
        constant: 0xFAB387, property: 0x89B4FA, tag: 0x89B4FA, attribute: 0xF9E2AF, meta: 0xF5E0DC,
        inserted: 0xA6E3A1, deleted: 0xF38BA8)

    /// Step 11 of the Radix scales (© 2021–2022 Modulz, MIT): slate comments, green strings, orange numbers, violet keywords,
    /// amber types and attributes, blue functions, crimson constants, cyan properties, teal tags, plum meta, green/red diff.
    /// Those under 4.7:1 on slate 3 `#F0F0F3` are darkened towards black in 1 % steps until they reach it.
    static let radixLight = hex(
        comment: 0x60646C, string: 0x1E7951, number: 0xB84600, keyword: 0x6550B9, type: 0x9C5B00, function: 0x0C6CC0,
        constant: 0xCB1D63, property: 0x0F748D, tag: 0x007868, attribute: 0x9C5B00, meta: 0x953EA3,
        inserted: 0x1E7951, deleted: 0xCA2B30)

    /// Step 11 of the Radix dark scales, as published.
    static let radixDark = hex(
        comment: 0xB0B4BA, string: 0x3DD68C, number: 0xFFA057, keyword: 0xBAA7FF, type: 0xFFCA16, function: 0x70B8FF,
        constant: 0xFF92AD, property: 0x4CCCE6, tag: 0x0BD8B6, attribute: 0xFFCA16, meta: 0xE796F3,
        inserted: 0x3DD68C, deleted: 0xFF9592)
}

// MARK: - On a palette

public extension Palette {
    /// The token colours this palette shows code in: its own set, or the one derived from its code colours.
    var tokens: TokenColors { customTokens ?? .derived(from: self) }

    /// This palette with its own token colours.
    func with(tokens: TokenColors?) -> Palette {
        var p = self
        p.customTokens = tokens
        return p
    }
}

// MARK: - As stored

/// The `tokens` object of a stored theme: `#RRGGBB` strings keyed by kind name. Decoding never fails: anything that is not
/// an object decodes as empty and any entry that is not a string is skipped, so a damaged `tokens` can never drop the theme
/// (spec R18); unknown kind names and unreadable colours are ignored when the theme is built (`StoredTheme.definition()`).
public struct TokenEntries: Codable, Equatable, Sendable {
    public var values: [String: String]

    public init(values: [String: String]) {
        self.values = values
    }

    /// Every kind of `colors`, as `#RRGGBB`.
    public init(_ colors: TokenColors) {
        var values: [String: String] = [:]
        for kind in TokenKind.allCases { values[kind.name] = colors[kind].hexString }
        self.values = values
    }

    private struct Key: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    public init(from decoder: Decoder) throws {
        var values: [String: String] = [:]
        if let container = try? decoder.container(keyedBy: Key.self) {
            for key in container.allKeys {
                if let value = try? container.decode(String.self, forKey: key) { values[key.stringValue] = value }
            }
        }
        self.values = values
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Key.self)
        for key in values.keys.sorted() { try container.encode(values[key]!, forKey: Key(stringValue: key)) }
    }

    /// The set these entries describe over `fallback`: each kind whose entry reads as a colour takes it (flattened over
    /// `background`), every other kind keeps the fallback's; then the whole set is made legible on `background`.
    func colors(over fallback: TokenColors, background: RGBA) -> TokenColors {
        TokenColors { kind in
            values[kind.name].flatMap { RGBA(cssHex: $0) }?.flattened(over: background) ?? fallback[kind]
        }.legible(on: background)
    }
}

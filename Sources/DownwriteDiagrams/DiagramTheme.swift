import Foundation

// The diagram colours (spec R5, R10, R11; plan D4, D6).
//
// `DiagramTheme` is beautiful-mermaid's theme input, unchanged in meaning: `bg`, `fg` and the optional `line`, `accent`,
// `muted`, `surface`, `border`. `ResolvedTheme` turns it into the twelve colours the writers use, with upstream's own
// mixing ratios (`original_src_theme.MIX`): `mix(p) = fg·p + bg·(1−p)` per sRGB channel, which is what the CSS
// `color-mix(in srgb, fg p%, bg)` upstream emitted computes. The only change from upstream is where the mixing happens:
// here, to concrete `#rrggbb` values, instead of in a `<style>` block. With `enforcesContrast` the R11 floors are applied
// on top (plan D6); without it the colours are upstream's exactly.

/// An sRGB colour, 0–255 per channel, with an alpha.
public struct DiagramColor: Hashable, Sendable {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8
    /// 0…1. Colours with an alpha below 1 are composited over the theme's page colour before they are used
    /// (`ResolvedTheme`), so the SVG only ever holds opaque `#rrggbb` values.
    public var alpha: Double

    public init(red: UInt8, green: UInt8, blue: UInt8, alpha: Double = 1) {
        self.red = red
        self.green = green
        self.blue = blue
        self.alpha = alpha.isFinite ? min(1, max(0, alpha)) : 1
    }

    /// `#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa` (the `#` is optional), any case. Anything else is nil.
    public init?(hex: String) {
        var s = Substring(hex.trimmingCharacters(in: .whitespaces))
        if s.hasPrefix("#") { s = s.dropFirst() }
        guard [3, 4, 6, 8].contains(s.count), s.allSatisfy(\.isHexDigit), s.allSatisfy(\.isASCII) else { return nil }
        var digits = Array(s).map { String($0) }
        if digits.count <= 4 { digits = digits.flatMap { [$0, $0] } }
        func byte(_ i: Int) -> UInt8 { UInt8(digits[i] + digits[i + 1], radix: 16) ?? 0 }
        let a = digits.count == 8 ? Double(byte(6)) / 255 : 1
        self.init(red: byte(0), green: byte(2), blue: byte(4), alpha: a)
    }

    /// `#rrggbb`, lower case. The alpha is not written.
    public var hex: String {
        let digits = Array("0123456789abcdef")
        var s = "#"
        for v in [red, green, blue] {
            s.append(digits[Int(v >> 4)])
            s.append(digits[Int(v & 0xF)])
        }
        return s
    }

    /// WCAG 2 relative luminance of the opaque colour.
    public var relativeLuminance: Double {
        func linear(_ v: UInt8) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2 contrast ratio, 1…21, of the opaque colours.
    public func contrastRatio(with other: DiagramColor) -> Double {
        let a = relativeLuminance, b = other.relativeLuminance
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    static let black = DiagramColor(red: 0, green: 0, blue: 0)
    static let white = DiagramColor(red: 255, green: 255, blue: 255)

    /// `self·p + other·(1−p)` per channel, rounded to the nearest integer (half away from zero), opaque.
    func mixed(with other: DiagramColor, _ p: Double) -> DiagramColor {
        func ch(_ a: UInt8, _ b: UInt8) -> UInt8 {
            let v = (Double(a) * p + Double(b) * (1 - p)).rounded()
            return UInt8(max(0, min(255, v.isFinite ? v : 0)))
        }
        return DiagramColor(red: ch(red, other.red), green: ch(green, other.green), blue: ch(blue, other.blue))
    }

    /// The colour composited over an opaque background (alpha 1 gives the colour itself).
    func over(_ background: DiagramColor) -> DiagramColor {
        alpha >= 1 ? DiagramColor(red: red, green: green, blue: blue) : mixed(with: background, alpha)
    }
}

/// beautiful-mermaid's theme inputs (spec *Interfaces*; plan D6 drops the font family, a constant here).
public struct DiagramTheme: Hashable, Sendable {
    public var bg: DiagramColor
    public var fg: DiagramColor
    public var line: DiagramColor?
    public var accent: DiagramColor?
    public var muted: DiagramColor?
    public var surface: DiagramColor?
    public var border: DiagramColor?
    /// Apply the R11 contrast floors (plan D6). Off: upstream's colours exactly.
    public var enforcesContrast: Bool

    public init(bg: DiagramColor, fg: DiagramColor, line: DiagramColor? = nil, accent: DiagramColor? = nil,
                muted: DiagramColor? = nil, surface: DiagramColor? = nil, border: DiagramColor? = nil,
                enforcesContrast: Bool = false) {
        self.bg = bg
        self.fg = fg
        self.line = line
        self.accent = accent
        self.muted = muted
        self.surface = surface
        self.border = border
        self.enforcesContrast = enforcesContrast
    }

    /// One of upstream's fifteen built-in themes by its name (`original_src_theme.THEMES`), nil for any other name.
    static func upstream(_ name: String) -> DiagramTheme? {
        guard let c = original_src_theme.THEMES[name] else { return nil }
        return DiagramTheme(strings: c.bg, c.fg, c.line, c.accent, c.muted, c.surface, c.border)
    }

    /// From upstream's hex strings; an input that does not parse is left out (a required one falls back to upstream's
    /// defaults, `#FFFFFF` / `#27272A`).
    init(strings bg: String?, _ fg: String?, _ line: String? = nil, _ accent: String? = nil, _ muted: String? = nil,
         _ surface: String? = nil, _ border: String? = nil, enforcesContrast: Bool = false) {
        self.init(bg: bg.flatMap(DiagramColor.init(hex:)) ?? DiagramColor(red: 0xFF, green: 0xFF, blue: 0xFF),
                  fg: fg.flatMap(DiagramColor.init(hex:)) ?? DiagramColor(red: 0x27, green: 0x27, blue: 0x2A),
                  line: line.flatMap(DiagramColor.init(hex:)), accent: accent.flatMap(DiagramColor.init(hex:)),
                  muted: muted.flatMap(DiagramColor.init(hex:)), surface: surface.flatMap(DiagramColor.init(hex:)),
                  border: border.flatMap(DiagramColor.init(hex:)), enforcesContrast: enforcesContrast)
    }

    static let zincLight = upstream("zinc-light")!
    static let zincDark = upstream("zinc-dark")!
    static let tokyoNight = upstream("tokyo-night")!
    static let catppuccinLatte = upstream("catppuccin-latte")!
    static let githubDark = upstream("github-dark")!
}

/// The derived colours a theme resolves to, read-only (plan D6). This is the one place outside the writers that sees
/// them: tests check the R11 floors on it, and the app reads the page and label colours from it for cards it draws
/// itself (the unsupported-type note). Every value is what the SVG writers emit for the same theme.
public struct DiagramResolvedColors: Equatable, Sendable {
    /// The page (upstream's `--bg`).
    public let page: DiagramColor
    /// Node labels; drawn on `nodeFill` and on `groupHeader` (class and ER headers).
    public let text: DiagramColor
    /// Group titles and block labels; drawn on `groupHeader`.
    public let textSecondary: DiagramColor
    /// Edge labels and sequence notes; notes are drawn on `groupHeader`.
    public let textMuted: DiagramColor
    /// Edges, against the page.
    public let line: DiagramColor
    /// Arrowheads, against the page.
    public let arrow: DiagramColor
    public let nodeFill: DiagramColor
    public let nodeStroke: DiagramColor
    /// Group (subgraph, class/ER header) and sequence note fill.
    public let groupHeader: DiagramColor
    /// The first eight series colours (slices, sections, xychart series).
    public let series: [DiagramColor]
    /// The text colour drawn on each of `series`: black or white.
    public let onSeries: [DiagramColor]

    public static let seriesCount = 8
}

extension DiagramTheme {
    /// The colours this theme resolves to, as the SVG writers use them.
    public var resolvedColors: DiagramResolvedColors {
        let r = ResolvedTheme(self)
        let indices = 0..<DiagramResolvedColors.seriesCount
        return DiagramResolvedColors(page: r.bg, text: r.text, textSecondary: r.textSec, textMuted: r.textMuted,
                                     line: r.line, arrow: r.arrow, nodeFill: r.nodeFill, nodeStroke: r.nodeStroke,
                                     groupHeader: r.groupHeader, series: indices.map(r.series),
                                     onSeries: indices.map(r.onSeries))
    }
}

/// The colours the SVG writers use, every one concrete (plan D4).
struct ResolvedTheme: Sendable {
    let theme: DiagramTheme
    /// The page. Upstream's `--bg`: label pills, hollow markers and ER circles are filled with it; the SVG itself has
    /// no background.
    let bg: DiagramColor
    let fg: DiagramColor
    let text: DiagramColor
    let textSec: DiagramColor
    let textMuted: DiagramColor
    let textFaint: DiagramColor
    let line: DiagramColor
    let arrow: DiagramColor
    let nodeFill: DiagramColor
    let nodeStroke: DiagramColor
    let groupFill: DiagramColor
    let groupHeader: DiagramColor
    let innerStroke: DiagramColor
    let keyBadge: DiagramColor
    /// Series 0 and the base of the others: `accent`, else upstream's `CHART_ACCENT_FALLBACK` (`#3b82f6`).
    let seriesAccent: DiagramColor

    /// The R11 floors (plan D6).
    static let textFloor = 4.5
    static let lineFloor = 3.0
    static let seriesFloor = 3.0

    init(_ theme: DiagramTheme) {
        self.theme = theme
        let bg = theme.bg.over(DiagramColor.white)
        let fg = theme.fg.over(bg)
        func opt(_ c: DiagramColor?) -> DiagramColor? { c.map { $0.over(bg) } }
        let mix = original_src_theme.MIX
        func m(_ p: Int) -> DiagramColor { fg.mixed(with: bg, Double(p) / 100) }
        let muted = opt(theme.muted)
        self.bg = bg
        self.fg = fg
        var text = fg
        var textSec = muted ?? m(mix.textSec)
        var textMuted = muted ?? m(mix.textMuted)
        textFaint = m(mix.textFaint)
        var line = opt(theme.line) ?? m(mix.line)
        var arrow = opt(theme.accent) ?? m(mix.arrow)
        var nodeFill = opt(theme.surface) ?? m(mix.nodeFill)
        nodeStroke = opt(theme.border) ?? m(mix.nodeStroke)
        groupFill = bg
        var groupHeader = m(mix.groupHeader)
        innerStroke = m(mix.innerStroke)
        keyBadge = m(mix.keyBadge)
        var accent = opt(theme.accent) ?? DiagramColor(hex: CHART_ACCENT_FALLBACK)!
        if theme.enforcesContrast {
            // Node labels sit on the node fill and on class/ER headers; group titles (`textSec`) and sequence notes
            // (`textMuted`) on the header/note fill. Edges and arrowheads are checked against the page.
            text = Self.nudged(text, against: [nodeFill, groupHeader], floor: Self.textFloor)
            // On a mid-luminance page even black or white text can miss 4.5 on a fill that is mixed toward the text
            // (the page itself is barely 4.58 from the better pole): then the fill moves away from the text instead.
            nodeFill = Self.nudged(nodeFill, against: [text], floor: Self.textFloor)
            groupHeader = Self.nudged(groupHeader, against: [text], floor: Self.textFloor)
            textSec = Self.nudged(textSec, against: [groupHeader], floor: Self.textFloor)
            textMuted = Self.nudged(textMuted, against: [groupHeader], floor: Self.textFloor)
            line = Self.nudged(line, against: [bg], floor: Self.lineFloor)
            arrow = Self.nudged(arrow, against: [bg], floor: Self.lineFloor)
            accent = Self.nudged(accent, against: [bg], floor: Self.seriesFloor)
        }
        self.text = text
        self.nodeFill = nodeFill
        self.groupHeader = groupHeader
        self.textSec = textSec
        self.textMuted = textMuted
        self.line = line
        self.arrow = arrow
        seriesAccent = accent
    }

    /// `color` unchanged when it meets `floor` against every background, else mixed toward the better of black and
    /// white (decided by the first background) in 1 % steps until it does, or the pole itself.
    static func nudged(_ color: DiagramColor, against backgrounds: [DiagramColor], floor: Double) -> DiagramColor {
        func meets(_ c: DiagramColor) -> Bool { backgrounds.allSatisfy { c.contrastRatio(with: $0) >= floor } }
        guard !meets(color), let first = backgrounds.first else { return color }
        let pole = DiagramColor.black.contrastRatio(with: first) >= DiagramColor.white.contrastRatio(with: first)
            ? DiagramColor.black : DiagramColor.white
        for step in 1...100 {
            let c = pole.mixed(with: color, Double(step) / 100)
            if meets(c) { return c }
        }
        return pole
    }

    /// Upstream's `getSeriesColor(i, accent, bg)` (`src_xychart_colors.swift`), floored at 3.0 against the page when
    /// the theme enforces contrast.
    func series(_ index: Int) -> DiagramColor {
        if index <= 0 { return seriesAccent }
        let c = DiagramColor(hex: getSeriesColor(index, seriesAccent.hex, bg.hex)) ?? seriesAccent
        return theme.enforcesContrast ? Self.nudged(c, against: [bg], floor: Self.seriesFloor) : c
    }

    /// Upstream's bar fill, `color-mix(in srgb, bg 75%, series 25%)`.
    func seriesFill(_ index: Int) -> DiagramColor { bg.mixed(with: series(index), 0.75) }

    /// Text drawn on a series colour: black or white, whichever contrasts more.
    func onSeries(_ index: Int) -> DiagramColor { onColor(series(index)) }

    /// Text drawn on any filled colour: black or white, whichever contrasts more (the rule of `onSeries`).
    func onColor(_ c: DiagramColor) -> DiagramColor {
        DiagramColor.black.contrastRatio(with: c) >= DiagramColor.white.contrastRatio(with: c)
            ? DiagramColor.black : DiagramColor.white
    }

    /// A colour from the source (`style`, `classDef`, `linkStyle`): a hex value or a CSS colour name, composited over
    /// the page. Anything else (`url(…)`, `var(…)`, functions, unknown names) is nil, and the writer uses the theme's
    /// colour instead, so nothing from the source reaches a colour attribute unparsed (R5, R6).
    func userColor(_ css: String) -> DiagramColor? {
        let s = css.trimmingCharacters(in: .whitespaces).lowercased()
        if s.hasPrefix("#") { return DiagramColor(hex: s)?.over(bg) }
        if let named = Self.namedColors[s] { return DiagramColor(hex: named) }
        return nil
    }

    /// A stroke width from the source (`4px`, `2`, `1.5`): finite, 0…20, else nil.
    func userLength(_ css: String) -> Double? {
        var s = css.trimmingCharacters(in: .whitespaces).lowercased()
        if s.hasSuffix("px") { s = String(s.dropLast(2)) }
        guard let v = Double(s), v.isFinite, v >= 0 else { return nil }
        return min(v, 20)
    }

    /// The CSS named colours people write in Mermaid styles (CSS Color 4's basic and common extended names).
    static let namedColors: [String: String] = [
        "black": "#000000", "white": "#ffffff", "red": "#ff0000", "green": "#008000", "blue": "#0000ff",
        "yellow": "#ffff00", "orange": "#ffa500", "purple": "#800080", "pink": "#ffc0cb", "gray": "#808080",
        "grey": "#808080", "silver": "#c0c0c0", "maroon": "#800000", "olive": "#808000", "lime": "#00ff00",
        "aqua": "#00ffff", "cyan": "#00ffff", "teal": "#008080", "navy": "#000080", "fuchsia": "#ff00ff",
        "magenta": "#ff00ff", "brown": "#a52a2a", "gold": "#ffd700", "coral": "#ff7f50", "salmon": "#fa8072",
        "tomato": "#ff6347", "crimson": "#dc143c", "indigo": "#4b0082", "violet": "#ee82ee", "orchid": "#da70d6",
        "plum": "#dda0dd", "lavender": "#e6e6fa", "beige": "#f5f5dc", "ivory": "#fffff0", "khaki": "#f0e68c",
        "tan": "#d2b48c", "chocolate": "#d2691e", "sienna": "#a0522d", "skyblue": "#87ceeb",
        "lightblue": "#add8e6", "lightgreen": "#90ee90", "lightgray": "#d3d3d3", "lightgrey": "#d3d3d3",
        "darkgray": "#a9a9a9", "darkgrey": "#a9a9a9", "darkblue": "#00008b", "darkgreen": "#006400",
        "darkred": "#8b0000", "darkorange": "#ff8c00", "steelblue": "#4682b4", "royalblue": "#4169e1",
        "dodgerblue": "#1e90ff", "slategray": "#708090", "slategrey": "#708090", "whitesmoke": "#f5f5f5",
        "gainsboro": "#dcdcdc", "turquoise": "#40e0d0", "seagreen": "#2e8b57", "forestgreen": "#228b22",
        "firebrick": "#b22222", "hotpink": "#ff69b4", "deeppink": "#ff1493", "mintcream": "#f5fffa",
        "honeydew": "#f0fff0", "aliceblue": "#f0f8ff", "lightyellow": "#ffffe0", "wheat": "#f5deb3",
    ]
}

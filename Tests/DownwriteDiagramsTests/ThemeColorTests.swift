import XCTest
@testable import DownwriteDiagrams

/// Spec R10 (colour parity with upstream's CSS formulas) and R11's floors as `ResolvedTheme` applies them (plan D6).
final class ThemeColorTests: XCTestCase {

    // MARK: - Upstream's formulas, computed here without the module's colour code

    struct RGB: Hashable { var r, g, b: Double }

    static func parse(_ hex: String) -> RGB {
        var s = hex.hasPrefix("#") ? String(hex.dropFirst()) : hex
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        let v = Int(s.prefix(6), radix: 16)!
        return RGB(r: Double((v >> 16) & 255), g: Double((v >> 8) & 255), b: Double(v & 255))
    }

    /// CSS `color-mix(in srgb, a p%, b)`.
    static func cssMix(_ a: RGB, _ p: Double, _ b: RGB) -> RGB {
        RGB(r: a.r * p + b.r * (1 - p), g: a.g * p + b.g * (1 - p), b: a.b * p + b.b * (1 - p))
    }

    /// `getSeriesColor` from beautiful-mermaid's `xychart/colors.ts`, written again from its description: HSL of the
    /// accent, saturation clamped to 55…85, tier ⌈i/2⌉, alternate dark/light (flipped on a dark page), lightness
    /// max(25, 48 − 13·tier) or min(78, 55 + 11·tier), hue −8·tier or +12·tier.
    static func seriesColour(_ i: Int, accent: RGB, bg: RGB) -> RGB {
        if i == 0 { return accent }
        func hsl(_ c: RGB) -> (Double, Double, Double) {
            let r = c.r / 255, g = c.g / 255, b = c.b / 255
            let mx = max(r, g, b), mn = min(r, g, b), l = (mx + mn) / 2
            if mx == mn { return (0, 0, l) }
            let d = mx - mn
            let s = l > 0.5 ? d / (2 - mx - mn) : d / (mx + mn)
            var h: Double
            if mx == r { h = (g - b) / d + (g < b ? 6 : 0) } else if mx == g { h = (b - r) / d + 2 } else { h = (r - g) / d + 4 }
            h *= 60
            return (h, s, l)
        }
        let (h, s0, _) = hsl(accent)
        let s = min(0.85, max(0.55, s0))
        let tier = Double((i + 1) / 2)
        let darkPage = hsl(bg).2 < 0.5
        let dark = darkPage ? i % 2 == 0 : i % 2 == 1
        let l = dark ? max(25, 48 - tier * 13) / 100 : min(78, 55 + tier * 11) / 100
        var hue = (h + (dark ? -8 : 12) * tier).truncatingRemainder(dividingBy: 360)
        if hue < 0 { hue += 360 }
        // HSL → RGB (CSS Color 4's algorithm).
        func f(_ n: Double) -> Double {
            let k = (n + hue / 30).truncatingRemainder(dividingBy: 12)
            let a = s * min(l, 1 - l)
            return (l - a * max(-1, min(k - 3, 9 - k, 1))) * 255
        }
        return RGB(r: f(0), g: f(8), b: f(4))
    }

    /// Every colour upstream's CSS gives for a theme, plus `series` series colours and their bar fills.
    static func expectedColours(_ name: String, series: Int = 4) -> [RGB] {
        let t = original_src_theme.THEMES[name]!
        let bg = parse(t.bg), fg = parse(t.fg)
        func mix(_ p: Double) -> RGB { cssMix(fg, p / 100, bg) }
        let muted = t.muted.map(parse)
        var out: [RGB] = [
            bg, fg,
            muted ?? mix(60), muted ?? mix(40), mix(25),
            t.line.map(parse) ?? mix(50), t.accent.map(parse) ?? mix(85),
            t.surface.map(parse) ?? mix(3), t.border.map(parse) ?? mix(20),
            mix(5), mix(12), mix(10),
        ]
        let accent = parse(t.accent ?? "#3b82f6")
        for i in 0..<series {
            let c = seriesColour(i, accent: accent, bg: bg)
            out.append(c)
            out.append(cssMix(bg, 0.75, c))
        }
        return out
    }

    static func close(_ hex: String, _ c: RGB) -> Bool {
        let v = parse(hex)
        return abs(v.r - c.r) <= 1 && abs(v.g - c.g) <= 1 && abs(v.b - c.b) <= 1
    }

    // MARK: - Tests

    static let parityThemes = ["zinc-light", "zinc-dark", "tokyo-night", "catppuccin-latte", "github-dark"]
    static let parityFixtures = ["flowchart-readme", "state-composite", "sequence-blocks", "class-readme", "er-readme",
                                 "xychart-bar-line"]

    /// R10: with the floors off, every colour in the SVG is one upstream's CSS would give, within 1/255 per channel.
    func testColoursMatchUpstreamFormulas() throws {
        for name in Self.parityThemes {
            let theme = try XCTUnwrap(DiagramTheme.upstream(name))
            XCTAssertFalse(theme.enforcesContrast)
            let expected = Self.expectedColours(name)
            for fixture in Self.parityFixtures {
                let svg = try DiagramFixtures.svg(try DiagramFixtures.named(fixture).source, theme)
                let colours = SVGScan.colours(svg)
                XCTAssertGreaterThanOrEqual(colours.count, 4, "\(fixture) in \(name) has hardly any colour")
                for c in colours.sorted() where !expected.contains(where: { Self.close(c, $0) }) {
                    XCTFail("\(fixture) in \(name): \(c) is not one of upstream's colours")
                }
            }
        }
    }

    /// Spot values from the probe's table, zinc-light (fg #27272A on white).
    func testZincLightDerivedColours() {
        let t = ResolvedTheme(.zincLight)
        XCTAssertEqual(t.line.hex, "#939395")       // mix 50
        XCTAssertEqual(t.nodeFill.hex, "#f9f9f9")   // mix 3
        XCTAssertEqual(t.nodeStroke.hex, "#d4d4d4") // mix 20
        XCTAssertEqual(t.textSec.hex, "#7d7d7f")    // mix 60
        XCTAssertEqual(t.arrow.hex, "#47474a")      // mix 85
        XCTAssertEqual(t.series(0).hex, "#3b82f6")  // no accent: upstream's fallback
        XCTAssertEqual(t.series(1).hex, getSeriesColor(1, "#3b82f6", "#FFFFFF"))
    }

    /// R11 (plan D6): on a deliberately weak theme the floors are met with `enforcesContrast`, and nothing moves without it.
    func testFloorsWhenContrastIsEnforced() throws {
        let weak = DiagramTheme(bg: DiagramColor(hex: "#f4f4f4")!, fg: DiagramColor(hex: "#9a9a9a")!,
                                line: DiagramColor(hex: "#e0e0e0")!, accent: DiagramColor(hex: "#ffe08a")!)
        var enforced = weak
        enforced.enforcesContrast = true
        let plain = ResolvedTheme(weak), t = ResolvedTheme(enforced)

        XCTAssertLessThan(plain.text.contrastRatio(with: plain.nodeFill), 4.5, "the sample is not weak enough")
        XCTAssertLessThan(plain.line.contrastRatio(with: plain.bg), 3.0)

        XCTAssertGreaterThanOrEqual(t.text.contrastRatio(with: t.nodeFill), 4.5)
        XCTAssertGreaterThanOrEqual(t.text.contrastRatio(with: t.groupHeader), 4.5)
        XCTAssertGreaterThanOrEqual(t.textSec.contrastRatio(with: t.groupHeader), 4.5)
        XCTAssertGreaterThanOrEqual(t.textMuted.contrastRatio(with: t.groupHeader), 4.5)
        XCTAssertGreaterThanOrEqual(t.line.contrastRatio(with: t.bg), 3.0)
        XCTAssertGreaterThanOrEqual(t.arrow.contrastRatio(with: t.bg), 3.0)
        for i in 0..<12 {
            XCTAssertGreaterThanOrEqual(t.series(i).contrastRatio(with: t.bg), 3.0, "series \(i)")
            let on = t.onSeries(i)
            XCTAssertTrue(on == .black || on == .white)
            let other: DiagramColor = on == .black ? .white : .black
            XCTAssertGreaterThanOrEqual(on.contrastRatio(with: t.series(i)), other.contrastRatio(with: t.series(i)))
        }
        // Fills are never nudged, and a colour already past its floor keeps its value.
        XCTAssertEqual(t.nodeFill, plain.nodeFill)
        XCTAssertEqual(t.groupHeader, plain.groupHeader)
        XCTAssertEqual(t.bg, plain.bg)
        let strong = ResolvedTheme(DiagramTheme(bg: .white, fg: DiagramColor(hex: "#111111")!, enforcesContrast: true))
        XCTAssertEqual(strong.text.hex, "#111111")
        // A nudge goes toward black on a light page.
        XCTAssertLessThan(t.text.relativeLuminance, plain.text.relativeLuminance)
        // The floors reach the SVG.
        let svg = try DiagramFixtures.svg(try DiagramFixtures.named("flowchart-readme").source, enforced)
        XCTAssertTrue(svg.contains("stroke=\"\(t.line.hex)\""))
        XCTAssertFalse(svg.contains("stroke=\"\(plain.line.hex)\""))
    }

    /// On a dark page a nudge goes toward white.
    func testFloorsOnADarkPage() {
        let t = ResolvedTheme(DiagramTheme(bg: DiagramColor(hex: "#101010")!, fg: DiagramColor(hex: "#3a3a3a")!, enforcesContrast: true))
        XCTAssertGreaterThanOrEqual(t.text.contrastRatio(with: t.nodeFill), 4.5)
        XCTAssertGreaterThan(t.text.relativeLuminance, DiagramColor(hex: "#3a3a3a")!.relativeLuminance)
        XCTAssertGreaterThanOrEqual(t.line.contrastRatio(with: t.bg), 3.0)
    }

    func testDiagramColor() throws {
        XCTAssertEqual(DiagramColor(hex: "#ABC")?.hex, "#aabbcc")
        XCTAssertEqual(DiagramColor(hex: "a1b2c3")?.hex, "#a1b2c3")
        XCTAssertEqual(try XCTUnwrap(DiagramColor(hex: "#ff000080")).alpha, 128.0 / 255, accuracy: 1e-9)
        XCTAssertEqual(DiagramColor(hex: "#f008")?.hex, "#ff0000")
        for bad in ["", "#", "#12", "#12345", "#gggggg", "red", "#１２３", "#1234567", "url(#a)"] {
            XCTAssertNil(DiagramColor(hex: bad), bad)
        }
        XCTAssertEqual(DiagramColor.black.contrastRatio(with: .white), 21, accuracy: 1e-9)
        XCTAssertEqual(DiagramColor.white.relativeLuminance, 1, accuracy: 1e-12)
        XCTAssertEqual(DiagramColor(hex: "#777777")!.contrastRatio(with: .white), 4.48, accuracy: 0.01)
        // A colour with alpha is composited over the page before use.
        let t = ResolvedTheme(DiagramTheme(bg: .white, fg: .black, surface: DiagramColor(hex: "#00000080")))
        XCTAssertEqual(t.nodeFill.hex, "#7f7f7f")
        XCTAssertEqual(t.userColor("#ff000000")?.hex, "#ffffff")
        XCTAssertNil(t.userColor("url(#x)"))
        XCTAssertNil(t.userColor("var(--a)"))
        XCTAssertEqual(t.userColor(" Navy ")?.hex, "#000080")
        XCTAssertEqual(t.userLength("4px"), 4)
        XCTAssertNil(t.userLength("-1"))
        XCTAssertNil(t.userLength("nan"))
    }
}

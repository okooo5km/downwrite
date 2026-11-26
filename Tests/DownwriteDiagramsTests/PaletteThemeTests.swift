import XCTest
@testable import DownwriteDiagrams
import DownwriteCore

/// Downwrite's palettes through the renderer (spec R10a, R11; plan D6): the step-4 scan over a flowchart drawn in each
/// built-in theme, and the record of which derived colours the R11 floors move.
final class PaletteThemeTests: XCTestCase {
    func testAFlowchartInEachBuiltInThemePassesTheScanAndUsesThatThemesColours() throws {
        let fixture = try DiagramFixtures.named("flowchart-readme")
        var colours: [String: Set<String>] = [:]
        for t in ThemeCatalog.builtIn {
            let theme = t.palette.diagramTheme()
            let svg = try DiagramFixtures.svg(fixture.source, theme)
            XCTAssertEqual(SVGScan.problems(svg), [], t.id)
            let found = SVGScan.colours(svg)
            let resolved = theme.resolvedColors
            for (what, c) in [("text", resolved.text), ("line", resolved.line), ("node fill", resolved.nodeFill)] {
                XCTAssertTrue(found.contains(c.hex), "\(t.id): \(what) \(c.hex) not in \(found.sorted())")
            }
            colours[t.id] = found
        }
        for (light, dark) in [("downwrite-light", "downwrite-dark"), ("catppuccin-latte", "catppuccin-mocha"), ("radix-light", "radix-dark")] {
            let l = colours[light, default: []], d = colours[dark, default: []]
            XCTAssertFalse(l.isEmpty, light)
            XCTAssertNotEqual(l, d, "\(light) and \(dark)")
            XCTAssertEqual(l.intersection(d).subtracting(["none"]), [], "\(light) and \(dark) share colours")
        }
    }

    // MARK: - The nudge record (plan D6)

    struct Nudge: Equatable, CustomStringConvertible {
        var role: String
        var from: String
        var to: String
        var delta: Int
        var description: String { "\(role) \(from)→\(to) (Δ\(delta))" }
    }

    /// Every derived colour the floors change for a theme, with its largest per-channel change.
    static func nudges(_ theme: DiagramTheme) -> [Nudge] {
        var off = theme
        off.enforcesContrast = false
        var on = theme
        on.enforcesContrast = true
        let a = off.resolvedColors, b = on.resolvedColors
        var pairs: [(String, DiagramColor, DiagramColor)] = [
            ("text", a.text, b.text), ("textSec", a.textSecondary, b.textSecondary), ("textMuted", a.textMuted, b.textMuted),
            ("line", a.line, b.line), ("arrow", a.arrow, b.arrow), ("nodeFill", a.nodeFill, b.nodeFill),
            ("groupHeader", a.groupHeader, b.groupHeader),
        ]
        for i in 0..<DiagramResolvedColors.seriesCount { pairs.append(("series\(i)", a.series[i], b.series[i])) }
        return pairs.compactMap { role, x, y in
            guard x != y else { return nil }
            let delta = max(abs(Int(x.red) - Int(y.red)), abs(Int(x.green) - Int(y.green)), abs(Int(x.blue) - Int(y.blue)))
            return Nudge(role: role, from: x.hex, to: y.hex, delta: delta)
        }
    }

    static let upstreamNames = original_src_theme.THEMES.keys.sorted()

    func testTheNudgeRecord() throws {
        XCTAssertEqual(Self.upstreamNames.count, 15)
        var rows: [(String, [Nudge])] = ThemeCatalog.builtIn.map { ("downwrite:\($0.id)", Self.nudges($0.palette.diagramTheme())) }
        rows += try Self.upstreamNames.map { name in ("upstream:\(name)", Self.nudges(try XCTUnwrap(DiagramTheme.upstream(name)))) }
        for (name, n) in rows {
            print("NUDGE: \(name): " + (n.isEmpty ? "none" : n.map(\.description).joined(separator: ", ")))
        }
        // Downwrite's own themes: only series colours move, and Catppuccin Latte's edges (recorded in plan.md).
        let roles = Dictionary(uniqueKeysWithValues: rows.map { ($0.0, $0.1.map(\.role)) })
        XCTAssertEqual(roles["downwrite:downwrite-light"], ["series4", "series6"])
        XCTAssertEqual(roles["downwrite:catppuccin-latte"], ["line", "series4", "series6"])
        XCTAssertEqual(roles["downwrite:radix-light"], ["series4", "series6"])
        XCTAssertEqual(roles["downwrite:downwrite-dark"], ["series2", "series4", "series6"])
        XCTAssertEqual(roles["downwrite:catppuccin-mocha"], ["series2", "series4", "series6"])
        XCTAssertEqual(roles["downwrite:radix-dark"], ["series2", "series4", "series6"])
        // No built-in or upstream theme needs its fills moved (that is for mid-grey imported pages).
        XCTAssertFalse(rows.contains { $0.1.contains { $0.role == "nodeFill" || $0.role == "groupHeader" } })
    }
}

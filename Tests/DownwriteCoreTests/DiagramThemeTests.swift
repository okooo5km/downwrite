import XCTest
@testable import DownwriteCore
import DownwriteDiagrams

/// The diagram theme of a palette (spec R10a, R11; plan D6). The colours are read the way the renderer resolves them,
/// through `DiagramTheme.resolvedColors`, for the six built-in themes and the same 300 random imported themes
/// `VSCodeThemeTests` checks.
final class DiagramThemeTests: XCTestCase {
    func testThePaletteMapsOntoTheLibrarysFourInputs() {
        for t in ThemeCatalog.builtIn {
            let p = t.palette, d = p.diagramTheme()
            XCTAssertEqual(d.bg, Self.color(p.background), t.id)
            XCTAssertEqual(d.fg, Self.color(p.text), t.id)
            XCTAssertEqual(d.accent, Self.color(p.accent), t.id)
            XCTAssertEqual(d.muted, Self.color(p.secondaryText), t.id)
            XCTAssertNil(d.line, t.id)
            XCTAssertNil(d.surface, t.id)
            XCTAssertNil(d.border, t.id)
            XCTAssertTrue(d.enforcesContrast, t.id)
        }
        // The light Downwrite palette, written out.
        let light = Palette.palette(for: .light).diagramTheme()
        XCTAssertEqual([light.bg.hex, light.fg.hex, light.accent?.hex, light.muted?.hex], ["#ffffff", "#24242b", "#4054d6", "#66666f"])
    }

    func testTheMappingIsPure() throws {
        let palettes = ThemeCatalog.builtIn.map(\.palette) + (try VSCodeThemeTests.randomThemePalettes().prefix(20))
        for p in palettes {
            XCTAssertEqual(p.diagramTheme(), p.diagramTheme())
            XCTAssertEqual(p.diagramTheme().resolvedColors, p.diagramTheme().resolvedColors)
        }
    }

    /// R11 for the six built-in themes.
    func testBuiltInThemesMeetTheContrastFloors() {
        XCTAssertEqual(ThemeCatalog.builtIn.count, 6)
        for t in ThemeCatalog.builtIn { Self.assertFloors(t.palette, t.id) }
    }

    /// R11 for the 300 random imported themes.
    func testRandomImportedThemesMeetTheContrastFloors() throws {
        let palettes = try VSCodeThemeTests.randomThemePalettes()
        XCTAssertEqual(palettes.count, 300)
        var movedFills = 0
        for (i, p) in palettes.enumerated() {
            Self.assertFloors(p, "random #\(i)")
            var plain = p.diagramTheme()
            plain.enforcesContrast = false
            let a = plain.resolvedColors, b = p.diagramTheme().resolvedColors
            if a.nodeFill != b.nodeFill || a.groupHeader != b.groupHeader { movedFills += 1 }
        }
        print("NUDGE: random imported themes whose node fill or group header moved: \(movedFills) of 300")
    }

    /// R10a: no stored field. A theme stored before diagrams were themed loads unchanged and gets a diagram theme.
    func testAThemeStoredBeforeThisChangeGetsADiagramTheme() throws {
        let json = ##"{"version":1,"id":"custom-night-dark","name":"Night","appearance":"dark","source":"night.json","colors":{"background":"#101820","text":"#E0E8F0","secondaryText":"#9AA4B0","marker":"#5F6B78","accent":"#6AA9FF","link":"#7CB7FF","codeText":"#E0E8F0","codeBackground":"#17212B","inlineCodeBackground":"#223040","quoteBar":"#4488FF73","highlightBackground":"#F0C04059","rule":"#2C3948","selection":"#4488FF55"}}"##
        let stored = try JSONDecoder().decode(StoredTheme.self, from: Data(json.utf8))
        let theme = try XCTUnwrap(stored.definition())
        let palette = ThemeLibrary(imported: [theme]).palette(id: theme.id, for: .dark)
        XCTAssertEqual(palette, theme.palette)
        let d = palette.diagramTheme()
        XCTAssertEqual([d.bg.hex, d.fg.hex, d.accent?.hex, d.muted?.hex], ["#101820", "#e0e8f0", "#6aa9ff", "#9aa4b0"])
        Self.assertFloors(palette, "stored Night")
        // Writing it back still writes exactly the palette keys.
        let rewritten = StoredTheme(id: theme.id, name: theme.name, appearance: .dark, source: "night.json", palette: palette)
        XCTAssertEqual(Set(rewritten.colors.keys), Set(stored.colors.keys))
    }

    func testTheUnsupportedNoteWording() {
        XCTAssertEqual(MermaidSupport.unsupportedNote(kind: "journey"), "Downwrite cannot draw journey diagrams yet.")
        XCTAssertEqual(MermaidSupport.unsupportedNote(kind: "gitGraph"), "Downwrite cannot draw gitGraph diagrams yet.")
        XCTAssertEqual(MermaidSupport.unsupportedNote(kind: "  quadrantChart \n"), "Downwrite cannot draw quadrantChart diagrams yet.")
        let long = String(repeating: "x", count: 60)
        XCTAssertEqual(MermaidSupport.unsupportedNote(kind: long), "Downwrite cannot draw \(String(repeating: "x", count: 40)) diagrams yet.")
        XCTAssertEqual(MermaidSupport.unsupportedNote(kind: " "), "Downwrite cannot draw this diagram yet.")
        // The kind the renderer reports for an unsupported source, as written.
        guard case .unsupported(let kind) = NativeMermaid.render("journey\n  title My day", theme: Palette.palette(for: .light).diagramTheme()) else {
            return XCTFail("journey is not unsupported")
        }
        XCTAssertEqual(MermaidSupport.unsupportedNote(kind: kind), "Downwrite cannot draw journey diagrams yet.")
    }

    // MARK: Helpers

    static func color(_ c: RGBA) -> DiagramColor {
        func byte(_ v: Double) -> UInt8 { UInt8((min(max(v, 0), 1) * 255).rounded()) }
        return DiagramColor(red: byte(c.r), green: byte(c.g), blue: byte(c.b), alpha: c.a)
    }

    /// Spec R11 on the colours the renderer uses for this palette.
    static func assertFloors(_ p: Palette, _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        let c = p.diagramTheme().resolvedColors
        func check(_ fg: DiagramColor, _ bg: DiagramColor, _ floor: Double, _ what: String) {
            let ratio = fg.contrastRatio(with: bg)
            XCTAssertGreaterThanOrEqual(ratio, floor, "\(label): \(what) \(fg.hex) on \(bg.hex) is \(ratio)", file: file, line: line)
        }
        check(c.text, c.nodeFill, 4.5, "label text on node fill")
        check(c.text, c.groupHeader, 4.5, "label text on group header")
        check(c.textSecondary, c.groupHeader, 4.5, "group title on group header")
        check(c.textMuted, c.groupHeader, 4.5, "note text on note fill")
        check(c.line, c.page, 3.0, "edges against the page")
        check(c.arrow, c.page, 3.0, "arrowheads against the page")
        XCTAssertEqual(c.series.count, 8, label, file: file, line: line)
        for (i, s) in c.series.enumerated() {
            check(s, c.page, 3.0, "series \(i)")
            let black = DiagramColor(red: 0, green: 0, blue: 0), white = DiagramColor(red: 255, green: 255, blue: 255)
            let best = black.contrastRatio(with: s) >= white.contrastRatio(with: s) ? black : white
            XCTAssertEqual(c.onSeries[i], best, "\(label): text on series \(i)", file: file, line: line)
            check(c.onSeries[i], s, 4.5, "text on series \(i)")
        }
    }
}

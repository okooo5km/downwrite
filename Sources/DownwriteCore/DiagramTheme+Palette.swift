import Foundation
import DownwriteDiagrams

// The diagram theme of a palette (spec R10a; plan D6). Pure: no stored field in `Palette`, `ThemeDefinition` or
// `StoredTheme`, so every built-in and imported theme, stored before this change or after, gets one.

public extension Palette {
    /// beautiful-mermaid's theme inputs for this palette: the page, the text, the accent and the secondary text. Edge,
    /// node fill and border colours are left to the library's own mixes of text over page (edges 50 %, node fill 3 %,
    /// borders 20 %), so a diagram has the library's look in every theme; the editor's code and rule colours are
    /// deliberately not used. The R11 contrast floors are applied where the colours are derived, in `DownwriteDiagrams`
    /// (`enforcesContrast`): a derived colour that misses its floor is moved toward black or white until it meets it.
    func diagramTheme() -> DiagramTheme {
        DiagramTheme(bg: background.diagramColor, fg: text.diagramColor, accent: accent.diagramColor,
                     muted: secondaryText.diagramColor, enforcesContrast: true)
    }
}

extension RGBA {
    /// The same colour, 0–255 per channel (rounded, as `css` rounds), alpha kept: a translucent value is composited
    /// over the page by the diagram theme.
    var diagramColor: DiagramColor {
        func byte(_ c: Double) -> UInt8 { UInt8((min(max(c.isFinite ? c : 0, 0), 1) * 255).rounded()) }
        return DiagramColor(red: byte(r), green: byte(g), blue: byte(b), alpha: a)
    }
}

public extension MermaidSupport {
    /// The longest diagram keyword shown in the note; anything longer is cut.
    static let unsupportedKindLimit = 40

    /// What the editor card and the export show for a diagram type Downwrite does not draw (spec R18): one wording for
    /// both. `kind` is the keyword as written in the source (`journey`, `gitGraph`), trimmed and cut to 40 characters.
    static func unsupportedNote(kind: String) -> String {
        let name = String(kind.trimmingCharacters(in: .whitespacesAndNewlines).prefix(unsupportedKindLimit))
        return name.isEmpty ? "Downwrite cannot draw this diagram yet." : "Downwrite cannot draw \(name) diagrams yet."
    }
}

import AppKit
import DownwriteCore

/// Inline formulas (D5): the typeset formula of each `MathMark` is drawn from its character's x and baseline, where the hidden source
/// (clear glyphs) leaves exactly its width.
extension DWLayoutManager {
    /// The box the formula on the character at `index` is drawn in, in text container coordinates: from that character's x, its ascent
    /// above and its descent below the line's baseline, as wide as the room its kern reserves. `nil` if the character carries no mark.
    func mathRect(forCharacterAt index: Int) -> NSRect? {
        guard let (mark, baseline) = mathPlacement(forCharacterAt: index) else { return nil }
        return NSRect(x: baseline.x, y: baseline.y - mark.ascent, width: mark.width, height: mark.ascent + mark.descent)
    }

    private func mathPlacement(forCharacterAt index: Int) -> (MathMark, NSPoint)? {
        guard let storage = textStorage, index >= 0, index < storage.length,
              let mark = storage.attribute(.dwMath, at: index, effectiveRange: nil) as? MathMark else { return nil }
        let glyph = glyphIndexForCharacter(at: index)
        guard glyph < numberOfGlyphs else { return nil }
        let line = lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        let at = location(forGlyphAt: glyph)
        return (mark, NSPoint(x: line.minX + at.x, y: line.minY + at.y))
    }

    /// Draws every formula whose mark lies in `charRange`, offset by `origin` (the text container's origin in the view).
    func drawMath(in charRange: NSRange, origin: NSPoint) {
        guard let storage = textStorage, let context = NSGraphicsContext.current?.cgContext else { return }
        storage.enumerateAttribute(.dwMath, in: charRange, options: []) { value, range, _ in
            guard value is MathMark else { return }
            for i in range.location..<NSMaxRange(range) {
                guard let (mark, baseline) = self.mathPlacement(forCharacterAt: i) else { continue }
                mark.layout.draw(in: context, baseline: NSPoint(x: baseline.x + origin.x, y: baseline.y + origin.y),
                                 scale: mark.scale, color: mark.color)
            }
        }
    }
}

/// How a line fragment that holds a formula taller than its text grows (R11), from the line-fragment delegate (`EditorMath.swift`):
/// by the shortfall above the baseline and the shortfall below it against the used rect. The fragment and its used rect grow by
/// the same amount and the baseline moves down by the room added above, so the paragraph spacing the fragment carries is left alone.
enum MathLineGrowth {
    /// Returns whether anything changed.
    static func grow(fragment: inout NSRect, used: inout NSRect, baselineOffset: inout CGFloat, ascent: CGFloat, descent: CGFloat) -> Bool {
        let above = baselineOffset - (used.minY - fragment.minY)
        let below = used.maxY - fragment.minY - baselineOffset
        let top = max(0, (ascent - above).rounded(.up))
        let bottom = max(0, (descent - below).rounded(.up))
        guard top > 0 || bottom > 0 else { return false }
        fragment.size.height += top + bottom
        used.size.height += top + bottom
        baselineOffset += top
        return true
    }
}

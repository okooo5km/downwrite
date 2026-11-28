import AppKit

extension NSAttributedString.Key {
    /// On the first character of a hidden inline formula (`$…$`, `$$…$$` on a line): a `MathMark` for the layout manager to draw as
    /// the typeset formula, from that character's x and baseline.
    static let dwMath = NSAttributedString.Key("dw.math")
}

/// What the layout manager draws in place of a hidden inline formula: the typeset `layout`, scaled by `scale`, in `color`. Attached to
/// the formula's first character together with a `.kern` that makes that character advance by exactly `width`, the room the
/// formula takes; the line-fragment delegate (`EditorMath.swift`) grows the line by what `ascent` and `descent` need.
///
/// Equality is by value and leaves the layout out (it is the cache's object for the same source, style and size), so restyling a
/// formula that did not change writes nothing (`StyleDiff`, DW-024).
final class MathMark: NSObject {
    let source: String
    /// Display style (`$$…$$` on a line) rather than text style.
    let display: Bool
    /// The font size the formula was typeset at: the surrounding text's.
    let size: CGFloat
    let color: NSColor
    /// At most 1: a formula wider than the room the column leaves it is scaled down to fit (R12).
    let scale: CGFloat
    let layout: MathLayout

    init(source: String, display: Bool, size: CGFloat, color: NSColor, scale: CGFloat, layout: MathLayout) {
        self.source = source; self.display = display; self.size = size
        self.color = color; self.scale = scale; self.layout = layout
    }

    /// The advance the formula takes on its line, in points.
    var width: CGFloat { layout.width * scale }
    /// How far the formula reaches above and below the baseline, in points.
    var ascent: CGFloat { layout.ascent * scale }
    var descent: CGFloat { layout.descent * scale }

    override func isEqual(_ object: Any?) -> Bool {
        guard let o = object as? MathMark else { return false }
        return source == o.source && display == o.display && size == o.size && scale == o.scale && color == o.color
    }

    override var hash: Int {
        var h = Hasher()
        h.combine(source); h.combine(display); h.combine(size); h.combine(scale)
        return h.finalize()
    }
}

extension MathMark: ColourBlindComparable {
    /// The same formula in another colour: the line it is on grows by its ascent and descent (`MathLineGrowth`), so those count.
    func sameGeometry(as other: Any) -> Bool {
        guard let o = other as? MathMark else { return false }
        return source == o.source && display == o.display && size == o.size && scale == o.scale
            && width == o.width && ascent == o.ascent && descent == o.descent
    }
}

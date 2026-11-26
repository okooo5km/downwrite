// DOWNWRITE PATCH P3: walks a typeset display and reports every glyph and rule it draws, with the
// transform `draw(_:)` would use, so the host can emit vector output (SVG). Mirrors each class's draw().
import Foundation
import CoreText
import CoreGraphics

public protocol MTOutlineSink: AnyObject {
    func glyphs(_ glyphs: [CGGlyph], positions: [CGPoint], font: CTFont, transform: CGAffineTransform, color: MTColor?)
    func line(from: CGPoint, to: CGPoint, thickness: CGFloat, transform: CGAffineTransform, color: MTColor?)
    func frame(_ rect: CGRect, thickness: CGFloat, transform: CGAffineTransform, color: MTColor?)
    func pushClip(_ rect: CGRect, transform: CGAffineTransform)
    func popClip()
    func unknown(_ name: String)
}

extension MTDisplay {
    /// `t` maps this display's parent coordinates to the root's (y up, baseline at y = 0).
    public func outline(into sink: MTOutlineSink, transform t: CGAffineTransform = .identity) {
        let p = position
        let color = localTextColor ?? textColor
        switch self {
        case let l as MTMathListDisplay:
            let t2 = CGAffineTransform(translationX: p.x, y: p.y).concatenating(t)
            for s in l.subDisplays { s.outline(into: sink, transform: t2) }
        case let c as MTCTLineDisplay:
            guard let line = c.line else { return }
            for run in (CTLineGetGlyphRuns(line) as? [CTRun]) ?? [] {
                let n = CTRunGetGlyphCount(run); if n == 0 { continue }
                var gl = [CGGlyph](repeating: 0, count: n); var ps = [CGPoint](repeating: .zero, count: n)
                CTRunGetGlyphs(run, CFRangeMake(0, n), &gl); CTRunGetPositions(run, CFRangeMake(0, n), &ps)
                let attrs = CTRunGetAttributes(run) as NSDictionary
                let font = attrs[kCTFontAttributeName] as! CTFont
                var runColor: MTColor? = color
                if let cg = attrs[kCTForegroundColorAttributeName] { runColor = MTColor(cgColor: cg as! CGColor) }
                sink.glyphs(gl, positions: ps, font: font, transform: CGAffineTransform(translationX: p.x, y: p.y).concatenating(t), color: runColor)
            }
        case let f as MTFractionDisplay:
            f.numerator?.outline(into: sink, transform: t)
            f.denominator?.outline(into: sink, transform: t)
            if f.lineThickness > 0 {
                let y = p.y + f.linePosition
                sink.line(from: CGPoint(x: p.x, y: y), to: CGPoint(x: p.x + f.width, y: y), thickness: f.lineThickness, transform: t, color: color)
            }
        case let r as MTRadicalDisplay:
            r.radicand?.outline(into: sink, transform: t)
            r.degree?.outline(into: sink, transform: t)
            let t2 = CGAffineTransform(translationX: p.x + r._radicalShift, y: p.y).concatenating(t)
            r._radicalGlyph?.outline(into: sink, transform: t2)
            let y = r.ascent - r.topKern - r.lineThickness / 2
            let x0 = r._radicalGlyph?.width ?? 0
            sink.line(from: CGPoint(x: x0, y: y), to: CGPoint(x: x0 + (r.radicand?.width ?? 0), y: y), thickness: r.lineThickness, transform: t2, color: color)
        case let g as MTGlyphDisplay:
            guard let font = g.font?.ctFont, let glyph = g.glyph else { return }
            let t2 = CGAffineTransform(scaleX: g.scaleX, y: 1).concatenating(CGAffineTransform(translationX: p.x, y: p.y - g.shiftDown)).concatenating(t)
            sink.glyphs([glyph], positions: [.zero], font: font, transform: t2, color: color)
        case let g as MTGlyphConstructionDisplay:
            guard let font = g.font?.ctFont else { return }
            sink.glyphs(Array(g.glyphs.prefix(g.numGlyphs)), positions: Array(g.positions.prefix(g.numGlyphs)), font: font,
                        transform: CGAffineTransform(translationX: p.x, y: p.y - g.shiftDown).concatenating(t), color: color)
        case let o as MTLargeOpLimitsDisplay:
            o.upperLimit?.outline(into: sink, transform: t)
            o.lowerLimit?.outline(into: sink, transform: t)
            o.nucleus?.outline(into: sink, transform: t)
        case let l as MTLineDisplay:
            l.inner?.outline(into: sink, transform: t)
            let y = p.y + l.lineShiftUp
            sink.line(from: CGPoint(x: p.x, y: y), to: CGPoint(x: p.x + (l.inner?.width ?? 0), y: y), thickness: l.lineThickness, transform: t, color: color)
        case let b as MTBoxDisplay:
            b.inner?.outline(into: sink, transform: t)
            let frame = CGRect(x: p.x, y: p.y - b.descent, width: b.width, height: b.ascent + b.descent)
            sink.frame(frame.insetBy(dx: b.ruleThickness / 2, dy: b.ruleThickness / 2), thickness: b.ruleThickness, transform: t, color: color)
        case let a as MTAccentDisplay:
            a.accentee?.outline(into: sink, transform: t)
            a.accent?.outline(into: sink, transform: CGAffineTransform(translationX: p.x, y: p.y).concatenating(t))
        case let s as MTStretchedGlyphDisplay:
            s.inner?.outline(into: sink, transform: t)
            guard s.glyphWidth > 0, s.width > 0 else { return }
            let base = CGAffineTransform(translationX: p.x, y: p.y + s.glyphShiftUp).concatenating(t)
            let extra = s.width - s.glyphWidth
            if extra <= 0 || s.bars.isEmpty {
                sink.glyphs([s.glyph], positions: [.zero], font: s.font.ctFont, transform: CGAffineTransform(scaleX: s.width / s.glyphWidth, y: 1).concatenating(base), color: color)
            } else {
                let overlap = s.font.fontSize * 0.01, fs = s.font.fontSize
                func clip(_ a: CGFloat, _ b: CGFloat) { sink.pushClip(CGRect(x: a - overlap, y: -fs * 2, width: b - a + 2 * overlap, height: fs * 4), transform: base) }
                let share = extra / CGFloat(s.bars.count)
                var from: CGFloat = 0, at: CGFloat = 0
                for bar in s.bars.map({ $0 * s.glyphWidth }) {
                    clip(at, at + bar - from)
                    sink.glyphs([s.glyph], positions: [.zero], font: s.font.ctFont, transform: CGAffineTransform(translationX: at - from, y: 0).concatenating(base), color: color)
                    sink.popClip()
                    at += bar - from
                    let slice = s.glyphWidth / 100
                    clip(at, at + share)
                    let tb = CGAffineTransform(translationX: -(bar - slice / 2), y: 0).concatenating(CGAffineTransform(scaleX: share / slice, y: 1)).concatenating(CGAffineTransform(translationX: at, y: 0)).concatenating(base)
                    sink.glyphs([s.glyph], positions: [.zero], font: s.font.ctFont, transform: tb, color: color)
                    sink.popClip()
                    at += share
                    from = bar
                }
                clip(at, at + s.glyphWidth - from)
                sink.glyphs([s.glyph], positions: [.zero], font: s.font.ctFont, transform: CGAffineTransform(translationX: at - from, y: 0).concatenating(base), color: color)
                sink.popClip()
            }
        default:
            sink.unknown(String(describing: type(of: self)))
        }
    }
}

import Foundation

// What every SVG writer shares (spec R2, R5, R6; plan D4): one number format, one escape for source text, the fonts
// and the root element. The vendored writers call these instead of interpolating values themselves.
enum SVGWriter {
    /// A coordinate or size: at most two decimals, no trailing zeros, no `-0`, never an exponent, the same on every
    /// platform and in every locale (it is built from integer digits, not by a formatter). A value that is not finite
    /// is written as `0`; a magnitude beyond 10^12 is clamped there.
    static func number(_ value: Double) -> String {
        guard value.isFinite else { return "0" }
        let clamped = max(-1e12, min(1e12, value))
        let hundredths = Int64((abs(clamped) * 100).rounded())
        if hundredths == 0 { return "0" }
        let whole = hundredths / 100
        let fraction = Int(hundredths % 100)
        var s = clamped < 0 ? "-" : ""
        s += String(whole)
        if fraction != 0 {
            s += "."
            s += fraction < 10 ? "0" + String(fraction) : (fraction % 10 == 0 ? String(fraction / 10) : String(fraction))
        }
        return s
    }

    /// Source text as character data or as an attribute value (R6). Besides the five XML characters, `=` and `:` are
    /// written as numeric references (`&#61;`, `&#58;`), which draw the same, so `onerror=` and `javascript:` in a label
    /// can never look like an event handler or a script URL to `DocumentAssemble.unsafeSVG` (which matches
    /// case-insensitively, with ICU's case folding, so encoding only the exact spellings would not be enough). `#` is
    /// written `&#35;`, so a label such as `See #arrowhead` is never taken for a reference to an element's id when the
    /// export renames ids (`DocumentAssemble.rewriteSVGIDs`). Characters
    /// XML does not allow (C0 controls other than tab, line feed and carriage return, U+FFFE, U+FFFF) and the three
    /// private-use characters the HTML export uses as markers (U+E000…U+E002) become U+FFFD.
    static func text(_ value: String) -> String {
        var out = ""
        out.reserveCapacity(value.utf8.count)
        for scalar in value.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            case "=": out += "&#61;"
            case ":": out += "&#58;"
            case "#": out += "&#35;"
            case "\t", "\n", "\r": out.unicodeScalars.append(scalar)
            default:
                let v = scalar.value
                if v < 0x20 || v == 0xFFFE || v == 0xFFFF || (0xE000...0xE002).contains(v) {
                    out += "\u{FFFD}"
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }

    /// The labels' font: Inter (bundled with the app), then the system's. Single quotes, so the value sits in a
    /// double-quoted attribute.
    static let sansFamily = "Inter, -apple-system, 'Helvetica Neue', Arial, sans-serif"
    /// Class members and ER attributes: the editor's own code font family (upstream used JetBrains Mono, not bundled).
    static let monoFamily = "ui-monospace, 'SF Mono', Menlo, monospace"
    static let sans = "font-family=\"\(sansFamily)\""
    static let mono = "font-family=\"\(monoFamily)\""

    /// The root element: a view box and the matching size (`MermaidSupport.intrinsicSize` reads them), no style and
    /// no background (the page shows through). The namespace URI is the only `http` in the SVG; it names the
    /// vocabulary and is never fetched.
    static func openTag(width: Double, height: Double) -> String {
        let w = number(width), h = number(height)
        return "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(w) \(h)\" width=\"\(w)\" height=\"\(h)\">"
    }
}

extension DiagramColor {
    /// The colour as an SVG attribute value.
    var svg: String { hex }
}

// MARK: - Shared by the four types written here (pie, gantt, mindmap, timeline; plan D9)

/// A one-line syntax error of the types written here; `NativeMermaid` shows its `message` (R1).
struct DiagramSyntaxError: LocalizedError, Equatable {
    var message: String
    var errorDescription: String? { message }

    /// "Line 7: …", naming the source line (1-based, counted in the whole block as written).
    static func at(_ line: Int, _ what: String) -> DiagramSyntaxError { DiagramSyntaxError(message: "Line \(line): \(what)") }

    /// A piece of a source line quoted in a message: trimmed, at most 32 characters.
    static func quote(_ text: String) -> String {
        let t = text.trimmingCharacters(in: .whitespaces)
        return "“" + (t.count <= 32 ? t : String(t.prefix(31)) + "…") + "”"
    }
}

/// A rectangle in SVG user units (y grows downward).
struct DiagramRect: Equatable, Sendable {
    var x: Double
    var y: Double
    var width: Double
    var height: Double
    var maxX: Double { x + width }
    var maxY: Double { y + height }
    var midX: Double { x + width / 2 }
    var midY: Double { y + height / 2 }

    /// Whether the two overlap by more than `inset` on both axes.
    func intersects(_ o: DiagramRect, inset: Double = 0) -> Bool {
        x + inset < o.maxX && o.x + inset < maxX && y + inset < o.maxY && o.y + inset < maxY
    }

    /// Whether `o` lies inside, at least `margin` from every edge.
    func contains(_ o: DiagramRect, margin: Double = 0) -> Bool {
        o.x >= x + margin - 0.01 && o.maxX <= maxX - margin + 0.01 && o.y >= y + margin - 0.01 && o.maxY <= maxY - margin + 0.01
    }

    func union(_ o: DiagramRect) -> DiagramRect {
        let x0 = min(x, o.x), y0 = min(y, o.y)
        return DiagramRect(x: x0, y: y0, width: max(maxX, o.maxX) - x0, height: max(maxY, o.maxY) - y0)
    }
}

/// Lines of text as a writer places them: what is drawn, and what the layout tests measure.
struct TextBlock: Equatable, Sendable {
    enum Anchor: String, Sendable { case start, middle, end }
    var lines: [String]
    /// The anchor's x.
    var x: Double
    /// The vertical centre of the block.
    var y: Double
    var size: Double
    var weight: Int
    var anchor: Anchor = .middle

    var width: Double { lines.map { TextFit.width($0, size: size, weight: weight) }.max() ?? 0 }
    var height: Double { Double(lines.count) * size * original_src_text_metrics.LINE_HEIGHT_RATIO }
    var rect: DiagramRect {
        let w = width
        let left = anchor == .start ? x : anchor == .middle ? x - w / 2 : x - w
        return DiagramRect(x: left, y: y - height / 2, width: w, height: height)
    }

    /// The `<text>` element, through the vendored multi-line writer (one `<tspan>` per line, every line escaped).
    func svg(fill: DiagramColor) -> String {
        original_src_multiline_utils.renderMultilineText(
            lines.joined(separator: "\n"), cx: x, cy: y, fontSize: size,
            attrs: "text-anchor=\"\(anchor.rawValue)\" font-size=\"\(SVGWriter.number(size))\" font-weight=\"\(weight)\" fill=\"\(fill.svg)\"")
    }
}

/// Measuring, breaking and shortening labels with the shared width table (spec R7). The rule every type uses: a label
/// is split at `<br>`, `<br/>` and `\n` (R6), each line is wrapped at spaces (and between full-width characters) to the
/// width it has, a word wider than that is broken between characters, and past `maxLines` the last kept line ends in
/// "…", shortened until it fits.
enum TextFit {
    static let ellipsis = "…"

    static func width(_ text: String, size: Double, weight: Int) -> Double {
        original_src_text_metrics.measureTextWidth(text, fontSize: size, fontWeight: weight)
    }

    /// The label's own lines (R6's line breaks), surrounding blanks trimmed.
    static func hardLines(_ label: String) -> [String] {
        original_src_multiline_utils.normalizeBrTags(label).components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespaces) }
    }

    /// Characters a line may break after or before without a space: CJK, kana, hangul and full-width forms.
    static func breaksAnywhere(_ c: Character) -> Bool {
        guard let v = c.unicodeScalars.first?.value else { return false }
        return (0x2E80...0xA4CF).contains(v) || (0xAC00...0xD7A3).contains(v) || (0xF900...0xFAFF).contains(v)
            || (0xFE30...0xFE4F).contains(v) || (0xFF00...0xFFEF).contains(v) || (0x20000...0x3FFFD).contains(v)
    }

    static func wrap(_ label: String, maxWidth: Double, size: Double, weight: Int, maxLines: Int) -> [String] {
        var out: [String] = []
        for hard in hardLines(label) {
            out += wrapLine(hard, maxWidth: maxWidth, size: size, weight: weight, limit: maxLines + 1 - out.count)
            if out.count > maxLines { break }
        }
        if out.isEmpty { out = [""] }
        guard out.count > maxLines else { return out }
        var kept = Array(out.prefix(max(1, maxLines)))
        kept[kept.count - 1] = truncate(kept[kept.count - 1], maxWidth: maxWidth, size: size, weight: weight, force: true)
        return kept
    }

    /// One line, shortened with "…" until it fits (`force`: the ellipsis is added even when the line already fits).
    /// The cut is found by halving (a width grows with the prefix), so a very long line costs O(n log n), not O(n²).
    static func truncate(_ line: String, maxWidth: Double, size: Double, weight: Int, force: Bool = false) -> String {
        if !force, width(line, size: size, weight: weight) <= maxWidth { return line }
        let chars = Array(line)
        func candidate(_ k: Int) -> String { String(chars[..<k]).trimmingCharacters(in: .whitespaces) + ellipsis }
        func fits(_ k: Int) -> Bool { width(candidate(k), size: size, weight: weight) <= maxWidth }
        // The longest prefix that fits with the ellipsis (kerning can make the width dip by a hair: checked below).
        var low = 0, high = force ? chars.count : max(0, chars.count - 1)
        while low < high {
            let mid = (low + high + 1) / 2
            if fits(mid) { low = mid } else { high = mid - 1 }
        }
        var k = low
        while k > 0, !fits(k) { k -= 1 }
        return k == 0 ? ellipsis : candidate(k)
    }

    /// Greedy wrapping of one line without line breaks.
    /// Stops after `limit` lines (the rest is not needed once a label is cut).
    static func wrapLine(_ line: String, maxWidth: Double, size: Double, weight: Int, limit: Int = .max) -> [String] {
        func fits(_ s: String) -> Bool { width(s, size: size, weight: weight) <= maxWidth }
        // Tokens: runs of non-space characters, each full-width character on its own, and the spaces between.
        var tokens: [String] = []
        var word = ""
        for c in line {
            if c == " " || c == "\t" {
                if !word.isEmpty { tokens.append(word); word = "" }
                tokens.append(" ")
            } else if breaksAnywhere(c) {
                if !word.isEmpty { tokens.append(word); word = "" }
                tokens.append(String(c))
            } else {
                word.append(c)
            }
        }
        if !word.isEmpty { tokens.append(word) }
        var lines: [String] = []
        var current = ""
        for token in tokens {
            if token == " " {
                if !current.isEmpty { current += " " }
                continue
            }
            let joined = current + token
            if fits(joined) || current.isEmpty && fits(token) {
                current = joined
                continue
            }
            let trimmed = current.trimmingCharacters(in: .whitespaces)
            if !trimmed.isEmpty { lines.append(trimmed) }
            if lines.count >= limit { return lines }
            current = ""
            // A token wider than the line: broken between characters.
            var piece = ""
            for c in token {
                if !piece.isEmpty, !fits(piece + String(c)) {
                    lines.append(piece)
                    piece = ""
                    if lines.count >= limit { return lines }
                }
                piece.append(c)
            }
            current = piece
        }
        let last = current.trimmingCharacters(in: .whitespaces)
        if !last.isEmpty || lines.isEmpty { lines.append(last) }
        return lines
    }
}

/// The source lines of a diagram body with their line numbers in the block as written (`Preamble.Body.lineNumbers`),
/// without blank lines and `%%` comments, trimmed; the keyword line is first.
struct SourceLines {
    struct Line { var number: Int; var text: String; var raw: String }
    var lines: [Line]

    init(_ body: Preamble.Body) {
        let raw = body.text.components(separatedBy: "\n")
        var out: [Line] = []
        for (i, r) in raw.enumerated() {
            let t = r.trimmingCharacters(in: .whitespaces)
            if t.isEmpty || (i > 0 && t.hasPrefix("%%")) { continue }
            out.append(Line(number: i < body.lineNumbers.count ? body.lineNumbers[i] : i + 1, text: t, raw: r))
        }
        lines = out
    }
}

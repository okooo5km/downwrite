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
    /// case-insensitively, with ICU's case folding, so encoding only the exact spellings would not be enough). Characters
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

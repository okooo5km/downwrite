// Ported from original/src/multiline-utils.ts
// DW: every `public`/`open` modifier in this file was removed (7), so nothing vendored is visible outside DownwriteDiagrams (see VENDORED.md).
import Foundation
// DW: the ElkSwift module import was removed (ELK is not vendored; elkLayoutSync is ElkToDagre.swift).

// DW: every Double written into the SVG goes through `SVGWriter.number` (two decimals at most, locale-free; R2).
fileprivate extension DefaultStringInterpolation {
    mutating func appendInterpolation(_ value: Double) { appendLiteral(SVGWriter.number(value)) }
}

class original_src_multiline_utils {
    init() {}

    // DW: `__elkVersion` marker removed (ELK is not vendored).

    static func normalizeBrTags(_ label: String) -> String {
        let unquoted: String
        if label.hasPrefix("\"") && label.hasSuffix("\"") && label.count >= 2 {
            unquoted = String(label.dropFirst().dropLast())
        } else {
            unquoted = label
        }

        var result = unquoted
        result = regexReplace(result, pattern: #"<br\s*/?>"#, template: "\n", options: [.caseInsensitive])
        result = result.replacingOccurrences(of: "\\n", with: "\n")
        // DW: upstream also deleted `<sub>`/`<sup>`/`<small>`/`<mark>` tags and turned `**x**`, `*x*` and `~~x~~` into
        // `<b>`/`<i>`/`<s>`, which the writer then drew as bold/italic/struck tspans. Spec R6: only `<br>`, `<br/>` and
        // `\n` are line breaks and any other markup is literal text (Markdown in labels is out of scope), so both
        // passes are gone and a label is drawn as written.

        return result
    }

    static func stripFormattingTags(_ text: String) -> String {
        regexReplace(
            text,
            pattern: #"</?(?:b|strong|i|em|u|s|del)\s*>"#,
            template: "",
            options: [.caseInsensitive]
        )
    }

    static func escapeXml(_ text: String) -> String {
        SVGWriter.text(text)  // DW: was the five XML characters only; `SVGWriter.text` also encodes `=` and `:` (R6)
    }

    static func renderMultilineText(
        _ text: String,
        cx: Double,
        cy: Double,
        fontSize: Double,
        attrs: String,
        baselineShift: Double = 0.35,
        font: String = SVGWriter.sans  // DW: every <text> names its font (the `<style>` rule is gone)
    ) -> String {
        let lines = text.components(separatedBy: "\n")
        if lines.count == 1 {
            let dy = fontSize * baselineShift
            return "<text x=\"\(cx)\" y=\"\(cy)\" \(font) \(attrs) dy=\"\(dy)\">\(renderLineContent(text))</text>"
        }

        let lineHeight = fontSize * original_src_text_metrics.LINE_HEIGHT_RATIO
        let firstDy = -Double(lines.count - 1) / 2.0 * lineHeight + fontSize * baselineShift

        var tspans: [String] = []
        for (idx, line) in lines.enumerated() {
            let dy = idx == 0 ? firstDy : lineHeight
            tspans.append("<tspan x=\"\(cx)\" dy=\"\(dy)\">\(renderLineContent(line))</tspan>")
        }

        return "<text x=\"\(cx)\" y=\"\(cy)\" \(font) \(attrs)>\(tspans.joined())</text>"
    }

    static func renderMultilineTextWithBackground(
        _ text: String,
        cx: Double,
        cy: Double,
        textWidth: Double,
        textHeight: Double,
        fontSize: Double,
        padding: Double,
        textAttrs: String,
        bgAttrs: String
    ) -> String {
        let bgWidth = textWidth + padding * 2
        let bgHeight = textHeight + padding * 2

        let rect = "<rect x=\"\(cx - bgWidth / 2)\" y=\"\(cy - bgHeight / 2)\" width=\"\(bgWidth)\" height=\"\(bgHeight)\" \(bgAttrs) />"
        let textEl = renderMultilineText(text, cx: cx, cy: cy, fontSize: fontSize, attrs: textAttrs)
        return "\(rect)\n\(textEl)"
    }

    private static func renderLineContent(_ line: String) -> String {
        // DW: a label is literal text (R6): no formatting tags are read, every character is escaped.
        escapeXml(line)
    }

    // DW: `hasFormatTags`, `parseInlineFormatting` and `rangeText` (the formatting-tag reader) were removed with it.

    private static func regexReplace(
        _ source: String,
        pattern: String,
        template: String,
        options: NSRegularExpression.Options = []
    ) -> String {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return source
        }
        let range = NSRange(source.startIndex..<source.endIndex, in: source)
        return regex.stringByReplacingMatches(in: source, options: [], range: range, withTemplate: template)
    }
}

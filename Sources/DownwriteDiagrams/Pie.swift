import Foundation

// Pie charts (spec R3, R10b, "The four new types: accepted syntax"; plan D9). Written here from the description of
// upstream's open pie proposal (beautiful-mermaid-swift pull request 4, not merged and not copied): radius 145, padding
// 28, slices filled with the series colours and separated by 2 pt page-coloured gaps, percentages at 0.60 r in black or
// white, the legend to the right (46 pt gap, 24 pt rows, 12 pt swatches with a 2 pt radius, 13/400 in the muted text
// colour), the title 18/600.
//
// Accepted: `pie`, then optionally `showData`, then optionally `title …`, on the keyword line; `title …` on its own
// line; rows `"label" : value` (a non-negative decimal number). Slices go clockwise from 12 o'clock in source order.
// A label given twice keeps its first row (as Mermaid does). No row, or only zero values, is a syntax error.

struct PieChart: Equatable {
    struct Slice: Equatable {
        var label: String
        var value: Double
        var line: Int
        /// The value as the source wrote it (already checked by `decimal`), which `showData` prints: the two-decimal
        /// coordinate format would round `0.125` to `0.13` and clamp long numbers.
        var text: String = ""
    }
    var title: String?
    var showData = false
    var slices: [Slice] = []
}

/// A laid-out pie: every shape and text with its place, in SVG units. The writer draws exactly this.
struct PieLayout {
    struct Wedge {
        var index: Int
        /// Clockwise from 12 o'clock, in radians; `end - start` is the slice's share of 2π.
        var start: Double
        var end: Double
        var fraction: Double
        /// The percentage, where it is drawn.
        var label: TextBlock?
    }
    struct LegendRow {
        var index: Int
        var swatch: DiagramRect
        var label: TextBlock
        var value: TextBlock?
    }
    var width: Double
    var height: Double
    var title: TextBlock?
    var cx: Double
    var cy: Double
    var radius: Double
    var wedges: [Wedge]
    var legend: [LegendRow]
}

enum Pie {
    static let maxSlices = 100

    static let radius = 145.0
    static let padding = 28.0
    static let minWidth = 520.0
    static let titleSize = 18.0, titleWeight = 600, titleGap = 16.0, maxTitleWidth = 720.0
    static let legendGap = 46.0, legendRow = 24.0, swatch = 12.0, swatchGap = 8.0
    static let legendSize = 13.0, legendWeight = 400
    static let legendLabelMax = 200.0, valueGap = 16.0, columnGap = 28.0, rowsPerColumn = 20
    static let labelSize = 13.0, labelWeight = 500
    /// Slices under this share get no percentage (spec).
    static let minLabelledFraction = 0.04
    /// The page-coloured stroke between slices.
    static let gap = 2.0
    /// Where a percentage may sit, as fractions of the radius, tried in order; the first place where its box fits the
    /// slice (clear of both edges and the rim by `labelMargin`) wins, at 13 pt, then at 11 pt.
    static let labelRadii = [0.60, 0.68, 0.76, 0.82]
    static let labelMargin = 2.0

    static func render(_ body: Preamble.Body, _ theme: DiagramTheme) throws -> String {
        let chart = try parse(body)
        return svg(layout(chart), ResolvedTheme(theme))
    }

    // MARK: Parsing

    /// The title on a `pie` keyword line (`pie title X`, `pie showData title X`), for `Preamble`'s result title.
    static func keywordLineTitle(_ line: String) -> String? {
        var words = line.trimmingCharacters(in: .whitespaces)
        guard words.lowercased().hasPrefix("pie") else { return nil }
        words = String(words.dropFirst(3))
        guard words.isEmpty || words.first == " " || words.first == "\t" else { return nil }
        words = words.trimmingCharacters(in: .whitespaces)
        if words.hasPrefix("showData") { words = String(words.dropFirst(8)).trimmingCharacters(in: .whitespaces) }
        guard words.hasPrefix("title ") || words.hasPrefix("title\t") else { return nil }
        let t = String(words.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        return t.isEmpty ? nil : t
    }

    static func parse(_ body: Preamble.Body) throws -> PieChart {
        let source = SourceLines(body)
        var chart = PieChart()
        guard let head = source.lines.first else { throw DiagramSyntaxError(message: "The diagram is empty") }
        // The keyword line.
        var rest = String(head.text.dropFirst(min(3, head.text.count))).trimmingCharacters(in: .whitespaces)
        if rest.hasPrefix("showData") {
            chart.showData = true
            rest = String(rest.dropFirst(8)).trimmingCharacters(in: .whitespaces)
        }
        if rest.hasPrefix("title ") || rest.hasPrefix("title\t") || rest == "title" {
            let t = String(rest.dropFirst(5)).trimmingCharacters(in: .whitespaces)
            chart.title = t.isEmpty ? nil : t
            rest = ""
        }
        if !rest.isEmpty {
            throw DiagramSyntaxError.at(head.number, "unexpected \(DiagramSyntaxError.quote(rest)) after pie")
        }
        var seen = Set<String>()
        for line in source.lines.dropFirst() {
            let t = line.text
            if t == "title" || t.hasPrefix("title ") || t.hasPrefix("title\t") {
                let title = String(t.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                chart.title = title.isEmpty ? nil : title
                continue
            }
            guard let slice = try parseRow(t, line: line.number) else {
                throw DiagramSyntaxError.at(line.number, "expected \"label\" : value, found \(DiagramSyntaxError.quote(t))")
            }
            if seen.insert(slice.label).inserted { chart.slices.append(slice) }
            if chart.slices.count > maxSlices { throw NativeMermaid.Limit.exceeded }
        }
        if chart.slices.isEmpty { throw DiagramSyntaxError(message: "A pie chart needs at least one \"label\" : value row") }
        let total = chart.slices.reduce(0) { $0 + $1.value }
        if !total.isFinite { throw DiagramSyntaxError(message: "The pie chart's values are too large to add up") }
        if total <= 0 { throw DiagramSyntaxError(message: "Every value in the pie chart is zero") }
        return chart
    }

    /// `"label" : value`, or nil when the line is not shaped like a row. A row with a value that is not a non-negative
    /// decimal number throws, naming the line.
    static func parseRow(_ text: String, line: Int) throws -> PieChart.Slice? {
        guard text.first == "\"" else { return nil }
        let afterQuote = text.dropFirst()
        guard let close = afterQuote.firstIndex(of: "\"") else { return nil }
        let label = String(afterQuote[..<close])
        let tail = afterQuote[afterQuote.index(after: close)...].trimmingCharacters(in: .whitespaces)
        guard tail.hasPrefix(":") else { return nil }
        let number = tail.dropFirst().trimmingCharacters(in: .whitespaces)
        guard let value = decimal(number) else {
            throw DiagramSyntaxError.at(line, "\(DiagramSyntaxError.quote(number)) is not a number of zero or more")
        }
        return PieChart.Slice(label: label, value: value, line: line, text: number)
    }

    /// `12`, `12.5`, `.5`: digits with at most one point; no sign, exponent or other characters. Finite.
    static func decimal(_ s: String) -> Double? {
        guard !s.isEmpty, s.count <= 40 else { return nil }
        var digits = 0, points = 0
        for c in s {
            if c == "." { points += 1 } else if c.isASCII, c.isNumber { digits += 1 } else { return nil }
        }
        guard digits > 0, points <= 1, s.last != "." else { return nil }
        guard let v = Double(s), v.isFinite else { return nil }
        return v
    }

    // MARK: Layout

    static func layout(_ chart: PieChart) -> PieLayout {
        let r = radius
        let total = chart.slices.reduce(0) { $0 + $1.value }
        let n = chart.slices.count

        // Legend columns: at most `rowsPerColumn` rows each, filled column by column.
        let columns = max(1, (n + rowsPerColumn - 1) / rowsPerColumn)
        let rows = (n + columns - 1) / columns
        let labels = chart.slices.map {
            TextFit.truncate(TextFit.hardLines($0.label).joined(separator: " "), maxWidth: legendLabelMax,
                             size: legendSize, weight: legendWeight)
        }
        let values = chart.slices.map { $0.text.isEmpty ? SVGWriter.number($0.value) : $0.text }
        var columnWidths: [Double] = []
        var labelWidths: [Double] = []
        for c in 0..<columns {
            let members = Array(stride(from: c * rows, to: min(n, (c + 1) * rows), by: 1))
            let lw = members.map { TextFit.width(labels[$0], size: legendSize, weight: legendWeight) }.max() ?? 0
            let vw = chart.showData ? (members.map { TextFit.width(values[$0], size: legendSize, weight: legendWeight) }.max() ?? 0) : 0
            labelWidths.append(lw)
            columnWidths.append(swatch + swatchGap + lw + (chart.showData ? valueGap + vw : 0))
        }
        let legendWidth = columnWidths.reduce(0, +) + Double(columns - 1) * columnGap
        let legendHeight = Double(rows) * legendRow
        let contentWidth = 2 * r + legendGap + legendWidth
        let bodyHeight = max(2 * r, legendHeight)

        // The title wraps at the canvas width (up to `maxTitleWidth`), two lines at most.
        var width = max(minWidth, contentWidth + 2 * padding)
        var title: TextBlock?
        var top = padding
        if let t = chart.title {
            let natural = TextFit.width(TextFit.hardLines(t).joined(separator: " "), size: titleSize, weight: titleWeight)
            width = max(width, min(natural + 2 * padding, maxTitleWidth))
            let lines = TextFit.wrap(t, maxWidth: width - 2 * padding, size: titleSize, weight: titleWeight, maxLines: 2)
            var block = TextBlock(lines: lines, x: width / 2, y: 0, size: titleSize, weight: titleWeight)
            block.y = top + block.height / 2
            title = block
            top += block.height + titleGap
        }
        let left = (width - contentWidth) / 2
        let cx = left + r
        let cy = top + bodyHeight / 2
        let height = top + bodyHeight + padding

        // Wedges, clockwise from 12 o'clock.
        var wedges: [PieLayout.Wedge] = []
        var angle = 0.0
        for (i, slice) in chart.slices.enumerated() {
            let fraction = slice.value / total
            let end = i == n - 1 ? 2 * Double.pi : angle + fraction * 2 * .pi
            var wedge = PieLayout.Wedge(index: i, start: angle, end: end, fraction: fraction, label: nil)
            if fraction >= minLabelledFraction {
                wedge.label = percentLabel(fraction, start: angle, end: end, cx: cx, cy: cy)
            }
            wedges.append(wedge)
            angle = end
        }

        // Legend rows, centred on the pie's centre line.
        var legend: [PieLayout.LegendRow] = []
        let legendTop = cy - legendHeight / 2
        var columnX = cx + r + legendGap
        for c in 0..<columns {
            for i in stride(from: c * rows, to: min(n, (c + 1) * rows), by: 1) {
                let rowY = legendTop + Double(i - c * rows) * legendRow + legendRow / 2
                let sw = DiagramRect(x: columnX, y: rowY - swatch / 2, width: swatch, height: swatch)
                let label = TextBlock(lines: [labels[i]], x: columnX + swatch + swatchGap, y: rowY, size: legendSize,
                                      weight: legendWeight, anchor: .start)
                var value: TextBlock?
                if chart.showData {
                    value = TextBlock(lines: [values[i]], x: columnX + columnWidths[c], y: rowY, size: legendSize,
                                      weight: legendWeight, anchor: .end)
                }
                legend.append(PieLayout.LegendRow(index: i, swatch: sw, label: label, value: value))
            }
            columnX += columnWidths[c] + columnGap
        }
        return PieLayout(width: width, height: height, title: title, cx: cx, cy: cy, radius: r, wedges: wedges, legend: legend)
    }

    /// The percentage of a slice, at the first place and size where its box fits inside the slice; nil if none does.
    static func percentLabel(_ fraction: Double, start: Double, end: Double, cx: Double, cy: Double) -> TextBlock? {
        let text = SVGWriter.number((fraction * 100).rounded()) + "%"
        let mid = (start + end) / 2
        for size in [labelSize, 11.0] {
            for k in labelRadii {
                let p = point(cx: cx, cy: cy, radius: radius * k, angle: mid)
                let block = TextBlock(lines: [text], x: p.x, y: p.y, size: size, weight: labelWeight)
                if fits(block.rect, start: start, end: end, cx: cx, cy: cy) { return block }
            }
        }
        return nil
    }

    /// A point at `angle` clockwise from 12 o'clock.
    static func point(cx: Double, cy: Double, radius: Double, angle: Double) -> (x: Double, y: Double) {
        (cx + radius * sin(angle), cy - radius * cos(angle))
    }

    /// Whether a box lies inside the slice from `start` to `end`, `labelMargin` clear of its two edges and the rim.
    static func fits(_ rect: DiagramRect, start: Double, end: Double, cx: Double, cy: Double) -> Bool {
        let span = end - start
        let corners = [(rect.x, rect.y), (rect.maxX, rect.y), (rect.x, rect.maxY), (rect.maxX, rect.maxY)]
        if span < 2 * .pi - 1e-9, rect.x <= cx, rect.maxX >= cx, rect.y <= cy, rect.maxY >= cy { return false }
        for (x, y) in corners {
            let dx = x - cx, dy = y - cy
            if (dx * dx + dy * dy).squareRoot() > radius - labelMargin { return false }
            if span >= 2 * .pi - 1e-9 { continue }
            var a = atan2(dx, -dy)
            if a < 0 { a += 2 * .pi }
            var rel = a - start
            while rel < 0 { rel += 2 * .pi }
            if rel > span { return false }
            // Clear of both edge rays.
            for edge in [start, end] {
                let ux = sin(edge), uy = -cos(edge)
                let along = dx * ux + dy * uy
                let distance = along > 0 ? abs(dx * uy - dy * ux) : (dx * dx + dy * dy).squareRoot()
                if distance < labelMargin { return false }
            }
        }
        return true
    }

    // MARK: Writing

    /// Slice colours: the eight series colours, then again with the second round mixed 30 % toward the text colour,
    /// so neighbours across a round differ in lightness (spec: more than eight slices cycle with alternating
    /// lightness).
    static func colour(_ index: Int, _ theme: ResolvedTheme) -> DiagramColor {
        let base = theme.series(index % DiagramResolvedColors.seriesCount)
        guard (index / DiagramResolvedColors.seriesCount) % 2 == 1 else { return base }
        let c = base.mixed(with: theme.fg, 0.7)
        return theme.theme.enforcesContrast ? ResolvedTheme.nudged(c, against: [theme.bg], floor: ResolvedTheme.seriesFloor) : c
    }

    static func svg(_ layout: PieLayout, _ theme: ResolvedTheme) -> String {
        let n = SVGWriter.number
        var parts = [SVGWriter.openTag(width: layout.width, height: layout.height)]
        if let title = layout.title { parts.append(title.svg(fill: theme.text)) }
        let gapAttrs = "stroke=\"\(theme.bg.svg)\" stroke-width=\"\(n(gap))\" stroke-linejoin=\"round\""
        for wedge in layout.wedges where wedge.end - wedge.start > 1e-9 {
            let fill = colour(wedge.index, theme).svg
            if wedge.end - wedge.start >= 2 * .pi - 1e-9 {
                parts.append("<circle cx=\"\(n(layout.cx))\" cy=\"\(n(layout.cy))\" r=\"\(n(layout.radius))\" fill=\"\(fill)\" \(gapAttrs)/>")
            } else {
                let d = wedgePath(cx: layout.cx, cy: layout.cy, r: layout.radius, start: wedge.start, end: wedge.end)
                parts.append("<path d=\"\(d)\" fill=\"\(fill)\" \(gapAttrs)/>")
            }
        }
        for wedge in layout.wedges {
            guard let label = wedge.label else { continue }
            parts.append(label.svg(fill: theme.onColor(colour(wedge.index, theme))))
        }
        for row in layout.legend {
            let s = row.swatch
            parts.append("<rect x=\"\(n(s.x))\" y=\"\(n(s.y))\" width=\"\(n(s.width))\" height=\"\(n(s.height))\" rx=\"2\" fill=\"\(colour(row.index, theme).svg)\"/>")
            parts.append(row.label.svg(fill: theme.textMuted))
            if let value = row.value { parts.append(value.svg(fill: theme.text)) }
        }
        parts.append("</svg>")
        return parts.joined(separator: "\n")
    }

    /// A slice as a path: centre, rim, centre. The rim is drawn with cubic Béziers of at most 90° each (control points
    /// at 4/3·tan(θ/4) of the radius), within 0.03 % of the radius of a true arc (0.04 pt at r = 145), so the SVG keeps
    /// to the subset's `M L C Z` (plan D5) instead of needing the arc command.
    static func wedgePath(cx: Double, cy: Double, r: Double, start: Double, end: Double) -> String {
        let n = SVGWriter.number
        let p0 = point(cx: cx, cy: cy, radius: r, angle: start)
        var d = "M\(n(cx)),\(n(cy)) L\(n(p0.x)),\(n(p0.y))"
        let segments = max(1, Int(((end - start) / (.pi / 2) - 1e-9).rounded(.up)))
        let step = (end - start) / Double(segments)
        let k = 4.0 / 3.0 * tan(step / 4) * r
        for s in 0..<segments {
            let a0 = start + Double(s) * step, a1 = a0 + step
            let b0 = point(cx: cx, cy: cy, radius: r, angle: a0), b3 = point(cx: cx, cy: cy, radius: r, angle: a1)
            // The tangent of a clockwise-from-12 circle at angle a is (cos a, sin a).
            let c1 = (b0.x + k * cos(a0), b0.y + k * sin(a0))
            let c2 = (b3.x - k * cos(a1), b3.y - k * sin(a1))
            d += " C\(n(c1.0)),\(n(c1.1)) \(n(c2.0)),\(n(c2.1)) \(n(b3.x)),\(n(b3.y))"
        }
        return d + " Z"
    }
}

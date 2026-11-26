// Ported from original/src/xychart/renderer.ts
// DW: every `public`/`open` modifier in this file was removed (1), so nothing vendored is visible outside DownwriteDiagrams (see VENDORED.md).
import Foundation

// DW: every Double written into the SVG goes through `SVGWriter.number` (two decimals at most, locale-free; R2).
fileprivate extension DefaultStringInterpolation {
    mutating func appendInterpolation(_ value: Double) { appendLiteral(SVGWriter.number(value)) }
}

private enum ChartFont {
    static let titleSize: Double = 18
    static let titleWeight: Int = 600
    static let axisTitleSize: Double = 15
    static let axisTitleWeight: Int = 500
    static let labelSize: Double = 12
    static let labelWeight: Int = 400
    static let legendSize: Double = 12
    static let legendWeight: Int = 400
    static let dotRadius: Double = 5
    static let lineWidth: Double = 2.5
    static let barRadius: Double = 8
}

// DW: the tooltip constants (`TIP`) went with the interactive output.

// MARK: - Public entry point

// DW: takes the resolved theme (concrete colours, plan D4) instead of `DiagramColors`, `font`, `transparent` and
// `interactive`. Upstream's chart `<style>` (twelve class rules, the `--xychart-color-N` variables and the hover rules)
// is written as attributes on each element: grid dots `fill` inner-stroke, `opacity` 0.65; bars `stroke` the series
// colour, `stroke-width` 1.5, `fill` bg 75 % + series 25 %; lines `stroke-width` 2.5 with round caps and joins, their
// shadow 5 at `opacity` 0.12; dots `fill` the series colour with a 2 pt page-coloured `stroke`; label and legend text
// text-muted, axis titles text-sec, the title text. The interactive mode (hit areas, `<title>` tooltips, hover groups,
// the `data-*` attributes and the root's `data-xychart-colors`) is not written: the SVG has nothing interactive (R5).
func renderXYChartSvg(
    _ chart: PositionedXYChart,
    _ theme: ResolvedTheme
) -> String {
    var parts: [String] = []

    parts.append(SVGWriter.openTag(width: chart.width, height: chart.height))

    let maxLinePoints = chart.lines.map(\.points.count).max() ?? 0
    let sparse = maxLinePoints > 0 && maxLinePoints <= 12

    func seriesStroke(_ idx: Int) -> String { theme.series(idx).svg }
    func barAttrs(_ idx: Int) -> String {
        "fill=\"\(theme.seriesFill(idx).svg)\" stroke=\"\(seriesStroke(idx))\" stroke-width=\"1.5\""
    }

    // 1. Dot grid
    let plotArea = chart.plotArea
    let xTickPositions = chart.xAxis.ticks.map(\.x)
    let yVals = chart.horizontal
        ? chart.yAxis.ticks.map(\.y)
        : chart.gridLines.map(\.y1)
    let xBaseRaw = xTickPositions.count > 1 ? abs(xTickPositions[1] - xTickPositions[0]) : plotArea.width / 6
    let yBaseRaw = yVals.count > 1 ? abs(yVals[1] - yVals[0]) : plotArea.height / 6
    let xBase = (xBaseRaw.isFinite && abs(xBaseRaw) < 1e15) ? xBaseRaw : plotArea.width / 6
    let yBase = (yBaseRaw.isFinite && abs(yBaseRaw) < 1e15) ? yBaseRaw : plotArea.height / 6
    let xGap = xBase / Double(max(1, Int((xBase / 20).rounded())))
    let yGap = yBase / Double(max(1, Int((yBase / 20).rounded())))
    let xAnchor = xTickPositions.first ?? plotArea.x
    let yAnchor = yVals.first ?? plotArea.y
    let xStart = xAnchor - ceil((xAnchor - plotArea.x) / xGap) * xGap
    let yStart = yAnchor - ceil((yAnchor - plotArea.y) / yGap) * yGap

    let gridAttrs = "fill=\"\(theme.innerStroke.svg)\" stroke=\"none\" opacity=\"0.65\""
    // DW: no grid when a gap is not a usable step (two ticks at one place gave 0, which looped for ever; a degenerate
    // range gives NaN), and never more than 4,000 dots.
    let gridUsable = xGap.isFinite && yGap.isFinite && xGap >= 2 && yGap >= 2 && xStart.isFinite && yStart.isFinite
        && ((plotArea.width / xGap) + 2) * ((plotArea.height / yGap) + 2) <= 4_000
    var y = gridUsable ? yStart : .infinity
    while y <= plotArea.y + plotArea.height + 0.5 {
        var x = xStart
        while x <= plotArea.x + plotArea.width + 0.5 {
            parts.append("<circle cx=\"\(_r(x))\" cy=\"\(_r(y))\" r=\"1.5\" \(gridAttrs)/>")
            x += xGap
        }
        y += yGap
    }

    // 2. Bars
    for bar in chart.bars {
        let barPath = chart.horizontal
            ? _roundedRightBarPath(bar.x, bar.y, bar.width, bar.height, ChartFont.barRadius)
            : _roundedTopBarPath(bar.x, bar.y, bar.width, bar.height, ChartFont.barRadius)
        parts.append("<path d=\"\(barPath)\" \(barAttrs(bar.colorIndex))/>")
    }

    // 3. Lines
    for line in chart.lines {
        if line.points.isEmpty { continue }
        let d = _smoothCurvePath(line.points)
        let stroke = seriesStroke(line.colorIndex)
        parts.append("<path d=\"\(d)\" fill=\"none\" stroke=\"\(stroke)\" stroke-width=\"5\" stroke-linecap=\"round\" stroke-linejoin=\"round\" opacity=\"0.12\" transform=\"translate(0,2)\"/>")
        parts.append("<path d=\"\(d)\" fill=\"none\" stroke=\"\(stroke)\" stroke-width=\"\(ChartFont.lineWidth)\" stroke-linecap=\"round\" stroke-linejoin=\"round\"/>")
    }

    // 4. Dots (upstream drew them for sparse lines, and in its interactive mode)
    if sparse {
        var columns: [String: [(x: Double, y: Double, colorIndex: Int)]] = [:]
        var columnOrder: [String] = []  // DW: keys in first-seen order, for a fixed output order
        for line in chart.lines {
            for p in line.points {
                let key = _r(p.x)
                if columns[key] == nil { columnOrder.append(key) }  // DW: remember first-seen order
                columns[key, default: []].append((p.x, p.y, line.colorIndex))
            }
        }

        for entries in columnOrder.compactMap({ columns[$0] }) {  // DW: was `columns.values` (hash order, changed between launches)
            for e in entries {
                parts.append("<circle cx=\"\(_r(e.x))\" cy=\"\(_r(e.y))\" r=\"\(ChartFont.dotRadius)\" fill=\"\(seriesStroke(e.colorIndex))\" stroke=\"\(theme.bg.svg)\" stroke-width=\"2\"/>")
            }
        }
    }

    // 5. Axis labels
    let TEXT_BASELINE = original_src_styles.TEXT_BASELINE_SHIFT
    let font = SVGWriter.sans
    for tick in chart.xAxis.ticks {
        parts.append(
            "<text x=\"\(tick.labelX)\" y=\"\(tick.labelY)\" \(font) text-anchor=\"\(_anchor(tick.textAnchor))\" " +
            "font-size=\"\(ChartFont.labelSize)\" font-weight=\"\(ChartFont.labelWeight)\" " +
            "dy=\"\(TEXT_BASELINE)\" fill=\"\(theme.textMuted.svg)\">\(_escapeXml(tick.label))</text>"
        )
    }
    for tick in chart.yAxis.ticks {
        parts.append(
            "<text x=\"\(tick.labelX)\" y=\"\(tick.labelY)\" \(font) text-anchor=\"\(_anchor(tick.textAnchor))\" " +
            "font-size=\"\(ChartFont.labelSize)\" font-weight=\"\(ChartFont.labelWeight)\" " +
            "dy=\"\(TEXT_BASELINE)\" fill=\"\(theme.textMuted.svg)\">\(_escapeXml(tick.label))</text>"
        )
    }

    // 6. Axis titles
    if let t = chart.xAxis.title {
        let transform = t.rotate.map { " transform=\"rotate(\(Double($0)),\(t.x),\(t.y))\"" } ?? ""
        parts.append(
            "<text x=\"\(t.x)\" y=\"\(t.y)\" \(font) text-anchor=\"middle\"\(transform) " +
            "font-size=\"\(ChartFont.axisTitleSize)\" font-weight=\"\(ChartFont.axisTitleWeight)\" " +
            "dy=\"\(TEXT_BASELINE)\" fill=\"\(theme.textSec.svg)\">\(_escapeXml(t.text))</text>"
        )
    }
    if let t = chart.yAxis.title {
        let transform = t.rotate.map { " transform=\"rotate(\(Double($0)),\(t.x),\(t.y))\"" } ?? ""
        parts.append(
            "<text x=\"\(t.x)\" y=\"\(t.y)\" \(font) text-anchor=\"middle\"\(transform) " +
            "font-size=\"\(ChartFont.axisTitleSize)\" font-weight=\"\(ChartFont.axisTitleWeight)\" " +
            "dy=\"\(TEXT_BASELINE)\" fill=\"\(theme.textSec.svg)\">\(_escapeXml(t.text))</text>"
        )
    }

    // 7. Chart title
    if let title = chart.title {
        parts.append(
            "<text x=\"\(title.x)\" y=\"\(title.y)\" \(font) text-anchor=\"middle\" " +
            "font-size=\"\(ChartFont.titleSize)\" font-weight=\"\(ChartFont.titleWeight)\" " +
            "dy=\"\(TEXT_BASELINE)\" fill=\"\(theme.text.svg)\">\(_escapeXml(title.text))</text>"
        )
    }

    // 8. Legend — swatches centered on item.y (matches TS)
    for item in chart.legend {
        let swatchW: Double = 12, swatchH: Double = 10, gap: Double = 5
        if item.type == .bar {
            parts.append(
                "<rect x=\"\(item.x)\" y=\"\(item.y - swatchH / 2)\" width=\"\(swatchW)\" height=\"\(swatchH)\" rx=\"2\" " +
                "\(barAttrs(item.colorIndex))/>"
            )
        } else {
            parts.append(
                "<line x1=\"\(item.x)\" y1=\"\(item.y)\" x2=\"\(item.x + swatchW)\" y2=\"\(item.y)\" " +
                "stroke=\"\(seriesStroke(item.colorIndex))\" stroke-width=\"\(ChartFont.lineWidth)\" stroke-linecap=\"round\"/>"
            )
        }
        parts.append(
            "<text x=\"\(item.x + swatchW + gap)\" y=\"\(item.y)\" \(font) text-anchor=\"start\" " +
            "font-size=\"\(ChartFont.legendSize)\" font-weight=\"\(ChartFont.legendWeight)\" " +
            "dy=\"\(TEXT_BASELINE)\" fill=\"\(theme.textMuted.svg)\">\(_escapeXml(item.label))</text>"
        )
    }

    parts.append("</svg>")
    return parts.joined(separator: "\n")
}

/// DW: `text-anchor` comes from the layout; only the three SVG values are written.
private func _anchor(_ value: String) -> String {
    value == "start" || value == "end" ? value : "middle"
}

// MARK: - Bar paths

private func _roundedTopBarPath(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double) -> String {
    let rr = min(radius, w / 2, h / 2)
    if rr <= 0 {
        return "M\(_r(x)),\(_r(y)) L\(_r(x + w)),\(_r(y)) L\(_r(x + w)),\(_r(y + h)) L\(_r(x)),\(_r(y + h)) Z"  // DW: was relative `h v h`; the SVG uses absolute `M L C Q Z` only (plan D5)
    }
    return [
        "M\(_r(x)),\(_r(y + rr))",
        "Q\(_r(x)),\(_r(y)) \(_r(x + rr)),\(_r(y))",
        "L\(_r(x + w - rr)),\(_r(y))",
        "Q\(_r(x + w)),\(_r(y)) \(_r(x + w)),\(_r(y + rr))",
        "L\(_r(x + w)),\(_r(y + h - rr))",
        "Q\(_r(x + w)),\(_r(y + h)) \(_r(x + w - rr)),\(_r(y + h))",
        "L\(_r(x + rr)),\(_r(y + h))",
        "Q\(_r(x)),\(_r(y + h)) \(_r(x)),\(_r(y + h - rr))",
        "Z",
    ].joined(separator: " ")
}

private func _roundedRightBarPath(_ x: Double, _ y: Double, _ w: Double, _ h: Double, _ radius: Double) -> String {
    let rr = min(radius, w / 2, h / 2)
    if rr <= 0 {
        return "M\(_r(x)),\(_r(y)) L\(_r(x + w)),\(_r(y)) L\(_r(x + w)),\(_r(y + h)) L\(_r(x)),\(_r(y + h)) Z"  // DW: was relative `h v h`; the SVG uses absolute `M L C Q Z` only (plan D5)
    }
    return [
        "M\(_r(x + rr)),\(_r(y))",
        "L\(_r(x + w - rr)),\(_r(y))",
        "Q\(_r(x + w)),\(_r(y)) \(_r(x + w)),\(_r(y + rr))",
        "L\(_r(x + w)),\(_r(y + h - rr))",
        "Q\(_r(x + w)),\(_r(y + h)) \(_r(x + w - rr)),\(_r(y + h))",
        "L\(_r(x + rr)),\(_r(y + h))",
        "Q\(_r(x)),\(_r(y + h)) \(_r(x)),\(_r(y + h - rr))",
        "L\(_r(x)),\(_r(y + rr))",
        "Q\(_r(x)),\(_r(y)) \(_r(x + rr)),\(_r(y))",
        "Z",
    ].joined(separator: " ")
}

// MARK: - Smooth curve (natural cubic spline)

private func _smoothCurvePath(_ points: [LinePoint]) -> String {
    if points.isEmpty { return "" }
    if points.count == 1 { return "M\(_r(points[0].x)),\(_r(points[0].y))" }
    if points.count == 2 {
        return "M\(_r(points[0].x)),\(_r(points[0].y)) L\(_r(points[1].x)),\(_r(points[1].y))"
    }

    let n = points.count

    var h: [Double] = []
    var delta: [Double] = []
    for i in 0..<(n - 1) {
        let hi = points[i + 1].x - points[i].x
        h.append(hi)
        delta.append(hi == 0 ? 0 : (points[i + 1].y - points[i].y) / hi)
    }

    var c = [Double](repeating: 0, count: n)
    if n > 2 {
        var cp = [Double](repeating: 0, count: n)
        var dp = [Double](repeating: 0, count: n)
        for i in 1..<(n - 1) {
            let diag = 2 * (h[i - 1] + h[i])
            let rhs = 3 * (delta[i] - delta[i - 1])
            if i == 1 {
                cp[i] = h[i] / diag
                dp[i] = rhs / diag
            } else {
                let w = diag - h[i - 1] * cp[i - 1]
                cp[i] = h[i] / w
                dp[i] = (rhs - h[i - 1] * dp[i - 1]) / w
            }
        }
        for i in stride(from: n - 2, through: 1, by: -1) {
            c[i] = dp[i] - cp[i] * c[i + 1]
        }
    }

    var slopes = [Double](repeating: 0, count: n)
    for i in 0..<(n - 1) {
        slopes[i] = delta[i] - h[i] * (2 * c[i] + c[i + 1]) / 3
    }
    slopes[n - 1] = delta[n - 2] + h[n - 2] * c[n - 2] / 3

    var path = "M\(_r(points[0].x)),\(_r(points[0].y))"
    for i in 0..<(n - 1) {
        let seg = h[i] / 3
        let cp1x = points[i].x + seg
        let cp1y = points[i].y + slopes[i] * seg
        let cp2x = points[i + 1].x - seg
        let cp2y = points[i + 1].y - slopes[i + 1] * seg
        path += " C\(_r(cp1x)),\(_r(cp1y)) \(_r(cp2x)),\(_r(cp2y)) \(_r(points[i + 1].x)),\(_r(points[i + 1].y))"
    }

    return path
}

// DW: the tooltip writers (`_tooltipAbove`, `_multiTooltipAbove`) and `_formatTipValue` (a locale-dependent
// `NumberFormatter`) went with the interactive output.

// MARK: - Utilities

private func _r(_ n: Double) -> String {
    // DW: rounded to one decimal as upstream did, then written by `SVGWriter.number` (upstream used `String(format:)`).
    SVGWriter.number((n * 10).rounded() / 10)
}

private func _escapeXml(_ text: String) -> String {
    SVGWriter.text(text)  // DW: was the four XML characters; also `'`, `=` and `:` (R6)
}

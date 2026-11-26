// Ported from original/src/class/renderer.ts
// DW: every `public`/`open` modifier in this file was removed (4), so nothing vendored is visible outside DownwriteDiagrams (see VENDORED.md).
import Foundation
// DW: the ElkSwift module import was removed (ELK is not vendored; elkLayoutSync is ElkToDagre.swift).

// DW: every Double written into the SVG goes through `SVGWriter.number` (two decimals at most, locale-free; R2).
fileprivate extension DefaultStringInterpolation {
    mutating func appendInterpolation(_ value: Double) { appendLiteral(SVGWriter.number(value)) }
}

private enum _ClassFont {
    static let memberSize: Double = 11
    static let memberWeight: Int = 400
    static let annotationSize: Double = 10
    static let annotationWeight: Int = 500
}

// DW: takes the resolved theme (concrete colours, plan D4) instead of `DiagramColors`, `font` and `transparent`.
func renderClassSvg(
    _ diagram: PositionedClassDiagram,
    _ theme: ResolvedTheme
) throws -> String {
    try _renderClassSvgEntry(diagram, theme)
}

private func _renderClassSvgEntry(
    _ diagram: PositionedClassDiagram,
    _ theme: ResolvedTheme
) throws -> String {
    var parts: [String] = []

    parts.append(SVGWriter.openTag(width: diagram.width, height: diagram.height))
    parts.append("<defs>")
    parts.append(_relationshipMarkerDefs(theme))
    parts.append("</defs>")

    for rel in diagram.relationships {
        let rendered = _renderRelationship(rel, theme)
        if !rendered.isEmpty {
            parts.append(rendered)
        }
    }

    for cls in diagram.classes {
        parts.append(_renderClassBox(cls, theme))
    }

    for rel in diagram.relationships {
        let rendered = _renderRelationshipLabels(rel, theme)
        if !rendered.isEmpty {
            parts.append(rendered)
        }
    }

    parts.append("</svg>")
    return parts.joined(separator: "\n")
}

private func _relationshipMarkerDefs(_ theme: ResolvedTheme) -> String {
    "  <marker id=\"cls-inherit\" markerWidth=\"12\" markerHeight=\"10\" refX=\"12\" refY=\"5\" orient=\"auto-start-reverse\">\n" +
        "    <polygon points=\"0 0, 12 5, 0 10\" fill=\"\(theme.bg.svg)\" stroke=\"\(theme.arrow.svg)\" stroke-width=\"1.5\" />\n" +
        "  </marker>\n" +
        "  <marker id=\"cls-composition\" markerWidth=\"12\" markerHeight=\"10\" refX=\"0\" refY=\"5\" orient=\"auto-start-reverse\">\n" +
        "    <polygon points=\"6 0, 12 5, 6 10, 0 5\" fill=\"\(theme.arrow.svg)\" stroke=\"\(theme.arrow.svg)\" stroke-width=\"1\" />\n" +
        "  </marker>\n" +
        "  <marker id=\"cls-aggregation\" markerWidth=\"12\" markerHeight=\"10\" refX=\"0\" refY=\"5\" orient=\"auto-start-reverse\">\n" +
        "    <polygon points=\"6 0, 12 5, 6 10, 0 5\" fill=\"\(theme.bg.svg)\" stroke=\"\(theme.arrow.svg)\" stroke-width=\"1.5\" />\n" +
        "  </marker>\n" +
        "  <marker id=\"cls-arrow\" markerWidth=\"8\" markerHeight=\"6\" refX=\"8\" refY=\"3\" orient=\"auto-start-reverse\">\n" +
        "    <polyline points=\"0 0, 8 3, 0 6\" fill=\"none\" stroke=\"\(theme.arrow.svg)\" stroke-width=\"1.5\" />\n" +
        "  </marker>"
}

private func _renderClassBox(_ cls: PositionedClassNode, _ theme: ResolvedTheme) -> String {
    let x = cls.x
    let y = cls.y
    let width = cls.width
    let height = cls.height
    let headerHeight = cls.headerHeight
    let attrHeight = cls.attrHeight

    var parts: [String] = []
    parts.append("<g>")  // DW: was `class="class-node"` with `data-id/-label/-annotation`

    parts.append(
        "  <rect x=\"\(x)\" y=\"\(y)\" width=\"\(width)\" height=\"\(height)\" " +
            "rx=\"0\" ry=\"0\" fill=\"\(theme.nodeFill.svg)\" stroke=\"\(theme.nodeStroke.svg)\" stroke-width=\"\(original_src_styles.STROKE_WIDTHS.outerBox)\" />"
    )

    parts.append(
        "  <rect x=\"\(x)\" y=\"\(y)\" width=\"\(width)\" height=\"\(headerHeight)\" " +
            "rx=\"0\" ry=\"0\" fill=\"\(theme.groupHeader.svg)\" stroke=\"\(theme.nodeStroke.svg)\" stroke-width=\"\(original_src_styles.STROKE_WIDTHS.outerBox)\" />"
    )

    var nameY = y + headerHeight / 2
    if let annotation = cls.annotation {
        let annotY = y + 12
        parts.append(
            "  <text x=\"\(x + width / 2)\" y=\"\(annotY)\" \(SVGWriter.sans) text-anchor=\"middle\" dy=\"\(original_src_styles.TEXT_BASELINE_SHIFT)\" " +
                "font-size=\"\(_ClassFont.annotationSize)\" font-weight=\"\(_ClassFont.annotationWeight)\" " +
                "font-style=\"italic\" fill=\"\(theme.textMuted.svg)\">&lt;&lt;\(original_src_multiline_utils.escapeXml(annotation))&gt;&gt;</text>"
        )
        nameY = y + headerHeight / 2 + 6
    }

    parts.append(
        "  " + original_src_multiline_utils.renderMultilineText(
            cls.label,
            cx: x + width / 2,
            cy: nameY,
            fontSize: original_src_styles.FONT_SIZES.nodeLabel,
            attrs: "text-anchor=\"middle\" font-size=\"\(original_src_styles.FONT_SIZES.nodeLabel)\" font-weight=\"700\" fill=\"\(theme.text.svg)\""
        )
    )

    let attrTop = y + headerHeight
    parts.append(
        "  <line x1=\"\(x)\" y1=\"\(attrTop)\" x2=\"\(x + width)\" y2=\"\(attrTop)\" " +
            "stroke=\"\(theme.nodeStroke.svg)\" stroke-width=\"\(original_src_styles.STROKE_WIDTHS.innerBox)\" />"
    )

    let memberRowH = 20.0
    for (i, member) in cls.attributes.enumerated() {
        let memberY = attrTop + 4 + Double(i) * memberRowH + memberRowH / 2
        parts.append("  " + _renderMember(member, x + CLS.boxPadX, memberY, theme))
    }

    let methodTop = attrTop + attrHeight
    parts.append(
        "  <line x1=\"\(x)\" y1=\"\(methodTop)\" x2=\"\(x + width)\" y2=\"\(methodTop)\" " +
            "stroke=\"\(theme.nodeStroke.svg)\" stroke-width=\"\(original_src_styles.STROKE_WIDTHS.innerBox)\" />"
    )

    for (i, member) in cls.methods.enumerated() {
        let memberY = methodTop + 4 + Double(i) * memberRowH + memberRowH / 2
        parts.append("  " + _renderMember(member, x + CLS.boxPadX, memberY, theme))
    }

    parts.append("</g>")
    return parts.joined(separator: "\n")
}

private func _renderMember(_ member: ClassMember, _ x: Double, _ y: Double, _ theme: ResolvedTheme) -> String {
    let fontStyle = member.isAbstract ? " font-style=\"italic\"" : ""
    let decoration = member.isStatic ? " text-decoration=\"underline\"" : ""

    var spans: [String] = []
    if !member.visibility.isEmpty {
        spans.append("<tspan fill=\"\(theme.textFaint.svg)\">\(original_src_multiline_utils.escapeXml(member.visibility)) </tspan>")
    }

    let displayName = member.isMethod
        ? "\(member.name)(\(member.params ?? ""))"
        : member.name
    spans.append("<tspan fill=\"\(theme.textSec.svg)\">\(original_src_multiline_utils.escapeXml(displayName))</tspan>")

    if let type = member.type, !type.isEmpty {
        spans.append("<tspan fill=\"\(theme.textFaint.svg)\">&#58; </tspan>")  // DW: the separator as `&#58;`, like every `:` in the SVG text (R6)
        spans.append("<tspan fill=\"\(theme.textMuted.svg)\">\(original_src_multiline_utils.escapeXml(type))</tspan>")
    }

    return "<text x=\"\(x)\" y=\"\(y)\" \(SVGWriter.mono) dy=\"\(original_src_styles.TEXT_BASELINE_SHIFT)\" " +
        "font-size=\"\(_ClassFont.memberSize)\" font-weight=\"\(_ClassFont.memberWeight)\"\(fontStyle)\(decoration)>\(spans.joined())</text>"
}

private func _renderRelationship(_ rel: PositionedClassRelationship, _ theme: ResolvedTheme) -> String {
    if rel.points.count < 2 {
        return ""
    }

    let pathData = rel.points.map { "\($0.x),\($0.y)" }.joined(separator: " ")
    let type = rel.type.lowercased()
    let isDashed = type == "dependency" || type == "realization"
    let dashArray = isDashed ? " stroke-dasharray=\"6 4\"" : ""

    let markerAt = rel.markerAt.lowercased() == "from" ? "from" : "to"
    let markers = _getRelationshipMarkers(type, markerAt)

    // DW: upstream's `class="class-relationship"` and `data-*` attributes are not written.
    return "<polyline points=\"\(pathData)\" fill=\"none\" stroke=\"\(theme.line.svg)\" " +
        "stroke-width=\"\(original_src_styles.STROKE_WIDTHS.connector)\"\(dashArray)\(markers) />"
}

private func _getRelationshipMarkers(_ type: String, _ markerAt: String) -> String {
    guard let markerId = _getMarkerDefId(type) else {
        return ""
    }

    if markerAt == "from" {
        return " marker-start=\"url(#\(markerId))\""
    }
    return " marker-end=\"url(#\(markerId))\""
}

private func _getMarkerDefId(_ type: String) -> String? {
    switch type {
    case "inheritance", "realization":
        return "cls-inherit"
    case "composition":
        return "cls-composition"
    case "aggregation":
        return "cls-aggregation"
    case "association", "dependency":
        return "cls-arrow"
    default:
        return nil
    }
}

private func _renderRelationshipLabels(_ rel: PositionedClassRelationship, _ theme: ResolvedTheme) -> String {
    let hasLabel = rel.label.map { !$0.isEmpty } ?? false
    let hasFrom = rel.fromCardinality.map { !$0.isEmpty } ?? false
    let hasTo = rel.toCardinality.map { !$0.isEmpty } ?? false
    if !(hasLabel || hasFrom || hasTo) || rel.points.count < 2 {
        return ""
    }

    var parts: [String] = []

    if let label = rel.label, !label.isEmpty {
        let pos = rel.labelPosition ?? _midpoint(rel.points)
        parts.append(
            original_src_multiline_utils.renderMultilineText(
                label,
                cx: pos.x,
                cy: pos.y - 8,
                fontSize: original_src_styles.FONT_SIZES.edgeLabel,
                attrs: "font-size=\"\(original_src_styles.FONT_SIZES.edgeLabel)\" text-anchor=\"middle\" font-weight=\"\(original_src_styles.FONT_WEIGHTS.edgeLabel)\" fill=\"\(theme.textMuted.svg)\""
            )
        )
    }

    if let fromCardinality = rel.fromCardinality, !fromCardinality.isEmpty {
        let p = rel.points[0]
        let next = rel.points[1]
        let offset = _cardinalityOffset(from: p, to: next)
        parts.append(
            original_src_multiline_utils.renderMultilineText(
                fromCardinality,
                cx: p.x + offset.x,
                cy: p.y + offset.y,
                fontSize: original_src_styles.FONT_SIZES.edgeLabel,
                attrs: "font-size=\"\(original_src_styles.FONT_SIZES.edgeLabel)\" text-anchor=\"middle\" font-weight=\"\(original_src_styles.FONT_WEIGHTS.edgeLabel)\" fill=\"\(theme.textMuted.svg)\""
            )
        )
    }

    if let toCardinality = rel.toCardinality, !toCardinality.isEmpty {
        let p = rel.points[rel.points.count - 1]
        let prev = rel.points[rel.points.count - 2]
        let offset = _cardinalityOffset(from: p, to: prev)
        parts.append(
            original_src_multiline_utils.renderMultilineText(
                toCardinality,
                cx: p.x + offset.x,
                cy: p.y + offset.y,
                fontSize: original_src_styles.FONT_SIZES.edgeLabel,
                attrs: "font-size=\"\(original_src_styles.FONT_SIZES.edgeLabel)\" text-anchor=\"middle\" font-weight=\"\(original_src_styles.FONT_WEIGHTS.edgeLabel)\" fill=\"\(theme.textMuted.svg)\""
            )
        )
    }

    return parts.joined(separator: "\n")
}

private func _midpoint(_ points: [ClassPoint]) -> ClassPoint {
    if points.isEmpty {
        return ClassPoint(x: 0, y: 0)
    }
    let mid = points.count / 2
    return points[mid]
}

private func _cardinalityOffset(from: ClassPoint, to: ClassPoint) -> ClassPoint {
    let dx = to.x - from.x
    let dy = to.y - from.y
    if abs(dx) > abs(dy) {
        return ClassPoint(x: dx > 0 ? 14 : -14, y: -10)
    }
    return ClassPoint(x: -14, y: dy > 0 ? 14 : -14)
}

private func _escapeAttr(_ value: String) -> String {
    value
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
}

class original_src_class_renderer {
    init() {}

    // DW: `__elkVersion` marker removed (ELK is not vendored).

    // Export inventory from TypeScript source:
    // - export function renderClassSvg
    static func renderClassSvg(
        _ diagram: PositionedClassDiagram,
        _ theme: ResolvedTheme
    ) throws -> String {
        try _renderClassSvgEntry(diagram, theme)
    }
}

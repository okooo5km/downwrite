// Ported from original/src/sequence/renderer.ts
// DW: every `public`/`open` modifier in this file was removed (4), so nothing vendored is visible outside DownwriteDiagrams (see VENDORED.md).
import Foundation
// DW: the ElkSwift module import was removed (ELK is not vendored; elkLayoutSync is ElkToDagre.swift).

// DW: every Double written into the SVG goes through `SVGWriter.number` (two decimals at most, locale-free; R2).
fileprivate extension DefaultStringInterpolation {
    mutating func appendInterpolation(_ value: Double) { appendLiteral(SVGWriter.number(value)) }
}

// DW: takes the resolved theme (concrete colours, plan D4) instead of `DiagramColors`, `font` and `transparent`.
func renderSequenceSvg(
    _ diagram: PositionedSequenceDiagram,
    _ theme: ResolvedTheme
) throws -> String {
    try _renderSequenceSvgEntry(diagram, theme)
}

private func _renderSequenceSvgEntry(
    _ diagram: PositionedSequenceDiagram,
    _ theme: ResolvedTheme
) throws -> String {
    var parts: [String] = []

    parts.append(SVGWriter.openTag(width: diagram.width, height: diagram.height))
    parts.append("<defs>")
    parts.append(arrowMarkerDefs(theme))
    parts.append("</defs>")

    for block in diagram.blocks {
        parts.append(renderBlock(block, theme))
    }
    for lifeline in diagram.lifelines {
        parts.append(renderLifeline(lifeline, theme))
    }
    for activation in diagram.activations {
        parts.append(renderActivation(activation, theme))
    }
    for message in diagram.messages {
        parts.append(renderMessage(message, theme))
    }
    for note in diagram.notes {
        parts.append(renderNote(note, theme))
    }
    for actor in diagram.actors {
        parts.append(renderActor(actor, theme))
    }

    parts.append("</svg>")
    return parts.joined(separator: "\n")
}

private func arrowMarkerDefs(_ theme: ResolvedTheme) -> String {
    let w = original_src_styles.ARROW_HEAD.width
    let h = original_src_styles.ARROW_HEAD.height
    return "  <marker id=\"seq-arrow\" markerWidth=\"\(w)\" markerHeight=\"\(h)\" refX=\"\(w)\" refY=\"\(h / 2)\" orient=\"auto-start-reverse\">"
        + "\n    <polygon points=\"0 0, \(w) \(h / 2), 0 \(h)\" fill=\"\(theme.arrow.svg)\" />"
        + "\n  </marker>"
        + "\n  <marker id=\"seq-arrow-open\" markerWidth=\"\(w)\" markerHeight=\"\(h)\" refX=\"\(w)\" refY=\"\(h / 2)\" orient=\"auto-start-reverse\">"
        + "\n    <polyline points=\"0 0, \(w) \(h / 2), 0 \(h)\" fill=\"none\" stroke=\"\(theme.arrow.svg)\" stroke-width=\"1\" />"
        + "\n  </marker>"
}

private func renderActor(_ actor: PositionedSequenceActor, _ theme: ResolvedTheme) -> String {
    // DW: `let id = actor.id` removed (it was used only in the `data-id` attribute)
    let x = actor.x
    let y = actor.y
    let width = actor.width
    let height = actor.height
    let label = actor.label
    let type = actor.type

    var parts: [String] = []
    parts.append(
        "<g>"  // DW: was `class="actor"` with `data-id/-label/-type`
    )

    if type == "actor" {
        let s = (height / 24) * 0.9
        let tx = x - 12 * s
        let ty = y + (height - 24 * s) / 2
        let sw = original_src_styles.STROKE_WIDTHS.outerBox / s
        let iconStroke = theme.line.svg

        parts.append(
            "  <g transform=\"translate(\(tx),\(ty)) scale(\(s))\">"
                + "\n    <path d=\"M21 12C21 16.9706 16.9706 21 12 21C7.02944 21 3 16.9706 3 12C3 7.02944 7.02944 3 12 3C16.9706 3 21 7.02944 21 12Z\" fill=\"none\" stroke=\"\(iconStroke)\" stroke-width=\"\(sw)\" />"
                + "\n    <path d=\"M15 10C15 11.6569 13.6569 13 12 13C10.3431 13 9 11.6569 9 10C9 8.34315 10.3431 7 12 7C13.6569 7 15 8.34315 15 10Z\" fill=\"none\" stroke=\"\(iconStroke)\" stroke-width=\"\(sw)\" />"
                + "\n    <path d=\"M5.62842 18.3563C7.08963 17.0398 9.39997 16 12 16C14.6 16 16.9104 17.0398 18.3716 18.3563\" fill=\"none\" stroke=\"\(iconStroke)\" stroke-width=\"\(sw)\" />"
                + "\n  </g>"
        )

        parts.append(
            "  " + original_src_multiline_utils.renderMultilineText(
                label,
                cx: x,
                cy: y + height + 14,
                fontSize: original_src_styles.FONT_SIZES.nodeLabel,
                attrs: "font-size=\"\(original_src_styles.FONT_SIZES.nodeLabel)\" text-anchor=\"middle\" font-weight=\"\(original_src_styles.FONT_WEIGHTS.nodeLabel)\" fill=\"\(theme.text.svg)\""
            )
        )
    } else {
        let boxX = x - width / 2
        parts.append(
            "  <rect x=\"\(boxX)\" y=\"\(y)\" width=\"\(width)\" height=\"\(height)\" rx=\"4\" ry=\"4\" fill=\"\(theme.nodeFill.svg)\" stroke=\"\(theme.nodeStroke.svg)\" stroke-width=\"\(original_src_styles.STROKE_WIDTHS.outerBox)\" />"
        )
        parts.append(
            "  " + original_src_multiline_utils.renderMultilineText(
                label,
                cx: x,
                cy: y + height / 2,
                fontSize: original_src_styles.FONT_SIZES.nodeLabel,
                attrs: "font-size=\"\(original_src_styles.FONT_SIZES.nodeLabel)\" text-anchor=\"middle\" font-weight=\"\(original_src_styles.FONT_WEIGHTS.nodeLabel)\" fill=\"\(theme.text.svg)\""
            )
        )
    }

    parts.append("</g>")
    return parts.joined(separator: "\n")
}

private func renderLifeline(_ lifeline: SequenceLifeline, _ theme: ResolvedTheme) -> String {
    "<line x1=\"\(lifeline.x)\" y1=\"\(lifeline.topY)\" x2=\"\(lifeline.x)\" y2=\"\(lifeline.bottomY)\" stroke=\"\(theme.line.svg)\" stroke-width=\"0.75\" stroke-dasharray=\"6 4\" />"
}

private func renderActivation(_ activation: SequenceActivation, _ theme: ResolvedTheme) -> String {
    "<rect x=\"\(activation.x)\" y=\"\(activation.topY)\" width=\"\(activation.width)\" height=\"\(activation.bottomY - activation.topY)\" fill=\"\(theme.nodeFill.svg)\" stroke=\"\(theme.nodeStroke.svg)\" stroke-width=\"\(original_src_styles.STROKE_WIDTHS.innerBox)\" />"
}

private func renderMessage(_ msg: PositionedSequenceMessage, _ theme: ResolvedTheme) -> String {
    var parts: [String] = []
    let dashArray = msg.lineStyle == "dashed" ? " stroke-dasharray=\"6 4\"" : ""
    let markerId = msg.arrowHead == "filled" ? "seq-arrow" : "seq-arrow-open"

    parts.append(
        "<g>"  // DW: was `class="message"` with `data-from/-to/-label/-line-style/-arrow-head/-self`
    )

    if msg.isSelf {
        let loopW = 30.0
        let loopH = 20.0
        let labelPadding = 8.0
        parts.append(
            "  <polyline points=\"\(msg.x1),\(msg.y) \(msg.x1 + loopW),\(msg.y) \(msg.x1 + loopW),\(msg.y + loopH) \(msg.x2),\(msg.y + loopH)\" fill=\"none\" stroke=\"\(theme.line.svg)\" stroke-width=\"\(original_src_styles.STROKE_WIDTHS.connector)\"\(dashArray) marker-end=\"url(#\(markerId))\" />"
        )
        parts.append(
            "  " + original_src_multiline_utils.renderMultilineText(
                msg.label,
                cx: msg.x1 + loopW + labelPadding,
                cy: msg.y + loopH / 2,
                fontSize: original_src_styles.FONT_SIZES.edgeLabel,
                attrs: "font-size=\"\(original_src_styles.FONT_SIZES.edgeLabel)\" text-anchor=\"start\" font-weight=\"\(original_src_styles.FONT_WEIGHTS.edgeLabel)\" fill=\"\(theme.textMuted.svg)\""
            )
        )
    } else {
        parts.append(
            "  <line x1=\"\(msg.x1)\" y1=\"\(msg.y)\" x2=\"\(msg.x2)\" y2=\"\(msg.y)\" stroke=\"\(theme.line.svg)\" stroke-width=\"\(original_src_styles.STROKE_WIDTHS.connector)\"\(dashArray) marker-end=\"url(#\(markerId))\" />"
        )
        let midX = (msg.x1 + msg.x2) / 2
        // DW: a label of several lines (R6) grows upward, so its last line sits where a one-line label does, above
        // the arrow; upstream had no multi-line message labels.
        let extraLines = Double(max(0, msg.label.components(separatedBy: "\n").count - 1))
        let lift = extraLines * original_src_styles.FONT_SIZES.edgeLabel * original_src_text_metrics.LINE_HEIGHT_RATIO / 2
        parts.append(
            "  " + original_src_multiline_utils.renderMultilineText(
                msg.label,
                cx: midX,
                cy: msg.y - 6 - lift,
                fontSize: original_src_styles.FONT_SIZES.edgeLabel,
                attrs: "font-size=\"\(original_src_styles.FONT_SIZES.edgeLabel)\" text-anchor=\"middle\" font-weight=\"\(original_src_styles.FONT_WEIGHTS.edgeLabel)\" fill=\"\(theme.textMuted.svg)\""
            )
        )
    }

    parts.append("</g>")
    return parts.joined(separator: "\n")
}

private func renderBlock(_ block: PositionedSequenceBlock, _ theme: ResolvedTheme) -> String {
    var parts: [String] = []
    parts.append("<g>")  // DW: was `class="block"` with `data-type/-label`
    parts.append(
        "  <rect x=\"\(block.x)\" y=\"\(block.y)\" width=\"\(block.width)\" height=\"\(block.height)\" rx=\"0\" ry=\"0\" fill=\"none\" stroke=\"\(theme.nodeStroke.svg)\" stroke-width=\"\(original_src_styles.STROKE_WIDTHS.outerBox)\" />"
    )

    let labelText = block.label.isEmpty ? block.type : "\(block.type) [\(block.label)]"
    let firstLine = labelText.components(separatedBy: "\n").first ?? labelText
    let tabWidth = original_src_styles.estimateTextWidth(
        firstLine,
        original_src_styles.FONT_SIZES.edgeLabel,
        original_src_styles.FONT_WEIGHTS.groupHeader
    ) + 16
    let tabHeight = 18.0

    parts.append(
        "  <rect x=\"\(block.x)\" y=\"\(block.y)\" width=\"\(tabWidth)\" height=\"\(tabHeight)\" fill=\"\(theme.groupHeader.svg)\" stroke=\"\(theme.nodeStroke.svg)\" stroke-width=\"\(original_src_styles.STROKE_WIDTHS.outerBox)\" />"
    )

    parts.append(
        "  " + original_src_multiline_utils.renderMultilineText(
            labelText,
            cx: block.x + 6,
            cy: block.y + tabHeight / 2,
            fontSize: original_src_styles.FONT_SIZES.edgeLabel,
            attrs: "font-size=\"\(original_src_styles.FONT_SIZES.edgeLabel)\" font-weight=\"\(original_src_styles.FONT_WEIGHTS.groupHeader)\" fill=\"\(theme.textSec.svg)\""
        )
    )

    for divider in block.dividers {
        parts.append(
            "  <line x1=\"\(block.x)\" y1=\"\(divider.y)\" x2=\"\(block.x + block.width)\" y2=\"\(divider.y)\" stroke=\"\(theme.line.svg)\" stroke-width=\"0.75\" stroke-dasharray=\"6 4\" />"
        )
        if !divider.label.isEmpty {
            parts.append(
                "  " + original_src_multiline_utils.renderMultilineText(
                    "[\(divider.label)]",
                    cx: block.x + 8,
                    cy: divider.y + 14,
                    fontSize: original_src_styles.FONT_SIZES.edgeLabel,
                    attrs: "font-size=\"\(original_src_styles.FONT_SIZES.edgeLabel)\" text-anchor=\"start\" font-weight=\"\(original_src_styles.FONT_WEIGHTS.edgeLabel)\" fill=\"\(theme.textMuted.svg)\""
                )
            )
        }
    }

    parts.append("</g>")
    return parts.joined(separator: "\n")
}

private func renderNote(_ note: PositionedSequenceNote, _ theme: ResolvedTheme) -> String {
    let foldSize = 6.0
    // DW: upstream's `data-actors`/`data-position` attributes are not written.

    let noteTextAttrs =
        "font-size=\"\(original_src_styles.FONT_SIZES.edgeLabel)\" "
        + "text-anchor=\"middle\" "
        + "font-weight=\"\(original_src_styles.FONT_WEIGHTS.edgeLabel)\" "
        + "fill=\"\(theme.textMuted.svg)\""
    let noteText = original_src_multiline_utils.renderMultilineText(
        note.text,
        cx: note.x + note.width / 2,
        cy: note.y + note.height / 2,
        fontSize: original_src_styles.FONT_SIZES.edgeLabel,
        attrs: noteTextAttrs
    )

    return "<g>"
        + "\n  <rect x=\"\(note.x)\" y=\"\(note.y)\" width=\"\(note.width)\" height=\"\(note.height)\" fill=\"\(theme.groupHeader.svg)\" stroke=\"\(theme.nodeStroke.svg)\" stroke-width=\"\(original_src_styles.STROKE_WIDTHS.innerBox)\" />"
        + "\n  <polygon points=\"\(note.x + note.width - foldSize),\(note.y) \(note.x + note.width),\(note.y + foldSize) \(note.x + note.width - foldSize),\(note.y + foldSize)\" fill=\"\(theme.innerStroke.svg)\" />"
        + "\n  \(noteText)"
        + "\n</g>"
}

private func escapeXml(_ value: String) -> String {
    original_src_multiline_utils.escapeXml(value)
}

private func escapeAttr(_ value: String) -> String {
    value
        .replacingOccurrences(of: "&", with: "&amp;")
        .replacingOccurrences(of: "\"", with: "&quot;")
        .replacingOccurrences(of: "<", with: "&lt;")
        .replacingOccurrences(of: ">", with: "&gt;")
}

class original_src_sequence_renderer {
    init() {}

    // DW: `__elkVersion` marker removed (ELK is not vendored).

    static func renderSequenceSvg(
        _ diagram: PositionedSequenceDiagram,
        _ theme: ResolvedTheme
    ) throws -> String {
        try _renderSequenceSvgEntry(diagram, theme)
    }
}

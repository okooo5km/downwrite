// Ported from original/src/index.ts
// DW: every `public`/`open` modifier in this file was removed (27), so nothing vendored is visible outside DownwriteDiagrams (see VENDORED.md).
import Foundation
// DW: the ElkSwift module import was removed (ELK is not vendored; elkLayoutSync is ElkToDagre.swift).

struct RenderOptions: Sendable {
    var bg: String?
    var fg: String?
    var line: String?
    var accent: String?
    var muted: String?
    var surface: String?
    var border: String?
    var font: String?
    var transparent: Bool?
    var interactive: Bool?

    init(
        bg: String? = nil,
        fg: String? = nil,
        line: String? = nil,
        accent: String? = nil,
        muted: String? = nil,
        surface: String? = nil,
        border: String? = nil,
        font: String? = nil,
        transparent: Bool? = nil,
        interactive: Bool? = nil
    ) {
        self.bg = bg
        self.fg = fg
        self.line = line
        self.accent = accent
        self.muted = muted
        self.surface = surface
        self.border = border
        self.font = font
        self.transparent = transparent
        self.interactive = interactive
    }
}

struct DiagramColors: Sendable {
    var bg: String
    var fg: String
    var line: String?
    var accent: String?
    var muted: String?
    var surface: String?
    var border: String?

    init(
        bg: String,
        fg: String,
        line: String? = nil,
        accent: String? = nil,
        muted: String? = nil,
        surface: String? = nil,
        border: String? = nil
    ) {
        self.bg = bg
        self.fg = fg
        self.line = line
        self.accent = accent
        self.muted = muted
        self.surface = surface
        self.border = border
    }
}

private enum _IndexDefaults {
    static let bg = "#FFFFFF"
    static let fg = "#27272A"
}

private enum _DiagramRoutingType {
    case flowchart
    case sequence
    case `class`
    case er
    case xychart
}

private func _decodeXML(_ text: String) -> String {
    // Aligns with TS decodeXML intent for markdown-escaped Mermaid source.
    text
        .replacingOccurrences(of: "&lt;", with: "<")
        .replacingOccurrences(of: "&gt;", with: ">")
        .replacingOccurrences(of: "&quot;", with: "\"")
        .replacingOccurrences(of: "&apos;", with: "'")
        .replacingOccurrences(of: "&amp;", with: "&")
}

private func detectDiagramType(_ text: String) -> _DiagramRoutingType {
    let firstLine = text
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .components(separatedBy: CharacterSet(charactersIn: "\n;"))
        .first?
        .trimmingCharacters(in: .whitespacesAndNewlines)
        .lowercased() ?? ""

    if firstLine.range(of: "^sequencediagram\\s*$", options: .regularExpression) != nil {
        return .sequence
    }
    if firstLine.range(of: "^classdiagram\\s*$", options: .regularExpression) != nil {
        return .class
    }
    if firstLine.range(of: "^erdiagram\\s*$", options: .regularExpression) != nil {
        return .er
    }
    if firstLine.hasPrefix("xychart") {
        return .xychart
    }

    return .flowchart
}

// DW: `buildColors` removed; the theme is a `DiagramTheme` (DiagramTheme.swift), resolved once per render.

func renderMermaidSVG(
    _ text: String,
    _ options: RenderOptions = RenderOptions()
) throws -> String {
    // DW: the colour options are upstream's hex strings; they become a `DiagramTheme` (unparseable ones are left out).
    let theme = DiagramTheme(strings: options.bg, options.fg, options.line, options.accent, options.muted,
                             options.surface, options.border)
    return try renderMermaidSVG(text, theme: theme, options)
}

/// DW: what a parsed model holds, handed to `checkSize` after parsing and before layout (spec R8's bounds, applied by
/// `NativeMermaid`). `nodes`: flowchart/state nodes plus subgraphs, classes, entities, sequence actors, xychart data
/// points; `edges`: edges, relationships, sequence messages.
struct DWModelSize: Sendable, Equatable {
    enum Family: Sendable { case graph, sequence, xychart }
    var family: Family
    var nodes: Int
    var edges: Int
}

func renderMermaidSVG(
    _ text: String,
    theme diagramTheme: DiagramTheme,
    _ options: RenderOptions = RenderOptions(),
    checkSize: (DWModelSize) throws -> Void = { _ in }  // DW: see `DWModelSize`
) throws -> String {
    // DW: `_ = ElkSwift.version` removed (ELK is not vendored).

    let decodedText = _decodeXML(text)
    let theme = ResolvedTheme(diagramTheme)  // DW: concrete colours (plan D4); `font`/`transparent` are gone
    let diagramType = detectDiagramType(decodedText)

    let lines = decodedText
        .components(separatedBy: CharacterSet(charactersIn: "\n;"))
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty && !$0.hasPrefix("%%") }

    switch diagramType {
    case .sequence:
        let diagram = try parseSequenceDiagram(lines)
        try checkSize(DWModelSize(family: .sequence, nodes: diagram.actors.count, edges: diagram.messages.count))
        let positioned = try layoutSequenceDiagram(diagram, options)
        return try renderSequenceSvg(positioned, theme)
    case .class:
        let diagram = try parseClassDiagram(lines)
        try checkSize(DWModelSize(family: .graph, nodes: diagram.classes.count, edges: diagram.relationships.count))
        let positioned = try layoutClassDiagramSync(diagram, options: options)
        return try renderClassSvg(positioned, theme)
    case .er:
        let diagram = try parseErDiagram(lines)
        try checkSize(DWModelSize(family: .graph, nodes: diagram.entities.count, edges: diagram.relationships.count))
        let positioned = try layoutErDiagramSync(diagram, options: options)
        return try renderErSvg(positioned, theme)
    case .xychart:
        let chart = parseXYChart(lines)
        try checkSize(DWModelSize(family: .xychart, nodes: chart.series.reduce(0) { $0 + $1.data.count }, edges: 0))
        let positioned = layoutXYChart(chart, options)
        return renderXYChartSvg(positioned, theme)
    case .flowchart:
        let graph = try parseMermaid(decodedText)
        if let model = graph.payload as? original_src_types.MermaidGraph {
            func count(_ subs: [original_src_types.MermaidSubgraph]) -> Int { subs.reduce(subs.count) { $0 + count($1.children) } }
            try checkSize(DWModelSize(family: .graph, nodes: model.nodesInOrder.count + count(model.subgraphs), edges: model.edges.count))
        }
        let positioned = try layoutGraphSync(graph, options)
        return try renderSvg(positioned, theme)
    }
}

func renderMermaidSVGAsync(
    _ text: String,
    _ options: RenderOptions = RenderOptions()
) async throws -> String {
    try renderMermaidSVG(text, options)
}

@available(*, deprecated, message: "Use renderMermaidSVG")
func renderMermaidSync(
    _ text: String,
    _ options: RenderOptions = RenderOptions()
) throws -> String {
    try renderMermaidSVG(text, options)
}

@available(*, deprecated, message: "Use renderMermaidSVGAsync")
func renderMermaid(
    _ text: String,
    _ options: RenderOptions = RenderOptions()
) async throws -> String {
    try await renderMermaidSVGAsync(text, options)
}

class original_src_index {
    init() {}

    // DW: `__elkVersion` marker removed (ELK is not vendored).
}

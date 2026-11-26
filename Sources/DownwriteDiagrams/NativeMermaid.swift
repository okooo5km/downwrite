import Foundation

/// What `NativeMermaid.render` gives for a source (spec R1).
public enum DiagramResult: Sendable, Equatable {
    /// The picture. `kind` is the diagram's keyword as written in the source (`graph`, `stateDiagram-v2`, …); `title`
    /// is the source's `title` / `accTitle` (or front matter `title:`) where it has one.
    case svg(String, kind: String, title: String?)
    /// A diagram type Mermaid knows and Downwrite does not draw; `kind` is the keyword as written.
    case unsupported(kind: String)
    /// One line, at most 160 characters.
    case syntaxError(String)
}

/// The one entry point of the module (spec R1, R4, R8; plan D10).
public enum NativeMermaid {
    /// The stack a thread that calls `render` needs (plan D11): layout is recursive to the depth of the longest chain,
    /// and the bound's 500-node chain needs more than a Swift concurrency thread's 512 KB in a debug build. Call
    /// `render` on a `Thread` with at least this `stackSize`.
    public static let renderThreadStackSize = 8 << 20

    /// R8: longer sources are not parsed.
    public static let maxSourceLength = 50_000
    /// R8, after parsing and before layout. Graphs: flowchart, state, class and ER.
    static let maxGraphNodes = 500
    static let maxGraphEdges = 1_000
    static let maxSequenceActors = 100
    static let maxSequenceMessages = 1_000
    static let maxChartPoints = 5_000
    // Pie slices, gantt tasks, mindmap nodes and timeline events: `Pie.maxSlices` and its siblings in each type's file.
    static let tooLarge = "Diagram is too large to draw"
    static let maxMessageLength = 160

    /// The first keyword after front matter, `%%` comments and `%%{…}%%` directives, as written; nil for an empty block.
    public static func kind(of source: String) -> String? {
        guard case .body(let body) = Preamble.read(source) else { return nil }
        return body.keyword
    }

    /// Parses, lays out and writes one diagram. Pure and synchronous: the result depends only on the arguments. Never
    /// throws or traps for any input (R9's mutation test feeds it 2,000 broken sources).
    public static func render(_ source: String, theme: DiagramTheme) -> DiagramResult {
        if source.utf16.count > maxSourceLength { return .syntaxError(tooLarge) }
        let body: Preamble.Body
        switch Preamble.read(source) {
        case .empty: return .syntaxError("The diagram is empty")
        case .unclosedFrontMatter: return .syntaxError("The front matter (---) is not closed")
        case .body(let b): body = b
        }
        let key = body.keyword.lowercased()
        guard let entry = types[key] else {
            return .syntaxError(oneLine("Unknown diagram type \"\(body.keyword)\""))
        }
        guard let draw = entry else { return .unsupported(kind: body.keyword) }
        do {
            let svg = try draw(body, theme)
            return .svg(svg, kind: body.keyword, title: body.title)
        } catch Limit.exceeded {
            return .syntaxError(tooLarge)
        } catch {
            let text = (error as? LocalizedError)?.errorDescription ?? String(describing: error)
            return .syntaxError(oneLine(text))
        }
    }

    // MARK: - Types

    typealias Draw = (_ body: Preamble.Body, _ theme: DiagramTheme) throws -> String

    /// Every first keyword Mermaid 11 knows, lower-cased. A drawer draws it; `nil` means *unsupported type* (R4). Pie,
    /// gantt, mindmap and timeline are drawn by steps 7 to 10 of the plan: each becomes one line here.
    static let types: [String: Draw?] = [
        "flowchart": vendored(), "graph": vendored(), "flowchart-elk": vendored(header: "flowchart"),
        "statediagram": vendored(), "statediagram-v2": vendored(),
        "sequencediagram": vendored(),
        "classdiagram": vendored(), "classdiagram-v2": vendored(header: "classDiagram"),
        "erdiagram": vendored(),
        "xychart-beta": vendored(), "xychart": vendored(),
        "pie": Pie.render, "gantt": Gantt.render, "mindmap": MindmapDiagram.render, "timeline": TimelineDiagram.render,
        "journey": nil, "gitgraph": nil, "quadrantchart": nil, "sankey-beta": nil, "sankey": nil,
        "requirementdiagram": nil, "requirement": nil,
        "c4context": nil, "c4container": nil, "c4component": nil, "c4dynamic": nil, "c4deployment": nil,
        "block-beta": nil, "block": nil, "packet-beta": nil, "packet": nil, "kanban": nil,
        "architecture-beta": nil, "architecture": nil, "zenuml": nil, "radar-beta": nil, "treemap-beta": nil,
        "treemap": nil, "info": nil,
    ]

    enum Limit: Error { case exceeded }

    /// The vendored beautiful-mermaid pipeline, with R8's model bounds between parsing and layout. `header` replaces
    /// the keyword for the parser where Mermaid has an alias the parser does not read (`flowchart-elk`,
    /// `classDiagram-v2`).
    static func vendored(header: String? = nil) -> Draw {
        { body, theme in
            var text = body.text
            if let header, let range = text.range(of: body.keyword) { text.replaceSubrange(range, with: header) }
            return try renderMermaidSVG(text, theme: theme) { size in
                switch size.family {
                case .graph: if size.nodes > maxGraphNodes || size.edges > maxGraphEdges { throw Limit.exceeded }
                case .sequence: if size.nodes > maxSequenceActors || size.edges > maxSequenceMessages { throw Limit.exceeded }
                case .xychart: if size.nodes > maxChartPoints { throw Limit.exceeded }
                }
            }
        }
    }

    /// The first line of `text`, at most `maxMessageLength` characters (an ellipsis marks a cut).
    static func oneLine(_ text: String) -> String {
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init)?
            .trimmingCharacters(in: .whitespaces) ?? ""
        let line = first.isEmpty ? "The diagram could not be read" : first
        return line.count <= maxMessageLength ? line : String(line.prefix(maxMessageLength - 1)) + "…"
    }
}

/// Front matter, comments and directives before the keyword (spec R4).
enum Preamble {
    struct Body: Sendable {
        /// The source from the keyword's line on, with `\r\n` as `\n`.
        var text: String
        /// The first token of the keyword's line, as written.
        var keyword: String
        /// `title` / `accTitle` (or the front matter's `title:`).
        var title: String?
        /// For each line of `text`, its 1-based number in the block as written (front matter, comments and removed
        /// accessibility lines counted), so an error can name the line the reader sees.
        var lineNumbers: [Int] = []
    }

    enum Outcome { case empty, unclosedFrontMatter, body(Body) }

    static func read(_ source: String) -> Outcome {
        var text = source.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        if text.hasPrefix("\u{FEFF}") { text.removeFirst() }
        let lines = text.components(separatedBy: "\n")
        var i = 0
        var frontTitle: String?
        // Front matter: `---` as the first non-blank line, up to the next `---`.
        while i < lines.count, lines[i].trimmingCharacters(in: .whitespaces).isEmpty { i += 1 }
        if i < lines.count, lines[i].trimmingCharacters(in: .whitespaces) == "---" {
            var j = i + 1
            while j < lines.count, lines[j].trimmingCharacters(in: .whitespaces) != "---" {
                let line = lines[j].trimmingCharacters(in: .whitespaces)
                if line.hasPrefix("title:") { frontTitle = unquote(String(line.dropFirst(6))) }
                j += 1
            }
            if j >= lines.count { return .unclosedFrontMatter }
            i = j + 1
        }
        // Blank lines, `%%` comments and `%%{…}%%` directives (which may span lines).
        while i < lines.count {
            let line = lines[i].trimmingCharacters(in: .whitespaces)
            if line.isEmpty { i += 1; continue }
            if line.hasPrefix("%%{") {
                var j = i
                while j < lines.count, !lines[j].contains("}%%") { j += 1 }
                i = min(j, lines.count - 1) + 1
                continue
            }
            if line.hasPrefix("%%") { i += 1; continue }
            break
        }
        guard i < lines.count else { return .empty }
        let first = lines[i].trimmingCharacters(in: .whitespaces)
        let keyword = String(first.prefix { !$0.isWhitespace && $0 != ";" })
        guard !keyword.isEmpty else { return .empty }
        // `accTitle:` / `accDescr:` lines and `accDescr { … }` blocks are accessibility text, not diagram statements;
        // the vendored parsers do not know them (a flowchart would read `accTitle` as a node), so they are taken out.
        var kept: [String] = [lines[i]]
        var numbers: [Int] = [i + 1]
        var accTitle: String?
        var inDescription = false
        for (offset, raw) in lines[(i + 1)...].enumerated() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if inDescription {
                if line.contains("}") { inDescription = false }
                continue
            }
            if line.hasPrefix("accTitle") && line.dropFirst(8).trimmingCharacters(in: .whitespaces).hasPrefix(":") {
                if accTitle == nil { accTitle = unquote(String(line.drop(while: { $0 != ":" }).dropFirst())) }
                continue
            }
            if line.hasPrefix("accDescr") {
                let rest = line.dropFirst(8).trimmingCharacters(in: .whitespaces)
                if rest.hasPrefix(":") { continue }
                if rest.hasPrefix("{") { inDescription = !rest.contains("}"); continue }
            }
            kept.append(raw)
            numbers.append(i + 2 + offset)
        }
        let title = titled.contains(keyword.lowercased()) ? Self.title(in: kept) : nil
        return .body(Body(text: kept.joined(separator: "\n"), keyword: keyword,
                          title: [title, accTitle, frontTitle].compactMap { $0 }.first { !$0.isEmpty },
                          lineNumbers: numbers))
    }

    /// The types whose body may have a `title …` line.
    static let titled: Set<String> = ["sequencediagram", "xychart-beta", "xychart", "pie", "gantt", "timeline", "journey",
                                      "quadrantchart", "radar-beta", "kanban"]

    /// The first `title …` line after the keyword line; for xychart the title is quoted (`title "Sales"`). A pie chart
    /// may also have it on the keyword line (`pie showData title Pets`).
    static func title(in lines: [String]) -> String? {
        if let first = lines.first, let t = Pie.keywordLineTitle(first) { return t }
        for raw in lines.dropFirst() {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("title ") || line.hasPrefix("title\t") {
                let t = unquote(String(line.dropFirst(6)))
                if !t.isEmpty { return t }
            }
        }
        return nil
    }

    static func unquote(_ s: String) -> String {
        let t = s.trimmingCharacters(in: .whitespaces)
        if t.count >= 2, let f = t.first, let l = t.last, (f == "\"" && l == "\"") || (f == "'" && l == "'") {
            return String(t.dropFirst().dropLast())
        }
        return t
    }
}

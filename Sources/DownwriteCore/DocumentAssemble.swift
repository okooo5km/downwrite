import Foundation

extension DocumentHTML.OmissionReason {
    /// The words the left-out-images sheet uses (R16).
    public var explanation: String {
        switch self {
        case .notFound: return "file not found"
        case .tooLarge: return "larger than 8 MB"
        case .notAnImage: return "not an image"
        case .insecure: return "http images are not allowed"
        case .sizeLimit: return "output size limit"
        case .unsavedDocument: return "document not saved yet"
        }
    }
}

extension DocumentHTML {
    /// What the renderer made of one Mermaid diagram.
    public enum DiagramOutcome: Sendable, Equatable {
        case svg(String)
        /// `reason` is one line, ready to show (for example the renderer's syntax error, `timed out`, `renderer not responding`).
        case failed(reason: String)
        /// A diagram type Downwrite does not draw; `kind` is the keyword as written (`journey`).
        case unsupported(kind: String)
    }

    /// A font file the page embeds for the diagrams (the app passes the bundled Inter faces; Core never reads font files).
    public struct FontFace: Sendable, Equatable {
        public var family: String
        public var weight: Int
        /// `font/woff2`, `font/woff`, `font/ttf` or `font/otf`.
        public var mime: String
        public var data: Data
        public init(family: String, weight: Int, mime: String, data: Data) {
            self.family = family
            self.weight = weight
            self.mime = mime
            self.data = data
        }
    }

    // MARK: Step 2

    /// The complete page, and the images it had to leave out (in document order, each source once). Pure.
    ///
    /// `images` has an outcome for every source `prepare` listed; one that is missing is treated like a file that is not there. `diagrams`
    /// has one outcome per Mermaid fence, in order; a missing one is shown as a note. `math` has one outcome per slot in `p.math`, in
    /// order; a missing one is shown as typed, like a formula that could not be typeset (R26). The sanitiser has already run over the
    /// body, so the diagrams (with their own `<style>`) and the formulas are put in afterwards. `fonts` are written as one block of
    /// `@font-face` rules when at least one diagram is drawn, and not otherwise (formulas are outlines and need no font).
    public static func assemble(_ p: Prepared, images: [String: ImageOutcome], diagrams: [DiagramOutcome],
                                math: [MathOutcome] = [], fonts: [FontFace] = []) -> (html: String, omissions: [Omission]) {
        func outcome(_ source: String) -> ImageOutcome {
            if let known = images[source] { return known }
            switch LinkPolicy.imageSourceKind(source) {
            case .data, .https: return .keep
            default: return .leftOut(.notFound)
            }
        }
        var omissions: [Omission] = []
        for source in p.imageSources {
            if case .leftOut(let reason) = outcome(source) { omissions.append(Omission(source: source, reason: reason)) }
        }

        let withImages = HTMLSanitizer.rewriteImages(in: p.body) { source, alt in
            switch outcome(source) {
            case .embedded(let uri):
                return .source(DocumentRenderer.escapeAttribute(uri))
            case .keep:
                return .keep
            case .leftOut:
                let shown = (alt ?? "").isEmpty ? fileName(of: source) : alt!
                return .replace("<span class=\"dw-missing\">" + DocumentRenderer.escapeText(shown) + "</span>")
            }
        }

        let body = p.diagrams.isEmpty && p.math.isEmpty ? withImages
            : fillSlots(in: withImages, sources: p.diagrams, outcomes: diagrams, math: p.math, mathOutcomes: math)
        let csp = "<meta http-equiv=\"Content-Security-Policy\" content=\"\(HTMLSupport.contentSecurityPolicy(allowingEmbeddedFonts: true))\">"
        let drawsADiagram = diagrams.prefix(p.diagrams.count).contains { if case .svg(let svg) = $0 { return isSafe(svg) } else { return false } }
        // After the page's own style, not straight after the policy: the faces are large, and `<meta charset>` belongs in the first 1,024 bytes.
        let fontBlock = drawsADiagram && !fonts.isEmpty ? "\n<style>" + fontFaceRules(fonts) + "</style>" : ""
        let html = """
        <!doctype html>
        <html>
        <head>
        \(csp)
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta name="color-scheme" content="light">
        <title>\(DocumentRenderer.escapeText(p.title))</title>
        <style>\(PrintStyle.css(for: p.target))</style>\(fontBlock)
        </head>
        <body>
        <main>

        """ + body + "</main>\n</body>\n</html>\n"
        return (html, omissions)
    }

    /// `@font-face` rules for `fonts`, in a fixed order (family, then weight), so the same fonts give the same bytes.
    static func fontFaceRules(_ fonts: [FontFace]) -> String {
        let sorted = fonts.sorted { ($0.family, $0.weight) < ($1.family, $1.weight) }
        return sorted.map { face in
            let family = face.family.filter { $0.isLetter || $0.isNumber || $0 == " " || $0 == "-" || $0 == "_" }
            let mime = face.mime.filter { $0.isLetter || $0.isNumber || $0 == "/" || $0 == "-" || $0 == "+" || $0 == "." }
            let format: String
            switch mime {
            case "font/woff2": format = " format(\"woff2\")"
            case "font/woff": format = " format(\"woff\")"
            case "font/ttf": format = " format(\"truetype\")"
            case "font/otf": format = " format(\"opentype\")"
            default: format = ""
            }
            return "@font-face{font-family:\"\(family)\";font-weight:\(face.weight);font-style:normal;font-display:block;"
                + "src:url(data:\(mime);base64,\(face.data.base64EncodedString()))\(format)}"
        }.joined(separator: "\n")
    }

    /// The name to show for an image that is not there and has no alt text: the last part of its path.
    private static func fileName(of source: String) -> String {
        let path = source.prefix { $0 != "?" && $0 != "#" }
        let last = path.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? ""
        let decoded = last.removingPercentEncoding ?? last
        return decoded.isEmpty ? "image" : decoded
    }

    // MARK: Diagrams

    private static let unsafeSVG = try! NSRegularExpression(pattern: "<script|[\\s\"'/]on[a-z]+\\s*=|javascript:", options: [.caseInsensitive])

    /// Whether a diagram's SVG may go into the page (a refused one is shown as a note, and needs no font).
    private static func isSafe(_ svg: String) -> Bool {
        unsafeSVG.firstMatch(in: svg, range: NSRange(location: 0, length: svg.utf16.count)) == nil
    }

    /// Puts each diagram and each formula where its slot is, in one pass. A formula's slot holds its text as typed up to the
    /// `U+E000 / U+E001` that closes it, which the formula replaces.
    private static func fillSlots(in body: String, sources: [String], outcomes: [DiagramOutcome], math: [MathSlot],
                                  mathOutcomes: [MathOutcome]) -> String {
        var out = ""
        out.reserveCapacity(body.utf8.count)
        var parts = body.components(separatedBy: "\u{E000}")
        out += parts.removeFirst()
        var inFormula = false
        for part in parts {
            // Read by scalars: a combining mark after U+E001 would join it in one `Character`.
            let scalars = part.unicodeScalars
            if inFormula, scalars.first == "/", scalars.dropFirst().first == "\u{E001}" {
                inFormula = false
                out += String(scalars.dropFirst(2))
                continue
            }
            if scalars.first == "M", let end = scalars.firstIndex(of: "\u{E001}"), let n = Int(String(scalars[scalars.index(after: scalars.startIndex)..<end])),
               n >= 1, n <= math.count {
                out += MathExport.html(for: math[n - 1], outcome: n <= mathOutcomes.count ? mathOutcomes[n - 1] : nil)
                inFormula = true
                continue
            }
            // `part` is `D<n>` + U+E001 + the text that follows the slot.
            guard part.hasPrefix("D"), let end = part.firstIndex(of: "\u{E001}"), let n = Int(part[part.index(after: part.startIndex)..<end]),
                  n >= 1, n <= sources.count else {
                out += part
                continue
            }
            out += diagramHTML(number: n, source: sources[n - 1], outcome: n <= outcomes.count ? outcomes[n - 1] : .failed(reason: "not rendered"))
            out += part[part.index(after: end)...]
        }
        return out
    }

    private static func diagramHTML(number n: Int, source: String, outcome: DiagramOutcome) -> String {
        var reason: String
        switch outcome {
        case .svg(let svg):
            let trimmed = svg.trimmingCharacters(in: .whitespacesAndNewlines)
            if isSafe(trimmed) {
                return "<div class=\"dw-diagram\">" + rewriteSVGIDs(trimmed, prefix: "dw-d\(n)-") + "</div>"
            }
            reason = "the diagram output was not safe to include"
        case .failed(let why):
            reason = why
        case .unsupported(let kind):
            return "<p class=\"dw-note\">" + DocumentRenderer.escapeText(MermaidSupport.unsupportedNote(kind: kind)) + "</p>\n<pre><code>"
                + DocumentRenderer.escapeText(source) + "</code></pre>"
        }
        if reason.isEmpty { reason = "unknown error" }
        return "<p class=\"dw-note\">Diagram could not be rendered: " + DocumentRenderer.escapeText(reason) + "</p>\n<pre><code>"
            + DocumentRenderer.escapeText(source) + "</code></pre>"
    }

    /// Renames every `id` in an SVG to `<prefix>1`, `<prefix>2` … by order of first appearance, and follows each name through CSS selectors
    /// (`#id`), `url(#id)`, `href="#id"` and `aria-labelledby`. The new names do not depend on the old ones, so two runs of a renderer that
    /// picks random ids give the same text, and two diagrams never share an id.
    static func rewriteSVGIDs(_ svg: String, prefix: String) -> String {
        let ns = NSString(string: svg)
        let whole = NSRange(location: 0, length: ns.length)
        let idAttribute = try! NSRegularExpression(pattern: "(?<![\\w:-])id\\s*=\\s*(?:\"([^\"]*)\"|'([^']*)')")
        var order: [String] = []
        var seen = Set<String>()
        for m in idAttribute.matches(in: svg, range: whole) {
            let g = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
            let id = ns.substring(with: g)
            if !id.isEmpty, seen.insert(id).inserted { order.append(id) }
        }
        guard !order.isEmpty else { return svg }
        var renamed: [String: String] = [:]
        for (i, id) in order.enumerated() { renamed[id] = prefix + String(i + 1) }

        let names = order.sorted { $0.count > $1.count }.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "|")
        let reference = try! NSRegularExpression(pattern:
            "(?<!&)#(\(names))(?![\\w:-])|(?<![\\w:-])(?:id|aria-labelledby|aria-describedby)\\s*=\\s*[\"'](\(names))(?=[\"'])")
        var out = ""
        var at = 0
        for m in reference.matches(in: svg, range: whole) {
            let g = m.range(at: 1).location != NSNotFound ? m.range(at: 1) : m.range(at: 2)
            out += ns.substring(with: NSRange(location: at, length: g.location - at))
            out += renamed[ns.substring(with: g)] ?? ns.substring(with: g)
            at = NSMaxRange(g)
        }
        return out + ns.substring(from: at)
    }

    // MARK: The summary sheet (R16)

    /// One line for each of the first `limit` left-out images, then `and N more`.
    public static func summaryLines(of omissions: [Omission], limit: Int = 10) -> [String] {
        func shown(_ source: String) -> String { source.count > 80 ? String(source.prefix(77)) + "…" : source }
        var lines = omissions.prefix(limit).map { "\(shown($0.source)) (\($0.reason.explanation))" }
        if omissions.count > limit { lines.append("and \(omissions.count - limit) more") }
        return lines
    }
}

extension OutputNaming {
    /// R24: the display name without its Markdown extension, plus the extension of the file being written (`pdf`, `html`).
    public static func defaultFileName(forDisplayName displayName: String, extension ext: String) -> String {
        baseName(of: displayName) + "." + ext
    }
}

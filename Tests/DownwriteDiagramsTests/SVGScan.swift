import Foundation
@testable import DownwriteDiagrams

/// The diagram fixtures in `Tests/Fixtures/diagrams`, one `.mmd` file each.
enum DiagramFixtures {
    struct Fixture { var name: String; var source: String }

    static var folder: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/diagrams", isDirectory: true)
    }

    static var goldenFolder: URL { folder.appendingPathComponent("golden", isDirectory: true) }

    static func all() throws -> [Fixture] {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".mmd") }.sorted()
        return try names.map {
            Fixture(name: String($0.dropLast(4)), source: try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8))
        }
    }

    static func named(_ name: String) throws -> Fixture {
        guard let f = try all().first(where: { $0.name == name }) else {
            throw NSError(domain: "DiagramFixtures", code: 1, userInfo: [NSLocalizedDescriptionKey: "no fixture \(name)"])
        }
        return f
    }

    /// The SVG of a source through the module's entry point; anything but a picture throws.
    static func svg(_ source: String, _ theme: DiagramTheme = .zincLight) throws -> String {
        switch NativeMermaid.render(source, theme: theme) {
        case .svg(let svg, _, _): return svg
        case let other:
            throw NSError(domain: "DiagramFixtures", code: 2, userInfo: [NSLocalizedDescriptionKey: "not a picture: \(other)"])
        }
    }
}

/// Everything spec R5 and plan D5 say about the SVG, checked on the text (no XML parser, so this runs on Linux too and
/// sees exactly the bytes a reader would). `problems` is empty for a good SVG.
enum SVGScan {
    /// `DocumentAssemble.unsafeSVG`, copied verbatim (`Sources/DownwriteCore/DocumentAssemble.swift`).
    static let unsafeSVG = try! NSRegularExpression(pattern: "<script|[\\s\"'/]on[a-z]+\\s*=|javascript:", options: [.caseInsensitive])

    /// D5's element subset.
    static let elements: Set<String> = ["svg", "defs", "marker", "g", "rect", "circle", "ellipse", "line", "polyline",
                                        "polygon", "path", "text", "tspan"]
    /// D5's attribute subset: presentation attributes, marker geometry and the shapes' own geometry. `text-decoration`
    /// (static class members are underlined) is added to the plan's list in step 4.
    static let attributes: Set<String> = [
        "xmlns", "viewBox", "width", "height", "id",
        "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry", "points", "d", "dy",
        "fill", "stroke", "stroke-width", "stroke-dasharray", "stroke-linejoin", "stroke-linecap", "opacity",
        "font-size", "font-weight", "font-style", "font-family", "text-anchor", "text-decoration", "transform",
        "marker-start", "marker-end", "markerWidth", "markerHeight", "refX", "refY", "orient",
    ]
    /// The only colour values the writers may emit: six lower-case hex digits, or `none`.
    static let colour = try! NSRegularExpression(pattern: "^(#[0-9a-f]{6}|none)$")
    /// What `SVGWriter.number` writes.
    static let number = "-?(?:0|[1-9][0-9]*)(?:\\.[0-9]?[1-9])?"

    static let forbidden = ["<style", "var(", "color-mix(", "@import", "class=", "data-", "<script", "<foreignobject",
                            "<title", "href", "<image", "<a ", "<use", "<iframe", "@font-face", "expression(", "javascript:",
                            "rgba(", "transparent"]

    struct Tag { var name: String; var attributes: [(String, String)]; var closing: Bool; var selfClosing: Bool }

    /// Tags in order, and the text between them.
    static func tokens(_ svg: String) -> (tags: [Tag], texts: [String], malformed: [String]) {
        var tags: [Tag] = [], texts: [String] = [], malformed: [String] = []
        let chars = Array(svg.unicodeScalars)
        var i = 0
        var text = ""
        let attrRegex = try! NSRegularExpression(pattern: "\\s+([A-Za-z_:][-A-Za-z0-9_:.]*)=\"([^\"<>]*)\"")
        while i < chars.count {
            if chars[i] == "<" {
                if !text.isEmpty { texts.append(text); text = "" }
                guard let end = chars[i...].firstIndex(of: ">") else { malformed.append("unclosed tag at \(i)"); break }
                var body = String(String.UnicodeScalarView(chars[(i + 1)..<end]))
                i = end + 1
                let closing = body.hasPrefix("/")
                if closing { body.removeFirst() }
                let selfClosing = body.hasSuffix("/")
                if selfClosing { body.removeLast() }
                let name = String(body.prefix { !$0.isWhitespace })
                let rest = String(body.dropFirst(name.count))
                var attrs: [(String, String)] = []
                let ns = NSString(string: rest)
                var covered = 0
                for m in attrRegex.matches(in: rest, range: NSRange(location: 0, length: ns.length)) {
                    if m.range.location != covered { malformed.append("junk in <\(name)>: \(ns.substring(with: NSRange(location: covered, length: m.range.location - covered)))") }
                    attrs.append((ns.substring(with: m.range(at: 1)), ns.substring(with: m.range(at: 2))))
                    covered = m.range.location + m.range.length
                }
                let tail = ns.substring(from: covered).trimmingCharacters(in: .whitespaces)
                if !tail.isEmpty { malformed.append("junk in <\(name)>: \(tail)") }
                tags.append(Tag(name: name, attributes: attrs, closing: closing, selfClosing: selfClosing))
            } else {
                text.unicodeScalars.append(chars[i])
                i += 1
            }
        }
        if !text.isEmpty { texts.append(text) }
        return (tags, texts, malformed)
    }

    static func matches(_ pattern: String, _ value: String) -> Bool {
        value.range(of: "^(?:\(pattern))$", options: .regularExpression) != nil
    }

    static func problems(_ svg: String) -> [String] {
        var out: [String] = []
        let (tags, texts, malformed) = tokens(svg)
        out += malformed
        // The markup alone (every tag, no character data): labels may say "HTTPS" or "data-flow"; tags may not.
        let markup = markupText(svg).lowercased()
        for word in forbidden where markup.contains(word) { out.append("contains \(word)") }
        let xmlns = "xmlns=\"http://www.w3.org/2000/svg\""
        if markup.replacingOccurrences(of: xmlns, with: "").contains("http") { out.append("contains http beyond the namespace") }
        if svg.components(separatedBy: xmlns).count != 2 { out.append("the namespace is not declared exactly once") }
        // The export's own check runs on the whole string, text included.
        if unsafeSVG.firstMatch(in: svg, range: NSRange(location: 0, length: svg.utf16.count)) != nil {
            out.append("DocumentAssemble.unsafeSVG matches")
        }
        if svg.range(of: "(?i)[\\s\"'/]on[a-z]+\\s*=", options: .regularExpression) != nil { out.append("an event-handler-like attribute") }

        guard let root = tags.first, root.name == "svg", !root.closing else { return out + ["the first element is not <svg>"] }
        let rootAttrs = Dictionary(root.attributes, uniquingKeysWith: { a, _ in a })
        if let vb = rootAttrs["viewBox"], let w = rootAttrs["width"], let h = rootAttrs["height"] {
            if vb != "0 0 \(w) \(h)" { out.append("viewBox \(vb) does not match \(w)×\(h)") }
        } else {
            out.append("the root has no viewBox/width/height")
        }

        var ids = Set<String>()
        for tag in tags { for (k, v) in tag.attributes where k == "id" { if !ids.insert(v).inserted { out.append("duplicate id \(v)") } } }

        var stack: [String] = []
        for tag in tags {
            if !elements.contains(tag.name) { out.append("element <\(tag.name)>") }
            if tag.closing {
                if stack.last == tag.name { stack.removeLast() } else { out.append("</\(tag.name)> closes \(stack.last ?? "nothing")") }
                continue
            }
            if !tag.selfClosing { stack.append(tag.name) }
            if tag.name == "text", !tag.attributes.contains(where: { $0.0 == "font-family" }) { out.append("<text> without font-family") }
            for (k, v) in tag.attributes {
                if !attributes.contains(k) { out.append("attribute \(k) on <\(tag.name)>") }
                out += valueProblems(k, v, tag: tag.name, ids: ids)
            }
        }
        if !stack.isEmpty { out.append("unclosed \(stack)") }
        for t in texts {
            let stripped = t.replacingOccurrences(of: "&(?:amp|lt|gt|quot|#39|#61|#58|#35);", with: "", options: .regularExpression)
            if stripped.contains("&") { out.append("unescaped & in text: \(t.prefix(40))") }
            if stripped.contains("=") || stripped.contains(":") { out.append("raw = or : in text: \(t.prefix(40))") }
        }
        return out
    }

    static func valueProblems(_ k: String, _ v: String, tag: String, ids: Set<String>) -> [String] {
        let n = number
        switch k {
        case "fill", "stroke":
            return colour.firstMatch(in: v, range: NSRange(location: 0, length: v.utf16.count)) == nil ? ["colour \(k)=\"\(v)\" on <\(tag)>"] : []
        case "marker-start", "marker-end":
            guard v.hasPrefix("url(#"), v.hasSuffix(")") else { return ["\(k)=\"\(v)\""] }
            let id = String(v.dropFirst(5).dropLast())
            return ids.contains(id) ? [] : ["\(k) refers to a missing id \(id)"]
        case "x", "y", "x1", "y1", "x2", "y2", "cx", "cy", "r", "rx", "ry", "width", "height", "font-size", "stroke-width",
             "opacity", "refX", "refY", "markerWidth", "markerHeight":
            return matches(n, v) ? [] : ["number \(k)=\"\(v)\""]
        case "dy":
            return matches("\(n)(?:em)?", v) ? [] : ["number dy=\"\(v)\""]
        case "viewBox":
            return matches("0 0 \(n) \(n)", v) ? [] : ["viewBox=\"\(v)\""]
        case "points":
            return matches("\(n)[ ,]\(n)(?:,? \(n)[ ,]\(n))*", v) ? [] : ["points=\"\(v.prefix(60))\""]
        case "d":
            // The sequence actor icon's paths are upstream's constants with up to five decimals; written values use `n`.
            let p = "-?[0-9]+(?:\\.[0-9]+)?"
            return matches("M ?\(p)[ ,]\(p)(?: ?(?:[MLQC] ?\(p)[ ,]\(p)(?: \(p)[ ,]\(p)){0,2}|Z))*", v) ? [] : ["path d=\"\(v.prefix(80))\""]
        case "stroke-dasharray":
            return matches("\(n)(?: \(n))*", v) ? [] : ["stroke-dasharray=\"\(v)\""]
        case "transform":
            let fn = "(?:translate\\(\(n),\(n)\\)|scale\\(\(n)\\)|rotate\\(\(n)(?:,\(n),\(n))?\\))"
            return matches("\(fn)(?: \(fn))*", v) ? [] : ["transform=\"\(v)\""]
        case "font-family":
            return v == SVGWriter.sansFamily || v == SVGWriter.monoFamily ? [] : ["font-family=\"\(v)\""]
        case "font-weight": return matches("[1-9]00|bold|normal", v) ? [] : ["font-weight=\"\(v)\""]
        case "font-style": return matches("italic|normal", v) ? [] : ["font-style=\"\(v)\""]
        case "text-anchor": return matches("start|middle|end", v) ? [] : ["text-anchor=\"\(v)\""]
        case "text-decoration": return matches("underline|line-through", v) ? [] : ["text-decoration=\"\(v)\""]
        case "stroke-linejoin", "stroke-linecap": return matches("round|butt|square|miter|bevel", v) ? [] : ["\(k)=\"\(v)\""]
        case "orient": return matches("auto|auto-start-reverse", v) ? [] : ["orient=\"\(v)\""]
        case "id": return matches("[A-Za-z][-A-Za-z0-9_]*", v) ? [] : ["id=\"\(v)\""]
        case "xmlns": return v == "http://www.w3.org/2000/svg" ? [] : ["xmlns=\"\(v)\""]
        default: return []
        }
    }

    /// Every tag of the SVG, without the character data between them.
    static func markupText(_ svg: String) -> String {
        var out = "", inTag = false
        for ch in svg.unicodeScalars {
            if ch == "<" { inTag = true }
            if inTag { out.unicodeScalars.append(ch) }
            if ch == ">" { inTag = false; out += " " }
        }
        return out
    }

    /// The text content of the SVG with the writer's references decoded, one string per run of character data.
    static func decodedTexts(_ svg: String) -> [String] {
        tokens(svg).texts.map {
            $0.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&#39;", with: "'")
                .replacingOccurrences(of: "&#61;", with: "=").replacingOccurrences(of: "&#58;", with: ":")
                .replacingOccurrences(of: "&#35;", with: "#").replacingOccurrences(of: "&amp;", with: "&")
        }.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }

    /// Every colour value in the SVG.
    static func colours(_ svg: String) -> Set<String> {
        var out = Set<String>()
        for tag in tokens(svg).tags { for (k, v) in tag.attributes where k == "fill" || k == "stroke" { if v != "none" { out.insert(v) } } }
        return out
    }
}

import XCTest
@testable import DownwriteDiagrams
import DownwriteCore

/// The display-list reader (plan D5): every fixture's SVG reads into draw operations that account for every element,
/// every text and every arrowhead, and anything outside the writers' subset reads as nil.
final class DiagramSVGTests: XCTestCase {
    static let shapeNames: Set<String> = ["rect", "circle", "ellipse", "line", "polyline", "polygon", "path"]

    static func themes() -> [(String, DiagramTheme)] {
        ThemeCatalog.builtIn.filter { $0.id.hasPrefix("downwrite-") }.map { ($0.id, $0.palette.diagramTheme()) }
    }

    func testEveryFixtureReadsInLightAndDarkAndAccountsForEveryElement() throws {
        let themes = Self.themes()
        XCTAssertEqual(themes.count, 2)
        var fixtures = 0
        for fixture in try DiagramFixtures.all() {
            for (id, theme) in themes {
                let svg = try DiagramFixtures.svg(fixture.source, theme)
                let what = "\(fixture.name) (\(id))"
                guard let drawing = DiagramSVG.parse(svg) else { XCTFail("\(what) does not read"); continue }
                let expected = Self.census(svg)
                let shapes = drawing.ops.compactMap { op -> DiagramShape? in if case .shape(let s) = op { return s }; return nil }
                let texts = drawing.ops.compactMap { op -> DiagramText? in if case .text(let t) = op { return t }; return nil }
                XCTAssertEqual(shapes.filter { !$0.isMarker }.count, expected.shapes, "\(what): shape operations")
                XCTAssertEqual(shapes.filter(\.isMarker).count, expected.markerShapes, "\(what): marker operations")
                XCTAssertEqual(texts.count, expected.chunks, "\(what): text chunks")
                XCTAssertEqual(texts.map(\.string).joined(separator: "|"), expected.strings.joined(separator: "|"), "\(what): text")
                if svg.contains("marker-end=") || svg.contains("marker-start=") {
                    XCTAssertGreaterThan(expected.markerShapes, 0, what)
                }
                let size = MermaidSupport.intrinsicSize(ofSVG: svg)
                XCTAssertEqual(drawing.size.width, size?.width ?? -1, accuracy: 0.001, what)
                XCTAssertEqual(drawing.size.height, size?.height ?? -1, accuracy: 0.001, what)
            }
            fixtures += 1
        }
        XCTAssertGreaterThan(fixtures, 70)
    }

    /// What the SVG text says the drawing must hold, counted independently of the reader: shape elements outside markers,
    /// the shapes each marker reference draws, the text chunks (a `<tspan x=…>` starts one) and each chunk's string with
    /// SVG's default white-space handling.
    static func census(_ svg: String) -> (shapes: Int, markerShapes: Int, chunks: Int, strings: [String]) {
        var markerChildren: [String: Int] = [:]
        var shapes = 0
        var references: [String] = []
        var currentMarker: String?
        for tag in SVGScan.tokens(svg).tags {
            let attrs = Dictionary(tag.attributes, uniquingKeysWith: { a, _ in a })
            if tag.name == "marker" {
                if tag.closing { currentMarker = nil } else { currentMarker = attrs["id"]; markerChildren[attrs["id"] ?? ""] = 0 }
                continue
            }
            guard !tag.closing, shapeNames.contains(tag.name) else { continue }
            if let m = currentMarker { markerChildren[m, default: 0] += 1; continue }
            shapes += 1
            for key in ["marker-start", "marker-end"] { if let v = attrs[key] { references.append(String(v.dropFirst(5).dropLast())) } }
        }
        let markerShapes = references.reduce(0) { $0 + (markerChildren[$1] ?? 0) }

        var chunks = 0
        var strings: [String] = []
        let text = try! NSRegularExpression(pattern: "<text[^>]*>(.*?)</text>", options: [.dotMatchesLineSeparators])
        let ns = NSString(string: svg)
        for m in text.matches(in: svg, range: NSRange(location: 0, length: ns.length)) {
            let inner = ns.substring(with: m.range(at: 1))
            // Pieces of the element, each starting a new chunk when it is a `<tspan x=…>`.
            var pieces: [(startsChunk: Bool, text: String)] = []
            let parts = try! NSRegularExpression(pattern: "<tspan([^>]*)>([^<]*)</tspan>|([^<]+)")
            let ins = NSString(string: inner)
            for p in parts.matches(in: inner, range: NSRange(location: 0, length: ins.length)) {
                if p.range(at: 3).location != NSNotFound {
                    pieces.append((false, ins.substring(with: p.range(at: 3))))
                } else {
                    let attrs = ins.substring(with: p.range(at: 1))
                    pieces.append((attrs.range(of: " x=\"") != nil, ins.substring(with: p.range(at: 2))))
                }
            }
            var element: [String] = []
            var current = ""
            var lastWasSpace = true
            for piece in pieces {
                if piece.startsChunk, !current.isEmpty { element.append(current); current = "" }
                for scalar in decode(piece.text).unicodeScalars {
                    switch scalar {
                    case "\n", "\r": continue
                    case " ", "\t": if !lastWasSpace { current.append(" "); lastWasSpace = true }
                    default: current.unicodeScalars.append(scalar); lastWasSpace = false
                    }
                }
            }
            if !current.isEmpty { element.append(current) }
            while let last = element.last {
                var l = last
                if l.hasSuffix(" ") { l.removeLast() }
                if l.isEmpty { element.removeLast() } else { element[element.count - 1] = l; break }
            }
            chunks += element.count
            strings += element
        }
        return (shapes, markerShapes, chunks, strings)
    }

    static func decode(_ s: String) -> String {
        var out = s
        let numeric = try! NSRegularExpression(pattern: "&#([0-9]+);")
        while let m = numeric.firstMatch(in: out, range: NSRange(location: 0, length: NSString(string: out).length)) {
            let n = UInt32(NSString(string: out).substring(with: m.range(at: 1)))!
            out = NSString(string: out).replacingCharacters(in: m.range, with: String(Character(Unicode.Scalar(n)!)))
        }
        return out.replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"").replacingOccurrences(of: "&apos;", with: "'")
            .replacingOccurrences(of: "&amp;", with: "&")
    }

    // MARK: - Markers

    func testAnArrowheadSitsOnTheEndOfItsEdgeAndPointsAlongIt() throws {
        let svg = try DiagramFixtures.svg(try DiagramFixtures.named("flowchart-readme").source)
        let drawing = try XCTUnwrap(DiagramSVG.parse(svg))
        // The first edge runs straight down from (445.55, 120.9) to (445.55, 168.9); its marker is
        // `points="0 0, 8 2.5, 0 5"` with refX 7, refY 2.5 at stroke width 1: the tip is 1 pt past the end, pointing down.
        guard let index = drawing.ops.firstIndex(where: {
            if case .shape(let s) = $0, case .polyline(let p) = s.geometry, p.first == DiagramPoint(445.55, 120.9) { return true }
            return false
        }), case .shape(let head) = drawing.ops[index + 1], head.isMarker, case .polygon(let tri) = head.geometry else {
            return XCTFail("no arrowhead after the first edge")
        }
        let tip = head.transform.apply(tri[1]), left = head.transform.apply(tri[0]), right = head.transform.apply(tri[2])
        XCTAssertEqual(tip.x, 445.55, accuracy: 0.001); XCTAssertEqual(tip.y, 169.9, accuracy: 0.001)
        XCTAssertEqual(left.y, 161.9, accuracy: 0.001); XCTAssertEqual(right.y, 161.9, accuracy: 0.001)
        XCTAssertEqual(abs(left.x - right.x), 5, accuracy: 0.001)
        XCTAssertNotNil(head.clip)
    }

    func testMarkerStartReversesScalesWithTheStrokeAndFollowsCurves() throws {
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
        <defs>
          <marker id="s" markerWidth="8" markerHeight="5" refX="7" refY="2.5" orient="auto-start-reverse">
            <polygon points="0 0, 8 2.5, 0 5" fill="#111111" />
          </marker>
          <marker id="e" markerWidth="8" markerHeight="5" refX="7" refY="2.5" orient="auto">
            <polygon points="0 0, 8 2.5, 0 5" fill="#111111" />
          </marker>
        </defs>
        <polyline points="10,50 90,50" fill="none" stroke="#000000" stroke-width="2" marker-start="url(#s)" marker-end="url(#e)" />
        <path d="M 10 10 C 50 10 50 10 50 60" fill="none" stroke="#000000" marker-end="url(#e)" />
        </svg>
        """
        let d = try XCTUnwrap(DiagramSVG.parse(svg))
        let heads = d.ops.compactMap { op -> DiagramShape? in if case .shape(let s) = op, s.isMarker { return s }; return nil }
        XCTAssertEqual(heads.count, 3)
        guard case .polygon(let s) = heads[0].geometry, case .polygon(let e) = heads[1].geometry, case .polygon(let c) = heads[2].geometry else {
            return XCTFail("markers are not polygons")
        }
        // Start: `auto-start-reverse` turns the path's own direction (rightwards) round, so the tip (8, 2.5) points left, 2 pt
        // ((8 − refX 7) × stroke 2) before the start.
        let startTip = heads[0].transform.apply(s[1])
        XCTAssertEqual(startTip.x, 8, accuracy: 0.001); XCTAssertEqual(startTip.y, 50, accuracy: 0.001)
        XCTAssertEqual(heads[0].transform.apply(s[0]).x, 24, accuracy: 0.001)       // 8 units × 2 behind the tip
        let endTip = heads[1].transform.apply(e[1])
        XCTAssertEqual(endTip.x, 92, accuracy: 0.001); XCTAssertEqual(endTip.y, 50, accuracy: 0.001)
        // The curve arrives from its second control point (50, 10), straight down.
        let curveTip = heads[2].transform.apply(c[1])
        XCTAssertEqual(curveTip.x, 50, accuracy: 0.001); XCTAssertEqual(curveTip.y, 61, accuracy: 0.001)
    }

    // MARK: - Text

    func testTextPositionsAnchorsAndWhiteSpace() throws {
        let sans = SVGWriter.sansFamily
        let svg = """
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" width="100" height="100">
        <text x="50" y="20" font-family="\(sans)" text-anchor="middle" font-size="10" font-weight="500" fill="#123456" dy="0.35em">  a &amp;  b&#58; &lt;c&gt; </text>
        <text x="5" y="40" font-family="\(sans)" font-size="11"><tspan x="5" dy="-3.3">one</tspan><tspan x="5" dy="14.3" fill="#ff0000">two</tspan></text>
        <text x="5" y="60" font-family="\(SVGWriter.monoFamily)" font-style="italic" text-decoration="underline"><tspan fill="#c9c9ca">+ </tspan><tspan>name</tspan></text>
        <text x="5" y="80" font-family="\(sans)" transform="rotate(-90,5,80)">r</text>
        </svg>
        """
        let d = try XCTUnwrap(DiagramSVG.parse(svg))
        let t = d.ops.compactMap { op -> DiagramText? in if case .text(let t) = op { return t }; return nil }
        XCTAssertEqual(t.map(\.string), ["a & b: <c>", "one", "two", "+ name", "r"])
        XCTAssertEqual(t[0].anchor, .middle)
        XCTAssertEqual(t[0].y, 23.5, accuracy: 1e-9)
        XCTAssertEqual(t[0].spans[0].fontWeight, 500)
        XCTAssertEqual(t[0].spans[0].fill, DiagramColor(hex: "#123456"))
        XCTAssertEqual(t[1].y, 36.7, accuracy: 1e-9)
        XCTAssertEqual(t[2].y, 51, accuracy: 1e-9)
        XCTAssertEqual(t[2].spans[0].fill, DiagramColor(hex: "#ff0000"))
        XCTAssertEqual(t[3].spans.count, 2)
        XCTAssertEqual(t[3].spans[0].family, .mono)
        XCTAssertTrue(t[3].spans[1].italic)
        XCTAssertEqual(t[3].spans[1].decoration, .underline)
        XCTAssertEqual(t[3].spans[1].fill, DiagramColor(red: 0, green: 0, blue: 0))
        let p = t[4].transform.apply(DiagramPoint(15, 80))       // 10 pt along the text's x axis goes up the page
        XCTAssertEqual(p.x, 5, accuracy: 1e-9); XCTAssertEqual(p.y, 70, accuracy: 1e-9)
    }

    // MARK: - Outside the subset

    func testAnythingOutsideTheSubsetReadsAsNil() throws {
        let good = try DiagramFixtures.svg(try DiagramFixtures.named("flowchart-readme").source)
        XCTAssertNotNil(DiagramSVG.parse(good))
        let open = "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 10\" width=\"10\" height=\"10\">"
        let bad: [(String, String)] = [
            ("style", open + "<style>rect{fill:red}</style></svg>"),
            ("image", open + "<image x=\"0\" y=\"0\" width=\"1\" height=\"1\" /></svg>"),
            ("unknown attribute", open + "<rect x=\"0\" y=\"0\" width=\"1\" height=\"1\" class=\"a\" /></svg>"),
            ("event handler", open + "<rect width=\"1\" height=\"1\" onload=\"x\" /></svg>"),
            ("colour function", open + "<rect width=\"1\" height=\"1\" fill=\"rgba(0,0,0,1)\" /></svg>"),
            ("short colour", open + "<rect width=\"1\" height=\"1\" fill=\"#fff\" /></svg>"),
            ("url fill", open + "<rect width=\"1\" height=\"1\" fill=\"url(#g)\" /></svg>"),
            ("arc command", open + "<path d=\"M0 0 A 1 1 0 0 1 2 2\" /></svg>"),
            ("relative command", open + "<path d=\"M0 0 l 2 2\" /></svg>"),
            ("skew", open + "<g transform=\"skewX(10)\"></g></svg>"),
            ("missing marker", open + "<line x1=\"0\" y1=\"0\" x2=\"1\" y2=\"1\" marker-end=\"url(#nope)\" /></svg>"),
            ("comment", open + "<!-- hi --></svg>"),
            ("stray text", open + "hello</svg>"),
            ("unknown entity", open + "<text x=\"0\" y=\"0\" font-family=\"\(SVGWriter.sansFamily)\">&nbsp;</text></svg>"),
            ("other font", open + "<text x=\"0\" y=\"0\" font-family=\"Comic Sans\">a</text></svg>"),
            ("nested tspan", open + "<text x=\"0\" y=\"0\"><tspan><tspan>a</tspan></tspan></text></svg>"),
            ("unclosed", open + "<g>"),
            ("mismatched close", open + "<g></text></svg>"),
            ("trailing junk", open + "</svg><svg>"),
            ("no namespace", "<svg viewBox=\"0 0 10 10\" width=\"10\" height=\"10\"></svg>"),
            ("view box mismatch", "<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 10 20\" width=\"10\" height=\"10\"></svg>"),
            ("group opacity", open + "<g opacity=\"0.5\"></g></svg>"),
            ("not a number", open + "<rect width=\"1px\" height=\"1\" /></svg>"),
            ("duplicate attribute", open + "<rect width=\"1\" width=\"2\" height=\"1\" /></svg>"),
            ("foreignObject", open + "<foreignObject></foreignObject></svg>"),
            ("empty", ""),
        ]
        for (what, svg) in bad { XCTAssertNil(DiagramSVG.parse(svg), what) }
    }

    // MARK: - Cost

    func testReadingIsCheapNextToRendering() throws {
        func cpu(_ body: () -> Void) -> Double {
            var best = Double.infinity
            for _ in 0..<3 {
                var a = timespec(), b = timespec()
                clock_gettime(CLOCK_THREAD_CPUTIME_ID, &a)
                body()
                clock_gettime(CLOCK_THREAD_CPUTIME_ID, &b)
                best = min(best, Double(b.tv_sec - a.tv_sec) + Double(b.tv_nsec - a.tv_nsec) / 1e9)
            }
            return best
        }
        var largest: (name: String, svg: String, parse: Double, render: Double)?
        var totalParse = 0.0, totalRender = 0.0
        for f in try DiagramFixtures.all() {
            let svg = try DiagramFixtures.svg(f.source)
            let render = cpu { _ = NativeMermaid.render(f.source, theme: .zincLight) }
            let parse = cpu { _ = DiagramSVG.parse(svg) }
            totalParse += parse
            totalRender += render
            if svg.utf8.count > (largest?.svg.utf8.count ?? 0) { largest = (f.name, svg, parse, render) }
        }
        let l = try XCTUnwrap(largest)
        func f(_ v: Double) -> String { String(format: "%.4f", v) }
        print("TIMING: DiagramSVG.parse, every fixture \(f(totalParse)) s CPU against rendering them \(f(totalRender)) s (ratio \(String(format: "%.3f", totalParse / totalRender))); the largest SVG, \(l.name) (\(l.svg.utf8.count) bytes), \(f(l.parse)) s against \(f(l.render)) s (ratio \(String(format: "%.2f", l.parse / l.render)))")
        // Generous: reading costs a fraction of drawing over the corpus; the largest SVG (a year of gantt grid dots, cheap to
        // lay out and big to write) may cost a few renders.
        XCTAssertLessThan(totalParse, totalRender * 0.5)
        XCTAssertLessThan(l.parse, l.render * 10)
    }
}

import XCTest
@testable import DownwriteDiagrams

/// Spec R5 (self-contained, concrete), R6 (hostile labels), D5's subset and the number format, over every fixture.
final class SVGOutputTests: XCTestCase {
    static let themes: [(String, DiagramTheme)] = [
        ("zinc-light", .zincLight),
        ("zinc-dark", .zincDark),
        ("tokyo-night", .tokyoNight),  // every optional input set: line, accent, muted
        ("enforced", DiagramTheme(bg: DiagramColor(hex: "#fafafa")!, fg: DiagramColor(hex: "#888888")!, enforcesContrast: true)),
    ]

    func testEveryFixtureGivesASelfContainedConcreteSVGInTheSubset() throws {
        let fixtures = try DiagramFixtures.all()
        XCTAssertGreaterThanOrEqual(fixtures.count, 40)
        for fixture in fixtures {
            for (themeName, theme) in Self.themes {
                let svg = try DiagramFixtures.svg(fixture.source, theme)
                let problems = SVGScan.problems(svg)
                XCTAssertTrue(problems.isEmpty, "\(fixture.name) (\(themeName)): \(problems.prefix(8))")
            }
        }
    }

    /// The scan itself: each rule fails on a sample that breaks it (so a green scan means something).
    func testTheScanCatchesWhatItIsFor() throws {
        let good = try DiagramFixtures.svg(try DiagramFixtures.named("flowchart-readme").source)
        XCTAssertEqual(SVGScan.problems(good), [])
        let breakers: [(String, String)] = [
            ("var(", good.replacingOccurrences(of: "fill=\"#f9f9f9\"", with: "fill=\"var(--_node-fill)\"")),
            ("class=", good.replacingOccurrences(of: "<g>", with: "<g class=\"node\">")),
            ("data-", good.replacingOccurrences(of: "<g>", with: "<g data-id=\"A\">")),
            ("<style", good.replacingOccurrences(of: "<defs>", with: "<defs><style>text{}</style>")),
            ("colour", good.replacingOccurrences(of: "fill=\"#f9f9f9\"", with: "fill=\"rgba(0,0,0,0.5)\"")),
            ("colour", good.replacingOccurrences(of: "fill=\"#f9f9f9\"", with: "fill=\"#F9F9F9\"")),
            ("missing id", good.replacingOccurrences(of: "url(#arrowhead)", with: "url(#nowhere)")),
            ("http", good.replacingOccurrences(of: "<defs>", with: "<defs><!-- http://x -->")),
            ("element", good.replacingOccurrences(of: "<defs>", with: "<defs><foo/>")),
            ("attribute", good.replacingOccurrences(of: "<g>", with: "<g filter=\"x\">")),
            ("number", good.replacingOccurrences(of: "stroke-width=\"0.75\"", with: "stroke-width=\"0.751\"")),
            ("transparent", good.replacingOccurrences(of: "fill=\"#f9f9f9\"", with: "fill=\"transparent\"")),
            ("raw =", good.replacingOccurrences(of: "Push Code", with: "a=b")),
            ("font-family", good.replacingOccurrences(of: SVGWriter.sans, with: "rx=\"0\"")),
            ("unsafeSVG", good.replacingOccurrences(of: "Push Code", with: "x onerror=1")),
            ("closes", good.replacingOccurrences(of: "</g>", with: "</text>")),
        ]
        for (rule, svg) in breakers {
            XCTAssertNotEqual(svg, good, "the \(rule) sample did not change the SVG")
            XCTAssertFalse(SVGScan.problems(svg).isEmpty, "the scan let a \(rule) problem through")
        }
    }

    /// R6: hostile label text is in the picture as text, and `DocumentAssemble.unsafeSVG` never matches.
    func testHostileLabelsAreDrawnAsTextAndNeverLookUnsafe() throws {
        let expectations: [String: [String]] = [
            "hostile-flowchart": ["<script>alert(1)</script>", "x onerror=alert(1)", "javascript:alert(1)", "\" onload=\"x",
                                  "<img src=x onerror=y>", "</text><script>", "JavaScript:void", "<svg onload=alert(1)>",
                                  " onclick = go"],
            "hostile-sequence": ["<script>alert(1)</script>", "x onerror=alert(1)", "javascript:alert(1)", "\" onload=\"x",
                                 "<img src=x onerror=y>", "loop [</text><script>]", "ONLOAD=1"],
            "hostile-class": ["onerror=alert(1)", "javascript:run()", "</text><script>", "<img src=x onerror=y>", "\" onload=\"x"],
            "hostile-er": ["onerror=alert", "<script>alert(1)</script>"],
            "hostile-state": ["x onerror=alert(1)", "javascript:alert(1)", "<img src=x onerror=y>", "</text><script>"],
            "hostile-gantt": ["<script>alert(1)</script>", "x onerror=alert(1)", "a onerror=b", "</text><script>",
                              "<img src=x onerror=y>", "javascript:alert(1)"],
            "hostile-mindmap": ["<script>alert(1)</script>", "x onerror=y", "javascript:alert(1)", "</text><script>",
                                "<img src=x onerror=y>"],
            "hostile-timeline": ["<script>alert(1)</script>", "x onerror=alert(1)", "</text><script>", "<img src=x onerror=y>",
                                 "a onerror=b", "javascript alert(1)"],
            "hostile-pie": ["<script>alert(1)</script>", "x onerror=alert(1)", "javascript:alert(1)", "</text><script>",
                            "<img src=x onerror=y>", "a & b < c"],
            "hostile-xychart": ["<script>alert(1)</script>", "javascript:alert(1)", "x onerror=alert(1)", "a onerror=b"],
        ]
        for (name, labels) in expectations.sorted(by: { $0.key < $1.key }) {
            let svg = try DiagramFixtures.svg(try DiagramFixtures.named(name).source)
            XCTAssertNil(SVGScan.unsafeSVG.firstMatch(in: svg, range: NSRange(location: 0, length: svg.utf16.count)), name)
            XCTAssertFalse(svg.lowercased().contains("<script"), name)
            let texts = SVGScan.decodedTexts(svg).joined(separator: "\n")
            for label in labels {
                XCTAssertTrue(texts.contains(label), "\(name): \"\(label)\" is not drawn as text; texts: \(texts.prefix(400))")
            }
        }
        for fixture in try DiagramFixtures.all() {
            let svg = try DiagramFixtures.svg(fixture.source)
            XCTAssertNil(SVGScan.unsafeSVG.firstMatch(in: svg, range: NSRange(location: 0, length: svg.utf16.count)), fixture.name)
        }
    }

    /// R6: `<br>`, `<br/>`, `<br />` and `\n` are line breaks (each line its own `<tspan>`), in every label kind.
    func testLineBreaksInLabels() throws {
        let svg = try DiagramFixtures.svg(try DiagramFixtures.named("sequence-line-breaks").source)
        let texts = SVGScan.decodedTexts(svg)
        for line in ["First", "line", "one", "two", "three", "four", "five", "six"] {
            XCTAssertTrue(texts.contains(line), "\(line) is not a line of its own: \(texts)")
        }
        XCTAssertFalse(texts.joined().contains("<br"), "a <br> was drawn as text")
        let flow = try DiagramFixtures.svg("flowchart TD\n  A[one<br>two] -->|three<br/>four| B[\"five\\nsix\"]")
        let flowTexts = SVGScan.decodedTexts(flow)
        for line in ["one", "two", "three", "four", "five", "six"] {
            XCTAssertTrue(flowTexts.contains(line), "\(line) is not a line of its own: \(flowTexts)")
        }
        XCTAssertEqual(SVGScan.problems(flow), [])
    }

    /// R6: markup other than `<br>` is literal text, Markdown included (spec: Markdown in labels is out of scope).
    func testOtherMarkupIsLiteralText() throws {
        let svg = try DiagramFixtures.svg("flowchart LR\n  A[\"<b>bold</b> **strong** <sub>x</sub> ~~gone~~\"] --> B")
        XCTAssertTrue(SVGScan.decodedTexts(svg).contains("<b>bold</b> **strong** <sub>x</sub> ~~gone~~"),
                      "\(SVGScan.decodedTexts(svg))")
        XCTAssertFalse(svg.contains("font-weight=\"bold\""))
    }

    /// Colours from `style`, `classDef` and `linkStyle` are read into concrete values or dropped.
    func testSourceColoursAreReadOrDropped() throws {
        let svg = try DiagramFixtures.svg(try DiagramFixtures.named("flowchart-styles").source)
        XCTAssertEqual(SVGScan.problems(svg), [])
        let colours = SVGScan.colours(svg)
        for expected in ["#fde68a", "#b45309", "#78350f", "#add8e6", "#000080", "#00008b", "#ff99ff", "#333333", "#ff3366", "#ff0000"] {
            XCTAssertTrue(colours.contains(expected), "\(expected) missing from \(colours.sorted())")
        }
        XCTAssertFalse(svg.contains("9999"), "an out-of-range stroke width was written")
        XCTAssertTrue(svg.contains("stroke-width=\"20\""), "the stroke width is not clamped to 20")
        XCTAssertTrue(svg.contains("id=\"arrowhead-23ff3366\""), "no marker for the linkStyle colour")
    }

    /// The root keeps what `MermaidSupport.intrinsicSize` reads (its regular expressions copied here; Core's own test of
    /// the real function comes with the public entry point).
    func testTheRootGivesTheIntrinsicSize() throws {
        let viewBox = try NSRegularExpression(pattern: #"viewBox\s*=\s*"([-\d.eE+]+)[\s,]+([-\d.eE+]+)[\s,]+([\d.eE+]+)[\s,]+([\d.eE+]+)""#)
        for fixture in try DiagramFixtures.all() {
            let svg = try DiagramFixtures.svg(fixture.source)
            let head = String(svg.prefix(4096))
            let ns = NSString(string: head)
            guard let m = viewBox.firstMatch(in: head, range: NSRange(location: 0, length: ns.length)) else {
                XCTFail("\(fixture.name): no viewBox"); continue
            }
            let w = Double(ns.substring(with: m.range(at: 3))) ?? 0, h = Double(ns.substring(with: m.range(at: 4))) ?? 0
            XCTAssertGreaterThan(w, 0, fixture.name)
            XCTAssertGreaterThan(h, 0, fixture.name)
            XCTAssertTrue(head.hasPrefix("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 \(SVGWriter.number(w)) \(SVGWriter.number(h))\" width=\"\(SVGWriter.number(w))\" height=\"\(SVGWriter.number(h))\">"), fixture.name)
        }
    }

    func testNumberFormat() {
        let cases: [(Double, String)] = [
            (0, "0"), (-0.0, "0"), (-0.004, "0"), (0.004, "0"), (0.005, "0.01"), (-0.005, "-0.01"), (1, "1"), (13, "13"),
            (1.5, "1.5"), (1.25, "1.25"), (1.10, "1.1"), (1.05, "1.05"), (123.456, "123.46"), (-7.999, "-8"),
            (1e-9, "0"), (1e20, "1000000000000"), (-1e20, "-1000000000000"), (.nan, "0"), (.infinity, "0"),
            (-.infinity, "0"), (0.35 * 13, "4.55"), (2.5, "2.5"), (100.1, "100.1"),
        ]
        for (value, expected) in cases {
            XCTAssertEqual(SVGWriter.number(value), expected, "\(value)")
        }
    }

    func testTextEscaping() {
        XCTAssertEqual(SVGWriter.text("a<b>&\"'=:#"), "a&lt;b&gt;&amp;&quot;&#39;&#61;&#58;&#35;")
        XCTAssertEqual(SVGWriter.text("x\u{1}y\u{E000}z\u{E002}\u{FFFF}"), "x\u{FFFD}y\u{FFFD}z\u{FFFD}\u{FFFD}")
        XCTAssertEqual(SVGWriter.text("tab\tline"), "tab\tline")
        XCTAssertEqual(SVGWriter.text("中文 🙂 é"), "中文 🙂 é")
    }
}

import XCTest
@testable import DownwriteDiagrams

/// Pie charts (spec R3, R8, R10b; plan D9, step 7): the parser on its model, the layout rules on every pie fixture, and
/// the colours.
final class PieTests: XCTestCase {
    func body(_ source: String) throws -> Preamble.Body {
        guard case .body(let b) = Preamble.read(source) else { throw NSError(domain: "PieTests", code: 1) }
        return b
    }

    func parse(_ source: String) throws -> PieChart { try Pie.parse(try body(source)) }

    static func fixtures() throws -> [DiagramFixtures.Fixture] {
        try DiagramFixtures.all().filter { $0.name.hasPrefix("pie-") || $0.name == "hostile-pie" }
    }

    // MARK: Parser

    func testParsesRowsTitleAndShowData() throws {
        let chart = try parse(try DiagramFixtures.named("pie-showdata").source)
        XCTAssertTrue(chart.showData)
        XCTAssertEqual(chart.title, "Key elements in Product X")
        XCTAssertEqual(chart.slices.map(\.label), ["Calcium", "Potassium", "Magnesium", "Iron"])
        XCTAssertEqual(chart.slices.map(\.value), [42.96, 50.05, 10.01, 5])
        XCTAssertEqual(chart.slices.map(\.line), [3, 4, 5, 6])

        let titled = try parse("pie title Pets adopted\n \"Dogs\" : 1")
        XCTAssertEqual(titled.title, "Pets adopted")
        XCTAssertFalse(titled.showData)
        XCTAssertEqual(try parse("pie showData title T\n \"a\" : 1").title, "T")
        if case .svg(_, "pie", let title) = NativeMermaid.render("pie showData title Pets\n \"a\" : 1", theme: .zincLight) {
            XCTAssertEqual(title, "Pets", "the keyword line's title is the result's title")
        } else { XCTFail() }
    }

    /// Final review #6: `showData` prints each value as the source wrote it, not through the two-decimal coordinate format.
    func testShowDataPrintsValuesAsWritten() throws {
        let source = "pie showData\n  \"a\" : 0.125\n  \"b\" : 12345678901234\n  \"c\" : 007"
        XCTAssertEqual(try parse(source).slices.map(\.text), ["0.125", "12345678901234", "007"])
        guard case .svg(let svg, _, _) = NativeMermaid.render(source, theme: .zincLight) else { return XCTFail() }
        let texts = DiagramSVG.parse(svg)?.ops.compactMap { op -> String? in if case .text(let t) = op { return t.string }; return nil } ?? []
        for value in ["0.125", "12345678901234", "007"] { XCTAssertTrue(texts.contains(value), "\(value) not in \(texts)") }
        XCTAssertFalse(texts.contains("0.13"))
        XCTAssertFalse(texts.contains("1000000000000"))
    }

    func testEdgeSyntax() throws {
        let chart = try parse(try DiagramFixtures.named("pie-edge").source)
        // A repeated label keeps its first row; zero, decimals, `.25` and a missing space before the colon are read.
        XCTAssertEqual(chart.slices.map(\.label), ["Alpha", "Beta", "Gamma", "Zero", "Two<br>lines",
                                                   "A label that is much too long to fit in the legend column without being cut short", "One"])
        XCTAssertEqual(chart.slices.map(\.value), [0.5, 12, 0.25, 0, 3, 6, 1])
        XCTAssertEqual(Pie.decimal("1e5"), nil)
        XCTAssertEqual(Pie.decimal("+1"), nil)
        XCTAssertEqual(Pie.decimal("1."), nil)
        XCTAssertEqual(Pie.decimal("1.2.3"), nil)
        XCTAssertEqual(Pie.decimal(String(repeating: "9", count: 400)), nil)
        XCTAssertEqual(Pie.decimal("007.50"), 7.5)
    }

    func testBound() throws {
        func pie(_ n: Int) -> String { "pie\n" + (0..<n).map { "  \"s\($0)\" : 1" }.joined(separator: "\n") }
        if case .svg = NativeMermaid.render(pie(100), theme: .zincLight) {} else { XCTFail("100 slices are drawn") }
        XCTAssertEqual(NativeMermaid.render(pie(101), theme: .zincLight), .syntaxError("Diagram is too large to draw"))
    }

    // MARK: Layout

    func testWedgesGoClockwiseFromTwelveInSourceOrderAndAddUp() throws {
        let chart = try parse(try DiagramFixtures.named("pie-basic").source)
        let layout = Pie.layout(chart)
        XCTAssertEqual(layout.wedges.first?.start, 0)
        XCTAssertEqual(layout.wedges.last?.end ?? 0, 2 * .pi, accuracy: 1e-9)
        for (a, b) in zip(layout.wedges, layout.wedges.dropFirst()) { XCTAssertEqual(a.end, b.start, accuracy: 1e-12) }
        let total = chart.slices.reduce(0) { $0 + $1.value }
        for (w, s) in zip(layout.wedges, chart.slices) {
            XCTAssertEqual(w.end - w.start, s.value / total * 2 * .pi, accuracy: 1e-9)
        }
        // The first slice (Dogs, 79 %) starts at 12 o'clock and runs clockwise to about 10 o'clock: its middle is at
        // about 143°, on the right half and below the centre, so its label sits there.
        let label = try XCTUnwrap(layout.wedges[0].label)
        XCTAssertGreaterThan(label.x, layout.cx)
        XCTAssertGreaterThan(label.y, layout.cy)
        // Cats (17 %) follows clockwise, ending in the upper-left quarter.
        XCTAssertGreaterThan(layout.wedges[1].end, 1.5 * .pi)
    }

    func testLabelsSitInsideTheirSlicesAndEveryLargeSliceHasOne() throws {
        for fixture in try Self.fixtures() {
            let layout = Pie.layout(try parse(fixture.source))
            for w in layout.wedges {
                if w.fraction >= Pie.minLabelledFraction {
                    XCTAssertNotNil(w.label, "\(fixture.name): slice \(w.index) (\(w.fraction)) has no percentage")
                } else {
                    XCTAssertNil(w.label, "\(fixture.name): slice \(w.index) under 4 % is labelled")
                }
                guard let label = w.label else { continue }
                // Independent check: a grid of points over the label's box all lie inside the slice and the circle.
                let r = label.rect
                for i in 0...6 {
                    for j in 0...4 {
                        let x = r.x + r.width * Double(i) / 6, y = r.y + r.height * Double(j) / 4
                        let dx = x - layout.cx, dy = y - layout.cy
                        XCTAssertLessThan((dx * dx + dy * dy).squareRoot(), layout.radius, "\(fixture.name) slice \(w.index)")
                        guard w.end - w.start < 2 * .pi - 1e-9 else { continue }
                        var a = atan2(dx, -dy)
                        if a < 0 { a += 2 * .pi }
                        XCTAssertTrue(a >= w.start - 1e-9 && a <= w.end + 1e-9,
                                      "\(fixture.name): slice \(w.index)'s label leaves the slice (\(a) not in \(w.start)…\(w.end))")
                    }
                }
            }
        }
    }

    func testNothingOverlapsAndEverythingIsInsideTheViewBox() throws {
        for fixture in try Self.fixtures() {
            let layout = Pie.layout(try parse(fixture.source))
            var boxes: [(String, DiagramRect)] = []
            if let t = layout.title { boxes.append(("title", t.rect)) }
            let pie = DiagramRect(x: layout.cx - layout.radius, y: layout.cy - layout.radius, width: 2 * layout.radius, height: 2 * layout.radius)
            boxes.append(("pie", pie))
            for row in layout.legend {
                // A legend row: swatch, label and value side by side, one box (they share a row by design).
                var box = row.swatch.union(row.label.rect)
                if let v = row.value {
                    XCTAssertLessThan(row.label.rect.maxX, v.rect.x, "\(fixture.name): row \(row.index)'s label runs into its value")
                    box = box.union(v.rect)
                }
                boxes.append(("legend \(row.index)", box))
                XCTAssertEqual(row.swatch.midY, row.label.y, accuracy: 0.01)
                problems(LayoutChecks.fits("\(fixture.name) legend \(row.index)", row.label, maxWidth: Pie.legendLabelMax))
            }
            problems(LayoutChecks.overlaps(boxes).map { "\(fixture.name): \($0)" })
            problems(LayoutChecks.inside(boxes, width: layout.width, height: layout.height).map { "\(fixture.name): \($0)" })
            if let t = layout.title {
                problems(LayoutChecks.fits("\(fixture.name) title", t, maxWidth: layout.width - 2 * Pie.padding))
            }
            let svg = try DiagramFixtures.svg(fixture.source)
            problems(LayoutChecks.inkInsideViewBox(svg).map { "\(fixture.name): \($0)" })
            XCTAssertGreaterThanOrEqual(layout.width, Pie.minWidth)
        }
    }

    func testLongLabelsAreCutAndLargePiesUseColumns() throws {
        let edge = Pie.layout(try parse(try DiagramFixtures.named("pie-edge").source))
        XCTAssertTrue(edge.legend[5].label.lines[0].hasSuffix("…"), "\(edge.legend[5].label.lines)")
        XCTAssertEqual(edge.legend[4].label.lines, ["Two lines"], "a legend row is one line")
        let large = Pie.layout(try parse(try DiagramFixtures.named("pie-large").source))
        XCTAssertEqual(Set(large.legend.map { $0.swatch.x }).count, 2, "24 rows make two columns")
        XCTAssertEqual(large.legend.count, 24)
        let cjk = Pie.layout(try parse(try DiagramFixtures.named("pie-cjk").source))
        for row in cjk.legend { XCTAssertFalse(row.label.lines[0].hasSuffix("…"), row.label.lines[0]) }
    }

    // MARK: Colours

    func testSlicesUseTheSeriesColoursWithPageGapsAndCycleAfterEight() throws {
        let theme = ResolvedTheme(.zincLight)
        let svg = try DiagramFixtures.svg(try DiagramFixtures.named("pie-large").source)
        let fills = SVGScan.tokens(svg).tags.filter { $0.name == "path" }.compactMap { t in t.attributes.first { $0.0 == "fill" }?.1 }
        XCTAssertEqual(fills.count, 24)
        for i in 0..<8 { XCTAssertEqual(fills[i], theme.series(i).hex, "slice \(i)") }
        for i in 8..<16 { XCTAssertNotEqual(fills[i], fills[i - 8], "slice \(i) repeats slice \(i - 8)") }
        for i in 16..<24 { XCTAssertEqual(fills[i], fills[i - 16], "the third round is the first again") }
        XCTAssertEqual(Set(fills).count, 16)
        for t in SVGScan.tokens(svg).tags where t.name == "path" {
            let a = Dictionary(t.attributes, uniquingKeysWith: { x, _ in x })
            XCTAssertEqual(a["stroke"], theme.bg.hex)
            XCTAssertEqual(a["stroke-width"], "2")
        }
        // Percentages are black or white, by the contrast with their slice.
        for theme in [DiagramTheme.zincLight, .zincDark, .tokyoNight] {
            let svg = try DiagramFixtures.svg(try DiagramFixtures.named("pie-title").source, theme)
            let r = ResolvedTheme(theme)
            let labels = SVGScan.tokens(svg).tags.filter { $0.name == "text" }
                .compactMap { $0.attributes.first { $0.0 == "fill" }?.1 }
            let onSlices = Set(labels).subtracting([r.text.hex, r.textMuted.hex])
            XCTAssertFalse(onSlices.isEmpty)
            XCTAssertTrue(onSlices.isSubset(of: ["#000000", "#ffffff"]), "\(onSlices)")
        }
    }

    func testTheArcApproximationIsClose() {
        // Each Bézier's midpoint is within 0.05 pt of the true circle at r = 145.
        let d = Pie.wedgePath(cx: 0, cy: 0, r: 145, start: 0, end: 2 * .pi * 0.999)
        let numbers = d.split(whereSeparator: { " ,MLCZ".contains($0) }).compactMap { Double($0) }
        var p = (numbers[2], numbers[3])
        var i = 4
        while i + 5 < numbers.count {
            let c1 = (numbers[i], numbers[i + 1]), c2 = (numbers[i + 2], numbers[i + 3]), e = (numbers[i + 4], numbers[i + 5])
            for t in stride(from: 0.0, through: 1.0, by: 0.125) {
                let u = 1 - t
                let x = u * u * u * p.0 + 3 * u * u * t * c1.0 + 3 * u * t * t * c2.0 + t * t * t * e.0
                let y = u * u * u * p.1 + 3 * u * u * t * c1.1 + 3 * u * t * t * c2.1 + t * t * t * e.1
                XCTAssertEqual((x * x + y * y).squareRoot(), 145, accuracy: 0.05)
            }
            p = e
            i += 6
        }
    }

    func problems(_ list: [String], file: StaticString = #filePath, line: UInt = #line) {
        for p in list.prefix(10) { XCTFail(p, file: file, line: line) }
    }
}

import XCTest
@testable import DownwriteDiagrams

/// Timelines (spec R3, R8, R10b; plan D9, step 10): the rows on the model, and the layout rules on every timeline
/// fixture.
final class TimelineTests: XCTestCase {
    func parse(_ source: String) throws -> Timeline {
        guard case .body(let b) = Preamble.read(source) else { throw NSError(domain: "TimelineTests", code: 1) }
        return try TimelineDiagram.parse(b)
    }

    static func fixtures() throws -> [DiagramFixtures.Fixture] {
        try DiagramFixtures.all().filter { $0.name.hasPrefix("timeline-") || $0.name == "hostile-timeline" }
    }

    // MARK: Parser

    func testRowsAndContinuations() throws {
        let t = try parse(try DiagramFixtures.named("timeline-basic").source)
        XCTAssertEqual(t.title, "History of Social Media Platform")
        XCTAssertEqual(t.periods.map(\.label), ["2002", "2004", "2005", "2006"])
        XCTAssertEqual(t.periods[1].events, ["Facebook", "Google"])
        XCTAssertTrue(t.sections.isEmpty)
        XCTAssertEqual(t.periods.map(\.line), [3, 4, 6, 7])
    }

    func testSectionsAndEdgeRows() throws {
        let s = try parse(try DiagramFixtures.named("timeline-sections").source)
        XCTAssertEqual(s.sections, ["17th-20th century", "21st century"])
        XCTAssertEqual(s.periods.map(\.section), [0, 0, 0, 1, 1])
        XCTAssertEqual(s.periods[0].events, ["Machinery, Water power, Steam <br>power"], "commas do not split events")
        let e = try parse(try DiagramFixtures.named("timeline-edge").source)
        XCTAssertEqual(e.periods.map(\.section), [nil, 0, 0, 1, 1])
        XCTAssertEqual(e.periods[1].events, ["One", "Two", "Three", "Four"])
        XCTAssertEqual(e.periods[2].events, ["An empty event is skipped"])
    }

    func testBound() throws {
        func timeline(_ events: Int) -> String {
            "timeline\n" + (0..<(events / 5)).map { "  p\($0) : a : b : c : d : e" }.joined(separator: "\n")
        }
        if case .svg = NativeMermaid.render(timeline(500), theme: .zincLight) {} else { XCTFail("500 events are drawn") }
        XCTAssertEqual(NativeMermaid.render(timeline(505), theme: .zincLight), .syntaxError("Diagram is too large to draw"))
        let periods = "timeline\n" + (0..<501).map { "  p\($0) :" }.joined(separator: "\n")
        XCTAssertEqual(NativeMermaid.render(periods, theme: .zincLight), .syntaxError("Diagram is too large to draw"))
    }

    // MARK: Layout

    func testLayoutRules() throws {
        for fixture in try Self.fixtures() {
            let t = try parse(fixture.source)
            let layout = TimelineDiagram.layout(t)
            let name = fixture.name
            var boxes: [(String, DiagramRect)] = []
            if let title = layout.title {
                boxes.append(("title", title.rect))
                problems(LayoutChecks.fits("\(name) title", title, maxWidth: layout.width - 2 * TimelineDiagram.padding))
            }
            XCTAssertEqual(layout.columns.count, t.periods.count)
            for (i, c) in layout.columns.enumerated() {
                // Columns: at least the minimum width, left to right in source order, one width for all.
                XCTAssertGreaterThanOrEqual(c.box.width, TimelineDiagram.minColumn, "\(name) column \(i)")
                XCTAssertEqual(c.box.width, layout.columns[0].box.width)
                if i > 0 { XCTAssertGreaterThan(c.box.x, layout.columns[i - 1].box.maxX, "\(name) column \(i)") }
                XCTAssertTrue(c.box.contains(c.label.rect, margin: 4), "\(name): period \(i)'s label leaves its box")
                problems(LayoutChecks.fits("\(name) period \(i)", c.label, maxWidth: c.box.width - 2 * TimelineDiagram.cardInset))
                boxes.append(("period \(i)", c.box))
                // Events: in order under their period, inside the column, each label inside its card.
                XCTAssertEqual(c.cards.count, t.periods[i].events.count)
                var previous = c.box.maxY
                for (k, card) in c.cards.enumerated() {
                    XCTAssertGreaterThan(card.box.y, previous, "\(name) period \(i) event \(k) out of order")
                    previous = card.box.maxY
                    XCTAssertEqual(card.box.x, c.box.x)
                    XCTAssertEqual(card.box.width, c.box.width)
                    XCTAssertTrue(card.box.contains(card.text.rect, margin: 4), "\(name) period \(i) event \(k): text leaves its card")
                    problems(LayoutChecks.fits("\(name) period \(i) event \(k)", card.text, maxWidth: c.box.width - 2 * TimelineDiagram.cardInset))
                    XCTAssertLessThanOrEqual(card.text.lines.count, TimelineDiagram.maxEventLines)
                    boxes.append(("period \(i) event \(k)", card.box))
                }
            }
            for band in layout.bands {
                // A band covers exactly its periods' columns and holds its name.
                let members = layout.columns.filter { t.periods[$0.period].section == band.section }
                XCTAssertEqual(band.box.x, members.first!.box.x, accuracy: 0.01)
                XCTAssertEqual(band.box.maxX, members.last!.box.maxX, accuracy: 0.01)
                XCTAssertTrue(band.box.contains(band.name.rect, margin: 2), "\(name): section \(band.section)'s name leaves its band")
                boxes.append(("section \(band.section)", band.box))
            }
            problems(LayoutChecks.overlaps(boxes).map { "\(name): \($0)" })
            problems(LayoutChecks.inside(boxes, width: layout.width, height: layout.height).map { "\(name): \($0)" })
            problems(LayoutChecks.inkInsideViewBox(try DiagramFixtures.svg(fixture.source)).map { "\(name): \($0)" })
        }
    }

    func testLongEventsWrapAndWideTimelinesGrow() throws {
        let edge = TimelineDiagram.layout(try parse(try DiagramFixtures.named("timeline-edge").source))
        let long = edge.columns[3].cards[0].text.lines
        XCTAssertEqual(long.count, TimelineDiagram.maxEventLines)
        XCTAssertTrue(long.last!.hasSuffix("…"), "\(long)")
        XCTAssertEqual(edge.columns[4].label.lines, ["July", "and August"])
        let wide = TimelineDiagram.layout(try parse(try DiagramFixtures.named("timeline-wide").source))
        XCTAssertEqual(wide.columns.count, 14)
        XCTAssertGreaterThanOrEqual(wide.width, 14 * TimelineDiagram.minColumn)
    }

    func testColours() throws {
        let theme = ResolvedTheme(.zincLight)
        func boxFills(_ svg: String) -> [String] {
            SVGScan.tokens(svg).tags.filter { $0.name == "rect" && $0.attributes.contains { $0 == ("rx", "6") } }
                .compactMap { $0.attributes.first { $0.0 == "fill" }?.1 }
        }
        // Without sections each period takes the next series colour.
        let basic = boxFills(try DiagramFixtures.svg(try DiagramFixtures.named("timeline-basic").source))
        XCTAssertEqual(basic, (0..<4).map { theme.series($0).hex })
        // With sections: the bands in their tints, the periods of a section in its colour; before the first section
        // a period is neutral.
        let edge = boxFills(try DiagramFixtures.svg(try DiagramFixtures.named("timeline-edge").source))
        XCTAssertEqual(edge, [theme.seriesFill(0).hex, theme.seriesFill(1).hex, theme.groupHeader.hex,
                              theme.series(0).hex, theme.series(0).hex, theme.series(1).hex, theme.series(1).hex])
        // Period labels are black or white on their fill.
        let svg = try DiagramFixtures.svg(try DiagramFixtures.named("timeline-basic").source, .zincDark)
        let r = ResolvedTheme(.zincDark)
        let fills = Set(SVGScan.tokens(svg).tags.filter { $0.name == "text" }.compactMap { $0.attributes.first { $0.0 == "fill" }?.1 })
        XCTAssertTrue(fills.subtracting([r.text.hex]).isSubset(of: ["#000000", "#ffffff"]), "\(fills)")
    }

    func problems(_ list: [String], file: StaticString = #filePath, line: UInt = #line) {
        for p in list.prefix(10) { XCTFail(p, file: file, line: line) }
    }
}

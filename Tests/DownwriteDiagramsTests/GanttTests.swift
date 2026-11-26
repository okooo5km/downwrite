import XCTest
@testable import DownwriteDiagrams

/// Gantt charts (spec R3, R8, R10b; plan D9, step 8): dates, the parser on its model, the layout rules on every gantt
/// fixture, and the looks of done, active, crit and milestone tasks.
final class GanttTests: XCTestCase {
    func parse(_ source: String) throws -> GanttChart {
        guard case .body(let b) = Preamble.read(source) else { throw NSError(domain: "GanttTests", code: 1) }
        return try Gantt.parse(b)
    }

    static func fixtures() throws -> [DiagramFixtures.Fixture] {
        try DiagramFixtures.all().filter { $0.name.hasPrefix("gantt-") || $0.name == "hostile-gantt" }
    }

    static let day = Gantt.minutesPerDay

    func minutes(_ y: Int, _ m: Int, _ d: Int, _ h: Int = 0, _ min: Int = 0) -> Int {
        Gantt.days(year: y, month: m, day: d) * Self.day + h * 60 + min
    }

    // MARK: Dates

    func testDayNumbers() {
        XCTAssertEqual(Gantt.days(year: 1970, month: 1, day: 1), 0)
        XCTAssertEqual(Gantt.days(year: 2000, month: 3, day: 1), 11_017)
        XCTAssertEqual(Gantt.days(year: 1969, month: 12, day: 31), -1)
        XCTAssertEqual(Gantt.days(year: 2024, month: 12, day: 31) - Gantt.days(year: 2024, month: 1, day: 1), 365, "2024 is a leap year")
        XCTAssertEqual(Gantt.daysInMonth(2023, 2), 28)
        XCTAssertEqual(Gantt.daysInMonth(2024, 2), 29)
        XCTAssertEqual(Gantt.daysInMonth(1900, 2), 28)
        XCTAssertEqual(Gantt.daysInMonth(2000, 2), 29)
        // Round trip over 1600–2400, and the weekday of known dates.
        for z in stride(from: -135_000, through: 157_000, by: 97) {
            let c = Gantt.civil(z)
            XCTAssertEqual(Gantt.days(year: c.year, month: c.month, day: c.day), z)
        }
        XCTAssertEqual(Gantt.weekday(Gantt.days(year: 2024, month: 5, day: 3)), 5, "2024-05-03 is a Friday")
        XCTAssertEqual(Gantt.weekday(Gantt.days(year: 1969, month: 12, day: 28)), 0, "a Sunday before the epoch")
    }

    func testDateFormatsDurationsAndAxisFormats() {
        XCTAssertEqual(Gantt.parseDate("2024-05-03", format: "YYYY-MM-DD"), minutes(2024, 5, 3))
        XCTAssertEqual(Gantt.parseDate("2024-5-3", format: "YYYY-MM-DD"), minutes(2024, 5, 3))
        XCTAssertEqual(Gantt.parseDate("03/05/2024 14:30", format: "DD/MM/YYYY HH:mm"), minutes(2024, 5, 3, 14, 30))
        XCTAssertNil(Gantt.parseDate("2023-02-29", format: "YYYY-MM-DD"))
        XCTAssertNil(Gantt.parseDate("2024-05-03x", format: "YYYY-MM-DD"))
        XCTAssertNil(Gantt.parseDate("24-05-03", format: "YYYY-MM-DD"))
        XCTAssertNil(Gantt.parseDate("2024-05-03 25:00", format: "YYYY-MM-DD HH:mm"))
        XCTAssertEqual(Gantt.parseDuration("30m"), 30)
        XCTAssertEqual(Gantt.parseDuration("2h"), 120)
        XCTAssertEqual(Gantt.parseDuration("1.5d"), 2_160)
        XCTAssertEqual(Gantt.parseDuration("2w"), 20_160)
        XCTAssertNil(Gantt.parseDuration("3x"))
        XCTAssertNil(Gantt.parseDuration("-3d"))
        XCTAssertNil(Gantt.parseDuration("99999999w"))
        let t = minutes(2024, 3, 7, 9, 5)
        XCTAssertEqual(Gantt.format(t, "%Y-%m-%d"), "2024-03-07")
        XCTAssertEqual(Gantt.format(t, "%b %e"), "Mar 7")
        XCTAssertEqual(Gantt.format(t, "%H:%M"), "09:05")
        XCTAssertEqual(Gantt.format(t, "%d.%m. %% %q"), "07.03. % %q")
    }

    // MARK: Parser

    func testBasic() throws {
        let chart = try parse(try DiagramFixtures.named("gantt-basic").source)
        XCTAssertEqual(chart.title, "A Gantt Diagram")
        XCTAssertEqual(chart.sections, ["Section", "Another"])
        XCTAssertEqual(chart.tasks.map(\.name), ["A task", "Another task", "Task in Another", "another task"])
        XCTAssertEqual(chart.tasks.map(\.section), [0, 0, 1, 1])
        XCTAssertEqual(chart.tasks[0].start, minutes(2014, 1, 1))
        XCTAssertEqual(chart.tasks[0].end, minutes(2014, 1, 31))
        XCTAssertEqual(chart.tasks[1].start, minutes(2014, 1, 31), "after a1")
        XCTAssertEqual(chart.tasks[1].end, minutes(2014, 2, 20))
        XCTAssertEqual(chart.tasks[2].start, minutes(2014, 1, 12))
        XCTAssertEqual(chart.tasks[3].start, minutes(2014, 1, 24), "one item: starts where the previous task ends")
        XCTAssertEqual(chart.tasks[3].end, minutes(2014, 2, 17))
    }

    func testTagsMilestonesAndIds() throws {
        let chart = try parse(try DiagramFixtures.named("gantt-title").source)
        XCTAssertEqual(chart.axisFormat, "%b %e")
        let byName = Dictionary(uniqueKeysWithValues: chart.tasks.map { ($0.name, $0) })
        XCTAssertTrue(byName["Research"]!.done)
        XCTAssertTrue(byName["Visual design"]!.active)
        XCTAssertTrue(byName["Core engine"]!.crit)
        XCTAssertTrue(byName["Feature freeze"]!.milestone && byName["Feature freeze"]!.crit)
        XCTAssertEqual(byName["Feature freeze"]!.id, "m1")
        XCTAssertEqual(byName["Feature freeze"]!.start, byName["Plugins"]!.end)
        XCTAssertEqual(byName["Feature freeze"]!.end, byName["Feature freeze"]!.start)
        XCTAssertNil(byName["Launch"]!.id)
    }

    func testExcludesInclusiveEndsTimesAndForwardReferences() throws {
        let chart = try parse(try DiagramFixtures.named("gantt-edge").source)
        let t = Dictionary(uniqueKeysWithValues: chart.tasks.map { ($0.id!, $0) })
        // A fixed end date is not extended, and inclusiveEndDates adds the end day itself.
        XCTAssertEqual(t["w2"]!.end, minutes(2024, 5, 8))
        // 0.5 d from Monday 08:00, no excluded day inside.
        XCTAssertEqual(t["w3"]!.end, minutes(2024, 5, 6, 20))
        // `after w2 w3`, named before they are defined: the later end (w2). It starts on an excluded date (2024-05-08),
        // which pushes its one day out by one.
        XCTAssertEqual(t["w0"]!.start, minutes(2024, 5, 8))
        XCTAssertEqual(t["w0"]!.end, minutes(2024, 5, 10))
        // Three days from Friday 09:00 skip the weekend.
        XCTAssertEqual(t["w1"]!.end, minutes(2024, 5, 8, 9))
        // Two weeks (14 working days) after w1: the excluded Wednesday it starts on and six weekend days push it out.
        XCTAssertEqual(t["w4"]!.start, minutes(2024, 5, 8, 9))
        XCTAssertEqual(t["w4"]!.end, minutes(2024, 5, 29, 9))
        XCTAssertTrue(t["w4"]!.crit && t["w4"]!.active)
        XCTAssertEqual(t["w5"]!.end - t["w5"]!.start, 360)
        // Without the directive an end date is exclusive.
        let exclusive = try parse("gantt\n A :a, 2024-01-01, 2024-01-03")
        XCTAssertEqual(exclusive.tasks[0].end, minutes(2024, 1, 3))
        // Excludes separated by blanks as well as commas.
        let blanks = try parse("gantt\n excludes weekends 2024-01-03\n A :2024-01-01, 3d")
        XCTAssertEqual(blanks.tasks[0].end, minutes(2024, 1, 5))
    }

    func testBound() throws {
        func gantt(_ n: Int) -> String { "gantt\n A :2024-01-01, 1d\n" + (1..<n).map { "  T\($0) :1d" }.joined(separator: "\n") }
        if case .svg = NativeMermaid.render(gantt(500), theme: .zincLight) {} else { XCTFail("500 tasks are drawn") }
        XCTAssertEqual(NativeMermaid.render(gantt(501), theme: .zincLight), .syntaxError("Diagram is too large to draw"))
    }

    // MARK: Layout

    func testLayoutRules() throws {
        for fixture in try Self.fixtures() {
            let chart = try parse(fixture.source)
            let layout = Gantt.layout(chart)
            let name = fixture.name
            var boxes: [(String, DiagramRect)] = []
            if let t = layout.title {
                boxes.append(("title", t.rect))
                problems(LayoutChecks.fits("\(name) title", t, maxWidth: layout.width - 2 * Gantt.padding))
            }
            XCTAssertLessThanOrEqual(layout.plot.width, Gantt.maxPlot, name)
            XCTAssertGreaterThanOrEqual(layout.plot.width, Gantt.minPlot, name)
            for row in layout.rows {
                // The name fits the label column (left of the plot) and its row; the bar lies in the plot and its row.
                problems(LayoutChecks.fits("\(name) row \(row.task)", row.name, maxWidth: Gantt.labelMax))
                XCTAssertLessThanOrEqual(row.name.rect.maxX, layout.plot.x - Gantt.labelGap / 2, "\(name) row \(row.task)")
                XCTAssertTrue(row.band.contains(row.name.rect), "\(name) row \(row.task) name leaves its row")
                XCTAssertTrue(row.band.contains(row.bar), "\(name) row \(row.task) bar leaves its row")
                XCTAssertGreaterThanOrEqual(row.bar.x, layout.plot.x - 0.01, "\(name) row \(row.task)")
                XCTAssertLessThanOrEqual(row.bar.maxX, layout.plot.maxX + 0.01, "\(name) row \(row.task)")
                boxes.append(("row \(row.task)", row.band))
            }
            for (k, s) in layout.sections.enumerated() {
                problems(LayoutChecks.fits("\(name) section \(k)", s.name, maxWidth: s.band.width - 2 * Gantt.sectionInset))
                XCTAssertTrue(s.band.contains(s.name.rect), "\(name) section \(k)")
                boxes.append(("section \(k)", s.band))
            }
            XCTAssertGreaterThanOrEqual(layout.ticks.count, 2, "\(name) has fewer than two ticks")
            for (a, b) in zip(layout.ticks, layout.ticks.dropFirst()) {
                XCTAssertLessThan(a.x, b.x)
                XCTAssertLessThanOrEqual(a.label.rect.maxX + Gantt.tickGap, b.label.rect.x + 0.01, "\(name): tick labels too close")
            }
            for (k, tick) in layout.ticks.enumerated() {
                boxes.append(("tick \(k)", tick.label.rect))
                XCTAssertGreaterThanOrEqual(tick.x, layout.plot.x - 0.01)
                XCTAssertLessThanOrEqual(tick.x, layout.plot.maxX + 0.01)
            }
            let tickBoxes = boxes.filter { $0.0.hasPrefix("tick") }
            problems(LayoutChecks.overlaps(boxes.filter { !$0.0.hasPrefix("tick") }, inset: 0.5).map { "\(name): \($0)" })
            for t in tickBoxes { XCTAssertGreaterThanOrEqual(t.1.y, layout.plot.maxY - 0.01, "\(name): \(t.0) is in the plot") }
            problems(LayoutChecks.inside(boxes, width: layout.width, height: layout.height).map { "\(name): \($0)" })
            problems(LayoutChecks.inkInsideViewBox(try DiagramFixtures.svg(fixture.source)).map { "\(name): \($0)" })
            // Rows in source order, one per task, sections above their tasks.
            XCTAssertEqual(layout.rows.map(\.task), Array(0..<chart.tasks.count), name)
            XCTAssertEqual(layout.sections.count, chart.sections.count, name)
        }
    }

    func testBarsFollowTime() throws {
        let chart = try parse(try DiagramFixtures.named("gantt-basic").source)
        let layout = Gantt.layout(chart)
        let lo = Double(chart.tasks.map(\.start).min()!), hi = Double(chart.tasks.map(\.end).max()!)
        XCTAssertEqual(layout.lo, Int(lo))
        XCTAssertEqual(layout.hi, Int(hi))
        XCTAssertEqual(layout.x0, layout.plot.x + Gantt.plotInset)
        XCTAssertEqual(layout.x1, layout.plot.maxX - Gantt.plotInset)
        func x(_ t: Double) -> Double { layout.x0 + (t - lo) / (hi - lo) * (layout.x1 - layout.x0) }
        for (row, task) in zip(layout.rows, chart.tasks) {
            let x0 = x(Double(task.start))
            let x1 = x(Double(task.end))
            XCTAssertEqual(row.bar.x, x0, accuracy: 0.01)
            XCTAssertEqual(row.bar.maxX, x1, accuracy: 0.01)
        }
        // Ticks name their time in the axis format: the default is %Y-%m-%d, at midnight.
        for tick in layout.ticks {
            let label = tick.label.lines[0]
            let parts = label.split(separator: "-").compactMap { Int($0) }
            XCTAssertEqual(parts.count, 3, label)
            let t = Double(minutes(parts[0], parts[1], parts[2]))
            XCTAssertEqual(x(t), tick.x, accuracy: 0.01, label)
        }
        // The year chart is capped at the widest plot and ticks by month.
        let year = Gantt.layout(try parse(try DiagramFixtures.named("gantt-large").source))
        XCTAssertEqual(year.plot.width, Gantt.maxPlot)
        XCTAssertTrue(year.ticks.allSatisfy { $0.label.lines[0].hasSuffix("2025") || $0.label.lines[0].hasSuffix("2026") }, "\(year.ticks.map(\.label.lines))")
        let hours = Gantt.layout(try parse(try DiagramFixtures.named("gantt-hours").source))
        XCTAssertTrue(hours.ticks.allSatisfy { $0.label.lines[0].hasSuffix(":00") || $0.label.lines[0].hasSuffix(":30") }, "\(hours.ticks.map(\.label.lines))")
    }

    func testLooks() throws {
        let theme = ResolvedTheme(.zincLight)
        let svg = try DiagramFixtures.svg(try DiagramFixtures.named("gantt-title").source)
        let tags = SVGScan.tokens(svg).tags
        func attrs(_ t: SVGScan.Tag) -> [String: String] { Dictionary(t.attributes, uniquingKeysWith: { a, _ in a }) }
        let bars = tags.filter { $0.name == "rect" && attrs($0)["rx"] == SVGWriter.number(Gantt.barRadius) }.map(attrs)
        let diamonds = tags.filter { $0.name == "polygon" }.map(attrs)
        XCTAssertEqual(bars.count, 6)
        XCTAssertEqual(diamonds.count, 2, "two milestones")
        for d in diamonds { XCTAssertEqual(d["points"]?.split(separator: " ").count, 4) }
        // Research, Wireframes: done (neutral greys); Visual design: active (filled); Core engine: crit (2 pt, series 3).
        XCTAssertEqual(bars[0]["fill"], theme.innerStroke.hex)
        XCTAssertEqual(bars[1]["fill"], theme.innerStroke.hex)
        XCTAssertEqual(bars[2]["fill"], theme.series(0).hex)
        XCTAssertEqual(bars[3]["stroke"], theme.series(3).hex)
        XCTAssertEqual(bars[3]["stroke-width"], "2")
        XCTAssertEqual(bars[3]["fill"], theme.seriesFill(1).hex, "a plain bar in the second section: its 25 % tint")
        XCTAssertEqual(bars[4]["stroke"], theme.series(1).hex)
        XCTAssertEqual(bars[5]["fill"], theme.seriesFill(2).hex)
        XCTAssertEqual(diamonds[0]["stroke"], theme.series(3).hex, "a crit milestone")
        // Section bands are group headers; tick labels are muted; there is a dot grid.
        XCTAssertEqual(tags.filter { $0.name == "rect" && attrs($0)["fill"] == theme.groupHeader.hex }.count, 3)
        XCTAssertGreaterThan(tags.filter { $0.name == "circle" && attrs($0)["opacity"] == "0.65" }.count, 50)
    }

    func problems(_ list: [String], file: StaticString = #filePath, line: UInt = #line) {
        for p in list.prefix(10) { XCTFail(p, file: file, line: line) }
    }
}

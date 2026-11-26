import Foundation

// Gantt charts (spec R3, R10b, "The four new types: accepted syntax"; plan D9).
//
// Accepted: `title`, `dateFormat` (tokens `YYYY MM DD HH mm`, anything else literal; default `YYYY-MM-DD`),
// `axisFormat` (`%Y %m %d %b %e %H %M %%`, anything else literal; default `%Y-%m-%d`), `excludes` with `weekends` and
// dates, `section`, `inclusiveEndDates`, and tasks `name : [crit,] [done|active,] [milestone,] [id,] [start,] end`, where
// start is a date or `after id [id…]` and end a date or a duration (`30m`, `2h`, `3d`, `1w`, decimals allowed). As in
// Mermaid, one item after the tags is the end (the task starts where the previous one ends), two are start and end,
// three are id, start and end. `todayMarker`, `tickInterval`, `weekday`, `click` and `includes` lines are read and
// ignored. Directives apply wherever they stand (they are read before the tasks). All dates are UTC, counted with a
// proleptic Gregorian day number written here (no `Calendar`, locale or time zone, R1); there is no today marker.
//
// Drawn in the library's language: a label column of task names (13/500), the time plot with the xychart dot grid and
// tick labels (11/400, muted) under it, a group-header band per section with its name (12/600, secondary text), bars
// with a 4 pt radius in the section's series colour (a 25 % tint with a 1 pt stroke), `done` in the neutral greys,
// `active` filled with the series colour, `crit` with a 2 pt border in the fourth series hue, milestones as diamonds.

struct GanttChart: Equatable {
    struct Task: Equatable {
        var name: String
        /// Index into `sections`, nil before the first `section` line.
        var section: Int?
        var id: String?
        var done = false, active = false, crit = false, milestone = false
        /// Minutes since 1970-01-01 00:00 UTC.
        var start: Int
        var end: Int
        var line: Int
    }
    var title: String?
    var sections: [String] = []
    var tasks: [Task] = []
    var axisFormat = "%Y-%m-%d"
}

struct GanttLayout {
    struct Row {
        var task: Int
        var name: TextBlock
        /// The bar, or the milestone diamond's bounding square.
        var bar: DiagramRect
        var colour: Int
        var done = false, active = false, crit = false, milestone = false
        /// The row's band, label column included.
        var band: DiagramRect
    }
    struct Section {
        var band: DiagramRect
        var name: TextBlock
    }
    struct Tick {
        var x: Double
        var label: TextBlock
    }
    var width: Double
    var height: Double
    var title: TextBlock?
    var plot: DiagramRect
    var rows: [Row]
    var sections: [Section]
    var ticks: [Tick]
    /// Grid dot spacing in the plot.
    var dotGap: (x: Double, y: Double)
    /// Time `lo` is drawn at `x0` and `hi` at `x1`, half a milestone inside the plot's edges.
    var lo: Int, hi: Int, x0: Double, x1: Double
}

enum Gantt {
    static let maxTasks = 500
    /// Longer charts are refused (and a task's day-by-day walk over excluded days stays bounded).
    static let maxSpanDays = 36_525

    static let padding = 22.0
    static let titleSize = 18.0, titleWeight = 600, titleGap = 18.0, maxTitleLines = 2
    static let labelSize = 13.0, labelWeight = 500, labelMax = 220.0, labelGap = 20.0
    static let sectionSize = 12.0, sectionWeight = 600, sectionHeight = 28.0, sectionInset = 12.0
    static let tickSize = 11.0, tickWeight = 400, tickGap = 14.0, tickRow = 26.0
    static let rowHeight = 28.0, barHeight = 16.0, barRadius = 4.0
    static let minPlot = 420.0, maxPlot = 900.0, pixelsPerDay = 28.0
    /// Time runs this far inside the plot's edges, so a milestone at either end stays in the plot.
    static let plotInset = barHeight / 2 + 2

    static func render(_ body: Preamble.Body, _ theme: DiagramTheme) throws -> String {
        svg(layout(try parse(body)), ResolvedTheme(theme))
    }

    // MARK: Dates (proleptic Gregorian, UTC)

    /// Days since 1970-01-01 (H. Hinnant's `days_from_civil`).
    static func days(year: Int, month: Int, day: Int) -> Int {
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = month > 2 ? month - 3 : month + 9
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146_097 + doe - 719_468
    }

    /// The civil date of a day number (`civil_from_days`).
    static func civil(_ z0: Int) -> (year: Int, month: Int, day: Int) {
        let z = z0 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let d = doy - (153 * mp + 2) / 5 + 1
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, d)
    }

    static func daysInMonth(_ year: Int, _ month: Int) -> Int {
        days(year: month == 12 ? year + 1 : year, month: month == 12 ? 1 : month + 1, day: 1) - days(year: year, month: month, day: 1)
    }

    /// 0 = Sunday … 6 = Saturday (1970-01-01 was a Thursday).
    static func weekday(_ day: Int) -> Int { ((day + 4) % 7 + 7) % 7 }

    static func floorDiv(_ a: Int, _ b: Int) -> Int { a >= 0 ? a / b : -((-a + b - 1) / b) }

    static let minutesPerDay = 1_440

    /// A date written in `format` (`YYYY MM DD HH mm` read as numbers, everything else matched literally), as minutes
    /// since the epoch; nil if it does not match or names a day that does not exist.
    static func parseDate(_ text: String, format: String) -> Int? {
        let s = Array(text), f = Array(format)
        var i = 0, j = 0
        var year: Int?, month = 1, day = 1, hour = 0, minute = 0
        func number(maxDigits: Int, minDigits: Int) -> Int? {
            var k = i, v = 0
            while k < s.count, k - i < maxDigits, let d = s[k].wholeNumberValue, s[k].isASCII { v = v * 10 + d; k += 1 }
            guard k - i >= minDigits else { return nil }
            i = k
            return v
        }
        while j < f.count {
            let rest = String(f[j..<min(f.count, j + 4)])
            if rest.hasPrefix("YYYY") {
                guard let v = number(maxDigits: 4, minDigits: 4) else { return nil }
                year = v; j += 4
            } else if rest.hasPrefix("MM") || rest.hasPrefix("DD") || rest.hasPrefix("HH") || rest.hasPrefix("mm") {
                guard let v = number(maxDigits: 2, minDigits: 1) else { return nil }
                switch rest.prefix(2) {
                case "MM": month = v
                case "DD": day = v
                case "HH": hour = v
                default: minute = v
                }
                j += 2
            } else {
                guard i < s.count, s[i] == f[j] else { return nil }
                i += 1; j += 1
            }
        }
        guard i == s.count, let year, (1...12).contains(month), (1...daysInMonth(year, month)).contains(day),
              (0...23).contains(hour), (0...59).contains(minute) else { return nil }
        return days(year: year, month: month, day: day) * minutesPerDay + hour * 60 + minute
    }

    /// `30m`, `2h`, `3d`, `1.5w`: minutes, rounded to the nearest minute; nil for anything else.
    static func parseDuration(_ text: String) -> Int? {
        guard let unit = text.last, let factor = ["m": 1.0, "h": 60, "d": 1_440, "w": 10_080][unit] else { return nil }
        guard let v = Pie.decimal(String(text.dropLast())) else { return nil }
        let minutes = (v * factor).rounded()
        guard minutes.isFinite, minutes <= Double(maxSpanDays * minutesPerDay) else { return nil }
        return Int(minutes)
    }

    /// The axis label of a time in `format` (`%Y %m %d %b %e %H %M %%`; any other character is written as it is).
    static func format(_ minutes: Int, _ format: String) -> String {
        let day = floorDiv(minutes, minutesPerDay)
        let (y, m, d) = civil(day)
        let minuteOfDay = minutes - day * minutesPerDay
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        func two(_ v: Int) -> String { v < 10 ? "0" + String(v) : String(v) }
        var out = ""
        var chars = format.makeIterator()
        while let c = chars.next() {
            guard c == "%" else { out.append(c); continue }
            guard let code = chars.next() else { out.append("%"); break }
            switch code {
            case "Y": out += String(y)
            case "m": out += two(m)
            case "d": out += two(d)
            case "e": out += String(d)
            case "b": out += months[m - 1]
            case "H": out += two(minuteOfDay / 60)
            case "M": out += two(minuteOfDay % 60)
            case "%": out += "%"
            default: out.append("%"); out.append(code)
            }
        }
        return out
    }

    // MARK: Parsing

    struct RawTask {
        var name: String
        var section: Int?
        var id: String?
        var done = false, active = false, crit = false, milestone = false
        enum Start { case previous, date(Int), after([String]) }
        var start: Start
        enum End { case date(Int), duration(Int) }
        var end: End
        var line: Int
    }

    static func parse(_ body: Preamble.Body) throws -> GanttChart {
        let source = SourceLines(body)
        guard let head = source.lines.first else { throw DiagramSyntaxError(message: "The diagram is empty") }
        if head.text.count > 5 {
            throw DiagramSyntaxError.at(head.number, "unexpected \(DiagramSyntaxError.quote(String(head.text.dropFirst(5)))) after gantt")
        }
        var chart = GanttChart()
        var dateFormat = "YYYY-MM-DD"
        var excludeLines: [SourceLines.Line] = []
        var inclusiveEnds = false
        var taskLines: [(SourceLines.Line, Int?)] = []
        var section: Int?
        func value(_ t: String, after keyword: String) -> String {
            String(t.dropFirst(keyword.count)).trimmingCharacters(in: .whitespaces)
        }
        func starts(_ t: String, _ keyword: String) -> Bool {
            t == keyword || t.hasPrefix(keyword + " ") || t.hasPrefix(keyword + "\t")
        }
        // Directives first (Mermaid applies them to every task wherever they stand), tasks in order.
        for line in source.lines.dropFirst() {
            let t = line.text
            if starts(t, "title") {
                let v = value(t, after: "title"); chart.title = v.isEmpty ? nil : v
            } else if starts(t, "dateFormat") {
                let v = value(t, after: "dateFormat")
                guard v.contains("YYYY") else { throw DiagramSyntaxError.at(line.number, "the date format needs a year (YYYY)") }
                dateFormat = v
            } else if starts(t, "axisFormat") {
                let v = value(t, after: "axisFormat")
                if !v.isEmpty { chart.axisFormat = v }
            } else if starts(t, "excludes") {
                excludeLines.append(line)
            } else if t == "inclusiveEndDates" {
                inclusiveEnds = true
            } else if ["todayMarker", "tickInterval", "weekday", "click", "includes"].contains(where: { starts(t, $0) }) {
                continue
            } else if starts(t, "section") {
                chart.sections.append(value(t, after: "section"))
                if chart.sections.count > maxTasks { throw NativeMermaid.Limit.exceeded }
                section = chart.sections.count - 1
            } else if t.contains(":") {
                taskLines.append((line, section))
                if taskLines.count > maxTasks { throw NativeMermaid.Limit.exceeded }
            } else {
                throw DiagramSyntaxError.at(line.number, "cannot read \(DiagramSyntaxError.quote(t))")
            }
        }
        if taskLines.isEmpty { throw DiagramSyntaxError(message: "A gantt chart needs at least one task") }

        // Excluded days.
        var weekends = false
        var excludedDays = Set<Int>()
        for line in excludeLines {
            // Items are separated by commas; a comma-free run is also split at blanks unless it is one date (a date
            // format may contain a blank).
            for piece in value(line.text, after: "excludes").split(separator: ",") {
                let item = piece.trimmingCharacters(in: .whitespaces)
                let words = parseDate(item, format: dateFormat) != nil
                    ? [item] : item.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                for word in words {
                    if word.lowercased() == "weekends" { weekends = true; continue }
                    guard let m = parseDate(word, format: dateFormat) else {
                        throw DiagramSyntaxError.at(line.number, "\(DiagramSyntaxError.quote(word)) is neither weekends nor a date in the format \(dateFormat)")
                    }
                    excludedDays.insert(floorDiv(m, minutesPerDay))
                }
            }
        }

        // Tasks as written.
        var raw: [RawTask] = []
        for (line, section) in taskLines {
            let t = line.text
            let colon = t.firstIndex(of: ":")!
            let name = t[..<colon].trimmingCharacters(in: .whitespaces)
            var items = t[t.index(after: colon)...].split(separator: ",", omittingEmptySubsequences: false)
                .map { $0.trimmingCharacters(in: .whitespaces) }
            var task = RawTask(name: name, section: section, start: .previous, end: .duration(0), line: line.number)
            while let first = items.first, ["done", "active", "crit", "milestone"].contains(first) {
                switch first {
                case "done": task.done = true
                case "active": task.active = true
                case "crit": task.crit = true
                default: task.milestone = true
                }
                items.removeFirst()
            }
            func date(_ s: String) throws -> Int {
                guard let m = parseDate(s, format: dateFormat) else {
                    throw DiagramSyntaxError.at(line.number, "\(DiagramSyntaxError.quote(s)) is not a date in the format \(dateFormat)")
                }
                return m
            }
            func start(_ s: String) throws -> RawTask.Start {
                if s.hasPrefix("after ") || s.hasPrefix("after\t") {
                    let ids = s.dropFirst(5).split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
                    if ids.isEmpty { throw DiagramSyntaxError.at(line.number, "after needs a task id") }
                    return .after(ids)
                }
                return .date(try date(s))
            }
            func end(_ s: String) throws -> RawTask.End {
                if let d = parseDuration(s) { return .duration(d) }
                guard let m = parseDate(s, format: dateFormat) else {
                    throw DiagramSyntaxError.at(line.number, "\(DiagramSyntaxError.quote(s)) is neither a duration nor a date in the format \(dateFormat)")
                }
                return .date(inclusiveEnds ? m + minutesPerDay : m)
            }
            switch items.count {
            case 1 where !items[0].isEmpty:
                task.end = try end(items[0])
            case 2:
                task.start = try start(items[0])
                task.end = try end(items[1])
            case 3 where !items[0].isEmpty:
                task.id = items[0]
                task.start = try start(items[1])
                task.end = try end(items[2])
            default:
                throw DiagramSyntaxError.at(line.number, "expected name : [tags,] [id,] [start,] end or duration")
            }
            raw.append(task)
        }

        // Resolve starts: a date, the previous task's end, or the latest end of the `after` ids (which may come later
        // in the source). Repeated passes until nothing changes; what is left names an unknown id or a cycle.
        var ids: [String: Int] = [:]
        for (i, t) in raw.enumerated() { if let id = t.id, ids[id] == nil { ids[id] = i } }
        for t in raw {
            if case .after(let names) = t.start, let missing = names.first(where: { ids[$0] == nil }) {
                throw DiagramSyntaxError.at(t.line, "no task has the id \(DiagramSyntaxError.quote(missing))")
            }
        }
        var ends = [Int?](repeating: nil, count: raw.count)
        var starts = [Int?](repeating: nil, count: raw.count)
        func isExcluded(_ day: Int) -> Bool {
            (weekends && (weekday(day) == 0 || weekday(day) == 6)) || excludedDays.contains(day)
        }
        var progress = true
        while progress {
            progress = false
            for (i, t) in raw.enumerated() where ends[i] == nil {
                var s: Int?
                switch t.start {
                case .date(let m): s = m
                case .previous:
                    if i == 0 { throw DiagramSyntaxError.at(t.line, "the first task needs a start date") }
                    s = ends[i - 1]
                case .after(let names):
                    let found = names.compactMap { ends[ids[$0]!] }
                    if found.count == names.count { s = found.max() }
                }
                guard let start = s else { continue }
                var end: Int
                switch t.end {
                case .date(let m): end = m
                case .duration(let d):
                    end = start + d
                    if weekends || !excludedDays.isEmpty {
                        // Every excluded day inside the task pushes its end out by a day (as Mermaid does).
                        var day = start
                        var steps = 0
                        while day < end, steps < 2 * maxSpanDays + excludedDays.count {
                            if isExcluded(floorDiv(day, minutesPerDay)) { end += minutesPerDay }
                            day += minutesPerDay
                            steps += 1
                        }
                    }
                }
                if end < start { throw DiagramSyntaxError.at(t.line, "the task ends before it starts") }
                starts[i] = start
                ends[i] = end
                progress = true
            }
        }
        if let i = ends.firstIndex(where: { $0 == nil }) {
            throw DiagramSyntaxError.at(raw[i].line, "the task's start depends on itself")
        }
        for (i, t) in raw.enumerated() {
            chart.tasks.append(GanttChart.Task(name: t.name, section: t.section, id: t.id, done: t.done, active: t.active,
                                               crit: t.crit, milestone: t.milestone, start: starts[i]!, end: ends[i]!, line: t.line))
        }
        let lo = chart.tasks.map(\.start).min()!, hi = chart.tasks.map(\.end).max()!
        if hi - lo > maxSpanDays * minutesPerDay { throw DiagramSyntaxError(message: "The gantt chart spans more than 100 years") }
        return chart
    }

    // MARK: Layout

    /// Tick steps in minutes; 0 marks months and years, given in `monthSteps`.
    static let minuteSteps = [1, 5, 15, 30, 60, 180, 360, 720, 1_440, 2_880, 10_080]
    static let monthSteps = [1, 2, 3, 6, 12, 24, 60, 120, 240, 600, 1_200]

    static func layout(_ chart: GanttChart) -> GanttLayout {
        var lo = chart.tasks.map(\.start).min() ?? 0
        var hi = chart.tasks.map(\.end).max() ?? minutesPerDay
        if hi <= lo { lo -= minutesPerDay / 2; hi += minutesPerDay / 2 }
        let spanDays = Double(hi - lo) / Double(minutesPerDay)
        let plotWidth = min(maxPlot, max(minPlot, spanDays * pixelsPerDay))

        // The label column: task names on one line, cut at `labelMax`.
        let names = chart.tasks.map {
            TextFit.truncate(TextFit.hardLines($0.name).joined(separator: " "), maxWidth: labelMax, size: labelSize, weight: labelWeight)
        }
        let sectionNames = chart.sections.map {
            TextFit.truncate(TextFit.hardLines($0).joined(separator: " "), maxWidth: labelMax + labelGap + plotWidth - 2 * sectionInset,
                             size: sectionSize, weight: sectionWeight)
        }
        let column = names.map { TextFit.width($0, size: labelSize, weight: labelWeight) }.max() ?? 0
        let plotX = padding + column + labelGap
        let width = plotX + plotWidth + padding

        var y = padding
        var title: TextBlock?
        if let t = chart.title {
            var block = TextBlock(lines: TextFit.wrap(t, maxWidth: width - 2 * padding, size: titleSize, weight: titleWeight,
                                                      maxLines: maxTitleLines),
                                  x: width / 2, y: 0, size: titleSize, weight: titleWeight)
            block.y = y + block.height / 2
            title = block
            y += block.height + titleGap
        }
        let plotTop = y
        let x0 = plotX + plotInset, x1 = plotX + plotWidth - plotInset
        func xOf(_ m: Int) -> Double { x0 + Double(m - lo) / Double(hi - lo) * (x1 - x0) }

        // Colour per section: unsectioned tasks take the first series colour, sections the next ones.
        let unsectioned = chart.tasks.contains { $0.section == nil }
        var rows: [GanttLayout.Row] = []
        var sections: [GanttLayout.Section] = []
        var nextSection = 0
        func sectionBand(_ k: Int) {
            let band = DiagramRect(x: padding, y: y, width: width - 2 * padding, height: sectionHeight)
            sections.append(GanttLayout.Section(band: band, name: TextBlock(
                lines: [sectionNames[k]], x: padding + sectionInset, y: y + sectionHeight / 2,
                size: sectionSize, weight: sectionWeight, anchor: .start)))
            y += sectionHeight
        }
        for (i, task) in chart.tasks.enumerated() {
            // A section's band stands above its first task; sections without tasks get theirs in order too.
            if let s = task.section, s >= nextSection {
                for k in nextSection...s { sectionBand(k) }
                nextSection = s + 1
            }
            let colour = (task.section ?? -1) + (unsectioned ? 1 : 0)
            let centre = y + rowHeight / 2
            var bar: DiagramRect
            if task.milestone {
                let mid = (xOf(task.start) + xOf(task.end)) / 2
                bar = DiagramRect(x: mid - barHeight / 2, y: centre - barHeight / 2, width: barHeight, height: barHeight)
            } else {
                let x0 = xOf(task.start)
                bar = DiagramRect(x: x0, y: centre - barHeight / 2, width: max(1, xOf(task.end) - x0), height: barHeight)
            }
            rows.append(GanttLayout.Row(
                task: i,
                name: TextBlock(lines: [names[i]], x: padding, y: centre, size: labelSize, weight: labelWeight, anchor: .start),
                bar: bar, colour: max(0, colour), done: task.done, active: task.active, crit: task.crit,
                milestone: task.milestone, band: DiagramRect(x: padding, y: y, width: width - 2 * padding, height: rowHeight)))
            y += rowHeight
        }
        // Sections after the last task (no tasks of their own).
        if nextSection < chart.sections.count { for k in nextSection..<chart.sections.count { sectionBand(k) } }
        let plot = DiagramRect(x: plotX, y: plotTop, width: plotWidth, height: y - plotTop)

        // Ticks: the smallest step whose labels keep `tickGap` apart.
        let ticks = self.ticks(lo: lo, hi: hi, plot: plot, format: chart.axisFormat, xOf: xOf, width: width)
        let height = y + tickRow + padding
        let gap = ticks.count > 1 ? ticks[1].x - ticks[0].x : plotWidth / 6
        let dotX = gap / Double(max(1, Int((gap / 20).rounded())))
        return GanttLayout(width: width, height: height, title: title, plot: plot, rows: rows, sections: sections,
                           ticks: ticks, dotGap: (dotX.isFinite && dotX >= 4 ? dotX : 20, rowHeight / 2),
                           lo: lo, hi: hi, x0: x0, x1: x1)
    }

    /// Tick times from `lo` to `hi` at a step of `minutes`, or of `months` calendar months (on the first of a month whose
    /// number, counted from year 0, is a multiple of the step). Minute steps of a day and longer start at midnight;
    /// weeks on Mondays.
    static func tickTimes(lo: Int, hi: Int, minutes: Int?, months: Int?) -> [Int] {
        var out: [Int] = []
        if let step = minutes {
            var t: Int
            if step == 7 * minutesPerDay {
                var day = floorDiv(lo, minutesPerDay)
                if day * minutesPerDay < lo { day += 1 }
                t = (day + (8 - weekday(day)) % 7) * minutesPerDay
            } else {
                t = floorDiv(lo + step - 1, step) * step
            }
            while t <= hi, out.count < 200 { out.append(t); t += step }
        } else if let step = months {
            func monthStart(_ index: Int) -> Int {
                let year = floorDiv(index, 12)
                return days(year: year, month: index - year * 12 + 1, day: 1) * minutesPerDay
            }
            let (y, m, _) = civil(floorDiv(lo, minutesPerDay))
            var index = floorDiv(y * 12 + (m - 1) + step - 1, step) * step
            while monthStart(index) < lo { index += step }
            while out.count < 200, monthStart(index) <= hi {
                out.append(monthStart(index))
                index += step
            }
        }
        return out
    }

    static func ticks(lo: Int, hi: Int, plot: DiagramRect, format: String, xOf: (Int) -> Double,
                      width: Double) -> [GanttLayout.Tick] {
        let steps: [(Int?, Int?)] = minuteSteps.map { ($0, nil) } + monthSteps.map { (nil, $0) }
        var best: [GanttLayout.Tick] = []
        for (minutes, months) in steps {
            let times = tickTimes(lo: lo, hi: hi, minutes: minutes, months: months)
            if times.count > 60 { continue }
            var ticks: [GanttLayout.Tick] = []
            for t in times {
                let x = xOf(t)
                var label = TextBlock(lines: [self.format(t, format)], x: x, y: plot.maxY + tickRow / 2,
                                      size: tickSize, weight: tickWeight)
                // Keep the label inside the canvas.
                let r = label.rect
                if r.x < padding / 2 { label.x += padding / 2 - r.x }
                if r.maxX > width - padding / 2 { label.x -= r.maxX - (width - padding / 2) }
                ticks.append(GanttLayout.Tick(x: x, label: label))
            }
            let apart = zip(ticks, ticks.dropFirst()).allSatisfy { $0.label.rect.maxX + tickGap <= $1.label.rect.x }
            if apart, !ticks.isEmpty { return ticks }
            if best.isEmpty, !ticks.isEmpty { best = [ticks[0]] }
        }
        return best
    }

    // MARK: Writing

    static func svg(_ layout: GanttLayout, _ theme: ResolvedTheme) -> String {
        let n = SVGWriter.number
        var parts = [SVGWriter.openTag(width: layout.width, height: layout.height)]
        if let title = layout.title { parts.append(title.svg(fill: theme.text)) }

        // The dot grid over the plot (the xychart's: inner-stroke dots, r 1.5, opacity 0.65), columns from the first
        // tick, rows on the row boundaries and centres.
        let plot = layout.plot
        let dots = "fill=\"\(theme.innerStroke.svg)\" stroke=\"none\" opacity=\"0.65\""
        let gx = layout.dotGap.x, gy = layout.dotGap.y
        let anchor = layout.ticks.first?.x ?? plot.x
        let x0 = anchor - (((anchor - plot.x) / gx).rounded(.down)) * gx
        let columns = Int(((plot.maxX - x0) / gx).rounded(.down)) + 1
        let rowsOfDots = Int((plot.height / gy).rounded(.down)) + 1
        if columns > 0, rowsOfDots > 0, columns * rowsOfDots <= 12_000 {
            for r in 0..<rowsOfDots {
                for c in 0..<columns {
                    parts.append("<circle cx=\"\(n(x0 + Double(c) * gx))\" cy=\"\(n(plot.y + Double(r) * gy))\" r=\"1.5\" \(dots)/>")
                }
            }
        }

        // Section bands over the grid, with their names.
        for section in layout.sections {
            let b = section.band
            parts.append("<rect x=\"\(n(b.x))\" y=\"\(n(b.y))\" width=\"\(n(b.width))\" height=\"\(n(b.height))\" fill=\"\(theme.groupHeader.svg)\" stroke=\"\(theme.nodeStroke.svg)\" stroke-width=\"1\"/>")
            parts.append(section.name.svg(fill: theme.textSec))
        }

        // Rows: the name, then the bar or the diamond.
        let critStroke = theme.series(3)
        for row in layout.rows {
            parts.append(row.name.svg(fill: theme.text))
            let series = theme.series(row.colour)
            var fill = theme.seriesFill(row.colour), stroke = series
            if row.done { fill = theme.innerStroke; stroke = theme.nodeStroke }
            if row.active { fill = series; stroke = series }
            if row.milestone && !row.done && !row.active { fill = series }
            var strokeWidth = 1.0
            if row.crit { stroke = critStroke; strokeWidth = 2 }
            let attrs = "fill=\"\(fill.svg)\" stroke=\"\(stroke.svg)\" stroke-width=\"\(n(strokeWidth))\""
            let b = row.bar
            if row.milestone {
                let points = [(b.midX, b.y), (b.maxX, b.midY), (b.midX, b.maxY), (b.x, b.midY)]
                    .map { "\(n($0.0)),\(n($0.1))" }.joined(separator: " ")
                parts.append("<polygon points=\"\(points)\" \(attrs) stroke-linejoin=\"round\"/>")
            } else {
                let r = min(barRadius, b.width / 2)
                parts.append("<rect x=\"\(n(b.x))\" y=\"\(n(b.y))\" width=\"\(n(b.width))\" height=\"\(n(b.height))\" rx=\"\(n(r))\" \(attrs)/>")
            }
        }

        for tick in layout.ticks { parts.append(tick.label.svg(fill: theme.textMuted)) }
        parts.append("</svg>")
        return parts.joined(separator: "\n")
    }
}

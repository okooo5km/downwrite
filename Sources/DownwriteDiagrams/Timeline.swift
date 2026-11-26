import Foundation

// Timelines (spec R3, R10b, "The four new types: accepted syntax"; plan D9).
//
// Accepted: `title …`, `section …`, rows `period : event [: event…]` and continuation rows `: event [: event…]`, which
// add to the period above. A row needs its colon (a period alone is not in the subset).
//
// Drawn in the library's language: periods left to right in columns of one width (at least `minColumn`, so a wide
// timeline grows the canvas instead of squeezing), each a box filled with its series colour and labelled 13/500 in
// black or white; a 1 pt axis in the line colour through them; events stacked under their period as cards in the
// period's 25 % tint with a 1 pt stroke (13/400, wrapped, at most `maxEventLines` lines), joined to the period by a
// 1 pt stem; sections as bands in their tint over their periods, named 12/600. Without sections each period takes the
// next series colour; with sections the periods of a section share its colour, and periods before the first section
// are neutral (the group-header fill).

struct Timeline: Equatable {
    struct Period: Equatable {
        var label: String
        var section: Int?
        var events: [String]
        var line: Int
    }
    var title: String?
    var sections: [String] = []
    var periods: [Period] = []
}

struct TimelineLayout {
    struct Column {
        var period: Int
        /// Series colour index, nil for the neutral look.
        var colour: Int?
        var box: DiagramRect
        var label: TextBlock
        var cards: [(box: DiagramRect, text: TextBlock)]
    }
    struct Band {
        var section: Int
        var colour: Int
        var box: DiagramRect
        var name: TextBlock
    }
    var width: Double
    var height: Double
    var title: TextBlock?
    var columns: [Column]
    var bands: [Band]
    /// The axis through the period boxes.
    var axis: (x1: Double, x2: Double, y: Double)?
}

enum TimelineDiagram {
    static let maxEvents = 500
    static let maxPeriods = 500

    static let padding = 24.0
    static let titleSize = 18.0, titleWeight = 600, titleGap = 18.0
    static let minColumn = 150.0, maxColumn = 210.0, columnGap = 16.0
    static let bandHeight = 30.0, bandGap = 14.0, bandSize = 12.0, bandWeight = 600
    static let periodSize = 13.0, periodWeight = 500, periodPad = 9.0, maxPeriodLines = 2
    static let eventSize = 13.0, eventWeight = 400, eventPad = 8.0, cardInset = 12.0, maxEventLines = 6
    static let stemGap = 18.0, cardGap = 10.0

    static func render(_ body: Preamble.Body, _ theme: DiagramTheme) throws -> String {
        svg(layout(try parse(body)), ResolvedTheme(theme))
    }

    // MARK: Parsing

    static func parse(_ body: Preamble.Body) throws -> Timeline {
        let source = SourceLines(body)
        guard let head = source.lines.first else { throw DiagramSyntaxError(message: "The diagram is empty") }
        if head.text.count > 8 {
            throw DiagramSyntaxError.at(head.number, "unexpected \(DiagramSyntaxError.quote(String(head.text.dropFirst(8)))) after timeline")
        }
        var timeline = Timeline()
        var section: Int?
        var events = 0
        func starts(_ t: String, _ keyword: String) -> Bool {
            t == keyword || t.hasPrefix(keyword + " ") || t.hasPrefix(keyword + "\t")
        }
        for line in source.lines.dropFirst() {
            let t = line.text
            if starts(t, "title") {
                let v = String(t.dropFirst(5)).trimmingCharacters(in: .whitespaces)
                timeline.title = v.isEmpty ? nil : v
                continue
            }
            if starts(t, "section") {
                timeline.sections.append(String(t.dropFirst(7)).trimmingCharacters(in: .whitespaces))
                if timeline.sections.count > maxPeriods { throw NativeMermaid.Limit.exceeded }
                section = timeline.sections.count - 1
                continue
            }
            guard t.contains(":") else {
                throw DiagramSyntaxError.at(line.number, "expected period : event, found \(DiagramSyntaxError.quote(t))")
            }
            let parts = t.components(separatedBy: ":").map { $0.trimmingCharacters(in: .whitespaces) }
            let new = parts.dropFirst().filter { !$0.isEmpty }
            if parts[0].isEmpty {
                guard !timeline.periods.isEmpty else {
                    throw DiagramSyntaxError.at(line.number, "an event row (: event) needs a period above it")
                }
                timeline.periods[timeline.periods.count - 1].events += new
            } else {
                timeline.periods.append(Timeline.Period(label: parts[0], section: section, events: Array(new), line: line.number))
                if timeline.periods.count > maxPeriods { throw NativeMermaid.Limit.exceeded }
            }
            events += new.count
            if events > maxEvents { throw NativeMermaid.Limit.exceeded }
        }
        if timeline.periods.isEmpty { throw DiagramSyntaxError(message: "A timeline needs at least one period : event row") }
        return timeline
    }

    // MARK: Layout

    static func layout(_ timeline: Timeline) -> TimelineLayout {
        let periods = timeline.periods
        let hasSections = !timeline.sections.isEmpty
        // One column width for all: the widest single-line label or event, padded, within the bounds.
        var natural = 0.0
        for p in periods {
            natural = max(natural, TextFit.width(TextFit.hardLines(p.label).joined(separator: " "), size: periodSize, weight: periodWeight) + 2 * cardInset)
            for e in p.events {
                natural = max(natural, TextFit.width(TextFit.hardLines(e).joined(separator: " "), size: eventSize, weight: eventWeight) + 2 * cardInset)
            }
        }
        let column = min(maxColumn, max(minColumn, natural))
        let inner = column - 2 * cardInset
        let count = Double(periods.count)
        var width = 2 * padding + count * column + (count - 1) * columnGap
        var y = padding
        var title: TextBlock?
        if let t = timeline.title {
            let wide = TextFit.width(TextFit.hardLines(t).joined(separator: " "), size: titleSize, weight: titleWeight)
            width = max(width, min(wide, 640) + 2 * padding)
            var block = TextBlock(lines: TextFit.wrap(t, maxWidth: width - 2 * padding, size: titleSize, weight: titleWeight, maxLines: 2),
                                  x: width / 2, y: 0, size: titleSize, weight: titleWeight)
            block.y = y + block.height / 2
            title = block
            y += block.height + titleGap
        }
        // The columns are centred when the title makes the canvas wider.
        let left = (width - (count * column + (count - 1) * columnGap)) / 2
        func columnX(_ i: Int) -> Double { left + Double(i) * (column + columnGap) }

        // Section bands over their periods' columns.
        var bands: [TimelineLayout.Band] = []
        if hasSections {
            for (k, name) in timeline.sections.enumerated() {
                let members = periods.indices.filter { periods[$0].section == k }
                guard let first = members.first, let last = members.last else { continue }
                let box = DiagramRect(x: columnX(first), y: y, width: columnX(last) + column - columnX(first), height: bandHeight)
                let text = TextFit.truncate(TextFit.hardLines(name).joined(separator: " "), maxWidth: box.width - 2 * cardInset,
                                            size: bandSize, weight: bandWeight)
                bands.append(TimelineLayout.Band(section: k, colour: k, box: box,
                                                 name: TextBlock(lines: [text], x: box.midX, y: box.midY, size: bandSize, weight: bandWeight)))
            }
            y += bandHeight + bandGap
        }

        // Period boxes: one height for the row.
        let periodLines = periods.map {
            TextFit.wrap($0.label, maxWidth: inner, size: periodSize, weight: periodWeight, maxLines: maxPeriodLines)
        }
        let lineHeight = periodSize * original_src_text_metrics.LINE_HEIGHT_RATIO
        let boxHeight = Double(periodLines.map(\.count).max() ?? 1) * lineHeight + 2 * periodPad
        let rowTop = y
        y += boxHeight
        var columns: [TimelineLayout.Column] = []
        var bottom = y
        for (i, p) in periods.enumerated() {
            let x = columnX(i)
            let box = DiagramRect(x: x, y: rowTop, width: column, height: boxHeight)
            let colour: Int? = hasSections ? p.section : i
            var cards: [(DiagramRect, TextBlock)] = []
            var cy = y + stemGap
            for e in p.events {
                let lines = TextFit.wrap(e, maxWidth: inner, size: eventSize, weight: eventWeight, maxLines: maxEventLines)
                var text = TextBlock(lines: lines, x: x + cardInset, y: 0, size: eventSize, weight: eventWeight, anchor: .start)
                let h = text.height + 2 * eventPad
                text.y = cy + h / 2
                cards.append((DiagramRect(x: x, y: cy, width: column, height: h), text))
                cy += h + cardGap
            }
            bottom = max(bottom, cards.last.map { $0.0.maxY } ?? y)
            columns.append(TimelineLayout.Column(
                period: i, colour: colour, box: box,
                label: TextBlock(lines: periodLines[i], x: box.midX, y: box.midY, size: periodSize, weight: periodWeight),
                cards: cards))
        }
        let axis = periods.count > 1 ? (columns[0].box.midX, columns[columns.count - 1].box.midX, rowTop + boxHeight / 2) : nil
        return TimelineLayout(width: width, height: bottom + padding, title: title, columns: columns, bands: bands, axis: axis)
    }

    // MARK: Writing

    static func svg(_ layout: TimelineLayout, _ theme: ResolvedTheme) -> String {
        let n = SVGWriter.number
        var parts = [SVGWriter.openTag(width: layout.width, height: layout.height)]
        func rect(_ b: DiagramRect, rx: Double, fill: DiagramColor, stroke: DiagramColor) -> String {
            "<rect x=\"\(n(b.x))\" y=\"\(n(b.y))\" width=\"\(n(b.width))\" height=\"\(n(b.height))\" rx=\"\(n(rx))\" fill=\"\(fill.svg)\" stroke=\"\(stroke.svg)\" stroke-width=\"1\"/>"
        }
        func onTint(_ c: DiagramColor) -> DiagramColor {
            theme.theme.enforcesContrast ? ResolvedTheme.nudged(theme.text, against: [c], floor: ResolvedTheme.textFloor) : theme.text
        }
        if let title = layout.title { parts.append(title.svg(fill: theme.text)) }
        for band in layout.bands {
            let k = band.colour % DiagramResolvedColors.seriesCount
            parts.append(rect(band.box, rx: 6, fill: theme.seriesFill(k), stroke: theme.series(k)))
            parts.append(band.name.svg(fill: onTint(theme.seriesFill(k))))
        }
        if let axis = layout.axis {
            parts.append("<line x1=\"\(n(axis.x1))\" y1=\"\(n(axis.y))\" x2=\"\(n(axis.x2))\" y2=\"\(n(axis.y))\" stroke=\"\(theme.line.svg)\" stroke-width=\"1\"/>")
        }
        for column in layout.columns {
            let b = column.box
            if let last = column.cards.last {
                parts.append("<line x1=\"\(n(b.midX))\" y1=\"\(n(b.maxY))\" x2=\"\(n(b.midX))\" y2=\"\(n(last.box.y))\" stroke=\"\(theme.line.svg)\" stroke-width=\"1\"/>")
            }
            if let c = column.colour {
                let k = c % DiagramResolvedColors.seriesCount
                let fill = theme.series(k)
                parts.append(rect(b, rx: 6, fill: fill, stroke: fill))
                parts.append(column.label.svg(fill: theme.onColor(fill)))
                for card in column.cards {
                    parts.append(rect(card.box, rx: 4, fill: theme.seriesFill(k), stroke: fill))
                    parts.append(card.text.svg(fill: onTint(theme.seriesFill(k))))
                }
            } else {
                parts.append(rect(b, rx: 6, fill: theme.groupHeader, stroke: theme.nodeStroke))
                parts.append(column.label.svg(fill: theme.text))
                for card in column.cards {
                    parts.append(rect(card.box, rx: 4, fill: theme.nodeFill, stroke: theme.nodeStroke))
                    parts.append(card.text.svg(fill: theme.text))
                }
            }
        }
        parts.append("</svg>")
        return parts.joined(separator: "\n")
    }
}

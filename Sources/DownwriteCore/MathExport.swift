import Foundation

// LaTeX math in the export (spec R23 to R27, plan D9). `prepare` swaps every formula the analyzer recorded for a slot the document
// cannot forge, the app typesets the slots' sources into `MathDrawing`s (numbers only), and `assemble` writes each as inline SVG, or
// as its text as typed when it could not be typeset.

/// One formula of the export, in document order: what the app typesets (`source`, `display`) and what the page shows when that fails.
public struct MathSlot: Sendable, Equatable {
    /// The LaTeX, character for character the analyzer's `MathInfo.source` (R25).
    public var source: String
    /// Typeset in display style (`$$…$$` and display blocks), not text style.
    public var display: Bool
    /// A display block: centred on a line of its own.
    public var block: Bool
    /// The whole formula as written, delimiters (or fence lines) included: the fallback (R26).
    public var typed: String

    public init(source: String, display: Bool, block: Bool, typed: String) {
        self.source = source
        self.display = display
        self.block = block
        self.typed = typed
    }
}

/// A typeset formula as numbers: outlines and rules, in units where one em of the surrounding text is `MathDrawing.unitsPerEm`
/// (the app typesets at that many points). y grows upwards from the baseline, as in a font.
public struct MathDrawing: Sendable, Equatable {
    public static let unitsPerEm: Double = 20

    public struct Path: Sendable, Equatable {
        /// SVG path data. Only `M L Q C Z`, digits, spaces, `.` and `-` are accepted; anything else drops the path.
        public var d: String
        /// `#rrggbb` for a `\color`ed piece; `nil` is the text colour (`currentColor`). Anything else drops the path.
        public var fill: String?
        public init(d: String, fill: String? = nil) { self.d = d; self.fill = fill }
    }

    public var width: Double
    public var ascent: Double
    public var descent: Double
    public var paths: [Path]

    public init(width: Double, ascent: Double, descent: Double, paths: [Path]) {
        self.width = width
        self.ascent = ascent
        self.descent = descent
        self.paths = paths
    }

    /// Writes path data with numbers in one fixed form (at most two decimals, no exponent, no `-0`), so equal drawings give equal bytes.
    public struct PathBuilder: Sendable {
        public private(set) var d = ""
        public init() {}
        public mutating func move(_ x: Double, _ y: Double) { add("M", [x, y]) }
        public mutating func line(_ x: Double, _ y: Double) { add("L", [x, y]) }
        public mutating func quad(_ cx: Double, _ cy: Double, _ x: Double, _ y: Double) { add("Q", [cx, cy, x, y]) }
        public mutating func curve(_ c1x: Double, _ c1y: Double, _ c2x: Double, _ c2y: Double, _ x: Double, _ y: Double) {
            add("C", [c1x, c1y, c2x, c2y, x, y])
        }
        public mutating func close() { d += d.isEmpty ? "Z" : " Z" }
        public var isEmpty: Bool { d.isEmpty }

        private mutating func add(_ command: String, _ numbers: [Double]) {
            if !d.isEmpty { d += " " }
            d += command + numbers.map { MathDrawing.number($0, decimals: 2) }.joined(separator: " ")
        }
    }

    /// `value` rounded to `decimals`, trailing zeros dropped; a value that is not finite is 0.
    static func number(_ value: Double, decimals: Int) -> String {
        guard value.isFinite else { return "0" }
        var s = String(format: "%.\(decimals)f", value)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        if s == "-0" { s = "0" }
        return s
    }
}

/// What the app made of one slot.
public enum MathOutcome: Sendable, Equatable {
    case typeset(MathDrawing)
    /// Could not be typeset (an error, a limit, the export's total bound): shown as typed.
    case failed
}

enum MathExport {
    /// The two characters around a slot's number in the export's Markdown. The document's own are made U+FFFD first.
    static let open: UInt16 = 0xE003
    static let close: UInt16 = 0xE004

    /// `text` with every formula of `math` (the analyzer's records, in document order) replaced by its slot, and the slots.
    ///
    /// An inline formula becomes `$` + U+E003 + n + U+E004 + `$` (the kept `$` flank as the analyzer's masked delimiters do); a block's
    /// lines become the one line `# ` + U+E003 + n + U+E004, the analyzer's pseudo-heading. Replaced back to front, so the ranges hold.
    static func slotted(_ text: String, math: [MathInfo]) -> (text: String, slots: [MathSlot]) {
        var units = Array(text.utf16)
        for i in units.indices where units[i] == open || units[i] == close { units[i] = 0xFFFD }
        guard !math.isEmpty else { return (String(decoding: units, as: UTF16.self), []) }
        let slots = math.map { slot($0, typed: String(decoding: units[$0.range.location..<NSMaxRange($0.range)], as: UTF16.self)) }
        for (i, f) in math.enumerated().reversed() {
            let number = Array("\(i + 1)".utf16)
            let slot: [UInt16] = f.isBlock ? [35, 32, open] + number + [close] : [36, open] + number + [close, 36]
            units.replaceSubrange(f.range.location..<NSMaxRange(f.range), with: slot)
        }
        return (String(decoding: units, as: UTF16.self), slots)
    }

    /// The formulas of an export that has footnotes, as replacements for `Footnotes.exportText` (the document's body) and
    /// `Footnotes.exportMarkdown` (each numbered note, in that note's Markdown), numbered in document order. A formula in front matter,
    /// or in a definition that is not a numbered note (unused, a duplicate), is in neither, so it has no slot.
    static func exported(_ text: String, math: [MathInfo], table: FootnoteTable)
        -> (slots: [MathSlot], body: [(NSRange, String)], notes: [Int: [(NSRange, String)]]) {
        guard !math.isEmpty else { return ([], [], [:]) }
        let source = SourceText(text)
        let cut = FrontMatter.endLine(in: source).map { source.lineEnds[$0] } ?? 0
        let definitions = table.allDefinitions.sorted { $0.range.location < $1.range.location }
        var noteOf: [Int: FootnoteNote] = [:]                     // a definition's start → its note
        for n in table.notes { noteOf[n.definition.range.location] = n }
        var slots: [MathSlot] = []
        var body: [(NSRange, String)] = []
        var notes: [Int: [(NSRange, String)]] = [:]
        var d = 0
        for f in math where f.range.location >= cut {
            while d < definitions.count, NSMaxRange(definitions[d].range) <= f.range.location { d += 1 }
            let inside = d < definitions.count && definitions[d].range.location <= f.range.location
            var target: NSRange = f.range
            var note: FootnoteNote?
            if inside {
                guard let n = noteOf[definitions[d].range.location],
                      let a = n.definition.bodyOffset(ofDocument: f.range.location),
                      let b = n.definition.bodyOffset(ofDocument: NSMaxRange(f.range)), b > a else { continue }
                note = n
                target = NSRange(location: a, length: b - a)
            }
            var typed = Array(source.units[f.range.location..<NSMaxRange(f.range)])
            for i in typed.indices where typed[i] == open || typed[i] == close { typed[i] = 0xFFFD }
            slots.append(slot(f, typed: String(decoding: typed, as: UTF16.self)))
            let number = Array("\(slots.count)".utf16)
            let replacement = String(decoding: f.isBlock ? [35, 32, open] + number + [close] : [36, open] + number + [close, 36],
                                     as: UTF16.self)
            if let note { notes[note.number, default: []].append((target, replacement)) } else { body.append((target, replacement)) }
        }
        return (slots, body, notes)
    }

    private static func slot(_ f: MathInfo, typed: String) -> MathSlot {
        switch f.kind {
        case .inline: return MathSlot(source: f.source, display: false, block: false, typed: typed)
        case .inlineDisplay: return MathSlot(source: f.source, display: true, block: false, typed: typed)
        case .block: return MathSlot(source: f.source, display: true, block: true, typed: typed)
        }
    }

    /// The slot number of a whole text that is `U+E003 n U+E004` (a block's pseudo-heading), else nil.
    static func blockSlot(_ s: String) -> Int? {
        let u = Array(s.utf16)
        guard u.count >= 3, u.first == open, u.last == close else { return nil }
        return number(u[1..<(u.count - 1)])
    }

    private static func number(_ digits: ArraySlice<UInt16>) -> Int? {
        guard !digits.isEmpty, digits.count <= 9, digits.allSatisfy({ $0 >= 48 && $0 <= 57 }) else { return nil }
        return digits.reduce(0) { $0 * 10 + Int($1 - 48) }
    }

    /// The inline slots of one text run, `$` U+E003 n U+E004 `$`, as UTF-16 ranges and numbers.
    static func inlineSlots(in s: String) -> [(range: NSRange, number: Int)] {
        let u = Array(s.utf16)
        guard u.contains(open) else { return [] }
        var out: [(NSRange, Int)] = []
        var i = 0
        while i < u.count {
            guard u[i] == open, i > 0, u[i - 1] == 36, let end = u[(i + 1)...].firstIndex(of: close),
                  end + 1 < u.count, u[end + 1] == 36, let n = number(u[(i + 1)..<end]) else { i += 1; continue }
            out.append((NSRange(location: i - 1, length: end + 2 - (i - 1)), n))
            i = end + 2
        }
        return out
    }

    // MARK: The page's markup

    // `\z`, not `$`: `$` also matches before a final line break, which would let "M0 0 Z\n" or "#a0b1c2\n" through (review C5).
    private static let pathData = try! NSRegularExpression(pattern: "\\A[MLQCZ0-9 .\\-]*\\z")
    private static let colour = try! NSRegularExpression(pattern: "\\A#[0-9a-fA-F]{6}\\z")

    private static func matches(_ re: NSRegularExpression, _ s: String) -> Bool {
        re.firstMatch(in: s, range: NSRange(location: 0, length: s.utf16.count)) != nil
    }

    /// Whether a path may go into the page: data in the accepted alphabet and a fill that is a plain colour.
    static func isSafe(_ path: MathDrawing.Path) -> Bool {
        guard !path.d.isEmpty, matches(pathData, path.d) else { return false }
        return path.fill.map { matches(colour, $0) } ?? true
    }

    /// The inline SVG of one drawing, its source as its accessible name. Nothing from the drawing but numbers and checked path data
    /// reaches the markup; the label is escaped.
    static func svg(_ drawing: MathDrawing, label: String) -> String {
        let em = MathDrawing.unitsPerEm
        func n(_ v: Double) -> String { MathDrawing.number(v, decimals: 2) }
        func e(_ v: Double) -> String { MathDrawing.number(v / em, decimals: 4) }
        let w = max(drawing.width, 0), a = max(drawing.ascent, 0), d = max(drawing.descent, 0)
        var out = "<svg class=\"math\" xmlns=\"http://www.w3.org/2000/svg\" role=\"img\" aria-label=\"" + DocumentRenderer.escapeAttribute(label)
            + "\" width=\"\(e(w))em\" height=\"\(e(a + d))em\" viewBox=\"0 0 \(n(w)) \(n(a + d))\" style=\"vertical-align:-\(e(d))em\">"
        out += "<g fill=\"currentColor\" transform=\"matrix(1 0 0 -1 0 \(n(a)))\">"
        for path in drawing.paths where isSafe(path) {
            out += "<path d=\"" + path.d + "\"" + (path.fill.map { " fill=\"\($0.lowercased())\"" } ?? "") + "/>"
        }
        return out + "</g></svg>"
    }

    /// What one slot becomes in the page: the SVG (inside a centred block for a display block), or the text as typed in the code style.
    static func html(for slot: MathSlot, outcome: MathOutcome?) -> String {
        if case .typeset(let drawing)? = outcome {
            let svg = svg(drawing, label: slot.source)
            return slot.block ? "<div class=\"math-block\">" + svg + "</div>" : svg
        }
        let typed = DocumentRenderer.escapeText(slot.typed)
        return slot.block ? "<pre class=\"math-error\"><code>" + typed + "</code></pre>" : "<code class=\"math-error\">" + typed + "</code>"
    }
}

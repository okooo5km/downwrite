import Foundation

// Incremental analysis (2026-11-28-perf, K2), okooo5km(十里).
//
// A keystroke used to analyse the whole document: two cmark parses, the formula finder twice and the walk, about 20 ms on an
// 1,800-line document, every key. This analyses only a *window* of the document around the edit, cut at clean block boundaries, and
// stitches the result between the records before the window (kept as they are) and after it (moved through the edit). The result is
// EQUAL to `MarkdownAnalyzer.analyze` of the new text, array for array and in the same order, or the full analysis is run instead.
//
// Why a window can be analysed on its own (the first-principles argument; the oracle tests in `IncrementalAnalysisTests` are the proof):
//
// 1. cmark reads blocks line by line. Before line k the open blocks are decided by the lines above k only. A *cut* at line k is a
//    place where they are all closed and line k starts afresh:
//    - line k-1 is blank, so a paragraph (and its lazy continuation, a setext underline, a table body, a definition list) cannot run
//      on, and a block quote has ended (a blank line carries no `>`);
//    - line k-1 is plain body text to the analysis (`.body`, outside every quote, list, definition list, `$$` block and footnote
//      definition), so it is not inside a fenced or indented code block, an HTML block that runs over blank lines, front matter or a
//      `$$` block (which never runs over a blank line anyway: `MathSyntax.candidate`);
//    - line k starts in the first column with a character that cannot continue or join anything (`startsClean`): no indentation
//      (list continuation, indented code), no list marker or digit (a list above a blank line takes a new item of its kind), no `[`
//      (footnote and link definitions), no `=`, `-`, `:`, `|`, `>`, `+`, `*` (setext, rules, front matter, definition lists, tables);
//    - `Footnotes.candidates`' own fence tracker is outside a fence at line k.
//    Closing by such a line ends every open block at the blank line whatever line k says, so the records above a cut do not depend
//    on what follows it, and the text from a cut parses as a document of its own (a cut line is never front matter: `-` and `+` are
//    excluded).
// 2. The window runs from a cut at or before the edit to a cut after it (old coordinates), widened by one more cut on each side: the
//    guard blocks, whose records must come out of the window's analysis exactly as they were (checked, not assumed). The line after the
//    window is parsed with it (a sentinel), so the window's last block is closed by a line, as in the document, not by the end of text;
//    records on the sentinel are dropped, and the sentinel must still be a cut in the window's analysis, which is what proves the edit
//    did not open something that runs on (a fence, an HTML or `$$` block, a list, a quote, a paragraph).
// 3. What is not local is handled explicitly:
//    - link reference definitions change inline parsing everywhere: a document with any `]:` outside the footnote candidates, or a
//      window with any `]:`, is analysed in full;
//    - footnotes: definitions are top-level blocks; the window may hold no candidate or definition line (before or after the edit), so
//      the definitions, their bodies' records and the footnote mask are the same and are moved; the references found in the window
//      replace the old window's, and the table (numbers, used and unused notes) and the footnote records the analyzer writes last are
//      rebuilt from them with `Footnotes.number`, exactly as `resolveFootnotes` does;
//    - fold regions run from a heading to the next one: rebuilt from the stitched headings and items (`foldRegions`);
//    - "always shown" reveals are the whole document: the window writes them as `alwaysLength`, and every kept one becomes the new length;
//    - a document whose formulas did not settle (`MathSyntax` past its cap) is analysed in full, and so is a window whose formulas did not;
//    - arrays the analyzer sorts when the document has footnote definitions are sorted in the window part too; spans and markers keep
//      the analyzer's write order (the walk, then the formulas, then the definitions' bodies, then the footnotes), group by group.
// Anything that does not fit (no cut, a record crossing a window edge, a guard that differs, a record out of order) gives the full
// analysis; `fallbackReason` says why.

/// An analysis and what the next edit's incremental analysis needs.
public struct AnalysisState: Sendable {
    public var analysis: MarkdownAnalysis { parts.analysis }
    var parts: AnalysisParts
    /// The lines that are cuts (see the file comment), ascending.
    var cuts: [Int]
    /// The number of `]:` in the text that are not a footnote candidate's (a possible link reference definition anywhere).
    var referenceDefinitionMarks: Int
    /// With such marks: the document's link reference definitions in canonical form (`ReferenceDefinitions.block`), which a window is
    /// parsed with; nil when they could not be written exactly (then every edit is analysed in full).
    var referenceDefinitions: String? = nil
    /// The lines holding a `]:` that is not a footnote candidate's, ascending: a window over one of them may hold a definition.
    var definitionMarkLines: [Int] = []
}

public enum IncrementalAnalysis {
    /// The outcome of `analyze(_:after:edit:)`: the new state, and why the full analysis ran (nil when the window was enough).
    public struct Outcome: Sendable {
        public var state: AnalysisState
        public var fallbackReason: String?
        public var isIncremental: Bool { fallbackReason == nil }
    }

    /// The full analysis of `text`, with what the next edit needs.
    public static func analyzeFully(_ text: String) -> AnalysisState {
        var parts = MarkdownAnalyzer.analyzeParts(text)
        let units = Array(text.utf16)
        let marks = referenceDefinitionMarks(units, candidates: parts.candidates)
        var state = AnalysisState(parts: parts, cuts: cuts(of: parts), referenceDefinitionMarks: marks)
        if marks > 0 {
            state.referenceDefinitions = ReferenceDefinitions.block(walkedText: parts.walkedText)
            var lines: [Int] = []
            var previous: UInt16 = 0
            let candidateEnds = Set(parts.candidates.map(\.tokenEnd))     // (a footnote's `]:` is the footnote checks' business)
            for (i, u) in units.enumerated() {
                if previous == 93, u == 58, !candidateEnds.contains(i + 1) {
                    let l = parts.analysis.lineIndex(at: i)
                    if lines.last != l { lines.append(l) }
                }
                previous = u
            }
            state.definitionMarkLines = lines
        }
        parts.walkedText = ""                                              // (read once, here)
        state.parts = parts
        return state
    }

    /// The analysis of `text`, which is `previous`'s text with `edit` applied (`edit.range` in the old text, `edit.replacement` the new
    /// characters). Equal to `MarkdownAnalyzer.analyze(text)`; from a window around the edit when that is proven, in full otherwise.
    public static func analyze(_ text: String, after previous: AnalysisState, edit: TextEdit) -> Outcome {
        switch window(text, after: previous, edit: edit) {
        case .success(let state): return Outcome(state: state, fallbackReason: nil)
        case .failure(let why): return Outcome(state: analyzeFully(text), fallbackReason: why.reason)
        }
    }

    // MARK: Cuts

    /// Whether a line starting with `unit` can begin a stretch that parses on its own (see the file comment).
    static func startsClean(_ unit: UInt16) -> Bool {
        switch unit {
        case 32, 9, 10, 13, 12, 11: return false                         // indentation, blank
        case 45 where disabledChecks.contains("cutDashEquals"), 61 where disabledChecks.contains("cutDashEquals"): return true
        case 45, 43, 42: return false                                    // - + *
        case 48...57: return false                                       // ordered list
        case 91, 61, 58, 124, 62: return false                           // [ = : | >
        default: return true
        }
    }

    /// The cuts of an analysis (line `k` is a cut when the text from it parses on its own; see the file comment).
    static func cuts(of p: AnalysisParts) -> [Int] {
        guard p.converged || disabledChecks.contains("mathConvergence") else { return [] }
        let a = p.analysis
        var blocked = [Bool](repeating: false, count: a.lines.count)       // `$$` blocks and footnote definitions
        for f in a.math where f.kind == .block(fenced: false) { for l in f.firstLine...f.lastLine where l < blocked.count { blocked[l] = true } }
        for d in p.definitions { for l in d.firstLine...max(d.firstLine, d.lastLine) where l < blocked.count { blocked[l] = true } }
        var out: [Int] = []
        for k in 1..<max(1, a.lines.count) where isCut(k, lines: a.lines, blank: p.blank, startsClean: p.startsClean, blockStarts: p.blockStarts, fenceOpen: p.fenceOpen, blocked: blocked) {
            out.append(k)
        }
        return out
    }

    static func isCut(_ k: Int, lines: [LineStyle], blank: [Bool], startsClean: [Bool], blockStarts: [Bool], fenceOpen: [Bool], blocked: [Bool]) -> Bool {
        // `blockStarts`: cmark itself began a top-level block on line k, so nothing above was still open there (the line kinds alone
        // are not enough: an HTML block ended by its end condition reports its end a line early, and the lines after look like body
        // text; found by the big fuzz).
        guard k >= 1, k < lines.count, blank[k - 1], startsClean[k], blockStarts[k], !fenceOpen[k], !blocked[k - 1] else { return false }
        let above = lines[k - 1]
        return above.kind == .body && above.quoteDepth == 0 && above.listDepth == 0 && above.listPrefixLength == 0 && above.definition == .none
    }

    /// `]:` not at the end of a footnote candidate's token.
    static func referenceDefinitionMarks<C: Collection>(_ units: C, candidates: [Footnotes.Candidate]) -> Int where C.Element == UInt16 {
        var count = 0
        var previous: UInt16 = 0
        for u in units {
            if previous == 93, u == 58 { count += 1 }
            previous = u
        }
        return count - candidates.count
    }

    // MARK: The window

    struct Fallback: Error { let reason: String }

    private static func window(_ text: String, after previous: AnalysisState, edit: TextEdit) -> Result<AnalysisState, Fallback> {
        func fail(_ s: String) -> Result<AnalysisState, Fallback> { .failure(Fallback(reason: s)) }
        let p = previous.parts, old = p.analysis
        let utf16 = text.utf16
        let newLength = utf16.count
        let start = edit.range.location, oldEnd = NSMaxRange(edit.range)
        let delta = edit.replacement.utf16.count - edit.range.length
        guard start >= 0, oldEnd <= old.length, newLength == old.length + delta, !old.lines.isEmpty else { return fail("edit does not match") }
        if !p.converged, !disabledChecks.contains("mathConvergence") { return fail("formulas did not settle") }
        // Link reference definitions (item 4b): a window is parsed with the document's definitions appended (see below); it needs them
        // written exactly, and neither the old window nor the new one may hold a definition (the old: `definitionMarkLines`; the new:
        // its `]:`, below).
        let definitionsBlock = previous.referenceDefinitionMarks != 0 && !disabledChecks.contains("refAppend") ? previous.referenceDefinitions ?? "" : ""
        if previous.referenceDefinitionMarks != 0, previous.referenceDefinitions == nil, !disabledChecks.contains("refDocument") {
            return fail("link reference definitions")
        }
        let cuts = previous.cuts
        let firstOld = old.lineIndex(at: start), lastOld = old.lineIndex(at: oldEnd)
        // Front matter runs from the first line to the first closer anywhere below it: while the first line opens front matter that
        // nothing closes, a closer typed anywhere (far from any window) makes it front matter (found by the big fuzz).
        if old.lines[0].kind != .frontMatter, newLength >= 3 {
            let u0 = utf16[utf16.startIndex], u1 = utf16[utf16.index(after: utf16.startIndex)], u2 = utf16[utf16.index(utf16.startIndex, offsetBy: 2)]
            if (u0 == 45 && u1 == 45 && u2 == 45) || (u0 == 43 && u1 == 43 && u2 == 43) { return fail("an unclosed front matter opener") }
        }

        // The edited blocks [a, b) and the guard blocks [aG, a) and [b, bG), in old lines.
        func lastCut(atMost l: Int) -> Int? {
            var lo = 0, hi = cuts.count
            while lo < hi { let mid = (lo + hi) / 2; if cuts[mid] <= l { lo = mid + 1 } else { hi = mid } }
            return lo > 0 ? lo - 1 : nil
        }
        func unit(_ offset: Int) -> UInt16? {
            guard offset < newLength else { return nil }
            return utf16[utf16.index(utf16.startIndex, offsetBy: offset)]
        }
        var ai = lastCut(atMost: firstOld)
        if let i = ai, cuts[i] == firstOld {
            // The edit starts on the cut line itself: it must still start cleanly (its line above is untouched).
            if !(unit(old.lines[firstOld].range.location).map(startsClean) ?? false) { ai = i > 0 ? i - 1 : nil }
        }
        let a = ai.map { cuts[$0] } ?? 0
        let aG = ai.flatMap { $0 > 0 ? cuts[$0 - 1] : nil } ?? 0
        let bi = lastCut(atMost: lastOld).map { $0 + 1 } ?? 0
        let b = bi < cuts.count ? cuts[bi] : old.lines.count
        let bG = bi + 1 < cuts.count ? cuts[bi + 1] : old.lines.count
        guard b > lastOld || b == old.lines.count else { return fail("no cut after the edit") }

        let wStart = old.lines[aG].range.location
        let oldWEnd = bG < old.lines.count ? old.lines[bG].range.location : old.length
        let newWEnd = oldWEnd + delta
        let hasSentinel = bG < old.lines.count
        let sentinelEnd = hasSentinel ? old.lines[bG].contentEnd + delta : newLength
        guard wStart <= start, oldWEnd >= oldEnd, newWEnd >= wStart, sentinelEnd >= newWEnd else { return fail("window") }

        // Footnotes: no definition or candidate may touch the window (the sentinel line included).
        let lastWindowLine = hasSentinel ? bG : old.lines.count - 1
        if previous.referenceDefinitionMarks != 0, !disabledChecks.contains("refDocument") {
            if previous.definitionMarkLines.contains(where: { $0 >= aG && $0 <= lastWindowLine }) { return fail("`]:` in the old window") }
        }
        if !disabledChecks.contains("footnoteWindow") {
            if p.definitions.contains(where: { $0.lastLine >= aG && $0.firstLine <= lastWindowLine }) { return fail("footnote definition in the window") }
            if p.candidates.contains(where: { $0.line >= aG && $0.line <= lastWindowLine }) { return fail("footnote candidate in the window") }
        }

        // The window's text: whole lines, and the sentinel line without its line break.
        let from = utf16.index(utf16.startIndex, offsetBy: wStart)
        let to = utf16.index(from, offsetBy: sentinelEnd - wStart)
        let windowUnits = Array(utf16[from..<to])
        if !disabledChecks.contains("refWindow"), referenceDefinitionMarks(windowUnits, candidates: []) > 0 { return fail("`]:` in the window") }
        // The window's own lines (the sentinel's included), then a blank line and the document's definitions, which every link of
        // the window resolves against as in the document; they must all be read as definitions (no block starts after the window).
        let baseLines = windowUnits.reduce(1) { $0 + ($1 == 10 ? 1 : 0) }
        var windowText = String(decoding: windowUnits, as: UTF16.self)
        // (A window that runs to the end may end with its line break: then one more makes the blank line.)
        let appendedAt = windowUnits.count + (windowUnits.last == 10 ? 1 : 2)
        if !definitionsBlock.isEmpty { windowText += (windowUnits.last == 10 ? "\n" : "\n\n") + definitionsBlock }
        let w = MarkdownAnalyzer.analyzeParts(windowText, window: true)
        let wa = w.analysis
        guard w.converged else { return fail("window formulas did not settle") }
        if !definitionsBlock.isEmpty {
            // Every appended line plain and outside every block (a fence or an HTML block the sentinel opens would swallow them, and its
            // record, on the sentinel, is dropped without a word), no record over them, no block starting among them.
            let first = windowUnits.last == 10 ? baseLines - 1 : baseLines
            let plain = wa.lines[first...].allSatisfy { $0.kind == .body && $0.quoteDepth == 0 && $0.listDepth == 0 && $0.definition == .none }
            if !plain || w.blockStarts[first...].contains(true) || wa.spans.contains(where: { NSMaxRange($0.range) > appendedAt })
                || wa.markers.contains(where: { NSMaxRange($0.range) > appendedAt }) {
                return fail("the definitions did not read as definitions after the window")
            }
        }
        guard w.candidates.isEmpty, w.definitions.isEmpty else { return fail("footnote candidate in the window") }
        // Front matter runs from the first line to its closer wherever that is: an opener the window cannot see closed may be closed below it.
        if aG == 0, let first = windowUnits.first, first == 45 || first == 43, wa.lines.first?.kind != .frontMatter {
            return fail("front matter may open")
        }
        let windowLength = newWEnd - wStart                                // without the sentinel
        let winLines = baseLines - (hasSentinel ? 1 : 0)
        guard winLines >= 1 else { return fail("window") }
        let lineDelta = winLines - (bG - aG)

        // The sentinel must still begin afresh after the new text: the edit opened nothing that runs on.
        if hasSentinel {
            var blocked = [Bool](repeating: false, count: wa.lines.count)
            for f in wa.math where f.kind == .block(fenced: false) { for l in f.firstLine...f.lastLine where l < blocked.count { blocked[l] = true } }
            guard isCut(winLines, lines: wa.lines, blank: w.blank, startsClean: w.startsClean, blockStarts: w.blockStarts, fenceOpen: w.fenceOpen, blocked: blocked) else {
                return fail("the edit runs past the window")
            }
        }

        // Moving records: the window's into the document, the old ones before and after it into the new text.
        let into = Relocation(offset: { $0 + wStart }, line: { $0 + aG }, whole: (Builder_alwaysLength, newLength))
        let before = Relocation(offset: { $0 <= wStart ? $0 : nil }, line: { $0 < aG ? $0 : nil }, whole: (old.length, newLength))
        // (Without a sentinel the window runs to the end and nothing is after it: not even the empty last line at the old end.)
        let after = Relocation(offset: { hasSentinel && $0 >= oldWEnd ? $0 + delta : nil }, line: { hasSentinel && $0 >= bG ? $0 + lineDelta : nil },
                               whole: (old.length, newLength))
        let stitcher = Stitcher(before: before, after: after, into: into, oldWindow: NSRange(location: wStart, length: oldWEnd - wStart),
                                aG: aG, bG: bG, windowLength: windowLength, windowLines: winLines)

        // The guard blocks come out of the window exactly as they were.
        let guardBefore = NSRange(location: wStart, length: old.lines[a].range.location - wStart)
        let guardAfterOld = b < old.lines.count ? NSRange(location: old.lines[b].range.location, length: oldWEnd - old.lines[b].range.location)
                                                : NSRange(location: oldWEnd, length: 0)
        let guardAfterNew = NSRange(location: guardAfterOld.location + delta - wStart, length: guardAfterOld.length)
        let same = Relocation(offset: { $0 }, line: { $0 }, whole: (old.length, newLength))
        let movedAfter = Relocation(offset: { $0 >= guardAfterOld.location ? $0 + delta : nil }, line: { $0 >= b ? $0 + lineDelta : nil },
                                    whole: (old.length, newLength))
        let guards = Guards(before: guardBefore, afterOld: guardAfterOld, afterNew: guardAfterNew, same: same, movedAfter: movedAfter, into: into)
        if !disabledChecks.contains("guards") {
            // (Only the walk's and the formulas' records: the footnote definitions' and the footnotes' own are not the window's to write.)
            guard guards.match(old.lines[...], wa.lines[...]), guards.match(old.spans[0..<p.spanEnds[1]], wa.spans[0..<w.spanEnds[1]]),
                  guards.match(old.markers[0..<p.markerEnds[1]], wa.markers[0..<w.markerEnds[1]])
            else { return fail("a guard block differs") }
        }

        let sorts = !p.definitions.isEmpty                                  // the analyzer sorts these when there are definitions
        do {
            // Spans and markers, group by group in the analyzer's order; the footnotes' own records are rebuilt below.
            var spans = try stitcher.stitch(old.spans[0..<p.spanEnds[0]], wa.spans[0..<w.spanEnds[0]])
            var newSpanEnds = [spans.count]
            spans += try stitcher.stitch(old.spans[p.spanEnds[0]..<p.spanEnds[1]], wa.spans[w.spanEnds[0]..<w.spanEnds[1]])
            newSpanEnds.append(spans.count)
            spans += try stitcher.stitch(old.spans[p.spanEnds[1]..<p.spanEnds[2]], [])
            newSpanEnds.append(spans.count)
            var markers = try stitcher.stitch(old.markers[0..<p.markerEnds[0]], wa.markers[0..<w.markerEnds[0]])
            var newMarkerEnds = [markers.count]
            markers += try stitcher.stitch(old.markers[p.markerEnds[0]..<p.markerEnds[1]], wa.markers[w.markerEnds[0]..<w.markerEnds[1]])
            newMarkerEnds.append(markers.count)
            markers += try stitcher.stitch(old.markers[p.markerEnds[1]..<p.markerEnds[2]], [])
            newMarkerEnds.append(markers.count)

            var windowLinesSlice = Array(wa.lines[0..<winLines])
            if !hasSentinel, !definitionsBlock.isEmpty, let last = windowLinesSlice.last, NSMaxRange(last.range) > windowLength {
                // (The window's last line is the document's last: the line break the definitions needed is not the document's.)
                windowLinesSlice[windowLinesSlice.count - 1].range.length = windowLength - last.range.location
            }
            let lines = try stitcher.stitch(old.lines[...], windowLinesSlice[...])
            guard lines.count == old.lines.count + lineDelta else {
                return fail(debugReasons ? "lines \(lines.count) vs \(old.lines.count)+\(lineDelta) aG \(aG) a \(a) b \(b) bG \(bG) win \(winLines) sentinel \(hasSentinel) wl \(windowLength) wStart \(wStart) oldWEnd \(oldWEnd) oldLen \(old.length)" : "lines")
            }
            let links = try stitcher.stitch(old.links[...], wa.links[...], sorted: sorts)
            let images = try stitcher.stitch(old.images[...], wa.images[...], sorted: sorts)
            let taskBoxes = try stitcher.stitch(old.taskBoxes[...], wa.taskBoxes[...], sorted: sorts)
            let mermaid = try stitcher.stitch(old.mermaid[...], wa.mermaid[...])
            let tables = try stitcher.stitch(old.tables[...], wa.tables[...], sorted: sorts)
            let headings = try stitcher.stitch(old.headings[...], wa.headings[...])
            let imageBlocks = try stitcher.stitch(old.imageBlocks[...], wa.imageBlocks[...], sorted: sorts)
            let htmlBlocks = try stitcher.stitch(old.htmlBlocks[...], wa.htmlBlocks[...])
            let codeBlocks = try stitcher.stitch(old.codeBlocks[...], wa.codeBlocks[...], sorted: sorts)
            let callouts = try stitcher.stitch(old.callouts[...], wa.callouts[...])
            let math = try stitcher.stitch(old.math[...], wa.math[...], sorted: sorts)
            let tocBlocks = try stitcher.stitch(old.tocBlocks[...], wa.tocBlocks[...])
            let emoji = try stitcher.stitch(old.emoji[...], wa.emoji[...], sorted: true)
            let definitionLists = try stitcher.stitch(old.definitionLists[...], wa.definitionLists[...], sorted: sorts,
                                                       by: { ($0.terms.first?.lowerBound ?? 0) < ($1.terms.first?.lowerBound ?? 0) })
            let dataTables = try stitcher.stitch(old.dataTables[...], wa.dataTables[...])

            // Footnotes: the definitions are outside the window and move; the references are the old ones outside it and the window's.
            let definitions = try stitcher.stitch(p.definitions[...], [])
            var references: [Footnotes.FoundReference] = []
            references.reserveCapacity(p.foundReferences.count + w.foundReferences.count)
            for r in p.foundReferences {
                if let x = before.range(r.range), let l = before.range(r.labelRange) { references.append(.init(range: x, labelRange: l, key: r.key)) }
                else if let x = after.range(r.range), let l = after.range(r.labelRange) { references.append(.init(range: x, labelRange: l, key: r.key)) }
                else if !(r.range.location >= wStart && NSMaxRange(r.range) <= oldWEnd) { return fail("a reference crosses the window") }
            }
            for r in w.foundReferences where NSMaxRange(r.range) <= windowLength {
                references.append(.init(range: into.range(r.range)!, labelRange: into.range(r.labelRange)!, key: r.key))
            }
            var candidates: [Footnotes.Candidate] = []
            for c in p.candidates {
                var m = c
                if c.line < aG { candidates.append(c); continue }
                guard c.line > lastWindowLine else { return fail("footnote candidate in the window") }
                m.line += lineDelta; m.bracket += delta; m.labelRange.location += delta; m.tokenEnd += delta
                candidates.append(m)
            }
            var footnotes = FootnoteTable.empty
            if !definitions.isEmpty {
                footnotes = Footnotes.number(definitions: definitions, references: references)
                // A window heading's plain title would leave out a resolved reference the window did not know was one.
                let windowRange = NSRange(location: wStart, length: windowLength)
                for r in footnotes.references where NSIntersectionRange(r.range, windowRange).length > 0 {
                    if headings.contains(where: { NSIntersectionRange($0.range, r.range).length > 0 }) { return fail("a footnote reference in a heading") }
                }
                let whole = NSRange(location: 0, length: newLength)
                for r in footnotes.references where r.range.length > 0 {
                    let inTable = tables.contains { $0.range.location <= r.range.location && NSMaxRange(r.range) <= NSMaxRange($0.range) }
                    markers.append(Marker(range: r.range, reveal: inTable ? whole : r.range, flags: [.footnote, .marker]))
                }
                for n in footnotes.notes where n.tokenRange.length > 0 {
                    markers.append(Marker(range: n.tokenRange, reveal: n.firstLineRange, flags: [.footnote, .marker]))
                }
                for d in footnotes.unusedDefinitions + footnotes.duplicateDefinitions where d.tokenRange.length > 0 {
                    spans.append(FormatSpan(range: d.tokenRange, flags: [.footnote, .dim]))
                }
            }

            // Fold regions run from a heading to the next: rebuilt from the stitched headings, items and blank lines.
            let blank = stitcher.stitchLines(p.blank, w.blank, aG: aG, bG: bG)
            let startsCleanLines = stitcher.stitchLines(p.startsClean, w.startsClean, aG: aG, bG: bG)
            let fenceOpen = stitcher.stitchLines(p.fenceOpen, w.fenceOpen, aG: aG, bG: bG)
            let blockStartLines = stitcher.stitchLines(p.blockStarts, w.blockStarts, aG: aG, bG: bG)
            var foldHeadings: [FoldHeading] = [], foldItems: [FoldItem] = []
            var placed = false
            for h in p.foldHeadings {
                if h.lines.upperBound < aG { foldHeadings.append(h); continue }
                if !placed { foldHeadings += w.foldHeadings.filter { $0.lines.lowerBound < winLines }.map { FoldHeading(level: $0.level, lines: ($0.lines.lowerBound + aG)...($0.lines.upperBound + aG)) }; placed = true }
                if h.lines.lowerBound >= bG { foldHeadings.append(FoldHeading(level: h.level, lines: (h.lines.lowerBound + lineDelta)...(h.lines.upperBound + lineDelta))) }
                else if h.lines.lowerBound < aG || h.lines.upperBound >= bG { return fail("a heading crosses the window") }
            }
            if !placed { foldHeadings += w.foldHeadings.filter { $0.lines.lowerBound < winLines }.map { FoldHeading(level: $0.level, lines: ($0.lines.lowerBound + aG)...($0.lines.upperBound + aG)) } }
            placed = false
            for item in p.foldItems {
                if item.last < aG { foldItems.append(item); continue }
                if !placed { foldItems += w.foldItems.filter { $0.header.lowerBound < winLines }.map { FoldItem(header: ($0.header.lowerBound + aG)...($0.header.upperBound + aG), last: $0.last + aG) }; placed = true }
                if item.header.lowerBound >= bG { foldItems.append(FoldItem(header: (item.header.lowerBound + lineDelta)...(item.header.upperBound + lineDelta), last: item.last + lineDelta)) }
                else if item.header.lowerBound < aG || item.last >= bG { return fail("an item crosses the window") }
            }
            if !placed { foldItems += w.foldItems.filter { $0.header.lowerBound < winLines }.map { FoldItem(header: ($0.header.lowerBound + aG)...($0.header.upperBound + aG), last: $0.last + aG) } }
            if w.foldHeadings.contains(where: { $0.lines.lowerBound < winLines && $0.lines.upperBound >= winLines }) ||
               w.foldItems.contains(where: { $0.header.lowerBound < winLines && $0.last >= winLines }) { return fail("a block runs into the sentinel") }
            let foldRegions = MarkdownAnalyzer.foldRegions(headings: foldHeadings.map { ($0.level, $0.lines) }, items: foldItems.map { ($0.header, $0.last) },
                                                           lines: lines, isBlank: { blank[$0] })

            var analysis = MarkdownAnalysis(length: newLength, spans: spans, markers: markers, lines: lines, links: links, images: images,
                                            taskBoxes: taskBoxes, mermaid: mermaid, tables: tables, headings: headings, imageBlocks: imageBlocks,
                                            htmlBlocks: htmlBlocks, codeBlocks: codeBlocks, callouts: callouts, foldRegions: foldRegions,
                                            math: math, footnotes: footnotes, tocBlocks: tocBlocks)
            analysis.emoji = emoji
            analysis.definitionLists = definitionLists
            analysis.dataTables = dataTables
            let parts = AnalysisParts(analysis: analysis, spanEnds: newSpanEnds, markerEnds: newMarkerEnds, foldHeadings: foldHeadings,
                                      foldItems: foldItems, blank: blank, startsClean: startsCleanLines, blockStarts: blockStartLines, fenceOpen: fenceOpen,
                                      definitions: definitions, foundReferences: references, candidates: candidates, converged: true)
            // The cuts: the old ones before the window, the window's recomputed (its lines and the first line after it), the rest moved.
            var newCuts = cuts.filter { $0 <= aG }
            var blocked = [Bool](repeating: false, count: lines.count)
            for f in math where f.kind == .block(fenced: false) && f.lastLine >= aG && f.firstLine <= aG + winLines {
                for l in f.firstLine...f.lastLine where l < blocked.count { blocked[l] = true }
            }
            let lastWindowCut = min(aG + winLines, lines.count - 1)
            if lastWindowCut >= aG + 1 {
                for k in (aG + 1)...lastWindowCut where isCut(k, lines: lines, blank: blank, startsClean: startsCleanLines, blockStarts: blockStartLines, fenceOpen: fenceOpen, blocked: blocked) {
                    newCuts.append(k)
                }
            }
            for c in cuts where c > bG { newCuts.append(c + lineDelta) }
            var state = AnalysisState(parts: parts, cuts: newCuts, referenceDefinitionMarks: previous.referenceDefinitionMarks)
            state.referenceDefinitions = previous.referenceDefinitions
            state.definitionMarkLines = previous.definitionMarkLines.filter { $0 < aG } + previous.definitionMarkLines.filter { $0 > bG }.map { $0 + lineDelta }
            return .success(state)
        } catch let f as Fallback {
            return .failure(f)
        } catch {
            return fail("\(error)")
        }
    }

    private static let Builder_alwaysLength = 1 << 40

    /// Tests only: checks switched off to see whether a fuzz run finds a case that only that check decides (`IncrementalAnalysisTests.
    /// testBigFuzz`, `DW_FUZZ_DISABLE`): "guards", "refDocument", "refWindow", "footnoteWindow", "cutDashEquals", "mathConvergence".
    nonisolated(unsafe) static var disabledChecks: Set<String> = []
    nonisolated(unsafe) static var debugReasons = ProcessInfo.processInfo.environment["DW_DEBUG_REASONS"] != nil

    /// The stored properties of `MarkdownAnalysis` the stitcher builds (a new one fails `IncrementalAnalysisTests`' Mirror check until
    /// it is handled here).
    public static let handledProperties: Set<String> = [
        "length", "spans", "markers", "lines", "links", "images", "taskBoxes", "mermaid", "tables", "headings", "imageBlocks",
        "htmlBlocks", "codeBlocks", "callouts", "foldRegions", "math", "footnotes", "tocBlocks", "emoji", "definitionLists", "dataTables",
    ]
}

/// Puts the old records before the window, the window's own and the old ones after it (moved) together, in the analyzer's order.
private struct Stitcher {
    let before: Relocation, after: Relocation, into: Relocation
    /// The window in the old text and its old lines, and its length and line count in the new text (the sentinel excluded).
    let oldWindow: NSRange
    let aG: Int, bG: Int
    let windowLength: Int
    let windowLines: Int

    /// Whether a record of the window's analysis lies before the sentinel (true) or on it (false); one across it throws.
    private func inWindow<T: Relocatable>(_ x: T) throws -> Bool {
        let e = x.extent, l = x.lineFields
        if e == nil && l == nil { throw IncrementalAnalysis.Fallback(reason: "a record without a place") }
        let lineIn = l.map { $0.upperBound < windowLines } ?? true, lineOut = l.map { $0.lowerBound >= windowLines } ?? true
        // (A zero-length record at the window's end is the empty last line of a window that runs to the end; the sentinel is never empty.)
        let rangeIn = e.map { NSMaxRange($0) <= windowLength } ?? true
        let rangeOut = e.map { $0.location >= windowLength && $0.length > 0 } ?? true
        if lineIn && rangeIn { return true }
        if lineOut && rangeOut { return false }
        throw IncrementalAnalysis.Fallback(reason: "a record runs into the sentinel")
    }

    /// Whether an old record lies inside the old window.
    private func inOldWindow<T: Relocatable>(_ x: T) -> Bool {
        if let e = x.extent, !(e.location >= oldWindow.location && NSMaxRange(e) <= NSMaxRange(oldWindow)) { return false }
        if let l = x.lineFields, !(l.lowerBound >= aG && l.upperBound < bG) { return false }
        return x.extent != nil || x.lineFields != nil
    }

    /// `old` (one group of records, in the analyzer's order) with its records inside the old window replaced by `window`'s (moved into
    /// the document); `sorted`: the window's records are sorted first, as the analyzer sorts the whole array.
    func stitch<T: Relocatable>(_ old: ArraySlice<T>, _ window: ArraySlice<T>, sorted: Bool = false,
                                by order: ((T, T) -> Bool)? = nil) throws -> [T] {
        var mine: [T] = []
        mine.reserveCapacity(window.count)
        for x in window where try inWindow(x) {
            guard let m = x.relocated(into) else { throw IncrementalAnalysis.Fallback(reason: "a window record cannot be placed") }
            mine.append(m)
        }
        if sorted {
            if let order { mine.sort(by: order) } else { mine.sort { ($0.extent?.location ?? 0) < ($1.extent?.location ?? 0) } }
        }
        var out: [T] = []
        out.reserveCapacity(old.count + mine.count)
        var phase = 0                                                       // 0: before the window, 1: inside, 2: after
        for x in old {
            if let kept = x.relocated(before) {
                guard phase == 0 else { throw IncrementalAnalysis.Fallback(reason: "records out of order") }
                out.append(kept)
            } else if let moved = x.relocated(after) {
                if phase == 0 { out += mine }
                phase = 2
                out.append(moved)
            } else if inOldWindow(x) {
                guard phase < 2 else { throw IncrementalAnalysis.Fallback(reason: "records out of order") }
                if phase == 0 { out += mine; phase = 1 }
            } else {
                throw IncrementalAnalysis.Fallback(reason: "a record crosses the window")
            }
        }
        if phase == 0 { out += mine }
        return out
    }

    /// A per-line array: the old lines before the window, the window's, the old ones after it.
    func stitchLines<T>(_ old: [T], _ window: [T], aG: Int, bG: Int) -> [T] {
        Array(old[0..<aG]) + Array(window[0..<windowLines]) + Array(old[min(bG, old.count)...])
    }
}

/// The guard blocks (see the file comment): the window's records in them must be the old ones, in the same order.
private struct Guards {
    /// The guard before the edited blocks (old and new coordinates are the same there), the one after them in the old text and in the
    /// window's coordinates.
    let before: NSRange, afterOld: NSRange, afterNew: NSRange
    let same: Relocation, movedAfter: Relocation, into: Relocation

    func match<T: Relocatable>(_ old: ArraySlice<T>, _ window: ArraySlice<T>) -> Bool {
        func inside(_ e: NSRange?, _ r: NSRange) -> Bool { e.map { $0.location >= r.location && NSMaxRange($0) <= NSMaxRange(r) && $0.length > 0 } ?? false }
        let localBefore = NSRange(location: 0, length: before.length)
        var w1: [T] = [], w2: [T] = []
        for x in window {
            if inside(x.extent, localBefore) { guard let m = x.relocated(into) else { return false }; w1.append(m) }
            else if inside(x.extent, afterNew) { guard let m = x.relocated(into) else { return false }; w2.append(m) }
        }
        var o1: [T] = [], o2: [T] = []
        for x in old {
            if inside(x.extent, before) { guard let m = x.relocated(same) else { return false }; o1.append(m) }
            else if inside(x.extent, afterOld) { guard let m = x.relocated(movedAfter) else { return false }; o2.append(m) }
        }
        return o1 == w1 && o2 == w2
    }
}

import AppKit
import DownwriteCore

/// What the storage showed before a re-analysis: the analysis and text it was styled from, the preview state and the hidden markers.
struct StyledState {
    var analysis: MarkdownAnalysis
    var text: String
    var preview: PreviewState
    var hidden: Set<Int>
}

/// The characters edited in the storage since the text was last analysed, as one covering stretch: `range` in the current text and the
/// change in length. The text alone cannot say where an edit was (pasting a line in front of the same line reads, as a smallest
/// replacement, as an insertion one line later), and the edited characters carry the typing attributes wherever they went.
struct EditTracker: Equatable {
    private(set) var range: NSRange?
    private(set) var delta = 0

    /// One character edit as the storage reports it: `edited` in the new text, `change` in length.
    mutating func record(edited: NSRange, change: Int) {
        let a = edited.location, b = NSMaxRange(edited)
        guard let r = range else { range = edited; delta = change; return }
        // The stretch recorded so far, moved through this edit (which replaced old `a ..< b - change`).
        func moved(_ x: Int) -> Int { x <= a ? x : (x >= b - change ? x + change : b) }
        let lo = min(a, moved(r.location)), hi = max(b, moved(NSMaxRange(r)))
        range = NSRange(location: lo, length: hi - lo)
        delta += change
    }
}

/// Everything a full restyle reads that is not the analysis, the selection or the preview state. A change of any of them restyles
/// everything.
struct StyleStamp: Equatable {
    var styler: ObjectIdentifier
    var palette: Palette
    var font: FontChoice
    var size: CGFloat
    var lineHeight: CGFloat
}

/// Restyling an edit line by line (2026-11-27-perf-pass, stage 4a). A full restyle styles a copy of the whole document and writes what
/// differs (`StyleDiff`, DW-024), and for a keystroke nearly all of that work finds nothing to write: about 16 ms on an 1,800-line
/// document, every key. When `StyleChange` (Core) proves which lines of the new analysis can look different, and the preview state
/// (reserved room, collapsed blocks, folds, the math column) agrees outside them, only those lines are styled — on a copy, and written
/// through the same diff, so nothing outside what really changed is touched. Anything not proven restyles everything, as before.
extension EditorCoordinator {
    var styleStamp: StyleStamp {
        StyleStamp(styler: ObjectIdentifier(styler), palette: styler.palette, font: typography.choice, size: typography.size,
                   lineHeight: typography.lineHeight)
    }

    /// Records every character edit of the storage (ours included: a reload from disk writes it directly), never attribute edits.
    func observeStorageEdits() {
        guard storageEditObserver == nil, let storage = textView?.textStorage else { return }
        storageEditObserver = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: storage,
                                                                     queue: nil) { [weak self, weak storage] _ in
            MainActor.assumeIsolated {
                guard let self, let storage else { return }
                if storage.editedMask.contains(.editedCharacters) {
                    self.editedSinceStyle.record(edited: storage.editedRange, change: storage.changeInLength)
                } else if self.isReanalyzing {
                    self.styleWritesDuringAnalysis += 1
                }
            }
        }
    }

    /// The restyle at the end of `reanalyze`.
    func restyle(since before: StyledState) {
        let work = { [self] in
            if let lines = linesToRestyle(since: before) {
                restyle(lines: lines)
                incrementalRestyles += 1
            } else {
                restyleAll()
                fullRestyles += 1
            }
        }
        if let restyleTimer { restyleTimer(work) } else { work() }
    }

    /// The lines whose look can differ from what the storage shows, or nil when that is not proven (restyle everything).
    func linesToRestyle(since before: StyledState) -> IndexSet? {
        func full(_ reason: String) -> IndexSet? { lastFullRestyleReason = reason; return nil }
        guard incrementalRestyleEnabled, !sourceMode, let tv = textView, let storage = tv.textStorage else { return full("off") }
        guard styledStamp == styleStamp else { return full("not styled with these settings") }
        guard styleWritesDuringAnalysis == 0 else { return full("styled during the analysis") }
        guard analysis.length == storage.length, before.analysis.length == before.text.utf16.count else { return full("stale analysis") }
        let newText = analyzedText as NSString
        guard let edited = editedSinceStyle.range, NSMaxRange(edited) <= newText.length, edited.length >= editedSinceStyle.delta,
              before.analysis.length + editedSinceStyle.delta == newText.length else { return full("no edit recorded") }
        let edit = TextEdit(range: NSRange(location: edited.location, length: edited.length - editedSinceStyle.delta),
                            replacement: newText.substring(with: edited), selection: NSRange(location: NSMaxRange(edited), length: 0))
        // The texts must be the same, unit for unit, outside what was recorded (anything else wrote the storage without being seen).
        guard Self.sameUnits(before.text as NSString, NSRange(location: 0, length: edit.range.location),
                             newText, NSRange(location: 0, length: edit.range.location)),
              Self.sameUnits(before.text as NSString, NSRange(location: NSMaxRange(edit.range), length: before.analysis.length - NSMaxRange(edit.range)),
                             newText, NSRange(location: NSMaxRange(edited), length: newText.length - NSMaxRange(edited)))
        else { return full("text changed outside the recorded edit") }
        syncMathColumn()
        guard preview.mathColumn == before.preview.mathColumn else { return full("math column") }
        guard !styler.mathCache.needsTrim(formulas: analysis.math.count) else { return full("math cache") }
        let selection = tv.selectedRange()
        guard let change = StyleChange.between(before.analysis, analysis, edit: edit, oldHidden: before.hidden, selection: selection)
        else { return full("analysis changed beyond the edit") }
        var dirty = change.dirtyLines
        let old = before.preview, new = preview
        let lineCount = analysis.lines.count

        // Reserved room and collapsed sources are keyed by a block's first line and change its lines.
        func block(new line: Int) {
            guard line >= 0, line < lineCount else { return }
            if let e = analysis.collapsibleExtent(containingLine: line) { dirty.insert(integersIn: e.first...e.last) } else { dirty.insert(line) }
        }
        func block(old line: Int) {
            if let e = before.analysis.collapsibleExtent(containingLine: line) {
                dirty.insert(integersIn: change.newLines(forOld: e.first...e.last))
            } else if let n = change.newLine(forOld: line) { dirty.insert(n) }
        }
        var movedHeights: [Int: CGFloat] = [:]
        for (line, h) in old.heights {
            if let n = change.newLine(forOld: line) { movedHeights[n] = h } else { block(old: line) }
        }
        for line in Set(movedHeights.keys).union(new.heights.keys) where movedHeights[line] != new.heights[line] {
            block(new: line)
            if let o = old.heights.first(where: { change.newLine(forOld: $0.key) == line })?.key { block(old: o) }
        }
        var movedCollapsed = Set<Int>()
        for line in old.collapsed {
            if let n = change.newLine(forOld: line) { movedCollapsed.insert(n) } else { block(old: line) }
        }
        for line in movedCollapsed.symmetricDifference(new.collapsed) {
            block(new: line)
            if movedCollapsed.contains(line), let o = old.collapsed.first(where: { change.newLine(forOld: $0) == line }) { block(old: o) }
        }

        // Folds: hidden lines and the headers that show a chevron or a chip.
        let movedFolded = FoldedLines(old.folded.ranges.map { change.newLines(forOld: $0) })
        for r in movedFolded.symmetricDifference(new.folded) { dirty.insert(integersIn: r.clamped(to: 0...(lineCount - 1))) }
        var movedHeaders: [Int: FoldHeader] = [:]
        for (line, header) in old.foldHeaders {
            guard let n = change.newLine(forOld: line), let f = change.newLine(forOld: header.firstLine),
                  let l = change.newLine(forOld: header.lastLine) else {
                dirty.insert(integersIn: change.newLines(forOld: line...line))
                continue
            }
            var moved = header
            moved.firstLine = f; moved.lastLine = l
            movedHeaders[n] = moved
        }
        for line in Set(movedHeaders.keys).union(new.foldHeaders.keys) where movedHeaders[line] != new.foldHeaders[line] {
            if line < lineCount { dirty.insert(line) }
        }

        guard Double(dirty.count) <= Double(lineCount) * StyleChange.maxDirtyShare || dirty.count <= 8 else { return full("too many lines") }
        lastFullRestyleReason = nil
        lastDirtyLines = dirty
        return dirty
    }

    /// Whether two stretches hold the same UTF-16 units (a literal comparison: canonically equivalent text is not the same here).
    static func sameUnits(_ a: NSString, _ ra: NSRange, _ b: NSString, _ rb: NSRange) -> Bool {
        guard ra.length == rb.length, NSMaxRange(ra) <= a.length, NSMaxRange(rb) <= b.length else { return false }
        let chunk = 4_096
        var x = [unichar](repeating: 0, count: chunk), y = [unichar](repeating: 0, count: chunk)
        var done = 0
        while done < ra.length {
            let n = min(chunk, ra.length - done)
            a.getCharacters(&x, range: NSRange(location: ra.location + done, length: n))
            b.getCharacters(&y, range: NSRange(location: rb.location + done, length: n))
            if memcmp(x, y, n * MemoryLayout<unichar>.size) != 0 { return false }
            done += n
        }
        return true
    }

    /// Styles `lines` on a copy of the text and writes onto the storage only what differs within those lines.
    func restyle(lines: IndexSet) {
        guard let tv = textView, let storage = tv.textStorage, storage.length > 0 else { return }
        isStyling = true
        defer { isStyling = false }
        let sel = tv.selectedRange()
        // Whole lines up to the next line's start, so the line break between them is reset as a full restyle resets it.
        var regions: [NSRange] = []
        for r in lines.rangeView where r.lowerBound < analysis.lines.count {
            let first = r.lowerBound, last = min(r.upperBound, analysis.lines.count) - 1
            let from = analysis.lines[first].range.location
            let to = last + 1 < analysis.lines.count ? analysis.lines[last + 1].range.location : storage.length
            if to > from { regions.append(NSRange(location: from, length: to - from)) }
        }
        // A few lines: a `LineStylingStorage` (one copy of the text, and only what is written gets fixed). Its attribute reads go
        // through Swift dictionary bridging, which is fine for a few lines and was not for a whole document (a debug test process
        // fixing every line of a 2,800-line document through it grew past 39 GB), so a large restyle takes the plain copy.
        let written = regions.reduce(0) { $0 + $1.length }
        let copy: NSTextStorage = written <= Self.lineStylingLimit ? LineStylingStorage(text: storage.mutableString.copy() as! NSString)
            : NSTextStorage(string: storage.string)
        copy.beginEditing()
        for r in regions { copy.setAttributes(styler.baseAttributes(), range: r) }
        copy.endEditing()
        styler.style(lines: Set(lines), storage: copy, analysis: analysis, selection: sel, preview: preview)
        StyleDiff.apply(copy, to: storage, in: regions)
        lastHidden = analysis.hiddenMarkerIndices(selection: sel)
        tv.typingAttributes = typingAttributes(at: sel)
        scheduleReposition()
    }

    /// The line-level look of the text where `selection` starts, for the next typed character (2026-11-27-perf-pass, stage 4b): typed
    /// with the body look, a character in a code block, heading, quote or list item had to be restyled, and that second edit of the
    /// storage, after the text view had laid the line out again, left the layout of everything below it to be redone (about 30 ms on
    /// an 1,800-line document, wherever the caret was). Only the attributes a whole line shares are taken (font, colour, paragraph,
    /// block background, quote and callout bars), never a character's own mark or kern, and never a hidden character's look; at
    /// the start of a line the first character of the line is read, and the body look is the answer when there is nothing visible.
    func typingAttributes(at selection: NSRange) -> [NSAttributedString.Key: Any] {
        let base = styler.baseAttributes()
        guard let storage = textView?.textStorage, storage.length > 0, selection.location <= storage.length else { return base }
        let text = storage.mutableString
        func isBreak(_ i: Int) -> Bool { let c = text.character(at: i); return c == 10 || c == 13 }
        var i = selection.location - 1
        // (Past an emoji, a CJK character or a ✓ back to an ASCII one: those hold the fallback font AppKit gave them when it fixed
        // the attributes, not the line's, and a key typed with it was restyled in a second edit. Every font the styler uses has
        // ASCII. None before the caret in this line: the old rule.)
        var j = i
        while j >= 0, !isBreak(j), text.character(at: j) >= 0x80 { j -= 1 }
        if j >= 0, !isBreak(j) { i = j }
        if i < 0 || isBreak(i) { i = selection.location }            // (the start of a line: its first character)
        guard i >= 0, i < storage.length, !isBreak(i) else { return base }
        let attributes = storage.attributes(at: i, effectiveRange: nil)
        guard let font = attributes[.font] as? NSFont, font.pointSize >= 1,
              let colour = attributes[.foregroundColor] as? NSColor, colour.alphaComponent > 0 else { return base }
        var out: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: colour]
        for key in Self.lineAttributes { if let v = attributes[key] { out[key] = v } }
        return out
    }

    /// The most characters `restyle(lines:)` styles through a `LineStylingStorage` (about 200 lines of prose).
    static let lineStylingLimit = 16_384
    static let lineAttributes: [NSAttributedString.Key] = [.paragraphStyle, .dwBlockBackground, .dwQuoteDepth, .dwQuoteBarColor, .dwCalloutBar]
}

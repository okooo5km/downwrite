import XCTest
import AppKit
import Darwin
@testable import Downwrite
import DownwriteCore

// Perf baseline probes (okooo5km(十里)). Skipped unless DW_PERF is set; document from DW_PERF_DOC, plain control from DW_PERF_PLAIN
// (a built-in 50-line document is used when it is unset). Every probe prints `PERF: <name> <value>` lines.

@MainActor
final class PerfProbeTests: XCTestCase {

    // MARK: helpers

    private func benchText() throws -> String {
        let path = try XCTUnwrap(ProcessInfo.processInfo.environment["DW_PERF_DOC"], "DW_PERF_DOC not set")
        return try String(contentsOfFile: path, encoding: .utf8)
    }

    private func plainText() -> String {
        if let p = ProcessInfo.processInfo.environment["DW_PERF_PLAIN"], let t = try? String(contentsOfFile: p, encoding: .utf8) { return t }
        return longPlainDocument(paragraphs: 25, words: 40)
    }

    private func wall() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }

    private func median(_ xs: [Double]) -> Double { let s = xs.sorted(); return s.isEmpty ? 0 : s[s.count / 2] }

    private func ms(_ x: Double) -> String { String(format: "%.2f", x * 1000) }

    /// (cpu, wall) seconds of `body`.
    private func timed(_ body: () -> Void) -> (cpu: Double, wall: Double) {
        let c0 = threadCPUSeconds(), w0 = wall()
        body()
        return (threadCPUSeconds() - c0, wall() - w0)
    }

    struct Series { var cpu: [Double] = [], wall: [Double] = [] }

    /// Runs `prep` (untimed), `body` (timed), `after` (untimed) `warm + n` times; prints median/max cpu and wall in ms.
    @discardableResult
    private func probe(_ name: String, warm: Int = 2, n: Int = 10, prep: () -> Void = {}, body: () -> Void, after: () async -> Void = {}) async -> Series {
        var s = Series()
        for i in 0..<(warm + n) {
            prep()
            let t = timed(body)
            await after()
            if i >= warm { s.cpu.append(t.cpu); s.wall.append(t.wall) }
        }
        report(name, s)
        return s
    }

    private func report(_ name: String, _ s: Series) {
        print("PERF: \(name) cpu_ms median=\(ms(median(s.cpu))) max=\(ms(s.cpu.max() ?? 0)) min=\(ms(s.cpu.min() ?? 0)) | wall_ms median=\(ms(median(s.wall))) max=\(ms(s.wall.max() ?? 0)) n=\(s.cpu.count)")
    }

    /// Runs the run loop (GCD closures) and yields the main actor (Swift concurrency tasks, e.g. card renders) `times` times.
    private func pump(_ times: Int = 3) async {
        for _ in 0..<times { RunLoop.current.run(until: Date().addingTimeInterval(0.002)); await Task.yield() }
    }

    private func timedA(_ body: () async -> Void) async -> (cpu: Double, wall: Double) {
        let c0 = threadCPUSeconds(), w0 = wall()
        await body()
        return (threadCPUSeconds() - c0, wall() - w0)
    }

    /// Pumps the run loop until the diagram renderer has stopped rendering for 0.6 s (cards settled). Returns the wall seconds it took.
    private func settle(_ h: EditorHarness, timeout: TimeInterval = 40) async -> Double {
        let t0 = wall()
        var last = DiagramRenderer.shared.renderCount
        var stableSince = wall()
        while wall() - t0 < timeout {
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
            try? await Task.sleep(nanoseconds: 10_000_000)
            let c = DiagramRenderer.shared.renderCount
            if c != last { last = c; stableSince = wall() }
            if wall() - stableSince > 0.6 && wall() - t0 > 0.8 { break }
        }
        return wall() - stableSince > 0.6 ? (stableSince - t0) : (wall() - t0)
    }

    private func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    private func residentMB() -> Double {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count) }
        }
        return kr == KERN_SUCCESS ? Double(info.resident_size) / 1_048_576 : -1
    }

    private func layoutAll(_ h: EditorHarness) {
        let lm = h.textView.layoutManager!
        lm.ensureLayout(for: h.textView.textContainer!)
    }

    private func lines(_ t: String) -> [Substring] { t.split(separator: "\n", omittingEmptySubsequences: false) }

    /// The first `fraction` of the text, cut at a blank line outside a fence.
    private func truncated(_ t: String, fraction: Double) -> String {
        let ls = lines(t)
        var cut = Int(Double(ls.count) * fraction)
        var inFence = false
        var best = cut
        for (i, l) in ls.enumerated() {
            if l.hasPrefix("```") { inFence.toggle() }
            if i >= cut, !inFence, l.isEmpty { best = i; break }
        }
        cut = best
        return ls[0..<cut].joined(separator: "\n") + "\n"
    }

    /// UTF-16 offsets of the end of plain prose paragraphs (a line starting with a capital that holds `**bold`).
    private func paragraphEnds(_ t: String) -> [Int] {
        var out: [Int] = []
        var offset = 0
        for l in lines(t) {
            let n = l.utf16.count
            if let f = l.first, f.isUppercase, l.contains("**bold"), !l.hasPrefix("|") { out.append(offset + n) }
            offset += n + 1
        }
        return out
    }

    /// The end of the first line after the `n`-th prose paragraph end that satisfies `matches`.
    private func lineEnd(_ t: String, ofLineAfter n: Int, where matches: (Substring) -> Bool) -> Int? {
        var offset = 0, seen = 0
        for l in lines(t) {
            let len = l.utf16.count
            if let f = l.first, f.isUppercase, l.contains("**bold"), !l.hasPrefix("|") { seen += 1 }
            if seen > n, matches(l) { return offset + len }
            offset += len + 1
        }
        return nil
    }

    private func codeBlockInnerOffset(_ t: String, language: String = "swift", after skip: Int = 0) -> Int? {
        var offset = 0, seen = 0, inFence = false, inTarget = false, lineInBlock = 0
        for l in lines(t) {
            let n = l.utf16.count
            if l.hasPrefix("```") {
                if !inFence { inFence = true; inTarget = l == Substring("```" + language) && { seen += 1; return seen > skip }(); lineInBlock = 0 }
                else { inFence = false; inTarget = false }
            } else if inFence, inTarget {
                lineInBlock += 1
                if lineInBlock == 4 { return offset + n }
            }
            offset += n + 1
        }
        return nil
    }

    private func makeHarness(_ text: String, size: NSSize = NSSize(width: 1100, height: 800)) -> EditorHarness {
        let h = EditorHarness(text: text, size: size)
        closeWhenDone(h)
        return h
    }

    // MARK: a. open

    func testOpen() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DW_PERF"] != nil)
        let text = try benchText()
        print("PERF: doc lines=\(lines(text).count) utf16=\(text.utf16.count)")
        _ = NSApplication.shared

        await probe("open.analyze", body: { _ = MarkdownAnalyzer.analyze(text) })

        // Full open, N times (each builds a fresh window, cold diagram cache).
        var initS = Series(), layoutS = Series(), settleS = Series()
        var styleS = Series(), restyleS = Series()
        for i in 0..<6 {
            DiagramRenderer.shared.clearCache()
            var h: EditorHarness!
            let tInit = timed { h = EditorHarness(text: text, size: NSSize(width: 1100, height: 800)) }
            let tLayout = timed { self.layoutAll(h) }
            let settleWall = await settle(h)
            let tStyle = timed {
                h.coordinator.styler.styleAll(storage: h.storage, analysis: h.coordinator.analysis, selection: h.textView.selectedRange(), preview: h.coordinator.preview)
            }
            let tRestyle = timed { h.coordinator.restyleAll() }
            if i >= 1 {
                initS.cpu.append(tInit.cpu); initS.wall.append(tInit.wall)
                layoutS.cpu.append(tLayout.cpu); layoutS.wall.append(tLayout.wall)
                settleS.wall.append(settleWall); settleS.cpu.append(0)
                styleS.cpu.append(tStyle.cpu); styleS.wall.append(tStyle.wall)
                restyleS.cpu.append(tRestyle.cpu); restyleS.wall.append(tRestyle.wall)
            }
            if i == 5 {
                print("PERF: open.diagramRenders=\(DiagramRenderer.shared.renderCount) cache=\(DiagramRenderer.shared.cacheStatistics)")
                print("PERF: open.mathTypeset styler=\(h.coordinator.styler.mathCache.typesetCount) overlay=\(h.coordinator.mathOverlay.cache.typesetCount) tableMeasures=\(h.coordinator.overlay.tableLayoutsMeasured)")
            }
            h.window.isReleasedWhenClosed = false
            h.window.close()
            h = nil
            await pump(5)
        }
        report("open.init(attach: analysis+styleAll+first layout of visible)", initS)
        report("open.ensureLayoutAfterInit(rest of container)", layoutS)
        report("open.settleCards(wall after layout; cpu col unused)", settleS)
        report("open.styleAll-again(no-op diff)", styleS)
        report("open.restyleAll-again", restyleS)
    }

    // MARK: b. keystroke

    private func keystroke(_ label: String, text: String, caretAt offset: Int) async {
        let h = makeHarness(text)
        if ProcessInfo.processInfo.environment["DW_PERF_INCREMENTAL"] != nil { h.coordinator.incrementalAnalysisEnabled = true }
        h.pinColumnWidth()
        layoutAll(h)
        _ = await settle(h, timeout: 25)
        h.placeCaret(at: offset)
        await pump(3)
        // Which characters get their glyphs generated per key (a proxy delegate that records the ranges and forwards everything).
        let glyphs = GlyphRecorder(target: h.textView.layoutManager!.delegate as! NSObject)
        h.textView.layoutManager!.delegate = glyphs
        var glyphChars: [Int] = [], glyphCalls: [Int] = [], restyleCPU: [Double] = []
        h.coordinator.restyleTimer = { work in let t0 = threadCPUSeconds(); work(); restyleCPU.append(threadCPUSeconds() - t0) }
        var total = Series(), layout = Series(), pumpS = Series(), display = Series()
        let inc0 = h.coordinator.incrementalRestyles, full0 = h.coordinator.fullRestyles
        let ia0 = h.coordinator.incrementalAnalyses, fa0 = h.coordinator.fullAnalyses
        for i in 0..<12 {
            h.window.makeFirstResponder(h.textView)
            glyphs.ranges.removeAll()
            let t = timed { h.type("x") }
            if i >= 2 { glyphChars.append(glyphs.ranges.reduce(0) { $0 + $1.length }); glyphCalls.append(glyphs.ranges.count) }
            let l = timed { self.layoutAll(h) }
            let p = await timedA { await self.pump(3) }
            let d = timed { h.textView.displayIfNeeded() }
            if i >= 2 { total.cpu.append(t.cpu); total.wall.append(t.wall); layout.cpu.append(l.cpu); layout.wall.append(l.wall)
                pumpS.cpu.append(p.cpu); pumpS.wall.append(p.wall); display.cpu.append(d.cpu); display.wall.append(d.wall) }
            h.textView.deleteBackward(nil)
            await pump(2)
        }
        // DW_PERF_KEYLOOP=<seconds> (with DW_PERF_KEYLOOP_LABEL=<label>): keep typing and deleting a key so `sample` can attribute it.
        if let s = ProcessInfo.processInfo.environment["DW_PERF_KEYLOOP"], let seconds = Double(s),
           ProcessInfo.processInfo.environment["DW_PERF_KEYLOOP_LABEL"] ?? "middle" == label {
            if let f = ProcessInfo.processInfo.environment["DW_PERF_PIDFILE"] { try? "\(getpid())".write(toFile: f, atomically: true, encoding: .utf8) }
            let end = wall() + seconds
            var keys = 0
            while wall() < end { h.type("x"); h.textView.deleteBackward(nil); keys += 2 }
            print("PERF: key.\(label).keyloop edits=\(keys) seconds=\(seconds)")
        }
        h.coordinator.restyleTimer = nil
        h.textView.layoutManager!.delegate = glyphs.target as? NSLayoutManagerDelegate
        print("PERF: key.\(label).glyphsPerKey chars median=\(glyphChars.sorted()[glyphChars.count / 2]) max=\(glyphChars.max() ?? 0) calls median=\(glyphCalls.sorted()[glyphCalls.count / 2]) restyle_cpu_ms median=\(ms(median(restyleCPU)))")
        print("PERF: key.\(label).lastDirtyLines \(h.coordinator.lastDirtyLines.map { Array($0.rangeView.map { "\($0.lowerBound)-\($0.upperBound - 1)" }) } ?? [])")
        print("PERF: key.\(label).restylePaths incremental=\(h.coordinator.incrementalRestyles - inc0) full=\(h.coordinator.fullRestyles - full0) lastFullReason=\(h.coordinator.lastFullRestyleReason ?? "-")")
        print("PERF: key.\(label).analysisPaths incremental=\(h.coordinator.incrementalAnalyses - ia0) full=\(h.coordinator.fullAnalyses - fa0) lastFallback=\(h.coordinator.lastAnalysisFallback ?? "-")")
        report("key.\(label).insertText(analyze+style+textDidChange)", total)
        report("key.\(label).ensureLayoutAfter", layout)
        report("key.\(label).pumpRunLoop(overlay sync/reposition)", pumpS)
        report("key.\(label).displayIfNeeded", display)
        // standalone phases at this state
        let cur = h.textView.string
        await probe("key.\(label).phase.analyze", body: { _ = MarkdownAnalyzer.analyze(cur) })
        await probe("key.\(label).phase.styleAll(noop diff)", body: {
            h.coordinator.styler.styleAll(storage: h.storage, analysis: h.coordinator.analysis, selection: h.textView.selectedRange(), preview: h.coordinator.preview)
        })
    }

    func testKeystroke() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DW_PERF"] != nil)
        let text = try benchText()
        let ends = paragraphEnds(text)
        XCTAssertGreaterThan(ends.count, 20)
        await keystroke("top", text: text, caretAt: ends[2])
        await keystroke("middle", text: text, caretAt: ends[ends.count / 2])
        await keystroke("nearEnd", text: text, caretAt: ends[ends.count - 3])
        if let o = codeBlockInnerOffset(text, after: 2) { await keystroke("inCodeBlock", text: text, caretAt: o) }
        if let o = lineEnd(text, ofLineAfter: ends.count / 2, where: { $0.hasPrefix("- ") && $0.count > 6 }) { await keystroke("inList", text: text, caretAt: o) }
        if let o = lineEnd(text, ofLineAfter: ends.count / 2, where: { $0.hasPrefix("## ") }) { await keystroke("inHeading", text: text, caretAt: o) }
        // scaling: quarter, half, full middle paragraph
        for f in [0.25, 0.5] + (ProcessInfo.processInfo.environment["DW_PERF_BIG"] != nil ? [1.7] : []) {
            // (1.7: the document with its first 70 % appended again, about 3,000 lines.)
            let t = f > 1 ? text + "\n\n" + truncated(text, fraction: f - 1) : truncated(text, fraction: f)
            let e = paragraphEnds(t)
            print("PERF: scale.doc fraction=\(f) lines=\(lines(t).count)")
            await keystroke("scale\(Int(f * 100))pct.middle", text: t, caretAt: e[e.count / 2])
        }
    }

    /// K0 (2026-11-28): every piece of a keystroke's main-thread work besides the analysis, each timed alone at the state a keystroke
    /// leaves (one character typed in the middle of the document), so the floor without the analysis is known.
    func testKeyPathPieces() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DW_PERF"] != nil)
        let text = try benchText()
        let ends = paragraphEnds(text)
        let h = makeHarness(text)
        h.pinColumnWidth()
        layoutAll(h)
        _ = await settle(h, timeout: 25)
        h.placeCaret(at: ends[ends.count / 2])
        await pump(3)
        h.window.makeFirstResponder(h.textView)
        h.type("x")
        await pump(3)
        let c = h.coordinator, tv = h.textView
        let s = tv.string
        var other = s; other.append("y")
        let previous = c.analysis
        var prevText = s; prevText.remove(at: prevText.utf16.index(prevText.startIndex, offsetBy: ends[ends.count / 2]))
        await probe("piece.tv.string(bridge+utf16 count)", body: { _ = tv.string.utf16.count })
        await probe("piece.compare(equal strings, update(text:))", body: { _ = tv.string != s })
        await probe("piece.compare(differ at end)", body: { _ = other != s })
        await probe("piece.analyze", body: { _ = MarkdownAnalyzer.analyze(s) })
        await probe("piece.previewBlocks", body: { _ = c.analysis.previewBlocks })
        await probe("piece.overlay.sync", body: { c.overlay.sync(blocks: c.analysis.previewBlocks, style: HTMLPageStyle(fontFamily: c.typography.choice.cssFontFamily, fontSize: Double(c.typography.size), lineHeight: Double(c.typography.lineHeight) * 1.2, palette: c.styler.palette), tableStyle: DataTableCardStyle(font: c.typography.font(), lineHeight: c.typography.lineHeight * 1.2)) })
        await probe("piece.syncMath", body: { c.syncMath() })
        await probe("piece.tableOverlay.sync", body: { c.tableOverlay.sync() })
        await probe("piece.tocOverlay.sync", body: { c.tocOverlay.sync(blocks: c.analysis.tocBlocks, rows: c.analysis.tableOfContents.rows) })
        await probe("piece.tableOfContents", body: { _ = c.analysis.tableOfContents })
        await probe("piece.combinedHeights", body: { _ = c.combinedHeights() })
        await probe("piece.collapsedBlocks", body: { _ = c.collapsedBlocks(selection: tv.selectedRange()) })
        await probe("piece.preview.setFolds", body: { c.preview.setFolds(c.foldState, analysis: c.analysis, selection: tv.selectedRange()) })
        await probe("piece.syncCodeBlocks", body: { c.syncCodeBlocks() })
        await probe("piece.syncActiveCallout", body: { c.syncActiveCallout() })
        await probe("piece.sameUnits(whole text)", body: {
            _ = EditorCoordinator.sameUnits(prevText as NSString, NSRange(location: 0, length: 1000), s as NSString, NSRange(location: 0, length: 1000))
            _ = EditorCoordinator.sameUnits(s as NSString, NSRange(location: 0, length: s.utf16.count), s as NSString, NSRange(location: 0, length: s.utf16.count))
        })
        let o = ends[ends.count / 2]
        let edit = TextEdit(range: NSRange(location: o, length: 0), replacement: "x", selection: NSRange(location: o + 1, length: 0))
        let old = MarkdownAnalyzer.analyze(prevText)
        await probe("piece.StyleChange.between", body: {
            _ = StyleChange.between(old, previous, edit: edit, oldHidden: old.hiddenMarkerIndices(selection: NSRange(location: o, length: 0)), selection: tv.selectedRange())
        })
        await probe("piece.hiddenMarkerIndices", body: { _ = previous.hiddenMarkerIndices(selection: tv.selectedRange()) })
        await probe("piece.NSTextStorage(string:) copy", body: { _ = NSTextStorage(string: h.storage.string) })
        let line = c.analysis.lineIndex(at: o)
        await probe("piece.restyle(lines: one line)", body: { c.restyle(lines: IndexSet(integer: line)) })
        await probe("piece.typingAttributes", body: { _ = c.typingAttributes(at: tv.selectedRange()) })
        await probe("piece.reanalyze(whole, no text change)", body: { c.reanalyze() })
        // DW_PERF_LOOP=<seconds>: keep restyling one line so `sample` can attribute it.
        if let s = ProcessInfo.processInfo.environment["DW_PERF_LOOP"], let seconds = Double(s) {
            if let f = ProcessInfo.processInfo.environment["DW_PERF_PIDFILE"] { try? "\(getpid())".write(toFile: f, atomically: true, encoding: .utf8) }
            let end = wall() + seconds
            while wall() < end { c.restyle(lines: IndexSet(integer: line)) }
        }
    }

    // MARK: c. caret move

    func testCaretMove() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DW_PERF"] != nil)
        let text = try benchText()
        let ends = paragraphEnds(text)
        let h = makeHarness(text)
        h.pinColumnWidth()
        layoutAll(h)
        _ = await settle(h, timeout: 25)
        let a = ends[ends.count / 2], b = ends[ends.count / 2 + 1]
        h.placeCaret(at: a)
        await pump(3)
        var flip = false
        await probe("caretMove.middle(paragraph to next paragraph)", n: 20, body: {
            flip.toggle()
            h.textView.setSelectedRange(NSRange(location: flip ? b : a, length: 0))
        }, after: { await self.pump(2) })
    }

    // MARK: d/e. resize

    private func resizeRun(_ label: String, text: String, scrolledToMiddle: Bool) async {
        let h = makeHarness(text)
        layoutAll(h)
        _ = await settle(h, timeout: 25)
        h.textView.setFrameSize(h.textView.frame.size)
        layoutAll(h)
        if scrolledToMiddle {
            let clip = h.scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: max(0, (h.textView.frame.height - clip.bounds.height) / 2)))
            h.scroll.reflectScrolledClipView(clip)
        }
        h.textView.displayIfNeeded()
        await pump(5)
        let base = h.window.frame
        // 1100 -> 780 -> 1100 in 8 pt steps = 80 steps. Variant A: set frame, pump (async closure), display.
        func widths() -> [CGFloat] { (0...40).map { 1100 - CGFloat($0) * 8 } + (1...40).map { 780 + CGFloat($0) * 8 } }
        var setS = Series(), pumpS = Series(), dispS = Series(), totS = Series()
        let tm0 = h.coordinator.overlay.tableLayoutsMeasured
        let r0 = DiagramRenderer.shared.renderCount
        let ty0 = h.coordinator.styler.mathCache.typesetCount + h.coordinator.mathOverlay.cache.typesetCount
        for (i, w) in widths().enumerated() {
            var f = base; f.size.width = w
            let t1 = timed { h.window.setFrame(f, display: false) }
            let t2 = await timedA { await self.pump(3) }
            let t3 = timed { h.window.displayIfNeeded() }
            if i > 1 {
                setS.cpu.append(t1.cpu); setS.wall.append(t1.wall); pumpS.cpu.append(t2.cpu); pumpS.wall.append(t2.wall)
                dispS.cpu.append(t3.cpu); dispS.wall.append(t3.wall)
                totS.cpu.append(t1.cpu + t2.cpu + t3.cpu); totS.wall.append(t1.wall + t2.wall + t3.wall)
            }
        }
        report("resize.\(label).A.setFrame(relayout)", setS)
        report("resize.\(label).A.pumpAsync(reposition+mathColumn)", pumpS)
        report("resize.\(label).A.displayIfNeeded", dispS)
        report("resize.\(label).A.TOTAL", totS)
        print("PERF: resize.\(label).counters tableLayoutsMeasured+\(h.coordinator.overlay.tableLayoutsMeasured - tm0) diagramRenders+\(DiagramRenderer.shared.renderCount - r0) mathTypeset+\(h.coordinator.styler.mathCache.typesetCount + h.coordinator.mathOverlay.cache.typesetCount - ty0) (80 steps)")

        // Variant B: set frame (no pump), then each reposition piece timed by hand, then drain.
        var setB = Series(), dg = Series(), mt = Series(), tb = Series(), tc = Series(), mc = Series(), drain = Series()
        for (i, w) in widths().enumerated() {
            var f = base; f.size.width = w
            let t1 = timed { h.window.setFrame(f, display: false) }
            let an = h.coordinator.analysis
            let t2 = timed { h.coordinator.overlay.reposition(analysis: an) }
            let t3 = timed { h.coordinator.mathOverlay.reposition(analysis: an) }
            let t4 = timed { h.coordinator.tableOverlay.reposition() }
            let t5 = timed { h.coordinator.tocOverlay.reposition() }
            let t6 = timed { h.coordinator.mathColumnMayHaveChanged() }
            let t7 = await timedA { await self.pump(3); h.window.displayIfNeeded() }
            if i > 1 {
                setB.cpu.append(t1.cpu); setB.wall.append(t1.wall)
                dg.cpu.append(t2.cpu); dg.wall.append(t2.wall); mt.cpu.append(t3.cpu); mt.wall.append(t3.wall)
                tb.cpu.append(t4.cpu); tb.wall.append(t4.wall); tc.cpu.append(t5.cpu); tc.wall.append(t5.wall)
                mc.cpu.append(t6.cpu); mc.wall.append(t6.wall); drain.cpu.append(t7.cpu); drain.wall.append(t7.wall)
            }
        }
        report("resize.\(label).B.setFrame", setB)
        report("resize.\(label).B.diagramOverlay.reposition", dg)
        report("resize.\(label).B.mathOverlay.reposition", mt)
        report("resize.\(label).B.tableOverlay.reposition", tb)
        report("resize.\(label).B.tocOverlay.reposition", tc)
        report("resize.\(label).B.mathColumnMayHaveChanged", mc)
        report("resize.\(label).B.drain+display(second reposition by scheduled closure)", drain)
    }

    func testResizeBench() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DW_PERF"] != nil)
        let text = try benchText()
        await resizeRun("bench.top", text: text, scrolledToMiddle: false)
        await resizeRun("bench.middle", text: text, scrolledToMiddle: true)
    }

    func testResizePlainControl() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DW_PERF"] != nil)
        await resizeRun("plain50.top", text: plainText(), scrolledToMiddle: false)
    }

    // MARK: f. memory

    func testMemory() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DW_PERF"] != nil)
        let text = try benchText()
        _ = NSApplication.shared
        await pump(5)
        print("PERF: memory.before footprint_MB=\(String(format: "%.1f", footprintMB())) resident_MB=\(String(format: "%.1f", residentMB()))")
        var h: EditorHarness? = EditorHarness(text: text, size: NSSize(width: 1100, height: 800))
        layoutAll(h!)
        _ = await settle(h!)
        h!.textView.displayIfNeeded()
        print("PERF: memory.afterOpen footprint_MB=\(String(format: "%.1f", footprintMB())) resident_MB=\(String(format: "%.1f", residentMB())) diagramCache=\(DiagramRenderer.shared.cacheStatistics)")
        h!.window.isReleasedWhenClosed = false
        h!.window.close()
        h = nil
        for _ in 0..<20 { await pump(5); autoreleasepool {} }
        print("PERF: memory.afterClose footprint_MB=\(String(format: "%.1f", footprintMB())) resident_MB=\(String(format: "%.1f", residentMB())) diagramCache=\(DiagramRenderer.shared.cacheStatistics)")
        DiagramRenderer.shared.clearCache()
        await pump(5)
        print("PERF: memory.afterClearDiagramCache footprint_MB=\(String(format: "%.1f", footprintMB())) resident_MB=\(String(format: "%.1f", residentMB()))")
    }
}

/// A layout manager delegate in front of the real one: records every `shouldGenerateGlyphs` range, forwards that call and every
/// other delegate message to the real delegate.
final class GlyphRecorder: NSObject, NSLayoutManagerDelegate {
    let target: NSObject
    var ranges: [NSRange] = []
    init(target: NSObject) { self.target = target }
    override func responds(to aSelector: Selector!) -> Bool { super.responds(to: aSelector) || target.responds(to: aSelector) }
    override func forwardingTarget(for aSelector: Selector!) -> Any? { target.responds(to: aSelector) ? target : nil }
    func layoutManager(_ layoutManager: NSLayoutManager, shouldGenerateGlyphs glyphs: UnsafePointer<CGGlyph>, properties props: UnsafePointer<NSLayoutManager.GlyphProperty>,
                       characterIndexes charIndexes: UnsafePointer<Int>, font aFont: NSFont, forGlyphRange glyphRange: NSRange) -> Int {
        ranges.append(NSRange(location: charIndexes[0], length: glyphRange.length))
        return (target as! NSLayoutManagerDelegate).layoutManager!(layoutManager, shouldGenerateGlyphs: glyphs, properties: props,
                                                                   characterIndexes: charIndexes, font: aFont, forGlyphRange: glyphRange)
    }
}

// MARK: everyday operations (2026-11-28-everyday-ops): the synchronous cost of a change of look, with what it analysed and measured

extension PerfProbeTests {
    func testLookChanges() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DW_PERF"] != nil)
        let text = try String(contentsOfFile: try XCTUnwrap(ProcessInfo.processInfo.environment["DW_PERF_DOC"]), encoding: .utf8)
        let h = EditorHarness(text: text, size: NSSize(width: 1100, height: 800))
        closeWhenDone(h)
        let c = h.coordinator
        c.tableOverlay.voiceOverOverride = false
        h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
        for _ in 0..<60 { RunLoop.current.run(until: Date().addingTimeInterval(0.02)); await Task.yield() }
        // (The view in the middle of the document, as the real-app measurements have it.)
        let clip = h.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(0, h.textView.frame.height / 2)))
        h.scroll.reflectScrolledClipView(clip)
        for _ in 0..<60 { RunLoop.current.run(until: Date().addingTimeInterval(0.02)); await Task.yield() }
        let base = EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720)
        // (`DW_PERF_NO_COLOUR_EDITS`: colour-only edits handed to TextKit as before E2b, the "before" of the layout column.)
        DWLayoutManager.keepsLayoutOnColourEdits = ProcessInfo.processInfo.environment["DW_PERF_NO_COLOUR_EDITS"] == nil
        defer { DWLayoutManager.keepsLayoutOnColourEdits = true }
        let lm = h.textView.layoutManager!, container = h.textView.textContainer!
        func run(_ name: String, _ steps: [() -> Void]) async {
            var cpu: [Double] = []
            var layout: [Double] = []                               // the layout the next draw would pay for: to the bottom of the view
            var unlaid = 0
            var note = ""
            for round in 0..<7 {
                for step in steps {
                    let analyses = c.fullAnalyses + c.incrementalAnalyses, counts = c.tableOverlay.counts
                    let t0 = threadCPUSeconds()
                    step()
                    let dt = threadCPUSeconds() - t0
                    unlaid = lm.firstUnlaidCharacterIndex()
                    let t1 = threadCPUSeconds()
                    lm.ensureLayout(forBoundingRect: h.textView.visibleRect, in: container)
                    if round >= 1 { layout.append(threadCPUSeconds() - t1) }
                    let after = c.tableOverlay.counts
                    note = "analyses=\(c.fullAnalyses + c.incrementalAnalyses - analyses) gridMeasures=\(after.asleepMeasures - counts.asleepMeasures)+\(after.awakeMeasures - counts.awakeMeasures) asleepStylings=\(after.asleepStylings - counts.asleepStylings) cellStylings=\(after.cellStylings - counts.cellStylings) cellAnalyses=\(after.cellAnalyses - counts.cellAnalyses)"
                    if round >= 1 { cpu.append(dt) }
                    for _ in 0..<8 { RunLoop.current.run(until: Date().addingTimeInterval(0.01)); await Task.yield() }
                }
            }
            let s = cpu.sorted()
            let l = layout.sorted()
            print(String(format: "PROBE: %@ cpu_ms median=%.1f min=%.1f max=%.1f n=%d | layout after: median=%.1f max=%.1f firstUnlaid=%d of %d | last step: %@", name, s[s.count / 2] * 1000, s[0] * 1000, s[s.count - 1] * 1000, s.count, l[l.count / 2] * 1000, l[l.count - 1] * 1000, unlaid, h.textView.textStorage!.length, note))
        }
        print("PROBE: grids=\(c.tableOverlay.grids.count) awake=\(c.tableOverlay.grids.filter { !$0.isAsleep }.count) lines=\(c.analysis.lines.count)")
        func settings(_ change: (inout EditorSettings) -> Void) -> EditorSettings { var s = base; change(&s); return s }
        await run("appearance", [
            { h.window.appearance = NSAppearance(named: .darkAqua); c.appearanceDidChange() },
            { h.window.appearance = NSAppearance(named: .aqua); c.appearanceDidChange() },
        ])
        await run("theme", [
            { c.update(text: h.textView.string, settings: settings { $0.lightTheme = "catppuccin-latte" }) },
            { c.update(text: h.textView.string, settings: base) },
        ])
        await run("fontSize", [
            { c.update(text: h.textView.string, settings: settings { $0.size = 18 }) },
            { c.update(text: h.textView.string, settings: base) },
        ])
        await run("lineHeight", [
            { c.update(text: h.textView.string, settings: settings { $0.lineHeight = 1.6 }) },
            { c.update(text: h.textView.string, settings: base) },
        ])
        await run("columnWidth", [
            { c.update(text: h.textView.string, settings: settings { $0.width = 640 }) },
            { c.update(text: h.textView.string, settings: base) },
        ])
        var on: [Double] = [], off: [Double] = []
        for _ in 0..<6 {
            var t0 = threadCPUSeconds(); c.setSourceMode(true); on.append(threadCPUSeconds() - t0)
            for _ in 0..<8 { RunLoop.current.run(until: Date().addingTimeInterval(0.01)); await Task.yield() }
            t0 = threadCPUSeconds(); c.setSourceMode(false); off.append(threadCPUSeconds() - t0)
            for _ in 0..<8 { RunLoop.current.run(until: Date().addingTimeInterval(0.01)); await Task.yield() }
        }
        print(String(format: "PROBE: sourceView cpu_ms on median=%.1f off median=%.1f", on.sorted()[3] * 1000, off.sorted()[3] * 1000))

        // What each overlay does when only the palette changes, piece by piece (the calls `refreshPalette` and the pipeline make).
        var pieces: [String: [Double]] = [:]
        var notes: [String] = []
        func piece(_ name: String, _ body: () -> Void) { let t0 = threadCPUSeconds(); body(); pieces[name, default: []].append(threadCPUSeconds() - t0) }
        for round in 0..<6 {
            let palette = ThemeCatalog.palette(id: round % 2 == 0 ? ThemeCatalog.defaultDarkID : ThemeCatalog.defaultLightID, for: round % 2 == 0 ? .dark : .light)
            let renders = DiagramRenderer.shared.renderCount, csv = c.overlay.tableLayoutsMeasured, math = c.mathOverlay.cache.typesetCount
            c.styler.palette = palette
            piece("diagram.setPalette") { c.overlay.setPalette(palette) }
            piece("math.setPalette") { c.mathOverlay.setPalette(palette) }
            piece("tables.setPalette") { c.tableOverlay.setPalette() }
            let style = HTMLPageStyle(fontFamily: c.typography.choice.cssFontFamily, fontSize: Double(c.typography.size),
                                      lineHeight: Double(c.typography.lineHeight) * 1.2, palette: palette)
            piece("diagram.sync") {
                c.overlay.sync(blocks: c.analysis.previewBlocks, style: style,
                               tableStyle: DataTableCardStyle(font: c.typography.font(), lineHeight: c.typography.lineHeight * 1.2))
            }
            piece("math.sync") { c.syncMath() }
            piece("tables.sync") { c.tableOverlay.sync() }
            piece("toc.sync") { c.tocOverlay.sync(blocks: c.analysis.tocBlocks, rows: c.analysis.tableOfContents.rows) }
            for _ in 0..<30 { RunLoop.current.run(until: Date().addingTimeInterval(0.02)); await Task.yield() }
            notes.append("diagramRenders=\(DiagramRenderer.shared.renderCount - renders) csvMeasures=\(c.overlay.tableLayoutsMeasured - csv) mathTypesets=\(c.mathOverlay.cache.typesetCount - math)")
        }
        for (name, xs) in pieces.sorted(by: { $0.key < $1.key }) {
            print(String(format: "PROBE: palette piece %@ cpu_ms median=%.2f max=%.2f", name, xs.sorted()[xs.count / 2] * 1000, (xs.max() ?? 0) * 1000))
        }
        print("PROBE: palette pieces, per round: \(notes.joined(separator: " | "))")
    }

    /// Everyday edits on a document with tables (2026-11-28-everyday-ops, E3): CPU ms of the synchronous call for leaving the source
    /// view, a paste of 200 lines in the middle and its undo, a font size step, and deleting everything and undoing it; then what
    /// the cell-analysis cache holds. `DW_E3=off` switches the three E3 changes off through their seams (the numbers before).
    func testEverydayEdits() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DW_PERF"] != nil)
        let text = try String(contentsOfFile: try XCTUnwrap(ProcessInfo.processInfo.environment["DW_PERF_DOC"]), encoding: .utf8)
        let off = ProcessInfo.processInfo.environment["DW_E3"] == "off"
        let h = EditorHarness(text: text, size: NSSize(width: 1100, height: 800))
        closeWhenDone(h)
        let c = h.coordinator, o = c.tableOverlay!
        o.voiceOverOverride = false
        if off { o.keepsGridsThroughSourceView = false; o.matchesGridsByTable = false; o.cachesCellAnalyses = false }
        h.textView.layoutManager!.ensureLayout(for: h.textView.textContainer!)
        func idle(_ turns: Int = 12) async { for _ in 0..<turns { RunLoop.current.run(until: Date().addingTimeInterval(0.01)); await Task.yield() } }
        await idle(60)
        func toTheMiddle() {
            let clip = h.scroll.contentView
            clip.scroll(to: NSPoint(x: 0, y: max(0, h.textView.frame.height / 2)))
            h.scroll.reflectScrolledClipView(clip)
        }
        toTheMiddle()
        await idle(60)
        var times: [String: [Double]] = [:], notes: [String: String] = [:]
        func timed(_ name: String, _ body: () -> Void) {
            let before = o.counts
            let t0 = threadCPUSeconds()
            body()
            times[name, default: []].append(threadCPUSeconds() - t0)
            let a = o.counts
            notes[name] = "gridMeasures=\(a.asleepMeasures - before.asleepMeasures)+\(a.awakeMeasures - before.awakeMeasures) asleepStylings=\(a.asleepStylings - before.asleepStylings) cellAnalyses=\(a.cellAnalyses - before.cellAnalyses) hits=\(a.cellAnalysisHits - before.cellAnalysisHits)"
        }
        let base = EditorSettings(font: .avenirNext, size: 17, lineHeight: 1.45, width: 720)
        var bigger = base
        bigger.size = 18
        let lines = text.components(separatedBy: "\n")
        let chunk = lines[800..<1000].joined(separator: "\n") + "\n"
        let at = (lines[..<900].joined(separator: "\n") as NSString).length + 1
        let undo = try XCTUnwrap(h.textView.undoManager)
        for _ in 0..<6 {
            c.setSourceMode(true); await idle()
            timed("source view off") { c.setSourceMode(false) }; await idle()
            toTheMiddle(); await idle()
            timed("paste 200 lines") { h.textView.insertText(chunk, replacementRange: NSRange(location: at, length: 0)) }; await idle()
            timed("undo of the paste") { undo.undo() }; await idle()
            toTheMiddle(); await idle()
            timed("font size step") { c.update(text: h.textView.string, settings: bigger) }; await idle()
            timed("font size step") { c.update(text: h.textView.string, settings: base) }; await idle()
            timed("delete all") { h.textView.insertText("", replacementRange: NSRange(location: 0, length: (h.textView.string as NSString).length)) }; await idle()
            timed("undo of delete all") { undo.undo() }; await idle()
            XCTAssertEqual(h.textView.string, text)
            toTheMiddle(); await idle()
        }
        for name in ["source view off", "paste 200 lines", "undo of the paste", "font size step", "delete all", "undo of delete all"] {
            let s = (times[name] ?? []).dropFirst().sorted()
            print(String(format: "PROBE: E3 %@ %@ cpu_ms median=%.1f min=%.1f max=%.1f n=%d | last: %@", off ? "before" : "after", name,
                         s[s.count / 2] * 1000, s[0] * 1000, s[s.count - 1] * 1000, s.count, notes[name] ?? ""))
        }
        // What the cache holds for this document: the heap in use before and after a cache is filled with every cell of every table.
        let cells = MarkdownAnalyzer.analyze(text).tables.compactMap(\.model).flatMap { m in (0..<m.rowCount).flatMap { r in (0..<m.columnCount).map { m.cell(r, $0) } } }
        func heap() -> Int { var stats = malloc_statistics_t(); malloc_zone_statistics(nil, &stats); return stats.size_in_use }
        let analysed = cells.map { MarkdownAnalyzer.analyzeTableCell($0) }          // (so the fill below allocates only what the cache keeps)
        let before = heap()
        let cache = TableCellAnalysisCache()
        cache.analyze = { _ in analysed[0] }
        for (k, cell) in cells.enumerated() { cache.analyze = { _ in analysed[k] }; _ = cache.analysis(of: cell) }
        let held = heap() - before
        print("PROBE: E3c cache on this document: \(cells.count) cells, \(cache.count) texts, \(cache.units) units, heap +\(held) bytes; the editor's own: \(o.cellAnalysisCache.count) texts, \(o.cellAnalysisCache.units) units")
        withExtendedLifetime((cache, analysed)) {}
    }

    /// E4a: CPU per partial redraw of the `[TOC]` card of the document (20 pt strips at 2x, each clipped as AppKit clips a
    /// partial redraw), measuring every row as before, with nothing measured yet, and with the sizes kept.
    func testTOCCardStripDraw() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DW_PERF"] != nil)
        let rows = MarkdownAnalyzer.analyze(try benchText()).tableOfContents.rows
        let palette = Palette.palette(for: .light), font = NSFont.systemFont(ofSize: 15)
        func make() -> TOCCardView {
            let c = TOCCardView(palette: palette, font: font)
            c.apply(rows: rows, palette: palette, font: font)
            c.frame = NSRect(x: 0, y: 0, width: 720, height: c.cardHeight)
            return c
        }
        let size = make().bounds.size
        let w = Int(size.width) * 2, h = Int(size.height) * 2
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8, samplesPerPixel: 4,
                                                 hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: w * 4, bitsPerPixel: 32))
        let cg = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep)).cgContext
        cg.translateBy(x: 0, y: CGFloat(h)); cg.scaleBy(x: 2, y: -2)
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: cg, flipped: true)
        var strips: [NSRect] = [], y: CGFloat = 7
        while y + 20 <= size.height { strips.append(NSRect(x: 0, y: y, width: size.width, height: 20)); y += 20 }
        /// Median CPU ms of one strip draw over `passes` passes down the card.
        func perStrip(passes: Int, _ card: () -> TOCCardView) -> (ms: Double, measured: Double) {
            var times: [Double] = [], measured = 0
            for _ in 0..<passes {
                let c = card(), before = c.rowsMeasured
                for strip in strips {
                    cg.saveGState(); cg.clip(to: strip)
                    let c0 = threadCPUSeconds()
                    c.drawCard(strip)
                    times.append(threadCPUSeconds() - c0)
                    cg.restoreGState()
                }
                measured += c.rowsMeasured - before
            }
            return (median(times) * 1000, Double(measured) / Double(passes * strips.count))
        }
        _ = perStrip(passes: 2) { make() }
        let old = perStrip(passes: 12) { let c = make(); c.measuresEveryRowOnDraw = true; return c }
        let cold = perStrip(passes: 12) { make() }
        let kept = make()
        _ = perStrip(passes: 1) { kept }
        let warm = perStrip(passes: 12) { kept }
        print(String(format: "PERF: toc-card rows=%d card=%.0fx%.0f strips=%d", rows.count, size.width, size.height, strips.count))
        print(String(format: "PERF: toc-card strip draw cpu_ms median: every row measured %.3f (%.1f rows a draw) | first time %.3f (%.2f rows) | sizes kept %.3f (%.2f rows)",
                     old.ms, old.measured, cold.ms, cold.measured, warm.ms, warm.measured))
    }

    /// E5a: a live resize below the column width with the view in the middle (780 → 758 → 780 pt of window, 2 pt steps, twice).
    /// Each step as the app runs it: the frame is set (AppKit lays the view tree out), the window draws (TextKit lays the text out
    /// to the bottom of the view inside the draw), then the reposition the width change scheduled runs, here piece by piece, then
    /// whatever that scheduled, then a second draw if anything was invalidated. CPU ms per step, and what was measured and laid out.
    func testLiveResizeBelowColumn() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["DW_PERF"] != nil)
        var widths: [CGFloat] = []
        for _ in 0..<2 { widths += stride(from: 778, through: 758, by: -2).map { CGFloat($0) } + stride(from: 760, through: 780, by: 2).map { CGFloat($0) } }
        try await liveResizeBelowColumn("live-below", widths: widths)
        // Further down, where the grids near the screen wrap again and their room changes (the text is restyled during the drag).
        widths = []
        for _ in 0..<2 { widths += stride(from: 772, through: 620, by: -8).map { CGFloat($0) } + stride(from: 628, through: 780, by: 8).map { CGFloat($0) } }
        try await liveResizeBelowColumn("live-deep", widths: widths)
    }

    private func liveResizeBelowColumn(_ label: String, widths: [CGFloat]) async throws {
        let h = makeHarness(try benchText(), size: NSSize(width: 1096, height: 800))
        let tv = h.textView, c = h.coordinator, lm = tv.layoutManager!
        c.tableOverlay.voiceOverOverride = false
        lm.backgroundLayoutEnabled = false               // (a drag runs the run loop in event-tracking mode: no background layout)
        layoutAll(h)
        _ = await settle(h, timeout: 25)
        layoutAll(h)
        let clip = h.scroll.contentView
        clip.scroll(to: NSPoint(x: 0, y: max(0, (tv.frame.height - clip.bounds.height) / 2).rounded()))
        h.scroll.reflectScrolledClipView(clip)
        h.window.displayIfNeeded()
        await pump(8)
        let length = h.storage.length
        let base = h.window.frame
        var layoutS = Series()
        var setS = Series(), draw1 = Series(), dg = Series(), mt = Series(), tb = Series(), tc = Series(), rest = Series(), draw2 = Series(), repo = Series(), tot = Series()
        var drawsInSetFrame = 0, drawsPerStep: [Int] = [], unlaidAfterReposition: [Int] = [], reaches: [Int] = [], edits = 0
        let token = NotificationCenter.default.addObserver(forName: NSTextStorage.didProcessEditingNotification, object: h.storage, queue: nil) { _ in edits += 1 }
        defer { NotificationCenter.default.removeObserver(token) }
        var f = base; f.size.width = 780
        h.window.setFrame(f, display: true)
        await pump(6)
        tv.viewWillStartLiveResize()
        let counts0 = c.tableOverlay.counts, csv0 = c.overlay.tableLayoutsMeasured, full0 = tv.liveResizeFullLayouts
        let ty0 = c.styler.mathCache.typesetCount + c.mathOverlay.cache.typesetCount
        for (i, w) in widths.enumerated() {
            f.size.width = w
            let d0 = tv.drawCount
            let t1 = timed { h.window.setFrame(f, display: false) }
            drawsInSetFrame += tv.drawCount - d0
            let t2 = timed { h.window.displayIfNeeded() }
            // What the draw asks of TextKit first (in the app the draw comes with the commit; here it is asked by hand so that the
            // layout of the text above the view is not charged to the first overlay).
            let t2b = timed { _ = lm.glyphRange(forBoundingRect: tv.visibleRect.offsetBy(dx: -tv.textContainerOrigin.x, dy: -tv.textContainerOrigin.y), in: tv.textContainer!) }
            let an = c.analysis
            let t3 = timed { c.overlay.reposition(analysis: an) }
            let t4 = timed { c.mathOverlay.reposition(analysis: an) }
            let t5 = timed { c.tableOverlay.reposition() }
            let t6 = timed { c.tocOverlay.reposition() }
            unlaidAfterReposition.append(lm.firstUnlaidCharacterIndex())
            let t7 = await timedA { for _ in 0..<3 { _ = RunLoop.main.run(mode: .eventTracking, before: Date().addingTimeInterval(0.002)); await Task.yield() } }
            reaches.append(tv.placementReach() ?? -1)
            let t8 = timed { h.window.displayIfNeeded() }
            drawsPerStep.append(tv.drawCount - d0)
            guard i > 1 else { continue }
            func add(_ s: inout Series, _ t: (cpu: Double, wall: Double)) { s.cpu.append(t.cpu); s.wall.append(t.wall) }
            add(&setS, t1); add(&draw1, t2); add(&layoutS, t2b); add(&dg, t3); add(&mt, t4); add(&tb, t5); add(&tc, t6); add(&rest, t7); add(&draw2, t8)
            let r = t3.cpu + t4.cpu + t5.cpu + t6.cpu + t7.cpu
            repo.cpu.append(r); repo.wall.append(r)
            let all = t1.cpu + t2.cpu + t2b.cpu + r + t8.cpu
            tot.cpu.append(all); tot.wall.append(all)
        }
        let counts = c.tableOverlay.counts
        let endT = await timedA { tv.viewDidEndLiveResize(); await self.pump(6); h.window.displayIfNeeded() }
        func sum(_ s: Series) -> String { ms(s.cpu.reduce(0, +)) }
        report("\(label).setFrame", setS); report("\(label).displayIfNeeded", draw1); report("\(label).layout to the view's bottom", layoutS)
        report("\(label).diagramOverlay.reposition", dg); report("\(label).mathOverlay.reposition", mt)
        report("\(label).tableOverlay.reposition", tb); report("\(label).tocOverlay.reposition", tc)
        report("\(label).scheduled(second reposition, math column)", rest); report("\(label).second draw", draw2)
        report("\(label).REPOSITION PART", repo); report("\(label).TOTAL", tot)
        print("PERF: \(label) sums over \(tot.cpu.count) steps, cpu ms: setFrame \(sum(setS)) displayIfNeeded \(sum(draw1)) layout to the view's bottom \(sum(layoutS)) diagram \(sum(dg)) math \(sum(mt)) table \(sum(tb)) toc \(sum(tc)) scheduled \(sum(rest)) draw2 \(sum(draw2)) | reposition part \(sum(repo)) total \(sum(tot))")
        let fullSteps = unlaidAfterReposition.filter { $0 >= length }.count
        print("PERF: \(label) counters over \(widths.count) steps: draws inside setFrame \(drawsInSetFrame), draws per step \(Set(drawsPerStep).sorted()), storage edits \(edits), full layouts after an edit \(tv.liveResizeFullLayouts - full0), steps that left the whole text laid out \(fullSteps), grids asleep measured \(counts.asleepMeasures - counts0.asleepMeasures) (cell layouts \(counts.asleepLayouts - counts0.asleepLayouts), stylings \(counts.asleepStylings - counts0.asleepStylings)), awake measured \(counts.awakeMeasures - counts0.awakeMeasures), wakes \(counts.wakes - counts0.wakes), csv layouts \(c.overlay.tableLayoutsMeasured - csv0), formulas typeset \(c.styler.mathCache.typesetCount + c.mathOverlay.cache.typesetCount - ty0)")
        print("PERF: \(label) length \(length), reach median \(reaches.sorted()[reaches.count / 2]), first unlaid after reposition median \(unlaidAfterReposition.sorted()[unlaidAfterReposition.count / 2]) min \(unlaidAfterReposition.min() ?? 0); end of drag cpu ms \(ms(endT.cpu))")
    }
}

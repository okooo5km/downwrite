import XCTest
@testable import DownwriteCore

/// Development probe (env-gated, release): thread CPU of one incremental analysis of a key typed at the middle of `DW_PERF_DOC`,
/// at a quarter, half and the whole of it; `DW_PERF_LOOP=<seconds>` keeps analysing that key so `sample` can attribute it.
/// okooo5km(十里)
final class IncrementalCostProbeTests: XCTestCase {
    private func cpu() -> Double {
        var ts = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
        return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
    }

    func testKeyCostBySize() throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["DW_PERF_DOC"], env["DW_PERF_CORE"] != nil else { return }
        let whole = try String(contentsOfFile: path, encoding: .utf8)
        let lines = whole.components(separatedBy: "\n")
        for fraction in [0.25, 0.5, 1.0] {
            let text = lines.prefix(Int(Double(lines.count) * fraction)).joined(separator: "\n")
            let ns = text as NSString
            // The end of a prose line near the middle.
            var at = ns.length / 2
            let state = IncrementalAnalysis.analyzeFully(text)
            let a = state.analysis
            var l = a.lineIndex(at: at)
            while l < a.lines.count - 1, !(a.lines[l].kind == .body && a.lines[l].contentEnd - a.lines[l].range.location > 20) { l += 1 }
            at = a.lines[l].contentEnd
            let next = ns.replacingCharacters(in: NSRange(location: at, length: 0), with: "x")
            let edit = TextEdit(range: NSRange(location: at, length: 0), replacement: "x", selection: NSRange(location: at + 1, length: 0))
            var samples: [Double] = []
            var fast = false
            for _ in 0..<15 {
                let t0 = cpu()
                let o = IncrementalAnalysis.analyze(next, after: state, edit: edit)
                samples.append(cpu() - t0)
                fast = o.isIncremental
            }
            let full = (0..<5).map { _ -> Double in let t0 = cpu(); _ = MarkdownAnalyzer.analyze(next); return cpu() - t0 }.sorted()[2]
            print(String(format: "PERF-CORE: lines %d incremental %.3f ms (window %@) full %.2f ms", a.lines.count, samples.sorted()[7] * 1000,
                         fast ? "yes" : "NO", full * 1000))
            if fraction == 1.0, let s = env["DW_PERF_LOOP"], let seconds = Double(s) {
                if let f = env["DW_PERF_PIDFILE"] { try? "\(getpid())".write(toFile: f, atomically: true, encoding: .utf8) }
                let end = Date().addingTimeInterval(seconds)
                while Date() < end { _ = IncrementalAnalysis.analyze(next, after: state, edit: edit) }
            }
        }
    }
}

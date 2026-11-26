import Foundation
import XCTest
@testable import DownwriteCore

/// What the sub/superscript recogniser costs the analysis, which runs on every keystroke (review, third pass, finding 3). Wall-clock
/// seconds measure the machine as much as the code, so each document is compared with the same document without `^` and `~` (the
/// baseline, measured in the same run) in CPU time of this thread, and a long paragraph with 4× the lines with itself. A recogniser
/// that measured a block's lines again for each of its nodes costs a paragraph of N lines N² and fails these by far.
final class SupSubCostTests: XCTestCase {
    /// The CPU seconds the calling thread spent in `body`, best of three (the first run pays for one-off set-up).
    private func cpuSeconds(_ body: () -> Void) -> Double {
        func now() -> Double {
            var ts = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
            return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1_000_000_000
        }
        var best = Double.infinity
        for _ in 0..<3 {
            let start = now()
            body()
            best = min(best, now() - start)
        }
        return best
    }

    private func analysis(_ text: String) -> Double { cpuSeconds { _ = MarkdownAnalyzer.analyze(text) } }

    /// `lines` lines of prose, each with a superscript and a subscript when `runs` (the same length without: `x2`, `H2O`), joined by
    /// `separator` (a blank line: one paragraph each; a line break: one paragraph; a backslash and a line break: one paragraph of hard breaks).
    private func document(lines: Int, runs: Bool, separator: String) -> String {
        (0..<lines).map { i in
            runs ? "Line \(i) has x^2^ and H~2~O in *it* and `code`" : "Line \(i) has x 2  and H 2 O in *it* and `code`"
        }.joined(separator: separator)
    }

    private func ratio(_ shape: String, separator: String, lines: Int = 2000) -> (ratio: Double, timing: String) {
        let base = analysis(document(lines: lines, runs: false, separator: separator))
        let with = analysis(document(lines: lines, runs: true, separator: separator))
        let r = with / max(base, 0.0005)
        return (r, String(format: "%@ base=%.3fs runs=%.3fs ratio=%.2f", shape, base, with, r))
    }

    func testRunsCostLittleOnAnyShapeOfDocument() {
        // Each line gains a subscript, a superscript, a strikethrough node and four markers. Measured on a Mac (debug build) at 2.3 to
        // 2.8× the baseline for every shape, about 1.45× of it the extra nodes and spans alone (recogniser switched off). With the
        // block measured again for every node (the layout cache off), the run did not finish in 500 s.
        for (shape, separator) in [("paragraphs", "\n\n"), ("one paragraph", "\n"), ("hard breaks", "\\\n"), ("two-space breaks", "  \n")] {
            let (r, timing) = ratio(shape, separator: separator)
            print("TIMING: supsub \(timing)")
            XCTAssertLessThanOrEqual(r, 4, "a document with runs should cost little more than one without: \(timing)")
        }
    }

    /// A line of backslash escapes holding carets (review, fifth pass, finding 2): every escape is read where it stands, so the caret
    /// alignment never searches the source for one. Before escapes were read as escapes, `\^` repeated cost about 70× its baseline.
    func testALineOfEscapesCostsLittle() {
        for (shape, line) in [("escaped carets", String(repeating: "\\^", count: 8000)),
                              ("escaped stars then a caret", String(repeating: "\\*", count: 8000) + "^"),
                              ("escapes around carets", String(repeating: "\\^^\\^", count: 4000))] {
            let base = analysis(line.replacingOccurrences(of: "^", with: "x"))
            let with = analysis(line)
            let r = with / max(base, 0.0005)
            let timing = String(format: "supsub %@ base=%.3fs carets=%.3fs ratio=%.2f", shape, base, with, r)
            print("TIMING: \(timing)")
            XCTAssertLessThanOrEqual(r, 4, "a line of escapes with carets should cost little more than one without: \(timing)")
        }
    }

    func testALongParagraphCostsInProportionToItsLength() {
        let small = analysis(document(lines: 1000, runs: true, separator: "\\\n"))
        let big = analysis(document(lines: 4000, runs: true, separator: "\\\n"))
        let r = big / max(small, 0.0005)
        let timing = String(format: "supsub paragraph 4000 lines=%.3fs 1000 lines=%.3fs ratio=%.1f", big, small, r)
        print("TIMING: \(timing)")
        XCTAssertLessThanOrEqual(r, 8, "4× the lines should cost about 4× the time, not more than 8×: \(timing)")
    }
}

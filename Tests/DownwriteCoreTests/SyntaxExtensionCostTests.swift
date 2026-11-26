import Foundation
import XCTest
@testable import DownwriteCore

/// What the extension syntaxes (emoji shortcodes, definition lists, Obsidian callouts, CSV/TSV fences) cost the analysis that runs on
/// every keystroke and the export. A document that uses all of them is compared with the same document written without them (plain
/// words, plain paragraphs, plain quotes, `text` fences), both measured in this run in this thread's CPU time, so a slow runner does not
/// fail it: a ratio, and an absolute budget only on a developer's machine (no `CI` variable).
final class SyntaxExtensionCostTests: XCTestCase {
    private func cpuSeconds(_ body: () -> Void) -> Double {
        func now() -> Double {
            var t = timespec()
            clock_gettime(CLOCK_THREAD_CPUTIME_ID, &t)
            return Double(t.tv_sec) + Double(t.tv_nsec) / 1e9
        }
        let start = now()
        body()
        return now() - start
    }

    private func median(_ runs: Int, _ body: () -> Void) -> Double {
        (0..<runs).map { _ in cpuSeconds(body) }.sorted()[runs / 2]
    }

    /// About 7,000 lines: per section a heading, prose and a list with shortcodes, a definition list, a callout of one of the fifteen kinds,
    /// and a CSV of 20 rows (a few of 300) or a TSV fence. `extensions: false` writes the same amount of text without any of it.
    static func document(extensions: Bool) -> String {
        let names = ["tada", "rocket", "+1", "sparkles", "warning", "bug", "white_check_mark", "zombie_woman"]
        let kinds = ["NOTE", "TIP", "IMPORTANT", "WARNING", "CAUTION", "abstract", "info", "todo", "success", "question", "failure",
                     "danger", "bug", "example", "quote"]
        var lines: [String] = []
        for n in 0..<200 {
            func e(_ k: Int) -> String { extensions ? ":\(names[(n + k) % names.count]):" : names[(n + k) % names.count] }
            lines += ["## Section \(n) \(e(0))", "",
                      "Some **bold** \(e(1)), *it*, `code` and a [link](https://x.y/\(n)) \(e(2)) at 10:30 and a:b \(e(3)).", "",
                      "- item \(e(4))", "- [ ] task \(e(5))", ""]
            lines += ["Term \(n)", (extensions ? ": " : "") + "Definition \(e(6))", (extensions ? ": " : "") + "Another one", ""]
            lines += [extensions ? "> [!\(kinds[n % kinds.count])] Title \(n) \(e(7))" : "> Title \(n) \(e(7))", "> Body of the quote.", ""]
            let rows = n % 50 == 0 ? 300 : 20
            lines.append(extensions ? (n % 4 == 3 ? "```tsv" : "```csv") : "```text")
            let sep = extensions && n % 4 == 3 ? "\t" : ","
            lines.append(["id", "name", "note"].joined(separator: sep))
            for r in 0..<rows { lines.append(["\(r)", "\"name \(r), quoted\"", "note \(n)"].joined(separator: sep)) }
            lines += ["```", ""]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    func testTheExtensionSyntaxesCostTheAnalysisAndTheExportLittle() {
        let plain = Self.document(extensions: false), rich = Self.document(extensions: true)
        let a = MarkdownAnalyzer.analyze(rich)
        XCTAssertEqual(a.dataTables.count, 200)
        XCTAssertGreaterThan(a.emoji.count, 1_500)
        XCTAssertEqual(a.definitionLists.count, 200)
        XCTAssertEqual(a.callouts.count, 200)
        XCTAssertTrue(MarkdownAnalyzer.analyze(plain).emoji.isEmpty)

        // A keystroke outside every table (the case for nearly every keystroke): one character typed in the middle of the prose.
        let middle = NSString(string: rich).range(of: "## Section 100").location
        let typed = NSString(string: rich).replacingCharacters(in: NSRange(location: middle, length: 0), with: "a")
        let typedPlain = NSString(string: plain).replacingCharacters(in: NSRange(location: NSString(string: plain).range(of: "## Section 100").location, length: 0), with: "a")
        _ = MarkdownAnalyzer.analyze(typed); _ = MarkdownAnalyzer.analyze(typedPlain)       // (one-off set-up on neither side)
        let analysisPlain = median(5) { _ = MarkdownAnalyzer.analyze(typedPlain) }
        let analysisRich = median(5) { _ = MarkdownAnalyzer.analyze(typed) }

        let options = DocumentHTML.Options(documentName: "doc.md")
        let exportPlain = median(3) { _ = DocumentHTML.assemble(DocumentHTML.prepare(plain, options: options), images: [:], diagrams: []) }
        let exportRich = median(3) { _ = DocumentHTML.assemble(DocumentHTML.prepare(rich, options: options), images: [:], diagrams: []) }

        let timing = String(format: "extension syntaxes: keystroke analysis %.4fs vs %.4fs plain (ratio %.2f); export %.4fs vs %.4fs plain (ratio %.2f)",
                            analysisRich, analysisPlain, analysisRich / analysisPlain, exportRich, exportPlain, exportRich / exportPlain)
        print("TIMING: \(timing)")
        XCTAssertLessThanOrEqual(analysisRich / analysisPlain, 1.4, timing)
        XCTAssertLessThanOrEqual(exportRich / exportPlain, 2.5, timing)
        if ProcessInfo.processInfo.environment["CI"] == nil {
            XCTAssertLessThan(analysisRich, 0.25, "a keystroke's analysis of a 7,000-line document should stay interactive: \(timing)")
        }
    }

    /// The card cache stays bounded however many different tables pass through it (typing in a table makes a new one per keystroke).
    func testTheCardCacheIsBounded() {
        DataTableSyntax.clearCardCache()
        for n in 0..<(DataTableSyntax.maxCachedEntries + 50) {
            _ = MarkdownAnalyzer.analyze("```csv\na,b\n\(n),x\n```\n")
        }
        let size = DataTableSyntax.cacheSize
        XCTAssertLessThanOrEqual(size.entries, DataTableSyntax.maxCachedEntries)
        XCTAssertLessThanOrEqual(size.bytes, DataTableSyntax.maxCachedBytes)
        XCTAssertGreaterThan(size.entries, 0)
        // A table from the cache is the table itself, with the same fingerprint (which is how the editor keeps an unchanged card).
        let fence = "```csv\na,b\n1,\"x, y\"\n```\n"
        let first = MarkdownAnalyzer.analyze(fence).dataTables.first?.table
        let again = MarkdownAnalyzer.analyze(fence).dataTables.first?.table
        XCTAssertEqual(first, again)
        XCTAssertEqual(first?.fingerprint, again?.fingerprint)
        XCTAssertEqual(first, DataTable.parse("a,b\n1,\"x, y\"\n", tsv: false))
        XCTAssertEqual(first?.fingerprint, DataTable.parse("a,b\n1,\"x, y\"\n", tsv: false)?.fingerprint)
        XCTAssertNotEqual(first?.fingerprint, DataTable.parse("a,b\n1,\"x, z\"\n", tsv: false)?.fingerprint)
        DataTableSyntax.clearCardCache()
    }
}

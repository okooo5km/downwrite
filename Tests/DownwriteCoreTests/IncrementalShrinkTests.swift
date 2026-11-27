import XCTest
@testable import DownwriteCore

/// Development aid (env-gated): shrinks a document and an edit on which the incremental analysis differs from a full one to a minimal
/// pair. `DW_SHRINK=<file>`: each line of the file is `<before as a JSON string>\t<location>\t<length>\t<replacement as a JSON string>`.
/// okooo5km(十里)
final class IncrementalShrinkTests: XCTestCase {
    struct Case { var prefix: [UInt16]; var removed: [UInt16]; var suffix: [UInt16]; var insert: String }

    static func differs(_ c: Case) -> Bool {
        let before = String(decoding: c.prefix + c.removed + c.suffix, as: UTF16.self)
        guard Array(before.utf16) == c.prefix + c.removed + c.suffix else { return false }       // (a cut surrogate)
        let range = NSRange(location: c.prefix.count, length: c.removed.count)
        let after = (before as NSString).replacingCharacters(in: range, with: c.insert)
        let state = IncrementalAnalysis.analyzeFully(before)
        let outcome = IncrementalAnalysis.analyze(after, after: state, edit: TextEdit(range: range, replacement: c.insert, selection: range))
        return outcome.state.analysis != MarkdownAnalyzer.analyze(after)
    }

    /// Removes chunks of `units` (whole lines first, then characters) while `keep` holds.
    static func shrink(_ units: [UInt16], _ keep: ([UInt16]) -> Bool) -> [UInt16] {
        var u = units
        // Lines.
        func lines(_ u: [UInt16]) -> [[UInt16]] {
            var out: [[UInt16]] = [], cur: [UInt16] = []
            for x in u { cur.append(x); if x == 10 { out.append(cur); cur = [] } }
            if !cur.isEmpty { out.append(cur) }
            return out
        }
        for granularity in [0, 1] {
            var chunk = max(1, (granularity == 0 ? lines(u).count : u.count) / 2)
            while chunk >= 1 {
                var i = 0
                var progressed = false
                while true {
                    let parts: [[UInt16]] = granularity == 0 ? lines(u) : u.map { [$0] }
                    guard i < parts.count else { break }
                    var candidate = parts
                    candidate.removeSubrange(i..<min(parts.count, i + chunk))
                    let flat = candidate.flatMap { $0 }
                    if keep(flat) { u = flat; progressed = true } else { i += chunk }
                }
                if !progressed { chunk /= 2 } else if chunk == 1 { break }
            }
        }
        return u
    }

    func testShrink() throws {
        guard let path = ProcessInfo.processInfo.environment["DW_SHRINK"] else { return }
        // DW_SHRINK_DISABLE=<check>: shrink a case found with that check off (`IncrementalGateTests`, plan item 2b).
        IncrementalAnalysis.disabledChecks = Set((ProcessInfo.processInfo.environment["DW_SHRINK_DISABLE"] ?? "").split(separator: ",").map(String.init))
        defer { IncrementalAnalysis.disabledChecks = [] }
        var rows = 0
        for row in try String(contentsOfFile: path, encoding: .utf8).split(separator: "\n") {
            rows += 1
            if rows > Int(ProcessInfo.processInfo.environment["DW_SHRINK_MAX"] ?? "99")! { break }
            let f = row.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
            let before = try JSONDecoder().decode(String.self, from: Data(f[0].utf8))
            let loc = Int(f[1])!, len = Int(f[2])!
            let insert = try JSONDecoder().decode(String.self, from: Data(f[3].utf8))
            let all = Array(before.utf16)
            var c = Case(prefix: Array(all[0..<loc]), removed: Array(all[loc..<(loc + len)]), suffix: Array(all[(loc + len)...]), insert: insert)
            XCTAssertTrue(Self.differs(c), "does not reproduce")
            for _ in 0..<3 {
                c.suffix = Self.shrink(c.suffix) { Self.differs(Case(prefix: c.prefix, removed: c.removed, suffix: $0, insert: c.insert)) }
                c.prefix = Self.shrink(c.prefix) { Self.differs(Case(prefix: $0, removed: c.removed, suffix: c.suffix, insert: c.insert)) }
                c.removed = Self.shrink(c.removed) { Self.differs(Case(prefix: c.prefix, removed: $0, suffix: c.suffix, insert: c.insert)) }
            }
            let before2 = String(decoding: c.prefix + c.removed + c.suffix, as: UTF16.self)
            let range = NSRange(location: c.prefix.count, length: c.removed.count)
            let after = (before2 as NSString).replacingCharacters(in: range, with: c.insert)
            let state = IncrementalAnalysis.analyzeFully(before2)
            let outcome = IncrementalAnalysis.analyze(after, after: state, edit: TextEdit(range: range, replacement: c.insert, selection: range))
            print("SHRUNK: before \(before2.debugDescription) edit \(range) \(c.insert.debugDescription)")
            print("SHRUNK: after \(after.debugDescription) cuts \(state.cuts)")
            print("SHRUNK: diff \(IncrementalAnalysisTests.difference(outcome.state.analysis, MarkdownAnalyzer.analyze(after)).replacingOccurrences(of: "\n", with: " / "))")
        }
    }
}


extension IncrementalShrinkTests {
    /// DW_DUMP_REFS=<file>: writes the oracle's reference-definitions document's first random edit as a shrinker row (development aid).
    func testDumpReferenceDocument() throws {
        guard let path = ProcessInfo.processInfo.environment["DW_DUMP_REFS"] else { return }
        let refs = "[link]: https://example.com\n[other]: /x \"T\"\n\n" + IncrementalAnalysisTests.prose(sections: 8).replacingOccurrences(of: "a [link](https://example.com/", with: "[link] and [text][other] (")
        var r = IncrementalAnalysisTests.Rng(state: 13)
        let (range, insert) = IncrementalAnalysisTests.randomEdit(refs as NSString, &r)
        let enc = { (s: String) in String(decoding: try! JSONEncoder().encode(s), as: UTF8.self) }
        try "\(enc(refs))\t\(range.location)\t\(range.length)\t\(enc(insert))\n".write(toFile: path, atomically: true, encoding: .utf8)
    }
}

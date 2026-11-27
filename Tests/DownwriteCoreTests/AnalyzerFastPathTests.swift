import XCTest
@testable import DownwriteCore

/// Stage 4c of 2026-11-27-perf-pass: two cheap paths in the analyzer, each checked against the code it replaced.
final class AnalyzerFastPathTests: XCTestCase {
    /// The column walk `SourceText.offset(line:column:)` and `offset(from:utf8:)` did on every call, before ASCII lines took a shortcut.
    private func walked(_ s: SourceText, line: Int, column: Int) -> Int {
        let li = min(max(line - 1, 0), s.lineCount - 1)
        return walked(s, from: s.lineStarts[li], line: li, bytes: column - 1)
    }

    private func walked(_ s: SourceText, from start: Int, line li: Int, bytes: Int) -> Int {
        var remaining = bytes, p = start
        while remaining > 0 && p < s.lineContentEnds[li] {
            let u = s.units[p]
            if u < 0x80 { remaining -= 1; p += 1 }
            else if u < 0x800 { remaining -= 2; p += 1 }
            else if u >= 0xD800 && u < 0xDC00 { remaining -= 4; p += 2 }
            else { remaining -= 3; p += 1 }
        }
        if remaining > 0 { p = s.lineEnds[li] }
        return min(p, s.length)
    }

    private struct Random {
        var state: UInt64
        mutating func int(_ n: Int) -> Int { state = state &* 6364136223846793005 &+ 1442695040888963407; return Int((state >> 33) % UInt64(max(1, n))) }
    }

    private static let pieces = ["a", "bc", " ", "|", "\\", "\n", "\r\n", "\r", "\t", "é", "e\u{301}", "€", "🎉", "\u{2028}", "x\u{2029}", "日本"]

    private func randomText(_ r: inout Random, length: Int) -> String {
        (0..<length).map { _ in Self.pieces[r.int(Self.pieces.count)] }.joined()
    }

    func testColumnsConvertAsTheyDidOnEveryLine() {
        var r = Random(state: 11)
        for round in 0..<400 {
            // Half the documents are ASCII only, so the shortcut is taken on most lines of those.
            let text = round % 2 == 0 ? (0..<r.int(30)).map { _ in ["ab", "c d", "\n", "\r\n", "|x|", "\t"][r.int(6)] }.joined()
                                      : randomText(&r, length: r.int(40))
            let s = SourceText(text)
            for line in 0...(s.lineCount + 1) {
                for column in -1...(s.length + 3) {
                    XCTAssertEqual(s.offset(line: line, column: column), walked(s, line: line, column: column),
                                   "line \(line) column \(column) of \(text.debugDescription)")
                }
            }
            for start in 0...s.length {
                let li = s.lineIndex(containing: start)
                for bytes in -1...8 {
                    XCTAssertEqual(s.offset(from: start, utf8: bytes), walked(s, from: start, line: li, bytes: bytes),
                                   "from \(start) by \(bytes) of \(text.debugDescription)")
                }
            }
        }
    }

    /// `TableModel.normalize` as it was: six substring searches on every cell.
    private func normalizedBefore(_ text: String) -> String {
        var s = text
        for ws in ["\r\n", "\n", "\r", "\u{2028}", "\u{2029}", "\t"] where s.contains(ws) {
            s = s.replacingOccurrences(of: ws, with: " ")
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        return TableModel.escapePipes(s)
    }

    func testCellTextNormalizesAsItDid() {
        var r = Random(state: 5)
        for _ in 0..<3_000 {
            let text = randomText(&r, length: r.int(12))
            let a = TableModel.normalize(text), b = normalizedBefore(text)
            XCTAssertTrue(a.utf16.elementsEqual(b.utf16), "\(text.debugDescription): \(a.debugDescription) against \(b.debugDescription)")
        }
    }
}

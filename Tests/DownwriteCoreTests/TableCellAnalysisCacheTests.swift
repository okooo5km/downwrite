import XCTest
@testable import DownwriteCore

/// The cache of table cells' analyses (`TableCellAnalysisCache`, 2026-11-28-everyday-ops E3c): by code units, bounded. okooo5km(十里)
final class TableCellAnalysisCacheTests: XCTestCase {
    private static let cells = ["", "plain", "two words", "**bold** and *it*", "`code`", "[a link](https://example.com/x)", ":tada: party",
                                "$x^2$ math", "a \\| pipe", "H~2~O", "caf\u{E9}", "cafe\u{301}", "表格", "<u>under</u>", "~~gone~~", "first<br>second", " padded "]

    func testWhatItReturnsIsWhatTheAnalyzerReturns() {
        let cache = TableCellAnalysisCache()
        for round in 0..<3 {
            for cell in Self.cells {
                XCTAssertEqual(cache.analysis(of: cell), MarkdownAnalyzer.analyzeTableCell(cell), "round \(round): \(cell.debugDescription)")
            }
        }
        XCTAssertEqual(cache.misses, Self.cells.count, "each text analysed once")
        XCTAssertEqual(cache.hits, 2 * Self.cells.count)
        XCTAssertEqual(cache.count, Self.cells.count)
        XCTAssertEqual(cache.units, Self.cells.reduce(0) { $0 + $1.utf16.count })
    }

    /// `é` as one scalar and as `e` + U+0301 are equal `String`s of different lengths: each has its own analysis.
    func testCanonicallyEquivalentTextsAreDifferentKeys() {
        let nfc = "caf\u{E9} **x**", nfd = "cafe\u{301} **x**"
        XCTAssertEqual(nfc, nfd)
        XCTAssertNotEqual(nfc.utf16.count, nfd.utf16.count)
        for (first, second) in [(nfc, nfd), (nfd, nfc)] {
            let cache = TableCellAnalysisCache()
            XCTAssertEqual(cache.analysis(of: first).length, first.utf16.count)
            let other = cache.analysis(of: second)
            XCTAssertEqual(other.length, second.utf16.count, "the twin is not given the first one's offsets")
            XCTAssertEqual(other, MarkdownAnalyzer.analyzeTableCell(second))
            XCTAssertEqual(cache.misses, 2)
            XCTAssertEqual(cache.count, 2)
        }
        // The same length, another normalisation (U+212B ANGSTROM SIGN, U+00C5): still two keys.
        let cache = TableCellAnalysisCache()
        var analysed: [String] = []
        cache.analyze = { analysed.append($0); return MarkdownAnalyzer.analyzeTableCell($0) }
        _ = cache.analysis(of: "\u{212B} *a*"); _ = cache.analysis(of: "\u{C5} *a*"); _ = cache.analysis(of: "\u{212B} *a*")
        XCTAssertEqual(analysed.map { Array($0.utf16) }, [Array("\u{212B} *a*".utf16), Array("\u{C5} *a*".utf16)])
    }

    func testItIsBounded() {
        let cache = TableCellAnalysisCache()
        for i in 0..<20_000 {
            _ = cache.analysis(of: "cell number \(i) **b**")
            XCTAssertLessThanOrEqual(cache.count, 2 * cache.generationEntries)
            XCTAssertLessThanOrEqual(cache.units, 2 * cache.generationUnits)
        }
        XCTAssertGreaterThanOrEqual(cache.count, cache.generationEntries, "and it does keep a generation")
        // By units: long texts fill a generation before their number does.
        let long = TableCellAnalysisCache(generationEntries: 1_000, generationUnits: 5_000, longestText: 512)
        for i in 0..<400 {
            _ = long.analysis(of: String(repeating: "x", count: 480) + " \(i)")
            XCTAssertLessThanOrEqual(long.units, 10_000)
            XCTAssertLessThanOrEqual(long.count, 22)
        }
        // A text over the longest is analysed every time and never kept.
        let big = String(repeating: "word ", count: 200)
        let before = (cache.count, cache.units, cache.misses)
        XCTAssertEqual(cache.analysis(of: big), MarkdownAnalyzer.analyzeTableCell(big))
        _ = cache.analysis(of: big)
        XCTAssertEqual(cache.count, before.0)
        XCTAssertEqual(cache.units, before.1)
        XCTAssertEqual(cache.misses, before.2 + 2)
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.units, 0)
    }

    /// Every cell of a document with up to a generation of different texts stays, however often they are all styled again.
    func testADocumentsCellsAllStay() {
        let cache = TableCellAnalysisCache()
        let texts = (0..<cache.generationEntries).map { "cell \($0)" }
        for _ in 0..<4 { for t in texts { _ = cache.analysis(of: t) } }
        XCTAssertEqual(cache.misses, texts.count)
        XCTAssertEqual(cache.hits, 3 * texts.count)
    }

    /// Texts used again stay through the generations; ones not used go.
    func testWhatIsUsedStaysAndWhatIsNotGoes() {
        let cache = TableCellAnalysisCache(generationEntries: 10, generationUnits: 10_000, longestText: 512)
        _ = cache.analysis(of: "kept")
        for i in 0..<200 {
            _ = cache.analysis(of: "passing \(i)")
            if i % 5 == 0 { _ = cache.analysis(of: "kept") }
        }
        let misses = cache.misses
        _ = cache.analysis(of: "kept")
        XCTAssertEqual(cache.misses, misses, "still there")
        _ = cache.analysis(of: "passing 3")
        XCTAssertEqual(cache.misses, misses + 1, "long gone")
        XCTAssertLessThanOrEqual(cache.count, 20)
    }
}

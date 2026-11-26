import XCTest
@testable import DownwriteDiagrams

/// Spec R2: the SVG of every fixture, zinc-light, is byte-identical with the committed file in
/// `Tests/Fixtures/diagrams/golden/<fixture>.svg`. `DW_REGENERATE_GOLDENS=1` rewrites the files instead (review the diff).
/// `scripts/check-diagram-determinism.sh` runs this class in several process launches and compares the printed hash.
final class GoldenTests: XCTestCase {
    func testEveryFixtureMatchesItsGolden() throws {
        let regenerate = ProcessInfo.processInfo.environment["DW_REGENERATE_GOLDENS"] == "1"
        let folder = DiagramFixtures.goldenFolder
        let fixtures = try DiagramFixtures.all()
        if regenerate { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        var hash: UInt64 = 0xcbf29ce484222325  // FNV-1a over every SVG, in fixture order
        for fixture in fixtures {
            let svg = try DiagramFixtures.svg(fixture.source, .zincLight)
            for byte in svg.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100000001b3 }
            let url = folder.appendingPathComponent(fixture.name + ".svg")
            if regenerate {
                try Data(svg.utf8).write(to: url)
                continue
            }
            guard let golden = try? Data(contentsOf: url) else {
                XCTFail("\(fixture.name): no golden; run with DW_REGENERATE_GOLDENS=1"); continue
            }
            if golden != Data(svg.utf8) {
                let g = String(decoding: golden, as: UTF8.self).components(separatedBy: "\n")
                let s = svg.components(separatedBy: "\n")
                let first = (0..<min(g.count, s.count)).first(where: { g[$0] != s[$0] }) ?? min(g.count, s.count)
                XCTFail("\(fixture.name) differs from its golden at line \(first + 1):\n  golden: \(first < g.count ? g[first] : "<end>")\n  now:    \(first < s.count ? s[first] : "<end>")")
            }
        }
        print("GOLDEN-HASH: \(String(hash, radix: 16)) over \(fixtures.count) fixtures")
        if !regenerate {
            let goldens = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".svg") }
            XCTAssertEqual(Set(goldens), Set(fixtures.map { $0.name + ".svg" }), "goldens without a fixture, or the reverse")
        }
    }
}

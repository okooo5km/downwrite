import XCTest
@testable import DownwriteDiagrams

/// Spec R9: at least 2,000 broken sources from a fixed seed each get an answer, every picture passes R5's scan, and none
/// costs more than 30 times the slowest fixture or 5 s, whichever is more (thread CPU time, the fixtures measured in the
/// same run). The budget is a hang detector, not a performance guard (that is `ScalingTests`): a mutation that piles nine
/// parallel labelled edges into a nested state legitimately takes 0.5 to 0.8 s in a debug build. A trap would end the test
/// process; `DW_MUTATION_TRACE=<file>` writes each source there before it is rendered, so the last one names the culprit.
final class RobustnessTests: XCTestCase {
    /// The fixed seed and count; `DW_MUTATION_SEED` / `DW_MUTATION_COUNT` override them for an exploratory run.
    static let seed: UInt64 = ProcessInfo.processInfo.environment["DW_MUTATION_SEED"].flatMap { UInt64($0, radix: 16) } ?? 0x5EED_D1A6_2026_1126
    static let count = ProcessInfo.processInfo.environment["DW_MUTATION_COUNT"].flatMap { Int($0) } ?? 2_000

    func testMutatedSourcesAlwaysGetAnAnswer() throws {
        let fixtures = try DiagramFixtures.all()
        // The slowest fixture, as the budget's unit.
        var slowest = 0.0
        for fixture in fixtures {
            let t0 = threadCPUSeconds()
            _ = NativeMermaid.render(fixture.source, theme: .zincLight)
            slowest = max(slowest, threadCPUSeconds() - t0)
        }
        let budget = max(30 * slowest, 5)
        let trace = ProcessInfo.processInfo.environment["DW_MUTATION_TRACE"].map { URL(fileURLWithPath: $0) }

        var rng = SplitMix64(seed: Self.seed)
        var kinds: [String: Int] = [:]
        var worst = (time: 0.0, index: -1)
        var problems = 0
        for i in 0..<Self.count {
            let fixture = fixtures[i % fixtures.count]
            let source = Mutator.mutate(fixture.source, &rng)
            if let trace { try? Data("\(i) \(fixture.name)\n\(source)".utf8).write(to: trace) }
            let t0 = threadCPUSeconds()
            let result = NativeMermaid.render(source, theme: i % 2 == 0 ? .zincLight : .tokyoNight)
            let cost = threadCPUSeconds() - t0
            if cost > worst.time { worst = (cost, i) }
            switch result {
            case .svg(let svg, _, _):
                kinds["svg", default: 0] += 1
                let found = SVGScan.problems(svg)
                if !found.isEmpty, problems < 10 {
                    problems += 1
                    XCTFail("mutation \(i) of \(fixture.name): \(found.prefix(5))\n\(source.prefix(300))")
                }
            case .unsupported: kinds["unsupported", default: 0] += 1
            case .syntaxError(let message):
                kinds["syntaxError", default: 0] += 1
                XCTAssertFalse(message.contains("\n"), "mutation \(i): \(message)")
                XCTAssertLessThanOrEqual(message.count, 160, "mutation \(i): \(message)")
            }
            if cost > budget, let dir = ProcessInfo.processInfo.environment["DW_MUTATION_SLOW"] {
                try? Data(source.utf8).write(to: URL(fileURLWithPath: dir).appendingPathComponent("slow-\(i).mmd"))
            }
            XCTAssertLessThanOrEqual(cost, budget, "mutation \(i) of \(fixture.name) took \(cost) s CPU, budget \(budget) s\n\(source.prefix(300))")
        }
        print("MUTATIONS: \(Self.count) sources, seed \(String(Self.seed, radix: 16)): "
              + kinds.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " ")
              + String(format: "; slowest fixture %.4f s, slowest mutation %.4f s (#%d), budget %.4f s", slowest, worst.time, worst.index, budget))
        XCTAssertEqual(kinds.values.reduce(0, +), Self.count)
    }

    /// Sources that once trapped or misbehaved, kept as regressions (found by the mutation run of step 5).
    func testRegressions() throws {
        let folder = DiagramFixtures.folder.appendingPathComponent("regressions", isDirectory: true)
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.hasSuffix(".mmd") }.sorted()
        let stored = try files.map { try String(contentsOf: folder.appendingPathComponent($0), encoding: .utf8) }
        for source in Self.regressions + stored {
            let result = NativeMermaid.render(source, theme: .zincLight)
            if case .svg(let svg, _, _) = result { XCTAssertEqual(SVGScan.problems(svg), [], source) }
        }
    }

    static let regressions: [String] = [
        "",
        "flowchart TD\n A --> A --> A --> A",
        "sequenceDiagram\n deactivate X\n",
        "xychart-beta\n x-axis []\n bar []",
        "xychart-beta\n y-axis 5 --> 5\n bar [5, 5]",
        "xychart-beta\n y-axis 1e400 --> -1e400\n line [1e308, -1e308]",
        "erDiagram\n A {\n }\n",
        "classDiagram\n class A {\n",
        "stateDiagram-v2\n state A {\n state B {\n",
        "flowchart LR\n subgraph A\n subgraph A\n end\n end\n A --> A",
        "xychart-beta\n y-axis -1e308 --> 1e308\n bar [1e308, -1e308, 0]",
        "xychart-beta\n x-axis 1e308 --> -1e308\n line [1, 2]",
        "xychart-beta\n x-axis ] [a, b]\n bar [1, 2]",
        "xychart-beta\n x-axis [a, b, c, d]\n bar [0.000001, 0.000002]",
        "xychart-beta horizontal\n x-axis [a]\n bar [nan, inf, -inf]",
        "sequenceDiagram\n activate\n deactivate A B\n A->>B: x",
        "erDiagram\n A }o--o{ B : x\n A }o..}o B : y",
        "flowchart TD\n A[x] --> B[y]\n A[\"\"]\n B[ ]",
    ]
}

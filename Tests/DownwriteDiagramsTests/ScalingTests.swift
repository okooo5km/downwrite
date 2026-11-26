import XCTest
@testable import DownwriteDiagrams

/// Plan C2: growth guards that fail on a quadratic slip (CLAUDE.md: thread CPU time, a ratio against a baseline
/// measured in the same run, no wall-clock budget).
///
/// `BoundsCostTests`' ratio (the graph at the bound against a 50-node graph) could not see a quadratic mutation: that
/// dense graph already grows at about n^1.9. A sparse chain grows close to linearly once step 6 removed the three
/// quadratic steps it exposed (`Graph.children`, the edge order's scan when an edge is added again, `DLWorld.isBlock`):
/// time(500)/time(125) went from 8.0 to about 5.3. A step that becomes O(n) per node takes the ratio past the bound
/// only if its cost at 500 nodes is about a fifth of the layout's or more: re-introducing the `children` filter (7.1)
/// or dropping Order's rank index (7.7 to 8.2) fails it; a linear lookup that adds 10 to 20 % (a `firstIndex` per node
/// in an Order sweep, 6.1; `isBlock` scanning every edge, 5.9) or a few per cent (a `firstIndex` per edge end in the
/// adapter) does not, and no ratio of two sizes can see those. plan.md's build record has every number.
final class ScalingTests: XCTestCase {
    /// Measured 5.21 to 5.41 in a debug build on a Mac across ten runs (plan step 6).
    static let maxChainRatio = 6.5
    /// Measured 3.69 to 3.95 with batches of four (plan step 6); quadratic would be 16, a linear search per message 5.3.
    static let maxSequenceRatio = 5.0

    /// The median CPU time of each source, rendered `repetitions` times in turn after one warm-up round, on a thread
    /// with the documented stack (interleaved, so a change in the machine's speed affects both alike).
    /// A sample is the CPU time of `batch` renders in a row, for sources that take only a few milliseconds.
    static func medians(_ sources: [String], repetitions: Int, batch: Int = 1) -> [Double] {
        let rounds = Array(repeating: sources.flatMap { Array(repeating: $0, count: batch) }, count: repetitions + 1).flatMap { $0 }
        let runs = BoundsCostTests.onRenderThread(rounds)
        for run in runs { if case .svg = run.result {} else { XCTFail("not drawn: \(run.result)") } }
        let perRound = sources.count * batch
        return sources.indices.map { s in
            let times = (1...repetitions).map { r in
                (0..<batch).reduce(0.0) { $0 + runs[r * perRound + s * batch + $1].cpu }
            }.sorted()
            return times[times.count / 2] / Double(batch)
        }
    }

    static func sequence(_ messages: Int) -> String {
        let actors = ["Alice", "Bob", "Carol", "Dave"]
        var lines = ["sequenceDiagram"] + actors.map { "  participant \($0)" }
        for i in 0..<messages { lines.append("  \(actors[i % 4])->>\(actors[(i + 1) % 4]): message \(i)") }
        return lines.joined(separator: "\n")
    }

    func testAChainOfFourTimesTheNodesCostsAboutFourTimesAsMuch() {
        let t = Self.medians([NativeMermaidTests.chain(125), NativeMermaidTests.chain(500)], repetitions: 5)
        let ratio = t[1] / max(t[0], 1e-6)
        print(String(format: "TIMING: flowchart chain 500 nodes %.3f s CPU, 125 nodes %.3f s, ratio %.2f (max %.1f)",
                     t[1], t[0], ratio, Self.maxChainRatio))
        XCTAssertLessThanOrEqual(ratio, Self.maxChainRatio, "a 500-node chain costs \(ratio)× a 125-node chain")
    }

    func testASequenceOfFourTimesTheMessagesCostsAboutFourTimesAsMuch() {
        let t = Self.medians([Self.sequence(100), Self.sequence(400)], repetitions: 7, batch: 4)
        let ratio = t[1] / max(t[0], 1e-6)
        print(String(format: "TIMING: sequence 400 messages %.4f s CPU, 100 messages %.4f s, ratio %.2f (max %.1f)",
                     t[1], t[0], ratio, Self.maxSequenceRatio))
        XCTAssertLessThanOrEqual(ratio, Self.maxSequenceRatio, "400 messages cost \(ratio)× 100 messages")
    }
}



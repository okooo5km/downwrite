import XCTest
@testable import DownwriteDiagrams

/// Plan D11 (stack depth) and spec R8 (cost at the bound), on a thread with `NativeMermaid.renderThreadStackSize`.
///
/// Stack: dagre's six deepest recursions (the DFS acyclicer, longest-path ranking, the feasible tree, network simplex's
/// low/lim, postorder and preorder walks, and the initial order) are loops since step 5, so R8's 500-node chain needs
/// about 64 KB in a debug build (it overflowed below about 704 KB before) and fits a Swift concurrency thread's 512 KB.
/// Deeply nested subgraphs still recurse (490 levels need about 3 MB in a debug build, more than 512 KB in a release
/// one), hence the 8 MB requirement. The smallest stacks were found by a throwaway probe outside the repository (a
/// stack overflow ends the process); only the documented size is asserted here.
///
/// Cost: the graph at the bound is drawn and its thread CPU time printed beside a 50-node graph of the same shape.
/// Step 5 asserted their ratio (at most 216, measured 60 to 72), but this dense graph already grows at about n^1.9, so
/// the ratio could not see a quadratic mutation (two gave 79 and 88, caught only by the local budget below); step 6
/// dropped the assertion, and `ScalingTests` guards growth with a sparse chain instead (plan C2).
final class BoundsCostTests: XCTestCase {
    /// Local only (`CI` unset): twice the debug CPU time measured on a Mac at step 5 (14.7 s).
    static let localBudget = 30.0

    struct Run { var result: DiagramResult; var cpu: Double }

    /// Renders on a thread with the documented stack, returning each result and its CPU time on that thread.
    static func onRenderThread(_ sources: [String]) -> [Run] {
        var runs: [Run] = []
        let done = DispatchSemaphore(value: 0)
        let thread = Thread {
            for source in sources {
                let t0 = threadCPUSeconds()
                let result = NativeMermaid.render(source, theme: .zincLight)
                runs.append(Run(result: result, cpu: threadCPUSeconds() - t0))
            }
            done.signal()
        }
        thread.stackSize = NativeMermaid.renderThreadStackSize
        thread.start()
        done.wait()
        return runs
    }

    static func nested(_ depth: Int) -> String {
        (["flowchart TD"] + (0..<depth).map { "subgraph S\($0)" } + ["A --> B"] + Array(repeating: "end", count: depth))
            .joined(separator: "\n")
    }

    func testDeepInputsAndTheBoundRenderOnTheDocumentedStack() throws {
        XCTAssertEqual(NativeMermaid.renderThreadStackSize, 8 << 20)
        let small = NativeMermaidTests.boundGraph(nodes: 50, edges: 100)
        let sources = [small, NativeMermaidTests.chain(500), Self.nested(490), small, NativeMermaidTests.boundGraph()]
        let runs = Self.onRenderThread(sources)
        XCTAssertEqual(runs.count, sources.count)
        for (i, run) in runs.enumerated() {
            guard case .svg(let svg, _, _) = run.result else { XCTFail("source \(i): \(run.result)"); continue }
            XCTAssertEqual(SVGScan.problems(svg), [], "source \(i)")
        }
        // The chain is drawn with all its nodes, one below the other.
        if case .svg(let svg, _, _) = runs[1].result {
            XCTAssertEqual(SVGScan.decodedTexts(svg).count, 500)
            XCTAssertGreaterThan(MermaidTestsSize.height(svg), 500 * 40)
        }
        let baseline = min(runs[0].cpu, runs[3].cpu)
        let bound = runs[4].cpu
        let ratio = bound / max(baseline, 1e-6)
        print(String(format: "TIMING: diagram at the R8 bound (500 nodes, 1,000 edges) %.3f s CPU, 50-node graph %.3f s, ratio %.1f (not asserted); 500-chain %.3f s, 490 nested subgraphs %.3f s",
                     bound, baseline, ratio, runs[1].cpu, runs[2].cpu))
        if ProcessInfo.processInfo.environment["CI"] == nil {
            // Debug build on a Mac (release: about 1 s; R8's budget is 5 s in release). Never asserted in CI.
            XCTAssertLessThan(bound, Self.localBudget, "the graph at the bound took \(bound) s CPU")
        }
    }
}

/// The view box height of an SVG.
enum MermaidTestsSize {
    static func height(_ svg: String) -> Double {
        guard let r = svg.range(of: #"viewBox="0 0 [0-9.]+ ([0-9.]+)""#, options: .regularExpression) else { return 0 }
        let part = svg[r].split(separator: " ").last.map { String($0.dropLast()) } ?? ""
        return Double(part) ?? 0
    }
}

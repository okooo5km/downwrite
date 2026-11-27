import XCTest
@testable import SwiftMath
import AppKit
@testable import Downwrite
import DownwriteCore

/// Typesetting on many threads at once from a cold font cache (patch P6, `Vendor/SwiftMath/PATCHES.md`): opening a document with
/// many formulas typesets them through `MathCache.prewarm` (`concurrentPerform`), and the export through `exportOutcomes`, and the
/// first typesets of a size all load the font together. SwiftMath's font cache was a dictionary behind a property wrapper whose reads
/// copied it outside its lock, so a thread could copy the dictionary while another replaced it, and release a font it no longer owned:
/// the app crashed on open (`_swift_release_dealloc` in `MTFontManager.font(withName:size:)`). `MathRendererTests` typesets
/// concurrently only after a serial pass has filled the cache, which never met the race. Every round here starts with an empty cache.
final class MathConcurrencyTests: XCTestCase {
    private let shapes = [#"\frac{-b \pm \sqrt{b^2-4ac}}{2a}"#, #"\sum_{i=1}^{n} x_i^2"#, #"e^{i\pi}+1=0"#, #"\sqrt[3]{x+1}"#,
                          #"\left( \int_0^1 f(t)\,dt \right)"#, #"\hat{a}\vec{b}\langle c \rangle"#]

    private func sources(_ n: Int, round: Int) -> [String] {
        (0..<n).map { shapes[$0 % shapes.count] + "+y_{\(round)\($0)}" }
    }

    private func emptyFontCache() {
        MTFontManager.manager.nameToFontMap = [:]
    }

    func testTypesettingFromAColdFontCacheOnManyThreadsAtOnce() {
        for round in 0..<300 {
            emptyFontCache()
            let src = sources(48, round: round)
            let failures = Recorded(0)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: src.count) { i in
                // Several sizes, so threads also copy the cached font to another size while it is being replaced.
                let layout = MathRenderer.typeset(src[i], display: i % 2 == 0, size: [13, 17, 20, 24][i % 4])
                if layout.failure != nil { lock.lock(); failures.value += 1; lock.unlock() }
            }
            XCTAssertEqual(failures.value, 0, "round \(round)")
        }
    }

    @MainActor
    func testPrewarmingFromAColdFontCache() {
        let parallelism = MathRenderer.parallelism
        MathRenderer.parallelism = max(4, ProcessInfo.processInfo.activeProcessorCount)
        defer { MathRenderer.parallelism = parallelism }
        for round in 0..<100 {
            emptyFontCache()
            let cache = MathCache()
            let keys = sources(40, round: round).enumerated().map { MathCache.Key(source: $1, display: $0 % 2 == 0, size: 17) }
            cache.prewarm(keys)
            XCTAssertEqual(cache.typesetCount, keys.count, "round \(round): prewarm did not typeset on its threads")
            for k in keys { XCTAssertNil(cache.layout(k.source, display: k.display, size: k.size).failure, k.source) }
        }
    }

    func testExportingFromAColdFontCache() {
        for round in 0..<100 {
            emptyFontCache()
            let slots = sources(40, round: round).map { MathSlot(source: $0, display: true, block: true, typed: "$$" + $0 + "$$") }
            let outcomes = MathRenderer.exportOutcomes(slots)
            XCTAssertEqual(outcomes.count, slots.count)
            for (slot, outcome) in zip(slots, outcomes) {
                if case .failed = outcome { XCTFail("round \(round): \(slot.source) was not typeset") }
            }
        }
    }
}
